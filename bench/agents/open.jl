# Open a tool of the gallery in DataBrowser, to try it:
#
#     julia -i --project=bench/agents --threads=auto bench/agents/open.jl bench/agents/gallery/<attempt>
#
# It opens a copy of the project in a temporary folder, so the gallery stays as it is. The tools need the desktop app and
# the page of this checkout, since the released app can't show them. A tool that draws with WgpuMakie needs macOS or Windows:
# the web view of Linux has no WebGPU.
using DataBrowser
import Revise
ispath(joinpath(pkgdir(DataBrowser), "lib", "DataBrowserLive", "build", "page", "index.html")) ||
    error("This checkout has no build of DataBrowserLive. Make it with `sh scripts/build.sh`, then start again.")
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
