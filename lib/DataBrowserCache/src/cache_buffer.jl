const SEQ_COLUMN = "__table_seq"
const ROW_COLUMN = "__row"

@enum BufferMutationKind::UInt8 begin
    BUFFER_APPEND
    BUFFER_EDIT
    BUFFER_DELETE
end

struct BufferMutation{R}
    kind::BufferMutationKind
    row::Union{Nothing,R}
end

abstract type AbstractDatabaseStore{K,R} end

function _quote_identifier(identifier::AbstractString)::String
    return "\"" * replace(String(identifier), "\"" => "\"\"") * "\""
end

"""`text` as a value in a SQL statement: in single quotes, with each quote inside it doubled."""
sql_text(text::AbstractString)::String = "'" * replace(text, "'" => "''") * "'"

"""The DuckDB column type storing Julia element type `T`, or `nothing` when none does."""
function _duckdb_sql_type_maybe(T::Type)::Union{Nothing,String}
    candidates = Type[m for m in Base.uniontypes(T) if m !== Nothing && m !== Missing]
    length(candidates) == 1 || return nothing
    return _column_sql(only(candidates))
end

# The DuckDB column type of the values of the type `T`, which neither `nothing` nor `missing` is.
_column_sql(::Type) = nothing
_column_sql(::Type{Bool}) = "BOOLEAN"
_column_sql(::Type{Int8}) = "TINYINT"
_column_sql(::Type{Int16}) = "SMALLINT"
_column_sql(::Type{Int32}) = "INTEGER"
_column_sql(::Type{Int64}) = "BIGINT"
_column_sql(::Type{Int128}) = "HUGEINT"
_column_sql(::Type{UInt8}) = "UTINYINT"
_column_sql(::Type{UInt16}) = "USMALLINT"
_column_sql(::Type{UInt32}) = "UINTEGER"
_column_sql(::Type{UInt64}) = "UBIGINT"
_column_sql(::Type{Float32}) = "FLOAT"
_column_sql(::Type{Float64}) = "DOUBLE"
_column_sql(::Type{<:AbstractString}) = "VARCHAR"
_column_sql(::Type{<:DateTime}) = "TIMESTAMP"
_column_sql(::Type{<:Date}) = "DATE"
_column_sql(::Type{Vector{UInt8}}) = "BLOB"
function _column_sql(::Type{A}) where {A<:AbstractVector}
    inner = _duckdb_sql_type_maybe(eltype(A))
    return inner === nothing ? nothing : "$(inner)[]"
end

function _duckdb_sql_type(T::Type)::String
    sql = _duckdb_sql_type_maybe(T)
    sql === nothing && error("No DuckDB column type for Julia element type $T")
    return sql
end

function create_table_sql(
    R::Type,
    table::AbstractString,
    key_columns::Tuple{Vararg{Symbol}}=(),
)::String
    definitions = String[
        "$(_quote_identifier(String(name))) $(_duckdb_sql_type(fieldtype(R, name)))"
        for name in fieldnames(R)
    ]
    if !isempty(key_columns)
        key_list = join((_quote_identifier(String(key)) for key in key_columns), ", ")
        push!(definitions, "PRIMARY KEY ($key_list)")
    end
    return "CREATE TABLE IF NOT EXISTS $(_quote_identifier(table)) " *
        "($(join(definitions, ", ")))"
end

"""
Run the SQL statement `sql`, which holds its values in its text (see `sql_text`), and return its rows.

DuckDB plans a statement that it gets this way with the values known, so it can choose the blocks of
rows to read, and collects the rows on all threads. It would plan a prepared statement with `?`
placeholders a second time for its values, and collect its rows on one thread
(https://github.com/duckdb/duckdb/issues/29027), so a read would take about twice as long.

DuckDB runs the statement on the calling thread and on its own threads, since each database opens
with `external_threads = 1`, and the garbage collector may run meanwhile. DuckDB.jl's `execute`
runs a statement on one Julia task per Julia thread instead. These tasks wait for work by yielding
in a loop, which takes the threads from other work, and the garbage collector waits for the
statement to end.
"""
function _execute_on_duckdb_threads(connection::DuckDB.Connection, sql::AbstractString)
    ## TODO(maintenance): uses DuckDB.jl internals (`QueryResult` and the handle of the connection).
    result = Ref{DuckDB.duckdb_result}()
    state = @ccall gc_safe=true DuckDB.libduckdb.duckdb_query(
        connection.handle::DuckDB.duckdb_connection, sql::Cstring,
        result::Ref{DuckDB.duckdb_result})::DuckDB.duckdb_state
    if state != DuckDB.DuckDBSuccess
        message = unsafe_string(DuckDB.duckdb_result_error(result))
        DuckDB.duckdb_destroy_result(result)
        error("DuckDB could not run `$sql`: $message")
    end
    return DuckDB.QueryResult(result)
end

"""Run a statement that returns no rows, as [`_execute_on_duckdb_threads`](@ref) does."""
_run(connection::DuckDB.Connection, sql::AbstractString)::Nothing =
    DBInterface.close!(_execute_on_duckdb_threads(connection, sql))

"""
    _at_once(calls...) -> Vector{Any}

Call the functions `calls`, which take no arguments, at the same time as far as threads are free, and
return their results in order. DuckDB plans each statement on the thread that sends it, which takes
most of the time of a small read, so statements sent from several threads end sooner.

The calling task makes each call that no other task has started. When all other threads are busy, as
with the code of a project, it makes all of them itself and waits for nothing.
"""
function _at_once(calls...)
    started = [Threads.Atomic{Bool}(false) for _ in calls]
    start(i) = Threads.atomic_xchg!(started[i], true) ? nothing : Some{Any}(calls[i]())
    helpers = [Threads.@spawn(:default, start(i)) for i in 2:length(calls)]
    own = map(start, eachindex(calls))
    ## A vector, since Julia compiles a tuple of results for the types of each read.
    return Any[something(own[i] === nothing ? fetch(helpers[i-1]) : own[i]) for i in eachindex(own)]
end

"""
Commit the transaction of `connection`. DuckDB writes the commit to its log on its own threads, a few
milliseconds for each, while the calling task checks every millisecond whether it is done: the Julia
thread runs other tasks meanwhile. When work waits that no DuckDB thread has taken, the calling
thread does it.
"""
function _commit(connection::DuckDB.Connection)::Nothing
    ## TODO(maintenance): uses DuckDB.jl internals, as `_execute_on_duckdb_threads` does.
    statement = DuckDB.Stmt(connection, "COMMIT", DuckDB.MaterializedResult)
    pending = Ref{DuckDB.duckdb_pending_result}(C_NULL)
    try
        DuckDB.duckdb_pending_prepared(statement.handle, pending) == DuckDB.DuckDBSuccess ||
            error("DuckDB could not commit: $(unsafe_string(DuckDB.duckdb_pending_error(pending[])))")
        while true
            state = DuckDB.duckdb_pending_execute_check_state(pending[])
            if state == DuckDB.DUCKDB_PENDING_NO_TASKS_AVAILABLE
                sleep(0.001)
            elseif state == DuckDB.DUCKDB_PENDING_RESULT_NOT_READY
                @ccall gc_safe=true DuckDB.libduckdb.duckdb_pending_execute_task(
                    pending[]::DuckDB.duckdb_pending_result)::DuckDB.duckdb_pending_state
            else
                ## Once the commit ends, the state reads as an error even when it succeeded: the
                ## call below gives the outcome.
                break
            end
        end
        result = Ref{DuckDB.duckdb_result}()
        state = @ccall gc_safe=true DuckDB.libduckdb.duckdb_execute_pending(
            pending[]::DuckDB.duckdb_pending_result, result::Ref{DuckDB.duckdb_result})::DuckDB.duckdb_state
        message = state == DuckDB.DuckDBSuccess ? nothing : unsafe_string(DuckDB.duckdb_result_error(result))
        DuckDB.duckdb_destroy_result(result)
        message === nothing || error("DuckDB could not commit: $message")
    finally
        pending[] == C_NULL || DuckDB.duckdb_destroy_pending(pending)
        DuckDB._close_stmt(statement)
    end
    return nothing
end

function _transaction(work::Function, connection)::Nothing
    _run(connection, "BEGIN TRANSACTION")
    try
        work()
        _commit(connection)
    catch
        ## After a fatal error, DuckDB refuses the rollback too: the error of the write says more.
        try
            _run(connection, "ROLLBACK")
        catch
        end
        rethrow()
    end
    return nothing
end

# The column names of a table, and their DuckDB column types.
const TableColumns = Tuple{Tuple{Vararg{String}},Tuple{Vararg{String}}}

"""
    can_store_table(data) -> Bool

Whether `data` is a Tables.jl table whose columns DuckDB can hold, so that a `DuckDBStore` keeps
it as DuckDB columns. A `DuckDBStore` serializes other data. An error in reading a column of a table
is thrown.
"""
function can_store_table(data)::Bool
    ## A named tuple can hold arbitrary named values. It is a column table only when each value
    ## is a vector; Tables.jl's iterable fallback also accepts nested blocks of unrelated values.
    data isa NamedTuple && !all(value -> value isa AbstractVector, values(data)) && return false
    Tables.istable(data) || return false
    columns = Tables.columns(data)
    ## Typed: `any` and `all` on a vector of unknown type are calls that a package loaded later can invalidate.
    names = collect(Symbol, Tables.columnnames(columns))::Vector{Symbol}
    any(name -> String(name) in (SEQ_COLUMN, ROW_COLUMN), names) && return false
    return all(name -> _duckdb_sql_type_maybe(eltype(Tables.getcolumn(columns, name))) !== nothing, names)
end

"""The column names and DuckDB column types of the table `data`, which has the Tables.jl interface."""
function _table_columns(data)::TableColumns
    columns = Tables.columns(data)
    column_names = Tables.columnnames(columns)
    return (
        Tuple(String(name) for name in column_names),
        Tuple(_duckdb_sql_type(eltype(Tables.getcolumn(columns, name)))
              for name in column_names),
    )
end

# A named tuple has the names and the element types of its columns in its type, so each thread
# finds the answers above once for each type.
const STORABLE = OncePerThread{IdDict{Type,Bool}}(() -> IdDict{Type,Bool}())
const TABLE_COLUMNS = OncePerThread{IdDict{Type,TableColumns}}(() -> IdDict{Type,TableColumns}())
can_store_table(data::NamedTuple)::Bool = get!(() -> invoke(can_store_table, Tuple{Any}, data), STORABLE(), typeof(data))
_table_columns(data::NamedTuple)::TableColumns = get!(() -> invoke(_table_columns, Tuple{Any}, data), TABLE_COLUMNS(), typeof(data))

# Whether every string of the table `data` is valid UTF-8: DuckDB takes no other text.
_valid_text(data)::Bool = (columns = Tables.columns(data); all(name -> _valid_cell(Tables.getcolumn(columns, name)), Tables.columnnames(columns)))
_valid_cell(_) = true
_valid_cell(text::AbstractString) = isvalid(text)
_valid_cell(cells::AbstractVector{<:Union{Missing,Nothing,AbstractString,AbstractVector}}) = all(_valid_cell, cells)

"""The number of rows of the table `data`."""
_row_count(data)::Int = Tables.rowcount(Tables.columns(data))

_duckdb_table_name(duckdb_table_id::UInt16)::String = "table_$(duckdb_table_id)"

function _weight end

# Stores of database tables
#
# A store of a database table keeps the changes of its rows in memory, in `queued`. The *writer* of
# its database file, one task for all the stores of the file, writes them to the tables when one of
# its `WriteLimits` is reached, or when the file closes. It then takes the queue of every store that has changes, and writes them
# store by store. While it writes them, the changes are in `writing`. A read gives the rows of the
# table with the changes of `writing` and `queued` on top. `RowStore` keeps rows of one struct type,
# by their key.
#
# The weight of a change is what `_weight` gives for its row: about the bytes it takes in memory. A
# task that adds a change waits while the items or the bytes that wait reach their limit, so one
# write to the file holds at most the limits and one more change of each task.
#
# The writer holds the connection on which every store of the file writes. Every change of a key
# goes through `queued`, then `writing`, in the order the tasks add them, and the writer writes one
# batch after the other: a delete and a later append of one key reach the file in that order.
#
# When a write fails, as when the disk is full, the changes stay in `writing`, where reads find them,
# and the writer writes them again every `RETRY_INTERVAL` seconds, until a write succeeds or the file
# closes. Later changes wait in `queued`.
#
# No lock guards the queues. A queue keeps its changes in a hash table that tasks change in place
# without waiting (see `KeyedValues`). The store names its queues in one `Buffers` value, in an atomic field
# that only the writer swaps: it puts a new empty queue in place of the one it takes, then waits
# until no task is still changing the one it took (see `_change!`).

# A free connection of a pool, and the one below it on the stack.
struct FreeConnection
    connection::DuckDB.Connection
    below::Union{Nothing,FreeConnection}
end

"""
The connections on which the stores of one database file read. A read takes a free connection from
the pool, or opens a new one when none is free, and gives it back when it ends, so each read that
runs at the moment has a connection of its own: DuckDB runs their queries at once, and no read
waits for another. The free connections form a stack whose top an atomic swap changes, so taking and
giving back take no lock. The pool keeps at most as many connections as reads ran at once.
"""
mutable struct ConnectionPool
    const database::DuckDB.DB
    @atomic free::Union{Nothing,FreeConnection}
    ## The reads that hold a connection now, which closing waits for.
    @atomic reading::Int
    @atomic closed::Bool
end

ConnectionPool(database::DuckDB.DB) = ConnectionPool(database, nothing, 0, false)

# Call `f` with a connection of the pool of `writer` that no other read uses meanwhile.
function _with_reader(f, writer)
    pool = writer.readers
    @atomic pool.reading += 1
    try
        (@atomic pool.closed) && error("cache store is closed")
        connection = _take!(pool)
        try
            return f(connection)
        finally
            _give_back!(pool, connection)
        end
    finally
        @atomic pool.reading -= 1
    end
end

function _take!(pool::ConnectionPool)::DuckDB.Connection
    top = @atomic pool.free
    while top !== nothing
        top, taken = @atomicreplace pool.free top => top.below
        taken && return top.connection
    end
    return DBInterface.connect(pool.database)
end

function _give_back!(pool::ConnectionPool, connection::DuckDB.Connection)::Nothing
    top = @atomic pool.free
    while true
        top, given = @atomicreplace pool.free top => FreeConnection(connection, top)
        given && return nothing
    end
end

# Close every connection of the pool, once the reads that hold one end. A read that starts later
# finds the pool closed.
function Base.close(pool::ConnectionPool)::Nothing
    @atomic pool.closed = true
    while (@atomic pool.reading) > 0
        yield()
    end
    top = @atomicswap pool.free = nothing
    while top !== nothing
        DBInterface.close!(top.connection)
        top = top.below
    end
    return nothing
end

"""
Sleep until a condition holds, for a task that waits for room in a queue or for work. The lock of
`condition` guards no value, only the sleep: a task tests the condition while it holds the lock, and
`wake!` takes the lock to notify, so that a change between the test and the sleep wakes the task.
The sleep also ends after `seconds`.
"""
struct Wakeup
    condition::Base.Threads.Condition
end

Wakeup() = Wakeup(Base.Threads.Condition())

function wait_until(ready, wakeup::Wakeup, seconds::Float64=Inf)::Nothing
    ready() && return nothing
    timer = isfinite(seconds) ? Timer(_ -> wake!(wakeup), max(seconds, 0.0)) : nothing
    try
        lock(wakeup.condition) do
            while !ready() && (timer === nothing || isopen(timer))
                wait(wakeup.condition)
            end
        end
    finally
        timer === nothing || close(timer)
    end
    return nothing
end

wake!(wakeup::Wakeup)::Nothing = (lock(() -> notify(wakeup.condition; all=true), wakeup.condition); nothing)

"""
    WriteLimits(; interval=0.5, items=10_000, bytes=64 * 2^20)

When the writer of a `DuckDBStore` writes the changes that wait in memory: `interval` seconds after
its last write, or as soon as `items` items or `bytes` bytes wait in one of its tables, such as the
one of data or the one of metadata, whichever comes first. While a table is at a limit, a task that
adds a change to it waits for the write. Set them with
[`set_write_limits!`](@ref).
"""
struct WriteLimits
    interval::Float64
    items::Int
    bytes::Int
    function WriteLimits(interval::Real, items::Integer, bytes::Integer)
        interval > 0 && items > 0 && bytes > 0 || throw(ArgumentError("every write limit must be positive"))
        return new(Float64(interval), Int(items), Int(bytes))
    end
end
WriteLimits(; interval=0.5, items=10_000, bytes=64 * 2^20) = WriteLimits(interval, items, bytes)

"""
    Writer(database)

The writer of a database file: one task that writes the queued changes of every store of the file,
on one connection. The stores of the file read on the connections of its pool.
"""
mutable struct Writer
    const database::DuckDB.DB
    const connection::DuckDB.Connection
    const readers::ConnectionPool
    ## Wakes the writer when a queue has work for it, and the tasks that wait for room when it takes
    ## the queues.
    const wakeup::Wakeup
    ## A new vector for each store added.
    @atomic stores::Vector{AbstractDatabaseStore}
    @atomic limits::WriteLimits
    ## Changed only by the task of the writer.
    last_flush::Float64
    ## Whether the last write failed, as when the disk is full.
    @atomic failed::Bool
    @atomic closing::Bool
    task::Task
    function Writer(database::DuckDB.DB)
        writer = new(database, DBInterface.connect(database), ConnectionPool(database), Wakeup(),
            AbstractDatabaseStore[], WriteLimits(), time(), false, false)
        writer.task = Base.Threads.@spawn _write_loop!(writer)
        return writer
    end
end

function _register!(writer::Writer, store::AbstractDatabaseStore)::Nothing
    stores = @atomic writer.stores
    while true
        stores, done = @atomicreplace writer.stores stores => AbstractDatabaseStore[stores; store]
        done && return nothing
    end
end

"""
The changes of a store of a database table that wait for one write of its writer, by key, with
their number and weight. The task that adds changes changes a queue in place (see `_change!`), and
the writer takes it whole once no task changes it any more.
"""
mutable struct Queue{K,R}
    const changes::KeyedValues{K,BufferMutation{R}}
    @atomic count::Int
    @atomic weight::Int
    ## The tasks that change the queue now.
    @atomic active::Int
end

Queue{K,R}() where {K,R} = Queue{K,R}(KeyedValues{K,BufferMutation{R}}(), 0, 0, 0)

Base.isempty(queue::Queue) = (@atomic queue.count) == 0
Base.get(queue::Queue, key, default) = get(queue.changes, key, default)
Base.get(::Nothing, key, default) = default
Base.Dict(queue::Queue) = Dict(queue.changes)

"""
The queues of a store of a database table: the changes that wait, and those that the writer writes
now, if any. A value of `Buffers` never changes: the writer swaps it whole.
"""
struct Buffers{K,R}
    queued::Queue{K,R}
    writing::Union{Nothing,Queue{K,R}}
    ## The number of times that a flush took the queue or ended, so that a read can tell whether
    ## a flush moved rows between the queues and the file while it read the file.
    flushes::Int
end

Buffers{K,R}() where {K,R} = Buffers{K,R}(Queue{K,R}(), nothing, 0)

"""
A table of a database file whose rows a `RowStore` or a `WideRowStore` keeps: its name, and the
columns that hold the key of each row, with both names also quoted for SQL.
"""
struct KeyedTable
    name::String
    quoted::String
    key_columns::Tuple{Vararg{Symbol}}
end

function KeyedTable(name::AbstractString, key_columns::Tuple{Vararg{AbstractString}})::KeyedTable
    isempty(key_columns) && throw(ArgumentError("a table of rows needs at least one key column"))
    return KeyedTable(String(name), _quote_identifier(name), Tuple(Symbol(String(column)) for column in key_columns))
end

"""
A table of a database file with one row of the struct type `R` for each key of type `K`.
"""
mutable struct RowStore{K,R} <: AbstractDatabaseStore{K,R}
    const writer::Writer
    const table::KeyedTable
    @atomic buffers::Buffers{K,R}
end

function RowStore{K,R}(writer::Writer, table::AbstractString, key_columns::Tuple{Vararg{AbstractString}}) where {K,R}
    store = RowStore{K,R}(writer, KeyedTable(table, key_columns), Buffers{K,R}())
    _register!(writer, store)
    return store
end

# A metadata table, which gets a new column for each new metadata name

# A metadata value is saved as `StructUtils.lower` gives it, in the few types that DuckDB columns
# hold: `Bool`, `Int64`, `Float64`, `String`, `Date` and `DateTime`, vectors of saved forms, a
# dictionary whose values have one type as a DuckDB map, so that each item has keys of its own, and
# any other value as the named tuple of its fields. It is read back with `StructUtils.make` and the
# type the value had.

"""
The saved form of one metadata value, which a DuckDB column of [`_saved_sql`](@ref) holds exactly. An
integer that `Int64` cannot hold is an error.
"""
_saved(value) = _saved_lowered(StructUtils.lower(value))

_saved_lowered(lowered::Union{Missing,Nothing,Bool,Date,DateTime}) = lowered
_saved_lowered(lowered::Integer)::Int64 = Int64(lowered)
_saved_lowered(lowered::AbstractFloat)::Float64 = Float64(lowered)
function _saved_lowered(lowered::Union{AbstractString,Symbol})::String
    text = String(lowered)
    return isvalid(text) ? text : error("text that is not valid UTF-8")
end
_saved_lowered(lowered::Union{AbstractVector,Tuple})::Vector = [_saved(element) for element in lowered]
## A dictionary whose values have one type is a DuckDB map; any other is saved as a struct, with its
## fields in the order of their names, which two dictionaries with the same keys share.
_saved_lowered(lowered::AbstractDict) = _saved_dict(lowered, Val(isconcretetype(valtype(lowered))))
_saved_dict(lowered::AbstractDict, ::Val{true})::Dict = Dict(_saved(key) => _saved(element) for (key, element) in lowered)
_saved_dict(lowered::AbstractDict, ::Val{false})::NamedTuple = _saved_fields(sort!(StructUtils.make(OrderedDict{Symbol,Any}, lowered)))
_saved_lowered(lowered)::NamedTuple = _saved_fields(StructUtils.make(OrderedDict{Symbol,Any}, lowered))

# The saved form of a struct: the named tuple of the saved forms of its fields.
_saved_fields(fields::OrderedDict{Symbol,Any})::NamedTuple =
    NamedTuple{Tuple(keys(fields))}(Tuple(_saved(field) for field in values(fields)))

# The type of the saved forms of the values of type `T`, when `T` alone tells it, or else a type that no
# column holds. It gives a vector without elements, or a missing value, the type of its column.
_saved_type(::Type) = Nothing
_saved_type(::Type{Union{}}) = Nothing
_saved_type(::Type{T}) where {T<:Union{Bool,Date,DateTime}} = T
_saved_type(::Type{T}) where {T<:Integer} = Int64
_saved_type(::Type{T}) where {T<:AbstractFloat} = Float64
_saved_type(::Type{T}) where {T<:Union{AbstractString,Symbol}} = String
_saved_type(::Type{T}) where {T<:AbstractVector} = Vector{_saved_type(nonmissingtype(eltype(T)))}

"""
The DuckDB column type that holds the saved form `saved` of a value of type `T`, or `nothing` when a
part of it has no type: a vector or dictionary that holds values of different column types, or none
and whose type does not say which, a struct without fields, or a field that is `nothing`.
"""
_saved_sql(saved, ::Type)::Union{Nothing,String} = _column_sql(typeof(saved))
## A missing part has the type that the values in its place have.
_saved_sql(::Missing, T::Type)::Union{Nothing,String} = _column_sql(_saved_type(nonmissingtype(T)))
function _saved_sql(saved::AbstractVector, T::Type)::Union{Nothing,String}
    element = _one_sql(saved, eltype(T))
    return element === nothing ? nothing : element * "[]"
end

function _saved_sql(saved::AbstractDict, ::Type{T})::Union{Nothing,String} where {T}
    K, V = _entry_types(T)
    key, value = _one_sql(keys(saved), K), _one_sql(values(saved), V)
    return key === nothing || value === nothing ? nothing : "MAP($key, $value)"
end
_entry_types(::Type) = (Any, Any)
_entry_types(::Type{<:AbstractDict{K,V}}) where {K,V} = (K, V)

function _saved_sql(saved::NamedTuple, ::Type{T})::Union{Nothing,String} where {T}
    fields = [_saved_sql(field, hasfield(T, name) ? fieldtype(T, name) : Any) for (name, field) in pairs(saved)]
    (isempty(fields) || any(isnothing, fields)) && return nothing
    return "STRUCT(" * join(["$(_quote_identifier(String(name))) $field" for (name, field) in zip(keys(saved), fields)], ", ") * ")"
end

# The one column type of all the saved forms `parts` of values of type `E`, or `nothing` when they
# have several, or none that `E` tells; a missing element is a `NULL` of any type.
function _one_sql(parts, E::Type)::Union{Nothing,String}
    known = _duckdb_sql_type_maybe(eltype(parts))
    known === nothing || return known
    types = unique(_saved_sql(x, E) for x in parts if !ismissing(x))
    isempty(types) && return _saved_sql(missing, E)
    return length(types) == 1 ? only(types) : nothing
end

"""
    SavedMetadata(metadata::AbstractDict{Symbol})

The metadata of one value as the stores and `catalog.duckdb` keep it: the metadata names with the
types of their values, sorted by name; the saved form of each value, in the same order (see
[`_saved`](@ref)); and about the bytes that these take in memory. It leaves out missing values, and
shares nothing with `metadata` that can change. An error when a value cannot be saved in a column and built again.
[`rebuilt`](@ref) gives the metadata back.
"""
struct SavedMetadata
    types::Vector{Pair{Symbol,Type}}
    values::Vector{Any}
    bytes::Int
end

SavedMetadata() = SavedMetadata(Pair{Symbol,Type}[], Any[], 0)

function SavedMetadata(metadata::AbstractDict{Symbol})::SavedMetadata
    types = _names_and_types(metadata)
    values, bytes = Vector{Any}(undef, length(types)), 0
    for (i, (name, T)) in enumerate(types)
        values[i] = saved = try
            _checked_saved(metadata[name])
        catch error
            throw(ArgumentError("the metadata :$name cannot be saved: a $T, and " * first(split(sprint(showerror, error), '\n'))))
        end
        bytes += _weight(saved)::Int + sizeof(Int)
    end
    return SavedMetadata(types, values, bytes)
end

# The names of `metadata` with the types of their values, sorted by name, without missing values. The
# items of one kind mostly have the same names and types, so each thread keeps the last list it
# made and gives it again while it fits. Nothing changes a list once it is made.
const LAST_NAMES_AND_TYPES = OncePerThread{Base.RefValue{Vector{Pair{Symbol,Type}}}}(() -> Ref(Pair{Symbol,Type}[]))
function _names_and_types(metadata::AbstractDict{Symbol})::Vector{Pair{Symbol,Type}}
    last = LAST_NAMES_AND_TYPES()
    types = last[]
    count(!ismissing, values(metadata)) == length(types) &&
        all(((name, T),) -> typeof(get(metadata, name, missing)) === T, types) && return types
    names = sort!(Symbol[name for (name, value) in metadata if !ismissing(value)])
    return last[] = Pair{Symbol,Type}[name => typeof(metadata[name]) for name in names]
end

# Whether two values have the same metadata.
Base.isequal(a::SavedMetadata, b::SavedMetadata)::Bool = a.types == b.types && isequal(a.values, b.values)

"""
    rebuilt(row::SavedMetadata) -> Dict{Symbol,Any}

The metadata that `row` holds, in a new dictionary that shares nothing with `row` that can change.
"""
rebuilt(row::SavedMetadata)::Dict{Symbol,Any} =
    Dict{Symbol,Any}(name => _rebuilt(T, safe_copy(saved)) for ((name, T), saved) in zip(row.types, row.values))

# The types whose values `StructUtils.make` builds again from their saved forms, as the first value
# of each showed, and whether each of their values has a column type (see `_fixed_shape`).
const REBUILT_TYPES = OncePerThread{IdDict{Type,Bool}}(() -> IdDict{Type,Bool}())

# The saved form of `value`, or an error with the reason why it has none, when it has no column type,
# or when `StructUtils.make` does not build it again from its saved form. A value that is its own saved
# form is returned without a copy of its memory.
_checked_saved(@nospecialize(value::Union{Bool,Int64,Float64,Date,DateTime})) = value
function _checked_saved(value::T) where {T}
    saved, rebuilt = _saved(value), get(REBUILT_TYPES(), T, nothing)
    rebuilt === true && return saved
    _saved_sql(saved, T) === nothing && error("a part of it has no column type, as an empty dictionary, " *
        "values of different types in one vector or dictionary, or `nothing`")
    rebuilt === nothing || return saved
    isequal(_saved(_rebuilt(T, saved)), saved) || error("its saved form builds a different value")
    REBUILT_TYPES()[T] = _fixed_shape(T)
    return saved
end

"""
One metadata column: the metadata name of its values, the name of the Julia type they have (see
[`type_text`](@ref)), that type, or `nothing` while its module is not loaded, and the DuckDB column
type of their saved form.
"""
struct MetadataColumn
    metadata::Symbol
    name::String
    type::Union{Nothing,Type}
    sql::String
end

# A module or type name as Julia code reads it back: a name that is not an identifier, such as the
# module `##setup#246` that a notebook or a test runner makes, is written `var"##setup#246"`.
_written_name(name::Symbol) = Base.isidentifier(name) ? string(name) : "var" * repr(string(name))

"""
    type_text(T) -> String

The type `T` as text, the same in every session: `string(T)` gives `DataFrame` or
`DataFrames.DataFrame`, depending on what `Main` has imported. The text has the module path and the
name of the type, then its parameters written the same way:

| Type | Text |
|---|---|
| `DataFrame` | `DataFrames.DataFrame` |
| `Vector{<:Real}` | `Core.Array{<:Core.Real, 1}` |
| `Val{1//2}` | `Base.Val{Base.Rational{Core.Int64}(1, 2)}` |

[`type_from_text`](@ref) gives the type back. A few parameters cannot be written, such as a module.
The text then leaves out all parameters of the type.
"""
function type_text(T)::String
    T isa Union && return "Core.Union{" * join(type_text.(Base.uniontypes(T)), ", ") * "}"
    body = Base.unwrap_unionall(T)
    name = Base.typename(body)
    base = join(_written_name.([fullname(name.module)...; name.name]), ".")
    (body isa DataType && T !== name.wrapper) || return base
    ## `Tuple{}` has no parameters, but its wrapper is `Tuple`.
    isempty(body.parameters) && return base * "{}"
    free = TypeVar[]
    while T isa UnionAll
        push!(free, T.var)
        T = T.body
    end
    loose(p) = p isa TypeVar && p in free && p.lb === Union{} && count(==(p), body.parameters) == 1
    parameters = [loose(p) ? "<:" * type_text(p.ub) : _written_value(p) for p in body.parameters]
    return nothing in parameters ? base : base * "{" * join(parameters, ", ") * "}"
end

# The type parameter `x`, a type or a value, as text that `type_from_text` reads back, or `nothing`
# when it cannot be written.
_written_value(x::Type) = type_text(x)
_written_value(x::Union{Int,Bool,Char,Symbol,UInt8,UInt16,UInt32,UInt64}) = repr(x)
_written_value(x::Tuple) = _written_fields("", x)
function _written_value(x)
    T = typeof(x)
    ## The floating-point numbers that have a literal; NaN and Inf are names.
    x isa Float64 && isfinite(x) && return repr(x)
    if isprimitivetype(T)
        ## An enum or another number, by its bits: `Core.Int32(0x00000001)`.
        haskey(BITS, sizeof(T)) || return nothing
        return "$(type_text(T))($(repr(reinterpret(BITS[sizeof(T)], x))))"
    end
    (ismutabletype(T) || x isa Core.TypeofVararg) && return nothing
    all(i -> isdefined(x, i), 1:nfields(x)) || return nothing
    return _written_fields(type_text(T), ntuple(i -> getfield(x, i), nfields(x)))
end

# `values` in parentheses after `name`, the type of the struct that has them as fields, or "" for a tuple.
function _written_fields(name::String, values::Tuple)::Union{Nothing,String}
    texts = [_written_value(value) for value in values]
    nothing in texts && return nothing
    return "$name($(join(texts, ", "))$(isempty(name) && length(texts) == 1 ? "," : ""))"
end

# The unsigned integer type of each size in bytes, which writes a value by its bits.
const BITS = Dict{Int,DataType}(1 => UInt8, 2 => UInt16, 4 => UInt32, 8 => UInt64, 16 => UInt128)

"""
    type_from_text(text)

The type that [`type_text`](@ref) wrote as `text`, or `nothing` when its module is not loaded.
"""
function type_from_text(text::AbstractString)::Union{Nothing,Type}
    function find(expression)
        expression === :Main && return Main
        if expression isa Symbol
            modules = Base.loaded_modules_array()
            return modules[findfirst(m -> nameof(m) === expression, modules)]
        end
        expression isa QuoteNode && return expression.value
        expression isa Expr || return expression
        expression.head === :. && return getglobal(find(expression.args[1]), expression.args[2].value)
        expression.head === :tuple && return Tuple(find.(expression.args))
        if expression.head === :call
            ## `repr` writes a symbol that is not an identifier as `Symbol("a b")`.
            expression.args[1] === :Symbol && return Symbol(expression.args[2])
            return _with_fields(find(expression.args[1]), Any[find(field) for field in expression.args[2:end]])
        end
        ## Julia parses a literal of 128 bits as a call of the macro `@uint128_str` with its digits.
        expression.head === :macrocall && return parse(UInt128, expression.args[end])
        if expression.head === :curly
            free = TypeVar[]
            parameters = map(expression.args[2:end]) do p
                (p isa Expr && p.head === :<: && length(p.args) == 1) || return find(p)
                return push!(free, TypeVar(gensym(), find(p.args[1])))[end]
            end
            return foldr(UnionAll, free; init=find(expression.args[1]){parameters...})
        end
        error("not a type name: $text")
    end
    found = try find(Meta.parse(text)) catch; nothing end
    return found isa Type ? found : nothing
end

# The value of type `T` with these fields, or with these bits, made without a constructor of `T`,
# which could take other arguments. `Serialization` makes a struct the same way.
function _with_fields(T::DataType, fields::Vector{Any})
    isprimitivetype(T) && return reinterpret(T, only(fields))
    length(fields) == fieldcount(T) && all(isa.(fields, fieldtypes(T))) || error("$T has other fields")
    return ccall(:jl_new_structv, Any, (Any, Ptr{Any}, UInt32), T, fields, length(fields))
end

"""
The columns of a metadata table, as the table `wide_columns` of its schema lists them. A value of
`Columns` never changes; a new column gives new `Columns`, which the owner of the table swaps in
before it queues the rows that need it.
"""
struct Columns
    ## The columns by their names in the table, and the name of the column of each metadata name and
    ## loaded type.
    columns::Dict{Symbol,MetadataColumn}
    typed::Dict{Tuple{Symbol,Type},Symbol}
    ## The columns in the order of the table.
    order::Vector{Symbol}
    ## Columns first seen since the last write, which the table does not have yet, or has with
    ## another type.
    pending::Vector{Symbol}
end

# The columns of the table `table` of the schema `schema`, as `wide_columns` lists them; a column
# of a type that is not loaded has the type `nothing`.
function _read_columns(connection, schema::AbstractString, table::AbstractString)::Columns
    columns = Dict{Symbol,MetadataColumn}()
    for row in _execute_on_duckdb_threads(connection, "SELECT column_name, metadata_name, julia_type, sql_type " *
            "FROM $(_quote_identifier(schema)).wide_columns WHERE table_name = $(sql_text(table))")
        name = String(row.julia_type)
        columns[Symbol(String(row.column_name))] =
            MetadataColumn(Symbol(String(row.metadata_name)), name, type_from_text(name), String(row.sql_type))
    end
    order = Symbol[]
    for row in _execute_on_duckdb_threads(connection, "SELECT column_name FROM information_schema.columns " *
            "WHERE table_schema = $(sql_text(schema)) AND table_name = $(sql_text(table)) ORDER BY ordinal_position")
        name = Symbol(String(row.column_name))
        haskey(columns, name) && push!(order, name)
    end
    typed = Dict{Tuple{Symbol,Type},Symbol}((column.metadata, column.type) => name
        for (name, column) in columns if column.type !== nothing)
    return Columns(columns, typed, order, Symbol[])
end

"""
The columns `found` with a column for each metadata name and type of `rows`, the metadata of some
values, other than the names `reserved`, that it has no column for yet, or `found` itself.
`column_name(name, T)` names the column of the values of type `T` under `name`. A column that already
has that name but another type is an error, or with `retype`, takes the new type, and the table
loses its values.
"""
function _with_columns(found::Columns, rows, column_name::Function; retype::Bool=false, reserved=())::Columns
    columns, typed, order, pending = found.columns, found.typed, found.order, found.pending
    ## Rows that follow each other mostly share the list of their names and types, which is looked at once.
    last = nothing
    for row in rows
        row.types === last && continue
        last = row.types
        for ((name, T), saved) in zip(row.types, row.values)
            (name in reserved || haskey(typed, (name, T))) && continue
            if columns === found.columns
                columns, typed, order, pending = copy(columns), copy(typed), copy(order), copy(pending)
            end
            column = column_name(name, T)
            known = get(columns, column, nothing)
            if known !== nothing && known.name == type_text(T)
                ## The column of a type that was not loaded when the table opened.
                columns[column] = MetadataColumn(name, known.name, T, known.sql)
            elseif known !== nothing && !retype
                error("metadata :$name has the types $(something(known.type, known.name)) and $T, which the " *
                    "cache cannot tell apart: give it other types")
            else
                known === nothing || (delete!(typed, (name, known.type)); filter!(!=(column), order))
                columns[column] = MetadataColumn(name, type_text(T), T, _saved_sql(saved, T))
                push!(order, column)
                push!(pending, column)
            end
            typed[(name, T)] = column
        end
    end
    return columns === found.columns ? found : Columns(columns, typed, order, pending)
end

# Give the table `table` its pending columns of `known`, and list them in `wide_columns`.
function _add_columns!(connection, table::AbstractString, known::Columns)::Nothing
    for name in known.pending
        column = known.columns[name]
        quoted = _quote_identifier(String(name))
        _run(connection, "ALTER TABLE $(_quote_identifier(table)) DROP COLUMN IF EXISTS $quoted")
        _run(connection, "ALTER TABLE $(_quote_identifier(table)) ADD COLUMN $quoted $(column.sql)")
        _run(connection, "DELETE FROM wide_columns WHERE table_name = $(sql_text(table)) AND column_name = $(sql_text(String(name)))")
        listed = map(sql_text, (table, String(name), String(column.metadata), column.name, column.sql))
        _run(connection, "INSERT INTO wide_columns VALUES ($(join(listed, ", ")))")
    end
    return nothing
end

# The cells of the metadata columns `known` for `rows`, one vector for each column: the saved form that
# the row has under the metadata name of the column, when the value has the type of the column, else
# `missing`. The first value of a type such as `Vector{Any}` gives its column the type of its
# elements: a later value with other elements is `missing` too, with a warning.
function _metadata_cells(known::Columns, rows::AbstractVector{SavedMetadata})::Vector{AbstractVector}
    ## Where the values of the columns are in a row, or 0, found once for each list of names and types.
    found = Dict{Vector{Pair{Symbol,Type}},Vector{Int}}()
    columns = [known.columns[name] for name in known.order]
    places = [get!(() -> Int[something(findfirst(==(column.metadata => column.type), row.types), 0) for column in columns], found, row.types)
        for row in rows]
    return AbstractVector[_column_cells(column, i, rows, places) for (i, column) in enumerate(columns)]
end

function _column_cells(column::MetadataColumn, i::Int, rows::AbstractVector{SavedMetadata}, places::Vector{Vector{Int}})::Vector
    cells = [place[i] == 0 ? missing : row.values[place[i]] for (row, place) in zip(rows, places)]
    (column.type === nothing || _fixed_shape(column.type)) && return cells
    return [_fits(column, cell) ? cell : missing for cell in cells]
end

_fits(::MetadataColumn, ::Missing)::Bool = true
function _fits(column::MetadataColumn, saved)::Bool
    _saved_sql(saved, column.type) == column.sql && return true
    @warn "A metadata value has elements of other types than the values before it: queries show it as missing" value=saved maxlog=1
    return false
end

# The columns of `result`, the result of a query, by name. The columns that DuckDB.jl converted are
# taken from its named tuple one by one, so that no code is compiled for the names and types of the
# columns of each table, as a call of `Tables.columntable` would be. The metadata columns of a table
# differ from project to project.
function _columns(result::DuckDB.QueryResult)::Dict{Symbol,AbstractVector}
    Tables.columns(result)
    columns = Dict{Symbol,AbstractVector}()
    for (i, name) in enumerate(result.names)
        columns[name] = getfield(result.tbl, i)
    end
    return columns
end

# The strings of `strings`, a tuple, in a vector. The loop runs the same compiled code for tuples of
# every length, as the column names of saved tables have.
function _strings(@nospecialize(strings::Tuple))::Vector{String}
    found = Vector{String}(undef, nfields(strings))
    for i in eachindex(found)
        found[i] = getfield(strings, i)
    end
    return found
end

# The metadata of each of the `count` rows of `cells`, the columns that a query gave by name, with
# the columns of `known`: a column whose type is not loaded is left out.
function _metadata(cells::Dict{Symbol,AbstractVector}, count::Int, known::Columns)::Vector{Dict{Symbol,Any}}
    dicts = Dict{Symbol,Any}[Dict{Symbol,Any}() for _ in 1:count]
    for name in known.order
        column = known.columns[name]
        column.type === nothing || _cells!(dicts, cells[name], column.type, column.metadata)
    end
    return dicts
end

# Give each dict of `dicts` the value of its row in `cells`, under the name `name`, built again as
# a value of `type`. A function of its own, so that it is compiled for the element type of `cells`.
function _cells!(dicts::Vector{Dict{Symbol,Any}}, cells::AbstractVector, type::Type, name::Symbol)::Nothing
    for (dict, saved) in zip(dicts, cells)
        ismissing(saved) || (dict[name] = _rebuilt(type, saved))
    end
    return nothing
end

"""The metadata value of type `T` whose saved form is `saved`, as [`_saved`](@ref) gives it."""
_rebuilt(::Type{T}, saved) where {T} = StructUtils.make(T, saved)
_rebuilt(::Type{T}, saved::T) where {T} = saved

"""
A metadata table: one row per entity, under a key of one or more columns given as a tuple, and one
column for each metadata name and type of its values.

The values of one name can have several types, such as `temperature = 300`, an `Int`, for one
entity, and `temperature = 300.5`, a `Float64`, for another. Each type has its own column, named
`temperature::Core.Int64` and `temperature::Core.Float64` in the table, which holds the saved form
of the values in a DuckDB type, so that queries can read it. Rows come back with one value under
each name, whatever its column. `edit!` throws, and changes nothing, when a value cannot be saved
and built again, or when its saved form has another DuckDB type than the column of its Julia type, as
`Any["a"]` has after `Any[1.0]`. New columns are added with `ALTER TABLE ADD COLUMN` when the buffered rows are
written.
"""
mutable struct WideRowStore{K} <: AbstractDatabaseStore{K,SavedMetadata}
    const writer::Writer
    const table::KeyedTable
    @atomic buffers::Buffers{K,SavedMetadata}
    @atomic columns::Columns
end

function WideRowStore{K}(writer::Writer, table::AbstractString, key_columns::Tuple{Vararg{AbstractString}}) where {K<:Tuple}
    read_connection = _take!(writer.readers)
    columns = try _read_columns(read_connection, "main", table) finally _give_back!(writer.readers, read_connection) end
    store = WideRowStore{K}(writer, KeyedTable(table, key_columns), Buffers{K,SavedMetadata}(), columns)
    _register!(writer, store)
    return store
end

# The name of the column of the values of type `T` under the metadata name `name` in a `WideRowStore`.
_typed_column(name::Symbol, T::Type)::Symbol = Symbol(name, "::", type_text(T))

"""
Buffer whole-row metadata replacements, one for each pair `key => metadata` of `given`. An error, which
changes nothing, when a value cannot be saved. The first value of a new name or type gives its
column, at once, in memory. The keys in `fresh`, which the table does not have, are written without
deleting them from the table first.
"""
function edit!(store::WideRowStore{K}, given::AbstractVector{<:Pair{K}}; fresh=())::Nothing where {K}
    _require_open(store)
    rows = Pair{K,SavedMetadata}[key => SavedMetadata(metadata) for (key, metadata) in given]
    ## Every value is checked before anything changes, so that an error changes nothing. The new
    ## columns come before the rows that need them, so the writer finds them when it takes the rows.
    ## The writer may mark pending columns written meanwhile: the new ones are found again.
    found = @atomic store.columns
    while true
        new = _with_columns(found, (row for (_, row) in rows), _typed_column)
        new === found && break
        found, done = @atomicreplace store.columns found => new
        done && break
    end
    for (_, row) in rows, ((name, T), saved) in zip(row.types, row.values)
        _fixed_shape(T) || column_sql(store, name, T) == _saved_sql(saved, T) || throw(ArgumentError(
            "the metadata :$name cannot be saved: a $T whose parts have other types than those of the first $T under that name"))
    end
    _change!(store) do queue, buffers
        for (key, row) in rows
            writing = get(buffers.writing, key, nothing)
            _queued!(store, queue, key) do previous
                BufferMutation{SavedMetadata}(_replacing(previous, writing, key in fresh), row)
            end
        end
    end
    return nothing
end

"""
The DuckDB column type of the column that holds the values of type `T` under the metadata name
`name`, or `nothing` while there is no such column.
"""
function column_sql(store::WideRowStore, name::Symbol, T::Type)::Union{Nothing,String}
    found = @atomic store.columns
    column = get(found.typed, (name, T), nothing)
    return column === nothing ? nothing : found.columns[column].sql
end

# The rows of the table, or with `condition`, a SQL `WHERE` clause, only the rows that it selects;
# `wanted` then selects the same keys among the rows not written yet.
function Base.read(store::WideRowStore{K}, condition::String=""; wanted=Returns(true))::Dict{K,Dict{Symbol,Any}} where {K}
    return _read_consistent(store, wanted) do connection
        known = @atomic store.columns
        ## Columns not written yet are only in `queued` and `writing`.
        stored = Columns(known.columns, known.typed, setdiff(known.order, known.pending), Symbol[])
        table = _columns(_execute_on_duckdb_threads(
            connection, "SELECT * FROM $(store.table.quoted) $condition"))
        keys = K[convert(K, key) for key in zip((table[column] for column in store.table.key_columns)...)]
        return Dict{K,Dict{Symbol,Any}}(zip(keys, isempty(keys) ? Dict{Symbol,Any}[] : _metadata(table, length(keys), stored)))
    end
end

# Write the changes `taken`, which the writer took from `store`, with the columns that they need,
# then mark those columns written.
function _flush!(store::WideRowStore{K}, taken::Queue)::Nothing where {K}
    known, batch = (@atomic store.columns), Dict(taken)
    connection, table = store.writer.connection, store.table
    written = Pair{K,SavedMetadata}[key => something(mutation.row) for (key, mutation) in batch if mutation.kind !== BUFFER_DELETE]
    _transaction(connection) do
        _add_columns!(connection, table.name, known)
        _delete_keys!(connection, table, K[key for (key, mutation) in batch if mutation.kind !== BUFFER_APPEND])
        isempty(written) || _append(connection, table.name,
            (_columns_of(K[key for (key, _) in written])..., _metadata_cells(known, SavedMetadata[row for (_, row) in written])...))
    end
    found = @atomic store.columns
    while true
        found, done = @atomicreplace store.columns found =>
            Columns(found.columns, found.typed, found.order, filter(name -> !(name in known.pending), found.pending))
        done && return nothing
    end
end

"""
    safe_copy(value)
    safe_copy(value, bytes::Ref{Int})

A copy of `value` that no later change of `value` reaches, and whose changes don't reach `value`.
Every store passes each value through `safe_copy` when it takes it and when it gives it out, so a
value that went into a store never changes. With `bytes`, it also adds to `bytes` the bytes of memory
that the copy holds, where two fields that hold the same array count it twice.

`safe_copy` follows the types of the fields, and the code for each type is compiled once. A number, a
string, a symbol or a type is its own safe copy: Julia treats changing it, through `unsafe_*`
functions, pointers or `ccall`, as undefined behavior. An array copies its elements, a `Dict` its
values, and a struct each of its fields. Two fields that hold the same array get one copy each. A
struct whose field types lead back to its own type, as a tree node with a field `parent` that holds
another node, goes to `deepcopy`, which copies each object once, and its bytes come from
`Base.summarysize`. A `Regex` compiles its pattern again. Any other type that holds handles to memory
outside Julia, or whose values refer to themselves through fields of an abstract type such as `Any`,
defines its own method of `safe_copy(value, bytes)`.
"""
safe_copy(value) = safe_copy(value, Ref(0))

safe_copy(value::T, bytes::Ref{Int}) where {T} = isbitstype(T) ? _counted(value, bytes, sizeof(T)) :
    refers_to_itself(T) ? _deep_copy(value, bytes) : copy_fields(value, bytes)
safe_copy(value::Union{Number,AbstractChar}, bytes::Ref{Int}) = _counted(value, bytes, sizeof(value))
safe_copy(value::String, bytes::Ref{Int}) = _counted(value, bytes, ncodeunits(value))
safe_copy(value::Union{Symbol,Type,Module,Method,Core.SimpleVector}, bytes::Ref{Int}) = _counted(value, bytes, sizeof(Int))
## The copy holds its own compiled pattern, which its finalizer frees.
safe_copy(value::Regex, bytes::Ref{Int}) =
    _counted(Regex(value.pattern, value.compile_options, value.match_options), bytes, sizeof(Regex) + ncodeunits(value.pattern))
safe_copy(value::Union{Array{T},Memory{T}}, bytes::Ref{Int}) where {T} =
    isbitstype(T) || Base.isbitsunion(T) ? _counted(copy(value), bytes, sizeof(value)) : copy_elements(value, bytes)
function safe_copy(value::Dict{K,V}, bytes::Ref{Int}) where {K,V}
    bytes[] += sizeof(value) + sizeof(value.slots) + sizeof(value.keys) + sizeof(value.vals)
    ## A key that can change has a hash that the copy may not keep: the copy hashes its keys again.
    unchangeable(K) || return Dict{K,V}(safe_copy(k, bytes) => safe_copy(v, bytes) for (k, v) in value)
    copied = copy(value)
    isbitstype(K) || K === Symbol || foreach(k -> safe_copy(k, bytes), keys(copied))
    isbitstype(V) && return copied
    for i in eachindex(copied.vals)
        Base.isslotfilled(copied, i) && (copied.vals[i] = _part_copy(copied.vals[i], bytes))
    end
    return copied
end
## Other dictionaries, such as `IdDict`, hash their keys by identity or have a layout of their own.
safe_copy(value::AbstractDict, bytes::Ref{Int}) = _deep_copy(value, bytes)

# `safe_copy` for a part of a dictionary or an array, whose type is mostly known only when it runs. A
# number is returned as it is, since a call of a method chosen then would allocate it again.
_part_copy(value, bytes::Ref{Int}) = isbits(value) ? (bytes[] += sizeof(value); value) : safe_copy(value, bytes)

# `value`, with its `count` bytes added to `bytes`.
_counted(value, bytes::Ref{Int}, count::Int) = (bytes[] += count; value)
_deep_copy(value, bytes::Ref{Int}) = _counted(deepcopy(value), bytes, Base.summarysize(value))

# A copy of an array whose elements can change, with an unassigned element left unassigned.
function copy_elements(value::Union{Array,Memory}, bytes::Ref{Int})
    bytes[] += sizeof(Int) * length(value)
    copied = similar(value)
    for i in eachindex(value)
        isassigned(value, i) && (copied[i] = _part_copy(value[i], bytes))
    end
    return copied
end

# A struct with a safe copy of each of its fields, built without its constructors, as `deepcopy`
# builds it. A struct with a field that has no value yet goes to `deepcopy`.
@generated function copy_fields(value::T, bytes::Ref{Int}) where {T}
    count = fieldcount(T)
    count == 0 && return :(_deep_copy(value, bytes))
    defined = foldl((a, b) -> :($a && $b), [:(isdefined(value, $i)) for i in 1:count])
    ## `sizeof(T)` counts the fields that hold their value in place.
    field(i) = isbitstype(fieldtype(T, i)) ? :(getfield(value, $i)) : :(safe_copy(getfield(value, $i), bytes))
    return quote
        $defined || return _deep_copy(value, bytes)
        bytes[] += $(sizeof(T))
        $(Expr(:new, T, [field(i) for i in 1:count]...))
    end
end

# Whether a value of type `T` holds nothing that can change: numbers, strings, symbols, and immutable
# structs of them.
unchangeable(::Type{<:Union{Number,AbstractChar,String,Symbol,Nothing,Missing}}) = true
## The answer depends only on `T`, so the compiler computes it once for each `T` it knows.
Base.@assume_effects :foldable unchangeable(T::Type) = isconcretetype(T) && !ismutabletype(T) && all(unchangeable, fieldtypes(T))

# Whether a value of the concrete type `T` can hold itself, or another value of type `T`, through
# its fields, the elements of its arrays, or their fields, as a tree node with a field `parent`.
# Fields of an abstract type, such as `Any`, are not followed.
Base.@assume_effects :foldable refers_to_itself(T::Type) = leads_to(T, T, Base.IdSet{Any}())

function leads_to(target::Type, T::Type, seen::Base.IdSet{Any})::Bool
    for field in held_types(T), held in Base.uniontypes(field)
        held === target && return true
        isconcretetype(held) && !(held in seen) || continue
        push!(seen, held)
        leads_to(target, held, seen) && return true
    end
    return false
end

# The types of the values that a value of type `T` holds.
held_types(T::Type) = T <: Union{Array,Memory} ? (eltype(T),) :
    T <: Union{Number,AbstractChar,String,Symbol,Ptr,Type,Module} ? () : fieldtypes(T)

# The queue of the values given to `write`

"""
A queue of at most `capacity` values, a power of two, which any number of tasks add to with
`put!` and one task takes from with `take!`, and no lock guards: each place of the ring holds a
*turn*, the count of `put!` that may fill it next, and a `put!` claims a place with one
compare-and-swap on `head`. A `put!` waits while the queue is full, and `take!` while it is empty,
on an event that wakes them; the event guards no value.

```text
  put!:   claim head → place head % capacity, whose turn is head → fill it, turn = head + 1
  take!:  place tail % capacity, whose turn is tail + 1 → empty it, turn = tail + capacity
```
"""
mutable struct Ring{T}
    places::Memory{Any}
    turns::Memory{Threads.Atomic{Int}}
    @atomic head::Int
    ## Changed only by the task that takes.
    @atomic tail::Int
    @atomic closed::Bool
    ## Whether the task that takes waits, and the number of tasks that wait to put.
    @atomic taker_waits::Bool
    @atomic putters_wait::Int
    filled::Threads.Event
    emptied::Threads.Event
    function Ring{T}(capacity::Int) where {T}
        ispow2(capacity) || throw(ArgumentError("the capacity of a ring is a power of two"))
        new{T}(Memory{Any}(undef, capacity), Memory{Threads.Atomic{Int}}([Threads.Atomic{Int}(n) for n in 0:capacity-1]),
            0, 0, false, false, 0, Threads.Event(true), Threads.Event(true))
    end
end

# The `head` of a closed ring once its last value was taken: no `put!` can claim a place any more.
const SEALED = -1

# Add `value` to `ring` if it has room, and say whether it had.
function try_put!(ring::Ring{T}, value::T)::Bool where {T}
    capacity = length(ring.places)
    head = @atomic ring.head
    while true
        head == SEALED && return false
        turn = ring.turns[(head & (capacity - 1)) + 1]
        ahead = turn[] - head
        if ahead == 0
            head, claimed = @atomicreplace ring.head head => head + 1
            claimed || continue
            @inbounds ring.places[(head & (capacity - 1)) + 1] = value
            turn[] = head + 1
            (@atomic ring.taker_waits) && notify(ring.filled)
            return true
        elseif ahead < 0
            return false
        else
            head = @atomic ring.head
        end
    end
end

function Base.put!(ring::Ring{T}, value::T)::Nothing where {T}
    while true
        (@atomic ring.closed) && throw(InvalidStateException("the queue is closed", :closed))
        try_put!(ring, value) && return nothing
        @atomic ring.putters_wait += 1
        ## A `take!` that made room before the count rose woke nobody, so the room is looked at again.
        try_put!(ring, value) && (@atomic ring.putters_wait -= 1; return nothing)
        wait(ring.emptied)
        @atomic ring.putters_wait -= 1
        ## `close` wakes one task that waits to put; that task wakes the next.
        (@atomic ring.closed) && notify(ring.emptied)
    end
end

# The next value of `ring`, or `nothing` when it is empty.
function try_take!(ring::Ring{T})::Union{Nothing,Some{T}} where {T}
    capacity = length(ring.places)
    tail = @atomic ring.tail
    place = (tail & (capacity - 1)) + 1
    turn = ring.turns[place]
    turn[] == tail + 1 || return nothing
    value = ring.places[place]::T
    ## The place holds no value until a `put!` fills it again, so the garbage collector can free it.
    ring.places[place] = nothing
    turn[] = tail + capacity
    @atomic ring.tail = tail + 1
    (@atomic ring.putters_wait) > 0 && notify(ring.emptied)
    return Some(value)
end

# The next value of `ring`, waiting while it is empty, or `nothing` once it is empty and closed.
# After `close`, a `put!` that claimed its place before may still fill it: the ring gives that
# value too, and then seals its head, so that a `put!` that comes later throws.
function Base.take!(ring::Ring{T})::Union{Nothing,Some{T}} where {T}
    while true
        found = try_take!(ring)
        found === nothing || return found
        if @atomic ring.closed
            (@atomic ring.head) == SEALED && return nothing
            tail = @atomic ring.tail
            (@atomicreplace ring.head tail => SEALED).success && return nothing
            ## A place was claimed and is not filled yet.
            yield()
            continue
        end
        @atomic ring.taker_waits = true
        found = try_take!(ring)
        found === nothing && !(@atomic ring.closed) && wait(ring.filled)
        @atomic ring.taker_waits = false
        found === nothing || return found
    end
end

function Base.close(ring::Ring)::Nothing
    @atomic ring.closed = true
    notify(ring.filled)
    notify(ring.emptied)
    return nothing
end

# The values that the ring of a `WriteQueue` holds, at most.
const WRITE_QUEUE_LENGTH = 256

# The type and the key of a value in `pending`: a struct of its own, of one concrete type, so that
# comparing two needs no allocation, as a `Tuple{Type,UInt64}` would.
struct PendingKey
    type::Type
    key::UInt64
end

Base.hash(key::PendingKey, h::UInt) = hash(key.key, hash(key.type, h))

"""
The values given to `write` of a store, and its deletions, that the store has not applied yet.
`put!` only adds the value to a [`Ring`](@ref), so a worker never does work that grows with the size
of the value, such as measuring or serializing it. The ring holds at most `WRITE_QUEUE_LENGTH`
values, and `put!` waits while it is full: a store that saves more slowly than the workers compute
holds back the workspace, which then runs only the jobs of what is viewed (see `UNWRITTEN` in
DataBrowserCore), so that the values that wait take bounded memory. A deletion goes through the
ring as a `Deleted` value, so one task, started by `start!`, applies writes and deletions in the
order of `put!`: it calls `prepare!(store, key, value)` for each.

Until then, `pending` keeps each value under its type and key, without a lock (see
[`KeyedValues`](@ref)): a read of the key gives a copy of it, or nothing after a deletion, and a
later `put!` of the key replaces it, so that `prepare!` skips the value it then takes from the ring.
When `prepare!` has applied a value, it calls `done!`, which removes it from `pending` unless a later
`put!` replaced it.
"""
mutable struct WriteQueue
    pending::KeyedValues{PendingKey,Any}
    ## The values in the order of `put!`.
    inbox::Ring{Tuple{UInt64,Any}}
    task::Task
    WriteQueue() = new(KeyedValues{PendingKey,Any}(), Ring{Tuple{UInt64,Any}}(WRITE_QUEUE_LENGTH))
end

# The deletion of the value of type `type` under a key. Each is its own object, so that `done!` of
# one deletion keeps a later one. A store may skip the deletion when its value is no longer the one
# that `expected` describes; `nothing` deletes whatever the key holds.
mutable struct Deleted
    const type::Type
    const expected::Any
end

Deleted(type::Type) = Deleted(type, nothing)

pending_type(value) = typeof(value)
pending_type(deleted::Deleted) = deleted.type

# The value that the queue keeps for a write: a copy, which the caller can no longer change. A
# deletion stays as it is.
queued(value) = safe_copy(value)
queued(deleted::Deleted) = deleted

# Whether the queue holds a value under a key, rather than its deletion.
holds_value(value) = true
holds_value(::Deleted) = false

function prepare! end

# Start the task that calls `prepare!(store, key, value)` for each value of `queue`, until `close`.
function start!(queue::WriteQueue, store)::Nothing
    queue.task = Threads.@spawn while true
        found = take!(queue.inbox)
        found === nothing && break
        prepare!(store, something(found)...)
    end
    return nothing
end

function Base.put!(queue::WriteQueue, key::UInt64, value)::Nothing
    value = queued(value)
    queue.pending[PendingKey(pending_type(value), key)] = value
    put!(queue.inbox, (key, value))
    return nothing
end

"""Whether `value` waits in `queue` under `key`: no later `put!` of its key came."""
waiting(queue::WriteQueue, key::UInt64, value)::Bool = get(queue.pending, PendingKey(pending_type(value), key), nothing) === value

"""Remove `value`, which `prepare!` applied, from `pending`, unless a later `put!` replaced it."""
done!(queue::WriteQueue, key::UInt64, value)::Nothing = delete_if!(queue.pending, PendingKey(pending_type(value), key), value)

"""
`Some` value of type `T` that waits under `key`, or `Some(Deleted)` value for a deletion that
waits, or `nothing` when nothing waits. The value is the one in `pending`: the caller copies it.
"""
function pending(queue::WriteQueue, ::Type{T}, key::UInt64)::Union{Nothing,Some} where {T}
    found = get(queue.pending, PendingKey(T, key), queue)
    return found === queue ? nothing : Some(found)
end

# The task applies the values that wait, then ends.
function Base.close(queue::WriteQueue)::Nothing
    close(queue.inbox)
    wait(queue.task)
    return nothing
end

# A store of tables as DuckDB columns

# The key of a value in a store file: the name of its type, and the revision of the value.
const StoredKey = Tuple{String,UInt64}

# The most keys that one query of a read selects.
const READ_BATCH_IDS = 1_000

"""
Keys of one type that one query selects, with the SQL `WHERE` clause `condition`. Called with a key,
a `KeyBatch` says whether it selects that key, as the `wanted` argument of a read of a `RowStore` or a `WideRowStore` expects.
"""
struct KeyBatch
    type::String
    revisions::Set{UInt64}
    condition::String
end

(batch::KeyBatch)(key::Tuple)::Bool = key[1] == batch.type && key[2] in batch.revisions

"""
    key_batches(keys) -> Vector{KeyBatch}

The batches that select `keys`, one for each type and at most `READ_BATCH_IDS` revisions, so that a
read of many keys makes few queries, each with a bounded list of revisions.
"""
function key_batches(keys::AbstractVector{StoredKey})::Vector{KeyBatch}
    by_type = Dict{String,Set{UInt64}}()
    for (type, revision) in keys
        push!(get!(Set{UInt64}, by_type, type), revision)
    end
    batches = KeyBatch[]
    for (type, revisions) in by_type, batch in Iterators.partition(collect(revisions), READ_BATCH_IDS)
        condition = "WHERE type = $(sql_text(type)) AND revision IN ($(join(batch, ", ")))"
        push!(batches, KeyBatch(type, Set(batch), condition))
    end
    return batches
end

# Item data that is a table is saved as DuckDB columns. Tables with the same column names and types
# share one DuckDB table, where the column `SEQ_COLUMN` says which of them a row belongs to:
#
#   DuckDB table `table_0`, for all tables with the columns `time` and `current`:
#
#     __table_seq │ __row │ time │ current
#     ────────────┼───────┼──────┼────────
#          7      │   1   │ 0.0  │  1.2      ┐ the table 7, of two rows
#          7      │   2   │ 0.1  │  1.3      ┘
#          8      │   1   │ 0.0  │  4.0      ─ the table 8, of one row
#
# The DuckDB table `stored_tables` has one row for each saved table. It says under which key of the
# store the table is saved, and holds the fields of its `StoredTable`.

# Which rows of the file are those of one saved table: the id of its DuckDB table, 0 for
# `table_0`, and its sequence number, which no other saved table of the file has.
const StoredTableKey = Tuple{UInt16,UInt32}

# A table in the file, or in the queue of tables to write. `julia_type` is the type that the table
# had in Julia, such as `DataFrame`, serialized and written in hexadecimal; a read gives a table of
# that type again. The number of `rows` sets how many tables one query of a read takes.
struct StoredTable
    key::StoredTableKey
    julia_type::String
    rows::Int
end

# A table that waits in the queue, to be saved under `stored`, the key of its value. `table` is the
# table that the caller gave: a read before it is written gives a copy of it, and the background
# task reads it only through Tables.jl. `julia_type` is that of its `StoredTable`.
struct TableToWrite
    stored::StoredKey
    table::Any
    julia_type::String
end

_weight(waiting::TableToWrite)::Int =
    (columns = Tables.columns(waiting.table); sum(name -> _weight(Tables.getcolumn(columns, name)), Tables.columnnames(columns); init=0))

# The number of tasks that append the rows of tables during one flush. One task cannot save tables
# as fast as several workers produce them.
const TABLE_APPEND_TASKS = 4

# The part of a `DuckDBStore` that saves tables. Writes are queued, and a background task writes them
# in batches.
mutable struct TableStore <:
               AbstractDatabaseStore{StoredTableKey,TableToWrite}
    const writer::Writer
    ## One connection for each task that appends the rows of tables during a flush.
    const append_connections::Vector{DuckDB.Connection}
    @atomic buffers::Buffers{StoredTableKey,TableToWrite}
    ## The Julia types of the tables stored so far, each as the text of `StoredTable.julia_type`.
    const type_texts::KeyedValues{Type,String}
    ## The id of the DuckDB table for each set of columns. A new set of columns gives a new dictionary,
    ## which an append swaps in before it queues a table with those columns.
    @atomic duckdb_tables::Dict{TableColumns,UInt16}
    @atomic next_seq::UInt32
end

function TableStore(writer::Writer)::TableStore
    read_connection = _take!(writer.readers)
    ## One row for each saved table: the key of its value, in `type` and `revision`, and the fields of
    ## its `StoredTable`, whose key is in `duckdb_table` and `seq`.
    _run(writer.connection, """
        CREATE TABLE IF NOT EXISTS stored_tables(
            type VARCHAR,
            revision UBIGINT,
            duckdb_table USMALLINT,
            seq UINTEGER,
            julia_type TEXT,
            rows UBIGINT,
            PRIMARY KEY (type, revision),
            UNIQUE (duckdb_table, seq))""")
    ## One row for each DuckDB table of saved tables: its id and the columns of the tables in it.
    _run(writer.connection, """
        CREATE TABLE IF NOT EXISTS table_columns(
            duckdb_table USMALLINT PRIMARY KEY,
            column_names VARCHAR[],
            column_types VARCHAR[])""")
    duckdb_tables = Dict{TableColumns,UInt16}()
    for row in _execute_on_duckdb_threads(
            read_connection, "SELECT duckdb_table, column_names, column_types FROM table_columns")
        columns = (
            Tuple(String(name) for name in row.column_names),
            Tuple(String(type) for type in row.column_types),
        )
        duckdb_tables[columns] = UInt16(row.duckdb_table)
    end
    max_seq = Int128(only(_execute_on_duckdb_threads(
        read_connection, "SELECT coalesce(max(seq), 0) AS seq FROM stored_tables")).seq)
    ## A flush that stopped half way leaves rows of tables that `stored_tables` does not list. Their
    ## sequence numbers are not given out again.
    for duckdb_table_id in values(duckdb_tables)
        duckdb_table = _quote_identifier(_duckdb_table_name(duckdb_table_id))
        max_seq = max(max_seq, Int128(only(_execute_on_duckdb_threads(
            read_connection, "SELECT coalesce(max($SEQ_COLUMN), 0) AS seq FROM $duckdb_table")).seq))
    end
    max_seq < typemax(UInt32) ||
        error("Processed-data cache exhausted its UInt32 sequence space")
    _give_back!(writer.readers, read_connection)
    store = TableStore(
        writer,
        [DBInterface.connect(writer.database) for _ in 1:TABLE_APPEND_TASKS],
        Buffers{StoredTableKey,TableToWrite}(),
        KeyedValues{Type,String}(),
        duckdb_tables,
        UInt32(max_seq + 1),
    )
    _register!(writer, store)
    return store
end

# The queue of changes, which every store of a database table shares

_require_open(store::AbstractDatabaseStore)::Nothing =
    (@atomic store.writer.closing) ? error("cache store is closed") : nothing

function _mutation_weight(
    store::AbstractDatabaseStore{K,R},
    mutation::Union{Nothing,BufferMutation{R}},
)::Int where {K,R}
    (mutation === nothing || mutation.row === nothing) && return 0
    return _weight(mutation.row)
end

# Change the queue of `store` with `change(queue, buffers)`, whose result this returns. The writer
# takes a queue only once no task changes it: a task counts itself in `active` first, then checks
# that the queue is still the store's, and starts again on the new queue when the writer took it.
function _change!(change, store::AbstractDatabaseStore)
    while true
        queue = (@atomic store.buffers).queued
        @atomic queue.active += 1
        buffers = @atomic store.buffers
        if buffers.queued !== queue
            @atomic queue.active -= 1
            continue
        end
        count, weight = (@atomic queue.count), (@atomic queue.weight)
        result = try
            change(queue, buffers)
        finally
            @atomic queue.active -= 1
        end
        ## The writer is woken only when its wait can end: the queue got its first entry, or the
        ## changes reached a limit. A queue that got smaller can make room for a task that waits to
        ## add a change.
        ## Only the change that reaches a limit wakes them for it.
        new_count, new_weight = (@atomic queue.count), (@atomic queue.weight)
        limits = @atomic store.writer.limits
        (count == 0 && new_count > 0 || new_count < count || new_weight < weight ||
         count < limits.items <= new_count || weight < limits.bytes <= new_weight) && wake!(store.writer.wakeup)
        return result
    end
end

# Queue for `key` in `queue`, the queue of `store`, the change that `change(previous)` gives, where
# `previous` is the change queued for `key` or `nothing`, or nothing for `key` when it gives
# `nothing`. While another task changes `key` at once, `change` runs again on the newer change.
@inline function _queued!(change, store::AbstractDatabaseStore{K,R}, queue::Queue{K,R}, key::K)::Nothing where {K,R}
    previous, new = update!(change, queue.changes, key)
    added = (new !== nothing) - (previous !== nothing)
    added == 0 || @atomic queue.count += added
    weight = _mutation_weight(store, new) - _mutation_weight(store, previous)
    weight == 0 || @atomic queue.weight += weight
    return nothing
end

# Whether the queue of `store` holds as many items, one change each, or as many bytes as the limits
# of its writer allow. Each queue is checked on its own: adding up the counters of every queue, which
# all workers write at once, doubled the time of a change.
function _full(store::AbstractDatabaseStore)::Bool
    queue, limits = (@atomic store.buffers).queued, @atomic store.writer.limits
    return (@atomic queue.count) >= limits.items || (@atomic queue.weight) >= limits.bytes
end

# Wait while a queue of the stores of `writer` is full, and return whether each has room. A task waits
# only while a queue is full, which is also when a write is due: otherwise the task and the writer
# would wait for each other. While writes fail, a task does not wait, as the disk may stay full for long.
function _wait_for_room(writer::Writer)::Bool
    full() = any(_full, @atomic writer.stores)
    full() && wait_until(() -> (@atomic writer.closing) || (@atomic writer.failed) || !full(), writer.wakeup)
    return !full()
end

# The kind of a change that gives a key a new row, where `previous` is the change queued for the key
# and `writing` the one that the writer writes now, or `nothing`. A key that the table lacks gets an
# append, which the writer adds without deleting the key first: a key `new` to the file, or one that
# a running flush deletes. A key queued for an append stays one, and any other gets an edit.
function _replacing(previous::Union{Nothing,BufferMutation}, writing::Union{Nothing,BufferMutation}, new::Bool)::BufferMutationKind
    previous === nothing || return previous.kind === BUFFER_APPEND ? BUFFER_APPEND : BUFFER_EDIT
    return new && (writing === nothing || writing.kind === BUFFER_DELETE) ? BUFFER_APPEND : BUFFER_EDIT
end

function Base.append!(
    store::AbstractDatabaseStore{K,R},
    key::K,
    row::R,
)::Nothing where {K,R}
    _require_open(store)
    _change!(store) do queue, buffers
        writing = get(buffers.writing, key, nothing)
        _queued!(previous -> BufferMutation{R}(_replacing(previous, writing, true), row), store, queue, key)
    end
    return nothing
end

function edit!(
    store::AbstractDatabaseStore{K,R},
    key::K,
    row::R,
)::Nothing where {K,R}
    _require_open(store)
    _change!(store) do queue, buffers
        writing = get(buffers.writing, key, nothing)
        _queued!(previous -> BufferMutation{R}(_replacing(previous, writing, false), row), store, queue, key)
    end
    return nothing
end

# Queue the deletion of `key` in `queue`: an append that waits is dropped instead.
_deleted!(store::AbstractDatabaseStore{K,R}, queue::Queue{K,R}, key::K) where {K,R} =
    _queued!(store, queue, key) do previous
        previous !== nothing && previous.kind === BUFFER_APPEND ? nothing : BufferMutation{R}(BUFFER_DELETE, nothing)
    end

function Base.delete!(store::AbstractDatabaseStore{K,R}, key::K)::Nothing where {K,R}
    _require_open(store)
    _change!((queue, _) -> _deleted!(store, queue, key), store)
    return nothing
end

# The id of the DuckDB table for tables with the columns `columns`, a new one for new columns.
function _duckdb_table_id!(store::TableStore, columns::TableColumns)::UInt16
    duckdb_tables = @atomic store.duckdb_tables
    while true
        id = get(duckdb_tables, columns, nothing)
        id === nothing || return id
        new_id = isempty(duckdb_tables) ? 0 : maximum(Int, values(duckdb_tables)) + 1
        new_id <= typemax(UInt16) || error("the store has no id left for a table with new columns")
        duckdb_tables, done = @atomicreplace store.duckdb_tables duckdb_tables => merge(duckdb_tables, Dict(columns => UInt16(new_id)))
        done && return UInt16(new_id)
    end
end

# Queue `table`, which `can_store_table` accepts, to be saved under `stored`. The table waits in the
# queue once this returns, so a read with the `StoredTable` that this gives finds it, there or in the
# file.
function Base.append!(store::TableStore, stored::StoredKey, table)::StoredTable
    julia_type = get(store.type_texts, typeof(table), nothing)
    if julia_type === nothing
        julia_type = something(_serialize_hex(typeof(table)))
        store.type_texts[typeof(table)] = julia_type
    end
    waiting = TableToWrite(stored, table, julia_type)
    columns = _table_columns(table)
    _require_open(store)
    duckdb_table_id = _duckdb_table_id!(store, columns)
    return _change!(store) do queue, _
        seq = (@atomic store.next_seq += UInt32(1)) - UInt32(1)
        seq < typemax(UInt32) || error("Processed-data cache exhausted its UInt32 sequence space")
        key = (duckdb_table_id, seq)
        _queued!(_ -> BufferMutation{TableToWrite}(BUFFER_APPEND, waiting), store, queue, key)
        return StoredTable(key, julia_type, _row_count(table))
    end
end

# Look up in the file the tables saved under `keys`. A key without a table has no entry.
function find_tables(store::TableStore, keys::AbstractVector{StoredKey})::Dict{StoredKey,StoredTable}
    found = Dict{StoredKey,StoredTable}()
    _with_reader(store.writer) do connection
        ## The file may have closed since the read started.
        _require_open(store)
        for batch in key_batches(keys)
            for row in _execute_on_duckdb_threads(connection,
                    "SELECT revision, duckdb_table, seq, julia_type, rows FROM stored_tables $(batch.condition)")
                found[(batch.type, UInt64(row.revision))] =
                    StoredTable((UInt16(row.duckdb_table), UInt32(row.seq)), String(row.julia_type), Int(row.rows))
            end
        end
    end
    return found
end

_queue_empty(store::AbstractDatabaseStore)::Bool = isempty((@atomic store.buffers).queued)

# Whether `writer` writes now: a change waits, and the file closes, a limit is reached, or the
# interval has passed since the last write.
function _flush_due(writer::Writer, now::Float64)::Bool
    all(_queue_empty, @atomic writer.stores) && return false
    return (@atomic writer.closing) || any(_full, @atomic writer.stores) ||
        now - writer.last_flush >= (@atomic writer.limits).interval
end

"""
    set_write_limits!(store, limits::WriteLimits) -> WriteLimits

Write the changes that wait in memory for the file of `store` by `limits` from now on, for every
store of the same file. A store that keeps no changes waiting for a file, as a `MemoryCache`, has
no use for them.
"""
set_write_limits!(::DataBrowserAPI.AbstractStore, limits::WriteLimits)::WriteLimits = limits

# Write the changes `taken`, which the writer took from `store`.
_flush!(store::AbstractDatabaseStore, taken::Queue)::Nothing = _flush_to_db!(store, Dict(taken))

function _write_loop!(writer::Writer)::Nothing
    while true
        ## Each store with changes gives them to one batch.
        while !_flush_due(writer, time())
            idle = all(_queue_empty, @atomic writer.stores)
            (@atomic writer.closing) && idle && return nothing
            ## No queued rows means no flush deadline: the writer sleeps until a change comes. New
            ## limits give a new deadline.
            limits = @atomic writer.limits
            wait_until(writer.wakeup, idle ? Inf : writer.last_flush + limits.interval - time()) do
                ## A store added meanwhile counts too: its first change wakes the writer.
                (@atomic writer.closing) || (@atomic writer.limits) !== limits ||
                    idle && !all(_queue_empty, @atomic writer.stores) || _flush_due(writer, time())
            end
        end
        write_batch!(writer) || return nothing
    end
end

# How many seconds after a failed write the writer writes again.
const RETRY_INTERVAL = 1.0

# Write the changes queued in each store of `writer` as one batch, again and again until each store
# is written, and return whether it was: when the file closes, the writer gives up after a write that
# fails, and the next session computes the values that the file lacks. A function of its own, so that
# nothing keeps the batch once it is written: while the writer waits for the next changes, the
# variables of its loop would keep the last batch and every value in it.
function write_batch!(writer::Writer)::Bool
    ## Only the writer swaps the buffers of a store. It swaps them from the last store to the
    ## first: a task that changes two stores changes the first one first, as `prepare!` of a
    ## `DuckDBStore` forgets a key before it writes its rows, so a change that lands in this
    ## batch for a later store has its earlier change in this batch too. Swapped in the other
    ## order, the rows of a key could be written in this batch and deleted in the next.
    batches = Pair{AbstractDatabaseStore,Queue}[]
    for store in Iterators.reverse(@atomic writer.stores)
        buffers = @atomic store.buffers
        isempty(buffers.queued) && continue
        @atomic store.buffers = typeof(buffers)(typeof(buffers.queued)(), buffers.queued, buffers.flushes + 1)
        push!(batches, store => buffers.queued)
    end
    reverse!(batches)
    ## A task that counted itself in a queue before the swap still changes it.
    for (_, taken) in batches
        while (@atomic taken.active) > 0
            yield()
        end
    end
    writer.last_flush = time()
    ## The tasks that wait for room find it.
    wake!(writer.wakeup)
    for (store, taken) in batches
        ## TODO: a batch that DuckDB can never write, as one with a metadata value of more than half its
        ## memory limit, holds up the later ones until the file closes.
        while true
            closing = @atomic writer.closing
            try
                @timed_dbg _flush!(store, taken)
                break
            catch error
                ## The log gets one error, however many times the write fails again.
                if closing
                    @error "The last values could not be saved: the next session computes them again" exception=error
                elseif !(@atomic writer.failed)
                    @error "Values could not be saved: the store keeps in memory what its write limits allow, and tries again" exception=error
                end
            end
            @atomic writer.failed = true
            closing && return false
            ## The tasks that wait for room go on.
            wake!(writer.wakeup)
            wait_until(() -> (@atomic writer.closing), writer.wakeup, RETRY_INTERVAL)
        end
    end
    (@atomic writer.failed) && @info "Values are saved again"
    @atomic writer.failed = false
    for (store, _) in batches
        buffers = @atomic store.buffers
        @atomic store.buffers = typeof(buffers)(buffers.queued, nothing, buffers.flushes + 1)
    end
    return true
end

_read_mutation(::Nothing, key)::Tuple{Bool,Nothing} = (false, nothing)

# Whether a change of `key` waits in `buffers`, and its row: `nothing` for a deletion. The change
# that waits in `queued` came after the one in `writing`.
function _pending_row(buffers::Buffers{K}, key::K)::Tuple{Bool,Any} where {K}
    waiting, row = _read_mutation(buffers.queued, key)
    return waiting ? (waiting, row) : _read_mutation(buffers.writing, key)
end

function _read_mutation(
    queue::Queue{K,R},
    key::K,
)::Tuple{Bool,Union{Nothing,R}} where {K,R}
    mutation = get(queue, key, nothing)
    mutation === nothing && return (false, nothing)
    return mutation.kind === BUFFER_DELETE ? (true, nothing) : (true, mutation.row)
end

# Reads

_overlay!(rows::Dict, ::Nothing, wanted=Returns(true))::Nothing = nothing

# What a read gives for a row that waits: as one read from the file.
_read_row(row) = row
_read_row(row::SavedMetadata)::Dict{Symbol,Any} = rebuilt(row)

function _overlay!(
    rows::Dict{K},
    queue::Queue{K},
    wanted=Returns(true),
)::Nothing where {K}
    each_entry(queue.changes) do entry
        key, mutation = entry.key, current(entry)
        (mutation === nothing || !wanted(key)) && return
        if mutation.kind === BUFFER_DELETE
            delete!(rows, key)
        else
            rows[key] = _read_row(something(mutation.row))
        end
    end
    return nothing
end

# Add each row of `table`, a table read from the database as a `NamedTuple` of columns, to `rows`
# under its key. A function of its own, so that it is compiled for the types of the columns.
function _rows!(rows::Dict{K,R}, table::NamedTuple, key_columns::Tuple)::Nothing where {K,R}
    for position in eachindex(first(table))
        database_row = map(column -> column[position], table)
        values = map(column -> getproperty(database_row, column), key_columns)
        rows[convert(K, length(values) == 1 ? only(values) : values)] = R(database_row)
    end
    return nothing
end

# The rows of the table, or with `condition`, a SQL `WHERE` clause, only the rows that it selects;
# `wanted` then selects the same keys among the rows not written yet.
function Base.read(store::RowStore{K,R}, condition::String=""; wanted=Returns(true))::Dict{K,R} where {K,R}
    return _read_consistent(store, wanted) do connection
        table = Tables.columntable(_execute_on_duckdb_threads(
            connection, "SELECT * FROM $(store.table.quoted) $condition"))
        rows = Dict{K,R}()
        _rows!(rows, table, store.table.key_columns)
        return rows
    end
end

# The rows that `read_file(connection)` gives from the file of `store`, with the changes that wait
# in its queues on top, for the keys that `wanted` selects. A flush moves changes from the queues to
# the file: when one ran during the read, the read starts again, so that it misses no change.
function _read_consistent(read_file, store::AbstractDatabaseStore, wanted)
    while true
        _require_open(store)
        before = @atomic store.buffers
        rows = _with_reader(store.writer) do connection
            ## The file may have closed since the read started.
            _require_open(store)
            read_file(connection)
        end
        _require_open(store)
        after = @atomic store.buffers
        if after.flushes == before.flushes
            _overlay!(rows, after.writing, wanted)
            _overlay!(rows, after.queued, wanted)
            return rows
        end
    end
end

# Whether the table `key` waits in `buffers`, and a copy of it, as one read from the file is new:
# `nothing` for a deletion.
function _waiting_table(buffers::Buffers, key::StoredTableKey)::Tuple{Bool,Any}
    waiting, change = _pending_row(buffers, key)
    return waiting, change === nothing ? nothing : safe_copy(change.table)
end

# The most values that one query of a read returns, about 20 MiB of numbers, which the reader holds
# in memory once more while it copies them to their tables.
const READ_BATCH_VALUES = 2_500_000
const READ_BATCH_TABLES = 1024

"""
Read from the file the tables that are the keys of `row_counts`, each as a `NamedTuple` of columns.
`row_counts` gives the number of rows of each table.

A read is split into queries of at most `READ_BATCH_VALUES` values, and a table larger than that
has a query of its own.
"""
function _read_tables(store::TableStore, row_counts::Dict{StoredTableKey,Int})::Dict{StoredTableKey,Any}
    ## The sequence numbers of the tables to read from each DuckDB table.
    wanted = Dict{UInt16,Vector{UInt32}}()
    for (duckdb_table_id, seq) in keys(row_counts)
        push!(get!(() -> UInt32[], wanted, duckdb_table_id), seq)
    end
    found = Dict{StoredTableKey,Any}()
    ## The column names and DuckDB column types of each DuckDB table, as vectors, whose type is the
    ## same for tables of any number of columns.
    columns = Dict{UInt16,Tuple{Vector{String},Vector{String}}}()
    for ((names, types), duckdb_table_id) in (@atomic store.duckdb_tables)
        columns[duckdb_table_id] = (_strings(names), _strings(types))
    end
    for (duckdb_table_id, seqs) in wanted
        duckdb_table = _quote_identifier(_duckdb_table_name(duckdb_table_id))
        names, types = columns[duckdb_table_id]
        ## The number of values of each table: its rows times its columns.
        value_count(seq) = row_counts[(duckdb_table_id, seq)] * length(names)
        remaining = sort!(seqs)
        while !isempty(remaining)
            batch, batch_values = 1, value_count(remaining[1])
            while batch < min(length(remaining), READ_BATCH_TABLES) &&
                    batch_values + value_count(remaining[batch+1]) <= READ_BATCH_VALUES
                batch += 1
                batch_values += value_count(remaining[batch])
            end
            batch_seqs = splice!(remaining, 1:batch)
            rows = Dict(seq => row_counts[(duckdb_table_id, seq)] for seq in batch_seqs)
            tables = all(type -> haskey(DIRECT_READ_TYPES, type), types) ?
                _read_direct(store, duckdb_table, rows, names, types) : nothing
            tables === nothing && (tables = _read_converted(store, duckdb_table, rows))
            for (seq, table) in tables
                found[(duckdb_table_id, seq)] = table
            end
        end
    end
    return found
end

# The Julia element type of each DuckDB column type that a read copies straight from the query
# result, with no conversion.
const DIRECT_READ_TYPES = Dict{String,DataType}(
    "BOOLEAN" => Bool, "TINYINT" => Int8, "SMALLINT" => Int16, "INTEGER" => Int32, "BIGINT" => Int64,
    "UTINYINT" => UInt8, "USMALLINT" => UInt16, "UINTEGER" => UInt32, "UBIGINT" => UInt64,
    "FLOAT" => Float32, "DOUBLE" => Float64)

"""
Read tables from the DuckDB table `duckdb_table`, whose column types are all in `DIRECT_READ_TYPES`.
`rows` gives the sequence number of each table to read, with its number of rows.
Each value is copied from the chunks of the query result to its row in its table, with no other
copy. `nothing` when a column has a missing value; the caller reads those tables with
`_read_converted`.
"""
function _read_direct(store::TableStore, duckdb_table::String, rows::Dict{UInt32,Int}, names::Vector{String}, types::Vector{String})
    seqs = collect(keys(rows))
    element_types = [DIRECT_READ_TYPES[type] for type in types]
    columns = Dict{UInt32,Vector{AbstractVector}}(
        seq => AbstractVector[Vector{T}(undef, count) for T in element_types] for (seq, count) in rows)
    selected = join([SEQ_COLUMN; ROW_COLUMN; _quote_identifier.(names)], ", ")
    runs = Run[]
    complete = _with_reader(store.writer) do connection
        ## The file may have closed since the read started.
        _require_open(store)
        result = _execute_on_duckdb_threads(connection,
            "SELECT $selected FROM $duckdb_table WHERE $SEQ_COLUMN IN ($(join(seqs, ", ")))")
        try
            while (chunk = DuckDB.nextDataChunk(result)) !== missing
                try
                    size = Int(DuckDB.get_size(chunk))
                    all(index -> DuckDB.all_valid(chunk, index + 2), eachindex(element_types)) || return false
                    ## The chunk's own memory, of which the first `size` values are its rows.
                    _runs!(runs, columns, DuckDB.get_array(chunk, 1, UInt32), DuckDB.get_array(chunk, 2, UInt64), size)
                    for (index, T) in enumerate(element_types)
                        _scatter!(runs, index, DuckDB.get_array(chunk, index + 2, T))
                    end
                finally
                    DuckDB.destroy_data_chunk(chunk)
                end
            end
            return true
        finally
            DBInterface.close!(result)
        end
    end
    complete || return nothing
    data_names = Tuple(Symbol.(names))
    tables = Dict{UInt32,Any}()
    for seq in seqs
        tables[seq] = NamedTuple{data_names}(Tuple(columns[seq]))
    end
    return tables
end

"""
Read tables as `_read_direct` does, through DuckDB.jl's conversion of the query result to Julia
columns, which handles every column type and missing values.
"""
function _read_converted(store::TableStore, duckdb_table::String, rows::Dict{UInt32,Int})
    seq_name, row_name = Symbol(SEQ_COLUMN), Symbol(ROW_COLUMN)
    ## One materialized query, which DuckDB runs on all threads. Its rows come in no order; each
    ## value goes to its table and row by the seq and row columns.
    result = _with_reader(store.writer) do connection
        ## The file may have closed since the read started.
        _require_open(store)
        Tables.columntable(_execute_on_duckdb_threads(connection,
            "SELECT * FROM $duckdb_table WHERE $SEQ_COLUMN IN ($(join(keys(rows), ", ")))"))
    end
    data_names = Tuple(name for name in keys(result) if name ∉ (seq_name, row_name))
    seq_column, row_column = result[seq_name], result[row_name]
    ## A table deleted meanwhile has no rows, and its columns would stay undefined.
    present = Set{UInt32}(seq_column)
    columns = Dict{UInt32,Vector{AbstractVector}}(
        seq => AbstractVector[similar(result[name], count) for name in data_names] for (seq, count) in rows if count == 0 || seq in present)
    runs = _runs!(Run[], columns, seq_column, row_column, length(seq_column))
    for (index, name) in enumerate(data_names)
        _scatter!(runs, index, result[name])
    end
    return Dict(seq => NamedTuple{data_names}(Tuple(map(columns[seq]) do column
        ## The database reports a column as one that allows missing values when any row of the
        ## query has one; the column of a table without missing values comes back without it.
        Missing <: eltype(column) && !any(ismissing, column) ?
            convert(Vector{nonmissingtype(eltype(column))}, column) : column
    end)) for seq in keys(columns))
end

# Consecutive query rows that go to consecutive rows of one table: the columns of the table, the
# first row there, the first query row and the number of rows.
const Run = Tuple{Vector{AbstractVector},Int,Int,Int}

# The runs of the first `count` query rows, whose tables and rows are in `seqs` and `rows`. The
# rows of one table mostly follow each other, so a chunk of query rows has few runs.
function _runs!(runs::Vector{Run}, columns::Dict{UInt32,Vector{AbstractVector}}, seqs::AbstractVector, rows::AbstractVector, count::Int)
    empty!(runs)
    checkbounds(seqs, 1:count); checkbounds(rows, 1:count)
    position = 1
    @inbounds while position <= count
        run_end = position
        while run_end < count && seqs[run_end+1] == seqs[position] && rows[run_end+1] == rows[run_end] + 1
            run_end += 1
        end
        push!(runs, (columns[seqs[position]], Int(rows[position]), position, run_end - position + 1))
        position = run_end + 1
    end
    return runs
end

# Copy each run of `values` to the column `index` of its table.
function _scatter!(runs::Vector{Run}, index::Int, values::AbstractVector{T}) where {T}
    for (table, row, position, count) in runs
        copyto!(table[index]::Vector{T}, row, values, position, count)
    end
    return nothing
end

"""
The table that `columns` had when it was written: a table of the type `julia_type` (see
`StoredTable`), made with `Tables.materializer`. `nothing` when that type no longer exists, as after a
change of the project's code: the value counts as missing, so Core computes it again. Columns that
are such a table already stay as they are, so that Julia compiles nothing for the columns of each project.
"""
function _rebuilt_table(julia_type::String, @nospecialize(columns))
    T = try
        _deserialize_hex(julia_type)
    catch
        return nothing
    end
    return columns isa T ? columns : materialized(T, columns)
end

# A table of type `T` with the columns `columns`, just read. They are new arrays that nothing else
# holds, so the table may take them without copying them.
materialized(T, columns) = Tables.materializer(T)(columns)
# `DataFrame(columns)` copies each column by default, which doubles the memory a read fills.
materialized(::Type{<:DataFrame}, columns) = DataFrame(columns; copycols=false)

# Read `tables`, given by the keys of their values. The result has `nothing` for a table whose Julia
# type no longer exists, and `nothing` or no entry for one deleted before or during the read.
# `is_current(key)` tells whether the store still has this table under `key`: a deletion changes
# that first, and only then removes the table from the queue or from the file.
function Base.read(is_current, store::TableStore, tables::Dict{StoredKey,StoredTable})::Dict{StoredKey,Any}
    found = Dict{StoredKey,Any}()
    row_counts = Dict{StoredTableKey,Int}()
    _require_open(store)
    buffers = @atomic store.buffers
    for (key, stored) in tables
        waiting, table = _waiting_table(buffers, stored.key)
        ## A current table that does not wait is in the file, and so is its DuckDB table.
        waiting ? (found[key] = table) : is_current(key) && (row_counts[stored.key] = stored.rows)
    end
    from_file = _read_tables(store, row_counts)
    _require_open(store)
    for (key, stored) in tables
        haskey(from_file, stored.key) && is_current(key) && (found[key] = _rebuilt_table(stored.julia_type, from_file[stored.key]))
    end
    return found
end

# Flush

# The fields of `rows`, structs or tuples of one type, as one vector for each field.
_columns_of(rows::Vector{R}) where {R} = ntuple(i -> _column_of(rows, Val(i)), Val(fieldcount(R)))
_column_of(rows::Vector{R}, ::Val{field}) where {R,field} = fieldtype(R, field)[getfield(row, field) for row in rows]

# Delete the rows of `table` under `keys`.
_delete_keys!(connection, table::KeyedTable, keys::Vector{<:Tuple})::Nothing =
    _delete_rows!(connection, table.quoted, NamedTuple{table.key_columns}(_columns_of(keys)))

# Delete the rows of `table` that have the values of a row of `columns` in the columns of the same names.
function _delete_rows!(connection, table::AbstractString, columns::NamedTuple)::Nothing
    matches = join(("$table.$name = given.$name" for name in _quote_identifier.(String.(keys(columns)))), " AND ")
    return _append(connection, "DELETE FROM $table USING given WHERE $matches", columns)
end

function _flush_to_db!(
    store::RowStore{K,R},
    batch::Dict{K,BufferMutation{R}},
)::Nothing where {K,R}
    connection, table = store.writer.connection, store.table
    rows = R[something(mutation.row) for mutation in values(batch) if mutation.kind !== BUFFER_DELETE]
    _transaction(connection) do
        _delete_keys!(connection, table, K[key for (key, mutation) in batch if mutation.kind !== BUFFER_APPEND])
        isempty(rows) || _append(connection, table.name, _columns_of(rows))
    end
    return nothing
end

# Delete from the file the rows of the tables `keys`.
function _delete_tables!(connection, keys::Vector{StoredTableKey})::Nothing
    ## TODO: a cleanup outside the writes, which drops the DuckDB tables that no item uses, removes
    ## their rows of `table_columns`, compacts the file, and maybe rewrites the rows in the order
    ## of the items of the workspace. Deletes here stay cheap and read nothing.
    for duckdb_table_id in unique(first.(keys))
        _delete_rows!(connection, _quote_identifier(_duckdb_table_name(duckdb_table_id)),
            NamedTuple{(Symbol(SEQ_COLUMN),)}(([seq for (id, seq) in keys if id == duckdb_table_id],)))
    end
    return _delete_rows!(connection, "stored_tables", NamedTuple{(:duckdb_table, :seq)}(_columns_of(keys)))
end

function _flush_to_db!(
    store::TableStore,
    batch::Dict{StoredTableKey,BufferMutation{TableToWrite}},
)::Nothing
    ## The tables to append to each DuckDB table. A batch has room for all its entries in its first
    ## DuckDB table, so that the list does not grow step by step.
    deleted = StoredTableKey[]
    groups = Dict{UInt16,Vector{Pair{StoredTableKey,TableToWrite}}}()
    for (key, mutation) in batch
        if mutation.kind === BUFFER_DELETE
            push!(deleted, key)
        elseif mutation.kind === BUFFER_APPEND
            appends = get!(groups, key[1]) do
                sizehint!(Pair{StoredTableKey,TableToWrite}[], isempty(groups) ? length(batch) : 0)
            end
            push!(appends, key => something(mutation.row))
        else
            error("TableStore replaces a table with a deletion and an append, never an edit")
        end
    end
    ## The flush has three transactions, so that several tasks can append the rows of the tables. A
    ## reader finds a table through `stored_tables`, which is written last.
    ## A write that failed may have left the rows of some tables: they go before they are written again.
    (@atomic store.writer.failed) && foreach(appends -> append!(deleted, first.(appends)), values(groups))
    _transaction(store.writer.connection) do
        for (duckdb_table_id, appends) in groups
            names, types = _table_columns(first(appends).second.table)
            definitions = join(
                ("$(_quote_identifier(name)) $type" for (name, type) in zip(names, types)), ", ")
            duckdb_table = _quote_identifier(_duckdb_table_name(duckdb_table_id))
            _run(store.writer.connection, "CREATE TABLE IF NOT EXISTS $duckdb_table (" *
                "$SEQ_COLUMN UINTEGER, $ROW_COLUMN UBIGINT, $definitions)")
            _run(store.writer.connection, "INSERT INTO table_columns VALUES ($duckdb_table_id, " *
                "[$(join(sql_text.(names), ", "))], [$(join(sql_text.(types), ", "))]) ON CONFLICT (duckdb_table) DO NOTHING")
        end
        _delete_tables!(store.writer.connection, deleted)
    end
    isempty(groups) && return nothing

    ## The rows of one table follow each other in the file, and so do tables with consecutive
    ## sequence numbers. DuckDB keeps the smallest and largest number of each block of rows, so a
    ## read of one table then skips all blocks but one or two.
    foreach(appends -> sort!(appends; by=first), values(groups))
    ## Each task takes some of the tables of one DuckDB table until none is left.
    parts = Channel{Tuple{UInt16,UnitRange{Int}}}(Inf)
    for (duckdb_table_id, appends) in groups,
            part in Iterators.partition(eachindex(appends), cld(length(appends), TABLE_APPEND_TASKS))
        put!(parts, (duckdb_table_id, part))
    end
    close(parts)
    tasks = map(store.append_connections) do connection
        Base.Threads.@spawn for (duckdb_table_id, part) in parts
            names, _ = _table_columns(first(groups[duckdb_table_id]).second.table)
            _transaction(connection) do
                _append(connection, _duckdb_table_name(duckdb_table_id)) do rows
                    ## The tables of one DuckDB table have the same columns: `append!` chooses the
                    ## DuckDB table by the columns.
                    for ((_, seq), entry) in view(groups[duckdb_table_id], part)
                        columns, count = Tables.columns(entry.table), _row_count(entry.table)
                        append!(rows, AbstractVector[fill(seq, count), UnitRange{UInt64}(1, count),
                            (Tables.getcolumn(columns, i) for i in eachindex(names))...], count)
                    end
                end
            end
        end
    end
    ## Every task finishes before the tables are listed in `stored_tables`, also when one fails.
    waitall(tasks; failfast=false)

    _transaction(store.writer.connection) do
        entries = [(entry.stored..., key..., entry.julia_type, UInt64(_row_count(entry.table)))
            for appends in values(groups) for (key, entry) in appends]
        _append(store.writer.connection, "stored_tables", _columns_of(entries))
    end
    return nothing
end

# Lifecycle

# Close the connections that a store of a database table opened for itself, besides those of its
# writer.
_close_connections!(::AbstractDatabaseStore)::Nothing = nothing
_close_connections!(store::TableStore)::Nothing = foreach(DBInterface.close!, store.append_connections)

"""
    close!(writer)

Write what waits in the stores of the file of `writer`, end its task, and close their connections.
"""
function close!(writer::Writer)::Nothing
    _, closed = @atomicreplace writer.closing false => true
    closed || error("cache store is already closed")
    wake!(writer.wakeup)
    try
        wait(writer.task)
        foreach(_close_connections!, writer.stores)
    finally
        ## A read that holds a connection ends first; the next one finds the store closed.
        close(writer.readers)
        DBInterface.close!(writer.connection)
    end
    return nothing
end
