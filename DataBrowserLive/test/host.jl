# The Julia host of the checks: it serves a small workspace, and opens no window.
#
#     julia --project=examples --threads=auto DataBrowserLive/test/host.jl FOLDER
#
# The workspace reads the CSV files of `test/fixtures/TASE`. It holds a tree of every item, where
# the files are selected, with a table and a plot of the selected items. With `julia -i`, the checks then run
# code in the REPL.
using DataBrowser
# The functions that a client of the workspace calls, beside those of a project script.
using DataBrowser: wait_workspace_idle!, Selection, select!, selection, visualize!, TreeView, MetadataTable, PlotView, serve
using CSV
using DataFrames: DataFrame
using Makie

# The project keeps its views in `databrowser.toml`, in the folder of the active Julia environment.
folder = only(ARGS)
Base.set_active_project(joinpath(folder, "Project.toml"))

project = define_project("Live"; sources=[joinpath(@__DIR__, "..", "..", "test", "fixtures", "TASE")])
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
        ## The checks read the limits of the axis.
        global axis = Axis(figure[1, 1]; xlabel="Current (A)", ylabel="Voltage (V)")
        for (d, m) in zip(data, metadata)
            lines!(axis, d.Current_A, d.VoltageHigh_V; label=m[:filename])
        end
    end)

workspace = open_workspace(project; cache=false)
wait_workspace_idle!(workspace)
files = sort(filter(x -> endswith(x.id, ".csv"), workspace).id)
# The tree shows every item under its groups, and the table and the plot show the items selected
# in it.
tree = visualize!(workspace, TreeView(; selection=Selection(files)); id="tree")
visualize!(workspace, MetadataTable(; items=selection(tree)); id="table")
visualize!(workspace, PlotView(; items=selection(tree)); id="plot")

server = serve(workspace)
# The checks read the start of the paths of the sockets from this line.
println("Runtime interface at ", DataBrowser.sockets(workspace))
while !isinteractive() && isopen(server)
    sleep(1)
end
