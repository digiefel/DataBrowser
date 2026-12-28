@testsetup module TreeTests

using Test
import DataBrowserAPI as API
import DataBrowserCore as DBCore

struct TreeProject <: API.AbstractProject
    source::API.AbstractDataSource
end
API.sources(project::TreeProject) = [project.source]
API.project_name(::TreeProject) = "tree"
struct TreeSource <: API.AbstractDataSource end
struct TreeFile <: API.AbstractDataSourceItem
    name::String
end
API.id(::TreeSource) = "samples"
API.label(::TreeSource) = "samples"
API.watch_source(::TreeSource, on_change; cancel_token) = on_change(API.SourceChanges(TreeFile.(["a", "b", "c", "run"]); complete=true))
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
# The tree groups by every group.
API.groupby(::TreeProject, ::Type{<:API.AbstractGroup}) = true

# The lines of the tree view `tree` once the workspace has placed its items under their groups: a
# call of `output` asks the workspace to place them, and the workspace places them between its other work.
function placed(workspace)
    API.output(DBCore.views(workspace)["tree"])
    DBCore.wait_workspace_idle!(workspace; timeout=20)
    return API.output(DBCore.views(workspace)["tree"])
end

# A source that reports the batches put in its channel, until the channel closes.
struct LiveTreeSource <: API.AbstractDataSource
    batches::Channel{API.SourceChanges}
end
API.id(::LiveTreeSource) = "samples"
API.label(::LiveTreeSource) = "samples"
API.watch_source(source::LiveTreeSource, on_change; cancel_token) = foreach(on_change, source.batches)
API.read(project::TreeProject, ::LiveTreeSource, file::TreeFile) = API.read(project, TreeSource(), file)

# A project whose read of `bad` fails, and whose reads of the other files wait for `opened`.
struct InboxProject <: API.AbstractProject
    opened::Base.Event
end
API.project_name(::InboxProject) = "inbox"
API.sources(::InboxProject) = [InboxSource()]
struct Measured <: API.AbstractDataItem
    name::String
    done::Bool
end
API.id(x::Measured) = x.name
API.data(x::Measured) = x.done
struct InboxSource <: API.AbstractDataSource end
API.id(::InboxSource) = "samples"
API.label(::InboxSource) = "samples"
API.watch_source(::InboxSource, on_change; cancel_token) = on_change(API.SourceChanges(TreeFile.(["a", "b", "bad", "c"]); complete=true))
function API.read(project::InboxProject, ::InboxSource, file::TreeFile)
    file.name == "bad" && error("unreadable")
    wait(project.opened)
    return Measured(file.name, false)
end
API.process(::InboxProject, x::Measured) = x.done ? x : Measured(x.name, true)
API.groupby(::InboxProject, ::Type{API.SourceGroup}) = true

# A workspace keeps its catalog and its settings in the folder of the active environment. A test
# that needs them of its own makes a temporary folder the active environment, then this one again.
const ENVIRONMENT = Base.active_project()
# The projects of these tests save only in a folder that a test made for them.
API.config(::Union{TreeProject, InboxProject}) =
    API.ProjectConfig(save=Base.active_project() != ENVIRONMENT)

export ENVIRONMENT, API, InboxProject, LiveTreeSource, TreeFile, TreeProject, TreeSource, DBCore, placed

end

@testitem "tree view: lines, counts and selection" setup=[TreeTests] begin
    workspace = DBCore.open_workspace(TreeProject(TreeSource()))
    try
        DBCore.wait_workspace_idle!(workspace; timeout=20)
        tree = DBCore.visualize!(workspace, DBCore.TreeView(; selection=API.Selection(["a"])); id="tree")
        lines(; state...) = API.output(tree; state...)

        # Only the group of the source is in no group.
        @test DBCore.Tables.columntable(placed(workspace).items) == (id=["samples"], label=["samples"], depth=[0], group=[true], expanded=[false], count=[2],
            readiness=["CURRENT"], passes=[true], color=[""])

        # The group of the source also holds `a` and `b`, which show only under `run`.
        DBCore.write!(workspace, "view/tree/state/expanded", ["samples", "run"])
        shown = lines()
        @test shown.items.id == ["samples", "c", "run", "a", "b"]
        @test shown.items.depth == [0, 1, 1, 2, 2]
        @test shown.items.expanded == [true, false, true, false, false]
        @test shown.items.count == [2, 0, 2, 0, 0]
        part = lines(; range=3:4)
        @test part.items.id == ["run", "a"] && part.total == 5

        DBCore.write!(workspace, "view/tree/state/expanded", ["samples"])
        @test lines().items.id == ["samples", "c", "run"]

        # Each group sorts its members by the state `sort` of the view, a SQL ORDER BY; "" keeps the
        # order of the source.
        DBCore.write!(workspace, "view/tree/state/sort", "label DESC")
        @test lines().items.id == ["samples", "run", "c"]
        DBCore.write!(workspace, "view/tree/state/sort", "id")
        @test lines().items.id == ["samples", "c", "run"]
        @test read(workspace, "view/tree/state/sort").text == "id"
        # A sort that DuckDB cannot run throws.
        DBCore.write!(workspace, "view/tree/state/sort", "nothing_like_this")
        @test_throws ArgumentError lines()
        DBCore.write!(workspace, "view/tree/state/expanded", ["samples", "run"])
        DBCore.write!(workspace, "view/tree/state/sort", "")
        @test lines().items.id == ["samples", "c", "run", "a", "b"]

        # The output holds what is selected, which a view that shares the selection shows too.
        @test read(workspace, "view/tree/output/selection").values == ["a"]
        DBCore.visualize!(workspace, DBCore.MetadataTable(; selection=DBCore.selection(tree)); id="table")
        DBCore.select!(tree, ["b", "c"])
        @test read(workspace, "view/table/output/selection").values == ["b", "c"]
        DBCore.write!(workspace, "view/table/output/selection", ["c"])
        DBCore.wait_workspace_idle!(workspace; timeout=20)
        @test DBCore.members(DBCore.selection(tree)) == ["c"]
    finally
        DBCore.close_workspace!(workspace)
    end
end

@testitem "the state groupby chooses the groups that the tree shows" setup=[TreeTests] begin
    workspace = DBCore.open_workspace(TreeProject(TreeSource()))
    try
        DBCore.wait_workspace_idle!(workspace; timeout=20)
        DBCore.visualize!(workspace, DBCore.TreeView(; expanded=["samples", "run"]); id="tree")
        lines() = placed(workspace).items
        lines()
        @test read(workspace, "grouptypes").table.kind == ["Run", "SourceGroup"]

        # Without `run`, its members show under `samples`, beside it.
        DBCore.write!(workspace, "view/tree/state/groupby", Dict("Run" => false))
        @test lines().id == ["samples", "a", "b", "c", "run"] && lines().count[1] == 4
        # Without any group, the tree is a flat list of the items, groups included.
        DBCore.write!(workspace, "view/tree/state/groupby", Dict("Run" => false, "SourceGroup" => false))
        @test lines().id == ["a", "b", "c", "run", "samples"] && !any(lines().group)
        # By `run` alone, `c` and `samples` show beside it at the first level.
        DBCore.write!(workspace, "view/tree/state/groupby", Dict("SourceGroup" => false))
        @test lines().id == ["c", "run", "a", "b", "samples"]
    finally
        DBCore.close_workspace!(workspace)
    end
end

@testitem "the state search finds words in the label and the kind of each item" setup=[TreeTests] begin
    workspace = DBCore.open_workspace(TreeProject(TreeSource()))
    try
        DBCore.wait_workspace_idle!(workspace; timeout=20)
        DBCore.visualize!(workspace, DBCore.TreeView(; groupby=Dict("Run" => false, "SourceGroup" => false)); id="tree")
        lines() = placed(workspace).items.id
        @test lines() == ["a", "b", "c", "run", "samples"]
        # An item needs one of the words, whatever their case.
        DBCore.write!(workspace, "view/tree/state/search", "B, RUN")
        @test lines() == ["b", "run"]
        # A word with `-` hides the items that contain it: `sample` is in the kind of `a`, `b` and `c`.
        DBCore.write!(workspace, "view/tree/state/search", "run, -sample")
        @test lines() == ["run"]
        # An item has to meet both the filter and the search.
        DBCore.write!(workspace, "view/tree/state/filter", "label <> 'run'")
        @test isempty(lines())
        DBCore.write!(workspace, "view/tree/state/search", "")
        @test lines() == ["a", "b", "c", "samples"]
    finally
        DBCore.close_workspace!(workspace)
    end
end

@testitem "a filter that is not true hides the items that meet it" setup=[TreeTests] begin
    workspace = DBCore.open_workspace(TreeProject(TreeSource()))
    try
        DBCore.wait_workspace_idle!(workspace; timeout=20)
        DBCore.visualize!(workspace, DBCore.TreeView(; groupby=Dict("Run" => false, "SourceGroup" => false)); id="tree")
        # A client writes `IS NOT TRUE`, so that an item without a value for the condition stays. For the others
        # it means the same as `NOT`.
        DBCore.write!(workspace, "view/tree/state/filter", "NOT contains(label, 'run')")
        kept = placed(workspace).items.id
        @test issubset(["a", "b", "c"], kept) && "run" ∉ kept
        DBCore.write!(workspace, "view/tree/state/filter", "(contains(label, 'run')) IS NOT TRUE")
        @test placed(workspace).items.id == kept
    finally
        DBCore.close_workspace!(workspace)
        rm(joinpath(dirname(Base.active_project()), "databrowser.toml"); force=true)
    end
end

@testitem "the tree shows the same items after a reopen" setup=[TreeTests] begin
    mktempdir() do depot
        Base.set_active_project(joinpath(depot, "Project.toml"))
        try
            for _ in 1:2
                workspace = DBCore.open_workspace(TreeProject(TreeSource()))
                try
                    DBCore.wait_workspace_idle!(workspace; timeout=20)
                    DBCore.visualize!(workspace, DBCore.TreeView(); id="tree", replace=true)
                    @test placed(workspace).items.count == [2]
                finally
                    DBCore.close_workspace!(workspace)
                end
            end
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

@testitem "the tree stays as it is when the source has reported every source item, and takes later ones alike" setup=[TreeTests] begin
    source = LiveTreeSource(Channel{API.SourceChanges}(Inf))
    workspace = DBCore.open_workspace(TreeProject(source))
    try
        # Without a sort, the members show in the order in which they came to the workspace.
        DBCore.visualize!(workspace, DBCore.TreeView(; sort=""); id="tree")
        lines() = API.output(DBCore.views(workspace)["tree"]).items
        put!(source.batches, API.SourceChanges(TreeFile.(["run", "a"])))
        put!(source.batches, API.SourceChanges(TreeFile.(["b"])))
        DBCore.write!(workspace, "view/tree/state/expanded", ["samples", "run"])
        # The workspace is not idle before the source reports every source item, so the test waits
        # for each new revision of the tree, as a client does.
        revisions = Channel{Int}(Inf)
        subscription = DBCore.subscribe(revision -> put!(revisions, revision), workspace, "view/tree/output")
        while !(lines().id == ["samples", "run", "a", "b"] && all(==("CURRENT"), lines().readiness))
            take!(revisions)
        end
        before = lines()
        put!(source.batches, API.SourceChanges(TreeFile[]; complete=true))
        DBCore.wait_workspace_idle!(workspace; timeout=20)
        @test lines() == before
        # The source takes the batch in its own task, so an idle workspace may not have it yet.
        put!(source.batches, API.SourceChanges(TreeFile.(["c"])))
        while !("c" in lines().id)
            take!(revisions)
        end
        DBCore.wait_workspace_idle!(workspace; timeout=20)
        close(subscription)
        @test lines().id == ["samples", "run", "a", "b", "c"]
        @test lines().expanded == [true, true, false, false, false]
    finally
        close(source.batches)
        DBCore.close_workspace!(workspace)
    end
end

@testitem "the inbox, the failed reads and the place of an item" setup=[TreeTests] begin
    project = InboxProject(Base.Event())
    workspace = DBCore.open_workspace(project)
    try
        DBCore.visualize!(workspace, DBCore.TreeView(; expanded=["samples"]); id="tree")
        tree() = API.output(DBCore.views(workspace)["tree"]).items
        # The files wait in the inbox until their reads give items, and the failed read leaves it.
        # The other reads wait for `project.opened`, so the workspace is not idle: the test waits for
        # each new revision of the failed reads, as a client does.
        revisions = Channel{Int}(Inf)
        subscription = DBCore.subscribe(revision -> put!(revisions, revision), workspace, "failed")
        while read(workspace, "failed").table.id != ["bad"]
            take!(revisions)
        end
        close(subscription)
        inbox = read(workspace, "inbox")
        @test inbox.total == 3 && Set(inbox.table.id) == Set(["a", "b", "c"])
        @test tree().id == ["samples"]
        notify(project.opened)
        DBCore.wait_workspace_idle!(workspace; timeout=20)
        @test read(workspace, "inbox").total == 0
        @test tree().id == ["samples", "a", "b", "c"]

        # The failed read shows in its place, or alone.
        DBCore.write!(workspace, "view/tree/state/failed", "show")
        @test tree().id == ["samples", "a", "b", "bad", "c"] && tree().count[1] == 4
        DBCore.write!(workspace, "view/tree/state/failed", "only")
        @test tree().id == ["bad"] && tree().readiness == ["FAILED"]
        DBCore.write!(workspace, "view/tree/state/failed", "hide")

        # An item keeps its line when its `process` runs.
        before = tree()
        workspace[["b"]]
        DBCore.wait_workspace_idle!(workspace; timeout=20)
        @test tree().readiness[3] == "CURRENT"
        @test tree().id == before.id
    finally
        DBCore.close_workspace!(workspace)
    end
end
