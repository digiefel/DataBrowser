# Repeat the start of the test "a terminal starts again in its last folder" and show what the terminal holds
# when the server doesn't save the new folder.
include("../lib/DataBrowserLive/TerminalServer/test/page.jl")
const START = time()
const COUNT = Ref(0)
number() = (COUNT[] += 1; 100 + COUNT[])
function round!(k)
    mktempdir() do folder
        outputs = joinpath(folder, "outputs")
        target = mkpath(joinpath(folder, "target"))
        server = open(desktop_app(joinpath(folder, "server")))
        page = Page(readline(server))
        began = time()
        ask(page, 1, Dict("op" => "request", "address" => "terminal/r", "name" => "terminal.start",
            "arguments" => Dict("command" => "", "folder" => folder, "outputs" => outputs, "rows" => 10, "columns" => 60)))
        type(text) = send(page, Dict("op" => "write", "address" => "terminal/r/input", "value" => text))
        type("echo before\r"); type("cd \"$target\"\r")
        saved = joinpath(outputs, "r.output", "folder")
        moved() = isfile(saved) && samefile(read(saved, String), target)
        found = false; seen = ""; log = String[]
        while time() - began < 60 && !(found = moved())
            text = output_text(page, "r", number())
            text == seen || push!(log, string(round(time() - began; digits=2), " s: ", repr(text[nextind(text, 0, 1 + length(seen)):end])))
            seen = text
            sleep(0.05)
        end
        (k == 1 || !found) && foreach(println, log)
        println(k, found ? ": ok after " : ": STUCK after ", round(time() - began; digits=2), " s"); flush(stdout)
        if !found
            foreach(println, log)
            println("saved folder: ", isfile(saved) ? repr(read(saved, String)) : "none", ", target: ", repr(target))
            println("screen: ", repr(screen_text(page, "r", number())))
            type("echo poke\r"); sleep(4)
            text = output_text(page, "r", number())
            println("4 s after another line: ", repr(chopprefix(text, seen)), ", moved: ", moved())
        end
        ask(page, 2, Dict("op" => "request", "address" => "terminal/", "name" => "server.stop", "arguments" => Dict()))
        wait(server)
        if !found
            files = filter(name -> all(isdigit, name), readdir(joinpath(outputs, "r.output")))
            println("after the stop: moved: ", moved(), ", output: ", repr(join(read(joinpath(outputs, "r.output", name), String) for name in files)))
            flush(stdout)
        end
        return found
    end
end
const RESULTS = Bool[]
while length(RESULTS) < 3
    push!(RESULTS, round!(length(RESULTS) + 1))
end
println(count(!, RESULTS), " stuck of ", length(RESULTS))
