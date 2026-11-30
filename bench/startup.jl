# The compile time of a new Julia process that opens a project and shows its workspace as
# `open_browser` does: from the end of the `using` lines until the server has answered one message
# of each kind that DataBrowserLive sends. The project registers items with collections, as the
# precompile workload of DataBrowser does, under other names: the compile time is the code that
# compiles again for each project.
#
#     julia --project=bench startup.jl <folder> <output.toml>
#
# The workspace keeps its catalog and its store in `folder`, so a second process opens it again.
folder, output = ARGS
using DataBrowser, CSV, TOML
using DataFrames: DataFrame, nrow
import DataBrowserCore.Workspace as Workspace

Base.cumulative_compile_timing(true)
compiled = first(Base.cumulative_compile_time_ns())
Base.set_active_project(joinpath(folder, "Project.toml"))
project = define_project("Startup")
register_item!(project, :sweep;
    detect=file -> endswith(file.filename, ".csv"),
    read=file -> DataFrame(CSV.File(file.filepath; ntasks=1)),
    label=(data, metadata) -> metadata[:filename],
    process=(input, metadata) -> copy(input),
    analyze=(data, metadata) -> Dict{Symbol,Any}(:count => nrow(data)),
    collection=(data, metadata) -> (; wafer=first(split(metadata[:filename], '_')), die=metadata[:filename]),
)
project.values = joinpath(folder, "values.duckdb")
workspace = open_workspace(project, joinpath(pkgdir(DataBrowser), "test", "fixtures", "TASE"))
Workspace.wait_workspace_idle!(workspace; timeout=120)
DataBrowser._precompile_browser(workspace, Workspace.query_items(workspace))
seconds = (first(Base.cumulative_compile_time_ns()) - compiled) / 1e9
close_workspace!(workspace)
open(io -> TOML.print(io, Dict("compile_s" => seconds)), output, "w")
