@testsetup module SavedCodeTests

using Test, Revise, DataBrowserCore, DataBrowserRecipes
import DataBrowserAPI as API

struct Source <: API.AbstractDataSource end
struct SourceItem <: API.AbstractDataSourceItem end
API.id(::Source) = "saved code"
API.id(::SourceItem) = "sample"
API.label(source::Union{Source,SourceItem}) = API.id(source)
API.watch_source(::Source, on_change; cancel_token) = on_change(API.SourceChanges([SourceItem()]; complete=true))
API.fingerprint(::SourceItem) = 1

export API, Revise, Source, SourceItem, define_project, register_item!

end

@testitem "saved process edits update registered results while the REPL is idle" setup=[SavedCodeTests] begin
    mktempdir() do root
        path = joinpath(root, "process.jl")
        write(path, "saved_process(data) = (x=data.x .* 2,)\n")
        Revise.includet(@__MODULE__, path)
        project = define_project("saved code"; sources=[Source()], config=API.ProjectConfig(save=false))
        register_item!(project, :sample;
            detect = _ -> true,
            read = _ -> (x=[2],),
            process = (data, _) -> saved_process(data),
            analyze = (data, _) -> Dict(:total => sum(data.x)),
            eager = true,
        )
        workspace = open_workspace(project)
        try
            wait_workspace_idle!(workspace; timeout=20)
            ids = setdiff(sort!(keys(workspace.items)), ["saved code"])
            @test length(ids) == 1
            @test API.data(only(workspace.items[ids])).x == [4]
            @test workspace[item_address(only(ids)) * "/metadata"][:total] == 4

            # No revise(), check_code!(), include(), or REPL evaluation after the save:
            # only the workspace's watcher can load the edit and invalidate the results.
            write(path, "saved_process(data) = data\n")
            updated() =
                API.data(only(workspace.items[ids])).x == [2] &&
                    workspace[item_address(only(ids)) * "/metadata"][:total] == 2
            @test timedwait(updated, 20) === :ok
            @test isempty(workspace.errors)
        finally
            close_workspace!(workspace)
        end
    end
end

@testitem "a code view shows the code of the view that it follows, also after an edit of the file" setup=[SavedCodeTests] begin
    import DataBrowserCore as DBCore
    root = mktempdir()
    path = joinpath(root, "halves.jl")
    code = """
        # What a `Halves` shows.
        function API.output(view::Halves)
            half = view.x / 2
            return (; half)
        end"""
    write(path, "struct Halves <: API.AbstractView\n    x::Int\nend\nAPI.kind(::Type{Halves}) = :halves\n\n$code\n")
    Revise.includet(@__MODULE__, path)
    workspace = open_workspace(define_project("code of a view"; sources=[], config=API.ProjectConfig(save=false)))
    try
        workspace.views["halves"] = Halves(4)
        workspace.views["tree"] = DBCore.TreeView()
        workspace.views["code"] = DBCore.CodeView()
        workspace["views/code/input/code"] = "views/halves/code"
        shown = Channel{Any}(Inf)
        DBCore.subscribe(_ -> put!(shown, read(workspace, "views/code/output").output.pieces), workspace, "views/code/output")
        # The next output that `is_new` accepts.
        next(is_new) = timedwait(() -> isready(shown) && is_new(take!(shown)), 20; pollint=0.02)
        # An edit removes the method before it defines the new one, so an output in between has no piece.
        next_piece(is_new) = next(pieces -> length(pieces) == 1 && is_new(only(pieces)))
        method = code[findfirst("function", code)[1]:end]
        @test next_piece(piece -> piece.text == method && piece.line == 7) === :ok
        # An edit that changes the method, and a comment that only moves it.
        write(path, replace(read(path, String), "/ 2" => "/ 2.0"))
        @test next_piece(piece -> occursin("view.x / 2.0", piece.text)) === :ok
        write(path, "# A comment.\n" * read(path, String))
        @test next_piece(piece -> piece.line == 8 && startswith(piece.text, "function")) === :ok
        # A tree comes with DataBrowser, so it shows no code of the project.
        workspace["views/code/input/code"] = "views/tree/code"
        @test next(isempty) === :ok
        # A view of a mod without Julia code shows the file of the mod.
        mod = "export default { view: 'Clock', state: {}, render() {} }"
        workspace["files/mods/clock.js"] = mod
        DBCore.describe_view!(workspace, "Clock", :Clock, Pair{Symbol,Any}[]; file="mods/clock.js")
        workspace.views["clock"] = DBCore.default_view(workspace, "Clock")
        workspace["views/code/input/code"] = "views/clock/code"
        @test next(pieces -> [(piece.file, piece.text) for piece in pieces] == [("mods/clock.js", mod)]) === :ok
    finally
        close_workspace!(workspace)
    end
end

@testitem "the code view gives the value of each variable, for the items that it runs on" setup=[SavedCodeTests] begin
    import DataBrowserCore as DBCore
    path = joinpath(mktempdir(), "lengths.jl")
    write(path, """
        struct Lengths <: API.AbstractView end
        API.kind(::Type{Lengths}) = :lengths
        double(x) = 2x

        function API.output(workspace::DBCore.Workspace, items::API.ViewInput, view::Lengths; unit=1)
            lengths = [length(id) for id in DBCore.items(workspace, items)]
            for (place, σ) in enumerate(lengths)
                last = σ * unit
            end
            (; total) = (total=double(sum(lengths)),)
            total > 100 && error("too long")
            half = total / 2
            add(x) = total += x
            return (; total, half)
        end""")
    Revise.includet(@__MODULE__, path)
    workspace = open_workspace(define_project("variables"; sources=[], config=API.ProjectConfig(save=false)))
    try
        workspace.views["lengths"] = Lengths()
        workspace["views/lengths/input/items"] = ["items/abc", "items/abcde"]
        workspace.views["code"] = DBCore.CodeView()
        workspace["views/code/input/code"] = "views/lengths/code"
        view = workspace.views["code"]
        piece = only(read(workspace, "views/code/output").output.pieces)
        # Each variable of the function once, where it first gets a value. `x` and `id` are of other functions.
        letters = collect(piece.text)
        @test [join(letters[first:last]) for (first, last, _) in piece.variables] ==
            ["workspace", "items", "view", "unit", "lengths", "place", "σ", "last", "total", "half"]
        paths = Dict(join(letters[first:last]) => path for (first, last, path) in piece.variables)
        value(name) = API.output(view).variables[1][name]
        @test value("lengths") == [3, 5] && value("unit") == 1 && value("total") == 16 && value("half") == 8.0
        # A loop leaves the values of its last pass.
        @test value("last") == value("σ") == 5

        # A variable shows in the code as in any other view.
        workspace.views["data"] = DBCore.SmartView()
        workspace["views/data/input/items"] = "views/code/output/variables/" * paths["lengths"]
        workspace["views/code/state/views/" * API.escape_word(paths["lengths"])] = DBCore.SmartView()
        inside = "views/code/output/shown/" * API.escape_word(paths["lengths"])
        @test read(workspace, inside).values == read(workspace, "views/data/output/value").values == [3, 5]
        workspace["views/code/state/views/" * API.escape_word(paths["lengths"]) * "/views/Vector{Int64}"] = DBCore.TextView()
        @test endswith(read(workspace, inside).shown.view, "TextView")
        workspace["views/code/state/views/" * API.escape_word(paths["lengths"])] = nothing
        @test isempty(DBCore.current_view(workspace, "code").view.views)

        # The code runs again for other items, and after an edit of a function that it calls.
        seen(name, expected) = timedwait(() -> isequal(try value(name) catch end, expected), 20; pollint=0.02)
        workspace["views/code/input/items"] = ["items/abcd"]
        @test seen("lengths", [4]) === :ok && seen("total", 8) === :ok
        @test API.output(workspace.views["lengths"]).total == 16
        write(path, replace(read(path, String), "double(x) = 2x" => "double(x) = 3x"))
        @test seen("total", 12) === :ok

        # The values can be there before the workspace has compared the code of the views, and an edit starts one more run then.
        DBCore.check_outputs!(workspace)

        # A new function that the code does not call starts no run.
        runs() = objectid(API.output(view).variables[1])
        before = runs()
        Core.eval(@__MODULE__, :(unrelated(x) = x))
        DBCore.wait_workspace_idle!(workspace)
        @test runs() == before

        # When the function fails, the variables before the failure have their values, and the others say why.
        workspace["views/code/input/items"] = ["items/" * "a"^50]
        @test seen("total", 150) === :ok
        @test occursin("too long", read(workspace, "views/code/output/variables/" * paths["half"]).message)
    finally
        close_workspace!(workspace)
    end
end

@testitem "a file in the code view gives the values of `process` for the selected item" setup=[SavedCodeTests] begin
    import DataBrowserCore as DBCore
    root = mktempdir()
    path = joinpath(root, "readings.jl")
    code = """
        const RUNS = Threads.Atomic{Int}(0)
        struct Reading <: API.AbstractDataItem
            name::String
            version::Int
        end
        API.id(reading::Reading) = reading.name
        API.data(reading::Reading) = reading.version
        largest(numbers) = (found = maximum(numbers); found)
        function API.process(::Readings, reading::Reading)
            reading.version == 2 && return reading
            Threads.atomic_add!(RUNS, 1)
            numbers = [length(reading.name), 1]
            top = largest(numbers)
            startswith(reading.name, "broken") && error("no signal")
            total = sum(numbers)
            return Reading(reading.name, 2)
        end
        API.read(::Readings, ::ReadingSource, item::ReadingFile) = Reading(item.name, 1)
        """
    write(path, code)
    struct Readings <: API.AbstractProject end
    struct ReadingSource <: API.AbstractDataSource end
    struct ReadingFile <: API.AbstractDataSourceItem
        name::String
    end
    API.id(::ReadingSource) = "readings"
    API.id(file::ReadingFile) = "file " * file.name
    API.label(x::Union{ReadingSource,ReadingFile}) = API.id(x)
    API.fingerprint(::ReadingFile) = 1
    API.watch_source(::ReadingSource, on_change; cancel_token) = on_change(API.SourceChanges(ReadingFile.(["abc", "abcdef", "broken one"]); complete=true))
    API.sources(::Readings) = [ReadingSource()]
    API.project_folder(::Readings) = root
    Revise.includet(@__MODULE__, path)
    workspace = open_workspace(Readings())
    try
        DBCore.wait_workspace_idle!(workspace; timeout=30)
        workspace.views["table"] = DBCore.MetadataTable()
        workspace["views/table/state/selection"] = ["abc"]
        workspace.views["code"] = DBCore.CodeView()
        workspace["views/code/input/code"] = "files/readings.jl"
        workspace["views/code/input/items"] = "views/table/output/selection"
        view = workspace.views["code"]
        value(name, f="process") = API.output(view).variables[f][name]
        seen(expected, name...) = timedwait(() -> isequal(try value(name...) catch end, expected), 20; pollint=0.02) === :ok
        @test value("numbers") == [3, 1] && value("total") == 4
        # A function that `process` calls.
        @test value("found", "largest") == 3
        workspace["views/table/state/selection"] = ["abcdef"]
        @test seen(7, "total")
        @test value("found", "largest") == 6
        # An item that failed shows what led to the error.
        workspace["views/table/state/selection"] = ["broken one"]
        @test seen(10, "top") && occursin("no signal", value("total").message)

        # In the mode single, an item that has no values yet waits for `Run`.
        DBCore.send(view, DBCore.Stop())
        workspace["views/table/state/selection"] = ["abc"]
        @test timedwait(() -> value("total") === DBCore.WAITS, 20; pollint=0.02) === :ok
        @test read(workspace, "views/code/run").state == "behind"
        wait(DBCore.send(view, DBCore.Run()))
        @test value("total") == 4 && read(workspace, "views/code/run").state == "current"

        # After an edit, `process` runs for the item anyway, and that run gives the values.
        DBCore.send(view, DBCore.Start())
        before = RUNS[]
        write(path, replace(code, "total = sum(numbers)" => "total = 10sum(numbers)"))
        @test seen(40, "total")
        @test RUNS[] == before + 1
        # The functions are as before once no code view shows their values.
        delete!(workspace.views, "code")
        @test timedwait(() -> isempty(DBCore.recorders_in_use()), 20) === :ok
    finally
        close_workspace!(workspace)
    end
end

@testitem "a constant in the code: the user tries values, saves one, and edits the file elsewhere" setup=[SavedCodeTests] begin
    import DataBrowserCore as DBCore
    root = mktempdir()
    path = joinpath(root, "scaled.jl")
    code = """
        # µ takes two bytes.
        API.output(view::Scaled) = shifted(view.x) * 2
        function shifted(x; offset=10)
            return x + offset
        end
        """
    write(path, code)
    mod = Module(:Constants)
    Core.eval(mod, :(import DataBrowserAPI as API; import DataBrowserCore as DBCore; struct Scaled <: API.AbstractView; x::Int; end; API.kind(::Type{Scaled}) = :scaled))
    Revise.includet(mod, path)
    ## The number after `offset=` has a view.
    struct OffsetView <: API.AbstractView
        text::String
    end
    DataBrowserCore.as_code(view::OffsetView) = view.text
    DataBrowserCore.code_parts(::Val{:offsets}, text, mod) = [DataBrowserCore.CodePart(length(text, 1, at.offset) + 7, length(text, 1, at.offset) + length(at.match) - 1,
        OffsetView(at[1]); name="offset") for at in eachmatch(r"offset=([\d.]+)", text)]
    ## The files of a project are in its folder.
    struct Constants <: API.AbstractProject end
    API.sources(::Constants) = []
    API.project_folder(::Constants) = root
    workspace = open_workspace(Constants())
    try
        workspace.views["scaled"] = Base.invokelatest(getglobal(mod, :Scaled), 1)
        view = workspace.views["scaled"]
        workspace.views["code"] = DBCore.CodeView()
        workspace["views/code/input/code"] = "files/scaled.jl"
        code_view = workspace.views["code"]
        ## Between the end of an old method and the new one, the output is an error.
        shown() = try API.output(view) catch error; error end
        shows(x) = timedwait(() -> isequal(shown(), x), 20; pollint=0.02) === :ok
        # The place of the constant that `name` gets, in the file, from what the code view shows.
        function change(name, new; trial=false)
            ## After a write, the output comes from the new file a moment later.
            current() = only(API.output(code_view).pieces).version == DBCore.read(workspace, "files/scaled.jl").version
            @test timedwait(current, 20; pollint=0.02) === :ok
            piece = only(API.output(code_view).pieces)
            constant = only(part for part in piece.parts if part.name == name)
            first, last = (constant.first, constant.last) .+ (piece.start - 1)
            return (; piece.version, first, last, new, trial)
        end
        @test shows(22)

        # While the user tries values, the view follows and the file stays. Only the first value defines a method.
        workspace["files/scaled.jl"] = change("offset", "11"; trial=true)
        @test shows(24)
        world = Base.get_world_counter()
        workspace["files/scaled.jl"] = change("offset", "12"; trial=true)
        @test shows(26) && Base.get_world_counter() == world && read(path, String) == code
        # The view of the constant changes it too.
        (; version, first, last) = change("offset", "")
        @test DBCore.change_part!(workspace, "files/scaled.jl", (; version, first, last, state=Dict("text" => "15"), trial=true)).text == "15"
        @test shows(32) && read(path, String) == code
        # Trying the value of the file again brings its output back, as when the mouse leaves a list of choices.
        DBCore.change_part!(workspace, "files/scaled.jl", (; version, first, last, state=Dict("text" => "10"), trial=true))
        @test shows(22) && read(path, String) == code
        # A number of another type.
        workspace["files/scaled.jl"] = change("offset", "0.5"; trial=true)
        @test shows(3.0)

        # The same while the code view shows the value of a variable, for which Julia compiles the function again.
        ages() = Set(method.primary_world for method in DBCore.methods_in(path))
        key = Base.first(split(only(API.output(code_view).pieces).variables[1][3], '/'))
        API.output(code_view).variables[key]
        workspace["files/scaled.jl"] = change("offset", "1.5"; trial=true)
        @test shows(5.0)
        before = ages()
        workspace["files/scaled.jl"] = change("offset", "2.5"; trial=true)
        @test shows(7.0) && ages() == before

        # The last value goes to the file.
        workspace["files/scaled.jl"] = change("offset", "20")
        saved = replace(code, "offset=10" => "offset=20")
        @test shows(42) && read(path, String) == saved
        @test_throws "is no value" workspace["files/scaled.jl"] = change("offset", "7)")

        # An edit elsewhere in the file counts at once, and Julia then runs the code of the file.
        write(path, replace(saved, "* 2" => "* 3"))
        @test shows(63)
        @test timedwait(() -> (@lock DBCore.TUNING DBCore.TUNING[][]) === nothing, 20) === :ok
        write(path, replace(saved, "offset=20" => "offset=30"))
        @test shows(62)
    finally
        close_workspace!(workspace)
    end
end

@testitem "the code of a data view shows the values of its variables, for the first item" setup=[SavedCodeTests] begin
    import DataBrowserCore as DBCore
    path = joinpath(mktempdir(), "doubled.jl")
    write(path, """
        struct Doubled <: API.AbstractView end
        function API.output(value::NamedTuple, view::Doubled)
            twice = 2 .* value.x
            return twice
        end
        API.output(items::AbstractVector{<:API.AbstractDataItem}, view::Doubled) = (API.output(API.data(item), view) for item in items)""")
    Revise.includet(@__MODULE__, path)
    project = define_project("data view"; sources=[Source()], config=API.ProjectConfig(save=false))
    register_item!(project, :sample; detect=_ -> true, read=_ -> (x=[1, 2],))
    workspace = open_workspace(project)
    try
        DBCore.wait_workspace_idle!(workspace; timeout=20)
        item = only(setdiff(keys(workspace.items), ["saved code"]))
        for (id, input) in ("items" => ["items/$item"], "value" => "items/$item")
            workspace.views[id] = Doubled()
            workspace["views/$id/input/items"] = input
            workspace.views["code of $id"] = DBCore.CodeView()
            workspace["views/code of $id/input/code"] = "views/$id/code"
            view = workspace.views["code of $id"]
            @test timedwait(() -> isequal(API.output(view).variables[1]["twice"], [2, 4]), 20; pollint=0.02) === :ok
        end
    finally
        close_workspace!(workspace)
    end
end

@testitem "each assignment in the code shows the value that it gave" setup=[SavedCodeTests] begin
    import DataBrowserCore as DBCore
    path = joinpath(mktempdir(), "steps.jl")
    write(path, """
        struct Steps <: API.AbstractView
            items::API.ViewInput
        end
        API.kind(::Type{Steps}) = :steps

        function API.output(workspace::DBCore.Workspace, view::Steps)
            width = 9
            color = (:gray, 0.5)
            scale = x -> 2x
            view = string("items")
            total = 0
            for x in [2, 3]
                total += scale(x)
            end
            first = last = total + 1
            count = if total > 5
                count = 1
                count + 1
            else
                7
            end
            if (found = findfirst(==(3), [1, 3])) !== nothing
                total = nothing
            else
                total = -1
            end
            steps = 0.0:0.5:2.0
            limits = (; x=(0.0, 8.0), y=[width, count])
            many = collect(1:1000)
            return plot(; color=:red)
        end
        plot(; color) = color""")
    Revise.includet(@__MODULE__, path)
    workspace = open_workspace(define_project("steps"; sources=[], config=API.ProjectConfig(save=false)))
    try
        workspace.views["steps"] = Steps(["items/abc"])
        workspace.views["code"] = DBCore.CodeView()
        workspace["views/code/input/code"] = "views/steps/code"
        view = workspace.views["code"]
        piece = only(API.output(view).pieces)
        letters = collect(piece.text)
        names = [join(letters[first:last]) for (first, last, _) in piece.variables]
        # A value that the code already shows has no mark, unless the variable also gets another one.
        @test isdisjoint(names, ["width", "color", "scale"])
        @test Base.count(==("total"), names) == 4
        # What a click on the `n`th mark of a variable shows on its line.
        function line(name, n=1)
            path = API.escape_word(piece.variables[findall(==(name), names)[n]][3])
            workspace["views/code/state/views/$path"] = DBCore.SmartView()
            return read(workspace, "views/code/output/shown/$path").shown.line
        end
        @test line("view", 2) == "\"items\""
        @test [line("total", 1), line("total", 2), line("total", 3)] == ["0", "10", "nothing"]
        @test startswith(line("total", 4), "No value")
        @test line("first") == line("last") == "11" && line("found") == "2"
        @test line("count", 1) == "2" && line("count", 2) == "1"
        @test line("steps") == "0.0:0.5:2.0"
        @test line("many") === nothing
        # A long list has a small drawing instead, from its least to its greatest value.
        many = read(workspace, "views/code/output/shown/1%2Fmany").shown.sketch
        @test (many.curve, many.low, many.high) == (true, 1, 1000)
        @test line("limits") == "(x = (0.0, 8.0), y = [9, 2])"
        # Small values inside another one show in the same way.
        @test [field.summary for field in read(workspace, "views/code/output/variables/1/limits").fields] == ["(0.0, 8.0)", "[9, 2]"]
        # The name alone stands for the last value.
        @test API.output(view).variables[1]["total"] === nothing
        # A value that the user gave a data view shows in that one.
        steps = API.escape_word(only(path for (name, (_, _, path)) in zip(names, piece.variables) if name == "steps"))
        type = API.escape_word(read(workspace, "views/code/output/shown/$steps").shown.type)
        workspace["views/code/state/views/$steps/views/$type"] = Dict("type" => "DataBrowserCore.StructureView")
        @test (shown = read(workspace, "views/code/output/shown/$steps").shown; shown.line === nothing && endswith(shown.view, "StructureView"))
    finally
        close_workspace!(workspace)
    end
end
