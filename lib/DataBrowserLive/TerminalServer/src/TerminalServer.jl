"""
    TerminalServer

A small program that runs terminal processes, such as a shell, and keeps their screens. The page of
DataBrowserLive and the Julia host can restart while the terminal processes keep running, because
the terminal server is the process that holds them.

```text
 pages (several at once)              terminal server                    terminal processes
+------------------------+ WebSocket +----------------------------+  PTY  +----------------+
| read screen and output |<--------->| one PTY for each terminal  |<----->| sh, julia, ... |
| send input, resize     |           | an emulator for each, with |       +----------------+
+------------------------+           | its snapshot saved to disk |
                                     +----------------------------+
                                        folder given with --folder
```

On Windows, a pseudo console of Windows (ConPTY) takes the place of each PTY, and a terminal runs
PowerShell when its request names no command. Alone, the server runs as a program, with a folder for
the output:

```text
julia -m TerminalServer --folder FOLDER [--idle-seconds 60]
```

The program prints the address of its WebSocket, such as `ws://127.0.0.1:40123/<token>`, on a
line of standard output. The *token* is a random text that the server makes when it starts, and it
refuses a client whose address lacks it: every program of the computer reaches the port, but only
the programs that the address is given to can use the terminals. When a server of the same folder already runs, the program prints the address of
that server and ends, so DataBrowser starts the program each time it needs the server. The server
ends when it has had no running process and no page connected for `--idle-seconds`, 60 by default,
or when a page sends the request `server.stop`.

The server speaks the runtime interface of DataBrowser, as `docs/runtime-interface.md` describes
it. A terminal with the id `x` has four addresses:

| Address | Read | Write | Revision |
| --- | --- | --- | --- |
| `terminal/x/output` | the kept bytes of the positions `from` up to, but without, `to` | | the position after the last byte |
| `terminal/x/screen` | the snapshot of the emulator, and the position of the output where it ends | | the position after the last byte |
| `terminal/x/text` | the screen and the scrollback as text without colors | | |
| `terminal/x/input` | | bytes, sent to the process as if typed | |
| `terminal/x/size` | the fields `rows` and `columns` | `{"rows","columns"}` resizes the PTY | the count of resizes |
| `terminal/x/status` | the field `state`, and `code` or `signal` after an exit | | goes up at each start and each exit |

Each terminal has an emulator, libghostty-vt through the package LibGhostty, which reads the output
and answers the questions of the process. The server saves the emulator's snapshot to the output
folder of the terminal every 2 seconds after the terminal printed, at an exit and when the server
stops. A server that starts again restores a terminal from its snapshot, in the state `ended`,
without a process.

A request names its terminal by the address `terminal/<id>`, where the id is any text without a
`/`: `terminal.start` starts it, `terminal.open` restores it or starts it, `terminal.stop` stops it
and deletes its output and snapshot, `terminal.list`
at `terminal/` lists the terminals, and `server.stop` at `terminal/` ends the server.

The process of a terminal can also be the relay of a REPL that runs in the Julia host, as `relay.jl`
describes. `terminal.attach` starts such a terminal for the REPL of the terminal emulator where Julia
started: the server passes the keys and the text between that emulator and the terminal, as
`pty_unix.jl` describes, so both show the REPL. `terminal.detach` gives the emulator back to Julia.

A program that also opens windows, such as DataBrowserLive, runs the server inside itself with
[`start_server`](@ref) and answers the requests at the address `window/` with its own methods of
[`window_request`](@ref).
"""
module TerminalServer

import HTTP
import LibGhostty
import Reseau
using RuntimeTransport: new_token, allowed, send_in_parts
using Reseau: TCP

include("msgpack.jl")
include("output.jl")
include("pty.jl")

const WS = HTTP.WebSockets

# `juliac --trim` compiles only the code that it sees called, and it does not follow a function
# through `Task`, so the body of a task would be missing from a trimmed program. A call to the
# body that never runs shows the compiler the call.
const SEE_CALL = Ref(false)

"""
    run_task(body) -> Task

Run the function `body`, which takes no argument, in a task of its own, on any thread of the
default thread pool, as `Threads.@spawn` does. In a program that also has windows, the main
thread runs the windows' event loop and never runs a task, so the tasks of the server need
another thread.
"""
function run_task(body::F)::Task where {F}
    SEE_CALL[] && body()
    task = Task(body)
    task.sticky = false
    Threads._spawn_set_thrpool(task, :default)
    schedule(task)
    return task
end

include("relay.jl")

"""
    Terminal

The settings and the state of one terminal. `starts` counts the processes that it started,
`exit` says how the last one ended, or is `nothing` while it runs or before the first start, and
`resizes` counts the changes of size. `sizes` holds the position of the output at which each size
starts, with its rows and columns, from the oldest that the kept output needs. `input` holds the bytes that wait for the process to read
them. `current` is the folder that the process was last seen in, or "" before the server knows it.
`attached` is the outer terminal that shows the terminal too, after `terminal.attach`, or `nothing`.

`emulator` reads all the output, as the page does, and so always holds the screen and the
scrollback of the terminal. The server saves it as a snapshot, and `saved` is the position of the
output when it saved the last one.
"""
mutable struct Terminal
    const id::String
    command::String
    args::Vector{String}
    folder::String
    env::Dict{String,String}
    rows::Int
    columns::Int
    starts::Int
    exit::Union{Exit,Nothing}
    resizes::Int
    const sizes::Vector{Tuple{Int,Int,Int}}
    const output::Output
    process::Union{TerminalProcess,Nothing}
    # TODO: the queue has no limit, so it grows while a process reads nothing.
    input::Channel{Vector{UInt8}}
    current::String
    emulator::LibGhostty.Terminal
    saved::Int
    attached::Union{Attached,Nothing}
end

"""The bytes of scrollback that the emulator of a terminal keeps, as the page's emulator does."""
const SCROLLBACK = 16 << 20

# The file in the output folder of a terminal that keeps the snapshot of its emulator.
snapshot_file(terminal::Terminal) = joinpath(terminal.output.folder, "snapshot")

# Save the snapshot of the emulator of `terminal` when it read output since the last one. The
# server holds its lock. The file is written whole under another name, then renamed, so that a
# crash leaves the old snapshot or the new one.
function save_snapshot(terminal::Terminal)
    (terminal.saved == terminal.output.stop || terminal.output.removed) && return nothing
    file = snapshot_file(terminal)
    write(file * ".new", LibGhostty.snapshot(terminal.emulator))
    mv(file * ".new", file; force=true)
    terminal.saved = terminal.output.stop
    return nothing
end

# The file in the output folder of a terminal that keeps the folder its process was last seen in,
# so that the terminal starts there again in a later session.
current_file(terminal::Terminal) = joinpath(terminal.output.folder, "folder")

# Note that the process of `terminal` is in `folder`, and save it when it changed.
function moved!(terminal::Terminal, folder::String)
    (isempty(folder) || folder == terminal.current || terminal.output.removed) && return nothing
    terminal.current = folder
    write(current_file(terminal), folder)
    return nothing
end

# The folder of a URL `file://host/path` that a shell sends in an OSC 7 sequence at each prompt, and
# that the emulator keeps, or "". The path is in percent-encoding.
function url_folder(url::String)::String
    startswith(url, "file://") || return ""
    start = findnext('/', url, 8)
    start === nothing && return ""
    path = percent_decoded(codeunits(url[start:end]))
    ## A Windows path arrives as /C:/Users/....
    @static if Sys.iswindows()
        length(path) >= 3 && path[3] == ':' && (path = replace(path[2:end], '/' => '\\'))
    end
    return path
end

function percent_decoded(bytes::AbstractVector{UInt8})::String
    decoded = UInt8[]
    i = 1
    while i <= length(bytes)
        if bytes[i] == UInt8('%') && i + 2 <= length(bytes)
            value = tryparse(UInt8, String(bytes[i+1:i+2]); base=16)
            if value !== nothing
                push!(decoded, value)
                i += 3
                continue
            end
        end
        push!(decoded, bytes[i])
        i += 1
    end
    return String(decoded)
end


"""
The revision of the status: 1 for a terminal that the server restored and has not started, 2n
while its n-th process runs, and 2n + 1 after that process exited.
"""
status_revision(terminal::Terminal) = terminal.starts == 0 ? 1 : 2 * terminal.starts + (terminal.process === nothing ? 1 : 0)

"""
    Connection

One page: the addresses that it follows by the number of its subscription, and the answers that
wait to be sent.
"""
struct Connection
    subscriptions::Dict{UInt32,String}
    answers::Channel{Pair{UInt32,Vector{UInt8}}}
end

"""
    NoWindows

The windows of a terminal server that has none. A program that opens windows, such as
DataBrowserLive, gives the server its own type instead, with methods of [`window_request`](@ref)
and [`busy`](@ref).
"""
struct NoWindows end

"""
    window_request(windows, connection::Connection, name::String, arguments::Value) -> Value

Answer the request `name` that `connection` sent at the address `window/`, such as `window.open`,
and give its result.
"""
window_request(::NoWindows, ::Connection, name::String, arguments::Value)::Value = error("unknown request " * name)

"""
    connection_closed(windows, connection::Connection)

Called when `connection` has closed, so that `windows` can close the windows that it opened.
"""
connection_closed(::NoWindows, ::Connection) = nothing

"""
    busy(windows) -> Bool

Whether `windows` keeps the server running: true while a window is open.
"""
busy(::NoWindows) = false

"""
    window_revision(windows) -> Int

The revision of the address `window/`, which goes up each time a window opens or closes.
"""
window_revision(::NoWindows) = 0

"""
    read_windows(windows) -> Value

The value of the address `window/`: the array of the numbers of the windows that are open, as a
read answer of the kind `array` gives it.
"""
read_windows(::NoWindows)::Value = error("window/ cannot be read")

"""
    Server{W}

Everything that the server holds. `lock` guards the terminals and the connections, which the
tasks of the pages and of the processes share. `windows`, of type `W`, answers the requests at
`window/`.
"""
mutable struct Server{W}
    const folder::String
    const terminals::Dict{String,Terminal}
    const connections::Vector{Connection}
    const lock::ReentrantLock
    const windows::W
    const token::String
    stopping::Bool
end

# Queue the answer `message` for the number `id` of `connection`. A page that left takes nothing.
function answer!(connection::Connection, id::UInt32, message::Value)
    isopen(connection.answers) && put!(connection.answers, id => pack(message))
    return nothing
end

error_value(message::String) = map_value("op" => Value("error"), "message" => Value(message))

"""
    notify(server::Server, address::String)

Send every page that follows `address` its new revision.
"""
function notify(server::Server, address::String)
    @lock server.lock for connection in server.connections, (id, followed) in connection.subscriptions
        followed == address && answer!(connection, id, map_value("revision" => Value(revision(server, address))))
    end
    return nothing
end

# The id of the terminal of `address`, and the part of the address after the id.
function split_address(address::String)::Tuple{String,String}
    parts = split(address, '/'; limit=3)
    (length(parts) == 3 && parts[1] == "terminal") || error(address * " is not an address of a terminal")
    return String(parts[2]), String(parts[3])
end

"""
    revision(server::Server, address::String) -> Int

The current revision of `address`, which is 0 for a terminal that the server does not hold.
"""
function revision(server::Server, address::String)::Int
    address == "window/" && return window_revision(server.windows)
    @lock server.lock begin
        id, part = split_address(address)
        part in ("output", "size", "status") || error(address * " has no revisions")
        terminal = get(server.terminals, id, nothing)
        terminal === nothing && return 0
        return part == "output" ? terminal.output.stop : part == "size" ? terminal.resizes : status_revision(terminal)
    end
end

# The fields of `terminal/<id>/status`. A terminal that the server does not hold, because no page
# started it since the server started, is absent.
function status(terminal::Union{Terminal,Nothing})::Vector{Pair{String,Value}}
    terminal === nothing && return ["state" => Value("absent")]
    terminal.starts == 0 && return ["state" => Value("ended")]
    exit = terminal.exit
    exit === nothing && return ["state" => Value("running")]
    signal = exit.signal
    signal === nothing || return ["state" => Value("exited"), "signal" => Value(signal)]
    return ["state" => Value("exited"), "code" => Value(something(exit.code, -1))]
end

# A read answer whose value is a structure with the fields `fields`, as the Julia host writes a
# structure: each field with its name, its kind, a summary and its value.
function structure(fields::Vector{Pair{String,Value}}, revision::Int)::Value
    described = Value[map_value("name" => Value(name), "kind" => Value(value.kind === :text ? "text" : "scalar"),
                                "summary" => Value(value.kind === :text ? text(value) : string(value.number)), "value" => value)
                      for (name, value) in fields]
    return map_value("kind" => Value("structure"), "fields" => Value(described), "total" => Value(length(fields)), "revision" => Value(revision))
end

# One terminal as `terminal.start` and `terminal.list` give it.
describe(terminal::Terminal) = map_value(
    "id" => Value(terminal.id), "command" => Value(terminal.command), "args" => Value(terminal.args),
    "folder" => Value(terminal.folder),
    "env" => map_value([key => Value(value) for (key, value) in terminal.env]),
    "rows" => Value(terminal.rows), "columns" => Value(terminal.columns), "limit" => Value(terminal.output.limit),
    "status" => map_value(status(terminal)))

"""
    launch(server::Server, terminal::Terminal)

Start a process for `terminal` on a new PTY, and save its output as it arrives.
"""
launch(server::Server, terminal::Terminal) =
    run!(server, terminal, spawn(terminal.command, terminal.args, terminal.folder, terminal.env, terminal.rows, terminal.columns))

# Run `process` as the process of `terminal`: pass it the input, and keep its output.
function run!(server::Server, terminal::Terminal, process::TerminalProcess)
    input = Channel{Vector{UInt8}}(Inf)
    terminal.process, terminal.input = process, input
    terminal.starts += 1
    terminal.exit = nothing
    run_task(@noinline () -> send_input(process, input))
    run_task(@noinline () -> save_output(server, terminal, process, input, terminal.starts))
    ## A page that subscribed before the terminal started learns that it has values now.
    for part in ("status", "size", "output")
        notify(server, "terminal/" * terminal.id * "/" * part)
    end
    return nothing
end

# Add `bytes` to the output of `terminal`, which its emulator reads too. The server holds its lock.
function show_output(terminal::Terminal, bytes::AbstractVector{UInt8})
    append!(terminal.output, bytes)
    write(terminal.emulator, bytes)
    return nothing
end

# Write the bytes of `input` to the PTY until `input` closes, at the exit of the process, or a
# write fails.
function send_input(process::TerminalProcess, input::Channel{Vector{UInt8}})
    try
        while true
            write_input(process, take!(input))
        end
    catch
    end
    return nothing
end

# Append the output of `process` to disk, then wait for its exit. The status therefore changes to
# exited after the whole output is saved, which is when the last process that has the PTY open
# closes it.
function save_output(server::Server, terminal::Terminal, process::TerminalProcess, input::Channel{Vector{UInt8}}, starts::Int)
    bytes = Vector{UInt8}(undef, 64 << 10)
    reported = ""
    while true
        count = read_output!(process, bytes)
        count == 0 && break
        answer = @lock server.lock begin
            show_output(terminal, view(bytes, 1:count))
            ## The folder of the last OSC 7 sequence, when the shell reported a new one.
            url = LibGhostty.folder(terminal.emulator)
            if url != reported
                reported = url
                moved!(terminal, url_folder(url))
            end
            LibGhostty.responses!(terminal.emulator)
        end
        ## The emulator answers the questions of the program, such as the place of the cursor. An
        ## outer terminal answers them itself.
        attached = terminal.attached
        if attached !== nothing
            forward(attached, view(bytes, 1:count))
            @lock server.lock attached.written += count
        end
        isempty(answer) || !isopen(input) || attached !== nothing || put!(input, answer)
        notify(server, "terminal/" * terminal.id * "/output")
    end
    exit = exited(process)
    while exit === nothing
        ## Julia's own `sleep` waits on a timer of libuv, Julia's event loop, which only the main
        ## thread runs. Reseau's poller has a thread of its own, so its `sleep` ends on time while
        ## the main thread runs the event loop of windows.
        Reseau.IOPoll.sleep(0.05)
        exit = exited(process)
    end
    close_terminal(process)
    @lock server.lock begin
        ## A terminal that started another process since then keeps the state of that one. A
        ## server that stops ended the process itself: a page that saw the exit would close the
        ## window and stop the terminal, which deletes its snapshot.
        (terminal.starts == starts && !server.stopping) || return nothing
        terminal.exit, terminal.process = exit, nothing
        close(input)
        attached = terminal.attached
        attached === nothing || detach(attached)
        save_snapshot(terminal)
    end
    notify(server, "terminal/" * terminal.id * "/status")
    return nothing
end

# A setting of `terminal.start`: the text or number under `name`, or `default` when it is left out or empty.
setting(arguments::Value, name::String, default::String) = (value = field(arguments, name); value.kind === :text && !isempty(value.bytes) ? text(value) : default)
setting(arguments::Value, name::String, default::Int) = integer(field(arguments, name), default)

"""
    hold(server::Server, id::String, arguments::Value) -> (Terminal, Bool)

Find or make the terminal `id` with the settings of the request, without starting a process. The
server holds its lock. A terminal that runs stays as it is. A new terminal with a snapshot from an
earlier session gets its screen back; the result then also says `true`.
"""
function hold(server::Server, id::String, arguments::Value)::Tuple{Terminal,Bool}
    old = get(server.terminals, id, nothing)
    old !== nothing && old.process !== nothing && return old, false
    command = setting(arguments, "command", "")
    args = String[text(argument) for argument in field(arguments, "args").items]
    if isempty(command)
        command, args = default_shell(), default_arguments()
    end
    folder = setting(arguments, "folder", pwd())
    variables = field(arguments, "env")
    env = Dict{String,String}(key => text(value) for (key, value) in zip(variables.keys, variables.items))
    rows, columns = setting(arguments, "rows", 24), setting(arguments, "columns", 80)
    limit = setting(arguments, "limit", 1 << 30)
    if old !== nothing
        old.command, old.args, old.folder, old.env = command, args, folder, env
        old.output.limit = limit
        return old, false
    end
    ## The output goes to the folder that the request names, where a later session finds the
    ## snapshot of the screen and the folder that the process was last in.
    outputs = setting(arguments, "outputs", server.folder)
    output = Output(joinpath(outputs, id * ".output"), limit)
    snapshot = joinpath(output.folder, "snapshot")
    saved = joinpath(output.folder, "folder")
    current = isfile(saved) ? read(saved, String) : ""
    isdir(current) && (folder = current)
    restored = false
    emulator = if isfile(snapshot)
        try
            restored = true
            LibGhostty.restore(read(snapshot); scrollback_bytes=SCROLLBACK)
        catch
            ## A snapshot of another version of libghostty-vt may not load.
            restored = false
            LibGhostty.Terminal(columns, rows; scrollback_bytes=SCROLLBACK)
        end
    else
        LibGhostty.Terminal(columns, rows; scrollback_bytes=SCROLLBACK)
    end
    if restored
        columns, rows = size(emulator)
        ## The page reads the screen from the snapshot, so the old output is of no use.
        clear!(output)
    end
    terminal = Terminal(id, command, args, folder, env, rows, columns, 0, nothing, 0, [(0, rows, columns)],
                        output, nothing, Channel{Vector{UInt8}}(0), current, emulator, restored ? 0 : -1, nothing)
    server.terminals[id] = terminal
    return terminal, restored
end

"""
    start(server::Server, id::String, arguments::Value; restore::Bool = false) -> Value

Answer `terminal.start`: the terminal `id` runs after this request. A terminal that runs stays as
it is, so that a page that restarts finds its process again. A new terminal, or one whose process
has exited, takes the settings of the request.

Answer `terminal.open` with `restore`: a terminal whose screen the server restored from an
earlier session stays without a process, in the state `ended`, until `terminal.start`.
"""
function start(server::Server, id::String, arguments::Value; restore::Bool=false)::Value
    @lock server.lock begin
        known = haskey(server.terminals, id)
        ## The REPL that an outer terminal shows starts with `terminal.attach` alone.
        known && server.terminals[id].attached !== nothing && return describe(server.terminals[id])
        terminal, restored = hold(server, id, arguments)
        ## A terminal that the server held before without ever starting it has a restored screen.
        restored |= known && terminal.starts == 0
        if terminal.process === nothing && !(restore && restored)
            restored && terminal.starts == 0 && show_output(terminal, codeunits(BELOW_OLD_SCREEN))
            try
                launch(server, terminal)
            catch
                ## A new terminal whose command cannot start is not kept.
                known || restored || (delete!(server.terminals, id); close(terminal.emulator))
                rethrow()
            end
        end
        notify(server, "terminal/" * id * "/status")
        return describe(terminal)
    end
end

# What a process that starts on a restored screen prints below it: the old screen's program, such as
# vim, leaves the alternate screen and resets the modes and colors, then a new line starts.
const BELOW_OLD_SCREEN = "\e[?1047l\e[!p\e[0m\r\n"

"""
    remove(server::Server, id::String)

Stop the process of the terminal `id`, forget the terminal and delete its output.
"""
# TODO: delete output that no terminal uses any more. After the server starts again, it holds no
# terminal, so closing a window before its terminal starts again leaves the output on disk for ever.
function remove(server::Server, id::String)
    @lock server.lock begin
        terminal = get(server.terminals, id, nothing)
        terminal === nothing && error("no such terminal")
        terminal.attached === nothing || terminal.process === nothing ||
            error("the terminal of the main REPL ends with Julia")
        delete!(server.terminals, id)
        process = terminal.process
        process === nothing || hang_up(process)
        remove!(terminal.output)
        close(terminal.emulator)
    end
    notify(server, "terminal/" * id * "/status")
    return nothing
end

# Read the value at `address`, as the answer of a read gives it.
function read_value(server::Server, address::String, part::Value)::Value
    address == "window/" && return read_windows(server.windows)
    @lock server.lock begin
        id, name = split_address(address)
        terminal = get(server.terminals, id, nothing)
        if terminal !== nothing && name == "output"
            ## The bytes are read while the server is locked, so that the revision, the first
            ## position kept and the bytes belong together.
            output = terminal.output
            range = field(part, "range").items
            from = clamp(isempty(range) ? 0 : integer(range[1], 0), output.start, output.stop)
            ## One answer holds bytes of one size, so that a page changes its size where the terminal did.
            at = something(findlast(size -> size[1] <= from, terminal.sizes), 1)
            _, rows, columns = terminal.sizes[at]
            to = at < length(terminal.sizes) ? terminal.sizes[at+1][1] : typemax(Int)
            ## More follows when the answer ends where the size changes, even at the end of the output.
            bytes = read(output, from, min(to, length(range) < 2 ? typemax(Int) : integer(range[2], typemax(Int))))
            return map_value("kind" => Value("bytes"), "revision" => Value(output.stop), "range" => Value(Value[Value(from), Value(from + length(bytes))]),
                             "total" => Value(output.stop), "start" => Value(output.start), "rows" => Value(rows), "columns" => Value(columns), "resized" => Value(from + length(bytes) == to), "bytes" => Value(bytes))
        elseif terminal !== nothing && name == "screen"
            ## The snapshot and the position of the output where it ends belong together.
            return map_value("kind" => Value("snapshot"), "revision" => Value(terminal.output.stop),
                             "position" => Value(terminal.output.stop), "bytes" => Value(LibGhostty.snapshot(terminal.emulator)))
        elseif terminal !== nothing && name == "text"
            return map_value("kind" => Value("text"), "revision" => Value(terminal.output.stop), "text" => Value(LibGhostty.text(terminal.emulator)))
        elseif terminal !== nothing && name == "size"
            return structure(["rows" => Value(terminal.rows), "columns" => Value(terminal.columns)], terminal.resizes)
        elseif name == "status"
            return structure(status(terminal), terminal === nothing ? 0 : status_revision(terminal))
        end
        error(address * " cannot be read")
    end
end

# Note that the output of `terminal` has its new size from here on. The server holds its lock.
function sized!(terminal::Terminal)
    sizes, output = terminal.sizes, terminal.output
    last(sizes)[1] == output.stop && pop!(sizes)
    push!(sizes, (output.stop, terminal.rows, terminal.columns))
    ## The sizes of output that was dropped go, except the one of the first byte kept.
    while length(sizes) > 1 && sizes[2][1] <= output.start
        popfirst!(sizes)
    end
    return nothing
end

# Give the process of `terminal` the keys `bytes`.
function type!(terminal::Terminal, bytes::Vector{UInt8})
    input = terminal.input
    isopen(input) || error("the process has exited")
    isempty(bytes) || put!(input, bytes)
    return nothing
end

# Give `terminal` the size `rows` by `columns`.
function resize(server::Server, terminal::Terminal, rows::Int, columns::Int)
    @lock server.lock begin
        (rows, columns) == (terminal.rows, terminal.columns) && return nothing
        terminal.rows, terminal.columns = rows, columns
        terminal.resizes += 1
        sized!(terminal)
        LibGhostty.resize(terminal.emulator, terminal.columns, terminal.rows)
        process = terminal.process
        process === nothing || resize(process, terminal.rows, terminal.columns)
    end
    notify(server, "terminal/" * terminal.id * "/size")
    notify(server, "terminal/" * terminal.id * "/output")
    return nothing
end

"""
    attach(server::Server, id::String, arguments::Value) -> Value

Answer `terminal.attach`: start the terminal `id` with the settings of `terminal.start`, and show it
also in the outer terminal of the program `pid`, at the path `terminal`, or in its console on Windows.
The terminal takes the size of the outer terminal. A terminal saved in an earlier session gets its old
screen back, and the process prints below it.
"""
function attach(server::Server, id::String, arguments::Value)::Value
    return @lock server.lock begin
        old = get(server.terminals, id, nothing)
        (old === nothing || old.process === nothing) || error("the terminal " * id * " runs")
        terminal, restored = hold(server, id, arguments)
        attached = attach(setting(arguments, "terminal", ""), setting(arguments, "pid", 0))
        try
            restored && terminal.starts == 0 && show_output(terminal, codeunits(BELOW_OLD_SCREEN))
            resize(server, terminal, terminal_size(attached)...)
            forward(attached, codeunits(REPORT_FOCUS))
            terminal.attached = attached
            launch(server, terminal)
        catch
            detach(attached)
            terminal.attached = nothing
            rethrow()
        end
        run_task(@noinline () -> pass_keys(server, terminal, attached))
        run_task(@noinline () -> follow_size(server, terminal, attached))
        describe(terminal)
    end
end

# Give the process of `terminal` the keys of its outer terminal, until it is detached. The outer
# terminal takes the size when it gets the keyboard focus or a key, and keeps it after it loses the
# focus, until a page takes it.
function pass_keys(server::Server, terminal::Terminal, attached::Attached)
    bytes = Vector{UInt8}(undef, 64 << 10)
    while true
        count = read_keys!(attached, bytes)
        count == 0 && return nothing
        keys = String(bytes[1:count])
        attached.in_use = !endswith(keys, UNFOCUSED)
        attached.in_use && resize(server, terminal, terminal_size(attached)...)
        keys = replace(keys, FOCUSED => "", UNFOCUSED => "")
        isempty(keys) && continue
        try
            type!(terminal, Vector{UInt8}(codeunits(keys)))
        catch
            return nothing
        end
    end
end

# Give `terminal` the size of its outer terminal when a person changes it while using it.
function follow_size(server::Server, terminal::Terminal, attached::Attached)
    while !attached.detached
        Reseau.IOPoll.sleep(0.2)
        attached.in_use && !attached.detached && resize(server, terminal, terminal_size(attached)...)
    end
    return nothing
end

"""
    detach(server::Server, id::String)

Answer `terminal.detach`: give the outer terminal of the terminal `id` back to its program. This
happens once the process of the terminal, which the program ended before, has printed everything.
"""
function detach(server::Server, id::String)
    terminal = @lock server.lock get(server.terminals, id, nothing)
    attached = terminal === nothing ? nothing : terminal.attached
    (terminal === nothing || attached === nothing) && error("no outer terminal shows the terminal " * id)
    for _ in 1:200
        attached.detached && break
        Reseau.IOPoll.sleep(0.01)
    end
    @lock server.lock begin
        detach(attached)
        process = terminal.process
        process === nothing || hang_up(process)
    end
    return nothing
end

# Write `value` to `address`: bytes to an input, or a size.
function write_value(server::Server, address::String, value::Value)
    id, name = split_address(address)
    terminal = @lock server.lock get(server.terminals, id, nothing)
    terminal === nothing && error(address * " has no terminal")
    if name == "input"
        type!(terminal, copy(value.bytes))
    elseif name == "size"
        ## A page takes the size from the outer terminal.
        attached = terminal.attached
        attached === nothing || (attached.in_use = false)
        resize(server, terminal, integer(field(value, "rows"), terminal.rows), integer(field(value, "columns"), terminal.columns))
    else
        error(address * " cannot be written")
    end
    return nothing
end

# Do what `name` asks at `address` for `connection`, and give the result.
function request(server::Server, connection::Connection, address::String, name::String, arguments::Value)::Value
    id = startswith(address, "terminal/") ? String(chopprefix(address, "terminal/")) : ""
    named = !isempty(id) && !occursin('/', id)
    if name == "terminal.start"
        named || error("the address names no terminal")
        return start(server, id, arguments)
    elseif name == "terminal.open"
        named || error("the address names no terminal")
        return start(server, id, arguments; restore=true)
    elseif name == "terminal.stop"
        named || error("the address names no terminal")
        ## The snapshots of a server that stops stay for the next session.
        server.stopping && error("the server stops")
        remove(server, id)
        return Value()
    elseif name == "terminal.attach"
        named || error("the address names no terminal")
        return attach(server, id, arguments)
    elseif name == "terminal.detach"
        named || error("the address names no terminal")
        detach(server, id)
        return Value()
    elseif name == "terminal.list"
        return @lock server.lock Value(Value[describe(terminal) for terminal in values(server.terminals)])
    elseif name == "server.stop"
        server.stopping = true
        return Value()
    elseif address == "window/"
        result = window_request(server.windows, connection, name, arguments)
        notify(server, "window/")
        return result
    end
    error("unknown request " * name)
end

# The text of an error for a page.
describe_error(error) = error isa ErrorException ? error.msg : error isa SystemError ? error.prefix : "the message failed"

"""
    handle(server::Server, connection::Connection, bytes::Vector{UInt8})

Do what the message `bytes` of a page asks, and queue its answer.
"""
function handle(server::Server, connection::Connection, bytes::Vector{UInt8})
    message = try
        unpack(bytes)
    catch
        return nothing
    end
    op, address = text(field(message, "op")), text(field(message, "address"))
    id = UInt32(integer(field(message, "id"), 0))
    try
        if op == "subscribe"
            @lock server.lock connection.subscriptions[id] = address
            answer!(connection, id, map_value("revision" => Value(revision(server, address))))
        elseif op == "unsubscribe"
            @lock server.lock delete!(connection.subscriptions, id)
        elseif op == "read"
            answer!(connection, id, read_value(server, address, field(message, "part")))
        elseif op == "write"
            write_value(server, address, field(message, "value"))
            ## A write with a number waits for this answer, or for the error.
            id == 0 || answer!(connection, id, map_value())
        elseif op == "request"
            result = request(server, connection, address, text(field(message, "name")), field(message, "arguments"))
            answer!(connection, id, map_value("result" => result))
        else
            error("unknown op " * op)
        end
    catch error
        answer!(connection, id, error_value(describe_error(error)))
    end
    return nothing
end

# The path of an HTTP request, from its first line, such as `GET /<token> HTTP/1.1`, or "".
function request_path(request::String)::String
    words = split(first(split(request, "\r\n")), ' ')
    return length(words) >= 2 ? String(words[2]) : ""
end

# The value of the header `name` of an HTTP request, or "".
function header(request::String, name::String)::String
    for line in split(request, "\r\n")
        colon = findfirst(':', line)
        colon === nothing && continue
        lowercase(strip(line[1:colon-1])) == name && return String(strip(line[colon+1:end]))
    end
    return ""
end

# Send each answer of `connection` to `socket`, in parts that take turns, until its queue closes.
function send_answers(socket::TCP.Conn, websocket::WS.WSConn, connection::Connection)
    try
        send_in_parts(connection.answers) do part
            WS.ws_send_frame!(websocket, 0x02, part)
            write(socket, WS.ws_get_outgoing_data!(websocket))
        end
    catch
        ## The page left.
    end
    return nothing
end

"""
    serve(server::Server, socket::TCP.Conn)

Open the WebSocket that a page asks for on `socket`, then answer its messages until it leaves.
"""
function serve(server::Server, socket::TCP.Conn)
    connection = Connection(Dict{UInt32,String}(), Channel{Pair{UInt32,Vector{UInt8}}}(Inf))
    try
        ## The HTTP request that opens the WebSocket ends with an empty line.
        received = UInt8[]
        stop = nothing
        while stop === nothing
            append!(received, readavailable(socket))
            stop = findfirst(codeunits("\r\n\r\n"), received)
            (stop === nothing && eof(socket)) && return nothing
        end
        request = String(received[1:last(stop)])
        key = header(request, "sec-websocket-key")
        if isempty(key) || !allowed(request_path(request), header(request, "origin"), server.token)
            write(socket, "HTTP/1.1 403 Forbidden\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            return nothing
        end
        write(socket, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: " *
                      WS.ws_compute_accept_key(key) * "\r\n\r\n")
        websocket = WS.WSConn(; is_client=false)
        @lock server.lock push!(server.connections, connection)
        run_task(@noinline () -> send_answers(socket, websocket, connection))
        rest = received[last(stop)+1:end]
        message = UInt8[]
        while websocket.is_open
            bytes = isempty(rest) ? readavailable(socket) : rest
            rest = UInt8[]
            isempty(bytes) && eof(socket) && break
            for frame in WS.ws_on_incoming_data!(websocket, bytes)
                frame.opcode in (0x00, 0x01, 0x02) || continue
                append!(message, frame.payload)
                frame.fin || continue
                handle(server, connection, message)
                message = UInt8[]
            end
            ## A pong, or the answer to a close, waits in the WebSocket.
            outgoing = WS.ws_get_outgoing_data!(websocket)
            isempty(outgoing) || write(socket, outgoing)
        end
    catch
        ## The page left.
    finally
        @lock server.lock filter!(other -> other !== connection, server.connections)
        connection_closed(server.windows, connection)
        close(connection.answers)
        close(socket)
    end
    return nothing
end

# Accept the pages that connect to `listener`, each in a task of its own.
function accept_pages(server::Server, listener::TCP.Listener)
    while true
        socket = TCP.accept(listener)
        run_task(@noinline () -> serve(server, socket))
    end
end

# The file that holds the address of the server of a folder, with its token. Only the user who
# started the server may read it.
address_file(folder::String) = joinpath(folder, "server.address")

# The address of the server of `folder` that runs, or "".
function running(folder::String)::String
    address = isfile(address_file(folder)) ? String(strip(read(address_file(folder), String))) : ""
    found = match(r"^ws://127\.0\.0\.1:(\d+)/[0-9a-f]+$", address)
    found === nothing && return ""
    try
        close(TCP.connect(TCP.loopback_addr(parse(Int, found.captures[1]))))
        return address
    catch
        return ""
    end
end

# Every 2 seconds, ask the operating system for the folder of the process of each running terminal,
# so that a terminal starts in its last folder in a later session even when its shell sends no
# OSC 7, and save the snapshots of the terminals.
function follow_folders(server::Server)
    while !server.stopping
        Reseau.IOPoll.sleep(2.0)
        update_folders(server)
    end
    return nothing
end

# Note the folder of each process, and save the snapshot of each terminal that printed since the
# last one.
function update_folders(server::Server)
    @lock server.lock for terminal in values(server.terminals)
        process = terminal.process
        process === nothing || moved!(terminal, current_folder(process))
        save_snapshot(terminal)
    end
    return nothing
end

"""
    stop_server(server::Server)

Save the snapshot of each terminal, then stop every process. The snapshots stay in the folder.
"""
function stop_server(server::Server)
    server.stopping = true
    update_folders(server)
    @lock server.lock for terminal in values(server.terminals)
        process = terminal.process
        attached = terminal.attached
        ## The program of an outer terminal goes on there.
        attached === nothing || detach(attached)
        process === nothing || hang_up(process)
    end
    rm(address_file(server.folder); force=true)
    return nothing
end

"""
    start_server(folder::String, windows) -> (Server, String)

Start the server of `folder` on a free port of this machine, with a new token, and accept pages in a
task. Return the server and its address, such as `ws://127.0.0.1:40123/<token>`, which the server
also writes into the file `server.address` of the folder, readable only by the user.
"""
function start_server(folder::String, windows::W)::Tuple{Server{W},String} where {W}
    listener = TCP.listen(TCP.loopback_addr(0))
    bound = TCP.addr(listener)
    bound isa TCP.SocketAddrV4 || error("the server listens on no address")
    token = new_token()
    address = "ws://127.0.0.1:" * string(Int(bound.port)) * "/" * token
    ## The file is empty while its permissions change, so no other user reads the token.
    touch(address_file(folder))
    chmod(address_file(folder), 0o600)
    write(address_file(folder), address)
    server = Server(folder, Dict{String,Terminal}(), Connection[], ReentrantLock(), windows, token, false)
    run_task(@noinline () -> accept_pages(server, listener))
    run_task(@noinline () -> follow_folders(server))
    return server, address
end

"""
    wait_until_idle(server::Server, idle::Float64)

Return once a page sent `server.stop`, or once no process has run, no page has been connected and no
window has been open for `idle` seconds; then stop every process.
"""
function wait_until_idle(server::Server, idle::Float64)
    busy_at = time()
    while true
        ## Julia's own `sleep` waits on a timer of libuv, which only the main thread runs.
        Reseau.IOPoll.sleep(0.2)
        working = @lock server.lock !isempty(server.connections) || any(terminal -> terminal.process !== nothing, values(server.terminals))
        (working || busy(server.windows)) && (busy_at = time())
        ## The server ends after the answer to `server.stop`, so that the page does not ask again.
        if server.stopping || time() - busy_at >= idle
            Reseau.IOPoll.sleep(0.2)
            stop_server(server)
            return nothing
        end
    end
end

"""
    detach_from_parent()

Leave the session of the process that started this one, so that this process outlives it.
"""
detach_from_parent() = (@static Sys.iswindows() ? nothing : ccall(:setsid, Cint, ()); nothing)

"""
    relay_main(args::Vector{String}) -> Bool

Do the work of a relay if `args` ask for it, and say whether they did. `--repl` joins the terminal of
this process to the REPL at the address that the variable `DATABROWSER_REPL` holds. The variable
`DATABROWSER_REPL_PROCESS` holds the number of the Julia process if Ctrl+C interrupts all of it, and
`DATABROWSER_PROGRAM` then the command of this program, which Windows needs for that. The address is a secret, which other users of the computer could read in an argument. `--interrupt`, with
the number of a process, sends Ctrl+C to the console of that process, on Windows.
"""
function relay_main(args::Vector{String})::Bool
    interrupted = tryparse(Int, argument(args, "--interrupt"))
    if interrupted !== nothing
        interrupt_console(interrupted)
        return true
    end
    "--repl" in args || return false
    run_relay(get(ENV, "DATABROWSER_REPL", ""), something(tryparse(Int, get(ENV, "DATABROWSER_REPL_PROCESS", "")), 0))
    return true
end

const USAGE = "usage: julia -m TerminalServer --folder FOLDER [--idle-seconds NUMBER]"

# The value that follows `name` in `args`, or "".
function argument(args::Vector{String}, name::String)::String
    for i in 1:length(args)-1
        args[i] == name && return args[i+1]
    end
    return ""
end

function (@main)(args::Vector{String})::Cint
    relay_main(args) && return 0
    folder = argument(args, "--folder")
    if isempty(folder)
        println(Core.stderr, USAGE)
        return 2
    end
    ignore_interrupts()
    idle = something(tryparse(Float64, argument(args, "--idle-seconds")), 60.0)
    mkpath(folder)
    folder = realpath(folder)
    address = running(folder)
    if !isempty(address)
        println(Core.stdout, address)
        return 0
    end
    detach_from_parent()
    server, address = start_server(folder, NoWindows())
    println(Core.stdout, address)
    wait_until_idle(server, idle)
    return 0
end

# Compile the program while the package precompiles, so that the desktop app, and the relay of each REPL,
# start in about a second also where Julia runs them from the source.
precompile(main, (Vector{String},))

end
