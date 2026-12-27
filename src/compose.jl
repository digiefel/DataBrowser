using Makie: Makie, Figure
import Makie.SpecApi as S

# Non-macro composition of settings, layers, and multi-panel figures.

# The settings of one axis that Grafico defines. The others are those of Makie's axis without the
# letter in front, such as `ticksize` for `xticksize`.
const AXIS_SETTINGS = (:label, :limits, :scale, :reversed, :ticks, :tickformat, :categories, :unit, :position, :color, :offset)

"""
    Axes([f]; x=(;), y=(;), y2=(;), ..., link=(), title=..., aspect=..., kwargs...)
    Axes(axis_type; kwargs...)

Configure the coordinate system, axes, and viewport of a plot. Use `Axes(...)` as a line inside
[`@plot`](@ref) or multiply it with a plot (`plot * Axes(...)`). Multiple `Axes` modifiers are
merged in order.

## Settings of one axis

A panel has as many axes as its [`mapping`](@ref) names: `y`, `y2`, `y3`, ... and `x`, `x2`, .... Each
of them takes a `NamedTuple` with any of:

- `label`: Axis label string (or `rich` text).
- `limits`: Viewport limits `(lo, hi)`. `limits` is always a non-destructive zoom and never drops
  rows before [`apply`](@ref).
- `scale`: Axis transform function (e.g. `identity`, `log10`, `sqrt`).
- `reversed`: Boolean controlling whether the axis runs in reverse.
- `ticks`: Explicit tick positions or `(positions, labels)`.
- `tickformat`: Tick label formatter function or format string.
- `categories`: Explicit category order or subset for categorical axes.
- `unit`: Axis unit annotation.
- `color`: Color of the label, numbers, ticks and spine (the line of the axis).
- `position`: Side of the panel, `:left` or `:right` for `y`, `:bottom` or `:top` for `x`.
- `offset`: Distance from the edge of the panel in pixels. Without it, the first axis of a side stands
  at the edge, and each further one leaves room for the numbers and label of the one before it. With
  `offset = 0`, an axis stands at the edge, on top of the other one.
- any setting of a Makie `Axis` that exists for both `x` and `y`, without that letter, such as
  `ticksize`, `ticklabelrotation`, `gridvisible` or `zoomlock`.

```julia
Axes(
    y = (; label = "Temperature (°C)", color = :firebrick),
    y2 = (; label = "Rainfall (mm)", color = :steelblue, position = :right, limits = (0, 150)),
)
```

`yticksize = 3` is the same as `y = (; ticksize = 3)`.

## Linked axes of one panel

Each axis has limits of its own. `link = (:y, :y2)` gives these axes the same limits, also after a zoom.
Several groups are a list, `link = [(:y, :y2), (:y3, :y4)]`. To link the axes of different panels, see
`linkxaxes` and `linkyaxes` of [`Layout`](@ref).

To show the same values in two units, link the axes with [`scaled`](@ref): the two values of a row are
then at the same place, such as 500 nm on `x` and 2.48 eV on `x2`. The plot draws each point once, and
`x2` follows `x` when you set limits, zoom, or give `x` a `scale`.

```julia
@plot data(spectrum) * mapping(x = :wavelength, x2 = 1240 ./ :wavelength, y = :intensity) begin
    visual(Lines)
    Axes(link = (scaled(:x), scaled(:x2)), x2 = (; position = :top))
end
```

`x2` has to be a formula of the column that `x` shows, and has to only rise or only fall as that column
rises. Grafico computes the inverse of the formula to place the ticks. If this fails, or if `x2` is a
column of its own, give `x2` a `scale`. It takes a number on `x2` to its place on `x`, and a
`Makie.ReversibleScale` also has the way back:

```julia
x2 = (; position = :top, scale = Makie.ReversibleScale(E -> 1240 / E, λ -> 1240 / λ))
```

If `x` has a scale too, the two scales give the same number for the two values of a row.

A line can also have values on `x2` alone, such as `data(lamps) * mapping(x2 = :energy, y = :height)` for
lamps measured in eV. Its points and lines are then drawn at the places of these energies. A value without a
place, such as 0 eV, is an error, and so is a plot type that computes in the numbers of its axis, such as
`Hist`. An [`apply`](@ref) computes in eV before its result is placed, and `scaled(:x2)` in it computes on the
places instead.

Zooming or panning in a panel moves all its axes together. `zoomlock = true` keeps an axis still while
scrolling, `rectzoom = false` while selecting a rectangle, and `panlock = true` while panning.

## Axis type and forwarded Makie attributes

Passing `Axis`, `Axis3`, or `PolarAxis` as the first argument selects the Makie axis type. All
remaining keyword arguments are validated and forwarded directly to that axis, including common
options such as `title`, `aspect` (e.g. `DataAspect()`), `rlimits` / `radius_at_origin` / `theta_0` /
`direction` for `PolarAxis`, and `azimuth` / `elevation` for `Axis3`.

## Coordinate transform

Passing a function `f` as the first argument transforms plotted coordinates `(x, y) -> (x', y')`
after analyses run.

Values wrapped in `Observable` update the displayed axes without rerunning analyses.
"""
struct Axes
    step::NamedTuple
    Axes(step::NamedTuple) = new(step)
end

Axes(args...; kwargs...) = Axes(_axes_step(args...; kwargs...))

# Whether `key` names an axis: `:x`, `:y2` or `:z`, but not `:y1`, which is `:y`.
is_axis_name(key::Symbol) = occursin(r"^([xy]([2-9]|[1-9]\d+)?|z)$", String(key))
axis_letter(name::Symbol) = Symbol(first(String(name)))
axis_number(name::Symbol) = length(String(name)) == 1 ? 1 : parse(Int, String(name)[2:end])

# The axis types that `Axes` takes.
const AxisType = Union{Type{Makie.Axis},Type{Makie.Axis3},Type{Makie.PolarAxis}}

function _axis_attributes(axis::Type{<:Makie.Block})
    axis in (Makie.Axis, Makie.Axis3, Makie.PolarAxis) || invoke(_axis_attributes, Tuple{Type}, axis)
    return keys(Makie.default_attribute_values(axis, nothing))
end
_axis_attributes(axis::Type) = throw(ArgumentError("Axes takes the axis types Axis, Axis3 and PolarAxis, not $axis."))

# Whether each axis of an axis type has the setting `key`, such as `ticksize`.
function _is_axis_setting(axis::Type, key::Symbol)
    attributes = _axis_attributes(axis)
    key in AXIS_SETTINGS && return true
    axis === Makie.Axis && key in (:spinevisible, :spinecolor) && return true
    key === :axisposition && return false
    letters = axis === Makie.PolarAxis ? (:theta, :r) : axis === Makie.Axis3 ? (:x, :y, :z) : (:x, :y)
    return all(letter -> Symbol(letter, key) in attributes, letters)
end

# The axis and the setting that a keyword of `Axes` such as `yticksize` or `y2label` sets, as `(:y, :ticksize)`,
# or `nothing` for one of the panel, such as `title`.
function _axis_and_setting(axis::Type, key::Symbol)
    found = match(r"^([xy](?:[2-9]|[1-9]\d+)?|z)(\D.*)$", String(key))
    found === nothing && return nothing
    setting = found[2] == "axisposition" ? :position : Symbol(found[2])
    return _is_axis_setting(axis, setting) ? (Symbol(found[1]), setting) : nothing
end

# The settings of an `Axes(...)`, each axis with its own in one `NamedTuple`.
function _axes_step(args...; kwargs...)
    first_argument = isempty(args) || only(args) === nothing ? (;) : only(args) isa Type ? (; axis=only(args)) : (; points=only(args))
    type = get(first_argument, :axis, Makie.Axis)
    step = Dict{Symbol,Any}(pairs(first_argument))
    order = Symbol[keys(first_argument)...]
    function give!(key, value)
        key in order || push!(order, key)
        step[key] = value isa NamedTuple ? merge(get(step, key, (;)), value) : value
    end
    for (key, value) in pairs(kwargs)
        found = _axis_and_setting(type, key)
        if found !== nothing
            give!(found[1], (; found[2] => value))
        elseif key === :limits && type === Makie.Axis && value isa Tuple
            limits = length(value) in (4, 6) ? Tuple.(Iterators.partition(value, 2)) : value
            foreach(((axis, pair),) -> pair === nothing || give!(axis, (; limits=pair)), zip((:x, :y, :z), limits))
        else
            give!(key, value)
        end
    end
    settings = (; (key => step[key] for key in order)...)
    _validate_axes(settings)
    return settings
end

function _validate_axes(step)
    axis_type = get(step, :axis, Makie.Axis)
    allowed = _axis_attributes(axis_type)
    for (key, value) in pairs(step)
        if key in (:points, :axis)
            continue
        elseif key === :link
            for group in _link_groups(value)
                names = [name isa Scaled ? name.channel : name for name in group]
                all(name -> name isa Symbol && is_axis_name(name), names) && allequal(axis_letter.(names)) && allequal(name -> name isa Scaled, group) || throw(ArgumentError(
                    "`link` takes the names of x axes or of y axes, such as `(:y, :y2)` or `(scaled(:y), scaled(:y2))`, not $(repr(group))."))
            end
        elseif is_axis_name(key)
            value isa NamedTuple || throw(ArgumentError(
                "Axes($key = ...) expects a NamedTuple of per-axis settings such as `(; limits = (0, 10), scale = log10)`."))
            for setting in keys(value)
                _is_axis_setting(axis_type, setting) || throw(ArgumentError("Axes($key = ...) does not recognize `$setting`."))
            end
            get(value, :limits, nothing) isa Symbol && throw(ArgumentError(
                "The limits of `$key` are two values, such as `(0, 10)`, not $(repr(value.limits))."))
            sides = axis_letter(key) === :x ? (:bottom, :top) : (:left, :right)
            get(value, :position, first(sides)) in sides || throw(ArgumentError(
                "The position of `$key` is one of $(join(repr.(sides), " and ")), not $(repr(value.position))."))
        elseif !(key in allowed)
            throw(ArgumentError(
                "Axes with $axis_type does not recognize attribute `$key`."))
        end
    end
    return nothing
end

# The groups of `link = (:y, :y2)` or `link = [(:y, :y2), (:y3, :y4)]`.
_link_groups(link) = link isa AbstractVector && !(eltype(link) <: Union{Symbol,Scaled}) ? link : isempty(link) ? () : (link,)

# The groups of axes that `link` gives, as `panel_settings` keeps them: each name is a `Symbol`, or a `Scaled`
# for an axis that shares its places with the others of the group.
const LinkGroups = Vector{Vector{Union{Symbol,Scaled}}}
link_groups(link)::LinkGroups = LinkGroups([Union{Symbol,Scaled}[name for name in group] for group in _link_groups(link)])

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

# The settings that hide each part of an axis.
const _BLANK_AXIS = (; (Symbol(part, :visible) => false for part in (:xgrid, :ygrid, :xticks, :yticks, :xticklabels,
    :yticklabels, :xlabel, :ylabel, :leftspine, :rightspine, :topspine, :bottomspine))...)
const _BLANK_AXIS3 = (; (Symbol(letter, part, :visible) => false for letter in (:x, :y, :z)
    for part in (:grid, :ticks, :ticklabels, :label, :spines))..., xypanelvisible=false, xzpanelvisible=false, yzpanelvisible=false)
const _BLANK_POLAR_AXIS = (; (Symbol(part, :visible) => false for part in (:rgrid, :thetagrid, :rticklabels, :thetaticklabels, :spine))...)

"""
    theme_blank()

A Makie theme that hides the grid, ticks, tick labels, axis labels and spines, so that only the
marks, title, legend and colorbar of a plot remain. It works for `Axis`, `Axis3` and `PolarAxis`.

Multiply a plot by it as by any other theme. A theme that multiplies later can show a part again:

    plot * theme_blank()
    plot * theme_blank() * Theme(size = (600, 600), Axis = (; ylabelvisible = true))
"""
theme_blank() = Makie.Theme(Axis=_BLANK_AXIS, Axis3=_BLANK_AXIS3, PolarAxis=_BLANK_POLAR_AXIS)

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
Graphic(plot::Union{AbstractAlgebraic, Result}) = Graphic([PlotLine(InputLine(plot, nothing), Symbol[], true)])

function _merge_scale_entry(scales_vec::Vector{Pair{Symbol,NamedArguments}}, role::Symbol, settings::NamedArguments)
    isempty(settings) && return scales_vec
    i = findlast(pair -> first(pair) === role, scales_vec)
    if i === nothing
        push!(scales_vec, role => settings)
    else
        scales_vec[i] = role => merge(last(scales_vec[i]), settings)
    end
    return scales_vec
end

function apply_modifier(plot::Graphic, s::Scales)
    plot = on_terms(plot, s)
    is_sum(plot) && return plot
    scales_vec = copy(plot.scales)
    texts = copy(plot.texts)
    for (k, d) in pairs(s.dict)
        if haskey(d, :labels)
            filter!(pair -> first(pair) !== k, texts)
            push!(texts, k => d[:labels])
            _merge_scale_entry(scales_vec, k, filter(pair -> first(pair) !== :labels, d))
        else
            _merge_scale_entry(scales_vec, k, copy(d))
        end
    end
    return Accessors.setproperties(plot; scales = scales_vec, texts)
end

# The panel of a sum takes the settings of the panel, such as `title`, and its terms those of their axes.
function apply_modifier(plot::Graphic, a::Axes)
    scales = scale_part(a.step)
    isempty(scales) || (plot = on_terms(plot, Axes(scales)))
    step = is_sum(plot) ? panel_part(a.step) : a.step
    return isempty(step) ? plot : Accessors.@set plot.axes = [plot.axes; step]
end
apply_modifier(plot::Graphic, t::PlotTheme) = Accessors.@set plot.theme = _merge_theme(plot.theme, t)
apply_modifier(plot::Graphic, ins::Inspector) = Accessors.@set plot.inspector = ins
apply_modifier(plot::Graphic, ins::InsetSpec) = Accessors.@set plot.insets = vcat(plot.insets, InsetSpec[ins])
apply_modifier(plot::Graphic, lay::Layout) =
    Accessors.@set plot.layout = plot.layout === nothing ? lay : Layout(merge(plot.layout.settings, lay.settings))

Base.:*(plot::PlotSpecObject, mod::PlotModifier) = apply_modifier(Graphic(plot), mod)
Base.:*(mod::PlotModifier, plot::PlotSpecObject) = apply_modifier(Graphic(plot), mod)

# A layer times a plot, such as `data(items) * plot`: the layer joins the header of the plot, which
# every line takes, or, in a plot without a header, each of its lines. In a grid, it joins each plot.
Base.:*(layer::Layer, plot::Graphic) = joined(plot, header -> layer * header)
Base.:*(plot::Graphic, layer::Layer) = joined(plot, header -> header * layer)

function joined(plot::Graphic, join::Function)::Graphic
    is_grid(plot) && return map_layers(inner -> inner isa Union{Layer,Layers,Graphic,ObservablePlot} ? join(inner) : inner, plot)
    plot.header === nothing || return Accessors.@set plot.header = join(plot.header)
    join_line(line::InputLine) = line.result === nothing && line.layer isa Union{Layer,Layers,Graphic} ?
        InputLine(join(line.layer), nothing) : line
    join_line(line::PlotLine) = line.layers isa InputLine ?
        PlotLine(join_line(line.layers), line.shared, line.drawn, line.name) : line
    return Accessors.setproperties(plot; lines = map(join_line, plot.lines),
        steps = Pair{Symbol,InputLine}[name => join_line(line) for (name, line) in plot.steps])
end

"""
    AbstractMark

Abstract supertype for geometric shapes and composite marks produced by `visual(Mark; ...)`,
fixed-argument `visual(PlotType, args...)`, and transforms [`T`](@ref), [`U`](@ref), [`R`](@ref).
Marks can be combined with `+`, positioned with [`anchor`](@ref), [`above`](@ref), and
[`beside`](@ref), or measured with [`boundingbox`](@ref).
"""
abstract type AbstractMark end
abstract type _SpatialPlot end

const WholePlot = Union{_SpatialPlot, AbstractAlgebraic, Result, Graphic}

"""
Every kind of plot that Grafico draws. `Observable{Grafico.ComposablePlot}(plot)` can hold any of them, so
the plot that it holds can change to one of another type.
"""
const ComposablePlot = Union{AbstractMark, WholePlot}

Graphic(plots::AbstractMatrix) = Graphic(vec([Tuple(index) => plots[index] for index in CartesianIndices(plots)]))
Graphic(plots::AbstractVector) = Graphic(reshape(plots, :, 1))
function Graphic(cells::AbstractVector{<:Pair})
    for (_, plot) in cells
        plot isa Union{ComposablePlot,Makie.GridLayoutSpec,Makie.Observable,Nothing} || throw(ArgumentError(
            "A grid holds plots, shapes, Observables of plots, and `nothing`, not a $(typeof(plot))."))
    end
    return Graphic(PlotLine[]; cells=Pair{Any,Any}[cell for cell in cells])
end

child_spec(child::Makie.GridLayoutSpec, _...; _...) = child
child_spec(child::Graphic, args...; options...) =
    is_grid(child) || takes_input(child) ? spec(child, args...; options...) : spec(child; options...)
child_spec(child, _...; options...) = spec(child; options...)

# Makie's own grid takes plots of Grafico: `S.GridLayout([a b])` draws each of them. Makie converts every cell of
# every grid with this function, and the cell can be of any type, so Julia would compile `spec` for all kinds of
# plots each time it compiles a grid, which made Grafico take ten times as long to precompile and to load.
# `inferencebarrier` keeps Julia from looking into `spec` until a plot reaches this method.
Base.convert(::Type{Makie.LayoutableSpec}, plot::Union{AbstractMark,_SpatialPlot,AbstractAlgebraic,Result,Graphic}) =
    Base.inferencebarrier(spec)(plot)::Makie.LayoutableSpec

shares_legend(settings::NamedArguments)::Bool = _unobserve(get(settings, :sharelegend, false))

# The gaps that the theme of a plot sets, by the names that `Layout` gives them.
theme_gaps(theme) = NamedArguments(gaps => theme.settings[gap] for (gap, gaps) in (:colgap => :colgaps, :rowgap => :rowgaps) if haskey(theme.settings, gap))
theme_gaps(::Nothing) = NamedArguments()

grid_settings(plot::Graphic, layout)::NamedArguments =
    merge(theme_gaps(plot.theme), plot.layout === nothing ? NamedArguments() : plot.layout.settings, layout isa Layout ? layout.settings : NamedArguments(pairs(layout)))

# The grid `plot`, whose plots are drawn as `cells`. Makie's `S.GridLayout` places them, and Grafico adds what its
# plots share: the legend, and the limits, ticks and labels of the axes.
function grid_spec(plot::Graphic, cells, settings::NamedArguments)
    legend = legend_settings(plot.theme, settings)
    cells = [position => named_within(child, "plot $(join(position[1:2], " "))") for (position, child) in cells]
    grid, beside = _apply_grid_guides(S.GridLayout(cells), plot.theme, legend, shares_legend(settings))
    grid = _layout_spec(grid, settings)
    return beside === nothing ? grid : beside_grid(grid, beside, get(legend, :position, :right))
end

# A plot that has all it needs to draw displays as its Makie figure: in the REPL, in a notebook and
# in documents. A plot that reads paths of an input, such as `:data.day`, still needs its items, as
# in `data(items) * plot`, and displays as its code. So does a layer without data or positions, such
# as `visual(Lines)`, which is a piece of a plot.
const DisplayedPlot = Union{Graphic, Layer, Layers, AbstractMark}

draws_alone(plot::Graphic) = is_grid(plot) ? all(draws_alone ∘ last, plot.cells) : !takes_input(plot)
draws_alone(layer::Layer) = layer.data !== nothing && !isempty(layer.positional) || fixes_all(layer)
draws_alone(layers::Layers) = !isempty(layers.layers) && all(draws_alone, layers.layers)
draws_alone(::AbstractMark) = true
draws_alone(_) = true

Base.showable(mime::MIME, plot::DisplayedPlot) = draws_alone(plot) && showable(mime, Makie.Figure())
Base.showable(::MIME"text/plain", ::DisplayedPlot) = true
Base.show(io::IO, mime::MIME, plot::DisplayedPlot) = show(io, mime, Figure(plot))
Base.show(io::IO, ::MIME"text/plain", plot::DisplayedPlot) = show(io, plot)
Base.display(plot::DisplayedPlot; options...) =
    draws_alone(plot) ? display(Figure(plot); options...) : invoke(display, Tuple{Any}, plot)
