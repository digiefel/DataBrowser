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
type(outer, "outer", "ccall(:puts, Cint, (Cstring,), \"from\"*\"D\"); Libc.flush_cstdio(); print(ccall(:_fileno, Cint, (Ptr{Cvoid},), ccall(:__iob_func, Ptr{Cvoid}, ()) + 48)); run(`cmd /c echo sub`, devnull, RawFD(1), RawFD(1))\r"); shows(outer, "outer", r"^fromD"m)
type(outer, "outer", "ccall(:puts, Cint, (Cstring,), \"from\"*\"C\");\r"); @test shows(outer, "outer", r"^fromC"m)
type(outer, "outer", "sleep(100) # first\r"); sleep(1); type(inner, MAIN, "\x03"); @test shows(outer, "outer", "InterruptException"); type(outer, "outer", "\f")
request(outer, "terminal/", "server.stop", Dict()); wait(server)
