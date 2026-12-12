using Test, DataBrowserAPI, DataBrowserCore, DataBrowserPlots, Grafico, Makie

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
DataBrowserAPI.read(::PlotTestProject, ::PlotTestSource, file::PlotTestFile) = file.trace

@testset "a registered plot draws the data and the metadata of each item" begin
    traces = [PlotTestTrace("a", "D1", [1.0, 2.0]), PlotTestTrace("b", "D2", [3.0, 4.0, 5.0])]
    project = PlotTestProject(PlotTestSource(traces))
    register_plot!(project, :PlotTestTrace; label="Traces",
        setup = (data, metadata) -> Figure(),
        draw = function (data, metadata, figure)
            axis = Axis(figure[1, 1]; title=join([m[:device] for m in metadata], ", "))
            foreach(d -> lines!(axis, d.y), data)
        end)
    workspace = open_workspace(project; cache=false)
    try
        ## The ids of the traces exist once the source has reported them.
        DataBrowserCore.Workspace.wait_workspace_idle!(workspace)
        plot = only(DataBrowserPlots.registered_plots(project, :PlotTestTrace))
        drawn = Grafico.figure(plot, workspace, ["b", "a"])
        axis = only(filter(c -> c isa Axis, drawn.content))
        @test axis.title[] == "D2, D1"
        @test [length(p[1][]) for p in axis.scene.plots if p isa Lines] == [3, 2]
    finally
        close_workspace!(workspace)
    end
end
