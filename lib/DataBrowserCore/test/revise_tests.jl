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
            ids = setdiff(sort!(DataBrowserCore.items(workspace)), ["saved code"])
            @test length(ids) == 1
            @test API.data(only(workspace[ids])).x == [4]
            @test DataBrowserCore.metadata(workspace, only(ids))[:total] == 4

            # No revise(), check_code!(), include(), or REPL evaluation after the save:
            # only the workspace's watcher can load the edit and invalidate the results.
            write(path, "saved_process(data) = data\n")
            updated() =
                API.data(only(workspace[ids])).x == [2] &&
                    DataBrowserCore.metadata(workspace, only(ids))[:total] == 2
            @test timedwait(updated, 20) === :ok
            @test isempty(workspace_status(workspace).errors)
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
        function API.output(workspace::DBCore.Workspace, view::Halves)
            half = view.x / 2
            return (; half)
        end"""
    write(path, "struct Halves <: API.AbstractView\n    x::Int\nend\nAPI.kind(::Type{Halves}) = :halves\n\n$code\n")
    Revise.includet(@__MODULE__, path)
    workspace = open_workspace(define_project("code of a view"; sources=[], config=API.ProjectConfig(save=false)))
    try
        DBCore.visualize!(workspace, Halves(4); id="halves")
        DBCore.visualize!(workspace, DBCore.TreeView(); id="tree")
        DBCore.visualize!(workspace, DBCore.CodeView(; code="view/halves/code"); id="code")
        shown = Channel{Any}(Inf)
        DBCore.subscribe(_ -> put!(shown, read(workspace, "view/code/output").output.pieces), workspace, "view/code/output")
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
        DBCore.write!(workspace, "view/code/input/code", "view/tree/code")
        @test next(isempty) === :ok
        # A view of a mod without Julia code shows the file of the mod.
        mod = "export default { view: 'Clock', state: {}, render() {} }"
        DBCore.write!(workspace, "file/mods/clock.js", mod)
        DBCore.describe_view!(workspace, "Clock", :Clock, Pair{Symbol,Any}[]; file="mods/clock.js")
        DBCore.visualize!(workspace, DBCore.default_view(workspace, "Clock"); id="clock")
        DBCore.write!(workspace, "view/code/input/code", "view/clock/code")
        @test next(pieces -> [(piece.file, piece.text) for piece in pieces] == [("mods/clock.js", mod)]) === :ok
    finally
        close_workspace!(workspace)
    end
end

@testitem "the code view gives the value of each variable, for the items that it runs on" setup=[SavedCodeTests] begin
    import DataBrowserCore as DBCore
    path = joinpath(mktempdir(), "lengths.jl")
    write(path, """
        struct Lengths <: API.AbstractView
            items::API.ViewInput
        end
        API.kind(::Type{Lengths}) = :lengths
        double(x) = 2x

        function API.output(workspace::DBCore.Workspace, view::Lengths; unit=1)
            lengths = [length(id) for id in DBCore.items(workspace, view.items)]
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
        DBCore.visualize!(workspace, Lengths(["item/abc", "item/abcde"]); id="lengths")
        view = DBCore.visualize!(workspace, DBCore.CodeView(; code="view/lengths/code"); id="code")
        piece = only(read(workspace, "view/code/output").output.pieces)
        # Each variable of the function once, where it first gets a value. `x` and `id` are of other functions.
        letters = collect(piece.text)
        @test [join(letters[first:last]) for (first, last, _) in piece.variables] ==
            ["workspace", "view", "unit", "lengths", "place", "σ", "last", "total", "half"]
        paths = Dict(join(letters[first:last]) => path for (first, last, path) in piece.variables)
        value(name) = API.output(view).variables[1][name]
        @test value("lengths") == [3, 5] && value("unit") == 1 && value("total") == 16 && value("half") == 8.0
        # A loop leaves the values of its last pass.
        @test value("last") == value("σ") == 5

        # A variable shows in the code as in any other view.
        DBCore.visualize!(workspace, DBCore.SmartView(); items="view/code/output/variables/" * paths["lengths"], id="data")
        DBCore.write!(workspace, "view/code/state/views/" * API.escape_word(paths["lengths"]), DBCore.SmartView())
        inside = "view/code/output/shown/" * API.escape_word(paths["lengths"])
        @test read(workspace, inside).values == read(workspace, "view/data/output/value").values == [3, 5]
        DBCore.write!(workspace, "view/code/state/views/" * API.escape_word(paths["lengths"]) * "/views/Vector{Int64}", DBCore.TextView())
        @test endswith(read(workspace, inside).shown.view, "TextView")
        DBCore.write!(workspace, "view/code/state/views/" * API.escape_word(paths["lengths"]), nothing)
        @test isempty(DBCore.current_view(workspace, "code").views)

        # The code runs again for other items, and after an edit of a function that it calls.
        seen(name, expected) = timedwait(() -> isequal(try value(name) catch end, expected), 20; pollint=0.02)
        DBCore.write!(workspace, "view/code/input/items", ["item/abcd"])
        @test seen("lengths", [4]) === :ok && seen("total", 8) === :ok
        @test API.output(DBCore.views(workspace)["lengths"]).total == 16
        write(path, replace(read(path, String), "double(x) = 2x" => "double(x) = 3x"))
        @test seen("total", 12) === :ok

        # A new function that the code does not call starts no run.
        runs() = objectid(API.output(view).variables[1])
        before = runs()
        Core.eval(@__MODULE__, :(unrelated(x) = x))
        DBCore.wait_workspace_idle!(workspace)
        @test runs() == before

        # When the function fails, the variables before the failure have their values, and the others say why.
        DBCore.write!(workspace, "view/code/input/items", ["item/" * "a"^50])
        @test seen("total", 150) === :ok
        @test occursin("too long", read(workspace, "view/code/output/variables/" * paths["half"]).message)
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
        workspace["selected"] = DBCore.Selection(["abc"])
        view = DBCore.visualize!(workspace, DBCore.CodeView(; code="file/readings.jl", items="item/selected"); id="code")
        value(name, f="process") = API.output(view).variables[f][name]
        seen(expected, name...) = timedwait(() -> isequal(try value(name...) catch end, expected), 20; pollint=0.02) === :ok
        @test value("numbers") == [3, 1] && value("total") == 4
        # A function that `process` calls.
        @test value("found", "largest") == 3
        workspace["selected"] = DBCore.Selection(["abcdef"])
        @test seen(7, "total")
        @test value("found", "largest") == 6
        # An item that failed shows what led to the error.
        workspace["selected"] = DBCore.Selection(["broken one"])
        @test seen(10, "top") && occursin("no signal", value("total").message)

        # In the mode single, an item that has no values yet waits for `Run`.
        DBCore.send(view, DBCore.Stop())
        workspace["selected"] = DBCore.Selection(["abc"])
        @test timedwait(() -> value("total") === DBCore.WAITS, 20; pollint=0.02) === :ok
        @test read(workspace, "view/code/run").state == "behind"
        wait(DBCore.send(view, DBCore.Run()))
        @test value("total") == 4 && read(workspace, "view/code/run").state == "current"

        # After an edit, `process` runs for the item anyway, and that run gives the values.
        DBCore.send(view, DBCore.Start())
        before = RUNS[]
        write(path, replace(code, "total = sum(numbers)" => "total = 10sum(numbers)"))
        @test seen(40, "total")
        @test RUNS[] == before + 1
        # The functions are as before once no code view shows their values.
        DBCore.unvisualize!(workspace, "code")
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
        API.output(workspace::DBCore.Workspace, view::Scaled) = shifted(view.x) * 2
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
        view = DBCore.visualize!(workspace, Base.invokelatest(getglobal(mod, :Scaled), 1); id="scaled")
        code_view = DBCore.visualize!(workspace, DBCore.CodeView(; code="file/scaled.jl"); id="code")
        ## Between the end of an old method and the new one, the output is an error.
        shown() = try API.output(view) catch error; error end
        shows(x) = timedwait(() -> isequal(shown(), x), 20; pollint=0.02) === :ok
        # The place of the constant that `name` gets, in the file, from what the code view shows.
        function change(name, new; trial=false)
            ## After a write, the output comes from the new file a moment later.
            current() = only(API.output(code_view).pieces).version == DBCore.read(workspace, "file/scaled.jl").version
            @test timedwait(current, 20; pollint=0.02) === :ok
            piece = only(API.output(code_view).pieces)
            constant = only(part for part in piece.parts if part.name == name)
            first, last = (constant.first, constant.last) .+ (piece.start - 1)
            return (; piece.version, first, last, new, trial)
        end
        @test shows(22)

        # While the user tries values, the view follows and the file stays. Only the first value defines a method.
        DBCore.write!(workspace, "file/scaled.jl", change("offset", "11"; trial=true))
        @test shows(24)
        world = Base.get_world_counter()
        DBCore.write!(workspace, "file/scaled.jl", change("offset", "12"; trial=true))
        @test shows(26) && Base.get_world_counter() == world && read(path, String) == code
        # The view of the constant changes it too.
        (; version, first, last) = change("offset", "")
        @test DBCore.change_part!(workspace, "file/scaled.jl", (; version, first, last, state=Dict("text" => "15"), trial=true)).text == "15"
        @test shows(32) && read(path, String) == code
        # Trying the value of the file again brings its output back, as when the mouse leaves a list of choices.
        DBCore.change_part!(workspace, "file/scaled.jl", (; version, first, last, state=Dict("text" => "10"), trial=true))
        @test shows(22) && read(path, String) == code
        # A number of another type.
        DBCore.write!(workspace, "file/scaled.jl", change("offset", "0.5"; trial=true))
        @test shows(3.0)

        # The same while the code view shows the value of a variable, for which Julia compiles the function again.
        ages() = Set(method.primary_world for method in DBCore.methods_in(path))
        key = Base.first(split(only(API.output(code_view).pieces).variables[1][3], '/'))
        API.output(code_view).variables[key]
        DBCore.write!(workspace, "file/scaled.jl", change("offset", "1.5"; trial=true))
        @test shows(5.0)
        before = ages()
        DBCore.write!(workspace, "file/scaled.jl", change("offset", "2.5"; trial=true))
        @test shows(7.0) && ages() == before

        # The last value goes to the file.
        DBCore.write!(workspace, "file/scaled.jl", change("offset", "20"))
        saved = replace(code, "offset=10" => "offset=20")
        @test shows(42) && read(path, String) == saved
        @test_throws "is no value" DBCore.write!(workspace, "file/scaled.jl", change("offset", "7)"))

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
        struct Doubled <: API.AbstractDataView end
        function API.output(value, view::Doubled)
            twice = 2 .* value.x
            return twice
        end""")
    Revise.includet(@__MODULE__, path)
    project = define_project("data view"; sources=[Source()], config=API.ProjectConfig(save=false))
    register_item!(project, :sample; detect=_ -> true, read=_ -> (x=[1, 2],))
    workspace = open_workspace(project)
    try
        DBCore.wait_workspace_idle!(workspace; timeout=20)
        item = only(setdiff(DBCore.items(workspace), ["saved code"]))
        for (id, input) in ("items" => ["item/$item"], "value" => "item/$item")
            DBCore.visualize!(workspace, Doubled(); items=input, id)
            view = DBCore.visualize!(workspace, DBCore.CodeView(; code="view/$id/code"); id="code of $id")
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
        DBCore.visualize!(workspace, Steps(["item/abc"]); id="steps")
        view = DBCore.visualize!(workspace, DBCore.CodeView(; code="view/steps/code"); id="code")
        piece = only(API.output(view).pieces)
        letters = collect(piece.text)
        names = [join(letters[first:last]) for (first, last, _) in piece.variables]
        # A value that the code already shows has no mark, unless the variable also gets another one.
        @test isdisjoint(names, ["width", "color", "scale"])
        @test Base.count(==("total"), names) == 4
        # What a click on the `n`th mark of a variable shows on its line.
        function line(name, n=1)
            path = API.escape_word(piece.variables[findall(==(name), names)[n]][3])
            DBCore.write!(workspace, "view/code/state/views/$path", DBCore.SmartView())
            return read(workspace, "view/code/output/shown/$path").shown.line
        end
        @test line("view", 2) == "\"items\""
        @test [line("total", 1), line("total", 2), line("total", 3)] == ["0", "10", "nothing"]
        @test startswith(line("total", 4), "No value")
        @test line("first") == line("last") == "11" && line("found") == "2"
        @test line("count", 1) == "2" && line("count", 2) == "1"
        @test line("steps") == "0.0:0.5:2.0"
        @test line("many") === nothing
        # A long list has a small drawing instead, from its least to its greatest value.
        many = read(workspace, "view/code/output/shown/1%2Fmany").shown.sketch
        @test (many.curve, many.low, many.high) == (true, 1, 1000)
        @test line("limits") == "(x = (0.0, 8.0), y = [9, 2])"
        # Small values inside another one show in the same way.
        @test [field.summary for field in read(workspace, "view/code/output/variables/1/limits").fields] == ["(0.0, 8.0)", "[9, 2]"]
        # The name alone stands for the last value.
        @test API.output(view).variables[1]["total"] === nothing
        # A value that the user gave a data view shows in that one.
        steps = API.escape_word(only(path for (name, (_, _, path)) in zip(names, piece.variables) if name == "steps"))
        type = API.escape_word(read(workspace, "view/code/output/shown/$steps").shown.type)
        DBCore.write!(workspace, "view/code/state/views/$steps/views/$type", Dict("type" => "DataBrowserCore.StructureView"))
        @test (shown = read(workspace, "view/code/output/shown/$steps").shown; shown.line === nothing && endswith(shown.view, "StructureView"))
    finally
        close_workspace!(workspace)
    end
end
