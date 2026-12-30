# A *REPL of the host* is the Julia REPL, with its help, package and shell modes, running in the
# process that serves the workspace and evaluating in `Main`, where the script that opened the
# workspace defined `workspace`. The command `repl.new` of a client opens one in a window as
# `repl/<id>`. The desktop app DataBrowserLive gives it the terminal `terminal/<id>`, with its screen
# and scrollback, as it gives one to the REPL of the terminal where Julia started (`SharedREPL.jl`).
# The process in that terminal is a *relay*, a small process that passes the keys and the text along:
#
#     each window ──keys──▶ ┌─────────────┐            ┌───────┐ ──keys──▶
#     each window ◀──text── │ desktop app │ ══ PTY ══ │ relay │ ◀──text── the REPL <id>, in Julia
#                           └─────────────┘            └───────┘
#
# So Julia itself opens no terminal, which it could not do for several REPLs on Windows: a process
# there can use one terminal only. `relay.jl` of TerminalServer describes the relay and its messages.
#
# The host answers two requests at `repl/<id>`: `repl.start` starts the REPL, and `repl.stop` stops it
# at its next prompt. Each REPL evaluates on a thread of its own, so the REPLs run side by side. Julia
# can stop code on another thread only while it waits, as in `sleep` or `readline`. Printing stops the code
# too, since the stream of the REPL throws the interrupt itself. So at Ctrl+C the evaluation stops at its
# next wait or print, and code that does neither, such as a long computation, runs to its end.
#
# The value of an input shows in the REPL that ran it, and so does what the input prints or gives to
# `display`, also from the tasks and the processes that it starts:
#
#     an input in the REPL `a`                      ──▶ the window of `a`
#     an input in the REPL `b`                      ──▶ the window of `b`
#     an input in the terminal where Julia started  ──▶ that terminal
#     any other code, such as `process` in a scan   ──▶ that terminal
#
# A program that an input runs, such as `vim` in the shell mode, gets the terminal of its REPL, and the
# relay leaves the keys to it until it ends.
#
# TODO: what a C library prints itself, without `stdout` of Julia, goes to the REPL of the terminal where
# Julia started, since the process has one standard output.
# TODO: `exit()` ends the process that serves the workspace.
# TODO: Ctrl+C stops an evaluation only when it waits or prints, and not a loop that computes, reads files or
# calls `yield`.
# TODO: Ctrl+C does not stop a command of the package mode, which Julia runs in the frontend.
# TODO: a program that an input leaves running, as with `run(command; wait=false)`, gets no keys.
# TODO: the code of an agent gets no keys, so `readline` in it waits until someone stops the code.

import HTTP
import REPL
import Logging
using Base.ScopedValues: ScopedValue, @with
using RuntimeTransport: new_token
import DataBrowserCore: request

# The output that the desktop app keeps for a REPL; beyond it, the oldest half goes.
const REPL_LIMIT = 64 << 20

# How many bytes of what the code of an agent prints stay, at the beginning and at the end.
const PRINTED_KEPT = 1 << 20

"""
    Relay

The connection of a REPL to its relay. `repl` is the *frontend*, the part of Julia's REPL that reads the
keys and draws the prompt, `backend` the part that evaluates its inputs, and `evaluating` the task that does so.
The frontend reads
the pipe `keys` and prints into `text`. In the REPL of the terminal where Julia started, it prints into
the pipe `output` instead, which also takes what C libraries print. `size` holds the rows and columns of
the terminal, and `raw` whether the relay sends each key as it comes, as the prompt needs, or whole lines.
`process` is the number of the relay's process and `path` that of its terminal on macOS and Linux, which are
known once `connected` is notified. The relay answers `granted` when a program can have the terminal,
`programs` holds the programs that have it, and `interrupt` stops the evaluation after Ctrl+C.
`interrupting` is true while a Ctrl+C waits to do so.
While an agent runs code (`AgentInterface.jl`), `printed` also takes what the code prints, and
`typed` holds the keys that the user types meanwhile, which the frontend gets once the code ends.
"""
mutable struct Relay
    const id::String
    const token::String
    const keys::Pipe
    const text::Base.BufferStream
    const lock::ReentrantLock
    const connected::Base.Event
    const granted::Base.Event
    const ended::Base.Event
    const programs::Vector{Base.Process}
    repl::Union{Nothing,REPL.LineEditREPL}
    backend::Union{Nothing,REPL.REPLBackend}
    evaluating::Union{Nothing,Task}
    interrupt::Any
    const interrupting::Threads.Atomic{Bool}
    socket::Union{Nothing,HTTP.WebSockets.WebSocket}
    size::Tuple{Int,Int}
    raw::Bool
    process::Int
    path::String
    output::Union{Nothing,Base.OS_HANDLE}
    printed::Union{Nothing,Vector{UInt8}}
    typed::Union{Nothing,Vector{UInt8}}
end
function Relay(id::String, size::Tuple{Int,Int})
    keys = Base.link_pipe!(Pipe(); reader_supports_async=true, writer_supports_async=true)
    return Relay(id, new_token(), keys, Base.BufferStream(), ReentrantLock(), Base.Event(), Base.Event(true), Base.Event(),
        Base.Process[], nothing, nothing, nothing, () -> nothing, Threads.Atomic{Bool}(false), nothing, size, false, 0, "", nothing, nothing, nothing)
end

# Send the relay a message: the letter `kind`, then `bytes`. The messages arrive in the order in which
# they are sent, after what the frontend and C libraries printed before, so a program starts below the
# text that Julia printed.
function tell(relay::Relay, kind::Char, bytes::AbstractVector{UInt8}=UInt8[])
    locked(relay) do
        send_text(relay)
        send_message(relay, kind, bytes)
    end
    return nothing
end
tell(relay::Relay) = locked(() -> send_text(relay), relay)
# Call `f` while the current task holds the lock of `relay`. Ctrl+C waits until `f` ends: code that it stopped before
# would keep the lock, and the REPL would wait for it forever.
locked(f, relay::Relay) = Base.disable_sigint(() -> @lock relay.lock f())
function send_message(relay::Relay, kind::Char, bytes::AbstractVector{UInt8})
    relay.socket === nothing && return
    try
        HTTP.WebSockets.send(relay.socket, pushfirst!(Vector{UInt8}(bytes), UInt8(kind)))
    catch
        ## The relay ended, which `join_relay` notices.
    end
    return
end

# Send the relay what C libraries and the frontend printed. The caller holds the lock of `relay`.
function send_text(relay::Relay)
    relay.output === nothing || send_text(relay, take_printed(relay.output))
    bytesavailable(relay.text) == 0 || send_text(relay, readavailable(relay.text))
    return
end
function send_text(relay::Relay, text::Vector{UInt8})
    isempty(text) && return
    ## The frontend starts each prompt with the escape sequence that turns bracketed paste on. The frontend
    ## of the REPL that ran before DataBrowser was loaded shows in no other way that it needs single keys,
    ## since Julia runs its loop with the functions of that time.
    if !relay.raw && findfirst(b"\e[?2004h", text) !== nothing
        relay.raw = true
        send_message(relay, 'r', UInt8[])
    end
    send_message(relay, 'o', text)
    return
end

# Send what the frontend prints until `relay` ends. One task runs on an interactive thread, so that the prompt
# answers while the other threads compute, and one on another thread, so that the text shows
# while the REPL of the terminal computes on the interactive thread.
send_text_as_it_comes(relay::Relay) = foreach((:interactive, :default)) do pool
    errormonitor(Threads.@spawn pool Base.disable_sigint(() -> while !eof(relay.text)
        tell(relay)
    end))
end

# Whether the relay sends each key as it comes, or whole lines.
function set_raw!(relay::Relay, raw::Bool)
    locked(relay) do
        ## The text printed before may hold the start of a prompt, which sets `raw`.
        send_text(relay)
        relay.raw == raw && return
        relay.raw = raw
        send_message(relay, raw ? 'r' : 'l', UInt8[])
    end
    return
end

# Let `repl` read and print through `relay`. The frontend that ran before DataBrowser was loaded knows the
# types of Julia only, so these streams have such types. The REPL of the terminal where Julia started prints into the
# pipe of the C libraries, since Ctrl+C can stop its code in the middle of a write: `relay.text` would stay locked, and
# the REPL would wait for it forever.
function use_relay!(repl::REPL.LineEditREPL, relay::Relay)
    relay.repl = repl
    repl.t.in_stream = relay.keys.out
    text = relay.output === nothing ? relay.text : PRINTED[]
    repl.t.out_stream = repl.t.err_stream = IOContext(text, :color => true, :displaysize => relay.size)
    return
end

# The standard stream of the inputs of a REPL, which gives its keys and prints its text, with colors and with the
# size of the terminal. Printing sends the text itself, on the thread that prints, so that text shows at once even
# when a long computation follows it.
struct RelayStream <: IO
    relay::Relay
end
function Base.unsafe_write(stream::RelayStream, bytes::Ptr{UInt8}, count::UInt)
    count == 0 || show_printed(stream.relay, unsafe_wrap(Vector{UInt8}, bytes, count))
    stop_if_interrupted(stream.relay)
    return Int(count)
end
Base.write(stream::RelayStream, byte::UInt8) = (show_printed(stream.relay, [byte]); stop_if_interrupted(stream.relay); 1)
function show_printed(relay::Relay, bytes::Vector{UInt8})
    keep_printed(relay, bytes)
    return tell(relay, 'o', bytes)
end
# Add `bytes` to what the code of an agent printed, if such code runs. The middle of a long text goes, so that code
# which prints without end does not fill the memory.
function keep_printed(relay::Relay, bytes)
    locked(relay) do
        printed = @something relay.printed return
        append!(printed, bytes)
        length(printed) > 4PRINTED_KEPT && deleteat!(printed, PRINTED_KEPT+1:length(printed)-PRINTED_KEPT)
    end
    return
end
Base.isopen(stream::RelayStream) = stream.relay.socket !== nothing
Base.iswritable(stream::RelayStream) = isopen(stream)
Base.isreadable(stream::RelayStream) = isreadable(stream.relay.keys.out)
Base.close(::RelayStream) = nothing
Base.flush(::RelayStream) = nothing
Base.eof(stream::RelayStream) = eof(stream.relay.keys.out)
Base.read(stream::RelayStream, ::Type{UInt8}) = read(stream.relay.keys.out, UInt8)
Base.peek(stream::RelayStream, ::Type{UInt8}) = peek(stream.relay.keys.out, UInt8)
Base.readavailable(stream::RelayStream) = readavailable(stream.relay.keys.out)
Base.bytesavailable(stream::RelayStream) = bytesavailable(stream.relay.keys.out)
Base.wait_readnb(stream::RelayStream, count::Int) = Base.wait_readnb(stream.relay.keys.out, count)
Base.start_reading(stream::RelayStream) = Base.start_reading(stream.relay.keys.out)
Base.stop_reading(stream::RelayStream) = Base.stop_reading(stream.relay.keys.out)
Base.displaysize(stream::RelayStream) = stream.relay.size
Base.get(::RelayStream, key::Symbol, default) = key === :color ? true : default
Base.haskey(::RelayStream, key::Symbol) = key === :color
Base.getindex(::RelayStream, key::Symbol) = key === :color ? true : throw(KeyError(key))
Base.in(pair::Pair, ::RelayStream) = pair == (:color => true)

# Stop the evaluation of the REPL of `relay` when a Ctrl+C waits to do so and the current task evaluates.
# A loop that prints seldom waits otherwise.
function stop_if_interrupted(relay::Relay)
    relay.evaluating === current_task() && relay.backend.in_eval && Threads.atomic_xchg!(relay.interrupting, false) && (DataBrowserCore.trace("throw $(relay.id)"); throw(InterruptException()))
    return
end

# The WebSocket where the relays of this process connect, and those that the host waits for or has, by
# the token of their address.
const RELAY_SERVER = Ref{Union{Nothing,HTTP.WebSockets.Server}}(nothing)
const RELAYS = Dict{String,Relay}()
const RELAYS_LOCK = ReentrantLock()

# The address where `relay` connects.
function relay_address(relay::Relay)::String
    server = @lock RELAYS_LOCK begin
        RELAYS[relay.token] = relay
        if RELAY_SERVER[] === nothing
            known(request, origin) = origin === nothing && haskey(RELAYS, chopprefix(request.target, "/"))
            RELAY_SERVER[] = HTTP.WebSockets.listen!(socket -> wait(errormonitor(Threads.@spawn :interactive Base.disable_sigint(() -> join_relay(socket)))), "127.0.0.1", 0; check_origin=known)
        end
        RELAY_SERVER[]
    end
    return "ws://" * HTTP.WebSockets.server_addr(server) * "/" * relay.token
end

# Pass the keys of the relay at `socket` to its REPL until the relay ends. The interactive thread does it, so that
# the prompt answers while the other threads compute.
function join_relay(socket)
    relay = @lock RELAYS_LOCK get(RELAYS, chopprefix(something(socket.handshake_request).target, "/"), nothing)
    relay === nothing && return nothing
    try
        while true
            message = HTTP.WebSockets.receive(socket)
            isempty(message) && continue
            kind, bytes = Char(message[1]), message[2:end]
            if kind == 'k'
                @lock relay.lock relay.typed === nothing ? write(relay.keys.in, bytes) : append!(relay.typed, bytes)
            elseif kind == 'c'
                relay.interrupt()
            elseif kind == 'p'
                notify(relay.granted)
            elseif kind == 'h'
                process, path = split(String(bytes), '\n')
                relay.process, relay.path = parse(Int, process), path
                @lock relay.lock relay.socket = socket
                send_text_as_it_comes(relay)
                notify(relay.connected)
            end
        end
    catch error
        error isa Union{HTTP.WebSockets.WebSocketError,Base.IOError,EOFError,SystemError} || rethrow()
    finally
        @lock RELAYS_LOCK delete!(RELAYS, relay.token)
        @lock relay.lock relay.socket = nothing
        ## A REPL without a terminal ends at its next prompt.
        close(relay.keys.in)
        close(relay.text)
        foreach(notify, (relay.connected, relay.granted, relay.ended))
    end
    return nothing
end

# Start `relay` in its terminal of the desktop app with the request `name`, `terminal.start` or
# `terminal.attach`, and wait until it connects.
function start_relay!(app, relay::Relay, name::String, arguments::Dict{String,Any}; variables...)
    program = desktop_command()
    environment = Dict{String,String}("DATABROWSER_REPL" => relay_address(relay))
    foreach(((key, value),) -> environment[String(key)] = value, variables)
    arguments = merge(Dict{String,Any}("command" => program.exec[1], "args" => [program.exec[2:end]; "--repl"], "env" => environment,
        "limit" => REPL_LIMIT), arguments)
    try
        ## The process of the REPL that had this terminal before ends a moment after its connection. Until then the
        ## desktop app leaves the terminal as it is, and gives the settings of that process instead of these.
        stop = time() + 10
        while request(app, "terminal/$(relay.id)", name, arguments)["env"]["DATABROWSER_REPL"] != environment["DATABROWSER_REPL"]
            time() < stop || error("a program of the last REPL `$(relay.id)` still uses its terminal")
            sleep(0.02)
        end
        timer = Timer(_ -> notify(relay.connected), 60)
        wait(relay.connected)
        close(timer)
        relay.socket === nothing && error("the terminal of the REPL did not connect to Julia")
    catch
        @lock RELAYS_LOCK delete!(RELAYS, relay.token)
        rethrow()
    end
    return nothing
end

# Follow the size of the terminal of `relay`, and draw the prompt again after each change.
function follow_size!(app, relay::Relay)
    subscription, sizes = start(app, Dict{String,Any}("op" => "subscribe", "address" => "terminal/$(relay.id)/size"))
    errormonitor(Threads.@spawn try
        while true
            take!(sizes)
            fields = ask(app, Dict{String,Any}("op" => "read", "address" => "terminal/$(relay.id)/size"))
            haskey(fields, "fields") || continue
            size = Tuple(Int(field["value"]) for field in fields["fields"])
            size == relay.size && continue
            relay.size = size
            use_relay!(relay.repl, relay)
            redraw_prompt(relay.repl, relay)
        end
    catch error
        ## The desktop app ended.
        error isa InvalidStateException || rethrow()
    end)
    return () -> (forget(app, subscription); close(sizes))
end

# Draw the prompt of `repl` again at the size that its terminal has now, unless the REPL
# evaluates. Julia knows how many rows the half-typed line took at the old width, while the terminal
# has laid them out again for the new one: Julia counts them again for the new width, in a buffer
# that nothing shows, before it draws.
function redraw_prompt(repl::REPL.LineEditREPL, relay::Relay)
    state = repl.mistate
    state === nothing && return
    @lock state.line_modify_lock begin
        relay.raw || return
        mode = REPL.LineEdit.state(state)
        mode isa Union{REPL.LineEdit.PromptState,REPL.LineEdit.PrefixSearchState} || return
        REPL.LineEdit.refresh_multi_line(REPL.LineEdit.TerminalBuffer(IOBuffer()), REPL.LineEdit.terminal(mode), mode)
        REPL.LineEdit.refresh_line(state)
    end
    return
end

# The relay of the REPL that runs the input that the current task evaluates, also in the tasks that the input
# starts, or `nothing` outside the REPLs of the host.
const EVALUATING = ScopedValue{Union{Nothing,Relay}}(nothing)

# The standard input, output or error of the process, for all REPLs at once: a task reads the keys of the
# REPL that runs it and prints there, and other code uses `usual`, the stream from before the first REPL.
struct REPLsStream <: Base.AbstractPipe
    usual::IO
end
function repl_stream(stream::REPLsStream)::IO
    relay = EVALUATING[]
    ## A task can outlive the REPL that started it.
    return relay === nothing || relay.socket === nothing ? usual(stream) : RelayStream(relay)
end
Base.pipe_reader(stream::REPLsStream) = repl_stream(stream)
Base.pipe_writer(stream::REPLsStream) = repl_stream(stream)
# The stream that code outside the further REPLs uses.
usual(stream::REPLsStream) = getfield(stream, :usual)
usual(stream::IO) = stream
Base.displaysize(stream::REPLsStream) = displaysize(repl_stream(stream))
Base.haskey(stream::REPLsStream, key::Symbol) = get(stream, key, nothing) !== nothing
Base.getindex(stream::REPLsStream, key::Symbol) = @something get(stream, key, nothing) throw(KeyError(key))
Base.in((key, value)::Pair, stream::REPLsStream) = get(stream, key, nothing) === value
function Base.get(stream::REPLsStream, key::Symbol, default)
    shown = repl_stream(stream)
    ## Julia draws the progress of Pkg only on a `TTY`, or where a stream asks for it.
    key === :force_fancyprint && return shown isa Union{Base.TTY,RelayStream} && get(ENV, "CI", nothing) != "true"
    return get(shown, key, default)
end

# The relay of a stream, or `nothing` for a stream of another kind.
relay_of(stream::RelayStream) = stream.relay
relay_of(stream::REPLsStream) = relay_of(repl_stream(stream))
relay_of(stream::Base.PipeEndpoint) = @lock RELAYS_LOCK get(filter(relay -> relay.keys.out === stream, collect(values(RELAYS))), 1, nothing)
relay_of(::Any) = nothing

# The relay whose terminal a program gets that the current task runs: the one of the REPL whose input this
# task evaluates. A program that another task runs, such as one of `process`, gets no keys, so
# that it cannot take them from the prompt.
function relay_of_program()::Union{Nothing,Relay}
    relay = @something EVALUATING[] shared_relay() return nothing
    ## The agent needs what a program prints, so the program prints as the code does.
    relay.printed === nothing || return nothing
    return relay.socket !== nothing && relay.evaluating === current_task() ? relay : nothing
end

# What stands for the terminal of a REPL among the streams that `run` gives a program: no open file has
# these numbers. `spawn` puts the streams of the terminal in their place.
const TERMINAL_STREAMS = Sys.iswindows() ? Base.OS_HANDLE.(Ptr{Cvoid}.((-101, -102, -103))) : RawFD.((-101, -102, -103))

# The streams that `run` gives a program that asks for none, also in the shell mode. Other code
# gets the same as before.
function program_streams()
    relay_of_program() === nothing || return Base.spawn_opts_inherit(TERMINAL_STREAMS...)
    return EVALUATING[] === nothing ? Base.spawn_opts_inherit(RawFD(0)) : Base.spawn_opts_inherit(devnull, stdout, stderr)
end

# Start a program as `Base._spawn_primitive` does, and give it the terminal of the REPL where `streams` ask
# for it. The relay leaves the keys to the program until it ends or the prompt comes back.
function spawn(file, command::Cmd, streams)
    any(in(TERMINAL_STREAMS), streams) || return before_repls(Base._spawn_primitive, file, command, streams)
    relay = @something relay_of_program() error("the REPL has no terminal any more")
    tell(relay, 'p')
    wait(relay.granted)
    locked(() -> relay.raw = false, relay)
    process = try
        in_terminal(relay) do input, output
            given = copy(streams)
            for (k, stream) in enumerate(given)
                stream in TERMINAL_STREAMS && (given[k] = stream == TERMINAL_STREAMS[1] ? input : output)
            end
            before_repls(Base._spawn_primitive, file, command, given)
        end
    catch
        tell(relay, 'l')
        rethrow()
    end
    locked(() -> push!(relay.programs, process), relay)
    errormonitor(Threads.@spawn begin
        wait(process)
        @lock relay.lock begin
            filter!(!=(process), relay.programs)
            ## The prompt may have come back already, which the text printed before shows. It needs single keys.
            send_text(relay)
            isempty(relay.programs) && !relay.raw && send_message(relay, 'l', UInt8[])
        end
    end)
    return process
end

@static if Sys.iswindows()
    # A process of Windows starts in the console of the process that starts it. So Julia goes to the console of
    # the relay, starts the program, and goes back to its own, which takes about 2 ms.
    const CONSOLE_LOCK = ReentrantLock()
    function in_terminal(f, relay::Relay)
        open_file(name) = @ccall "kernel32".CreateFileW(push!(transcode(UInt16, name), 0x0000)::Ptr{UInt16}, 0xc0000000::UInt32, 3::UInt32,
            C_NULL::Ptr{Cvoid}, 3::UInt32, 0::UInt32, C_NULL::Ptr{Cvoid})::Ptr{Cvoid}
        function move(process)
            @ccall "kernel32".FreeConsole()::Cint
            attached = @ccall "kernel32".AttachConsole((process % UInt32)::UInt32)::Cint
            ## A process that changes its console loses its handler of Ctrl+C, and Ctrl+C would then end it.
            @ccall jl_install_sigint_handler()::Cvoid
            DataBrowserCore.take_ctrl_c()
            return attached != 0
        end
        @lock CONSOLE_LOCK begin
            had = @ccall("kernel32".GetConsoleCP()::UInt32) != 0
            handles = Ptr{Cvoid}[]
            ## Windows closes the standard streams that a process got with its console as the process leaves
            ## it, by the numbers of their handles, which now belong to other streams. So Julia protects them.
            standard = [@ccall("kernel32".GetStdHandle((-9 - k)::Int32)::Ptr{Cvoid}) for k in 1:3]
            protect(yes) = foreach(handle -> @ccall("kernel32".SetHandleInformation(handle::Ptr{Cvoid}, 2::UInt32, (yes ? 2 : 0)::UInt32)::Cint), standard)
            protect(true)
            try
                move(relay.process) || error("the terminal of the REPL ended")
                append!(handles, (open_file("CONIN\$"), open_file("CONOUT\$")))
                return f(Base.OS_HANDLE(handles[1]), Base.OS_HANDLE(handles[2]))
            finally
                foreach(handle -> @ccall("kernel32".CloseHandle(handle::Ptr{Cvoid})::Cint), handles)
                ## The desktop app is in the console where Julia started, so that console still exists.
                app = DESKTOP_APP[]
                had && app !== nothing ? move(getpid(app.process)) : @ccall "kernel32".FreeConsole()::Cint
                foreach((k, handle) -> @ccall("kernel32".SetStdHandle((-9 - k)::Int32, handle::Ptr{Cvoid})::Cint), 1:3, standard)
                protect(false)
            end
        end
    end
    # Windows sends Ctrl+C to the programs of a console itself.
    interrupt_programs(::Relay) = nothing
else
    function in_terminal(f, relay::Relay)
        fd = ccall(:open, Cint, (Cstring, Cint), relay.path, 2 | (Sys.isapple() ? 0x20000 : 0o400))  # O_RDWR | O_NOCTTY
        fd == -1 && error("cannot open ", relay.path)
        @ccall fcntl(fd::Cint, 2::Cint; 1::Cint)::Cint  # F_SETFD, FD_CLOEXEC
        try
            return f(RawFD(fd), RawFD(fd))
        finally
            ccall(:close, Cint, (Cint,), fd)
        end
    end
    interrupt_programs(relay::Relay) = @lock relay.lock foreach(process -> process_running(process) && kill(process, Base.SIGINT), relay.programs)
end

# Switch the terminal `t` between single keys and whole lines, as `REPL.Terminals.raw!` does. A REPL of a
# relay asks the relay to do so.
function raw_keys!(t::REPL.Terminals.TTYTerminal, raw::Bool)::Bool
    relay = relay_of(t.in_stream)
    relay === nothing && return before_repls(REPL.Terminals.raw!, t, raw)
    set_raw!(relay, raw)
    return true
end

# Call `f` as it was before the first REPL of the host replaced some functions of Julia.
before_repls(f, arguments...) = Base.invoke_in_world(WORLD_BEFORE[], f, arguments...)
const WORLD_BEFORE = Ref{UInt}(0)

# Let the standard streams, the displayed values and the programs of `run` belong to the REPL that runs the task.
# TODO: Pkg shows no progress bar for a download from here on, as it draws one only on a `TTY`.
function route_streams!()
    REPLsDisplay() in Base.Multimedia.displays || pushdisplay(REPLsDisplay())
    stdin isa REPLsStream || redirect_stdin(REPLsStream(stdin))
    stdout isa REPLsStream || redirect_stdout(REPLsStream(stdout))
    stderr isa REPLsStream || redirect_stderr(REPLsStream(stderr))
    WORLD_BEFORE[] == 0 || return
    WORLD_BEFORE[] = Base.get_world_counter()
    ## The methods belong to the modules of Julia, so that DataBrowser does not take them for code of the
    ## project, which would have changed: it would compute every result again.
    ## TODO: `Base.spawn_opts_inherit` and `Base._spawn_primitive` are internal to Julia.
    Core.eval(Base, :(spawn_opts_inherit() = $program_streams()))
    Core.eval(Base, :(_spawn_primitive(file, command::Cmd, streams::SpawnIOs) = $spawn(file, command, streams)))
    Core.eval(REPL.Terminals, :(raw!(t::TTYTerminal, raw::Bool) = $raw_keys!(t, raw)))
    return
end

# The display of the REPLs of the host, one for all of them in Julia's list of displays. It shows a
# value in the REPL that runs the input. For other code it throws a `MethodError`, after which Julia
# tries the next display of its list, such as the terminal where Julia started. A loop there that displays values
# stops here after Ctrl+C.
struct REPLsDisplay <: AbstractDisplay end
Base.display(d::REPLsDisplay, x) = display(d, MIME("text/plain"), x)
function Base.display(d::REPLsDisplay, mime::MIME"text/plain", x)
    relay = EVALUATING[]
    if relay === nothing
        shared = shared_relay()
        shared === nothing || stop_if_interrupted(shared)
        throw(MethodError(display, (d, mime, x)))
    end
    display(REPL.REPLDisplay(relay.repl), mime, x)
    ## A loop that displays values goes no faster than its text is sent. Otherwise the text would pile up, and still
    ## show long after Ctrl+C.
    tell(relay)
    relay.printed === nothing || keep_printed(relay, codeunits(shown(x) * "\n"))
    return stop_if_interrupted(relay)
end

# What a REPL of the host shows the value of an input with: Julia's list of displays. A REPL without
# a display of its own would add one to that list, which takes the values of every other REPL.
struct ListedDisplays <: AbstractDisplay end
Base.display(::ListedDisplays, x) = display(x)

# One REPL of the host: the frontend, which reads the keys and draws the prompt, the backend, which
# evaluates, and the relay. `ended` is notified once the REPL and its relay ended, and
# `evaluation` is the last code that an agent ran in it (`AgentInterface.jl`).
struct HostREPL
    frontend::REPL.LineEditREPL
    backend::REPL.REPLBackend
    relay::Relay
    ended::Base.Event
    evaluation::Ref{Any}
end

# The REPLs that run, by their id. All servers of this process share them, as they share the desktop app with its
# terminals: every REPL evaluates in the same `Main`, which holds the variables of each open workspace.
const HOST_REPLS = Dict{String,HostREPL}()
const REPLS_LOCK = ReentrantLock()
# Held while a REPL starts or its terminal ends, so that two servers do not start the same one.
const STARTING = ReentrantLock()

"""
    REPLs(outputs)

What a server offers at `repl/<REPL id>`: the REPLs of the host. `outputs` is the folder where the desktop app saves
the screens of those that this server starts.
"""
struct REPLs
    outputs::String
end

# The REPL `id`, started with `rows` and `columns` if it does not run.
function running!(repls::REPLs, id::String, rows::Int, columns::Int)::HostREPL
    return @lock STARTING begin
        repl = @lock REPLS_LOCK get(HOST_REPLS, id, nothing)
        if repl !== nothing && ending(repl)
            wait(repl.ended)
            repl = nothing
        end
        repl === nothing ? start!(repls, id, rows, columns) : repl
    end
end
# Whether `repl` stopped evaluating, as after Ctrl+D. Its terminal ends a little later.
ending(repl::HostREPL) = repl.relay.evaluating !== nothing && istaskdone(repl.relay.evaluating)

function request(repls::REPLs, address::AbstractString, name::AbstractString, arguments)
    id = String(split(address, '/')[2])
    if name == "repl.start"
        running!(repls, id, Int(get(arguments, "rows", 24)), Int(get(arguments, "columns", 80)))
    elseif name == "repl.stop"
        ## The REPL ends when its keys end, then the desktop app forgets its terminal.
        app = DESKTOP_APP[]
        repl = @lock REPLS_LOCK get(HOST_REPLS, id, nothing)
        errormonitor(@async Base.disable_sigint(() -> begin
            repl === nothing || (close(repl.relay.keys.in); wait(repl.ended))
            @lock STARTING begin
                ## A REPL with this id that started meanwhile keeps its terminal.
                app === nothing || haskey(HOST_REPLS, id) || try
                    request(app, "terminal/$id", "terminal.stop", Dict{String,Any}())
                catch
                    ## The desktop app never held it, or ended.
                end
            end
        end))
    else
        error("The host has no request '$name'")
    end
    return nothing
end

# Stop the evaluation of the REPL of `relay` after Ctrl+C. Julia can throw into a task of another thread only while
# the task waits: a task that runs would be scheduled twice, and Julia would hang. So the interrupt waits until
# the evaluation waits, or prints and stops itself. The interrupt also waits for an evaluation that has not
# started: from Enter until the next prompt, `relay.raw` is false, and Julia may first have to compile. At the
# prompt there is nothing to stop.
function interrupt!(relay::Relay)
    backend, interrupting = relay.backend, relay.interrupting
    evaluates() = backend.in_eval || !relay.raw
    DataBrowserCore.trace("interrupt! $(relay.id) in_eval $(backend.in_eval) raw $(relay.raw) interrupting $(interrupting[])")
    (evaluates() && !Threads.atomic_xchg!(interrupting, true)) || return
    errormonitor(@async Base.disable_sigint(() -> begin
        again = false
        while evaluates() && interrupting[]
            backend.in_eval && stop_waiting(backend.backend_task, relay, again) && return
            sleep(0.05)
            again = true
        end
        evaluates() || (interrupting[] = false)
    end))
    return
end

# Throw an `InterruptException` into `task`, which evaluates for the REPL of `relay`, if it waits. Give whether it did.
#
# A task that waits stands in the list of the condition that it waits for. Once something wakes it, it stands in
# the list of the tasks that its thread runs next. To throw into a task, Julia takes it out of its list, and
# no other thread may use that list meanwhile:
#
# ```text
#   sleep(0.05) starts ──▶ ┌───────────────────┐ sleep(0.05) ends ──▶ ┌────────────────────┐ ──▶ the task runs
#                          │ list of the timer │                      │ list of the thread │
#                          └───────────────────┘                      └────────────────────┘
#   throw into the task?    yes, while this thread                     only from the thread itself, which takes
#                           holds Julia's I/O lock                     tasks from its list at any time
# ```
#
# Julia wakes the tasks that wait for timers, files, programs and connections only while it holds its I/O lock.
# A task that prints may wait for a lock of the REPL, which any thread can free at this moment. Such a task gets no
# exception, since it stops itself once it has printed.
# FIXME: the task may also wait for other Julia code, as in `take!(channel)`. The lock of such a condition is not
# reachable from the task, so code that wakes it at this very moment can still change the list.
#
# A task that writes to a pipe waits without a list. If the write ended after `schedule` and before the task runs, Julia
# would wake the task a second time, and its event loop would fail. So such a task gets the exception only if `again` is
# true, when it has not stopped itself for 0.05 s: the write then most likely waits for a full pipe.
# TODO: the I/O lock, the lists of tasks and `cond_wait`, the tasks that wait for a lock, are internal to Julia.
function stop_waiting(task::Task, relay::Relay, again::Bool)::Bool
    Base.iolock_begin()
    try
        ## The list is read once: the task may leave it at any moment.
        queue = task.queue
        prints = any(lock -> queue === lock.cond_wait.waitq, (relay.lock, relay.text.cond.lock))
        ## An interrupt while the task sends a message would leave half of it.
        (waits(task, queue, again) && !prints && relay.lock.locked_by !== task) || return false
        Threads.atomic_xchg!(relay.interrupting, false) || return true
        next = Base.workqueue_for(Threads.threadid())
        ## Other threads add tasks to the list of this thread, under its lock.
        queue === next.queue && Base.list_deletefirst!(next, task)
        DataBrowserCore.trace("schedule $(relay.id) $(typeof(queue))")
        schedule(task, InterruptException(); error=true)
        return true
    finally
        Base.iolock_end()
    end
end

# Whether `task`, which stands in the list `queue`, waits, and this thread can throw into it. A task without a list runs
# or waits for the system. On the thread of the current task it can only wait, since one task at a time runs there.
function waits(task::Task, queue, again::Bool)::Bool
    thread = Threads.threadid(task)
    here = thread == Threads.threadid()
    queue === nothing && return again && here && task !== current_task()
    return here || thread == 0 || queue !== Base.workqueue_for(thread).queue
end

# Start the REPL `id` in a terminal of the desktop app, with `rows` and `columns`. A REPL with the id of
# one from an earlier session prints below its old screen, which the desktop app saved.
function start!(repls::REPLs, id::String, rows::Int, columns::Int)::HostREPL
    app = @something DESKTOP_APP[] error("A REPL of the host needs the desktop app DataBrowserLive")
    relay = Relay(id, (rows, columns))
    start_relay!(app, relay, "terminal.start", Dict{String,Any}("rows" => rows, "columns" => columns, "outputs" => repls.outputs))
    frontend = REPL.LineEditREPL(REPL.Terminals.TTYTerminal("xterm-256color", devnull, devnull, devnull), true)
    use_relay!(frontend, relay)
    frontend.specialdisplay = ListedDisplays()
    route_streams!()
    backend = REPL.REPLBackend()
    repl = HostREPL(frontend, backend, relay, Base.Event(), Ref{Any}(nothing))
    relay.backend = backend
    relay.interrupt = () -> (interrupt_programs(relay); interrupt!(relay))
    @lock REPLS_LOCK HOST_REPLS[id] = repl

    ## The backend evaluates on a thread of its own, so that the interactive thread keeps answering
    ## the clients. Its loop is the one of `REPL.start_repl_backend`.
    ## TODO: `REPL.eval_user_input` is internal to Julia's REPL.
    logger = Logging.ConsoleLogger(stderr)
    evaluating = @with EVALUATING => relay Threads.@spawn :default begin
        backend.backend_task = relay.evaluating = current_task()
        while true
            task_local_storage()[:SOURCE_PATH] = nothing
            asked, show_value = try
                take!(backend.repl_channel)
            catch error
                error isa InterruptException ? continue : rethrow()
            end
            show_value == -1 && break
            Logging.with_logger(logger) do
                if asked isa Evaluation
                    evaluate!(repl, asked)
                elseif show_value == 2
                    ## A function that the frontend asks for, such as the one that shows a value.
                    backend.in_eval = true
                    answer = try
                        Pair{Any,Bool}(asked(), false)
                    catch
                        Pair{Any,Bool}(current_exceptions(), true)
                    end
                    backend.in_eval = false
                    put!(backend.response_channel, answer)
                else
                    REPL.eval_user_input(asked, backend, Main)
                end
            end
        end
    end
    errormonitor(evaluating)

    unfollow = follow_size!(app, relay)

    ## The frontend reads the keys and draws the prompt. It ends with Ctrl+D, or when `repl.stop`
    ## closes the keys. The relay then ends, and the windows see it exit.
    errormonitor(@async Base.disable_sigint(() -> begin
        try
            ## Pkg gives its mode to the REPL that the process started with only, so this REPL asks for it as Pkg does.
            ## TODO: `REPL.load_pkg` and `repl_init` are internal to Julia's REPL and to Pkg.
            frontend.interface = REPL.setup_interface(frontend)
            extension = REPL.load_pkg()
            extension isa Module && Base.invokelatest(extension.repl_init, frontend)
            Base.invokelatest(REPL.run_frontend, frontend, REPL.REPLBackendRef(backend))
        catch error
            error isa Union{EOFError,Base.IOError} || rethrow()
            put!(backend.repl_channel, (nothing, -1))
        end
        wait(evaluating)
        @lock REPLS_LOCK cancel(repl.evaluation[])
        unfollow()
        end_relay(relay)
        @lock REPLS_LOCK delete!(HOST_REPLS, id)
        notify(repl.ended)
    end))
    return repl
end

# End `relay` once its terminal has all that the REPL printed.
function end_relay(relay::Relay)
    if relay.socket !== nothing
        tell(relay, 'x')
        timer = Timer(_ -> notify(relay.ended), 5)
        wait(relay.ended)
        close(timer)
    end
    return nothing
end

# Stop every REPL, as the last server closes.
stop_repls() = foreach(id -> request(REPLs(""), "repl/$id", "repl.stop", Dict()), @lock REPLS_LOCK collect(keys(HOST_REPLS)))
