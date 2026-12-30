@testsetup module ViewPartsTests

using Test
import DataBrowserAPI as API
import DataBrowserCore as DBCore
using DataBrowserAPI: Address, id, members

# A project with the items "a" to "e", whose data are the numbers 1 to 5.
struct NumbersProject <: API.AbstractProject
    folder::String
end
struct NumberFiles <: API.AbstractDataSource end
struct NumberFile <: API.AbstractDataSourceItem
    name::String
end
struct Number <: API.AbstractDataItem
    name::String
end
API.project_folder(project::NumbersProject) = project.folder
API.sources(::NumbersProject) = [NumberFiles()]
API.id(::NumberFiles) = "numbers"
API.id(x::Union{NumberFile,Number}) = x.name
API.label(x::Union{NumberFiles,NumberFile}) = API.id(x)
API.fingerprint(::NumberFile) = 1
API.watch_source(::NumberFiles, on_change; cancel_token) = on_change(API.SourceChanges(NumberFile.(["a", "b", "c", "d", "e"]); complete=true))
# The read of an item fails if the folder of the project has a file with its name.
API.read(project::NumbersProject, ::NumberFiles, file::NumberFile) = ispath(joinpath(project.folder, file.name)) ? error("no value in $(file.name)") : Number(file.name)
API.data(x::Number) = Int(only(x.name)) - Int('a') + 1

# A view as its author writes it: the struct is the state, and the first argument of `output` is the input. Each bar counts the numbers
# in it, and the user picks a bar by its place.
Base.@kwdef struct Bars <: API.AbstractView
    width::Int = 2
end
bar(item, view) = cld(API.data(item), view.width)
API.output(items, view::Bars) = (; counts=[count(item -> bar(item, view) == n, items) for n in 1:maximum(item -> bar(item, view), items; init=0)])
API.selected(items, view::Bars, picked::Int) = filter(item -> bar(item, view) == picked, items)

function in_workspace(f, folder=mktempdir())
    workspace = DBCore.open_workspace(NumbersProject(folder))
    try
        f(DBCore.wait_workspace_idle!(workspace; timeout=60))
    finally
        DBCore.close_workspace!(workspace)
    end
end
# Add the table "table" and the view "bars", which shows the items selected in the table.
function add_views!(workspace)
    workspace.views["table"] = DBCore.MetadataTable()
    workspace.views["bars"] = Bars()
    workspace["views/bars/input/items"] = "views/table/output/selection"
end
becomes(f, expected) = timedwait(() -> isequal(f(), expected), 20; pollint=0.02) === :ok
chosen(workspace, view) = members(workspace["views/$view/output/selection"])

export Address, API, Bars, DBCore, NumbersProject, add_views!, becomes, chosen, id, in_workspace

end

@testitem "a view computes its output from its input and its state" setup=[ViewPartsTests] begin
    in_workspace() do workspace
        add_views!(workspace)
        counts() = workspace["views/bars/output/counts"]
        @test counts() == []
        workspace["views/table/state/selection"] = ["a", "b", "c", "d", "e"]
        @test becomes(counts, [2, 2, 1])
        workspace["views/bars/state/width"] = 3
        @test counts() == [3, 2]
        @test_throws Exception workspace["views/bars/output"] = 1
    end
end

@testitem "two views with the same address as a state share it, also after the workspace opens again" setup=[ViewPartsTests] begin
    folder = mktempdir()
    width(workspace, view) = workspace["views/$view/state/width"]
    in_workspace(folder) do workspace
        add_views!(workspace)
        workspace.views["other"] = Bars(; width=5)
        workspace["views/other/state/width"] = Address("views/bars/state/width")
        @test width(workspace, "other") == 2
        ## A new value for either one counts for both.
        workspace["views/bars/state/width"] = 3
        @test width(workspace, "other") == 3
        workspace["views/other/state/width"] = 4
        @test width(workspace, "bars") == 4
        @test_throws ArgumentError workspace["views/bars/state/width"] = Address("views/other/state/width")
        @test_throws Exception workspace["views/other/state/width"] = Address("views/table/state/sort")
    end
    in_workspace(folder) do workspace
        @test width(workspace, "bars") == width(workspace, "other") == 4
        workspace["views/other/state/width"] = 1
        @test width(workspace, "bars") == 1
        ## With its own address, the state no longer follows the other one.
        workspace["views/other/state/width"] = Address("views/other/state/width")
        workspace["views/other/state/width"] = 5
        @test width(workspace, "bars") == 1
    end
end

@testitem "a state follows the output of another view, until something gives it a value" setup=[ViewPartsTests] begin
    in_workspace() do workspace
        add_views!(workspace)
        workspace["views/table/state/selection"] = ["a", "b", "c"]
        workspace.views["other"] = Bars()
        workspace["views/other/state/width"] = Address("views/bars/output/counts/1")
        width() = workspace["views/other/state/width"]
        @test becomes(width, 2)
        workspace["views/table/state/selection"] = ["a"]
        @test becomes(width, 1)
        ## The output of a view cannot be computed from itself.
        @test_throws ArgumentError workspace["views/bars/state/width"] = Address("views/bars/output/counts/1")
        workspace["views/other/state/width"] = 9
        workspace["views/table/state/selection"] = ["a", "b"]
        @test becomes(() -> workspace["views/bars/output/counts"], [2])
        @test width() == 9
    end
end

@testitem "what the user picks is a state, and the items that belong to it are what other views follow" setup=[ViewPartsTests] begin
    folder = mktempdir()
    in_workspace(folder) do workspace
        add_views!(workspace)
        workspace["views/table/state/selection"] = ["a", "b", "c", "d", "e"]
        workspace.views["follower"] = Bars(; width=5)
        workspace["views/follower/input/items"] = "views/bars/output/selection"
        workspace["views/bars/state/selection"] = 2
        @test workspace["views/bars/state/selection"] == 2
        @test chosen(workspace, "bars") == ["c", "d"]
        @test becomes(() -> workspace["views/follower/output/counts"], [2])
        ## Other items belong to the second bar once the bars are wider.
        workspace["views/bars/state/width"] = 3
        @test becomes(() -> chosen(workspace, "bars"), ["d", "e"])
        ## Items are a selection of any view.
        workspace["views/bars/state/selection"] = ["a"]
        @test chosen(workspace, "bars") == ["a"]
        workspace["views/bars/state/selection"] = 1
    end
    in_workspace(folder) do workspace
        @test workspace["views/bars/state/selection"] == 1
        @test becomes(() -> chosen(workspace, "bars"), ["a", "b", "c"])
    end
end

@testitem "what the user picked stays while a view shares the selection of a view that is gone" setup=[ViewPartsTests] begin
    in_workspace() do workspace
        for view in ("bars", "other")
            workspace.views[view] = Bars()
            workspace["views/$view/input/items"] = "items/" .* ["a", "b", "c", "d", "e"]
        end
        workspace["views/other/state/selection"] = Address("views/bars/state/selection")
        workspace["views/bars/state/selection"] = 2
        delete!(workspace, "views/bars")
        DBCore.wait_workspace_idle!(workspace; timeout=60)
        @test workspace["views/other/state/selection"] == 2
        @test chosen(workspace, "other") == ["c", "d"]
        workspace["views/other/state/width"] = 3
        @test becomes(() -> chosen(workspace, "other"), ["d", "e"])
    end
end

@testitem "a view type that a script defines while the workspace is open selects again when its items change" setup=[ViewPartsTests] begin
    workspace = DBCore.wait_workspace_idle!(DBCore.open_workspace(NumbersProject(mktempdir())); timeout=60)
    Base.@kwdef struct LateView <: API.AbstractView
        width::Int = 2
    end
    API.output(items, view::LateView) = length(items)
    API.selected(items, view::LateView, picked::Int) = items[picked:picked]
    try
        workspace.views["late"] = LateView()
        workspace["views/late/input/items"] = ["items/a", "items/b"]
        workspace["views/late/state/selection"] = 2
        @test chosen(workspace, "late") == ["b"]
        workspace["views/late/input/items"] = ["items/c", "items/d"]
        @test becomes(() -> chosen(workspace, "late"), ["d"])
    finally
        DBCore.close_workspace!(workspace)
    end
end

@testitem "a selection follows any other value" setup=[ViewPartsTests] begin
    folder = mktempdir()
    in_workspace(folder) do workspace
        add_views!(workspace)
        workspace["views/table/state/selection"] = ["a", "b", "c"]
        ## The place of the selected bar is the width: the second bar, then the first one.
        workspace["views/bars/state/selection"] = Address("views/bars/state/width")
        @test becomes(() -> chosen(workspace, "bars"), ["c"])
        workspace["views/bars/state/width"] = 1
        @test becomes(() -> chosen(workspace, "bars"), ["a"])
        ## A list of ids in any other state is a selection too.
        workspace.views["other"] = DBCore.MetadataTable(; columns=["d"])
        workspace.views["follower"] = DBCore.MetadataTable()
        workspace["views/follower/state/selection"] = Address("views/other/state/columns")
        @test becomes(() -> chosen(workspace, "follower"), ["d"])
        @test_throws Exception workspace["views/follower/state/selection"] = Address("views/none/output")
        @test chosen(workspace, "follower") == ["d"]
        workspace.views["copy"] = workspace.views["follower"]
        workspace["views/other/state/columns"] = ["e"]
        @test becomes(() -> chosen(workspace, "follower"), ["e"]) && becomes(() -> chosen(workspace, "copy"), ["e"])
    end
    in_workspace(folder) do workspace
        @test becomes(() -> chosen(workspace, "follower"), ["e"])
        workspace["views/other/state/columns"] = ["b"]
        @test becomes(() -> chosen(workspace, "follower"), ["b"])
    end
end

@testitem "a state that the renderer declares is shared and saved, and computes nothing" setup=[ViewPartsTests] begin
    Base.@kwdef struct Titled <: API.AbstractView
        title::String = "none"
    end
    runs = Ref(0)
    API.output(items, view::Titled) = (runs[] += 1; view.title)
    folder = mktempdir()
    declare(workspace) = DBCore.describe_view!(workspace, "Titled", :Titled, [:color => "red"])
    in_workspace(folder) do workspace
        workspace.views["titled"] = Titled()
        @test_throws Exception workspace["views/titled/state/color"] = "blue"
        declare(workspace)
        @test workspace["views/titled/state/color"] == "red"
        @test workspace["views/titled/output"] == "none" && runs[] == 1
        workspace["views/titled/state/color"] = "blue"
        @test workspace["views/titled/output"] == "none" && runs[] == 1
        workspace["views/titled/state/title"] = "Numbers"
        @test workspace["views/titled/output"] == "Numbers" && runs[] == 2
        ## The struct has this state already.
        @test_throws ArgumentError DBCore.describe_view!(workspace, "Titled", :Titled, [:title => ""])
    end
    in_workspace(folder) do workspace
        declare(workspace)
        @test workspace["views/titled/state/color"] == "blue" && workspace["views/titled/state/title"] == "Numbers"
    end
end

@testitem "a view leaves out the items that failed" setup=[ViewPartsTests] begin
    folder = mktempdir()
    touch(joinpath(folder, "b"))
    in_workspace(folder) do workspace
        workspace.views["bars"] = Bars()
        workspace["views/bars/input/items"] = ["items/a", "items/b", "items/c"]
        ## The numbers 1 and 3, in bars of width 2.
        @test workspace["views/bars/output"].counts == [1, 1]
        workspace.views["table"] = DBCore.TableView()
        workspace["views/table/input/items"] = ["items/a", "items/b", "items/c"]
        ## The code of a table gets no failed item either.
        workspace["views/table/code"] = items -> [item.name for item in items]
        @test workspace["views/table/output/value"] == ["a", "c"]
        ## Without an item that works, there is no output.
        workspace["views/bars/input/items"] = ["items/b"]
        @test_throws "no value in b" workspace["views/bars/output"]
    end
end

@testitem "a view has code of its own, which adds to the output of its type" setup=[ViewPartsTests] begin
    using DataBrowserCore: Address, TableView, TextView
    Base.@kwdef struct Letters <: API.AbstractView
        separator::String = "+"
        choice::String = ""
    end
    API.output(items, view::Letters) = join(API.id.(items), view.separator)
    folder = mktempdir()
    sorted(items) = sort(items; by=API.id, rev=true)
    in_workspace(folder) do workspace
        for view in ("changed", "plain")
            workspace.views[view] = Letters()
            workspace["views/$view/input/items"] = ["items/a", "items/b", "items/c"]
        end
        shown(view) = workspace["views/$view/output"]
        @test shown("changed") == "a+b+c"
        workspace["views/changed/code"] = sorted
        workspace["views/changed/state/separator"] = "-"
        @test shown("changed") == "c-b-a" && shown("plain") == "a+b+c"
        ## A list holds the choices, and the first one is picked until the user picks another.
        workspace["views/changed/code"] = [reverse, reverse ∘ sorted]
        @test shown("changed") == "c-b-a" && workspace["views/changed/code"] == [reverse, reverse ∘ sorted] == API.code(workspace.views["changed"])
        workspace["views/changed/state/choice"] = "reverse ∘ sorted"
        @test shown("changed") == "a-b-c"
        workspace.files["keep.jl"] = "items -> filter(item -> item.name != \"b\", items)"
        workspace["views/changed/code"] = Address("files/keep.jl")
        @test shown("changed") == "a-c"
        workspace.files["keep.jl"] = "items -> filter(item -> item.name != \"c\", items)"
        @test becomes(() -> shown("changed"), "a-b")
        ## Two views can share their code.
        workspace["views/plain/code"] = Address("views/changed/code")
        @test shown("plain") == "a+b"
        workspace["views/changed/code"] = [reverse, reverse ∘ reverse]
        workspace["views/changed/state/choice"] = "reverse ∘ reverse"
        @test shown("changed") == "a-b-c" && shown("plain") == "c+b+a"
    end
    in_workspace(folder) do workspace
        @test workspace["views/changed/output"] == "a-b-c" && workspace["views/plain/output"] == "c+b+a"
        workspace["views/changed/state/choice"] = ""
        @test workspace["views/changed/output"] == "c-b-a"
        ## The file can't hold a function without a name.
        @test_logs (:warn,) match_mode=:any (workspace["views/changed/code"] = items -> items)
        workspace["views/changed/code"] = nothing
        @test workspace["views/changed/output"] == "a-b-c"
    end
end

@testitem "the code of a tree and of a metadata table chooses the items that they show" setup=[ViewPartsTests] begin
    in_workspace() do workspace
        DBCore.wait_workspace_idle!(workspace)
        workspace.views["tree"] = DBCore.TreeView(; sort="")
        workspace.views["table"] = DBCore.MetadataTable()
        shown(view) = String[x for x in (view == "tree" ? workspace["views/tree/output"].items.id : workspace["views/table/output"].cells.id)]
        ## The items of the workspace are the numbers and the group of their source.
        large(items) = filter(item -> item isa ViewPartsTests.Number && API.data(item) > 3, items)
        for view in ("tree", "table")
            all = shown(view)
            @test issubset(["a", "b", "c", "d", "e"], all)
            workspace["views/$view/code"] = large
            @test shown(view) == ["d", "e"]
            workspace["views/$view/code"] = reverse ∘ large
            @test shown(view) == ["e", "d"]
            ## Only a view type with a field `choice` picks one of a list.
            workspace["views/$view/code"] = [large, reverse]
            @test_throws ArgumentError shown(view)
            workspace["views/$view/code"] = nothing
            @test shown(view) == all
        end
        ## The code of a metadata table gets the items of its input.
        workspace["views/table/input/items"] = ["items/a", "items/d"]
        workspace["views/table/code"] = large
        @test shown("table") == ["d"]
    end
end

@testitem "a code view shows the picked code of a view, or all of a list" setup=[ViewPartsTests] begin
    using DataBrowserCore: Address, CodeView
    Base.@kwdef struct Joined <: API.AbstractView
        choice::String = ""
    end
    API.output(items, ::Joined) = join(API.id.(items))
    first_two(items) = items[1:2]
    backwards(items) = items[end:-1:1]
    in_workspace() do workspace
        workspace.views["joined"] = Joined()
        workspace["views/joined/input/items"] = ["items/a", "items/b", "items/c"]
        workspace["views/joined/code"] = [first_two, backwards ∘ first_two]
        workspace.views["shown"] = CodeView()
        texts() = [piece.text for piece in read(workspace, "views/shown/output").output.pieces]
        shows(starts...) = (found = texts(); length(found) == length(starts) && all(startswith.(found, starts)))
        workspace["views/shown/input/code"] = "views/joined/code"
        @test becomes(() -> shows("first_two(", "API.output("), true)
        workspace["views/joined/state/choice"] = "backwards ∘ first_two"
        @test becomes(() -> shows("first_two(", "backwards(", "API.output("), true)
        ## A list can mix functions that no view uses, files and views.
        workspace.files["note.jl"] = "1 + 1"
        workspace["views/shown/input/code"] = [backwards, "files/note.jl", "views/joined/code"]
        @test becomes(() -> shows("backwards(", "1 + 1", "first_two(", "backwards(", "API.output("), true)
    end
end

@testitem "a view type with a field `code` decides what a list of functions means" setup=[ViewPartsTests] begin
    Base.@kwdef struct SideBySide <: API.AbstractView
        code::Vector{Function} = Function[]
    end
    API.output(items, view::SideBySide) = [join(API.id.(f(items))) for f in view.code]
    folder = mktempdir()
    in_workspace(folder) do workspace
        workspace.views["both"] = SideBySide()
        workspace["views/both/input/items"] = ["items/a", "items/b", "items/c"]
        workspace["views/both/code"] = [reverse, identity]
        @test workspace["views/both/output"] == ["cba", "abc"]
        @test API.code(workspace.views["both"]) == [reverse, identity]
        ## The code view shows the whole list.
        shown = read(workspace, "views/both/code").table
        @test shown.label == ["reverse", "identity"] && !any(shown.picked)
    end
    in_workspace(folder) do workspace
        @test workspace["views/both/output"] == ["cba", "abc"]
    end
end

@testitem "a table shows what its code makes of the items" setup=[ViewPartsTests] begin
    using DataBrowserCore: TableView
    in_workspace() do workspace
        workspace.views["table"] = TableView()
        workspace["views/table/input/items"] = ["items/a", "items/b"]
        ids() = [entry.id for entry in read(workspace, "views/table/output").output.items]
        @test becomes(ids, ["a", "b"])
        workspace["views/table/code"] = items -> reverse(items)
        @test becomes(ids, ["b", "a"])
        workspace["views/table/code"] = items -> (; id=API.id.(items))
        @test becomes(ids, ["value"])
        @test workspace["views/table/output/value"].id == ["a", "b"]
    end
end

@testitem "a view shows each item on its own, or all items together" setup=[ViewPartsTests] begin
    Base.@kwdef struct Squares <: API.AbstractView
        together::Bool = false
        copies::Int = 1
    end
    square(item) = id(item) == "c" ? error("no square") : API.data(item)^2
    API.output(items, view::Squares) = view.together ? sum(item -> API.data(item)^2, items) :
        view.copies == 1 ? (square(item) for item in items) : (square(item) for item in items for _ in 1:view.copies)
    in_workspace() do workspace
        workspace.views["squares"] = Squares()
        workspace["views/squares/input/items"] = ["items/b", "items/c", "items/d"]
        shown = workspace["views/squares/output"]
        @test [item.id for item in shown.items] == ["b", "c", "d"]
        ## The item that fails leaves the others.
        @test workspace["views/squares/output/b"] == 4 && workspace["views/squares/output/d"] == 16
        @test workspace["views/squares/output/c"] isa DBCore.Failure
        ## With several entries for an item, all entries are one output.
        workspace["views/squares/state/copies"] = 2
        workspace["views/squares/input/items"] = ["items/b", "items/d"]
        @test workspace["views/squares/output"] == [4, 4, 16, 16]
        workspace["views/squares/input/items"] = ["items/b", "items/c", "items/d"]
        workspace["views/squares/state/together"] = true
        @test workspace["views/squares/output"] == 4 + 9 + 16
    end
end
