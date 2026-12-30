using Test
const LIVE = joinpath(@__DIR__, "..", "..", "lib", "DataBrowserLive")
include(joinpath(LIVE, "TerminalServer", "test", "page.jl"))

# A number for the next message of a page.
const LAST_NUMBER = Ref(0)
number() = LAST_NUMBER[] += 1

request(page, address, name, arguments=Dict()) =
    ask(page, number(), Dict("op" => "request", "address" => address, "name" => name, "arguments" => arguments))
type(page, id, text) = send(page, Dict("op" => "write", "address" => "terminal/$id/input", "value" => text))
enter(page, id, line) = type(page, id, line * "\r")
state(page, id) = ask(page, number(), Dict("op" => "read", "address" => "terminal/$id/status"))["fields"][1]["value"]
screen(page, id) = state(page, id) == "absent" ? "" : screen_text(page, id, number())

# Whether `done()` holds within `timeout` seconds.
function soon(done; timeout=20)
    stop = time() + timeout
    while time() < stop
        done() && return true
        sleep(0.05)
    end
    return false
end
# Whether `accepts` soon accepts the screen of terminal `id`; print the screen if not.
function shows(accepts::Function, page, id; timeout=20)
    soon(() -> accepts(screen(page, id)); timeout) && return true
    println("The screen of the terminal ", id, ":\n", screen(page, id))
    return false
end
shows(page, id, wanted; timeout=20) = shows(text -> occursin(wanted, text), page, id; timeout)
# Clear the screen at a prompt.
function clear(page, id)
    type(page, id, "\f")
    return shows(text -> strip(text) == "julia>", page, id)
end

# A program that asks for a name, with the slashes that a command of Julia needs on Windows.
const ASK_NAME = "run(`$(replace(first(Base.julia_cmd().exec), '\\' => '/')) --startup-file=no -e " *
    "'print(\"name?\"); println(\"Hello \", readline(), \" \", stdin isa Base.TTY, stdout isa Base.TTY)'`)"
# A computation that never waits.
const COMPUTE = "while true; sum(rand(100)) < 0 && break; end"


# Trial: stop loops again and again. Usage: loop.jl <kinds, comma separated> <seconds>
const KINDS = split(ARGS[1], ',')
const SECONDS = parse(Float64, ARGS[2])
const TRACE = ENV["TRACE"]
folder = mktempdir()
julia = first(Base.julia_cmd().exec)
server = open(desktop_app(folder))
user = Page(readline(server))
file = joinpath(folder, "address")
dumpfile = joinpath(folder, "dump")
request(user, "terminal/outer", "terminal.start", Dict("command" => julia, "rows" => 30, "columns" => 100,
    "args" => ["--startup-file=no", "--banner=no", "--threads=2,1", "--project=$(@__DIR__)"], "env" => Dict("ADDRESS_FILE" => file, "DUMP" => dumpfile, "TRACE" => TRACE, "LIVE_BUNDLE" => get(ENV, "LIVE_BUNDLE", ""))))
shows(user, "outer", "julia>"; timeout=60) || error("no julia")
enter(user, "outer", "include($(repr(joinpath(@__DIR__, "session.jl"))));")
soon(() -> isfile(file) || occursin("ERROR", screen(user, "outer")); timeout=180)
isfile(file) || error(screen(user, "outer"))
address, agents, _ = replace.(readlines(file))
agents = replace(agents, "ws:" => "http:")
app = Page(address)
sleep(2)
for id in ("a",)
    enter(user, "outer", "DataBrowser.request(REPLS, \"repl/$id\", \"repl.start\", Dict(\"rows\" => 30, \"columns\" => 100))")
    shows(app, id, "julia>"; timeout=60) || error("no a")
end
post(path, code="") = String(HTTP.request("POST", "$agents$path", [], code; status_exception=false, retry=false, request_timeout=45).body)
kind_of = Dict("outer" => user, "a" => app)
short(text) = last(replace(text, r"\s+" => " "), 3000)
function fail(what)
    println("FAILED ", what); touch(dumpfile * ".ask"); sleep(12)
    for f in (dumpfile, TRACE); isfile(f) && (println("--- ", f); println(join(last(readlines(f), f == TRACE ? 80 : 1500), "\n"))); end
    flush(stdout)
end
relay_lag(path) = ""
function press(id, print)
    page = kind_of[id]
    clear(page, id) || return "clear before"
    enter(page, id, "while true; $print; end")
    sleep(0.3 + 0.7rand())
    ccall(:fflush, Cint, (Ptr{Cvoid},), C_NULL)
    open(io -> println(io, "== press ", id, " ", print, " ", time_ns()), TRACE, "a")
    type(page, id, "\x03")
    soon(() -> occursin("InterruptException", screen(page, id)); timeout=15) || return "Ctrl+C: " * short(screen(page, id))
    enter(page, id, "print(\"\\e[H\\e[2J\\e[3J\")")
    soon(() -> strip(screen(page, id)) == "julia>"; timeout=15) || return "clear after: " * short(screen(page, id)) * string(relay_lag(TRACE))
    return ""
end
function stop_agent()
    a = post("/repl/agent?wait=0.2", "while true; sleep(0.05); end")
    occursin("Still running", a) || return "start: " * short(a)
    sleep(0.06rand())
    a = post("/repl/agent/stop")
    a == "Stopped.\n" || return "stop: " * a
    a = post("/repl/agent?wait=10", "1 + 1")
    a == "2\n" || return "after: " * short(a)
    return ""
end
counts = Dict{String,Int}()
start = time(); round_number = 0; bad = false
while time() - start < SECONDS
    global round_number += 1
    kind = KINDS[mod1(round_number, length(KINDS))]
    failure = try
        kind == "agent" ? stop_agent() : press(split(kind, '-')[1], endswith(kind, "p") ? "println(\"x\")" : "display(1)")
    catch e; sprint(showerror, e); end
    counts[kind] = get(counts, kind, 0) + 1
    if failure != ""
        global bad = true
        println("after ", counts); fail(kind * ": " * failure); break
    end
end
println(bad ? "BAD " : "GOOD ", counts, " in ", round(time() - start), " s"); kill(server); exit(bad)
