# Serve a small workspace to a client such as DataBrowserLive:
#
#     julia --project=. --threads=auto examples/live.jl
#
# The workspace reads the CSV files of `test/fixtures/TASE`, selects all of them, and holds one
# table view of the selected items. Ctrl-C stops the script; with `julia -i`, the REPL stays open
# on `workspace` instead.
using DataBrowser
using CSV
using DataFrames: DataFrame

# The workspace keeps its views in `views.json`, in the folder of the active Julia environment.
# This example keeps them in a temporary folder, so each run starts without views.
Base.set_active_project(joinpath(mktempdir(), "Project.toml"))

project = define_project("Live")
register_item!(project, :iv;
    detect=file -> endswith(file.filename, ".csv"),
    read=file -> DataFrame(CSV.File(file.filepath)),
    label=(data, metadata) -> metadata[:filename],
)

workspace = open_workspace(project, joinpath(@__DIR__, "..", "test", "fixtures", "TASE"); cache=false)
wait_workspace_idle!(workspace)
select!(workspace, query_items(workspace))
visualize!(workspace, TableView(); id="table")

server = serve(workspace)
println("Runtime interface at ws://127.0.0.1:8710/runtime")
isinteractive() || wait(server)
