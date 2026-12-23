using Makie: Makie, BarPlot, BoxPlot, Plot, RainClouds, Violin, plot
## Grouping machinery

# The code of each value of `column`, where equal values have equal codes. Values of a bits type, such as
# numbers, take codes in the order they first appear; other values, such as strings, in sorted order.
function group_codes(column::AbstractVector)::Vector{Int}
    found = isbitstype(eltype(column)) ? unique(column) : sort!(unique(column))
    code = Dict{eltype(found),Int}()
    for (i, value) in enumerate(found)
        code[value] = i
    end
    return Int[code[value] for value in column]
end

# The rows of the groups that `columns` make, in the order of their codes, and the range of each group
# among those rows. The rows of a group keep their order.
function permutation_ranges(columns::Vector{AbstractVector})
    isempty(columns) && return nothing, [:]
    ## One number for each combination of codes, as digits of a number whose base is the count of codes.
    ## After each column the numbers become their ranks, from 0, so that they stay below the count of rows
    ## squared and never overflow.
    key = zeros(Int, length(first(columns))::Int)
    for codes in Vector{Int}[group_codes(column) for column in columns]
        key .= key .* maximum(codes; init = 0) .+ codes .- 1
        found = sort!(unique(key))
        key .= searchsortedfirst.(Ref(found), key) .- 1
    end
    perm = sortperm(key)
    ranges = UnitRange{Int}[]
    start = 1
    for i in 2:(length(perm) + 1)
        if i > length(perm) || key[perm[i]] != key[perm[start]]
            push!(ranges, start:(i - 1))
            start = i
        end
    end
    return perm, ranges
end

# This file makes zero-dimensional arrays with `fill(x, ())`. CairoMakie loads a method `fill(::GraphicsContext)`,
# and Julia would then discard the compiled code of each call `fill(x)` whose `x` it can not infer.
shape(pl::ProcessedLayer) = Broadcast.combine_axes(values(pl.primary)..., pl.positional..., values(pl.named)...)

function shape(l::Layer)
    wrappedvars = (as_array(selected(v)) for vs in (l.positional, values(l.named)) for v in vs)
    return Broadcast.combine_axes(wrappedvars...)
end
# The array of a value of a mapping, or a zero-dimensional array that holds it.
as_array(x::AbstractArray) = x
as_array(x) = fill(x, ())
# The value of a mapping without its title or function after `=>`.
selected(x) = x
selected(x::Pair) = x[1]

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

# The pieces of `p`: the groups of its rows in each cell of its mappings, of which a list such as
# `mapping([:a, :b])` makes one for each column. Each argument of the result holds one entry for each
# piece, in order: the values of the rows of the piece, or for a role that groups rows, such as `color`,
# one value for each row. With `pregrouped`, each cell is one piece.
function group(p::ProcessedLayer; pregrouped::Bool = false)::ProcessedLayer
    grouping = AbstractVector[]
    if !pregrouped
        for v in values(p.primary)
            ndims(v) == 0 && push!(grouping, only(v))
        end
    end
    perm, rgs = permutation_ranges(grouping)
    cells = CartesianIndices(shape(p))
    function pieces(vs)
        found = Any[]
        for c in cells, rg in rgs
            v = getnewindex(vs, c)
            push!(found, ndims(v) == 0 || rg === (:) ? v : v[perm[rg]])
        end
        isempty(found) || return map(identity, found)
        ## Without rows, the type of the values still tells categories from numbers.
        return typeof(getnewindex(vs, first(cells)))[]
    end
    primary, named, labels = NamedArguments(), NamedArguments(), MixedArguments()
    for (k, vs) in pairs(p.primary)
        store!(primary, k, pieces(vs))
    end
    positional = Any[pieces(vs) for vs in p.positional]
    for (k, vs) in pairs(p.named)
        store!(named, k, pieces(vs))
    end
    ## A label belongs to a cell, so each group of the cell takes it. Without rows there are no groups, and
    ## the labels stay for the scales of the categories.
    for (k, v) in pairs(p.labels)
        found = Any[]
        for c in cells, _ in 1:max(length(rgs), 1)
            push!(found, getnewindex(v, c))
        end
        store!(labels, k, map(identity, found))
    end
    return ProcessedLayer(p; primary, positional, named, labels)
end

function getlabeledarray(layer::Layer, s, float::Bool = true)
    data, axs = layer.data, shape(layer)
    isdims = s isa DimsSelector || s isa Pair && first(s) isa DimsSelector
    if isdims
        vs, (f, label) = select(data, s)
        if length(vs) != 1
            throw(ArgumentError("Multiple dims selectors in the same mapping are disallowed"))
        end
        d = only(vs)
        sz = ntuple(length(axs)) do n
            return n in d.dims ? length(axs[n]) : 1
        end
        # Apply the DimsSelector to each CartesianIndex to create DimsIndex values
        arr = map(ci -> fill(f(d(ci)), ()), CartesianIndices(sz))
    elseif data === Pregrouped()
        vs, (f, label) = select(data, s)
        isprim = any(iscategoricalcontainer, vs)
        arr = isprim ? map(v -> fill(f(v), ()), vs...) : map(x -> map(f, x...), zip(vs...))
    elseif data === nothing
        vs, (f, label) = select(data, axs, s)
        arr = fill(map(f, vs...), ())
        label = fill(label, ())
    else
        selector = s isa AbstractArray ? s : fill(s, ())
        labeled_arr = map(selector) do s
            local vs, (f, label) = select(data, s)
            # TODO: the map(f, ...) thing here can turn a vector of all missings
            # but with a Float64 Union type into just Missing, which makes it
            # categorical, but this cannot really be avoided in Julia without
            # return_type or promote_op shenanigans. It should at least be a relatively
            # rare edge case
            return label, float ? as_float(map(f, vs...)) : map(f, vs...)
        end
        label = map(first, labeled_arr)
        arr = map(last, labeled_arr)
    end

    arr = with_presorted_indices(arr)

    return label, arr
end

# The numbers that a mapping reads become `Float64`, so the code that places, groups and scales them, and
# Makie's code that draws them, compile once for any numeric column. A function in the mapping, as in
# `:month => monthname`, still takes the values of the table. `Bool` values are categories and stay, and
# so do other kinds of vector, such as those that remember the rows of their values.
as_float(column) = column
as_float(column::Vector{T}) where {T<:Real} = T <: Bool ? column : convert(Vector{Float64}, column)
as_float(column::Vector{Union{Missing,T}}) where {T<:Real} = T <: Bool ? column : convert(Vector{Union{Missing,Float64}}, column)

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
    positional, named, labels = Any[], NamedArguments(), MixedArguments()
    for (i, v) in enumerate(layer.positional)
        label, values = getlabeledarray(layer, v)
        push!(positional, values)
        store!(labels, i, label)
    end
    ## The values of `col`, `dodge` and the other roles that are always categories keep their type, so that
    ## the year 2001 stays `2001`.
    for (k, v) in pairs(layer.named)
        label, values = getlabeledarray(layer, v, !always_categories(k))
        store!(named, k, values)
        store!(labels, k, label)
    end

    # these roles are categorical, so we can just always sort them into primary
    # even if users pass something like integers, which is very common
    primary, named = separate_by_key_value((k, v) -> always_categories(k) || iscategoricalcontainer(v), named)

    return ProcessedLayer(; primary, positional, named, labels)
end

# Whether the role `key` only tells groups apart, so that its values are categories even if they are numbers.
always_categories(key::Symbol) = hardcoded_mapping(key) !== nothing || key in (:dodge, :stack, :side)

analysis_typename(f) = nameof(typeof(f))

function process(layer::Layer, axis_transforms = OrderedDict{Symbol, Base.Callable}())::ProcessedLayers
    ready = prepared(place_arguments(layer))
    ready isa Layer && return process_prepared(ready, axis_transforms)
    return ProcessedLayers(reduce(vcat, [process_prepared(prepared(l), axis_transforms).layers for l in ready.layers]))
end

function process_prepared(layer::Layer, axis_transforms)
    processedlayer = process_mappings(layer)
    grouped_entry = group(processedlayer; pregrouped = layer.data === Pregrouped())
    primary = NamedArguments()
    for (k, vs) in pairs(grouped_entry.primary)
        store!(primary, k, map(getuniquevalue, vs))
    end
    transformed = try
        foldl((processed, step) -> step(processed), layer.steps; init = ProcessedLayer(grouped_entry; primary, axis_transforms))
    catch e
        (e isa ScaleDomainError && e.analysis === nothing) ? e : rethrow()
    end
    if transformed isa ScaleDomainError
        throw(ScaleDomainError(transformed.forward, transformed.value, analysis_typename(first(layer.steps)), transformed.channel))
    end
    found = ProcessedLayer[]
    for transformed_processlayer in (ProcessedLayers(transformed)::ProcessedLayers).layers
        attributes = merge(mandatory_attributes(transformed_processlayer.plottype), transformed_processlayer.attributes)
        possibly_without_visual = ProcessedLayer(transformed_processlayer; attributes)
        push!(found, binned_positions(reroute_generic_dodge(set_missing_visual(possibly_without_visual))))
    end
    return ProcessedLayers(found)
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
const SPLITTING = (:group, :wrap, :row, :col, :dodge_x, :dodge_y, :stack, :side, :placeholder)

# The layer, checked for strings and other values that a scale cannot place unless binned, turned
# by its binned argument when its plot type has an orientation, and with bins of numbers in its
# arguments replaced by their values, where they sit on a continuous axis.
function binned_positions(p::ProcessedLayer)
    p = oriented(p.plottype, p)::ProcessedLayer
    mapping = channel_mapping(p)
    role(key::Integer) = string(something(get(argument_names_of(p), key, nothing), "argument $key"))
    role(key::Symbol) = string(key)
    for arguments in (pairs(p.positional), pairs(p.named), pairs(p.primary)), (key, values) in arguments
        channel = get(mapping, key, nothing)
        channel isa Symbol || continue
        channel in SPLITTING && continue
        ## The values of a role in `primary` are one value for each group; the others hold a vector for each group.
        all_placeable = true
        for group in values
            if key isa Symbol && haskey(p.primary, key)
                all_placeable &= placeable(typeof(group))::Bool
            else
                for v in group
                    all_placeable &= placeable(typeof(v))::Bool
                end
            end
        end
        all_placeable && continue
        name = role(key)
        error("`$name` maps values with no place on a line, such as strings. Put them into bins to map them: `$name = binned(:column)`.")
    end
    ## Bins of numbers on a continuous axis stand at their values.
    positional = Any[]
    for values in p.positional
        numbers = isbinnedarray(values) && any(group -> any(v -> v isa Bin && v.value isa Number, group), values)
        push!(positional, numbers ? map(group -> map(v -> v isa Bin ? v.value : v, group), values) : values)
    end
    return ProcessedLayer(p; positional)
end

# The names of the arguments of a layer, by place, when its plot type has them.
function argument_names_of(p::ProcessedLayer)
    forms = signatures(p.plottype)::Forms
    forms === nothing && return Symbol[]
    found = findfirst(form -> length(form) == length(p.positional), forms)
    return found === nothing ? Symbol[] : forms[found]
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
    swap(d) = typeof(d)((k isa Integer && k <= 2 ? 3 - k : k) => v for (k, v) in pairs(d))
    return ProcessedLayer(p; attributes, positional = p.positional[[2, 1]], labels = swap(p.labels), scale_mapping = swap(p.scale_mapping))
end
