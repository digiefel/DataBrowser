"""
The limit, in MiB, of the memory in which DuckDB keeps the pages it read from the file of a
`DuckDBStore`. Without it, DuckDB keeps them up to most of the memory of the computer, for as long
as the workspace is open. The store writes in batches of limited size, so a smaller limit keeps a
large file out of swap and does not slow down a scan. Set it with [`set_cache_memory_limit!`](@ref);
a new limit applies to the files opened afterwards.
"""
const CACHE_MEMORY_LIMIT_MIB = Ref(1024)

_memory_limit_sql(mib::Integer)::String = "SET memory_limit = '$(Int(mib)) MiB'"

"""
    set_cache_memory_limit!(mib) -> Int

Set to `mib` the limit, in MiB, of the memory in which DuckDB keeps the pages it read from each
`DuckDBStore` file opened afterwards. The default is 1024 MiB.
"""
function set_cache_memory_limit!(mib::Integer)::Int
    mib >= 1 || throw(ArgumentError("cache memory limit must be at least 1 MiB"))
    return CACHE_MEMORY_LIMIT_MIB[] = Int(mib)
end

"""
Error thrown when the file of a `DuckDBStore` was written by an older version of DataBrowser whose
tables have another layout. Opening the workspace with `rebuild=true` deletes the file and starts
it over.
"""
struct ProjectCacheSchemaError <: Exception
    path::String
    message::String
end

Base.showerror(io::IO, err::ProjectCacheSchemaError)::Nothing =
    print(io, "Invalid store file $(err.path): $(err.message)")

"""Delete the DuckDB file at `path` and its write-ahead log, when the workspace rebuilds it."""
function _remove_cache_files!(path::AbstractString)::Nothing
    for candidate in (path, path * ".wal")
        ispath(candidate) && rm(candidate; force=true)
    end
    return nothing
end

_weight(data)::Int = Tables.istable(data) ? _payload_rows(data) : 1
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

# A store keeps the type of a value as text. Julia's `Serialization` writes a
# type by its module path and the UUID of its package, and finds it again through the package
# system, which works for any type of the project: with parameters, nested, or from any module.
# Each type is serialized once per session: a type that Revise defines again is another object.
const SERIALIZED_TYPES = Base.Lockable(IdDict{Type,String}())
_serialize_type(T::Type)::String =
    @lock SERIALIZED_TYPES get!(() -> something(_serialize_hex(T)), SERIALIZED_TYPES[], T)
_deserialize_type(value)::Type = _deserialize_hex(value)

"""An item that a `DuckDBStore` keeps: its key in the file, the name of its type and its revision;
its id; and its serialized type."""
struct StoredShell
    type::String
    revision::UInt64
    id::String
    type_hex::String
end
StoredShell(row)::StoredShell = StoredShell(String(row.type), UInt64(row.revision), String(row.id), String(row.type_hex))

"""
    DuckDBStore(path)

Store values in the DuckDB file at `path`, so they remain available when the workspace opens
again. The store keeps the metadata of each item in columns that DuckDB queries can read, one for
each metadata name, of the type of its values. It keeps the data of an item as DuckDB columns when
the data is a table (a Tables.jl table whose columns DuckDB can hold), and any other data with
Julia's `Serialization`. Reading an item rebuilds it with `reconstruct` from its id, data and
metadata. The store serializes the whole value when it is not an item, such as a number, or when
`reconstruct` gives `nothing` for it, as for a `SourceGroup`.

`write` only adds the value to a queue, and never waits: when the store saves more slowly than the
workspace computes, saving only ends later. A task of the store takes the values from the queue: it
splits each item into its metadata and its data, serializes the data or measures the table, and adds
them to the queues of the file. Until then, `read` gives a copy of the value from the queue. Another task, the writer of the
file, writes the queues to the file in batches of limited size. When a write fails, as when DuckDB
runs out of memory, the store logs the error once and writes nothing more to the file until the
workspace opens again: the values it lacks are then computed again.

For each type of value whose data it serializes, the store warns once: another Julia version may
fail to read that data back, and DuckDB queries cannot read it. A value that the running Julia
version cannot read back counts as missing, so Core computes it again.

When a metadata value cannot be saved in a column, or has another type than the values written
before under its name, the store logs the error and drops the item, which then counts as missing.
Recently written or read values also stay in
memory, as in [`MemoryStore`](@ref).

While a store is open on `path`, `DuckDBStore(path)` returns that store, so several item types can
share one file. `close` closes it for all of them; closing it again does nothing.

A file written by an older version of DataBrowser, whose tables have another layout, is refused
with a `ProjectCacheSchemaError`. A workspace opened with `rebuild=true`
deletes such a file and starts it over.
"""
# A value serialized whole, or the data of an item: the id is `missing` for a value that is not an item.
const SerializedRow = @NamedTuple{type::String, revision::UInt64, id::Union{Missing,String}, value::Vector{UInt8}}

mutable struct DuckDBStore <: DataBrowserAPI.AbstractStore
    path::String
    ## Held for `queue.pending`, `serialized`, `serialized_ids`, `shells` and `metadata`; the table
    ## store has its own lock.
    lock::ReentrantLock
    database::DuckDB.DB
    serialized::DuckDB.Connection
    ## The values given to `write` that `prepare!` has not added to the stores below yet.
    queue::WriteQueue
    ## The task that writes the changes of the four stores below to the file.
    writer::Writer
    ## The ids in `stored_values`, so that writes and lookups need no query.
    serialized_ids::Set{StoredKey}
    serialized_rows::RowStore{StoredKey,SerializedRow}
    tables::TabularFamilyStore
    shell_rows::RowStore{StoredKey,StoredShell}
    ## The id and the type of each item.
    shells::Dict{StoredKey,StoredShell}
    metadata_rows::WideRowStore{StoredKey}
    ## The metadata of each item.
    metadata::Dict{StoredKey,Dict{Symbol,Any}}
    ## Recently written items, by their key in the file.
    recent::RecentValues{StoredKey,Any}
end

const OPEN_STORES = (lock=ReentrantLock(), paths=Dict{String,DuckDBStore}())

# The layout of the tables of a store file. Raise it with each change of the layout that the code of
# the previous one cannot read: files written before are then refused.
const DUCKDB_STORE_VERSION = 3

function DuckDBStore(path::AbstractString)
    path = abspath(path)
    @lock OPEN_STORES.lock get!(OPEN_STORES.paths, path) do
        open_duckdb_store(path)
    end
end

function open_duckdb_store(path::String)
    mkpath(dirname(path))
    database = DuckDB.DB(path)
    serialized = DBInterface.connect(database)
    ## DuckDB.jl lets DuckDB run queries only on Julia tasks, one per Julia thread. With one
    ## external thread, DuckDB runs its own threads on the other cores, which every query uses
    ## (see `_execute_on_duckdb_threads`).
    _run(serialized, "SET external_threads = 1")
    _run(serialized, "SET threads = $(Sys.CPU_THREADS)")
    ## The buffer of the pages that DuckDB read has the limit of the cache: without it, DuckDB keeps
    ## them up to most of the memory of the computer.
    _run(serialized, _memory_limit_sql(CACHE_MEMORY_LIMIT_MIB[]))
    ## A file that holds values of another layout is refused before anything reads or writes it.
    tables = Set(String(row.table_name) for row in
        _execute_on_duckdb_threads(serialized, "SELECT table_name FROM information_schema.tables"))
    if "stored_values" in tables
        version = "store_version" in tables ?
            only([row.version for row in _execute_on_duckdb_threads(serialized, "SELECT version FROM store_version")]) : 0
        if !isequal(version, DUCKDB_STORE_VERSION)
            DBInterface.close!(serialized)
            DBInterface.close!(database)
            throw(ProjectCacheSchemaError(path, "store file is out of date; pass rebuild=true to discard and rebuild it"))
        end
    else
        _run(serialized, "CREATE OR REPLACE TABLE store_version AS SELECT $DUCKDB_STORE_VERSION AS version")
    end
    _run(serialized, "CREATE TABLE IF NOT EXISTS stored_values (type VARCHAR, revision UBIGINT, id VARCHAR, " *
        "value BLOB NOT NULL, PRIMARY KEY (type, revision))")
    _run(serialized, create_table_sql(StoredShell, "stored_item_types", (:type, :revision)))
    _run(serialized, "CREATE TABLE IF NOT EXISTS stored_item_metadata (type VARCHAR, revision UBIGINT, PRIMARY KEY (type, revision))")
    _run(serialized, "CREATE TABLE IF NOT EXISTS wide_columns(table_name TEXT, column_name TEXT, " *
        "metadata_name TEXT, julia_type TEXT, sql_type TEXT, PRIMARY KEY (table_name, column_name))")
    writer = Writer(database)
    shell_rows = RowStore{StoredKey,StoredShell}(writer, "stored_item_types", ("type", "revision"))
    metadata_rows = WideRowStore{StoredKey}(writer, "stored_item_metadata", ("type", "revision"))
    serialized_ids = Set{StoredKey}((String(row.type), UInt64(row.revision))
        for row in _execute_on_duckdb_threads(serialized, "SELECT type, revision FROM stored_values"))
    ## DuckDB holds the serialized values of a write in memory until the write ends: one write takes
    ## at most a sixteenth of the memory limit of DuckDB.
    lock = ReentrantLock()
    store = DuckDBStore(path, lock, database, serialized, WriteQueue(lock), writer, serialized_ids,
        RowStore{StoredKey,SerializedRow}(writer, "stored_values", ("type", "revision");
            weight_limit=CACHE_MEMORY_LIMIT_MIB[] * 2^20 ÷ 16),
        TabularFamilyStore(writer; weight_limit=CACHE_BUFFER_ROW_LIMIT),
        shell_rows, read(shell_rows), metadata_rows, read(metadata_rows),
        RecentValues{StoredKey,Any}())
    start!(store.queue, store)
    return store
end

# The key under which the file and `recent` keep the item of type `T` and revision `key`. Each
# thread keeps the name of each type in `TYPE_TEXTS`: printing a type can take hundreds of
# microseconds, and one lock for all threads would make them wait for each other.
# FIXME: `string(T)` depends on the modules that Main uses ("DataFrame" after `using DataFrames`,
# else "DataFrames.DataFrame"), so a value written in another session may count as missing.
const TYPE_TEXTS = OncePerThread{IdDict{Type,String}}(() -> IdDict{Type,String}())
function stored_key(::Type{T}, key::Integer)::StoredKey where {T}
    text = get(TYPE_TEXTS(), T, nothing)
    if text === nothing
        text = string(T)
        ## Printing may move the task to another thread, so the texts are taken again.
        TYPE_TEXTS()[T] = text
    end
    return (text, UInt64(key))
end

Base.write(store::DuckDBStore, key::Integer, value) = put!(store.queue, UInt64(key), value)

# Add `value`, given to `write` under `key`, to the stores of the file and to `recent`, unless a later
# `write` or a `delete!` of its key replaced it in the queue.
function prepare!(store::DuckDBStore, key::UInt64, value)::Nothing
    waiting(store.queue, key, value) || return nothing
    stored = stored_key(typeof(value), key)
    item = value isa DataBrowserAPI.AbstractDataItem
    try
        data = item ? DataBrowserAPI.data(value) : value
        given = item ? metadata_dict(metadata(value)) : nothing
        ## An item that `reconstruct` cannot rebuild from its id, data and metadata, as a
        ## `SourceGroup`, is kept whole, as a value that is not an item: all of it is data, with no
        ## metadata.
        item = item && DataBrowserAPI.reconstruct(typeof(value), id(value), data, given) !== nothing
        table = item && can_store_payload(data)
        if !table
            buffer = IOBuffer()
            serialize(buffer, item ? data : value)
            bytes = take!(buffer)
        end
        @lock store.lock begin
            waiting(store.queue, key, value) || return nothing
            ## The value replaces what was written before under its key. After this deletion,
            ## `append!` writes a new key to the file without first deleting it there.
            fresh = haskey(store.metadata, stored) ? () : (stored,)
            delete!(store, stored)
            if item
                ## TODO: when a code change gives a metadata name values of another type, each
                ## write of the new values fails until the file is deleted. The column should take
                ## the new type; the workspace cache and the metadata of the workspace in memory
                ## keep the first type of a name too.
                edit!(store.metadata_rows, [stored => given]; fresh)
                store.metadata[stored] = given
                shell = StoredShell(stored..., String(id(value)), _serialize_type(typeof(value)))
                append!(store.shell_rows, stored, shell)
                store.shells[stored] = shell
            end
            if table
                append!(store.tables, stored, data)
            else
                append!(store.serialized_rows, stored, SerializedRow((stored...,
                    value isa DataBrowserAPI.AbstractDataItem ? String(id(value)) : missing, bytes)))
                push!(store.serialized_ids, stored)
            end
            append!(store.recent, stored, value)
            delete!(store.queue, typeof(value), key)
        end
        ## `maxlog` limits the messages of each `_id`, so each type gives one warning.
        table || @warn("DuckDBStore keeps the data of $(typeof(value)) values with Julia's " *
            "Serialization: another Julia version may fail to read it back, and DuckDB queries " *
            "cannot read it", maxlog=1, _id=(DuckDBStore, typeof(value)))
    catch error
        ## The value counts as missing, so the workspace computes it again when it needs it.
        @lock store.lock begin
            waiting(store.queue, key, value) && delete!(store.queue, typeof(value), key)
            delete!(store, stored)
        end
        @error("DuckDBStore failed to save a value of type $(typeof(value)): it counts as missing",
            exception=(error, catch_backtrace()), maxlog=1, _id=(prepare!, typeof(value)))
    end
    return nothing
end

# Tables are read with one query per column shape, and other data with one query per
# `READ_BATCH_IDS` keys.
function Base.read(store::DuckDBStore, ::Type{T}, keys::AbstractVector)::Vector{Union{Nothing,T}} where {T}
    stored = [stored_key(T, key) for key in keys]
    items = Vector{Union{Nothing,T}}(nothing, length(stored))
    tables = Pair{Int,StoredShell}[]
    ## The shell of an item whose data was serialized, or `nothing` for a value serialized whole.
    serialized = Pair{Int,Union{Nothing,StoredShell}}[]
    for (position, key) in pairs(stored)
        ## A value that waits in the queue is newer than the one in `recent`.
        found = read_hit(store.queue, T, UInt64(keys[position]))
        if found !== nothing
            items[position] = something(found)
            continue
        end
        recent = read_hit(store.recent, key)
        if recent !== nothing
            something(recent) isa T && (items[position] = something(recent))
            continue
        end
        @lock store.lock begin
            shell = get(store.shells, key, nothing)
            if key in store.serialized_ids
                push!(serialized, position => shell)
            elseif shell !== nothing
                push!(tables, position => shell)
            end
        end
    end
    ## A value read from the file is new, so the caller may change it; it is not kept in memory.
    if !isempty(tables)
        found = read(store.tables, [stored[position] for (position, _) in tables])
        for (position, shell) in tables
            data = get(found, stored[position], nothing)
            data === nothing && continue
            item = _rebuilt(store, shell, data)
            item isa T && (items[position] = item)
        end
    end
    for batch in Iterators.partition(serialized, READ_BATCH_IDS)
        found = _read_serialized(store, [stored[position] for (position, _) in batch])
        for (position, shell) in batch
            ## The data of an item can be `nothing`.
            haskey(found, stored[position]) || continue
            data = found[stored[position]]
            item = shell === nothing ? data : _rebuilt(store, shell, data)
            item isa T && (items[position] = item)
        end
    end
    return items
end

const READ_BATCH_IDS = 1_000

# A serialized value weighs its bytes in the queue of `stored_values`.
_weight(row::SerializedRow)::Int = length(row.value)

# The item of `shell`, rebuilt from `data` and its metadata, or `nothing` when it was deleted
# meanwhile.
function _rebuilt(store::DuckDBStore, shell::StoredShell, data)
    given = @lock store.lock get(store.metadata, (shell.type, shell.revision), nothing)
    given === nothing && return nothing
    try
        ## A copy of the metadata, so that a reader that changes the item never changes the store.
        return DataBrowserAPI.reconstruct(_deserialize_type(shell.type_hex), shell.id, data,
            Base.invokelatest(deepcopy, given))
    catch
        ## Written by another Julia or package version: compute it again.
        return nothing
    end
end

# The values in `stored_values` under `keys`, by key: the data of items, and values serialized
# whole. A value that waits to be written comes from the queue of `serialized_rows`.
function _read_serialized(store::DuckDBStore, keys::Vector{StoredKey})::Dict{StoredKey,Any}
    found = Dict{StoredKey,Any}()
    @lock store.lock begin
        rows, bytes, written = store.serialized_rows, Dict{StoredKey,Vector{UInt8}}(), StoredKey[]
        lock(rows.writer.condition) do
            for key in keys
                waiting, row = _read_mutation(rows.queued, key)
                waiting || ((waiting, row) = _read_mutation(rows.writing, key))
                waiting ? (row === nothing || (bytes[key] = row.value)) : push!(written, key)
            end
        end
        ## One query for each type.
        for type in unique(first.(written))
            revisions = [revision for (other, revision) in written if other == type]
            sql = "SELECT revision, value FROM stored_values WHERE type = ? AND revision IN (" *
                join(fill("?", length(revisions)), ", ") * ")"
            for row in _execute_on_duckdb_threads(store.serialized, sql, Any[type; revisions])
                bytes[(type, UInt64(row.revision))] = row.value
            end
        end
        for (key, value) in bytes
            try
                found[key] = deserialize(IOBuffer(value))
            catch
                ## Written by another Julia or package version: compute it again.
                delete!(store, key)
            end
        end
    end
    return found
end

function Base.haskey(store::DuckDBStore, ::Type{T}, key::Integer)::Bool where {T}
    stored = stored_key(T, key)
    haskey(store.recent, stored) && return true
    haskey(store.queue, T, UInt64(key)) && return true
    return @lock store.lock haskey(store.shells, stored) || stored in store.serialized_ids
end

function Base.delete!(store::DuckDBStore, ::Type{T}, key::Integer) where {T}
    @lock store.lock begin
        delete!(store.queue, T, UInt64(key))
        delete!(store, stored_key(T, key))
    end
    return store
end

# Delete the value under `stored`, its key in the file, from memory and from the file.
function Base.delete!(store::DuckDBStore, stored::StoredKey)
    delete!(store.recent, stored)
    @lock store.lock begin
        pop!(store.metadata, stored, nothing) === nothing || delete!(store.metadata_rows, stored)
        if pop!(store.shells, stored, nothing) !== nothing
            delete!(store.shell_rows, stored)
            delete!(store.tables, stored)
        end
        pop!(store.serialized_ids, stored, nothing) === nothing ||
            delete!(store.serialized_rows, stored)
    end
    return store
end

# TODO(perf): the size in the file, also once the value has left `recent`. A value that waits in
# the queue has no size yet.
DataBrowserAPI.stored_size(store::DuckDBStore, ::Type{T}, key::Integer) where {T} =
    DataBrowserAPI.stored_size(store.recent, stored_key(T, key))

# The values given to `write` are added to the stores, queued tables are written, then the
# write-ahead log is moved into the file, so the next opening does not replay it.
function Base.close(store::DuckDBStore)
    ## Every item type that shares the store closes it; only the first close does the work.
    @lock OPEN_STORES.lock begin
        get(OPEN_STORES.paths, store.path, nothing) === store || return nothing
        delete!(OPEN_STORES.paths, store.path)
    end
    close(store.queue)
    @lock store.lock begin
        close!(store.writer)
        ## After a failed write, DuckDB may refuse every statement.
        istaskfailed(store.writer.task) || _run(store.serialized, "CHECKPOINT")
        DBInterface.close!(store.serialized)
        DBInterface.close!(store.database)
    end
    return nothing
end
