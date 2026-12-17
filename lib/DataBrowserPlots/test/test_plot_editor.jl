using Test, DataBrowserAPI, DataBrowserCore, DataBrowserPlots, Grafico, MsgPack, WgpuMakie

# Two sweeps, each with its device in its metadata and its points as data. No plot is registered
# for them, so a plot window shows them only once the user builds a plot in the plot editor.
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
end
DataBrowserAPI.sources(project::EditorTestProject) = [project.source]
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

# The messages of the window `w` that the client has not applied yet, decoded, after which the
# client confirms them all, as the viewer of DataBrowserLive does.
function editor_messages(windows)
    reply = read(windows, "plot/w/output")
    DataBrowserCore.write!(windows, "plot/w/confirmed", reply.total)
    ## Each message is one frame: its length in 4 bytes, then MessagePack.
    return [MsgPack.unpack(message[5:end]) for message in reply.messages]
end

# A command of the plot editor, as the viewer sends it when the user changes the plot.
editor_command(command) = DataBrowserCore.write!(windows_under_test[], "plot/w/input",
    MsgPack.pack(Dict("op" => "editor_command", "command" => command)))
const windows_under_test = Ref{Any}()

@testset "a plot built in the plot editor draws the items of its view and stays in the view" begin
    sweeps = [EditorTestSweep("a", "D1", [0.0, 1.0], [1.0, 2.0]), EditorTestSweep("b", "D2", [0.0, 1.0, 2.0], [3.0, 4.0, 5.0])]
    workspace = open_workspace(EditorTestProject(EditorTestSource(sweeps)); cache=false)
    windows = windows_under_test[] = DataBrowserPlots.plot_windows(workspace)
    try
        DataBrowserCore.Workspace.wait_workspace_idle!(workspace)
        workspace["shown"] = Selection(["a", "b"])
        visualize!(workspace, PlotView(; items=workspace["shown"]); id="plot")
        state() = first(read(windows, "plot/w/status").fields).value
        plot() = @lock workspace.views.lock workspace.views.values["view/plot/state/plot"]
        DataBrowserCore.request(windows, "plot/w", "plot.open", Dict("view" => "plot", "width" => 400, "height" => 300))
        @test timedwait(() -> state() == "no plot", 60) === :ok

        ## A new plot has no lines, so its figure opens with the editor, which lists the paths of the
        ## items: their metadata and the columns of their data.
        DataBrowserCore.request(windows, "plot/w", "plot.new", Dict())
        @test timedwait(() -> state() == "drawn", 60) === :ok
        @test plot() isa Grafico.Graphic
        messages = editor_messages(windows)
        @test any(m -> get(m, "op", "") == "set_editor_visible" && m["visible"], messages)
        snapshot = last(m["state"] for m in messages if get(m, "op", "") == "sync_editor_state")
        @test issubset(["data.x", "data.y", "device", "label"], snapshot["available_columns"])

        ## Each edit draws in the same figure, and the view keeps the edited plot.
        editor_command(Dict("cmd" => "set_mapping", "layer_id" => nothing, "role" => "x", "value_expr" => ":data.x"))
        editor_command(Dict("cmd" => "set_mapping", "layer_id" => nothing, "role" => "y", "value_expr" => ":data.y"))
        editor_command(Dict("cmd" => "add_layer", "plottype_expr" => "Scatter"))
        @test timedwait(() -> occursin("visual(Scatter)", repr(plot())), 60) === :ok
        @test occursin("mapping(:data.x, :data.y)", repr(plot()))
        @test state() == "drawn"

        ## A change of the items draws the edited plot in a new figure.
        workspace["shown"] = Selection(["b"])
        @test timedwait(() -> state() == "drawn", 60) === :ok
        @test occursin("visual(Scatter)", repr(plot()))
    finally
        close(windows)
        close_workspace!(workspace)
    end
end
