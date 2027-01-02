@testsetup module PlotEditorTests

using Test, DataBrowserAPI, DataBrowserCore, DataBrowserPlots, Grafico, Makie, WgpuMakie

# A sweep, with its device in its metadata and its points as data.
struct EditorTestSweep <: AbstractDataItem
    name::String
    device::String
    x::Vector{Float64}
    y::Vector{Float64}
end
DataBrowserAPI.id(sweep::EditorTestSweep) = sweep.name
DataBrowserAPI.metadata(sweep::EditorTestSweep) = Dict{Symbol,Any}(:device => sweep.device)
DataBrowserAPI.data(sweep::EditorTestSweep) = (x=sweep.x, y=sweep.y)
DataBrowserAPI.reconstruct(::Type{EditorTestSweep}, name::AbstractString, data, metadata::Dict) =
    EditorTestSweep(name, metadata[:device], data.x, data.y)

struct EditorTestProject <: DataBrowserAPI.AbstractProject
    source::DataBrowserAPI.AbstractDataSource
    folder::String
    save::Bool
end
EditorTestProject(source, folder) = EditorTestProject(source, folder, true)
DataBrowserAPI.config(project::EditorTestProject) = DataBrowserAPI.ProjectConfig(save=project.save)
DataBrowserAPI.sources(project::EditorTestProject) = [project.source]
DataBrowserAPI.project_folder(project::EditorTestProject) = project.folder
DataBrowserAPI.project_name(::EditorTestProject) = "plot editor"
struct EditorTestSource <: DataBrowserAPI.AbstractDataSource
    sweeps::Vector{EditorTestSweep}
end
struct EditorTestFile <: DataBrowserAPI.AbstractDataSourceItem
    sweep::EditorTestSweep
end
DataBrowserAPI.id(::EditorTestSource) = "sweeps"
DataBrowserAPI.label(::EditorTestSource) = "sweeps"
DataBrowserAPI.watch_source(source::EditorTestSource, on_change; cancel_token) =
    on_change(DataBrowserAPI.SourceChanges(EditorTestFile.(source.sweeps); complete=true))
DataBrowserAPI.id(file::EditorTestFile) = file.sweep.name
DataBrowserAPI.label(file::EditorTestFile) = file.sweep.name
DataBrowserAPI.fingerprint(::EditorTestFile) = 1
DataBrowserAPI.read(::EditorTestProject, ::EditorTestSource, file::EditorTestFile) = file.sweep

# The plot of the file of a new plot, read in a workspace that is closed and no longer used.
function plot_of_closed_workspace(folder::AbstractString)::Grafico.Graphic
    workspace = open_workspace(EditorTestProject(EditorTestSource(EditorTestSweep[]), folder))
    mkpath(joinpath(folder, "plots"))
    write(joinpath(folder, "plots", "a.jl"), "@plot mapping(1:3, [2.0, 4.0, 6.0]) begin visual(Lines) end\n")
    plot = DataBrowserPlots.read_plot_file(workspace, "plots/a.jl")
    close_workspace!(workspace)
    return plot
end

export @plot, DataBrowserCore, EditorTestProject, EditorTestSource, EditorTestSweep, Grafico, Graphic, Lines, Scatter, close_workspace!, data, height, id, mapping, open_workspace, plot_of_closed_workspace, subscribe, text, visual, wait_workspace_idle!, width

end

@testitem "a plot built in the plot editor draws the items of its view, and is saved in its file" setup=[PlotEditorTests, PlotWindows] begin
    sweeps = [EditorTestSweep("a", "D1", [0.0, 1.0], [1.0, 2.0]), EditorTestSweep("b", "D2", [0.0, 1.0, 2.0], [3.0, 4.0, 5.0])]
    project = EditorTestProject(EditorTestSource(sweeps), mktempdir())
    workspace = open_workspace(project)
    ## The path of the file of the plot, or "" without one.
    file() = only(read(workspace, "views/plot/code").table.file)
    code() = read(joinpath(project.folder, file()), String)
    try
        DataBrowserCore.wait_workspace_idle!(workspace)
        workspace.views["table"] = DataBrowserCore.MetadataTable()
        workspace["views/table/state/selection"] = ["a", "b"]
        workspace.views["plot"] = GraficoView()
        workspace["views/plot/input/items"] = "views/table/output/selection"
        window = open_window(workspace)

        ## A view without a plot draws an empty one, which has no lines, so its figure opens with the plot
        ## editor, a second figure. The editor lists the paths of the items: their metadata and the columns of their data.
        @test timedwait(() -> state(window) == "drawn", 60) === :ok
        @test file() == ""
        @test read(workspace, "views/plot/state/label").text == "Plot"
        @test window.status.editing
        tell(window, DataBrowserPlots.ResizeEditor(300, 300))
        @test timedwait(() -> window.editor != 0, 60) === :ok
        @test issubset(["data.x", "data.y", "device", "label"], editor_command(window, Dict("cmd" => "read_state"))["available_columns"])

        ## Once the user closes the plot editor, the figure of other items keeps it closed, although the
        ## plot still has no lines.
        drawn = window.figure
        tell(window, DataBrowserPlots.ShowEditor(false))
        workspace["views/table/state/selection"] = ["b"]
        @test timedwait(() -> window.figure != drawn && state(window) == "drawn", 60) === :ok
        @test !window.status.editing
        drawn = window.figure
        workspace["views/table/state/selection"] = ["a", "b"]
        @test timedwait(() -> window.figure != drawn && state(window) == "drawn", 60) === :ok

        ## Each edit draws in the same figure, and the code of the edited plot goes to the file.
        drawn = window.figure
        editor_command(window, Dict("cmd" => "set_mapping", "layer_id" => nothing, "role" => "x", "value_expr" => ":data.x"))
        editor_command(window, Dict("cmd" => "set_mapping", "layer_id" => nothing, "role" => "y", "value_expr" => ":data.y"))
        editor_command(window, Dict("cmd" => "add_layer", "plottype_expr" => "Scatter"))
        ## The first edit writes the code to a new file.
        ## The code names the plot type as `repr` does in the module `Main`: `Scatter` when `Main`
        ## has `using Makie`, else `Makie.Scatter`.
        @test timedwait(() -> file() == "plots/plot.jl" && occursin(r"visual\((Makie\.)?Scatter\)", code()), 60) === :ok
        @test DataBrowserPlots.read_plot_file(workspace, file()) isa Grafico.Graphic
        @test occursin("mapping(:data.x, :data.y)", code())
        sleep(1)
        @test state(window) == "drawn"
        @test window.figure == drawn

        ## A change of the items draws the plot of the file in a new figure.
        workspace["views/table/state/selection"] = ["b"]
        @test timedwait(() -> window.figure != drawn && state(window) == "drawn", 60) === :ok

        ## A change of the file, as from a text editor, draws its plot in a new figure.
        drawn = window.figure
        DataBrowserPlots.write_plot_file(workspace, file(), @plot mapping(:data.x, :data.y) begin visual(Lines) end)
        @test timedwait(() -> window.figure != drawn && state(window) == "drawn", 60) === :ok
        ## The plot shows a value that the user tries, and the file gets it once the user saves it.
        drawn, before = window.figure, code()
        place = findfirst("data.y", before)
        change = (; read(workspace, "files/$(file())").version, first=length(before, 1, first(place)), last=length(before, 1, last(place)), new="data.x")
        tried() = repr(DataBrowserPlots.read_plot_file(workspace, file()))
        workspace["files/$(file())"] = (; change..., trial=true)
        @test timedwait(() -> window.figure != drawn && state(window) == "drawn", 60) === :ok
        @test code() == before && !occursin("data.y", tried())
        ## Trying the value of the file again brings its plot back.
        drawn = window.figure
        workspace["files/$(file())"] = (; change..., new="data.y", trial=true)
        @test timedwait(() -> window.figure != drawn && state(window) == "drawn", 60) === :ok
        @test code() == before && occursin("data.y", tried())
        workspace["files/$(file())"] = change
        @test code() != before && !occursin("data.y", tried())
        ## Code that fails shows its error in the status.
        write(joinpath(project.folder, file()), "@plot mapping(:data.x) begin")
        @test timedwait(() -> state(window) == "failed", 60) === :ok
        DataBrowserPlots.write_plot_file(workspace, file(), @plot mapping(:data.x, :data.y) begin visual(Lines) end)
        @test timedwait(() -> state(window) == "drawn", 60) === :ok
    finally
        close_workspace!(workspace)
    end

    ## The view keeps the path of the file in `databrowser.toml`, so it draws the plot again after
    ## the workspace opens again.
    workspace = open_workspace(project)
    try
        @test file() == "plots/plot.jl"
        DataBrowserCore.wait_workspace_idle!(workspace)
        workspace["views/table/state/selection"] = ["a"]
        window = open_window(workspace)
        @test timedwait(() -> state(window) == "drawn", 60) === :ok
        ## A closed window draws nothing more.
        close(window)
        last = window.figure
        workspace["views/table/state/selection"] = ["b"]
        sleep(1)
        @test window.figure == last
    finally
        close_workspace!(workspace)
    end
end

@testitem "an edit in the plot editor of a plot that waits for a run is part of its figure" setup=[PlotEditorTests, PlotWindows] begin
    sweeps = [EditorTestSweep(name, "D1", [0.0, 1.0], [1.0, 2.0]) for name in ("a", "b")]
    workspace = open_workspace(EditorTestProject(EditorTestSource(sweeps), mktempdir()))
    run_is(state) = read(workspace, "views/plot/run").state == state
    waits(f) = timedwait(f, 60; pollint=0.01) === :ok
    add_layer(window, type) = editor_command(window, Dict("cmd" => "add_layer", "plottype_expr" => type))
    try
        DataBrowserCore.wait_workspace_idle!(workspace)
        workspace.views["table"] = DataBrowserCore.MetadataTable()
        workspace["views/table/state/selection"] = ["a"]
        plot = @plot mapping(:data.x, :data.y) begin visual(Lines) end
        workspace.views["plot"] = GraficoView(plot)
        workspace["views/plot/input/items"] = "views/table/output/selection"
        view = workspace.views["plot"]
        window = open_window(workspace)
        @test waits(() -> figure(window) !== nothing)
        kept = window.figure
        DataBrowserCore.send(view, DataBrowserCore.Stop())
        @test run_is("current")

        add_layer(window, "Scatter")
        @test waits(() -> occursin("Scatter", join(readlines(joinpath(workspace.folder, "plots", "plot.jl")))))
        sleep(1)
        @test run_is("current")
        @test figure(window) == kept
        ## The edit says nothing about other items that the user selected before it.
        workspace["views/table/state/selection"] = ["b"]
        @test waits(() -> run_is("behind"))
        add_layer(window, "Lines")
        sleep(1)
        @test run_is("behind")
        @test figure(window) == kept
        DataBrowserCore.send(view, DataBrowserCore.Run())
        @test waits(() -> !in(figure(window), (kept, nothing)) && run_is("current"))
    finally
        close_workspace!(workspace)
    end
end

@testitem "an edit in the plot editor of one window shows in the other windows, in the same figure" setup=[PlotEditorTests, PlotWindows] begin
    workspace = open_workspace(EditorTestProject(EditorTestSource(EditorTestSweep[]), mktempdir()))
    waits(f) = timedwait(f, 60; pollint=0.01) === :ok
    try
        workspace.views["plot"] = GraficoView(@plot mapping(1:3, [2.0, 4.0, 6.0]) begin visual(Lines) end)
        edited, other = open_window(workspace), open_window(workspace; size=nothing)
        @test waits(() -> figure(edited) !== nothing && figure(other) !== nothing)
        kept = (edited.figure, other.figure)
        ## The first edit makes the file of the plot, and the second one changes it.
        for type in ("Scatter", "Lines")
            before = other.count
            editor_command(edited, Dict("cmd" => "add_layer", "plottype_expr" => type))
            @test waits() do
                tell(other, DataBrowserPlots.Drawn(other.number, other.count))
                other.count > before
            end
        end
        sleep(1)
        @test (figure(edited), figure(other)) == kept
    finally
        close_workspace!(workspace)
    end
end

@testitem "the user picks one of several plots, and the plot editor changes that one" setup=[PlotEditorTests, PlotWindows] begin
    using DataBrowserCore: Address
    folder = mktempdir()
    project = EditorTestProject(EditorTestSource(EditorTestSweep[]), folder)
    workspace = open_workspace(project)
    waits(f) = timedwait(f, 60; pollint=0.01) === :ok
    lines = "@plot mapping(1:3, [2.0, 4.0, 6.0]) begin visual(Lines) end"
    choices(workspace) = (table = read(workspace, "views/plot/code").table; [String(label) => picked for (label, picked) in zip(table.label, table.picked)])
    try
        mkpath(joinpath(folder, "plots"))
        write(joinpath(folder, "plots", "a.jl"), lines)
        workspace.views["plot"] = GraficoView()
        workspace["views/plot/code"] = [Address("files/plots/a.jl"), @plot mapping(1:3, [2.0, 4.0, 6.0]) begin visual(Lines) end]
        workspace["views/plot/state/choice"] = "plot"
        @test choices(workspace) == ["a.jl" => false, "plot" => true]
        window = open_window(workspace)
        @test waits(() -> figure(window) !== nothing)
        editor_command(window, Dict("cmd" => "add_layer", "plottype_expr" => "Scatter"))
        @test waits(() -> choices(workspace) == ["a.jl" => false, "plot.jl" => true])
        @test occursin("Scatter", read(joinpath(folder, "plots", "plot.jl"), String))
        workspace["views/plot/state/choice"] = "a.jl"
        shown() = string(workspace["views/plot/output"].plot)
        @test !occursin("Scatter", shown())
        @test read(joinpath(folder, "plots", "a.jl"), String) == lines
    finally
        close_workspace!(workspace)
    end
    ## The files and the picked one are there after the workspace opens again.
    workspace = open_workspace(project)
    try
        @test choices(workspace) == ["a.jl" => true, "plot.jl" => false]
    finally
        close_workspace!(workspace)
    end
end

@testitem "a copy of a view keeps the plot that a script made" setup=[PlotEditorTests, PlotWindows] begin
    workspace = open_workspace(EditorTestProject(EditorTestSource(EditorTestSweep[]), mktempdir()))
    try
        workspace.views["plot"] = GraficoView(@plot mapping(1:3, [2.0, 4.0, 6.0]) begin visual(Lines) end)
        workspace["views/plot/state/label"] = "Line"
        workspace.views["copy"] = workspace.views["plot"]
        code(view) = only(read(workspace, "views/$view/code").table.text)
        @test code("copy") == code("plot") && occursin("Lines", code("copy"))
        @test workspace["views/copy/state/label"] == "Line"
        declare_states(workspace)
        workspace["views/copy/state/limits"] = Dict("1,1" => [0.0, 0.0, 1.0, 1.0])
        @test isempty(workspace["views/plot/state/limits"])
    finally
        close_workspace!(workspace)
    end
end

@testitem "the plot editor writes no file for a project that saves nothing" setup=[PlotEditorTests, PlotWindows] begin
    sweeps = [EditorTestSweep("a", "D1", [0.0, 1.0], [1.0, 2.0])]
    folder = mktempdir()
    workspace = open_workspace(EditorTestProject(EditorTestSource(sweeps), folder, false))
    code() = only(read(workspace, "views/plot/code").table.text)
    try
        DataBrowserCore.wait_workspace_idle!(workspace)
        workspace.views["plot"] = GraficoView()
        workspace["views/plot/input/items"] = ["items/a"]
        window = open_window(workspace)
        @test timedwait(() -> state(window) == "drawn", 60) === :ok
        editor_command(window, Dict("cmd" => "add_layer", "plottype_expr" => "Scatter"))
        @test timedwait(() -> occursin("Scatter", code()), 60) === :ok
        @test isempty(readdir(folder))
    finally
        close_workspace!(workspace)
    end
end

@testitem "only a plot that its code gives again is saved as a file" setup=[PlotEditorTests, PlotWindows] begin
    @test DataBrowserPlots.faithful_code(@plot mapping(:data.V, :data.I) * visual(Lines)) isa String
    # A table made outside `@plot` prints as a comment, so its code gives another plot.
    table = (; x=[1, 2], y=[3, 4])
    @test DataBrowserPlots.faithful_code(@plot data(table) * mapping(:x, :y) * visual(Lines)) === nothing
end

@testitem "a closed workspace takes the plots of its files with it" setup=[PlotEditorTests, PlotWindows] begin
    kept = length(DataBrowserPlots.PLOT_FILES)
    @test all(_ -> plot_of_closed_workspace(mktempdir()) isa Grafico.Graphic, 1:10)
    ## The timers of a closed workspace end within a second. An idle thread also keeps its last task, and with
    ## it the workspace of that task, until it runs another one.
    sleep(2)
    foreach(wait, [Threads.@spawn(sum(rand(10^6))) for _ in 1:200])
    GC.gc(true)
    ## Workspaces of the tests above can leave too.
    @test length(DataBrowserPlots.PLOT_FILES) <= kept
end

@testitem "a zoom counts from the moment the plot appears" setup=[PlotEditorTests, PlotWindows] begin
    workspace = open_workspace(EditorTestProject(EditorTestSource(EditorTestSweep[]), mktempdir(), false))
    ## The client scrolls over the plot as soon as it has the first message of the figure, as `web/window.js` of WgpuMakie does: the kind of each event, then three numbers.
    move, scroll = (2, 0, 200, 150), (9, 0, 0, 1)
    function scroll_at_once(window, message)
        message isa DataBrowserPlots.Draw && window.count == 1 || return
        tell(window, DataBrowserPlots.Drawn(window.number, 1))
        for event in (move, scroll)
            tell(window, DataBrowserPlots.Input(window.number, collect(reinterpret(UInt8, Float64[event...]))))
        end
    end
    try
        plot = @plot mapping([1.0, 2.0, 3.0], [2.0, 4.0, 6.0]) begin visual(Lines) end
        workspace.views["plot"] = GraficoView(plot)
        open_window(workspace; each=scroll_at_once)
        @test timedwait(() -> !isempty(workspace["views/plot/state/limits"]), 60) === :ok
    finally
        close_workspace!(workspace)
    end
end

@testitem "all windows of a plot show one figure, with the size that a window gave last" setup=[PlotEditorTests, PlotWindows] begin
    using DataBrowserCore: output
    using WgpuMakie
    using Makie: Axis, Rect2d
    workspace = open_workspace(EditorTestProject(EditorTestSource(EditorTestSweep[]), mktempdir(), false))
    waits(f) = timedwait(f, 60; pollint=0.01) === :ok
    axis(figure) = only(block for block in figure.content if block isa Axis)
    try
        plot = @plot mapping([1.0, 2.0, 3.0], [2.0, 4.0, 6.0]) begin visual(Lines) end
        workspace.views["plot"] = GraficoView(plot)
        view = workspace.views["plot"]
        computer = open_window(workspace; size=[600, 400])
        @test waits(() -> state(computer) == "drawn")
        shown = computer.window.host.plot.figure
        automatic = axis(shown).targetlimits[]
        @lock WgpuMakie.FIGURE_LOCK axis(shown).targetlimits[] = Rect2d(2, 2, 1, 3)

        ## A phone opens the view: the figure gets its size, and keeps the zoom of the computer.
        phone = open_window(workspace; size=[300, 500])
        @test waits(() -> state(phone) == "drawn" && size(shown.scene) == (300, 500))
        @test phone.window.host.plot.figure === shown
        @test axis(shown).targetlimits[] == Rect2d(2, 2, 1, 3)
        ## The viewer on the computer still tells its old size.
        tell(computer, DataBrowserPlots.Input(computer.number, collect(reinterpret(UInt8, Float64[1, 0, 600, 400]))))
        sleep(0.5)
        @test size(shown.scene) == (300, 500)

        ## A script gets a figure of its own, without the size and the zoom of the windows.
        own = output(view).figure
        @test own !== shown && own !== output(view).figure
        @test size(own.scene) != (300, 500) && axis(own).targetlimits[] ≈ automatic

        close(computer)
        workspace["views/plot/state/limits"] = Dict()
        @test waits(() -> axis(shown).targetlimits[] ≈ automatic)
        @test phone.window.host.plot.figure === shown && isopen(shown.scene)
    finally
        close_workspace!(workspace)
    end
end

@testitem "an edit that adds a colorbar beside the axis draws, and later zooms are saved" setup=[PlotEditorTests, PlotWindows] begin
    using WgpuMakie
    using Makie: Axis, Colorbar, Rect2d
    workspace = open_workspace(EditorTestProject(EditorTestSource(EditorTestSweep[]), mktempdir(), false))
    try
        plot = @plot mapping([1.0, 2.0, 3.0], [2.0, 4.0, 6.0]) begin visual(Scatter) end
        workspace.views["plot"] = GraficoView(plot)
        window = open_window(workspace)
        @test timedwait(() -> state(window) == "drawn", 60) === :ok
        editor_command(window, Dict("cmd" => "set_mapping", "layer_id" => nothing, "role" => "color", "value_expr" => "[1.0, 2.0, 3.0]"))
        @test editor_command(window, Dict("cmd" => "read_state"))["error"] === nothing
        @test any(block -> block isa Colorbar, blocks(window))
        limits() = workspace["views/plot/state/limits"]
        @test isempty(limits())
        axis = only(block for block in blocks(window) if block isa Axis)
        @lock WgpuMakie.FIGURE_LOCK axis.targetlimits[] = Rect2d(1, 2, 1, 3)
        @test only(values(limits())) == [1, 2, 2, 5]
    finally
        close_workspace!(workspace)
    end
end
