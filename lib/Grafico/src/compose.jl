using Makie: Makie, Figure
import Makie.SpecApi as S

# Non-macro composition of settings, layers, and multi-panel figures.

"""
    coord([f]; x=(;), y=(;), aspect=nothing)

Coordinate settings and point transformation for a plot. `x` and `y` accept `scale`,
`limits`, and `reversed`. Labels belong in `mapping` or `scales`; appearance belongs in
`plot_theme`. Can be used inside [`@plot`](@ref), passed
to a callable header `header(layers..., coord(...))`, or added to a plot with `+`.
Observable axis settings update the display without repeating analyses. An Observable point
transformation updates the plotted coordinates after the analyses.
"""
struct CoordSpec
    step::NamedTuple
end

function coord(points=nothing; kwargs...)
    step = points === nothing ? NamedTuple(kwargs) : (; points, kwargs...)
    _validate_coord(step)
    return CoordSpec(step)
end

function _validate_coord(step)
    for (key, value) in pairs(step)
        if key in (:x, :y)
            for setting in keys(value)
                setting in (:scale, :limits, :reversed) && continue
                owner = setting === :label ? "mapping or scales" : "plot_theme"
                throw(ArgumentError("coord does not set $key.$setting; use $owner."))
            end
        elseif key ∉ (:points, :aspect)
            throw(ArgumentError("coord accepts point transforms, x/y coordinates, and aspect; use mapping or scales for labels and plot_theme for appearance."))
        end
    end
    nothing
end

"""
    legend(; show=true, position=:right, merge=nothing, roles...)

Legend settings and role entry templates for a plot. Can be used inside [`@plot`](@ref), passed to
a callable header `header(layers..., legend(...))`, or added to a plot with `+`.
"""
struct LegendSpec
    texts::Vector{Pair{Symbol,Function}}
    settings::NamedTuple
end

function legend(; kwargs...)
    texts = Pair{Symbol,Function}[]
    settings = Pair{Symbol,Any}[]
    for (k, v) in pairs(kwargs)
        if k in LEGEND_ROLES
            fn = v isa Function ? v : (_ -> string(v))
            push!(texts, k => fn)
        else
            push!(settings, k => v)
        end
    end
    return LegendSpec(texts, (; settings...))
end

"""
    plot_theme([base::Symbol]; settings...)

Theme settings for a plot, such as `plot_theme(:dark; Axis=(; xgridvisible=false))`. Can be used
inside [`@plot`](@ref), passed to a callable header `header(layers..., plot_theme(...))`, or added to
a plot with `+`.
"""
plot_theme(base::Union{Nothing,Symbol}=nothing; kwargs...) = PlotTheme(base, NamedTuple(kwargs))
const theme = plot_theme

const PlotModifier = Union{Scales, CoordSpec, LegendSpec, PlotTheme, InspectorSpec, AnnotationSpec, InsetSpec, LayoutSpec, ColorbarSpec}
const PlotSpecObject = Union{AbstractAlgebraic, Result, Graphic}

# The plot of one line that draws `plot`, such as `data(df) * mapping(:x, :y)`, as a plot without a
# block does.
Graphic(plot::Graphic) = plot
Graphic(plot::Union{AbstractAlgebraic, Result}) =
    Graphic([PlotLine(plot isa Union{Layer, Layers} ? resolve(plot, nothing, (;)) : plot, Symbol[], true)])

function apply_modifier(plot::Graphic, s::Scales)
    scales = copy(plot.scales)
    for (k, v) in pairs(s.dict)
        push!(scales, k => NamedTuple(pairs(v)))
    end
    ## The analyses of a layer take the settings of x and y.
    axes = (; (k => v for (k, v) in scales if k === :x || is_y_scale(k))...)
    lines = isempty(axes) ? plot.lines : [line.layers isa Union{Layer, Layers} ?
        PlotLine(resolve(line.layers, nothing, axes), line.shared, line.drawn) : line for line in plot.lines]
    return Accessors.setproperties(plot; scales, lines)
end

apply_modifier(plot::Graphic, c::CoordSpec) = Accessors.@set plot.coords = [plot.coords; c.step]
apply_modifier(plot::Graphic, l::LegendSpec) =
    Accessors.setproperties(plot; texts = [plot.texts; l.texts], legend = merge(plot.legend, l.settings))
apply_modifier(plot::Graphic, t::PlotTheme) = Accessors.@set plot.theme = t
apply_modifier(plot::Graphic, ins::InspectorSpec) = Accessors.@set plot.inspector = ins
apply_modifier(plot::Graphic, ann::AnnotationSpec) = Accessors.@set plot.annotations = vcat(plot.annotations, Any[ann])
apply_modifier(plot::Graphic, ins::InsetSpec) = Accessors.@set plot.insets = vcat(plot.insets, InsetSpec[ins])
apply_modifier(plot::Graphic, lay::LayoutSpec) =
    Accessors.@set plot.layout = plot.layout === nothing ? lay : LayoutSpec(merge(plot.layout.settings, lay.settings))
apply_modifier(plot::Graphic, cb::ColorbarSpec) = Accessors.@set plot.colorbar = merge(plot.colorbar, cb.settings)

Base.:+(plot::PlotSpecObject, mod::PlotModifier) = apply_modifier(Graphic(plot), mod)
Base.:+(mod::PlotModifier, plot::PlotSpecObject) = apply_modifier(Graphic(plot), mod)
Base.:*(plot::PlotSpecObject, mod::PlotModifier) = apply_modifier(Graphic(plot), mod)
Base.:*(mod::PlotModifier, plot::PlotSpecObject) = apply_modifier(Graphic(plot), mod)

# Calling a header `Layer` with lines and modifiers, as the non-macro counterpart of `@plot header begin ... end`.
function (header::Layer)(items...)
    mods = PlotModifier[x for x in items if x isa PlotModifier]
    raw_lines = [x for x in items if !(x isa PlotModifier)]
    axes_pairs = Pair{Symbol,Any}[]
    for m in mods
        if m isa Scales
            for (k, v) in pairs(m.dict)
                (k === :x || is_y_scale(k)) && push!(axes_pairs, k => NamedTuple(pairs(v)))
            end
        end
    end
    axes = (; axes_pairs...)
    header_roles = Symbol[k for k in keys(header.named) if k isa Symbol]
    plot_lines = map(raw_lines) do line
        if line === nothing || line === false
            return PlotLine(nothing, header_roles, false)
        end
        own = line isa Layer ? Symbol[k for k in keys(line.named) if k isa Symbol] : Symbol[]
        shared = setdiff(header_roles, own)
        inherited = inherit(header, line)
        resolved = inherited isa Union{Layer, Layers} ? resolve(inherited, nothing, axes) : inherited
        return PlotLine(resolved, shared, true)
    end
    isempty(plot_lines) && push!(plot_lines, PlotLine(resolve(header, nothing, axes), Symbol[], true))
    return foldl(apply_modifier, mods; init=Graphic(plot_lines))
end

"""
A multi-panel figure built by composing plots with `|` (`hcat`), `/` (`vcat`), or `[a b; c d]`
(`hvcat`). Draw it with `figure(composed, [input])` or compile it with `spec(composed, [input])`.
"""
struct ComposedFigure
    cells::Vector{Pair{Tuple{Int,Int},Any}}
end

abstract type AbstractMark end
abstract type _SpatialPlot end

abstract type AbstractEditablePlot end

const ComposablePlot = Union{AbstractMark, _SpatialPlot, AbstractAlgebraic, Result, Graphic, AbstractEditablePlot, ComposedFigure, Makie.GridLayoutSpec}

function Base.hcat(plots::ComposablePlot...)
    return ComposedFigure([(1, j) => p for (j, p) in enumerate(plots)])
end

function Base.vcat(plots::ComposablePlot...)
    return ComposedFigure([(i, 1) => p for (i, p) in enumerate(plots)])
end

function Base.hvcat(rows::Tuple{Vararg{Int}}, plots::ComposablePlot...)
    cells = Pair{Tuple{Int,Int},Any}[]
    idx = 1
    for (r, ncols) in enumerate(rows)
        for c in 1:ncols
            push!(cells, (r, c) => plots[idx])
            idx += 1
        end
    end
    return ComposedFigure(cells)
end

Base.:|(a::ComposablePlot, b::ComposablePlot) = hcat(a, b)
Base.:/(a::ComposablePlot, b::ComposablePlot) = vcat(a, b)

child_spec(child::Makie.GridLayoutSpec, _...; _...) = child
child_spec(child::Graphic, args...; options...) = takes_input(child) ? spec(child, args...; options...) : spec(child; options...)
child_spec(child::ComposedFigure, args...; options...) = spec(child, args...; options...)
child_spec(child, _...; options...) = spec(child; options...)

function spec(composed::ComposedFigure, args...; layout=(;), options...)
    grid = S.GridLayout([pos => child_spec(child, args...; options...) for (pos, child) in composed.cells])
    return _layout_spec(grid, layout)
end

function figure(composed::ComposedFigure, args...; figure_kw=(;), options...)
    return _reactive_figure(composed,args...;figure_kw,options...)
end
