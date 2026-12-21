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

# About the bytes that a change takes in memory: the bytes of its numbers, strings and arrays of
# numbers, which take far less time to add up than `Base.summarysize`, about 20 µs for a small `Dict`.
_weight(row)::Int = isbits(row) ? sizeof(row) : Base.summarysize(row)
_weight(row::Union{String,Array})::Int = isbitstype(eltype(row)) ? sizeof(row) + 32 : Base.summarysize(row)
_weight(row::Union{Tuple,NamedTuple})::Int = sum(_weight, row; init=0)
## A value of any other type counts as 64 bytes, which spares a dynamic dispatch for each entry.
_weight(row::AbstractDict)::Int = sum(row; init=0) do (_, value)
    64 + (value isa String || value isa Array{Float64} || value isa Array{Int} ? sizeof(value) : 64)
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

# A store keeps the type of a value as text. Julia's `Serialization` writes a
# type by its module path and the UUID of its package, and finds it again through the package
# system, which works for any type of the project: with parameters, nested, or from any module.
# Each type is serialized once per session: a type that Revise defines again is another object.
const SERIALIZED_TYPES = KeyedValues{Type,String}()
function _serialize_type(T::Type)::String
    text = get(SERIALIZED_TYPES, T, nothing)
    text === nothing || return text
    text = something(_serialize_hex(T))
    SERIALIZED_TYPES[T] = text
    return text
end
_deserialize_type(value)::Type = _deserialize_hex(value)

# Values as parts
#
# A store keeps a value that is not a table as rows of the table `stored_value_parts`, one for each
# *part* of the value, numbered from 1 for the whole value. A part whose type gives its saved form a
# single DuckDB type, such as a number, a vector of numbers or a struct of such fields, is a cell:
# its row holds the value under `value`, in a column of its type, as metadata is saved (see
# `_saved`). Any other part holds the name of its type under `type`, and its own parts are below it:
# the columns of a table, the elements of a vector, the entries of a dictionary or the fields of a
# struct, as `StructUtils.lower` gives them. Each row below a part holds the number of that part under
# `parent`, and its column name, index, key or field name under `key`. So a named tuple of a table
# and numbers is one part for the named tuple, one for the table with one cell for each column, and
# one cell for each number; a dictionary of values of any type by id is one part, with one row for
# each id below it. A value is read back with `StructUtils.make` from its parts, and a table with
# `materialized`.

const PartKey = Tuple{String,UInt64,UInt32}

# For each type, whether the saved form of each of its values has the same DuckDB type: a concrete
# type, with no array of more than one dimension and no part of an abstract type, such as the values
# of a `Dict{String,Any}`, whose values each have their own type.
const FIXED_SHAPES = OncePerThread{IdDict{Type,Bool}}(() -> IdDict{Type,Bool}())
function _fixed_shape(T::Type)::Bool
    S = nonmissingtype(T)
    known = get(FIXED_SHAPES(), S, nothing)
    known === nothing || return known
    ## A type that holds itself, as a tree of nodes, is not fixed.
    FIXED_SHAPES()[S] = false
    return FIXED_SHAPES()[S] = isconcretetype(S) && _fixed_parts(S)
end

# Whether the parts of a value of the concrete type `S` all have a fixed shape: the elements of a
# vector, the keys and values of a dictionary, or the fields of a struct. An array of more than one
# dimension has none.
_fixed_parts(::Type{S}) where {S<:AbstractVector} = _fixed_shape(eltype(S))
_fixed_parts(::Type{S}) where {S<:AbstractDict} = _fixed_shape(keytype(S)) && _fixed_shape(valtype(S))
_fixed_parts(::Type{<:AbstractArray}) = false
_fixed_parts(::Type{S}) where {S} = all(_fixed_shape, fieldtypes(S))

# Whether `value`, under the name `name` of a part row, is a cell: its saved form has a DuckDB type,
# the same as the column of its type, or for a new type, the saved form builds the value again.
function _cell(rows::WideRowStore, name::Symbol, value)::Bool
    _fixed_shape(typeof(value)) || return false
    ## `_saved` fails only for a type that `StructUtils` cannot lower.
    sql = try _saved_sql(_saved(value)) catch; return false end
    sql === nothing && return false
    known = column_sql(rows, name, typeof(value))
    known === nothing || return known == sql
    return _new_column(name, value) isa MetadataColumn
end

# Add the parts of `value` to `rows`: the part `parent` holds it under `key`.
function _parts!(rows::Vector{Dict{Symbol,Any}}, store::WideRowStore, value, parent::Int=0, key=nothing)::Nothing
    row = parent == 0 ? Dict{Symbol,Any}() : Dict{Symbol,Any}(:parent => parent, :key => key)
    push!(rows, row)
    parent == 0 || _cell(store, :key, key) || error("a key of type $(typeof(key)) cannot be saved")
    if _cell(store, :value, value)
        row[:value] = value
        return nothing
    end
    row[:type] = _type_name(typeof(value))
    part = length(rows)
    for (k, element) in _subparts(value)
        _parts!(rows, store, element, part, k)
    end
    return nothing
end

# The parts below the part that holds `value`, as pairs of their keys and values: the elements of a
# vector or the entries of a dictionary, the columns of a table, or the fields of a struct as
# `StructUtils.lower` gives them. A value of a type with one value, such as `nothing`, has none.
_subparts(value::Union{AbstractVector,AbstractDict}) = pairs(value)
_subparts(value::AbstractArray) = error("an array of $(ndims(value)) dimensions cannot be saved in parts")
_subparts(value::T) where {T} = _subparts(value, Val(Tables.istable(T)), Val(Base.issingletontype(T)))
function _subparts(value, ::Val{true}, _)
    columns = Tables.columns(value)
    return (Symbol(name) => Tables.getcolumn(columns, name) for name in Tables.columnnames(columns))
end
_subparts(value, ::Val{false}, ::Val{true}) = ()
_subparts(value, ::Val{false}, ::Val{false}) = StructUtils.make(OrderedDict{Symbol,Any}, StructUtils.lower(value))

# `StructUtils.make` with this style keeps as it is a value that already has the type to make: the
# parts below a part are built first.
struct BuiltParts <: StructUtils.StructStyle end
StructUtils.make(::BuiltParts, ::Type{T}, source::T, tags) where {T} = (source, nothing)
StructUtils.make(::BuiltParts, ::Type{T}, source::T) where {T} = (source, nothing)

# The value of the part `part` of `rows`; `below` gives the parts below each part, by their keys.
function _built(rows::AbstractVector{Dict{Symbol,Any}}, below::Vector{Vector{Pair{Any,Int}}}, part::Int=1)
    row = rows[part]
    haskey(row, :value) && return row[:value]
    T = _named_type(row[:type])
    T === nothing && error("the type $(row[:type]) is not loaded")
    return _assembled(T, [key => _built(rows, below, at) for (key, at) in below[part]])
end

# The value of type `T` whose parts are `parts`, as pairs of their keys and values: the inverse of
# `_subparts`.
_assembled(::Type{T}, parts) where {T<:AbstractVector} = StructUtils.make(T, Any[last.(parts)...], BuiltParts())
_assembled(::Type{T}, parts) where {T<:AbstractDict} = StructUtils.make(T, OrderedDict{Any,Any}(parts), BuiltParts())
_assembled(::Type{T}, parts) where {T} = _assembled(T, parts, Val(Tables.istable(T)), Val(Base.issingletontype(T)))
_assembled(::Type{T}, _, _, ::Val{true}) where {T} = T.instance
_assembled(::Type{T}, parts, ::Val{true}, ::Val{false}) where {T} =
    materialized(T, NamedTuple{Tuple(Symbol.(first.(parts)))}(Tuple(last.(parts))))
_assembled(::Type{T}, parts, ::Val{false}, ::Val{false}) where {T} = StructUtils.make(T, OrderedDict{Any,Any}(parts), BuiltParts())

function _built(rows::AbstractVector{Dict{Symbol,Any}})
    below = [Pair{Any,Int}[] for _ in rows]
    for (part, row) in pairs(rows)
        part == 1 || push!(below[row[:parent]], row[:key] => part)
    end
    return _built(rows, below)
end

# The node types whose values were built again from their parts, as they were.
# The types of parts that a value built again from its parts gave again.
const CHECKED_TYPES = KeyedValues{String,Bool}()

# The parts of `value`, or `nothing` when it cannot be kept in parts. The first value that has a
# part of a type not met before is built again from its parts, and must give the same parts.
function _lowered(store::WideRowStore, value)::Union{Nothing,Vector{Dict{Symbol,Any}}}
    try
        rows = Dict{Symbol,Any}[]
        _parts!(rows, store, value)
        types = Set{String}(row[:type] for row in rows if haskey(row, :type))
        all(type -> haskey(CHECKED_TYPES, type), types) && return rows
        again = Dict{Symbol,Any}[]
        _parts!(again, store, _built(rows))
        ## Cells compare by their types and saved forms, as a struct with a vector compares by identity.
        comparable(rows) = [Dict(name => name === :value ? (typeof(cell), _saved(cell)) : cell for (name, cell) in row) for row in rows]
        isequal(comparable(again), comparable(rows)) || return nothing
        foreach(type -> CHECKED_TYPES[type] = true, types)
        return rows
    catch
        return nothing
    end
end

# How messages name the values of type `T`: an item type by its label, which DataBrowserRecipes
# makes the name of a registration, as in "trace items", and any other type by its name.
_described(T::Type)::String = "values of type $T"
_described(T::Type{<:DataBrowserAPI.AbstractDataItem})::String = "$(DataBrowserAPI.kind(T)) $(_plural(T))"
_plural(::Type{<:DataBrowserAPI.AbstractDataItem})::String = "items"
_plural(::Type{<:DataBrowserAPI.AbstractGroup})::String = "groups"

"""An item that a `DuckDBStore` keeps: its key in the file, the name of its type and its revision;
its id; and its serialized type."""
struct StoredShell
    type::String
    revision::UInt64
    id::String
    type_hex::String
end
StoredShell(row)::StoredShell = StoredShell(String(row.type), UInt64(row.revision), String(row.id), String(row.type_hex))
_weight(row::StoredShell)::Int = 40 + _weight(row.type) + _weight(row.id) + _weight(row.type_hex)

"""
The keys of values that the file may hold from an earlier session, without the store knowing where:
the writer deletes them from every table of values before it writes the rest of the batch, since
the store is the first one of its writer. A store forgets a key in this way when it deletes or
replaces a value that it never read.
"""
mutable struct ForgottenKeys <: AbstractDatabaseStore{StoredKey,Nothing}
    const writer::Writer
    @atomic buffers::Buffers{StoredKey,Nothing}
    function ForgottenKeys(writer::Writer)
        store = new(writer, Buffers{StoredKey,Nothing}())
        _register!(writer, store)
        return store
    end
end

function _flush_to_db!(store::ForgottenKeys, batch::Dict{StoredKey,BufferMutation{Nothing}})::Nothing
    connection = store.writer.connection
    _run(connection, "CREATE OR REPLACE TEMP TABLE forgotten_keys (type VARCHAR, revision UBIGINT)")
    _append_table!(connection, "forgotten_keys") do appender
        for (type, revision) in keys(batch)
            DuckDB.append(appender, type)
            DuckDB.append(appender, revision)
            DuckDB.end_row(appender)
        end
    end
    _delete_stored_keys!(connection, "forgotten_keys")
    return nothing
end

# Delete from every table of values the rows of the keys that the table `keys` holds, in its columns
# `type` and `revision`: first the rows of their data, which `item_data` locates. Most keys that a
# store forgets are new to the file, and then only the tables of the items are read.
function _delete_stored_keys!(connection::DuckDB.Connection, keys::String)::Nothing
    matches(table) = "EXISTS (SELECT 1 FROM $keys k WHERE k.type = $table.type AND k.revision = $table.revision)"
    _transaction(connection) do
        _run(connection, "CREATE OR REPLACE TEMP TABLE forgotten_payloads AS SELECT storage_id, seq FROM item_data WHERE $(matches("item_data"))")
        for row in collect(_execute_on_duckdb_threads(connection, "SELECT DISTINCT storage_id FROM forgotten_payloads"))
            table = _quote_identifier(_payload_table_name(UInt16(row.storage_id)))
            _run(connection, "DELETE FROM $table WHERE $MB_SEQ_COLUMN IN " *
                "(SELECT seq FROM forgotten_payloads WHERE storage_id = $(row.storage_id))")
        end
        for table in ("item_data", "stored_item_types", "stored_item_metadata", "stored_values", "stored_value_parts")
            _run(connection, "DELETE FROM $table WHERE $(matches(table))")
        end
    end
    return nothing
end

"""
    DuckDBStore(path)

Store values in the DuckDB file at `path`, so they remain available when the workspace opens
again. The store keeps the metadata of each item in columns that DuckDB queries can read, one for
each metadata name, of the type of its values. It keeps the data of an item as DuckDB columns when
the data is a table (a Tables.jl table whose columns DuckDB can hold). It keeps any other data in
DuckDB columns too, as metadata is saved, with `StructUtils.lower`: a named tuple of a table and
numbers, for example, as the columns of the table and one cell for each number, and a dictionary
of values of any type as one row for each entry. Reading an item rebuilds its data with
`StructUtils.make`, then the item with `reconstruct` from its id, data and metadata. The store keeps
the whole value in the same way when it is not an item, such as a number, or when `reconstruct`
gives `nothing` for it, as for a `SourceGroup`. A type whose values `StructUtils` does not save as they are defines
`StructUtils.lower` and `StructUtils.lift` for them.

`write` only adds the value to a queue of at most `WRITE_QUEUE_LENGTH` values, and waits only while
the queue is full: when the store saves more slowly than the workspace computes, the workspace then
computes more slowly too, and the values that wait take bounded memory. A task of the store takes
the values from the queue: it splits each item into its metadata and its data, and adds them to the
queues of the file. Until then, `read` gives a copy of the value from the queue. Another task, the
writer of the file, writes the queues to the file in batches of limited size. When a write fails, as when DuckDB
runs out of memory, the store logs the error once and writes nothing more to the file until the
workspace opens again: the values it lacks are then computed again.

When `StructUtils` cannot save data so that `StructUtils.make` builds it again, as an array of
three dimensions, the store saves it with Julia's `Serialization`. It then warns once for each item
type, which it names by its `label`: another Julia version may fail to read that data back, and
DuckDB queries cannot read it. A value that the running Julia version cannot read back counts as
missing, so Core computes it again.

When a metadata value cannot be saved in a column, or has another type than the values written
before under its name, the store logs the error and drops the item, which then counts as missing.
Once a value is in the queues of the file, `read` reads it back from there or from the file: the
store keeps no other copy in memory, so its memory stays within the limits of the queues and of
DuckDB, whatever the number and size of the values. Opening the file reads none of its values: the
store looks up the type, the metadata and the place of the data of a value in the file the first
time that something reads it.

While a store is open on `path`, `DuckDBStore(path)` returns that store, so several item types can
share one file. `close` closes it for all of them; closing it again does nothing.

A file written by an older version of DataBrowser, whose tables have another layout, is refused
with a `ProjectCacheSchemaError`. A workspace opened with `rebuild=true`
deletes such a file and starts it over.
"""
# A value serialized whole, or the data of an item: the id is `missing` for a value that is not an item.
const SerializedRow = @NamedTuple{type::String, revision::UInt64, id::Union{Missing,String}, value::Vector{UInt8}}

"""
How a `DuckDBStore` keeps a value, or the data of an item, in its file: a `TableLayout`, a
`PartsLayout` or a `SerializedLayout`. Each layout has its own methods to save, read and delete.
"""
abstract type Layout end

"""The data of an item kept as a table of DuckDB columns, in the tables of `TabularFamilyStore`."""
struct TableLayout <: Layout end

"""A value kept as rows of `stored_value_parts`, one for each of its `parts` (see `_parts!`)."""
struct PartsLayout <: Layout
    parts::Int
end

"""A value kept as the bytes that Julia's `Serialization` writes, in `stored_values`."""
struct SerializedLayout <: Layout end

"""
What a `DuckDBStore` knows about the value under one key: whether it is an item, whose id and type
are in `stored_item_types` and whose metadata is in `stored_item_metadata`; the layout of the value,
or of the data of the item, or `nothing` when the store holds nothing under the key; and which write
of this session gave it, counted from 1, or 0 for a value that an earlier session wrote. Two writes
of one key never give the same `Held`, so a deletion that expects one of them skips the other.
"""
struct Held
    item::Bool
    layout::Union{Nothing,Layout}
    write::UInt64
end

const NOT_HELD = Held(false, nothing, 0)

# The layout of a value that the file holds from an earlier session, from the tables that hold its
# key: `stored_values`, `parts` rows of `stored_value_parts`, or only `stored_item_types`, for an
# item whose data is a table.
function _found_layout(item::Bool, serialized::Bool, parts::Int)::Union{Nothing,Layout}
    serialized && return SerializedLayout()
    parts > 0 && return PartsLayout(parts)
    return item ? TableLayout() : nothing
end

mutable struct DuckDBStore <: DataBrowserAPI.AbstractStore
    const path::String
    const database::DuckDB.DB
    ## The connection on which closing deletes earlier versions and moves the log into the file.
    const serialized::DuckDB.Connection
    ## The values given to `write` that `prepare!` has not added to the stores below yet.
    const queue::WriteQueue
    ## The task that writes the changes of the stores below to the file.
    const writer::Writer
    const serialized_rows::RowStore{StoredKey,SerializedRow}
    const tables::TabularFamilyStore
    const shell_rows::RowStore{StoredKey,StoredShell}
    const part_rows::WideRowStore{PartKey}
    const metadata_rows::WideRowStore{StoredKey}
    ## What the store knows about each key that this session wrote, deleted or looked up in the file,
    ## so that writes and reads need no query to find a value. The task of the queue changes it, and
    ## `learn!` adds the keys it looked up that no write changed meanwhile. The file holds the rest
    ## of the keys, unless it held no values when it opened, and so every key is known.
    const keys::KeyedValues{StoredKey,Held}
    const all_known::Bool
    const forgotten::ForgottenKeys
    ## The revisions of the values that the workspace has, by the name of their type, once `prune!`
    ## gave them: closing deletes the earlier versions of their items.
    @atomic live::Union{Nothing,Dict{String,Set{UInt64}}}
    ## The writes that the task of the queue applied: the last `Held.write`. Only that task changes it.
    writes::UInt64
end

# Whether `store` knows all there is to know about the key `stored`.
known(store::DuckDBStore, stored::StoredKey)::Bool = store.all_known || haskey(store.keys, stored)

# What `store` knows about the value under `stored`.
held(store::DuckDBStore, stored::StoredKey)::Held = get(store.keys, stored, NOT_HELD)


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
    _run(serialized, "CREATE TABLE IF NOT EXISTS stored_value_parts (type VARCHAR, revision UBIGINT, part UINTEGER, " *
        "PRIMARY KEY (type, revision, part))")
    _run(serialized, create_table_sql(StoredShell, "stored_item_types", (:type, :revision)))
    _run(serialized, "CREATE TABLE IF NOT EXISTS stored_item_metadata (type VARCHAR, revision UBIGINT, PRIMARY KEY (type, revision))")
    _run(serialized, "CREATE TABLE IF NOT EXISTS wide_columns(table_name TEXT, column_name TEXT, " *
        "metadata_name TEXT, julia_type TEXT, sql_type TEXT, PRIMARY KEY (table_name, column_name))")
    writer = Writer(database)
    ## The first store of the writer, so that the keys it forgets leave the file before the rest of a batch.
    forgotten = ForgottenKeys(writer)
    shell_rows = RowStore{StoredKey,StoredShell}(writer, "stored_item_types", ("type", "revision"))
    metadata_rows = WideRowStore{StoredKey}(writer, "stored_item_metadata", ("type", "revision"))
    part_rows = WideRowStore{PartKey}(writer, "stored_value_parts", ("type", "revision", "part"))
    ## DuckDB holds the values of a write in memory until the write ends, within the bytes of the
    ## write limits.
    serialized_rows = RowStore{StoredKey,SerializedRow}(writer, "stored_values", ("type", "revision"))
    tables = TabularFamilyStore(writer)
    ## In a file without values, every key is new and needs no lookup.
    all_known = only(_execute_on_duckdb_threads(serialized, "SELECT " * join(("NOT EXISTS (SELECT 1 FROM $table)"
        for table in ("stored_values", "stored_value_parts", "stored_item_types", "item_data")), " AND ") * " AS all_known")).all_known
    store = DuckDBStore(path, database, serialized, WriteQueue(), writer, serialized_rows, tables, shell_rows,
        part_rows, metadata_rows, KeyedValues{StoredKey,Held}(), all_known, forgotten, nothing, 0)
    start!(store.queue, store)
    return store
end

# The key under which the file keeps the item of type `T` and revision `key`. Each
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

# Look up in the file what it holds of the values of `keys` that the store does not know yet: one
# query for each table, type and `READ_BATCH_IDS` keys. A key that a write or a deletion made known
# meanwhile keeps what the store knows, since the file holds an older version of it.
function learn!(store::DuckDBStore, keys::AbstractVector{StoredKey})::Nothing
    unknown = unique!([key for key in keys if !known(store, key)])
    isempty(unknown) && return nothing
    items, serialized, parts = StoredKey[], StoredKey[], Dict{StoredKey,Int}()
    _with_reader(store.writer) do lookup
        _require_open(store.tables)
        for batch in key_batches(unknown)
            (; type, condition, parameters) = batch
            for row in _execute_on_duckdb_threads(lookup, "SELECT revision FROM stored_item_types $condition", parameters)
                push!(items, (type, UInt64(row.revision)))
            end
            for row in _execute_on_duckdb_threads(lookup, "SELECT revision FROM stored_values $condition", parameters)
                push!(serialized, (type, UInt64(row.revision)))
            end
            for row in _execute_on_duckdb_threads(lookup,
                    "SELECT revision, count(*) AS parts FROM stored_value_parts $condition GROUP BY revision", parameters)
                parts[(type, UInt64(row.revision))] = Int(row.parts)
            end
        end
    end
    ## The places of the data go in first: once a key is learned, the task of the queue may delete
    ## it, and only a place that it finds lets it delete the data rows too.
    locations = read_locations(store.tables, unknown)
    learn_locations!(store.tables, locations)
    items, serialized = Set(items), Set(serialized)
    learned = Set{StoredKey}(key for key in unknown
        if insert_new!(store.keys, key, Held(key in items, _found_layout(key in items, key in serialized, get(parts, key, 0)), 0)))
    ## A key that a write or a deletion made known meanwhile left the file by its key (see
    ## `ForgottenKeys`), data rows included: the place read from the file goes too, unless a write
    ## set a new one. Another read may have learned the key too, and then it keeps its place.
    from_file(found::Held) = found.write == 0 && found != NOT_HELD
    forget_locations!(store.tables, filter(found -> !(first(found) in learned) && !from_file(held(store, first(found))), locations))
    return nothing
end

# Add `value`, given to `write` under `key`, to the stores of the file, unless a later
# `write` or a `delete!` of its key replaced it in the queue.
function prepare!(store::DuckDBStore, key::UInt64, value)::Nothing
    waiting(store.queue, key, value) || return nothing
    stored = stored_key(typeof(value), key)
    try
        layout = _save!(store, stored, value)
        done!(store.queue, key, value)
        _warn(layout, typeof(value))
    catch error
        ## The value counts as missing, so the workspace computes it again when it needs it.
        delete!(store, stored)
        done!(store.queue, key, value)
        @error("DuckDBStore failed to save one of the $(_described(typeof(value))): it counts as missing",
            exception=(error, catch_backtrace()), maxlog=1, _id=(prepare!, typeof(value)))
    end
    return nothing
end

# Save `value` under `stored`, in place of what the file held under that key, also in an earlier
# session, and give its layout. A value that is not an item is saved whole, in parts or serialized.
_save!(store::DuckDBStore, stored::StoredKey, value)::Layout = _save_whole!(store, stored, value, missing)

# An item is saved as its id and type, its metadata, and its data in its own layout.
function _save!(store::DuckDBStore, stored::StoredKey, item::DataBrowserAPI.AbstractDataItem)::Layout
    data, given = DataBrowserAPI.data(item), metadata_dict(metadata(item))
    ## An item that `reconstruct` cannot rebuild from its id, data and metadata, as a `SourceGroup`,
    ## is kept whole, as a value that is not an item: all of it is data, with no metadata.
    DataBrowserAPI.reconstruct(typeof(item), id(item), data, given) === nothing &&
        return _save_whole!(store, stored, item, String(id(item)))
    ## The layout is chosen first: when it fails, the file keeps what it had.
    layout, content = _data_layout(store, data)
    ## After this deletion, `append!` writes a new key to the file without first deleting it there.
    fresh = held(store, stored).item ? () : (stored,)
    delete!(store, stored)
    ## TODO: when a code change gives a metadata name values of another type, each write of the new
    ## values fails until the file is deleted. The column should take the new type; the workspace
    ## cache and the metadata of the workspace in memory keep the first type of a name too.
    edit!(store.metadata_rows, [stored => given]; fresh)
    append!(store.shell_rows, stored, StoredShell(stored..., String(id(item)), _serialize_type(typeof(item))))
    _save_data!(store, stored, layout, content, String(id(item)))
    _held!(store, stored, true, layout)
    return layout
end

# Save `value` whole; `id` is its id when it is an item, else `missing`.
function _save_whole!(store::DuckDBStore, stored::StoredKey, value, id::Union{Missing,String})::Layout
    layout, content = _whole_layout(store, value)
    delete!(store, stored)
    _save_data!(store, stored, layout, content, id)
    _held!(store, stored, false, layout)
    return layout
end

# Count a write of `stored`, and note what the store now holds under it.
function _held!(store::DuckDBStore, stored::StoredKey, item::Bool, layout::Layout)::Nothing
    store.writes += 1
    store.keys[stored] = Held(item, layout, store.writes)
    return nothing
end

# The layout of `value` kept whole, with what it saves: its parts when `StructUtils` saves it so that
# `StructUtils.make` builds it again, else its serialized bytes.
function _whole_layout(store::DuckDBStore, value)::Pair{<:Layout,<:Any}
    parts = _lowered(store.part_rows, value)
    parts === nothing || return PartsLayout(length(parts)) => parts
    return SerializedLayout() => _serialize_bytes(value)
end

# The layout of the data of an item: a table when DuckDB columns can hold it, else as a whole value.
_data_layout(store::DuckDBStore, data)::Pair{<:Layout,<:Any} =
    can_store_payload(data) ? TableLayout() => data : _whole_layout(store, data)

# Queue the writes of `content`, saved in `layout` under `stored`; `id` is the id of the item, or
# `missing` for a value that is not an item. The deletion of what the key held before is queued
# already, so each key is new to the file.
_save_data!(store::DuckDBStore, stored::StoredKey, ::TableLayout, table, id) = append!(store.tables, stored, table)

function _save_data!(store::DuckDBStore, stored::StoredKey, ::PartsLayout, parts::Vector{Dict{Symbol,Any}}, id)
    part_keys = [(stored..., UInt32(part)) for part in eachindex(parts)]
    edit!(store.part_rows, [key => row for (key, row) in zip(part_keys, parts)]; fresh=Set(part_keys))
end

_save_data!(store::DuckDBStore, stored::StoredKey, ::SerializedLayout, bytes::Vector{UInt8}, id) =
    append!(store.serialized_rows, stored, SerializedRow((stored..., id, bytes)))

# Delete the rows that hold the value under `stored` in `layout`.
_delete_data!(::DuckDBStore, ::StoredKey, ::Nothing) = nothing
_delete_data!(store::DuckDBStore, stored::StoredKey, ::TableLayout) = delete!(store.tables, stored)
_delete_data!(store::DuckDBStore, stored::StoredKey, ::SerializedLayout) = delete!(store.serialized_rows, stored)
function _delete_data!(store::DuckDBStore, stored::StoredKey, layout::PartsLayout)
    for part in 1:layout.parts
        delete!(store.part_rows, (stored..., UInt32(part)))
    end
end

# Warn about a layout that keeps the values of type `T` in a way that another Julia version may fail
# to read: `maxlog` limits the messages of each `_id`, so each type gives one warning.
_warn(::Layout, ::Type)::Nothing = nothing
_warn(::SerializedLayout, ::Type{T}) where {T} = @warn("DuckDBStore keeps the data of the $(_described(T)) " *
    "with Julia's Serialization: another Julia version may fail to read it back, and DuckDB queries " *
    "cannot read it", maxlog=1, _id=(DuckDBStore, T))

# The values are read with one query for each layout, type and `READ_BATCH_IDS` keys, and tables
# with one query for each column shape. `_read_values` does the work for every type `T` with the
# same compiled code, and only the vector that it gives is converted for `T`.
Base.read(store::DuckDBStore, ::Type{T}, keys::AbstractVector) where {T} =
    convert(Vector{Union{Nothing,T}}, _read_values(store, T, keys))

function _read_values(store::DuckDBStore, @nospecialize(T::Type), keys::AbstractVector)::Vector{Any}
    stored = StoredKey[stored_key(T, key) for key in keys]
    learn!(store, stored)
    items = Vector{Any}(nothing, length(stored))
    remaining = Int[]
    for position in eachindex(stored)
        found = pending(store.queue, T, UInt64(keys[position]))
        if found === nothing
            push!(remaining, position)
        elseif holds_value(something(found))
            items[position] = safe_copy(something(found))
        end
    end
    ## The id, the type and the metadata of the items among the rest, from the file or from the
    ## queues of its writer: one query for each table, type and `READ_BATCH_IDS` keys.
    shells, metadata = Dict{StoredKey,StoredShell}(), Dict{StoredKey,Dict{Symbol,Any}}()
    ## What the store knew of each key when the read started.
    known_keys = Dict(stored[position] => held(store, stored[position]) for position in remaining)
    for batch in key_batches([stored[position] for position in remaining if known_keys[stored[position]].item])
        merge!(shells, read(store.shell_rows, batch.condition, batch.parameters; wanted=batch))
        merge!(metadata, read(store.metadata_rows, batch.condition, batch.parameters; wanted=batch))
    end
    ## The positions of the rest by the layout of their values. An item without its shell was
    ## deleted meanwhile.
    by_layout = Dict{Type,Vector{Int}}()
    for position in remaining
        found = known_keys[stored[position]]
        (found.layout === nothing || found.item && !haskey(shells, stored[position])) && continue
        push!(get!(Vector{Int}, by_layout, typeof(found.layout)), position)
    end
    ## A value read from the file is new, so the caller may change it; it is not kept in memory.
    for (layout, positions) in by_layout
        found = _read_data(store, layout, [stored[position] for position in positions], known_keys)
        for position in positions
            ## A value that the read did not find was deleted meanwhile; the data of an item can be `nothing`.
            haskey(found, stored[position]) || continue
            _place!(items, T, position, store, keys[position], known_keys[stored[position]], found[stored[position]],
                get(shells, stored[position], nothing), get(metadata, stored[position], nothing))
        end
    end
    return items
end

# A value in the file that this Julia or these packages cannot read back.
struct Unreadable end

# Put in `items[position]` the value of `key` read from `data`: the item of `shell`, with the metadata
# `given`, or for a value that is not an item, `data` itself. The store knew the key as `found`.
function _place!(items::Vector{Any}, @nospecialize(T::Type), position::Int, ::DuckDBStore, key, found::Held, data, shell, given)::Nothing
    value = shell === nothing ? data : _rebuilt(shell, data, given)
    value isa T && (items[position] = value)
    return nothing
end

# A value that this Julia or these packages cannot read back counts as missing: the workspace
# computes it again. It is deleted, unless a write replaced it since the read looked at what the
# store knows.
_place!(::Vector{Any}, @nospecialize(T::Type), ::Int, store::DuckDBStore, key, found::Held, ::Unreadable, _, _) =
    delete_unreadable!(store, T, key, found)

# The values, or the data of the items, that `store` keeps under `keys` in the layout `L`, by key.
_read_data(store::DuckDBStore, ::Type{TableLayout}, keys::Vector{StoredKey}, ::Dict{StoredKey,Held})::Dict{StoredKey,Any} =
    filter!(found -> found.second !== nothing, read(store.tables, keys))
_read_data(store::DuckDBStore, ::Type{SerializedLayout}, keys::Vector{StoredKey}, known_keys::Dict{StoredKey,Held}) =
    _read_serialized(store, keys, known_keys)
_read_data(store::DuckDBStore, ::Type{PartsLayout}, keys::Vector{StoredKey}, known_keys::Dict{StoredKey,Held}) =
    _read_parts(store, keys, known_keys)

# A serialized value weighs its bytes in the queue of `stored_values`.
_weight(row::SerializedRow)::Int = length(row.value)

# The item of `shell`, rebuilt from `data` and its metadata `given`, or `nothing` when it was
# deleted meanwhile, and `given` is `nothing`.
function _rebuilt(shell::StoredShell, data, given)
    given === nothing && return nothing
    try
        ## A copy of the metadata, so that a reader that changes the item never changes the store.
        return DataBrowserAPI.reconstruct(_deserialize_type(shell.type_hex), shell.id, data,
            safe_copy(given))
    catch
        ## Written by another Julia or package version: compute it again.
        return nothing
    end
end

# The values in `stored_values` under `keys`, by key: the data of items, and values serialized
# whole, or `Unreadable()` for one written by another Julia or package version. A value that waits
# to be written comes from the queue of `serialized_rows`.
function _read_serialized(store::DuckDBStore, keys::Vector{StoredKey}, ::Dict{StoredKey,Held})::Dict{StoredKey,Any}
    found = Dict{StoredKey,Any}()
    buffers, bytes, written = (@atomic store.serialized_rows.buffers), Dict{StoredKey,Vector{UInt8}}(), StoredKey[]
    for key in keys
        waiting, row = _pending_row(buffers, key)
        waiting ? (row === nothing || (bytes[key] = row.value)) : push!(written, key)
    end
    _with_reader(store.writer) do connection
        ## The file may have closed since the read started.
        _require_open(store.serialized_rows)
        for batch in key_batches(written)
            for row in _execute_on_duckdb_threads(connection,
                    "SELECT revision, value FROM stored_values $(batch.condition)", batch.parameters)
                bytes[(batch.type, UInt64(row.revision))] = row.value
            end
        end
    end
    for (key, value) in bytes
        found[key] = try deserialize(IOBuffer(value)) catch; Unreadable() end
    end
    return found
end


# The values kept in parts under `keys`, by key, as `_read_serialized` gives them.
function _read_parts(store::DuckDBStore, keys::Vector{StoredKey}, known_keys::Dict{StoredKey,Held})::Dict{StoredKey,Any}
    found = Dict{StoredKey,Any}()
    rows = Dict{PartKey,Dict{Symbol,Any}}()
    for batch in key_batches(keys)
        merge!(rows, read(store.part_rows, batch.condition, batch.parameters; wanted=batch))
    end
    for key in keys
        parts = [get(rows, (key..., UInt32(part)), nothing) for part in 1:known_keys[key].layout.parts]
        ## Written by another package version, or a part of a type that is not loaded: compute it again.
        found[key] = try _built(something.(parts)) catch; Unreadable() end
    end
    return found
end

function Base.haskey(store::DuckDBStore, ::Type{T}, key::Integer)::Bool where {T}
    stored = stored_key(T, key)
    found = pending(store.queue, T, UInt64(key))
    found === nothing || return holds_value(something(found))
    learn!(store, [stored])
    return held(store, stored).layout !== nothing
end

# The deletion goes through the queue of `write`, so that one task applies writes and deletions in
# their order.
function Base.delete!(store::DuckDBStore, ::Type{T}, key::Integer) where {T}
    put!(store.queue, UInt64(key), Deleted(T))
    return store
end

# Delete the value of type `T` under `key`, which a read found unreadable when the store knew it as
# `found`. When another worker computed the value again meanwhile, its write waits in the queue or
# changed what the store knows, and the deletion is skipped, so the new value stays.
function delete_unreadable!(store::DuckDBStore, ::Type{T}, key::Integer, found::Held)::Nothing where {T}
    deleted = Deleted(T, found)
    ## A write that waits keeps its place: this deletion must not replace it in `pending`.
    insert_new!(store.queue.pending, PendingKey(T, UInt64(key)), deleted) || return nothing
    put!(store.queue.inbox, (UInt64(key), deleted))
    return nothing
end

function prepare!(store::DuckDBStore, key::UInt64, deleted::Deleted)::Nothing
    ## A later write of the key, which can reach the ring before this deletion, replaced it.
    waiting(store.queue, key, deleted) || return nothing
    stored = stored_key(deleted.type, key)
    expected = deleted.expected
    (expected === nothing || held(store, stored) == expected) && delete!(store, stored)
    done!(store.queue, key, deleted)
    return nothing
end

# Delete the value under `stored`, its key in the file, from the file and from its queues. A key
# that the store does not know leaves every table of the file by its key (see `ForgottenKeys`). Only
# the task of the queue calls this.
function Base.delete!(store::DuckDBStore, stored::StoredKey)
    if !known(store, stored)
        store.keys[stored] = NOT_HELD
        delete!(store.forgotten, stored)
        return store
    end
    found = held(store, stored)
    if found.item
        delete!(store.metadata_rows, stored)
        delete!(store.shell_rows, stored)
    end
    _delete_data!(store, stored, found.layout)
    found == NOT_HELD || (store.keys[stored] = NOT_HELD)
    return store
end

"""
    prune!(store, live)

Delete from `store` the earlier versions of the items of a workspace, when the store closes. `live`
holds, for each type, the revisions of the values that the workspace has now. An item in the store
with the type and the id of such a value, but another revision, is an earlier version that no
catalog refers to any more, as after a session that saved no catalog. The workspace calls `prune!`
as it closes. A store other than a `DuckDBStore` keeps everything.
"""
prune!(::DataBrowserAPI.AbstractStore, live) = nothing

# FIXME: a value that is not an item has no id in the store, so its earlier versions stay.
function prune!(store::DuckDBStore, live::AbstractDict{Type,<:AbstractSet{UInt64}})::Nothing
    @atomic store.live = Dict{String,Set{UInt64}}(stored_key(T, 0)[1] => Set{UInt64}(keys) for (T, keys) in live)
    return nothing
end

# Delete from the file, after its last write, the earlier versions of the items that `prune!` gave:
# the items of the file with the type and the id of a live value, but another revision.
# TODO(perf): this reads every item of the file, and writes the revision of each live value; the
# catalog could name the values that the store must forget (see docs/plans/catalog.md).
function _prune!(store::DuckDBStore, live::Dict{String,Set{UInt64}})::Nothing
    connection = store.serialized
    _run(connection, "CREATE OR REPLACE TEMP TABLE live_keys (type VARCHAR, revision UBIGINT)")
    _append_table!(connection, "live_keys") do appender
        for (type, revisions) in live, revision in revisions
            DuckDB.append(appender, type)
            DuckDB.append(appender, revision)
            DuckDB.end_row(appender)
        end
    end
    _run(connection, """CREATE OR REPLACE TEMP TABLE earlier_keys AS
        SELECT s.type, s.revision FROM stored_item_types s
        WHERE (s.type, s.id) IN (SELECT t.type, t.id FROM stored_item_types t JOIN live_keys l ON t.type = l.type AND t.revision = l.revision)
          AND NOT EXISTS (SELECT 1 FROM live_keys l WHERE l.type = s.type AND l.revision = s.revision)""")
    _delete_stored_keys!(connection, "earlier_keys")
    return nothing
end

# The size of the value in memory, as `read` gives it.
# TODO(perf): the size in the file, which needs no read.
function DataBrowserAPI.stored_size(store::DuckDBStore, ::Type{T}, key::Integer)::Int where {T}
    found = only(read(store, T, [key]))
    return found === nothing ? 0 : Base.summarysize(found)
end

# The values given to `write` are added to the stores, queued tables are written, then the
# write-ahead log is moved into the file, so the next opening does not replay it.
function Base.close(store::DuckDBStore)
    ## Every item type that shares the store closes it; only the first close does the work.
    @lock OPEN_STORES.lock begin
        get(OPEN_STORES.paths, store.path, nothing) === store || return nothing
        delete!(OPEN_STORES.paths, store.path)
    end
    close(store.queue)
    close!(store.writer)
    live = @atomic store.live
    istaskfailed(store.writer.task) || live === nothing || _prune!(store, live)
    ## After a failed write, DuckDB may refuse every statement.
    ## TODO(perf): checkpoint while the workspace runs. This one moves everything written since
    ## the opening into the file, so closing after a scan grows with its items (0.5 s at 40,000).
    istaskfailed(store.writer.task) || _run(store.serialized, "CHECKPOINT")
    DBInterface.close!(store.serialized)
    DBInterface.close!(store.database)
    return nothing
end

function set_write_limits!(store::DuckDBStore, limits::WriteLimits)::WriteLimits
    @atomic store.writer.limits = limits
    wake!(store.writer.wakeup)
    return limits
end
