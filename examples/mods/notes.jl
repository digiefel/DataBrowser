# Two views drawn by mods of the project, in the desktop application DataBrowserLive:
#
#     julia --project=bench --threads=auto -i examples/mods/notes.jl
#
# The view types `Note` and `Counter` are in `views.jl`, and their mods are in the folder `mods`,
# next to the `databrowser.toml` of this project: `mods/note.js` draws a note as a module in the web
# client of DataBrowserLive, and `mods/counter.html` draws a counter as a whole page in a frame. Save a
# change to any of the three files while the window is open, and the windows of that view type draw
# again with it. Two windows of one view show the same state.
using DataBrowser, DataBrowserAPI, Revise
using DataBrowser: visualize!, write!

# Revise loads each saved change of the view types.
includet(joinpath(@__DIR__, "views.jl"))

# A project without items: it only holds the views.
struct ModsProject <: AbstractProject end
DataBrowserAPI.sources(::ModsProject) = AbstractDataSource[]
DataBrowserAPI.project_folder(::ModsProject) = @__DIR__

workspace = open_workspace(ModsProject(); cache=false)
if isempty(read(workspace, "views").table.id)
    visualize!(workspace, Note(); id="note")
    visualize!(workspace, Counter(); id="counter")
    window(view) = (; id="w-$view", view)
    split(direction, ratio, first, second) = (; split=direction, ratio, first, second)
    write!(workspace, "layout", split("right", 0.5, split("down", 0.5, window("note"), (; id="w-note2", view="note")), window("counter")))
end

browser = open_browser(workspace)
while !isinteractive() && isopen(browser)
    sleep(1)
end
