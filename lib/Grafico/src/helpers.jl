# helper types and functions for rescaling

to_string(s) = string(s)
to_string(s::AbstractString) = s

# A wrapper around `CartesianIndex` that also stores which dimensions were selected
# via the `dims()` selector. This allows proper label extraction later, as we can
# identify which dimension(s) each index component refers to.
struct DimsIndex{N, M}
    dims::NTuple{N, Int}  # which dimensions were selected (e.g., (1, 2) for dims(1, 2))
    index::CartesianIndex{M}  # the actual index values
end

Base.show(io::IO, d::DimsIndex) = print(io, "DimsIndex(dims=", d.dims, ", index=", d.index, ")")
Base.hash(d::DimsIndex, h::UInt) = hash(d.index, hash(d.dims, hash(:DimsIndex, h)))
Base.:(==)(d1::DimsIndex, d2::DimsIndex) = d1.dims == d2.dims && d1.index == d2.index
Base.isequal(d1::DimsIndex, d2::DimsIndex) = isequal(d1.dims, d2.dims) && isequal(d1.index, d2.index)
Base.isless(d1::DimsIndex, d2::DimsIndex) = isless((d1.dims, Tuple(d1.index)), (d2.dims, Tuple(d2.index)))

struct Sorted{T}
    idx::UInt32
    value::T
end
Sorted(idx::Integer, value) = Sorted(convert(UInt32, idx), value)

Base.hash(s::Sorted, h::UInt) = hash(s.value, hash(s.idx, hash(:Sorted, h)))
Base.:(==)(s1::Sorted, s2::Sorted) = isequal(s1.idx, s2.idx) && isequal(s1.value, s2.value)

Base.print(io::IO, s::Sorted) = print(io, s.value)
Base.isless(s1::Sorted, s2::Sorted) = isless((s1.idx, s1.value), (s2.idx, s2.value))

struct Renamer{U, L}
    uniquevalues::U
    labels::L
end

# for `dims(2)` and up, we get indices like `CartesianIndex(1, 4)` etc, which
# by construction are always only non-1 in one dimension, but we can't know that
# just from a single `CartesianIndex`. As long as we only drop all the ones, and error
# if there are two non-ones, this should be fine.
function linearize_cartesian_index(i::CartesianIndex)
    t = Tuple(i)
    linearized = reduce(t; init = 1) do a, b
        a == 1 ? b : b == 1 ? a : error("Can't linearize $(i) because it has two indices that are not one")
    end
    return linearized
end

linearize_cartesian_index(d::DimsIndex) = linearize_cartesian_index(d.index)

linearize_cartesian_index(x) = x

function (r::Renamer{Nothing})(x)
    lx = linearize_cartesian_index(x)
    i = LinearIndices(r.labels)[lx]
    return Sorted(i, r.labels[i])
end

function (r::Renamer)(x)
    for i in keys(r.uniquevalues)
        cand = @inbounds r.uniquevalues[i]
        if isequal(cand, x)
            label = r.labels[i]
            return Sorted(i, label)
        end
    end
    throw(KeyError(x))
end

renamer(args::Pair...) = renamer(args)

"""
    renamer(arr::Union{AbstractArray, Tuple})

Utility to rename a categorical variable, as in `renamer([value1 => label1, value2 => label2])`.
The keys of all pairs should be all the unique values of the categorical variable and
the values should be the corresponding labels. The order of `arr` is respected in
the legend.

# Examples
```jldoctest
julia> r = renamer(["class 1" => "Class One", "class 2" => "Class Two"])
Grafico.Renamer{Vector{String}, Vector{String}}(["class 1", "class 2"], ["Class One", "Class Two"])

julia> println(r("class 1"))
Class One
```
Alternatively, a sequence of pair arguments may be passed.
```jldoctest
julia> r = renamer("class 1" => "Class One", "class 2" => "Class Two")
Grafico.Renamer{Tuple{String, String}, Tuple{String, String}}(("class 1", "class 2"), ("Class One", "Class Two"))

julia> println(r("class 1"))
Class One
```

If `arr` does not contain `Pair`s, elements of `arr` are assumed to be labels, and the
unique values of the categorical variable are taken to be the indices of the array.
This is particularly useful for `dims` mappings.

# Examples
```jldoctest
julia> r = renamer(["Class One", "Class Two"])
Grafico.Renamer{Nothing, Vector{String}}(nothing, ["Class One", "Class Two"])

julia> println(r(2))
Class Two
```
"""
function renamer(arr::Union{AbstractArray, Tuple})
    ispairs = all(x -> isa(x, Pair), arr)
    k, v = ispairs ? (map(first, arr), map(last, arr)) : (nothing, arr)
    return Renamer(k, v)
end

# `sorter` removed in favor of `binned(...; by = ..., rev = ...)` and `Axes`/`Scales` `categories`.

"""
    Bin(value, low, high)

One bin of a column that [`binned`](@ref) puts into bins. `value` is where the bin sits: the value
itself when each value has its own bin, or the middle of the range from `low` to `high`. A bin of
numbers sits at `value` on a continuous axis; a bin of strings sits at the next of equal steps.
"""
struct Bin{T}
    value::T
    low::T
    high::T
end
Bin(value) = Bin(value, value, value)
function Base.print(io::IO, b::Bin)
    isequal(b.low, b.high) && return print(io, b.value)
    ## Three digits of the width tell the ends of a bin apart.
    shown(v) = v isa AbstractFloat && isfinite(b.high - b.low) ? round(v; digits = 2 - floor(Int, log10(b.high - b.low))) : v
    print(io, shown(b.low), "–", shown(b.high))
end
Base.show(io::IO, b::Bin) = print(io, "Bin(", repr(b.value), ")")
Base.isless(a::Bin, b::Bin) = natural_lt(a.value, b.value)
# Two bins are the same when their values are equal. Without these methods Julia compares the bins with
# `===`, which tells apart two equal texts that lie at different places in memory, as `split` gives.
Base.:(==)(a::Bin, b::Bin) = isequal(a.value, b.value) && isequal(a.low, b.low) && isequal(a.high, b.high)
Base.hash(b::Bin, h::UInt) = hash(b.value, hash(b.low, hash(b.high, hash(:Bin, h))))

# Whether a bin holds a range of values, rather than one value.
isrange(b::Bin) = !isequal(b.low, b.high)

# The edges of `count` bins of equal width for a column with the values `values`, or `nothing` if each value is its own bin.
function bin_edges(count::Integer, values)
    ## A column that an `apply` computed already holds bins.
    all(v -> v isa Union{Missing,Bin}, values) && return nothing
    i = findfirst(v -> !(v isa Union{Missing,Real,Dates.TimeType}), values)
    i === nothing || error("`binned(..., $count)` divides a range of numbers, but the column holds $(repr(values[i])). Without a number, `binned` makes a category of each value.")
    numbers = filter(v -> !ismissing(v) && isfinite(v), values)
    isempty(numbers) && return nothing
    low, high = extrema(numbers)
    ## Equal values lie in the middle of one bin.
    low == high && return [low - 0.5, high + 0.5]
    return collect(range(low, high; length = count + 1))
end

# Puts a value in its bin: its own, or the range of `edges` it falls in. A value outside the edges
# has no bin, and is `missing`.
struct Binning{E}
    edges::E
end
(::Binning{Nothing})(value) = Bin(value)
(::Binning)(value::Bin) = value
(::Binning{Nothing})(value::Bin) = value
(::Binning)(::Missing) = missing
(::Binning{Nothing})(::Missing) = missing
function (b::Binning)(value)
    edges = b.edges
    i = searchsortedlast(edges, value)
    ## The last edge closes the last bin.
    i == length(edges) && value == last(edges) && (i -= 1)
    1 <= i < length(edges) || return missing
    low, high = promote(edges[i], edges[i+1])
    return Bin((low + high) / 2, float(low), float(high))
end

# A selector of `mapping` whose values go into bins.
struct Binned{S,E,B}
    selector::S
    edges::E
    by::B
    rev::Bool
end
Binned(selector, edges) = Binned(selector, edges, nothing, false)

"""
    binned(column; by = nothing, rev = false)
    binned(column, count::Integer; by = nothing, rev = false)
    binned(column, edges; by = nothing, rev = false)

Treat `column` as discrete categories rather than a continuous variable. With the column alone, each
unique value becomes its own category. With a `count`, such as `binned(:diameter, 5)`, the range of the
column is divided into that many bins of equal width, in the units of the data on every scale. With `edges` (e.g. `binned(:diameter, 0:5:50)`), numeric
values are grouped into half-open intervals `[low, high)` represented by their midpoints.

With [`scaled`](@ref) and the name of a role, the bins are made after the function of its scale. On a `log10` axis,
`x = binned(scaled(:x), 5)` makes five bins that look equally wide, and `edges` are values of `log10(x)`. In a line of a
`@plot` block that replaces `x`, `scaled(:x)` is the `x` of the header.

Category order can be controlled directly via `by` and `rev`:
- `by = :height => median` orders categories by an aggregation of another column (e.g. median height).
- `by = :count` orders categories by row count (frequency).
- `by = :data` keeps data appearance order.
- `by = f` (a function) orders categories by `f(category)`.
- `by = ["birch", "oak", "pine"]` sets an explicit category order.
- `rev = true` reverses the resulting order.

Binned roles split rows into groups for [`apply`](@ref) and map to categorical palettes in
[`Scales`](@ref). Non-numeric values such as strings must be wrapped in `binned(...)` before
mapping to a visual scale (e.g. `color = binned(:species)`).
"""
binned(selector; by = nothing, rev::Bool = false) = Binned(selector, nothing, by, rev)
binned(selector, count::Integer; by = nothing, rev::Bool = false) =
    count > 0 ? Binned(selector, count, by, rev) : throw(ArgumentError("The number of bins must be positive, not $count"))
binned(selector, edges; by = nothing, rev::Bool = false) = Binned(selector, collect(edges), by, rev)
function Base.show(io::IO, b::Binned)
    args = b.edges === nothing ? (b.selector,) : (b.selector, b.edges)
    kwargs = Pair{Symbol,Any}[]
    b.by === nothing || push!(kwargs, :by => b.by)
    b.rev && push!(kwargs, :rev => true)
    _call(io, "binned", args, kwargs)
end

struct Verbatim{T}
    x::T
end

"""
    verbatim(x)

Signal that `x` should not be rescaled, but used in the plot as is.
"""
verbatim(x) = Verbatim(x)

Base.getindex(v::Verbatim) = v.x
Base.print(io::IO, v::Verbatim) = print(io, v.x)


@static if VERSION < v"1.7"
    macro something(args...)
        expr = :(nothing)
        for arg in reverse(args)
            expr = :(val = $(esc(arg)); val !== nothing ? val : ($expr))
        end
        something = GlobalRef(Base, :something)
        return :($something($expr))
    end
end

struct Pregrouped end

"""
    pregrouped(positional...; named...)

Equivalent to `data(Pregrouped()) * mapping(positional...; named...)`.
Refer to [`mapping`](@ref) for more information.
"""
pregrouped(args...; kwargs...) = data(Pregrouped()) * mapping(args...; kwargs...)

# A table that Grafico computes, such as the result of `apply`: its columns by name, in order. Its type is the
# same for any columns, so the code that computes on tables compiles once. It is a Tables.jl table.
const Table = OrderedDict{Symbol,AbstractVector}

# Names in a sentence: `a`, `b` and `c`.
listed(names) = join(("`$name`" for name in names), ", ", " and ")

no_column(name, names) = error("The table has no column `$name`. ", isempty(names) ? "It has no columns." :
    length(names) == 1 ? "Its only column is `$(only(names))`." : "Its columns are $(listed(names)).")

# The columns of `table`, any table that Tables.jl reads.
table_of(table::Table) = table
function table_of(table)::Table
    columns = Tables.columns(table)
    return Table(name => Tables.getcolumn(columns, name) for name in Tables.columnnames(columns))
end

# A table of data as columns. `code` is the code that gave the table in a `@plot` block, such as
# `rows` for `data(rows)`, or `nothing`. `form` turns a group of the columns back into the kind of
# table that was given, which `apply(f)` passes to `f`.
# The items of `data(items)`, a collection that is not a table, whose paths a mapping reads, such as
# `:data.V`.
struct Items
    source::Any
end

struct Columns
    ## Without the type of the table, which holds the names of its columns, the functions that read the
    ## columns compile once for any table.
    columns::Any
    code::Any
    form::Any
end
Columns(columns, code = nothing) = Columns(columns, code, Tables.columntable)

# The kind of table that `apply(f)` passes for a group of the rows of `table`: a vector of rows for a
# table of rows, such as a vector of named tuples, otherwise a table of the type of `table`.
group_form(table) = Tables.columnaccess(table) ? Tables.materializer(table) : Tables.rowtable

# A function with the code that gave it in a `@plot` block: an anonymous function, such as
# `v -> v + 1`, or the name of a variable that holds one, such as `curve`. It calls the function.
struct Coded{F} <: Function
    f::F
    code::Any
end
(c::Coded)(args...; kwargs...) = c.f(args...; kwargs...)

# `value` with its `code`, when it is an anonymous function: a named function prints as its name.
_coded(value, code) = value isa Function && !(value isa Coded) && startswith(String(nameof(value)), '#') ? Coded(value, code) : value

# The expressions of a `@plot` block with each anonymous function, and each variable used as one,
# kept with its code: each side of `=>`, such as
# `curve` in `:y => curve => "fit"`. `names` are the named lines of the block, whose names are results.
function keep_function_code(@nospecialize(e), names=Symbol[])
    keep(@nospecialize(x)) = x isa Symbol && x ∉ names ? :($_coded($x, $(QuoteNode(x)))) : keep_function_code(x, names)
    e isa Expr || return e
    e.head === :quote && return e
    if e.head in (:->, :function)
        ## A body of one expression prints without `begin ... end`: `v -> v + 1`.
        code = Base.remove_linenums!(deepcopy(e))
        Meta.isexpr(code.args[2], :block, 1) && (code.args[2] = only(code.args[2].args))
        return :($_coded($e, $(QuoteNode(code))))
    end
    if Meta.isexpr(e, :call, 3) && e.args[1] === :(=>)
        return Expr(:call, :(=>), keep(e.args[2]), keep(e.args[3]))
    end
    return Expr(e.head, Any[keep_function_code(a, names) for a in e.args]...)
end

struct DirectData{T}
    data::T
end

"""
    direct(x)

Return `DirectData(x)` which marks `x` for direct use in a `mapping` that's
used with a table-like `data` source. As a result, `x` will be used directly as
data, without lookup in the table. If `x` is not an `AbstractArray`, it will
be expanded like `fill(x, n)` where `n` is the number of rows in the `data` source.
"""
direct(x) = DirectData(x)

struct Presorted{T}
    x::T
    i::UInt16
end
Presorted(x) = Presorted(x, 0x0000)

"""
    presorted(x)

Use within a pair expression in `mapping` to signal that
a categorical column from the data source should be
used in the original order and not automatically sorted.

Example:

```julia
# normally, categories would be sorted a, b, c but with `presorted`
# they stay in the order b, c, a

data((; some_column = ["b", "c", "a"])) * mapping(:some_column => presorted)
```
"""
presorted(x) = Presorted(x)

Base.show(io::IO, p::Presorted) = print(io, p.x)

# this is a bit weird, but two Presorteds wrapping different values should be sorted by the index they store,
# so that the original order of the dataset remains intact,
# but two Presorteds with the same value should be considered equal no matter which indices they have,
# so that the same value appearing in different positions in two datasets is considered the same when plotting
Base.isless(p::Presorted, p2::Presorted) = isless(p.i, p2.i)
Base.isequal(p::Presorted, p2::Presorted) = isequal(p.x, p2.x)
Base.:(==)(p::Presorted, p2::Presorted) = p.x == p2.x
Base.hash(p::Presorted, h::UInt) = hash(p.x, h)

# `presorted` and `binned` wrap a value to change how it sorts or which scale it gets,
# without changing its identity. `unwrap` recovers the underlying value (recursively, in case
# of nesting) so that palette pairs and `categories` passed via `scales` can be matched against
# wrapped data values without the user having to re-wrap them.
unwrap(x) = x
unwrap(p::Presorted) = unwrap(p.x)
unwrap(b::Bin) = unwrap(b.value)
unwrap_isequal(a, b) = isequal(unwrap(a), unwrap(b))

struct FromContinuous{T}
    continuous::T
    relative::Bool
end

"""
    from_continuous(x; relative = true)

Mark a colormap as continuous such that Grafico will sample
a categorical palette from start to end in n steps, and not by using the first
n colors.

You could also use `cgrad(colormap, n; categorical = true)`, however,
this requires you to specify how many levels there are, which
`from_continuous` detects automatically.

The `relative` option applies only when the datavalues of the palette are of type `Bin`.
In this case, if `relative = true`, the continuous colormap is sampled at the relative
midpoints of the bins, which means that neighboring bins that are smaller have more similar
colors because their midpoints are closer together. If `relative = false`, the colormap
is sampled evenly.

Example:

```julia
Scales(color = from_continuous(:viridis))
```
"""
from_continuous(x; relative = true) = FromContinuous(x, relative)
