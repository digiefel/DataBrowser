"""
    DataBrowserLive

The desktop app of DataBrowser: it opens the windows that show workspaces, and runs the shells of
their terminals. A Julia process starts one desktop app when it first calls `open_browser`, and that
desktop app serves every window of that Julia process, for one project or several. Another Julia
process starts a desktop app of its own.

```text
 Julia process (your session)               desktop app DataBrowserLive
+---------------------------+  WebSocket   +-----------------------------------------+
| workspaces, views, REPL   |<-------------+ main thread: event loop of the windows  |
| serves the web client     | (web client) | other thread: terminals, WebSocket      |
| window.open, window.close +------------->+   window/   windows of this connection  |
+---------------------------+  (its own    |   terminal/ shells on PTYs, output kept |
                               connection) +-----------------------------------------+
```

The web client in each window opens two WebSockets: one to the Julia process that opened the window, for
the workspace, and one to the desktop app, for the terminals. A terminal therefore keeps working
while Julia is busy.

```text
databrowser-live --folder FOLDER [--idle-seconds 60]
```

The desktop app prints the address of its WebSocket, such as `ws://127.0.0.1:40123/<token>`, where
the token is a random text without which the desktop app refuses a connection. The Julia process
connects to it and sends the request `window.open` at the address `window/`, with the
fields of [`NativeWebViews.Options`](@ref): `folder` or `url`, `script`, `title`, `width`, `height` and `hidden`, and `mods`,
the folder of the project's mods, which the window serves at `/mods/`. The answer is
the number of the window, which its page also has as `window.nativeWebViews.window`. `window.picture` with the
fields `window`, `x`, `y`, `width` and `height` gives a picture of that part of the page, in pixels of the page, as the bytes of
a PNG file. `window.close` with the field `window` closes it. A read of `window/`
gives the numbers of the windows that are open, and its revision goes up each time a window opens
or closes, so the Julia process learns when the user closes its window.

The windows belong to the connection that opened them: when it closes, as when the Julia process
ends, they close. The desktop app ends once no connection and no window is left, or after
`--idle-seconds` if nothing connects; its terminal processes end with it. `FOLDER` keeps the output
of a terminal whose `terminal.start` names no folder for it. Without a display, the desktop app
serves the terminals and refuses `window.open`, so the web client in a browser can still use them.
"""
module DataBrowserLive

import NativeWebViews, TerminalServer
using NativeWebViews: Options, EVENTS, open_window, close_window, Area, take_picture, cancel, run_windows, run_task, print_line
using TerminalServer: Value, Connection, map_value, field, text, integer, start_server, stop_server

"""
    Windows

The windows that are open, by number, with the connection that opened each in `owners`, and
`changes`, the count of the windows that opened and closed, which is the revision of the address
`window/`. The requests of web clients open and close windows on the threads of the server, and closes by
the user arrive through `NativeWebViews.EVENTS`, so a lock guards them.
"""
mutable struct Windows
    const open::Vector{Int}
    const owners::Dict{Int,Connection}
    const lock::ReentrantLock
    changes::Int
    # False when the desktop app could not open windows, such as on Linux without a display.
    available::Bool
end

function TerminalServer.window_request(windows::Windows, connection::Connection, name::String, arguments::Value)::Value
    if name == "window.open"
        windows.available || error("this desktop app cannot open windows: it has no display")
        mods = text(field(arguments, "mods"))
        options = Options(; url=text(field(arguments, "url")), folder=text(field(arguments, "folder")),
                          folders=isempty(mods) ? Pair{String,String}[] : ["mods" => mods], script=text(field(arguments, "script")),
                          title=isempty(text(field(arguments, "title"))) ? "DataBrowser" : text(field(arguments, "title")),
                          width=integer(field(arguments, "width"), 1200), height=integer(field(arguments, "height"), 800),
                          hidden=integer(field(arguments, "hidden"), 0) == 1)
        isempty(options.url) == isempty(options.folder) && error("window.open needs a folder or a url")
        window = open_window(options)
        @lock windows.lock begin
            push!(windows.open, window)
            windows.owners[window] = connection
            windows.changes += 1
        end
        return Value(window)
    elseif name == "window.close"
        close_window(integer(field(arguments, "window"), 0))
        return Value()
    elseif name == "window.picture"
        side(name) = Float64(integer(field(arguments, name), 0))
        picture = take_picture(integer(field(arguments, "window"), 0), Area(side("x"), side("y"), side("width"), side("height")))
        ## The host that asks waits, so a system that never answers must not hold it for long.
        run_task(@noinline () -> (TerminalServer.Reseau.IOPoll.sleep(5.0); cancel(picture)))
        bytes = fetch(picture)
        isempty(bytes) && error("the system gave no picture of the window")
        return Value(bytes)
    end
    error("unknown request " * name)
end

# Whether a window is open.
busy(windows::Windows) = @lock windows.lock !isempty(windows.open)

# Close the windows that `connection` opened, such as those of a Julia process that ended.
function TerminalServer.connection_closed(windows::Windows, connection::Connection)
    owned = @lock windows.lock Int[window for (window, owner) in windows.owners if owner === connection]
    foreach(close_window, owned)
    return nothing
end

TerminalServer.window_revision(windows::Windows) = @lock windows.lock windows.changes

function TerminalServer.read_windows(windows::Windows)::Value
    @lock windows.lock begin
        count = length(windows.open)
        return map_value("kind" => Value("array"), "values" => Value(Value[Value(window) for window in windows.open]),
                         "json" => Value(false), "shape" => Value(Value[Value(count)]), "size" => Value(Value[Value(count)]),
                         "ranges" => Value(Value[Value(Value[Value(0), Value(count)])]), "revision" => Value(windows.changes))
    end
end

# Forget each window that closes, and tell the web clients that follow `window/`. The messages of the
# web clients need no answer.
function follow_windows(server::TerminalServer.Server{Windows})
    windows = server.windows
    while true
        event = take!(EVENTS)
        event.kind === :closed || continue
        @lock windows.lock begin
            filter!(!=(event.window), windows.open)
            delete!(windows.owners, event.window)
            windows.changes += 1
        end
        TerminalServer.notify(server, "window/")
    end
end

"""
    wait_until_closed(server, idle::Float64)

Return once a web client sent `server.stop`, once the last connection and the last window have closed,
or after `idle` seconds if nothing connected; then stop every terminal process.
"""
function wait_until_closed(server::TerminalServer.Server{Windows}, idle::Float64)
    started = time()
    connected = false
    while true
        ## Julia's own `sleep` waits on a timer of libuv, which only the main thread runs.
        TerminalServer.Reseau.IOPoll.sleep(0.2)
        open = (@lock server.lock !isempty(server.connections)) || busy(server.windows)
        connected |= open
        (server.stopping || (connected && !open) || (!connected && time() - started >= idle)) && break
    end
    ## The answer to `server.stop` leaves first.
    server.stopping && TerminalServer.Reseau.IOPoll.sleep(0.2)
    stop_server(server)
    return nothing
end

# Serve until the last connection and window have closed, then end the event loop of the windows, if
# they have one.
function serve(folder::String, idle::Float64, available::Bool)
    windows = Windows(Int[], Dict{Int,Connection}(), ReentrantLock(), 0, available)
    server, address = start_server(folder, windows)
    run_task(@noinline () -> follow_windows(server))
    print_line(1, address)
    wait_until_closed(server, idle)
    available && NativeWebViews.quit()
    return nothing
end

const USAGE = "usage: databrowser-live --folder FOLDER [--idle-seconds NUMBER]"

# The value that follows `name` in `args`, or "".
function argument(args::Vector{String}, name::String)::String
    for i in 1:length(args)-1
        args[i] == name && return args[i+1]
    end
    return ""
end

function (@main)(args::Vector{String})::Cint
    ## A terminal of the desktop app runs this program too, as the relay of a REPL.
    TerminalServer.relay_main(args) && return 0
    given = argument(args, "--folder")
    if isempty(given)
        print_line(2, USAGE)
        return 2
    end
    ## Ctrl+C in the terminal of the Julia process that started the desktop app reaches it too.
    TerminalServer.ignore_interrupts()
    idle = something(tryparse(Float64, argument(args, "--idle-seconds")), 60.0)
    mkpath(given)
    folder = realpath(given)
    opened = run_windows(@noinline () -> (run_task(@noinline () -> serve(folder, idle, true)); nothing); name="DataBrowser")
    ## Without windows, such as on a machine without a display, the desktop app still serves the
    ## terminals, for the web client in a browser.
    opened || serve(folder, idle, false)
    return 0
end

# Compile the program while the package precompiles, so that the desktop app, and the relay of each REPL,
# start in about a second also where Julia runs them from the source.
precompile(main, (Vector{String},))

end
