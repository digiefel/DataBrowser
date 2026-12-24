# Benchmark how well agents use DataBrowser: give an agent small tasks in a terminal of a running workspace, check the
# result of each, and count what it took. It shows whether a change of the guide `docs/agents.md`, of the skill or of the
# answers helps agents.
#
#     julia --project=bench/agents -e 'using Pkg; Pkg.instantiate()'
#     julia --project=bench/agents --threads=2,1 bench/agents/run.jl [--agent "<command>"] [--without-skill] [--results <folder>] [<task>...]
#
# `<command>` starts an agent in the folder of the project, with the text of the task as its standard input, and prints its last
# message. Without it, the benchmark uses Claude Code with its smallest model:
#
#     claude -p --model haiku --allowedTools Bash Read Edit Write
#
# `--agent "sh $PWD/bench/agents/reference.sh"` runs the known solutions in place of an agent, in a minute and for free, which checks
# the tasks themselves.
#
# Each agent starts without knowledge of the others. A run of all tasks takes a few minutes, and the agent decides
# what it costs: one task takes a small model about five short commands. The benchmark prints one row for each task:
#
#     task      done  requests  refused  errors  seconds
#     data      yes          3        0       0       14
#
# `requests` counts what the agent asked of DataBrowser, `refused` those that it had to change, and `errors` the
# code that failed. The requests themselves, with their answers, go to `bench/agents/results/<task>.md`: read them to see what
# misled the agent.
using DataBrowser, DataFrames, Statistics, Logging
using DataBrowser: DataBrowserCore
import HTTP, Revise
include("tasks.jl")

const LIVE = joinpath(pkgdir(DataBrowser), "lib", "DataBrowserLive")
if !ispath(joinpath(LIVE, "build", "bin"))
    DataBrowser.desktop_command() = `$(Base.julia_cmd()) --startup-file=no --threads=2 --project=$LIVE -m DataBrowserLive`
    DataBrowser.desktop_depot() = join(DEPOT_PATH, Sys.iswindows() ? ';' : ':')
end

struct Host
    folder::String
    workspace::Any
    server::Any
    raw::Dict{String,String}
end
address(host::Host) = DataBrowser.address(host.server.agents)
raw(folder) = Dict(file => read(joinpath(folder, "samples", file), String) for file in readdir(joinpath(folder, "samples")))
ask(host::Host, path; code) = String(HTTP.post("$(address(host))/$path"; body=code, status_exception=false).body)
function soon(done; timeout=20)
    stop = time() + timeout
    while time() < stop
        done() && return true
        sleep(0.1)
    end
    return false
end

# Write the project into a new folder, with the file of each sample.
function write_project(skill::Bool)::String
    folder = mktempdir()
    cp(joinpath(@__DIR__, "project.jl"), joinpath(folder, "project.jl"))
    write(joinpath(folder, "Project.toml"), "")
    mkdir(joinpath(folder, "samples"))
    for k in 1:8
        celsius = k in (4, 7)
        open(joinpath(folder, "samples", "s0$k.csv"), "w") do io
            println(io, "# sample s0$k\n", celsius ? "temperature_C" : "temperature_K", ",current_A,voltage_V")
            for T in 5:4:297
                R = 20k + 5sin(T / 9) + 90exp(-((T - (k == 3 ? 137 : 60 + 10k)) / 15)^2)
                println(io, celsius ? round(T - 273.15; digits=2) : T, ",", 1e-6 * (1 + T % 3), ",", R * 1e-6 * (1 + T % 3))
            end
        end
    end
    skill && cp(joinpath(pkgdir(DataBrowser), "skills", "databrowser"), mkpath(joinpath(folder, ".claude", "skills")) * "/databrowser")
    return folder
end

function start_host(skill::Bool)::Host
    folder = write_project(skill)
    ## The workspace keeps its files in the folder of the active environment. The packages still come from this one.
    pushfirst!(LOAD_PATH, @__DIR__)
    Base.set_active_project(joinpath(folder, "Project.toml"))
    cd(folder)
    Revise.includet(Main, joinpath(folder, "project.jl"))
    workspace = Core.eval(Main, :(workspace = open_workspace(project)))
    DataBrowser.desktop_app()
    server = Base.invokelatest(DataBrowser.serve, workspace)
    return Host(folder, workspace, server, raw(folder))
end

# A logger that keeps the requests of the agent, which DataBrowser logs.
struct Requests <: AbstractLogger
    kept::Vector{Any}
end
Logging.min_enabled_level(::Requests) = Logging.Debug
Logging.shouldlog(::Requests, level, mod, group, id) = mod === DataBrowser || level >= Logging.Warn
Logging.catch_exceptions(::Requests) = true
Logging.handle_message(requests::Requests, level, message, mod, group, id, file, line; fields...) =
    message == "An agent asked" ? push!(requests.kept, (; fields...)) : level >= Logging.Warn && println(stderr, message)

function run_task(host::Host, task::AgentTask, requests::Requests, command::Cmd, results::String)
    Base.invokelatest(task.prepare, host)
    empty!(requests.kept)
    started = time()
    answer = read(pipeline(setenv(addenv(command, "DATABROWSER_URL" => address(host)); dir=host.folder); stdin=IOBuffer(task.prompt)), String)
    seconds = round(Int, time() - started)
    asked = copy(requests.kept)
    done = try
        Base.invokelatest(task.check, host, answer)
    catch error
        println(stderr, "The check of $(task.name) failed: ", sprint(showerror, error))
        false
    end
    open(joinpath(mkpath(results), task.name * ".md"), "w") do io
        println(io, "# ", task.name, done ? "" : " (not done)", "\n\nTask: ", task.prompt, "\n\nTrap: ", task.trap)
        foreach(r -> println(io, "\n## ", r.method, " ", r.target, "\n\n```julia\n", r.code, "\n```\n\n", r.status, "\n\n```text\n", rstrip(r.text), "\n```"), asked)
        println(io, "\n## Last message\n\n", answer)
    end
    return (; task=task.name, done=done ? "yes" : "no", requests=length(asked), refused=count(r -> r.status >= 400, asked),
        errors=count(r -> startswith(r.text, "ERROR") || occursin("\nERROR", r.text), asked), seconds)
end

function main(arguments)
    arguments = copy(arguments)
    function option!(name, default)
        k = findfirst(==(name), arguments)
        return k === nothing ? default : splice!(arguments, k:k+1)[2]
    end
    command = Cmd(String.(Base.shell_split(option!("--agent", "claude -p --model haiku --allowedTools Bash Read Edit Write"))))
    results = abspath(option!("--results", joinpath(@__DIR__, "results")))
    named = filter(argument -> !startswith(argument, "--"), arguments)
    requests = Requests([])
    global_logger(requests)
    host = start_host(!("--without-skill" in arguments))
    rows = [run_task(host, task, requests, command, results) for task in TASKS if isempty(named) || task.name in named]
    show(stdout, DataFrame(rows); eltypes=false, summary=false, show_row_number=false)
    println()
    return
end
main(ARGS)
