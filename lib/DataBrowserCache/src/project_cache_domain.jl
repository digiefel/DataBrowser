const PROJECT_CACHE_SCHEMA_VERSION = 52

"""
The limit, in MiB, of the memory in which DuckDB keeps the pages it read from a cache file or from
the file of a `DuckDBStore`. Without it, DuckDB keeps them up to most of the memory of the
computer, for as long as the workspace is open. The cache writes in batches of limited size, so a
smaller limit keeps a large cache out of swap and does not slow down a scan. Set it with
[`set_cache_memory_limit!`](@ref); a new limit applies to the files opened afterwards.
"""
const CACHE_MEMORY_LIMIT_MIB = Ref(1024)

_memory_limit_sql(mib::Integer)::String = "SET memory_limit = '$(Int(mib)) MiB'"

"""
    set_cache_memory_limit!(mib) -> Int

Set to `mib` the limit, in MiB, of the memory in which DuckDB keeps the pages it read from each
cache file and each `DuckDBStore` file opened afterwards. The default is 1024 MiB.
"""
function set_cache_memory_limit!(mib::Integer)::Int
    mib >= 1 || throw(ArgumentError("cache memory limit must be at least 1 MiB"))
    return CACHE_MEMORY_LIMIT_MIB[] = Int(mib)
end

"""Error thrown when a cache file belongs to another project, or to another source."""
struct ProjectCacheError <: Exception
    path::String
    message::String
end

"""Print the cache path and validation failure."""
Base.showerror(io::IO, err::ProjectCacheError)::Nothing =
    print(io, "Invalid project cache $(err.path): $(err.message)")

"""
Error thrown when a cache file, or the file of a `DuckDBStore`, was written by an older version of
DataBrowser whose tables have another layout. Opening the workspace with `rebuild=true` deletes the
file and starts it over.
"""
struct ProjectCacheSchemaError <: Exception
    path::String
    message::String
end

Base.showerror(io::IO, err::ProjectCacheSchemaError)::Nothing =
    print(io, "Invalid project cache $(err.path): $(err.message)")

"""The project and the source whose records a cache saves, and the path of its DuckDB file."""
struct ProjectCacheIdentity
    project_name::String
    source_id::String
    source_label::String
    cache_path::String
end

"""
A value that a computation returned, as the cache saves it: its [`item_key!`](@ref), its depth in
the pipeline (see DataBrowserCore), its label and type, and the ids of its members when it is a
group. The cache keeps its id with its key.
"""
const SavedItem = @NamedTuple{
    key::Int32,
    depth::Int8,
    label::String,
    type::Type,
    members::Union{Nothing,Vector{String}},
}

"""
What the cache saves for one computation, under its key (see [`computation_key!`](@ref)): `call`,
the identity of the computation, which [`computation_key!`](@ref) took; `revision`, the revision of
the computation when it ran; `result_revision`, the revision of its result, which is `revision` or
the revision of an earlier result `isequal` to it; `item_revision`, the revision of the code that
describes its items; `type`, the type of its result; `failure`, its message when it failed, else
empty; and `items`, the values that it returned, in their order.

`cache[key] = (; record..., metadata)` saves the record whole, with `metadata`, a vector that holds
the metadata of each item of the record in its order, and without `call`, which the cache adds, in place of the record that the cache had for
`key`. It throws and changes nothing when the cache cannot hold one of the metadata values. The
cache keeps the metadata in its file only: `read(cache.item_metadata)` gives the metadata of every
item, under its key. `get(cache, key, nothing)` gives the record, and `delete!(cache, key)` removes
it with the metadata of its items.
"""
const Record = @NamedTuple{
    call::Vector{Int64},
    revision::UInt64,
    result_revision::UInt64,
    item_revision::UInt64,
    type::Type,
    failure::String,
    items::Vector{SavedItem},
}

# The rows of the tables of the cache. The names of the fields are the columns of the table, and
# `R(database_row)` builds a row from a row that a query gives.

"""
One value that a computation returned: its key, the key of the computation, its id, its depth in
the pipeline, and its position among the values that the computation returned.
"""
struct ItemRow
    item::Int32
    computation::Int32
    id::String
    depth::Int8
    position::Int32
    label::String
    type_hex::String
    members_hex::Union{Nothing,String}
end

ItemRow(row)::ItemRow = ItemRow(Int32(row.item), Int32(row.computation), String(row.id),
    Int8(row.depth), Int32(row.position), String(row.label), String(row.type_hex), _null_to_nothing(row.members_hex))

"""The fields of a [`Record`](@ref) but its items, by the key of the computation."""
struct ComputationRow
    key::Int32
    call::Vector{Int64}
    revision::UInt64
    result_revision::UInt64
    item_revision::UInt64
    type_hex::String
    failure::String
end

ComputationRow(row)::ComputationRow = ComputationRow(Int32(row.key), Int64[x for x in row.call],
    UInt64(row.revision), UInt64(row.result_revision), UInt64(row.item_revision), String(row.type_hex),
    String(row.failure))

"""An argument of computations that is no key, by the key that [`argument_key!`](@ref) gave its text."""
struct ArgumentRow
    key::Int32
    text::String
end

ArgumentRow(row)::ArgumentRow = ArgumentRow(Int32(row.key), String(row.text))

# Identity

"""
    project_cache_identity(project_name, source) -> ProjectCacheIdentity

The identity of the cache of the project `project_name` on `source`. The cache file is
`databrowser/<project_name>/cache.duckdb` in the first Julia depot, so the name has to be one
directory name: an empty name, `.`, `..` or a name with a path separator is an `ArgumentError`.
"""
function project_cache_identity(
    project_name::AbstractString,
    source,
)::ProjectCacheIdentity
    name = String(project_name)
    isempty(name) && throw(ArgumentError("project name cannot be empty"))
    name in (".", "..") && throw(ArgumentError("project name '$name' is not a safe directory name"))
    (isabspath(name) || basename(name) != name || occursin('\\', name) || occursin('\0', name)) &&
        throw(ArgumentError(
            "project name '$name' must be one directory name without path separators",
        ))
    depot = isempty(DEPOT_PATH) ? homedir() : DEPOT_PATH[1]
    return ProjectCacheIdentity(
        name,
        id(source),
        label(source),
        joinpath(depot, "databrowser", name, "cache.duckdb"),
    )
end

# Connection + schema

"""
An open cache, in a DuckDB file or in memory. It keeps the [`Record`](@ref) of each computation in
memory, and numbers the computations, their values and the other arguments of computations, so that
each gets the same key in each session. It saves them to four tables, each with a store that writes
its rows in the background: the fields `computations`, `items`, `item_metadata` and `arguments`.
The records in memory leave out the metadata of the items, which only `item_metadata` holds.
Use `cache[key] = record`, `get(cache, key, nothing)`, `delete!(cache, key)` and `keys(cache)`.
"""
mutable struct CacheDB
    identity::ProjectCacheIdentity
    db::DuckDB.DB
    metrics::BuildMetrics
    computations::RowStore{Int32,ComputationRow}
    items::RowStore{Int32,ItemRow}
    item_metadata::WideRowStore{Int32}
    arguments::RowStore{Int32,ArgumentRow}
    ## Under `key_lock`: the records of the computations.
    records::Dict{Int32,Record}
    ## The key of each computation by its identity, the identity by key, and the keys given in this
    ## session.
    computation_keys::Dict{Vector{Int64},Int32}
    calls::Vector{Vector{Int64}}
    given::Set{Int32}
    ## The key of each value by the key of the computation that returned it and its id; and for each
    ## key, that computation, the id, and a hash of the id.
    item_keys::Dict{Tuple{Int32,String},Int32}
    item_identities::Vector{@NamedTuple{call::Int32, id::String, hash::UInt64}}
    ## The key of each argument by its text.
    argument_keys::Dict{String,Int32}
    ## The new keys of computations and of values: the keys below the next key that nothing had at
    ## opening, then the next key and up.
    free_computation_keys::Vector{Int32}
    next_computation_key::Int32
    free_item_keys::Vector{Int32}
    ## The keys of values that a record stopped returning since the last `unreturned!`, and the keys
    ## that `free_item_key!` freed, with the epoch it was given, until `reuse_item_keys!`.
    unreturned::Vector{Int32}
    freed::Vector{@NamedTuple{key::Int32, epoch::Int}}
    ## The keys of computations and of values that this session gave and that no table has yet:
    ## their rows are appended without first deleting them from the file.
    unwritten_computations::Set{Int32}
    unwritten_items::Set{Int32}
    key_lock::ReentrantLock
    ## The columns of item_metadata, with their DuckDB types, by metadata name, that the query
    ## view reads; the view is created again only when they change.
    query_view_signature::Vector{Pair{String,Vector{Tuple{String,String}}}}
end

# The cache files open in this process, with their database, or `nothing` while it opens. DuckDB's
# file lock keeps other processes out, but not a second open in the same process: two databases on
# one file both write its log, and the log then cannot be replayed.
const OPEN_FILES = Dict{String,Union{Nothing,DuckDB.DB}}()
const OPEN_FILES_LOCK = ReentrantLock()

"""Delete the DuckDB file at `path` and its write-ahead log, when the workspace rebuilds the cache."""
function _remove_cache_files!(path::AbstractString)::Nothing
    cache_path = String(path)
    for candidate in (cache_path, cache_path * ".wal")
        ispath(candidate) && rm(candidate; force=true)
    end
    return nothing
end

"""
    open_cache_db(identity, metrics=BuildMetrics(); rebuild=false, persistent=true) -> CacheDB

Open the cache file of `identity`, or create it. A file of another project or source is a
[`ProjectCacheError`](@ref), and a file written by an older version of DataBrowser is a
[`ProjectCacheSchemaError`](@ref). `rebuild=true` deletes the file first.
With `persistent=false`, the cache is a DuckDB database in memory, which moves what exceeds its
memory limit to a temporary directory of its own. The file of `identity` is then untouched, also
with `rebuild=true`, and closing the cache discards all of it.

A cache file can be open only once in a Julia session: opening it again before
[`close_cache_db!`](@ref) is an error.
"""
function open_cache_db(
    identity::ProjectCacheIdentity,
    metrics::BuildMetrics=BuildMetrics(),
    ;
    rebuild::Bool=false,
    persistent::Bool=true,
)::CacheDB
    path = abspath(identity.cache_path)
    persistent && @lock OPEN_FILES_LOCK begin
        haskey(OPEN_FILES, path) && error(
            "The cache $path is already open in this Julia session, by another workspace of project " *
            "\"$(identity.project_name)\". Close that workspace first.")
        OPEN_FILES[path] = nothing
    end
    db = try
        if persistent
            mkpath(dirname(path))
            rebuild && _remove_cache_files!(path)
        end
        ## A dynamic call: DuckDB reads its configuration as values of types unknown to the compiler,
        ## and packages loaded later invalidate that code, and with a static call the code here too.
        Base.invokelatest(DBInterface.connect, DuckDB.DB, persistent ? path : ":memory:")::DuckDB.DB
    catch
        persistent && @lock OPEN_FILES_LOCK delete!(OPEN_FILES, path)
        rethrow()
    end
    persistent && @lock OPEN_FILES_LOCK OPEN_FILES[path] = db
    connection = DBInterface.connect(db)
    ## The writer starts a task that writes the changes of the stores to the database. When opening
    ## fails, it closes with the stores that it has.
    writer = Writer(db)
    try
        try
            ## As in a `DuckDBStore`, queries run on DuckDB's own threads and on the calling thread.
            _run(connection, "SET external_threads = 1")
            _run(connection, "SET threads = $(Sys.CPU_THREADS)")
            _run(connection, _memory_limit_sql(CACHE_MEMORY_LIMIT_MIB[]))
            ## A database in memory moves what exceeds its memory limit to a directory of its own,
            ## removed when Julia exits.
            persistent || _run(connection, "SET temp_directory = '$(mktempdir())'")
            has_meta = only(_execute_on_duckdb_threads(connection,
                "SELECT COUNT(*) AS n FROM information_schema.tables " *
                "WHERE table_schema = 'main' AND table_name = 'meta'")).n > 0
            meta = has_meta ? _load_meta(connection) : Dict{String,String}()
            isempty(meta) || _validate_meta(meta, identity)
            ensure_schema!(connection)
            isempty(meta) && _write_meta_header!(connection, identity)
        finally
            DBInterface.close!(connection)
        end
        computations = RowStore{Int32,ComputationRow}(writer, "computations", ("key",))
        items = RowStore{Int32,ItemRow}(writer, "items", ("item",))
        item_metadata = WideRowStore{Int32}(writer, "item_metadata", "item")
        arguments = RowStore{Int32,ArgumentRow}(writer, "arguments", ("key",))
        ## A type that no longer exists, as after a rename, reads as `Union{}`.
        types = Dict{String,Type}()
        type(hex) = get!(() -> try _deserialize_type(hex) catch; Union{} end, types, hex)
        records = Dict{Int32,Record}(key => (; row.call, row.revision, row.result_revision, row.item_revision,
            type=type(row.type_hex), row.failure, items=SavedItem[]) for (key, row) in read(computations))
        saved_items = sort!(collect(values(read(items))); by=row -> row.position)
        identities = Vector{@NamedTuple{call::Int32, id::String, hash::UInt64}}(undef, maximum(row -> row.item, saved_items; init=Int32(0)))
        fill!(identities, (; call=Int32(0), id="", hash=UInt64(0)))
        item_keys = Dict{Tuple{Int32,String},Int32}()
        ## TODO: the cache writes the items of a computation and its record apart, so after a crash,
        ## a computation can come back with fewer items than it returned.
        for row in saved_items
            item_keys[(row.computation, row.id)] = row.item
            identities[row.item] = (; call=row.computation, row.id, hash=hash(row.id))
            haskey(records, row.computation) && push!(records[row.computation].items, (; key=row.item, row.depth,
                row.label, type=type(row.type_hex), members=_deserialize_hex(row.members_hex)))
        end
        used = Set{Int32}(keys(records))
        next_computation_key = maximum(used; init=Int32(0)) + Int32(1)
        cache = CacheDB(
            identity,
            db,
            metrics,
            computations,
            items,
            item_metadata,
            arguments,
            records,
            Dict{Vector{Int64},Int32}(record.call => key for (key, record) in records),
            [haskey(records, key) ? records[key].call : Int64[] for key in Int32(1):next_computation_key - Int32(1)],
            Set{Int32}(),
            item_keys,
            identities,
            Dict{String,Int32}(row.text => key for (key, row) in read(arguments)),
            ## Reversed, so that `pop!` gives the smallest first.
            reverse!(setdiff(Int32(1):next_computation_key - Int32(1), used)),
            next_computation_key,
            reverse!(Int32[key for key in eachindex(identities) if identities[key].call == 0]),
            Int32[],
            @NamedTuple{key::Int32, epoch::Int}[],
            Set{Int32}(),
            Set{Int32}(),
            ReentrantLock(),
            Pair{String,Vector{Tuple{String,String}}}[],
        )
        ## The cache forgets a record with a type that no longer exists: its computation runs again.
        foreach(key -> delete!(cache, key), [key for (key, record) in records
            if Union{} in (record.type, (item.type for item in record.items)...)])
        return cache
    catch
        try
            close!(writer)
        catch
        end
        DBInterface.close!(db)
        persistent && @lock OPEN_FILES_LOCK delete!(OPEN_FILES, path)
        rethrow()
    end
end

"""
    computation_key!(cache, call) -> Int32

The key of a computation whose identity is `call`: the key that the cache kept for `call`, the first
time a session asks for it; otherwise a new key. The identity is a vector of numbers, one for the
function and each argument, as DataBrowserCore makes it from the keys of computations, of values
and of arguments (see [`argument_key!`](@ref)). A key is never given twice in one session, so a
second row with the same identity, or a row that was removed and is added again, gets a new key.
"""
function computation_key!(cache::CacheDB, call::Vector{Int64})::Int32
    @lock cache.key_lock begin
        key = get(cache.computation_keys, call, Int32(0))
        if key == 0 || key in cache.given
            key = isempty(cache.free_computation_keys) ? (cache.next_computation_key += Int32(1)) - Int32(1) :
                pop!(cache.free_computation_keys)
            cache.computation_keys[call] = key
            length(cache.calls) < key && resize!(cache.calls, key)
            cache.calls[key] = call
            push!(cache.unwritten_computations, key)
        end
        push!(cache.given, key)
        return key
    end
end

"""
    argument_key!(cache, text) -> Int32

The key of an argument of computations that is neither a computation nor one of its values, such as
a source item, by `text`, which names it in each session, such as the id of the source item. A key
stays the same while the cache file exists.
"""
argument_key!(cache::CacheDB, text::AbstractString)::Int32 = @lock cache.key_lock get!(cache.argument_keys, text) do
    key = Int32(length(cache.argument_keys) + 1)
    append!(cache.arguments, key, ArgumentRow(key, text))
    key
end

"""
    item_key!(cache, computation, id) -> Int32

The key of the value with id `id` that the computation with key `computation` returns. A value keeps
its key while the cache keeps the record of its computation, or until [`free_item_key!`](@ref)
frees it; its metadata is kept under that key.
"""
function item_key!(cache::CacheDB, computation::Integer, id::AbstractString)::Int32
    @lock cache.key_lock get!(cache.item_keys, (Int32(computation), id)) do
        identity = (; call=Int32(computation), id=String(id), hash=hash(id))
        key = isempty(cache.free_item_keys) ? Int32(length(push!(cache.item_identities, identity))) :
            pop!(cache.free_item_keys)
        cache.item_identities[key] = identity
        push!(cache.unwritten_items, key)
        key
    end
end

"""
    unreturned!(cache) -> Vector{Int32}

The keys of the values that a record of `cache` returned and no longer returns, because the record
was replaced or deleted since the last call.
"""
unreturned!(cache::CacheDB)::Vector{Int32} = @lock cache.key_lock (keys = cache.unreturned; cache.unreturned = Int32[]; keys)

"""
    free_item_key!(cache, item, epoch) -> Bool

Free the key `item` of a value when no record of `cache` returns that value, and return whether it
did: its computation no longer gets it from [`item_key!`](@ref), and the value keeps its identity
until [`reuse_item_keys!`](@ref) gives the key to another value. The caller makes sure that no
computation in the workspace takes the value. `epoch` is a number of the caller that rises over time.
"""
function free_item_key!(cache::CacheDB, item::Integer, epoch::Int)::Bool
    @lock cache.key_lock begin
        identity = cache.item_identities[item]
        ## A key that was freed, or that the computation got again for the same id, stays.
        get(cache.item_keys, (identity.call, identity.id), Int32(0)) == item || return false
        record = get(cache.records, identity.call, nothing)
        record === nothing || all(x -> x.key != item, record.items) || return false
        delete!(cache.item_keys, (identity.call, identity.id))
        delete!(cache.unwritten_items, Int32(item))
        push!(cache.freed, (; key=Int32(item), epoch))
        return true
    end
end

"""
    reuse_item_keys!(cache, oldest) -> Vector{Int32}

Give [`item_key!`](@ref) again the keys that [`free_item_key!`](@ref) freed with an epoch below
`oldest`, and return them.
"""
function reuse_item_keys!(cache::CacheDB, oldest::Int)::Vector{Int32}
    @lock cache.key_lock begin
        count = something(findfirst(x -> x.epoch >= oldest, cache.freed), length(cache.freed) + 1) - 1
        reused = Int32[x.key for x in view(cache.freed, 1:count)]
        deleteat!(cache.freed, 1:count)
        foreach(key -> cache.item_identities[key] = (; call=Int32(0), id="", hash=UInt64(0)), reused)
        append!(cache.free_item_keys, reused)
        return reused
    end
end

"""
    item_identity(cache, item) -> (; call, id, hash)

The key of the computation that returned the value with key `item`, its id, and the hash of its id.
"""
item_identity(cache::CacheDB, item::Integer) = @lock cache.key_lock cache.item_identities[item]

_weight(data)::Int = Tables.istable(data) ? _payload_rows(data) : 1

"""Create the cache tables if they do not already exist."""
function ensure_schema!(connection)::Nothing
    _run(connection, """
        CREATE TABLE IF NOT EXISTS meta(
            key TEXT PRIMARY KEY,
            value TEXT)
    """)
    _run(connection, create_table_sql(ItemRow, "items", (:item,)))
    _run(connection, create_table_sql(ComputationRow, "computations", (:key,)))
    _run(connection, create_table_sql(ArgumentRow, "arguments", (:key,)))
    _run(connection, """
        CREATE TABLE IF NOT EXISTS wide_columns(
            table_name TEXT,
            column_name TEXT,
            metadata_name TEXT,
            julia_type TEXT,
            sql_type TEXT,
            PRIMARY KEY (table_name, column_name))
    """)
    _run(connection, "CREATE TABLE IF NOT EXISTS item_metadata(item INTEGER PRIMARY KEY)")
    return nothing
end

# Saving, reading and removing records. A record goes to the tables `computations`, one row for
# each record, `items`, one row for each item it gave, and `item_metadata`, the metadata of each
# item.

function Base.setindex!(cache::CacheDB, record::NamedTuple, key::Integer)::Record
    metadata, key, started = record.metadata::Vector{Dict{Symbol,Any}}, Int32(key), time_ns()
    call = @lock cache.key_lock cache.calls[key]
    record = convert(Record, (; call, Base.structdiff(record, NamedTuple{(:metadata,)})...))
    length(metadata) == length(record.items) || throw(ArgumentError("one metadata dictionary is needed for each item"))
    fresh_items = @lock cache.key_lock Int32[item.key for item in record.items if item.key in cache.unwritten_items]
    ## The metadata goes first: it is the only part that the cache may refuse.
    edit!(cache.item_metadata, [item.key => values for (item, values) in zip(record.items, metadata)]; fresh=fresh_items)
    record_cache_phase!(cache.metrics.metadata_write_ns, cache.metrics.metadata_writes, started)
    started = time_ns()
    before, fresh = @lock cache.key_lock begin
        setdiff!(cache.unwritten_items, fresh_items)
        before = get(cache.records, key, nothing)
        cache.records[key] = record
        before, key in cache.unwritten_computations && (delete!(cache.unwritten_computations, key); true)
    end
    if before !== nothing
        for item in before.items
            any(other -> other.key == item.key, record.items) && continue
            delete!(cache.items, item.key)
            delete!(cache.item_metadata, item.key)
            @lock cache.key_lock push!(cache.unreturned, item.key)
        end
    end
    for (position, item) in enumerate(record.items)
        (item.key in fresh_items ? append! : edit!)(cache.items, item.key, ItemRow(item.key, key,
            item_identity(cache, item.key).id, item.depth, position, item.label, _serialize_type(item.type), _serialize_hex(item.members)))
    end
    (fresh ? append! : edit!)(cache.computations, key, ComputationRow(key, record.call,
        record.revision, record.result_revision, record.item_revision, _serialize_type(record.type), record.failure))
    record_cache_phase!(cache.metrics.item_write_ns, cache.metrics.item_writes, started)
    return record
end

Base.get(cache::CacheDB, key::Integer, default) = @lock cache.key_lock get(cache.records, Int32(key), default)

"""The keys of the computations that have a [`Record`](@ref) in `cache`."""
Base.keys(cache::CacheDB)::Vector{Int32} = @lock cache.key_lock collect(keys(cache.records))

function Base.delete!(cache::CacheDB, key::Integer)::CacheDB
    record = @lock cache.key_lock pop!(cache.records, Int32(key), nothing)
    record === nothing && return cache
    for item in record.items
        delete!(cache.items, item.key)
        delete!(cache.item_metadata, item.key)
    end
    @lock cache.key_lock append!(cache.unreturned, (item.key for item in record.items))
    delete!(cache.computations, Int32(key))
    return cache
end

"""Every store of `cache`."""
cache_stores(cache::CacheDB) = (cache.computations, cache.items, cache.item_metadata, cache.arguments)

"""
    cache_pending_counts(cache) -> (; items, rows)

The number of keys and of rows that wait to be written to the file, or are being written, over
every store of `cache` at the same moment.
"""
function cache_pending_counts(cache::CacheDB)::NamedTuple{(:items, :rows),Tuple{Int,Int}}
    buffers = cache_stores(cache)
    ## Every store is locked before any is read. No other code holds two of these locks.
    foreach(buffer -> lock(buffer.writer.condition), buffers)
    try
        return (
            items=sum(length(buffer.queued) + length(buffer.writing) for buffer in buffers),
            rows=sum(buffer.queued_weight + buffer.writing_weight for buffer in buffers),
        )
    finally
        foreach(buffer -> unlock(buffer.writer.condition), buffers)
    end
end

"""
    cache_has_pending_writes(cache) -> Bool

Whether a store of `cache` has changes that wait to be written to the file, or are being written.
"""
function cache_has_pending_writes(cache::CacheDB)::Bool
    pending = cache_pending_counts(cache)
    return pending.items > 0 || pending.rows > 0
end

"""
    close_cache_db!(cache)

Write what waits in the stores of `cache`, move the write-ahead log into the file, and close it.
"""
function close_cache_db!(cachedb::CacheDB)::Nothing
    failures = Any[]
    try
        close!(cachedb.computations.writer)
    catch error
        push!(failures, error)
    end
    try
        connection = DBInterface.connect(cachedb.db)
        try
            _run(connection, "CHECKPOINT")
        finally
            DBInterface.close!(connection)
            DBInterface.close!(cachedb.db)
            @lock OPEN_FILES_LOCK begin
                path = abspath(cachedb.identity.cache_path)
                get(OPEN_FILES, path, nothing) === cachedb.db && delete!(OPEN_FILES, path)
            end
        end
    catch error
        push!(failures, error)
    end
    isempty(failures) || throw(CompositeException(failures))
    return nothing
end

# Encoding helpers

"""The bytes of `value`, as Julia's `Serialization` writes it."""
function _serialize_bytes(value)::Vector{UInt8}
    io = IOBuffer()
    serialize(io, value)
    return take!(io)
end

"""Hex-encode any value for a TEXT column, or `nothing` (SQL NULL) when absent."""
_serialize_hex(value) = value === nothing ? nothing : bytes2hex(_serialize_bytes(value))

"""Deserialize a hex-text cell back to its value (or `nothing` for SQL NULL)."""
function _deserialize_hex(value)
    (value === nothing || ismissing(value)) && return nothing
    ## A dynamic call: a package loaded later that invalidates `deserialize` then does not invalidate the
    ## compiled code that reads the cache.
    return Base.invokelatest(deserialize, IOBuffer(hex2bytes(String(value))))
end

# A record holds a type itself, and only the file holds it as text. Julia's `Serialization` writes a
# type by its module path and the UUID of its package, and finds it again through the package
# system, which works for any type of the project: with parameters, nested, or from any module.
# Each type is serialized once per session: a type that Revise defines again is another object.
const SERIALIZED_TYPES = Base.Lockable(IdDict{Type,String}())
_serialize_type(T::Type)::String =
    @lock SERIALIZED_TYPES get!(() -> something(_serialize_hex(T)), SERIALIZED_TYPES[], T)
_deserialize_type(value)::Type = _deserialize_hex(value)

"""Map a SQL NULL (`missing`) to `nothing`, passing other values through."""
_null_to_nothing(value) = ismissing(value) ? nothing : value

"""Write the schema version and the identity of a new cache file, in one transaction."""
function _write_meta_header!(connection, identity::ProjectCacheIdentity)::Nothing
    _transaction(connection) do
        for (key, value) in (
            "schema_version" => string(PROJECT_CACHE_SCHEMA_VERSION),
            "project_name" => identity.project_name,
            "source_id" => identity.source_id,
            "source_label" => identity.source_label,
        )
            _run(connection, "INSERT INTO meta VALUES (?, ?)", (key, value))
        end
    end
    return nothing
end

"""The schema version and the identity that the cache file saved."""
function _load_meta(connection)::Dict{String,String}
    return Dict{String,String}(String(row.key) => String(row.value)
        for row in _execute_on_duckdb_threads(connection, "SELECT key, value FROM meta"))
end

"""Throw when the cache file has another schema version, project or source than `identity`."""
function _validate_meta(meta::Dict{String,String}, identity::ProjectCacheIdentity)::Nothing
    get(meta, "schema_version", "") == string(PROJECT_CACHE_SCHEMA_VERSION) ||
        throw(ProjectCacheSchemaError(
            identity.cache_path,
            "cache schema is out of date; pass rebuild=true to discard and rebuild it",
        ))
    cached_project = get(meta, "project_name", "")
    cached_project == identity.project_name || throw(ProjectCacheError(
        identity.cache_path,
        "cache belongs to project '$cached_project', not '$(identity.project_name)'",
    ))
    cached_source = get(meta, "source_id", "")
    cached_source == identity.source_id || throw(ProjectCacheError(
        identity.cache_path,
        "project '$(identity.project_name)' is cached for source '$cached_source', not " *
        "'$(identity.source_id)'; use Rebuild Cache to replace it",
    ))
    return nothing
end

# Query surface

"""
    query_items(cache, predicate) -> Vector{String}

The ids of the values for which the SQL condition `predicate` holds. The condition runs over the latest version of each value (see
DataBrowserCore): the columns `id`, `label` and `type_hex`,
and one column per metadata name that project code gave the values. The query reads what is written
to disk, so a value from the last 2 seconds may be missing.
"""
function query_items(cache::CacheDB, predicate::AbstractString)::Vector{String}
    _ensure_items_view!(cache)
    connection = DBInterface.connect(cache.db)
    try
        return String[String(row.id) for row in _execute_on_duckdb_threads(
            connection, "SELECT id FROM mb_item_query WHERE $(predicate)")]
    finally
        DBInterface.close!(connection)
    end
end

"""
Create again the view that `query_items` reads, when `item_metadata` has other columns. The view
has one column for each metadata name: the column of its one type, or the first value among the
columns of its types, in a DuckDB type that holds all of them, such as `DOUBLE` for an `Int` and a
`Float64`, or else as text.
"""
function _ensure_items_view!(cache::CacheDB)::Nothing
    connection = DBInterface.connect(cache.db)
    try
        ## The registry gets each column in the transaction that adds it to the table.
        columns = Dict{String,Vector{Tuple{String,String}}}()
        for row in _execute_on_duckdb_threads(connection, """
            SELECT column_name, metadata_name, sql_type FROM wide_columns
            WHERE table_name = 'item_metadata' ORDER BY column_name
        """)
            push!(get!(columns, String(row.metadata_name), Tuple{String,String}[]),
                (String(row.column_name), String(row.sql_type)))
        end
        signature = sort!(collect(columns); by=first)
        ## The view is replaced in one statement, so a query on another task always finds it.
        lock(cache.key_lock) do
            signature == cache.query_view_signature && return nothing
            selected = map(signature) do (name, typed)
                quoted = [_quote_identifier(column) for (column, _) in typed]
                length(typed) == 1 && return "$(only(quoted)) AS $(_quote_identifier(name))"
                ## DuckDB refuses a `COALESCE` of types without a common type, such as BIGINT and
                ## VARCHAR.
                common = try
                    _run(connection, "SELECT COALESCE(" * join(["NULL::$sql" for (_, sql) in typed], ", ") * ")")
                    true
                catch
                    false
                end
                parts = common ? quoted : ["CAST($column AS VARCHAR)" for column in quoted]
                return "COALESCE(" * join(parts, ", ") * ") AS $(_quote_identifier(name))"
            end
            _run(connection, """
                CREATE OR REPLACE VIEW mb_item_query AS
                SELECT items.* EXCLUDE (item, computation, depth, position, members_hex)
                    $(join([", " * column for column in selected]))
                FROM items LEFT JOIN item_metadata USING (item)
                QUALIFY row_number() OVER (PARTITION BY id ORDER BY depth DESC) = 1
            """)
            cache.query_view_signature = signature
        end
    finally
        DBInterface.close!(connection)
    end
    return nothing
end
