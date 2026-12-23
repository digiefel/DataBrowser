# The PTY of Windows: a *pseudo console*, ConPTY. Windows runs a helper process, conhost, between two
# pipes. The terminal's process reads and writes the console as if a window showed it, and conhost
# turns that into the bytes of a terminal, with the same escape sequences as on macOS and Linux:
#
# ```text
#     server ── input pipe  ──▶ conhost ══ pseudo console ══ the process (powershell, julia, ...)
#            ◀── output pipe ──
# ```
#
# Reseau's poller waits only on sockets on Windows, and these pipes do not support waiting without
# blocking. So each terminal has two threads of the operating system that block: one reads the
# output pipe and passes each piece to the server through a channel, and one waits for the process
# to exit and then closes the pseudo console, which ends the output. Julia runs the code of these
# threads as foreign threads that it adopts.

const PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE = UInt(0x00020016)
const EXTENDED_STARTUPINFO_PRESENT = UInt32(0x00080000)
const CREATE_UNICODE_ENVIRONMENT = UInt32(0x00000400)
const STARTF_USESTDHANDLES = UInt32(0x00000100)
# The size of STARTUPINFOEXW on 64-bit Windows: STARTUPINFOW (104 bytes), then a pointer to the
# list of attributes.
const STARTUPINFOEX_SIZE = 112
# The size in bytes of the pieces of output that a reading thread passes on.
const PIECE = 64 << 10

# A size of the console in cells, as Windows takes it: columns, then rows.
struct Coord
    x::Int16
    y::Int16
end

"""
    ConsoleProcess

A process on a pseudo console. `console` is the pseudo console, `process` the handle of the process
and `pid` its number. The server writes the keys to `input` and the reading thread reads `output`
and puts each piece into `pieces`, then an empty piece at the end. `closed` becomes true once the
pseudo console is closed.
"""
mutable struct ConsoleProcess
    const console::Ptr{Cvoid}
    const process::Ptr{Cvoid}
    const pid::UInt32
    const input::Ptr{Cvoid}
    const output::Ptr{Cvoid}
    const pieces::Channel{Vector{UInt8}}
    @atomic closed::Bool
end

# The processes whose threads run, by the number that each thread gets as its argument.
const CONSOLES = Dict{UInt,ConsoleProcess}()
const CONSOLES_LOCK = ReentrantLock()
const NEXT_CONSOLE = Threads.Atomic{UInt}(1)

# The process of the thread whose argument is `key`.
console_of(key::Ptr{Cvoid})::ConsoleProcess = @lock CONSOLES_LOCK CONSOLES[UInt(key)]

# The body of the reading thread: pass on the output until the pipe breaks, which happens when the
# pseudo console closes.
function read_console(key::Ptr{Cvoid})::UInt32
    process = console_of(key)
    while true
        piece = Vector{UInt8}(undef, PIECE)
        count = Ref{UInt32}(0)
        ok = GC.@preserve piece @ccall gc_safe=true KERNEL32.ReadFile(
            process.output::Ptr{Cvoid}, pointer(piece)::Ptr{UInt8}, UInt32(PIECE)::UInt32,
            count::Ref{UInt32}, C_NULL::Ptr{Cvoid})::Cint
        (ok == 0 || count[] == 0) && break
        put!(process.pieces, resize!(piece, Int(count[])))
    end
    put!(process.pieces, UInt8[])
    return UInt32(0)
end

# The body of the waiting thread: once the process exits, close the pseudo console, so that conhost
# ends and the output pipe breaks.
function wait_console(key::Ptr{Cvoid})::UInt32
    process = console_of(key)
    @ccall gc_safe=true KERNEL32.WaitForSingleObject(process.process::Ptr{Cvoid}, INFINITE::UInt32)::UInt32
    close_console(process)
    return UInt32(0)
end

# Close the pseudo console once. Its processes get the event that closing a console window sends.
function close_console(process::ConsoleProcess)
    _, first = @atomicreplace process.closed false => true
    first && @ccall gc_safe=true KERNEL32.ClosePseudoConsole(process.console::Ptr{Cvoid})::Cvoid
    return nothing
end

# Start a thread of the operating system that runs `body` with the argument `key`.
function start_thread(body::Ptr{Cvoid}, key::UInt)
    thread = @ccall KERNEL32.CreateThread(C_NULL::Ptr{Cvoid}, 0::Csize_t, body::Ptr{Cvoid},
                                          Ptr{Cvoid}(key)::Ptr{Cvoid}, 0::UInt32, C_NULL::Ptr{Cvoid})::Ptr{Cvoid}
    check_win(UInt(thread), "CreateThread")
    @ccall KERNEL32.CloseHandle(thread::Ptr{Cvoid})::Cint
    return nothing
end

# `argument` quoted for the command line of Windows, which the C runtime of the process splits
# again: quotes around it, and backslashes doubled before a quote.
function quote_argument(argument::String)::String
    !isempty(argument) && !any(c -> c == ' ' || c == '\t' || c == '"', argument) && return argument
    quoted = IOBuffer()
    write(quoted, '"')
    backslashes = 0
    for c in argument
        if c == '\\'
            backslashes += 1
        elseif c == '"'
            write(quoted, "\\"^(2backslashes + 1), '"')
            backslashes = 0
        else
            write(quoted, "\\"^backslashes, c)
            backslashes = 0
        end
    end
    write(quoted, "\\"^(2backslashes), '"')
    return String(take!(quoted))
end

"""
    spawn(command, args, folder, env, rows, columns) -> ConsoleProcess

Start `command`, found on the `PATH`, with the arguments `args`, in the folder `folder`, with the
variables `env` added to the server's environment, on a new pseudo console of `rows` by `columns`
cells.
"""
function spawn(command::String, args::Vector{String}, folder::String, env::Dict{String,String}, rows::Int, columns::Int)::ConsoleProcess
    ## The process side of each pipe goes to conhost, which keeps its own copy.
    input_read, input_write = Ref{Ptr{Cvoid}}(C_NULL), Ref{Ptr{Cvoid}}(C_NULL)
    output_read, output_write = Ref{Ptr{Cvoid}}(C_NULL), Ref{Ptr{Cvoid}}(C_NULL)
    check_win(@ccall(KERNEL32.CreatePipe(input_read::Ref{Ptr{Cvoid}}, input_write::Ref{Ptr{Cvoid}}, C_NULL::Ptr{Cvoid}, 0::UInt32)::Cint), "CreatePipe")
    check_win(@ccall(KERNEL32.CreatePipe(output_read::Ref{Ptr{Cvoid}}, output_write::Ref{Ptr{Cvoid}}, C_NULL::Ptr{Cvoid}, 0::UInt32)::Cint), "CreatePipe")
    console = Ref{Ptr{Cvoid}}(C_NULL)
    result = @ccall KERNEL32.CreatePseudoConsole(Coord(columns, rows)::Coord, input_read[]::Ptr{Cvoid},
                                                 output_write[]::Ptr{Cvoid}, 0::UInt32, console::Ref{Ptr{Cvoid}})::Int32
    @ccall KERNEL32.CloseHandle(input_read[]::Ptr{Cvoid})::Cint
    @ccall KERNEL32.CloseHandle(output_write[]::Ptr{Cvoid})::Cint
    if result != 0
        @ccall KERNEL32.CloseHandle(input_write[]::Ptr{Cvoid})::Cint
        @ccall KERNEL32.CloseHandle(output_read[]::Ptr{Cvoid})::Cint
        error("CreatePseudoConsole: error 0x" * string(reinterpret(UInt32, result); base=16))
    end

    ## The process starts attached to the pseudo console, through a list with one attribute.
    size = Ref{Csize_t}(0)
    @ccall KERNEL32.InitializeProcThreadAttributeList(C_NULL::Ptr{Cvoid}, 1::UInt32, 0::UInt32, size::Ref{Csize_t})::Cint
    attributes = zeros(UInt8, size[])
    startup = zeros(UInt8, STARTUPINFOEX_SIZE)
    information = zeros(UInt8, 24)  # PROCESS_INFORMATION: two handles, then two numbers
    variables = merge(Dict{String,String}(ENV), env)
    ## Windows wants the variables sorted by name, without regard to case.
    environment = UInt16[]
    for key in sort!(collect(keys(variables)); by=uppercase)
        append!(environment, wide(key * "=" * variables[key]))
    end
    push!(environment, 0x0000)
    line = IOBuffer()
    write(line, quote_argument(command))
    for argument in args
        write(line, ' ', quote_argument(argument))
    end
    command_line = wide(String(take!(line)))
    directory = wide(folder)
    created = false
    try
        GC.@preserve attributes startup information environment command_line directory begin
            check_win(@ccall(KERNEL32.InitializeProcThreadAttributeList(pointer(attributes)::Ptr{UInt8}, 1::UInt32, 0::UInt32, size::Ref{Csize_t})::Cint), "InitializeProcThreadAttributeList")
            check_win(@ccall(KERNEL32.UpdateProcThreadAttribute(pointer(attributes)::Ptr{UInt8}, 0::UInt32, PROC_THREAD_ATTRIBUTE_PSEUDOCONSOLE::UInt,
                                                                 console[]::Ptr{Cvoid}, Csize_t(sizeof(Ptr{Cvoid}))::Csize_t, C_NULL::Ptr{Cvoid}, C_NULL::Ptr{Cvoid})::Cint), "UpdateProcThreadAttribute")
            unsafe_store!(Ptr{UInt32}(pointer(startup)), UInt32(STARTUPINFOEX_SIZE))
            ## Without standard handles of its own, the process would write to the server's.
            unsafe_store!(Ptr{UInt32}(pointer(startup) + 60), STARTF_USESTDHANDLES)
            unsafe_store!(Ptr{Ptr{UInt8}}(pointer(startup) + 104), pointer(attributes))
            check_win(@ccall(KERNEL32.CreateProcessW(C_NULL::Ptr{UInt16}, pointer(command_line)::Ptr{UInt16}, C_NULL::Ptr{Cvoid}, C_NULL::Ptr{Cvoid},
                                                     0::Cint, (EXTENDED_STARTUPINFO_PRESENT | CREATE_UNICODE_ENVIRONMENT)::UInt32,
                                                     pointer(environment)::Ptr{UInt16}, pointer(directory)::Ptr{UInt16},
                                                     pointer(startup)::Ptr{UInt8}, pointer(information)::Ptr{UInt8})::Cint), "CreateProcessW " * command)
            created = true
            @ccall KERNEL32.DeleteProcThreadAttributeList(pointer(attributes)::Ptr{UInt8})::Cvoid
        end
    finally
        if !created
            @ccall KERNEL32.ClosePseudoConsole(console[]::Ptr{Cvoid})::Cvoid
            @ccall KERNEL32.CloseHandle(input_write[]::Ptr{Cvoid})::Cint
            @ccall KERNEL32.CloseHandle(output_read[]::Ptr{Cvoid})::Cint
        end
    end
    handle = GC.@preserve information unsafe_load(Ptr{Ptr{Cvoid}}(pointer(information)))
    thread = GC.@preserve information unsafe_load(Ptr{Ptr{Cvoid}}(pointer(information) + 8))
    pid = GC.@preserve information unsafe_load(Ptr{UInt32}(pointer(information) + 16))
    @ccall KERNEL32.CloseHandle(thread::Ptr{Cvoid})::Cint

    process = ConsoleProcess(console[], handle, pid, input_write[], output_read[], Channel{Vector{UInt8}}(Inf), false)
    key = Threads.atomic_add!(NEXT_CONSOLE, UInt(1))
    @lock CONSOLES_LOCK CONSOLES[key] = process
    start_thread(@cfunction(read_console, UInt32, (Ptr{Cvoid},)), key)
    start_thread(@cfunction(wait_console, UInt32, (Ptr{Cvoid},)), key)
    return process
end

"""
    read_output!(process::ConsoleProcess, bytes::Vector{UInt8}) -> Int

Wait for output of `process`, copy it into `bytes`, and return its length; 0 once the pseudo
console has closed and its output has ended.
"""
function read_output!(process::ConsoleProcess, bytes::Vector{UInt8})::Int
    piece = take!(process.pieces)
    length(piece) <= length(bytes) || error("a piece of output is longer than the buffer")
    copyto!(bytes, piece)
    return length(piece)
end

"""
    write_input(process::ConsoleProcess, bytes::Vector{UInt8})

Write `bytes` to the pseudo console, as if the user typed them. conhost reads its input all the
time, so the write returns at once.
"""
function write_input(process::ConsoleProcess, bytes::Vector{UInt8})
    written = 0
    while written < length(bytes)
        count = Ref{UInt32}(0)
        ok = GC.@preserve bytes @ccall gc_safe=true KERNEL32.WriteFile(
            process.input::Ptr{Cvoid}, (pointer(bytes) + written)::Ptr{UInt8}, UInt32(length(bytes) - written)::UInt32,
            count::Ref{UInt32}, C_NULL::Ptr{Cvoid})::Cint
        check_win(ok, "WriteFile")
        written += Int(count[])
    end
    return nothing
end

"""
    resize(process::ConsoleProcess, rows::Integer, columns::Integer)

Give the pseudo console of `process` a new size.
"""
function resize(process::ConsoleProcess, rows::Integer, columns::Integer)
    @atomic(process.closed) && return nothing
    @ccall KERNEL32.ResizePseudoConsole(process.console::Ptr{Cvoid}, Coord(columns, rows)::Coord)::Int32
    return nothing
end

"""
    exited(process::ConsoleProcess) -> Union{Exit, Nothing}

How `process` ended, or `nothing` while it runs. The call never waits.
"""
function exited(process::ConsoleProcess)::Union{Exit,Nothing}
    @ccall(KERNEL32.WaitForSingleObject(process.process::Ptr{Cvoid}, 0::UInt32)::UInt32) == WAIT_OBJECT_0 || return nothing
    code = Ref{UInt32}(0)
    check_win(@ccall(KERNEL32.GetExitCodeProcess(process.process::Ptr{Cvoid}, code::Ref{UInt32})::Cint), "GetExitCodeProcess")
    return Exit(Int(code[]), nothing)
end

"""
    hang_up(process::ConsoleProcess)

Close the pseudo console, which sends its processes the event of a console window that closes.
"""
hang_up(process::ConsoleProcess) = close_console(process)

"""
    close_terminal(process::ConsoleProcess)

Close the pipes and the handle of the process, after the process has exited and its output has
ended.
"""
function close_terminal(process::ConsoleProcess)
    @lock CONSOLES_LOCK filter!(entry -> entry.second !== process, CONSOLES)
    for handle in (process.input, process.output, process.process)
        @ccall KERNEL32.CloseHandle(handle::Ptr{Cvoid})::Cint
    end
    return nothing
end

# The type of a terminal's process on this system.
const TerminalProcess = ConsoleProcess

# The shell that a terminal runs when its request names no command: PowerShell, whose prompt also
# sends the current folder as an OSC 7 sequence, after the user's profile has set the prompt.
default_shell()::String = "powershell.exe"
default_arguments()::Vector{String} = String["-NoLogo", "-NoExit", "-Command", raw"""
    $databrowserPrompt = $function:prompt
    function prompt {
        $folder = $executionContext.SessionState.Path.CurrentLocation.ProviderPath -replace '\\', '/'
        "$([char]27)]7;file:///$folder$([char]7)" + (& $databrowserPrompt)
    }"""]

"""
    current_folder(process::ConsoleProcess) -> String

The folder that `process` is in. Windows does not tell it, so the server learns it from the OSC 7
sequences that the process prints, and this gives "".
"""
current_folder(process::ConsoleProcess)::String = ""

# The *outer terminal*: the console of the user where a program such as Julia started, which
# `pty_unix.jl` describes. The server is a child of that program, so it is attached to the same console, and
# reads its keys on a thread of the operating system, as it reads the output of a pseudo console.

# What ends the modes that the text of the terminal set in the outer terminal: a pseudo console also
# asks for each key with its number, in a form of Windows alone.
const LAST_TEXT = IGNORE_FOCUS * "\e[?9001l"

"""
    Attached

The outer terminal. `console` is the console, and `keys` holds the pieces of keys that the reading
thread read, then an empty piece at the end. `in_use` says whether a person uses the outer terminal, and `written`
the position of the output that the outer terminal has. After `detached`, the outer terminal gets
nothing more.
"""
mutable struct Attached
    const console::Console
    const keys::Channel{Vector{UInt8}}
    in_use::Bool
    written::Int
    detached::Bool
end

# The outer terminal that the reading thread reads. A process has one console, so there is one at most.
const OUTER = Ref{Union{Attached,Nothing}}(nothing)

"""
    attach(path::String, pid::Integer) -> Attached

Take the console of the program `pid` as the outer terminal. `path` is empty on Windows.
"""
function attach(::String, pid::Integer)::Attached
    ## This fails when the server is in that console already.
    @ccall KERNEL32.AttachConsole(UInt32(pid)::UInt32)::Cint
    console = open_console()
    take_keys(console)
    attached = Attached(console, Channel{Vector{UInt8}}(Inf), true, 0, false)
    OUTER[] = attached
    start_thread(@cfunction(read_outer, UInt32, (Ptr{Cvoid},)), UInt(0))
    return attached
end

# The body of the reading thread of the outer terminal.
function read_outer(::Ptr{Cvoid})::UInt32
    attached = OUTER[]
    attached === nothing && return UInt32(0)
    bytes = Vector{UInt8}(undef, 4096)
    while !attached.detached
        count = wait_for_keys!(attached.console, bytes, true)
        count == CLOSED && break
        count > 0 && put!(attached.keys, bytes[1:count])
    end
    put!(attached.keys, UInt8[])
    return UInt32(0)
end

# The rows and columns of the window of the outer terminal.
function terminal_size(attached::Attached)::Tuple{Int,Int}
    ## CONSOLE_SCREEN_BUFFER_INFO: 11 numbers of 16 bits, of which 6 to 9 are the left, top, right and
    ## bottom cell that the window shows.
    info = zeros(Int16, 11)
    GC.@preserve info @ccall KERNEL32.GetConsoleScreenBufferInfo(attached.console.output::Ptr{Cvoid}, pointer(info)::Ptr{Int16})::Cint
    return Int(info[9]) - Int(info[7]) + 1, Int(info[8]) - Int(info[6]) + 1
end

# Write `bytes` to the outer terminal.
write_outer(attached::Attached, bytes::Vector{UInt8}) = print_text(attached.console, bytes)

"""
    read_keys!(attached::Attached, bytes::Vector{UInt8}) -> Int

Wait for keys of the outer terminal, copy them into `bytes` and return their count; 0 once the
outer terminal closed or was detached.
"""
function read_keys!(attached::Attached, bytes::Vector{UInt8})::Int
    keys = take!(attached.keys)
    copyto!(bytes, keys)
    return length(keys)
end

# Give the outer terminal back its modes, and end the wait for its keys.
close_outer(attached::Attached) = (leave_keys(attached.console); wake(attached.console))
