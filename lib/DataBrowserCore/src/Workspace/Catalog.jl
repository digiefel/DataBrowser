# A workspace saves its catalog ([`Tables.jl`](Tables.md)) in the folder `catalog.lmdb` next to
# `databrowser.toml`: an [LMDB](http://www.lmdb.tech/doc/) database with one entry for each item,
# each computation, each edge and each value, under its key, and one entry for each member of a
# group and for each item that a group process takes, under the pair of their keys. So an entry
# has the same size whatever the size of a group. Besides, the database `coded` lists the
# computations of each code key, so that opening reads only those whose code changed (see
# `code_lists` and `confirm_code!` in [`Evaluate.jl`](Evaluate.md)). The folder keeps the catalog of each project that
# opened in it, each in databases of its own, and the next session of a project opens its own. Each
# result stays current until something shows that it changed: a new fingerprint of its source item,
# or code that changed while the workspace was closed (see `confirm_code!` in
# [`Evaluate.jl`](Evaluate.md)). The values of a current result come from their stores when
# something needs them. So a source item that did not change is not read again, and its items are
# not processed again, as long as their stores keep them, as a `DuckDBStore` does.
#
# The workspace saves its catalog while it runs. Each column that `catalog.lmdb` saves marks the
# keys written to it (see `Changes`), and so does each change of an entry of a dictionary of the
# catalog. After each pass, the bookkeeper encodes the entries that changed and hands them to a
# writer task, which commits them in one transaction; while it writes, the next passes add their
# changes to the next batch. So a session that ends in any way, even when Julia is killed, loses
# only the results of its last fraction of a second, and they run again. A result that the catalog
# saved before it reached its store is computed again when something needs it, as a result that its
# store lost. When a write fails, as when the disk is full, the workspace keeps the batch in memory
# and writes it again every `WRITE_INTERVAL` seconds, and later changes wait for the next batch.
#
# An entry holds numbers, text and types, which the file names by a number of its own (see
# `type_number!`). The labels and the metadata of the values are in `catalog.duckdb` alone (see
# *Queries* below). A source item is saved as its type alone: the fingerprint tells whether it changed, and a read that has to run again
# waits until the source gives the source item in the new session.
#
# The file holds only what the engine computes again at a loss: a file that cannot be read, as after
# an update of DataBrowser, is emptied, and every computation runs again.
#
# The *selections* are the exception: what the user did, which nothing computes again. For each
# item that `workspace.items[id] = view(item, indices...)` gives, its computation is saved in a
# database of its own, `selections`, under the id: the function and the arguments, each with the
# name of its type (see `encode_call`). The rest of the computation is saved as for any other.
# The selections stay when the file is emptied, and opening assigns each computation to its item again, as
# the source gives each source item again (see `restore_selections!`). A selection is lost when the
# version of the layout of its entry changes, when its entry cannot be read, as when the type of an
# argument is no longer defined, and when the folder `catalog.lmdb` is deleted.
#
# Every table stays in the file until a task reads an entry, a page at a time (see `Saved` and
# `PagedDict`). Opening reads the pages of the computations that are missing or stale, which have
# work left, and the *notes*: the conflicts, the error and the call of the few computations that have
# any. So its time follows the work that is left and the failures, whatever the number of items.
# A workspace of up to 10 million items should open in under 1 s (see docs/plans/catalog.md for
# what still grows with the number of items).

const CATALOG_FILENAME = "catalog.lmdb"

# The version of the layout of the entries; a file of another version is emptied.
const CATALOG_VERSION = UInt32(19)

# The version of the layout of an entry of the selections, the first bytes of the entry; an entry
# of another version is dropped.
const SELECTIONS_VERSION = UInt32(2)

# The environment of each catalog file that a workspace of this process opened, with the number
# of workspaces that use it: LMDB opens one environment for each file in a process.
const ENVIRONMENTS = Dict{String,Tuple{LMDB.Environment,Int}}()
const ENVIRONMENTS_LOCK = ReentrantLock()

# Held for each write transaction: LMDB lets one thread write at a time, and two tasks on one
# thread would wait for each other.
const WRITE_LOCK = ReentrantLock()

# Held to begin a transaction: LMDB.jl adds each transaction to a vector of its environment that it
# does not lock, so tasks on several threads begin theirs one at a time.
const BEGIN_LOCK = ReentrantLock()

# Call `f(txn)` in a new transaction of `env`, which commits when `f` returns, and aborts when it
# throws, as `LMDB.Transaction(f, env)`.
function transaction(f, env::LMDB.Environment; flags::Integer=zero(Cuint))
    txn = @lock BEGIN_LOCK LMDB.Transaction(env; flags)
    try
        found = f(txn)
        LMDB.commit(txn)
        return found
    catch
        LMDB.abort(txn)
        rethrow()
    end
end

# ## Encoding
#
# `encode(io, catalog_file, T, x)` writes the cell `x` of a column of type `T`, and
# `decode(io, catalog_file, T)` reads it back.
#
# A batch writes its entries to `Bytes`, and opening reads each entry from the memory of the LMDB
# file through an `Entry`. In Julia 1.13, `write` and `read` of a number of more than one byte on an
# `IOBuffer` allocate, and one byte at a time is slower than both; these store and load each number
# in place.

Base.position(io::Bytes) = io.size
# The end of the chunk `k`.
chunk_end(io::Bytes, k::Int) = io.starts[k] + length(io.chunks[k])
# Move the next byte to the position `at`, which a chunk holds or the end of the last chunk.
function seek_byte!(io::Bytes, at::Int)::Nothing
    io.size = at
    while io.chunk > 1 && at < io.starts[io.chunk]
        io.chunk -= 1
    end
    while at >= chunk_end(io, io.chunk) && io.chunk < length(io.chunks)
        io.chunk += 1
    end
    return nothing
end
# Room for `n` more bytes, which adds chunks when the last one is full; gives where the room starts.
function room!(io::Bytes, n::Integer)::Int
    at, n = io.size, Int(n)
    while at + n > chunk_end(io, length(io.chunks))
        push!(io.starts, chunk_end(io, length(io.chunks)))
        push!(io.chunks, Memory{UInt8}(undef, min(2length(last(io.chunks)), CHUNK_BYTES)))
    end
    seek_byte!(io, at + n)
    return at
end
# Copy `n` bytes from `from` to the position `at`, which `room!` made, across chunks as needed.
function copy_bytes!(io::Bytes, at::Int, from::Ptr{UInt8}, n::Int)::Nothing
    k = io.chunk
    while k > 1 && at < io.starts[k]
        k -= 1
    end
    while n > 0
        offset = at - io.starts[k]
        m = min(n, length(io.chunks[k]) - offset)
        if m > 0
            GC.@preserve io unsafe_copyto!(pointer(io.chunks[k], offset + 1), from, m)
            at, from, n = at + m, from + m, n - m
        end
        k += 1
    end
    return nothing
end
# Write `x` at the position `at`, which `room!` made: in place when one chunk holds it.
function store_at!(io::Bytes, at::Int, x::T)::Nothing where {T}
    k = io.chunk
    while k > 1 && at < io.starts[k]
        k -= 1
    end
    offset = at - io.starts[k]
    if offset + sizeof(T) <= length(io.chunks[k])
        GC.@preserve io unsafe_store!(Ptr{T}(pointer(io.chunks[k], offset + 1)), x)
    else
        r = Ref(x)
        GC.@preserve r copy_bytes!(io, at, Ptr{UInt8}(Base.unsafe_convert(Ptr{T}, r)), sizeof(T))
    end
    return nothing
end
# The bytes from `start` to `stop` as LMDB takes them: in the chunk that holds them, or joined in
# `joined` when they cross into the next chunk.
function bytes_value(io::Bytes, start::Int, stop::Int, joined::Vector{UInt8})::LMDB.MDB_val
    k = searchsortedlast(io.starts, start)
    offset = start - io.starts[k]
    offset + (stop - start) <= length(io.chunks[k]) && return LMDB.MDB_val(Csize_t(stop - start), pointer(io.chunks[k], offset + 1))
    resize!(joined, stop - start)
    at = 0
    while at < stop - start
        offset = start + at - io.starts[k]
        m = min(stop - start - at, length(io.chunks[k]) - offset)
        GC.@preserve io joined unsafe_copyto!(pointer(joined, at + 1), pointer(io.chunks[k], offset + 1), m)
        at += m
        k += 1
    end
    return LMDB.MDB_val(Csize_t(stop - start), pointer(joined))
end
# The bytes written, in a vector of their own.
function Base.take!(io::Bytes)::Vector{UInt8}
    bytes = Vector{UInt8}(undef, io.size)
    GC.@preserve bytes copy_from!(bytes, io)
    return bytes
end
function copy_from!(bytes::Vector{UInt8}, io::Bytes)::Nothing
    at, k = 0, 1
    while at < io.size
        m = min(io.size - at, length(io.chunks[k]))
        unsafe_copyto!(pointer(bytes, at + 1), pointer(io.chunks[k]), m)
        at += m
        k += 1
    end
    return nothing
end
# Keep the chunks that hold the first `n` bytes, and give back the memory of the others.
function release!(io::Bytes, n::Int)::Nothing
    io.size, io.chunk = 0, 1
    while length(io.chunks) > 1 && last(io.starts) >= n
        pop!(io.chunks)
        pop!(io.starts)
    end
    return nothing
end
mutable struct Entry <: IO
    const pointer::Ptr{UInt8}
    const size::Int
    at::Int
end
Entry(value::LMDB.MDB_val) = Entry(Ptr{UInt8}(value.mv_data), Int(value.mv_size), 0)
## One method for each type, as `Base` has methods for a union of them on any `IO`.
for T in (Bool, UInt8, Int32, UInt32, Int64, UInt64, Float64)
    @eval function Base.write(io::Bytes, x::$T)::Int
        store_at!(io, room!(io, sizeof($T)), x)
        return sizeof($T)
    end
    @eval function Base.read(io::Entry, ::Type{$T})::$T
        io.at + sizeof($T) <= io.size || throw(EOFError())
        x = unsafe_load(Ptr{$T}(io.pointer + io.at))
        io.at += sizeof($T)
        return x
    end
end
function Base.unsafe_write(io::Bytes, from::Ptr{UInt8}, n::UInt)::Int
    copy_bytes!(io, room!(io, n), from, Int(n))
    return Int(n)
end

Base.eof(io::Entry) = io.at >= io.size
# At most `n` bytes, as `read` of any `IO`.
function Base.read(io::Entry, n::Integer)::Vector{UInt8}
    n = min(n, io.size - io.at)
    bytes = Vector{UInt8}(undef, n)
    unsafe_copyto!(pointer(bytes), io.pointer + io.at, n)
    io.at += n
    return bytes
end

encode(io::IO, ::CatalogFile, ::Type{T}, x::T) where {T<:Union{Int32,UInt8,UInt32,UInt64,Bool}} = (write(io, x); nothing)
decode(io::IO, ::CatalogFile, ::Type{T}) where {T<:Union{Int32,UInt8,UInt32,UInt64,Bool}} = read(io, T)

encode(io::IO, ::CatalogFile, ::Type{State}, x::State) = (write(io, UInt8(x)); nothing)
decode(io::IO, ::CatalogFile, ::Type{State}) = State(read(io, UInt8))

encode(io::IO, ::CatalogFile, ::Type{K}, x::K) where {K<:Key} = (write(io, x.index); nothing)
decode(io::IO, ::CatalogFile, ::Type{K}) where {K<:Key} = K(read(io, Int32))

encode(io::IO, ::CatalogFile, ::Type{String}, x::AbstractString) = (write(io, UInt32(ncodeunits(x))); write(io, x); nothing)
decode(io::IO, ::CatalogFile, ::Type{String}) = String(read(io, read(io, UInt32)))
# A text of the LMDB file, copied once.
function decode(io::Entry, ::CatalogFile, ::Type{String})::String
    n = Int(read(io, UInt32))
    io.at + n <= io.size || throw(EOFError())
    x = unsafe_string(io.pointer + io.at, n)
    io.at += n
    return x
end

function encode(io::IO, catalog_file::CatalogFile, ::Type{Vector{T}}, x::AbstractVector) where {T}
    write(io, UInt32(length(x)))
    foreach(element -> encode(io, catalog_file, T, element), x)
    return nothing
end
decode(io::IO, catalog_file::CatalogFile, ::Type{Vector{T}}) where {T} = T[decode(io, catalog_file, T) for _ in 1:read(io, UInt32)]

encode(io::IO, ::CatalogFile, ::Type{StepRange{Int,Int}}, x::StepRange{Int,Int}) = (write(io, first(x), step(x), last(x)); nothing)
decode(io::IO, ::CatalogFile, ::Type{StepRange{Int,Int}}) = read(io, Int):read(io, Int):read(io, Int)
# A value that is a part of no item shares the one empty vector.
function decode(io::IO, catalog_file::CatalogFile, ::Type{Vector{Vector{StepRange{Int,Int}}}})
    n = read(io, UInt32)
    return n == 0 ? NO_PARENTINDICES : Vector{StepRange{Int,Int}}[decode(io, catalog_file, Vector{StepRange{Int,Int}}) for _ in 1:n]
end

function encode(io::IO, catalog_file::CatalogFile, ::Type{Union{Nothing,T}}, x) where {T}
    write(io, x !== nothing)
    x === nothing || encode(io, catalog_file, T, x)
    return nothing
end
decode(io::IO, catalog_file::CatalogFile, ::Type{Union{Nothing,T}}) where {T} = read(io, Bool) ? decode(io, catalog_file, T) : nothing

encode(io::IO, catalog_file::CatalogFile, ::Type{Type}, x::Type) = (write(io, type_number!(catalog_file, x)); nothing)
decode(io::IO, catalog_file::CatalogFile, ::Type{Type}) = catalog_type(catalog_file, read(io, UInt32))

# A number, a text, `nothing`, `missing` or a vector of them, after a byte that names its kind.
function encode_form(io::IO, x)::Nothing
    if x === nothing || x === missing
        write(io, x === nothing ? 0x00 : 0x01)
    elseif x isa Bool
        write(io, 0x02, x)
    elseif x isa Unsigned && x > typemax(Int64)
        write(io, 0x03, UInt64(x))
    elseif x isa Integer
        write(io, 0x04, Int64(x))
    elseif x isa AbstractFloat
        write(io, 0x05, Float64(x))
    elseif x isa AbstractString
        write(io, 0x06, UInt32(ncodeunits(x)), x)
    elseif x isa AbstractVector
        write(io, 0x09, UInt32(length(x)))
        foreach(element -> encode_form(io, element), x)
    else
        error("the catalog cannot save a value of type $(typeof(x))")
    end
    return nothing
end

function decode_form(io::IO)
    kind = read(io, UInt8)
    kind == 0x00 && return nothing
    kind == 0x01 && return missing
    kind == 0x02 && return read(io, Bool)
    kind == 0x03 && return read(io, UInt64)
    kind == 0x04 && return read(io, Int64)
    kind == 0x05 && return read(io, Float64)
    kind == 0x06 && return String(read(io, read(io, UInt32)))
    return Any[decode_form(io) for _ in 1:read(io, UInt32)]
end

# The number under which the entries name the type `T`; a type named for the first time gets the
# next number, which the batch saves with its name.
function type_number!(catalog_file::CatalogFile, T::Type)::UInt32
    n = get(catalog_file.type_numbers, T, UInt32(0))
    n == 0 || return n
    n = UInt32(length(catalog_file.numbered_types) + 1)
    catalog_file.numbered_types[n] = T
    catalog_file.type_numbers[T] = n
    push!(catalog_file.batch.types, n => DataBrowserCache._type_name(T))
    return n
end

# The type that the entries name by the number `n`.
catalog_type(catalog_file::CatalogFile, n::UInt32)::Type = catalog_file.numbered_types[n]

# ## The entries
#
# The entry of an item, a computation, an edge or a value holds the cells of the columns below,
# in this order, then what the dictionaries of the catalog hold for it.

item_columns(catalog::Catalog) = (catalog.ids.to_id, catalog.value, catalog.row_value, catalog.type, catalog.source,
    catalog.read, catalog.fingerprint, catalog.owner, catalog.claims)
computation_columns(catalog::Catalog) = (catalog.kind, catalog.target, catalog.input, catalog.argument, catalog.group,
    catalog.group_value, catalog.depth, catalog.origin, catalog.height, catalog.state, catalog.changes, catalog.revision,
    catalog.result, catalog.result_type, catalog.described, catalog.first_value, catalog.outputs, catalog.first_call,
    catalog.next_call, catalog.tally, catalog.first_input, catalog.first_reader)
edge_columns(catalog::Catalog) = (catalog.edge_input, catalog.edge_reader, catalog.next_input, catalog.prev_input,
    catalog.next_reader, catalog.prev_reader, catalog.weak)
value_columns(catalog::Catalog) = (catalog.idkey, catalog.maker, catalog.value_type, catalog.type_number,
    catalog.value_members, catalog.value_groups, catalog.value_eager, catalog.value_parent, catalog.value_parentindices,
    catalog.value_revision, catalog.next_value,
    catalog.next_claim, catalog.uses, catalog.value_signature)

# One cell after the other, through the tuple, so that each call knows the type of its column.
function encode_cells(io::IO, catalog_file::CatalogFile, columns::Tuple, key)::Nothing
    isempty(columns) && return nothing
    column = first(columns)
    encode(io, catalog_file, eltype(column), column[key])
    return encode_cells(io, catalog_file, Base.tail(columns), key)
end
# Reading leaves the cells unmarked, as `catalog.lmdb` has them already.
function decode_cells!(io::IO, catalog_file::CatalogFile, columns::Tuple, key)::Nothing
    isempty(columns) && return nothing
    column = first(columns)
    store!(column, decode(io, catalog_file, eltype(column)), key isa Key ? key.index : key)
    return decode_cells!(io, catalog_file, Base.tail(columns), key)
end

# An item: the type of its source item, or the ids of the source items of the source; its versions,
# the groups in which it has a membership, the groups that hold it and the group processes that take it; the counts of the values of its id that take no version of it; the value that states its
# memberships; and the memberships that more than one value states.
function encode_item(io::IO, catalog_file::CatalogFile, catalog::Catalog, x::IdKey)::Nothing
    encode_cells(io, catalog_file, item_columns(catalog), x)
    ## 0x01 and the ids of the source items of a source, 0x02 and the type of a source item, or 0x00.
    ids, type = catalog.source_ids[x], catalog.source_item_type[x]
    write(io, !isempty(ids) ? 0x01 : type !== Nothing ? 0x02 : 0x00)
    isempty(ids) || encode(io, catalog_file, Vector{String}, ids)
    isempty(ids) && type !== Nothing && encode(io, catalog_file, Type, type)
    ## The lists have different types: `map` over the tuple compiles the code for each, in order.
    map(links -> encode(io, catalog_file, Vector{eltype(links.first)}, links[x]), (catalog.versions.links, catalog.parents, catalog.groups, catalog.group_calls))
    r = catalog.shared[x]
    write(io, r !== nothing)
    r === nothing || write(io, r.count, r.matching, r.hash, r.rep.index, r.conflicted, r.shared_on)
    write(io, catalog.stating[x].index)
    parents, memberships = catalog.parents[x], catalog.memberships[x]
    write(io, UInt32(count(((g, _),) -> g in parents, memberships)))
    for (g, n) in memberships
        g in parents && write(io, g.index, n)
    end
    encode(io, catalog_file, Vector{ItemKey}, catalog.subitems[x])
    return nothing
end

# TODO(typed keys): the changes of the table, and the keys of `catalog.lmdb`, are untyped.
encode_item(io::IO, catalog_file::CatalogFile, catalog::Catalog, x::Int32) = encode_item(io, catalog_file, catalog, IdKey(x))

# Any task can read an item, when it reads a page of the items (see `Saved`): it stores the cells
# with `store!`, and only in the columns of the items.
function decode_item!(io::IO, catalog_file::CatalogFile, catalog::Catalog, x::IdKey)::Nothing
    n = x.index
    decode_cells!(io, catalog_file, item_columns(catalog), x)
    kind = read(io, UInt8)
    kind == 0x01 && store!(catalog.source_ids, decode(io, catalog_file, Vector{String}), n)
    kind == 0x02 && store!(catalog.source_item_type, decode(io, catalog_file, Type), n)
    map(links -> decode_links!(io, catalog_file, links, n), (catalog.versions.links, catalog.parents, catalog.groups, catalog.group_calls))
    read(io, Bool) && store!(catalog.shared, SharedRoots(read(io, Int32), read(io, Int32), read(io, UInt64), ComputationKey(read(io, Int32)), read(io, Bool), read(io, Bool)), n)
    store!(catalog.stating, ItemKey(read(io, Int32)), n)
    counted = read(io, UInt32)
    counted == 0 || store!(catalog.memberships, Tuple{IdKey,Int32}[(IdKey(read(io, Int32)), read(io, Int32)) for _ in 1:counted], n)
    subitems = read(io, UInt32)
    subitems == 0 || store!(catalog.subitems, ItemKey[ItemKey(read(io, Int32)) for _ in 1:subitems], n)
    return nothing
end

# The keys that `links` holds for the key `n`. Most lists are short, and make no vector.
function decode_links!(io::IO, catalog_file::CatalogFile, links::Links{K,V}, n::Integer)::Nothing where {K,V}
    count = read(io, UInt32)
    count >= 1 && store!(links.first, decode(io, catalog_file, V), n)
    count >= 2 && store!(links.second, decode(io, catalog_file, V), n)
    count >= 3 && store!(links.more, V[decode(io, catalog_file, V) for _ in 3:count], n)
    return nothing
end

# The columns of the items that `catalog.lmdb` saves, which read their pages from it.
paged_item_columns(catalog::Catalog) = (item_columns(catalog)..., catalog.source_item_type, catalog.source_ids, columns(catalog.versions.links)...,
    columns(catalog.parents)..., columns(catalog.groups)..., columns(catalog.group_calls)..., catalog.shared, catalog.stating, catalog.memberships, catalog.subitems)

# A call (see `Computation`): its function, by the name that binds it, then its arguments and its
# settings, as `encode_value` writes them. The names keep their meaning whatever the numbers of the
# types in `catalog.lmdb`, so the selections keep it when the file is emptied. A function that no
# name binds, as a closure, throws.
function encode_call(io::IO, catalog_file::CatalogFile, value::Computation)::Nothing
    f = value.f
    place, name = parentmodule(f), nameof(f)
    (isdefined(place, name) && getglobal(place, name) === f) || error("no name binds $f")
    encode(io, catalog_file, String, join([string.(fullname(place))...; string(name)], "."))
    encode_value(io, catalog_file, value.args)
    encode_value(io, catalog_file, value.settings)
    return nothing
end

function decode_call(io::IO, catalog_file::CatalogFile)::Computation
    names = Symbol.(split(decode(io, catalog_file, String), "."))
    top = names[1] === :Main ? Main : only(filter(m -> nameof(m) === names[1], Base.loaded_modules_array()))
    f = foldl(getglobal, names[2:end]; init=top)
    return Computation(f, decode_value(io, catalog_file), decode_value(io, catalog_file))
end

# The values that `encode_form` writes as they are: numbers, text, symbols, `nothing` and `missing`.
const PlainValue = Union{Nothing,Missing,Bool,Base.BitInteger,Base.IEEEFloat,String,Symbol}

# A value of any type, with the name of its type (see `DataBrowserCache._type_name`), so that the
# next session builds a value of the same type, such as `3:5`, `Base.OneTo(4)`, `CartesianIndices`
# or an index type of an extension:
#
# - a plain value as `encode_form` writes it, a symbol as its text;
# - an `Array` or a `BitArray` as its size, then its elements;
# - a tuple, a named tuple or a struct as its fields, each written as a value;
# - a dictionary as its keys and values.
#
# `decode_value` builds a struct with the constructor that takes its fields in order, which Julia
# defines for every struct; a struct without one cannot be read.
# TODO: a struct whose inner constructors replace that constructor, such as `LinRange`.
function encode_value(io::IO, catalog_file::CatalogFile, x)::Nothing
    T = typeof(x)
    encode(io, catalog_file, String, DataBrowserCache._type_name(T))
    if x isa PlainValue
        encode_form(io, x isa Symbol ? String(x) : x)
    elseif x isa Union{Array,BitArray}
        encode_form(io, collect(size(x)))
        ## The elements of a plain type need no type of their own.
        eltype(x) <: PlainValue && isconcretetype(eltype(x)) ? encode_form(io, eltype(x) === Symbol ? String.(vec(x)) : vec(x)) :
            foreach(element -> encode_value(io, catalog_file, element), x)
    elseif x isa AbstractDict
        write(io, UInt32(length(x)))
        foreach(((key, element),) -> (encode_value(io, catalog_file, key); encode_value(io, catalog_file, element)), x)
    else
        write(io, UInt32(fieldcount(T)))
        foreach(i -> encode_value(io, catalog_file, getfield(x, i)), 1:fieldcount(T))
    end
    return nothing
end

function decode_value(io::IO, catalog_file::CatalogFile)
    T = DataBrowserCache._named_type(decode(io, catalog_file, String))
    T === nothing && error("the catalog names a type that is not defined")
    if T <: PlainValue
        form = decode_form(io)
        return T === Symbol ? Symbol(form) : convert(T, form)
    elseif T <: Union{Array,BitArray}
        value = T(undef, Int.(decode_form(io))...)
        if eltype(T) <: PlainValue && isconcretetype(eltype(T))
            copyto!(value, map(element -> eltype(T) === Symbol ? Symbol(element) : convert(eltype(T), element), decode_form(io)))
        else
            foreach(i -> value[i] = decode_value(io, catalog_file), eachindex(value))
        end
        return value
    elseif T <: AbstractDict
        return T(decode_value(io, catalog_file) => decode_value(io, catalog_file) for _ in 1:read(io, UInt32))
    end
    fields = Any[decode_value(io, catalog_file) for _ in 1:read(io, UInt32)]
    T <: Union{Tuple,NamedTuple} && return T(Tuple(fields))
    return Base.issingletontype(T) ? T.instance : T(fields...)
end

# A computation: its cells, and whether the value that it takes is `eager`, so that the computation
# is wanted without reading the values. A value that changes whether it is eager makes its calls
# stale, which writes them again.
function encode_computation(io::IO, catalog_file::CatalogFile, catalog::Catalog, c::ComputationKey)::Nothing
    encode_cells(io, catalog_file, computation_columns(catalog), c)
    write(io, catalog.value_eager[catalog.argument[c]])
    return nothing
end

# TODO(typed keys): the changes of the table, and the keys of `catalog.lmdb`, are untyped.
encode_computation(io::IO, catalog_file::CatalogFile, catalog::Catalog, c::Int32) = encode_computation(io, catalog_file, catalog, ComputationKey(c))

# Any task can read a computation, when it reads a page of the computations (see `Saved`). A read,
# and a call of `process` that takes an `eager` value, have their want from the start (see `want!`).
function decode_computation!(io::IO, catalog_file::CatalogFile, catalog::Catalog, c::ComputationKey)::Nothing
    decode_cells!(io, catalog_file, computation_columns(catalog), c)
    eager, kind = read(io, Bool), catalog.kind[c]
    p = catalog.state[c] == REMOVED ? 0x00 : kind == READ ? 0x02 : eager && kind in (PROCESS, GROUP, MEMBER) ? 0x01 : 0x00
    store!(catalog.want, p, c.index)
    store!(catalog.priority, p, c.index)
    return nothing
end

# The columns of the computations that read their pages from `catalog.lmdb`.
paged_computation_columns(catalog::Catalog) = (computation_columns(catalog)..., catalog.want, catalog.priority)

# The note of a computation: the ids in conflict that it gives, its error, and, for a computation
# given to `evaluate`, its call (see `encode_call`). When the call cannot be saved, as with a
# closure, its bytes are empty, and opening removes the computation. The call of a computation
# assigned to an item is in the selections. Gives whether the computation has any of them.
function encode_note(io::IO, catalog_file::CatalogFile, catalog::Catalog, c::ComputationKey)::Bool
    conflicts, failure = get(catalog.conflicts, c, nothing), get(catalog.errors, c, nothing)
    value = catalog.kind[c] == EVALUATE ? get(catalog.computation, c, nothing) : nothing
    conflicts === nothing && failure === nothing && value === nothing && return false
    encode(io, catalog_file, Vector{IdKey}, something(conflicts, IdKey[]))
    write(io, failure !== nothing)
    failure === nothing || (encode(io, catalog_file, String, first(failure)); encode(io, catalog_file, String, last(failure)))
    ## The call goes after room for its length, which is written once the call is: a call that
    ## cannot be encoded takes no bytes.
    length_at = room!(io, sizeof(UInt32))
    saved = value === nothing ? 0 : try
        start = position(io)
        encode_call(io, catalog_file, value)
        position(io) - start
    catch
        seek_byte!(io, length_at + sizeof(UInt32))
        0
    end
    store_at!(io, length_at, UInt32(saved))
    return true
end

function decode_note!(io::IO, catalog_file::CatalogFile, catalog::Catalog, c::ComputationKey)::Nothing
    conflicts = decode(io, catalog_file, Vector{IdKey})
    isempty(conflicts) || (catalog.conflicts[c] = conflicts)
    read(io, Bool) && (catalog.errors = Base.PersistentDict(catalog.errors, c => decode(io, catalog_file, String) => decode(io, catalog_file, String)))
    saved = read(io, read(io, UInt32))
    ## A function, arguments or settings that this session cannot find leave the computation out.
    value = isempty(saved) ? nothing : try
        decode_call(IOBuffer(saved), catalog_file)
    catch
        nothing
    end
    value === nothing || ((catalog.computation[c], catalog.evaluated[value]) = (value, c))
    return nothing
end

# A value: the memberships that it states, and its hash. Its label and its metadata are in
# `catalog.duckdb`.
function encode_value(io::IO, catalog_file::CatalogFile, catalog::Catalog, v::ItemKey)::Nothing
    encode_cells(io, catalog_file, value_columns(catalog), v)
    stated = something(catalog.stated[v], ())
    write(io, UInt32(length(stated)))
    foreach(((m, g),) -> write(io, m.index, g.index), stated)
    write(io, catalog.value_hash[v])
    return nothing
end

# TODO(typed keys): the changes of the table, and the keys of `catalog.lmdb`, are untyped.
encode_value(io::IO, catalog_file::CatalogFile, catalog::Catalog, v::Int32) = encode_value(io, catalog_file, catalog, ItemKey(v))

# Any task can read a value, when it reads a page of the values (see `Saved`): it stores the cells
# with `store!`.
function decode_value!(io::IO, catalog_file::CatalogFile, catalog::Catalog, v::ItemKey)::Nothing
    decode_cells!(io, catalog_file, value_columns(catalog), v)
    n = read(io, UInt32)
    n == 0 || store!(catalog.stated, Tuple{IdKey,IdKey}[(IdKey(read(io, Int32)), IdKey(read(io, Int32))) for _ in 1:n], v.index)
    store!(catalog.value_hash, read(io, UInt64), v.index)
    return nothing
end

# The columns of the values that `catalog.lmdb` saves, which read their pages from it.
paged_value_columns(catalog::Catalog) = (value_columns(catalog)..., catalog.stated, catalog.value_hash)

encode_edge(io::IO, catalog_file::CatalogFile, catalog::Catalog, e::Int32) = encode_cells(io, catalog_file, edge_columns(catalog), e)
decode_edge!(io::IO, catalog_file::CatalogFile, catalog::Catalog, e::Int32) = decode_cells!(io, catalog_file, edge_columns(catalog), e)

# The key of a pair of keys, which LMDB orders by the first, then by the second: the entries of
# one group, or one group process, are next to each other.
pair_key((a, b)::Tuple{Key,Key}) = UInt64(a.index) << 32 | UInt64(b.index)
pair(::Type{A}, ::Type{B}, key::UInt64) where {A<:Key,B<:Key} = (A(Int32(key >> 32)), B(Int32(key & 0xffffffff)))

# A member of a group holds nothing; an item that a group process takes holds the edge that the
# group process reads it by, the term of the revision of the group process, and the number of ids
# that lead to it. The pair of a group process and `NO_ID`, the first of its pairs, holds the type
# and the revision of the member values that it takes. Each gives whether the pair still holds.
function encode_member(io::IO, ::CatalogFile, catalog::Catalog, (g, m)::Tuple{IdKey,IdKey})::Bool
    return m in get(catalog.members, g, ())
end
function encode_taken(io::IO, catalog_file::CatalogFile, catalog::Catalog, (c, x)::Tuple{ComputationKey,IdKey})::Bool
    taken = get(catalog.group_members, c, nothing)
    taken === nothing && return false
    isnone(x) && (encode(io, catalog_file, Type, taken.T); write(io, taken.revision); return true)
    found = get(taken.versions, x, nothing)
    found === nothing && return false
    write(io, found.edge.index, found.term, found.paths)
    return true
end
function decode_member!(io::IO, ::CatalogFile, catalog::Catalog, (g, m)::Tuple{IdKey,IdKey})::Nothing
    push!(get!(Set{IdKey}, catalog.members.entries, g), m)
    return nothing
end
function decode_taken!(io::IO, catalog_file::CatalogFile, catalog::Catalog, (c, x)::Tuple{ComputationKey,IdKey})::Nothing
    entries = catalog.group_members.entries
    isnone(x) ? (entries[c] = GroupCallMembers(decode(io, catalog_file, Type), Dict(), read(io, UInt64))) :
        (entries[c].versions[x] = (edge=EdgeKey(read(io, Int32)), term=read(io, UInt64), paths=read(io, Int32)))
    return nothing
end

# What the catalog keeps for all its tables: the highest key and the free keys of the computations,
# the edges and the values; the count of items with a version; the types of values by their type
# numbers; the code revision of each read and process by its code key; the revision of what the
# methods of `process` say about each type of value now; and the counts of the computations in each
# state, so that opening counts none.
function encode_counts(io::IO, catalog_file::CatalogFile, catalog::Catalog)::Nothing
    write(io, catalog.computations, catalog.edges, catalog.values, Int64(catalog.versions.items_count), Int32(length(catalog.ids)))
    foreach(free -> encode(io, catalog_file, typeof(free), free), (catalog.free_computations, catalog.free_edges, catalog.free_values))
    types = sort!(collect(catalog.type_numbers); by=last)
    encode(io, catalog_file, Vector{Type}, first.(types))
    write(io, Int32(length(catalog.code_revisions)))
    for ((kind, T, source), revision) in catalog.code_revisions
        write(io, kind, T, source, revision)
    end
    write(io, Int32(length(catalog.process_methods)))
    foreach(found -> write(io, method_revision(found)), catalog.process_methods)
    foreach(n -> write(io, Int64(n)), catalog.counts)
    write(io, Int32(length(catalog.type_counts)))
    foreach(found -> foreach(n -> write(io, Int64(n)), Iterators.flatten((found.reads, found.processes))), catalog.type_counts)
    write(io, Int32(length(catalog.unfinished)))
    foreach(n -> write(io, n), catalog.unfinished)
    write(io, Int32(length(catalog.metadata_signatures)))
    for (signature, n) in zip(catalog.metadata_signatures, catalog.signature_counts)
        write(io, Int64(n))
        encode(io, catalog_file, Vector{String}, String.(first.(signature)))
        encode(io, catalog_file, Vector{Type}, last.(signature))
    end
    encode(io, catalog_file, Vector{String}, String.(collect(keys(catalog.column_types))))
    encode(io, catalog_file, Vector{Type}, collect(values(catalog.column_types)))
    return nothing
end

function decode_counts!(io::IO, catalog_file::CatalogFile, catalog::Catalog)::Nothing
    catalog.computations, catalog.edges, catalog.values = read(io, Int32), read(io, Int32), read(io, Int32)
    catalog.versions.items_count = read(io, Int64)
    ## The entries of each table come from `catalog.lmdb` page by page (see `load_catalog`), and
    ## their number first.
    ids = read(io, Int32)
    foreach(column -> @atomic(column.length = ids), paged_item_columns(catalog))
    foreach(column -> @atomic(column.length = catalog.computations), paged_computation_columns(catalog))
    foreach(column -> @atomic(column.length = catalog.edges), edge_columns(catalog))
    foreach(free -> append!(free, decode(io, catalog_file, typeof(free))), (catalog.free_computations, catalog.free_edges, catalog.free_values))
    empty!(catalog.type_numbers)
    for (n, T) in enumerate(decode(io, catalog_file, Vector{Type}))
        catalog.type_numbers[T] = Int32(n)
    end
    for _ in 1:read(io, Int32)
        key = (read(io, UInt8), read(io, Int32), read(io, Int32))
        catalog.code_revisions[key] = read(io, UInt64)
    end
    append!(catalog.method_revisions, (read(io, UInt64) for _ in 1:read(io, Int32)))
    foreach(n -> catalog.counts[n] = read(io, Int64), eachindex(catalog.counts))
    for t in 1:read(io, Int32), counts in (type_counts!(catalog, t).reads, type_counts!(catalog, t).processes)
        foreach(n -> counts[n] = read(io, Int64), eachindex(counts))
    end
    append!(catalog.unfinished, (read(io, Int32) for _ in 1:read(io, Int32)))
    for _ in 1:read(io, Int32)
        n = read(io, Int64)
        names, types = decode(io, catalog_file, Vector{String}), decode(io, catalog_file, Vector{Type})
        count_signature!(catalog, signature_number!(catalog, Pair{Symbol,Type}[Symbol(a) => b for (a, b) in zip(names, types)]), n)
    end
    empty!(catalog.changed_names)
    names = decode(io, catalog_file, Vector{String})
    foreach((name, T) -> catalog.column_types[Symbol(name)] = T, names, decode(io, catalog_file, Vector{Type}))
    foreach(column -> @atomic(column.length = catalog.values), paged_value_columns(catalog))
    return nothing
end

# ## Writing

# The batch of the entries that the bookkeeper wrote since the last batch, which it encodes while
# the tables do not change, in the memory of the last batch. Encoding names new types in the batch.
function take_batch!(catalog_file::CatalogFile, catalog::Catalog)::Batch
    batch, written = catalog_file.batch, catalog.written
    io = batch.bytes
    seek_byte!(io, 0)
    seek_byte!(batch.counts, 0)
    empty!(batch.types)
    ## `map` over the tuples, so that the loop over the keys knows the function that encodes them.
    tables = ((written.items, encode_item), (written.computations, encode_computation),
        (written.edges, encode_edge), (written.values, encode_value))
    ## The owner and the fingerprint of each item go to `listed` too.
    empty!(batch.listed)
    foreach(x -> push!(batch.listed, (Int32(x), catalog.owner[IdKey(x)].index, catalog.fingerprint[IdKey(x)])), written.items.keys)
    map(tables, batch.entries) do (changes, encode_entry), entries
        empty!(entries)
        for key in changes.keys
            encode_entry(io, catalog_file, catalog, key)
            push!(entries, (key, position(io)))
        end
        empty!(changes)
    end
    map(((written.members, encode_member), (written.taken, encode_taken)), batch.pairs) do (changes, encode_pair), entries
        empty!(entries)
        for p in changes
            push!(entries, (pair_key(p), encode_pair(io, catalog_file, catalog, p) ? position(io) : -1))
        end
        empty!(changes)
    end
    empty!(batch.notes)
    foreach(c -> push!(batch.notes, (c.index, encode_note(io, catalog_file, catalog, c) ? position(io) : -1)), written.notes)
    empty!(written.notes)
    ## Each pair of a code key and a computation joins its list, or leaves it.
    empty!(batch.coded)
    for (key, c) in written.coded
        push!(batch.coded, (key, c, key in code_lists(catalog, c)))
    end
    empty!(written.coded)
    ## The selection of each item whose assigned computation changed, or -1 when it has none now.
    empty!(batch.selections)
    for n in written.selections
        c, start = assigned(catalog, n), position(io)
        stop = c == NO_COMPUTATION || !haskey(catalog.computation, c) ? -1 : try
            write(io, SELECTIONS_VERSION)
            encode_call(io, catalog_file, catalog.computation[c])
            position(io)
        catch error
            @warn "A selection cannot be saved: the next session does not have it" id=catalog.ids[n] exception=error maxlog=1
            seek_byte!(io, start)
            -1
        end
        push!(batch.selections, (catalog.ids[n], stop))
    end
    empty!(written.selections)
    append!(empty!(batch.sources), written.sources)
    empty!(written.sources)
    empty!(batch.ids)
    foreach(x -> push!(batch.ids, (catalog.ids[x], x.index)), catalog.ids.added)
    empty!(catalog.ids.added)
    encode_counts(batch.counts, catalog_file, catalog)
    return batch
end

# The entry of `listed` in `catalog.lmdb`: the key of the owner of an item in the high 64 bits, and
# the fingerprint of its source item in the low 64 bits.
listed_entry(owner::Int32, fingerprint::UInt64)::UInt128 = UInt128(reinterpret(UInt32, owner)) << 64 | fingerprint

# The batch of the changes since the last one, with what opening needs to bring `catalog.duckdb` up to
# date after a session that ended in any way (see `item_table`).
function take_batch!(workspace::Workspace, catalog_file::CatalogFile)::Batch
    items = workspace.item_table
    ## Before the entries: what a transaction of `catalog.duckdb` read, the batch then has.
    catalog_file.taken_generation = @atomic items.saved
    batch = take_batch!(catalog_file, workspace.catalog)
    empty!(batch.shown)
    empty!(batch.unwritten)
    filter!(catalog_file.logged) do (n, generation)
        shown = generation <= catalog_file.taken_generation
        shown && push!(batch.shown, n)
        return !shown
    end
    union!(catalog_file.changed, workspace.changed, workspace.selected_parts)
    if !isempty(catalog_file.changed)
        ## The next publish gives `catalog.duckdb` the items that changed since the last one.
        generation = items.base + (@atomic items.version).generation + !isempty(workspace.changed)
        push!(catalog_file.logged, (catalog_file.log_number += UInt32(1)) => generation)
        push!(batch.unwritten, generation)
        append!(batch.unwritten, (Int(x.index) for x in catalog_file.changed))
        empty!(catalog_file.changed)
    end
    return batch
end

# Whether the bookkeeper wrote an entry since the last batch.
has_changes(catalog::Catalog) = !all(isempty, catalog.written) || !isempty(catalog.ids.added)

# Commit the entries of `batch` in one transaction.
function write_batch!(catalog_file::CatalogFile, batch::Batch)::Nothing
    ## One key and one value for every entry, so that writing an entry allocates nothing.
    entry, pair, value = Ref(UInt32(0)), Ref(UInt64(0)), Ref(LMDB.MDBValue())
    key32, listed, zero = Ref(Int32(0)), Ref(UInt128(0)), Ref(0x00)
    bytes, joined = batch.bytes, batch.joined
    @lock WRITE_LOCK transaction(catalog_file.env) do txn
        LMDB.delete!(txn, catalog_file.info, "closed")
        GC.@preserve batch begin
            start = 0
            for (db, entries) in zip((catalog_file.items, catalog_file.computations, catalog_file.edges, catalog_file.values), batch.entries)
                for (key, stop) in entries
                    entry[], value[] = UInt32(key), bytes_value(bytes, start, stop, joined)
                    LMDB.put!(txn, db, entry, value)
                    start = stop
                end
            end
            for (db, entries) in zip((catalog_file.members, catalog_file.taken), batch.pairs)
                for (key, stop) in entries
                    pair[] = key
                    stop < 0 && (LMDB.delete!(txn, db, pair); continue)
                    value[] = bytes_value(bytes, start, stop, joined)
                    LMDB.put!(txn, db, pair, value)
                    start = stop
                end
            end
            for (key, stop) in batch.notes
                entry[] = UInt32(key)
                stop < 0 && (LMDB.delete!(txn, catalog_file.notes, entry); continue)
                value[] = bytes_value(bytes, start, stop, joined)
                LMDB.put!(txn, catalog_file.notes, entry, value)
                start = stop
            end
            for (x, stop) in batch.selections
                stop < 0 && (LMDB.delete!(txn, catalog_file.selections, x); continue)
                value[] = bytes_value(bytes, start, stop, joined)
                LMDB.put!(txn, catalog_file.selections, x, value)
                start = stop
            end
            foreach(sources -> LMDB.put!(txn, catalog_file.info, "sources", sources), batch.sources)
            for (x, n) in batch.ids
                key32[] = n
                LMDB.put!(txn, catalog_file.ids, x, key32)
            end
            for (x, owner, fingerprint) in batch.listed
                entry[], listed[] = UInt32(x), listed_entry(owner, fingerprint)
                LMDB.put!(txn, catalog_file.listed, entry, listed)
            end
            bytes = Vector{UInt8}(undef, 13)
            for (key, c, joins) in batch.coded
                code_list_key!(bytes, key, c)
                joins ? LMDB.put!(txn, catalog_file.coded, bytes, zero) : LMDB.delete!(txn, catalog_file.coded, bytes)
            end
            value[] = bytes_value(batch.counts, 0, batch.counts.size, joined)
            LMDB.put!(txn, catalog_file.info, "counts", value)
        end
        LMDB.put!(txn, catalog_file.info, "generation", Ref(catalog_file.taken_generation))
        foreach(n -> LMDB.delete!(txn, catalog_file.unwritten, Ref(n)), batch.shown)
        isempty(batch.unwritten) || LMDB.put!(txn, catalog_file.unwritten, Ref(catalog_file.log_number), batch.unwritten)
        foreach(((n, name),) -> LMDB.put!(txn, catalog_file.types, Ref(n), name), batch.types)
    end
    @atomic catalog_file.generation = catalog_file.taken_generation
    return nothing
end

# Give back the memory of the lists of changes that are empty, and of the chunks of the batch of the
# catalog past its first `LARGE_BATCH_BYTES`, unless the batch still has to be written. The bookkeeper calls this before it
# sleeps: while work runs, the next batch is likely as large, and keeping the memory avoids growing
# it again; after the first opening of many items, the batches are usually small.
function release_memory!(workspace::Workspace)::Nothing
    ## A list that is already small stays as it is.
    foreach(changes -> isempty(changes) && sizehint!(changes isa Changes ? changes.keys : changes, 0), workspace.catalog.written)
    catalog_file = workspace.catalog_file
    (catalog_file === nothing || (@atomic catalog_file.writing) || (@atomic catalog_file.failed)) && return nothing
    batch = catalog_file.batch
    if chunk_end(batch.bytes, length(batch.bytes.chunks)) > LARGE_BATCH_BYTES
        release!(batch.bytes, LARGE_BATCH_BYTES)
        sizehint!(empty!(batch.joined), 0)
        foreach(entries -> sizehint!(empty!(entries), 0), (batch.entries..., batch.pairs..., batch.ids))
    end
    return nothing
end

const LARGE_BATCH_BYTES = 16 * 2^20

"""
    save_changes!(workspace)

Hand the entries that the bookkeeper wrote since the last batch to a new writer task, unless one
runs, or work remains and the last batch is less than `WRITE_INTERVAL` seconds old: then a later
pass hands them, with those that came meanwhile. A failure to write leaves `catalog.lmdb` as its last
batch left it, with an error in the log. The writer then gets the same batch again after
`WRITE_INTERVAL` seconds, until a write succeeds.
"""
function save_changes!(workspace::Workspace)::Nothing
    catalog_file = workspace.catalog_file
    ## While work remains, a batch at most every `WRITE_INTERVAL` seconds: each commit waits for the
    ## disk, about 10 to 30 ms on macOS, and holds a thread that a worker could use meanwhile.
    working = workspace.running + length(workspace.catalog.queue) > 0
    (catalog_file === nothing || (@atomic catalog_file.writing)) && return nothing
    failed = @atomic catalog_file.failed
    (working || failed) && time() - catalog_file.taken_at < WRITE_INTERVAL && return nothing
    ## While work runs, each batch of new items changes most blocks of the orders.
    orders = (@atomic catalog_file.orders_changed) && (!working || time() - catalog_file.orders_saved_at > ORDERS_INTERVAL)
    ## Once the work ends, a last batch notes that `catalog.duckdb` shows every change.
    shown = !working && (@atomic catalog_file.generation) < @atomic workspace.item_table.saved
    (failed || orders || shown || has_changes(workspace.catalog)) || return nothing
    catalog_file.taken_at = time()
    ## TODO(catalog): a metadata value that the catalog cannot save stops the saving of the whole
    ## workspace; the catalog could leave out that value and describe it again at the next opening.
    started = time_ns()
    batch = try
        failed ? catalog_file.batch : take_batch!(workspace, catalog_file)
    catch error
        @error "The catalog of the workspace stops saving: the next session reads what it saved before" exception=(error, catch_backtrace())
        workspace.catalog_file = nothing
        return nothing
    end
    @atomic :monotonic workspace.timeline.counters.catalog += time_ns() - started
    @atomic catalog_file.writing = true
    Threads.@spawn try
        write_batch!(catalog_file, batch)
        orders && (catalog_file.orders_saved_at = time(); save_orders!(workspace, catalog_file))
        failed && @info "The catalog of the workspace is saved again"
        @atomic catalog_file.failed = false
    catch error
        ## The log gets one error, however many times the write fails again.
        failed || @error "The catalog of the workspace could not be saved: the workspace keeps the changes and tries again" exception=(error, catch_backtrace())
        @atomic catalog_file.failed = true
    finally
        @atomic catalog_file.writing = false
        wake_bookkeeper!(workspace)
    end
    return nothing
end

# Write the changes of the last moments, after the bookkeeper stopped, and close the catalog.
function close_catalog!(workspace::Workspace)::Nothing
    catalog_file = workspace.catalog_file
    catalog_file === nothing && return nothing
    workspace.catalog_file = nothing
    while @atomic catalog_file.writing
        sleep(0.001)
    end
    try
        ## `take_batch!` reuses the memory of the batch that a failed write left.
        (@atomic catalog_file.failed) && write_batch!(catalog_file, catalog_file.batch)
        write_batch!(catalog_file, take_batch!(workspace, catalog_file))
        @lock WRITE_LOCK transaction(txn -> LMDB.put!(txn, catalog_file.info, "closed", Ref(0x01)), catalog_file.env)
    catch error
        @error "The last changes of the catalog could not be saved: the next session computes the results again, and does not have the last selections" exception=(error, catch_backtrace())
    end
    ## A window that still reads the items after the file closes finds the defaults in the pages
    ## that no task read.
    catalog = workspace.catalog
    for saved in (catalog.ids.to_id.saved, catalog.idkey.saved, catalog.state.saved, catalog.edge_input.saved, catalog.members.saved, catalog.group_members.saved)
        saved === nothing || @lock saved.lock saved.read = nothing
    end
    @lock catalog.ids.lock catalog.ids.find = nothing
    @lock ENVIRONMENTS_LOCK begin
        path = LMDB.path(catalog_file.env)
        env, users = ENVIRONMENTS[path]
        users == 1 ? (delete!(ENVIRONMENTS, path); close(env)) : (ENVIRONMENTS[path] = (env, users - 1))
    end
    return nothing
end

# ## Opening

# The start of the names of the databases and of the lock of `project` in `catalog.lmdb`.
catalog_prefix(project::AbstractProject)::String = bytes2hex(sha1(project_name(project)))[1:16]

# Lock `project` in `folder` until the file that this function returns closes, or the process ends
# in any way. The operating system keeps the lock, so it holds for every process.
# TODO: Windows, with `LockFileEx`.
function lock_project(folder::AbstractString, project::AbstractProject)::IOStream
    file = open(joinpath(mkpath(joinpath(folder, CATALOG_FILENAME)), catalog_prefix(project) * ".lock"), "w")
    Sys.iswindows() && return file
    ## `LOCK_EX | LOCK_NB`: no other holder, and no wait for one.
    @ccall(flock(fd(file)::Cint, 6::Cint)::Cint) == 0 && return file
    failure = Libc.errno()
    close(file)
    failure == Libc.EAGAIN && error("The project '$(project_name(project))' of '$folder' is already open: close its workspace first, with `close_workspace!`")
    throw(SystemError("The project '$(project_name(project))' of '$folder' cannot be locked", failure))
end

# Open the catalog at `path` for `project`, with its databases, which a rebuild empties, all but the
# selections.
function open_catalog_file(path::AbstractString, project::AbstractProject; rebuild::Bool)::CatalogFile
    env = @lock ENVIRONMENTS_LOCK begin
        env, users = get(ENVIRONMENTS, path) do
            mkpath(path)
            ## A sync of the data at each commit keeps the file whole after a power loss, which
            ## can lose only the last batch (see the LMDB flag `MDB_NOMETASYNC`).
            (LMDB.Environment(path; mapsize=1 << 40, maxdbs=1024, flags=LMDB.MDB_NOMETASYNC | LMDB.MDB_NOTLS), 0)
        end
        ENVIRONMENTS[path] = (env, users + 1)
        env
    end
    prefix = catalog_prefix(project)
    dbs, closed, generation, logged = @lock WRITE_LOCK transaction(env) do txn
        integer = LMDB.MDB_CREATE | LMDB.MDB_INTEGERKEY
        dbs = [LMDB.Database(txn, "$prefix $name"; flags=name == "info" ? LMDB.MDB_CREATE : integer)
            for name in ("items", "computations", "edges", "values", "members", "taken", "types", "info")]
        info = last(dbs)
        version = LMDB.get(txn, info, "version", UInt32, UInt32(0))
        if rebuild || version != CATALOG_VERSION
            foreach(db -> LMDB.drop(txn, db), dbs)
            LMDB.put!(txn, info, "version", Ref(CATALOG_VERSION))
            LMDB.put!(txn, info, "project", project_name(project))
        end
        push!(dbs, LMDB.Database(txn, "$prefix selections"; flags=LMDB.MDB_CREATE))
        ## A rebuild empties the ids too, as their keys are those of the items.
        ids = LMDB.Database(txn, "$prefix ids"; flags=LMDB.MDB_CREATE)
        (rebuild || version != CATALOG_VERSION) && LMDB.drop(txn, ids)
        push!(dbs, ids)
        ## The lists of the code keys have keys of 13 bytes (see `code_list_key!`).
        coded = LMDB.Database(txn, "$prefix coded"; flags=LMDB.MDB_CREATE)
        (rebuild || version != CATALOG_VERSION) && LMDB.drop(txn, coded)
        push!(dbs, coded)
        listed = LMDB.Database(txn, "$prefix listed"; flags=integer)
        (rebuild || version != CATALOG_VERSION) && LMDB.drop(txn, listed)
        push!(dbs, listed)
        notes = LMDB.Database(txn, "$prefix notes"; flags=integer)
        (rebuild || version != CATALOG_VERSION) && LMDB.drop(txn, notes)
        push!(dbs, notes)
        for (name, flags) in (("orders", LMDB.MDB_CREATE), ("order_blocks", integer), ("unwritten", integer))
            db = LMDB.Database(txn, "$prefix $name"; flags)
            (rebuild || version != CATALOG_VERSION) && LMDB.drop(txn, db)
            push!(dbs, db)
        end
        closed = LMDB.get(txn, info, "closed", UInt8, 0x00) == 0x01
        logged = Pair{UInt32,Int}[]
        each_entry((n, io) -> push!(logged, UInt32(n) => read(io, Int)), txn, last(dbs))
        dbs, closed, LMDB.get(txn, info, "generation", Int, -1), logged
    end
    return CatalogFile(env, dbs..., closed, IdDict{Type,UInt32}(), Column{Type,UInt32}(Any), Batch(), false, false, 0.0, false, 0.0,
        generation, generation, Set{IdKey}(), logged, maximum(first, logged; init=UInt32(0)))
end

# Call `f(key, io)` for each entry of `db`, with its key of type `K`, a number or a `String`, where
# `io` reads its bytes; with `keys`, a range of numbers, only for the entries of these keys.
function each_entry(f, txn::LMDB.Transaction, db::LMDB.Database, ::Type{K}=UInt32; keys=nothing)::Nothing where {K}
    cursor = LMDB.Cursor(txn, db)
    start = Ref(keys === nothing ? UInt32(0) : K(first(keys)))
    try
        GC.@preserve start begin
            key, value = Ref(LMDB.MDB_val(Csize_t(sizeof(start[])), Base.unsafe_convert(Ptr{typeof(start[])}, start))), Ref(LMDB.MDBValue())
            op = keys === nothing ? LMDB.MDB_FIRST : LMDB.MDB_SET_RANGE
            while LMDB.unchecked_mdb_cursor_get(cursor, key, value, op) == 0
                found = K === String ? unsafe_string(Ptr{UInt8}(key[].mv_data), key[].mv_size) : unsafe_load(Ptr{K}(key[].mv_data))
                keys === nothing || found <= last(keys) || break
                f(K === UInt32 ? Int32(found) : found, Entry(value[]))
                op = LMDB.MDB_NEXT
            end
        end
    finally
        close(cursor)
    end
    return nothing
end

# The pages of a table with `n` entries in `db`, whose keys have the type `K`. Reading a page calls
# `decode!(key, io)` for each of its entries. Any task can read a page, while it holds the lock of
# the pages. The entries of a table of pairs go by the first key of the pair.
function saved_pages(decode!, catalog_file::CatalogFile, db::LMDB.Database, n::Integer, ::Type{K}=UInt32)::Saved where {K}
    return Saved(cld(n, PAGE), function (keys)
        K === UInt64 && (keys = UInt64(first(keys)) << 32:UInt64(last(keys)) << 32 | 0xffffffff)
        transaction(txn -> each_entry(decode!, txn, db, K; keys), catalog_file.env; flags=LMDB.MDB_RDONLY)
        return nothing
    end)
end

"""
    load_catalog(catalog_file, project) -> Catalog

The catalog that `catalog_file` saved, with each computation in its saved state and nothing asked
for. Its tables stay in the file until a task reads them, a page at a time (see [`Saved`](@ref)),
all but the notes and the pages with a missing or a stale computation. A new catalog when the file has none, or cannot be read, which then is emptied.
"""
function load_catalog(catalog_file::CatalogFile, project::AbstractProject)::Catalog
    fresh = fresh_catalog(project)
    catalog, noted = Catalog(), ComputationKey[]
    txn = @lock BEGIN_LOCK LMDB.Transaction(catalog_file.env; flags=LMDB.MDB_RDONLY)
    try
        counts = LMDB.get(txn, catalog_file.info, "counts", Vector{UInt8}, nothing)
        counts === nothing && return fresh
        each_entry(txn, catalog_file.types) do n, io
            T = DataBrowserCache._named_type(read(io, String))
            T === nothing && error("the catalog names a type that is not defined")
            n == length(catalog_file.numbered_types) + 1 || error("the catalog names no type $(length(catalog_file.numbered_types) + 1)")
            catalog_file.numbered_types[n] = T
            catalog_file.type_numbers[T] = UInt32(n)
        end
        decode_counts!(IOBuffer(counts), catalog_file, catalog)
        ## Each table stays in `catalog.lmdb` until a task reads it, a page at a time, and the key of
        ## each id until a task looks for it.
        items = saved_pages((x, io) -> decode_item!(io, catalog_file, catalog, IdKey(x)), catalog_file, catalog_file.items, length(catalog.ids))
        values_saved = saved_pages((v, io) -> decode_value!(io, catalog_file, catalog, ItemKey(v)), catalog_file, catalog_file.values, catalog.values)
        computations = saved_pages((c, io) -> decode_computation!(io, catalog_file, catalog, ComputationKey(c)), catalog_file, catalog_file.computations, catalog.computations)
        edges = saved_pages((e, io) -> decode_edge!(io, catalog_file, catalog, e), catalog_file, catalog_file.edges, catalog.edges)
        foreach(column -> column.saved = items, paged_item_columns(catalog))
        foreach(column -> column.saved = values_saved, paged_value_columns(catalog))
        foreach(column -> column.saved = computations, paged_computation_columns(catalog))
        foreach(column -> column.saved = edges, edge_columns(catalog))
        catalog.members.saved = saved_pages((key, io) -> decode_member!(io, catalog_file, catalog, pair(IdKey, IdKey, key)),
            catalog_file, catalog_file.members, length(catalog.ids), UInt64)
        catalog.group_members.saved = saved_pages((key, io) -> decode_taken!(io, catalog_file, catalog, pair(ComputationKey, IdKey, key)),
            catalog_file, catalog_file.taken, catalog.computations, UInt64)
        catalog.ids.find = x -> transaction(txn -> IdKey(LMDB.get(txn, catalog_file.ids, String(x), Int32, Int32(0))),
            catalog_file.env; flags=LMDB.MDB_RDONLY)
        each_entry((c, io) -> (push!(noted, ComputationKey(c)); decode_note!(io, catalog_file, catalog, ComputationKey(c))), txn, catalog_file.notes)
    catch error
        @warn "The catalog of the workspace could not be read: everything is computed again" exception=error
        LMDB.abort(txn)
        empty_catalog_file!(catalog_file)
        return fresh
    end
    LMDB.abort(txn)
    ## What opening wrote is in the catalog already.
    foreach(empty!, catalog.written)
    push!(catalog.process_methods, ProcessMethods(project, NoResult))
    for T in sort!(collect(keys(catalog.type_numbers)); by=T -> catalog.type_numbers[T])[2:end]
        push!(catalog.process_methods, ProcessMethods(project, T))
    end
    ## Each computation keeps the state that the catalog saved: a current result stays current until
    ## something shows that it changed, as a new fingerprint of its source item or new code (see
    ## `confirm_code!`). A computation that failed before it could compute its revision runs again,
    ## and the computations given to `evaluate` that were not read leave.
    for c in noted
        state = catalog.state[c]
        if catalog.kind[c] == EVALUATE && state != REMOVED && !haskey(catalog.computation, c)
            count_state!(catalog, c, state, -1)
            catalog.state[c] = REMOVED
            push!(catalog.written.notes, c)
            push!(catalog.written.coded, ((EVALUATE, Int32(0), Int32(0)), c))
            foreach(e -> remove_edge!(catalog, e), input_edges(catalog, c))
            foreach(e -> remove_edge!(catalog, e), reader_edges(catalog, c))
        elseif state == ERRORED && catalog.revision[c] == 0
            count_state!(catalog, c, ERRORED, -1)
            count_state!(catalog, c, STALE, 1)
            catalog.state[c] = STALE
            push!(catalog.written.coded, (FAILED_LIST, c))
        end
    end
    ## Each computation waits for its inputs that are missing or stale; one that waits for none is
    ## decided at the first pass. A group process waits for no member version: none has a priority yet.
    unfinished = filter!(c -> catalog.state[c] in (MISSING, STALE), collect(ComputationKey, unfinished_keys(catalog)))
    for c in unfinished
        catalog.changed[c] = true
        catalog.kind[c] != READ && catalog.want[c] > 0 && push!(catalog.eager, c)
        for e in reader_edges(catalog, c)
            catalog.weak[e] && continue
            catalog.pending[e] = true
            catalog.waiting[catalog.edge_reader[e]] += Int32(1)
        end
    end
    append!(catalog.ready, Iterators.filter(c -> catalog.waiting[c] == 0, unfinished))
    return catalog
end

# An empty catalog for `project`. Its first type is that of a version without a result.
function fresh_catalog(project::AbstractProject)::Catalog
    catalog = Catalog()
    push!(catalog.process_methods, ProcessMethods(project, NoResult))
    return catalog
end

"""
    restore_selections!(workspace)

Assign each computation that the selections of `catalog.lmdb` keep to its item again, while the
workspace opens: a computation that the catalog kept with its item finds it again, unless the call
changed. A selection that cannot be read, or assigned, is dropped with a warning, and an assigned
computation without a selection leaves with its item.
"""
function restore_selections!(workspace::Workspace)::Nothing
    catalog_file, catalog = workspace.catalog_file, workspace.catalog
    found, dropped = Pair{String,Computation}[], String[]
    transaction(catalog_file.env; flags=LMDB.MDB_RDONLY) do txn
        each_entry(txn, catalog_file.selections, String) do x, io
            try
                read(io, UInt32) == SELECTIONS_VERSION || error("the selection was saved by another version of DataBrowser")
                push!(found, x => decode_call(io, catalog_file))
            catch error
                @warn "A selection cannot be read: it is dropped" id=x exception=error
                push!(dropped, x)
            end
        end
    end
    for (x, value) in found
        try
            assign!(workspace, x, value)
        catch error
            @warn "A selection cannot be assigned to its item: it is dropped" id=x exception=error
            push!(dropped, x)
        end
    end
    foreach(x -> push!(catalog.written.selections, get!(catalog.ids, x)), dropped)
    for c in coded_computations(catalog_file, (ASSIGNED, Int32(0), Int32(0)))
        catalog.kind[c] == ASSIGNED && catalog.state[c] != REMOVED && !haskey(catalog.computation, c) && delete_pipeline_tree!(workspace, c)
    end
    return nothing
end

# The id keys of the sources that `catalog_file` saved last: the sources of the last session, and
# each source that left whose items that session did not finish removing (see `finish_opening!`).
function saved_sources(catalog_file::CatalogFile)::Vector{Int32}
    saved = @lock WRITE_LOCK transaction(catalog_file.env) do txn
        LMDB.get(txn, catalog_file.info, "sources", Vector{UInt8}, nothing)
    end
    ## A catalog that saved no sources may hold the items of any source.
    saved === nothing && return Int32[-1]
    text = String(saved)
    return isempty(text) ? Int32[] : parse.(Int32, split(text, ','))
end

# Write in the 13 bytes `key` the key in `coded` of the computation `c` in the list of the code key:
# the code key, 9 bytes, then `c`, so that the computations of one code key follow each other.
function code_list_key!(key::Vector{UInt8}, (kind, T, source)::Tuple{UInt8,Int32,Int32}, c::ComputationKey)::Vector{UInt8}
    key[1] = kind
    foreach(((at, n),) -> GC.@preserve(key, unsafe_store!(Ptr{Int32}(pointer(key, at)), n)), ((2, T), (6, source), (10, c.index)))
    return key
end

"""
    coded_computations([keep,] catalog_file, key; first=false) -> Vector{ComputationKey}

Internal. The computations that the list of the code key `key` held in `catalog.lmdb` at its last
batch (see `code_lists`), those for which `keep(c)` holds; with `first`, only the first one.
"""
coded_computations(catalog_file::CatalogFile, key::Tuple{UInt8,Int32,Int32}) = coded_computations(Returns(true), catalog_file, key)
function coded_computations(keep, catalog_file::CatalogFile, key::Tuple{UInt8,Int32,Int32}; first::Bool=false)::Vector{ComputationKey}
    found = ComputationKey[]
    prefix = code_list_key!(Vector{UInt8}(undef, 13), key, ComputationKey(0))
    transaction(catalog_file.env; flags=LMDB.MDB_RDONLY) do txn
        cursor = LMDB.Cursor(txn, catalog_file.coded)
        try
            GC.@preserve prefix begin
                at, value = Ref(LMDB.MDB_val(Csize_t(9), pointer(prefix))), Ref(LMDB.MDBValue())
                op = LMDB.MDB_SET_RANGE
                while LMDB.unchecked_mdb_cursor_get(cursor, at, value, op) == 0
                    bytes = Ptr{UInt8}(at[].mv_data)
                    (at[].mv_size == 13 && all(i -> unsafe_load(bytes, i) == prefix[i], 1:9)) || break
                    c = ComputationKey(unsafe_load(Ptr{Int32}(bytes + 9)))
                    keep(c) && push!(found, c)
                    first && !isempty(found) && break
                    op = LMDB.MDB_NEXT
                end
            end
        finally
            close(cursor)
        end
    end
    return found
end

# Remove every entry of `catalog` but its selections, which keeps its version.
function empty_catalog_file!(catalog_file::CatalogFile)::Nothing
    @lock WRITE_LOCK transaction(catalog_file.env) do txn
        foreach(db -> LMDB.drop(txn, db), (catalog_file.items, catalog_file.computations, catalog_file.edges, catalog_file.values, catalog_file.members, catalog_file.taken, catalog_file.types, catalog_file.ids, catalog_file.coded, catalog_file.listed, catalog_file.notes, catalog_file.orders, catalog_file.order_blocks, catalog_file.unwritten))
        foreach(name -> LMDB.delete!(txn, catalog_file.info, name), ("counts", "tables", "generation"))
        LMDB.delete!(txn, catalog_file.info, "sources")
    end
    empty!(catalog_file.type_numbers)
    catalog_file.numbered_types = Column{Type,UInt32}(Any)
    @atomic catalog_file.generation = -1
    return nothing
end

# ## Queries
#
# Everything that the user sees of the items, and queries over every item, come from a second file,
# `catalog.duckdb`, next to `catalog.lmdb`: a DuckDB database with a row for each item whose latest
# value has a result, with the label and the metadata of that value, and tables of the states of the items, of the members of
# each group, of the inputs of each item and of the tags (see `ItemDatabase`). The catalog keeps no
# labels and no metadata: the bookkeeper hands those of each value that a worker described to the
# task `write_items!` (see `hand_rows!`), which writes them once. DuckDB answers a query over every
# item in milliseconds, while it reads one entry by its key about a thousand times slower than
# LMDB. On a synthetic catalog, with 4 threads for Julia and 4 for DuckDB:
#
# ```text
#                                                 73,000 items    1,000,000 items
#   read one computation, LMDB                    1.3–1.5 µs      2.0–2.2 µs
#   read one item with all its metadata, DuckDB   0.6 ms          0.9 ms
#   count the items by type and state, DuckDB     0.3–0.5 ms      1.5–1.7 ms
# ```
#
# `write_items!` also writes the states of the items that each publish changed, as the
# version of the table published last gives them, in one transaction, while queries read the last
# commit, with the groups and the inputs of an item only when they changed; and the tags, each time
# they change. `tags.txt` keeps the tags, and the table is a copy.
#
# Two tasks write the two files, so after a session that ended in any way, such as a killed Julia,
# either file can have changes that the other lacks. Each file therefore lists the items of its last
# transactions, and opening writes the states of those items to `catalog.duckdb` again, from
# `catalog.lmdb`. A value whose label and metadata never reached `catalog.duckdb` becomes stale,
# and its computation describes it again, before the workspace counts as idle; so does the value
# of an item that falls back to an older value, as when a code change removes a `process` method,
# since only the latest value of each item keeps its row:
#
# ```text
#     catalog.lmdb     batch 7: a1, a2    batch 8: a3       ✗ killed
#     catalog.duckdb   a1, a2             a4                ✗
#                                         ──────────────▶ opening writes the states of a3 and a4
#                                                         again; a3 is described again
# ```
#
# Each transaction of `catalog.duckdb` has a number, its *generation*, which grows from session to
# session (see `base` of `Items`). `catalog.duckdb` has the generation of its last one, and
# in `recent`, the items of each. `catalog.lmdb` has the last generation whose changes it has, and in
# `unwritten`, the items of each batch, with the generation from which `catalog.duckdb` shows them.
# The two files belong together when they have the same random *stamp*; otherwise, as when the
# user deleted one of them, opening writes every item, and every value is described again.

const QUERY_FILENAME = "catalog.duckdb"

# The tables of the items for queries, in `catalog.duckdb`, or in memory when
# another process holds the file, under the schema `project <name>`. The generations of this session start at `base`.
function item_table(folder::AbstractString, project::AbstractProject, catalog_file::CatalogFile, base::Int)::ItemDatabase
    schema = "project $(project_name(project))"
    stamp = transaction(txn -> LMDB.get(txn, catalog_file.info, "tables", UInt64, UInt64(0)), catalog_file.env; flags=LMDB.MDB_RDONLY)
    try
        table = ItemDatabase(joinpath(folder, QUERY_FILENAME), schema, stamp, base)
        table.kept || @lock WRITE_LOCK transaction(txn -> LMDB.put!(txn, catalog_file.info, "tables", Ref(table.stamp)), catalog_file.env)
        return table
    catch error
        @warn "The workspace cannot write $QUERY_FILENAME, and queries read a copy in memory" exception=error
        return ItemDatabase(nothing, schema)
    end
end

# The items whose rows in `table` can differ from `catalog.lmdb` when the workspace opens: every item when the
# table is new, and else those of the last transactions of each file that the other does not show. And the
# ids in `table` that the catalog does not have.
function unwritten_items(workspace::Workspace, table::ItemDatabase)::Tuple{Set{IdKey},Vector{String}}
    catalog, catalog_file = (@atomic workspace.item_table.version).catalog, workspace.catalog_file
    table.kept && table.since <= (@atomic catalog_file.generation) || return Set(eachkey(IdKey, length(catalog.ids))), String[]
    found, unknown = Set{IdKey}(), String[]
    transaction(catalog_file.env; flags=LMDB.MDB_RDONLY) do txn
        each_entry(txn, catalog_file.unwritten) do _, io
            read(io, Int) > table.generation || return
            while io.at < io.size
                push!(found, IdKey(read(io, Int)))
            end
        end
    end
    for x in read_tables((run, _) -> run("SELECT DISTINCT id FROM recent WHERE generation > $(@atomic catalog_file.generation)").id, table)
        n = catalog.ids[x]
        isnone(n) ? push!(unknown, x) : push!(found, n)
    end
    return found, unknown
end

# Write to the tables of the items of `workspace` the labels and the metadata that the bookkeeper
# handed (see `hand_rows!`), the rows of the items `unwritten`, as `version` gives them, with their
# groups and inputs when they are among `linked`, and delete those of the ids `removed`, to which it
# adds the items that have no computation any more. When the write fails, the labels and the metadata
# wait for the next one.
function write_items!(workspace::Workspace, version::Version, unwritten::Set{IdKey}, linked::Set{IdKey}, removed::Vector{String}=String[])::Nothing
    catalog, columns, items = version.catalog, version.columns, workspace.item_table
    ## The rows that wait move to `writing`, where readers find them until the commit.
    values = @lock items.lock begin
        items.writing, items.rows, items.row_bytes = items.rows, items.writing, 0
        items.writing
    end
    try
        rows = sizehint!(ItemRow[], length(unwritten))
        ## Printing a type takes microseconds, so each type is printed once.
        type_names, state_names = IdDict{Type,String}(), Dict(state => lowercase(string(state)) for state in instances(State))
        for n in unwritten
            x, c = columns.id[n], columns.version[n]
            c == NO_COMPUTATION && (push!(removed, x); continue)
            state = catalog.state[c]
            error = state == ERRORED ? last(get(version.errors, c, "" => "")) : missing
            ## The groups of the item and the items whose versions the computation read, only when they
            ## changed. Another task changes the edges meanwhile, and a change of the edges of `c` marks
            ## the item as linked again, which writes these rows again.
            groups, kinds = placement(workspace, catalog, n; listed=n in linked)
            inputs = n in linked ? unique!(String[columns.id[catalog.target[catalog.edge_input[e]]] for e in input_edges(catalog, c)
                if catalog.target[catalog.edge_input[e]] != n]) : nothing
            T = columns.type[n]
            kind = T <: AbstractDataItem ? String(DataBrowserAPI.kind(T)) : missing
            push!(rows, ItemRow((x, Int(columns.value[n].index), get!(() -> string(T), type_names, T),
                state_names[state], error, shelf_name(catalog, n), Int(n.index), kind, T <: AbstractGroup, kind !== missing && groups_by(workspace, T),
                groups, kinds, inputs)))
        end
        latest = ValueEdit[(Int(x.index), Int(v.index), row) for (x, (v, row)) in values]
        table = fetch(items.table)
        if !isempty(rows) || !isempty(removed) || !isempty(latest)
            catalog_file, generation = workspace.catalog_file, items.base + version.generation
            edit!(table, latest, rows, removed; generation, kept=catalog_file === nothing ? typemax(Int) : @atomic catalog_file.generation)
            @atomic items.saved = generation
        end
    catch
        @lock items.lock for (x, entry) in values
            ## An item may have a newer value by now, whose row waits already.
            haskey(items.rows, x) || (items.rows[x] = entry; items.row_bytes += row_bytes(entry))
        end
        rethrow()
    finally
        @lock items.lock empty!(items.writing)
    end
    return nothing
end

# The latest values in `version` of the items `idkeys` that have no row in `table`, nor one that
# waits for its writer, as after a session that ended before the writer wrote them, or when `table`
# is new: their computations describe them again.
function describe_lost!(workspace::Workspace, version::Version, table::ItemDatabase, idkeys, written)::Nothing
    items, value = workspace.item_table, version.columns.value
    handed(rows, n) = (entry = get(rows, n, nothing); entry !== nothing && first(entry) == value[n])
    found = IdKey[n for n in idkeys if value[n] != NO_ITEM && !handed(written, n)]
    isempty(found) && return nothing
    saved = saved_values(table, Int[n.index for n in found], Int[value[n].index for n in found])
    lost = @lock items.lock ItemKey[value[n] for n in found if !(Int(n.index) in saved) && !handed(items.rows, n) && !handed(items.writing, n)]
    isempty(lost) && return nothing
    post!(workspace) do
        catalog = workspace.catalog
        ## An item may have a newer value by now, which has its own row.
        foreach(v -> catalog.value[catalog.idkey[v]] == v && describe_again!(workspace, v), lost)
    end
    return nothing
end

# While work runs, each writer of the catalog waits this many seconds after each write: the LMDB
# writer of `save_changes!`, whose commits wait for the disk, and the writer of `catalog.duckdb`,
# which so writes once an item that changes several times in that time. A longer wait makes each
# batch larger: at 10 seconds, the first opening of 1M items gave a batch of 512 MiB, and a peak
# 2.3 GB higher than at 1 second, for the same time.
# TODO(catalog): measure the time of a query that waits for the writes of this long a time on a
# large workspace.
const WRITE_INTERVAL = 1.0

# While work runs, the seconds between two writes of the orders of the views (see Orders.jl).
const ORDERS_INTERVAL = 10.0

# The task that writes to the tables of `items` the items that each publish changed, and the tags
# each time they change, until `items` closes; the workspace writes the last changes after its
# bookkeeper stops (see `stop!`). A query that waits, and the end of the work, end the wait between
# two writes. When a write fails, as when the disk is full, the task tries again after
# `WRITE_INTERVAL` seconds, until a write succeeds; meanwhile, queries read what it wrote before.
function write_items!(items::Items, workspace::Workspace)::Nothing
    tags, wrote = nothing, time()
    ## The sets of changed items that the writer takes, and empty ones that take their place, so that
    ## no set grows again from empty at each write.
    spare_unwritten, spare_linked = Set{IdKey}(), Set{IdKey}()
    try
        table = fetch(items.table)
        lagging, unknown = unwritten_items(workspace, table)
        isempty(lagging) && isempty(unknown) && @atomic items.saved = table.generation
        open_orders!(workspace)
        @lock items.lock (union!(items.unwritten, lagging); union!(items.linked, lagging))
        describe_lost!(workspace, @atomic(items.version), table, lagging, items.writing)
        @atomic items.checked = true
        wake_bookkeeper!(workspace)
        while true
            ## The version, its changed items and the tags, together.
            version, unwritten, linked, shared = @lock items.lock begin
                while !items.closed && ((@atomic items.failed) ? time() - wrote < WRITE_INTERVAL : isempty(items.unwritten) && isempty(items.rows) &&
                        (@atomic workspace.shared).tags === tags && items.written >= shown(items, workspace) ||
                        items.working && items.queries == 0 && items.row_bytes < (@atomic items.row_byte_limit) &&
                        time() - wrote < WRITE_INTERVAL)
                    wait(items.published)
                end
                items.closed && return nothing
                (@atomic items.version), (found = items.unwritten; items.unwritten = spare_unwritten; found),
                    (found = items.linked; items.linked = spare_linked; found), (@atomic workspace.shared)
            end
            wrote = time()
            try
                write_items!(workspace, version, unwritten, linked, copy(unknown))
                empty!(unwritten)
                empty!(linked)
                empty!(unknown)
                shared.tags === tags || edit!(table, shared.tags.assignments)
                tags = shared.tags
                failed = @atomicswap items.failed = false
                working = @lock items.lock (items.written = max(version.generation, shared.generation); notify(items.published); items.working)
                ## Once the work ends, the rows leave the log of DuckDB for the file, so that the next
                ## opening does not read the log again, whichever way this session ends.
                ## TODO: a read of a tree at the same moment leaves them there until the next write.
                working || checkpoint!(table)
                ## The bookkeeper gives out background work again after a failed write.
                (failed || !working) && wake_bookkeeper!(workspace)
                failed && @info "The workspace writes $QUERY_FILENAME again"
            catch error
                ## The log gets one error, however many times the write fails again.
                (@atomicswap items.failed = true) || @error "The workspace could not write $QUERY_FILENAME: it tries again, and meanwhile queries read what it wrote before" exception=(error, catch_backtrace())
                ## Queries do not wait for a write that may fail for long.
                @lock items.lock (union!(items.unwritten, unwritten); union!(items.linked, linked); items.written = typemax(Int); notify(items.published))
                wake_bookkeeper!(workspace)
                Timer(_ -> @lock(items.lock, notify(items.published)), WRITE_INTERVAL)
            end
            spare_unwritten, spare_linked = empty!(unwritten), empty!(linked)
        end
    catch error
        @error "The workspace stops writing $QUERY_FILENAME: queries read what it wrote before" exception=(error, catch_backtrace())
        ## Queries and background work no longer wait.
        @atomic items.failed = false
        @lock items.lock (items.written = typemax(Int); notify(items.published))
        @atomic items.checked = true
        wake_bookkeeper!(workspace)
    end
    return nothing
end

# The generation that the tables of `items` show once they hold the published version and tags.
shown(items::Items, workspace::Workspace)::Int = max((@atomic items.version).generation, (@atomic workspace.shared).generation)

"""
    query(workspace, sql) -> DataFrame

Run the SQL statement `sql` on the tables of the items of `workspace`, in `catalog.duckdb`, and
give the result as a `DataFrame` of DataFrames.jl, with one column for each column of the result.
The query reads the items as the workspace last published them, and waits until `catalog.duckdb`
holds them.

```julia
hot = query(workspace, "SELECT id, device FROM items WHERE temperature > 300 ORDER BY device")
curves = workspace.items[hot.id]
```

The table `items` has one row for each item, with the columns `id`, `label`, and one column for
each metadata name. A metadata value is in its column as `StructUtils.lower` gives it: numbers,
strings and dates as they are, vectors element by element, and other values as the named tuple of
their fields. Metadata named `id`, `label`, `position` or `value` has no column. When one metadata
name has values of two types, such as an `Int` and a `String`, every item with that name shows an
error. The other tables are:

- `states`: the `type` of the value of each item `id`, the `state` of its latest version,
  `computed`, `errored`, `stale` or `missing` for a version never computed, and the `error` of an
  errored item;
- `members`: the `member_id` of each member of each group `group_id`, and whether the group is one of
  the `nearest` of the member;
- `inputs`: the `input_id` of each item that the computation of an item `id` read;
- `tags`: the `tag` of each tagged item `id`.

For example, `"SELECT id FROM states WHERE state = 'errored'"` gives the items that failed, and
`"DESCRIBE items"` the columns of the items. `catalog.duckdb` holds these tables under the schema
`project <name>`, as in `"project RuO2".items`, and any DuckDB tool can read them while no
workspace has the file open.
"""
query(workspace::Workspace, sql::AbstractString)::DataBrowserCache.DataFrame = query(written_table(workspace), sql)

# The tables of the items of `workspace`, once they hold the version and the tags that the
# workspace published last. The writer writes at once while a query waits.
function written_table(workspace::Workspace)::ItemDatabase
    items = workspace.item_table
    @lock items.lock begin
        generation = shown(items, workspace)
        items.queries += 1
        notify(items.published)
        try
            while items.written < generation
                items.closed && error("The workspace was closed")
                wait(items.published)
            end
        finally
            items.queries -= 1
        end
    end
    return fetch(items.table)
end

