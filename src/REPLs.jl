# A *REPL of the host* is the Julia REPL, with its help, package and shell modes, running in the
# process that serves the workspace and evaluating in `Main`, where the script that opened the
# workspace defined `workspace`. The command `repl.new` of a client opens one in a window as
# `repl/<id>`. The desktop app DataBrowserLive gives it a terminal, as it gives one to the REPL of
# the terminal where Julia started (`SharedREPL.jl`): the app makes a PTY, a terminal device that
# Julia opens by its name, and the REPL reads its keys there and prints there. The windows show the
# PTY as the terminal `terminal/<id>` of the app, with its screen and scrollback:
#
#     each window ──keys──▶ ┌─────────────┐            ┌─────┐
#     each window ◀──text── │ desktop app │ ── master ═│ PTY │═ the REPL <id>, in Julia
#                           └─────────────┘            └─────┘
#
# The host answers three requests at `repl/<id>`: `repl.start` starts the REPL, `repl.stop` stops it
# at its next prompt, and `repl.interrupt` stops the evaluation that runs, which a window asks for at
# Ctrl+C. Each REPL evaluates on a thread of its own, so the REPLs run side by side. Julia can stop
# code on another thread only while it waits: the evaluation stops at its next wait, such as `sleep`,
# reading a file or printing, and a computation that never waits runs to its end.
#
# The value of an input shows in the REPL that ran it, and so does what the input prints or gives to
# `display`, also from the tasks and the processes that it starts:
#
#     an input in the REPL `a`                      ──▶ the window of `a`
#     an input in the REPL `b`                      ──▶ the window of `b`
#     an input in the terminal where Julia started  ──▶ that terminal
#     any other code, such as `process` in a scan   ──▶ that terminal
#
# TODO: what a C library prints itself, without `stdout` of Julia, goes to the terminal where Julia
# started, since the process has one standard output.
# TODO: `exit()` ends the process that serves the workspace.
# TODO: Ctrl+C stops an evaluation only while it waits, such as in `sleep`, and not a loop that computes.
# TODO: Windows, where the desktop app cannot make a PTY for Julia yet.

import REPL
import Logging
using Base.ScopedValues: ScopedValue, @with
import DataBrowserCore: request

# The output that the desktop app keeps for a REPL; beyond it, the oldest half goes.
const REPL_LIMIT = 64 << 20

const O_RDWR = Cint(2)
const O_NOCTTY = Sys.isapple() ? Cint(0x20000) : Cint(0o400)
const F_SETFD, FD_CLOEXEC = Cint(2), Cint(1)
# The settings of a terminal device, `struct termios`: more bytes than any system uses, the place of
# the word of its local flags, and in it the flag with which Ctrl+C sends a signal.
const TERMIOS_SIZE = 256
const LOCAL_FLAGS, ISIG = Sys.isapple() ? (25, 0x80) : (13, 0x01)

# Open the PTY at `path`, which the desktop app made. The processes that Julia starts get it through
# their standard streams only.
function open_device(path::AbstractString)::Cint
    fd = ccall(:open, Cint, (Cstring, Cint), path, O_RDWR | O_NOCTTY)
    fd == -1 && error("cannot open ", path)
    @ccall fcntl(fd::Cint, F_SETFD::Cint; FD_CLOEXEC::Cint)::Cint
    return fd
end

# Three streams on the PTY `device`, for the keys, the output and the errors. libuv opens a terminal
# device again by its name, and leaves the descriptor that it got open: it closes here, so that the
# PTY ends once the streams and `device` close.
function tty_streams(device::Cint)::NTuple{3,Base.TTY}
    return ntuple(3) do _
        fd = ccall(:dup, Cint, (Cint,), device)
        ## The processes that Julia starts get the PTY through their standard streams only.
        @ccall fcntl(fd::Cint, F_SETFD::Cint; FD_CLOEXEC::Cint)::Cint
        stream = Base.TTY(RawFD(fd))
        Base._fd(stream) == RawFD(fd) || ccall(:close, Cint, (Cint,), fd)
        stream
    end
end

# Draw the prompt of `repl` again at the size that its PTY `device` has now, unless the REPL
# evaluates. Julia knows how many rows the half-typed line took at the old width, while the terminal
# has laid them out again for the new one: Julia counts them again for the new width, in a buffer
# that nothing shows, before it draws.
function redraw_prompt(repl::REPL.LineEditREPL, device::Cint)
    state = repl.mistate
    settings = zeros(UInt8, TERMIOS_SIZE)
    ccall(:tcgetattr, Cint, (Cint, Ptr{UInt8}), device, settings)
    (state === nothing || settings[LOCAL_FLAGS] & ISIG != 0) && return
    @lock state.line_modify_lock begin
        mode = REPL.LineEdit.state(state)
        mode isa Union{REPL.LineEdit.PromptState,REPL.LineEdit.PrefixSearchState} || return
        REPL.LineEdit.refresh_multi_line(REPL.LineEdit.TerminalBuffer(IOBuffer()), REPL.LineEdit.terminal(mode), mode)
        REPL.LineEdit.refresh_line(state)
    end
    return
end

# The REPL that runs the input that the current task evaluates, also in the tasks that the input
# starts, or `nothing` outside the REPLs of the host.
const EVALUATING = ScopedValue{Union{Nothing,REPL.LineEditREPL}}(nothing)

# The standard output or error of the process, for all REPLs at once: what a task prints goes to the
# REPL that runs the task, and for other code to `usual`, the stream from before the first REPL.
struct REPLsStream <: Base.AbstractPipe
    usual::IO
end
function Base.pipe_writer(stream::REPLsStream)
    usual = getfield(stream, :usual)
    EVALUATING[] === nothing && return usual
    ## A task can outlive the REPL that started it.
    terminal = EVALUATING[].t.out_stream
    return isopen(terminal) ? terminal : usual
end
Base.pipe_reader(stream::REPLsStream) = Base.pipe_writer(stream)
Base.displaysize(stream::REPLsStream) = displaysize(Base.pipe_writer(stream))
Base.haskey(stream::REPLsStream, key::Symbol) = get(stream, key, nothing) !== nothing
Base.getindex(stream::REPLsStream, key::Symbol) = @something get(stream, key, nothing) throw(KeyError(key))
Base.in((key, value)::Pair, stream::REPLsStream) = get(stream, key, nothing) === value
function Base.get(stream::REPLsStream, key::Symbol, default)
    writer = Base.pipe_writer(stream)
    ## Julia draws the progress of Pkg only on a `TTY`, or where a stream asks for it.
    key === :force_fancyprint && return writer isa Base.TTY && get(ENV, "CI", nothing) != "true"
    return get(writer, key, default)
end

# Let `stdout`, `stderr` and the programs of `run` print in the REPL that runs the task.
# TODO: Pkg shows no progress bar for a download from here on, as it draws one only on a `TTY`.
function route_output!()
    stdout isa REPLsStream || redirect_stdout(REPLsStream(stdout))
    stderr isa REPLsStream || redirect_stderr(REPLsStream(stderr))
    ## Without streams, `run` gives a program the standard streams of the process, also in the shell
    ## mode, so this replaces the method of Julia that chooses them. Other code gets the same as before.
    ## TODO: `Base.spawn_opts_inherit` is internal to Julia.
    RUN_ROUTED[] && return
    RUN_ROUTED[] = true
    @eval Base.spawn_opts_inherit() = $program_streams()
    return
end
const RUN_ROUTED = Ref(false)
# A program that a REPL of the host runs, such as vim in its shell mode, reads the keys of that REPL.
program_streams() = EVALUATING[] === nothing ? Base.spawn_opts_inherit(RawFD(0)) :
    Base.spawn_opts_inherit(EVALUATING[].t.in_stream, stdout, stderr)

# The display of the REPLs of the host, one for all of them in Julia's list of displays. It shows a
# value in the REPL that runs the input. For other code it throws a `MethodError`, after which Julia
# tries the next display of its list, such as the terminal where Julia started.
struct REPLsDisplay <: AbstractDisplay end
function Base.display(d::REPLsDisplay, x)
    EVALUATING[] === nothing && throw(MethodError(display, (d, x)))
    return display(REPL.REPLDisplay(EVALUATING[]), x)
end
function Base.display(d::REPLsDisplay, mime::MIME"text/plain", x)
    EVALUATING[] === nothing && throw(MethodError(display, (d, mime, x)))
    return display(REPL.REPLDisplay(EVALUATING[]), mime, x)
end

# What a REPL of the host shows the value of an input with: Julia's list of displays. A REPL without
# a display of its own would add one to that list, which takes the values of every other REPL.
struct ListedDisplays <: AbstractDisplay end
Base.display(::ListedDisplays, x) = display(x)

# One REPL of the host: the frontend, which reads the keys and draws the prompt, the backend, which
# evaluates, and the PTY. `ended` is notified once the REPL ended and gave back its PTY, and
# `interrupting` holds while a Ctrl+C waits to stop the evaluation.
struct HostREPL
    frontend::REPL.LineEditREPL
    backend::REPL.REPLBackend
    device::Cint
    ended::Base.Event
    interrupting::Threads.Atomic{Bool}
end

# The REPLs of one server, by their id, and the folder where the desktop app saves their screens.
# The lock guards the REPLs of every server.
struct REPLs
    repls::Dict{String,HostREPL}
    outputs::String
end
REPLs(outputs::String) = REPLs(Dict{String,HostREPL}(), outputs)
const REPLS_LOCK = ReentrantLock()

function request(repls::REPLs, address::AbstractString, name::AbstractString, arguments)
    id = String(split(address, '/')[2])
    repl = @lock REPLS_LOCK get(repls.repls, id, nothing)
    if name == "repl.start"
        repl === nothing && start!(repls, id, Int(get(arguments, "rows", 24)), Int(get(arguments, "columns", 80)))
    elseif name == "repl.stop"
        ## The REPL ends when its keys end, then the desktop app forgets its terminal.
        app = DESKTOP_APP[]
        errormonitor(@async begin
            repl === nothing || (close(repl.frontend.t.in_stream); wait(repl.ended))
            app === nothing || try
                request(app, "terminal/$id", "terminal.stop", Dict{String,Any}())
            catch
                ## The desktop app never held it, or ended.
            end
        end)
    elseif name == "repl.interrupt"
        ## Julia can throw into a task of another thread only while the task waits: a task that runs
        ## would be scheduled twice, and Julia would hang. So the interrupt waits for the evaluation
        ## to wait.
        ## FIXME: if the task wakes between the check and `schedule`, the queue of its wait changes
        ## under the lock of the code that wakes it.
        if repl !== nothing && repl.backend.in_eval && !Threads.atomic_xchg!(repl.interrupting, true)
            errormonitor(@async try
                while repl.backend.in_eval
                    task = repl.backend.backend_task
                    if task.queue isa Base.IntrusiveLinkedList{Task}
                        schedule(task, InterruptException(); error=true)
                        break
                    end
                    sleep(0.05)
                end
            finally
                repl.interrupting[] = false
            end)
        end
    else
        error("The host has no request '$name'")
    end
    return nothing
end

# Start the REPL `id` on a PTY of the desktop app, with `rows` and `columns`. A REPL with the id of
# one from an earlier session prints below its old screen, which the desktop app saved.
function start!(repls::REPLs, id::String, rows::Int, columns::Int)
    app = @something DESKTOP_APP[] error("A REPL of the host needs the desktop app DataBrowserLive")
    attached = request(app, "terminal/$id", "terminal.attach",
        Dict{String,Any}("pid" => getpid(), "rows" => rows, "columns" => columns, "limit" => REPL_LIMIT, "outputs" => repls.outputs))
    device = open_device(attached["device"])
    streams = tty_streams(device)
    frontend = REPL.LineEditREPL(REPL.Terminals.TTYTerminal("xterm-256color", streams...), true)
    frontend.specialdisplay = ListedDisplays()
    REPLsDisplay() in Base.Multimedia.displays || pushdisplay(REPLsDisplay())
    route_output!()
    backend = REPL.REPLBackend()
    repl = HostREPL(frontend, backend, device, Base.Event(), Threads.Atomic{Bool}(false))
    @lock REPLS_LOCK repls.repls[id] = repl

    ## The backend evaluates on a thread of its own, so that the interactive thread keeps answering
    ## the clients. Its loop is the one of `REPL.start_repl_backend`.
    ## TODO: `REPL.eval_user_input` is internal to Julia's REPL.
    logger = Logging.ConsoleLogger(stderr)
    evaluating = @with EVALUATING => frontend Threads.@spawn :default begin
        backend.backend_task = current_task()
        while true
            task_local_storage()[:SOURCE_PATH] = nothing
            asked, show_value = try
                take!(backend.repl_channel)
            catch error
                error isa InterruptException ? continue : rethrow()
            end
            show_value == -1 && break
            Logging.with_logger(logger) do
                if show_value == 2
                    ## A function that the REPL runs on the backend, as the package mode does.
                    try
                        put!(backend.response_channel, Pair{Any,Bool}(asked(), false))
                    catch
                        put!(backend.response_channel, Pair{Any,Bool}(current_exceptions(), true))
                    end
                else
                    REPL.eval_user_input(asked, backend, Main)
                end
            end
        end
    end
    errormonitor(evaluating)

    ## Draw the prompt again after each change of size.
    subscription, sizes = start(app, Dict{String,Any}("op" => "subscribe", "address" => "terminal/$id/size"))
    errormonitor(Threads.@spawn foreach(_ -> redraw_prompt(frontend, device), sizes))

    ## The frontend reads the keys and draws the prompt. It ends with Ctrl+D, or when `repl.stop`
    ## closes the keys. The REPL then gives back its PTY, and the windows see it exit.
    errormonitor(@async begin
        try
            ## Pkg gives its mode to the REPL that the process started with only, so this REPL asks for it as Pkg does.
            ## TODO: `REPL.load_pkg` and `repl_init` are internal to Julia's REPL and to Pkg.
            frontend.interface = REPL.setup_interface(frontend)
            extension = REPL.load_pkg()
            extension isa Module && Base.invokelatest(extension.repl_init, frontend)
            REPL.run_frontend(frontend, REPL.REPLBackendRef(backend))
        catch error
            error isa Union{EOFError,Base.IOError} || rethrow()
            put!(backend.repl_channel, (nothing, -1))
        end
        wait(evaluating)
        @lock REPLS_LOCK delete!(repls.repls, id)
        forget(app, subscription)
        close(sizes)
        foreach(close, streams)
        ccall(:close, Cint, (Cint,), device)
        try
            request(app, "terminal/$id", "terminal.detach", Dict{String,Any}())
        catch
            ## The desktop app ended.
        end
        notify(repl.ended)
    end)
    return nothing
end

# Stop every REPL, as the server closes.
Base.close(repls::REPLs) = foreach(id -> request(repls, "repl/$id", "repl.stop", Dict()), collect(keys(repls.repls)))
