using Dictionaries: Dictionary, dictionary, set!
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
    Layer(transformation, data, positional::AbstractVector, named::AbstractDictionary)

Algebraic object encoding a single layer of a visualization. It is composed of a dataset,
positional and named arguments, as well as a transformation to be applied to those.
`Layer` objects can be multiplied, yielding a novel `Layer` object, or added,
yielding a `Layers` object.
"""
Base.@kwdef struct Layer <: AbstractAlgebraic
    transformation::Any = identity
    data::Any = nothing
    positional::Arguments = Arguments()
    named::NamedArguments = NamedArguments()
    ## Whether `positional` comes from the header of a plot, which the line's own arguments replace.
    inherited::Bool = false
end

Layer(transformation, data, positional, named) = Layer(transformation, data, positional, named, false)

"""
    transformation(f) -> Layer

Wrap a transformation callable `f` (such as a visual or `apply` step) into a [`Layer`](@ref) that
can be multiplied onto data and mapping layers.
"""
transformation(f) = Layer(transformation = f)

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
data(df; code=nothing) = _hasobs(df) ? _lift_call(data, df) : is_item_source(df) ? Layer(data = df) : Layer(data = Columns(columns(df), code, group_form(df)))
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

⨟(f, g) = f === identity ? g : g === identity ? f : g ∘ f

function _promote_dropped_positions(positional::Vector, named::NamedArguments, dropped::Set{Symbol})
    (isempty(dropped) || isempty(positional)) && return positional, named
    promoted = NamedArguments()
    for (name, val) in zip((:x, :y, :z), positional)
        name in dropped && continue
        insert!(promoted, name, val)
    end
    return Any[], merge(promoted, named)
end

function Base.:*(l::Layer, l′::Layer)
    transformation = l.transformation ⨟ l′.transformation
    data = isnothing(l′.data) ? l.data : l′.data
    removed = Set(k for (k, v) in pairs(l′.named) if v === nothing)
    dropped_pos = intersect(removed, (:x, :y, :z))
    base_pos, base_named = isempty(l′.positional) ? _promote_dropped_positions(l.positional, l.named, dropped_pos) : (l.positional, l.named)
    positional = vcat(base_pos, l′.positional)
    ## A role set to `nothing`, as in `mapping(color = nothing)` or `mapping(x = nothing)`, removes the role.
    named = merge(base_named, l′.named)
    isempty(removed) || (named = NamedArguments(filter(k -> !(k in removed), collect(keys(named))), [named[k] for k in keys(named) if !(k in removed)]))
    ## Arguments by place stay those of a header only when both layers took theirs from one.
    inherited = !isempty(positional) && (isempty(l.positional) || l.inherited) && (isempty(l′.positional) || l′.inherited)
    return Layer(; transformation, data, positional, named, inherited)
end

## Arguments by name

# The plot type that a layer draws: that of its last visual that names one, or `nothing`.
function drawn_plottype(layer::Layer)
    plottype = nothing
    for step in steps(layer.transformation)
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
function place_arguments(layer::Layer)
    ## A mark with all its fields fixed sits at the origin.
    origin = _at_origin(layer.transformation, layer)
    origin === nothing || return origin
    ## An `apply` computes on the positions of the rows, x, y and z; the visual after it draws the
    ## result, whose arguments are placed when it is drawn.
    computes = any(step -> step isa Apply, steps(layer.transformation))
    computes && return _positions_placed(layer)
    plottype = drawn_plottype(layer)
    forms = plottype === nothing ? POINT_SIGNATURES : signatures(plottype)
    visuals = computes ? Visual[] : filter(step -> step isa Visual, steps(layer.transformation))
    fixed = foldl(merge, (v.fixed for v in visuals); init = NamedArguments())
    fixed_places = reduce(vcat, (v.arguments for v in visuals); init = Any[])
    if forms === nothing
        isempty(fixed) || error("`$(plottype)` takes its arguments by place, not by name: $(join(keys(fixed), ", "))")
        isempty(fixed_places) && return layer
        return _placed(layer, plottype, [layer.positional; Any[fixed_value(layer.data, v) for v in fixed_places]], layer.named, (;))
    end
    names = _names(forms)
    isempty(layer.positional) && isempty(fixed) && isempty(fixed_places) && !any(in(names), keys(layer.named)) && return layer
    named = Dict{Symbol,Any}(k => v for (k, v) in pairs(layer.named) if k in names)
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
    rest = NamedArguments(Symbol[k for k in keys(layer.named) if !(k in names)], Any[v for (k, v) in pairs(layer.named) if !(k in names)])
    return _placed(layer, plottype, positional, rest, plottype === nothing ? (;) : form_attributes(plottype, form_chosen))
end

_at_origin(_, ::Layer) = nothing

# The layer with x, y and z by name in the first three places, for an `apply` to compute on. A
# place that nothing fills stays empty, `nothing`.
function _positions_placed(layer::Layer)
    any(in((:x, :y, :z)), keys(layer.named)) || return layer
    positional = Any[layer.positional...]
    for (place, name) in enumerate((:x, :y, :z))
        haskey(layer.named, name) || continue
        if place <= length(positional) && positional[place] !== nothing
            layer.inherited || error("`mapping` gives $name both by place and by name. Give it in one of them.")
        end
        append!(positional, fill(nothing, max(0, place - length(positional))))
        positional[place] = layer.named[name]
    end
    named = filterkeys(!in((:x, :y, :z)), layer.named)
    return Layer(layer.transformation, layer.data, positional, named, false)
end

# The layer with `positional` and `named`, its visuals without fixed arguments, and the attributes
# that its form implies, unless a visual sets them.
function _placed(layer::Layer, plottype, positional, named, implied::NamedTuple)
    unfixed(step) = step isa Visual ? Visual(step; arguments = Any[], fixed = NamedArguments()) : step
    found = map(unfixed, steps(layer.transformation))
    set = Set(k for step in found if step isa Visual for k in keys(step.attributes))
    extra = NamedArguments(Symbol[k for k in keys(implied) if !(k in set)], Any[v for (k, v) in pairs(implied) if !(k in set)])
    isempty(extra) || push!(found, Visual(Plot{plot}, extra, nothing))
    transformation = foldl(⨟, found; init = identity)
    return Layer(transformation, layer.data, positional, named, false)
end

## Axes by number

# The axis and the argument that the name of a mapped value gives, such as `:y2 => :y` for `y2` and
# `:y2 => :lower` for `lower2`, the lower end of a `Band` on the axis `y2`; or `nothing` for one without a number.
function numbered(key)
    found = match(r"^(x|y|lower|upper)([2-9]|[1-9]\d+)$", String(key))
    found === nothing && return nothing
    argument = Symbol(found[1])
    return Symbol(argument === :x ? :x : :y, found[2]) => argument
end
# The arguments that hold positions on an x or a y axis.
_on_letter(letter::Symbol) = letter === :x ? (:x,) : (:y, :lower, :upper)

# Whether `named` gives positions on an axis with the letter `:x` or `:y`.
_gives(named, letter::Symbol) = any(key -> key in _on_letter(letter) || (found = numbered(key)) !== nothing && last(found) in _on_letter(letter), keys(named))

# The step of a layer that draws on other axes than `x` and `y`, such as `(:x, :y2)`. It changes no values.
struct OnAxes <: Function
    names::Tuple{Symbol, Symbol}
end
(::OnAxes)(layer) = layer

function axes_of(layer::Layer)::Tuple{Symbol, Symbol}
    found = findfirst(step -> step isa OnAxes, steps(layer.transformation))
    return found === nothing ? (:x, :y) : steps(layer.transformation)[found].names
end
on_axes(names, layer::Layer) = axes_of(layer) == names ? layer :
    Layer(OnAxes(names) ⨟ layer.transformation, layer.data, layer.positional, layer.named, layer.inherited)

"""
    per_axis(layer::Layer) -> Vector{Pair{Tuple{Symbol,Symbol},Layer}}

The layers that `layer` draws, one for each axis that its mapping names, with the x and y axis of each:

    mapping(:day, :air; y2 = :rain)      (:x, :y)  => mapping(:day, :air)
                                         (:x, :y2) => mapping(:day; y = :rain)
"""
function per_axis(layer::Layer)::Vector{Pair{Tuple{Symbol,Symbol},Layer}}
    given = filter(!isnothing, map(numbered, collect(keys(layer.named))))
    isempty(given) && return [axes_of(layer) => layer]
    by_place(place) = length(layer.positional) >= place && layer.positional[place] !== nothing
    function names(letter, place)
        found = sort(unique(name for (name, argument) in given if argument in _on_letter(letter)); by=axis_number)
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
            first(found) in (x, y) && set!(named, last(found), value)
        elseif !(axis_number(x) > 1 && key in _on_letter(:x)) && !(axis_number(y) > 1 && key in _on_letter(:y))
            haskey(named, key) || insert!(named, key, value)
        end
    end
    return Layer(layer.transformation, layer.data, positional, named, replaced)
end

## Format for layer after processing
const PlotType = Type{<:Plot}

Base.@kwdef struct ProcessedLayer <: AbstractDrawable
    plottype::PlotType = Plot{plot}
    primary::NamedArguments = NamedArguments()
    positional::Arguments = Arguments()
    named::NamedArguments = NamedArguments()
    labels::MixedArguments = MixedArguments()
    attributes::NamedArguments = NamedArguments()
    scale_mapping::Dictionary{KeyType, Symbol} = Dictionary{KeyType, Symbol}() # the name of the scale of each value that does not take the first one of its channel, in a sum of plots
    label::Union{Nothing, Symbol} = nothing # for selective styling via `visual(target(label))`
    axis_names::Tuple{Symbol, Symbol} = (:x, :y) # the x and y axis of its panel that show its positions, such as `(:x, :y2)`
    axes::Int = 1 # which of the Makie axes of its panel draws it, when the panel has several x or y axes
    line::Union{Nothing, Symbol} = nothing # the line of the plot that drew it: its name, such as `f`, or its place, such as `Symbol("line 1")`
    axis_transforms::Dictionary{Type{<:VisualChannel}, Base.Callable} = Dictionary{Type{<:VisualChannel}, Base.Callable}() # channel type => forward scale function so analyses can fit in scale space (inverse via `Makie.inverse_transform`)
    scale_assumed_channel::Dictionary{Int, Type{<:VisualChannel}} = Dictionary{Int, Type{<:VisualChannel}}() # positional => channel the analysis assumed when fitting in scale space, checked against the resolved layer
end

function ProcessedLayer(processedlayer::ProcessedLayer; kwargs...)
    nt = (;
        processedlayer.plottype,
        processedlayer.primary,
        processedlayer.positional,
        processedlayer.named,
        processedlayer.labels,
        processedlayer.attributes,
        processedlayer.scale_mapping,
        processedlayer.label,
        processedlayer.axis_names,
        processedlayer.axes,
        processedlayer.line,
        processedlayer.axis_transforms,
        processedlayer.scale_assumed_channel,
    )
    return ProcessedLayer(; merge(nt, values(kwargs))...)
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

unnest(vs::AbstractArray, indices) = map(k -> [el[k] for el in vs], indices)

unnest_arrays(vs) = unnest(vs, keys(first(vs)))
function unnest_dictionaries(vs)
    return Dictionary(Dict((k => [el[k] for el in vs] for k in collect(keys(first(vs))))))
end
slice(v, c) = map(el -> getnewindex(el, c), v)

function slice(processedlayer::ProcessedLayer, c)
    labels = slice(processedlayer.labels, c)
    primary = slice(processedlayer.primary, c)
    positional = slice(processedlayer.positional, c)
    named = slice(processedlayer.named, c)
    return ProcessedLayer(processedlayer; labels, primary, positional, named)
end

Base.map(f, processedlayer::ProcessedLayer) = _map_processed(f, processedlayer)
function _map_processed(f, processedlayer::ProcessedLayer, context...)
    axs = shape(processedlayer)
    outputs = map(CartesianIndices(axs)) do c
        return f(slice(processedlayer.positional, c), slice(processedlayer.named, c), context...)
    end
    positional, named = unnest_arrays(map(first, outputs)), unnest_dictionaries(map(last, outputs))
    return ProcessedLayer(processedlayer; positional, named)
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


_default_categorical_palette(::Type{<:Union{XChannel, YChannel}}) = Makie.automatic
_default_categorical_palette(::Type{ColorChannel}) = _default_categorical_colors
_default_categorical_palette(::Type{MarkerChannel}) = to_value(Makie.current_default_theme()[:palette][:marker])
_default_categorical_palette(::Type{LineStyleChannel}) = to_value(Makie.current_default_theme()[:palette][:linestyle])
_default_categorical_palette(::Type{WrapChannel}) = wrapped()
_default_categorical_palette(::Type{<:Union{RowChannel, ColChannel}}) = Makie.automatic
_default_categorical_palette(::Type{GroupChannel}) = Makie.automatic
_default_categorical_palette(::Type{DodgeXChannel}) = Makie.automatic
_default_categorical_palette(::Type{DodgeYChannel}) = Makie.automatic
_default_categorical_palette(::Type{StackChannel}) = Makie.automatic
_default_categorical_palette(::Type{ViolinSideChannel}) = [:left, :right]
_default_categorical_palette(::Type{LineWidthChannel}) = Makie.automatic

# Bins of ranges of numbers take colours from the colormap, in order; other categories take the
# colours of the palette.
function _default_categorical_colors(categories::AbstractVector{<:Bin})
    all(isrange, categories) || return Cycler(to_value(Makie.current_default_theme()[:palette][:color])).(categories)
    cmap = to_value(Makie.current_default_theme()[:colormap])
    return apply_palette(from_continuous(cmap), categories)
end
function _default_categorical_colors(categories::AbstractVector)
    pal = get_categorical_palette(ColorChannel, to_value(Makie.current_default_theme()[:palette][:color]))
    return apply_palette(pal, categories)
end

function get_categorical_palette(scale_props, channeltype, scale_id)
    haskey(scale_props, channeltype) || return _default_categorical_palette(channeltype)
    subdict = scale_props[channeltype]
    haskey(subdict, scale_id) || return _default_categorical_palette(channeltype)
    object = subdict[scale_id]
    haskey(object, :palette) || return _default_categorical_palette(channeltype)
    return get_categorical_palette(channeltype, object[:palette])
end

get_categorical_palette(anytype::Type{<:VisualChannel}, ::Nothing) = _default_categorical_palette(anytype)
get_categorical_palette(::Type{<:VisualChannel}, any) = any
function get_categorical_palette(::Type{ColorChannel}, colormap::Symbol)
    colors = Makie.to_colormap(colormap)
    return length(colors) > 32 ? from_continuous(colormap) : colors
end
get_categorical_palette(::Type{ColorChannel}, grad::Makie.ColorGradient) = from_continuous(grad)

const ChannelMapping = Dictionary{Union{Int, Symbol}, Type{<:VisualChannel}}

function get_scale_props(scale_props, channel::Type{<:VisualChannel}, scale_id::Union{Symbol, Nothing})::Dictionary{Symbol, Any}
    if !haskey(scale_props, channel)
        return Dictionary{Symbol, Any}()
    end
    props_dict = scale_props[channel]
    if !haskey(props_dict, scale_id)
        return Dictionary{Symbol, Any}()
    end
    return props_dict[scale_id]
end

# Extract a label from label_array for the given DimsIndex at dimension selected_dim.
# Returns nothing if the label cannot be extracted.
# The label can be any type (String, RichText, etc.)
function extract_label_from_array(label_array::AbstractArray, di::DimsIndex, selected_dim::Int, dim_to_check::Int)
    # Check if this array has the expected size in the dimension we're interested in
    ndims(label_array) < dim_to_check && return nothing

    idx = di.index[selected_dim]
    array_size = size(label_array, dim_to_check)

    # Verify the index is within bounds
    idx > array_size && return nothing

    # Build indices for extraction: 1 for all dims except the one we want
    indices = ones(Int, ndims(label_array))
    indices[dim_to_check] = idx

    return label_array[indices...]
end

# Collect all relevant labels for a given DimsIndex from the processedlayer's labels.
# Searches through positional argument labels to find arrays that match the layer shape
# in each selected dimension.
# Note: dims(N) refers to dimension N of the original broadcast shape.
# After shiftdims adds a leading dimension, original dimension N is at position N+1.
function collect_labels_for_dimsindex(di::DimsIndex, processedlayer::ProcessedLayer, layer_shape)
    labels_for_di = Any[]

    for selected_dim in di.dims
        # Adjust for shiftdims: original dimension N is now at N+1
        dim_to_check = selected_dim + 1
        expected_size = length(layer_shape[dim_to_check])

        # Search through positional arguments for matching label arrays
        positional_keys = filter(k -> k isa Integer, keys(processedlayer.labels))

        for pos_key in positional_keys
            label_value = processedlayer.labels[pos_key]

            # Skip non-arrays or arrays that don't match our expected size
            !(label_value isa AbstractArray) && continue
            size(label_value, dim_to_check) != expected_size && continue

            # Extract the label for this dimension
            label = extract_label_from_array(label_value, di, selected_dim, dim_to_check)
            !isnothing(label) && push!(labels_for_di, label)
        end
    end

    return labels_for_di
end

# Build a dictionary mapping each DimsIndex in datavalues to its corresponding label.
# Labels are extracted from the processedlayer's positional argument labels.
# Labels can be String, RichText, or other types.
function build_dims_labels_dict(datavalues, processedlayer::ProcessedLayer)
    layer_shape = shape(processedlayer)
    dim_labels_dict = Dict{DimsIndex, Any}()

    for di in datavalues
        labels_for_di = collect_labels_for_dimsindex(di, processedlayer, layer_shape)

        # Join multiple labels with commas, or use the single label directly
        if !isempty(labels_for_di)
            dim_labels_dict[di] = length(labels_for_di) == 1 ?
                only(labels_for_di) :
                labeljoin(labels_for_di, ", ")
        end
    end

    return dim_labels_dict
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
function add_dims_labels_if_needed(props, datavalues, processedlayer::ProcessedLayer)
    eltype(datavalues) <: Grafico.DimsIndex || return props

    dim_labels_dict = build_dims_labels_dict(datavalues, processedlayer)

    isempty(dim_labels_dict) && return props

    return merge(props, dictionary([:dim_labels => dim_labels_dict]))
end

function categoricalscales(processedlayer::ProcessedLayer, scale_props, mapped_channels::ChannelMapping)
    categoricals = MixedArguments()
    merge!(categoricals, processedlayer.primary)
    merge!(
        categoricals,
        filter(iscategoricalcontainer, Dictionary(processedlayer.positional)),
    )

    categoricalscales = similar(keys(categoricals), CategoricalScale)
    map!(categoricalscales, pairs(categoricals)) do (key, val)
        channeltype = hardcoded_or_mapped_channel(processedlayer, key, mapped_channels)
        scale_id = get(processedlayer.scale_mapping, key, nothing)
        datavalues = key isa Integer ? mapreduce(uniquevalues, mergesorted, val) : uniquevalues(val)
        label = to_label(get(processedlayer.labels, key, ""))
        props = get_scale_props(scale_props, channeltype, scale_id)

        # Add dimensional labels if this scale uses DimsIndex values
        props = add_dims_labels_if_needed(props, datavalues, processedlayer)

        return CategoricalScale(channeltype, datavalues, label, props)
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
    merge!(continuous, filter(iscontinuous, processedlayer.named))
    merge!(
        continuous,
        filter(iscontinuous, Dictionary(processedlayer.positional)),
    )

    mapped_channels = channel_mapping(processedlayer)

    continuousscales = similar(keys(continuous), ContinuousScale)
    map!(continuousscales, keys(continuous), continuous) do key, val
        if hardcoded_mapping(key) !== nothing
            error("The `$key` mapping was used with continuous data but can only be used with categorical data. Put the values into bins with `binned(:column)`.")
        end
        channel = mapped_channels[key]
        scale_id = get(processedlayer.scale_mapping, key, nothing)
        props = get_scale_props(scale_props, channel, scale_id)
        extrema = extrema_finite(val)
        label = to_label(get(processedlayer.labels, key, ""))
        cont = ContinuousScale(channel, extrema, label, _dictcopy(props))
        return cont
    end

    # this is now handled via channel mapping plus custom Entry functions per plot type

    # # TODO: also encode colormap here
    # if has_zcolor(processedlayer) && !haskey(continuousscales, :color)
    #     colorscale = get(continuousscales, 3, nothing)
    #     isnothing(colorscale) || insert!(continuousscales, :color, colorscale)
    # end

    # colorrange = get(processedlayer.attributes, :colorrange, nothing)
    # if !isnothing(colorrange)
    #     manualcolorscale = ContinuousScale(colorrange, "", force=true)
    #     merge!(mergescales, continuousscales, Dictionary((color=manualcolorscale,)))
    # end

    return continuousscales
end

function extract_single(channel, dict)
    !haskey(dict, channel) && return nothing
    subdict = dict[channel]
    if length(subdict) == 0
        return nothing
    elseif length(subdict) > 1
        error("Found more than one scale for channel $channel for which only one scale is allowed")
    else
        return only(values(subdict))
    end
end

## Machinery to convert a `ProcessedLayer` to a grid of slices of `ProcessedLayer`s

function compute_grid_positions(categoricalscales, primary = NamedArguments())::Vector{Tuple{Int, Int}}

    rowscale = extract_single(RowChannel, categoricalscales)
    colscale = extract_single(ColChannel, categoricalscales)
    wrapscale = extract_single(WrapChannel, categoricalscales)

    return if !isnothing(wrapscale)
        if haskey(primary, :wrap)
            [primary[:wrap]]
        else
            plotvalues(wrapscale)
        end
    elseif !isnothing(rowscale) || !isnothing(colscale)
        rowrange = if isnothing(rowscale)
            [1]
        elseif haskey(primary, :row)
            [primary[:row]]
        else
            plotvalues(rowscale)
        end
        colrange = if isnothing(colscale)
            [1]
        elseif haskey(primary, :col)
            [primary[:col]]
        else
            plotvalues(colscale)
        end
        [(i, j) for i in rowrange for j in colrange]
    else
        [(1, 1)]
    end
end

const MultiChannelScaleDict{T} = Dictionary{Type{<:VisualChannel}, Dictionary{Union{Nothing, Symbol}, T}}

# function rescale(p::ProcessedLayer, categoricalscales::MultiChannelScaleDict{CategoricalScale})
#     mapped_channels = channel_mapping(p)

#     primary = map(keys(p.primary), p.primary) do key, values
#         channel = hardcoded_or_mapped_channel(p, key, mapped_channels)
#         scale_id = get(p.scale_mapping, key, nothing)
#         scale_dict = get(categoricalscales, channel, nothing)
#         scale = scale_dict === nothing ? nothing : get(scale_dict, scale_id, nothing)
#         return rescale(values, scale)
#     end
#     positional = map(keys(p.positional), p.positional) do key, values
#         channel = hardcoded_or_mapped_channel(p, key, mapped_channels)
#         scale_id = get(p.scale_mapping, key, nothing)
#         scale_dict = get(categoricalscales, channel, nothing)
#         scale = scale_dict === nothing ? nothing : get(scale_dict, scale_id, nothing)
#         return rescale.(values, Ref(scale))
#     end

#     # compute dodging information
#     dodge = get(categoricalscales, :dodge, nothing)
#     attributes = if isa(dodge, CategoricalScale)
#         set(p.attributes, :n_dodge => maximum(plotvalues(dodge)))
#     else
#         p.attributes
#     end

#     return ProcessedLayer(p; primary, positional, attributes)
# end

function rescale(p::ProcessedLayer, categoricalscales::MultiChannelScaleDict{CategoricalScale})
    mapped_channels = channel_mapping(p)

    primary = map(keys(p.primary), p.primary) do key, values
        channel = hardcoded_or_mapped_channel(p, key, mapped_channels)
        # we only rescale those columns early that are not used in the plot objects
        # and so will never need any special plot-dependent logic
        if channel <: Union{ColChannel, RowChannel, GroupChannel, WrapChannel}
            scale_id = get(p.scale_mapping, key, nothing)
            scale_dict = get(categoricalscales, channel, nothing)
            scale = scale_dict === nothing ? nothing : get(scale_dict, scale_id, nothing)
            return rescale(values, scale; allow_continuous = false) # we know these channels are always categorical so we don't the option to mix continuous into it here (like drawing a scatter dot at 1.5 between A and B)
        else
            return values
        end
    end

    return ProcessedLayer(p; primary, p.positional, p.attributes)
end

# Determine whether entries from a `ProcessedLayer` should be merged
function mergeable(processedlayer::ProcessedLayer)
    plottype, primary = processedlayer.plottype, processedlayer.primary
    return mergeable(plottype, primary)
end

# Default fallback implementation
"""
    mergeable(plottype::Type{<: Plot}, primary::Dictionaries.AbstractDictionary)::Bool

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
# merge dodged boxplots
mergeable(::Type{<:BoxPlot}, primary) = haskey(primary, :dodge)
# merge stem plots
mergeable(::Type{<:Union{Stem}}, primary) = true


_concat_data(arrays) = _concat_data_from(first(arrays), arrays)
_concat_data_from(first, arrays) = reduce(vcat, arrays)

# This method works on a list of "sliced" `ProcessedLayer`s
function concatenate(pls::AbstractVector{ProcessedLayer})
    pl = first(pls)
    ns = [mapreduce(length, assert_equal, Iterators.flatten([pl.positional, pl.named])) for pl in pls]

    primary = map(key -> reduce(vcat, [fill(pl.primary[key], n) for (pl, n) in zip(pls, ns)]), keys(pl.primary))
    positional = map(key -> _concat_data([pl.positional[key] for pl in pls]), keys(pl.positional))
    named = map(key -> _concat_data([pl.named[key] for pl in pls]), keys(pl.named))

    return ProcessedLayer(pl; primary, positional, named)
end

function append_processedlayers!(pls_grid, processedlayer::ProcessedLayer, categoricalscales::MultiChannelScaleDict{CategoricalScale})
    processedlayer = rescale(processedlayer, categoricalscales)
    tmp_pls_grid = map(_ -> ProcessedLayer[], pls_grid)
    for c in CartesianIndices(shape(processedlayer))
        pl = slice(processedlayer, c)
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

## Attribute processing

"""
    compute_attributes(pl::ProcessedLayer, categoricalscales, continuousscales_grid, continuousscales)

Process attributes of a `ProcessedLayer`. In particular,
- remove Grafico-specific layout attributes,
- opt out of Makie cycling mechanism,
- customize behavior of `color` (implementing `alpha` transparency),
- customize behavior of bar `width` (default to one unit when not specified),
- set correct `colorrange`.
Return computed attributes.
"""
function compute_attributes(
        pl::ProcessedLayer,
        categoricalscales,
        continuousscales_grid::AbstractMatrix,
        continuousscales::MultiChannelScaleDict{ContinuousScale}
    )
    plottype, primary, named, attributes = pl.plottype, pl.primary, pl.named, pl.attributes

    attrs = NamedArguments()
    merge!(attrs, attributes)
    merge!(attrs, primary)
    merge!(attrs, named)

    # # implement alpha transparency
    # alpha = get(attrs, :alpha, automatic)
    # color = get(attrs, :color, automatic)
    # (color !== automatic) && (alpha !== automatic) && (color = (color, alpha))

    # opt out of the default cycling mechanism
    cycle = nothing

    merge!(attrs, Dictionary(valid_options(; color, cycle)))

    # avoid automatic bar width computation in Makie (issue #277)
    # sensible default for dates (isse #369)
    # TODO: consider only doing this for categorical scales or dates
    if (plottype <: Union{BarPlot, BoxPlot, CrossBar, Violin}) && !haskey(attrs, :width)
        xscale = get(continuousscales, 1, nothing)
        width = if isnothing(xscale)
            1
        else
            min, max = xscale.extrema
            elementwise_rescale(oneunit(max - min))
        end
        insert!(attrs, :width, width)
    end

    # Match colorrange extrema
    # TODO: might need to change to support temporal color scale
    # TODO: maybe use plottype to infer whether this should be passed or not
    colorscale = get(continuousscales, :color, nothing)
    !isnothing(colorscale) && set!(attrs, :colorrange, colorscale.extrema)

    # remove unnecessary information
    return filterkeys(!in((:col, :row, :wrap, :alpha, :group)), attrs)
end

