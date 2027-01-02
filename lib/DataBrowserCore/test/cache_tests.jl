@testsetup module CacheTests

using Test, DataBrowserAPI, DataBrowserCore
import DataBrowserCore as DBCore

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

# A project with one item, whose `process` changes the data of the item that it takes, and ends once
# `CHANGING_GOES_ON` is notified.
struct ChangingProject <: AbstractProject end
const ITEM_CHANGED, CHANGING_GOES_ON = Base.Event(), Base.Event()
DataBrowserAPI.project_name(::ChangingProject) = "changing"
DataBrowserAPI.sources(::ChangingProject) = [CacheSource()]
DataBrowserAPI.eager(::ChangingProject, ::CacheItem{:read}) = true
DataBrowserAPI.read(::ChangingProject, ::CacheSource, item::CacheSourceItem) =
    item.name == "1" ? [CacheItem{:read}("a 1", [1.0])] : CacheItem{:read}[]
function DataBrowserAPI.process(::ChangingProject, item::CacheItem{:read})
    item.data .*= 2
    notify(ITEM_CHANGED)
    wait(CHANGING_GOES_ON)
    return CacheItem{:processed}(item.name, item.data)
end

# A project whose 24 items each take a long `process`, for the test of interactive work.
struct LongProject <: AbstractProject end
struct LongItem{S} <: AbstractDataItem
    name::String
end
const LONG_RUNNING, LONG_MOST, LONG_DONE = Threads.Atomic{Int}(0), Threads.Atomic{Int}(0), Threads.Atomic{Int}(0)
# Notified whenever a call starts, for `running_at_least`.
const LONG_STARTED = Threads.Condition()
running_at_least(n) = @lock LONG_STARTED (while LONG_RUNNING[] < n; wait(LONG_STARTED); end)
DataBrowserAPI.project_name(::LongProject) = "long"
DataBrowserAPI.sources(::LongProject) = [CacheSource()]
DataBrowserAPI.id(item::LongItem) = item.name
DataBrowserAPI.data(::LongItem) = nothing
DataBrowserAPI.eager(::LongProject, ::LongItem{:read}) = true
DataBrowserAPI.read(::LongProject, ::CacheSource, item::CacheSourceItem) =
    parse(Int, item.name) <= 24 ? [LongItem{:read}(item.name)] : LongItem{:read}[]
function DataBrowserAPI.process(::LongProject, item::LongItem{:read})
    @lock LONG_STARTED (Threads.atomic_max!(LONG_MOST, Threads.atomic_add!(LONG_RUNNING, 1) + 1); notify(LONG_STARTED))
    sleep(0.4)
    Threads.atomic_sub!(LONG_RUNNING, 1)
    Threads.atomic_add!(LONG_DONE, 1)
    return LongItem{:processed}(item.name)
end

const REMADE = Threads.Atomic{Int}(0)
remade(n) = (Threads.atomic_add!(REMADE, 1); sleep(0.2); fill(n, 10))

# A workspace keeps its catalog and its settings in the folder of the active environment. A test
# that needs them of its own makes a temporary folder the active environment, then this one again.
const ENVIRONMENT = Base.active_project()
# The projects of these tests save only in a folder that a test made for them.
DataBrowserAPI.config(::Union{CacheProject, ChangingProject, LongProject}) =
    ProjectConfig(save=Base.active_project() != ENVIRONMENT)

export CHANGING_GOES_ON, ChangingProject, ENVIRONMENT, ITEM_CHANGED, CACHE_READS, CACHE_SOURCE_ITEMS, CacheProject, LONG_DONE, LONG_MOST, LONG_RUNNING, LongProject, REMADE, DBCore, eager, running_at_least, id, remade

end

@testitem "the cache keeps data only while something takes it" setup=[CacheTests] begin
    @testset "the cache keeps data only while something takes it (eager=$eager)" for eager in (true, false)
        CACHE_READS[] = 0
        workspace = DBCore.open_workspace(CacheProject(eager))
        cached(x) = cache_info(workspace, computation(workspace, x)).cached
        try
            DBCore.wait_workspace_idle!(workspace)
            # An eager `process` took the data of the read before it left the cache.
            @test CACHE_READS[] == CACHE_SOURCE_ITEMS
            @test !any(cached, ["$x $n" for x in ("a", "b") for n in 1:CACHE_SOURCE_ITEMS])

            @test workspace.items["a 1"].data == [10.0]
            DBCore.wait_workspace_idle!(workspace)
            @test !cached("a 1")

            # A view keeps the data of the item that it shows, and only that one.
            address = "views/shown/output"
            workspace.views["shown"] = SmartView()
            workspace["views/shown/input/items"] = ["items/a 1", "items/b 1"]
            revisions = Channel{Int}(Inf)
            subscription = DBCore.subscribe(revision -> put!(revisions, revision), workspace, address)
            shown(x) = !read(workspace, "$address/$x").working
            # The first read asks for the data, and the address gets a new revision when it is there.
            while !shown("a 1")
                take!(revisions)
            end
            DBCore.wait_workspace_idle!(workspace)
            @test cached("a 1") && !cached("b 1")
            reads = CACHE_READS[]
            @test workspace.items["a 1"].data == [10.0]
            @test CACHE_READS[] == reads

            close(subscription)
            DBCore.wait_workspace_idle!(workspace)
            @test !cached("a 1")
        finally
            DBCore.close_workspace!(workspace)
        end
    end
end

@testitem "a process that changes its item in place changes nothing that others read" setup=[CacheTests] begin
    using DataBrowserCore: computation, evaluate, inputs
    workspace = DBCore.open_workspace(ChangingProject())
    try
        # The `process` of "a 1" has changed its item and goes on running.
        wait(ITEM_CHANGED)
        given = evaluate(workspace, only(inputs(computation(workspace, "a 1"))))
        @test given.data == [1.0]
        notify(CHANGING_GOES_ON)
        @test workspace.items["a 1"].data == [2.0]
        @test evaluate(workspace, only(inputs(computation(workspace, "a 1")))).data == [1.0]
    finally
        notify(CHANGING_GOES_ON)
        DBCore.close_workspace!(workspace)
    end
end

@testitem "the cache stays within the limit of databrowser.toml, and dropped data is made again" setup=[CacheTests] begin
    mktempdir() do folder
        Base.set_active_project(joinpath(folder, "Project.toml"))
        try
            workspace = DBCore.open_workspace(CacheProject(false))
            # The workspace keeps these 20 results of 80 KB, which take more than the limit together.
            results = [Computation(fill, Float64(n), 10_000) for n in 1:20]
            held() = count(result -> cache_info(workspace, result).cached, results)
            try
                DBCore.wait_workspace_idle!(workspace)
                @test workspace.config.cache_memory_limit == "1 GB"
                foreach(result -> evaluate(workspace, result), results)
                @test held() == 20
                @test_throws ArgumentError workspace.config.cache_memory_limit = "a lot"
                # A size of zero would drop every value, also the ones still needed.
                @test_throws ArgumentError workspace.config.cache_memory_limit = "0 MB"
                @test_throws ArgumentError workspace.config.store_write_memory_limit = "0.0001 KB"
                # A store waits for some time between two writes, so this time is above zero.
                @test_throws ArgumentError workspace.config.store_write_interval_s = 0
                # The time of an animation can be zero, which turns it off.
                @test_throws ArgumentError workspace.config.plot_transition_s = -1
                workspace.config.plot_transition_s = 0
                @test workspace.config.plot_transition_s == 0
                @test workspace.config.cache_memory_limit == "1 GB"
                @test_throws ArgumentError workspace.config.cache_limit = "800 KB"
                workspace.config.cache_memory_limit = "800 KB"
                DBCore.wait_workspace_idle!(workspace)
                @test held() <= 10
                @test all(n -> evaluate(workspace, results[n]) == fill(Float64(n), 10_000), 1:20)
            finally
                DBCore.close_workspace!(workspace)
            end
            workspace = DBCore.open_workspace(CacheProject(false))
            try
                @test workspace.config.cache_memory_limit == "800 KB"
                # A client changes it at an address.
                workspace["config/cache_memory_limit"] = "1 MB"
                @test workspace.config.cache_memory_limit == "1 MB"
                # A script can also name the setting with a text.
                workspace.config["cache_memory_limit"] = "3 MB"
                @test workspace.config["cache_memory_limit"] == "3 MB"
                # After a rebuild, a change of the config still reaches the clients and the file.
                DBCore.rebuild_cache!(workspace)
                before = DBCore.revision(workspace, "config")
                workspace.config.cache_memory_limit = "2 MB"
                @test DBCore.revision(workspace, "config") > before
            finally
                DBCore.close_workspace!(workspace)
            end
            workspace = DBCore.open_workspace(CacheProject(false))
            try
                @test workspace.config.cache_memory_limit == "2 MB"
            finally
                DBCore.close_workspace!(workspace)
            end
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

@testitem "a script does not wait for background calls" setup=[CacheTests] begin
    workspace = DBCore.open_workspace(LongProject())
    try
        background = count(worker -> worker.lowest < DBCore.INTERACTIVE, workspace.workers)
        # The long calls fill every background worker.
        running_at_least(min(24, background))
        before = LONG_DONE[]
        @test [evaluate(workspace, Computation(+, n, 1)) for n in 1:5] == 2:6
        @test LONG_DONE[] - before <= background && LONG_DONE[] < 24
        DBCore.wait_workspace_idle!(workspace)
        @test LONG_DONE[] == 24
        @test LONG_MOST[] <= background
    finally
        DBCore.close_workspace!(workspace)
    end
end

@testitem "several scripts that need the same dropped data have it made again once" setup=[CacheTests] begin
    workspace = DBCore.open_workspace(CacheProject(false))
    try
        result = Computation(remade, 1)
        evaluate(workspace, result)
        c = DBCore.key(workspace, result, nothing)
        delete!(workspace.stores.cache, Vector{Int}, workspace.catalog.result[c])
        REMADE[] = 0
        taken = fetch.([Threads.@spawn(evaluate(workspace, result)) for _ in 1:4])
        @test REMADE[] == 1
        @test all(==(fill(1, 10)), taken) && !any(x -> x === taken[1], taken[2:4])
    finally
        DBCore.close_workspace!(workspace)
    end
end

@testitem "a script gets dropped data also after the workspace closed" setup=[CacheTests] begin
    workspace = DBCore.open_workspace(CacheProject(false))
    result = Computation(remade, 1)
    evaluate(workspace, result)
    c = DBCore.key(workspace, result, nothing)
    DBCore.close_workspace!(workspace)
    delete!(workspace.stores.cache, Vector{Int}, workspace.catalog.result[c])
    taken = Threads.@spawn evaluate(workspace, result)
    @test timedwait(() -> istaskdone(taken), 30) == :ok
    @test istaskdone(taken) && fetch(taken) == fill(1, 10)
end
