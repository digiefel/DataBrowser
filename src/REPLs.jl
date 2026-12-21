# A *REPL of the host* is the Julia REPL, with its help, package and shell modes, running in the
# process that serves the workspace and evaluating in `Main`, where the script that opened the
# workspace defined `workspace`. A client shows it in a window as it shows a terminal, at the four
# addresses that a terminal has, under `repl/` and the id of the REPL:
#
#     repl/<id>/status ──▶ `running`; `exited` after Ctrl+D; `absent` before `repl.start` and after `repl.stop`
#     repl/<id>/output ──▶ the bytes that the REPL printed, by their position
#     repl/<id>/size   ◀── the rows and columns of the window
#     repl/<id>/input  ◀── keys and pasted text
#
# The requests `repl.start` and `repl.stop` start and stop a REPL. The host keeps the output in
# memory, so it ends with the process.
#
# The REPL reads the keys and prints through pipes in place of a terminal device, as Julia's own
# tests of the REPL do.
#
# The REPL `repl/main` is the one of the terminal where Julia started, which `SharedREPL.jl` shares
# with the windows. It runs as long as Julia does: no client starts or stops it.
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

import REPL
import Logging
using Base.ScopedValues: ScopedValue, @with
import DataBrowserCore: request

# The output that a REPL keeps; beyond it, the oldest half goes.
const REPL_LIMIT = 64 << 20
# The bytes that one read of the output gives at most.
const REPL_CHUNK = 4 << 20

# The terminal of a REPL: pipes, and the size of the window that shows it.
mutable struct PipeTerminal <: REPL.Terminals.UnixTerminal
    in_stream::Base.PipeEndpoint
    out_stream::Base.PipeEndpoint
    err_stream::Base.PipeEndpoint
    size::Tuple{Int,Int}
end
REPL.Terminals.hascolor(::PipeTerminal) = true
# The client sends each key as the bytes that a terminal in raw mode sends.
REPL.Terminals.raw!(::PipeTerminal, ::Bool) = true
Base.displaysize(terminal::PipeTerminal) = terminal.size
# `printstyled` prints colors only where the property `:color` is true, as the gray of the end of a
# name that Tab completes.
Base.get(::PipeTerminal, key::Symbol, default) = key === :color ? true : default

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
    terminal = EVALUATING[].t
    return isopen(terminal.out_stream) ? terminal : usual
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
    ## Without streams, `run` gives a program the standard output of the process, also in the shell
    ## mode, so this replaces the method of Julia that chooses them. Other code gets the same as before.
    ## TODO: `Base.spawn_opts_inherit` is internal to Julia.
    RUN_ROUTED[] && return
    RUN_ROUTED[] = true
    @eval Base.spawn_opts_inherit() = $program_streams()
    return
end
const RUN_ROUTED = Ref(false)
program_streams() = EVALUATING[] === nothing ? Base.spawn_opts_inherit(RawFD(0)) : Base.spawn_opts_inherit(RawFD(0), stdout, stderr)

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

# The device of a REPL that only windows show: its terminal, the pipe that takes its keys, and the
# loop that evaluates its inputs.
struct PipeDevice
    terminal::PipeTerminal
    keys::Base.PipeEndpoint
    backend::REPL.REPLBackend
end

Base.size(device::PipeDevice) = device.terminal.size
resize!(device::PipeDevice, rows::Int, columns::Int) = (device.terminal.size = (rows, columns); nothing)

# Give the REPL the keys `text`. Ctrl+C stops the evaluation that runs, as the signal of a terminal
# device does, and goes no further. While the REPL waits for an input, Ctrl+C clears the line.
function type!(device::PipeDevice, text::AbstractString)
    if '\x03' in text && device.backend.in_eval
        try
            schedule(device.backend.backend_task, InterruptException(); error=true)
        catch
        end
        text = replace(text, '\x03' => "")
    end
    write(device.keys, text)
end

# One REPL. The output stays from one start to the next, and its positions keep increasing.
mutable struct HostREPL
    const output::Vector{UInt8}
    # The position of the output at which each size starts, with its rows and columns.
    const sizes::Vector{Tuple{Int,Int,Int}}
    # The position of the first byte that `output` keeps.
    start::Int
    state::String
    device::Union{PipeDevice,SharedTerminal}
    HostREPL() = new(UInt8[], Tuple{Int,Int,Int}[], 0, "absent")
end

# Note that what the REPL prints from here on has the size of its device.
function sized!(repl::HostREPL)
    position = repl.start + length(repl.output)
    filter!(size -> size[1] < position, repl.sizes)
    push!(repl.sizes, (position, size(repl.device)...))
    ## The sizes of output that was dropped go, except the one of the first byte kept.
    while length(repl.sizes) > 1 && repl.sizes[2][1] <= repl.start
        popfirst!(repl.sizes)
    end
end

# Keep `bytes`, which the REPL printed. Beyond the limit, the oldest half of the output goes.
function keep!(repl::HostREPL, bytes::Vector{UInt8})
    append!(repl.output, bytes)
    if length(repl.output) > REPL_LIMIT
        dropped = length(repl.output) ÷ 2
        deleteat!(repl.output, 1:dropped)
        repl.start += dropped
    end
end

# The lock of the REPLs of every server, since servers share the REPL `repl/main`.
const REPLS_LOCK = ReentrantLock()

# The REPLs of one server, and the functions that follow their addresses.
struct REPLs
    repls::Dict{String,HostREPL}
    watchers::Dict{String,Vector{Any}}
    # The revision of each status and size; the revision of an output is the number of bytes printed.
    revisions::Dict{String,Int}
end
REPLs() = REPLs(Dict{String,HostREPL}(), Dict{String,Vector{Any}}(), Dict{String,Int}())

# `repl/<id>/<what>` as the id and what; `repl/<id>` has no what.
function parts(address::AbstractString)
    words = split(address, '/')
    return String(words[2]), length(words) > 2 ? String(words[3]) : ""
end

function revision(repls::REPLs, address::AbstractString)::Int
    id, what = parts(address)
    return @lock REPLS_LOCK what == "output" && haskey(repls.repls, id) ? (r = repls.repls[id]; r.start + length(r.output)) :
        get(repls.revisions, address, 0)
end

# Tell the watchers of `address` its revision; with `bump`, a status or a size has a new revision first.
function changed(repls::REPLs, address::AbstractString; bump=false)
    watchers = @lock REPLS_LOCK begin
        bump && (repls.revisions[address] = get(repls.revisions, address, 0) + 1)
        copy(get(repls.watchers, address, []))
    end
    number = revision(repls, address)
    foreach(watcher -> watcher(number), watchers)
end

struct REPLWatch
    repls::REPLs
    address::String
    f::Any
end
Base.close(watch::REPLWatch) = @lock REPLS_LOCK filter!(!=(watch.f), get(watch.repls.watchers, watch.address, []))

function DataBrowserCore.subscribe(f, repls::REPLs, address::AbstractString)::REPLWatch
    @lock REPLS_LOCK push!(get!(Vector{Any}, repls.watchers, address), f)
    f(revision(repls, address))
    return REPLWatch(repls, address, f)
end

function Base.read(repls::REPLs, address::AbstractString; range=nothing, _...)
    id, what = parts(address)
    @lock REPLS_LOCK begin
        repl = get(repls.repls, id, nothing)
        repl === nothing && what != "status" && error("No REPL '$id': start it with the request `repl.start`")
        if what == "status"
            state = repl === nothing ? "absent" : repl.state
            return (; kind="structure", revision=get(repls.revisions, address, 0), working=false, total=1,
                fields=[(; name="state", kind="text", summary="String", value=state)])
        elseif what == "size"
            rows, columns = size(repl.device)
            return (; kind="structure", revision=get(repls.revisions, address, 0), working=false, total=2,
                fields=[(; name="rows", kind="scalar", summary="Int64", value=rows), (; name="columns", kind="scalar", summary="Int64", value=columns)])
        elseif what == "output"
            ## A range counts positions from 1, as a read request gives it.
            total = repl.start + length(repl.output)
            first = clamp(range === nothing ? repl.start : Base.first(range) - 1, repl.start, total)
            ## One reply holds bytes of one size.
            at = something(findlast(size -> size[1] <= first, repl.sizes), 1)
            _, rows, columns = repl.sizes[at]
            to = at < length(repl.sizes) ? repl.sizes[at+1][1] : typemax(Int)
            last = clamp(range === nothing ? total : Base.last(range), first, min(total, first + REPL_CHUNK, to))
            bytes = repl.output[first-repl.start+1:last-repl.start]
            return (; kind="bytes", revision=total, working=false, bytes, range=first+1:last, total, start=repl.start, rows, columns, resized=last == to)
        end
        error("A REPL has no address '$address'")
    end
end

function DataBrowserCore.write!(repls::REPLs, address::AbstractString, value)
    id, what = parts(address)
    repl = @lock REPLS_LOCK get(repls.repls, id, nothing)
    (repl === nothing || repl.state != "running") && error("The REPL '$id' does not run")
    if what == "input"
        type!(repl.device, value)
    elseif what == "size"
        resize!(repl.device, Int(value["rows"]), Int(value["columns"]))
        ## The shared REPL tells its new size itself, since its terminal changes it too.
        if id != "main"
            @lock REPLS_LOCK sized!(repl)
            changed(repls, address; bump=true)
            changed(repls, "repl/$id/output")
        end
    else
        error("A REPL has no address '$address' to write")
    end
end

function request(repls::REPLs, address::AbstractString, name::AbstractString, arguments)
    id, _ = parts(address)
    id == "main" && return nothing
    if name == "repl.start"
        start!(repls, id, Int(get(arguments, "rows", 24)), Int(get(arguments, "columns", 80)))
    elseif name == "repl.stop"
        repl = @lock REPLS_LOCK pop!(repls.repls, id, nothing)
        ## The REPL ends when its keys end.
        repl === nothing || repl.state != "running" || close(repl.device.keys)
        changed(repls, "repl/$id/status"; bump=true)
    else
        error("The host has no request '$name'")
    end
    return nothing
end

# Start the REPL `id`, unless it runs.
function start!(repls::REPLs, id::String, rows::Int, columns::Int)
    repl = @lock REPLS_LOCK get!(HostREPL, repls.repls, id)
    repl.state == "running" && return
    keys, printed = Pipe(), Pipe()
    Base.link_pipe!(keys; reader_supports_async=true, writer_supports_async=true)
    Base.link_pipe!(printed; reader_supports_async=true, writer_supports_async=true)
    repl.device = device = PipeDevice(PipeTerminal(keys.out, printed.in, printed.in, (rows, columns)), keys.in, REPL.REPLBackend())
    @lock REPLS_LOCK sized!(repl)
    repl.state = "running"
    changed(repls, "repl/$id/status"; bump=true)
    changed(repls, "repl/$id/size"; bump=true)

    ## Keep what the REPL prints. A terminal device turns each line feed into a carriage return and a line feed.
    errormonitor(@async while !eof(printed.out)
        bytes = readavailable(printed.out)
        @lock REPLS_LOCK keep!(repl, Vector{UInt8}(replace(String(bytes), "\n" => "\r\n")))
        changed(repls, "repl/$id/output")
    end)

    frontend = REPL.LineEditREPL(device.terminal, true)
    frontend.specialdisplay = ListedDisplays()
    REPLsDisplay() in Base.Multimedia.displays || pushdisplay(REPLsDisplay())
    route_output!()

    ## The backend evaluates on a thread of its own, so that the interactive thread keeps answering
    ## the clients. Its loop is the one of `REPL.start_repl_backend`.
    ## TODO: `REPL.eval_user_input` is internal to Julia's REPL.
    backend = device.backend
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

    ## The frontend reads the keys and draws the prompt. It ends with Ctrl+D, or when `repl.stop` closes the keys.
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
        close(printed.in)
        repl.state = "exited"
        changed(repls, "repl/$id/status"; bump=true)
    end)
    return nothing
end

# The REPL of the terminal where Julia started, as every server shows it, and the servers that do.
const MAIN = HostREPL()
const SHOWING = Set{REPLs}()

# Show the REPL of the terminal where Julia started as `repl/main`, when there is one.
function show_main!(repls::REPLs)
    shared = share_repl!()
    shared === nothing && return nothing
    @lock REPLS_LOCK begin
        push!(SHOWING, repls)
        repls.repls["main"] = MAIN
        MAIN.state == "running" && return nothing
        MAIN.device, MAIN.state = shared, "running"
        sized!(MAIN)
    end
    ## Tell the windows what the shared REPL prints, also while it computes.
    errormonitor(Threads.@spawn :interactive while true
        try
            tell_windows(shared, news!(shared)...)
        catch error
            ## Julia may give the interruption of Ctrl+C to any task that waits.
            error isa InterruptException || rethrow()
        end
    end)
    return nothing
end

# Give the windows that show `repl/main` the text `printed`, and its new size.
function tell_windows(shared::SharedTerminal, printed::Vector{UInt8}, resized::Bool)
    servers = @lock REPLS_LOCK begin
        keep!(MAIN, printed)
        resized && sized!(MAIN)
        collect(SHOWING)
    end
    foreach(server -> changed(server, "repl/main/output"), servers)
    if resized
        foreach(server -> changed(server, "repl/main/size"; bump=true), servers)
        redraw_prompt(shared)
    end
    return
end

# Stop every REPL, as the server closes. The one of the terminal goes on.
function Base.close(repls::REPLs)
    @lock REPLS_LOCK delete!(SHOWING, repls)
    foreach(id -> request(repls, "repl/$id", "repl.stop", Dict()), collect(keys(repls.repls)))
end
