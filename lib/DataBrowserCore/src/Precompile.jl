using PrecompileTools: @compile_workload
using DataBrowserCache: MemoryCache, DuckDBStore
import Dates

# A project for the precompile workload: items of tables, from a source in memory. The code of a
# project compiles when the project first runs. This project runs the code of the engine around it,
# so that a process that loads only this package opens a workspace with compiled code.
# TODO: groups, and the `process` of a group, once a project of this package can give them simply.
struct PrecompileItem{S} <: AbstractDataItem
    id::String
    data::@NamedTuple{time::Vector{Float64}, value::Vector{Float64}}
    metadata::Dict{Symbol,Any}
end
DataBrowserAPI.id(item::PrecompileItem) = item.id
DataBrowserAPI.label(item::PrecompileItem) = item.id
DataBrowserAPI.data(item::PrecompileItem) = item.data
DataBrowserAPI.metadata(item::PrecompileItem) = item.metadata
DataBrowserAPI.reconstruct(::Type{T}, id::AbstractString, data, metadata::Dict) where {T<:PrecompileItem} =
    T(id, data, metadata)

struct PrecompileSourceItem <: AbstractDataSourceItem
    id::String
end
DataBrowserAPI.id(item::PrecompileSourceItem) = item.id
DataBrowserAPI.label(item::PrecompileSourceItem) = item.id
DataBrowserAPI.fingerprint(::PrecompileSourceItem) = 1

struct PrecompileSource <: AbstractDataSource end
DataBrowserAPI.id(::PrecompileSource) = "precompile"
DataBrowserAPI.label(::PrecompileSource) = "Precompile"
DataBrowserAPI.watch_source(source::PrecompileSource, on_change; cancel_token) =
    on_change(DataBrowserAPI.SourceChanges([PrecompileSourceItem("item_$i.csv") for i in 1:20]; complete=true))
Base.read(::PrecompileSource, ids::Vector{String}) = PrecompileSourceItem.(ids)

# With `file`, the items are kept in a DuckDB file at that path.
struct PrecompileProject <: AbstractProject
    file::Union{Nothing,String}
end
DataBrowserAPI.sources(::PrecompileProject) = [PrecompileSource()]
DataBrowserAPI.eager(::PrecompileProject, ::PrecompileItem) = true
DataBrowserAPI.storage(project::PrecompileProject, ::Type{<:PrecompileItem}, _) =
    project.file === nothing ? MemoryCache() : DuckDBStore(project.file)
# The metadata of an item has a value of each type that measurement files give in their headers,
# so that the reads of these columns from `catalog.duckdb` and from a `DuckDBStore` compile here.
function precompile_header(n::Int)::Dict{Symbol,Any}
    started = Dates.DateTime(2025, 1, 1) + Dates.Second(n)
    return Dict{Symbol,Any}(:filename => "item_$n.csv", :number => n, :sample => "S$(n % 3)",
        :date => Dates.Date(started), :started => started, :temperature_K => 300.0 + n, :valid => isodd(n),
        :voltages_V => [-1.0, 0.0, 1.0], :channels => [1, 2])
end
DataBrowserAPI.read(::PrecompileProject, ::PrecompileSource, item::PrecompileSourceItem) =
    PrecompileItem{:read}(first(splitext(item.id)), (time=collect(1.0:100.0), value=rand(100)),
        precompile_header(parse(Int, item.id[6:end-4])))
DataBrowserAPI.process(::PrecompileProject, item::PrecompileItem{:read}) =
    PrecompileItem{:processed}(item.id, (time=item.data.time, value=2 .* item.data.value),
        merge(item.metadata, Dict{Symbol,Any}(:total => sum(item.data.value))))

# Open a workspace of the precompile project with each store, read its items, select some of them in
# a tree and show their metadata, then open it again from the cache and read what a window shows.
function precompile_engine()::Nothing
    ## A project keeps its saved data beside the active environment, which is the user's: a temporary
    ## environment keeps it away from the user's files.
    environment = Base.active_project()
    mktempdir() do folder
        Base.set_active_project(joinpath(folder, "Project.toml"))
        try
            for project in (PrecompileProject(nothing), PrecompileProject(joinpath(folder, "values.duckdb")))
                workspace = open_workspace(project)
                wait_workspace_idle!(workspace)
                workspace.status
                ids = sort!(keys(workspace.items))
                materialize_items(workspace, ids)
                workspace.views["tree"] = TreeView()
                workspace.views["metadata"] = MetadataTable()
                workspace["views/metadata/state/selection"] = DataBrowserAPI.Address("views/tree/state/selection")
                workspace["views/tree/state/selection"] = ids[1:2]
                wait_workspace_idle!(workspace)
                close_workspace!(workspace)
                ## Open it again: now the items come from the cache, and a window reads what it shows
                ## first, as before the workspace closed.
                workspace = open_workspace(project)
                foreach(address -> read(workspace, address), ("clients/DataBrowserLive/layout", "views", "status", "grouptypes", "tags", "metadata"))
                read(workspace, "views/tree/output"; range=1:100)
                foreach(("range", "expanded", "failed", "collapsed", "sort", "groupby", "filter")) do state
                    read(workspace, "views/tree/state/$state")
                end
                read(workspace, "views/tree/output/selection")
                read(workspace, "views/metadata/output"; range=1:50, sort="label DESC")
                read(workspace, "inbox"; range=1:100)
                read(workspace, "failed"; range=1:0)
                wait_workspace_idle!(workspace)
                ## A read after a change of one item moves this item in the order of the tree.
                changed = idkey(published(workspace), ids[1])
                post!(() -> (push!(workspace.changed, changed); nothing), workspace)
                wait_workspace_idle!(workspace)
                read(workspace, "views/tree/output"; range=1:100)
                workspace.items[sort!(keys(workspace.items))]
                close_workspace!(workspace)
            end
        finally
            Base.set_active_project(environment)
        end
    end
    return nothing
end

# The workload logs nothing, so that its lines do not show among the output of precompilation.
@compile_workload Base.CoreLogging.with_logger(precompile_engine, Base.CoreLogging.NullLogger())
# The compiled package keeps the contents of its constants. What these tables say holds only for the environment and the
# session that compiled it: another environment can develop other packages.
CodeRevisions.forget!()
