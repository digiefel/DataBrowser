# One attempt of an agent at a story, in a Julia process of its own. `stories.jl` starts it:
#
#     julia --project=bench/agents --threads=2,1 bench/agents/attempt.jl <story> <folder for the report> <agent> [<follow-up>]
#
# `<agent>` is the command that gets the first message of the user, and `<follow-up>` the one that gets each later message.
#
#     messages of the user ──▶ agent ──▶ project in a new folder, open in this process
#                                                    │
#     "write handover.jl" ───▶ agent ──▶ how to set and read the tool that it made
#                                                    │
#                              checks ◀──────────────┴──────────── page in a browser without a window
#
# With `-` as the agent, no agent runs: the checks use the project that an earlier attempt left in the folder for the
# report. That tells whether a changed check, or a change of DataBrowser, gives the same tool another result.
#
# The report is `report.json` with the results, `transcript.md` with what the agent sent, `project` with its code, and
# `view.png` with the picture of the view.
include("story.jl")
using DataBrowser, Logging
using DataBrowser: close_workspace!, write!
import JSON, Revise

const LIVE = joinpath(pkgdir(DataBrowser), "lib", "DataBrowserLive")
if !ispath(joinpath(LIVE, "build", "bin"))
    DataBrowser.desktop_command() = `$(Base.julia_cmd()) --startup-file=no --threads=2 --project=$LIVE -m DataBrowserLive`
    DataBrowser.desktop_depot() = join(DEPOT_PATH, Sys.iswindows() ? ';' : ':')
end

struct Host
    folder::String
    workspace::Any
    server::Any
end
# The address where an agent runs code.
agent_address(host::Host) = replace(DataBrowser.address(host.server), "ws:" => "http:")
# Whether `done()` holds within `timeout` seconds.
function soon(done; timeout=20)
    stop = time() + timeout
    while time() < stop
        done() && return true
        sleep(0.1)
    end
    return false
end

# Give the project in `folder` the skill for agents, as a user of Claude Code would.
add_skill(folder) = cp(joinpath(pkgdir(DataBrowser), "skills", "databrowser"), mkpath(joinpath(folder, ".claude", "skills")) * "/databrowser")

# Open the project in `folder`, whose code is `project.jl`, and serve its workspace.
function start_host(folder)::Host
    ## The workspace keeps its files in the folder of the active environment. The packages still come from this one.
    pushfirst!(LOAD_PATH, @__DIR__)
    Base.set_active_project(joinpath(folder, "Project.toml"))
    cd(folder)
    Revise.includet(Main, joinpath(folder, "project.jl"))
    workspace = Core.eval(Main, :(workspace = open_workspace(project)))
    DataBrowser.desktop_app()
    server = Base.invokelatest(DataBrowser.serve, workspace)
    return Host(folder, workspace, server)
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

# How many of the requests `asked` gave an error.
errors(asked) = count(r -> startswith(r.text, "ERROR") || occursin("\nERROR", r.text), asked)

# The requests `asked` and their answers, as Markdown, without the secret in the address of the host.
function write_requests(io, asked)
    hidden(text) = replace(text, r"127\.0\.0\.1:\d+/[0-9a-f]{32}" => "127.0.0.1:<port>/<token>")
    for r in asked
        println(io, "\n## ", r.method, " ", r.target, "\n\n```julia\n", hidden(r.code), "\n```\n\n", r.status, "\n\n```text\n", hidden(rstrip(r.text)), "\n```")
    end
end

# A tool that an agent made, as the checks use it: the functions of `handover.jl` by their names, such as
# `tool.potential(…)`, and the page that shows its view in the window `tool.window`.
struct Tool
    host::Host
    page::Base.Process
    view::String
    window::String
end
Base.getproperty(tool::Tool, name::Symbol) =
    name in fieldnames(Tool) ? getfield(tool, name) :
    name === :workspace ? getfield(tool, :host).workspace :
    (values...) -> Base.invokelatest(Base.invokelatest(getglobal, Main, name), values...)

# Send a command to `page.mjs`, and give its answer.
function ask_page(page, command)
    println(page, command)
    answer = JSON.parse(readline(page))
    answer isa AbstractDict && haskey(answer, "error") && error("the page: ", answer["error"])
    return answer
end

# Show the view `id` alone in a window, and open the page.
function open_page(host::Host, id)
    write!(host.workspace, "client/DataBrowserLive/layout", (; id="w-$id", view=id))
    return Tool(host, open(`node $(joinpath(@__DIR__, "page.mjs")) $(DataBrowser.address(host.server)) $(joinpath(host.folder, "mods"))`, "r+"), id, "w-$id")
end

# Close the workspace, open the project again in a new Julia process, and give whether `condition` is true there.
function reopened(tool::Tool, condition)::Bool
    close(tool.host.server)
    close_workspace!(tool.host.workspace)
    code = """
        pushfirst!(LOAD_PATH, $(repr(@__DIR__)))
        Base.set_active_project(joinpath(pwd(), "Project.toml"))
        include(joinpath(pwd(), "project.jl"))
        workspace = open_workspace(project)
        isfile("handover.jl") && include(joinpath(pwd(), "handover.jl"))
        found = $condition
        DataBrowser.close_workspace!(workspace)
        exit(found ? 0 : 1)
        """
    return success(pipeline(Cmd(`$(Base.julia_cmd()) --project=$(@__DIR__) --startup-file=no -e $code`; dir=tool.host.folder); stderr))
end

# Send one message to the agent. Claude Code answers with JSON, which also says what the message cost.
function send(host::Host, command::Cmd, message)
    text = read(pipeline(ignorestatus(setenv(addenv(command, "DATABROWSER_URL" => agent_address(host)); dir=host.folder)); stdin=IOBuffer(message), stderr), String)
    answer = try JSON.parse(text) catch; nothing end
    answer isa AbstractDict && haskey(answer, "result") || return (; text, dollars=nothing, tokens=nothing)
    usage = get(answer, "usage", Dict())
    tokens = sum(name -> something(get(usage, name, 0), 0), ["input_tokens", "cache_creation_input_tokens", "cache_read_input_tokens", "output_tokens"])
    return (; text=string(answer["result"]), dollars=get(answer, "total_cost_usd", nothing), tokens)
end

handover_message(story) = """
Good. Last, write a file `handover.jl` in the folder of the project, so that I can use the view from Julia. It starts with \
`const view_id = "<id of the view>"`, and defines these functions, which use the view as it is and compute nothing on their own:

$(story.handover)

Load it, and try each function."""

function run_checks(tool::Tool, story)
    return map(story.checks) do (name, check)
        reason = ""
        passed = try
            Base.invokelatest(check, tool) === true
        catch error
            reason = first(sprint(showerror, error), 500)
            false
        end
        (; name, passed, reason)
    end
end

total(values) = all(isnothing, values) ? nothing : sum(something.(values, 0))

# Let the agent make the tool, and give what it took.
function make_tool(host::Host, story, requests::Requests, results, agent, followup)
    started = time()
    seconds() = round(Int, time() - started)
    first_view = Ref{Union{Nothing,Int}}(nothing)
    working = Ref(true)
    watching = Threads.@spawn while working[] && first_view[] === nothing
        isempty(views(host.workspace)) || (first_view[] = seconds())
        sleep(0.5)
    end
    answers = [send(host, Cmd(Base.shell_split(k == 1 ? agent : followup)), message) for (k, message) in enumerate(story.messages)]
    done = seconds()
    isempty(story.handover) || push!(answers, send(host, Cmd(Base.shell_split(followup)), handover_message(story)))
    working[] = false
    wait(watching)

    open(joinpath(results, "transcript.md"), "w") do io
        for (message, answer) in zip([story.messages; handover_message(story)], answers)
            println(io, "# The user\n\n", message, "\n\n# The agent\n\n", answer.text, "\n")
        end
        println(io, "# What the agent sent to DataBrowser")
        write_requests(io, requests.kept)
    end
    cp(host.folder, joinpath(results, "project"); force=true)
    return Dict{String,Any}("first_view" => first_view[], "done" => done, "dollars" => total([answer.dollars for answer in answers]),
        "tokens" => total([answer.tokens for answer in answers]), "requests" => length(requests.kept), "errors" => errors(requests.kept))
end

function main(name, results, agent, followup=agent)
    story = read_story(name)
    again = agent == "-"
    folder = joinpath(mktempdir(), "project")
    cp(again ? joinpath(results, "project") : joinpath(@__DIR__, "projects", story.project), folder)
    if !again
        write(joinpath(folder, "Project.toml"), "")
        add_skill(folder)
    end
    requests = Requests([])
    global_logger(requests)
    host = start_host(folder)
    report = again ? JSON.parsefile(joinpath(results, "report.json"); dicttype=Dict{String,Any}) : make_tool(host, story, requests, results, agent, followup)

    checks = try
        ## Without `handover.jl`, the tool is the view that the agent added last.
        id = if isempty(story.handover)
            isempty(views(host.workspace)) && error("the agent added no view")
            String(last(collect(keys(views(host.workspace)))))
        else
            Base.include(Main, joinpath(folder, "handover.jl"))
            Base.invokelatest(getglobal, Main, :view_id)
        end
        tool = open_page(host, id)
        picture = joinpath(results, "view.png")
        try
            ask_page(tool.page, "box $(tool.window)")
            sleep(3)
            ask_page(tool.page, "picture $picture")
        catch error
            println(stderr, "No picture of the view: ", sprint(showerror, error))
        end
        found = run_checks(tool, story)
        close(tool.page)
        found
    catch error
        reason = first(sprint(showerror, error), 500)
        [(; name, passed=false, reason) for (name, _) in story.checks]
    end

    merge!(report, Dict("story" => name, "solved" => all(check -> check.passed, checks), "checks" => checks))
    write(joinpath(results, "report.json"), JSON.json(report, 2))
    exit()
end
main(ARGS...)
