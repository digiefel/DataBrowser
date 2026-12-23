using Makie: Makie, ABLines, Annotation, Arrows2D, Band, BarPlot, BoxPlot, Contour, CrossBar, Density, ECDFPlot, Errorbars, Heatmap, Hist, HLines, HSpan, Legend, LegendElement, LineElement, Lines, LineSegments, MarkerElement, MeshScatter, Point2, Point2f, Poly, PolyElement, QQNorm, QQPlot, RainClouds, Rangebars, Scatter, ScatterLines, Stairs, Stem, Violin, VLines, VSpan, Wireframe, to_value

# The scales that the legend shows: those of a role that it can show, whose `legend` setting is on, and
# that are no colours that a colorbar shows.
function legendable_scales(kind::Val, scales::ScaleDict{T}) where {T}
    found = ScaleDict{T}()
    for (key, scale) in scales
        scale_is_legendable(kind, key.role) && scale.settings[:legend]::Bool || continue
        key.role === :color && should_use_colorbar(scale) && continue
        found[key] = scale
    end
    return found
end

# Whether the legend shows a scale of `role`: categories of colours, markers, line styles and sizes, and the
# continuous sizes, through some of their values.
scale_is_legendable(::Val{:categorical}, role::Symbol) = role in (:color, :marker, :linestyle, :markersize, :linewidth)
scale_is_legendable(::Val{:continuous}, role::Symbol) = role in (:markersize, :linewidth)

datavalues_plotvalues_datalabels(channel, scale::CategoricalScale) = datavalues(scale), plotvalues(scale), datalabels(scale)
# The values that the legend shows of a continuous scale of sizes, the size of each, and their texts: those
# of the ticks of the scale.
function datavalues_plotvalues_datalabels(role::Symbol, scale::ContinuousScale)
    sizerange = scale.settings[:sizerange]::Tuple{Float64,Float64}
    s_extrema = collect(nonsingular_limits(scale.extrema))
    tickvalues, ticklabels = Makie.get_ticks(scale.settings[:ticks], identity, scale.settings[:tickformat], s_extrema...)
    t_extrema = extrema(tickvalues)
    if t_extrema[1] < s_extrema[1] || t_extrema[2] > s_extrema[2]
        error("Range of tick values for the $role scale $(t_extrema) exceeds data range $(s_extrema)")
    end
    sizes = role === :markersize ? values_to_markersizes(tickvalues, sizerange, s_extrema) :
        values_to_linewidth(tickvalues, sizerange, s_extrema)
    return tickvalues, sizes, ticklabels
end

function _legend_elements(processedlayer::ProcessedLayer, scale_args::MixedArguments)::Vector{LegendElement}
    ## The settings that `visual(legend = (; ...))` gives the samples of the layer.
    legend_kw = get(processedlayer.attributes, :legend, nothing)
    given = legend_kw === nothing ? Dict{Symbol,Any}() : Dict{Symbol,Any}(pairs(legend_kw))::Dict{Symbol,Any}
    get(given, :visible, true) == false && return LegendElement[]
    els = legend_elements(processedlayer, scale_args)
    delete!(given, :visible)
    if !isempty(given)
        override = Makie.LegendOverride(given)
        for el in els
            Makie.apply_legend_override!(el, override)
        end
    end
    return els
end

function legend_elements(p::ProcessedLayer, scale_args::MixedArguments)::Vector{LegendElement}
    els = convert(Vector{LegendElement}, legend_elements(p.plottype, p.attributes, scale_args))::Vector{LegendElement}
    alpha = _get(p.plottype, p.attributes, scale_args, :alpha, 1.0)
    for el in els
        (getfield(el, :attributes)::Makie.Attributes)[:alpha] = alpha
    end
    return els
end

function _get(plottype, scale_args, attributes, key)
    return get(scale_args, key) do
        get(attributes, key) do
            _unobserve(Makie.default_theme(nothing, plottype)[key])
        end
    end
end
function _get(plottype, scale_args, attributes, key, fallback)
    return get(scale_args, key) do
        get(attributes, key) do
            _unobserve(get(Makie.default_theme(nothing, plottype), key, fallback))
        end
    end
end

function legend_elements(T::Type{Scatter}, attributes, scale_args::MixedArguments)
    return [
        MarkerElement(
            color = _get(T, scale_args, attributes, :color),
            markerpoints = [Point2f(0.5, 0.5)],
            marker = _get(T, scale_args, attributes, :marker),
            markerstrokewidth = _get(T, scale_args, attributes, :strokewidth),
            markersize = _get(T, scale_args, attributes, :markersize),
            markerstrokecolor = _get(T, scale_args, attributes, :strokecolor),
        ),
    ]
end

# A legend draws in two dimensions, so a disk stands for the meshes.
function legend_elements(T::Type{MeshScatter}, attributes, scale_args::MixedArguments)
    return [MarkerElement(color = _get(T, scale_args, attributes, :color), markerpoints = [Point2f(0.5, 0.5)], marker = :circle)]
end

function legend_elements(T::Type{<:Union{QQPlot, QQNorm}}, attributes, scale_args::MixedArguments)
    return [
        MarkerElement(
            color = _get(T, scale_args, attributes, :color),
            markerpoints = [Point2f(0.5, 0.5)],
            marker = _get(T, scale_args, attributes, :marker),
            markerstrokewidth = _get(T, scale_args, attributes, :strokewidth),
            markersize = _get(T, scale_args, attributes, :markersize),
            markerstrokecolor = _get(T, scale_args, attributes, :strokecolor),
        ),
    ]
end

function legend_elements(T::Type{ScatterLines}, attributes, scale_args::MixedArguments)
    color = _get(T, scale_args, attributes, :color)
    markercolor = _get(T, scale_args, attributes, :markercolor)
    return [
        LineElement(
            color = color,
            linestyle = _get(T, scale_args, attributes, :linestyle),
            linewidth = _get(T, scale_args, attributes, :linewidth),
            linepoints = [Point2f(0, 0.5), Point2f(1, 0.5)],
        ),
        MarkerElement(
            color = markercolor === Makie.automatic ? color : markercolor,
            markerpoints = [Point2f(0.5, 0.5)],
            marker = _get(T, scale_args, attributes, :marker),
            markerstrokewidth = _get(T, scale_args, attributes, :strokewidth),
            markersize = _get(T, scale_args, attributes, :markersize),
            markerstrokecolor = _get(T, scale_args, attributes, :strokecolor),
        ),
    ]
end

function legend_elements(T::Type{<:Union{BarPlot, Violin, BoxPlot, Choropleth, Poly, Density, Hist, CrossBar}}, attributes, scale_args::MixedArguments)
    return [
        PolyElement(
            color = _get(T, scale_args, attributes, :color),
            polystrokecolor = _get(T, scale_args, attributes, :strokecolor),
            polystrokewidth = _get(T, scale_args, attributes, :strokewidth),
        ),
    ]
end

function legend_elements(T::Type{RainClouds}, attributes, scale_args::MixedArguments)
    return [
        PolyElement(
            color = _get(T, scale_args, attributes, :color),
        ),
    ]
end

function legend_elements(T::Type{Heatmap}, attributes, scale_args::MixedArguments)
    return [
        PolyElement(
            color = _get(T, scale_args, attributes, 3),
        ),
    ]
end

function legend_elements(T::Type{<:Union{HLines, VLines, Lines, LineSegments, Errorbars, Rangebars, Wireframe, ABLines, ECDFPlot, Stairs}}, attributes, scale_args::MixedArguments)

    is_vertical = T === VLines || (T <: Union{Errorbars, Rangebars} && _get(T, scale_args, attributes, :direction) === :y)
    # TODO: seems errorbars and rangebars are missing linestyle in Makie, once this is fixed, remove this
    kwargs = T <: Union{Errorbars, Rangebars} ? (;) : (; linestyle = _get(T, scale_args, attributes, :linestyle))
    return [
        LineElement(;
            color = _get(T, scale_args, attributes, :color),
            linewidth = _get(T, scale_args, attributes, :linewidth),
            linepoints = is_vertical ? [Point2f(0.5, 0), Point2f(0.5, 1)] : [Point2f(0, 0.5), Point2f(1, 0.5)],
            kwargs...
        ),
    ]
end

# Text labels the other marks of a plot, and adds nothing to the legend's sample of an entry.
legend_elements(::Type{<:Union{Makie.Text, Annotation}}, attributes, scale_args::MixedArguments) = Makie.LegendElement[]

function legend_elements(T::Type{<:Makie.TextLabel}, attributes, scale_args::MixedArguments)
    colorkey = haskey(scale_args, :text_color) && !haskey(scale_args, :background_color) ? :text_color : :background_color
    return [
        PolyElement(
            color = _get(T, scale_args, attributes, colorkey),
        ),
    ]
end

function legend_elements(T::Type{Contour}, attributes, scale_args::MixedArguments)
    return [
        LineElement(
            color = _get(T, scale_args, attributes, :color),
            linestyle = _get(T, scale_args, attributes, :linestyle),
            linewidth = _get(T, scale_args, attributes, :linewidth),
        ),
    ]
end

function legend_elements(T::Type{<:Union{Band, VSpan, HSpan}}, attributes, scale_args::MixedArguments)
    return [
        PolyElement(
            color = _get(T, scale_args, attributes, :color),
        ),
    ]
end

function legend_elements(T::Type{Arrows2D}, attributes, scale_args::MixedArguments)
    return [
        LineElement(
            color = _get(T, scale_args, attributes, :color),
            linepoints = [Point2(0.5, 0), Point2(0.5, 0.75)]
        ),
        MarkerElement(;
            marker = :utriangle, # Makie handles this internally due to the 2d/3d combination. This should probably be fixed in Makie,
            color = _get(T, scale_args, attributes, :color),
            markerpoints = [Point2(0.5, 0.75)],
        ),
    ]
end

function legend_elements(T::Type{Stem}, attributes, scale_args::MixedArguments)
    return legend_elements(Makie.Scatter, attributes, scale_args) # same legend as Scatter
end

# Notes

# TODO: correctly handle composite plot types (now fall back to poly)
# TODO: make legend updateable?
# TODO: allow custom attributes in legend elements?
