# Open a small workspace in the desktop application DataBrowserLive:
#
#     julia --project=examples --threads=auto examples/live.jl
#
# The script ends when the window closes.
#
# The workspace reads the CSV files of `test/fixtures/TASE`. It holds a tree of every item, where
# the files are selected, a table of the metadata of every item, a plot and the data of the
# selected items, and a table of the rows selected in the data. Ctrl-C stops the script; with `julia -i`, the REPL stays open
# on `workspace` instead.
using DataBrowser
# The functions that a client of the workspace calls, beside those of a project script.
using DataBrowser: wait_workspace_idle!, Selection, selection, visualize!, TreeView, MetadataTable, MakieView, SmartView, TableView
using CSV
using DataFrames: DataFrame
using Makie

# The project keeps its views in `databrowser.toml`, in the folder of the active Julia environment.
# This example uses a temporary folder, so each run starts without views.
Base.set_active_project(joinpath(mktempdir(), "Project.toml"))

project = define_project("Live"; sources=[joinpath(@__DIR__, "..", "test", "fixtures", "TASE")])
# The results of this project go to a temporary folder, away from the Julia environment.
project.values = joinpath(mktempdir(), "values.duckdb")
register_item!(project, :iv;
    detect=file -> endswith(file.filename, ".csv"),
    read=file -> DataFrame(CSV.File(file.filepath)),
    label=(data, metadata) -> metadata[:filename],
)
# One line for each item: the voltage against the current.
register_plot!(project, :iv; label="I–V",
    setup=(data, metadata) -> Figure(),
    draw=function (data, metadata, figure)
        axis = Axis(figure[1, 1]; xlabel="Current (A)", ylabel="Voltage (V)")
        for (d, m) in zip(data, metadata)
            lines!(axis, d.Current_A, d.VoltageHigh_V; label=m[:filename])
        end
    end)

workspace = open_workspace(project; cache=false)
wait_workspace_idle!(workspace)
files = sort(filter(x -> endswith(x, ".csv"), items(workspace)))
# The tree shows every item under its groups. The table shows the metadata of every item and selects
# together with the tree, and the plot shows the selected items.
tree = visualize!(workspace, TreeView(; selection=Selection(files)); id="tree", replace=true)
visualize!(workspace, MetadataTable(; selection=selection(tree)); id="metadata", replace=true)
visualize!(workspace, MakieView(; items=selection(tree)); id="plot", replace=true)
# The view `data` shows the data of the selected items. The rows selected in it make one subitem of
# each item, whose data the view `part` shows as tables. Every window that shows the data of an item as a
# table highlights the rows selected in it.
smart = visualize!(workspace, SmartView(; items=selection(tree)); id="data", replace=true)
visualize!(workspace, SmartView(TableView(); items=selection(smart)); id="part", replace=true)

browser = open_browser(workspace)
while !isinteractive() && isopen(browser)
    sleep(1)
end
