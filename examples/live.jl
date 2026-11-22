# Serve a small workspace to a client such as DataBrowserLive:
#
#     julia --project=examples --threads=auto examples/live.jl [FOLDER]
#
# The workspace reads the CSV files of `test/fixtures/TASE`, selects them, and holds two views
# of the selected items, a table and a plot, beside a tree of every item and a terminal. Ctrl-C
# stops the script; with `julia -i`, the REPL stays open on `workspace` instead.
using DataBrowser
using CSV
using DataFrames: DataFrame
# With these two packages loaded, `serve` draws each plot view in a web page.
using WGLMakie, Bonito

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
    setup=selection -> Figure(),
    draw=function (selection, figure)
        axis = Axis(figure[1, 1]; xlabel="Current (A)", ylabel="Voltage (V)")
        for item in selection
            lines!(axis, item.data.Current_A, item.data.VoltageHigh_V; label=item.label)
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
# A terminal that runs the shell of the user in the folder of the workspace.
# TODO: the runtime interface has no way for a client to add a view, so the command `terminal.new`
# of DataBrowserLive only shows a terminal view that a script added, as this one.
visualize!(workspace, TerminalView(); id="terminal")

server = serve(workspace)
println("Runtime interface of ", folder)
while !isinteractive() && isopen(server)
    sleep(1)
end
