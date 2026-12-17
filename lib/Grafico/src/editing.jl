# Editing a plot. Each function takes a plot and values and gives a new plot, with one part changed,
# such as `set_visual(plot, 2, :color, :red)`. The plot keeps no code: `repr(plot)` prints the code
# of the new plot. A line is given by its place among the lines of the plot, a named line, such as
# `f = fit(...)`, by its name, and `nothing` is the header. A value of `nothing` removes a setting.

"""
    graphic(fig::Makie.Figure) -> Union{Nothing,Observable}

The Observable of the plot drawn by `fig`, when `figure(plot)` made `fig` from a `Graphic`, and
`nothing` for any other figure. Setting it to a new plot draws the new plot in the same figure:

```julia
fig = figure(plot)
source = graphic(fig)
source[] = set_visual(source[], 1, :color, :red)
```
"""
function graphic(fig::Makie.Figure)
    haskey(fig.attributes, :_grafico_compilation) || return nothing
    source = fig.attributes[:_grafico_compilation][].declaration
    return source isa Makie.Observable && source[] isa Graphic ? source : nothing
end

"""
    graphic_input(fig::Makie.Figure)

The input that `figure(plot, input)` drew `fig` over, such as the items of a workspace, and
`nothing` for a figure drawn without one. The plot editor lists the columns of the input with
[`sample_columns`](@ref).
"""
graphic_input(fig::Makie.Figure) = haskey(fig.attributes, :_grafico_input) ? fig.attributes[:_grafico_input][] : nothing

# A new module in which `evaluate_code` runs code: it has the names of Makie and Grafico.
function code_module()::Module
    m = Module(:GraficoCode)
    Core.eval(m, :(const Makie = $Makie; const Grafico = $(@__MODULE__); using .Makie, .Grafico))
    return m
end

# Add to `bound` each name that the expression `e` gives a value, as a variable, an argument or a
# function: `x` in `x = 1`, `scale` and `v` in `scale(v) = 2v`, `i` in `for i in 1:3`.
bind_names!(bound::Set{Symbol}, e::Symbol) = push!(bound, e)
function bind_names!(bound::Set{Symbol}, e::Expr)
    if e.head in (:call, :tuple, :parameters, :where, :curly)
        foreach(x -> bind_names!(bound, x), e.args)
    elseif e.head in (:kw, :(::), :..., :(=))
        ## In `x::T`, `x = 1` and `x...`, the name is the first argument; `::T` alone names none.
        e.head === :(::) && length(e.args) == 1 || bind_names!(bound, e.args[1])
    end
    return bound
end
bind_names!(bound::Set{Symbol}, _) = bound

# The names that `code` gives a value anywhere, which `evaluate_code` never takes from `Main`.
function bound_names!(bound::Set{Symbol}, e::Expr)::Set{Symbol}
    e.head === :quote && return bound
    if e.head in (:(=), :function, :->, :local, :global, :const, :let) && !isempty(e.args)
        bind_names!(bound, e.args[1])
    end
    foreach(x -> x isa Expr && bound_names!(bound, x), e.args)
    return bound
end

# Each name that `e` uses, except in a quote.
used_names!(used::Set{Symbol}, e::Symbol) = push!(used, e)
used_names!(used::Set{Symbol}, e::Expr) = (e.head === :quote || foreach(x -> used_names!(used, x), e.args); used)
used_names!(used::Set{Symbol}, _) = used

"""
    evaluate_code(code::AbstractString)

The value of `code`, such as the text of `repr(plot)`, which gives the plot again:
`@plot mapping(:data.V, :data.I) begin visual(Lines) end`. The code runs in a new module that has
the names of Makie and Grafico. A name that neither defines, and that the code itself does not give
a value, such as a function of the project, comes from `Main`; a name that the code defines, such as
`scale` in `scale(x) = 2x`, stays its own, also when `Main` has one. Code of several expressions,
such as a file with comments and a plot, gives the value of the last one. The plot editor runs with
it the code typed in its fields, and the plot windows of DataBrowser the file of a plot.
"""
function evaluate_code(code::AbstractString)
    parsed = Meta.parseall(code)
    for e in parsed.args
        (Meta.isexpr(e, :error) || Meta.isexpr(e, :incomplete)) && error("The code does not parse: $(e.args[1])")
    end
    m = code_module()
    ## The names of `m` come from `using` in a later world than this code, so `isdefined` runs in
    ## the latest.
    defined(m::Module, name::Symbol) = Base.invokelatest(isdefined, m, name)
    for name in setdiff(used_names!(Set{Symbol}(), parsed), bound_names!(Set{Symbol}(), parsed))
        (defined(m, name) || !defined(Main, name)) && continue
        Core.eval(m, :(const $name = $(Base.invokelatest(getglobal, Main, name))))
    end
    value = nothing
    for e in parsed.args
        e isa LineNumberNode || (value = Base.invokelatest(Core.eval, m, e))
    end
    return value
end

# The roles of the positions of a mapping: `mapping(x, y, z)`.
const POSITIONAL_ROLES = (:x, :y, :z)

# The layer of `line` in `plot`, what it adds to the header: `nothing` is the header.
_own(plot::Graphic, ::Nothing) = something(plot.header, Layer())
_own(plot::Graphic, line::Int) = plot.lines[line].layers.layer
# A named line that is a single step, such as `f = fit(...)`, is the layer of that step.
function _own(plot::Graphic, name::Symbol)
    layer = _named(plot, name).layer
    return layer isa Union{Layer,Layers} ? layer : Layer(; transformation=layer)
end
_named(plot::Graphic, name::Symbol) = plot.steps[findfirst(step -> first(step) === name, plot.steps)][2]

# The plot with the layer of `line` replaced by `f(layer)`.
function _with_own(f, plot::Graphic, ::Nothing)
    return Accessors.@set plot.header = f(_own(plot, nothing))
end
function _with_own(f, plot::Graphic, line::Int)
    old = plot.lines[line]
    lines = copy(plot.lines)
    lines[line] = PlotLine(InputLine(f(old.layers.layer), old.layers.result, old.layers.yroles), old.shared, old.drawn)
    return Accessors.@set plot.lines = lines
end
function _with_own(f, plot::Graphic, name::Symbol)
    old = _named(plot, name)
    steps = [step_name => (step_name === name ? InputLine(f(_own(plot, name)), old.result, old.yroles) : line)
        for (step_name, line) in plot.steps]
    return Accessors.@set plot.steps = steps
end

# The layer with its steps replaced by `f(steps)`, such as `[linear(), visual(Lines)]`.
_with_steps(f, layer::Layer) =
    Layer(foldl(⨟, f(steps(layer.transformation)); init=identity), layer.data, layer.positional, layer.named)
_with_steps(f, layers::Layers) = Layers([_with_steps(f, layer) for layer in layers.layers])

# The steps with the last visual replaced by `f(visual)`, or with `f(visual())` added after them.
function _with_visual(f, found::Vector)
    i = findlast(step -> step isa Visual, found)
    i === nothing && return [found; f(Visual())]
    found = copy(found)
    found[i] = f(found[i])
    return found
end

"""
    set_line(plot::Graphic, line::Int, layer) -> Graphic

The plot with what `line` adds to the header replaced by `layer`, such as
`visual(Scatter; markersize = 8)` or a mark, such as `T(4.2, 0.6) * TextMark("peak")`.
"""
set_line(plot::Graphic, line::Int, layer) = _with_own(_ -> layer, plot, line)

"""
    set_visual(plot::Graphic, line::Int, key::Symbol, value) -> Graphic

The plot with the attribute `key` of the visual of `line` set to `value`, such as
`set_visual(plot, 1, :markersize, 12)`. A `value` of `nothing` removes the attribute.
"""
function set_visual(plot::Graphic, line::Int, key::Symbol, value)
    changed(v::Visual) = Visual(v.plottype, value === nothing ? filterkeys(!=(key), v.attributes) : set(v.attributes, key => value), v.target)
    return _with_own(layer -> _with_steps(found -> _with_visual(changed, found), layer), plot, line)
end

"""
    set_plottype(plot::Graphic, line::Int, plottype) -> Graphic

The plot with `line` drawn as `plottype`, such as `Lines`, with the attributes of its visual.
"""
set_plottype(plot::Graphic, line::Int, plottype) =
    _with_own(layer -> _with_steps(found -> _with_visual(v -> Visual(plottype, v.attributes, v.target), found), layer), plot, line)

"""
    set_visible(plot::Graphic, line::Int, visible::Bool) -> Graphic

The plot with `line` drawn or not, as `@invisible` keeps a line of a `@plot` block without drawing it.
"""
function set_visible(plot::Graphic, line::Int, visible::Bool)
    lines = copy(plot.lines)
    lines[line] = PlotLine(lines[line].layers, lines[line].shared, visible, lines[line].name)
    return Accessors.@set plot.lines = lines
end

"""
    add_line(plot::Graphic, layer) -> Graphic

The plot with `layer` as its last line, such as `visual(Lines)`, which takes the data and the
mapping of the header. A plot without a block first takes the data and the mapping of its only line
as its header.
"""
function add_line(plot::Graphic, layer)
    if plot.header === nothing && length(plot.lines) == 1 && only(plot.lines).layers.layer isa Layer
        own = only(plot.lines).layers.layer
        plot = Accessors.setproperties(plot; header=Layer(identity, own.data, own.positional, own.named),
            lines=[PlotLine(InputLine(Layer(; transformation=own.transformation), nothing, ()), Symbol[], only(plot.lines).drawn)])
    end
    return Accessors.@set plot.lines = [plot.lines; PlotLine(InputLine(layer, nothing, ()), Symbol[], true)]
end

"""
    remove_line(plot::Graphic, line::Int) -> Graphic

The plot without `line`.
"""
remove_line(plot::Graphic, line::Int) = Accessors.@set plot.lines = deleteat!(copy(plot.lines), line)

"""
    move_line(plot::Graphic, line::Int, delta::Int) -> Graphic

The plot with `line` moved `delta` places later among the lines, or earlier for a negative `delta`.
The lines are drawn in order, so a later line is drawn on top.
"""
function move_line(plot::Graphic, line::Int, delta::Int)
    lines = copy(plot.lines)
    target = clamp(line + delta, 1, length(lines))
    insert!(lines, target, popat!(lines, line))
    return Accessors.@set plot.lines = lines
end

"""
    set_mapping(plot::Graphic, line, role::Symbol, value) -> Graphic

The plot with the mapping of `role` in `line`, or in the header when `line` is `nothing`, set to
`value`, such as `set_mapping(plot, nothing, :color, :Chip)`. A named line, such as `f = fit(...)`,
is given by its name, `:f`. The roles `:x`, `:y` and `:z` are the positions of the mapping. A `value`
of `nothing` removes the role.
"""
function set_mapping(plot::Graphic, line::Union{Nothing,Int,Symbol}, role::Symbol, value)
    function changed(layer::Layer)
        positional, named = copy(layer.positional), copy(layer.named)
        index = findfirst(==(role), POSITIONAL_ROLES)
        if index === nothing
            value === nothing ? (haskey(named, role) && delete!(named, role)) : set!(named, role, value)
        elseif value === nothing
            index <= length(positional) && deleteat!(positional, index:length(positional))
        else
            while length(positional) < index - 1
                push!(positional, nothing)
            end
            index <= length(positional) ? (positional[index] = value) : push!(positional, value)
        end
        return Layer(layer.transformation, layer.data, positional, named)
    end
    return _with_own(changed, plot, line)
end

"""
    set_analysis(plot::Graphic, line, analysis) -> Graphic

The plot with the steps of `line` before its visual replaced by `analysis`, such as `linear()`,
`fit(curve, (a = 1,))` or `nothing` for none. A named line, such as `f = fit(...)`, is given by its
name, `:f`.
"""
function set_analysis(plot::Graphic, line::Union{Int,Symbol}, analysis)
    added = analysis === nothing ? Any[] : analysis isa Layer ? steps(analysis.transformation) : Any[analysis]
    return _with_own(layer -> _with_steps(found -> [added; filter(step -> step isa Visual, found)], layer), plot, line)
end

# The named tuple with `key` set to `value`, or without `key` when `value` is `nothing`.
_set_key(nt::NamedTuple, key::Symbol, value) =
    value === nothing ? Base.structdiff(nt, NamedTuple{(key,)}) : merge(nt, NamedTuple{(key,)}((value,)))

"""
    set_scale(plot::Graphic, role::Symbol, key::Symbol, value) -> Graphic

The plot with the setting `key` of the scale of `role` set to `value`, as
`scales(role = (; key = value))` sets it, such as `set_scale(plot, :x, :label, "time (s)")`.
"""
function set_scale(plot::Graphic, role::Symbol, key::Symbol, value)
    scales = copy(plot.scales)
    i = findlast(pair -> first(pair) === role, scales)
    settings = _set_key(i === nothing ? (;) : last(scales[i]), key, value)
    i === nothing ? push!(scales, role => settings) : (scales[i] = role => settings)
    filter!(pair -> !isempty(last(pair)), scales)
    return Accessors.@set plot.scales = scales
end

"""
    set_coord(plot::Graphic, key::Symbol, value) -> Graphic

The plot with the coordinate setting `key` of its last `coord(...)` line set to `value`: `:xscale`,
`:xreversed` and `:xlimits` set `scale`, `reversed` and `limits` of `x`, and likewise for `y`;
`:aspect` and `:points` set those of `coord` itself.
"""
function set_coord(plot::Graphic, key::Symbol, value)
    coords = isempty(plot.coords) ? NamedTuple[(;)] : copy(plot.coords)
    step = coords[end]
    name = String(key)
    if key in (:aspect, :points)
        step = _set_key(step, key, value)
    elseif first(name) in ('x', 'y') && Symbol(name[2:end]) in (:scale, :reversed, :limits)
        axis = Symbol(first(name))
        step = _set_key(step, axis, _set_key(get(step, axis, (;)), Symbol(name[2:end]), value))
    else
        throw(ArgumentError("coord sets xscale, xreversed, xlimits, the same of y, aspect and points; not $key"))
    end
    _validate_coord(step)
    coords[end] = step
    return Accessors.@set plot.coords = filter(!isempty, coords)
end

"""
    set_legend(plot::Graphic, key::Symbol, value) -> Graphic

The plot with the legend setting `key` set to `value`, as `legend(key = value)` sets it. A role such
as `:color` sets the text of its entries. A `position` other than `:inside` removes `halign` and
`valign`, which place a legend inside the panel. When the legend moves into or out of a column of
the figure, such as from `:right` to `:inside`, the plot also loses the `colsizes` of its
[`layout`](@ref), which no longer match the columns; the same holds for rows and `rowsizes`.
"""
function set_legend(plot::Graphic, key::Symbol, value)
    if key in LEGEND_ROLES
        texts = filter(pair -> first(pair) !== key, plot.texts)
        value === nothing || push!(texts, key => value)
        return Accessors.@set plot.texts = texts
    end
    legend = _set_key(plot.legend, key, value)
    key === :position && value !== :inside && (legend = Base.structdiff(legend, NamedTuple{(:halign, :valign)}))
    plot = _without_moved_sizes(plot, plot.legend, legend)
    return Accessors.@set plot.legend = legend
end

# The plot without the sizes of the columns or the rows that a legend or a colorbar enters or leaves
# when its settings change from `old` to `new`, such as from `position = :right` to `show = false`.
function _without_moved_sizes(plot::Graphic, old::NamedTuple, new::NamedTuple)
    side(settings) = get(settings, :show, true) ? get(settings, :position, :right) : :hidden
    (side(old) === side(new) || plot.layout === nothing) && return plot
    for (key, sides) in ((:colsizes, (:left, :right)), (:rowsizes, (:top, :bottom)))
        (side(old) in sides || side(new) in sides) && (plot = set_layout(plot, key, nothing))
    end
    return plot
end

"""
    set_theme(plot::Graphic; base=:keep, key=nothing, value=nothing) -> Graphic

The plot with the theme `base`, such as `:dark`, or `nothing` for the theme in use, and with the
theme setting `key` set to `value`, as `theme(base; key = value)` sets them.
"""
function set_theme(plot::Graphic; base=:keep, key::Union{Nothing,Symbol}=nothing, value=nothing)
    old = something(plot.theme, PlotTheme(nothing, (;)))
    settings = key === nothing ? old.settings : _set_key(old.settings, key, value)
    theme = PlotTheme(base === :keep ? old.base : base, settings)
    return Accessors.@set plot.theme = theme.base === nothing && isempty(theme.settings) ? nothing : theme
end

"""
    set_inset(plot::Graphic, index::Int, key::Symbol, value) -> Graphic

The plot with the setting `key` of its inset number `index` set to `value`, as `inset(key = value)`
sets it, such as `set_inset(plot, 1, :bbox, (0.1, 0.4, 0.6, 0.9))`.
"""
function set_inset(plot::Graphic, index::Int, key::Symbol, value)
    old = plot.insets[index]
    fields = (:visible, :bbox, :xlimits, :ylimits, :show_box)
    settings = merge((; (k => getfield(old, k) for k in fields)...), old.kwargs)
    settings = key in fields && value === nothing ? Base.structdiff(settings, NamedTuple{(key,)}) : _set_key(settings, key, value)
    insets = copy(plot.insets)
    insets[index] = inset(; settings...)
    return Accessors.@set plot.insets = insets
end

"""
    add_inset(plot::Graphic, spec::InsetSpec) -> Graphic

The plot with the inset `spec` after its insets, such as `add_inset(plot, inset(bbox = (0.1, 0.4, 0.6, 0.9)))`.
"""
add_inset(plot::Graphic, spec::InsetSpec) = Accessors.@set plot.insets = [plot.insets; spec]

"""
    remove_inset(plot::Graphic, index::Int) -> Graphic

The plot without its inset number `index`.
"""
remove_inset(plot::Graphic, index::Int) = Accessors.@set plot.insets = deleteat!(copy(plot.insets), index)

"""
    set_layout(plot::Graphic, key::Symbol, value) -> Graphic

The plot with the layout setting `key` set to `value`, as `layout(key = value)` sets it, such as
`set_layout(plot, :colsizes, [Relative(0.6), Relative(0.4)])`. A `value` of `nothing` removes the
setting.
"""
function set_layout(plot::Graphic, key::Symbol, value)
    settings = _set_key(plot.layout === nothing ? (;) : plot.layout.settings, key, value)
    return Accessors.@set plot.layout = isempty(settings) ? nothing : LayoutSpec(settings)
end

"""
    set_inspector(plot::Graphic, spec) -> Graphic

The plot with the inspector `spec`, as `inspector(...)` makes it, or `nothing` for the default one.
"""
set_inspector(plot::Graphic, spec::Union{Nothing,InspectorSpec}) = Accessors.@set plot.inspector = spec

"""
    set_colorbar(plot::Graphic, key::Symbol, value) -> Graphic

The plot with the colorbar setting `key` set to `value`, as `colorbar(key = value)` sets it. As with
[`set_legend`](@ref), a colorbar that enters or leaves a column or a row removes the `colsizes` or
`rowsizes` of the layout.
"""
function set_colorbar(plot::Graphic, key::Symbol, value)
    colorbar = _set_key(plot.colorbar, key, value)
    plot = _without_moved_sizes(plot, plot.colorbar, colorbar)
    return Accessors.@set plot.colorbar = colorbar
end

# The handles of a mark: the points that an editor shows and drags.

# A coordinate of a handle as `(value, unit)`: `4.2` is `(4.2, :data)` and `0.85rel` is
# `(0.85, :relative)`. Any other coordinate, such as `14px`, is `nothing`: the editor cannot drag it.
function _coordinate(m::Measure)
    iszero(m.pixel) || return nothing
    iszero(m.relative) && m.origin !== :edge && return (m.data, :data)
    iszero(m.data) && m.origin === :edge && return (m.relative, :relative)
    return nothing
end
# The coordinate `old` moved to `value`, in `unit` or else in the unit of `old`; `nothing` keeps it.
function _moved(old::Measure, value, unit)
    value === nothing && return old
    unit = something(unit, something(_coordinate(old), (0, :data))[2])
    v = round(Float64(value); sigdigits=6)
    return unit === :relative ? Measure(0.0, 0.0, v, :edge) : Measure(v, 0.0, 0.0, :data)
end

# The kind of a primitive mark, as `_body` prints it: `:VSpanMark`, `:TextMark`, ...
_shape(m::PrimitiveMark) = Symbol(first(split(sprint(_body, m), '(')))

"""
    mark_handles(mark::AbstractMark) -> Vector{NamedTuple}

The points of `mark` that an editor can drag. Each handle is `(; name, x, y)`, where `x` and `y` are
`(value, unit)`, with `unit` either `:data` or `:relative`, or `nothing` on an axis that the handle
does not move:

- `:place`: the place `T(x, y)` of a mark, such as a label;
- `:tip`: the tip of the arrow of a label placed with its arrow, `T(x, y) * (TextMark(...) + ArrowMark(...))`;
- `:start` and `:stop`: the ends of an `ArrowMark` or a `Segment`;
- `:min` and `:max`: the edges of a `VSpanMark` or an `HSpanMark`;
- `:at`: a `VLineMark` or an `HLineMark`.

See [`move_mark`](@ref).
"""
function mark_handles(m::PrimitiveMark)::Vector{NamedTuple}
    place = _translation(m.transform)
    place === nothing || return NamedTuple[(; name=:place, x=_coordinate(place[1]), y=_coordinate(place[2]))]
    p, shape = m.points, _shape(m)
    shape in (:ArrowMark, :Segment) && return NamedTuple[(; name, x=_coordinate(p[i][1]), y=_coordinate(p[i][2])) for (i, name) in ((1, :start), (2, :stop))]
    shape === :VSpanMark && return NamedTuple[(; name=:min, x=_coordinate(p[1][1]), y=nothing), (; name=:max, x=_coordinate(p[2][1]), y=nothing)]
    shape === :HSpanMark && return NamedTuple[(; name=:min, x=nothing, y=_coordinate(p[1][2])), (; name=:max, x=nothing, y=_coordinate(p[3][2]))]
    shape === :VLineMark && return NamedTuple[(; name=:at, x=_coordinate(p[1][1]), y=nothing)]
    shape === :HLineMark && return NamedTuple[(; name=:at, x=nothing, y=_coordinate(p[1][2]))]
    return NamedTuple[]
end
function mark_handles(m::CompositeMark)::Vector{NamedTuple}
    places = [child isa PrimitiveMark ? _translation(child.transform) : nothing for child in m.marks]
    (isempty(places) || first(places) === nothing || !allequal(places)) && return NamedTuple[]
    place = map(_coordinate, first(places))
    handles = NamedTuple[(; name=:place, x=place[1], y=place[2])]
    arrow = findfirst(child -> child.kind === :arrow, m.marks)
    if arrow !== nothing && all(!isnothing, place)
        tip = map(_coordinate, m.marks[arrow].points[2])
        all(i -> tip[i] !== nothing && tip[i][2] === place[i][2], 1:2) &&
            push!(handles, (; name=:tip, x=(place[1][1] + tip[1][1], place[1][2]), y=(place[2][1] + tip[2][1], place[2][2])))
    end
    return handles
end
mark_handles(_) = NamedTuple[]

# The primitive mark with its point `i` moved to `x` and `y`, either of them `nothing` to keep it.
function _move_point(m::PrimitiveMark, i, x, y, unit)
    points = copy(m.points)
    points[i] = (_moved(points[i][1], x, unit), _moved(points[i][2], y, unit))
    return PrimitiveMark(m.kind, points, m.text, m.transform)
end

# The mark placed at `x` and `y`. A label placed in the panel grows away from its nearest edges, so it
# stays inside the panel; a label placed on the data takes its default alignment again.
function _move_place(m::PrimitiveMark, x, y, unit)
    t = m.transform
    style = t.style
    if unit !== nothing && m.kind === :text
        style = unit === :relative ? merge(style, (; align=(x < 0.5 ? :left : :right, y > 0.5 ? :top : :bottom))) :
            Base.structdiff(style, NamedTuple{(:align,)})
    end
    transform = MarkTransform(t.a, t.b, _moved(t.tx, x, unit), t.c, t.d, _moved(t.ty, y, unit), style)
    return PrimitiveMark(m.kind, m.points, m.text, transform)
end

"""
    move_mark(mark::AbstractMark, handle::Symbol, x, y; unit=nothing) -> AbstractMark

The mark with its handle `handle` moved to `(x, y)`, either of them `nothing` to keep it. The
numbers are in the unit of the handle, or in `unit` when given: `:data` for values on the axes and
`:relative` for fractions of the panel. See [`mark_handles`](@ref) for the handles of a mark.

When `unit` is given for the place of a label, `T(x, y) * TextMark(...)`, the label also takes an
alignment: in `:relative` units, it grows away from its nearest edges of the panel, such as
`align = (:left, :top)` near the top-left corner; in `:data` units, it loses its `align`.
"""
function move_mark(m::PrimitiveMark, handle::Symbol, x, y; unit::Union{Nothing,Symbol}=nothing)
    any(h -> h.name === handle, mark_handles(m)) || throw(ArgumentError("The mark has no handle `$handle`."))
    handle === :place && return _move_place(m, x, y, unit)
    handle in (:start, :stop) && return _move_point(m, handle === :start ? 1 : 2, x, y, unit)
    shape = _shape(m)
    indices = handle === :at ? (1, 2) : shape === :VSpanMark ? (handle === :min ? (1, 4) : (2, 3)) :
        (handle === :min ? (1, 2) : (3, 4))
    for i in indices
        m = shape in (:VSpanMark, :VLineMark) ? _move_point(m, i, x, nothing, unit) : _move_point(m, i, nothing, y, unit)
    end
    return m
end
function move_mark(m::CompositeMark, handle::Symbol, x, y; unit::Union{Nothing,Symbol}=nothing)
    handles = mark_handles(m)
    any(h -> h.name === handle, handles) || throw(ArgumentError("The mark has no handle `$handle`."))
    handle === :place && return CompositeMark(AbstractMark[_move_place(child, x, y, unit) for child in m.marks])
    ## The tip of the arrow, from the place of the label.
    place = first(handles)
    marks = copy(m.marks)
    arrow = findfirst(child -> child.kind === :arrow, marks)
    tip(v, c) = v === nothing ? nothing : v - c[1]
    marks[arrow] = _move_point(marks[arrow], 2, tip(x, place.x), tip(y, place.y), nothing)
    return CompositeMark(marks)
end
