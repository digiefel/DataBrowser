@testsetup module PlotEditorTests

using Test, DataBrowserAPI, DataBrowserCore, DataBrowserPlots, Grafico, Makie, MsgPack, WgpuMakie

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
DataBrowserPlots.item_plots(::EditorTestProject, ::Type{EditorTestSweep}) = [ItemPlot("Sweeps",
    (data, metadata) -> Makie.Figure(),
    (data, metadata, figure) -> foreach(d -> Makie.lines(figure[1, 1], d.x, d.y), data))]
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

# The messages of the window `w` that the client has not applied yet, decoded, after which the
# client confirms them all, as the viewer of DataBrowserLive does.
function editor_messages(windows)
    window = DataBrowserPlots.client_window(windows, "w")
    reply = read(window, OUTPUT)
    DataBrowserCore.write!(window, OUTPUT, Dict("confirmed" => reply.total, "opened" => reply.opened))
    ## Each message is one frame: its length in 4 bytes, then MessagePack.
    return [MsgPack.unpack(message[5:end]) for message in reply.messages]
end

# Whether the last value of `set_editor_visible` that the window `w` sent becomes `visible`. The
# window sends one after the messages of each new figure; a new figure first gets the value of the
# screen that it starts with, then the one of the window.
function editor_visible_becomes(windows, visible::Bool)
    found = Bool[]
    timedwait(() -> (append!(found, [m["visible"] for m in editor_messages(windows) if get(m, "op", "") == "set_editor_visible"]);
        !isempty(found) && last(found) == visible), 30)
    return !isempty(found) && last(found) == visible
end

# A command of the plot editor, as the viewer sends it when the user changes the plot.
editor_command(command) = viewer_input(windows_under_test[], Dict("op" => "editor_command", "command" => command))

# Send `message` to the window `w`, as its viewer does.
function viewer_input(windows, message)
    window = DataBrowserPlots.client_window(windows, "w")
    DataBrowserCore.write!(window, OUTPUT, Dict("input" => MsgPack.pack(message), "opened" => read(window, OUTPUT).opened))
end
const windows_under_test = Ref{Any}()

# The plot of the file of a new plot, read in a workspace that is closed and no longer used.
function plot_of_closed_workspace(folder::AbstractString)::Grafico.Graphic
    workspace = open_workspace(EditorTestProject(EditorTestSource(EditorTestSweep[]), folder))
    mkpath(joinpath(folder, "plots"))
    write(joinpath(folder, "plots", "a.jl"), "@plot mapping(1:3, [2.0, 4.0, 6.0]) begin visual(Lines) end\n")
    plot = DataBrowserPlots.read_plot_file(workspace, "plots/a.jl")
    close_workspace!(workspace)
    return plot
end

export @plot, DataBrowserCore, EditorTestProject, EditorTestSource, EditorTestSweep, Grafico, Graphic, Lines, OUTPUT, Selection, close_workspace!, data, editor_command, editor_messages, editor_visible_becomes, height, id, items, mapping, open_workspace, plot_of_closed_workspace, subscribe, text, viewer_input, views, visual, visualize!, wait_workspace_idle!, width, windows_under_test

end

@testitem "a plot built in the plot editor draws the items of its view, and is saved in its file" setup=[PlotEditorTests] begin
    sweeps = [EditorTestSweep("a", "D1", [0.0, 1.0], [1.0, 2.0]), EditorTestSweep("b", "D2", [0.0, 1.0, 2.0], [3.0, 4.0, 5.0])]
    project = EditorTestProject(EditorTestSource(sweeps), mktempdir())
    workspace = open_workspace(project)
    windows = windows_under_test[] = DataBrowserPlots.plot_windows(workspace)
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

        ## A view without a plot draws an empty one, which has no lines, so its figure opens with
        ## the editor, which lists the paths of the items: their metadata and the columns of their data.
        @test timedwait(() -> state() == "drawn", 60) === :ok
        @test file() == ""
        @test read(workspace, "view/plot/label").text == "Plot"
        messages = editor_messages(windows)
        @test any(m -> get(m, "op", "") == "set_editor_visible" && m["visible"], messages)
        snapshot = last(m["state"] for m in messages if get(m, "op", "") == "sync_editor_state")
        @test issubset(["data.x", "data.y", "device", "label"], snapshot["available_columns"])

        ## Once the user closes the editor, the figure of other items keeps it closed, although the
        ## plot still has no lines.
        drawn = figure()
        viewer_input(windows, Dict("op" => "editor_visibility_changed", "visible" => false))
        sleep(1)
        workspace["shown"] = Selection(["b"])
        @test timedwait(() -> figure() != drawn && state() == "drawn", 60) === :ok
        @test editor_visible_becomes(windows, false)
        viewer_input(windows, Dict("op" => "editor_visibility_changed", "visible" => true))
        sleep(1)
        drawn = figure()
        workspace["shown"] = Selection(["a", "b"])
        @test timedwait(() -> figure() != drawn && state() == "drawn", 60) === :ok
        @test editor_visible_becomes(windows, true)

        ## Each edit draws in the same figure, and the code of the edited plot goes to the file.
        drawn = figure()
        editor_command(Dict("cmd" => "set_mapping", "layer_id" => nothing, "role" => "x", "value_expr" => ":data.x"))
        editor_command(Dict("cmd" => "set_mapping", "layer_id" => nothing, "role" => "y", "value_expr" => ":data.y"))
        editor_command(Dict("cmd" => "add_layer", "plottype_expr" => "Scatter"))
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
    windows = windows_under_test[] = DataBrowserPlots.plot_windows(workspace)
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

@testitem "a plot that the project draws with Makie has a plot editor" setup=[PlotEditorTests] begin
    project = EditorTestProject(EditorTestSource([EditorTestSweep("a", "D1", [0.0, 1.0], [1.0, 2.0])]), mktempdir(), false)
    workspace = open_workspace(project)
    windows = windows_under_test[] = DataBrowserPlots.plot_windows(workspace)
    try
        DataBrowserCore.Workspace.wait_workspace_idle!(workspace)
        visualize!(workspace, MakieView(; items=["item/a"]); id="plot")
        window = DataBrowserPlots.client_window(windows, "w")
        subscribe(_ -> nothing, window, OUTPUT; width=400, height=300)
        @test timedwait(() -> read(window, OUTPUT).state == "drawn", 60) === :ok
        editor_state() = last(m["state"] for m in editor_messages(windows) if get(m, "op", "") == "sync_editor_state")
        @test editor_state()["error"] === nothing
    finally
        close(windows)
        close_workspace!(workspace)
    end
end

@testitem "the plot editor writes no file for a project that saves nothing" setup=[PlotEditorTests] begin
    sweeps = [EditorTestSweep("a", "D1", [0.0, 1.0], [1.0, 2.0])]
    folder = mktempdir()
    workspace = open_workspace(EditorTestProject(EditorTestSource(sweeps), folder, false))
    windows = windows_under_test[] = DataBrowserPlots.plot_windows(workspace)
    state() = read(DataBrowserPlots.client_window(windows, "w"), OUTPUT).state
    plot() = @lock workspace.views.lock get(workspace.views.values, "view/plot/state/plot", nothing)
    try
        DataBrowserCore.Workspace.wait_workspace_idle!(workspace)
        visualize!(workspace, GraficoView(; items=["item/a"]); id="plot")
        DataBrowserCore.subscribe(_ -> nothing, DataBrowserPlots.client_window(windows, "w"), OUTPUT; width=400, height=300)
        @test timedwait(() -> state() == "drawn", 60) === :ok
        editor_command(Dict("cmd" => "add_layer", "plottype_expr" => "Scatter"))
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
    zoomed = Ref(false)
    ## The client scrolls over the plot as soon as it has the first messages of the figure.
    function scroll_at_once(_)
        reply = read(window, OUTPUT)
        (zoomed[] || reply.total == 0) && return
        zoomed[] = true
        editor_messages(windows)
        viewer_input(windows, Dict("op" => "pointer_event", "kind" => "scroll", "x" => 200.0, "y" => 150.0, "scroll" => [0.0, 1.0]))
    end
    try
        plot = @plot mapping([1.0, 2.0, 3.0], [2.0, 4.0, 6.0]) begin visual(Lines) end
        visualize!(workspace, GraficoView(; plot); id="plot")
        DataBrowserCore.subscribe(scroll_at_once, window, OUTPUT; width=400, height=300)
        @test timedwait(() -> !isempty(DataBrowserCore.Workspace.current_view(workspace, "plot").limits), 60) === :ok
    finally
        close(windows)
        close_workspace!(workspace)
    end
end
