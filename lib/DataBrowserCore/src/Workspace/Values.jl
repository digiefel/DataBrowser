# Any Julia value is a valid value of a workspace: the `data` of an item, the result of a
# computation, or what a view writes. `part(value; asked...)` gives a part of a value, so that a
# client that shows a table of a million rows, or an array of a gigabyte, asks for what is on its
# screen alone. The *kind* of a value says what its parts are:
#
# ```text
#     the value is                        kind          a request names         the reply holds
#     a Tables.jl table                   :table        rows, columns           table, total, columns
#     any other AbstractArray             :array        ranges                  values, ranges, size
#     an AbstractString                   :text         range                   text, range, total
#     an AbstractVector{UInt8}            :bytes        range                   bytes, range, total
#     a number, a symbol, a character,    :scalar                               value
#       nothing or missing
#     anything else                       :structure    fields                  fields, total
# ```
#
# The methods of `kindof` and of `part` below take the kind and the part from the type of the value.
#
# Each field of a structure, each column of a table and each element of an array is again a value,
# which an address reaches by its name: the address of a value followed by `/points/x` reaches the
# column `x` of the field `points` (see `field`).
#
# A read can ask for a value as another kind, with `as`. `cast` then gives the value of that kind,
# and the read gives a part of it: `part(Dict("gap" => 2.5); as="table")` gives a table with the
# columns `name` and `value`.
#
# Every value also has *representations*: what `show` writes for the MIME types that the value
# supports. A function or a figure has no parts worth reading, and a client shows it through
# `text/plain` or `image/png`.

# The MIME types of the representations that a read offers, the richest last.
const REPRESENTATIONS = ("text/plain", "text/html", "image/svg+xml", "image/png")

# The name of the type of each value that was read, as `string` prints it. Julia searches every loaded
# module for an alias each time it prints a type with parameters, which takes 0.2 ms for
# `Matrix{Float64}` and 2.7 ms for a named tuple of ten vectors, so a read prints each type once.
# The names stay for the life of the process, as the types do.
const TYPE_NAMES = Base.Lockable(IdDict{Type,String}())
printed(T::Type)::String = @lock TYPE_NAMES get!(() -> string(T), TYPE_NAMES[], T)

# The values that have no parts.
const Scalar = Union{Number,Symbol,AbstractChar,Nothing,Missing}

# The kind of a value.
kindof(::AbstractString) = :text
kindof(::AbstractVector{UInt8}) = :bytes
kindof(x::AbstractArray) = Tables.istable(x) ? :table : :array
kindof(::Scalar) = :scalar
kindof(x) = Tables.istable(x) ? :table : :structure

# The value that the name `name` reaches in a value: a column of a table, an
# element of an array by its number, the value under a key of a dictionary, or a field.
# An item has two parts, its `data` and its `metadata`.
field(x, name::AbstractString) = field(x, Val(kindof(x)), name)
field(item::AbstractDataItem, name::AbstractString) = name == "data" ? data(item) : name == "metadata" ? metadata(item) :
    error("An item has the parts 'data' and 'metadata', and no part '$name'")
field(x, ::Val{:table}, name) = Tables.getcolumn(Tables.columns(x), Symbol(name))
field(x, ::Val{:array}, name) = x[parse(Int, name)]
field(x::AbstractDict, ::Val{:structure}, name) = haskey(x, name) ? x[name] : haskey(x, Symbol(name)) ? x[Symbol(name)] :
    x[first(key for key in keys(x) if string(key) == name)]
field(x::Tuple, ::Val{:structure}, name) = x[parse(Int, name)]
field(x, ::Val{:structure}, name) = getfield(x, Symbol(name))
field(x, _, name) = error("A value of the type $(typeof(x)) has no part '$name'")

"""
    part(value; mime=nothing, as=nothing, asked...) -> NamedTuple

Internal. The part of `value` that `asked` names, as [`read`](@ref read(::Workspace, ::AbstractString)) returns it for the value
at an address: `as` names the kind to cast it to, and `mime` asks for a representation in place of a
part. `type` and `representations` always describe the value before the cast.
"""
function part(value; mime=nothing, as=nothing, asked...)
    common = (; type=printed(typeof(value)), representations=[x for x in REPRESENTATIONS if showable(x, value)])
    if mime === nothing
        kind = kindof(value)
        ## A method of `cast` can be newer than the task that reads.
        as === nothing || kind in (:failure, Symbol(as)) || ((kind, value) = (Symbol(as), Base.invokelatest(DataBrowserAPI.cast, Val(Symbol(as)), value)))
        return merge(part(value, Val(kind); asked...), common)
    end
    mime in common.representations || error("A value of the type $(typeof(value)) has no representation '$mime'")
    return merge((; kind=:representation, mime, bytes=Vector{UInt8}(represented(value, mime))), common)
end

# What `show` writes for `value` and the MIME type `mime`, cut to one screen for `text/plain`, as
# the REPL prints it.
function represented(value, mime::AbstractString)::String
    showable(mime, value) || error("A value of the type $(printed(typeof(value))) has no representation '$mime'")
    return sprint(io -> show(io, MIME(mime), value); context=(:limit => true, :displaysize => (60, 160)))
end

DataBrowserAPI.cast(to::Val, x) = casted(to, Val(kindof(x)), x)
casted(::Val{to}, _, x) where {to} = throw(ArgumentError("A value of the type $(printed(typeof(x))) cannot be cast to the kind '$to'"))
casted(::Val{:array}, ::Val{:table}, x) = TableCells(x)
# A field that holds more than a short value shows its summary, as it does in the list of fields.
function casted(::Val{:table}, ::Val{:structure}, x)
    fields = part(x, Val(:structure)).fields
    return (; name=String[field.name for field in fields], value=Any[something(field.value, field.summary) for field in fields])
end

# The cells of a table as a matrix, which reads each cell from its column.
struct TableCells{T} <: AbstractMatrix{T}
    columns::Vector{AbstractVector}
end
function TableCells(x)
    table = Tables.columns(x)
    columns = AbstractVector[Tables.getcolumn(table, name) for name in Tables.columnnames(table)]
    return TableCells{mapreduce(eltype, promote_type, columns; init=Union{})}(columns)
end
Base.size(x::TableCells) = (isempty(x.columns) ? 0 : length(first(x.columns)), length(x.columns))
Base.getindex(x::TableCells{T}, row::Int, column::Int) where {T} = convert(T, x.columns[column][row])

# The part `range` of the `total` entries of a value, where `nothing` is all of them.
within(range, total::Integer) = range === nothing ? (1:total) : intersect(range, 1:total)

"""
    TablePart

The rows of a table that a [`read`](@ref read(::Workspace, ::AbstractString)) gives: the names of
its columns, and one vector for each of them. It is a Tables.jl table, and `part.label` gives its
column `label`. Every read that gives rows gives a `TablePart`, the rows of a table view, of a tree
view or of the data of an item alike. Its type is the same whatever the names of its columns, so a
read of other columns, as a client asks after a scroll to the side, runs the code that the reads
before it compiled.
"""
struct TablePart
    names::Vector{Symbol}
    columns::Vector{AbstractVector}
end
# The columns `names` of the Tables.jl table `table`, as vectors that it holds.
TablePart(table, names::Vector{Symbol}) =
    TablePart(names, AbstractVector[Tables.getcolumn(Tables.columns(table), name) for name in names])

Tables.istable(::Type{TablePart}) = true
Tables.columnaccess(::Type{TablePart}) = true
Tables.columns(part::TablePart) = part
Tables.columnnames(part::TablePart) = getfield(part, :names)
Tables.getcolumn(part::TablePart, i::Int) = getfield(part, :columns)[i]
function Tables.getcolumn(part::TablePart, name::Symbol)
    i = findfirst(==(name), getfield(part, :names))
    i === nothing && throw(ArgumentError("The table has no column '$name'"))
    return getfield(part, :columns)[i]
end
## A stored schema keeps the names out of the type of the schema, for Arrow.jl too.
Tables.schema(part::TablePart) = Tables.Schema(getfield(part, :names), map(eltype, getfield(part, :columns)); stored=true)
Base.getproperty(part::TablePart, name::Symbol) = Tables.getcolumn(part, name)
Base.propertynames(part::TablePart) = getfield(part, :names)
Base.haskey(part::TablePart, name::Symbol) = name in getfield(part, :names)
## Two parts are equal when they have the same columns with the same cells, as named tuples are.
Base.:(==)(a::TablePart, b::TablePart) = getfield(a, :names) == getfield(b, :names) && getfield(a, :columns) == getfield(b, :columns)
Base.hash(part::TablePart, h::UInt) = hash(getfield(part, :columns), hash(getfield(part, :names), h))

# The part of a value of each kind that a request asks for, as a read returns it.
function part(x, ::Val{:table}; rows=nothing, columns=nothing, _...)
    whole = Tables.columns(x)
    names = collect(Symbol, Tables.columnnames(whole))
    total = isempty(names) ? 0 : length(Tables.getcolumn(whole, first(names)))
    rows = within(rows, total)
    asked = columns === nothing ? names : Symbol.(columns)
    table = TablePart(asked, AbstractVector[Tables.getcolumn(whole, name)[rows] for name in asked])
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
part(item::AbstractDataItem, ::Val{:structure}; asked...) = part((; data=data(item), metadata=metadata(item)), Val(:structure); asked...)
part(x, ::Val{:scalar}; _...) = (; kind=:scalar, value=x)
function part(x, ::Val{:structure}; fields=nothing, _...)
    names = x isa AbstractDict ? keys(x) : x isa Tuple ? eachindex(x) : fieldnames(typeof(x))
    range = within(fields, length(names))
    listed = map(Iterators.take(Iterators.drop(names, first(range) - 1), length(range))) do name
        ## A field that was never given a value reads as `missing`.
        value = x isa Union{AbstractDict,Tuple} ? x[name] : isdefined(x, name) ? getfield(x, name) : missing
        short = value isa Scalar || value isa AbstractString && ncodeunits(value) <= 200
        ## The text of a small value, such as `(0.0, 8.0)`, says more than its type.
        ## `Base.summary` prints the type at each call, which takes 0.2 ms for each field.
        line = short ? nothing : Base.invokelatest(one_line, value)
        described = line !== nothing ? line :
            value isa AbstractArray ? string(Base.dims2string(size(value)), " ", printed(typeof(value))) : printed(typeof(value))
        (; name=string(name), kind=kindof(value), summary=described, value=short ? value : nothing)
    end
    return (; kind=:structure, fields=collect(NamedTuple, listed), total=length(names))
end
