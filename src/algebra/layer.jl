using Makie: Makie, BarPlot, BoxPlot, Contour, Contourf, CrossBar, Heatmap, Plot, Stem, Surface, Violin, Waterfall, plot, rich, to_value
using StructArrays: uniquesorted
using Tables: columns

"""
    AbstractDrawable

Abstract type encoding objects that can be drawn via `draw`.
"""
abstract type AbstractDrawable end

"""
    AbstractAlgebraic  <: AbstractDrawable

Abstract type encoding objects that can be combined together using `+` and `*`.
"""
abstract type AbstractAlgebraic <: AbstractDrawable end

"""
    Layer(steps, data, positional::AbstractVector, named::AbstractDict)

Algebraic object encoding a single layer of a visualization. It is composed of a dataset,
positional and named arguments, as well as the steps that apply to them, such as `visual(Lines)`, in order.
`Layer` objects can be multiplied, yielding a novel `Layer` object, or added,
yielding a `Layers` object.
"""
Base.@kwdef struct Layer <: AbstractAlgebraic
    ## The steps that apply to the processed layer, in order: visuals, `apply`s and other functions.
    steps::Vector{Any} = Any[]
    ## A table, pregrouped arrays, the items whose paths the mapping reads, or nothing yet.
    data::Union{Nothing, Columns, Pregrouped, Items} = nothing
    positional::Arguments = Arguments()
    named::NamedArguments = NamedArguments()
    ## Whether `positional` comes from the header of a plot, which the line's own arguments replace.
    inherited::Bool = false
end

Layer(steps, data, positional, named) = Layer(steps, data, positional, named, false)

"""
    transformation(f) -> Layer

Wrap a transformation callable `f` (such as a visual or `apply` step) into a [`Layer`](@ref) that
can be multiplied onto data and mapping layers.
"""
transformation(f) = Layer(steps = Any[f])

"""
    data(table)

Create a [`Layer`](@ref) with its data field set to a table-like object. An Observable table,
or a named tuple with Observable columns, gives an Observable of layers. Drawing it with
`figure` connects future data updates.

There are no type restrictions on this object, as long as it respects the Tables interface.
In particular, any one of [these formats](https://github.com/JuliaData/Tables.jl/blob/main/INTEGRATIONS.md)
should work out of the box. A collection of items stays as it
is: the paths of a mapping, such as `:data.V`, read its items when the plot is drawn.

In a [`@plot`](@ref) block, the layer keeps the code of the table, such as `rows`, which
`repr(plot)` prints. To create a fully specified layer, the layer created with `data` needs to be multiplied with the output of [`mapping`](@ref).

```julia
spec = data(...) * mapping(...)
```
"""
data(df; code=nothing) = _hasobs(df) ? _lift_call(data, df) : is_item_source(df) ? Layer(data = Items(df)) : Layer(data = Columns(columns(df), code, group_form(df)))
data(c::Columns) = Layer(data = c)
data(p::Pregrouped) = Layer(data = p)

"""
    mapping(positional...; named...)

Create a [`Layer`](@ref) with `positional` and `named` selectors. Observable selectors and
functions after `=>` update their mappings when drawn with `figure`.
These selectors will be translated into input data for the Makie plotting function or
Grafico analysis that is chosen to visualize the `Layer`.

A `Layer` created with `mapping` does not have a data source by default, you can add one by
multiplying with the output of the [`data`](@ref) function.

The positional and named selectors of `mapping` are converted to actual input
data for the plotting function that will be selected via `visual`.
The translation from selector to data differs according to the `data` source.

## Tabular data

When a `mapping` is combined with a `data(tabular)` where tabular is some
Tables.jl-compatible object, each argument will be interpreted as a column
selector. Additionally, it's allowed to specify columns outside of the dataset
directly by wrapping the values in `direct`. The values can either be vectors
that have to match the number of rows from the tabular data, or scalars that
will be expanded as if they were a column filled with the same value.

```julia
mapping(
    :x,                        # column named "x"
    "a column";                # column named "a column"
    color = 1,                 # first column
    marker = direct("abc"),    # a new column filled with the string "abc"
    linestyle = direct(1:3),   # a new column, length must match the table
)
```

## `nothing`

If no `data` is set, each entry of `mapping` should be an `AbstractVector`
that specifies a column of data directly. Scalars like strings for example
will be expanded as if they were a column filled with the same value.
This is useful when a legend should be shown, but there's only one group.

```julia
mapping(
    1:3,               # a column with values 1 to 3
    [4, 5, 6],         # a column with values 4 to 6 
    color = "group 1", # a column with repeated value "group 1"         
)
```

## Pregrouped

With `data(Pregrouped()) * mapping(...)` or the shortcut `pregrouped(...)`,
each element in `mapping` specifies input data directly, like with `nothing`.
However, in this mode, data should be passed in pregrouped.
Categorical variables should come as a vector of categories, while numerical
variables should come as a vector of vectors of values, with as many inner vectors
as there are groups in the categorical variables.

```julia
pregrouped(
    [[1, 2, 3], [4, 5]], # two grouped vectors, of length 3 and 2
    color = ["A", "B"]   # a vector with two categorical group values
)
```
"""
mapping(args...; kwargs...) = _hasobs((args,(;kwargs...))) ? _lift_call(mapping,args...;kwargs...) :
    Layer(positional = collect(Any,args),named = NamedArguments(kwargs))

function _promote_dropped_positions(positional::Vector, named::NamedArguments, dropped::Set{Symbol})
    (isempty(dropped) || isempty(positional)) && return positional, named
    promoted = NamedArguments()
    for (name, val) in zip((:x, :y, :z), positional)
        name in dropped && continue
        store!(promoted, name, val)
    end
    return Any[], merge(promoted, named)
end

function Base.:*(l::Layer, l′::Layer)
    steps = Any[l.steps; l′.steps]
    data = isnothing(l′.data) ? l.data : l′.data
    removed = Set(k for (k, v) in pairs(l′.named) if v === nothing)
    dropped_pos = intersect(removed, (:x, :y, :z))
    base_pos, base_named = isempty(l′.positional) ? _promote_dropped_positions(l.positional, l.named, dropped_pos) : (l.positional, l.named)
    positional = vcat(base_pos, l′.positional)
    ## A role set to `nothing`, as in `mapping(color = nothing)` or `mapping(x = nothing)`, removes the role.
    named = merge(base_named, l′.named)
    isempty(removed) || (named = filterkeys(k -> !(k in removed), named))
    ## Arguments by place stay those of a header only when both layers took theirs from one.
    inherited = !isempty(positional) && (isempty(l.positional) || l.inherited) && (isempty(l′.positional) || l′.inherited)
    return Layer(; steps, data, positional, named, inherited)
end

## Arguments by name

# The plot type that a layer draws: that of its last visual that names one, or `nothing`.
function drawn_plottype(layer::Layer)
    plottype::Union{Nothing, PlotType} = nothing
    for step in layer.steps
        step isa Visual && step.plottype !== Plot{plot} && (plottype = step.plottype)
    end
    return plottype
end

# The value of a fixed argument as a mapping takes it: with rows, a value for every row.
fixed_value(data, value) = data === nothing ? value : direct(value)

"""
    place_arguments(layer::Layer) -> Layer

The layer with the arguments of its plot type in Makie's order, by place: those mapped by place, by
name, such as `y` in `mapping(y = :height)`, and those fixed in `visual`. Arguments by place fill the
names of a form of the plot type in order, so `mapping(:a, :b)` is `mapping(x = :a, y = :b)` for
`Scatter`. The arguments of a line replace those of the header of its plot. An argument that a
layer gives twice, by place and by name, or mapped and fixed in `visual`, is an error.
"""
function place_arguments(layer::Layer)::Layer
    ## A mark with all its fields fixed sits at the origin.
    origin = _at_origin(only_step(layer), layer)
    origin === nothing || return origin
    ## An `apply` computes on the positions of the rows, x, y and z; the visual after it draws the
    ## result, whose arguments are placed when it is drawn.
    found = layer.steps
    any(step -> step isa Apply, found) && return _positions_placed(layer)
    plottype = drawn_plottype(layer)
    forms = plottype === nothing ? POINT_SIGNATURES : signatures(plottype)::Forms
    ## The arguments that the visuals fix, by name and by place.
    fixed, fixed_places = NamedArguments(), Any[]
    for step in found
        step isa Visual || continue
        merge!(fixed, step.fixed)
        append!(fixed_places, step.arguments)
    end
    if forms === nothing
        isempty(fixed) || error("`$(plottype)` takes its arguments by place, not by name: $(join(keys(fixed), ", "))")
        isempty(fixed_places) && return layer
        return _placed(layer, plottype, [layer.positional; Any[fixed_value(layer.data, v) for v in fixed_places]], layer.named, (;))
    end
    names = _names(forms)
    isempty(layer.positional) && isempty(fixed) && isempty(fixed_places) && !any(in(names), keys(layer.named)) && return layer
    named, rest = Dict{Symbol,Any}(), NamedArguments()
    for (k, v) in pairs(layer.named)
        store!(k in names ? named : rest, k, v)
    end
    for (k, v) in pairs(fixed)
        haskey(named, k) && error("The argument $k of `$(plottype)` is both mapped and fixed in `visual`. Give it in one of them.")
        named[k] = fixed_value(layer.data, v)
    end
    places, inherited = layer.positional, layer.inherited
    if !isempty(fixed_places)
        isempty(places) || inherited || error("`$(plottype)` takes its arguments by place both from `mapping` and from `visual`. Give them in one of them.")
        places, inherited = Any[fixed_value(layer.data, v) for v in fixed_places], false
    end
    given = keys(named)
    best, best_used, form_chosen = nothing, -1, nothing
    for form in forms
        issubset(given, form) || continue
        assigned = Dict{Symbol,Any}()
        valid = true
        for (i, value) in enumerate(places)
            if i > length(form)
                valid = inherited
                break
            end
            if form[i] in given
                inherited || (valid = false)
                continue
            end
            assigned[form[i]] = value
        end
        valid && length(assigned) + length(given) == length(form) || continue
        used = length(assigned)
        if used > best_used
            best, best_used, form_chosen = assigned, used, form
        end
        inherited || break
    end
    if form_chosen === nothing
        written = [isempty(places) ? String[] : ["$(length(places)) by place"]; ["$k by name" for k in given]]
        error("`$(something(plottype, Scatter))` takes the arguments ", join(("(" * join(f, ", ") * ")" for f in forms), ", ", " or "),
            ", but the layer gives ", isempty(written) ? "none" : join(written, " and "), ".")
    end
    positional = Any[haskey(best, name) ? best[name] : named[name] for name in form_chosen]
    return _placed(layer, plottype, positional, rest, plottype === nothing ? (;) : form_attributes(plottype, form_chosen))
end

_at_origin(_, ::Layer) = nothing

# The layer with x, y and z by name in the first three places, for an `apply` to compute on. A
# place that nothing fills stays empty, `nothing`.
function _positions_placed(layer::Layer)::Layer
    any(in((:x, :y, :z)), keys(layer.named)) || return layer
    positional = collect(Any, layer.positional)::Vector{Any}
    for (place, name) in enumerate((:x, :y, :z))
        haskey(layer.named, name) || continue
        if place <= length(positional) && positional[place] !== nothing
            layer.inherited || error("`mapping` gives $name both by place and by name. Give it in one of them.")
        end
        append!(positional, fill(nothing, max(0, place - length(positional))))
        positional[place] = layer.named[name]
    end
    named = filterkeys(!in((:x, :y, :z)), layer.named)
    return Layer(layer.steps, layer.data, positional, named, false)
end

# The layer with `positional` and `named`, its visuals without fixed arguments, and the attributes
# that its form implies, unless a visual sets them.
function _placed(layer::Layer, plottype, positional, named, implied::NamedTuple)
    unfixed(step) = step isa Visual ? Visual(step; arguments = Any[], fixed = NamedArguments()) : step
    found = Any[unfixed(step) for step in layer.steps]
    set = Set(k for step in found if step isa Visual for k in keys(step.attributes))
    extra = NamedArguments(k => v for (k, v) in pairs(implied) if !(k in set))
    isempty(extra) || push!(found, Visual(Plot{plot}, extra, nothing))
    return Layer(found, layer.data, positional, named, false)
end

## Axes by number

# The axis and the argument that the name of a mapped value gives, such as `:y2 => :y` for `y2` and
# `:y2 => :lower` for `lower2`, the lower end of a `Band` on the axis `y2`; or `nothing` for one without a number.
function numbered(key)::Union{Nothing,Pair{Symbol,Symbol}}
    found = match(r"^(x|y|lower|upper)([2-9]|[1-9]\d+)$", String(key))
    found === nothing && return nothing
    argument = Symbol(found[1])
    return Symbol(argument === :x ? :x : :y, found[2]) => argument
end
# The arguments that hold positions on an x or a y axis.
_on_letter(letter::Symbol) = letter === :x ? (:x,) : (:y, :lower, :upper)

# Whether the role `key` gives positions on an axis with the letter `:x` or `:y`.
function _gives(key::Symbol, letter::Symbol)::Bool
    found = numbered(key)
    return key in _on_letter(letter) || found !== nothing && last(found) in _on_letter(letter)
end

# The step of a layer that draws on other axes than `x` and `y`, such as `(:x, :y2)`. It changes no values.
struct OnAxes <: Function
    names::Tuple{Symbol, Symbol}
end
(::OnAxes)(layer) = layer

function axes_of(layer::Layer)::Tuple{Symbol, Symbol}
    found = findfirst(step -> step isa OnAxes, layer.steps)
    return found === nothing ? (:x, :y) : (layer.steps[found]::OnAxes).names
end
on_axes(names, layer::Layer) = axes_of(layer) == names ? layer :
    Layer(Any[OnAxes(names); layer.steps], layer.data, layer.positional, layer.named, layer.inherited)

"""
    per_axis(layer::Layer) -> Vector{Pair{Tuple{Symbol,Symbol},Layer}}

The layers that `layer` draws, one for each axis that its mapping names, with the x and y axis of each:

    mapping(:day, :air; y2 = :rain)      (:x, :y)  => mapping(:day, :air)
                                         (:x, :y2) => mapping(:day; y = :rain)
"""
function per_axis(layer::Layer)::Vector{Pair{Tuple{Symbol,Symbol},Layer}}
    given = Pair{Symbol,Symbol}[]
    for key in keys(layer.named)
        found = numbered(key)
        found === nothing || push!(given, found)
    end
    isempty(given) && return [axes_of(layer) => layer]
    by_place(place) = length(layer.positional) >= place && layer.positional[place] !== nothing
    function names(letter, place)
        found = Symbol[]
        for (name, argument) in given
            argument in _on_letter(letter) && !(name in found) && push!(found, name)
        end
        found = found[sortperm(Int[axis_number(name) for name in found])]
        first_axis = by_place(place) || any(in(_on_letter(letter)), keys(layer.named))
        return first_axis || isempty(found) ? [letter; found] : found
    end
    xs, ys = names(:x, 1), names(:y, 2)
    length(xs) == 1 || length(ys) == 1 || throw(ArgumentError(
        "`mapping` names the axes $(join([xs; ys], ", ")), but not which x belongs to which y. Use one `mapping` for each pair."))
    return [(x, y) => _on_pair(layer, x, y) for x in xs for y in ys]
end

# The part of `layer` on the axes `x` and `y`, with its values under the names without a number.
function _on_pair(layer::Layer, x::Symbol, y::Symbol)::Layer
    positional, named, replaced = copy(layer.positional), NamedArguments(), layer.inherited
    for (place, name) in enumerate((x, y))
        axis_number(name) > 1 && length(positional) >= place || continue
        positional[place], replaced = nothing, true
    end
    for (key, value) in pairs(layer.named)
        found = numbered(key)
        if found !== nothing
            first(found) in (x, y) && store!(named, last(found), value)
        elseif !(axis_number(x) > 1 && key in _on_letter(:x)) && !(axis_number(y) > 1 && key in _on_letter(:y))
            haskey(named, key) || store!(named, key, value)
        end
    end
    return Layer(layer.steps, layer.data, positional, named, replaced)
end

## Format for layer after processing
const PlotType = Type{<:Plot}

Base.@kwdef struct ProcessedLayer <: AbstractDrawable
    plottype::PlotType = Plot{plot}
    primary::NamedArguments = NamedArguments()
    positional::Arguments = Arguments()
    named::NamedArguments = NamedArguments()
    labels::MixedArguments = MixedArguments()
    attributes::Dict{Symbol,Any} = Dict{Symbol,Any}()
    scale_mapping::OrderedDict{KeyType, Symbol} = OrderedDict{KeyType, Symbol}() # the name of the scale of each value that does not take the first one of its channel, in a sum of plots
    label::Union{Nothing, Symbol} = nothing # for selective styling via `visual(target(label))`
    axis_names::Tuple{Symbol, Symbol} = (:x, :y) # the x and y axis of its panel that show its positions, such as `(:x, :y2)`
    axes::Int = 1 # which of the Makie axes of its panel draws it, when the panel has several x or y axes
    line::Union{Nothing, Symbol} = nothing # the line of the plot that drew it: its name, such as `f`, or its place, such as `Symbol("line 1")`
    axis_transforms::OrderedDict{Symbol, Base.Callable} = OrderedDict{Symbol, Base.Callable}() # channel type => forward scale function so analyses can fit in scale space (inverse via `Makie.inverse_transform`)
    scale_assumed_channel::OrderedDict{Int, Symbol} = OrderedDict{Int, Symbol}() # positional => channel the analysis assumed when fitting in scale space, checked against the resolved layer
end

# A copy of `p` with the fields that the keywords give.
function ProcessedLayer(p::ProcessedLayer; plottype = p.plottype, primary = p.primary, positional = p.positional,
        named = p.named, labels = p.labels, attributes = p.attributes, scale_mapping = p.scale_mapping, label = p.label,
        axis_names = p.axis_names, axes = p.axes, line = p.line, axis_transforms = p.axis_transforms,
        scale_assumed_channel = p.scale_assumed_channel)::ProcessedLayer
    return ProcessedLayer(plottype, primary, positional, named, labels, attributes, scale_mapping, label, axis_names, axes,
        line, axis_transforms, scale_assumed_channel)
end

"""
    ProcessedLayer(l::Layer)

Process a `Layer` and return the resulting `ProcessedLayer`.

Note that this method should not be used anymore as processing a `Layer`
can now potentially return multiple `ProcessedLayer` objects.
Therefore, you should use the plural form `ProcessedLayers(layer)`.
"""
function ProcessedLayer(l::Layer)
    processedlayers = ProcessedLayers(l)
    n = length(processedlayers.layers)
    if n != 1
        error("Received $n `ProcessedLayer`s when calling `ProcessedLayer(layer)`. If you have a layer whose processing returns zero or multiple `ProcessedLayer`s, use `ProcessedLayers(layer)` instead.")
    end
    return processedlayers.layers[]
end

# The number of pieces of `pl`, for which each of its arguments holds one entry. An argument with one
# entry gives it to every piece.
function npieces(pl::ProcessedLayer)::Int
    found = 1
    for columns in (pl.positional, values(pl.primary), values(pl.named)), column in columns
        column isa AbstractVector && length(column) != 1 && (found = length(column))
    end
    return found
end

# The piece `i` of `pl`, with the entry `i` of each of its arguments.
function slice(pl::ProcessedLayer, i::Int)
    entry(column) = column isa AbstractVector ? column[length(column) == 1 ? 1 : i] : column
    labels, primary, named = MixedArguments(), NamedArguments(), NamedArguments()
    for (k, column) in pairs(pl.labels)
        store!(labels, k, entry(column))
    end
    for (k, column) in pairs(pl.primary)
        store!(primary, k, entry(column))
    end
    positional = Any[entry(column) for column in pl.positional]
    for (k, column) in pairs(pl.named)
        store!(named, k, entry(column))
    end
    return ProcessedLayer(pl; labels, primary, positional, named)
end

## Get scales from a `ProcessedLayer`

function uniquevalues(v::AbstractArray)
    _v = vec(v)
    perm = sortperm(_v; lt = natural_lt)
    return collect(uniquesorted(_v, perm))
end

to_label(label::AbstractString) = label
to_label(label::Makie.RichText) = label
to_label(labels::AbstractArray) = reduce(mergelabels, labels)


# The palette of a categorical scale of `role` that `Scales` gives none.
function _default_categorical_palette(role::Symbol)
    role === :color && return _default_categorical_colors
    role === :marker && return _unobserve(Makie.current_default_theme()[:palette][:marker])
    role === :linestyle && return _unobserve(Makie.current_default_theme()[:palette][:linestyle])
    role === :wrap && return wrapped()
    role === :side && return [:left, :right]
    role in (:x, :y, :row, :col, :group, :dodge_x, :dodge_y, :stack, :linewidth) && return Makie.automatic
    throw(ArgumentError("The categories of `$role` need a palette: `Scales($role = (; palette = [...]))`."))
end

# Bins of ranges of numbers take colours from the colormap, in order; other categories take the
# colours of the palette.
function _default_categorical_colors(categories::AbstractVector{<:Bin})
    all(isrange, categories) || return Cycler(_unobserve(Makie.current_default_theme()[:palette][:color])).(categories)
    cmap = _unobserve(Makie.current_default_theme()[:colormap])
    return apply_palette(from_continuous(cmap), categories)
end
function _default_categorical_colors(categories::AbstractVector)
    pal = get_categorical_palette(:color, _unobserve(Makie.current_default_theme()[:palette][:color]))
    return apply_palette(pal, categories)
end

# The palette of `role` that `Scales` gives: a colormap with many colours is sampled from end to end.
function get_categorical_palette(role::Symbol, palette)
    palette === nothing && return _default_categorical_palette(role)
    role === :color || return palette
    if palette isa Symbol
        colors = Makie.to_colormap(palette)
        return length(colors) > 32 ? from_continuous(palette) : colors
    end
    return palette isa Makie.ColorGradient ? from_continuous(palette) : palette
end

const ChannelMapping = OrderedDict{Union{Int, Symbol}, Symbol}

# The settings that `Scales` gives the scale of `channel` named `scale_id`, or none.
get_scale_props(scale_props::Dict{ScaleKey, Any}, channel::Symbol, scale_id::Union{Symbol, Nothing})::OrderedDict{Symbol, Any} =
    get(scale_props, ScaleKey(channel, scale_id), OrderedDict{Symbol, Any}())

# The label of each `DimsIndex` among `values`, the values of a role for each piece of `p`: the labels of
# the positional arguments that change with the index only, such as "a" and "b" for
# `mapping([:a, :b]; color = dims(1))`, or for `mapping([:a, :b], [:c :d]; row = dims(1), col = dims(2))`,
# whose columns are "c" and "d".
function build_dims_labels_dict(values, p::ProcessedLayer)
    ## The pieces that have each index.
    pieces_of = OrderedDict{DimsIndex, Vector{Int}}()
    for (j, v) in enumerate(values), di in (v isa AbstractArray ? v : (v,))
        di isa DimsIndex && push!(get!(Vector{Int}, pieces_of, di), j)
    end
    found = Dict{DimsIndex, Any}()
    for (di, pieces) in pieces_of
        texts, same = Any[], Any[]
        for (k, labels) in pairs(p.labels)
            k isa Integer && labels isa AbstractVector || continue
            all(js -> allequal(view(labels, js)), Base.values(pieces_of)) || continue
            push!(allequal(labels) ? same : texts, labels[first(pieces)])
        end
        ## Without a label that differs, as for `mapping([:a, :a], …)`, the shared one still says more than an index.
        isempty(texts) && append!(texts, Iterators.filter(!isequal(""), same))
        isempty(texts) || (found[di] = length(texts) == 1 ? only(texts) : labeljoin(texts, ", "))
    end
    return found
end

function labeljoin(labels, sep)
    return foldl((l1, l2) -> _labeljoin(l1, l2, sep), labels)
end

_labeljoin(s1::AbstractString, s2::AbstractString, sep) = join((s1, s2), sep)
_labeljoin(s1::Makie.RichText, s2, sep) = rich(s1, sep, s2)
_labeljoin(s1, s2::Makie.RichText, sep) = rich(s1, sep, s2)
_labeljoin(s1::Makie.RichText, s2::Makie.RichText, sep) = rich(s1, sep, s2)

# Add dimensional labels to the scale properties if datavalues contains DimsIndex entries.
# Returns the original props if no dims labels are needed, or a new dictionary with :dim_labels added.
function add_dims_labels_if_needed(props, datavalues, values, processedlayer::ProcessedLayer)
    eltype(datavalues) <: Grafico.DimsIndex || return props

    dim_labels_dict = build_dims_labels_dict(values, processedlayer)

    isempty(dim_labels_dict) && return props

    return merge(props, OrderedDict{Symbol, Any}(:dim_labels => dim_labels_dict))
end

function categoricalscales(processedlayer::ProcessedLayer, scale_props, mapped_channels::ChannelMapping)
    categoricals = MixedArguments()
    merge!(categoricals, processedlayer.primary)
    for (i, v) in enumerate(processedlayer.positional)
        iscategoricalcontainer(v) && store!(categoricals, i, v)
    end

    categoricalscales = OrderedDict{KeyType, CategoricalScale}()
    for (key, val) in pairs(categoricals)
        channeltype = hardcoded_or_mapped_channel(processedlayer, key, mapped_channels)
        scale_id = get(processedlayer.scale_mapping, key, nothing)
        datavalues = key isa Integer ? mapreduce(uniquevalues, mergesorted, val) : uniquevalues(val)
        label = to_label(get(processedlayer.labels, key, ""))
        props = get_scale_props(scale_props, channeltype, scale_id)

        # Add dimensional labels if this scale uses DimsIndex values
        props = add_dims_labels_if_needed(props, datavalues, val, processedlayer)

        categoricalscales[key] = CategoricalScale(channeltype, datavalues, label, props)
    end
    return categoricalscales
end

function has_zcolor(pl::ProcessedLayer)
    for field in (:primary, :named, :attributes)
        haskey(getproperty(pl, field), :color) && return false
    end
    return pl.plottype <: Union{Heatmap, Contour, Contourf, Surface}
end

# This method works on a "sliced" `ProcessedLayer`
function continuousscales(processedlayer::ProcessedLayer, scale_props)
    continuous = MixedArguments()
    for (key, v) in pairs(processedlayer.named)
        iscontinuous(v) && store!(continuous, key, v)
    end
    for (i, v) in enumerate(processedlayer.positional)
        iscontinuous(v) && store!(continuous, i, v)
    end

    mapped_channels = channel_mapping(processedlayer)

    continuousscales = OrderedDict{KeyType, ContinuousScale}()
    for (key, val) in pairs(continuous)
        if hardcoded_mapping(key) !== nothing
            error("The `$key` mapping was used with continuous data but can only be used with categorical data. Put the values into bins with `binned(:column)`.")
        end
        channel = mapped_channels[key]
        scale_id = get(processedlayer.scale_mapping, key, nothing)
        props = get_scale_props(scale_props, channel, scale_id)
        extrema = extrema_finite(val)
        label = to_label(get(processedlayer.labels, key, ""))
        continuousscales[key] = ContinuousScale(channel, extrema, label, copy(props))
    end

    # this is now handled via channel mapping plus custom Entry functions per plot type

    # # TODO: also encode colormap here
    return continuousscales
end

## Machinery to convert a `ProcessedLayer` to a grid of slices of `ProcessedLayer`s

function compute_grid_positions(categoricalscales, primary = NamedArguments())::Vector{Tuple{Int, Int}}

    rowscale = extract_single(:row, categoricalscales)
    colscale = extract_single(:col, categoricalscales)
    wrapscale = extract_single(:wrap, categoricalscales)

    if !isnothing(wrapscale)
        return haskey(primary, :wrap) ? Tuple{Int, Int}[primary[:wrap]] : Tuple{Int, Int}[position for position in plotvalues(wrapscale)]
    end
    ## The rows, then the columns, of the panels that a value of the scale of rows or columns takes.
    places(scale, key) = isnothing(scale) ? Int[1] : haskey(primary, key) ? Int[primary[key]] : Int[place for place in plotvalues(scale)]
    rowrange, colrange = places(rowscale, :row), places(colscale, :col)
    positions = Tuple{Int, Int}[]
    for i in rowrange, j in colrange
        push!(positions, (i, j))
    end
    return positions
end


function rescale(p::ProcessedLayer, categoricalscales::ScaleDict{CategoricalScale})
    mapped_channels = channel_mapping(p)

    primary = NamedArguments()
    for (key, values) in pairs(p.primary)
        channel = hardcoded_or_mapped_channel(p, key, mapped_channels)
        # we only rescale those columns early that are not used in the plot objects
        # and so will never need any special plot-dependent logic
        if channel in (:col, :row, :group, :wrap)
            scale_id = get(p.scale_mapping, key, nothing)
            scale = get(categoricalscales, ScaleKey(channel, scale_id), nothing)
            store!(primary, key, rescale(values, scale; allow_continuous = false)) # we know these channels are always categorical so we don't the option to mix continuous into it here (like drawing a scatter dot at 1.5 between A and B)
        else
            store!(primary, key, values)
        end
    end

    return ProcessedLayer(p; primary, p.positional, p.attributes)
end

# Determine whether entries from a `ProcessedLayer` should be merged
function mergeable(processedlayer::ProcessedLayer)::Bool
    plottype, primary = processedlayer.plottype, processedlayer.primary
    return mergeable(plottype, primary)
end

# Default fallback implementation
"""
    mergeable(plottype::Type{<: Plot}, primary::AbstractDict)::Bool

Return whether the entries for the layer with `plottype` and `primary` should be merged.
Merging means that all the data will be passed to a single plot call, instead of creating
one plot object per scale.

Return `true` if they **should** be merged, and `false` if **not** (the default).

Extending packages should also extend this function on their own plot types 
if they deem it necessary.  For example, beeswarm plots and violin plots
need to be merged for correctness.
"""
function mergeable(plottype::Type{<:Plot}, primary)
    return false
end

# merge violins for correct renormalization
mergeable(::Type{<:Violin}, primary) = true
# merge stacked or dodged barplots
mergeable(::Type{<:Union{BarPlot, CrossBar}}, primary) = true
# merge waterfall plots
mergeable(::Type{<:Waterfall}, primary) = true
# merge dodged boxplots and rain clouds, so that each knows how many groups share its place
mergeable(::Type{<:Union{BoxPlot, Makie.RainClouds}}, primary) = haskey(primary, :dodge)
# merge dodged or stacked histograms, whose groups share their bins
mergeable(::Type{<:Makie.Hist}, primary) = haskey(primary, :dodge) || haskey(primary, :stack)
# merge stem plots
mergeable(::Type{<:Union{Stem}}, primary) = true


_concat_data(arrays) = _concat_data_from(first(arrays), arrays)
_concat_data_from(first, arrays) = reduce(vcat, arrays)

# This method works on a list of "sliced" `ProcessedLayer`s
function concatenate(pls::AbstractVector{ProcessedLayer})
    pl = first(pls)
    ## The number of rows of each layer, which all its arguments share.
    ns = Int[]
    for pl in pls
        n = nothing
        for values in Iterators.flatten((pl.positional, values(pl.named)))
            n = n === nothing ? length(values) : assert_equal(n, length(values))
        end
        push!(ns, something(n, 0))
    end

    primary, named = NamedArguments(), NamedArguments()
    for key in keys(pl.primary)
        store!(primary, key, reduce(vcat, [fill(pl.primary[key], n) for (pl, n) in zip(pls, ns)]))
    end
    positional = Any[_concat_data([pl.positional[key] for pl in pls]) for key in keys(pl.positional)]
    for key in keys(pl.named)
        store!(named, key, _concat_data([pl.named[key] for pl in pls]))
    end

    return ProcessedLayer(pl; primary, positional, named)
end

function append_processedlayers!(pls_grid, processedlayer::ProcessedLayer, categoricalscales::ScaleDict{CategoricalScale})
    processedlayer = rescale(processedlayer, categoricalscales)
    tmp_pls_grid = map(_ -> ProcessedLayer[], pls_grid)
    for i in 1:npieces(processedlayer)
        pl = slice(processedlayer, i)
        gridpositions = compute_grid_positions(categoricalscales, pl.primary)
        for (i, j) in gridpositions
            push!(tmp_pls_grid[i, j], pl)
        end
    end

    ismergeable = mergeable(processedlayer)
    for (pls, tmp_pls) in zip(pls_grid, tmp_pls_grid)
        isempty(tmp_pls) && continue
        if ismergeable
            push!(pls, concatenate(tmp_pls))
        else
            append!(pls, tmp_pls)
        end
    end
    return pls_grid
end
