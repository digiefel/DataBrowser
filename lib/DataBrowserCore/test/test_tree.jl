using Test
import DataBrowserAPI as API
import DataBrowserCore.Workspace as W

struct TreeProject <: API.AbstractProject end
API.project_name(::TreeProject) = "tree"
struct TreeSource <: API.AbstractDataSource end
struct TreeFile <: API.AbstractDataSourceItem
    name::String
end
API.id(::TreeSource) = "samples"
API.label(::TreeSource) = "samples"
API.items(::TreeSource; kwargs...) = TreeFile.(["a", "b", "c", "run"])
API.id(file::TreeFile) = file.name
API.label(file::TreeFile) = file.name
API.fingerprint(::TreeFile) = 1

struct Sample <: API.AbstractDataItem
    name::String
end
API.id(sample::Sample) = sample.name
API.data(sample::Sample) = sample.name
# The group `run` holds the samples `a` and `b`, which the group of the source holds too.
struct Run <: API.AbstractGroup end
API.id(::Run) = "run"
API.data(::Run) = nothing
API.members(::Run) = ["a", "b"]
API.read(::TreeProject, ::TreeSource, file::TreeFile) = file.name == "run" ? Run() : Sample(file.name)

@testset "tree view: lines, counts and selection" begin
    workspace = W.open_workspace(TreeProject(), TreeSource(); cache=false)
    try
        W.wait_workspace_idle!(workspace; timeout=20)
        W.visualize!(workspace, W.TreeView(); id="tree")
        lines(; rows=nothing) = read(workspace, "view/tree/input/items"; rows)

        # Only the group of the source is in no group.
        @test lines().table == (id=["samples"], label=["samples"], depth=[0], group=[true], expanded=[false], count=[4],
            readiness=["CURRENT"])

        # An item in two groups has a line under each.
        W.write!(workspace, "view/tree/state/expanded", ["samples", "run"])
        shown = lines()
        @test shown.table.id == ["samples", "a", "b", "c", "run", "a", "b"]
        @test shown.table.depth == [0, 1, 1, 1, 1, 2, 2]
        @test shown.table.expanded == [true, false, false, false, true, false, false]
        @test shown.table.count == [4, 0, 0, 0, 2, 0, 0]
        part = lines(; rows=5:6)
        @test part.table.id == ["run", "a"] && part.total == 7

        W.write!(workspace, "view/tree/state/expanded", ["samples"])
        @test lines().table.id == ["samples", "a", "b", "c", "run"]

        # The output selects in the workspace.
        W.write!(workspace, "view/tree/output/selection", ["b", "c"])
        @test W.selection(workspace).id == ["b", "c"]
    finally
        W.close_workspace!(workspace)
        rm(joinpath(dirname(Base.active_project()), "databrowser.toml"); force=true)
    end
end

@testset "the tree shows the same items after a reopen" begin
    mktempdir() do depot
        pushfirst!(DEPOT_PATH, depot)
        try
            for _ in 1:2
                workspace = W.open_workspace(TreeProject(), TreeSource())
                try
                    W.wait_workspace_idle!(workspace; timeout=20)
                    W.visualize!(workspace, W.TreeView(); id="tree")
                    @test read(workspace, "view/tree/input/items").table.count == [4]
                finally
                    W.close_workspace!(workspace)
                end
            end
        finally
            popfirst!(DEPOT_PATH)
        end
    end
end
