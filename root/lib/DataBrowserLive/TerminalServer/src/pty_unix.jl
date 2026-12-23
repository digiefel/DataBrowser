# The PTY of macOS and Linux: a device of the kernel, which `posix_openpt` creates.

const O_RDWR = Cint(2)
const O_NOCTTY = Sys.isapple() ? Cint(0x20000) : Cint(0o400)
const TIOCSWINSZ = Sys.isapple() ? Culong(0x80087467) : Culong(0x5414)
const POSIX_SPAWN_SETSIGDEF = Cshort(0x04)
const POSIX_SPAWN_SETSIGMASK = Cshort(0x08)
const POSIX_SPAWN_SETSID = Sys.isapple() ? Cshort(0x0400) : Cshort(0x80)
const SIGHUP = Cint(1)

# Throw the error of the system call `call` when it returned -1.
function check(result::Integer, call::String)
    result == -1 && error(call * ": " * Libc.strerror(Libc.errno()))
    return result
end

# Throw the error that a `posix_spawn` function returned.
function check_spawn(result::Integer, call::String)
    result == 0 || error(call * ": " * Libc.strerror(Int(result)))
    return result
end

"""
    PTYProcess

A process on a PTY. `master` is the server's end, `pid` the number of the process, and `fd` the
server's end as Reseau's poller waits on it.
"""
struct PTYProcess
    master::Cint
    pid::Cint
    fd::Reseau.IOPoll.FD
end

struct WindowSize
    rows::Cushort
    columns::Cushort
    width::Cushort
    height::Cushort
end

"""
    resize(process::PTYProcess, rows::Integer, columns::Integer)

Give the PTY of `process` a new size; the process gets the signal `SIGWINCH`.
"""
resize(process::PTYProcess, rows::Integer, columns::Integer) = resize(process.master, rows, columns)
resize(master::Cint, rows::Integer, columns::Integer) =
    ccall(:ioctl, Cint, (Cint, Culong, Ref{WindowSize}...), master, TIOCSWINSZ, WindowSize(rows, columns, 0, 0))

"""
    spawn(command, args, folder, env, rows, columns) -> PTYProcess

Start `command`, found on the `PATH` like a shell finds it, with the arguments `args`, in the
folder `folder`, with the variables `env` added to the server's environment, on a new PTY of
`rows` by `columns` cells. The process leads a session of its own, whose terminal is the PTY.
"""
function spawn(command::String, args::Vector{String}, folder::String, env::Dict{String,String}, rows::Int, columns::Int)::PTYProcess
    master = check(ccall(:posix_openpt, Cint, (Cint,), O_RDWR | O_NOCTTY), "posix_openpt")
    try
        check(ccall(:grantpt, Cint, (Cint,), master), "grantpt")
        check(ccall(:unlockpt, Cint, (Cint,), master), "unlockpt")
        ## The process never gets the server's end.
        check(ccall(:fcntl, Cint, (Cint, Cint, Cint...), master, 2, 1), "fcntl")  # F_SETFD, FD_CLOEXEC
        @static if Sys.isapple()
            ## macOS has no `ptsname_r`; its `ptsname` keeps the name in one buffer for every
            ## thread, and the server starts one process at a time.
            found = ccall(:ptsname, Ptr{UInt8}, (Cint,), master)
            found == C_NULL && error("ptsname: " * Libc.strerror(Libc.errno()))
            path = unsafe_string(found)
        else
            name = zeros(UInt8, 256)
            check(ccall(:ptsname_r, Cint, (Cint, Ptr{UInt8}, Csize_t), master, name, length(name)), "ptsname_r")
            path = unsafe_string(pointer(name))
        end
        ## On macOS a PTY has a size only while its process side is open, so the server keeps that side
        ## open until the process has it.
        side = check(ccall(:open, Cint, (Cstring, Cint), path, O_RDWR | O_NOCTTY), "open " * path)

        ## Room for the opaque structures of `posix_spawn`, which take 336 bytes on Linux and the
        ## size of a pointer on macOS, and for a set of signals.
        actions, attributes, signals = zeros(UInt8, 512), zeros(UInt8, 512), zeros(UInt8, 256)
        check_spawn(ccall(:posix_spawn_file_actions_init, Cint, (Ptr{UInt8},), actions), "posix_spawn_file_actions_init")
        check_spawn(ccall(:posix_spawnattr_init, Cint, (Ptr{UInt8},), attributes), "posix_spawnattr_init")
        try
            check(ccall(:fcntl, Cint, (Cint, Cint, Cint...), side, 2, 1), "fcntl")  # F_SETFD, FD_CLOEXEC
            check(resize(master, rows, columns), "ioctl")
            ## In a new session, the first terminal that the process opens becomes its terminal.
            check_spawn(ccall(:posix_spawn_file_actions_addopen, Cint, (Ptr{UInt8}, Cint, Cstring, Cint, Cushort), actions, 0, path, O_RDWR, 0), "posix_spawn_file_actions_addopen")
            check_spawn(ccall(:posix_spawn_file_actions_adddup2, Cint, (Ptr{UInt8}, Cint, Cint), actions, 0, 1), "posix_spawn_file_actions_adddup2")
            check_spawn(ccall(:posix_spawn_file_actions_adddup2, Cint, (Ptr{UInt8}, Cint, Cint), actions, 0, 2), "posix_spawn_file_actions_adddup2")
            check_spawn(ccall(:posix_spawn_file_actions_addchdir_np, Cint, (Ptr{UInt8}, Cstring), actions, folder), "posix_spawn_file_actions_addchdir_np")
            ## Every signal takes its default action and none is blocked, whatever the server does.
            check_spawn(ccall(:posix_spawnattr_setflags, Cint, (Ptr{UInt8}, Cshort), attributes, POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK), "posix_spawnattr_setflags")
            check(ccall(:sigfillset, Cint, (Ptr{UInt8},), signals), "sigfillset")
            check_spawn(ccall(:posix_spawnattr_setsigdefault, Cint, (Ptr{UInt8}, Ptr{UInt8}), attributes, signals), "posix_spawnattr_setsigdefault")
            check(ccall(:sigemptyset, Cint, (Ptr{UInt8},), signals), "sigemptyset")
            check_spawn(ccall(:posix_spawnattr_setsigmask, Cint, (Ptr{UInt8}, Ptr{UInt8}), attributes, signals), "posix_spawnattr_setsigmask")

            variables = merge(Dict{String,String}(ENV), Dict("TERM" => "xterm-256color"), env)
            environment = [key * "=" * value for (key, value) in variables]
            ## On macOS a terminal that `posix_spawn` opens does not become the one of the session, and
            ## the process would get no signal for Ctrl+C or a new size. So a shell opens the terminal
            ## again, which makes it the one of the session, and then becomes the command.
            @static if Sys.isapple()
                args = [["-c", "exec \"\$@\" <>\"\$0\" >&0 2>&0", path, command]; args]
                command = "/bin/sh"
            end
            arguments = [command; args]
            argv = Ptr{UInt8}[pointer.(arguments); C_NULL]
            envp = Ptr{UInt8}[pointer.(environment); C_NULL]
            pid = Ref{Cint}(0)
            GC.@preserve arguments environment begin
                check_spawn(ccall(:posix_spawnp, Cint, (Ref{Cint}, Cstring, Ptr{UInt8}, Ptr{UInt8}, Ptr{Ptr{UInt8}}, Ptr{Ptr{UInt8}}),
                    pid, command, actions, attributes, argv, envp), "posix_spawnp " * command)
            end
            fd = Reseau.IOPoll.FD(Reseau.SocketOps.SocketFD(master))
            Reseau.IOPoll.register!(fd)
            return PTYProcess(master, pid[], fd)
        finally
            ccall(:close, Cint, (Cint,), side)
            ccall(:posix_spawn_file_actions_destroy, Cint, (Ptr{UInt8},), actions)
            ccall(:posix_spawnattr_destroy, Cint, (Ptr{UInt8},), attributes)
        end
    catch
        ccall(:close, Cint, (Cint,), master)
        rethrow()
    end
end

"""
    exited(process::PTYProcess) -> Union{Exit, Nothing}

How `process` ended, or `nothing` while it runs. The call never waits.
"""
function exited(process::PTYProcess)::Union{Exit,Nothing}
    status = Ref{Cint}(0)
    found = ccall(:waitpid, Cint, (Cint, Ref{Cint}, Cint), process.pid, status, 1)  # WNOHANG
    found == 0 && return nothing
    found == -1 && return Exit(-1, nothing)
    signal = status[] & 0x7f
    signal == 0 && return Exit((status[] >> 8) & 0xff, nothing)
    return Exit(nothing, unsafe_string(ccall(:strsignal, Ptr{UInt8}, (Cint,), signal)) * ": " * string(signal))
end

"""
    hang_up(process::PTYProcess)

Send the process the signal `SIGHUP`, which a terminal sends when its window closes.
"""
hang_up(process::PTYProcess) = ccall(:kill, Cint, (Cint, Cint), process.pid, SIGHUP)

"""
    read_output!(process::PTYProcess, bytes::Vector{UInt8}) -> Int

Wait for output of `process`, copy it into `bytes`, and return its length; 0 once the process side
of the PTY has closed.
"""
function read_output!(process::PTYProcess, bytes::Vector{UInt8})::Int
    try
        return Reseau.IOPoll.read!(process.fd, bytes)
    catch
        ## Linux gives the error EIO once the process side of the PTY closes.
        return 0
    end
end

"""
    write_input(process::PTYProcess, bytes::Vector{UInt8})

Write `bytes` to the PTY, as if the user typed them.
"""
write_input(process::PTYProcess, bytes::Vector{UInt8}) = (Reseau.IOPoll.write!(process.fd, bytes); nothing)

"""
    close_terminal(process::PTYProcess)

Close the server's end of the PTY, after the process has exited.
"""
close_terminal(process::PTYProcess) = (close(process.fd); nothing)

# The type of a terminal's process on this system.
const TerminalProcess = PTYProcess

# The shell that a terminal runs when its request names no command: the user's login shell, with no
# arguments.
default_shell()::String = get(ENV, "SHELL", "sh")
default_arguments()::Vector{String} = String[]

"""
    current_folder(process::PTYProcess) -> String

The folder that `process` is in, as the operating system tells it, or "" when it cannot.
"""
function current_folder(process::PTYProcess)::String
    @static if Sys.isapple()
        ## proc_pidinfo with PROC_PIDVNODEPATHINFO gives two vnode_info_path structures, of 152 bytes
        ## of vnode_info then 1024 bytes of path each: the current folder, then the root folder.
        info = zeros(UInt8, 2352)
        count = ccall(:proc_pidinfo, Cint, (Cint, Cint, UInt64, Ptr{UInt8}, Cint), process.pid, 9, 0, info, length(info))
        count == length(info) || return ""
        return GC.@preserve info unsafe_string(pointer(info) + 152)
    else
        return try
            readlink("/proc/" * string(process.pid) * "/cwd")
        catch
            ""
        end
    end
end

# The *outer terminal*: the terminal emulator of the user, such as Ghostty, where a program such as Julia
# started. The program stops using it, and the server shows there what a terminal of its own shows,
# whose process is the relay of the REPL (`relay.jl`):
#
#     outer terminal ──keys──▶ ┌────────┐            ┌─────┐
#     each page      ──keys──▶ │ server │ ── master ═│ PTY │═ relay ◀──▶ Julia
#     outer terminal ◀──text── │        │            └─────┘
#     each page      ◀──text── └────────┘
#
# The text of a terminal is laid out for one width, so the PTY has one size: the one of the side
# that a person uses. The outer terminal takes it back when it gets the keyboard focus, or with its
# first key where it does not report its focus.

const TCSANOW = Cint(0)
const TIOCGWINSZ = Sys.isapple() ? Culong(0x40087468) : Culong(0x5413)
const SIGINT = Cint(2)
# The settings of a terminal device, `struct termios`, in more bytes than any system uses.
const TERMIOS_SIZE = 256
# What ends the modes that the text of the terminal set in the outer terminal.
const LAST_TEXT = IGNORE_FOCUS

"""
    Attached

The outer terminal. `terminal` is the server's end of it, `outer` the same end as Reseau's poller
waits on it, and `settings` its settings before the server made it raw. `in_use` says whether a person
uses the outer terminal, and `written` the position of the output that the outer terminal has. After
`detached`, the outer terminal gets nothing more.
"""
mutable struct Attached
    const terminal::Cint
    const outer::Reseau.IOPoll.FD
    const settings::Vector{UInt8}
    in_use::Bool
    written::Int
    detached::Bool
end

"""
    attach(path::String, pid::Integer) -> Attached

Take the outer terminal of the program `pid`, at the path `path`, such as `/dev/ttys003`. The terminal
becomes raw: the relay does what the terminal did, such as show the keys.
"""
function attach(path::String, ::Integer)::Attached
    fd = check(ccall(:open, Cint, (Cstring, Cint), path, O_RDWR | O_NOCTTY), "open " * path)
    check(ccall(:fcntl, Cint, (Cint, Cint, Cint...), fd, 2, 1), "fcntl")  # F_SETFD, FD_CLOEXEC
    settings = zeros(UInt8, TERMIOS_SIZE)
    check(ccall(:tcgetattr, Cint, (Cint, Ptr{UInt8}), fd, settings), "tcgetattr")
    raw = copy(settings)
    ccall(:cfmakeraw, Cvoid, (Ptr{UInt8},), raw)
    ccall(:tcsetattr, Cint, (Cint, Cint, Ptr{UInt8}), fd, TCSANOW, raw)
    outer = Reseau.IOPoll.FD(Reseau.SocketOps.SocketFD(fd))
    Reseau.IOPoll.register!(outer)
    return Attached(fd, outer, settings, true, 0, false)
end

# The rows and columns of the outer terminal.
function terminal_size(attached::Attached)::Tuple{Int,Int}
    size = Ref(WindowSize(0, 0, 0, 0))
    ccall(:ioctl, Cint, (Cint, Culong, Ref{WindowSize}...), attached.terminal, TIOCGWINSZ, size)
    return Int(size[].rows), Int(size[].columns)
end

# Write `bytes` to the outer terminal.
write_outer(attached::Attached, bytes::Vector{UInt8}) = (Reseau.IOPoll.write!(attached.outer, bytes); nothing)

"""
    read_keys!(attached::Attached, bytes::Vector{UInt8}) -> Int

Wait for keys of the outer terminal, copy them into `bytes` and return their count; 0 once the
outer terminal closed or was detached.
"""
function read_keys!(attached::Attached, bytes::Vector{UInt8})::Int
    try
        return Reseau.IOPoll.read!(attached.outer, bytes)
    catch
        return 0
    end
end

# Give the outer terminal back its settings. Closing it also ends the wait for its keys.
function close_outer(attached::Attached)
    ccall(:tcsetattr, Cint, (Cint, Cint, Ptr{UInt8}), attached.terminal, TCSANOW, attached.settings)
    close(attached.outer)
    return nothing
end

"""
    ignore_interrupts()

Ignore the signal `SIGINT`, which reaches this program when Ctrl+C interrupts the program whose
group it shares, such as the Julia process that started DataBrowserLive. Julia then ignores it too.
"""
ignore_interrupts() = (ccall(:signal, Ptr{Cvoid}, (Cint, Ptr{Cvoid}), SIGINT, Ptr{Cvoid}(1)); nothing)
