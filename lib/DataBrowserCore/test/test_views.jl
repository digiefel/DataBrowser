using Test
import DataBrowserAPI, JSON
using DataBrowserAPI: AbstractProject, AbstractDataSource, AbstractDataSourceItem, AbstractDataItem, Computed, FixedItems, Link, LiveSelection, ViewOutput
import DataBrowserCore.Workspace as W

struct WafersProject <: AbstractProject end
DataBrowserAPI.project_name(::WafersProject) = "wafers"
DataBrowserAPI.sources(::WafersProject) = [WafersSource()]
struct WafersSource <: AbstractDataSource end
struct WaferFile <: AbstractDataSourceItem
    name::String
end
DataBrowserAPI.id(::WafersSource) = "wafers"
DataBrowserAPI.label(::WafersSource) = "wafers"
DataBrowserAPI.watch_source(::WafersSource, on_change; cancel_token) = on_change(DataBrowserAPI.SourceChanges([WaferFile("w1"), WaferFile("w2")]; complete=true))
DataBrowserAPI.id(file::WaferFile) = file.name
DataBrowserAPI.label(file::WaferFile) = file.name
DataBrowserAPI.fingerprint(::WaferFile) = 1

struct Wafer <: AbstractDataItem
    name::String
end
DataBrowserAPI.id(wafer::Wafer) = wafer.name
DataBrowserAPI.data(wafer::Wafer) = wafer.name
DataBrowserAPI.metadata(wafer::Wafer) = Dict(:lot => "L" * wafer.name)
DataBrowserAPI.read(::WafersProject, ::WafersSource, file::WaferFile) = Wafer(file.name)

struct MeasuredWafer <: AbstractDataItem
    name::String
end
DataBrowserAPI.id(wafer::MeasuredWafer) = wafer.name
DataBrowserAPI.data(wafer::MeasuredWafer) = wafer.name
DataBrowserAPI.metadata(wafer::MeasuredWafer) = Dict(:lot => "L" * wafer.name, :measured => true)
DataBrowserAPI.process(::WafersProject, wafer::Wafer) = MeasuredWafer(wafer.name)

# The workspace keeps its views in `databrowser.toml`, in the folder of the active environment: a
# temporary one for these tests.
Base.set_active_project(joinpath(mktempdir(), "Project.toml"))

@testset "views: subscribe, read and write" begin
    workspace = W.open_workspace(WafersProject(); cache=false)
    try
        W.wait_workspace_idle!(workspace; timeout=20)
        table = W.visualize!(workspace, W.TableView(); id="table")
        linked = W.visualize!(workspace, W.TableView(; rows=Link("table", :selection)); id="linked")
        @test read(workspace, "views").table.id == ["table", "linked"]

        # A subscriber of the input gets a new revision when the selection changes.
        rows = read(workspace, "views").table.inputs[1]["rows"]
        revisions = Channel{Int}(Inf)
        W.subscribe(revision -> put!(revisions, revision), workspace, rows)
        first = take!(revisions)
        W.select!(workspace, ["w2", "w1"])
        @test take!(revisions) > first
        found = read(workspace, rows; rows=1:1, columns=[:id, :lot])
        @test W.Tables.columntable(found.table) == (id=["w2"], lot=["Lw2"])
        @test found.total == 2

        # Writing an output wakes the subscriber of the input linked to it.
        woken = Channel{Int}(Inf)
        W.subscribe(revision -> put!(woken, revision), workspace, "view/$linked/input/rows")
        first = take!(woken)
        W.write!(workspace, "view/$table/output/selection", ["w1"])
        @test take!(woken) > first
        @test read(workspace, "view/$linked/input/rows").table.id == ["w1"]
        @test read(workspace, "view/$table/state/scrollTop").value == 0.0

        # A new result of `w2` gives a new revision to the input that holds `w2`, and none to the
        # input that holds `w1` alone.
        W.visualize!(workspace, W.TableView(; rows=FixedItems(["w1"])); id="one")
        W.visualize!(workspace, W.TableView(; rows=FixedItems(["w2"])); id="two")
        one, two = Channel{Int}(Inf), Channel{Int}(Inf)
        W.subscribe(revision -> put!(one, revision), workspace, "view/one/input/rows")
        W.subscribe(revision -> put!(two, revision), workspace, "view/two/input/rows")
        first, before = take!(two), take!(one)
        workspace[["w2"]]
        @test take!(two) > first
        @test W.revision(workspace, "view/one/input/rows") == before
        @test read(workspace, "view/two/input/rows"; columns=[:measured]).table.measured == [true]

        # A sorted table gives its rows in the order of the column.
        W.visualize!(workspace, W.TableView(; rows=FixedItems(["w2", "w1"]), sortBy="lot"); id="sorted")
        @test read(workspace, "view/sorted/input/rows"; rows=1:1).table.id == ["w1"]
        W.write!(workspace, "view/sorted/state/descending", true)
        @test read(workspace, "view/sorted/input/rows").table.id == ["w2", "w1"]

        # A write to an output that is the selection of the workspace selects in the workspace.
        W.visualize!(workspace, W.TableView(; selection=ViewOutput(LiveSelection())); id="selecting")
        W.write!(workspace, "view/selecting/output/selection", ["w1"])
        @test read(workspace, rows).table.id == ["w1"]

        # A view without an id gets an id that no view has.
        W.visualize!(workspace, W.TableView(); id="table7")
        @test W.visualize!(workspace, W.TableView()) == "table8"
    finally
        W.close_workspace!(workspace)
        rm(joinpath(dirname(Base.active_project()), "databrowser.toml"))
    end
end

# The function of a `Computed` input, in a file that Revise tracks, so that a test can change it.
const LOTS = joinpath(mktempdir(), "lots.jl")
write(LOTS, "lots(wafers, picked) = (; lot=[lot for (id, lot) in zip(wafers.id, wafers.lot) if id in picked])\n")
W.Revise.includet(@__MODULE__, LOTS)

slow_count(picked) = (sleep(0.3); (; count=[length(picked)]))

@testset "views: an input that is the result of a computation" begin
    workspace = W.open_workspace(WafersProject(); cache=false)
    try
        W.wait_workspace_idle!(workspace; timeout=20)
        W.visualize!(workspace, W.TableView(); id="table")
        W.visualize!(workspace, W.TableView(; rows=Computed(lots, FixedItems(["w1", "w2"]), Link("table", :selection))); id="lots")
        W.write!(workspace, "view/table/output/selection", ["w1"])
        # Each time the subscriber wakes, it keeps the result that is ready.
        results = Channel{Any}(Inf)
        W.subscribe(workspace, "view/lots/input/rows") do _
            found = read(workspace, "view/lots/input/rows")
            found.working || put!(results, W.Tables.columntable(found.table))
        end
        @test take!(results) == (; lot=["Lw1"])

        # After several writes, the results end with the result of the last write.
        foreach(picked -> W.write!(workspace, "view/table/output/selection", picked), (["w2"], ["w1"], ["w1", "w2"]))
        @test timedwait(() -> W.Tables.columntable(read(workspace, "view/lots/input/rows").table) == (; lot=["Lw1", "Lw2"]), 20) === :ok
        W.wait_workspace_idle!(workspace; timeout=20)
        sleep(0.5)
        last = nothing
        while isready(results)
            last = take!(results)
        end
        @test last == (; lot=["Lw1", "Lw2"])

        # While the output is written more often than the function takes to run, results arrive.
        W.visualize!(workspace, W.TableView(; rows=Computed(slow_count, Link("table", :selection))); id="slow")
        counts = Channel{Any}(Inf)
        W.subscribe(workspace, "view/slow/input/rows") do _
            found = read(workspace, "view/slow/input/rows")
            haskey(found.table, :count) && put!(counts, found.table.count)
        end
        take!(counts)
        for n in 1:40
            W.write!(workspace, "view/table/output/selection", fill("w1", n))
            sleep(0.05)
        end
        @test isready(counts)
        @test timedwait(() -> W.Tables.columntable(read(workspace, "view/slow/input/rows").table) == (; count=[40]), 20) === :ok

        # A change of the code of the function computes the input again.
        write(LOTS, "lots(wafers, picked) = (; lot=[\"lot \" * lot for (id, lot) in zip(wafers.id, wafers.lot) if id in picked])\n")
        @test timedwait(() -> isready(results) && take!(results) == (; lot=["lot Lw1"]), 20) === :ok
    finally
        W.close_workspace!(workspace)
        rm(joinpath(dirname(Base.active_project()), "databrowser.toml"))
    end
end

# A project whose `process` fails on `w2`, and runs without being asked.
struct FlakyProject <: AbstractProject end
DataBrowserAPI.project_name(::FlakyProject) = "flaky"
DataBrowserAPI.sources(::FlakyProject) = [WafersSource()]
DataBrowserAPI.read(::FlakyProject, ::WafersSource, file::WaferFile) = Wafer(file.name)
DataBrowserAPI.eager(::FlakyProject, ::Wafer) = true
DataBrowserAPI.process(::FlakyProject, wafer::Wafer) = wafer.name == "w2" ? error("w2 cracked") : MeasuredWafer(wafer.name)

@testset "views: the work by type, the errors and the selection" begin
    workspace = W.open_workspace(FlakyProject(); cache=false)
    try
        W.wait_workspace_idle!(workspace; timeout=20)
        # One row for each type that a computation takes: the source, its files and their items.
        types = read(workspace, "types").table
        rows = Dict(zip(types.type, zip(types.read, types.reads, types.processed, types.processes, types.failed, types.jobs)))
        @test rows == Dict("WafersSource" => (1, 1, 0, 0, 0, 1), "WaferFile" => (2, 2, 0, 0, 0, 2), "Wafer" => (0, 0, 2, 2, 1, 2))

        errors = read(workspace, "errors"; rows=1:1, columns=["id", "call", "summary"])
        @test errors.total == 1
        @test errors.table.id == ["w2"]
        @test errors.table.call == ["process"]
        @test occursin("w2 cracked", only(errors.table.summary))

        W.write!(workspace, "selection", ["w2", "unknown"])
        @test JSON.parse(read(workspace, "selection").text) == ["w2"]
    finally
        W.close_workspace!(workspace)
    end
end

@testset "views: a workspace that opens again has its views and their values" begin
    workspace = W.open_workspace(WafersProject(); cache=false)
    try
        W.visualize!(workspace, W.TableView(; rows=Link("other", :selection)); id="table")
        W.write!(workspace, "view/table/output/selection", ["w1"])
        W.write!(workspace, "view/table/state/scrollTop", 120)
        W.visualize!(workspace, W.TableView(; rows=Computed(lots, FixedItems(["w1"]), Link("table", :selection))); id="lots")
        W.write!(workspace, "view/table/state/widths", Dict("lot" => 200))
        # The layout has a revision for each write.
        told = Channel{Int}(Inf)
        W.subscribe(revision -> put!(told, revision), workspace, "layout")
        first = take!(told)
        @test read(workspace, "layout").value === missing
        W.write!(workspace, "layout", Dict("split" => "row", "windows" => ["table", nothing]))
        @test take!(told) > first
    finally
        W.close_workspace!(workspace)
    end
    workspace = W.open_workspace(WafersProject(); cache=false)
    try
        views = read(workspace, "views").table
        @test views.id == ["table", "lots"]
        @test views.inputs[1]["rows"] == "view/table/input/rows"
        @test read(workspace, "view/table/output/selection").values == ["w1"]
        @test read(workspace, "view/table/state/scrollTop").value == 120.0
        @test only(read(workspace, "view/table/state/widths").fields) == (name="lot", kind=:scalar, summary="Float64", value=200.0)
        @test read(workspace, "view/table/state/hidden").values == ["id", "readiness"]
        @test JSON.parse(read(workspace, "layout").text) == Dict("split" => "row", "windows" => ["table", nothing])
        # A view declared again under its id keeps the values.
        W.visualize!(workspace, W.TableView(); id="table")
        @test read(workspace, "view/table/state/scrollTop").value == 120.0
    finally
        W.close_workspace!(workspace)
        Base.set_active_project(ENVIRONMENT)
    end
end
