# The REPL that runs in the terminal where Julia started, shown in the windows of the clients too, as
# `repl/main`. The terminal and every window show the same text, the same half-typed line, and take
# keys. A *PTY*, a terminal device that this process holds both ends of, lies between them and Julia:
#
#     the terminal ──keys──▶ ┌─────┐ ──▶ stdin of Julia
#     each window  ──keys──▶ │ PTY │
#     the terminal ◀──text── │     │ ◀── stdout and stderr of Julia and of the processes that it runs
#     each window  ◀──text── └─────┘
#
# The text of a terminal is laid out for one width, so the PTY has one size: the one of the side
# that a person uses, the terminal or a window. It changes when that side gets the keyboard focus,
# or with its first key where the terminal does not report its focus.
#
# Two threads of their own move the bytes, one in each direction, with system calls that wait. Julia
# waits for the PTY to pass on its text each time a prompt starts or ends, with every task of the
# event loop stopped, so a task could not be the one that passes it on.
#
# TODO: Windows.
# TODO: a REPL that starts after the browser opens, as with `julia -i browser.jl`, is not shared.
# TODO: a program that reads the keys from `/dev/tty`, such as `sudo` in the shell mode, gets only
# some of the keys of the terminal, and none of those of a window.

import REPL

const SIGINT = Cint(2)
const O_RDWR = Cint(2)
const O_NOCTTY = Sys.isapple() ? Cint(0x20000) : Cint(0o400)
const TCSANOW = Cint(0)
const TIOCGWINSZ = Sys.isapple() ? Culong(0x40087468) : Culong(0x5413)
const TIOCSWINSZ = Sys.isapple() ? Culong(0x80087467) : Culong(0x5414)
# The settings of a terminal device, `struct termios`: more bytes than any system uses, the place of
# the word of its local flags, and in it the flag with which Ctrl+C sends a signal.
const TERMIOS_SIZE = 256
const LOCAL_FLAGS, ISIG = Sys.isapple() ? (25, 0x80) : (13, 0x01)

# A terminal reports its focus after this text, as the keys `FOCUSED` and `UNFOCUSED`.
const REPORT_FOCUS = "\e[?1004h"
const IGNORE_FOCUS = "\e[?1004l"
const FOCUSED = "\e[I"
const UNFOCUSED = "\e[O"

struct WindowSize
    rows::Cushort
    columns::Cushort
    width::Cushort
    height::Cushort
end

# The rows and columns of the terminal device `fd`, and a call that sets them.
function window_size(fd::Cint)::Tuple{Int,Int}
    size = Ref(WindowSize(0, 0, 0, 0))
    @ccall ioctl(fd::Cint, TIOCGWINSZ::Culong; size::Ref{WindowSize})::Cint
    return size[].rows, size[].columns
end
window_size!(fd::Cint, rows::Int, columns::Int) =
    @ccall ioctl(fd::Cint, TIOCSWINSZ::Culong; WindowSize(rows, columns, 0, 0)::Ref{WindowSize})::Cint

# The device of the shared REPL. `terminal` is the terminal where Julia started, and `settings` what
# its settings were; `master` and `slave` are the ends of the PTY: keys go into `master`, and Julia
# reads them from `slave`. `streams` are the streams of Julia before the sharing.
mutable struct SharedTerminal
    const terminal::Cint
    const settings::Vector{UInt8}
    const master::Cint
    const slave::Cint
    const repl::REPL.LineEditREPL
    const streams::NTuple{3,IO}
    # What the threads leave for the task that tells the windows, which waits for `news`: the text
    # printed, and whether the size changed. An `AsyncCondition` would not do: while the REPL
    # computes, Julia runs no event loop. Its lock never makes a thread wait for a task.
    const news::Base.GenericCondition{Threads.SpinLock}
    const printed::Vector{UInt8}
    resized::Bool
    ended::Bool
end

# The shared REPL, once a browser opened. Julia has one, and each server shows it.
const SHARED = Ref{Union{Nothing,SharedTerminal}}(nothing)

# Write every byte to `fd`, from a thread that may wait.
function write_all(fd::Cint, bytes::Vector{UInt8})
    done = 0
    while done < length(bytes)
        n = GC.@preserve bytes @ccall gc_safe=true write(fd::Cint, (pointer(bytes) + done)::Ptr{UInt8}, (length(bytes) - done)::Csize_t)::Cssize_t
        n > 0 || Libc.errno() == Libc.EINTR || return false
        done += max(n, 0)
    end
    return true
end

function read_some(fd::Cint, buffer::Vector{UInt8})::Vector{UInt8}
    while true
        n = GC.@preserve buffer @ccall gc_safe=true read(fd::Cint, buffer::Ptr{UInt8}, length(buffer)::Csize_t)::Cssize_t
        n < 0 && Libc.errno() == Libc.EINTR && continue
        return buffer[1:max(n, 0)]
    end
end

# Whether Ctrl+C sends a signal: while the REPL evaluates, and not while it edits a line, where
# Ctrl+C is a key.
function sends_signals(shared::SharedTerminal)::Bool
    settings = zeros(UInt8, TERMIOS_SIZE)
    ccall(:tcgetattr, Cint, (Cint, Ptr{UInt8}), shared.slave, settings)
    return settings[LOCAL_FLAGS] & ISIG != 0
end

# Give `keys` to Julia. The PTY is not the terminal that the system knows of this process, so the
# signal of Ctrl+C comes from here, to the same processes: Julia and those that it runs.
function type!(shared::SharedTerminal, keys::Vector{UInt8})::Bool
    if 0x03 in keys && sends_signals(shared)
        ccall(:kill, Cint, (Cint, Cint), 0, SIGINT)
        keys = filter(!=(0x03), keys)
    end
    return write_all(shared.master, keys)
end
type!(shared::SharedTerminal, keys::AbstractString) = type!(shared, Vector{UInt8}(keys))

Base.size(shared::SharedTerminal) = window_size(shared.master)

# Give the PTY the size of the side that a person uses.
function resize!(shared::SharedTerminal, rows::Int, columns::Int)
    (rows, columns) == size(shared) && return
    rows > 0 && columns > 0 || return
    window_size!(shared.master, rows, columns)
    @lock shared.news begin
        shared.resized = true
        notify(shared.news)
    end
    return
end

# Wait for news, and give the text printed since the last call and whether the size changed.
function news!(shared::SharedTerminal)::Tuple{Vector{UInt8},Bool}
    @lock shared.news begin
        while isempty(shared.printed) && !shared.resized
            wait(shared.news)
        end
        found = (copy(shared.printed), shared.resized)
        empty!(shared.printed)
        shared.resized = false
        return found
    end
end

# The thread that passes on the keys of the terminal.
function relay_keys(::Ptr{Cvoid})::Cvoid
    shared = SHARED[]::SharedTerminal
    buffer = zeros(UInt8, 1 << 16)
    while !shared.ended
        keys = read_some(shared.terminal, buffer)
        shared.ended && break
        isempty(keys) && break
        text = String(copy(keys))
        ## The terminal loses the focus: the size stays until another side takes it.
        left = endswith(text, UNFOCUSED)
        left || resize!(shared, window_size(shared.terminal)...)
        if occursin(FOCUSED, text) || left
            keys = Vector{UInt8}(replace(text, FOCUSED => "", UNFOCUSED => ""))
        end
        isempty(keys) || type!(shared, keys) || break
    end
    return
end

# The thread that passes on what Julia prints.
function relay_text(::Ptr{Cvoid})::Cvoid
    shared = SHARED[]::SharedTerminal
    buffer = zeros(UInt8, 1 << 16)
    while true
        text = read_some(shared.master, buffer)
        isempty(text) && break
        write_all(shared.terminal, text)
        @lock shared.news begin
            append!(shared.printed, text)
            notify(shared.news)
        end
    end
    return
end

# Start a thread that runs `f` and belongs to none of the thread pools of Julia.
function start_thread(f::Ptr{Cvoid})
    ## The system keeps no reference to the thread, which ends with the process.
    thread = Ref{NTuple{2,UInt}}()
    result = ccall(:uv_thread_create, Cint, (Ptr{Cvoid}, Ptr{Cvoid}, Ptr{Cvoid}), thread, f, C_NULL)
    result == 0 || throw(Base._UVError("uv_thread_create", result))
    return
end

"""
    share_repl!() -> Union{SharedTerminal, Nothing}

Put a PTY between the REPL of this Julia process and the terminal where it runs, so that windows can
show the REPL too. Gives `nothing` when Julia runs no REPL in a terminal, as in a script. The REPL
stays shared until Julia ends or [`unshare_repl!`](@ref).
"""
function share_repl!()::Union{SharedTerminal,Nothing}
    SHARED[] === nothing || return SHARED[]
    repl = isdefined(Base, :active_repl) ? Base.active_repl : nothing
    (Sys.iswindows() || !(repl isa REPL.LineEditREPL) || !(repl.t isa REPL.Terminals.TTYTerminal)) && return nothing
    t = repl.t
    usual(stream) = stream isa REPLsStream ? getfield(stream, :usual) : stream
    all(stream -> usual(stream) isa Base.TTY, (t.in_stream, t.out_stream, t.err_stream, stdin, stdout, stderr)) || return nothing

    terminal = ccall(:open, Cint, (Cstring, Cint), "/dev/tty", O_RDWR | O_NOCTTY)
    terminal == -1 && return nothing
    settings = zeros(UInt8, TERMIOS_SIZE)
    ccall(:tcgetattr, Cint, (Cint, Ptr{UInt8}), terminal, settings)
    master, slave = Ref{Cint}(-1), Ref{Cint}(-1)
    if ccall(:openpty, Cint, (Ref{Cint}, Ref{Cint}, Ptr{Cvoid}, Ptr{UInt8}, Ref{WindowSize}), master, slave, C_NULL, settings, WindowSize(window_size(terminal)..., 0, 0)) == -1
        ccall(:close, Cint, (Cint,), terminal)
        return nothing
    end
    ## The processes that Julia starts get none of these.
    for fd in (terminal, master[], slave[])
        @ccall fcntl(fd::Cint, 2::Cint; 1::Cint)::Cint  # F_SETFD, FD_CLOEXEC
    end

    shared = SharedTerminal(terminal, settings, master[], slave[], repl, (t.in_stream, t.out_stream, t.err_stream),
        Base.GenericCondition{Threads.SpinLock}(), UInt8[], false, false)
    SHARED[] = shared
    try
        ## Julia stops reading the terminal; the keys typed before now go first.
        ccall(:uv_read_stop, Cint, (Ptr{Cvoid},), t.in_stream)
        early = bytesavailable(t.in_stream) > 0 ? readavailable(t.in_stream) : UInt8[]
        streams = ntuple(_ -> Base.TTY(RawFD(ccall(:dup, Cint, (Cint,), slave[]))), 3)
        raw = copy(settings)
        ccall(:cfmakeraw, Cvoid, (Ptr{UInt8},), raw)
        ccall(:tcsetattr, Cint, (Cint, Cint, Ptr{UInt8}), terminal, TCSANOW, raw)
        write_all(terminal, Vector{UInt8}(REPORT_FOCUS))
        start_thread(@cfunction(relay_text, Cvoid, (Ptr{Cvoid},)))
        start_thread(@cfunction(relay_keys, Cvoid, (Ptr{Cvoid},)))
        use_streams!(repl, streams)
        isempty(early) || type!(shared, early)
    catch error
        unshare_repl!()
        @warn "The REPL is not shared with the windows" exception = error
        return nothing
    end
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

"""
    unshare_repl!()

Give the REPL its terminal back, as before [`share_repl!`](@ref).
"""
function unshare_repl!()
    shared = SHARED[]
    (shared === nothing || shared.ended) && return
    shared.ended = true
    ## Wait until the terminal has what Julia printed.
    @ccall gc_safe=true tcdrain(shared.slave::Cint)::Cint
    Libc.systemsleep(0.02)
    use_streams!(shared.repl, shared.streams)
    write_all(shared.terminal, Vector{UInt8}(IGNORE_FOCUS))
    ccall(:tcsetattr, Cint, (Cint, Cint, Ptr{UInt8}), shared.terminal, TCSANOW, shared.settings)
    return
end

# Draw the prompt again at the size that the PTY has now.
# TODO: Julia counts the rows of the line at the old size. When a half-typed line takes more rows at
# the new one, its first row stays above the prompt; when it takes fewer, a line above can go.
function redraw_prompt(shared::SharedTerminal)
    state = shared.repl.mistate
    (state === nothing || sends_signals(shared)) && return
    @lock state.line_modify_lock REPL.LineEdit.refresh_line(state)
    return
end
