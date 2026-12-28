# Editing a plot. Each function takes a plot and values and gives a new plot, with one part changed,
# such as `set_visual(plot, 2, :color, :red)`. The plot keeps no code: `repr(plot)` prints the code
# of the new plot. A line is given by its place among the lines of the plot, a named line, such as
# `f = apply(...)`, by its name, and `nothing` is the header. A value of `nothing` removes a setting.

"""
    graphic(fig::Makie.Figure) -> Union{Nothing,Observable}

The Observable of the plot drawn by `fig`, when `Figure(plot)` made `fig` from a `Graphic`, and
`nothing` for any other figure. After `Figure(observable)` it is that `observable`. Setting it to a new
plot draws the new plot in the same figure:


```julia
fig = Figure(plot)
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

The input that `Figure(plot, input)` drew `fig` over, such as the items of a workspace, and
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
a value, such as a function of the project, comes from `Main`, or else from Statistics, as `mean` does; a name that the code defines, such as
`scale` in `scale(x) = 2x`, stays its own, also when `Main` has one. Code of several expressions,
such as a file with comments and a plot, gives the value of the last one.
"""
function evaluate_code(code::AbstractString)
    parsed = Meta.parseall(code)
    for e in parsed.args
        (Meta.isexpr(e, :error) || Meta.isexpr(e, :incomplete)) && error("The code does not parse: ", sprint(showerror, e.args[1]))
    end
    m = code_module()
    ## The names of `m` come from `using` in a later world than this code, so `isdefined` runs in
    ## the latest.
    defined(m::Module, name::Symbol) = Base.invokelatest(isdefined, m, name)
    for name in setdiff(used_names!(Set{Symbol}(), parsed), bound_names!(Set{Symbol}(), parsed))
        defined(m, name) && continue
        from = defined(Main, name) ? Main : Base.isexported(Statistics, name) ? Statistics : continue
        Core.eval(m, :(const $name = $(Base.invokelatest(getglobal, from, name))))
    end
    value = nothing
    for e in parsed.args
        e isa LineNumberNode || (value = Base.invokelatest(Core.eval, m, e))
    end
    return value
end

# The forms of the arguments that `layer` takes, as `signatures` gives them for its plot type. A layer that
# computes first, such as `apply(...) * visual(Lines)`, computes on x, y and z.
argument_forms(_) = [[:x, :y, :z]]
function argument_forms(layer::Layer)
    all(step -> step isa Visual || step === formula_step(layer), layer.steps) || return [[:x, :y, :z]]
    plottype = drawn_plottype(layer)
    return something(plottype === nothing ? nothing : signatures(plottype)::Forms, POINT_SIGNATURES)
end
# The header has no plot type of its own, so its arguments are those of the first layer.
function argument_forms(plot::Graphic)
    i = findfirst(line -> line.layers.layer isa Layer, plot.lines)
    return i === nothing ? POINT_SIGNATURES : argument_forms(plot.lines[i].layers.layer)
end

# The names of the first `count` arguments by place: x and y for two in `Scatter`, and y for one.
place_names(forms, count::Int) = first(forms[something(findfirst(form -> length(form) >= count, forms), end)], count)

# The arguments that the layer of `line` still needs. A line of points also draws y alone, as in
# `lines(ys)`, but still needs x here, so that the user can choose it.
function missing_arguments(plot::Graphic, line::InputLine)
    (line.layer isa Layer && line.result === nothing) || return Symbol[]
    layer = plot.header === nothing ? line.layer : plot.header * line.layer
    all(step -> step === formula_step(layer) || step isa Visual && isempty(step.arguments), layer.steps) || return Symbol[]
    forms = argument_forms(layer)
    given = [place_names(forms, length(layer.positional)); named_roles(layer); [name for step in layer.steps if step isa Visual for name in keys(step.fixed)]]
    given = intersect([something(numbered(name), name => name)[2] for name in given], _names(forms))
    forms === POINT_SIGNATURES && (forms = forms[2:end])
    i = findfirst(form -> issubset(given, form), forms)
    return i === nothing ? Symbol[] : setdiff(forms[i], given)
end

# The layer of `line` in `plot`, what it adds to the header: `nothing` is the header.
_own(plot::Graphic, ::Nothing) = something(plot.header, Layer())
# TODO: edit the mapping and the settings of a line with settings of its own, such as
# `visual(Lines) * Axes(y = ...)`, which holds a plot instead of a layer.
_own(plot::Graphic, line::Int) = plot.lines[line].layers.layer
# A named line that is a single step, such as `f = apply(...)`, is the layer of that step.
function _own(plot::Graphic, name::Symbol)
    layer = _named(plot, name).layer
    return layer isa Union{Layer,Layers} ? layer : Layer(; steps=Any[layer])
end
_named(plot::Graphic, name::Symbol) = plot.steps[findfirst(step -> first(step) === name, plot.steps)][2]

# The plot with the layer of `line` replaced by `f(layer)`.
function _with_own(f, plot::Graphic, ::Nothing)
    return Accessors.@set plot.header = f(_own(plot, nothing))
end
function _with_own(f, plot::Graphic, line::Int)
    old = plot.lines[line]
    lines = copy(plot.lines)
    lines[line] = PlotLine(InputLine(f(old.layers.layer), old.layers.result), old.shared, old.drawn)
    return Accessors.@set plot.lines = lines
end
function _with_own(f, plot::Graphic, name::Symbol)
    old = _named(plot, name)
    steps = [step_name => (step_name === name ? InputLine(f(_own(plot, name)), old.result) : line)
        for (step_name, line) in plot.steps]
    return Accessors.@set plot.steps = steps
end

# The layer with its steps replaced by `f(steps)`, such as `[apply(:y => mean), visual(Lines)]`.
_with_steps(f, layer::Layer) =
    Layer(collect(Any, f(layer.steps)), layer.data, layer.positional, layer.named)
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
`visual(Scatter; markersize = 8)` or a shape, such as `T(4.2, 0.6) * visual(Text, 0, 0; text = "peak")`.
"""
set_line(plot::Graphic, line::Int, layer) = _with_own(_ -> layer, plot, line)

"""
    set_visual(plot::Graphic, line::Int, key::Symbol, value) -> Graphic

The plot with the attribute `key` of the visual of `line` set to `value`, such as
`set_visual(plot, 1, :markersize, 12)`. A `value` of `nothing` removes the attribute.
"""
function set_visual(plot::Graphic, line::Int, key::Symbol, value)
    changed(v::Visual) = Visual(v; attributes = value === nothing ? filterkeys(!=(key), v.attributes) : set(v.attributes, key => value))
    return _with_own(layer -> _with_steps(found -> _with_visual(changed, found), layer), plot, line)
end

"""
    set_plottype(plot::Graphic, line::Int, plottype) -> Graphic

The plot with `line` drawn as `plottype`, such as `Lines`, with the attributes of its visual.
"""
set_plottype(plot::Graphic, line::Int, plottype) =
    _with_own(layer -> _with_steps(found -> _with_visual(v -> Visual(v; plottype), found), layer), plot, line)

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
        plot = Accessors.setproperties(plot; header=Layer(Any[], own.data, own.positional, own.named),
            lines=[PlotLine(InputLine(Layer(; steps=own.steps), nothing), Symbol[], only(plot.lines).drawn)])
    end
    return Accessors.@set plot.lines = [plot.lines; PlotLine(InputLine(layer, nothing), Symbol[], true)]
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
    set_mapping(plot::Graphic, line, position::Int, value) -> Graphic

The plot with the mapping of `role` in `line`, or in the header when `line` is `nothing`, set to
`value`, such as `set_mapping(plot, nothing, :color, :Chip)`. A named line, such as `f = apply(...)`,
is given by its name, `:f`. A `value` of `nothing` removes the role, and the other arguments keep theirs.

For a formula, such as `mean(:height)`, `value` is the layer that `@plot` makes of `mapping(mean(:height))`, with the
step that computes it.

With a `position`, change the argument at that place of the mapping, and close the gap if `value` is `nothing`.
"""
function set_mapping(plot::Graphic, line::Union{Nothing,Int,Symbol}, role::Symbol, value)
    value, added = _value_and_computations(value)
    function changed(layer::Layer)
        positional, named = copy(layer.positional), copy(layer.named)
        ## An argument is set by name, so the arguments by place, such as x and y, get their names first.
        forms = line === nothing ? argument_forms(plot) : argument_forms(layer)
        if role in _names(forms)
            given = Dict{Symbol,Any}(zip(place_names(forms, length(positional)), positional))
            ## In the header, the arguments count by their place once a plot type has all of them: `mapping(:a, :b)`.
            if line === nothing && value !== nothing && !haskey(named, role)
                all = merge(given, Dict{Symbol,Any}(name => named[name] for name in _names(forms) if haskey(named, name)), Dict{Symbol,Any}(role => value))
                form = findfirst(form -> issetequal(form, keys(all)), forms)
                others = NamedArguments(name => argument for (name, argument) in named if !haskey(all, name))
                form === nothing || return with_computations(Layer(layer.steps, layer.data, Any[all[name] for name in forms[form]], others), layer, added)
            end
            merge!(named, NamedArguments(name => given[name] for name in _names(reverse(forms)) if haskey(given, name)))
            empty!(positional)
        end
        value === nothing ? (haskey(named, role) && delete!(named, role)) : (named[role] = value)
        return with_computations(Layer(layer.steps, layer.data, positional, named), layer, added)
    end
    return _with_own(changed, plot, line)
end
function set_mapping(plot::Graphic, line::Union{Nothing,Int,Symbol}, position::Int, value)
    value, added = _value_and_computations(value)
    return _with_own(plot, line) do layer
        positional = copy(layer.positional)
        value === nothing ? deleteat!(positional, position) : (positional[position] = value)
        with_computations(Layer(layer.steps, layer.data, positional, layer.named), layer, added)
    end
end

# The value of a mapping of one argument, such as `mapping(mean(:height))`, and what it computes.
_value_and_computations(value) = (value, Any[])
function _value_and_computations(layer::Layer)
    step = formula_step(layer)
    return only(layer.positional), step === nothing ? Any[] : step.computations
end

# The named tuple with `key` set to `value`, or without `key` when `value` is `nothing`.
_set_key(nt::NamedTuple, key::Symbol, value) =
    value === nothing ? Base.structdiff(nt, NamedTuple{(key,)}) : merge(nt, NamedTuple{(key,)}((value,)))

"""
    set_scale(plot::Graphic, role::Symbol, key::Symbol, value) -> Graphic

The plot with the setting `key` of the scale of `role` set to `value`, as
`Scales(role = (; key = value))` sets it, such as `set_scale(plot, :color, :title, "City")` or
`set_scale(plot, :color, :labels, ...)`. A `value` of `nothing` removes the setting.
"""
function set_scale(plot::Graphic, role::Symbol, key::Symbol, value)
    if key === :labels
        texts = filter(pair -> first(pair) !== role, plot.texts)
        value === nothing || push!(texts, role => value)
        return Accessors.@set plot.texts = texts
    end
    scales_vec = copy(plot.scales)
    i = findlast(pair -> first(pair) === role, scales_vec)
    settings = i === nothing ? NamedArguments() : copy(last(scales_vec[i]))
    value === nothing ? delete!(settings, key) : (settings[key] = value)
    i === nothing ? push!(scales_vec, role => settings) : (scales_vec[i] = role => settings)
    filter!(pair -> !isempty(last(pair)), scales_vec)
    return Accessors.@set plot.scales = scales_vec
end

"""
    set_axes(plot::Graphic, key::Symbol, value) -> Graphic

The plot with the axis setting `key` of its last `Axes(...)` line set to `value`. A key that starts with
the name of an axis, such as `:xscale` or `:y2label`, sets `scale` of `x` or `label` of `y2`. Other keys, such
as `:aspect`, `:title`, `:points` or `:axis`, are set directly on `Axes`.
"""
function set_axes(plot::Graphic, key::Symbol, value)
    axes_vec = isempty(plot.axes) ? NamedTuple[(;)] : copy(plot.axes)
    step = axes_vec[end]
    found = _axis_and_setting(get(step, :axis, Makie.Axis), key)
    if found !== nothing
        axis, setting = found
        sub = _set_key(get(step, axis, (;)), setting, value)
        step = isempty(sub) ? Base.structdiff(step, NamedTuple{(axis,)}) : _set_key(step, axis, sub)
    else
        step = _set_key(step, key, value)
    end
    _validate_axes(step)
    axes_vec[end] = step
    return Accessors.@set plot.axes = filter(!isempty, axes_vec)
end

# The plot without the sizes of the columns or the rows that a legend or a colorbar enters or leaves
# when its settings change from `old` to `new`, such as from `position = :right` to `show = false`.
function _without_moved_sizes(plot::Graphic, old::NamedTuple, new::NamedTuple)::Graphic
    side(settings) = get(settings, :show, true) ? get(settings, :position, :right) : :hidden
    (side(old) === side(new) || plot.layout === nothing) && return plot
    for (key, sides) in ((:colsizes, (:left, :right)), (:rowsizes, (:top, :bottom)))
        (side(old) in sides || side(new) in sides) && (plot = set_layout(plot, key, nothing))
    end
    return plot
end

"""
    set_theme(plot::Graphic; base=:keep, key=nothing, value=nothing) -> Graphic
    set_theme(plot::Graphic, block::Symbol, key::Symbol, value) -> Graphic

The plot with the theme `base`, such as `:dark`, or `nothing` for the theme in use, and with the
theme setting `key` set to `value`, as `merge(Theme(key = value), theme_<base>())` sets them.

The four-argument form sets a key inside a theme block such as `:Axis`, `:Legend`, or `:Colorbar`,
for example `set_theme(plot, :Legend, :position, :top)`. Moving a `Legend` or `Colorbar` into or
out of a column or row clears the corresponding `colsizes` or `rowsizes` of [`Layout`](@ref).
"""
function set_theme(plot::Graphic; base=:keep, key::Union{Nothing,Symbol}=nothing, value=nothing)::Graphic
    old = something(plot.theme, PlotTheme(nothing, (;)))
    settings = key === nothing ? old.settings : _set_key(old.settings, key, value)
    theme = PlotTheme(base === :keep ? old.base : base, settings)
    return Accessors.@set plot.theme = theme.base === nothing && isempty(theme.settings) ? nothing : theme
end

function set_theme(plot::Graphic, block::Symbol, key::Symbol, value)::Graphic
    old_block = _theme_block(plot.theme, block)
    new_block = _set_key(old_block, key, value)
    if block === :Legend && key === :position && value !== :inside
        new_block = Base.structdiff(new_block, NamedTuple{(:halign, :valign)})
    end
    if block in (:Legend, :Colorbar)
        plot = _without_moved_sizes(plot, old_block, new_block)
    end
    return set_theme(plot; key = block, value = isempty(new_block) ? nothing : new_block)
end

"""
    set_inset(plot::Graphic, index::Int, key::Symbol, value) -> Graphic

The plot with the setting `key` of its inset number `index` set to `value`, as `inset(key = value)`
sets it, such as `set_inset(plot, 1, :bbox, (0.1, 0.4, 0.6, 0.9))`.
"""
function set_inset(plot::Graphic, index::Int, key::Symbol, value)
    old = plot.insets[index]
    fields = (:visible, :bbox, :xlimits, :ylimits, :show_box)
    settings = merge((; (k => getfield(old, k) for k in fields)...), (; pairs(old.kwargs)...))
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

The plot with the layout setting `key` set to `value`, as `Layout(key = value)` sets it, such as
`set_layout(plot, :colsizes, [Relative(0.6), Relative(0.4)])`. A `value` of `nothing` removes the
setting.
"""
function set_layout(plot::Graphic, key::Symbol, value)::Graphic
    settings = plot.layout === nothing ? NamedArguments() : copy(plot.layout.settings)
    value === nothing ? delete!(settings, key) : (settings[key] = value)
    return Accessors.@set plot.layout = isempty(settings) ? nothing : Layout(settings)
end

"""
    set_inspector(plot::Graphic, spec) -> Graphic

The plot with the inspector `spec`, as `Inspector(...)` makes it, or `nothing` for the default one.
"""
set_inspector(plot::Graphic, spec::Union{Nothing,Inspector}) = Accessors.@set plot.inspector = spec

# The handles of a shape: the points that an editor shows and drags.

# A coordinate of a handle as `(value, unit)`: `4.2` is `(4.2, :data)` and `relative(0.85)` is
# `(0.85, :relative)`. Any other coordinate, such as `pixels(14)`, is `nothing`: the editor cannot
# drag it.
function _coordinate(m::Measure)
    iszero(m.pixel) || return nothing
    iszero(m.relative) && m.origin in (:data, :none) && return (m.data, :data)
    iszero(m.data) && m.origin === :edge && return (m.relative, :relative)
    return nothing
end
# The coordinate `old` moved to `value`, in `unit` or else in the unit of `old`; `nothing` keeps it.
function _moved(old::Measure, value, unit)
    value === nothing && return old
    unit = something(unit, something(_coordinate(old), (0, :data))[2])
    ## A difference of two places can end in many digits, such as `0.2999999999999998`.
    v = round(Float64(value); sigdigits=14)
    return unit === :relative ? relative(v) : _measure(v)
end

"""
    mark_handles(mark::AbstractMark) -> Vector{NamedTuple}

The points of a shape that an editor can drag. Each handle is `(; name, x, y)`, where `x` and `y`
are `(value, unit)`, with `unit` either `:data` or `:relative`, or `nothing` on an axis that the
handle does not move:

- `:place`: the place `T(x, y)` of a shape, such as a label;
- `:tip`: the tip of the arrow of a label placed with its arrow,
  `T(x, y) * (visual(Text, 0, 0; text = "peak") + visual(Arrows2D, 0, 0, u, v))`;
- `:start` and `:stop`: the tail and the tip of an arrow.

See [`move_mark`](@ref).
"""
function mark_handles(m::PrimitiveMark)::Vector{NamedTuple}
    place = _translation(m.transform)
    place === nothing || return NamedTuple[(; name=:place, x=_coordinate(place[1]), y=_coordinate(place[2]))]
    return _point_handles(m.plottype, m.points)
end
_point_handles(::Type, points) = NamedTuple[]
_point_handles(::Type{<:Arrows2D}, p) = length(p) == 2 ?
    NamedTuple[(; name, x=_coordinate(p[i][1]), y=_coordinate(p[i][2])) for (i, name) in ((1, :start), (2, :stop))] : NamedTuple[]

_is_arrow(m::PrimitiveMark) = m.plottype <: Arrows2D
_is_arrow(_) = false

function mark_handles(m::CompositeMark)::Vector{NamedTuple}
    places = [child isa PrimitiveMark ? _translation(child.transform) : nothing for child in m.marks]
    (isempty(places) || first(places) === nothing || !allequal(places)) && return NamedTuple[]
    place = map(_coordinate, first(places))
    handles = NamedTuple[(; name=:place, x=place[1], y=place[2])]
    arrow = findfirst(_is_arrow, m.marks)
    if arrow !== nothing && all(!isnothing, place)
        tip = map(_coordinate, m.marks[arrow].points[2])
        all(i -> tip[i] !== nothing && tip[i][2] === place[i][2], 1:2) &&
            push!(handles, (; name=:tip, x=(place[1][1] + tip[1][1], place[1][2]), y=(place[2][1] + tip[2][1], place[2][2])))
    end
    return handles
end
mark_handles(_) = NamedTuple[]

# The shape with its point `i` moved to `x` and `y`, either of them `nothing` to keep it.
function _move_point(m::PrimitiveMark, i, x, y, unit)
    points = copy(m.points)
    points[i] = (_moved(points[i][1], x, unit), _moved(points[i][2], y, unit))
    return PrimitiveMark(m.plottype, points, m.attributes, m.transform)
end

# The shape placed at `x` and `y`.
function _move_place(m::PrimitiveMark, x, y, unit)
    t = m.transform
    transform = MarkTransform(t.a, t.b, _moved(t.tx, x, unit), t.c, t.d, _moved(t.ty, y, unit))
    return PrimitiveMark(m.plottype, m.points, _placed_attributes(m.plottype, m.attributes, x, y, unit), transform)
end
# A label placed in the panel grows away from its nearest edges, so it stays inside the panel; a
# label placed on the data takes its default alignment again.
_placed_attributes(::Type, attributes, x, y, unit) = attributes
_placed_attributes(::Type{<:Makie.Text}, attributes, x, y, ::Nothing) = attributes
_placed_attributes(::Type{<:Makie.Text}, attributes, x, y, unit::Symbol) = unit === :relative ?
    merge(attributes, (; align=(x < 0.5 ? :left : :right, y > 0.5 ? :top : :bottom))) :
    Base.structdiff(attributes, NamedTuple{(:align,)})

"""
    move_mark(mark::AbstractMark, handle::Symbol, x, y; unit=nothing) -> AbstractMark

The shape with its handle `handle` moved to `(x, y)`, either of them `nothing` to keep it. The
numbers are in the unit of the handle, or in `unit` when given: `:data` for values on the axes and
`:relative` for fractions of the panel. See [`mark_handles`](@ref) for the handles of a shape.

When `unit` is given for the place of a label, `T(x, y) * visual(Text, 0, 0; text = "peak")`, the
label also takes an alignment: in `:relative` units, it grows away from its nearest edges of the
panel, such as `align = (:left, :top)` near the top-left corner; in `:data` units, it loses its
`align`.
"""
function move_mark(m::PrimitiveMark, handle::Symbol, x, y; unit::Union{Nothing,Symbol}=nothing)
    any(h -> h.name === handle, mark_handles(m)) || throw(ArgumentError("The shape has no handle `$handle`."))
    handle === :place && return _move_place(m, x, y, unit)
    return _move_point(m, handle === :start ? 1 : 2, x, y, unit)
end
function move_mark(m::CompositeMark, handle::Symbol, x, y; unit::Union{Nothing,Symbol}=nothing)
    handles = mark_handles(m)
    any(h -> h.name === handle, handles) || throw(ArgumentError("The shape has no handle `$handle`."))
    handle === :place && return CompositeMark(AbstractMark[_move_place(child, x, y, unit) for child in m.marks])
    ## The tip of the arrow, from the place of the label.
    place = first(handles)
    marks = copy(m.marks)
    arrow = findfirst(_is_arrow, marks)
    tip(v, c) = v === nothing ? nothing : v - c[1]
    marks[arrow] = _move_point(marks[arrow], 2, tip(x, place.x), tip(y, place.y), nothing)
    return CompositeMark(marks)
end

mark_handles(a::AnnotationMark) = a.mark isa AbstractMark ? mark_handles(a.mark) : NamedTuple[]
function move_mark(a::AnnotationMark, handle::Symbol, x, y; unit::Union{Nothing,Symbol}=nothing)
    a.mark isa AbstractMark || throw(ArgumentError("The annotation has no draggable handle `$handle`."))
    return AnnotationMark(move_mark(a.mark, handle, x, y; unit), a.autolimits, a.inspectable, nothing)
end
