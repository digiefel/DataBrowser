# The Julia host of the checks: it serves a small workspace, and opens no window.
#
#     julia --project=examples --threads=auto lib/DataBrowserLive/web/test/host.jl FOLDER
#
# The workspace reads the CSV files of `test/fixtures/measurements`. It holds a tree of every item, where
# the files are selected, with a table and a plot of the selected items. With `julia -i`, the checks then run
# code in the REPL.
using DataBrowser
# The functions that a client of the workspace calls, beside those of a project script.
using DataBrowser: wait_workspace_idle!, Selection, TreeView, MetadataTable, MakieView, serve
using CSV
using DataFrames: DataFrame
using Makie

# The project keeps its views in `databrowser.toml`, in the folder of the active Julia environment.
folder = only(ARGS)
# A module in the folder `mods` still finds the packages of the environment that Julia started with.
push!(LOAD_PATH, Base.active_project())
Base.set_active_project(joinpath(folder, "Project.toml"))

project = define_project("Live"; sources=[joinpath(@__DIR__, "..", "..", "..", "..", "test", "fixtures", "measurements")])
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

workspace = open_workspace(project)
wait_workspace_idle!(workspace)
files = sort(filter(x -> endswith(x, ".csv"), keys(workspace.items)))
# The tree shows every item under its groups, and the table and the plot show the items selected
# in it.
workspace.views["tree"] = TreeView()
workspace["views/tree/state/selection"] = files
workspace.views["table"] = MetadataTable()
workspace["views/table/input/items"] = "views/tree/output/selection"
workspace.views["plot"] = MakieView()
workspace["views/plot/input/items"] = "views/tree/output/selection"

# The checks draw the pictures of agents in a page of their own, so no hidden window opens.
DataBrowser.window_open(::Nothing) = true
DataBrowser.take_picture(::Nothing, width, height) = UInt8[]
server = serve(workspace)
# The checks read the address of the runtime interface from this line.
println("Runtime interface at ", DataBrowser.address(server))
while !isinteractive()
    sleep(1)
end
