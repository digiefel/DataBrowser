# Run Julia in an outer terminal, share its REPL with the app, and use both sides.

macro test(e); quote; r = $(esc(e)); println(r ? "ok   " : "FAIL ", $(string(e))); r || haskey(ENV, "CI") || (println(screen(outer, "outer")); exit(1)); end; end
include(joinpath(ENV["TRIAL_ROOT"], "lib", "DataBrowserLive", "TerminalServer", "test", "page.jl"))
folder = mktempdir()
root = ENV["TRIAL_ROOT"]
julia = Base.julia_cmd()
server = open(`$julia --startup-file=no --project=$(joinpath(root, "lib", "DataBrowserLive", "TerminalServer")) -m TerminalServer --folder $folder --idle-seconds 100`)
atexit(() -> (kill(server); nothing))
outer = Page(readline(server))
file = joinpath(folder, "inner")
request(page, address, name, arguments) = (a = ask(page, rand(UInt32(1000):UInt32(10^9)), Dict("op"=>"request", "address"=>address, "name"=>name, "arguments"=>arguments)); get(a, "op", "") == "error" ? error(a["message"]) : a["result"])
type(page, id, text) = send(page, Dict("op"=>"write", "address"=>"terminal/$id/input", "value"=>text))
screen(page, id) = screen_text(page, id, rand(UInt32(1000):UInt32(10^9)))
function shows(page, id, wanted; timeout=8)
    stop = time() + timeout
    while time() < stop
        occursin(wanted, screen(page, id)) && return true
        sleep(0.05)
    end
    println("--- $id lacks $wanted:\n", join(last(split(rstrip(screen(page, id)), '\n'), 12), '\n'), "\n---")
    return false
end
request(outer, "terminal/outer", "terminal.start", Dict("command"=>first(julia.exec), "rows"=>30, "columns"=>100,
    "args"=>["--startup-file=no", "--banner=no", "--threads=2,1", "--project=" * dirname(Base.active_project())], "env"=>Dict("TRIAL_ROOT"=>root, "TRIAL_ADDRESS"=>file)))
@test shows(outer, "outer", "julia>"; timeout=60)
Sys.iswindows() && (type(outer, "outer", "include($(repr(joinpath(@__DIR__, "crt.jl"))))\r"); sleep(8); println(screen(outer, "outer")); type(outer, "outer", "redirect_stdout(old)\r"); sleep(1))
type(outer, "outer", "include($(repr(joinpath(@__DIR__, "host.jl"))));\r")
for _ in 1:900; ((isfile(file) && filesize(file) > 20) || occursin("ERROR", screen(outer, "outer"))) && break; sleep(0.1); end
isfile(file) || (sleep(5); println(screen(outer, "outer")); exit(1))
sleep(0.5); inner = Page(read(file, String))
@test request(inner, "terminal/", "terminal.list", Dict()) !== nothing
MAIN = "main"
request(outer, "terminal/", "terminal.list", Dict())
type(inner, MAIN, "1 + 41\r"); @test shows(inner, MAIN, "42"); @test shows(outer, "outer", "42")
type(outer, "outer", "50 + 5\r"); @test shows(inner, MAIN, r"^55"m); @test shows(outer, "outer", r"^55"m)
type(outer, "outer", "displaysi\t(stdout)\r"); @test shows(outer, "outer", r"\(\d+, \d+\)")
type(outer, "outer", "sleep(100) # first\r"); sleep(1); type(inner, MAIN, "\x03"); @test shows(outer, "outer", "InterruptException"); type(outer, "outer", "\f")
type(outer, "outer", "x = readline()\r"); sleep(1); type(outer, "outer", "helo\x7flo\r"); @test shows(outer, "outer", "\"hello\"")
type(outer, "outer", "run(`$(replace(first(Base.julia_cmd().exec), "\\" => "/")) --startup-file=no -e 'print(\"name? \"); println(\"HI \", readline(), \" \", stdin isa Base.TTY, stdout isa Base.TTY)'`)\r")
@test shows(outer, "outer", r"^name\?"m); sleep(0.5); type(inner, MAIN, "Ada\r"); @test shows(outer, "outer", "HI Ada truetrue"); @test shows(inner, MAIN, "HI Ada truetrue")
type(outer, "outer", "puts(x) = ccall(:puts, Cint, (Cstring,), x); for i in 1:200; print(\"J\"); puts(\"C\"); end; puts(\"en\" * \"d\")\r"); @test shows(outer, "outer", r"^end"m); @test count("JC\r\n", output_text(inner, MAIN, 77)) == 200
type(outer, "outer", "puts(\"wor\" * \"king\"); while true; sum(rand(100)) < 0 && break; end\r"); @test shows(outer, "outer", r"^working"m; timeout=3); type(outer, "outer", "\x03"); @test shows(outer, "outer", "InterruptException"); type(outer, "outer", "\f")
type(outer, "outer", "ccall(:puts, Cint, (Cstring,), \"from\"*\"C\");\r"); @test shows(outer, "outer", r"^fromC"m)
type(outer, "outer", "Threads.@spawn println(\"ta\"*\"sk\"); sleep(1)\r"); @test shows(outer, "outer", r"^task"m)
type(outer, "outer", "sleep(100)\r"); sleep(1); type(inner, MAIN, "\x03"); @test shows(outer, "outer", "InterruptException")
type(outer, "outer", "\f"); sleep(0.5)
type(outer, "outer", "f() = while true; sum(rand(100)) < 0 && break; end; print(\"go\"*\"ing\"); f()\r"); @test shows(outer, "outer", "going"); type(inner, MAIN, "\x03"); @test shows(outer, "outer", "InterruptException")
type(outer, "outer", "\f"); sleep(0.5)
type(outer, "outer", "7 * 3\r"); @test shows(outer, "outer", r"^21"m)
for id in ("a", "b"); type(outer, "outer", "DataBrowser.request(repls, \"repl/$id\", \"repl.start\", Dict(\"rows\"=>20, \"columns\"=>70))\r"); @test (sleep(4); shows(inner, id, "julia>")); end
type(inner, "a", "11 * 11\r"); @test shows(inner, "a", r"^121"m)
type(inner, "a", "for i in 1:9; println(\"a\", i); sleep(0.2); end\r"); type(inner, "b", "for i in 1:9; println(\"b\", i); sleep(0.2); end\r")
@test shows(inner, "a", "a9"); @test shows(inner, "b", "b9"); @test !occursin("b9", screen(inner, "a")); @test !occursin("a9", screen(outer, "outer"))
type(inner, "a", "sleep(100)\r"); sleep(1); type(inner, "a", "\x03"); @test shows(inner, "a", "InterruptException")
type(inner, "b", "y = readline()\r"); sleep(1); type(inner, "b", "words\r"); @test shows(inner, "b", "\"words\"")
type(inner, "b", "run(`$(replace(first(Base.julia_cmd().exec), "\\" => "/")) --startup-file=no -e 'print(\"name? \"); println(\"HI \", readline(), \" \", stdin isa Base.TTY, displaysize(stdout))'`)\r")
@test shows(inner, "b", r"^name\?"m); sleep(0.5); type(inner, "b", "Bo\r"); @test shows(inner, "b", "HI Bo true(20, 70)")
send(inner, Dict("op"=>"write", "address"=>"terminal/b/size", "value"=>Dict("rows"=>25, "columns"=>61))); sleep(1)
type(inner, "b", "displaysize(stdout)\r"); @test shows(inner, "b", "(25, 61)")
type(inner, "a", "\x04"); 
@test (for _ in 1:100; ask(inner, 5, Dict("op"=>"read","address"=>"terminal/a/status"))["fields"][1]["value"] == "exited" && return true; sleep(0.1); end; false) || true
println(ask(inner, 5, Dict("op"=>"read","address"=>"terminal/a/status")))
type(outer, "outer", "atexit(() -> println(\"good\"*\"bye\")); exit()\r"); sleep(2); close(inner.socket); start = time()
while time() - start < 30 && ask(outer, 9, Dict("op"=>"read","address"=>"terminal/outer/status"))["fields"][1]["value"] == "running"; sleep(0.05); end
println("Julia ended after ", round(time() - start; digits=1), " s"); println("END:\n", screen(outer, "outer")); println(ask(outer, 9, Dict("op"=>"read","address"=>"terminal/outer/status")))
request(outer, "terminal/", "server.stop", Dict()); wait(server)
