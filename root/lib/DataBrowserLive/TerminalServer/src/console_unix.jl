# The terminal that this process runs in, on macOS and Linux, for the relay (`relay.jl`).

# What `wait_for_keys!` gives in place of a count of bytes.
const CLOSED = -1
const INTERRUPTED = -2

const POLLIN = Cshort(1)
struct PollFD
    fd::Cint
    events::Cshort
    revents::Cshort
end

"""
    Console

The terminal of this process: its `settings` from the start, and a pipe that ends a wait for keys,
as `wake` writes to it.
"""
struct Console
    settings::Vector{UInt8}
    wake_read::Cint
    wake_write::Cint
end

function own_console()::Console
    settings = zeros(UInt8, TERMIOS_SIZE)
    check(ccall(:tcgetattr, Cint, (Cint, Ptr{UInt8}), 0, settings), "tcgetattr")
    ends = zeros(Cint, 2)
    check(ccall(:pipe, Cint, (Ptr{Cint},), ends), "pipe")
    ## Ctrl+C in a program that the REPL runs arrives as an InterruptException, instead of ending this process.
    ccall(:jl_exit_on_sigint, Cvoid, (Cint,), 0)
    return Console(settings, ends[1], ends[2])
end

console_path(::Console)::String = (path = ccall(:ttyname, Ptr{UInt8}, (Cint,), 0); path == C_NULL ? "" : unsafe_string(path))

# Get each key as it comes, without the terminal showing it. The output keeps its settings, with which a line feed also returns to
# the first column.
function take_keys(console::Console)
    raw = copy(console.settings)
    ccall(:cfmakeraw, Cvoid, (Ptr{UInt8},), raw)
    output = Sys.isapple() ? (9:16) : (5:8)
    raw[output] = console.settings[output]
    ccall(:tcsetattr, Cint, (Cint, Cint, Ptr{UInt8}), 0, TCSANOW, raw)
    return nothing
end

# Give the terminal the settings with which this process got it, for a program that starts in it.
leave_keys(console::Console) = (ccall(:tcsetattr, Cint, (Cint, Cint, Ptr{UInt8}), 0, TCSANOW, console.settings); nothing)

wake(console::Console) = (@ccall write(console.wake_write::Cint, UInt8[0]::Ptr{UInt8}, 1::Csize_t)::Cssize_t; nothing)

"""
    wait_for_keys!(console, bytes, reading::Bool) -> Int

Wait for keys, copy them into `bytes` and give their count; 0 after `wake`. Without `reading`, leave
the keys to another process, and wait for `wake` or Ctrl+C alone. Give `INTERRUPTED` after Ctrl+C,
and `CLOSED` once the terminal closed.
"""
function wait_for_keys!(console::Console, bytes::Vector{UInt8}, reading::Bool)::Int
    try
        fds = [PollFD(reading ? 0 : -1, POLLIN, 0), PollFD(console.wake_read, POLLIN, 0)]
        ready = GC.@preserve fds @ccall gc_safe=true poll(pointer(fds)::Ptr{PollFD}, 2::Culong, (-1)::Cint)::Cint
        ready <= 0 && return 0
        if fds[2].revents != 0
            waste = zeros(UInt8, 64)
            GC.@preserve waste @ccall read(console.wake_read::Cint, pointer(waste)::Ptr{UInt8}, 64::Csize_t)::Cssize_t
            return 0
        end
        count = GC.@preserve bytes @ccall read(0::Cint, pointer(bytes)::Ptr{UInt8}, length(bytes)::Csize_t)::Cssize_t
        return count > 0 ? Int(count) : CLOSED
    catch error
        error isa InterruptException || rethrow()
        return INTERRUPTED
    end
end

print_text(console::Console, text::String) = print_text(console, Vector{UInt8}(text))
function print_text(::Console, bytes::Vector{UInt8})
    written = 0
    while written < length(bytes)
        count = GC.@preserve bytes @ccall gc_safe=true write(1::Cint, (pointer(bytes) + written)::Ptr{UInt8}, (length(bytes) - written)::Csize_t)::Cssize_t
        count == -1 && Libc.errno() == Libc.EINTR && continue
        count <= 0 && return nothing
        written += Int(count)
    end
    return nothing
end

# Interrupt the process `pid`, and the programs that it runs, as Ctrl+C in its terminal does.
interrupt_process(pid::Int) = (ccall(:kill, Cint, (Cint, Cint), -ccall(:getpgid, Cint, (Cint,), pid), SIGINT); nothing)

# A process of this program with `--interrupt` interrupts on Windows only.
interrupt_console(::Int) = nothing
