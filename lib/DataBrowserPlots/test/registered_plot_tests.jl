@testsetup module RegisteredPlotTests

using Test, DataBrowserAPI, DataBrowserCore, DataBrowserPlots, Grafico, Makie
using DataBrowserAPI: Address, ViewInput, code

# Two traces, each with its device in its metadata and its points as data.
struct PlotTestTrace <: AbstractDataItem
    name::String
    device::String
    y::Vector{Float64}
end
DataBrowserAPI.id(trace::PlotTestTrace) = trace.name
DataBrowserAPI.metadata(trace::PlotTestTrace) = Dict{Symbol,Any}(:device => trace.device)
DataBrowserAPI.data(trace::PlotTestTrace) = (y=trace.y,)
DataBrowserAPI.reconstruct(::Type{PlotTestTrace}, name::AbstractString, data, metadata::Dict) =
    PlotTestTrace(name, metadata[:device], data.y)

struct PlotTestProject <: DataBrowserAPI.AbstractProject
    source::DataBrowserAPI.AbstractDataSource
end
DataBrowserAPI.sources(project::PlotTestProject) = [project.source]
DataBrowserAPI.project_name(::PlotTestProject) = "registered plot"
DataBrowserAPI.config(::PlotTestProject) = DataBrowserAPI.ProjectConfig(save=false)
const PLOT_TEST_FOLDER = mktempdir()
DataBrowserAPI.project_folder(::PlotTestProject) = PLOT_TEST_FOLDER
struct PlotTestSource <: DataBrowserAPI.AbstractDataSource
    traces::Vector{PlotTestTrace}
end
struct PlotTestFile <: DataBrowserAPI.AbstractDataSourceItem
    trace::PlotTestTrace
end
DataBrowserAPI.id(::PlotTestSource) = "traces"
DataBrowserAPI.label(::PlotTestSource) = "traces"
DataBrowserAPI.watch_source(source::PlotTestSource, on_change; cancel_token) =
    on_change(DataBrowserAPI.SourceChanges(PlotTestFile.(source.traces); complete=true))
DataBrowserAPI.id(file::PlotTestFile) = file.trace.name
DataBrowserAPI.label(file::PlotTestFile) = file.trace.name
DataBrowserAPI.fingerprint(::PlotTestFile) = 1
DataBrowserAPI.read(::PlotTestProject, ::PlotTestSource, file::PlotTestFile) =
    file.trace.device == "broken" ? error("the device is broken") : file.trace

# The plot of the traces, through the type API. It draws the traces of the device `slow` once the test opens the gate.
const GATE = Base.Event()
DataBrowserPlots.item_plots(::PlotTestProject, ::Type{PlotTestTrace}) = [ItemPlot("Traces",
    (data, metadata) -> Figure(),
    function (data, metadata, figure)
        any(m -> m[:device] == "slow", metadata) && wait(GATE)
        axis = Axis(figure[1, 1]; title=join([m[:device] for m in metadata], ", "))
        foreach(d -> lines!(axis, d.y), data)
    end)]

struct PlotTestOther <: AbstractDataItem end
struct PlotTestThird <: AbstractDataItem end
shared_setup(data, metadata) = Figure()
shared_draw(data, metadata, figure) = nothing
DataBrowserPlots.item_plots(::PlotTestProject, ::Type{PlotTestOther}) =
    [ItemPlot("Traces", shared_setup, shared_draw), ItemPlot("Both", shared_setup, shared_draw)]
DataBrowserPlots.item_plots(::PlotTestProject, ::Type{PlotTestThird}) =
    [ItemPlot("Both", shared_setup, shared_draw), ItemPlot("Traces", shared_setup, (data, metadata, figure) -> 1)]

export @plot, Address, Axis, DataBrowserCore, Figure, GATE, Grafico, Graphic, Lines, PlotTestOther, PlotTestProject, PlotTestSource, PlotTestThird, PlotTestTrace, T, ViewInput, close_workspace!, code, content, data, draw, label, mapping, metadata, open_workspace, output, plot, plots, visual, wait_workspace_idle!

end

@testitem "a plot of a type of item draws the data and the metadata of each item" setup=[RegisteredPlotTests] begin
    traces = [PlotTestTrace("a", "D1", [1.0, 2.0]), PlotTestTrace("b", "D2", [3.0, 4.0, 5.0])]
    project = PlotTestProject(PlotTestSource(traces))
    workspace = open_workspace(project)
    try
        ## The ids of the traces exist once the source has reported them.
        DataBrowserCore.wait_workspace_idle!(workspace)
        ## `output` gives what a view shows: the Makie figure of the plot of its items.
        shown(view) = (workspace.views["plot"] = view; workspace["views/plot/input/items"] = ["items/b", "items/a"]; output(workspace.views["plot"]))
        found = shown(MakieView())
        @test [plot.label for plot in code(workspace.views["plot"])] == ["Traces"]
        drawn = found.figure
        axis = only(filter(c -> c isa Axis, drawn.content))
        @test axis.title[] == "D2, D1"
        @test [length(p[1][]) for p in axis.scene.plots if p isa Lines] == [3, 2]
        ## A plot of values of its own reads no item.
        own = @plot mapping(1:3, [2.0, 4.0, 6.0]) begin
            visual(Lines)
        end
        for plot in (own, own + own, Graphic([own own]))
            @test shown(GraficoView(plot)).figure isa Figure
        end
        ## The plot editor lists the metadata and the fields of the data of the first item.
        columns = Grafico.sample_columns(workspace.items[["a"]])
        @test columns.device == ["D1"] && columns[Symbol("data.y")] == [1.0, 2.0]
    finally
        close_workspace!(workspace)
    end
end

@testitem "the code of a plot view is the code of the plot that it draws" setup=[RegisteredPlotTests] begin
    workspace = open_workspace(PlotTestProject(PlotTestSource([PlotTestTrace("a", "D1", [1.0, 2.0])])))
    code_texts(view) = [text for text in read(workspace, "views/$view/code").table.text]
    try
        DataBrowserCore.wait_workspace_idle!(workspace)
        ## The two functions of the plot are in one statement, which shows once. Without items, no plot is chosen.
        workspace.views["makie"] = MakieView()
        workspace["views/makie/input/items"] = ["items/a"]
        @test startswith(only(code_texts("makie")), "DataBrowserPlots.item_plots(") && occursin("foreach(d -> lines!(axis, d.y), data)", only(code_texts("makie")))
        workspace["views/makie/input/items"] = String[]
        @test isempty(code_texts("makie"))
        ## A plot of a script is in no file, so its code is the plot printed as code.
        plot = @plot mapping(1:3, [2.0, 4.0, 6.0]) begin
            visual(Lines)
        end
        workspace.views["grafico"] = GraficoView(plot)
        @test repr(Grafico.evaluate_code(only(code_texts("grafico")))) == repr(plot)
        text = "# My plot\n" * repr(plot)
        workspace["files/plots/mine.jl"] = text
        workspace["views/grafico/code"] = Address("files/plots/mine.jl")
        @test code_texts("grafico") == [text]
    finally
        close_workspace!(workspace)
    end
end

@testitem "the code view of a registered plot shows the call of register_plot!, setup and draw" setup=[RegisteredPlotTests] begin
    import DataBrowserRecipes, DataBrowserAPI
    folder = mktempdir()
    write(joinpath(folder, "a.txt"), "1")
    project = DataBrowserRecipes.define_project("two plots"; sources=[folder], config=DataBrowserAPI.ProjectConfig(save=false))
    DataBrowserRecipes.register_item!(project, :numbers; read=file -> [1.0, 2.0])
    new_figure(data, metadata) = Figure()
    draw_line(data, metadata, figure) = lines(figure[1, 1], first(data))
    draw_points(data, metadata, figure) = scatter(figure[1, 1], first(data))
    DataBrowserRecipes.register_plot!(project, :numbers; label="Line", setup=new_figure, draw=draw_line)
    DataBrowserRecipes.register_plot!(project, :numbers; label="Points", setup=new_figure, draw=draw_points)
    workspace = open_workspace(project)
    try
        DataBrowserCore.wait_workspace_idle!(workspace)
        numbers = only(filter(x -> DataBrowserAPI.data(workspace.items[x]) isa Vector, collect(keys(workspace.items))))
        workspace.views["plot"] = MakieView()
        workspace["views/plot/input/items"] = [DataBrowserCore.item_address(numbers)]
        workspace.views["code"] = DataBrowserCore.CodeView()
        workspace["views/code/input/code"] = "views/plot/code"
        shows(starts...) = (found = [piece.text for piece in read(workspace, "views/code/output").output.pieces]; length(found) == length(starts) && all(startswith.(found, starts)))
        @test [plot.label for plot in DataBrowserAPI.code(workspace.views["plot"])] == ["Line", "Points"]
        @test timedwait(() -> shows("DataBrowserRecipes.register_plot!(project, :numbers; label=\"Line\"", "new_figure(", "draw_line("), 30) === :ok
        workspace["views/plot/state/choice"] = Dict("numbers" => "Points")
        @test timedwait(() -> shows("DataBrowserRecipes.register_plot!(project, :numbers; label=\"Points\"", "new_figure(", "draw_points("), 30) === :ok
    finally
        close_workspace!(workspace)
    end
end

@testitem "a view without a figure says why" setup=[RegisteredPlotTests] begin
    project = PlotTestProject(PlotTestSource([PlotTestTrace("a", "D1", [1.0, 2.0]), PlotTestTrace("b", "broken", [3.0]), PlotTestTrace("c", "D2", [4.0])]))
    workspace = open_workspace(project)
    try
        DataBrowserCore.wait_workspace_idle!(workspace)
        function message(items...)
            workspace.views["plot"] = MakieView()
            workspace["views/plot/input/items"] = String[items...]
            return output(workspace.views["plot"]).message
        end
        @test message("items/a") == ""
        ## An item that failed is left out while others are drawn.
        @test message("items/a", "items/b") == ""
        @test_throws "The item failed. b: the device is broken" message("items/b")
        ## An empty selection needs no explanation.
        @test message() == ""
    finally
        close_workspace!(workspace)
    end
    ## A plot registered for another kind, as after a typing error, draws no item.
    @test DataBrowserPlots.missing_plot([PlotTestTrace]) == "The project has no plot for items of the kind `PlotTestTrace`"
end

@testitem "the code of a MakieView picks its plot" setup=[RegisteredPlotTests] begin
    workspace = open_workspace(PlotTestProject(PlotTestSource([PlotTestTrace("a", "D1", [1.0, 2.0]), PlotTestTrace("c", "D2", [4.0])])))
    try
        DataBrowserCore.wait_workspace_idle!(workspace)
        view = (workspace.views["plot"] = MakieView(); workspace.views["plot"])
        workspace["views/plot/input/items"] = ["items/a", "items/c"]
        title() = only(filter(c -> c isa Axis, output(view).figure.content)).title[]
        @test title() == "D1, D2"
        ## The plots of the project go with functions of the user, and any function can make the figure.
        first_item(items) = items[1:1]
        counted(items) = (figure = Figure(); Axis(figure[1, 1]; title="$(length(items)) items"); figure)
        workspace["views/plot/code"] = [only(code(view)) ∘ first_item, counted]
        @test title() == "D1"
        workspace["views/plot/state/choice"] = Dict("PlotTestTrace" => "counted")
        @test title() == "2 items"
        @test DataBrowserCore.choice_labels(code(view)) == ["Traces ∘ first_item", "counted"]
        ## The view has the label of its picked plot.
        @test workspace["views/plot/state/label"] == "counted"
        workspace["views/plot/code"] = nothing
        @test title() == "D1, D2" && workspace["views/plot/state/label"] == "Traces"
    finally
        close_workspace!(workspace)
    end
end

@testitem "a MakieView has a picked plot for each type of item" setup=[RegisteredPlotTests] begin
    import DataBrowserRecipes, DataBrowserAPI
    folder = mktempdir()
    foreach(name -> write(joinpath(folder, name), "1"), ["a.long", "a.short"])
    project = DataBrowserRecipes.define_project("two types"; sources=[folder], config=DataBrowserAPI.ProjectConfig(save=false))
    for (kind, labels) in (:long => ["Line", "Points", "Mean"], :short => ["Bars", "Mean"])
        DataBrowserRecipes.register_item!(project, kind; detect=file -> endswith(file.filepath, ".$kind"), read=file -> [1.0, 2.0])
        foreach(label -> DataBrowserRecipes.register_plot!(project, kind; label, setup=(data, metadata) -> Figure(), draw=(data, metadata, figure) -> Axis(figure[1, 1]; title=label)), labels)
    end
    workspace = open_workspace(project)
    try
        DataBrowserCore.wait_workspace_idle!(workspace)
        item(kind) = DataBrowserCore.item_address(only(x for x in keys(workspace.items) if DataBrowserAPI.kind(typeof(workspace.items[x])) === kind))
        workspace.views["plot"] = MakieView()
        function title(kind)
            workspace["views/plot/input/items"] = [item(kind)]
            return only(filter(c -> c isa Axis, output(workspace.views["plot"]).figure.content)).title[]
        end
        @test title(:long) == "Line" && title(:short) == "Bars"
        workspace["views/plot/state/choice"] = Dict("long" => "Points", "short" => "Mean")
        @test title(:long) == "Points" && title(:short) == "Mean" && title(:long) == "Points"
    finally
        close_workspace!(workspace)
    end
end

@testitem "a list with a registered plot that has a name is there after the workspace opens again" setup=[RegisteredPlotTests] begin
    import DataBrowserRecipes, DataBrowserAPI
    folder = mktempdir()
    write(joinpath(folder, "a.txt"), "1")
    project = DataBrowserRecipes.define_project("saved plots"; sources=[folder], config=DataBrowserAPI.ProjectConfig(save=true))
    project.folder = mktempdir()
    DataBrowserRecipes.register_item!(project, :numbers; read=file -> [1.0, 2.0])
    register(label) = DataBrowserRecipes.register_plot!(project, :numbers; label, setup=(data, metadata) -> Figure(), draw=(data, metadata, figure) -> Axis(figure[1, 1]))
    line, unnamed = register("Line"), register("Unnamed")
    Core.eval(Main, :(line_of_saved_plots = $line))
    for opening in 1:2
        workspace = open_workspace(project)
        try
            DataBrowserCore.wait_workspace_idle!(workspace)
            if opening == 1
                workspace.views["plot"] = MakieView()
                workspace["views/plot/input/items"] = [DataBrowserCore.item_address(x) for x in keys(workspace.items) if DataBrowserAPI.data(workspace.items[x]) isa Vector]
                @test_logs (:warn,) match_mode=:any (workspace["views/plot/code"] = [unnamed])
                @test_logs min_level=Base.CoreLogging.Warn (workspace["views/plot/code"] = [line ∘ reverse, line])
            end
            view = workspace.views["plot"]
            @test code(view) == [line ∘ reverse, line] && output(view).figure isa Figure
        finally
            close_workspace!(workspace)
        end
    end
end

@testitem "items of several types take only the plots that every type shares" setup=[RegisteredPlotTests] begin
    project = PlotTestProject(PlotTestSource(PlotTestTrace[]))
    common(types...) = [plot.label for plot in DataBrowserPlots.common_plots(project, collect(types))]
    @test common(PlotTestOther) == ["Both", "Traces"]
    @test common(PlotTestOther, PlotTestThird) == ["Both"]
    ## A plot with the same label and other functions draws only the items of its own type.
    @test common(PlotTestTrace, PlotTestThird) == String[]
end

@testitem "register_plot! of DataBrowserRecipes gives the plots of a registration" setup=[RegisteredPlotTests] begin
    import DataBrowserRecipes
    project = DataBrowserRecipes.define_project("registered plots"; sources=String[])
    DataBrowserRecipes.register_plot!(project, :iv; label="I–V", setup=(data, metadata) -> Figure(), draw=(data, metadata, figure) -> nothing)
    DataBrowserRecipes.register_plot!(project, :iv; label="Log", setup=(data, metadata) -> Figure(), draw=(data, metadata, figure) -> nothing)
    DataBrowserRecipes.register_plot!(project, :cv; label="C–V", setup=(data, metadata) -> Figure(), draw=(data, metadata, figure) -> nothing)
    ## The items of the registration `iv`, as `read` gives them and after `process`, have the plots of `iv`.
    for T in (DataBrowserRecipes.RegisteredDataItem{:iv,DataBrowserRecipes.Read,Any}, DataBrowserRecipes.RegisteredDataItem{:iv,DataBrowserRecipes.Processed{1},Any})
        @test [plot.label for plot in DataBrowserPlots.item_plots(project, T)] == ["I–V", "Log"]
    end
    ## Registering the same kind and label again replaces the plot.
    draw = (data, metadata, figure) -> 1
    DataBrowserRecipes.register_plot!(project, :cv; label="C–V", setup=(data, metadata) -> Figure(), draw)
    @test only(DataBrowserPlots.item_plots(project, DataBrowserRecipes.RegisteredDataItem{:cv,DataBrowserRecipes.Read,Any})).draw === draw
end

@testitem "a plot registered with functions that exist already gives the output of an open view a new revision" setup=[RegisteredPlotTests] begin
    import DataBrowserAPI, DataBrowserRecipes
    using DataBrowserCore: item_address, subscribe
    folder = mktempdir()
    write(joinpath(folder, "a.txt"), "1")
    config = DataBrowserAPI.ProjectConfig(save=false)
    project = DataBrowserRecipes.define_project("plots registered late"; sources=[folder], config)
    setup, draw = (data, metadata) -> Figure(), (data, metadata, figure) -> nothing
    DataBrowserRecipes.register_item!(project, :iv; read=_ -> (; x=[1]))
    DataBrowserRecipes.register_plot!(project, :iv; label="A", setup, draw)
    workspace = open_workspace(project)
    try
        wait_workspace_idle!(workspace)
        workspace.views["plot"] = MakieView()
        workspace["views/plot/input/items"] = item_address(last(keys(workspace.items)))
        view = workspace.views["plot"]
        labels = Channel{Vector{String}}(Inf)
        following = subscribe(_ -> (output(view); put!(labels, [plot.label for plot in code(view)])), workspace, "views/plot/output")
        @test take!(labels) == ["A"]
        DataBrowserRecipes.register_plot!(project, :iv; label="B", setup, draw)
        @test timedwait(() -> isready(labels) && take!(labels) == ["A", "B"], 60) === :ok
        close(following)
    finally
        close_workspace!(workspace)
    end
end

@testitem "each script that reads a plot in the workspace gets a figure of its own" setup=[RegisteredPlotTests] begin
    workspace = open_workspace(PlotTestProject(PlotTestSource([PlotTestTrace("a", "D1", [1.0, 2.0])])))
    try
        wait_workspace_idle!(workspace)
        own = @plot mapping(1:3, [2.0, 4.0, 6.0]) begin visual(Lines) end
        for (id, declared) in ("makie" => MakieView(), "grafico" => GraficoView(own))
            workspace.views[id] = declared
            workspace["views/$id/input/items"] = "items/a"
            view = workspace.views[id]
            figures = fetch.([Threads.@spawn(output(view).figure) for _ in 1:4])
            @test allunique(objectid.(figures)) && all(figure -> figure isa Figure, figures)
        end
    finally
        close_workspace!(workspace)
    end
end

@testitem "a plot window drops the old message and says that it loads as soon as another item is selected" setup=[RegisteredPlotTests, PlotWindows] begin
    using WgpuMakie
    using DataBrowserCore: wait_workspace_idle!
    traces = [PlotTestTrace(name, device, [1.0, 2.0]) for (name, device) in ("a" => "D1", "b" => "D2", "broken" => "broken", "slow" => "slow")]
    workspace = open_workspace(PlotTestProject(PlotTestSource(traces)))
    workspace.views["table"] = DataBrowserCore.MetadataTable()
    show!(name) = workspace["views/table/state/selection"] = [name]
    waits(f) = timedwait(f, 60; pollint=0.01) === :ok
    try
        wait_workspace_idle!(workspace)
        show!("a")
        workspace.views["plot"] = MakieView()
        workspace["views/plot/input/items"] = "views/table/output/selection"
        window = open_window(workspace)
        @test waits(() -> window.status.state == "drawn")
        show!("broken")
        @test waits(() -> !isempty(window.status.message))

        ## The message says nothing about the item selected now, so it goes away before the plot is ready.
        show!("slow")
        @test waits(() -> window.status.state == "loading" && isempty(window.status.message))
        notify(GATE)
        @test waits(() -> window.status.state == "drawn")
    finally
        notify(GATE)
        close_workspace!(workspace)
    end
end

@testitem "a plot turns into that of another item, with the zoom of the user, unless the project turns this off" setup=[RegisteredPlotTests, PlotWindows] begin
    using WgpuMakie
    workspace = open_workspace(PlotTestProject(PlotTestSource([PlotTestTrace(name, "D1", [1.0, 2.0]) for name in ("a", "b", "c")])))
    waits(f) = timedwait(f, 60; pollint=0.01) === :ok
    try
        wait_workspace_idle!(workspace)
        workspace.views["plot"] = MakieView()
        workspace["views/plot/input/items"] = "items/a"
        ## A message of 4 zeros tells the viewer to forget what it shows, so that nothing can turn into the next figure.
        restarts = Ref(0)
        window = open_window(workspace; each=(shown, message) -> message isa DataBrowserPlots.Draw && message.bytes == zeros(4) && (restarts[] += 1))
        @test waits(() -> figure(window) !== nothing)
        limits = Dict("1,1" => [0.0, 0.0, 1.0, 5.0])
        workspace["views/plot/state/limits"] = limits
        function show_next(name)
            (before, number, count) = (window.figure, window.number, restarts[])
            workspace["views/plot/input/items"] = "items/$name"
            @test waits(() -> !in(figure(window), (before, nothing)))
            return window.number == number && restarts[] == count
        end
        workspace.config.plot_transition_s = 0
        @test !show_next("b")
        workspace.config.plot_transition_s = 0.1
        ## A figure that showed for less than this time gives way to the next one at once.
        sleep(0.2)
        @test show_next("c")
        @test workspace["views/plot/state/limits"] == limits
        axis = only(block for block in blocks(window) if block isa WgpuMakie.Makie.Axis)
        @test axis.targetlimits[] == WgpuMakie.Makie.Rect2d(0, 0, 1, 5)
    finally
        close_workspace!(workspace)
    end
end

@testitem "a plot that is stopped keeps its figure until it runs, and when the user stops the run" setup=[RegisteredPlotTests, PlotWindows] begin
    using WgpuMakie
    using DataBrowserCore: Run, Stop, send
    reset(GATE)
    traces = [PlotTestTrace(name, device, [1.0, 2.0]) for (name, device) in ("a" => "D1", "b" => "D2", "slow" => "slow")]
    workspace = open_workspace(PlotTestProject(PlotTestSource(traces)))
    workspace.views["table"] = DataBrowserCore.MetadataTable()
    show!(name) = workspace["views/table/state/selection"] = [name]
    run_is(state) = read(workspace, "views/plot/run").state == state
    waits(f) = timedwait(f, 60; pollint=0.01) === :ok
    try
        wait_workspace_idle!(workspace)
        show!("a")
        workspace.views["plot"] = MakieView()
        workspace["views/plot/input/items"] = "views/table/output/selection"
        view = workspace.views["plot"]
        window = open_window(workspace)
        @test waits(() -> figure(window) !== nothing)
        kept = window.figure
        send(view, Stop())
        @test run_is("current")

        show!("b")
        @test waits(() -> run_is("behind"))
        sleep(0.5)
        @test figure(window) == kept
        send(view, Run())
        @test waits(() -> !in(figure(window), (kept, nothing)) && run_is("current"))
        kept = window.figure

        show!("slow")
        send(view, Run())
        @test waits(() -> run_is("running"))
        send(view, Stop())
        notify(GATE)
        @test waits(() -> figure(window) == kept && run_is("behind"))
        send(view, Run())
        @test waits(() -> !in(figure(window), (kept, nothing)) && run_is("current"))
    finally
        notify(GATE)
        close_workspace!(workspace)
    end
end

@testitem "a code view gives the values of the variables from the run that draws the plot" setup=[RegisteredPlotTests, PlotWindows] begin
    using WgpuMakie
    using DataBrowserCore: CodeView, Run, Stop, send
    import DataBrowserAPI
    path = joinpath(mktempdir(), "drawing.jl")
    write(path, """
        const RUNS = Threads.Atomic{Int}(0)
        function drawn(data, metadata, figure)
            Threads.atomic_add!(RUNS, 1)
            peak = maximum(first(data).y)
            return lines(figure[1, 1], first(data).y)
        end""")
    include(path)
    struct DrawnProject <: DataBrowserAPI.AbstractProject end
    DataBrowserAPI.sources(::DrawnProject) = [PlotTestSource([PlotTestTrace(name, "D1", y) for (name, y) in ("a" => [1.0, 2.0], "b" => [1.0, 5.0])])]
    DataBrowserAPI.config(::DrawnProject) = DataBrowserAPI.ProjectConfig(save=false)
    DataBrowserAPI.read(::DrawnProject, ::PlotTestSource, file::DataBrowserAPI.AbstractDataSourceItem) = file.trace
    DataBrowserPlots.item_plots(::DrawnProject, ::Type{PlotTestTrace}) = [ItemPlot("Peak", (data, metadata) -> Figure(), drawn)]
    workspace = open_workspace(DrawnProject())
    waits(f) = timedwait(f, 60; pollint=0.01) === :ok
    try
        wait_workspace_idle!(workspace)
        workspace.views["table"] = DataBrowserCore.MetadataTable()
        workspace["views/table/state/selection"] = ["a"]
        workspace.views["plot"] = MakieView()
        workspace["views/plot/input/items"] = "views/table/output/selection"
        plot = workspace.views["plot"]
        window = open_window(workspace)
        @test waits(() -> figure(window) !== nothing)
        workspace.views["code"] = CodeView()
        workspace["views/code/input/code"] = "views/plot/code"
        code = workspace.views["code"]
        values() = output(code).variables[2]
        runs = RUNS[]

        ## The first value takes one more run, which also draws the plot again.
        @test values()["peak"] == 2.0 && RUNS[] == runs + 1
        ## After that, each run of the plot gives its values.
        workspace["views/table/state/selection"] = ["b"]
        @test waits(() -> values()["peak"] == 5.0) && RUNS[] == runs + 2

        ## A plot that is stopped gives the values of its last run, and `Run` to the code view runs the plot.
        send(plot, Stop())
        workspace["views/table/state/selection"] = ["a"]
        @test waits(() -> read(workspace, "views/plot/run").state == "behind")
        @test values()["peak"] == 5.0 && RUNS[] == runs + 2
        wait(send(code, Run()))
        @test waits(() -> values()["peak"] == 2.0) && RUNS[] == runs + 3
        @test read(workspace, "views/plot/run").state == "current"
    finally
        close_workspace!(workspace)
    end
end

@testitem "an open figure is no part of the code of a plot, wherever the code reaches it" begin
    using DataBrowserCore, DataBrowserPlots, Makie, WgpuMakie
    revision(held) = DataBrowserCore.CodeRevisions.code_revision(Any[() -> held]).hash
    function open_figure(numbers)
        screen = WgpuMakie.Screen(; visible=false)
        figure = lines(numbers).figure
        display(screen, figure)
        return screen, figure
    end
    (one, first_figure), (two, second_figure) = open_figure(1:3), open_figure(4:9)
    @test revision(first_figure) == revision(second_figure)
    for hold in (identity, x -> [x], x -> Any[x], x -> Dict("shown" => x), x -> Ref{Any}(x), x -> (; x), x -> () -> x)
        @test revision(hold(one)) == revision(hold(two))
    end
end
