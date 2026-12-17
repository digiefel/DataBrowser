"""
    DataBrowserLive

The program that holds the windows of DataBrowserLive and the terminals that they show. One runs on
each machine, started by the first Julia host that opens a window, and it ends a minute after its
last window closed and its last terminal process ended.

```text
 Julia host (your session)                 DataBrowserLive (this program)
+---------------------------+  WebSocket  +-----------------------------------------+
| workspace, views, REPL    |<------------+ main thread: event loop of the windows  |
| serves the page's reads   |  (page)     | other thread: terminals, WebSocket      |
| asks for window.open ---- +------------>+   window/   open a window              |
+---------------------------+             |   terminal/ shells on PTYs, output kept |
                                          +-----------------------------------------+
```

The page in each window opens two WebSockets: one to the host that opened the window, for the
workspace, and one to this program, for the terminals. A terminal therefore keeps working while the
host is busy, and its shell keeps running when the host ends; the next window finds it again.

```text
databrowser-live --folder FOLDER [--idle-seconds 60]
```

The program prints the address of its WebSocket, such as `ws://127.0.0.1:40123`. When the program
already runs for `FOLDER`, it prints the address of the one that runs and ends, so a host starts the
program each time it opens a window. The host then sends the request `window.open` at the address
`window/`, with the fields of [`NativeWebViews.Options`](@ref): `folder` or `url`, `script` and
`title`. The answer is the number of the window. `window.close` with the field `window` closes it.
A read of `window/` gives the numbers of the windows that are open, and its revision goes up each
time a window opens or closes, so the host learns when the user closes its window.
`FOLDER` keeps the output of the terminals. Without a display, the program serves the terminals and
refuses `window.open`, so a page in a browser can still use them.
"""
module DataBrowserLive

import NativeWebViews, TerminalServer
using NativeWebViews: Options, EVENTS, open_window, close_window, run_windows, run_task, print_line
using TerminalServer: Value, map_value, field, text, integer, start_server, wait_until_idle, running, detach_from_parent

"""
    Windows

The windows that are open, by number, and `changes`, the count of the windows that opened and
closed, which is the revision of the address `window/`. The requests of pages open and close
windows on the threads of the server, and closes by the user arrive through `NativeWebViews.EVENTS`,
so a lock guards them.
"""
mutable struct Windows
    const open::Vector{Int}
    const lock::ReentrantLock
    changes::Int
    # False when the program could not open windows, such as on Linux without a display.
    available::Bool
end

function TerminalServer.window_request(windows::Windows, name::String, arguments::Value)::Value
    if name == "window.open"
        windows.available || error("this program cannot open windows: it has no display")
        options = Options(; url=text(field(arguments, "url")), folder=text(field(arguments, "folder")),
                          script=text(field(arguments, "script")),
                          title=isempty(text(field(arguments, "title"))) ? "DataBrowser" : text(field(arguments, "title")))
        isempty(options.url) == isempty(options.folder) && error("window.open needs a folder or a url")
        window = open_window(options)
        @lock windows.lock begin
            push!(windows.open, window)
            windows.changes += 1
        end
        return Value(window)
    elseif name == "window.close"
        close_window(integer(field(arguments, "window"), 0))
        return Value()
    end
    error("unknown request " * name)
end

TerminalServer.busy(windows::Windows) = @lock windows.lock !isempty(windows.open)

TerminalServer.window_revision(windows::Windows) = @lock windows.lock windows.changes

function TerminalServer.read_windows(windows::Windows)::Value
    @lock windows.lock begin
        count = length(windows.open)
        return map_value("kind" => Value("array"), "values" => Value(Value[Value(window) for window in windows.open]),
                         "json" => Value(false), "shape" => Value(Value[Value(count)]), "size" => Value(Value[Value(count)]),
                         "ranges" => Value(Value[Value(Value[Value(0), Value(count)])]), "revision" => Value(windows.changes))
    end
end

# Forget each window that closes, and tell the pages that follow `window/`. The messages of the
# pages need no answer.
function follow_windows(server::TerminalServer.Server{Windows})
    windows = server.windows
    while true
        event = take!(EVENTS)
        event.kind === :closed || continue
        @lock windows.lock begin
            filter!(!=(event.window), windows.open)
            windows.changes += 1
        end
        TerminalServer.notify(server, "window/")
    end
end

# Serve until the program is idle, then end the event loop of the windows, if they have one.
function serve(folder::String, idle::Float64, available::Bool)
    windows = Windows(Int[], ReentrantLock(), 0, available)
    server, port = start_server(folder, windows)
    run_task(@noinline () -> follow_windows(server))
    print_line(1, "ws://127.0.0.1:" * string(port))
    wait_until_idle(server, idle)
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
    given = argument(args, "--folder")
    if isempty(given)
        print_line(2, USAGE)
        return 2
    end
    idle = something(tryparse(Float64, argument(args, "--idle-seconds")), 60.0)
    mkpath(given)
    folder = realpath(given)
    address = running(folder)
    if !isempty(address)
        print_line(1, address)
        return 0
    end
    detach_from_parent()
    opened = run_windows(@noinline () -> (run_task(@noinline () -> serve(folder, idle, true)); nothing); name="DataBrowser")
    ## Without windows, such as on a machine without a display, the program still serves the
    ## terminals, for a page in a browser.
    opened || serve(folder, idle, false)
    return 0
end

end
