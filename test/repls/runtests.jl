# Test the REPLs as a user meets them, on macOS, Linux and Windows. A second desktop app stands
# for the terminal emulator of the user: Julia starts in it, and shares its REPL with the first one. The test then
# types into both and reads both screens.
#
#     second app      ══ terminal "outer" ══ Julia ── desktop app ══ terminal "main": the same REPL
#            ▲                                             │     ╘══ terminals "a" and "b": further REPLs
#            └──────────────── the test ───────────────────┘
#
# Install the packages first. The desktop app runs from its source, or from the folder that the
# variable LIVE_BUNDLE names, which holds the compiled app:
#
#     julia --project=lib/DataBrowserLive -e 'using Pkg; Pkg.instantiate()'
#     julia --project=test/repls -e 'using Pkg; Pkg.instantiate()'
#     julia --project=test/repls test/repls/runtests.jl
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

@testset "REPLs" begin
    folder = mktempdir()
    julia = first(Base.julia_cmd().exec)
    server = open(desktop_app(folder))
    user = Page(readline(server))
    file = joinpath(folder, "address")
    try
        request(user, "terminal/outer", "terminal.start", Dict("command" => julia, "rows" => 30, "columns" => 100,
            "args" => ["--startup-file=no", "--banner=no", "--threads=2,1", "--project=$(@__DIR__)"], "env" => Dict("ADDRESS_FILE" => file, "LIVE_BUNDLE" => get(ENV, "LIVE_BUNDLE", ""))))
        @test shows(user, "outer", "julia>"; timeout=60)
        enter(user, "outer", "include($(repr(joinpath(@__DIR__, "session.jl"))));")
        soon(() -> isfile(file) || occursin("ERROR", screen(user, "outer")); timeout=120)
        isfile(file) || error("Julia did not share its REPL:\n" * screen(user, "outer"))
        address, agents, other_agents = readlines(file)
        agents, other_agents = replace.((agents, other_agents), "ws:" => "http:")
        app = Page(address)

        @testset "the REPL where Julia started" begin
            @test shows(app, "main", "julia>")
            @test clear(app, "main")
            ## Each side shows what the other one types.
            enter(app, "main", "40 + 2")
            @test shows(app, "main", r"^42"m) && shows(user, "outer", r"^42"m)
            enter(user, "outer", "50 + 5")
            @test shows(app, "main", r"^55"m) && shows(user, "outer", r"^55"m)
            enter(user, "outer", "displaysi\t(stdout)")
            @test shows(user, "outer", "(30, 100)")
            enter(user, "outer", "\"same revision: \$(same_revision())\"")
            @test shows(user, "outer", "same revision: true")
        end

        for (page, id) in [(user, "outer"), (app, "a"), (app, "b")]
            @testset "$id" begin
                if id != "outer"
                    enter(user, "outer", "DataBrowser.request(REPLS, \"repl/$id\", \"repl.start\", Dict(\"rows\" => 30, \"columns\" => 100))")
                    @test shows(app, id, "julia>"; timeout=60)
                end
                @test clear(page, id)
                ## Code reads a line, which the terminal shows and lets the user correct.
                enter(page, id, "line = readline()")
                sleep(1)
                enter(page, id, "wrng\x7f\x7f\x7frong")
                @test shows(page, id, "\"wrong\"")
                ## A program gets the terminal.
                enter(page, id, ASK_NAME)
                @test shows(page, id, r"^name\?"m; timeout=60)
                enter(page, id, "Ada")
                @test shows(page, id, r"Hello Ada truetrue"; timeout=60)
                @test clear(page, id)
                ## After a program that ends at once, the prompt gets each key as it comes again: Ctrl+A goes
                ## to the start of the line, and Ctrl+K deletes the line.
                for _ in 1:5
                    enter(page, id, "run(`$(Sys.iswindows() ? "cmd /c exit" : "true")`);")
                    sleep(0.5)
                    type(page, id, "1 + 2\x01\x0b")
                    enter(page, id, "3 + 4")
                    @test shows(text -> endswith(strip(text), "julia> 3 + 4\n7\n\njulia>") && !occursin("^A", text), page, id)
                    @test clear(page, id)
                end
                ## Ctrl+C stops code that waits, and the REPL goes on.
                enter(page, id, "sleep(1000)")
                sleep(1)
                ## The line typed meanwhile runs after it.
                enter(page, id, "\"typed \" * \"ahead\"")
                sleep(1)
                type(page, id, "\x03")
                @test shows(page, id, "InterruptException") && shows(page, id, "\"typed ahead\"")
                @test clear(page, id)
                ## Ctrl+C also stops a loop that prints or displays all the time.
                for print in ("println(\"x\")", "display(1)")
                    enter(page, id, "while true; $print; end")
                    sleep(1)
                    type(page, id, "\x03")
                    @test shows(page, id, "InterruptException")
                    enter(page, id, "\"stopped\" * \"!\"")
                    @test shows(page, id, "stopped!")
                    ## The control sequences clear the screen, then the lines above it.
                    enter(page, id, "print(\"\\e[H\\e[2J\\e[3J\")")
                    @test clear(page, id)
                end
                enter(page, id, "Threads.@spawn println(\"from a \" * \"task\"); sleep(1)")
                @test shows(page, id, "from a task")
            end
        end

        @testset "code of an agent" begin
            ## Without a time limit, a REPL that hangs would stop the whole test, and nothing would say where.
            ask_agent(method, path, code=""; headers=[]) = HTTP.request(method, "$agents$path", headers, code; status_exception=false, retry=false, request_timeout=45)
            run_code(code; wait=30) = String(ask_agent("POST", "/repl/agent?wait=$wait", code).body)
            @test occursin("/repl/agent", String(ask_agent("GET", "").body))
            ## The answer holds what the code prints and its value, or its error, and the window shows both.
            @test run_code("println(\"three\"); shared = 41 + 1") == "three\n42\n"
            @test shows(app, "agent", r"^julia> println.*\nthree\n42$"m)
            @test occursin("DomainError", run_code("sqrt(-1)"))
            @test occursin("ParseError", run_code("f(1"))
            @test occursin("open a file", lowercase(run_code("?open")))
            @test occursin("Hello", run_code("run(`$(Sys.iswindows() ? "cmd /c echo Hello" : "echo Hello")`); nothing"))
            ## The user has the same variables, and keeps the line that they are typing in the REPL of the agent.
            enter(user, "outer", "shared + 100")
            @test shows(user, "outer", r"^142"m)
            type(app, "agent", "half a li")
            @test shows(app, "agent", "julia> half a li")
            @test run_code("6 * 7") == "42\n"
            @test shows(text -> endswith(text, "42\n\njulia> half a li"), app, "agent")
            type(app, "agent", "\x03")
            @test occursin("half a li", String(ask_agent("GET", "/repl/agent").body))
            ## Code that takes longer than the request goes on, and other code has to wait or go elsewhere.
            @test occursin("Still running", run_code("while true; sleep(0.05); end"; wait=0.5))
            @test ask_agent("POST", "/repl/agent", "1").status == 409
            @test String(ask_agent("POST", "/repl/agent/stop").body) == "Stopped.\n"
            @test run_code("1 + 1") == "2\n"
            ## The first code sent to a REPL runs as any other, also after the REPL closed.
            for k in 1:4
                @test strip(String(ask_agent("POST", "/repl/new$k", "10 + $k").body)) == "$(10 + k)"
            end
            for k in 1:8
                type(app, "new1", "\x04")
                k == 1 || sleep(0.01k)
                @test soon(() -> strip(String(ask_agent("POST", "/repl/new1", "20 + $k").body)) == "$(20 + k)")
                @test shows(app, "new1", Regex("^$(20 + k)", "m"))
            end
            ## While code runs, the window shows what it prints as it comes. Keys and new sizes wait until it ends.
            steps = @async run_code("for k in 1:4; println(\"step \", k); sleep(0.5); end")
            @test shows(app, "agent", r"^step 1$"m)
            type(app, "agent", "later")
            send(app, Dict("op" => "write", "address" => "terminal/agent/size", "value" => Dict("rows" => 41, "columns" => 110)))
            @test fetch(steps) == "step 1\nstep 2\nstep 3\nstep 4\n"
            @test shows(app, "agent", "julia> later")
            @test all(k -> occursin(Regex("^(later)?step $k\$", "m"), screen(app, "agent")), 1:4)
            type(app, "agent", "\x03")
            ## The same holds for the keys that came just before the code, which a new REPL is slow to draw.
            @test strip(String(ask_agent("POST", "/repl/typing", "1").body)) == "1"
            type(app, "typing", "sum(x) + ha")
            @test String(ask_agent("POST", "/repl/typing", "for k in 1:4; println(\"step \", k); sleep(0.2); end").body) == "step 1\nstep 2\nstep 3\nstep 4\n"
            ## Keys that reach the relay only once the code runs show in front of `step 1`.
            @test shows(app, "typing", r"^.*step 1\nstep 2\nstep 3\nstep 4\n\njulia> sum\(x\) \+ ha"m)
            ## Ctrl+C in the window stops the code.
            waiting = @async run_code("sleep(1000)")
            @test shows(app, "agent", "julia> sleep(1000)")
            sleep(0.5)
            type(app, "agent", "\x03")
            @test fetch(waiting) == "Stopped.\n"
            ## The answer to code that prints much holds the beginning and the end.
            long = run_code("print(\"first\"); for _ in 1:5000; print(\"x\" ^ 1000); end; print(\"last\")")
            @test startswith(long, "first") && endswith(long, "last\n") && length(long) < 13_000
            ## Every workspace that is open in this process has the same REPLs, and they stay when one closes.
            other(code) = String(HTTP.post("$other_agents/repl/agent"; body=code, request_timeout=45).body)
            @test other("shared + 1") == "43\n"
            enter(user, "outer", "close(OTHER_SERVER)")
            sleep(1)
            @test run_code("shared + 2") == "44\n"
            ## No web page and no program without the token can run code.
            @test ask_agent("POST", "/repl/agent", "1"; headers=["Origin" => "https://example.org"]).status == 403
            @test HTTP.post(replace(agents, r"/[0-9a-f]+$" => "/wrong/repl/agent"); body="1", status_exception=false, request_timeout=45).status == 403
        end

        @testset "computations and C libraries" begin
            ## Ctrl+C stops a write that waits for the system, after Julia passed on keys meanwhile.
            @test clear(user, "outer")
            enter(user, "outer", "write(Base.link_pipe!(Pipe()), zeros(UInt8, 10^7))")
            sleep(1)
            enter(user, "outer", "\"typed \" * \"ahead\"")
            sleep(1)
            type(user, "outer", "\x03")
            @test shows(user, "outer", "InterruptException") && shows(user, "outer", "\"typed ahead\"")
            ## Text shows while Julia computes, and Ctrl+C from the app stops the computation.
            @test clear(user, "outer")
            enter(user, "outer", "puts(\"compu\" * \"ting\"); print(\"on and\" * \" on\"); " * COMPUTE)
            @test shows(user, "outer", r"^computing"m) && shows(user, "outer", "on and on")
            type(app, "main", "\x03")
            @test shows(user, "outer", "InterruptException")
            ## The text of Julia and of the C library stays in order.
            enter(user, "outer", "for i in 1:200; print(\"J\"); puts(\"C\"); end; puts(\"do\" * \"ne\");")
            @test shows(user, "outer", r"^done"m)
            @test count("JC\r\n", output_text(app, "main", number())) == 200
        end

        @testset "two REPLs at once" begin
            for id in ("a", "b")
                @test clear(app, id)
                enter(app, id, "for i in 1:9; println(\"$id\", i); sleep(0.2); end")
            end
            @test shows(app, "a", r"^a9"m) && shows(app, "b", r"^b9"m)
            @test !occursin("b9", screen(app, "a")) && !occursin("a9", screen(app, "b")) && !occursin("a9", screen(user, "outer"))
        end

        @testset "sizes" begin
            send(app, Dict("op" => "write", "address" => "terminal/b/size", "value" => Dict("rows" => 25, "columns" => 61)))
            @test soon() do
                enter(app, "b", "displaysize(stdout)")
                shows(app, "b", "(25, 61)"; timeout=2)
            end
        end

        @testset "the end" begin
            type(app, "a", "\x04")
            @test soon(() -> state(app, "a") == "exited")
            enter(user, "outer", "atexit(() -> println(\"good\" * \"bye\")); exit()")
            @test shows(user, "outer", "goodbye")
            ## The desktop app ends once nothing is connected to it any more.
            close(app.socket)
            @test soon(() -> state(user, "outer") == "exited")
        end
    finally
        request(user, "terminal/", "server.stop")
        timedwait(() -> process_exited(server), 10) === :ok || kill(server)
    end
end
