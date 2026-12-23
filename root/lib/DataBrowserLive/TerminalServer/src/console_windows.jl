# The console that this process runs in, on Windows, for the relay (`relay.jl`) and for the terminal
# where Julia started, which the desktop app shares (`Attached`).

const KERNEL32 = "kernel32"
const INFINITE = UInt32(0xffffffff)
const WAIT_OBJECT_0 = UInt32(0)

# Throw the error of the Windows function `call` when it returned false.
function check_win(result::Integer, call::String)
    result == 0 && error(call * ": " * Libc.FormatMessage(Libc.GetLastError()))
    return result
end

# `text` in UTF-16 with a closing zero, as the wide functions of Windows take it.
wide(text::String)::Vector{UInt16} = push!(transcode(UInt16, text), 0x0000)

# What `wait_for_keys!` gives in place of a count of bytes.
const CLOSED = -1
const INTERRUPTED = -2

const GENERIC_READ_WRITE = UInt32(0xc0000000)
const SHARE_READ_WRITE = UInt32(3)
const OPEN_EXISTING = UInt32(3)
const INVALID_HANDLE = Ptr{Cvoid}(-1)
const UTF8 = UInt32(65001)
const KEY_EVENT = 0x0001
const VK_MENU = 0x0012
const CTRL_C_EVENT = UInt32(0)
const CREATE_NO_WINDOW = UInt32(0x08000000)
# The bits of the mode of the input that show the keys, collect a line and turn Ctrl+C into an event,
# and the one that gives special keys as escape sequences.
const COOKED_INPUT = UInt32(0x0007)
const VIRTUAL_TERMINAL_INPUT = UInt32(0x0200)
# The bits of the mode of the output that obey control characters and escape sequences.
const VIRTUAL_TERMINAL_OUTPUT = UInt32(0x0005)

"""
    Console

A console: the handles of its keys and of its screen, their modes and the code page from before, and
an event that ends a wait for keys, as `wake` sets it.
"""
mutable struct Console
    const input::Ptr{Cvoid}
    const output::Ptr{Cvoid}
    const input_mode::UInt32
    const output_mode::UInt32
    const code_page::UInt32
    const wake::Ptr{Cvoid}
    # The first half of a letter of two UTF-16 units, whose second half has not come yet.
    half::UInt16
end

open_console_file(name::String)::Ptr{Cvoid} = @ccall KERNEL32.CreateFileW(wide(name)::Ptr{UInt16}, GENERIC_READ_WRITE::UInt32,
    SHARE_READ_WRITE::UInt32, C_NULL::Ptr{Cvoid}, OPEN_EXISTING::UInt32, 0::UInt32, C_NULL::Ptr{Cvoid})::Ptr{Cvoid}

function console_mode(handle::Ptr{Cvoid})::UInt32
    mode = Ref{UInt32}(0)
    check_win(@ccall(KERNEL32.GetConsoleMode(handle::Ptr{Cvoid}, mode::Ref{UInt32})::Cint), "GetConsoleMode")
    return mode[]
end
set_console_mode(handle::Ptr{Cvoid}, mode::UInt32) = (@ccall(KERNEL32.SetConsoleMode(handle::Ptr{Cvoid}, mode::UInt32)::Cint); nothing)

# Open the console that this process is attached to.
function open_console()::Console
    input, output = open_console_file("CONIN\$"), open_console_file("CONOUT\$")
    (input == INVALID_HANDLE || output == INVALID_HANDLE) && error("the process has no console")
    event = @ccall KERNEL32.CreateEventW(C_NULL::Ptr{Cvoid}, 0::Cint, 0::Cint, C_NULL::Ptr{Cvoid})::Ptr{Cvoid}
    page = @ccall KERNEL32.GetConsoleOutputCP()::UInt32
    return Console(input, output, console_mode(input), console_mode(output), page, event, 0x0000)
end

# Whether Ctrl+C came as an event, which Windows sends on a thread of its own.
const CTRL_C = Threads.Atomic{Bool}(false)
const CTRL_C_WAKES = Ref{Ptr{Cvoid}}(C_NULL)
function on_ctrl_c(event::UInt32)::Cint
    event == CTRL_C_EVENT || return Cint(0)
    CTRL_C[] = true
    CTRL_C_WAKES[] == C_NULL || @ccall KERNEL32.SetEvent(CTRL_C_WAKES[]::Ptr{Cvoid})::Cint
    return Cint(1)
end

"""
    ignore_interrupts()

Go on after Ctrl+C in the console that this process shares, such as the one of the Julia process that
started DataBrowserLive. The processes that this one starts still get Ctrl+C.
"""
ignore_interrupts() = (@ccall(KERNEL32.SetConsoleCtrlHandler(@cfunction(on_ctrl_c, Cint, (UInt32,))::Ptr{Cvoid}, 1::Cint)::Cint); nothing)

function own_console()::Console
    console = open_console()
    CTRL_C_WAKES[] = console.wake
    ignore_interrupts()
    return console
end

console_path(::Console)::String = ""

# Get each key as it comes, without the console showing it, and print UTF-8 with escape sequences.
function take_keys(console::Console)
    set_console_mode(console.input, (console.input_mode & ~COOKED_INPUT) | VIRTUAL_TERMINAL_INPUT)
    set_console_mode(console.output, console.output_mode | VIRTUAL_TERMINAL_OUTPUT)
    @ccall KERNEL32.SetConsoleOutputCP(UTF8::UInt32)::Cint
    return nothing
end

# Give the console the modes that it had before.
function leave_keys(console::Console)
    set_console_mode(console.input, console.input_mode)
    set_console_mode(console.output, console.output_mode)
    @ccall KERNEL32.SetConsoleOutputCP(console.code_page::UInt32)::Cint
    return nothing
end

wake(console::Console) = (@ccall(KERNEL32.SetEvent(console.wake::Ptr{Cvoid})::Cint); nothing)

"""
    wait_for_keys!(console, bytes, reading::Bool) -> Int

Wait for keys, copy them into `bytes` and give their count; 0 after `wake`, and after an event of the
console that is no key. Without `reading`, leave the keys to another process, and wait for `wake` or
Ctrl+C alone. Give `INTERRUPTED` after Ctrl+C, and `CLOSED` once the console closed.
"""
function wait_for_keys!(console::Console, bytes::Vector{UInt8}, reading::Bool)::Int
    handles = Ptr{Cvoid}[console.wake, console.input]
    found = GC.@preserve handles @ccall gc_safe=true KERNEL32.WaitForMultipleObjects((reading ? 2 : 1)::UInt32,
        pointer(handles)::Ptr{Ptr{Cvoid}}, 0::Cint, INFINITE::UInt32)::UInt32
    found == WAIT_OBJECT_0 && return Threads.atomic_xchg!(CTRL_C, false) && !reading ? INTERRUPTED : 0
    found == WAIT_OBJECT_0 + 1 || return CLOSED
    ## An INPUT_RECORD takes 20 bytes: the kind of the event, then for a key whether it went down
    ## (at byte 4), how often it repeats (8), the key (10) and its letter in UTF-16 (14). A letter
    ## takes at most 3 bytes in UTF-8, so the keys of these records fit unless they repeat.
    records = zeros(UInt8, 20 * min(256, length(bytes) ÷ 4))
    count = Ref{UInt32}(0)
    ok = GC.@preserve records @ccall KERNEL32.ReadConsoleInputW(console.input::Ptr{Cvoid}, pointer(records)::Ptr{UInt8},
        (length(records) ÷ 20)::UInt32, count::Ref{UInt32})::Cint
    ok == 0 && return CLOSED
    units = UInt16[]
    console.half == 0 || push!(units, console.half)
    console.half = 0x0000
    GC.@preserve records for i in 0:Int(count[])-1
        record = pointer(records) + 20i
        unsafe_load(Ptr{UInt16}(record)) == KEY_EVENT || continue
        down = unsafe_load(Ptr{Int32}(record + 4)) != 0
        unit = unsafe_load(Ptr{UInt16}(record + 14))
        ## A letter typed by its number with Alt comes as Alt goes up.
        (unit != 0 && (down || unsafe_load(Ptr{UInt16}(record + 10)) == VK_MENU)) || continue
        append!(units, fill(unit, max(1, unsafe_load(Ptr{UInt16}(record + 8)))))
    end
    !isempty(units) && 0xd800 <= last(units) < 0xdc00 && (console.half = pop!(units))
    typed = transcode(UInt8, units)
    kept = min(length(typed), length(bytes))
    copyto!(bytes, 1, typed, 1, kept)
    return kept
end

print_text(console::Console, text::String) = print_text(console, Vector{UInt8}(text))
function print_text(console::Console, bytes::Vector{UInt8})
    written = 0
    while written < length(bytes)
        count = Ref{UInt32}(0)
        ok = GC.@preserve bytes @ccall gc_safe=true KERNEL32.WriteFile(console.output::Ptr{Cvoid}, (pointer(bytes) + written)::Ptr{UInt8},
            UInt32(min(length(bytes) - written, 16 << 10))::UInt32, count::Ref{UInt32}, C_NULL::Ptr{Cvoid})::Cint
        (ok == 0 || count[] == 0) && return nothing
        written += Int(count[])
    end
    return nothing
end

"""
    interrupt_process(pid::Int)

Interrupt the process `pid`, and the programs that it runs, as Ctrl+C in its console does. A process
sends Ctrl+C to its own console only, so this starts a second process of this program, with the same
arguments and `--interrupt`, which goes to the console of `pid` and sends it there.
"""
function interrupt_process(pid::Int)
    line = wide(unsafe_wide(@ccall KERNEL32.GetCommandLineW()::Ptr{UInt16}) * " --interrupt " * string(pid))
    startup, information = zeros(UInt8, 104), zeros(UInt8, 24)
    GC.@preserve line startup information begin
        unsafe_store!(Ptr{UInt32}(pointer(startup)), UInt32(104))
        ok = @ccall KERNEL32.CreateProcessW(C_NULL::Ptr{UInt16}, pointer(line)::Ptr{UInt16}, C_NULL::Ptr{Cvoid}, C_NULL::Ptr{Cvoid}, 0::Cint,
            CREATE_NO_WINDOW::UInt32, C_NULL::Ptr{Cvoid}, C_NULL::Ptr{UInt16}, pointer(startup)::Ptr{UInt8}, pointer(information)::Ptr{UInt8})::Cint
        h = unsafe_load(Ptr{Ptr{Cvoid}}(pointer(information))); code = Ref{UInt32}(0)
        waited = @ccall KERNEL32.WaitForSingleObject(h::Ptr{Cvoid}, 7000::UInt32)::UInt32
        @ccall KERNEL32.GetExitCodeProcess(h::Ptr{Cvoid}, code::Ref{UInt32})::Cint
        open(io -> println(io, "created ", ok, " waited ", waited, " code ", code[], " line ", transcode(String, line)), get(ENV, "TRIAL_LOG", "nul"), "a")
        ok == 0 && return nothing
        @ccall KERNEL32.CloseHandle(unsafe_load(Ptr{Ptr{Cvoid}}(pointer(information)))::Ptr{Cvoid})::Cint
        @ccall KERNEL32.CloseHandle(unsafe_load(Ptr{Ptr{Cvoid}}(pointer(information) + 8))::Ptr{Cvoid})::Cint
    end
    return nothing
end

# The text at `pointer`, in UTF-16 with a closing zero.
function unsafe_wide(pointer::Ptr{UInt16})::String
    count = 0
    while unsafe_load(pointer, count + 1) != 0
        count += 1
    end
    return transcode(String, copy(unsafe_wrap(Vector{UInt16}, pointer, count)))
end

# Send Ctrl+C to the processes of the console of `pid`, as the second process of `interrupt_process`.
function interrupt_console(pid::Int)
    note(text) = open(io -> println(io, text), get(ENV, "TRIAL_LOG", "nul"), "a")
    note("start " * string(pid))
    @ccall KERNEL32.FreeConsole()::Cint
    check_win(@ccall(KERNEL32.AttachConsole(UInt32(pid)::UInt32)::Cint), "AttachConsole")
    note("attached")
    ignore_interrupts()
    list = zeros(UInt32, 64); n = @ccall KERNEL32.GetConsoleProcessList(list::Ptr{UInt32}, 64::UInt32)::UInt32
    note(string(list[1:n]))
    note(string(@ccall KERNEL32.GenerateConsoleCtrlEvent(CTRL_C_EVENT::UInt32, 0::UInt32)::Cint))
    ## Windows sends the event to the processes of the console while this one is still in it.
    Reseau.IOPoll.sleep(0.2)
    return nothing
end
