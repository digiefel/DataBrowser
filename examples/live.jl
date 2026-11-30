# Open a small workspace in the desktop application DataBrowserLive:
#
#     julia --project=examples --threads=auto examples/live.jl
#
# The script ends when the window closes. With a folder as argument, it opens no window, and serves
# the workspace in that folder to a client that you start yourself.
#
# The workspace reads the CSV files of `test/fixtures/TASE`, selects them, and holds two views
# of the selected items, a table and a plot, beside a tree of every item. Ctrl-C
# stops the script; with `julia -i`, the REPL stays open on `workspace` instead.
using DataBrowser
# The functions that a client of the workspace calls, beside those of a project script.
using DataBrowser: wait_workspace_idle!, query_items, select!, selection, visualize!, TreeView, TableView, PlotView, open_browser, serve
using CSV
using DataFrames: DataFrame
using Makie

# The workspace keeps its views in `databrowser.toml`, in the folder of the active Julia environment,
# and `serve` writes the path of its socket there. This example uses the folder given as its first argument, or
# a temporary folder, where each run starts without views.
folder = isempty(ARGS) ? mktempdir() : ARGS[1]
Base.set_active_project(joinpath(folder, "Project.toml"))

project = define_project("Live")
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

workspace = open_workspace(project, joinpath(@__DIR__, "..", "test", "fixtures", "TASE"); cache=false)
wait_workspace_idle!(workspace)
select!(workspace, filter(endswith(".csv"), query_items(workspace)))
# The tree shows every item under its groups. A selection made in it is the selection of the
# workspace, which the table and the plot show.
visualize!(workspace, TreeView(); id="tree")
visualize!(workspace, TableView(); id="table")
visualize!(workspace, PlotView(); id="plot")

running = isempty(ARGS) ? open_browser(workspace) : serve(workspace)
println("Runtime interface of ", folder)
while !isinteractive() && isopen(running)
    sleep(1)
end
