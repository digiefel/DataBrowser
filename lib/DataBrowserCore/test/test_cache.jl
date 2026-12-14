using Test, DataBrowserAPI, DataBrowserCore
import DataBrowserCore.Workspace as W

# A project without a store, whose items are in the cache while something takes their data: the read
# of the source item "n" gives "a n" and "b n", and a `process` takes each of them. The reads and the
# calls of 200 source items end in many orders within one run.
const CACHE_SOURCE_ITEMS = 200
struct CacheProject <: AbstractProject
    eager::Bool
end
struct CacheSource <: AbstractDataSource end
struct CacheSourceItem <: AbstractDataSourceItem
    name::String
end
struct CacheItem{S} <: AbstractDataItem
    name::String
    data::Vector{Float64}
end
DataBrowserAPI.project_name(::CacheProject) = "cache"
DataBrowserAPI.sources(::CacheProject) = [CacheSource()]
DataBrowserAPI.id(::CacheSource) = "source"
DataBrowserAPI.label(::CacheSource) = "source"
DataBrowserAPI.watch_source(::CacheSource, on_change; cancel_token) = on_change(DataBrowserAPI.SourceChanges(CacheSourceItem.(string.(1:CACHE_SOURCE_ITEMS)); complete=true))
Base.read(::CacheSource, ids::Vector{String}) = CacheSourceItem.(ids)
DataBrowserAPI.id(item::CacheSourceItem) = item.name
DataBrowserAPI.label(item::CacheSourceItem) = item.name
DataBrowserAPI.fingerprint(::CacheSourceItem) = 1
DataBrowserAPI.id(item::CacheItem) = item.name
DataBrowserAPI.data(item::CacheItem) = item.data
DataBrowserAPI.eager(project::CacheProject, ::CacheItem{:read}) = project.eager
const CACHE_READS = Threads.Atomic{Int}(0)
function DataBrowserAPI.read(::CacheProject, ::CacheSource, item::CacheSourceItem)
    Threads.atomic_add!(CACHE_READS, 1)
    return [CacheItem{:read}("a $(item.name)", [1.0]), CacheItem{:read}("b $(item.name)", [2.0])]
end
DataBrowserAPI.process(::CacheProject, item::CacheItem{:read}) = CacheItem{:processed}(item.name, 10 .* item.data)

@testset "the cache keeps data only while something takes it (eager=$eager)" for eager in (true, false)
    CACHE_READS[] = 0
    workspace = W.open_workspace(CacheProject(eager); cache=false)
    cached(x) = cache_info(workspace, computation(workspace, x)).cached
    try
        W.wait_workspace_idle!(workspace)
        # An eager `process` took the data of the read before it left the cache.
        @test CACHE_READS[] == CACHE_SOURCE_ITEMS
        @test !any(cached, ["$x $n" for x in ("a", "b") for n in 1:CACHE_SOURCE_ITEMS])

        @test workspace["a 1"].data == [10.0]
        @test timedwait(() -> !cached("a 1"), 10) === :ok

        # A view keeps the data of the item that it shows, and only that one.
        address = "view/shown/input/items"
        visualize!(workspace, SmartView(; items=FixedItems(["a 1", "b 1"])); id="shown")
        subscription = W.subscribe(_ -> nothing, workspace, address)
        shown(x) = !read(workspace, address; path=[x]).working
        @test timedwait(() -> shown("a 1"), 10) === :ok
        W.wait_workspace_idle!(workspace)
        @test cached("a 1") && !cached("b 1")
        reads = CACHE_READS[]
        @test workspace["a 1"].data == [10.0]
        @test CACHE_READS[] == reads

        close(subscription)
        @test timedwait(() -> !cached("a 1"), 10) === :ok
    finally
        W.close_workspace!(workspace)
    end
end

@testset "the cache stays within the limit of databrowser.toml, and dropped data is made again" begin
    mktempdir() do folder
        Base.set_active_project(joinpath(folder, "Project.toml"))
        try
            workspace = W.open_workspace(CacheProject(false))
            # The workspace keeps these 20 results of 80 KB, which take more than the limit together.
            results = [Computation(fill, Float64(n), 10_000) for n in 1:20]
            held() = count(result -> cache_info(workspace, result).cached, results)
            try
                W.wait_workspace_idle!(workspace)
                @test read(workspace, "cache_memory_limit").text == "1 GB"
                foreach(result -> evaluate(workspace, result), results)
                @test held() == 20
                @test_throws ArgumentError W.write!(workspace, "cache_memory_limit", "a lot")
                W.write!(workspace, "cache_memory_limit", "800 KB")
                @test timedwait(() -> held() <= 10, 10) === :ok
                @test all(n -> evaluate(workspace, results[n]) == fill(Float64(n), 10_000), 1:20)
            finally
                W.close_workspace!(workspace)
            end
            workspace = W.open_workspace(CacheProject(false))
            try
                @test read(workspace, "cache_memory_limit").text == "800 KB"
            finally
                W.close_workspace!(workspace)
            end
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

# A project whose 24 items each take a long `process`, for the test of interactive work.
struct LongProject <: AbstractProject end
struct LongItem{S} <: AbstractDataItem
    name::String
end
const LONG_RUNNING, LONG_MOST, LONG_DONE = Threads.Atomic{Int}(0), Threads.Atomic{Int}(0), Threads.Atomic{Int}(0)
DataBrowserAPI.project_name(::LongProject) = "long"
DataBrowserAPI.sources(::LongProject) = [CacheSource()]
DataBrowserAPI.id(item::LongItem) = item.name
DataBrowserAPI.data(::LongItem) = nothing
DataBrowserAPI.eager(::LongProject, ::LongItem{:read}) = true
DataBrowserAPI.read(::LongProject, ::CacheSource, item::CacheSourceItem) =
    parse(Int, item.name) <= 24 ? [LongItem{:read}(item.name)] : LongItem{:read}[]
function DataBrowserAPI.process(::LongProject, item::LongItem{:read})
    Threads.atomic_max!(LONG_MOST, Threads.atomic_add!(LONG_RUNNING, 1) + 1)
    sleep(0.4)
    Threads.atomic_sub!(LONG_RUNNING, 1)
    Threads.atomic_add!(LONG_DONE, 1)
    return LongItem{:processed}(item.name)
end

@testset "long calls leave a worker free for interactive work" begin
    workspace = W.open_workspace(LongProject(); cache=false)
    try
        workers = length(workspace.workers)
        # The first call tells that the calls take long.
        @test timedwait(() -> LONG_DONE[] >= workers, 60; pollint=0.01) === :ok
        LONG_MOST[] = 0
        before = LONG_DONE[]
        # One after the other, while the long calls run: each waits for no more than one of them.
        @test [evaluate(workspace, Computation(+, n, 1)) for n in 1:5] == 2:6
        workers > 2 && @test LONG_DONE[] - before <= workers && LONG_DONE[] < 24
        W.wait_workspace_idle!(workspace)
        @test LONG_DONE[] == 24
        workers > 1 && @test LONG_MOST[] < workers
    finally
        W.close_workspace!(workspace)
    end
end

const REMADE = Threads.Atomic{Int}(0)
remade(n) = (Threads.atomic_add!(REMADE, 1); sleep(0.2); fill(n, 10))
@testset "several scripts that need the same dropped data have it made again once" begin
    workspace = W.open_workspace(CacheProject(false); cache=false)
    try
        result = Computation(remade, 1)
        evaluate(workspace, result)
        c = W.key(workspace, result, nothing)
        delete!(workspace.stores.cache_values, Vector{Int}, workspace.catalog.result[c])
        REMADE[] = 0
        taken = fetch.([Threads.@spawn(evaluate(workspace, result)) for _ in 1:4])
        @test REMADE[] == 1
        @test all(==(fill(1, 10)), taken) && !any(x -> x === taken[1], taken[2:4])
    finally
        W.close_workspace!(workspace)
    end
end
