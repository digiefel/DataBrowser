"""
    TerminalServer

A small background program that runs terminal processes, such as a shell, and saves everything
they print. The page of DataBrowserLive and the Julia host can restart while the terminal
processes keep running, because the terminal server is the process that holds them.

```text
 pages (several at once)              terminal server                    terminal processes
+------------------------+ WebSocket +----------------------------+  PTY  +----------------+
| read output by position|<--------->| one PTY for each terminal  |<----->| sh, julia, ... |
| send input, resize     |           | output appended to disk    |       +----------------+
+------------------------+           +----------------------------+
                                        folder given with --folder
```

DataBrowser starts it for each project, with the folder `databrowser.terminals/<hash>` in the
folder of the project:

```text
julia -m TerminalServer --folder FOLDER [--idle-seconds 60]
```

The program prints the address of its WebSocket, such as `ws://127.0.0.1:40123`, on a line of
standard output. When a server of the same folder already runs, the program prints the address of
that server and ends, so DataBrowser starts the program each time it needs the server. The server
ends when it has had no running process and no page connected for `--idle-seconds`, 60 by default,
or when a page sends the request `server.stop`.

The server speaks the runtime interface of DataBrowser, as `docs/runtime-interface.md` describes
it. A terminal with the id `x` has four addresses:

| Address | Read | Write | Revision |
| --- | --- | --- | --- |
| `terminal/x/output` | the kept bytes of the positions `from` up to, but without, `to` | | the position after the last byte |
| `terminal/x/input` | | bytes, sent to the process as if typed | |
| `terminal/x/size` | the fields `rows` and `columns` | `{"rows","columns"}` resizes the PTY | the count of resizes |
| `terminal/x/status` | the field `state`, and `code` or `signal` after an exit | | goes up at each start and each exit |

A request names its terminal by the address `terminal/<id>`, where the id is any text without a
`/`: `terminal.start` starts it, `terminal.stop` stops it and deletes its output, `terminal.list`
at `terminal/` lists the terminals, and `server.stop` at `terminal/` ends the server.
"""
module TerminalServer

import HTTP
import MsgPack
import Reseau

include("output.jl")
@static if Sys.iswindows()
    include("conpty.jl")
else
    include("pty.jl")
end

"""
    Terminal

The settings and the state of one terminal. `starts` counts the processes that it started,
`exit` says how the last one ended, or is `nothing` while it runs, and `resizes` counts the
changes of size.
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
    const output::Output
    process::Union{PTYProcess,Nothing}
    # The input of the process, which a task of its own writes to the PTY, because a write waits
    # while the process reads nothing.
    # TODO: the queue has no limit, so it grows while a process reads nothing.
    input::Union{Channel{Vector{UInt8}},Nothing}
end

"""The revision of the status: each start and each exit adds one."""
status_revision(terminal::Terminal) = 2 * terminal.starts - (terminal.exit === nothing ? 1 : 0)

"""
    Client

One connected page: the WebSocket, the addresses that it follows by the number of its
subscription, and the answers that wait to be sent.
"""
struct Client
    subscriptions::Dict{UInt32,String}
    answers::Channel{Pair{UInt32,Vector{UInt8}}}
end

"""
    Server

Everything that the server holds. `lock` guards the terminals, their records and the clients.
"""
struct Server
    folder::String
    terminals::Dict{String,Terminal}
    clients::Vector{Client}
    lock::ReentrantLock
end

# Bytes that MessagePack writes as one binary field; a `Vector{UInt8}` alone becomes a list of numbers.
struct Binary
    bytes::Vector{UInt8}
end
MsgPack.msgpack_type(::Type{Binary}) = MsgPack.BinaryType()
MsgPack.to_msgpack(::MsgPack.BinaryType, binary::Binary) = binary.bytes

# Queue the answer `message` for the number `id` of `client`. A client that left takes nothing.
function answer!(client::Client, id::UInt32, message)
    isopen(client.answers) && put!(client.answers, id => MsgPack.pack(message))
    return nothing
end

"""
    notify(server::Server, address::String)

Send every client that follows `address` its new revision.
"""
function notify(server::Server, address::String)
    @lock server.lock for client in server.clients, (id, followed) in client.subscriptions
        followed == address && answer!(client, id, Dict("revision" => revision(server, address)))
    end
    return nothing
end

# The terminal of `address`, or `nothing` when the server holds no terminal with that id, and the
# part of the address after the id.
function find(server::Server, address::AbstractString)
    parts = split(address, '/'; limit=3)
    (length(parts) == 3 && parts[1] == "terminal") || error(address * " is not an address of a terminal")
    return get(server.terminals, parts[2], nothing), String(parts[3])
end

"""
    revision(server::Server, address::AbstractString) -> Int

The current revision of `address`, which is 0 for a terminal that the server does not hold.
"""
function revision(server::Server, address::AbstractString)::Int
    @lock server.lock begin
        terminal, part = find(server, address)
        part in ("output", "size", "status") || error(address * " has no revisions")
        terminal === nothing && return 0
        return part == "output" ? terminal.output.stop : part == "size" ? terminal.resizes : status_revision(terminal)
    end
end

# The value of `terminal/<id>/status`. A terminal that the server does not hold, because no page
# started it since the server started, is absent.
function status(terminal::Union{Terminal,Nothing})
    terminal === nothing && return Pair{String,Any}["state" => "absent"]
    exit = terminal.exit
    exit === nothing && return Pair{String,Any}["state" => "running"]
    exit.code === nothing && return Pair{String,Any}["state" => "exited", "signal" => exit.signal]
    return Pair{String,Any}["state" => "exited", "code" => exit.code]
end

# The fields of an answer whose value is a structure with the fields `fields`, as the Julia host
# writes a structure: each field with its name, its kind, a summary and its value.
structure(fields::Vector{Pair{String,Any}}) = Dict{String,Any}(
    "kind" => "structure",
    "fields" => [Dict{String,Any}("name" => name, "kind" => value isa String ? "text" : "scalar", "summary" => string(value), "value" => value)
                 for (name, value) in fields],
    "total" => length(fields))

# One terminal as `terminal.start` and `terminal.list` give it.
describe(terminal::Terminal) = Dict{String,Any}(
    "id" => terminal.id, "command" => terminal.command, "args" => terminal.args, "folder" => terminal.folder,
    "env" => terminal.env, "rows" => terminal.rows, "columns" => terminal.columns, "limit" => terminal.output.limit,
    "status" => Dict{String,Any}(status(terminal)))

"""
    launch(server::Server, terminal::Terminal)

Start a process for `terminal` on a new PTY, and save its output as it arrives.
"""
function launch(server::Server, terminal::Terminal)
    process = spawn(terminal.command, terminal.args, terminal.folder, terminal.env, terminal.rows, terminal.columns)
    master = Reseau.IOPoll.FD(Reseau.SocketOps.SocketFD(process.master); is_stream=true, zero_read_is_eof=true)
    Reseau.IOPoll.register!(master)
    input = Channel{Vector{UInt8}}(Inf)
    terminal.process, terminal.input = process, input
    terminal.starts += 1
    terminal.exit = nothing
    starts = terminal.starts
    ## The input ends when its queue closes, at the exit of the process, or when a write fails.
    errormonitor(Threads.@spawn try
        for bytes in input
            Reseau.IOPoll.write!(master, bytes)
        end
    catch
    end)
    ## One task for each process appends the output to disk, then waits for the exit. The status
    ## therefore changes to exited after the whole output is saved, which is when the last process
    ## that has the PTY open closes it.
    errormonitor(Threads.@spawn begin
        bytes = Vector{UInt8}(undef, 64 << 10)
        while true
            count = try
                Reseau.IOPoll.read!(master, bytes)
            catch
                ## Linux gives the error EIO once the process side of the PTY closes.
                0
            end
            count == 0 && break
            @lock server.lock append!(terminal.output, view(bytes, 1:count))
            notify(server, "terminal/" * terminal.id * "/output")
        end
        exit = wait_exit(process)
        close(master)
        @lock server.lock begin
            ## A terminal that started another process since then keeps the state of that one.
            terminal.starts == starts || return
            terminal.exit = exit
            terminal.process = nothing
            close(input)
            terminal.input = nothing
        end
        notify(server, "terminal/" * terminal.id * "/status")
    end)
    ## A page that subscribed before the terminal started learns that it has values now.
    for part in ("status", "size", "output")
        notify(server, "terminal/" * terminal.id * "/" * part)
    end
    return nothing
end

# A setting of `terminal.start`: the text or number under `name`, or `default` when it is left out or empty.
setting(arguments, name, default::String) = (value = get(arguments, name, nothing); value isa AbstractString && !isempty(value) ? String(value) : default)
setting(arguments, name, default::Int) = (value = get(arguments, name, nothing); value isa Integer ? Int(value) : default)

"""
    start(server::Server, id::String, arguments) -> Dict

Answer `terminal.start`: the terminal `id` runs after this request. A terminal that runs stays as
it is, so that a page that restarts finds its process again. A new terminal, or one whose process
has exited, takes the settings of the request.
"""
function start(server::Server, id::String, arguments)
    @lock server.lock begin
        old = get(server.terminals, id, nothing)
        old !== nothing && old.exit === nothing && old.process !== nothing && return describe(old)
        command = setting(arguments, "command", get(ENV, "SHELL", "sh"))
        args = String[String(argument) for argument in something(get(arguments, "args", nothing), String[])]
        folder = setting(arguments, "folder", pwd())
        env = Dict{String,String}(String(key) => String(value) for (key, value) in something(get(arguments, "env", nothing), Dict{String,String}()))
        rows, columns = setting(arguments, "rows", 24), setting(arguments, "columns", 80)
        limit = setting(arguments, "limit", 1 << 30)
        terminal = if old === nothing
            Terminal(id, command, args, folder, env, rows, columns, 0, nothing, 0,
                     Output(joinpath(server.folder, id * ".output"), limit), nothing, nothing)
        else
            old.command, old.args, old.folder, old.env, old.rows, old.columns = command, args, folder, env, rows, columns
            old.output.limit = limit
            old
        end
        server.terminals[id] = terminal
        try
            launch(server, terminal)
        catch
            ## A new terminal whose command cannot start is not kept.
            old === nothing && remove(server, id)
            rethrow()
        end
        return describe(terminal)
    end
end

"""
    remove(server::Server, id::String)

Stop the process of the terminal `id`, forget the terminal and delete its output.
"""
# TODO: delete output that no terminal uses any more. After the server starts again, it holds no
# terminal, so closing a window before its terminal starts again leaves the output on disk for ever.
function remove(server::Server, id::String)
    @lock server.lock begin
        terminal = pop!(server.terminals, id, nothing)
        terminal === nothing && error("no such terminal")
        terminal.process === nothing || hang_up(terminal.process)
        remove!(terminal.output)
    end
    notify(server, "terminal/" * id * "/status")
    return nothing
end

# Read the value at `address`, as the answer of a read gives it.
function read_value(server::Server, address::String, part)
    @lock server.lock begin
        terminal, name = find(server, address)
        if terminal !== nothing && name == "output"
            ## The bytes are read while the server is locked, so that the revision, the first
            ## position kept and the bytes belong together.
            output = terminal.output
            range = something(get(part, "range", nothing), Any[])
            from = clamp(length(range) >= 1 && range[1] !== nothing ? Int(range[1]) : 0, output.start, output.stop)
            bytes = read(output, from, length(range) >= 2 && range[2] !== nothing ? Int(range[2]) : typemax(Int))
            return Dict{String,Any}("kind" => "bytes", "revision" => output.stop, "range" => [from, from + length(bytes)],
                                    "total" => output.stop, "start" => output.start, "bytes" => Binary(bytes))
        elseif terminal !== nothing && name == "size"
            return merge!(structure(Pair{String,Any}["rows" => terminal.rows, "columns" => terminal.columns]), Dict{String,Any}("revision" => terminal.resizes))
        elseif name == "status"
            return merge!(structure(status(terminal)), Dict{String,Any}("revision" => terminal === nothing ? 0 : status_revision(terminal)))
        end
        error(address * " cannot be read")
    end
end

# Write `value` to `address`: bytes to an input, or a size.
function write_value(server::Server, address::String, value)
    terminal, name = @lock server.lock find(server, address)
    terminal === nothing && error(address * " has no terminal")
    if name == "input"
        input = terminal.input
        input === nothing && error("the process has exited")
        put!(input, value isa AbstractString ? Vector{UInt8}(value) : Vector{UInt8}(value))
    elseif name == "size"
        @lock server.lock begin
            terminal.rows, terminal.columns = Int(value["rows"]), Int(value["columns"])
            terminal.resizes += 1
            terminal.process === nothing || resize(terminal.process, terminal.rows, terminal.columns)
        end
        notify(server, "terminal/" * terminal.id * "/size")
    else
        error(address * " cannot be written")
    end
    return nothing
end

# Do what `name` asks at `address`, and give the result.
function request(server::Server, address::String, name::String, arguments)
    id = startswith(address, "terminal/") ? chopprefix(address, "terminal/") : ""
    named = !isempty(id) && !occursin('/', id)
    if name == "terminal.start"
        named || error("the address names no terminal")
        return start(server, String(id), arguments)
    elseif name == "terminal.stop"
        named || error("the address names no terminal")
        return remove(server, String(id))
    elseif name == "terminal.list"
        return @lock server.lock [describe(terminal) for terminal in values(server.terminals)]
    elseif name == "server.stop"
        return nothing
    end
    error("unknown request " * name)
end

# The size of the parts in which an answer travels.
const PART = 1 << 20

# Send each answer of `answers` to `socket`, in parts that take turns, until `answers` closes.
function send_answers(socket, answers::Channel{Pair{UInt32,Vector{UInt8}}})
    turns = Tuple{UInt32,Vector{UInt8},Int}[]
    while true
        if isempty(turns)
            id, bytes = take!(answers)
            push!(turns, (id, bytes, 0))
        end
        while isready(answers)
            id, bytes = take!(answers)
            push!(turns, (id, bytes, 0))
        end
        id, bytes, sent = popfirst!(turns)
        stop = min(length(bytes), sent + PART)
        part = Vector{UInt8}(undef, 5 + stop - sent)
        part[1:4] = reinterpret(UInt8, [htol(id)])
        part[5] = stop == length(bytes)
        copyto!(part, 6, bytes, sent + 1, stop - sent)
        HTTP.WebSockets.send(socket, part)
        stop < length(bytes) && push!(turns, (id, bytes, stop))
    end
end

"""
    serve(server::Server, socket)

Answer the messages of one page until it disconnects.
"""
function serve(server::Server, socket)
    client = Client(Dict{UInt32,String}(), Channel{Pair{UInt32,Vector{UInt8}}}(Inf))
    @lock server.lock push!(server.clients, client)
    sending = Threads.@spawn try
        send_answers(socket, client.answers)
    catch
        ## The page left, or the connection ended.
    end
    try
        for bytes in socket
            message = MsgPack.unpack(bytes)
            op, address = get(message, "op", ""), String(get(message, "address", ""))
            id = UInt32(get(message, "id", 0))
            stop = false
            try
                if op == "subscribe"
                    @lock server.lock client.subscriptions[id] = address
                    answer!(client, id, Dict("revision" => revision(server, address)))
                elseif op == "unsubscribe"
                    @lock server.lock delete!(client.subscriptions, id)
                elseif op == "read"
                    answer!(client, id, read_value(server, address, something(get(message, "part", nothing), Dict{String,Any}())))
                elseif op == "write"
                    write_value(server, address, message["value"])
                elseif op == "request"
                    name = String(message["name"])
                    answer!(client, id, Dict("result" => request(server, address, name, something(get(message, "arguments", nothing), Dict{String,Any}()))))
                    stop = name == "server.stop"
                else
                    error("unknown op " * string(op))
                end
            catch error
                answer!(client, id, Dict("op" => "error", "message" => sprint(showerror, error)))
            end
            ## The server ends after the answer, so that the page does not ask again.
            if stop
                close(client.answers)
                wait(sending)
                stop_server(server)
            end
        end
    catch
        ## The connection ended.
    finally
        @lock server.lock filter!(!=(client), server.clients)
        close(client.answers)
    end
    return nothing
end

# The file that holds the port of the server of a folder.
port_file(folder::String) = joinpath(folder, "server.port")

# The address of the server of `folder` that runs, or `nothing`.
function running(folder::String)::Union{String,Nothing}
    text = isfile(port_file(folder)) ? strip(read(port_file(folder), String)) : ""
    port = tryparse(Int, text)
    port === nothing && return nothing
    try
        HTTP.WebSockets.open(socket -> nothing, "ws://127.0.0.1:" * string(port))
        return "ws://127.0.0.1:" * string(port)
    catch
        return nothing
    end
end

"""
    stop_server(server::Server)

Stop every process and end the program. The output of each terminal stays in the folder.
"""
function stop_server(server::Server)
    @lock server.lock for terminal in values(server.terminals)
        terminal.process === nothing || hang_up(terminal.process)
    end
    rm(port_file(server.folder); force=true)
    exit(0)
end

# The origins of the pages that may connect: the window of NativeWebViews, a page of a server on
# this machine, and a client that is no page, which sends no origin. A page of any other site that
# the user visits in a browser could otherwise type into the terminals.
function trusted(origin::Union{AbstractString,Nothing})::Bool
    origin === nothing && return true
    origin in ("nativewebviews://localhost", "https://nativewebviews.localhost") && return true
    return occursin(r"^https?://(localhost|127\.0\.0\.1|\[::1\])(:\d+)?$", origin)
end

const USAGE = "usage: julia -m TerminalServer --folder FOLDER [--idle-seconds NUMBER]"

function (@main)(args::Vector{String})::Cint
    setting(name) = (index = findfirst(==(name), args); index === nothing || index == length(args) ? nothing : args[index+1])
    folder = setting("--folder")
    if folder === nothing
        println(stderr, USAGE)
        return 2
    end
    idle = something(tryparse(Float64, something(setting("--idle-seconds"), "60")), 60.0)
    mkpath(folder)
    folder = realpath(folder)
    address = running(folder)
    if address !== nothing
        println(address)
        return 0
    end
    @static if !Sys.iswindows()
        ## Leave the session of the process that started the server, so that the server outlives it.
        ccall(:setsid, Cint, ())
    end
    server = Server(folder, Dict{String,Terminal}(), Client[], ReentrantLock())
    websocket = HTTP.WebSockets.listen!(socket -> serve(server, socket), "127.0.0.1", 0; check_origin=(_, origin) -> trusted(origin))
    port = last(split(HTTP.WebSockets.server_addr(websocket), ':'))
    write(port_file(folder), port)
    println("ws://127.0.0.1:" * port)
    flush(stdout)
    ## End once no process has run and no page has been connected for the idle time.
    busy_at = time()
    while true
        sleep(0.5)
        busy = @lock server.lock !isempty(server.clients) || any(terminal -> terminal.process !== nothing, values(server.terminals))
        if busy
            busy_at = time()
        elseif time() - busy_at >= idle
            stop_server(server)
        end
    end
end

end
