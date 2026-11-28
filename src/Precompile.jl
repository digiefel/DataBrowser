using CSV
using DataFrames: DataFrame, nrow

# A project for the precompile workload, on the CSV files of `PRECOMPILE_FIXTURES`. The functions of
# a user's project compile when the project first runs; this project runs the package code around
# them: the source, read, process, analyze and the cache.
function _precompile_project()
    project = define_project("Precompile")
    register_item!(project, :iv;
        detect=file -> endswith(file.filename, ".csv"),
        read=file -> DataFrame(CSV.File(file.filepath; ntasks=1)),
        label=(data, metadata) -> metadata[:filename],
        process=function (input, metadata)
            data = copy(input)
            data.engine_warm = data.Current_A ./ max.(abs.(data.VoltageHigh_V), 1e-12)
            return data
        end,
        analyze=(data, metadata) -> Dict{Symbol,Any}(:rows => nrow(data)),
    )
    return project
end

const PRECOMPILE_FIXTURES = joinpath(@__DIR__, "..", "test", "fixtures", "TASE")

# Open a workspace of the precompile project on the fixtures, read its processed items and select
# every item; then open it again from the cache.
function _precompile_engine()::Nothing
    project = _precompile_project()
    # A workspace keeps its catalog and its settings beside the active environment, which is the
    # user's, and so does the project with its results: a temporary environment keeps them away from
    # the user's files.
    environment = Base.active_project()
    mktempdir() do folder
        Base.set_active_project(joinpath(folder, "Project.toml"))
        project.values = joinpath(folder, "values.duckdb")
        workspace = open_workspace(project, PRECOMPILE_FIXTURES)
        wait_workspace_idle!(workspace)
        workspace_status(workspace)
        ids = query_items(workspace)
        items(select(workspace, ids))
        select!(workspace, ids)
        selection(workspace)
        close_workspace!(workspace)
        # Open the folder again: now the items come from the cache.
        workspace = open_workspace(project, PRECOMPILE_FIXTURES)
        wait_workspace_idle!(workspace)
        items(select(workspace, query_items(workspace)))
        close_workspace!(workspace)
        Base.set_active_project(environment)
    end
    return nothing
end

# The workload logs nothing, so that its lines do not show among the output of precompilation.
@compile_workload Base.CoreLogging.with_logger(_precompile_engine, Base.CoreLogging.NullLogger())
