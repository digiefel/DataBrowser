using Makie: Makie, Figure
import Makie.SpecApi as S

# Non-macro composition of settings, layers, and multi-panel figures.

const _AXIS_CHANNEL_KEYS = (:label, :limits, :scale, :reversed, :ticks, :tickformat, :categories, :unit, :position)

"""
    Axes([f]; x=(;), y=(;), y2=(;), z=(;), title=..., aspect=..., kwargs...)
    Axes(axis_type; kwargs...)

Configure the coordinate system, axes, and viewport of a plot. Use `Axes(...)` as a line inside
[`@plot`](@ref) or multiply it with a plot (`plot * Axes(...)`). Multiple `Axes` modifiers are
merged in order.

## Per-axis settings

The `x`, `y`, `y2` (and `y3`, ...), and `z` keywords each accept a `NamedTuple` with any of:

- `label`: Axis label string (or `rich` text).
- `limits`: Viewport limits `(lo, hi)`. `limits` is always a non-destructive zoom and never drops
  rows before [`apply`](@ref).
- `scale`: Axis transform function (e.g. `identity`, `log10`, `sqrt`).
- `reversed`: Boolean controlling whether the axis runs in reverse.
- `ticks`: Explicit tick positions or `(positions, labels)`.
- `tickformat`: Tick label formatter function or format string.
- `categories`: Explicit category order or subset for categorical axes.
- `unit`: Axis unit annotation.
- `position`: Axis placement (e.g. `:bottom`, `:top`, `:left`, `:right`).

Defining `y2` (or `y3`, ...) adds an independent right-hand secondary axis with its own scale and
label.

## Axis type and forwarded Makie attributes

Passing `Axis`, `Axis3`, or `PolarAxis` as the first argument selects the Makie axis type. All
remaining keyword arguments are validated and forwarded directly to that axis, including common
options such as `title`, `aspect` (e.g. `DataAspect()`), `xgridvisible`, `ygridvisible`,
`rlimits` / `radius_at_origin` / `theta_0` / `direction` for `PolarAxis`, and `azimuth` /
`elevation` for `Axis3`.

## Coordinate transform

Passing a function `f` as the first argument transforms plotted coordinates `(x, y) -> (x', y')`
after analyses run.

Values wrapped in `Observable` update the displayed axes without rerunning analyses.
"""
struct Axes
    step::NamedTuple
    Axes(step::NamedTuple) = new(step)
end

Axes(; kwargs...) = Axes(_axes_step(; kwargs...))
Axes(points::Union{Function,Makie.Observable}; kwargs...) = Axes(_axes_step(points; kwargs...))
Axes(axis::Type{<:Makie.Block}; kwargs...) = Axes(_axes_step(axis; kwargs...))

function _normalize_axes_kwargs(kwargs)
    out = Pair{Symbol,Any}[]
    for (k, v) in pairs(kwargs)
        key = k === :y1 ? :y : k
        push!(out, key => v)
    end
    return (; out...)
end

_axes_step(; kwargs...) = _validated_axes(_normalize_axes_kwargs(kwargs))
_axes_step(::Nothing; kwargs...) = _validated_axes(_normalize_axes_kwargs(kwargs))
_axes_step(points; kwargs...) = _validated_axes((; points, _normalize_axes_kwargs(kwargs)...))
_axes_step(axis::Type{<:Makie.Block}; kwargs...) = _validated_axes((; axis, _normalize_axes_kwargs(kwargs)...))
_validated_axes(step) = (_validate_axes(step); step)

_is_axis_dim_key(key::Symbol) = key in (:x, :y, :z) || is_y_scale(key)

function _allowed_axis_attrs(axis::Type{<:Makie.Block})
    axis in (Makie.Axis, Makie.Axis3, Makie.PolarAxis) ||
        throw(ArgumentError("Axes takes the axis types Axis, Axis3 and PolarAxis, not $axis."))
    return keys(Makie.default_attribute_values(axis, nothing))
end
_allowed_axis_attrs(axis::Type) =
    throw(ArgumentError("Axes takes the axis types Axis, Axis3 and PolarAxis, not $axis."))

function _validate_axes(step)
    axis_type = get(step, :axis, Makie.Axis)
    allowed = _allowed_axis_attrs(axis_type)
    for (key, value) in pairs(step)
        key in (:points, :axis) && continue
        if _is_axis_dim_key(key)
            value isa NamedTuple || throw(ArgumentError(
                "Axes($key = ...) expects a NamedTuple of per-axis settings such as `(; limits = (0, 10), scale = log10)`."))
            for setting in keys(value)
                setting in _AXIS_CHANNEL_KEYS && continue
                throw(ArgumentError(
                    "Axes does not recognize `$key.$setting`; available per-axis settings are $(join(_AXIS_CHANNEL_KEYS, ", "))."))
            end
        elseif !(key in allowed)
            throw(ArgumentError(
                "Axes with $axis_type does not recognize attribute `$key`."))
        end
    end
    return nothing
end

# A Makie theme multiplies a plot, as `plot * Theme(fontsize = 18)`, and sets its appearance and
# default Legend / Colorbar settings. Multiple `Theme`s merge recursively.
PlotTheme(theme::Makie.Attributes) = PlotTheme(nothing, theme_settings(theme))
theme_settings(theme::Makie.Attributes) = (; (Symbol(k) => theme_settings(v) for (k, v) in theme)...)
theme_settings(value) = Makie.to_value(value)

function _merge_theme_settings(a::NamedTuple, b::NamedTuple)
    merged = Pair{Symbol,Any}[]
    for k in keys(a)
        haskey(b, k) || push!(merged, k => a[k])
    end
    for k in keys(b)
        if haskey(a, k) && a[k] isa NamedTuple && b[k] isa NamedTuple
            push!(merged, k => _merge_theme_settings(a[k], b[k]))
        else
            push!(merged, k => b[k])
        end
    end
    return (; merged...)
end

_merge_theme(::Nothing, b::PlotTheme) = b
_merge_theme(a::PlotTheme, ::Nothing) = a
_merge_theme(a::PlotTheme, b::PlotTheme) =
    PlotTheme(b.base === nothing ? a.base : b.base, _merge_theme_settings(a.settings, b.settings))

Base.:*(plot::Union{Graphic,AbstractAlgebraic,Result}, theme::Makie.Attributes) = Graphic(plot) * PlotTheme(theme)
Base.:*(theme::Makie.Attributes, plot::Union{Graphic,AbstractAlgebraic,Result}) = PlotTheme(theme) * Graphic(plot)

const PlotModifier = Union{Scales, Axes, PlotTheme, Inspector, InsetSpec, Layout}
const PlotSpecObject = Union{AbstractAlgebraic, Result, Graphic}

# The plot of one line that draws `plot`, such as `data(df) * mapping(:x, :y)`, as a plot without a
# block does.
Graphic(plot::Graphic) = plot
Graphic(plot::Union{AbstractAlgebraic, Result}) = Graphic([PlotLine(InputLine(plot, nothing, ()), Symbol[], true)])

function _merge_scale_entry(scales_vec::Vector{Pair{Symbol,Any}}, role::Symbol, nt::NamedTuple)
    isempty(nt) && return scales_vec
    i = findlast(pair -> first(pair) === role, scales_vec)
    if i === nothing
        push!(scales_vec, role => nt)
    else
        prev = last(scales_vec[i])
        scales_vec[i] = role => (prev isa NamedTuple ? merge(prev, nt) : nt)
    end
    return scales_vec
end

function apply_modifier(plot::Graphic, s::Scales)
    scales_vec = copy(plot.scales)
    texts = copy(plot.texts)
    for (k, d) in pairs(s.dict)
        if haskey(d, :labels)
            filter!(pair -> first(pair) !== k, texts)
            push!(texts, k => d[:labels])
            rest = (; (rk => rv for (rk, rv) in pairs(d) if rk !== :labels)...)
            _merge_scale_entry(scales_vec, k, rest)
        else
            _merge_scale_entry(scales_vec, k, NamedTuple(pairs(d)))
        end
    end
    return Accessors.setproperties(plot; scales = scales_vec, texts)
end

apply_modifier(plot::Graphic, a::Axes) = Accessors.@set plot.axes = [plot.axes; a.step]
apply_modifier(plot::Graphic, t::PlotTheme) = Accessors.@set plot.theme = _merge_theme(plot.theme, t)
apply_modifier(plot::Graphic, ins::Inspector) = Accessors.@set plot.inspector = ins
apply_modifier(plot::Graphic, ins::InsetSpec) = Accessors.@set plot.insets = vcat(plot.insets, InsetSpec[ins])
apply_modifier(plot::Graphic, lay::Layout) =
    Accessors.@set plot.layout = plot.layout === nothing ? lay : Layout(merge(plot.layout.settings, lay.settings))

Base.:*(plot::PlotSpecObject, mod::PlotModifier) = apply_modifier(Graphic(plot), mod)
Base.:*(mod::PlotModifier, plot::PlotSpecObject) = apply_modifier(Graphic(plot), mod)

# A layer times a plot, such as `data(items) * plot`: the layer joins the header of the plot, which
# every line takes, or, in a plot without a header, each of its lines.
Base.:*(layer::Layer, plot::Graphic) = joined(plot, header -> layer * header)
Base.:*(plot::Graphic, layer::Layer) = joined(plot, header -> header * layer)

function joined(plot::Graphic, join::Function)::Graphic
    plot.header === nothing || return Accessors.@set plot.header = join(plot.header)
    join_line(line::InputLine) = line.result === nothing && line.layer isa Union{Layer,Layers} ?
        InputLine(join(line.layer), nothing, line.yroles) : line
    join_line(line::PlotLine) = line.layers isa InputLine ?
        PlotLine(join_line(line.layers), line.shared, line.drawn, line.name) : line
    return Accessors.setproperties(plot; lines = map(join_line, plot.lines),
        steps = Pair{Symbol,InputLine}[name => join_line(line) for (name, line) in plot.steps])
end

"""
    ComposedFigure

A multi-panel figure built by combining plots or shapes with `|` (`hcat`), `/` (`vcat`), or
`[a b; c d]` (`hvcat`). Passing `nothing` reserves an empty grid cell without creating an axis.

Multiply a `ComposedFigure` by [`Layout`](@ref) to control sizes, gaps, axis linking, and inner
decoration hiding, or by a Makie `Theme` (including `Theme(Legend = (; merge = true, position = :bottom))`)
to configure styling and shared legends. Render with [`figure`](@ref) or compile to a
`Makie.GridLayoutSpec` with [`spec`](@ref).
"""
struct ComposedFigure
    cells::Vector{Pair{Tuple{Int,Int},Any}}
    layout::Union{Nothing,Layout}
    theme::Union{Nothing,PlotTheme}
end
ComposedFigure(cells::AbstractVector) = ComposedFigure(Pair{Tuple{Int,Int},Any}[p for p in cells], nothing, nothing)

function apply_modifier(composed::ComposedFigure, lay::Layout)
    merged = composed.layout === nothing ? lay : Layout(merge(composed.layout.settings, lay.settings))
    return ComposedFigure(composed.cells, merged, composed.theme)
end
apply_modifier(composed::ComposedFigure, t::PlotTheme) =
    ComposedFigure(composed.cells, composed.layout, _merge_theme(composed.theme, t))

Base.:*(composed::ComposedFigure, mod::Union{Layout,PlotTheme}) = apply_modifier(composed, mod)
Base.:*(mod::Union{Layout,PlotTheme}, composed::ComposedFigure) = apply_modifier(composed, mod)
Base.:*(composed::ComposedFigure, theme::Makie.Attributes) = apply_modifier(composed, PlotTheme(theme))
Base.:*(theme::Makie.Attributes, composed::ComposedFigure) = apply_modifier(composed, PlotTheme(theme))

"""
    AbstractMark

Abstract supertype for geometric shapes and composite marks produced by `visual(Mark; ...)`,
fixed-argument `visual(PlotType, args...)`, and transforms [`T`](@ref), [`U`](@ref), [`R`](@ref).
Marks can be combined with `+`, positioned with [`anchor`](@ref), [`above`](@ref), and
[`beside`](@ref), or measured with [`boundingbox`](@ref).
"""
abstract type AbstractMark end
abstract type _SpatialPlot end

const WholePlot = Union{_SpatialPlot, AbstractAlgebraic, Result, Graphic, ComposedFigure, Makie.GridLayoutSpec}
const ComposablePlot = Union{AbstractMark, WholePlot}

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

function _composed_layout_settings(composed::ComposedFigure, layout)
    base = composed.layout === nothing ? (;) : composed.layout.settings
    extra = layout isa Layout ? layout.settings : (; layout...)
    return merge(base, extra)
end

function spec(composed::ComposedFigure, args...; layout=(;), options...)
    build() = begin
        cells = Pair{Tuple{Int,Int},Any}[pos => child_spec(child, args...; options...) for (pos, child) in composed.cells]
        grid = S.GridLayout(cells)
        grid = _apply_composed_guides(grid, composed.theme)
        return _layout_spec(grid, _composed_layout_settings(composed, layout))
    end
    return composed.theme === nothing ? build() : Makie.with_theme(build, makie_theme(composed.theme))
end

function figure(composed::ComposedFigure, args...; figure_kw=(;), options...)
    draw_fig() = _reactive_figure(composed, args...; figure_kw, options...)
    return composed.theme === nothing ? draw_fig() : Makie.with_theme(draw_fig, makie_theme(composed.theme))
end

# A plot that has all it needs to draw displays as its Makie figure: in the REPL, in a notebook and
# in documents. A plot that reads paths of an input, such as `:data.day`, still needs its items, as
# in `data(items) * plot`, and displays as its code. So does a layer without data or positions, such
# as `visual(Lines)`, which is a piece of a plot.
const DisplayedPlot = Union{Graphic, ComposedFigure, Layer, Layers, AbstractMark}

draws_alone(plot::Graphic) = !takes_input(plot)
draws_alone(plot::ComposedFigure) = all(((_, child),) -> child === nothing || draws_alone(child), plot.cells)
draws_alone(layer::Layer) = layer.data !== nothing && !isempty(layer.positional) || fixes_all(layer)
draws_alone(layers::Layers) = !isempty(layers.layers) && all(draws_alone, layers.layers)
draws_alone(::AbstractMark) = true
draws_alone(_) = true

Base.showable(mime::MIME, plot::DisplayedPlot) = draws_alone(plot) && showable(mime, Makie.Figure())
Base.showable(::MIME"text/plain", ::DisplayedPlot) = true
Base.show(io::IO, mime::MIME, plot::DisplayedPlot) = show(io, mime, figure(plot))
Base.show(io::IO, ::MIME"text/plain", plot::DisplayedPlot) = show(io, plot)
Base.display(plot::DisplayedPlot; options...) =
    draws_alone(plot) ? display(figure(plot); options...) : invoke(display, Tuple{Any}, plot)
