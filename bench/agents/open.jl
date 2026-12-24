# Open a tool of the gallery in DataBrowser, to try it:
#
#     julia -i --project=bench/agents --threads=auto bench/agents/open.jl bench/agents/gallery/<attempt>
#
# It opens a copy of the project in a temporary folder, so the gallery stays as it is.
using DataBrowser
import Revise
let folder = joinpath(mktempdir(), "project")
    cp(joinpath(only(ARGS), "project"), folder)
    pushfirst!(LOAD_PATH, @__DIR__)
    Base.set_active_project(joinpath(folder, "Project.toml"))
    cd(folder)
end
Revise.includet(joinpath(pwd(), "project.jl"))
workspace = open_workspace(project)
isfile("handover.jl") && include(joinpath(pwd(), "handover.jl"))
browser = open_browser(workspace)
