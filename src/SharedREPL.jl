# The REPL that runs in the terminal where Julia started, shown in the windows too, as the terminal
# `terminal/main` of the desktop app DataBrowserLive. The terminal and every window show the same
# text, the same half-typed line, and take keys. The desktop app makes a PTY, a terminal device that
# Julia uses in place of the terminal where it started, and passes the keys and the text along:
#
#     the terminal ──keys──▶ ┌─────────────┐            ┌─────┐
#     each window  ──keys──▶ │ desktop app │ ── master ═│ PTY │═ stdin, stdout and stderr of Julia,
#     the terminal ◀──text── │             │            └─────┘  and of the processes that it runs
#     each window  ◀──text── └─────────────┘
#
# The desktop app also gives the PTY the size of the side that a person uses, and sends Ctrl+C as a
# signal while Julia evaluates. `TerminalServer` describes how. After a change of size, Julia draws
# its prompt again for the new width.
#
# TODO: Windows, where the desktop app cannot make the PTY yet.
# TODO: a REPL that starts after the browser opens, as with `julia -i browser.jl`, is not shared.
# TODO: a program that reads the keys from `/dev/tty`, such as `sudo` in the shell mode, gets only
# some of the keys of the terminal, and none of those of a window.

import REPL

const O_RDWR = Cint(2)
const O_NOCTTY = Sys.isapple() ? Cint(0x20000) : Cint(0o400)
const F_SETFD, FD_CLOEXEC = Cint(2), Cint(1)
# The settings of a terminal device, `struct termios`: more bytes than any system uses, the place of
# the word of its local flags, and in it the flag with which Ctrl+C sends a signal.
const TERMIOS_SIZE = 256
const LOCAL_FLAGS, ISIG = Sys.isapple() ? (25, 0x80) : (13, 0x01)

# The REPL of the terminal, `repl`, which uses the PTY `device` of the desktop app `app`. `streams`
# are the streams of Julia before the sharing.
mutable struct SharedTerminal
    const repl::REPL.LineEditREPL
    const streams::NTuple{3,IO}
    const device::Cint
    const app::DesktopApp
    ended::Bool
end

# The shared REPL, once a browser opened. Julia has one, and each window can show it.
const SHARED = Ref{Union{Nothing,SharedTerminal}}(nothing)

"""
    share_repl!(app::DesktopApp) -> Union{SharedTerminal, Nothing}

Show the REPL of this Julia process as the terminal `terminal/main` of the desktop app `app`, which
the terminal where Julia started keeps showing. Give `nothing` when Julia runs no REPL in a
terminal, as in a script. The REPL stays shared until Julia ends.
"""
function share_repl!(app::DesktopApp)::Union{SharedTerminal,Nothing}
    SHARED[] === nothing || return SHARED[]
    repl = isdefined(Base, :active_repl) ? Base.active_repl : nothing
    (Sys.iswindows() || !(repl isa REPL.LineEditREPL) || !(repl.t isa REPL.Terminals.TTYTerminal)) && return nothing
    t = repl.t
    usual(stream) = stream isa REPLsStream ? getfield(stream, :usual) : stream
    all(stream -> usual(stream) isa Base.TTY, (t.in_stream, t.out_stream, t.err_stream, stdin, stdout, stderr)) || return nothing
    path = ccall(:ttyname, Ptr{UInt8}, (Cint,), Base._fd(t.in_stream))
    path == C_NULL && return nothing

    ## Julia stops reading the terminal, which the desktop app reads from now on; the keys typed
    ## before go first.
    ccall(:uv_read_stop, Cint, (Ptr{Cvoid},), t.in_stream)
    early = bytesavailable(t.in_stream) > 0 ? readavailable(t.in_stream) : UInt8[]
    device = try
        attached = request(app, "terminal/main", "terminal.attach",
            Dict{String,Any}("terminal" => unsafe_string(path), "pid" => getpid(), "limit" => REPL_LIMIT))
        fd = ccall(:open, Cint, (Cstring, Cint), attached["device"], O_RDWR | O_NOCTTY)
        fd == -1 && error("cannot open ", attached["device"])
        fd
    catch error
        Base.start_reading(t.in_stream)
        @warn "The REPL is not shared with the windows" exception = error
        return nothing
    end
    ## The processes that Julia starts get the PTY through its standard streams only.
    @ccall fcntl(device::Cint, F_SETFD::Cint; FD_CLOEXEC::Cint)::Cint
    shared = SHARED[] = SharedTerminal(repl, (t.in_stream, t.out_stream, t.err_stream), device, app, false)
    use_streams!(repl, ntuple(_ -> Base.TTY(RawFD(ccall(:dup, Cint, (Cint,), device))), 3))
    isempty(early) || HTTP.WebSockets.send(app.socket,
        MsgPack.pack(Dict("op" => "write", "address" => "terminal/main/input", "value" => Binary(early))))

    ## Draw the prompt again after each change of size.
    _, sizes = start(app, Dict{String,Any}("op" => "subscribe", "address" => "terminal/main/size"))
    errormonitor(Threads.@spawn foreach(_ -> redraw_prompt(shared), sizes))
    atexit(unshare_repl!)
    return shared
end

# Make `streams` the standard streams of Julia and those of the REPL.
function use_streams!(repl::REPL.LineEditREPL, streams::NTuple{3,IO})
    routed = stdout isa REPLsStream
    redirect_stdio(; stdin=streams[1], stdout=streams[2], stderr=streams[3])
    routed && route_output!()
    repl.t.in_stream, repl.t.out_stream, repl.t.err_stream = streams
    return
end

# Give the REPL its terminal back, as Julia ends, once the terminal shows all that Julia printed.
function unshare_repl!()
    shared = SHARED[]
    (shared === nothing || shared.ended) && return
    shared.ended = true
    @ccall gc_safe=true tcdrain(shared.device::Cint)::Cint
    use_streams!(shared.repl, shared.streams)
    try
        request(shared.app, "terminal/main", "terminal.detach", Dict{String,Any}())
    catch
        ## The desktop app ended, and gave the terminal back then.
    end
    return
end

# Draw the prompt again at the size that the PTY has now, unless the REPL evaluates. Julia knows how
# many rows the half-typed line took at the old width, while the terminal has laid them out again
# for the new one: Julia counts them again for the new width, in a buffer that nothing shows, before
# it draws.
function redraw_prompt(shared::SharedTerminal)
    state = shared.repl.mistate
    settings = zeros(UInt8, TERMIOS_SIZE)
    ccall(:tcgetattr, Cint, (Cint, Ptr{UInt8}), shared.device, settings)
    (state === nothing || settings[LOCAL_FLAGS] & ISIG != 0) && return
    @lock state.line_modify_lock begin
        mode = REPL.LineEdit.state(state)
        mode isa Union{REPL.LineEdit.PromptState,REPL.LineEdit.PrefixSearchState} || return
        REPL.LineEdit.refresh_multi_line(REPL.LineEdit.TerminalBuffer(IOBuffer()), REPL.LineEdit.terminal(mode), mode)
        REPL.LineEdit.refresh_line(state)
    end
    return
end
