@testsetup module ViewTests

using Test
import DataBrowserAPI, JSON
using DataBrowserAPI: AbstractProject, AbstractDataSource, AbstractDataSourceItem, AbstractDataItem, AbstractView, ViewInput, id
import DataBrowserCore as DBCore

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

# A view whose label reads the workspace in another task and waits for it, as a label that looks
# something up in the workspace does. The read takes the lock of the views, so the label must run
# outside that lock.
struct ReadingView <: DataBrowserAPI.AbstractView
    name::String
end
DataBrowserAPI.kind(::Type{ReadingView}) = :reading
const READ_WORKSPACE = Ref{Any}(nothing)
function DataBrowserAPI.label(view::ReadingView)
    reading = Threads.@spawn read(READ_WORKSPACE[], "config")
    return timedwait(() -> istaskdone(reading), 5) === :ok ? view.name : "waited for the workspace"
end

# Views whose author writes one method for several of them.
abstract type Chart <: AbstractView end
struct Bars <: Chart end
struct Lines <: Chart end
DataBrowserAPI.kind(::Type{<:Chart}) = :chart
struct Dots <: AbstractView end
struct Rings <: AbstractView end
DataBrowserAPI.kind(::Union{Type{Dots},Type{Rings}}) = :marks

# The code of a view that others follow, which a test defines again.
lots(wafers, picked) = (; lot=[DataBrowserAPI.metadata(w)[:lot] for w in wafers if DataBrowserAPI.id(w) in picked])

# A view whose output runs code on the values of its inputs, for another view to follow.
struct Lots <: AbstractView end
DataBrowserAPI.output(wafers, picked, ::Lots) = lots(wafers, id.(picked))
# Add a view `Lots` that takes the items selected in the view `table`.
function add_lots!(workspace; wafers=["items/w1", "items/w2"])
    workspace.views["lots"] = Lots()
    workspace["views/lots/input/wafers"] = wafers
    workspace["views/lots/input/picked"] = "views/table/output/selection"
end
DataBrowserAPI.receive(workspace, ::Lots, window, ::DBCore.Run) = DBCore.start_run!(workspace, window.view_id)
DataBrowserAPI.receive(workspace, ::Lots, window, ::DBCore.Start) = DBCore.write_mode!(workspace, window.view_id, "continuous")
DataBrowserAPI.receive(workspace, ::Lots, window, ::DBCore.Stop) = DBCore.stop_run!(workspace, window.view_id)

# A view whose code takes longer than the time between two changes of its input.
struct SlowCount <: AbstractView end
DataBrowserAPI.output(workspace::DBCore.Workspace, picked::ViewInput, ::SlowCount) = (sleep(0.3); (; count=[length(DBCore.items(workspace, picked))]))
function add_slow_count!(workspace)
    workspace.views["slow"] = SlowCount()
    workspace["views/slow/input/picked"] = "views/table/output/selection"
end

# A view that keeps shapes, each a dictionary, and marks of a type of its own.
struct Mark
    x::Float64
end
Base.@kwdef struct Drawing <: AbstractView
    shapes::Vector{Dict{String,Any}} = Dict{String,Any}[]
    marks::Vector{Any} = []
end
DataBrowserAPI.kind(::Type{Drawing}) = :drawing

# A project whose `process` fails on `w2`, and runs without being asked.
struct FlakyProject <: AbstractProject end
DataBrowserAPI.project_name(::FlakyProject) = "flaky"
DataBrowserAPI.sources(::FlakyProject) = [WafersSource()]
DataBrowserAPI.read(::FlakyProject, ::WafersSource, file::WaferFile) = Wafer(file.name)
DataBrowserAPI.eager(::FlakyProject, ::Wafer) = true
DataBrowserAPI.process(::FlakyProject, wafer::Wafer) = wafer.name == "w2" ? error("w2 cracked") : MeasuredWafer(wafer.name)

# A project with 24 wafers.
struct ManyWafersProject <: AbstractProject end
struct ManyWafers <: AbstractDataSource end
DataBrowserAPI.id(::ManyWafers) = "wafers"
DataBrowserAPI.label(::ManyWafers) = "wafers"
DataBrowserAPI.watch_source(::ManyWafers, on_change; cancel_token) =
    on_change(DataBrowserAPI.SourceChanges([WaferFile("w$n") for n in 1:24]; complete=true))
DataBrowserAPI.project_name(::ManyWafersProject) = "many wafers"
DataBrowserAPI.sources(::ManyWafersProject) = [ManyWafers()]
DataBrowserAPI.read(::ManyWafersProject, ::ManyWafers, file::WaferFile) = Wafer(file.name)
DataBrowserAPI.process(::ManyWafersProject, wafer::Wafer) = MeasuredWafer(wafer.name)

# The workspace keeps its views in `databrowser.toml`, in the folder of its project: a temporary one
# for these tests.
const FOLDER = mktempdir()
DataBrowserAPI.project_folder(::Union{WafersProject,FlakyProject,ManyWafersProject}) = FOLDER

struct NotesProject <: AbstractProject
    folder::String
end
DataBrowserAPI.project_name(::NotesProject) = "notes"
DataBrowserAPI.project_folder(project::NotesProject) = project.folder
DataBrowserAPI.sources(::NotesProject) = AbstractDataSource[]

# A workspace keeps its catalog and its settings in the folder of the active environment. A test
# that needs them of its own makes a temporary folder the active environment, then this one again.
const ENVIRONMENT = Base.active_project()

export Drawing, Mark, ENVIRONMENT, FOLDER, DataBrowserAPI, FlakyProject, ManyWafersProject, JSON, Lots, add_lots!, add_slow_count!, NotesProject, READ_WORKSPACE, ReadingView, SlowCount, DBCore, WafersProject, id

end

@testitem "views: subscribe, read and write" setup=[ViewTests] begin
    workspace = DBCore.open_workspace(WafersProject())
    try
        DBCore.wait_workspace_idle!(workspace; timeout=20)
        workspace.views["tree"] = DBCore.TreeView()
        workspace.views["table"] = DBCore.MetadataTable()
        workspace["views/table/input/items"] = "views/tree/output/selection"
        workspace.views["linked"] = DBCore.MetadataTable()
        workspace["views/linked/input/items"] = "views/table/output/selection"
        @test read(workspace, "views").table.id == ["tree", "table", "linked"]

        # A subscriber of the input gets a new revision when the selection changes.
        input = read(workspace, "views").table.inputs[2]["items"]
        revisions = Channel{Int}(Inf)
        DBCore.subscribe(revision -> put!(revisions, revision), workspace, input)
        first = take!(revisions)
        workspace["views/tree/state/selection"] = ["w2", "w1"]
        @test take!(revisions) > first
        found = read(workspace, input; range=1:1, columns=[:id, :lot])
        @test DBCore.Tables.columntable(found.table) == (id=["w2"], lot=["Lw2"])
        @test found.total == 2

        # Writing an output wakes the subscriber of the input that follows its selection.
        woken = Channel{Int}(Inf)
        DBCore.subscribe(revision -> put!(woken, revision), workspace, "views/linked/input/items")
        first = take!(woken)
        # A view where nothing was selected yet adds no item.
        @test !("views/table/output/selection" in keys(workspace.items))
        workspace["views/table/state/selection"] = ["w1"]
        @test take!(woken) > first
        @test read(workspace, "views/linked/input/items").table.id == ["w1"]
        @test read(workspace, "views/table/state/range").values == 1:100

        # A client chooses where an input takes its items from: the selection of another view, which
        # the input then follows, or items by their addresses, which it keeps whatever the selections do.
        workspace["views/linked/input/items"] = "views/tree/output/selection"
        @test read(workspace, "views").table.follows[3] == Dict("items" => "views/tree/output/selection")
        @test sort(read(workspace, "views/linked/input/items").table.id) == ["w1", "w2"]
        workspace["views/linked/input/items"] = ["items/w2"]
        @test isempty(read(workspace, "views").table.follows[3])
        # A list can name a selection beside an item, and gives the items of both.
        workspace["views/linked/input/items"] = ["views/table/output/selection", "items/w2"]
        @test read(workspace, "views/linked/input/items").table.id == ["w1", "w2"]
        workspace["views/linked/input/items"] = ["items/w2"]
        workspace["views/tree/state/selection"] = ["w1"]
        @test read(workspace, "views/linked/input/items").table.id == ["w2"]
        @test_throws ArgumentError workspace["views/linked/input/items"] = "views/nowhere/output"
        @test_throws ArgumentError workspace["views/linked/input/items"] = "status"
        @test_throws ArgumentError workspace["views/linked/input/items"] = ["w1"]
        workspace["views/tree/state/selection"] = ["w2", "w1"]
        workspace["views/linked/input/items"] = "views/table/output/selection"
        @test read(workspace, "views/linked/input/items").table.id == ["w1"]

        # A new result of `w2` gives a new revision to the input that holds `w2`, and none to the
        # input that holds `w1` alone.
        workspace.views["one"] = DBCore.MetadataTable()
        workspace["views/one/input/items"] = ["items/w1"]
        workspace.views["two"] = DBCore.MetadataTable()
        workspace["views/two/input/items"] = ["items/w2"]
        one, two = Channel{Int}(Inf), Channel{Int}(Inf)
        DBCore.subscribe(revision -> put!(one, revision), workspace, "views/one/input/items")
        DBCore.subscribe(revision -> put!(two, revision), workspace, "views/two/input/items")
        first, before = take!(two), take!(one)
        workspace.items[["w2"]]
        @test take!(two) > first
        @test DBCore.revision(workspace, "views/one/input/items") == before
        @test read(workspace, "views/two/output"; columns=["measured"]).output.cells.measured == [true]

        # A read with `sort`, a SQL ORDER BY, gives the items in its order.
        workspace.views["sorted"] = DBCore.MetadataTable()
        workspace["views/sorted/input/items"] = ["items/w2", "items/w1"]
        sorted = workspace.views["sorted"]
        @test DataBrowserAPI.output(sorted; range=1:1, sort="lot").cells.id == ["w1"]
        @test DataBrowserAPI.output(sorted; sort="lot DESC").cells.id == ["w2", "w1"]

        workspace.views["metadata7"] = DBCore.MetadataTable()
        metadata = workspace.views["metadata7"]
        # Every item, sorted, a page at a time.
        all_items = DataBrowserAPI.output(metadata; columns=["label"])
        page = DataBrowserAPI.output(metadata; range=2:3, columns=["label"], sort="label DESC")
        @test page.total == all_items.total && page.cells.label == sort(all_items.cells.label; rev=true)[2:3]

        # An address continues into its value: a piece of an output, of a state and of an item.
        @test read(workspace, "views/metadata7/output/total").value == all_items.total
        @test read(workspace, "views/metadata7/output/names/2").text == "label"
        @test DBCore.split_address("items/lab%2Frun 1/data/x") == ("items/lab%2Frun 1", ["data", "x"])
        ## The data stays in memory only until a read takes it, so a read may have to wait for it again.
        reads(address, text) = timedwait(() -> get(read(workspace, address), :text, "") == text, 20) === :ok
        @test reads("items/w1/data", "w1")
        @test reads("items/w1/metadata/lot", "Lw1")
        @test reads("views/linked/input/items/w1/metadata/lot", "Lw1")
        @test_throws Exception read(workspace, "items/w9")
        DBCore.describe_view!(workspace, :metadata, [:widths => Dict{String,Any}(), :hidden => ["id", "readiness"]])
        # A subscriber of a piece wakes only when the piece changes, not at each revision of the value.
        workspace["views/table/state/widths"] = Dict("lot" => 200)
        pieces = Channel{Int}(Inf)
        DBCore.subscribe(revision -> put!(pieces, revision), workspace, "views/table/state/widths/lot")
        take!(pieces)
        workspace["views/table/state/widths"] = Dict("lot" => 200, "id" => 50)
        workspace["views/table/state/widths"] = Dict("lot" => 300)
        @test take!(pieces) == DBCore.revision(workspace, "views/table/state/widths")
        @test read(workspace, "views/table/state/widths/lot").value == 300
        sleep(0.5)
        @test !isready(pieces)
        # A new width of a column calls the subscribers of the widths and leaves the output as it was,
        # and a new sort calls those of the output.
        outputs, widths = Channel{Int}(Inf), Channel{Int}(Inf)
        DBCore.subscribe(revision -> put!(outputs, revision), workspace, "views/table/output")
        DBCore.subscribe(revision -> put!(widths, revision), workspace, "views/table/state/widths")
        take!(outputs), take!(widths)
        workspace["views/table/state/widths"] = Dict("lot" => 100)
        take!(widths)
        sleep(0.5)
        @test !isready(outputs)
        # So does a new selection, which is a part of the output with a revision of its own.
        before = DBCore.revision(workspace, "views/table/output/selection")
        workspace["views/table/state/selection"] = ["w2"]
        @test DBCore.revision(workspace, "views/table/output/selection") > before
        sleep(0.5)
        @test !isready(outputs)
        workspace["views/table/state/sort"] = "label"
        @test take!(outputs) == DBCore.revision(workspace, "views/table/output")
        # Whoever adds a view gives its id. Another view under a taken id replaces the one there, and
        # the id of a removed view can be given again.
        workspace.views["other"] = DBCore.MetadataTable()
        @test id(workspace.views["other"]) == "other"
        workspace.views["other"] = DBCore.MetadataTable(; range=1:10)
        @test read(workspace, "views/other/state/range").values == 1:10
        delete!(workspace.views, "other")
        @test !haskey(workspace.views, "other")
        workspace.views["other"] = DBCore.MetadataTable()
        @test read(workspace, "views/other/state/range").values == 1:100
    finally
        DBCore.close_workspace!(workspace)
        rm(joinpath(FOLDER, "databrowser.toml"))
    end
end

@testitem "views: the files of the project" setup=[ViewTests] begin
    workspace = DBCore.open_workspace(WafersProject())
    try
        # A file that does not exist reads as an empty text, and a write makes it, with its folder.
        @test read(workspace, "files/plots/a.jl").text == ""
        workspace["files/plots/a.jl"] = "1 + 1\n"
        @test read(workspace, "files/plots/a.jl").text == "1 + 1\n"
        @test read(joinpath(workspace.folder, "plots", "a.jl"), String) == "1 + 1\n"

        # A read during a save gives the new text, also when the editor empties the file first. The editor can be slow, so one of five tries is enough.
        function read_during_save()
            path = joinpath(workspace.folder, "plots", "a.jl")
            write(path, "")
            reading = Threads.@spawn read(workspace, "files/plots/a.jl").text
            sleep(0.02)
            write(path, "1 + 1\n")
            return fetch(reading)
        end
        @test any(_ -> read_during_save() == "1 + 1\n", 1:5)

        # A subscriber gets a new revision when the file changes on disk, as when a text editor saves it.
        revisions = Channel{Int}(Inf)
        subscription = DBCore.subscribe(revision -> put!(revisions, revision), workspace, "files/plots/a.jl")
        first = take!(revisions)
        write(joinpath(workspace.folder, "plots", "a.jl"), "2 + 2\n")
        @test take!(revisions) > first
        @test read(workspace, "files/plots/a.jl").text == "2 + 2\n"
        close(subscription)

        # An address in another form names the same file, and its subscriber hears of a change.
        revisions = Channel{Int}(Inf)
        subscription = DBCore.subscribe(revision -> put!(revisions, revision), workspace, "files/plots//./a.jl")
        first = take!(revisions)
        write(joinpath(workspace.folder, "plots", "a.jl"), "3 + 3\n")
        @test take!(revisions) > first
        @test read(workspace, "files/plots/./a.jl").text == "3 + 3\n"
        close(subscription)

        # A write to a folder leaves the folder and its files as they are.
        @test_throws Exception workspace["files/plots"] = ""
        @test_throws Exception workspace["files/plots/"] = ""
        @test read(joinpath(workspace.folder, "plots", "a.jl"), String) == "3 + 3\n"

        # An address that ends in `/` lists the files and folders of a folder, and gets a new revision when one
        # appears or changes. A folder that does not exist has no files.
        @test read(workspace, "files/mods/").values == String[]
        workspace["files/plots/b.jl"] = ""
        mkpath(joinpath(workspace.folder, "plots", "folder"))
        write(joinpath(workspace.folder, "plots", ".hidden"), "")
        @test read(workspace, "files/plots/").values == ["a.jl", "b.jl", "folder/"]
        @test read(workspace, "files/plots//./").values == ["a.jl", "b.jl", "folder/"]
        revisions = Channel{Int}(Inf)
        subscription = DBCore.subscribe(revision -> put!(revisions, revision), workspace, "files/plots/")
        first = take!(revisions)
        write(joinpath(workspace.folder, "plots", "c.jl"), "")
        @test take!(revisions) > first
        @test read(workspace, "files/plots/").values == ["a.jl", "b.jl", "c.jl", "folder/"]
        close(subscription)
        @test_throws Exception read(workspace, "files/../")

        # A path that leaves the folder of the project names no file, also through a symbolic link.
        # A view shows the code of a file.
        @test_throws Exception read(workspace, "files/../a.jl")
        @test_throws Exception workspace["files/../a.jl"] = ""
        outside = mktempdir()
        symlink(outside, joinpath(workspace.folder, "plots", "outside"))
        @test_throws Exception workspace["files/plots/outside/a.jl"] = ""
        @test_throws Exception read(workspace, "files/plots/outside/a.jl")
        @test isempty(readdir(outside))
        workspace.views["code"] = DBCore.CodeView()
        workspace["views/code/input/code"] = "files/plots/a.jl"
        # The output of the code view is the text of its file, and follows the changes of the file.
        piece = only(read(workspace, "views/code/output").output.pieces)
        @test (piece.file, piece.line, piece.text) == ("plots/a.jl", 1, "3 + 3\n")
        shown = Channel{String}(Inf)
        DBCore.subscribe(_ -> put!(shown, only(read(workspace, "views/code/output").output.pieces).text), workspace, "views/code/output")
        @test take!(shown) == "3 + 3\n"
        workspace["files/plots/a.jl"] = "4 + 4\n"
        @test timedwait(() -> isready(shown) && take!(shown) == "4 + 4\n", 10) === :ok

        # A view without a label shows the name that its type gives, which follows its states and inputs; a
        # written label replaces it, and an empty label brings it back.
        workspace.views["tree"] = DBCore.TreeView()
        labels() = Dict(zip(read(workspace, "views").table.id, read(workspace, "views").table.label))
        @test labels()["tree"] == "Tree" && labels()["code"] == "a.jl"
        workspace["views/code/input/code"] = "files/plots/b.jl"
        @test labels()["code"] == "b.jl"
        workspace["views/code/state/label"] = "Fit code"
        @test read(workspace, "views/code/state/label").text == "Fit code" == labels()["code"]
        workspace["views/code/state/label"] = ""
        @test read(workspace, "views/code/state/label").text == "b.jl"

        # The label of a view can read the workspace.
        READ_WORKSPACE[] = workspace
        workspace.views["reading"] = ReadingView("Reading a")
        @test labels()["reading"] == "Reading a"
        workspace["views/reading/state/name"] = "Reading b"
        @test labels()["reading"] == "Reading b" && read(workspace, "views/reading/state/label").text == "Reading b"
    finally
        DBCore.close_workspace!(workspace)
        rm(joinpath(FOLDER, "databrowser.toml"))
        rm(joinpath(FOLDER, "plots"); recursive=true)
    end
end

@testitem "views: the colors of code" setup=[ViewTests] begin
    # The text of each colored part, with its kind.
    parts(file, text) = [(join(collect(text)[first:last]), kind) for (first, last, kind) in DBCore.code_colors(file, text)]
    # The letters before a part can take several bytes, in Julia code often.
    found = parts("fit.jl", "σ = \"µm\" # é\nfunction f(x::Vector{Int}) end")
    @test ("\"", :string_delim) in found && ("µm", :string) in found && ("# é", :comment) in found
    @test ("function", :keyword) in found && ("Vector{Int}", :type) in found
    # Each character has at most one color, also in code that is not finished.
    unfinished = DBCore.code_colors("fit.jl", "f(x::Vector{Int}) = \"\$(x[1")
    @test !isempty(unfinished) && all((((_, last, _), (first, _, _)),) -> last < first, zip(unfinished, unfinished[2:end]))
    @test isempty(DBCore.code_colors("mod.js", "let x = 1"))
    @test isempty(DBCore.code_colors("empty.jl", ""))
end

@testitem "views: an extension puts views into code, which change it" setup=[ViewTests] begin
    using DataBrowserCore: CodePart
    struct Point
        x::Float64
        y::Float64
    end
    struct PointView <: DataBrowserAPI.AbstractView
        x::Real
        y::Real
    end
    DataBrowserAPI.output(view::PointView) = view.x + view.y
    DataBrowserAPI.selection(view::PointView) = view.x
    DataBrowserCore.as_code(view::PointView) = :(Point($(view.x), $(view.y)))
    # The extension finds each `Point(<number>, <number>)`.
    function DataBrowserCore.code_parts(::Val{:points}, text, mod)
        found = eachmatch(r"Point\(([\d.]+), *(?:#=.*?=# *)?([\d.]+)\)", text)
        return [CodePart(length(text, 1, at.offset), length(text, 1, at.offset) + length(at.match) - 1, PointView(parse.(Float64, at.captures)...); name="point", sample="●") for at in found]
    end
    DataBrowserCore.code_parts(::Val{:broken}, text, mod) = error("This extension fails")
    # The part starts first in the text, so the one of `points` inside it does not count.
    DataBrowserCore.code_parts(::Val{:whole}, text, mod) = [CodePart(1, length(text), PointView(0, 0)) for _ in eachmatch(r"^whole", text)]

    folder = mktempdir()
    path = joinpath(folder, "points.jl")
    code = "µ = 1\npoint = Point(1.5, #= up =# 2)\n"
    write(path, code)
    struct Points <: DataBrowserAPI.AbstractProject end
    DataBrowserAPI.sources(::Points) = []
    DataBrowserAPI.project_folder(::Points) = folder
    workspace = DBCore.open_workspace(Points())
    try
        workspace.views["code"] = DBCore.CodeView()
        workspace["views/code/input/code"] = "files/points.jl"
        parts() = DBCore.brief(DataBrowserAPI.output(workspace.views["code"])).pieces[1].parts
        part = only(parts())
        old = "Point(1.5, #= up =# 2)"
        @test join(collect(code)[part.first:part.last]) == old
        @test (part.name, part.sample, part.kind, part.click, part.state) == ("point", "●", "PointView", nothing, Dict("x" => 1.5, "y" => 2.0))
        # The output of the view, with the states that the code gives and with others.
        output(; states...) = DBCore.read(workspace, "views/code/output/parts/1/1/output"; states...).output
        @test output() == 3.5 && output(; x=5.0) == 7.0
        # Another view can follow the output and the selection.
        followed(name) = workspace[DataBrowserAPI.ViewInput("views/code/output/parts/1/1/$name")]
        @test followed("output") == 3.5 && followed("output/selection") == 1.5

        (; version) = DBCore.brief(DataBrowserAPI.output(workspace.views["code"])).pieces[1]
        change() = DBCore.change_part!(workspace, "files/points.jl", Dict("first" => part.first, "last" => part.last, "version" => version, "state" => Dict("x" => 0x04)))
        # An argument with the same value keeps its text, and the comment stays.
        @test change() == (; text="Point(4, #= up =# 2)", sample="●", version=DBCore.read(workspace, "files/points.jl").version) && read(path, String) == replace(code, "1.5" => "4")
        @test_throws "has changed" change()

        # Someone swaps two lines, and the same characters are the same code of another variable. A change made for the file before
        # fails, whether it is a trial or not.
        write(path, "left = Point(1, 2)\nmain = Point(1, 2)\n")
        (; version, text) = DBCore.read(workspace, "files/points.jl")
        place = (; version, first=8, last=18)
        @test text[8:18] == "Point(1, 2)"
        swapped = "main = Point(1, 2)\nleft = Point(1, 2)\n"
        write(path, swapped)
        for trial in (true, false)
            @test_throws "has changed" workspace["files/points.jl"] = (; place..., new="Point(9, 2)", trial)
            @test_throws "has changed" DBCore.change_part!(workspace, "files/points.jl", (; place..., state=Dict("x" => 9), trial))
        end
        @test read(path, String) == swapped
        @test length(DataBrowserCore.all_code_parts("whole Point(1, 2)", @__MODULE__)) == 1
    finally
        DBCore.close_workspace!(workspace)
    end
end

@testitem "views: a module of a mod switches off and on, and stays so in the next session" setup=[ViewTests] begin
    folder = mktempdir()
    path = joinpath(mkpath(joinpath(folder, "mods")), "loud.jl")
    write(path, """
        module Loud
        import DataBrowserAPI
        struct LoudView <: DataBrowserAPI.AbstractView end
        DataBrowserAPI.kind(::Type{LoudView}) = :loud
        DataBrowserAPI.label(::LoudView) = "LOUD"
        end
        """)
    write(joinpath(folder, "databrowser.toml"), "")
    struct LoudProject <: DataBrowserAPI.AbstractProject end
    DataBrowserAPI.sources(::LoudProject) = []
    DataBrowserAPI.project_folder(::LoudProject) = folder
    # Without the method of the module, a view of this type has the name of its type as its label.
    label() = Base.invokelatest(() -> DataBrowserAPI.label(Main.Loud.LoudView()))
    workspace = DBCore.open_workspace(LoudProject())
    try
        # An open view stays in the list of views while its module is off.
        Base.invokelatest(() -> workspace.views["loud"] = Main.Loud.LoudView())
        kinds() = read(workspace, "views").table.kind
        # The file loads with the workspace, and `false` takes its methods away.
        @test workspace.modules["loud.jl"] && label() == "LOUD"
        for _ in 1:2
            workspace.modules["loud.jl"] = false
            @test !workspace.modules["loud.jl"] && label() == "Loud" && "LoudView" in kinds()
            workspace.modules["loud.jl"] = true
            @test workspace.modules["loud.jl"] && label() == "LOUD" && "loud" in kinds()
        end
        # An edit of the file counts, whether the module is on or off, and no older version of a method returns.
        for (on, word) in ((true, "LOUDER"), (false, "LOUDEST"))
            workspace.modules["loud.jl"] = on
            write(path, replace(read(path, String), r"\"LOUD.*\"" => "\"$word\""))
            ## Revise finds the saved file within this time, or later, when the module is on again.
            sleep(1)
            on || @test label() == "Loud"
            workspace.modules["loud.jl"] = true
            @test timedwait(() -> label() == word, 20) === :ok
            workspace.modules["loud.jl"] = false
            @test label() == "Loud"
        end
        @test_throws "no module 'quiet'" workspace.modules["quiet"] = false
    finally
        DBCore.close_workspace!(workspace)
    end
    workspace = DBCore.open_workspace(LoudProject())
    try
        @test !workspace.modules["loud.jl"] && label() == "Loud"
    finally
        DBCore.close_workspace!(workspace)
    end
end

@testitem "views: a new Julia file in the folder `mods` loads when it is saved" setup=[ViewTests] begin
    folder = mktempdir()
    struct FreshProject <: DataBrowserAPI.AbstractProject end
    DataBrowserAPI.sources(::FreshProject) = []
    DataBrowserAPI.project_folder(::FreshProject) = folder
    save(name, text) = write(joinpath(mkpath(joinpath(folder, "mods")), name), text)
    code(name, label) = "module $name\nimport DataBrowserAPI\nDataBrowserAPI.label(::Val{:$name}) = \"$label\"\nend\n"
    label(name) = try Base.invokelatest(DataBrowserAPI.label, Val(name)) catch; "" end
    becomes(name, expected) = timedwait(() -> label(name) == expected, 20) === :ok
    workspace = DBCore.open_workspace(FreshProject())
    try
        # The project has no folder `mods` yet.
        save("first.jl", code("FreshFirst", "one"))
        @test becomes(:FreshFirst, "one") && workspace.modules["first.jl"]
        # A file with an error loads once it is repaired.
        save("second.jl", replace(code("FreshSecond", "early"), "end\n" => "error(\"not yet\")\nend\n"))
        sleep(2)
        @test !workspace.modules["second.jl"] && (label(:FreshFirst), label(:FreshSecond)) == ("one", "")
        save("second.jl", code("FreshSecond", "two"))
        @test becomes(:FreshSecond, "two") && workspace.modules["second.jl"]
        # Later saves count too, and a module that the user switched off stays off.
        save("second.jl", code("FreshSecond", "three"))
        @test becomes(:FreshSecond, "three")
        workspace.modules["first.jl"] = false
        save("third.jl", code("FreshThird", "four"))
        @test becomes(:FreshThird, "four") && label(:FreshFirst) == ""
    finally
        DBCore.close_workspace!(workspace)
    end
end

@testitem "views: a view of a type in `mods` keeps its values after an edit of its struct, and in the next session" setup=[ViewTests] begin
    folder = mktempdir()
    struct ScaleProject <: DataBrowserAPI.AbstractProject end
    DataBrowserAPI.sources(::ScaleProject) = []
    DataBrowserAPI.project_folder(::ScaleProject) = folder
    save(fields, result) = write(joinpath(mkpath(joinpath(folder, "mods")), "scale.jl"), """
        module Scale
        import DataBrowserAPI
        Base.@kwdef struct ScaleView <: DataBrowserAPI.AbstractView
            $fields
        end
        DataBrowserAPI.output(view::ScaleView) = $result
        end
        """)
    save("factor::Int = 1", "view.factor")
    workspace = DBCore.open_workspace(ScaleProject())
    shows(value) = timedwait(() -> try workspace["views/scale/output"] == value catch; false end, 20) === :ok
    try
        Base.invokelatest(() -> workspace.views["scale"] = Main.Scale.ScaleView())
        workspace["views/scale/state/factor"] = 3
        @test shows(3)
        save("factor::Int = 1; offset::Int = 10", "view.factor + view.offset")
        @test shows(13)
        # The first struct again: its views print as they did before the edit.
        save("factor::Int = 1", "view.factor")
        @test shows(3)
    finally
        DBCore.close_workspace!(workspace)
    end
    workspace = DBCore.open_workspace(ScaleProject())
    try
        @test shows(3)
    finally
        DBCore.close_workspace!(workspace)
    end
end

@testitem "views: each project has the modules of its own mods, only while it is open" setup=[ViewTests] begin
    struct ToolsProject <: DataBrowserAPI.AbstractProject
        folder::String
    end
    DataBrowserAPI.sources(::ToolsProject) = []
    DataBrowserAPI.project_folder(project::ToolsProject) = project.folder
    # Both projects have a file `mods/tools.jl`, which adds a method to `label`.
    projects = map(("One", "Two")) do name
        folder = mktempdir()
        write(joinpath(mkpath(joinpath(folder, "mods")), "tools.jl"), """
            module Tools$name
            import DataBrowserAPI
            DataBrowserAPI.label(::Val{:$name}) = "$name"
            end
            """)
        ToolsProject(folder)
    end
    labels() = [name for name in (:One, :Two) if Base.invokelatest(hasmethod, DataBrowserAPI.label, Tuple{Val{name}})]
    for (project, name) in zip((projects..., projects[1]), (:One, :Two, :One))
        workspace = DBCore.open_workspace(project)
        try
            @test workspace.modules["tools.jl"] && labels() == [name]
        finally
            DBCore.close_workspace!(workspace)
        end
        @test labels() == []
    end
end

@testitem "views: a chain of views, each with its own code" setup=[ViewTests] begin
    workspace = DBCore.open_workspace(WafersProject())
    try
        DBCore.wait_workspace_idle!(workspace; timeout=20)
        workspace.views["table"] = DBCore.MetadataTable()
        add_lots!(workspace)
        workspace.views["data"] = DBCore.SmartView()
        workspace["views/data/input/items"] = "views/lots/output"
        workspace["views/table/state/selection"] = ["w1"]
        @test timedwait(() -> read(workspace, "views/lots/output").output == (; lot=["Lw1"]), 20) === :ok
        @test read(workspace, "views").table.follows[3] == Dict("items" => "views/lots/output")

        # A data view that follows the output of another view shows that value, as one entry.
        listed = read(workspace, "views/data/output").output
        @test listed.total == 1 && [entry.id for entry in listed.items] == ["value"]
        @test read(workspace, "views/data/output/value/lot").values == ["Lw1"]
        @test DBCore.items(workspace, DBCore.input(DBCore.current_view(workspace, "data"), :items)) == String[]

        # A change at the start of the chain reaches its end: each view after it gets a new revision.
        revisions = Channel{Int}(Inf)
        DBCore.subscribe(revision -> put!(revisions, revision), workspace, "views/data/output")
        first = take!(revisions)
        workspace["views/table/state/selection"] = ["w1", "w2"]
        @test take!(revisions) > first
        @test read(workspace, "views/data/output/value/lot").values == ["Lw1", "Lw2"]

        # A view cannot follow its own output, directly or through other views.
        @test_throws ArgumentError workspace["views/data/input/items"] = "views/data/output"
        @test_throws ArgumentError workspace["views/lots/input/picked"] = "views/data/output"
        @test read(workspace, "views/data/output/value/lot").values == ["Lw1", "Lw2"]

        # While the input changes more often than the code of a view takes to run, results arrive,
        # and the last one follows the last change.
        add_slow_count!(workspace)
        counts = Channel{Any}(Inf)
        DBCore.subscribe(workspace, "views/slow/output") do _
            put!(counts, read(workspace, "views/slow/output").output.count)
        end
        take!(counts)
        for n in 1:40
            workspace["views/table/state/selection"] = fill("w1", n)
            sleep(0.05)
        end
        @test isready(counts)
        @test timedwait(() -> read(workspace, "views/slow/output").output == (; count=[40]), 20) === :ok

        # A change of the code of a view computes its output again.
        @eval ViewTests lots(wafers, picked) = (; lot=["lot " * DataBrowserAPI.metadata(w)[:lot] for w in wafers if DataBrowserAPI.id(w) in picked])
        Base.invokelatest(DBCore.check_code!, workspace)
        DBCore.wait_workspace_idle!(workspace; timeout=20)
        @test timedwait(() -> read(workspace, "views/lots/output").output == (; lot=["lot Lw1"]), 20) === :ok
    finally
        DBCore.close_workspace!(workspace)
        rm(joinpath(FOLDER, "databrowser.toml"))
    end
end

@testitem "views: a view that is stopped keeps its result until the message Run" setup=[ViewTests] begin
    mode(workspace) = read(workspace, "views/lots/run").mode
    state(workspace) = read(workspace, "views/lots/run").state
    is(workspace, expected) = timedwait(() -> state(workspace) == expected, 30) === :ok
    shown(view) = DBCore.output(view).lot
    ## Another test may have defined the code of the view.
    @eval ViewTests lots(wafers, picked) = (; lot=["L" * id(w) for w in wafers if id(w) in picked])
    workspace = DBCore.open_workspace(WafersProject())
    try
        DBCore.wait_workspace_idle!(workspace)
        workspace.views["table"] = DBCore.MetadataTable()
        table = workspace.views["table"]
        add_lots!(workspace)
        view = workspace.views["lots"]
        @test mode(workspace) == "continuous" && [found.type for found in DBCore.messages(view)] == [DBCore.Run, DBCore.Start, DBCore.Stop] && isempty(DBCore.messages(table))
        workspace["views/table/state/selection"] = ["w1"]
        @test shown(view) == ["Lw1"]

        DBCore.send(view, DBCore.Stop())
        @test timedwait(() -> shown(view) == ["Lw1"] && state(workspace) == "current", 30) === :ok
        workspace["views/table/state/selection"] = ["w1", "w2"]
        @test is(workspace, "behind")
        @test shown(view) == ["Lw1"]
        ## The earlier items again: the result is that of the present items.
        workspace["views/table/state/selection"] = ["w1"]
        @test is(workspace, "current")
        ## New code.
        @eval ViewTests lots(wafers, picked) = (; lot=["new"])
        @test is(workspace, "behind")
        @test shown(view) == ["Lw1"]
        wait(DBCore.send(view, DBCore.Run()))
        @test shown(view) == ["new"]
        @test is(workspace, "current")
        @test_throws ErrorException DBCore.send(table, DBCore.Run())

        ## The code changes right after the stop, before anything reads the view again.
        DBCore.send(view, DBCore.Start())
        @test shown(view) == ["new"]
        DBCore.send(view, DBCore.Stop())
        @eval ViewTests lots(wafers, picked) = (; lot=["newer"])
        @test is(workspace, "behind") && shown(view) == ["new"]

        ## A stopped view comes back as stopped, and so does its copy. A view of another type starts in the continuous run.
        saved = read(workspace, "views/lots").view
        delete!(workspace.views, "lots")
        workspace.views["lots"] = saved
        view = workspace.views["lots"]
        @test mode(workspace) == "single" && shown(view) == ["newer"]
        workspace.views["copy"] = view
        @test read(workspace, "views/copy/run").mode == "single"
        workspace.views["copy"] = SlowCount()
        @test read(workspace, "views/copy/run").mode == "continuous"
        delete!(workspace.views, "copy")
    finally
        DBCore.close_workspace!(workspace)
    end
    ## The next session has the mode, and a first result.
    workspace = DBCore.open_workspace(WafersProject())
    try
        DBCore.wait_workspace_idle!(workspace)
        view = workspace.views["lots"]
        @test mode(workspace) == "single"
        @test shown(view) == ["newer"]
        DBCore.send(view, DBCore.Start())
        workspace["views/table/state/selection"] = ["w1", "w2"]
        @eval ViewTests lots(wafers, picked) = (; lot=[picked...])
        @test timedwait(() -> shown(view) == ["w1", "w2"], 30) === :ok
    finally
        DBCore.close_workspace!(workspace)
        rm(joinpath(FOLDER, "databrowser.toml"))
    end
end

@testitem "views: an edit of the code of a view reaches a window that shows it" setup=[ViewTests] begin
    using DataBrowserCore: subscribe
    @eval ViewTests lots(wafers, picked) = (; lot=["before"])
    workspace = DBCore.open_workspace(WafersProject())
    try
        DBCore.wait_workspace_idle!(workspace)
        workspace.views["table"] = DBCore.MetadataTable()
        add_lots!(workspace)
        view = workspace.views["lots"]
        shown = Channel{Vector{String}}(Inf)
        window = subscribe(_ -> put!(shown, DBCore.output(view).lot), workspace, "views/lots/output")
        @test take!(shown) == ["before"]
        @eval ViewTests lots(wafers, picked) = (; lot=["after"])
        @test take!(shown) == ["after"]
        close(window)
    finally
        DBCore.close_workspace!(workspace)
        rm(joinpath(FOLDER, "databrowser.toml"))
    end
end

@testitem "views: a view that leaves during reads of its output" setup=[ViewTests] begin
    workspace = DBCore.open_workspace(WafersProject())
    try
        DBCore.wait_workspace_idle!(workspace; timeout=20)
        workspace.views["table"] = DBCore.MetadataTable()
        # The catalog of the project still has the selection of the test above.
        workspace["views/table/state/selection"] = String[]
        add_slow_count!(workspace)
        reads = [Threads.@spawn read(workspace, "views/slow/output") for _ in 1:4]
        sleep(0.1)
        delete!(workspace.views, "slow")
        # Each read ends, with the output or an error, and the workspace goes on with other work.
        @test timedwait(() -> all(istaskdone, reads), 20) === :ok
        DBCore.wait_workspace_idle!(workspace; timeout=20)
        add_slow_count!(workspace)
        @test read(workspace, "views/slow/output").output == (; count=[0])
    finally
        DBCore.close_workspace!(workspace)
        rm(joinpath(FOLDER, "databrowser.toml"))
    end
end

@testitem "views: every selected item shows its data, however many the user selects" setup=[ViewTests] begin
    workspace = DBCore.open_workspace(ManyWafersProject())
    try
        DBCore.wait_workspace_idle!(workspace; timeout=20)
        wafers = ["w$n" for n in 1:24]
        workspace.views["tree"] = DBCore.TreeView()
        workspace.views["data"] = DBCore.SmartView()
        workspace["views/data/input/items"] = "views/tree/output/selection"
        workspace["views/data/state/range"] = 1:24
        # A client follows the data of each selected item. At each of its frames it reads the data of the
        # items with a new revision, and waits for the next revision of an item while the reply says that a
        # later value is on its way.
        workspace["views/tree/state/selection"] = wafers
        changed, shown = Channel{String}(Inf), Set{String}()
        subscriptions = map(wafers) do x
            put!(changed, x)
            DBCore.subscribe(_ -> put!(changed, x), workspace, "views/data/output/$x")
        end
        client = Threads.@spawn while length(shown) < length(wafers)
            sleep(0.05)
            for x in [take!(changed) for _ in 1:Base.n_avail(changed)]
                read(workspace, "views/data/output/$x").working || push!(shown, x)
            end
        end
        @test timedwait(() -> istaskdone(client), 20) === :ok
        # The data stays there to read for as long as the client follows it, and leaves the memory afterwards.
        @test !any(read(workspace, "views/data/output/$x").working for x in wafers)
        foreach(close, subscriptions)
        @test timedwait(() -> isempty(workspace.view_table.loaded), 20) === :ok
    finally
        DBCore.close_workspace!(workspace)
        rm(joinpath(FOLDER, "databrowser.toml"))
    end
end

@testitem "views: the work by type, and the errors" setup=[ViewTests] begin
    workspace = DBCore.open_workspace(FlakyProject())
    try
        DBCore.wait_workspace_idle!(workspace; timeout=20)
        # One row for each type that a computation takes: the source, its files and their items.
        types = read(workspace, "types").table
        rows = Dict(zip(types.type, zip(types.read, types.reads, types.processed, types.processes, types.failed, types.jobs)))
        # A type shows with the path of its module from `Main`.
        @test rows == Dict(chopprefix(string(ViewTests.WafersSource), "Main.") => (1, 1, 0, 0, 0, 1), chopprefix(string(ViewTests.WaferFile), "Main.") => (2, 2, 0, 0, 0, 2),
            "Wafer" => (0, 0, 2, 2, 1, 2))

        errors = read(workspace, "errors"; range=1:1, columns=["id", "call", "summary"])
        @test errors.total == 1
        @test errors.table.id == ["w2"]
        @test errors.table.call == ["process"]
        @test occursin("w2 cracked", only(errors.table.summary))
    finally
        DBCore.close_workspace!(workspace)
    end
end

@testitem "views: a workspace that opens again has its views and their values" setup=[ViewTests] begin
    workspace = DBCore.open_workspace(WafersProject())
    try
        workspace.views["table"] = DBCore.MetadataTable()
        workspace["views/table/input/items"] = "items/w2"
        workspace["views/table/state/selection"] = ["w1"]
        workspace["views/table/state/range"] = 120:219
        add_lots!(workspace; wafers=["items/w1"])
        DBCore.describe_view!(workspace, :metadata, [:widths => Dict{String,Any}(), :hidden => ["id", "readiness"]])
        workspace["views/table/state/widths"] = Dict("lot" => 200)
        # Each client has its own layout, which has a revision for each write.
        told = Channel{Int}(Inf)
        DBCore.subscribe(revision -> put!(told, revision), workspace, "clients/DataBrowserLive/layout")
        first = take!(told)
        @test read(workspace, "clients/DataBrowserLive/layout").value === missing
        workspace["clients/DataBrowserLive/layout"] = Dict("split" => "row", "windows" => ["table", nothing])
        @test take!(told) > first
        workspace["clients/terminal/layout"] = "one window"
        workspace["clients/terminal/colors"] = ["red", "blue"]
    finally
        DBCore.close_workspace!(workspace)
    end
    workspace = DBCore.open_workspace(WafersProject())
    try
        # The client that connects declares the states of its renderer again.
        DBCore.describe_view!(workspace, :metadata, [:widths => Dict{String,Any}(), :hidden => ["id", "readiness"]])
        views = read(workspace, "views").table
        @test views.id == ["table", "lots"]
        @test views.inputs[1]["items"] == "views/table/input/items"
        @test read(workspace, "views/table/output/selection").values == ["w1"]
        @test read(workspace, "views/table/state/range").values == 120:219
        @test only(read(workspace, "views/table/state/widths").fields) == (name="lot", kind=:scalar, summary="Int64", value=200)
        @test read(workspace, "views/table/state/hidden").values == ["id", "readiness"]
        # TOML has no null, so the layout comes back without it.
        @test JSON.parse(read(workspace, "clients/DataBrowserLive/layout").text) == Dict("split" => "row", "windows" => ["table"])
        @test JSON.parse(read(workspace, "clients/terminal/layout").text) == "one window"
        @test JSON.parse(read(workspace, "clients/terminal/colors").text) == ["red", "blue"]
        # A view assigned again has its own values.
        workspace.views["table"] = DBCore.MetadataTable(; range=1:50)
        @test read(workspace, "views/table/state/range").values == 1:50
        @test isempty(read(workspace, "views/table/output/selection").values)
    finally
        DBCore.close_workspace!(workspace)
        Base.set_active_project(ENVIRONMENT)
    end
end

@testitem "views: an assigned view selects its own items, and the selection of the user stays when a script assigns only a missing view" setup=[ViewTests] begin
    using DataBrowserAPI: Selection, members
    selected(workspace) = members(workspace["views/table/output/selection"])
    function add_table!()
        workspace.views["table"] = DBCore.MetadataTable()
        workspace["views/table/state/selection"] = ["w1"]
    end
    workspace = DBCore.open_workspace(WafersProject())
    try
        DBCore.wait_workspace_idle!(workspace; timeout=20)
        add_table!()
        @test selected(workspace) == ["w1"]
        workspace["views/table/state/selection"] = ["w2"]
        haskey(workspace.views, "table") || add_table!()
        @test selected(workspace) == ["w2"]
    finally
        DBCore.close_workspace!(workspace)
    end
    workspace = DBCore.open_workspace(WafersProject())
    try
        haskey(workspace.views, "table") || add_table!()
        @test selected(workspace) == ["w2"]
        add_table!()
        @test selected(workspace) == ["w1"]
    finally
        DBCore.close_workspace!(workspace)
        rm(joinpath(FOLDER, "databrowser.toml"))
    end
end

@testitem "views: the workspace gives the selection of a view at its address, also before the first selection" setup=[ViewTests] begin
    using DataBrowserAPI: Address, id, members
    workspace = DBCore.open_workspace(WafersProject())
    try
        DBCore.wait_workspace_idle!(workspace; timeout=20)
        workspace.views["whole"] = DBCore.MetadataTable()
        table = workspace.views["whole"]
        workspace.views["parts"] = DBCore.SmartView()
        workspace.views["other"] = DBCore.MetadataTable()
        workspace["views/other/state/selection"] = Address("views/whole/state/selection")
        at(view) = workspace["views/$view/output/selection"]
        @test isempty(members(at("whole"))) && isempty(members(at("parts")))
        @test haskey(workspace, "views/whole/output/selection") && !haskey(workspace, "views/none/output/selection")
        workspace["views/whole/state/selection"] = ["w1"]
        @test members(at("whole")) == members(at("other")) == ["w1"]
        @test !haskey(workspace.items, "views/whole/output/selection") && !any(startswith("views/"), keys(workspace.items))
        workspace["views/parts/state/selection"] = [view(workspace.items["w1"], 1:1)]
        @test parent(only(workspace.items[members(at("parts"))])) == "w1"
        ## A client clears the selected parts with an object without items.
        workspace["views/parts/state/selection"] = Dict{String,Any}()
        @test isempty(members(at("parts")))
    finally
        DBCore.close_workspace!(workspace)
        rm(joinpath(FOLDER, "databrowser.toml"); force=true)
    end
end

@testitem "views: the selection has the name `selection`, which no other part of the output takes" setup=[ViewTests] begin
    using DataBrowserAPI: AbstractView
    struct Renamed <: AbstractView
        selection::Vector{String}
    end
    struct Doubled <: AbstractView end
    DataBrowserAPI.output(::Doubled) = (; selection=1)
    workspace = DBCore.open_workspace(WafersProject())
    try
        @test_throws ArgumentError workspace.views["renamed"] = Renamed(String[])
        workspace.views["doubled"] = Doubled()
        doubled = workspace.views["doubled"]
        @test_throws ErrorException DataBrowserAPI.output(doubled)
    finally
        DBCore.close_workspace!(workspace)
        rm(joinpath(FOLDER, "databrowser.toml"); force=true)
    end
end

@testitem "views: the list of view types holds types that share one method of `kind`" setup=[ViewTests] begin
    workspace = DBCore.open_workspace(NotesProject(mktempdir()))
    try
        types = read(workspace, "viewtypes").table
        kinds = Dict(last(split(type, '.')) => kind for (type, kind) in zip(types.type, types.kind))
        @test get.(Ref(kinds), ["Bars", "Lines", "Dots", "Rings"], "") == ["chart", "chart", "marks", "marks"]
    finally
        DBCore.close_workspace!(workspace)
    end
end

@testitem "views: a view type that a client describes" setup=[ViewTests] begin
    folder = mktempdir()
    workspace = DBCore.open_workspace(NotesProject(folder))
    try
        # A client describes the type, the list of view types shows it, and a view of it keeps its
        # states as a view of a Julia type does.
        DBCore.describe_view!(workspace, "Typst", :Typst, [:file => "", :zoom => 1.0])
        types = read(workspace, "viewtypes").table
        @test "Typst" in types.type && types.kind[findfirst(==("Typst"), types.type)] == "Typst"
        workspace.views["paper"] = DBCore.default_view(workspace, "Typst")
        listed = read(workspace, "views").table
        @test listed.kind == ["Typst"] && listed.label == ["Typst"]
        @test issubset(["file" => "views/paper/state/file", "zoom" => "views/paper/state/zoom"], listed.state[1])
        @test read(workspace, "views/paper/state/file").text == ""
        workspace["views/paper/state/file"] = "paper.typ"
        @test read(workspace, "views/paper/state/file").text == "paper.typ"
        # A new description keeps the value of a state whose starting value stays the same, and
        # gives the new state its starting value.
        DBCore.describe_view!(workspace, "Typst", :Typst, [:file => "", :zoom => 2.0, :page => 1])
        @test read(workspace, "views/paper/state/file").text == "paper.typ"
        @test read(workspace, "views/paper/state/zoom").value == 2.0
        @test read(workspace, "views/paper/state/page").value == 1
    finally
        DBCore.close_workspace!(workspace)
    end
    # The view stays in the file, and comes back with its values once the type is described again.
    workspace = DBCore.open_workspace(NotesProject(folder))
    try
        @test isempty(read(workspace, "views").table.id)
        DBCore.describe_view!(workspace, "Typst", :Typst, [:file => "", :zoom => 2.0, :page => 1])
        @test read(workspace, "views").table.id == ["paper"]
        @test read(workspace, "views/paper/state/file").text == "paper.typ"
    finally
        DBCore.close_workspace!(workspace)
        Base.set_active_project(ENVIRONMENT)
    end
end

@testitem "views: a dictionary with a field `type` comes back after reopening" setup=[ViewTests] begin
    project = NotesProject(mktempdir())
    shapes = [Dict{String,Any}("type" => "circle", "radius" => 2.5), Dict{String,Any}("type" => "square", "radius" => 4.0)]
    workspace = DBCore.open_workspace(project)
    workspace.views["drawing"] = Drawing(; marks=[Mark(2.0)])
    workspace["views/drawing/state/shapes"] = shapes
    DBCore.close_workspace!(workspace)

    workspace = DBCore.open_workspace(project)
    try
        table = read(workspace, "views/drawing/state/shapes").table
        @test table.type == ["circle", "square"] && table.radius == [2.5, 4.0]
        @test workspace["views/drawing/state/marks"] == [Mark(2.0)]
    finally
        DBCore.close_workspace!(workspace)
    end

    # A state with a type that was renamed takes its default, with a warning that names the type.
    file = joinpath(workspace.folder, "databrowser.toml")
    write(file, replace(read(file, String), "Mark\"" => "OldMark\""))
    logs, workspace = Test.collect_test_logs(() -> DBCore.open_workspace(project))
    try
        @test any(log -> occursin("OldMark", string(log.kwargs)), logs)
        @test isempty(workspace["views/drawing/state/marks"])
    finally
        DBCore.close_workspace!(workspace)
    end
end
