# Processes on a *PTY*, the operating system's channel between a terminal process and the program
# that shows it: the process reads and writes its end as if it were a terminal, and the server reads
# and writes the other end, the *master*.
#
# ```text
#     server ── master ══ PTY ══ terminal ── the process (sh, julia, ...)
#                 │                 └─ standard input, output and error of the process
#                 └─ the bytes that the process prints, and the keys that it reads
# ```
#
# TODO: Windows has no PTY of this kind, so a terminal fails to start there. Use ConPTY, the
# pseudo console of Windows (CreatePseudoConsole), with a pipe for each direction.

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

A process on a PTY. `master` is the server's end, `pid` the number of the process.
"""
struct PTYProcess
    master::Cint
    pid::Cint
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
resize(process::PTYProcess, rows::Integer, columns::Integer) =
    ccall(:ioctl, Cint, (Cint, Culong, Ref{WindowSize}...), process.master, TIOCSWINSZ, WindowSize(rows, columns, 0, 0))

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
        process = PTYProcess(master, 0)
        resize(process, rows, columns)

        ## Room for the opaque structures of `posix_spawn`, which take 336 bytes on Linux and the
        ## size of a pointer on macOS, and for a set of signals.
        actions, attributes, signals = zeros(UInt8, 512), zeros(UInt8, 512), zeros(UInt8, 256)
        check_spawn(ccall(:posix_spawn_file_actions_init, Cint, (Ptr{UInt8},), actions), "posix_spawn_file_actions_init")
        check_spawn(ccall(:posix_spawnattr_init, Cint, (Ptr{UInt8},), attributes), "posix_spawnattr_init")
        try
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
            arguments = [command; args]
            argv = Ptr{UInt8}[pointer.(arguments); C_NULL]
            envp = Ptr{UInt8}[pointer.(environment); C_NULL]
            pid = Ref{Cint}(0)
            GC.@preserve arguments environment begin
                check_spawn(ccall(:posix_spawnp, Cint, (Ref{Cint}, Cstring, Ptr{UInt8}, Ptr{UInt8}, Ptr{Ptr{UInt8}}, Ptr{Ptr{UInt8}}),
                    pid, command, actions, attributes, argv, envp), "posix_spawnp " * command)
            end
            return PTYProcess(master, pid[])
        finally
            ccall(:posix_spawn_file_actions_destroy, Cint, (Ptr{UInt8},), actions)
            ccall(:posix_spawnattr_destroy, Cint, (Ptr{UInt8},), attributes)
        end
    catch
        ccall(:close, Cint, (Cint,), master)
        rethrow()
    end
end

"""
    Exit

How a process ended: with the exit code `code`, or by the signal `signal`, as text such as
`Terminated: 15`.
"""
struct Exit
    code::Union{Int,Nothing}
    signal::Union{String,Nothing}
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
