@testsetup module FittingTests

using Test, DataBrowserAPI, DataBrowserCore, DataBrowserPlots, Grafico, Makie

average(values) = sum(values) / length(values)

# The contact resistance `Rc` and the sheet resistance `Rsh` of the devices of a chip, from the
# resistance `R` and the gap of each device by least squares, as `R = 2Rc + Rsh * gap`, with the
# line at each gap.
function contacts(gap, R)
    Rsh = sum((gap .- average(gap)) .* (R .- average(R))) / sum(abs2, gap .- average(gap))
    Rc = (average(R) - Rsh * average(gap)) / 2
    return (; gap, R=2Rc .+ Rsh .* gap, Rc, Rsh)
end

struct FitTestDevice <: AbstractDataItem
    name::String
    chip::String
    gap::Float64
    R::Float64
end
DataBrowserAPI.id(device::FitTestDevice) = device.name
DataBrowserAPI.metadata(device::FitTestDevice) =
    Dict{Symbol,Any}(:Chip => device.chip, :Wafer => "W$(device.chip)", :gap => device.gap, :R => device.R)
DataBrowserAPI.data(device::FitTestDevice) = (R=[device.R],)

DataBrowserAPI.reconstruct(::Type{FitTestDevice}, name::AbstractString, data, metadata::Dict) =
    FitTestDevice(name, metadata[:Chip], metadata[:gap], only(data.R))

# A workspace of the devices.
struct FitTestProject <: DataBrowserAPI.AbstractProject
    source::DataBrowserAPI.AbstractDataSource
end
DataBrowserAPI.sources(project::FitTestProject) = [project.source]
DataBrowserAPI.eager(::FitTestProject, ::DataBrowserAPI.AbstractDataItem) = true
struct FitTestSource <: DataBrowserAPI.AbstractDataSource
    devices::Vector{FitTestDevice}
end
# One file for each device.
struct FitTestFile <: DataBrowserAPI.AbstractDataSourceItem
    device::FitTestDevice
end
DataBrowserAPI.project_name(::FitTestProject) = "fits"
DataBrowserAPI.id(::FitTestSource) = "devices"
DataBrowserAPI.label(::FitTestSource) = "devices"
DataBrowserAPI.watch_source(source::FitTestSource, on_change; cancel_token) = on_change(DataBrowserAPI.SourceChanges(FitTestFile.(source.devices); complete=true))
DataBrowserAPI.id(file::FitTestFile) = file.device.name
DataBrowserAPI.label(file::FitTestFile) = file.device.name
DataBrowserAPI.fingerprint(::FitTestFile) = 1
DataBrowserAPI.read(::FitTestProject, ::FitTestSource, file::FitTestFile) = file.device

const W = DataBrowserCore.Workspace

# `f(workspace, ids)` for a workspace of `devices`, with the ids of all of them.
function in_workspace(f, devices)
    workspace = W.open_workspace(FitTestProject(FitTestSource(devices)); cache=false)
    try
        W.wait_workspace_idle!(workspace)
        return f(workspace, [device.name for device in devices])
    finally
        W.close_workspace!(workspace)
    end
end

# Two chips with exact lines: R = 2 * 300 + 100 * gap and R = 2 * 50 + 100 * gap.
const CHIPS = [FitTestDevice("$chip$gap", chip, gap, 2Rc + 100gap)
    for (chip, Rc) in (("A", 300), ("B", 50)) for gap in (5.0, 10.0, 20.0)]

axis(drawn) = only(filter(c -> c isa Axis, drawn.content))

const fit_calls = Ref(0)
counted_contacts(gap, R) = (fit_calls[] += 1; contacts(gap, R))

half_range(values) = (maximum(values) - minimum(values)) / 2

export @plot, CHIPS, Errorbars, FitTestDevice, Legend, Lines, Point2f, R, Scatter, apply, average, axis, binned, contacts, content, counted_contacts, data, figure, fit_calls, half_range, in_workspace, label, legend, mapping, plot, plots, scales, visual

end

@testitem "a fit draws one curve for each group, and the legend text reads each group's values" setup=[FittingTests] begin
    plot = @plot mapping(:gap, :R; color=binned(:Chip)) begin
        visual(Scatter)
        fitted = apply([:gap, :R] => contacts)
        fitted * visual(Lines)
        legend(color = "$(:Chip) on $(:Wafer): $(round(fitted.Rc))")
    end
    legend = in_workspace((workspace, devices) -> only(filter(c -> c isa Legend, DataBrowserPlots.figure(plot, workspace, devices).content)), CHIPS)
    @test [entry.label[] for (_, entries) in legend.entrygroups[] for entry in entries] == ["A on WA: 300.0", "B on WB: 50.0"]
end

@testitem "a fit is computed for each group, again when its function changes and not when its palette does" setup=[FittingTests] begin
    in_workspace(CHIPS) do workspace, devices
        plot(palette) = @plot mapping(:gap, :R; color=binned(:Chip)) begin
            fitted = apply([:gap, :R] => counted_contacts)
            fitted * visual(Lines)
            scales(color = (; palette))
            legend(color = "$(round(fitted.Rc))")
        end
        labels(drawn) = [entry.label[] for (_, entries) in only(filter(c -> c isa Legend, drawn.content)).entrygroups[] for entry in entries]
        @test labels(DataBrowserPlots.figure(plot([:red, :blue]), workspace, devices)) == ["300.0", "50.0"]
        @test fit_calls[] == 2
        fit_calls[] = 0
        DataBrowserPlots.figure(plot([:green, :orange]), workspace, devices)
        @test fit_calls[] == 0
        # A new fit, R = Rc + Rsh * gap, gives each chip twice the Rc.
        @eval FittingTests counted_contacts(gap, R) = (fit_calls[] += 1; c = contacts(gap, R); (; c..., Rc=2c.Rc))
        @test labels(DataBrowserPlots.figure(plot([:red, :blue]), workspace, devices)) == ["600.0", "100.0"]
    end
end

@testitem "a fit takes the rows of the header's own table" setup=[FittingTests] begin
    rows = [(gap=g, R=2 * 300 + 100g) for g in (5.0, 10.0, 20.0)]
    plot = @plot data(rows) * mapping(:gap, :R) begin
        apply([:gap, :R] => contacts) * visual(Lines)
    end
    curve = only(p for p in axis(figure(plot)).scene.plots if p isa Lines)[1][]
    @test first(curve) ≈ Point2f(5, 1100)
end

@testitem "a fit line changes the points as any line does" setup=[FittingTests] begin
    # Without color, the two chips are one group: Rc is their mean, 175.
    plot = @plot mapping(:gap, :R; color=binned(:Chip)) begin
        mapping(; color=nothing) * apply([:gap, :R] => contacts) * visual(Lines)
    end
    curve = in_workspace((workspace, devices) -> only(p for p in axis(DataBrowserPlots.figure(plot, workspace, devices)).scene.plots if p isa Lines)[1][], CHIPS)
    @test first(curve) ≈ Point2f(5, 850)
end

@testitem "a line maps the columns of an apply over the items" setup=[FittingTests] begin
    in_workspace([FitTestDevice("$chip$gap$R", chip, gap, R) for chip in ("A", "B") for gap in (5.0, 10.0) for R in (1.0, 3.0)]) do workspace, devices
        plot = @plot mapping(:gap, :R; color=binned(:Chip), group=:gap) begin
            result = apply(:R => (R -> (; R=average(R), half_range=half_range(R))))
            result * visual(Scatter)
            mapping(result.gap, result.R, result.half_range) * visual(Errorbars)
        end
        drawn = DataBrowserPlots.figure(plot, workspace, devices)
        plots(type, drawn=drawn) = [p for p in axis(drawn).scene.plots if p isa type]
        @test sort(Tuple.(reduce(vcat, [p[1][] for p in plots(Scatter)]))) == [(5.0, 2.0), (5.0, 2.0), (10.0, 2.0), (10.0, 2.0)]
        @test length(plots(Errorbars)) == 2
        # Limits that remove every point leave nothing to draw.
        plot = @plot mapping(:gap, :R) begin
            apply(:R => average) * visual(Lines)
            scales(y = (; limits = (10, nothing)))
        end
        @test_throws ErrorException DataBrowserPlots.figure(plot, workspace, devices)
    end
end
