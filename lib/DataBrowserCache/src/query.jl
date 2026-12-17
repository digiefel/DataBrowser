"""
One row of the table `items` of an [`ItemDatabase`](@ref), with its rows in the other tables: the
id, label, type, state and error of an item, where the tree views show it, its position in the
order in which the items came to the workspace, the kind of its value, whether that value is a
group and whether the project groups by its kind, the ids of its groups, each with whether it is one
of the nearest, the kinds of the nearest groups, the ids of the items that its computation read, and
its metadata. `error` is `missing` unless the item failed, `kind` unless the value is an item, and
`group_kinds` unless the item is in a group whose value has a kind.
"""
const ItemRow = @NamedTuple{id::String, label::String, type::String, state::String, error::Union{Missing,String},
    shelf::String, position::Int, kind::Union{Missing,String}, group::Bool, groupby::Bool,
    groups::Vector{Pair{String,Bool}}, group_kinds::Union{Missing,String}, inputs::Vector{String}, metadata::Vector{Pair{Symbol,Any}}}

"""
    ItemDatabase(path, schema, stamp=UInt64(0), before=typemax(Int))

The tables of the items of one workspace, under the schema `schema` of the DuckDB file at `path`,
or in memory when `path` is `nothing`, for [`query_items`](@ref) and for any DuckDB tool:

- `items`: one row for each item, with the columns `id` and `label`, and one column for each
  metadata name other than `id` and `label`;
- `states`: one row for each item, with the columns `id`, `type`, `state`, `error`; `shelf`,
  where the tree views show the item: `tree`, `inbox` for a source item whose read has given no
  result yet, `failed` for one whose read failed, and `assigned` for an item that a script or a
  view assigns; `position`, its position in the order in which the items came to the workspace;
  `kind`, the label of the type of its value, such as `Folder`; `group`, whether its value is a
  group; `groupby`, whether the project groups by its kind; and `group_kinds`, the kinds of its
  nearest groups, one on each line of the text, after `+` when the project groups by the kind and
  after `-` when it does not;
- `members`: one row for each member of each group, with the columns `group_id` and `member_id`, and
  `nearest`, which is false when another group of the member is in the group too, as the group of a
  source that holds the folder of a file, and the file;
- `inputs`: one row for each item that the computation of an item read, with the columns `id` and
  `input_id`;
- `tags`: one row for each tag of each item, with the columns `id` and `tag`;
- `recent`: one row for each item that a recent transaction wrote, with its `id`, its `position` and the
  `generation` of the transaction, a number that grows from each to the next;
- `written`: one row, with the `generation` of the last transaction, or -1 before the first, and
  `since`, where `recent` has every item that a later transaction wrote; and the stamp of the tables.

A metadata value is in its column as `StructUtils.lower` gives it, and `missing` is SQL `NULL`. A
metadata name whose values have several types, such as an `Int` and a `String`, is a column of text;
an `Int` and a `Float64` give a column of `DOUBLE`.

Opening keeps the tables that have the stamp `stamp` and a last generation under `before`, and
`table.kept` is then `true`. It empties any other, as those of an earlier format, and gives them
another random `table.stamp`. `table.generation` and `table.since` are those that opening found.
[`edit!`](@ref) replaces rows.
"""
mutable struct ItemDatabase
    ## `edit!` writes through `writer`, and queries read through `reader` under `reading`: DuckDB
    ## gives each query the state of the last commit. Closing `database` closes the file.
    const database::DuckDB.DB
    const writer::DuckDB.Connection
    const reader::DuckDB.Connection
    const reading::ReentrantLock
    ## The DuckDB type of each metadata column, which the table `metadata_columns` keeps for the
    ## next opening.
    const columns::Dict{Symbol,String}
    const kept::Bool
    const stamp::UInt64
    const generation::Int
    const since::Int
    ## The number of the rows of `recent`.
    recent::Int
end

const STATES_COLUMNS = "id VARCHAR, type VARCHAR, state VARCHAR, error VARCHAR, shelf VARCHAR, position BIGINT, kind VARCHAR, \"group\" BOOLEAN, groupby BOOLEAN, group_kinds VARCHAR"
const MEMBERS_COLUMNS = "group_id VARCHAR, member_id VARCHAR, nearest BOOLEAN"

# The format of the tables, which they save with their stamp, so that opening empties tables of
# another format. Change it with the columns of the tables.
const TABLES_FORMAT = UInt64(5)

# The table `recent` loses its older rows when it has more than this.
const RECENT_ROWS = 100_000

function ItemDatabase(path::Union{Nothing,AbstractString}, schema::AbstractString, stamp::UInt64=UInt64(0), before::Int=typemax(Int))
    database = path === nothing ? DuckDB.DB() : DuckDB.DB(path)
    writer, reader = DBInterface.connect(database), DBInterface.connect(database)
    ## As for a store (see `open_duckdb_store`): DuckDB runs queries on threads of its own, which
    ## keep the pages they read in at most 256 MiB.
    _run(writer, "SET external_threads = 1")
    _run(writer, "SET threads = $(min(4, Sys.CPU_THREADS))")
    _run(writer, _memory_limit_sql(256))
    quoted = _quote_identifier(schema)
    found = only(_execute_on_duckdb_threads(writer,
        "SELECT count(*) AS n FROM information_schema.tables WHERE table_schema = ? AND table_name = 'written'", (String(schema),))).n
    last = found == 0 ? nothing : only(_execute_on_duckdb_threads(writer, "SELECT generation, since, stamp FROM $quoted.written"))
    kept = last !== nothing && last.stamp == stamp ⊻ TABLES_FORMAT && 0 <= last.generation < before
    columns, recent = Dict{Symbol,String}(), 0
    if kept
        recent = only(_execute_on_duckdb_threads(writer, "SELECT count(*) AS n FROM $quoted.recent")).n
        for row in _execute_on_duckdb_threads(writer, "SELECT name, sql FROM $quoted.metadata_columns")
            columns[Symbol(String(row.name))] = String(row.sql)
        end
    else
        _run(writer, "DROP SCHEMA IF EXISTS $quoted CASCADE")
        _run(writer, "CREATE SCHEMA $quoted")
        _run(writer, "CREATE TABLE $quoted.items (id VARCHAR, label VARCHAR)")
        _run(writer, "CREATE TABLE $quoted.states ($STATES_COLUMNS)")
        _run(writer, "CREATE TABLE $quoted.members ($MEMBERS_COLUMNS)")
        _run(writer, "CREATE TABLE $quoted.inputs (id VARCHAR, input_id VARCHAR)")
        _run(writer, "CREATE TABLE $quoted.tags (id VARCHAR, tag VARCHAR)")
        _run(writer, "CREATE TABLE $quoted.metadata_columns (name VARCHAR, sql VARCHAR)")
        _run(writer, "CREATE TABLE $quoted.recent (generation BIGINT, id VARCHAR, position BIGINT)")
        stamp = rand(UInt64)
        _run(writer, "CREATE TABLE $quoted.written AS SELECT -1::BIGINT AS generation, -1::BIGINT AS since, $(stamp ⊻ TABLES_FORMAT)::UBIGINT AS stamp")
    end
    ## A query names the tables without their schema.
    foreach(connection -> _run(connection, "USE $quoted"), (writer, reader))
    return ItemDatabase(database, writer, reader, ReentrantLock(), columns, kept, stamp, kept ? last.generation : -1, kept ? last.since : -1, recent)
end

"""
    edit!(table::ItemDatabase, rows; generation, kept=typemax(Int))

Replace the rows of `table`, one for each pair `id => row` of `rows`, in one transaction, the number
`generation`, higher than those before: the rows of
the item `id` in the tables `items`, `states`, `members` and `inputs` give way to `row`, an
[`ItemRow`](@ref), or to nothing when `row` is `nothing`. A metadata name or type that the table did
not have changes its columns first. The metadata of each row then holds the saved forms of its
values. The table `recent` keeps the rows of every generation after `kept`, and may lose the others.
"""
function edit!(table::ItemDatabase, rows::AbstractVector{<:Pair{String,<:Union{Nothing,ItemRow}}}; generation::Int, kept::Int=typemax(Int))::Nothing
    connection = table.writer
    ## The saved form of each metadata value takes its place in the row, `missing` for a value that
    ## `StructUtils` cannot lower; then the columns that a new name or type changes: two numeric
    ## types share a column of `DOUBLE`, and any other two a column of text.
    for (_, row) in rows, i in eachindex(row === nothing ? () : row.metadata)
        name, x = row.metadata[i]
        row.metadata[i] = name => (name in (:id, :label) ? missing : try _saved(x) catch; missing end)
    end
    for (_, row) in rows, (name, x) in (row === nothing ? () : row.metadata)
        x === missing && continue
        sql, known = something(_saved_sql(x), "VARCHAR"), get(table.columns, name, nothing)
        wider = known === nothing || known == sql ? sql : issubset((known, sql), ("BIGINT", "DOUBLE")) ? "DOUBLE" : "VARCHAR"
        wider == known && continue
        column = _quote_identifier(String(name))
        _transaction(connection) do
            _run(connection, known === nothing ? "ALTER TABLE items ADD COLUMN $column $wider" : "ALTER TABLE items ALTER $column TYPE $wider")
            _run(connection, "DELETE FROM metadata_columns WHERE name = ?", (String(name),))
            _run(connection, "INSERT INTO metadata_columns VALUES (?, ?)", (String(name), wider))
            ## A column of another type sorts every item in another way.
            known === nothing || _run(connection, "UPDATE written SET since = $generation")
        end
        table.columns[name] = wider
    end
    ## The appender writes only to the tables of the connection, and no lists, structs or maps: the
    ## rows go to such tables first, where those columns are text, and then to the tables of the
    ## schema.
    nested(sql) = occursin(r"\[|STRUCT|MAP", sql)
    columns = [(_quote_identifier(String(name)), name, sql) for (name, sql) in table.columns]
    _run(connection, "CREATE OR REPLACE TEMP TABLE edited (id VARCHAR)")
    _run(connection, "CREATE OR REPLACE TEMP TABLE staged_members ($MEMBERS_COLUMNS)")
    _run(connection, "CREATE OR REPLACE TEMP TABLE staged_inputs (id VARCHAR, input_id VARCHAR)")
    _run(connection, "CREATE OR REPLACE TEMP TABLE staged_states ($STATES_COLUMNS)")
    _run(connection, "CREATE OR REPLACE TEMP TABLE staged_items (id VARCHAR, label VARCHAR" *
        join(", $column $(nested(sql) ? "VARCHAR" : sql)" for (column, _, sql) in columns) * ")")
    _append_table!(connection, "edited") do appender
        for (x, _) in rows
            DuckDB.append(appender, x)
            DuckDB.end_row(appender)
        end
    end
    ## The rows of `members` and `inputs`: a group and its member, an item and its input.
    for (staged, found) in (("staged_members", row -> ((group, row.id, nearest) for (group, nearest) in row.groups)),
            ("staged_inputs", row -> ((row.id, input) for input in row.inputs)))
        _append_table!(connection, staged) do appender
            for (_, row) in rows, cells in (row === nothing ? () : found(row))
                foreach(x -> DuckDB.append(appender, x), cells)
                DuckDB.end_row(appender)
            end
        end
    end
    _append_table!(connection, "staged_states") do appender
        for (_, row) in rows
            row === nothing && continue
            foreach(x -> DuckDB.append(appender, x), (row.id, row.type, row.state, row.error, row.shelf, row.position, row.kind, row.group, row.groupby, row.group_kinds))
            DuckDB.end_row(appender)
        end
    end
    _append_table!(connection, "staged_items") do appender
        for (_, row) in rows
            row === nothing && continue
            foreach(x -> DuckDB.append(appender, x), (row.id, row.label))
            for (_, name, sql) in columns
                i = findfirst(cell -> first(cell) === name, row.metadata)
                x = i === nothing ? missing : last(row.metadata[i])
                DuckDB.append(appender, x === missing ? missing : nested(sql) || sql == "VARCHAR" && !(x isa AbstractString) ? _saved_text(x) :
                    sql == "DOUBLE" ? Float64(x) : x)
            end
            DuckDB.end_row(appender)
        end
    end
    removed, recent = count(row -> last(row) === nothing, rows), table.recent + length(rows)
    _transaction(connection) do
        _run(connection, "INSERT INTO recent SELECT $generation, id, position FROM staged_states")
        removed == 0 || _run(connection, "INSERT INTO recent SELECT $generation, id, position FROM states WHERE id IN (SELECT id FROM edited EXCEPT SELECT id FROM staged_states)")
        _run(connection, "UPDATE written SET generation = $generation")
        if recent > RECENT_ROWS
            through = min(kept, generation - 1)
            _run(connection, "DELETE FROM recent WHERE generation <= $through")
            _run(connection, "UPDATE written SET since = greatest(since, $through)")
            recent = only(_execute_on_duckdb_threads(connection, "SELECT count(*) AS n FROM recent")).n
        end
        _run(connection, "DELETE FROM items WHERE id IN (SELECT id FROM edited)")
        _run(connection, "DELETE FROM states WHERE id IN (SELECT id FROM edited)")
        _run(connection, "DELETE FROM members WHERE member_id IN (SELECT id FROM edited)")
        _run(connection, "DELETE FROM inputs WHERE id IN (SELECT id FROM edited)")
        _run(connection, "INSERT INTO items BY NAME SELECT id, label" *
            join(", " * (nested(sql) ? "CAST($column AS $sql) AS $column" : column) for (column, _, sql) in columns) * " FROM staged_items")
        _run(connection, "INSERT INTO states SELECT * FROM staged_states")
        _run(connection, "INSERT INTO members SELECT * FROM staged_members")
        _run(connection, "INSERT INTO inputs SELECT * FROM staged_inputs")
    end
    table.recent = recent
    return nothing
end

"""
    edit!(table::ItemDatabase, tags::AbstractDict)

Replace the table `tags` of `table` with the names in `tags`, a set of tag names for each item id.
"""
function edit!(table::ItemDatabase, tags::AbstractDict{String,<:AbstractSet{String}})::Nothing
    connection = table.writer
    _run(connection, "CREATE OR REPLACE TEMP TABLE staged_tags (id VARCHAR, tag VARCHAR)")
    _append_table!(connection, "staged_tags") do appender
        for (x, names) in tags, name in names
            DuckDB.append(appender, x)
            DuckDB.append(appender, name)
            DuckDB.end_row(appender)
        end
    end
    _transaction(connection) do
        _run(connection, "DELETE FROM tags")
        _run(connection, "INSERT INTO tags SELECT * FROM staged_tags")
    end
    return nothing
end

"""
    query_items(table::ItemDatabase, predicate) -> Vector{String}

The ids of the items of `table` that satisfy `predicate`, a SQL condition on its columns, such as
`"temperature > 300 AND sample = 'a'"`.
"""
query_items(table::ItemDatabase, predicate::AbstractString)::Vector{String} = @lock table.reading begin
    String[String(x.id) for x in _execute_on_duckdb_threads(table.reader, "SELECT id FROM items WHERE $(predicate)")]
end

"""
    read_tables(f, table::ItemDatabase)

Call `f(run, stage)` with the reader of `table`, in one transaction, so that every query of `f`
sees the same commit; when `f` throws, nothing that it made stays. `run(sql, parameters=())` runs a
statement and gives its rows as a named tuple of columns, and `stage(name, columns)` fills a temporary table `name` with `columns`, a
named tuple of vectors of text or of integers. Temporary tables stay with the reader
until a later call replaces them, so a later call of `f` can read what an earlier one made.
"""
function read_tables(f, table::ItemDatabase)
    @lock table.reading begin
        connection = table.reader
        ## DuckDB crashes Julia when a closed connection runs a query.
        isopen(connection) || error("The tables of the items are closed, as their workspace is")
        ## Close each result at once: until then DuckDB keeps the memory of its statement, which counts
        ## towards the memory limit of the next ones.
        function run(sql, parameters=())
            result = _execute_on_duckdb_threads(connection, sql, parameters)
            try
                return Tables.columntable(result)
            finally
                DBInterface.close!(result)
            end
        end
        function stage(name, columns)
            sql = (string(column, eltype(cells) <: Integer ? " BIGINT" : " VARCHAR") for (column, cells) in pairs(columns))
            _run(connection, "CREATE OR REPLACE TEMP TABLE $name ($(join(sql, ", ")))")
            _append_table!(connection, name) do appender
                for row in zip(columns...)
                    foreach(x -> DuckDB.append(appender, x), row)
                    DuckDB.end_row(appender)
                end
            end
        end
        _run(connection, "BEGIN TRANSACTION")
        found = try
            f(run, stage)
        catch
            _run(connection, "ROLLBACK")
            rethrow()
        end
        _run(connection, "COMMIT")
        return found
    end
end

"""
    checkpoint!(table::ItemDatabase)

Move what the last commits of `table` wrote from the write-ahead log of DuckDB into the file, so
that the next opening does not read the log again. It takes the time of the rows written since
the last checkpoint.
"""
checkpoint!(table::ItemDatabase)::Nothing = _run(table.writer, "CHECKPOINT")

"""
    close(table::ItemDatabase)

Close the file of `table`.
"""
function Base.close(table::ItemDatabase)::Nothing
    DBInterface.close!(table.writer)
    @lock table.reading DBInterface.close!(table.reader)
    DBInterface.close!(table.database)
    return nothing
end
