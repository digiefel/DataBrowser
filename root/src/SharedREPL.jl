# The REPL that runs in the terminal where Julia started, shown in the windows too, as the terminal
# `terminal/main` of the desktop app DataBrowserLive. The terminal and every window show the same
# text, the same half-typed line, and take keys. The REPL gets a relay in a terminal of the app, as each
# further REPL does (`REPLs.jl`), and the app also shows that terminal in the one where Julia started:
#
#     the terminal ──keys──▶ ┌─────────────┐            ┌───────┐ ──keys──▶
#     each window  ──keys──▶ │ desktop app │ ══ PTY ══ │ relay │           stdin, stdout and stderr of Julia
#     the terminal ◀──text── │             │            └───────┘ ◀──text──
#     each window  ◀──text── └─────────────┘
#
# The desktop app also gives the PTY the size of the side that a person uses, and the relay interrupts
# the whole Julia process at Ctrl+C while Julia evaluates. After a change of size, Julia draws its prompt
# again for the new width.
#
# TODO: a REPL that starts after the browser opens, as with `julia -i browser.jl`, is not shared.
# TODO: a program that reads the keys from `/dev/tty`, such as `sudo` in the shell mode, gets only
# some of the keys of the terminal, and none of those of a window.

import REPL

# The REPL of the terminal, `repl`, which uses `relay`, whose terminal the desktop app `app` holds.
# `streams` are the streams of Julia before the sharing.
mutable struct SharedTerminal
    const repl::REPL.LineEditREPL
    const streams::NTuple{3,IO}
    const relay::Relay
    const app::DesktopApp
    ended::Bool
end

# The shared REPL, once a browser opened. Julia has one, and each window can show it.
const SHARED = Ref{Union{Nothing,SharedTerminal}}(nothing)
shared_relay() = SHARED[] === nothing ? nothing : SHARED[].relay

"""
    share_repl!(app::DesktopApp) -> Union{SharedTerminal, Nothing}

Show the REPL of this Julia process as the terminal `terminal/main` of the desktop app `app`, which
the terminal where Julia started keeps showing. Give `nothing` when Julia runs no REPL in a
terminal, as in a script. The REPL stays shared until Julia ends.
"""
function share_repl!(app::DesktopApp)::Union{SharedTerminal,Nothing}
    SHARED[] === nothing || return SHARED[]
    repl = isdefined(Base, :active_repl) ? Base.active_repl : nothing
    (repl isa REPL.LineEditREPL && repl.t isa REPL.Terminals.TTYTerminal) || return nothing
    t = repl.t
    all(stream -> usual(stream) isa Base.TTY, (t.in_stream, t.out_stream, t.err_stream, stdin, stdout, stderr)) || return nothing
    path = ""
    @static if !Sys.iswindows()
        found = ccall(:ttyname, Ptr{UInt8}, (Cint,), Base._fd(t.in_stream))
        found == C_NULL && return nothing
        path = unsafe_string(found)
    end

    ## Julia stops reading the terminal, which the desktop app reads from now on; the keys typed
    ## before go first.
    ccall(:uv_read_stop, Cint, (Ptr{Cvoid},), t.in_stream)
    early = bytesavailable(t.in_stream) > 0 ? readavailable(t.in_stream) : UInt8[]
    relay = Relay("main", displaysize(t.out_stream))
    try
        start_relay!(app, relay, "terminal.attach", Dict{String,Any}("terminal" => path, "pid" => getpid());
            DATABROWSER_REPL_PROCESS=string(getpid()), DATABROWSER_PROGRAM=Base.escape_microsoft_c_args(desktop_command().exec...))
    catch error
        Base.start_reading(t.in_stream)
        @warn "The REPL is not shared with the windows" exception = error
        return nothing
    end
    shared = SHARED[] = SharedTerminal(repl, (t.in_stream, t.out_stream, t.err_stream), relay, app, false)
    relay.evaluating = Base.active_repl_backend.backend_task
    use_relay!(repl, relay)
    print_through!(relay)
    isempty(early) || write(relay.keys.in, early)
    follow_size!(app, relay)
    atexit(unshare_repl!)
    return shared
end

# Let all other code of Julia read and print through `relay`.
function print_through!(relay::Relay)
    ## C libraries, and the programs that other code than the REPL runs, use the standard streams of the
    ## process. They get no keys, which belong to the REPL.
    redirect_stdin(devnull)
    output = process_output(relay)
    redirect_stdout(output)
    redirect_stderr(output)
    ## TODO: `Base._redirect_io_global` is internal to Julia. `redirect_stdout` takes only a stream that the
    ## system knows too.
    foreach(k -> Base._redirect_io_global(REPLsStream(RelayStream(relay)), k), 0:2)
    route_streams!()
    return
end

# The stream for what C libraries and other programs print: the terminal of the relay, and on Windows, where Julia
# cannot open it, a pipe whose text goes to the relay.
# TODO: on Windows this text shows only once the thread of the REPL waits, so it can come late.
@static if Sys.iswindows()
    function process_output(relay::Relay)
        output = Pipe()
        Base.link_pipe!(output; reader_supports_async=true, writer_supports_async=false)
        errormonitor(@async while !eof(output.out)
            tell(relay, 'o', readavailable(output.out))
        end)
        ## C keeps what it prints to a pipe until it has 4 kB, unless it uses no buffer. Its three standard
        ## streams stand one after another in memory, 48 bytes each, and the second is the output.
        ## TODO: a library with a C runtime other than Julia's prints into the terminal where Julia
        ## started, over the text of the REPL.
        stream, unbuffered = @ccall(__iob_func()::Ptr{Cvoid}) + 48, Cint(4)
        @ccall setvbuf(stream::Ptr{Cvoid}, C_NULL::Ptr{UInt8}, unbuffered::Cint, 0::Csize_t)::Cint
        return output.in
    end
else
    process_output(relay::Relay) = in_terminal(relay) do device, _
        ## libuv opens the terminal again by its name, so the first descriptor can close.
        Base.TTY(RawFD(ccall(:dup, Cint, (Cint,), device)))
    end
end

# Give the REPL its terminal back, as Julia ends, once the terminal shows all that Julia printed.
function unshare_repl!()
    shared = SHARED[]
    (shared === nothing || shared.ended) && return
    shared.ended = true
    Libc.flush_cstdio()
    tell(shared.relay, 'x')
    try
        request(shared.app, "terminal/main", "terminal.detach", Dict{String,Any}())
    catch
        ## The desktop app ended, and gave the terminal back then.
    end
    redirect_stdio(; stdin=shared.streams[1], stdout=shared.streams[2], stderr=shared.streams[3])
    shared.repl.t.in_stream, shared.repl.t.out_stream, shared.repl.t.err_stream = shared.streams
    return
end
