# The small process of one REPL. It runs in a terminal of its own, like a shell. It sends the keys to
# Julia (host2.jl) and prints what Julia sends. Frames: a letter, the length, the bytes.
using Sockets
import REPL
const host = let s = nothing
    for _ in 1:100; s = try connect(45671) catch; sleep(0.2); nothing end; s === nothing || break; end; s end
const l = ReentrantLock()
frame(t, b=UInt8[]) = @lock l write(host, UInt8(t), UInt32(length(b)), b)
ttypath() = Sys.iswindows() ? "" : unsafe_string(ccall(:ttyname, Ptr{UInt8}, (Cint,), 0))
Base.exit_on_sigint(false)
frame('h', codeunits(join((ARGS[1], getpid(), ttypath(), displaysize(stdout)...), "|")))
raw(on) = ccall(:jl_tty_set_mode, Int32, (Ptr{Cvoid}, Int32), stdin.handle, on)
read_on = Ref(true)
@async begin   # sizes
    last = displaysize(stdout)
    while true; sleep(0.2); s = displaysize(stdout); s == last || (last = s; frame('s', codeunits(join(s, "|")))); end
end
@async while isopen(host)   # what Julia sends
    t = Char(read(host, UInt8)); b = read(host, read(host, UInt32))
    t == 'o' && write(stdout, b)
    t == 'm' && raw(b[1])
    if t == 'p'; read_on[] = false; ccall(:uv_read_stop, Cint, (Ptr{Cvoid},), stdin.handle); stdin.status = Base.StatusOpen; frame('P'); end
    if t == 'r'; read_on[] = true; Base.start_reading(stdin); end
    t == 'q' && exit()
end
# On Windows, a handler of our own for Ctrl+C, which runs on a thread of Windows
const pressed = Threads.Atomic{Int}(0)
on_ctrl(kind::UInt32)::Cint = kind == 0 ? (Threads.atomic_add!(pressed, 1); Cint(1)) : Cint(0)
Sys.iswindows() && @ccall "kernel32".SetConsoleCtrlHandler(@cfunction(on_ctrl, Cint, (UInt32,))::Ptr{Cvoid}, 1::Cint)::Cint
@async while true; sleep(0.02); Threads.atomic_xchg!(pressed, 0) > 0 && frame('c'); end
Base.start_reading(stdin)
while true
    try
        while true
            sleep(0.01)
            read_on[] && bytesavailable(stdin) > 0 && frame('k', readavailable(stdin))
        end
    catch e
        e isa InterruptException || rethrow()
        frame('c')
    end
end
