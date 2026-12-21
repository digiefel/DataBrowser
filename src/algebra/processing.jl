using Dictionaries: Dictionary
using Makie: Makie, BarPlot, BoxPlot, Plot, RainClouds, Violin, plot
using PooledArrays: PooledArray
using StructArrays: GroupPerm, StructArray

## Grouping machinery

fast_hashed(v::AbstractVector) = isbitstype(eltype(v)) ? PooledArray(v) : v

function permutation_ranges(cols)
    isempty(cols) && return nothing, [:]
    grouping_sa = StructArray(map(fast_hashed, cols))
    gp = GroupPerm(grouping_sa)
    return sortperm(gp), collect(gp)
end

shape(pl::ProcessedLayer) = Broadcast.combine_axes(pl.primary..., pl.positional..., pl.named...)

function shape(l::Layer)
    containers = (l.positional, l.named)
    wrap(x::AbstractArray) = x
    wrap(x) = fill(x)
    extract(x) = x
    extract(x::Pair) = x[1]

    wrappedvars = (wrap(extract(v)) for vs in containers for v in vs)

    return Broadcast.combine_axes(wrappedvars...)
end

function assert_equal(a, b)
    if !isequal(a, b)
        msg = "$a and $b must be equal"
        throw(ArgumentError(msg))
    end
    return a
end

getuniquevalue(v) = reduce(assert_equal, v)

function getnewindex(u, c)
    v = Broadcast.broadcastable(u)
    return v[Broadcast.newindex(v, c)]
end

function subgroups(vs, perm, rgs, axs)
    return map(Iterators.product(rgs, CartesianIndices(axs))) do (rg, c)
        v = getnewindex(vs, c)
        return ndims(v) == 0 || rg === (:) ? v : view(v, perm[rg])
    end
end

function shiftdims(v)
    w = Broadcast.broadcastable(v)
    return ndims(w) == 0 ? w[] : reshape(w, 1, axes(w)...)
end

function group(processedlayer::ProcessedLayer)
    grouping = Tuple(only(v) for v in values(processedlayer.primary) if ndims(v) == 0)
    perm, rgs = permutation_ranges(grouping)
    axs = shape(processedlayer)

    primary = map(vs -> subgroups(vs, perm, rgs, axs), processedlayer.primary)
    positional = map(vs -> subgroups(vs, perm, rgs, axs), processedlayer.positional)
    named = map(vs -> subgroups(vs, perm, rgs, axs), processedlayer.named)

    labels = map(shiftdims, processedlayer.labels)
    return ProcessedLayer(processedlayer; primary, positional, named, labels)
end

function getlabeledarray(layer::Layer, s)
    data, axs = layer.data, shape(layer)
    isdims = s isa DimsSelector || s isa Pair && first(s) isa DimsSelector
    if isdims
        vs, (f, (label, scaleid)) = select(data, s)
        if length(vs) != 1
            throw(ArgumentError("Multiple dims selectors in the same mapping are disallowed"))
        end
        d = only(vs)
        sz = ntuple(length(axs)) do n
            return n in d.dims ? length(axs[n]) : 1
        end
        # Apply the DimsSelector to each CartesianIndex to create DimsIndex values
        arr = map(ci -> fill(f(d(ci))), CartesianIndices(sz))
    elseif data === Pregrouped()
        vs, (f, (label, scaleid)) = select(data, s)
        isprim = any(iscategoricalcontainer, vs)
        arr = isprim ? map(fill ∘ f, vs...) : map(x -> map(f, x...), zip(vs...))
    elseif data === nothing
        vs, (f, (label, scaleid)) = select(data, axs, s)
        arr = fill(map(f, vs...))
        label = fill(label)
        scaleid = fill(scaleid)
    else
        selector = s isa AbstractArray ? s : fill(s)
        labeled_arr = map(selector) do s
            local vs, (f, (label, scaleid)) = select(data, s)
            # TODO: the map(f, ...) thing here can turn a vector of all missings
            # but with a Float64 Union type into just Missing, which makes it
            # categorical, but this cannot really be avoided in Julia without
            # return_type or promote_op shenanigans. It should at least be a relatively
            # rare edge case
            return label, scaleid, map(f, vs...)
        end
        label = map(first, labeled_arr)
        scaleid = map(x -> x[2], labeled_arr)
        arr = map(last, labeled_arr)
    end

    arr = with_presorted_indices(arr)

    return label, scaleid, arr
end

with_presorted_indices(arr) = arr
function with_presorted_indices(arr::AbstractArray{<:AbstractArray{<:Presorted}})
    all(subarr -> all(el -> el.i != 0, subarr), arr) && return arr
    s = Dict{Any, UInt16}() # TODO: how to get parametric type in Union{T,Missing} case? where T throws UndefVarError then
    with_indices = map(arr) do subarr
        map(subarr) do el
            i = get!(s, el.x) do
                UInt16(length(s) + 1)
            end
            Presorted(el.x, i)
        end
    end
    return with_indices
end

function process_mappings(layer::Layer)
    # the labels extracted here are directly related to their positional or named arguments
    # but some may later be remapped using `positional_mapping`
    labels = MixedArguments()

    label_scaleid_positional = map(v -> getlabeledarray(layer, v), layer.positional)
    pos_labels = map(first, label_scaleid_positional)
    positional = map(last, label_scaleid_positional)

    label_scaleid_named = map(v -> getlabeledarray(layer, v), layer.named)
    nam_labels = map(first, label_scaleid_named)
    named = map(last, label_scaleid_named)

    labels = merge(Dictionary(pos_labels), nam_labels)
    scale_mapping = Dictionary{KeyType, Symbol}()

    # we know that the hardcoded mappings are categorical, so we can just always sort
    # those into primary even if users pass something like integers, which is very common
    primary, named = separate_by_key_value((k, v) -> hardcoded_mapping(k) !== nothing || iscategoricalcontainer(v), named)

    return ProcessedLayer(; primary, positional, named, labels, scale_mapping)
end

analysis_typename(f::ComposedFunction) = analysis_typename(f.inner)
analysis_typename(f) = nameof(typeof(f))

function process(layer::Layer, axis_transforms = Dictionary{Type{<:VisualChannel}, Base.Callable}())
    ready = prepared(place_arguments(layer))
    ready isa Layer && return process_prepared(ready, axis_transforms)
    return ProcessedLayers(reduce(vcat, [process_prepared(prepared(l), axis_transforms).layers for l in ready.layers]))
end

function process_prepared(layer::Layer, axis_transforms)
    processedlayer = process_mappings(layer)
    grouped_entry = if layer.data === Pregrouped()
        # For pregrouped data, apply shiftdims to match the structure of grouped data
        # This adds a leading dimension to both data and labels
        # TODO: determine if this is all really needed or if shiftdims can be removed completely at some point
        primary = map(shiftdims, processedlayer.primary)
        positional = map(shiftdims, processedlayer.positional)
        named = map(shiftdims, processedlayer.named)
        labels = map(shiftdims, processedlayer.labels)
        ProcessedLayer(processedlayer; primary, positional, named, labels)
    else
        group(processedlayer)
    end
    primary = map(vs -> map(getuniquevalue, vs), grouped_entry.primary)
    transformed = try
        layer.transformation(ProcessedLayer(grouped_entry; primary, axis_transforms))
    catch e
        (e isa ScaleDomainError && e.analysis === nothing) ? e : rethrow()
    end
    if transformed isa ScaleDomainError
        throw(ScaleDomainError(transformed.forward, transformed.value, analysis_typename(layer.transformation), transformed.channel))
    end
    transformed_processlayers = ProcessedLayers(transformed)
    return ProcessedLayers(
        map(transformed_processlayers.layers) do transformed_processlayer
            attributes = merge(mandatory_attributes(transformed_processlayer.plottype), transformed_processlayer.attributes)
            possibly_without_visual = ProcessedLayer(transformed_processlayer; attributes)
            return binned_positions(reroute_generic_dodge(set_missing_visual(possibly_without_visual)))
        end
    )
end

function set_missing_visual(p::ProcessedLayer)
    return if p.plottype !== Plot{plot}
        p
    else
        plottype = Makie.plottype(p.plottype, p.positional...)
        if plottype === Plot{plot}
            error("Failed to determine default plot type for positional arguments of type $(typeof(p.positional))")
        end
        ProcessedLayer(p; plottype)
    end
end

## Bins

# Whether the values of an argument, by group, are bins.
isbinnedarray(values) = any(group -> any(v -> v isa Bin || (v isa Presorted && v.x isa Bin), group), values)

# Values that a scale can place without bins: numbers, dates and times, geometries, and categories
# made on purpose, such as bins, `sorter`'s and the series of `ydims()`.
placeable(::Type) = false
placeable(::Type{Missing}) = true
placeable(T::Union) = placeable(T.a) && placeable(T.b)
placeable(::Type{<:Union{Bin, Sorted, Presorted, DimsIndex, Verbatim}}) = true
placeable(T::DataType) = scientific_type(T) !== categorical
placeable(::Type{Union{}}) = true

# Channels whose roles take any column, since they only split rows or draw values as they are.
const SPLITTING = Union{GroupChannel, WrapChannel, RowChannel, ColChannel, DodgeXChannel, DodgeYChannel, StackChannel, ViolinSideChannel, PlaceholderChannel}

# The layer, checked for strings and other values that a scale cannot place unless binned, turned
# by its binned argument when its plot type has an orientation, and with bins of numbers in its
# arguments replaced by their values, where they sit on a continuous axis.
function binned_positions(p::ProcessedLayer)
    p = oriented(p.plottype, p)
    mapping = channel_mapping(p)
    role(key::Integer) = string(something(get(argument_names_of(p), key, nothing), "argument $key"))
    role(key::Symbol) = string(key)
    for (key, values) in [collect(pairs(Dictionary(p.positional))); collect(pairs(p.named)); collect(pairs(p.primary))]
        channel = get(mapping, key, nothing)
        channel isa Type || continue
        channel <: SPLITTING && continue
        flat = key isa Symbol && haskey(p.primary, key) ? vec(values) : reduce(vcat, (vec(collect(g)) for g in values); init = Any[])
        all(v -> placeable(typeof(v)), flat) && continue
        name = role(key)
        error("`$name` maps values with no place on a line, such as strings. Put them into bins to map them: `$name = binned(:column)`.")
    end
    positional = map(values -> isbinnedarray(values) && any(group -> any(v -> v isa Bin && v.value isa Number, group), values) ?
        map(group -> map(v -> v isa Bin ? v.value : v, group), values) : values, p.positional)
    return ProcessedLayer(p; positional)
end

# The names of the arguments of a layer, by place, when its plot type has them.
function argument_names_of(p::ProcessedLayer)
    forms = signatures(p.plottype)
    forms === nothing && return ()
    found = findfirst(form -> length(form) == length(p.positional), forms)
    return found === nothing ? () : forms[found]
end

# A plot type with an orientation stands along its binned argument: bars and violins stand on x
# when x is binned and lie along y when y is binned. Exactly one of the two is binned.
oriented(::Type, p::ProcessedLayer) = p
function oriented(plottype::Type{<:Union{BarPlot, Violin, BoxPlot, RainClouds}}, p::ProcessedLayer)
    length(p.positional) == 2 || return p
    binned = map(isbinnedarray, p.positional)
    count(binned) == 1 || error("`$(Makie.plotsym(plottype))` needs exactly one binned argument, which it stands on: ",
        "`x = binned(:column)` for upright ones, `y = binned(:column)` for ones lying along y.")
    upright = binned[1]
    setting = plottype <: BarPlot ? :direction => (upright ? :y : :x) : :orientation => (upright ? :vertical : :horizontal)
    attributes = set(p.attributes, setting)
    upright && return ProcessedLayer(p; attributes)
    swap(d) = typeof(d)([k isa Integer && k <= 2 ? 3 - k : k for k in keys(d)], collect(values(d)))
    return ProcessedLayer(p; attributes, positional = p.positional[[2, 1]], labels = swap(p.labels), scale_mapping = swap(p.scale_mapping))
end
