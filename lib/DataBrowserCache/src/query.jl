"""
One row of the table `states` of an [`ItemDatabase`](@ref), with its rows in the tables `members`
and `inputs`: the id of an item; `value`, the key of its latest value that has a result, which
names the row of the table `item_values` with its label and metadata, or 0 while it has none;
`label`, the label of the item while it has no such value, or `missing` to keep the label that the
table has; the type of the value, the state of the latest version and its error; where the tree
views show the item; its position in the order in which the items came to the workspace; the kind
of its value, whether that value is a group and whether the project groups by its kind; the ids of
its groups, each with whether it is one of the nearest; the kinds of the nearest groups; and the
ids of the items that its computation read. When `groups` and `inputs` are `nothing`, the rows of
the item in `members` and `inputs` stay as they are. `error` is `missing` unless the item failed, `kind`
unless the value is an item, and `group_kinds` unless the item is in a group whose value has a kind.
"""
const ItemRow = @NamedTuple{id::String, value::Int, label::Union{Missing,String}, type::String, state::String,
    error::Union{Missing,String}, shelf::String, position::Int, kind::Union{Missing,String}, group::Bool, groupby::Bool,
    groups::Union{Nothing,Vector{Pair{String,Bool}}}, group_kinds::Union{Missing,String}, inputs::Union{Nothing,Vector{String}}}

"""
The label and the metadata of one value, as the worker described it: one row of the table
`item_values` of an [`ItemDatabase`](@ref).
"""
const ValueRow = Pair{String,Dict{Symbol,Any}}

"""
A change of the table `item_values` of an [`ItemDatabase`](@ref): the position of an item (see
[`ItemRow`](@ref)), the key of its latest value, and the [`ValueRow`](@ref) of that value, which
replaces the row of the item, or `nothing`, which deletes the row of the item if it holds that
value.
"""
const ValueEdit = Tuple{Int,Int,Union{Nothing,ValueRow}}

"""
The metadata columns of the table `item_values`: each [`MetadataColumn`](@ref) by its name in the
table, the name of the column of each metadata name and Julia type, and the columns in the order of
the table. A value of `ValueColumns` never changes: a new column gives new `ValueColumns`.
"""
struct ValueColumns
    columns::Dict{Symbol,MetadataColumn}
    typed::Dict{Tuple{Symbol,Type},Symbol}
    order::Vector{Symbol}
end

"""
    ItemDatabase(path, schema, stamp=UInt64(0), before=typemax(Int))

The tables of the items of one workspace, under the schema `schema` of the DuckDB file at `path`,
or in memory when `path` is `nothing`, for [`query`](@ref) and for any DuckDB tool:

- `item_values`: one row for each item whose latest value has a result, under the `position` of
  the item and the key of that `value`, with its `label`, and
  one column for each metadata name and Julia type of its values, named as `temperature::Core.Int64`,
  which holds the values as `StructUtils.lower` gives them; `metadata_columns` lists these columns;
- `states`: one row for each item, with the columns `id`; `value`, the key of its latest value
  that has a result, or `NULL`; `label`, the label of the item
  while it has no such value; `type`, `state`, `error`; `shelf`,
  where the tree views show the item: `tree`, `inbox` for a source item whose read has given no
  result yet, `failed` for one whose read failed, and `assigned` for an item that a script or a
  view assigns; `position`, its position in the order in which the items came to the workspace;
  `kind`, the label of the type of its value, such as `Folder`; `group`, whether its value is a
  group; `groupby`, whether the project groups by its kind; and `group_kinds`, the kinds of its
  nearest groups, one on each line of the text, after `+` when the project groups by the kind and
  after `-` when it does not;
- `items`: a view with one row for each item, with the columns `id` and `label`, and one column for
  each metadata name other than `id` and `label`, from the row of `item_values` of the item;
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

In the view `items`, `missing` is SQL `NULL`. A metadata name whose values have several types, such
as an `Int` and a `String`, is a column of text; an `Int` and a `Float64` give a column of `DOUBLE`.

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
    ## The metadata columns of `item_values`, which the table `metadata_columns` keeps for the next
    ## opening; and, owned by `edit!`, the metadata names and types that cannot be saved.
    @atomic columns::ValueColumns
    const refused::Set{Tuple{Symbol,Type}}
    const kept::Bool
    const stamp::UInt64
    const generation::Int
    const since::Int
    ## The number of the rows of `recent`.
    recent::Int
end

const STATES_COLUMNS = "id VARCHAR, value BIGINT, label VARCHAR, type VARCHAR, state VARCHAR, error VARCHAR, shelf VARCHAR, position BIGINT, kind VARCHAR, \"group\" BOOLEAN, groupby BOOLEAN, group_kinds VARCHAR"
const MEMBERS_COLUMNS = "group_id VARCHAR, member_id VARCHAR, nearest BOOLEAN"

# The format of the tables, which they save with their stamp, so that opening empties tables of
# another format. Change it with the columns of the tables.
const TABLES_FORMAT = UInt64(7)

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
    columns, order, recent = Dict{Symbol,MetadataColumn}(), Symbol[], 0
    if kept
        recent = only(_execute_on_duckdb_threads(writer, "SELECT count(*) AS n FROM $quoted.recent")).n
        for row in _execute_on_duckdb_threads(writer, "SELECT column_name, metadata_name, julia_type, sql_type FROM $quoted.metadata_columns")
            name = String(row.julia_type)
            columns[Symbol(String(row.column_name))] = MetadataColumn(Symbol(String(row.metadata_name)), name, _named_type(name), String(row.sql_type))
        end
        for row in _execute_on_duckdb_threads(writer, "SELECT column_name FROM information_schema.columns " *
                "WHERE table_schema = ? AND table_name = 'item_values' ORDER BY ordinal_position", (String(schema),))
            name = Symbol(String(row.column_name))
            haskey(columns, name) && push!(order, name)
        end
    else
        _run(writer, "DROP SCHEMA IF EXISTS $quoted CASCADE")
        _run(writer, "CREATE SCHEMA $quoted")
        _run(writer, "CREATE TABLE $quoted.item_values (position BIGINT, value BIGINT, label VARCHAR)")
        _run(writer, "CREATE TABLE $quoted.states ($STATES_COLUMNS)")
        _run(writer, "CREATE TABLE $quoted.members ($MEMBERS_COLUMNS)")
        _run(writer, "CREATE TABLE $quoted.inputs (id VARCHAR, input_id VARCHAR)")
        _run(writer, "CREATE TABLE $quoted.tags (id VARCHAR, tag VARCHAR)")
        _run(writer, "CREATE TABLE $quoted.metadata_columns (column_name VARCHAR, metadata_name VARCHAR, julia_type VARCHAR, sql_type VARCHAR)")
        _run(writer, "CREATE TABLE $quoted.recent (generation BIGINT, id VARCHAR, position BIGINT)")
        stamp = rand(UInt64)
        _run(writer, "CREATE TABLE $quoted.written AS SELECT -1::BIGINT AS generation, -1::BIGINT AS since, $(stamp ⊻ TABLES_FORMAT)::UBIGINT AS stamp")
    end
    known = ValueColumns(columns, Dict{Tuple{Symbol,Type},Symbol}((column.metadata, column.type) => name
        for (name, column) in columns if column.type !== nothing), order)
    ## A query names the tables without their schema.
    foreach(connection -> _run(connection, "USE $quoted"), (writer, reader))
    _run(writer, _items_view_sql(known))
    return ItemDatabase(database, writer, reader, ReentrantLock(), known, Set{Tuple{Symbol,Type}}(), kept, stamp,
        kept ? last.generation : -1, kept ? last.since : -1, recent)
end

# Whether the DuckDB column type `sql` holds lists, structs or maps, which the appender cannot write.
_nested_sql(sql::AbstractString) = occursin(r"\[|STRUCT|MAP", sql)

# The statement that makes the view `items`: each metadata name other than `id` and `label` is one
# column, from its one column of `item_values`, or from several, as numbers when each holds numbers,
# and as text otherwise.
function _items_view_sql(known::ValueColumns)::String
    names = OrderedDict{Symbol,Vector{Symbol}}()
    for column in known.order
        name = known.columns[column].metadata
        name in (:id, :label) || push!(get!(Vector{Symbol}, names, name), column)
    end
    parts = String["s.id", "coalesce(v.label, s.label, s.id) AS label"]
    for (name, found) in names
        cells = String["v." * _quote_identifier(String(column)) for column in found]
        sqls = unique(String[known.columns[column].sql for column in found])
        cell = length(cells) == 1 ? only(cells) : length(sqls) == 1 ? "coalesce($(join(cells, ", ")))" :
            issubset(sqls, ("BIGINT", "DOUBLE")) ? "coalesce($(join(("CAST($c AS DOUBLE)" for c in cells), ", ")))" :
            "coalesce($(join(("CAST($c AS VARCHAR)" for c in cells), ", ")))"
        push!(parts, "$cell AS $(_quote_identifier(String(name)))")
    end
    return "CREATE OR REPLACE VIEW items AS SELECT $(join(parts, ", ")) FROM states s LEFT JOIN item_values v ON v.position = s.position AND v.value = s.value"
end

# Add to `item_values` a column for each metadata name and type of `values` that it has no column
# for, in a transaction of its own, and make the view `items` again. A value that cannot be saved
# and built again is left out, with a warning once for its name and type. A new type of a name that
# had a column changes how the view sorts every item, which `since` of `written` then says.
function _add_value_columns!(table::ItemDatabase, values, generation::Int)::ValueColumns
    connection, known = table.writer, @atomic table.columns
    columns, typed, order, changed = known.columns, known.typed, known.order, false
    for (_, _, row) in values, (name, value) in (row === nothing ? () : last(row))
        T = typeof(value)
        (value === missing || haskey(typed, (name, T)) || (name, T) in table.refused) && continue
        if !changed
            columns, typed, order, changed = copy(columns), copy(typed), copy(order), true
        end
        column = Symbol(name, "::", _type_name(T))
        found = get(columns, column, nothing)
        if found !== nothing
            ## The column of a type that was not loaded when the table opened, or of another type
            ## with the same name, such as one whose parameters `_type_name` leaves out.
            if found.type === nothing
                columns[column] = MetadataColumn(name, found.name, T, found.sql)
                typed[(name, T)] = column
            else
                push!(table.refused, (name, T))
                @warn "The metadata :$name of the type $T is left out of the query tables: its column also has the type $(found.type)"
            end
            continue
        end
        made = _new_column(name, value)
        if made isa String
            push!(table.refused, (name, T))
            @warn "The metadata :$name of the type $T is left out of the query tables: $made"
            continue
        end
        widens = any(c -> columns[c].metadata === name, order)
        _transaction(connection) do
            _run(connection, "ALTER TABLE item_values ADD COLUMN $(_quote_identifier(String(column))) $(made.sql)")
            _run(connection, "INSERT INTO metadata_columns VALUES (?, ?, ?, ?)", (String(column), String(name), made.name, made.sql))
            widens && _run(connection, "UPDATE written SET since = $generation")
        end
        columns[column], typed[(name, T)] = made, column
        push!(order, column)
    end
    changed || return known
    known = ValueColumns(columns, typed, order)
    _run(connection, _items_view_sql(known))
    @atomic table.columns = known
    return known
end

"""
    edit!(table::ItemDatabase, values, rows; generation, kept=typemax(Int))

Replace rows of `table` in one transaction, the number `generation`, higher than those before:
the rows of `item_values` that each [`ValueEdit`](@ref) of `values` changes, and the rows of the
item `id` in the tables `states`, `members` and `inputs`, for each pair `id => row` of `rows`,
which give way to `row`, an [`ItemRow`](@ref), or to nothing when `row` is `nothing`. A removed
item also loses its row of `item_values`. A metadata name or type that the table did not have adds
its column first. The table `recent` keeps the rows of every generation after `kept`,
and may lose the others.
"""
function edit!(table::ItemDatabase, values::AbstractVector{ValueEdit},
        rows::AbstractVector{<:Pair{String,<:Union{Nothing,ItemRow}}}; generation::Int, kept::Int=typemax(Int))::Nothing
    connection = table.writer
    known = _add_value_columns!(table, values, generation)
    columns = known.order
    ## The appender writes only to the tables of the connection, and no lists, structs or maps: the
    ## rows go to such tables first, where those columns are text, and then to the tables of the
    ## schema.
    _run(connection, "CREATE OR REPLACE TEMP TABLE edited (id VARCHAR, linked BOOLEAN)")
    _run(connection, "CREATE OR REPLACE TEMP TABLE edited_values (position BIGINT, value BIGINT)")
    _run(connection, "CREATE OR REPLACE TEMP TABLE staged_members ($MEMBERS_COLUMNS)")
    _run(connection, "CREATE OR REPLACE TEMP TABLE staged_inputs (id VARCHAR, input_id VARCHAR)")
    _run(connection, "CREATE OR REPLACE TEMP TABLE staged_states ($STATES_COLUMNS)")
    _run(connection, "CREATE OR REPLACE TEMP TABLE staged_values (position BIGINT, value BIGINT, label VARCHAR" *
        join(", $(_quote_identifier(String(column))) $(_nested_sql(known.columns[column].sql) ? "VARCHAR" : known.columns[column].sql)"
            for column in columns) * ")")
    _append_table!(connection, "edited") do appender
        for (x, row) in rows
            DuckDB.append(appender, x)
            DuckDB.append(appender, row === nothing || row.groups !== nothing)
            DuckDB.end_row(appender)
        end
    end
    _append_table!(connection, "edited_values") do appender
        for (position, value, row) in values
            row === nothing || continue
            DuckDB.append(appender, position)
            DuckDB.append(appender, value)
            DuckDB.end_row(appender)
        end
    end
    _append_table!(connection, "staged_values") do appender
        for (position, value, row) in values
            row === nothing && continue
            DuckDB.append(appender, position)
            DuckDB.append(appender, value)
            DuckDB.append(appender, first(row))
            for column in columns
                found = known.columns[column]
                x = get(last(row), found.metadata, missing)
                saved = typeof(x) === found.type ? _saved(x) : missing
                DuckDB.append(appender, saved !== missing && _nested_sql(found.sql) ? _saved_text(saved) : saved)
            end
            DuckDB.end_row(appender)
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
            foreach(x -> DuckDB.append(appender, x), (row.id, row.value == 0 ? missing : row.value, row.label, row.type, row.state,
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
        ## A row without a label keeps the label that the item had.
        _run(connection, "UPDATE staged_states SET label = s.label FROM states s WHERE staged_states.label IS NULL AND s.id = staged_states.id")
        ## Each item has one row, of its latest value.
        _run(connection, "DELETE FROM item_values WHERE position IN (SELECT position FROM staged_values)")
        _run(connection, "DELETE FROM item_values USING edited_values e WHERE item_values.position = e.position AND item_values.value = e.value")
        removed == 0 || _run(connection, "DELETE FROM item_values WHERE position IN " *
            "(SELECT position FROM states WHERE id IN (SELECT id FROM edited EXCEPT SELECT id FROM staged_states))")
        _run(connection, "INSERT INTO item_values BY NAME SELECT position, value, label" * join(", " * (_nested_sql(known.columns[column].sql) ?
            "CAST($(_quote_identifier(String(column))) AS $(known.columns[column].sql)) AS $(_quote_identifier(String(column)))" :
            _quote_identifier(String(column))) for column in columns) * " FROM staged_values")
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

The label and the metadata of the value of each key of `keys`, by its key, as the last commit of
`table` has them, for the items at the same places in `positions`. A value is left out when the row
of its item holds another value, or when the item has no row; so is metadata whose type is not
loaded.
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
            stored = Symbol[column for column in known.order if known.columns[column].type !== nothing]
            result = _execute_on_duckdb_threads(connection, "SELECT v.value, v.label" *
                join(", v." * _quote_identifier(String(column)) for column in stored) *
                " FROM item_values v JOIN _keys k ON v.position = k.position AND v.value = k.value")
            cells = try Tables.columntable(result) finally DBInterface.close!(result) end
            (@atomic table.columns) === known || continue
            dicts = Dict{Symbol,Any}[Dict{Symbol,Any}() for _ in cells.value]
            for column in stored
                _cells!(dicts, getproperty(cells, column), known.columns[column].type, known.columns[column].metadata)
            end
            for (key, label, dict) in zip(cells.value, cells.label, dicts)
                found[Int(key)] = String(label) => dict
            end
            return found
        end
    end
end

"""
    saved_values(table::ItemDatabase, positions, keys) -> Set{Int}

The keys among `keys` whose items, at the same places in `positions`, have a row of that value in
the table `item_values` of the last commit of `table`.
"""
function saved_values(table::ItemDatabase, positions::AbstractVector{<:Integer}, keys::AbstractVector{<:Integer})::Set{Int}
    found = Set{Int}()
    isempty(keys) && return found
    @lock table.reading begin
        connection = table.reader
        isopen(connection) || error("The tables of the items are closed, as their workspace is")
        _stage_keys!(connection, positions, keys)
        result = _execute_on_duckdb_threads(connection, "SELECT v.value FROM item_values v JOIN _keys k ON v.position = k.position AND v.value = k.value")
        cells = try Tables.columntable(result) finally DBInterface.close!(result) end
        foreach(key -> push!(found, Int(key)), cells.value)
    end
    return found
end

"""
    read_labels(table::ItemDatabase, ids) -> Dict{String,String}

The label of each item of `ids` that has no value with a result, as the last commit of `table` has
it, by its id. An item without such a label is left out.
"""
function read_labels(table::ItemDatabase, ids::AbstractVector{<:AbstractString})::Dict{String,String}
    found = Dict{String,String}()
    isempty(ids) && return found
    @lock table.reading begin
        connection = table.reader
        isopen(connection) || error("The tables of the items are closed, as their workspace is")
        _run(connection, "CREATE OR REPLACE TEMP TABLE _ids (id VARCHAR)")
        _append_table!(connection, "_ids") do appender
            for x in ids
                DuckDB.append(appender, String(x))
                DuckDB.end_row(appender)
            end
        end
        result = _execute_on_duckdb_threads(connection, "SELECT id, label FROM states WHERE label IS NOT NULL AND id IN (SELECT id FROM _ids)")
        cells = try Tables.columntable(result) finally DBInterface.close!(result) end
        foreach(((x, text),) -> found[String(x)] = String(text), zip(cells.id, cells.label))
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
