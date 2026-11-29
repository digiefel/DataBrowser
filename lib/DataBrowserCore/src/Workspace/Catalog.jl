# A workspace keeps the tables of its engine ([`Tables.jl`](Tables.md)) in its *catalog*, the
# folder `catalog.lmdb` next to `databrowser.toml`: an [LMDB](http://www.lmdb.tech/doc/) database
# with one entry for each item, each computation, each edge and each value, under its number, and
# one entry for each member of a group and for each item that a group process takes, under the pair
# of their numbers. So an entry has the same size whatever the size of a group. The
# catalog keeps the tables of each project and source that opened in that folder, each in databases
# of its own, and the next session of a project on a source opens its own: each computation is
# stale, and computes its revision before it runs (see [`Evaluate.jl`](Evaluate.md)). When the
# revision is the one that the catalog saved, the computation is computed, or failed, again without
# running, and its values come from their stores when something needs them. So a source item that
# did not change is not read again, and its items are not processed again, as long as their stores
# keep them, as a `DuckDBStore` does.
#
# The workspace saves its tables while it runs. Each column that the catalog saves marks the keys
# written to it (see `Changes`), and so does each change of an entry of a dictionary of the engine.
# After each pass, the bookkeeper encodes the entries that changed and hands them to a writer task,
# which commits them in one transaction; while it writes, the next passes add their changes to the
# next batch. So a session that ends in any way, even when Julia is killed, loses only the results
# of its last fraction of a second, and they run again. A result that the catalog saved before it
# reached its store is computed again when something needs it, as a result that its store lost.
#
# An entry holds numbers, text and types, which the catalog names by a number of its own (see
# `type_number!`). A metadata value is saved as its type and the form that `StructUtils.lower` gives
# it, and built again with `StructUtils.make`, as a `DuckDBStore` saves metadata. A source item is
# saved as its type alone: the fingerprint tells whether it changed, and a read that has to run again
# waits until the source gives the source item in the new session.
#
# The catalog holds only what the engine computes again at a loss: a catalog that cannot be read,
# as after an update of DataBrowser, is emptied, and every computation runs again.

const CATALOG_FILENAME = "catalog.lmdb"

# The version of the layout of the entries; a catalog of another version is emptied.
const CATALOG_VERSION = UInt32(3)

# The environment of each catalog file that a workspace of this process opened, with the number
# of workspaces that use it: LMDB opens one environment for each file in a process.
const ENVIRONMENTS = Dict{String,Tuple{LMDB.Environment,Int}}()
const ENVIRONMENTS_LOCK = ReentrantLock()

# Held for each write transaction: LMDB lets one thread write at a time, and two tasks on one
# thread would wait for each other.
const WRITE_LOCK = ReentrantLock()

# ## Encoding
#
# `encode(io, catalog, T, x)` writes the cell `x` of a column of type `T`, and
# `decode(io, catalog, T)` reads it back.
#
# A batch writes its entries to `Bytes`, and opening reads each entry from the memory of the LMDB
# file through an `Entry`. In Julia 1.13, `write` and `read` of a number of more than one byte on an
# `IOBuffer` allocate, and one byte at a time is slower than both; these store and load each number
# in place.

Base.position(io::Bytes) = io.size
# Room for `n` more bytes, which doubles the memory when it is full.
function room!(io::Bytes, n::Integer)::Int
    at = io.size
    at + n > length(io.data) && resize!(io.data, max(2length(io.data), at + n, 4096))
    io.size = at + n
    return at
end
# The bytes written.
Base.take!(io::Bytes) = resize!(io.data, io.size)
mutable struct Entry <: IO
    const pointer::Ptr{UInt8}
    const size::Int
    at::Int
end
Entry(value::LMDB.MDB_val) = Entry(Ptr{UInt8}(value.mv_data), Int(value.mv_size), 0)
## One method for each type, as `Base` has methods for a union of them on any `IO`.
for T in (Bool, UInt8, Int32, UInt32, Int64, UInt64, Float64)
    @eval function Base.write(io::Bytes, x::$T)::Int
        at = room!(io, sizeof($T))
        GC.@preserve io unsafe_store!(Ptr{$T}(pointer(io.data, at + 1)), x)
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
    at = room!(io, n)
    GC.@preserve io unsafe_copyto!(pointer(io.data, at + 1), from, n)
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

encode(io::IO, ::Catalog, ::Type{T}, x::T) where {T<:Union{Int32,UInt8,UInt32,UInt64,Bool}} = (write(io, x); nothing)
decode(io::IO, ::Catalog, ::Type{T}) where {T<:Union{Int32,UInt8,UInt32,UInt64,Bool}} = read(io, T)

encode(io::IO, ::Catalog, ::Type{State}, x::State) = (write(io, UInt8(x)); nothing)
decode(io::IO, ::Catalog, ::Type{State}) = State(read(io, UInt8))

encode(io::IO, ::Catalog, ::Type{String}, x::AbstractString) = (write(io, UInt32(ncodeunits(x))); write(io, x); nothing)
decode(io::IO, ::Catalog, ::Type{String}) = String(read(io, read(io, UInt32)))

function encode(io::IO, catalog::Catalog, ::Type{Vector{T}}, x::AbstractVector) where {T}
    write(io, UInt32(length(x)))
    foreach(element -> encode(io, catalog, T, element), x)
    return nothing
end
decode(io::IO, catalog::Catalog, ::Type{Vector{T}}) where {T} = T[decode(io, catalog, T) for _ in 1:read(io, UInt32)]

function encode(io::IO, catalog::Catalog, ::Type{Union{Nothing,T}}, x) where {T}
    write(io, x !== nothing)
    x === nothing || encode(io, catalog, T, x)
    return nothing
end
decode(io::IO, catalog::Catalog, ::Type{Union{Nothing,T}}) where {T} = read(io, Bool) ? decode(io, catalog, T) : nothing

encode(io::IO, catalog::Catalog, ::Type{Type}, x::Type) = (write(io, type_number!(catalog, x)); nothing)
decode(io::IO, catalog::Catalog, ::Type{Type}) = catalog_type(catalog, read(io, UInt32))

# A value of any type: its type, then its form as `StructUtils.lower` gives it, as a store saves
# metadata (see `DataBrowserCache._saved`); `nothing` alone has no form.
function encode(io::IO, catalog::Catalog, ::Type{Any}, x)
    encode(io, catalog, Type, typeof(x))
    x === nothing || encode_form(io, DataBrowserCache._saved(x))
    return nothing
end
function decode(io::IO, catalog::Catalog, ::Type{Any})
    T = decode(io, catalog, Type)
    T === Nothing && return nothing
    form = decode_form(io)
    return form isa T ? form : StructUtils.make(T, form)
end

# The forms that `DataBrowserCache._saved` gives: numbers, text, dates, and vectors, dictionaries
# and named tuples of them, each after a byte that names its kind.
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
    elseif x isa Dates.DateTime
        write(io, 0x07, Dates.value(x))
    elseif x isa Dates.Date
        write(io, 0x08, Dates.value(x))
    elseif x isa AbstractVector
        write(io, 0x09, UInt32(length(x)))
        foreach(element -> encode_form(io, element), x)
    elseif x isa AbstractDict
        write(io, 0x0a, UInt32(length(x)))
        foreach(((key, element),) -> (encode_form(io, key); encode_form(io, element)), x)
    elseif x isa NamedTuple
        write(io, 0x0b, UInt32(length(x)))
        foreach(((name, field),) -> (encode_form(io, String(name)); encode_form(io, field)), pairs(x))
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
    kind == 0x07 && return Dates.DateTime(Dates.UTM(read(io, Int64)))
    kind == 0x08 && return Dates.Date(Dates.UTD(read(io, Int64)))
    n = read(io, UInt32)
    kind == 0x09 && return Any[decode_form(io) for _ in 1:n]
    kind == 0x0a && return Dict{Any,Any}(decode_form(io) => decode_form(io) for _ in 1:n)
    fields = [Symbol(decode_form(io)::String) => decode_form(io) for _ in 1:n]
    return NamedTuple{Tuple(first.(fields))}(Tuple(last.(fields)))
end

# The number under which the entries name the type `T`; a type named for the first time gets the
# next number, which the batch saves with its name.
function type_number!(catalog::Catalog, T::Type)::UInt32
    n = get(catalog.type_numbers, T, UInt32(0))
    n == 0 || return n
    push!(catalog.numbered_types, T)
    n = catalog.type_numbers[T] = UInt32(length(catalog.numbered_types))
    push!(catalog.batch.types, n => DataBrowserCache._type_name(T))
    return n
end

# The type that the entries name by the number `n`.
catalog_type(catalog::Catalog, n::UInt32)::Type = catalog.numbered_types[n]

# ## The entries
#
# The entry of an item, a computation, an edge or a value holds the cells of the columns below,
# in this order, then what the dictionaries of the engine hold for it.

item_columns(engine::Engine) = (engine.ids.to_id, engine.value, engine.label, engine.type, engine.source,
    engine.read, engine.fingerprint, engine.claims)
computation_columns(engine::Engine) = (engine.kind, engine.target, engine.input, engine.argument, engine.group,
    engine.group_value, engine.depth, engine.origin, engine.height, engine.state, engine.changes, engine.revision,
    engine.result, engine.result_type, engine.described, engine.first_value, engine.outputs, engine.first_call,
    engine.next_call, engine.tally, engine.first_input, engine.first_reader)
edge_columns(engine::Engine) = (engine.edge_input, engine.edge_reader, engine.next_input, engine.prev_input,
    engine.next_reader, engine.prev_reader, engine.weak)
value_columns(engine::Engine) = (engine.number, engine.maker, engine.value_type, engine.type_number, engine.value_label,
    engine.value_members, engine.value_groups, engine.value_eager, engine.value_revision, engine.next_value,
    engine.next_claim, engine.uses)

# One cell after the other, through the tuple, so that each call knows the type of its column.
function encode_cells(io::IO, catalog::Catalog, columns::Tuple, key::Integer)::Nothing
    isempty(columns) && return nothing
    column = first(columns)
    encode(io, catalog, eltype(column), column[key])
    return encode_cells(io, catalog, Base.tail(columns), key)
end
function decode_cells!(io::IO, catalog::Catalog, columns::Tuple, key::Integer)::Nothing
    isempty(columns) && return nothing
    column = first(columns)
    column[key] = decode(io, catalog, eltype(column))
    return decode_cells!(io, catalog, Base.tail(columns), key)
end

# An item: the type of its source item, or the ids of the source items of the source; its versions,
# the groups in which it has a membership and the groups that hold it; the counts of the values of its id that take no version of it; the value that states its
# memberships; and the memberships that more than one value states.
function encode_item(io::IO, catalog::Catalog, engine::Engine, x::Int32)::Nothing
    encode_cells(io, catalog, item_columns(engine), x)
    item = engine.source_item[x]
    write(io, item === nothing ? 0x00 : item isa Vector{String} ? 0x01 : 0x02)
    item isa Vector{String} && encode(io, catalog, Vector{String}, item)
    item isa Union{Type,AbstractDataSourceItem} && encode(io, catalog, Type, source_item_type(item))
    for links in (engine.versions.links, engine.parents, engine.groups)
        encode(io, catalog, Vector{Int32}, links[x])
    end
    r = get(engine.shared, x, nothing)
    write(io, r !== nothing)
    r === nothing || write(io, r.count, r.matching, r.hash, r.rep, r.conflicted, r.shared_on)
    write(io, get(engine.stating, x, Int32(0)))
    counted(g) = get(engine.memberships, (x, g), Int32(1))
    write(io, UInt32(count(g -> counted(g) > 1, engine.parents[x])))
    for g in engine.parents[x]
        counted(g) > 1 && write(io, g, counted(g))
    end
    return nothing
end

function decode_item!(io::IO, catalog::Catalog, engine::Engine, x::Int32)::Nothing
    decode_cells!(io, catalog, item_columns(engine), x)
    engine.ids.to_number[engine.ids.to_id[x]] = x
    kind = read(io, UInt8)
    engine.source_item[x] = kind == 0x00 ? nothing : kind == 0x01 ? decode(io, catalog, Vector{String}) : decode(io, catalog, Type)
    for links in (engine.versions.links, engine.parents, engine.groups)
        foreach(n -> push!(links, x, n), decode(io, catalog, Vector{Int32}))
    end
    read(io, Bool) && (engine.shared[x] = SharedRoots(read(io, Int32), read(io, Int32), read(io, UInt64), read(io, Int32), read(io, Bool), read(io, Bool)))
    w = read(io, Int32)
    w == 0 || (engine.stating[x] = w)
    for _ in 1:read(io, UInt32)
        g, n = read(io, Int32), read(io, Int32)
        engine.memberships[(x, g)] = n
    end
    return nothing
end

# A computation: the ids in conflict that it gives, the type and the revision of the member values
# that it takes as a group process, its error, and, for a computation given to `evaluate`, its
# function, by the name that binds it, with its arguments and settings. When the computation has no
# such name, as with a closure, its bytes are empty, and opening removes it.
function encode_computation(io::IO, catalog::Catalog, engine::Engine, c::Int32)::Nothing
    encode_cells(io, catalog, computation_columns(engine), c)
    conflicts = get(engine.conflicts, c, nothing)
    conflicts === nothing ? write(io, UInt32(0)) : encode(io, catalog, Vector{Int32}, conflicts)
    taken = get(engine.group_members, c, nothing)
    write(io, taken !== nothing)
    if taken !== nothing
        encode(io, catalog, Type, taken.T)
        write(io, taken.revision)
    end
    failure = get(engine.errors, c, nothing)
    write(io, failure !== nothing)
    failure === nothing || (encode(io, catalog, String, first(failure)); encode(io, catalog, String, last(failure)))
    value = engine.kind[c] == EVALUATE ? get(engine.computation, c, nothing) : nothing
    saved = value === nothing ? nothing : try
        f, buffer = value.f, Bytes()
        place, name = parentmodule(f), nameof(f)
        (isdefined(place, name) && getglobal(place, name) === f) || error("no name binds $f")
        encode(buffer, catalog, String, join([string.(fullname(place))...; string(name)], "."))
        encode(buffer, catalog, Any, value.args)
        encode(buffer, catalog, Any, value.settings)
        take!(buffer)
    catch
        nothing
    end
    write(io, UInt32(saved === nothing ? 0 : length(saved)))
    saved === nothing || write(io, saved)
    return nothing
end

function decode_computation!(io::IO, catalog::Catalog, engine::Engine, c::Int32)::Nothing
    decode_cells!(io, catalog, computation_columns(engine), c)
    conflicts = decode(io, catalog, Vector{Int32})
    isempty(conflicts) || (engine.conflicts[c] = conflicts)
    if read(io, Bool)
        T = decode(io, catalog, Type)
        engine.group_members[c] = GroupCallMembers(T, Dict(), read(io, UInt64))
    end
    read(io, Bool) && (engine.errors = Base.PersistentDict(engine.errors, c => decode(io, catalog, String) => decode(io, catalog, String)))
    saved = read(io, read(io, UInt32))
    isempty(saved) && return nothing
    ## A function, arguments or settings that this session cannot find leave the computation out.
    value = try
        bytes = IOBuffer(saved)
        names = Symbol.(split(decode(bytes, catalog, String), "."))
        top = names[1] === :Main ? Main : only(filter(m -> nameof(m) === names[1], Base.loaded_modules_array()))
        Computation(foldl(getglobal, names[2:end]; init=top), decode(bytes, catalog, Any), decode(bytes, catalog, Any))
    catch
        nothing
    end
    if value !== nothing
        engine.computation[c], engine.evaluated[value] = value, c
    end
    return nothing
end

# A value: the memberships that it states, its hash and its metadata.
function encode_value(io::IO, catalog::Catalog, engine::Engine, v::Int32)::Nothing
    encode_cells(io, catalog, value_columns(engine), v)
    stated = get(engine.stated, v, ())
    write(io, UInt32(length(stated)))
    foreach(((m, g),) -> write(io, m, g), stated)
    write(io, get(engine.value_hash, v, UInt64(0)))
    ## A name is written as `encode` writes its text.
    columns = engine.metadata.columns
    write(io, UInt32(count(((_, column),) -> column[v] !== missing, columns)))
    for (name, column) in columns
        column[v] === missing && continue
        write(io, UInt32(sizeof(name)), name)
        encode(io, catalog, Any, column[v])
    end
    return nothing
end

function decode_value!(io::IO, catalog::Catalog, engine::Engine, v::Int32)::Nothing
    decode_cells!(io, catalog, value_columns(engine), v)
    n = read(io, UInt32)
    n == 0 || (engine.stated[v] = Tuple{Int32,Int32}[(read(io, Int32), read(io, Int32)) for _ in 1:n])
    h = read(io, UInt64)
    h == 0 || (engine.value_hash[v] = h)
    for _ in 1:read(io, UInt32)
        name = Symbol(decode(io, catalog, String))
        engine.metadata[name, ItemKey(v)] = decode(io, catalog, Any)
    end
    return nothing
end

encode_edge(io::IO, catalog::Catalog, engine::Engine, e::Int32) = encode_cells(io, catalog, edge_columns(engine), e)
decode_edge!(io::IO, catalog::Catalog, engine::Engine, e::Int32) = decode_cells!(io, catalog, edge_columns(engine), e)

# The key of a pair of numbers, which LMDB orders by the first, then by the second: the entries of
# one group, or one group process, are next to each other.
pair_key((a, b)::Tuple{Int32,Int32}) = UInt64(a) << 32 | UInt64(b)
pair(key::UInt64) = (Int32(key >> 32), Int32(key & 0xffffffff))

# A member of a group holds nothing; an item that a group process takes holds the edge that the
# group process reads it by, the term of the revision of the group process, and the number of ids
# that lead to it. Each gives whether the pair still holds. The group processes that take an item
# (`group_calls`) are the pairs read the other way, which opening builds again.
function encode_member(io::IO, engine::Engine, (g, m)::Tuple{Int32,Int32})::Bool
    return m in get(engine.members, g, ())
end
function encode_taken(io::IO, engine::Engine, (c, x)::Tuple{Int32,Int32})::Bool
    taken = get(engine.group_members, c, nothing)
    found = taken === nothing ? nothing : get(taken.versions, x, nothing)
    found === nothing && return false
    write(io, found.edge, found.term, found.paths)
    return true
end
decode_member!(io::IO, engine::Engine, (g, m)::Tuple{Int32,Int32}) = (push!(get!(Set{Int32}, engine.members, g), m); nothing)
function decode_taken!(io::IO, engine::Engine, (c, x)::Tuple{Int32,Int32})::Nothing
    taken = get(engine.group_members, c, nothing)
    taken === nothing && error("the catalog has an item taken by a computation that is no group process")
    taken.versions[x] = (edge=read(io, Int32), term=read(io, UInt64), paths=read(io, Int32))
    push!(engine.group_calls, x, c)
    return nothing
end

# What the engine keeps for all its tables: the highest key and the free keys of the computations,
# the edges and the values; the count of items with a version; and the types of values by their
# numbers.
function encode_counts(io::IO, catalog::Catalog, engine::Engine)::Nothing
    write(io, engine.computations, engine.edges, engine.values, Int64(engine.versions.items_count))
    foreach(free -> encode(io, catalog, Vector{Int32}, free), (engine.free_computations, engine.free_edges, engine.free_values))
    types = sort!(collect(engine.type_numbers); by=last)
    encode(io, catalog, Vector{Type}, first.(types))
    return nothing
end

function decode_counts!(io::IO, catalog::Catalog, engine::Engine)::Nothing
    engine.computations, engine.edges, engine.values = read(io, Int32), read(io, Int32), read(io, Int32)
    engine.versions.items_count = read(io, Int64)
    foreach(free -> append!(free, decode(io, catalog, Vector{Int32})), (engine.free_computations, engine.free_edges, engine.free_values))
    empty!(engine.type_numbers)
    for (n, T) in enumerate(decode(io, catalog, Vector{Type}))
        engine.type_numbers[T] = Int32(n)
    end
    return nothing
end

# ## Writing

# The batch of the entries that the bookkeeper wrote since the last batch, which it encodes while
# the tables do not change, in the memory of the last batch. Encoding names new types in the batch.
function take_batch!(catalog::Catalog, engine::Engine)::Batch
    batch, written = catalog.batch, engine.written
    io = batch.bytes
    io.size = batch.counts.size = 0
    empty!(batch.types)
    ## `map` over the tuples, so that the loop over the keys knows the function that encodes them.
    tables = ((written.items, encode_item), (written.computations, encode_computation),
        (written.edges, encode_edge), (written.values, encode_value))
    map(tables, batch.entries) do (changes, encode_entry), entries
        empty!(entries)
        for key in changes.keys
            encode_entry(io, catalog, engine, key)
            push!(entries, (key, position(io)))
        end
        empty!(changes)
    end
    map(((written.members, encode_member), (written.taken, encode_taken)), batch.pairs) do (changes, encode_pair), entries
        empty!(entries)
        for p in changes
            push!(entries, (pair_key(p), encode_pair(io, engine, p) ? position(io) : -1))
        end
        empty!(changes)
    end
    encode_counts(batch.counts, catalog, engine)
    return batch
end

# Whether the bookkeeper wrote an entry since the last batch.
has_changes(engine::Engine) = !all(isempty, engine.written)

# Commit the entries of `batch` in one transaction.
function write_batch!(catalog::Catalog, batch::Batch)::Nothing
    ## One key and one value for every entry, so that writing an entry allocates nothing.
    number, pair, value = Ref(UInt32(0)), Ref(UInt64(0)), Ref(LMDB.MDBValue())
    data = batch.bytes.data
    @lock WRITE_LOCK LMDB.Transaction(catalog.env) do txn
        GC.@preserve batch begin
            start = 0
            for (db, entries) in zip((catalog.items, catalog.computations, catalog.edges, catalog.values), batch.entries)
                for (key, stop) in entries
                    number[], value[] = UInt32(key), LMDB.MDB_val(Csize_t(stop - start), pointer(data, start + 1))
                    LMDB.put!(txn, db, number, value)
                    start = stop
                end
            end
            for (db, entries) in zip((catalog.members, catalog.taken), batch.pairs)
                for (key, stop) in entries
                    pair[] = key
                    stop < 0 && (LMDB.delete!(txn, db, pair); continue)
                    value[] = LMDB.MDB_val(Csize_t(stop - start), pointer(data, start + 1))
                    LMDB.put!(txn, db, pair, value)
                    start = stop
                end
            end
            value[] = LMDB.MDB_val(Csize_t(batch.counts.size), pointer(batch.counts.data))
            LMDB.put!(txn, catalog.info, "counts", value)
        end
        foreach(((n, name),) -> LMDB.put!(txn, catalog.types, Ref(n), name), batch.types)
    end
    return nothing
end

"""
    save_changes!(workspace)

Hand the entries that the bookkeeper wrote since the last batch to a new writer task, unless one
runs: then the next pass hands them, with those that came meanwhile. A failure to write leaves the
catalog as its last batch left it, with an error in the log, and the workspace goes on without
saving.
"""
function save_changes!(workspace::Workspace)::Nothing
    catalog = workspace.catalog
    (catalog === nothing || (@atomic catalog.writing) || !has_changes(workspace.engine)) && return nothing
    ## TODO(catalog): a metadata value that the catalog cannot save stops the saving of the whole
    ## workspace; the catalog could leave out that value and describe it again at the next opening.
    started = time_ns()
    batch = try
        take_batch!(catalog, workspace.engine)
    catch error
        @error "The catalog of the workspace stops saving: the next session reads what it saved before" exception=(error, catch_backtrace())
        workspace.catalog = nothing
        return nothing
    end
    @atomic :monotonic workspace.timeline.counters.catalog += time_ns() - started
    @atomic catalog.writing = true
    Threads.@spawn try
        write_batch!(catalog, batch)
        @atomic catalog.writing = false
        wake_bookkeeper!(workspace)
    catch error
        @error "The catalog of the workspace could not be saved: the next session reads what it saved before" exception=(error, catch_backtrace())
    end
    return nothing
end

# Write the last changes, after the bookkeeper stopped, and close the catalog.
function close_catalog!(workspace::Workspace)::Nothing
    catalog = workspace.catalog
    catalog === nothing && return nothing
    workspace.catalog = nothing
    while @atomic catalog.writing
        sleep(0.001)
    end
    try
        has_changes(workspace.engine) && write_batch!(catalog, take_batch!(catalog, workspace.engine))
    catch error
        @error "The catalog of the workspace could not be saved: the next session reads what it saved before" exception=(error, catch_backtrace())
    end
    @lock ENVIRONMENTS_LOCK begin
        path = LMDB.path(catalog.env)
        env, users = ENVIRONMENTS[path]
        users == 1 ? (delete!(ENVIRONMENTS, path); close(env)) : (ENVIRONMENTS[path] = (env, users - 1))
    end
    return nothing
end

# ## Opening

# Open the catalog at `path` for `project` on `source`, with its databases, which a rebuild empties.
function open_catalog(path::AbstractString, project::AbstractProject, source::AbstractDataSource; rebuild::Bool)::Catalog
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
    ## The databases of each project and source start with a name of their own.
    prefix = bytes2hex(sha1(project_name(project) * "\n" * id(source)))[1:16]
    dbs = @lock WRITE_LOCK LMDB.Transaction(env) do txn
        integer = LMDB.MDB_CREATE | LMDB.MDB_INTEGERKEY
        dbs = [LMDB.Database(txn, "$prefix $name"; flags=name == "info" ? LMDB.MDB_CREATE : integer)
            for name in ("items", "computations", "edges", "values", "members", "taken", "types", "info")]
        info = last(dbs)
        version = LMDB.get(txn, info, "version", UInt32, UInt32(0))
        if rebuild || version != CATALOG_VERSION
            foreach(db -> LMDB.drop(txn, db), dbs)
            LMDB.put!(txn, info, "version", Ref(CATALOG_VERSION))
            LMDB.put!(txn, info, "workspace", "$(project_name(project)) on $(id(source))")
        end
        dbs
    end
    return Catalog(env, dbs..., IdDict{Type,UInt32}(), Type[], Batch(), false)
end

# Call `f(key, io)` for each entry of `db`, with its key of type `K`, where `io` reads its bytes.
function each_entry(f, txn::LMDB.Transaction, db::LMDB.Database, ::Type{K}=UInt32)::Nothing where {K}
    cursor = LMDB.Cursor(txn, db)
    try
        key, value = Ref(LMDB.MDBValue()), Ref(LMDB.MDBValue())
        op = LMDB.MDB_FIRST
        while LMDB.unchecked_mdb_cursor_get(cursor, key, value, op) == 0
            found = unsafe_load(Ptr{K}(key[].mv_data))
            f(K === UInt32 ? Int32(found) : found, Entry(value[]))
            op = LMDB.MDB_NEXT
        end
    finally
        close(cursor)
    end
    return nothing
end

"""
    load_catalog(catalog, project) -> Engine

The engine that `catalog` saved, with every computation stale and nothing asked for; a new engine
when the catalog has none, or cannot be read, which then is emptied.
"""
function load_catalog(catalog::Catalog, project::AbstractProject)::Engine
    fresh = Engine()
    push!(fresh.process_methods, ProcessMethods(project, NoResult))
    engine = Engine()
    txn = LMDB.Transaction(catalog.env; flags=LMDB.MDB_RDONLY)
    try
        counts = LMDB.get(txn, catalog.info, "counts", Vector{UInt8}, nothing)
        counts === nothing && return fresh
        each_entry(txn, catalog.types) do n, io
            T = DataBrowserCache._named_type(read(io, String))
            T === nothing && error("the catalog names a type that is not defined")
            n == length(catalog.numbered_types) + 1 || error("the catalog names no type $(length(catalog.numbered_types) + 1)")
            push!(catalog.numbered_types, T)
            catalog.type_numbers[T] = UInt32(n)
        end
        decode_counts!(IOBuffer(counts), catalog, engine)
        each_entry((x, io) -> decode_item!(io, catalog, engine, x), txn, catalog.items)
        each_entry((c, io) -> decode_computation!(io, catalog, engine, c), txn, catalog.computations)
        each_entry((e, io) -> decode_edge!(io, catalog, engine, e), txn, catalog.edges)
        each_entry((v, io) -> decode_value!(io, catalog, engine, v), txn, catalog.values)
        each_entry((key, io) -> decode_member!(io, engine, pair(key)), txn, catalog.members, UInt64)
        each_entry((key, io) -> decode_taken!(io, engine, pair(key)), txn, catalog.taken, UInt64)
    catch error
        @warn "The catalog of the workspace could not be read: everything is computed again" exception=error
        LMDB.abort(txn)
        empty_catalog!(catalog)
        return fresh
    end
    LMDB.abort(txn)
    ## What opening wrote is in the catalog already.
    foreach(empty!, engine.written)
    push!(engine.process_methods, ProcessMethods(project, NoResult))
    for T in sort!(collect(keys(engine.type_numbers)); by=T -> engine.type_numbers[T])[2:end]
        push!(engine.process_methods, ProcessMethods(project, T))
    end
    ## `hash` can differ from one session to the next, so the hashes of the catalog compare only
    ## with each other (see `count_root!`).
    union!(engine.earlier_hash, keys(engine.value_hash))
    ## Each computation is stale, and waits for its inputs, and the computations given to
    ## `evaluate` that were not read leave.
    fill!(engine.counts, 0)
    for c in Int32(1):engine.computations
        state = engine.state[c]
        state == REMOVED && continue
        if engine.kind[c] == EVALUATE && !haskey(engine.computation, c)
            engine.state[c] = REMOVED
            mark!(engine.written.computations, c)
            foreach(e -> remove_edge!(engine, e), input_edges(engine, c))
            foreach(e -> remove_edge!(engine, e), reader_edges(engine, c))
            continue
        end
        engine.state[c], engine.changed[c] = STALE, true
        engine.counts[engine.kind[c] + 1, Int(STALE) + 1] += 1
        t = engine.tally[c]
        t == 0 || ((engine.kind[c] == READ ? type_counts!(engine, t).reads : type_counts!(engine, t).processes)[Int(STALE) + 1] += 1)
    end
    ## A group process waits for no member version: none has a priority yet.
    for e in 1:engine.edges
        (engine.edge_reader[e] == 0 || engine.weak[e]) && continue
        engine.pending[e] = true
        engine.waiting[engine.edge_reader[e]] += 1
    end
    ## The calls of `process` that take an `eager` value run without being asked, as when they were made.
    for c in 1:engine.computations
        engine.state[c] != REMOVED && engine.kind[c] in (PROCESS, GROUP, MEMBER) && engine.value_eager[engine.argument[c]] &&
            want!(engine, c, BACKGROUND_ITEM)
    end
    return engine
end

# Remove every entry of `catalog`, which keeps its version.
function empty_catalog!(catalog::Catalog)::Nothing
    @lock WRITE_LOCK LMDB.Transaction(catalog.env) do txn
        foreach(db -> LMDB.drop(txn, db), (catalog.items, catalog.computations, catalog.edges, catalog.values, catalog.members, catalog.taken, catalog.types))
        LMDB.delete!(txn, catalog.info, "counts")
    end
    empty!(catalog.type_numbers)
    empty!(catalog.numbered_types)
    return nothing
end

# ## Queries

"""
    query_items(workspace, predicate) -> Vector{String}

The ids of the items whose metadata satisfy `predicate`, a SQL condition on the columns `id`, `label`
and one column for each metadata name, such as `"temperature > 300 AND sample = 'a'"`. A metadata
value is in the column as `StructUtils.lower` gives it: numbers, strings and dates as they are,
vectors element by element, and other values as the named tuple of their fields. A metadata name
whose values have several types, such as an `Int` and a `String`, is a column of text. The query
reads the items as the workspace last published them.
"""
function query_items(workspace::Workspace, predicate::AbstractString)::Vector{String}
    items = workspace.items
    @lock items.querying begin
        version = @atomic items.version
        ## The table is made again only after a publish.
        if items.table === nothing || first(items.table) != version.generation
            numbers = [n for n in 1:length(version.columns.id) if version.columns.version[n] != 0]
            keys = [version.columns.value[n] for n in numbers]
            metadata = [name => Any[column[k] for k in keys] for (name, column) in sort!(collect(version.metadata); by=first)]
            items.table === nothing || close(last(items.table))
            items.table = version.generation => ItemTable(String[version.columns.id[n] for n in numbers],
                String[version.columns.label[n] for n in numbers], metadata)
        end
        return query_items(last(items.table), predicate)
    end
end

"""Return the stable IDs of all values currently published in a workspace, sorted."""
query_items(workspace::Workspace)::Vector{String} = sort!(items(workspace))
