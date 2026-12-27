using Makie: Makie
using Tables: columnnames, getcolumn, rows
import DataAPI

struct DimsSelector{N}
    dims::NTuple{N, Int}
end

# Trait to distinguish labels from transformation functions/functors
# Labels are values that should be used directly as axis/legend labels
# Everything else is treated as a transformation function or functor
is_label(::AbstractString) = true
is_label(::Makie.RichText) = true
is_label(::Any) = false

"""
    dims(args...)

Create a `DimsSelector` object which can be used in `mapping` to refer
to the dimensions of the layer's shape.

Example:

```julia
mapping([:x1, :x2, :x3], col = dims(1))
```

In the normal case where only
single columns are referenced in `mapping`, the shape of the layer is `(1,)`.
If, for example, the first `mapping` entry, let's say for the X scale,
is a column vector with three column selectors, like `[:x1, :x2, :x3]`,
the shape becomes `(3,)`. If there's additionally a second `mapping` entry for
the Y scale with four column selectors in a row vector, like `[:y1 :y2 :y3 :y4]`,
which by itself has shape `(1, 4)`, the overall
shape becomes `(3, 4)`. This means that 3 x 4 = 12 combinations of columns will
be plotted together as X and Y in the same axis.

The `dims` selector can now be used to create what can be thought of as a categorical
scale with as many entries as the product of the sizes of the selected dimensions.
For example, if we have our shape `(3, 4)` and add `color = dims(1)`, the data will
be colored in three different shades, one for each column selector in the first dimension
(the three columns passed to the X scale). If we set `color = dims(1, 2)`, there will
be 12 different shades, one for each combination of X and Y. If we set `color = dims(2)`,
there will be four different shades, one for each Y column.

With wide input data, it often makes sense to put each column into its own facet, in
order not to overcrowd the visual space. Therefore, a common setting in the `mapping`
in such scenarios could be `row = dims(1), col = dims(2)`, for example.
"""
dims(args...) = DimsSelector(args)

"""
    ydims()

The y column that a point shows, for a role such as `color`, `linestyle`, `row` or `dodge`. It tells apart
the columns of a list and those on other axes, and each has the title after its `=>`, or the name of its
column:

```julia
mapping(:month, [:air, :feels => "feels like"]; y2 = :rain, color = ydims())
```
"""
ydims() = dims(1)

function (d::DimsSelector)(c::CartesianIndex{N}) where {N}
    t = ntuple(N) do n
        return n in d.dims ? c[n] : 1
    end
    return DimsIndex(d.dims, CartesianIndex(t))
end

select(data, d::DimsSelector) = (d,) => identity => ""

function select(data::Columns, name::Union{Symbol, AbstractString})
    Symbol(name) in columnnames(data.columns) || no_column(name, columnnames(data.columns))
    v = getcolumn(data.columns, Symbol(name))
    supports_colmetadata = DataAPI.colmetadatasupport(typeof(data.columns)).read
    label = if supports_colmetadata && "label" in DataAPI.colmetadatakeys(data.columns, name)
        to_string(DataAPI.colmetadata(data.columns, name, "label"))
    else
        to_string(name)
    end
    return (v,) => identity => label
end

select(_, value) = error("`$(code(value))` is not the name of a column. ",
    value isa Function ? "Write a colon before a name, such as `:$(nameof(value))`." : "A column is written with a colon, such as `:height`.")

function select(data::Columns, idx::Integer)
    names = columnnames(data.columns)
    idx in eachindex(names) || error("`$idx` is a column by its place in the table, but the table has $(length(names)) columns: $(listed(names)).")
    name = names[idx]
    return select(data, name)
end

function select(::Nothing, shape, selector)
    if selector isa Pair
        vs, rest = selector
        fn(x::Pair) = fn(x[1], x[2])
        fn(x::Function) = x, ""
        fn(x) = identity, x
        fn(x::Function, y) = x, y

        f, label = fn(rest)
    else
        vs = selector
        f = identity
        label = ""
    end

    # Makie doesn't like getting zero-dimensional arrays, so if we have only scalars
    # we make one-element vectors instead
    non_zerodim_shape(s::Tuple{}) = (Base.OneTo(1),)
    non_zerodim_shape(s) = s

    if !(vs isa AbstractArray)
        vs = [vs for _ in CartesianIndices(non_zerodim_shape(shape))]
    end

    return (vs,), (f, label)
end

select(::Pregrouped, v::AbstractArray) = (v,) => identity => ""

function select(data, x::Pair{<:Any, <:Union{Symbol, AbstractString}})
    name, label = x
    vs, _ = select(data, name)
    return vs => identity => to_string(label)
end

function select(data::Columns, direct::DirectData{T}) where {T}
    arr = if T <: AbstractArray{X, 1} where {X}
        direct.data
    elseif T <: AbstractArray
        throw(ArgumentError("It's currently not allowed to use arrays that are not one-dimensional (column vectors) as direct data."))
    else
        nrows = length(rows(data.columns))
        fill(direct.data, nrows)
    end
    return (arr,) => identity => ""
end

function _order_bins(data, raw_bins::AbstractVector, by, rev::Bool)
    cats = Any[c for c in unique(raw_bins) if !ismissing(c)]
    ordered = if by === nothing
        sort(cats; lt = natural_lt, rev)
    elseif by === :data
        rev ? reverse(cats) : cats
    elseif by === :count
        counts = Dict{Any,Int}()
        for b in raw_bins
            ismissing(b) || (counts[b] = get(counts, b, 0) + 1)
        end
        sort(cats; by = c -> counts[c], rev)
    elseif by isa Pair
        aux_vs, (aux_f, _) = select(data, first(by))
        aux_vals = map(aux_f, aux_vs...)
        agg = last(by)
        scores = Dict{Any,Any}()
        for c in cats
            group_vals = [aux_vals[i] for i in eachindex(raw_bins) if !ismissing(raw_bins[i]) && isequal(raw_bins[i], c)]
            scores[c] = agg(group_vals)
        end
        sort(cats; by = c -> scores[c], rev)
    elseif by isa Function
        sort(cats; by = c -> by(unwrap(c)), rev)
    elseif by isa Union{AbstractVector, Tuple}
        pos_map = Dict{Any,Int}()
        for (i, item) in enumerate(by)
            pos_map[unwrap(item)] = i
        end
        ## A listed category keeps its place in the list, also in data without the others, so that all
        ## layers that share a scale agree on the order.
        rest = sort(filter(c -> !haskey(pos_map, unwrap(c)), cats); lt = natural_lt)
        foreach(((i, c),) -> pos_map[unwrap(c)] = length(by) + i, enumerate(rest))
        place(c) = rev ? length(by) + length(rest) + 1 - pos_map[unwrap(c)] : pos_map[unwrap(c)]
        return Dict{Any,UInt16}(c => UInt16(place(c)) for c in cats)
    else
        throw(ArgumentError("Unsupported `by` specification in `binned`: $(repr(by)). Use `:col => fn`, `:count`, `:data`, a function, or a list of categories."))
    end
    return Dict{Any,UInt16}(c => UInt16(i) for (i, c) in enumerate(ordered))
end

# A binned selector: the values of its selector, put into bins (optionally ordered via `by` and `rev`).
function select(data, b::Binned)
    vs, (f, label) = select(data, b.selector)
    b.edges isa Integer && (b = Binned(b.selector, bin_edges(b.edges, map(f, vs...)), b.by, b.rev))
    if b.by === nothing && !b.rev
        return vs => (Binning(b.edges) ∘ f) => label
    end
    raw_bins = map(Binning(b.edges) ∘ f, vs...)
    ranks = _order_bins(data, raw_bins, b.by, b.rev)
    ranked = map(raw_bins) do bin
        ismissing(bin) && return missing
        b.edges === nothing ? Bin(Presorted(bin.value, ranks[bin])) : Presorted(bin, ranks[bin])
    end
    return (ranked,) => identity => label
end
function select(data, x::Pair{<:Binned, <:Union{Symbol, AbstractString}})
    vs, (f, _) = select(data, first(x))
    return vs => f => to_string(last(x))
end

# treat a tuple of columns as a column of tuples by default
select(data, x::Tuple{Vararg{Union{Symbol, String}}}) = select(data, x => tuple)

# Use is_label trait to distinguish labels from transformation functions/functors
function select(data, x::Pair{<:Any, <:Any})
    name, value = x

    if is_label(value)
        # It's a label
        vs, _ = select(data, name)
        return vs => identity => value
    else
        # It's a transformation function or functor
        transformation = value
        value isa Union{Number,Makie.Colorant} && error("`$(code(x))`: what follows `=>` is a title in quotes, or a function of the value.")
        if name isa Union{Tuple, AbstractVector}
            vs = map(Tuple(name)) do n
                only(first(select(data, n)))
            end
            label = ""
        else
            vs, (_, label) = select(data, name)
        end
        return vs => transformation => label
    end
end

function select(data, x::Pair{<:Any, <:Pair})
    name, transformation_label = x
    transformation, label = transformation_label
    ## A name, such as `:slenderness` in `:h => f => :slenderness`, is also the title.
    label isa Symbol && (label = string(label))
    names = name isa Union{Tuple, AbstractVector} ? Tuple(name) : (name,)
    vs = map(n -> only(first(select(data, n))), names)
    return vs => transformation => label
end
