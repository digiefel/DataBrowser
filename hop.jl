# How long Julia is away from its own console to start a program in another one, and where text goes meanwhile
include("common.jl")
const b = parse(Int, ARGS[1])
hop(pid) = (@ccall(K.FreeConsole()::Cint); @ccall(K.AttachConsole(pid::UInt32)::Cint) != 0 || error("attach $(err())"))
function start(cmd)
    t0 = time_ns(); hop(b); i, o = opencon("CONIN\$"), opencon("CONOUT\$"); t1 = time_ns()
    p = run(ignorestatus(cmd), Base.OS_HANDLE(i), Base.OS_HANDLE(o), Base.OS_HANDLE(o); wait=false); t2 = time_ns()
    foreach(h -> @ccall(K.CloseHandle(h::Ptr{Cvoid})::Cint), (i, o)); hop(typemax(UInt32)); t3 = time_ns()
    wait(p); (p.exitcode, (t1 - t0) / 1e6, (t2 - t1) / 1e6, (t3 - t2) / 1e6, (t3 - t0) / 1e6)
end
cprint(s) = (r = ccall(:puts, Cint, (Cstring,), s); f = ccall(:fflush, Cint, (Ptr{Cvoid},), C_NULL); (r, f))
try
    start(`cmd /c exit 0`)
    r = [start(`cmd /c exit 0`) for _ in 1:100]
    note("exit codes ", unique(first.(r)))
    for (k, name) in enumerate(("switch there", "start program", "switch back", "away in total"))
        x = sort(getindex.(r, k + 1)); note(name, " ms: median ", round(x[50]; digits=2), " 95% ", round(x[95]; digits=2), " max ", round(x[100]; digits=2))
    end
    note("C before: ", cprint("C-before"))
    for k in 1:5
        hop(b); r = cprint("C-away-$k"); hop(typemax(UInt32)); note("C away: ", r, " C back: ", cprint("C-back-$k"))
    end
catch e; note("ERROR ", sprint(showerror, e, catch_backtrace())); end
note("HOST DONE"); sleep(1)
