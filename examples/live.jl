# Serve a small workspace to a client such as DataBrowserLive:
#
#     julia --project=examples --threads=auto examples/live.jl [FOLDER]
#
# The workspace reads the CSV files of `test/fixtures/TASE`, selects them, and holds three views
# of the selected items, a table, a plot and their data, beside a tree of every item and a table
# of the rows selected in the data. Ctrl-C stops the script; with `julia -i`, the REPL stays open
# on `workspace` instead.
using DataBrowser
# The functions that a client of the workspace calls, beside those of a project script.
using DataBrowser: wait_workspace_idle!, query_items, select!, selection, visualize!, TreeView, TableView, PlotView, ValueView, Link, serve
using CSV
using DataFrames: DataFrame
# With these two packages loaded, `serve` draws each plot view in a web page.
using WGLMakie, Bonito

# The project keeps its views in `databrowser.toml`, in the folder of the active Julia environment.
# This example uses the folder given as its first argument, or a temporary folder, where each run
# starts without views.
folder = isempty(ARGS) ? mktempdir() : ARGS[1]
Base.set_active_project(joinpath(folder, "Project.toml"))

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
select!(workspace, filter(endswith(".csv"), query_items(workspace)))
# The tree shows every item under its groups. A selection made in it is the selection of the
# workspace, which the table and the plot show.
visualize!(workspace, TreeView(); id="tree")
visualize!(workspace, TableView(); id="table")
visualize!(workspace, PlotView(); id="plot")
# The value view shows the data of the selected items. The rows selected in it make one subitem of
# each item, which the table `part` shows, and every window that shows the data of an item
# highlights the rows selected in it.
visualize!(workspace, ValueView(); id="value")
visualize!(workspace, TableView(; rows=Link("value", :selection)); id="part")

server = serve(workspace)
# The checks of DataBrowserLive read the start of the paths of the sockets from this line.
println("Runtime interface at ", DataBrowser.sockets(workspace))
while !isinteractive() && isopen(server)
    sleep(1)
end
