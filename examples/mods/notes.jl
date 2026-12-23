# Two views drawn by mods of the project, in the desktop application DataBrowserLive:
#
#     julia --project=bench --threads=auto -i examples/mods/notes.jl
#
# The mods are in the folder `mods`, next to this script. `mods/counter.html`
# draws a counter, whose view type `Counter` is in `views.jl`, as a whole page in a frame. `mods/note.js`
# draws a note as a module in the web client of DataBrowserLive, and describes the view type `Note`
# itself, with no Julia code: the command "Open view" offers "Note" once DataBrowserLive has loaded
# the mod. Save a change to any of the three files while the window is open, and the windows of that
# view type draw again with it. Two windows of one view show the same state.
using DataBrowser, DataBrowserAPI, Revise
using DataBrowser: visualize!, write!

# Revise loads each saved change of the view types.
includet(joinpath(@__DIR__, "views.jl"))

# A project without items: it only holds the views.
struct ModsProject <: AbstractProject end
DataBrowserAPI.sources(::ModsProject) = AbstractDataSource[]
DataBrowserAPI.project_folder(::ModsProject) = @__DIR__
DataBrowserAPI.config(::ModsProject) = ProjectConfig(save=false)

workspace = open_workspace(ModsProject())
if isempty(read(workspace, "views").table.id)
    visualize!(workspace, Counter(); id="counter")
    write!(workspace, "client/DataBrowserLive/layout", (; split="right", ratio=0.5, first=(; id="w-counter", view="counter"), second=(; id="w-counter2", view="counter")))
end

browser = open_browser(workspace)
while !isinteractive() && isopen(browser)
    sleep(1)
end
