# Plays the desktop app: makes three pseudo consoles. Julia ("host.jl") starts in A; B and C each
# have only a process that sleeps, by whose pid the host attaches.
include("pty_windows.jl")
const julia = joinpath(Sys.BINDIR, "julia.exe")
const log = abspath("host.log"); write(log, ""); ENV["TRIAL_LOG"] = log
say(x) = (println(x); flush(stdout))
function console(name, args, program=julia)
    p = spawn(program, [program == julia ? ["--startup-file=no"] : String[]; args], pwd(), Dict("TRIAL_LOG" => log), 30, 100)
    text = IOBuffer(); l = ReentrantLock()
    @async while true
        piece = take!(p.pieces); isempty(piece) && break
        @lock l write(text, piece)
        # Windows asks for the cursor's place and waits for the answer
        occursin("\e[6n", String(copy(piece))) && write_input(p, Vector{UInt8}("\e[1;1R"))
    end
    say("$name pid $(p.pid)")
    return (; p, text, l, name)
end
shown(c) = @lock c.l String(copy(c.text.data[1:c.text.size]))
if ARGS[1] == "handles.jl"
B = console("B", ["-e", "sleep(600)"]); C = console("C", ["-e", "sleep(600)"])
sleep(5)
A = console("A", ["-t4,1", ARGS[1], string(B.p.pid), string(C.p.pid)])
elseif ARGS[1] == "hop.jl"
B = console("B", ["-e", "sleep(600)"]); C = B; sleep(4)
A = console("A", ["parent.jl", ARGS[1], string(B.p.pid)])
else
A = console("A", ["parent.jl", ARGS[1]]); sleep(1)
B = console("B", ["relay.jl", "B"]); C = console("C", ["relay.jl", "C"])
end
done() = occursin("HOST DONE", read(log, String)) || exited(A.p) !== nothing
seen = 0
deadline = time() + 60
while !done() && time() < deadline
    lines = readlines(log)
    for line in lines[seen+1:end]
        # "KEYS B text": the host asks for keys in a console
        m = match(r"^KEYS (\w) (.*)$", line)
        m === nothing || write_input(Dict("A"=>A,"B"=>B,"C"=>C)[m[1]].p, Vector{UInt8}(unescape_string(m[2])))
        m = match(r"^KILL (\w)$", line)
        m === nothing || run(`taskkill /F /PID $(Dict("B"=>B,"C"=>C)[m[1]].p.pid)`)
        m = match(r"^SIZE (\w) (\d+) (\d+)$", line)
        m === nothing || resize(Dict("A"=>A,"B"=>B,"C"=>C)[m[1]].p, parse(Int, m[2]), parse(Int, m[3]))
        m = match(r"^DO loop (\d+)", line)
        m === nothing || (sleep(1.5); run(ignorestatus(`$julia --startup-file=no ctrlc.jl $(m[1])`)))
    end
    global seen = length(lines)
    sleep(0.1)
end
sleep(2)
say("exit of host: $(exited(A.p))"); say("==== LOG"); say(read(log, String))
for c in (A, B, C); say("==== SHOWN IN $(c.name)"); say(repr(shown(c))); end
ccall(:_exit, Cvoid, (Cint,), 0)
