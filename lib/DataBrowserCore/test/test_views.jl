using Test
import DataBrowserAPI
using DataBrowserAPI: AbstractProject, AbstractDataSource, AbstractDataSourceItem, AbstractDataItem, Link
import DataBrowserCore.Workspace as W

struct WafersProject <: AbstractProject end
DataBrowserAPI.project_name(::WafersProject) = "wafers"
struct WafersSource <: AbstractDataSource end
struct WaferFile <: AbstractDataSourceItem
    name::String
end
DataBrowserAPI.id(::WafersSource) = "wafers"
DataBrowserAPI.label(::WafersSource) = "wafers"
DataBrowserAPI.items(::WafersSource; kwargs...) = [WaferFile("w1"), WaferFile("w2")]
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

@testset "views: subscribe, scan and write" begin
    workspace = W.open_workspace(WafersProject(), WafersSource(); cache=false)
    try
        W.wait_workspace_idle!(workspace; timeout=20)
        table = W.visualize!(workspace, W.TableView(); id="table")
        linked = W.visualize!(workspace, W.TableView(; rows=Link("table", :selection)); id="linked")
        @test W.scan(workspace, "views").table.id == ["table", "linked"]

        # A subscriber of the input gets a new revision when the selection changes.
        rows = W.scan(workspace, "views").table.inputs[1]["rows"]
        revisions = Channel{Int}(Inf)
        W.subscribe(revision -> put!(revisions, revision), workspace, rows)
        first = take!(revisions)
        W.select!(workspace, ["w2", "w1"])
        @test take!(revisions) > first
        scanned = W.scan(workspace, rows; rows=1:1, columns=[:id, :lot])
        @test scanned.table == (id=["w2"], lot=["Lw2"])
        @test scanned.total == 2

        # Writing an output wakes the subscriber of the input linked to it.
        woken = Channel{Int}(Inf)
        W.subscribe(revision -> put!(woken, revision), workspace, "view/$linked/input/rows")
        first = take!(woken)
        W.write!(workspace, "view/$table/output/selection", ["w1"])
        @test take!(woken) > first
        @test W.scan(workspace, "view/$linked/input/rows").table.id == ["w1"]
        @test W.scan(workspace, "view/$table/state/scrollTop").table == (; value=[0.0])
    finally
        W.close_workspace!(workspace)
    end
end
