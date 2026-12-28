# A widget of the project for a value in its code, in the desktop application DataBrowserLive:
#
#     julia --project=bench --threads=auto examples/widgets/widgets.jl
#
# The window shows how three filters answer to a pulse, and beside the plot, its code from `response.jl`. A click on
# `Pulse(2, 0.8)` there opens a drawing of the pulse: drag its corner, and the plot follows. A click on `:square` opens a list of shapes. Both come
# from the mod in the folder `mods`: `pulse.jl` says which code has a widget, and `pulse.js` draws the pulse.
#
# The drag changes `response.jl`. Save a change of any of these files while the window is open, and the window shows it. In the terminal in the window,
#
#     write!(workspace, "modules", Dict("pulse.jl" => false))
#
# switches the module in `pulse.jl` off, and then the two numbers of the pulse have a slider each. `modules(workspace)` lists all modules.
using DataBrowser, Revise
using DataBrowser: wait_workspace_idle!, item_address, visualize!, write!, modules, MakieView, CodeView

# Revise loads each saved change of the code.
includet(joinpath(@__DIR__, "response.jl"))

# One file for each filter, which holds the time in ms that the filter takes to follow its input.
filters = mkpath(joinpath(mktempdir(), "filters"))
foreach(time -> write(joinpath(filters, "$time ms.txt"), string(time)), (0.2, 0.7, 2.0))

# The code and the mods of the project are in this folder. The packages that they load stay those of the environment that Julia started with.
push!(LOAD_PATH, Base.active_project())
Base.set_active_project(joinpath(@__DIR__, "Project.toml"))
project = define_project("Filters"; sources=[filters], config=ProjectConfig(save=false))
register_item!(project, :filter; detect=file -> endswith(file.filename, ".txt"), read=file -> parse(Float64, read(file.filepath, String)))
register_plot!(project, :filter; label="Response", setup=(data, metadata) -> Figure(), draw=draw_response)

workspace = open_workspace(project)
wait_workspace_idle!(workspace)
visualize!(workspace, MakieView(; items=item_address.(filter(endswith(".txt"), items(workspace)))); id="plot")
visualize!(workspace, CodeView(; code="view/plot/code"); id="code")
write!(workspace, "client/DataBrowserLive/layout", (; split="right", ratio=0.5, first=(; id="w-plot", view="plot"), second=(; id="w-code", view="code")))

browser = open_browser(workspace)
while !isinteractive() && isopen(browser)
    sleep(1)
end
