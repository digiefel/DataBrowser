# What both benchmarks of agents share: a running workspace, the requests that an agent sends to it, and the skill.
using DataBrowser, Logging
using DataBrowser: DataBrowserCore, close_workspace!, write!
import HTTP, Revise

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
address(host::Host) = DataBrowser.address(host.server.agents)
ask(host::Host, path; code) = String(HTTP.post("$(address(host))/$path"; body=code, status_exception=false).body)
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
