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

# The output of the view `plot`, which the client window `w` follows.
const OUTPUT = "view/plot/output"

# Confirm the messages of the window `w`, as DataBrowserLive does once it has drawn them.
function confirm(windows)
    window = DataBrowserPlots.client_window(windows, "w")
    reply = read(window, OUTPUT)
    DataBrowserCore.write!(window, OUTPUT, Dict("confirmed" => reply.total, "opened" => reply.opened))
end

# Send the event of the mouse to the window `w`, as `web/page.js` of WgpuMakie does: its kind, then three numbers.
function page_input(windows, event...)
    window = DataBrowserPlots.client_window(windows, "w")
    DataBrowserCore.write!(window, OUTPUT, Dict("input" => collect(reinterpret(UInt8, Float64[event...])), "opened" => read(window, OUTPUT).opened))
end
const MOVE, SCROLL = 2, 9

# Run `command` on the plot of the window `w`, as a control of the plot editor does.
function editor_command(windows, command)
    figure = windows.windows["w"].figure.screen.figure
    return @lock WgpuMakie.FIGURE_LOCK Grafico.editor(figure)(command)
end

# The plot of the file of a new plot, read in a workspace that is closed and no longer used.
function plot_of_closed_workspace(folder::AbstractString)::Grafico.Graphic
    workspace = open_workspace(EditorTestProject(EditorTestSource(EditorTestSweep[]), folder))
    mkpath(joinpath(folder, "plots"))
    write(joinpath(folder, "plots", "a.jl"), "@plot mapping(1:3, [2.0, 4.0, 6.0]) begin visual(Lines) end\n")
    plot = DataBrowserPlots.read_plot_file(workspace, "plots/a.jl")
    close_workspace!(workspace)
    return plot
end

export @plot, DataBrowserCore, EditorTestProject, EditorTestSource, EditorTestSweep, Grafico, Graphic, Lines, MOVE, OUTPUT, SCROLL, Scatter, Selection, close_workspace!, confirm, data, editor_command, height, id, items, mapping, open_workspace, page_input, plot_of_closed_workspace, subscribe, text, views, visual, visualize!, wait_workspace_idle!, width

end

@testitem "a plot built in the plot editor draws the items of its view, and is saved in its file" setup=[PlotEditorTests] begin
    sweeps = [EditorTestSweep("a", "D1", [0.0, 1.0], [1.0, 2.0]), EditorTestSweep("b", "D2", [0.0, 1.0, 2.0], [3.0, 4.0, 5.0])]
    project = EditorTestProject(EditorTestSource(sweeps), mktempdir())
    workspace = open_workspace(project)
    windows = DataBrowserPlots.plot_windows(workspace)
    window() = DataBrowserPlots.client_window(windows, "w")
    state() = read(window(), OUTPUT).state
    file() = @lock workspace.views.lock workspace.views.values["view/plot/state/file"]
    code() = read(joinpath(project.folder, file()), String)
    # The number of messages before the figure of the window, which a new figure increases.
    figure() = read(window(), OUTPUT).start
    open_window() = DataBrowserCore.subscribe(_ -> nothing, window(), OUTPUT; width=400, height=300)
    try
        DataBrowserCore.Workspace.wait_workspace_idle!(workspace)
        workspace["shown"] = Selection(["a", "b"])
        visualize!(workspace, GraficoView(; items="item/shown"); id="plot")
        open_window()

        ## A view without a plot draws an empty one, which has no lines, so its figure opens with the plot
        ## editor, a second figure. The editor lists the paths of the items: their metadata and the columns of their data.
        @test timedwait(() -> state() == "drawn", 60) === :ok
        @test file() == ""
        @test read(workspace, "view/plot/label").text == "Plot"
        @test read(window(), OUTPUT).editing
        controls = DataBrowserCore.subscribe(_ -> nothing, window(), "$OUTPUT/editor"; width=300, height=300)
        @test timedwait(() -> !isempty(read(window(), "$OUTPUT/editor").messages), 60) === :ok
        @test issubset(["data.x", "data.y", "device", "label"], editor_command(windows, Dict("cmd" => "read_state"))["available_columns"])

        ## Once the user closes the plot editor, the figure of other items keeps it closed, although the
        ## plot still has no lines.
        drawn = figure()
        DataBrowserCore.write!(window(), OUTPUT, Dict("editing" => false))
        close(controls)
        workspace["shown"] = Selection(["b"])
        @test timedwait(() -> figure() != drawn && state() == "drawn", 60) === :ok
        @test !read(window(), OUTPUT).editing
        drawn = figure()
        workspace["shown"] = Selection(["a", "b"])
        @test timedwait(() -> figure() != drawn && state() == "drawn", 60) === :ok

        ## Each edit draws in the same figure, and the code of the edited plot goes to the file.
        drawn = figure()
        editor_command(windows, Dict("cmd" => "set_mapping", "layer_id" => nothing, "role" => "x", "value_expr" => ":data.x"))
        editor_command(windows, Dict("cmd" => "set_mapping", "layer_id" => nothing, "role" => "y", "value_expr" => ":data.y"))
        editor_command(windows, Dict("cmd" => "add_layer", "plottype_expr" => "Scatter"))
        ## The first edit writes the code to a new file.
        ## The code names the plot type as `repr` does in the module `Main`: `Scatter` when `Main`
        ## has `using Makie`, else `Makie.Scatter`.
        @test timedwait(() -> file() == "plots/plot.jl" && occursin(r"visual\((Makie\.)?Scatter\)", code()), 60) === :ok
        @test DataBrowserPlots.read_plot_file(workspace, file()) isa Grafico.Graphic
        @test occursin("mapping(x = :data.x, y = :data.y)", code())
        sleep(1)
        @test state() == "drawn"
        @test figure() == drawn

        ## A change of the items draws the plot of the file in a new figure.
        workspace["shown"] = Selection(["b"])
        @test timedwait(() -> figure() != drawn && state() == "drawn", 60) === :ok

        ## A change of the file, as from a text editor, draws its plot in a new figure.
        drawn = figure()
        DataBrowserPlots.write_plot_file(workspace, file(), @plot mapping(:data.x, :data.y) begin visual(Lines) end)
        @test timedwait(() -> figure() != drawn && state() == "drawn", 60) === :ok
        ## Code that fails shows its error in the status.
        write(joinpath(project.folder, file()), "@plot mapping(:data.x) begin")
        @test timedwait(() -> state() == "failed", 60) === :ok
        DataBrowserPlots.write_plot_file(workspace, file(), @plot mapping(:data.x, :data.y) begin visual(Lines) end)
        @test timedwait(() -> state() == "drawn", 60) === :ok
    finally
        close(windows)
        close_workspace!(workspace)
    end

    ## The view keeps the path of the file in `databrowser.toml`, so it draws the plot again after
    ## the workspace opens again.
    workspace = open_workspace(project)
    windows = DataBrowserPlots.plot_windows(workspace)
    try
        @test file() == "plots/plot.jl"
        DataBrowserCore.Workspace.wait_workspace_idle!(workspace)
        workspace["shown"] = Selection(["a"])
        watch = open_window()
        @test timedwait(() -> state() == "drawn", 60) === :ok
        ## The end of the subscription closes the window.
        close(watch)
        @test_throws ErrorException state()
    finally
        close(windows)
        close_workspace!(workspace)
    end
end

@testitem "an edit in the plot editor of a plot that waits for a run is part of its figure" setup=[PlotEditorTests] begin
    sweeps = [EditorTestSweep(name, "D1", [0.0, 1.0], [1.0, 2.0]) for name in ("a", "b")]
    workspace = open_workspace(EditorTestProject(EditorTestSource(sweeps), mktempdir()))
    windows = DataBrowserPlots.plot_windows(workspace)
    window = DataBrowserPlots.client_window(windows, "w")
    figure() = (now = read(window, OUTPUT); now.state == "drawn" ? now.start : -1)
    state() = read(workspace, "view/plot/run").state
    waits(f) = timedwait(f, 60; pollint=0.01) === :ok
    add_layer(type) = editor_command(windows, Dict("cmd" => "add_layer", "plottype_expr" => type))
    try
        DataBrowserCore.Workspace.wait_workspace_idle!(workspace)
        workspace["shown"] = Selection(["a"])
        plot = @plot mapping(:data.x, :data.y) begin visual(Lines) end
        view = visualize!(workspace, GraficoView(plot; items="item/shown"); id="plot")
        DataBrowserCore.subscribe(_ -> nothing, window, OUTPUT; width=400, height=300)
        @test waits(() -> figure() >= 0)
        first = figure()
        DataBrowserCore.write!(workspace, "view/plot/run", "single")
        @test waits(() -> figure() > first && state() == "current")
        kept = figure()

        add_layer("Scatter")
        @test waits(() -> occursin("Scatter", join(readlines(joinpath(workspace.folder, "plots", "plot.jl")))))
        sleep(1)
        @test state() == "current"
        @test figure() == kept
        ## The edit says nothing about other items that the user selected before it.
        workspace["shown"] = Selection(["b"])
        @test waits(() -> state() == "behind")
        add_layer("Lines")
        sleep(1)
        @test state() == "behind"
        @test figure() == kept
        DataBrowserCore.send(view, DataBrowserCore.Start())
        @test waits(() -> figure() > kept && state() == "current")
    finally
        close(windows)
        close_workspace!(workspace)
    end
end

@testitem "the plot editor writes no file for a project that saves nothing" setup=[PlotEditorTests] begin
    sweeps = [EditorTestSweep("a", "D1", [0.0, 1.0], [1.0, 2.0])]
    folder = mktempdir()
    workspace = open_workspace(EditorTestProject(EditorTestSource(sweeps), folder, false))
    windows = DataBrowserPlots.plot_windows(workspace)
    state() = read(DataBrowserPlots.client_window(windows, "w"), OUTPUT).state
    plot() = @lock workspace.views.lock get(workspace.views.values, "view/plot/state/plot", nothing)
    try
        DataBrowserCore.Workspace.wait_workspace_idle!(workspace)
        visualize!(workspace, GraficoView(; items=["item/a"]); id="plot")
        DataBrowserCore.subscribe(_ -> nothing, DataBrowserPlots.client_window(windows, "w"), OUTPUT; width=400, height=300)
        @test timedwait(() -> state() == "drawn", 60) === :ok
        editor_command(windows, Dict("cmd" => "add_layer", "plottype_expr" => "Scatter"))
        @test timedwait(() -> plot() isa Graphic && occursin("Scatter", repr(plot())), 60) === :ok
        @test isempty(readdir(folder))
    finally
        close(windows)
        close_workspace!(workspace)
    end
end

@testitem "only a plot that its code gives again is saved as a file" setup=[PlotEditorTests] begin
    @test DataBrowserPlots.faithful_code(@plot mapping(:data.V, :data.I) * visual(Lines)) isa String
    # A table made outside `@plot` prints as a comment, so its code gives another plot.
    table = (; x=[1, 2], y=[3, 4])
    @test DataBrowserPlots.faithful_code(@plot data(table) * mapping(:x, :y) * visual(Lines)) === nothing
end

@testitem "a closed workspace takes the plots of its files with it" setup=[PlotEditorTests] begin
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

@testitem "a zoom counts from the moment the plot appears" setup=[PlotEditorTests] begin
    workspace = open_workspace(EditorTestProject(EditorTestSource(EditorTestSweep[]), mktempdir(), false))
    windows = DataBrowserPlots.plot_windows(workspace)
    window = DataBrowserPlots.client_window(windows, "w")
    zoomed, received = Ref(false), Ref(0)
    ## The client scrolls over the plot as soon as it has the first messages of the figure. It gets each message once, without a read.
    function scroll_at_once(reply)
        received[] += length(reply.messages)
        (zoomed[] || reply.total == 0) && return
        zoomed[] = true
        confirm(windows)
        page_input(windows, MOVE, 0, 200, 150)
        page_input(windows, SCROLL, 0, 0, 1)
    end
    try
        plot = @plot mapping([1.0, 2.0, 3.0], [2.0, 4.0, 6.0]) begin visual(Lines) end
        visualize!(workspace, GraficoView(; plot); id="plot")
        DataBrowserCore.subscribe(scroll_at_once, window, OUTPUT; width=400, height=300)
        @test timedwait(() -> !isempty(DataBrowserCore.Workspace.current_view(workspace, "plot").limits), 60) === :ok
        @test timedwait(() -> received[] == read(window, OUTPUT).total, 60) === :ok
    finally
        close(windows)
        close_workspace!(workspace)
    end
end

@testitem "a zoom in one window moves the open figure of another window" setup=[PlotEditorTests] begin
    using WgpuMakie
    using Makie: Axis, Rect2d, reset_limits!
    workspace = open_workspace(EditorTestProject(EditorTestSource(EditorTestSweep[]), mktempdir(), false))
    windows = DataBrowserPlots.plot_windows(workspace)
    ## The windows of a phone and of a computer, which have different sizes.
    open_window(id, width) = (window = DataBrowserPlots.client_window(windows, id); DataBrowserCore.subscribe(_ -> nothing, window, OUTPUT; width, height=300); window)
    wait_for(f) = @test timedwait(f, 60) === :ok
    try
        plot = @plot mapping([1.0, 2.0, 3.0], [2.0, 4.0, 6.0]) begin visual(Lines) end
        visualize!(workspace, GraficoView(; plot); id="plot")
        phone, computer = open_window("phone", 300), open_window("computer", 600)
        axis(id) = only(block for block in windows.windows[id].figure.screen.figure.content if block isa Axis)
        limits(id) = axis(id).targetlimits[]
        wait_for(() -> all(window -> read(window, OUTPUT).state == "drawn", (phone, computer)))
        start, automatic = read(computer, OUTPUT).start, limits("computer")
        for step in 1:20
            @lock WgpuMakie.FIGURE_LOCK axis("phone").targetlimits[] = Rect2d(1 + step / 20, 2, 1, 3)
        end
        wait_for(() -> limits("computer") == Rect2d(2, 2, 1, 3))
        @lock WgpuMakie.FIGURE_LOCK reset_limits!(axis("phone"))
        wait_for(() -> limits("computer") ≈ automatic)
        @test read(computer, OUTPUT).start == start
    finally
        close(windows)
        close_workspace!(workspace)
    end
end

@testitem "an edit that adds a colorbar beside the axis draws, and later zooms are saved" setup=[PlotEditorTests] begin
    using WgpuMakie
    using Makie: Axis, Colorbar, Rect2d
    workspace = open_workspace(EditorTestProject(EditorTestSource(EditorTestSweep[]), mktempdir(), false))
    windows = DataBrowserPlots.plot_windows(workspace)
    window = DataBrowserPlots.client_window(windows, "w")
    try
        plot = @plot mapping([1.0, 2.0, 3.0], [2.0, 4.0, 6.0]) begin visual(Scatter) end
        visualize!(workspace, GraficoView(; plot); id="plot")
        DataBrowserCore.subscribe(_ -> nothing, window, OUTPUT; width=400, height=300)
        @test timedwait(() -> read(window, OUTPUT).state == "drawn", 60) === :ok
        editor_command(windows, Dict("cmd" => "set_mapping", "layer_id" => nothing, "role" => "color", "value_expr" => "[1.0, 2.0, 3.0]"))
        @test editor_command(windows, Dict("cmd" => "read_state"))["error"] === nothing
        content = windows.windows["w"].figure.screen.figure.content
        @test any(block -> block isa Colorbar, content)
        limits() = DataBrowserCore.Workspace.current_view(workspace, "plot").limits
        @test isempty(limits())
        axis = only(block for block in content if block isa Axis)
        @lock WgpuMakie.FIGURE_LOCK axis.targetlimits[] = Rect2d(1, 2, 1, 3)
        @test only(values(limits())) == [1, 2, 2, 5]
    finally
        close(windows)
        close_workspace!(workspace)
    end
end
