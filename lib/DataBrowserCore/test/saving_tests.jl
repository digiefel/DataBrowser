@testsetup module SavingTests

using Test, DataBrowserAPI, DataBrowserCore
using DataFrames: DataFrame, nrow
using DataBrowserCache: DuckDBStore
import DataBrowserCore as DBCore

# A project in `folder` with one item, whose data the project keeps in a `DuckDBStore`.
struct SavingProject <: AbstractProject
    folder::String
    save::Bool
end
struct SavingSource <: AbstractDataSource end
struct SavingFile <: AbstractDataSourceItem end
struct SavingItem <: AbstractDataItem
    data::DataFrame
end
DataBrowserAPI.sources(::SavingProject) = [SavingSource()]
DataBrowserAPI.project_folder(project::SavingProject) = project.folder
DataBrowserAPI.config(project::SavingProject) = ProjectConfig(save=project.save)
DataBrowserAPI.id(::SavingSource) = "files"
DataBrowserAPI.label(::SavingSource) = "files"
DataBrowserAPI.watch_source(::SavingSource, on_change; cancel_token) =
    on_change(DataBrowserAPI.SourceChanges([SavingFile()]; complete=true))
DataBrowserAPI.id(::SavingFile) = "a.csv"
DataBrowserAPI.label(::SavingFile) = "a.csv"
DataBrowserAPI.fingerprint(::SavingFile) = 1
DataBrowserAPI.id(::SavingItem) = "a"
DataBrowserAPI.data(item::SavingItem) = item.data
DataBrowserAPI.reconstruct(::Type{SavingItem}, ::AbstractString, data, ::Dict) = SavingItem(DataFrame(x=collect(data.x)))

const READS = Threads.Atomic{Int}(0)
function DataBrowserAPI.read(::SavingProject, ::SavingSource, ::SavingFile)
    Threads.atomic_add!(READS, 1)
    return SavingItem(DataFrame(x=[1, 2]))
end
DataBrowserAPI.storage(::SavingProject, ::Type{SavingItem}, folder) = DuckDBStore(joinpath(folder, "values.duckdb"))

# What `f` gives for the workspace of `project`, which then closes.
function in_workspace(f, project)
    workspace = DBCore.open_workspace(project)
    try
        DBCore.wait_workspace_idle!(workspace)
        return f(workspace)
    finally
        DBCore.close_workspace!(workspace)
    end
end

# The ids of the items selected in the tree.
selected(workspace) = members(selection(workspace.views["tree"]))

# The files in `folder` with their text.
contents(folder) = Dict(file => read(joinpath(folder, file), String) for file in readdir(folder))

# Let `catalog.lmdb` grow to `size` bytes. At 1 byte, LMDB keeps the present size of the file, so a
# large write fails, as on a full disk.
limit_catalog!(workspace, size) = @lock DBCore.WRITE_LOCK workspace.catalog_file.env[:MapSize] = size

# Assign to the item `id` the first row of the item `a`, 200,000 times: a selection of 1.6 MB in the catalog.
select_rows!(workspace, id) = workspace.items[id] = view(workspace.items["a"], fill(1, 200_000), :)

# Wait until the last write of the catalog failed, or until one succeeded again.
function wait_failed(workspace, failed::Bool)
    while (@atomic workspace.catalog_file.failed) != failed
        sleep(0.01)
    end
end

export READS, SavingProject, DBCore, contents, data, in_workspace, limit_catalog!, members, nrow, select_rows!, selected, wait_failed

end

@testitem "a project that saves nothing leaves its folder as it is, and starts from what is there" setup=[SavingTests] begin
    mktempdir() do folder
        in_workspace(SavingProject(folder, true)) do workspace
            workspace.tags["good"] = Tag("good")
            workspace.views["tree"] = TreeView()
        end
        foreach(file -> startswith(file, "catalog") && rm(joinpath(folder, file); recursive=true), readdir(folder))
        rm(joinpath(folder, "values.duckdb"))
        before = contents(folder)

        # Two workspaces of the project can be open at once, since they share no file.
        for _ in 1:2
            in_workspace(SavingProject(folder, false)) do workspace
                in_workspace(SavingProject(folder, false)) do other
                    other.tags["bad"] = Tag("bad")
                    @test keys(workspace.tags) == ["good"]
                end
                @test workspace.items["a"].data.x == [1, 2]
                @test read(workspace, "views").table.id == ["tree"]
                workspace["tags/good/items"] = ["a"]
                delete!(workspace.views, "tree")
                workspace.config.cache_memory_limit = "2 GB"
                DBCore.rebuild_cache!(workspace)
                @test workspace.config.cache_memory_limit == "2 GB"
                @test contents(folder) == before
            end
            @test contents(folder) == before
        end
    end
end

@testitem "a selected part of an item gives the item a new revision, and leaves the output of the views that show it" setup=[SavingTests] begin
    mktempdir() do folder
        in_workspace(SavingProject(folder, false)) do workspace
            for id in ("one", "other")
                workspace.views[id] = DBCore.SmartView()
                workspace["views/$id/input/items"] = "items/a"
            end
            told = Threads.Atomic{Int}(0)
            subscribe(_ -> Threads.atomic_add!(told, 1), workspace, "items/a")
            DBCore.wait_workspace_idle!(workspace)
            before = told[], DBCore.revision(workspace, "views/other/output")
            workspace["views/one/output/selection"] = [view(workspace.items["a"], [2], :)]
            DBCore.wait_workspace_idle!(workspace)
            @test told[] > first(before)
            @test DBCore.revision(workspace, "views/other/output") == last(before)
            @test only(read(workspace, "items/a/subitems").subitems).indices[1] == [2:1:2]
        end
    end
end

@testitem "an item that a view made to select it is there after a restart, until the view selects something else" setup=[SavingTests] begin
    import DataBrowserAPI
    struct MadeByView <: DataBrowserAPI.AbstractDataItem
        id::String
        x::Vector{Float64}
    end
    DataBrowserAPI.id(item::MadeByView) = item.id
    DataBrowserAPI.data(item::MadeByView) = (; item.x)
    DataBrowserAPI.reconstruct(::Type{MadeByView}, id::AbstractString, data, ::Dict) = MadeByView(id, data.x)
    chosen(workspace) = workspace.items[members(workspace["views/table/output/selection"])]
    mktempdir() do folder
        in_workspace(SavingProject(folder, true)) do workspace
            workspace.views["table"] = DBCore.SmartView()
            workspace["views/table/input/items"] = "items/a"
            workspace["views/table/output/selection"] = [MadeByView("points", [1.5, 2.5])]
            @test only(chosen(workspace)).x == [1.5, 2.5]
        end
        in_workspace(SavingProject(folder, true)) do workspace
            @test members(workspace["views/table/output/selection"]) == ["views/table/output/selection/points"]
            @test only(chosen(workspace)).x == [1.5, 2.5]
            workspace["views/table/output/selection"] = [view(workspace.items["a"], [2], :)]
            @test only(chosen(workspace)).data.x == [2]
            @test !haskey(workspace.items, "views/table/output/selection/points")
        end
    end
end

@testitem "a change of the setting `save` counts from then on, and at the next opening" setup=[SavingTests] begin
    mktempdir() do folder
        project = SavingProject(folder, false)
        temporary = in_workspace(project) do workspace
            workspace.tags["good"] = Tag("good")
            workspace.views["tree"] = TreeView()
            workspace["views/tree/output/selection"] = ["a"]
            temporary = workspace.saved_folder
            @test isempty(readdir(folder))
            workspace.config.save = true
            DBCore.wait_workspace_idle!(workspace)
            @test !isdir(temporary)
            @test workspace.items["a"].data.x == [1, 2]
            @test selected(workspace) == ["a"]
            @test_throws ErrorException DBCore.open_workspace(SavingProject(folder, true))
        end
        READS[] = 0
        in_workspace(project) do workspace
            @test workspace.config.save
            @test keys(workspace.tags) == ["good"]
            @test read(workspace, "views").table.id == ["tree"]
            @test selected(workspace) == ["a"]
            @test workspace.items["a"].data.x == [1, 2]
            @test READS[] == 0
            workspace.config.save = false
            workspace.tags["bad"] = Tag("bad")
        end
        in_workspace(project) do workspace
            @test !workspace.config.save
            @test keys(workspace.tags) == ["good"]
        end
    end
end

@testitem "a workspace cannot start to save a project that another one has open" setup=[SavingTests] begin
    mktempdir() do folder
        in_workspace(SavingProject(folder, true)) do _
            in_workspace(SavingProject(folder, false)) do workspace
                @test_throws ErrorException workspace.config.save = true
                @test !workspace.config.save
                @test workspace.items["a"].data.x == [1, 2]
            end
        end
    end
end

@testitem "a workspace saves what it could not write once it can write again" setup=[SavingTests] begin
    mktempdir() do folder
        project = SavingProject(folder, true)
        in_workspace(project) do workspace
            limit_catalog!(workspace, 1)
            select_rows!(workspace, "first")
            wait_failed(workspace, true)
            select_rows!(workspace, "second")
            limit_catalog!(workspace, 1 << 40)
            wait_failed(workspace, false)
            select_rows!(workspace, "third")
        end
        READS[] = 0
        in_workspace(project) do workspace
            for id in ("first", "second", "third")
                @test nrow(workspace.items[id].data) == 200_000
            end
            @test READS[] == 0
        end
    end
end

@testitem "a workspace that cannot write its catalog closes, and opens again with what it saved" setup=[SavingTests] begin
    mktempdir() do folder
        project = SavingProject(folder, true)
        in_workspace(_ -> nothing, project)
        in_workspace(project) do workspace
            limit_catalog!(workspace, 1)
            select_rows!(workspace, "first")
            wait_failed(workspace, true)
        end
        READS[] = 0
        in_workspace(project) do workspace
            @test workspace.items["a"].data.x == [1, 2]
            @test READS[] == 0
        end
    end
end

@testitem "a workspace that closes before it finished opening leaves the memory" setup=[SavingTests] begin
    closed_at_once(folder) = (workspace = DBCore.open_workspace(SavingProject(folder, true)); DBCore.close_workspace!(workspace); WeakRef(workspace))
    left = [closed_at_once(mktempdir()) for _ in 1:10]
    ## An idle thread keeps its last task, and with it the workspace of that task, until it runs another one.
    gone() = (foreach(wait, [Threads.@spawn(sum(rand(10^5))) for _ in 1:200]); GC.gc(true); all(ref -> ref.value === nothing, left))
    @test timedwait(gone, 30; pollint=0.5) === :ok
end

@testitem "a subscriber hears of a saved file also after the workspace is rebuilt" setup=[SavingTests] begin
    mktempdir() do folder
        in_workspace(SavingProject(folder, true)) do workspace
            path, revisions = joinpath(folder, "note.txt"), Channel{Int}(Inf)
            subscription = DBCore.subscribe(revision -> put!(revisions, revision), workspace, "files/note.txt")
            DBCore.rebuild_cache!(workspace)
            DBCore.wait_workspace_idle!(workspace)
            while isready(revisions)
                take!(revisions)
            end
            write(path, "new")
            @test timedwait(() -> isready(revisions), 10) === :ok
            close(subscription)
        end
    end
end

@testitem "a subscriber hears of a file in a folder that did not exist" setup=[SavingTests] begin
    mktempdir() do folder
        in_workspace(SavingProject(folder, true)) do workspace
            revisions = Channel{Int}(Inf)
            subscription = DBCore.subscribe(revision -> put!(revisions, revision), workspace, "files/notes/day/")
            mkpath(joinpath(folder, "notes", "day"))
            write(joinpath(folder, "notes", "day", "one.txt"), "new")
            @test timedwait(() -> DBCore.read(workspace, "files/notes/day/").values == ["one.txt"] && isready(revisions), 10) === :ok
            while timedwait(() -> isready(revisions), 0.5) === :ok
                take!(revisions)
            end
            write(joinpath(folder, "notes", "day", "two.txt"), "new")
            @test timedwait(() -> isready(revisions), 10) === :ok
            close(subscription)
        end
    end
end

@testitem "a workspace writes `databrowser.toml` once it can write again" setup=[SavingTests] begin
    mktempdir() do folder
        project = SavingProject(folder, true)
        in_workspace(project) do workspace
            # The workspace writes a file of this name first, so a folder there makes each write fail.
            blocked = mkdir(joinpath(folder, "databrowser.toml.tmp"))
            workspace.views["tree"] = TreeView(; sort="label DESC")
            while !(@lock workspace.view_table.lock workspace.view_table.failed)
                sleep(0.01)
            end
            rm(blocked)
            # The workspace writes the file again by itself, before it closes.
            while !isfile(joinpath(folder, "databrowser.toml"))
                sleep(0.01)
            end
        end
        in_workspace(project) do workspace
            @test read(workspace, "views/tree/state/sort").text == "label DESC"
        end
    end
end
