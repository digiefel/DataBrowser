using Sockets; import REPL, Logging
include("common.jl")
Base.exit_on_sigint(false)
const T = REPL.Terminals
mutable struct Relay; sock; lock; id; pid; tty; size; keys::Pipe; out::Pipe; paused::Base.Event; repl; backend; end
frame(r, t, b=UInt8[]) = @lock r.lock write(r.sock, UInt8(t), UInt32(length(b)), b)
struct RelayTerminal <: T.UnixTerminal; in_stream; out_stream; err_stream; relay; end
T.hascolor(::RelayTerminal) = true
# The mode goes after the text that was printed before it
T.raw!(t::RelayTerminal, on::Bool) = (sleep(0.02); frame(t.relay, 'm', UInt8[on]); true)
Base.displaysize(t::RelayTerminal) = t.relay.size
struct Shown <: AbstractDisplay; io; end
Base.display(d::Shown, x) = (show(IOContext(d.io, :color => true), MIME"text/plain"(), x); println(d.io))
# TerminalMenus makes a terminal of `stdin`: pass its mode on
function T.raw!(t::T.TTYTerminal, on::Bool)
    for r in values(R); r.keys.out === t.in_stream && return T.raw!(r.repl.t, on); end
    ccall(:jl_tty_set_mode, Int32, (Ptr{Cvoid}, Int32), t.in_stream.handle, on) != -1
end
function repl(r)
    t = RelayTerminal(r.keys.out, r.out.in, r.out.in, r)
    b = r.backend = REPL.REPLBackend()
    f = r.repl = REPL.LineEditREPL(t, true); f.specialdisplay = Shown(r.out.in)
    Threads.@spawn :default begin
        b.backend_task = current_task()
        while true
            ast, show = try take!(b.repl_channel) catch e; e isa InterruptException ? continue : rethrow() end
            show == -1 && break
            redirect_stdio(; stdin=r.keys.out, stdout=IOContext(r.out.in, :color=>true).io, stderr=r.out.in) do
                REPL.eval_user_input(ast, b, Main)
            end
        end
    end
    errormonitor(@async REPL.run_frontend(f, REPL.REPLBackendRef(b)))
end
function serve(sock)
    t = read(sock, UInt8); h = split(String(read(sock, read(sock, UInt32))), '|')
    k, o = Pipe(), Pipe(); foreach(p -> Base.link_pipe!(p; reader_supports_async=true, writer_supports_async=true), (k, o))
    r = Relay(sock, ReentrantLock(), h[1], parse(Int, h[2]), h[3], parse.(Int, Tuple(h[4:5])), k, o, Base.Event(true), nothing, nothing)
    @async while !eof(o.out); frame(r, 'o', readavailable(o.out)); end
    errormonitor(@async while !eof(sock)
        t = Char(read(sock, UInt8)); b = read(sock, read(sock, UInt32))
        t == 'k' && write(k.in, b)
        t == 's' && (r.size = Tuple(parse.(Int, split(String(b), '|'))))
        t == 'P' && notify(r.paused)
        t == 'c' && (note("interrupt from $(r.id)"); r.backend.in_eval && schedule(r.backend.backend_task, InterruptException(); error=true))
    end)
    repl(r); r
end
# Run a program in the terminal of the relay `r`
function run_in(r, cmd)
    frame(r, 'p'); wait(r.paused)
    if Sys.iswindows()
        attach(r.pid); i, o = opencon("CONIN\$"), opencon("CONOUT\$")
        setmode(i, UInt32(0x1f7)); setmode(o, UInt32(7))
        p = run(ignorestatus(cmd), Base.OS_HANDLE(i), Base.OS_HANDLE(o), Base.OS_HANDLE(o); wait=false)
        foreach(h -> @ccall(K.CloseHandle(h::Ptr{Cvoid})::Cint), (i, o))
        attach(typemax(UInt32))    # back to the console of the parent process
    else
        fd = RawFD(ccall(:open, Cint, (Cstring, Cint), r.tty, 2 | (Sys.isapple() ? 0x20000 : 0o400)))
        p = run(ignorestatus(cmd), fd, fd, fd; wait=false); ccall(:close, Cint, (Cint,), fd)
    end
    wait(p); frame(r, 'r'); note("child exit ", p.exitcode); p.exitcode
end
const usual = stdout
const srv = listen(45671)
const R = Dict{String,Any}()
child() = run_in(R["B"], `$(Base.julia_cmd()) --startup-file=no child.jl`)
using REPL.TerminalMenus
menu() = request("pick one", RadioMenu(["first", "second", "third"]))
step(c, keys, s=2) = (note("KEYS $c ", escape_string(keys)); sleep(s))
println("hello from A")
Threads.@spawn :interactive begin
 try
    for _ in 1:2; r = serve(accept(srv)); R[r.id] = r; end
    note("relays ", [(r.id, r.pid, r.tty, r.size) for r in values(R)]); sleep(3)
    step("B", "1+1\r", 3); step("C", "2+3\r", 1.5)
    step("B", "displaysi\t(stdout)\r", 2)
    step("B", "x = readline()\r", 1); step("B", "typed text\r", 1); step("B", "reverse(x)\r", 1)
    step("B", "child()\r", 4); step("C", "6*7\r", 1); step("B", "bob\r", 2); step("B", "\"after child\"\r", 1)
    step("B", "menu()\r", 2); step("B", "\x1b[B", 1); step("B", "\r", 1)
    note("SIZE B 40 90"); sleep(1.5); note("B size in Julia ", R["B"].size)
    step("B", "sleep(60)\r", 1); step("B", "\x03", 1.5); step("B", "\"after interrupt\"\r", 1.5)
    println(usual, "A still works")
    c1 = ccall(:puts, Cint, (Cstring,), "A from C"); c2 = ccall(:fflush, Cint, (Ptr{Cvoid},), C_NULL)
    note("C printing: ", (c1, c2, Libc.errno()))
    Sys.iswindows() && note("standard handle: ", put(@ccall(K.GetStdHandle((-11 % UInt32)::UInt32)::Ptr{Cvoid}), "A from the standard handle\r\n"))
    note("DO loop ", getpid())
 catch e
    note("ERROR ", sprint(showerror, e, catch_backtrace()))
 end
end
while true
    try
        if occursin("DO loop", read(ENV["TRIAL_LOG"], String))
            try; while true; rand(10); end; catch e; note("main thread loop stopped by ", typeof(e)); end
            note("HOST DONE"); break
        end
        sleep(0.2)
    catch e; note("main ", typeof(e)); end
end
sleep(60)
