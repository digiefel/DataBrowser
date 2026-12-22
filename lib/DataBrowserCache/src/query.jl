"""
One row of the table `states` of an [`ItemDatabase`](@ref), with its rows in the tables `members`
and `inputs`: the id of an item; `value`, the key of its latest value that has a result, or 0
while it has none; the type of the value, the state of the latest version and its error; where the tree
views show the item; its position in the order in which the items came to the workspace; the kind
of its value, whether that value is a group and whether the project groups by its kind; the ids of
its groups, each with whether it is one of the nearest; the kinds of the nearest groups; and the
ids of the items that its computation read. When `groups` and `inputs` are `nothing`, the rows of
the item in `members` and `inputs` stay as they are. `error` is `missing` unless the item failed, `kind`
unless the value is an item, and `group_kinds` unless the item is in a group whose value has a kind.
"""
const ItemRow = @NamedTuple{id::String, value::Int, type::String, state::String,
    error::Union{Missing,String}, shelf::String, position::Int, kind::Union{Missing,String}, group::Bool, groupby::Bool,
    groups::Union{Nothing,Vector{Pair{String,Bool}}}, group_kinds::Union{Missing,String}, inputs::Union{Nothing,Vector{String}}}

"""
The label and the metadata of one value: a row of the table `item_values` of an
[`ItemDatabase`](@ref), as a reader gets it.
"""
const ValueRow = Pair{String,Dict{Symbol,Any}}

"""
The label and the metadata of one value, as the worker described it for the table `item_values` of
an [`ItemDatabase`](@ref), which holds the same saved forms (see [`SavedMetadata`](@ref)).
"""
const SavedRow = Pair{String,SavedMetadata}

"""
A change of the table `item_values` of an [`ItemDatabase`](@ref): the position of an item (see
[`ItemRow`](@ref)), the key of its latest value, or 0 while it has none, and the
[`SavedRow`](@ref) of that value, or the label of the item without metadata while it has none,
which replaces the row of the item.
"""
const ValueEdit = Tuple{Int,Int,SavedRow}

"""
    ItemDatabase(path, schema, stamp=UInt64(0), before=typemax(Int))

The tables of the items of one workspace, under the schema `schema` of the DuckDB file at `path`,
or in memory when `path` is `nothing`, for [`query`](@ref) and for any DuckDB tool:

- `item_values`: one row for each item, under the `position` of the item and the key of its latest
  `value` that has a result, with the `label` and the metadata of that value; or, while the item
  has no such value, under the `value` 0, with the label that it has meanwhile, and
  one column for each metadata name, which holds the values as `StructUtils.lower` gives them;
  `wide_columns` lists these columns with the Julia type of their values;
- `states`: one row for each item, with the columns `id`; `value`, the key of its latest value
  that has a result, or `NULL`; `type`, `state`, `error`; `shelf`,
  where the tree views show the item: `tree`, `inbox` for a source item whose read has given no
  result yet, `failed` for one whose read failed, and `assigned` for an item that a script or a
  view assigns; `position`, its position in the order in which the items came to the workspace;
  `kind`, the `kind` of the type of its value, such as `Folder`; `group`, whether its value is a
  group; `groupby`, whether the project groups by its kind; and `group_kinds`, the kinds of its
  nearest groups, one on each line of the text, after `+` when the project groups by the kind and
  after `-` when it does not;
- `items`: a view with one row for each item, with the columns `id` and `label`, and one column for
  each metadata name other than `id` and `label`, from the row of `item_values` of the item;
- `items_at(placed)`: the rows of `items` of the items at the positions in the column `_position`
  of the table named `placed`, as `items_at('_placed')`. DuckDB joins the two tables of `items`
  for each item before it filters, so a query that needs a few items reads them much faster
  from `items_at`: 1,000 of 1 million items in 33 ms, against 250 ms through `items`;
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

In the view `items`, `missing` is SQL `NULL`. The values of one name have one type: a value of
another type gives the column that type, and the column loses the values it had. Metadata named
`position`, `value`, `label` or `id` is left out, as those are columns of the tables.

Opening keeps the tables that have the stamp `stamp` and a last generation under `before`, and
`table.kept` is then `true`. It empties any other, as those of an earlier format, and gives them
another random `table.stamp`. `table.generation` and `table.since` are those that opening found.
[`edit!`](@ref) replaces rows, and [`read_values`](@ref) reads the labels and metadata of values.
"""
mutable struct ItemDatabase
    ## `edit!` writes through `writer`, and queries read through `reader` under `reading`: DuckDB
    ## gives each query the state of the last commit. Closing `database` closes the file.
    const database::DuckDB.DB
    const writer::DuckDB.Connection
    const reader::DuckDB.Connection
    const reading::ReentrantLock
    ## The metadata columns of `item_values`, which the table `wide_columns` keeps for the next
    ## opening.
    @atomic columns::Columns
    const kept::Bool
    const stamp::UInt64
    const generation::Int
    const since::Int
    ## The number of the rows of `recent`.
    recent::Int
end

const STATES_COLUMNS = "id VARCHAR, value BIGINT, type VARCHAR, state VARCHAR, error VARCHAR, shelf VARCHAR, position BIGINT, kind VARCHAR, \"group\" BOOLEAN, groupby BOOLEAN, group_kinds VARCHAR"
const MEMBERS_COLUMNS = "group_id VARCHAR, member_id VARCHAR, nearest BOOLEAN"

# The format of the tables, which they save with their stamp, so that opening empties tables of
# another format. Change it with the columns of the tables.
const TABLES_FORMAT = UInt64(9)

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
    if kept
        recent = only(_execute_on_duckdb_threads(writer, "SELECT count(*) AS n FROM $quoted.recent")).n
    else
        recent = 0
        _run(writer, "DROP SCHEMA IF EXISTS $quoted CASCADE")
        _run(writer, "CREATE SCHEMA $quoted")
        _run(writer, "CREATE TABLE $quoted.item_values (position BIGINT, value BIGINT, label VARCHAR)")
        _run(writer, "CREATE TABLE $quoted.states ($STATES_COLUMNS)")
        _run(writer, "CREATE TABLE $quoted.members ($MEMBERS_COLUMNS)")
        _run(writer, "CREATE TABLE $quoted.inputs (id VARCHAR, input_id VARCHAR)")
        _run(writer, "CREATE TABLE $quoted.tags (id VARCHAR, tag VARCHAR)")
        _run(writer, "CREATE TABLE $quoted.wide_columns (table_name VARCHAR, column_name VARCHAR, metadata_name VARCHAR, julia_type VARCHAR, sql_type VARCHAR)")
        _run(writer, "CREATE TABLE $quoted.recent (generation BIGINT, id VARCHAR, position BIGINT)")
        stamp = rand(UInt64)
        _run(writer, "CREATE TABLE $quoted.written AS SELECT -1::BIGINT AS generation, -1::BIGINT AS since, $(stamp ⊻ TABLES_FORMAT)::UBIGINT AS stamp")
    end
    known = _read_columns(writer, schema, "item_values")
    ## A query names the tables without their schema.
    foreach(connection -> _run(connection, "USE $quoted"), (writer, reader))
    foreach(sql -> _run(writer, sql), _items_view_sql(known))
    return ItemDatabase(database, writer, reader, ReentrantLock(), known, kept, stamp,
        kept ? last.generation : -1, kept ? last.since : -1, recent)
end

# The metadata names that are columns of the tables themselves.
const RESERVED_NAMES = (:position, :value, :label, :id)

# The statements that make the view `items`, with the id and the label of each item and one column
# for each metadata name, and the macro `items_at`, with the same columns for the items at some
# positions only.
function _items_view_sql(known::Columns)::Vector{String}
    columns = "s.id, coalesce(v.label, s.id) AS label" * join(", v." * _quote_identifier(String(name)) for name in known.order)
    joined(states, values) = "FROM $states s LEFT JOIN $values v ON v.position = s.position AND v.value = coalesce(s.value, 0)"
    at(table) = "(FROM $table WHERE position IN (SELECT _position FROM query_table(placed)))"
    return ["CREATE OR REPLACE VIEW items AS SELECT $columns $(joined("states", "item_values"))",
        "CREATE OR REPLACE MACRO items_at(placed) AS TABLE SELECT $columns $(joined(at("states"), at("item_values")))"]
end

# Add to `item_values` a column for each metadata name of `values` that it has no column for, or
# has with another type, in a transaction of its own, and make the view `items` again. A name whose
# column changes type changes how the view sorts every item, which `since` of `written` then says.
function _add_value_columns!(table::ItemDatabase, values, generation::Int)::Columns
    connection, found = table.writer, @atomic table.columns
    known = _with_columns(found, (last(row) for (_, _, row) in values), (name, _) -> name; retype=true, reserved=RESERVED_NAMES)
    known === found && return found
    _transaction(connection) do
        _add_columns!(connection, "item_values", known)
        any(name -> haskey(found.columns, name), known.pending) && _run(connection, "UPDATE written SET since = $generation")
    end
    known = Columns(known.columns, known.typed, known.order, Symbol[])
    foreach(sql -> _run(connection, sql), _items_view_sql(known))
    @atomic table.columns = known
    return known
end

"""
    edit!(table::ItemDatabase, values, rows; generation, kept=typemax(Int))

Replace rows of `table` in one transaction, the number `generation`, higher than those before:
the rows of `item_values` that each [`ValueEdit`](@ref) of `values` changes, and the rows of the
item `id` in the tables `states`, `members` and `inputs`, for each pair `id => row` of `rows`,
which give way to `row`, an [`ItemRow`](@ref), or to nothing when `row` is `nothing`. A removed
item also loses its row of `item_values`. A metadata name that the table did not have, or had with
another type, gives its column first. The table `recent` keeps the rows of every generation after `kept`,
and may lose the others.
"""
function edit!(table::ItemDatabase, values::AbstractVector{ValueEdit},
        rows::AbstractVector{<:Pair{String,<:Union{Nothing,ItemRow}}}; generation::Int, kept::Int=typemax(Int))::Nothing
    connection = table.writer
    known = _add_value_columns!(table, values, generation)
    ## The appender writes only to the tables of the connection: the rows go to such tables first,
    ## and then to the tables of the schema.
    _run(connection, "CREATE OR REPLACE TEMP TABLE edited (id VARCHAR, linked BOOLEAN)")
    _run(connection, "CREATE OR REPLACE TEMP TABLE staged_members ($MEMBERS_COLUMNS)")
    _run(connection, "CREATE OR REPLACE TEMP TABLE staged_inputs (id VARCHAR, input_id VARCHAR)")
    _run(connection, "CREATE OR REPLACE TEMP TABLE staged_states ($STATES_COLUMNS)")
    _append_table!(connection, "edited") do appender
        for (x, row) in rows
            DuckDB.append(appender, x)
            DuckDB.append(appender, row === nothing || row.groups !== nothing)
            DuckDB.end_row(appender)
        end
    end
    _run(connection, "CREATE OR REPLACE TEMP TABLE staged_values AS SELECT " *
        join(["position"; "value"; "label"; [_quote_identifier(String(name)) for name in known.order]], ", ") * " FROM item_values LIMIT 0")
    _append_table!(connection, "staged_values") do appender
        cells = MetadataAppender(appender, known, 3)
        try
            for (position, value, row) in values
                foreach(x -> DuckDB.append(appender, x), (position, value, first(row)))
                _append_cells!(cells, last(row))
                DuckDB.end_row(appender)
            end
        finally
            close(cells)
        end
    end
    ## The rows of `members` and `inputs`: a group and its member, an item and its input.
    for (staged, found) in (("staged_members", row -> ((group, row.id, nearest) for (group, nearest) in row.groups)),
            ("staged_inputs", row -> ((row.id, input) for input in row.inputs)))
        _append_table!(connection, staged) do appender
            for (_, row) in rows, cells in (row === nothing || row.groups === nothing ? () : found(row))
                foreach(x -> DuckDB.append(appender, x), cells)
                DuckDB.end_row(appender)
            end
        end
    end
    _append_table!(connection, "staged_states") do appender
        for (_, row) in rows
            row === nothing && continue
            foreach(x -> DuckDB.append(appender, x), (row.id, row.value == 0 ? missing : row.value, row.type, row.state,
                row.error, row.shelf, row.position, row.kind, row.group, row.groupby, row.group_kinds))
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
        ## Each item has one row, of its latest value.
        _run(connection, "DELETE FROM item_values WHERE position IN (SELECT position FROM staged_values)")
        removed == 0 || _run(connection, "DELETE FROM item_values WHERE position IN " *
            "(SELECT position FROM states WHERE id IN (SELECT id FROM edited EXCEPT SELECT id FROM staged_states))")
        _run(connection, "INSERT INTO item_values BY NAME SELECT * FROM staged_values")
        _run(connection, "DELETE FROM states WHERE id IN (SELECT id FROM edited)")
        _run(connection, "DELETE FROM members WHERE member_id IN (SELECT id FROM edited WHERE linked)")
        _run(connection, "DELETE FROM inputs WHERE id IN (SELECT id FROM edited WHERE linked)")
        _run(connection, "INSERT INTO states SELECT * FROM staged_states")
        _run(connection, "INSERT INTO members SELECT * FROM staged_members")
        _run(connection, "INSERT INTO inputs SELECT * FROM staged_inputs")
    end
    table.recent = recent
    return nothing
end

# Fill the temporary table `_keys` of `connection` with the pairs of a position and a value key.
function _stage_keys!(connection, positions::AbstractVector{<:Integer}, keys::AbstractVector{<:Integer})::Nothing
    _run(connection, "CREATE OR REPLACE TEMP TABLE _keys (position BIGINT, value BIGINT)")
    _append_table!(connection, "_keys") do appender
        for (position, key) in zip(positions, keys)
            DuckDB.append(appender, Int(position))
            DuckDB.append(appender, Int(key))
            DuckDB.end_row(appender)
        end
    end
    return nothing
end

"""
    read_values(table::ItemDatabase, positions, keys) -> Dict{Int,ValueRow}

The row of `item_values` of each item of `positions`, by its position, as the last commit of
`table` has it, when the row holds the value with the key at the same place in `keys`, or 0 for the
label of an item without a value. An item whose row holds another value, or that has no row, is
left out; so is metadata whose type is not loaded.
"""
function read_values(table::ItemDatabase, positions::AbstractVector{<:Integer}, keys::AbstractVector{<:Integer})::Dict{Int,ValueRow}
    found = Dict{Int,ValueRow}()
    isempty(keys) && return found
    @lock table.reading begin
        connection = table.reader
        ## DuckDB crashes Julia when a closed connection runs a query.
        isopen(connection) || error("The tables of the items are closed, as their workspace is")
        _stage_keys!(connection, positions, keys)
        while true
            ## A column that the writer adds meanwhile is read again with the rows that need it.
            known = @atomic table.columns
            result = _execute_on_duckdb_threads(connection, "SELECT v.position, v.label" *
                join(", v." * _quote_identifier(String(column)) for column in known.order) *
                " FROM item_values v JOIN _keys k ON v.position = k.position AND v.value = k.value")
            cells = try _columns(result) finally DBInterface.close!(result) end
            (@atomic table.columns) === known || continue
            positions = cells[:position]
            for (position, label, dict) in zip(positions, cells[:label], _metadata(cells, length(positions), known))
                found[Int(position)] = String(label) => dict
            end
            return found
        end
    end
end

"""
    saved_values(table::ItemDatabase, positions, keys) -> Set{Int}

The positions among `positions` whose items have a row in the table `item_values` of the last
commit of `table` that holds the value with the key at the same place in `keys`.
"""
function saved_values(table::ItemDatabase, positions::AbstractVector{<:Integer}, keys::AbstractVector{<:Integer})::Set{Int}
    found = Set{Int}()
    isempty(keys) && return found
    @lock table.reading begin
        connection = table.reader
        isopen(connection) || error("The tables of the items are closed, as their workspace is")
        _stage_keys!(connection, positions, keys)
        result = _execute_on_duckdb_threads(connection, "SELECT v.position FROM item_values v JOIN _keys k ON v.position = k.position AND v.value = k.value")
        cells = try Tables.columntable(result) finally DBInterface.close!(result) end
        foreach(position -> push!(found, Int(position)), cells.position)
    end
    return found
end

"""
    metadata_types(table::ItemDatabase) -> Vector{Pair{Symbol,Type}}

The metadata names of the values of `table`, each with a type that its values have, as the
columns of `item_values` are now; a type that is not loaded is left out.
"""
metadata_types(table::ItemDatabase)::Vector{Pair{Symbol,Type}} =
    Pair{Symbol,Type}[column.metadata => column.type for column in values((@atomic table.columns).columns) if column.type !== nothing]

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
    query(table::ItemDatabase, sql) -> DataFrame

Run the SQL statement `sql` on the tables of `table`, such as
`"SELECT id FROM items WHERE temperature > 300"`, and give its result as a `DataFrame`. DuckDB keeps a
result in its own format, so each column is converted once into a new Julia vector, which the
`DataFrame` takes without a second copy.
"""
query(table::ItemDatabase, sql::AbstractString)::DataFrame = @lock table.reading begin
    ## DuckDB crashes Julia when a closed connection runs a query.
    isopen(table.reader) || error("The tables of the items are closed, as their workspace is")
    DataFrame(_execute_on_duckdb_threads(table.reader, sql); copycols=false)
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
