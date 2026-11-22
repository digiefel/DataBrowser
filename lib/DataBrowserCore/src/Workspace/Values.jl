# Any Julia value is a valid value of a workspace: the `data` of an item, the result of a
# computation, or what a view writes. `scan(value; asked...)` reads a part of a value, so that a
# client that shows a table of a million rows, or an array of a gigabyte, asks for what is on its
# screen alone. The *kind* of a value says what its parts are:
#
# ```text
#     StructUtils.lower(value) is         kind          a request names         the reply holds
#     a Tables.jl table                   :table        rows, columns           table, total, columns
#     any other AbstractArray             :array        ranges                  values, ranges, size
#     an AbstractString                   :text         range                   text, range, total
#     an AbstractVector{UInt8}            :bytes        range                   bytes, range, total
#     a number, a symbol, a character,    :scalar                               value
#       nothing or missing
#     anything else                       :structure    fields                  fields, total
# ```
#
# `StructUtils.lower` gives the value that is read in place of a value, as it gives the value that
# a store saves, and is the function that the author of a type extends. The methods of `kindof` and
# of `part` below then take the kind and the part from the type of that value.
#
# Each field of a structure, each column of a table and each element of an array is again a value,
# which a *path* reaches: `scan(value; path=["points", "x"], ranges=[1:100])` reads the first 100
# elements of the column `x` of the field `points`.
#
# Every value also has *representations*: what `show` writes for the MIME types that the value
# supports. A function or a figure has no parts worth reading, and a client shows it through
# `text/plain` or `image/png`.

# The MIME types of the representations that `scan` offers, the richest last.
const REPRESENTATIONS = ("text/plain", "text/html", "image/svg+xml", "image/png")

# The values that have no parts.
const Scalar = Union{Number,Symbol,AbstractChar,Nothing,Missing}

# The value that is read in place of a value. An item reads as a structure with the fields `data`
# and `metadata`.
lowered(value) = StructUtils.lower(value)
lowered(item::AbstractDataItem) = (; data=data(item), metadata=metadata(item))

# The kind of a value that `lowered` gave.
kindof(::AbstractString) = :text
kindof(::AbstractVector{UInt8}) = :bytes
kindof(x::AbstractArray) = Tables.istable(x) ? :table : :array
kindof(::Scalar) = :scalar
kindof(x) = Tables.istable(x) ? :table : :structure

# The value that the name `name` reaches in a value that `lowered` gave: a column of a table, an
# element of an array by its number, the value under a key of a dictionary, or a field.
field(x, name::AbstractString) = field(x, Val(kindof(x)), name)
field(x, ::Val{:table}, name) = Tables.getcolumn(Tables.columns(x), Symbol(name))
field(x, ::Val{:array}, name) = x[parse(Int, name)]
field(x::AbstractDict, ::Val{:structure}, name) = haskey(x, name) ? x[name] : haskey(x, Symbol(name)) ? x[Symbol(name)] :
    x[first(key for key in keys(x) if string(key) == name)]
field(x::Tuple, ::Val{:structure}, name) = x[parse(Int, name)]
field(x, ::Val{:structure}, name) = getfield(x, Symbol(name))
field(x, _, name) = error("A value of the type $(typeof(x)) has no part '$name'")

"""
    scan(value; path=[], asked...) -> NamedTuple

Read a part of `value`, which is any Julia value. The reply says what kind of value it holds in
`kind`, and `asked` names the part in the terms of that kind. Every range counts from 1, and a
request without a range asks for the whole value. The kind comes from the type of
`StructUtils.lower(value)`, which is `value` itself unless the author of its type defines a method,
as for a metadata value that a store saves. For example, a spectrum that holds two vectors reads as
a table of two columns:

```julia
struct Spectrum
    wavelength::Vector{Float64}
    counts::Vector{Float64}
end
StructUtils.lower(spectrum::Spectrum) = (; spectrum.wavelength, spectrum.counts)
```

An item reads as a structure with the fields `data` and `metadata`. The representations of a value
come from the value itself.

| `kind` | `StructUtils.lower(value)` is | The request names | The reply holds |
|:---|:---|:---|:---|
| `:table` | a Tables.jl table | `rows`, a range, and `columns`, a list of names | `table`, a named tuple with one vector for each column asked for; `total`, the number of rows of the table; `columns`, the names of all its columns |
| `:array` | any other `AbstractArray` | `ranges`, a range for each dimension, where `nothing` or a missing entry is the whole dimension | `values`, the array of the elements in the ranges; `ranges`, the ranges read; `size`, the size of the array |
| `:text` | an `AbstractString` | `range`, a range of bytes | `text`, the characters that start in the range; `range`, the bytes that they take; `total`, the number of bytes of the text |
| `:bytes` | an `AbstractVector{UInt8}` | `range` | `bytes`; `range`, the range read; `total`, the number of bytes |
| `:scalar` | a number, a symbol, a character, `nothing` or `missing` | nothing | `value` |
| `:structure` | anything else | `fields`, a range | `fields`, one entry for each field in the range; `total`, the number of fields |

A range with a step reads an array at a reduced resolution: `ranges=[1:10:4000, 1:10:3000]` reads
every tenth row and column, which is what a client asks for when its window has fewer pixels than
the array has elements.

The fields of a structure are the fields of a struct, the entries of a dictionary by the text of
their keys, or the elements of a tuple by their numbers. Each entry of `fields` holds the `name`
of the field, its `kind`, its `summary`, such as `"201×11 Matrix{Float64}"`, and its `value` when
the field is a scalar or a text of at most 200 bytes.

`path` is a list of names that leads from `value` to the value to read: the name of a field of a
structure, of a column of a table, or the number of an element of an array.

    scan(value; path=[], mime) -> (; kind=:representation, mime, bytes, type, representations)

Read a *representation* of the value: the bytes that `show` writes for the MIME type `mime`.
Every reply holds `type`, the name of the type of the value, and `representations`, the MIME types
that the value supports among `text/plain`, `text/html`, `image/svg+xml` and `image/png`. Every
value supports `text/plain`, so a value of a type that has no method of its own, such as a
function, still shows as text and through its fields.

```julia
scan(rand(4000, 3000); ranges=[1:30, 1:8]).values     # a 30×8 matrix
scan((; name="D2", points=rand(100, 2)); path=["points"], ranges=[1:10]).size    # (100, 2)
scan(sin).kind, scan(sin; mime="text/plain").bytes    # :structure, the text that the REPL shows
```

A scan takes the time of the part that it returns, whatever the size of the value, with these
exceptions:

- a table whose type keeps its rows one by one, such as a vector of named tuples, is turned into
  columns whole at each scan;
- a dictionary is walked from its first entry to the last entry of `fields`;
- `text/plain` shows an array or a dictionary cut to one screen, as the REPL does, and any other
  representation takes the time of the whole value.
"""
function scan(value; path=(), mime=nothing, asked...)
    for name in path
        value = field(lowered(value), name)
    end
    common = (; type=string(typeof(value)), representations=[x for x in REPRESENTATIONS if showable(x, value)])
    mime === nothing && return merge(part(lowered(value), Val(kindof(lowered(value))); asked...), common)
    mime in common.representations || error("A value of the type $(typeof(value)) has no representation '$mime'")
    bytes = sprint(io -> show(io, MIME(mime), value); context=(:limit => true, :displaysize => (60, 160)))
    return merge((; kind=:representation, mime, bytes=Vector{UInt8}(bytes)), common)
end

# The part `range` of the `total` entries of a value, where `nothing` is all of them.
within(range, total::Integer) = range === nothing ? (1:total) : intersect(range, 1:total)

# The part of a value of each kind that a request asks for, as `scan` returns it.
function part(x, ::Val{:table}; rows=nothing, columns=nothing, _...)
    whole = Tables.columns(x)
    names = collect(Symbol, Tables.columnnames(whole))
    total = isempty(names) ? 0 : length(Tables.getcolumn(whole, first(names)))
    rows = within(rows, total)
    table = (; (name => Tables.getcolumn(whole, name)[rows] for name in (columns === nothing ? names : Symbol.(columns)))...)
    return (; kind=:table, table, total, columns=String.(names))
end
function part(x, ::Val{:array}; ranges=(), _...)
    ranges = ntuple(d -> d > length(ranges) || ranges[d] === nothing ? axes(x, d) : intersect(ranges[d], axes(x, d)), ndims(x))
    return (; kind=:array, values=x[ranges...], ranges, size=size(x))
end
function part(x, ::Val{:text}; range=nothing, _...)
    range = within(range, ncodeunits(x))
    ## The characters that start in the range: a character that starts before it belongs to the
    ## range before.
    from = isempty(range) || isvalid(x, first(range)) ? first(range) : nextind(x, first(range))
    to = isempty(range) ? from - 1 : thisind(x, last(range))
    from > to && return (; kind=:text, text="", range=from:from-1, total=ncodeunits(x))
    return (; kind=:text, text=String(x[from:to]), range=from:nextind(x, to)-1, total=ncodeunits(x))
end
function part(x, ::Val{:bytes}; range=nothing, _...)
    range = within(range, length(x))
    return (; kind=:bytes, bytes=x[range], range, total=length(x))
end
part(x, ::Val{:scalar}; _...) = (; kind=:scalar, value=x)
function part(x, ::Val{:structure}; fields=nothing, _...)
    names = x isa AbstractDict ? keys(x) : x isa Tuple ? eachindex(x) : fieldnames(typeof(x))
    range = within(fields, length(names))
    listed = map(Iterators.take(Iterators.drop(names, first(range) - 1), length(range))) do name
        ## A field that was never given a value reads as `missing`.
        value = x isa Union{AbstractDict,Tuple} ? x[name] : isdefined(x, name) ? getfield(x, name) : missing
        value = lowered(value)
        short = value isa Scalar || value isa AbstractString && ncodeunits(value) <= 200
        (; name=string(name), kind=kindof(value), summary=summary(value), value=short ? value : nothing)
    end
    return (; kind=:structure, fields=collect(NamedTuple, listed), total=length(names))
end
