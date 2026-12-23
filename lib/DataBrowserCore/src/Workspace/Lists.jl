# The items of each list of a view, which `ordered!` sorts (see Orders.jl): the first level, and the
# members of each open group of a tree. The row of each item in `catalog.duckdb` says which of its
# groups are the nearest, and of which kinds these are (see `placement`). From these rows, DuckDB finds
# the items of the lists.
#
# What a view lists is a named tuple `asked`, which `page` makes from its arguments. A member shows
# under its group when the view groups by the kind of the group, and through a group of another kind,
# under the groups that hold that group. Without a filter, each list has one *variant*, `all`. With a
# filter, an open group has up to two lists:
#
# ```text
#     variant   the group                          its list holds
#     passed    passes, or is in one that passes   the items that the filter does not hide
#     seek      any other, and the first level     of these, only those that pass or hold an item that passes
# ```
#
# DuckDB makes these tables, which stay with the reader until it closes, so that after a change, it
# evaluates the filter for the items that changed alone:
#
# ```text
#     table      one row for                             columns
#     ungrouped  each group that has members, of a       group_id
#                kind that the view does not group by
#     passing    each item that passes                   id, position, showing (whether the view
#                                                        shows it, outside its input)
#     hidden     each item that the filter hides         id, position, showing
#     above      each group that holds an item that      id, holding (whether the view groups by
#                passes                                  it)
#     whole      each group that passes, and each        id
#                group in it
# ```

# A SQL list of `texts` for `IN`.
sql_list(texts)::String = isempty(texts) ? "(NULL)" : "(" * join(map(sql_text, collect(texts)), ", ") * ")"
# The name of the temporary table `part` of the view `id`.
view_table(id::AbstractString, part::AbstractString)::String = DataBrowserCache._quote_identifier("_view $id $part")

"""
    search_filter(filter, search) -> String

Internal. The SQL condition of a view whose state `filter` is the SQL condition `filter` and whose
state `search` holds the words `search`, separated by commas. An item needs one of the words without
`-` in its label or in the name of its kind, and none of those with `-`, ignoring case:

```julia
search_filter("pulse > 2", "run, -old")
# "(pulse > 2) AND contains(lower(concat_ws(' ', label, _kind)), 'run') AND NOT contains(lower(concat_ws(' ', label, _kind)), 'old')"
```
"""
function search_filter(filter::AbstractString, search::AbstractString)::String
    words = Base.filter(word -> !isempty(word) && word != "-", lowercase.(strip.(split(search, ','))))
    isempty(words) && return String(filter)
    holds(word) = "contains(lower(concat_ws(' ', label, _kind)), $(sql_text(word)))"
    wanted = [holds(word) for word in words if !startswith(word, '-')]
    parts = isempty(strip(filter)) ? String[] : ["($filter)"]
    isempty(wanted) || push!(parts, length(wanted) == 1 ? only(wanted) : "(" * join(wanted, " OR ") * ")")
    append!(parts, ["NOT " * holds(strip(chop(word; head=1, tail=0))) for word in words if startswith(word, '-')])
    return join(parts, " AND ")
end

"""
    split_filter(run, filter) -> FilterParts

Internal. The parts of `filter`, the SQL condition of a view: the `whole` condition; the parts of it
that hide the items that do not meet them, as one condition; whether another part looks for items, so
that a group that holds one opens; and whether the answer for an item depends on this `alone` and on the
tags, so that a change of another item cannot change it. DuckDB parses the condition.

```julia
split_filter(run, "pulse > 2 AND NOT contains(label, 'old')")
# FilterParts("pulse > 2 AND NOT contains(label, 'old')", "TRY((pulse > 2) AND (NOT contains(label, 'old')))", "TRY(NOT contains(label, 'old'))", true, true)
```
"""
function split_filter(run, filter::AbstractString)::FilterParts
    isempty(strip(filter)) && return FilterParts(filter, "true", "true", false, true)
    text = only(run("SELECT CAST(json_serialize_sql(CAST($(sql_text("SELECT 1 WHERE (\n$filter\n)")) AS VARCHAR)) AS VARCHAR) AS j").j)
    parsed = JSON.parse(text)
    parsed["error"] && throw(ArgumentError("The filter \"$filter\" is not a SQL condition: $(parsed["error_message"])"))
    node = parsed["statements"][1]["node"]
    condition = node["where_clause"]
    parts = condition["type"] == "CONJUNCTION_AND" ? condition["children"] : Any[condition]
    function sql(chosen)
        isempty(chosen) && return "true"
        node["where_clause"] = length(chosen) == 1 ? only(chosen) :
            Dict("class" => "CONJUNCTION", "type" => "CONJUNCTION_AND", "alias" => "", "query_location" => 0, "children" => chosen)
        statement = only(run("SELECT json_deserialize_sql(CAST(CAST($(sql_text(JSON.json(parsed))) AS VARCHAR) AS JSON)) AS s").s)
        found = "(" * chopprefix(statement, "SELECT 1 WHERE ") * ")"
        ## An item whose value the condition cannot compare, such as "n/a" with 2, does not meet it.
        ## DuckDB has no TRY around a subquery.
        return occursin("\"class\":\"SUBQUERY\"", text) ? found : "TRY$found"
    end
    ## DuckDB 2 writes a constant of the condition as its text, and DuckDB 1.5 as its value.
    istrue(x) = x["class"] == "CONSTANT" &&
        (haskey(x, "literal") ? x["literal"]["kind"] == "BOOLEAN" && x["literal"]["text"] == "true" : x["value"]["value"] === true)
    hides(part) = part["type"] == "OPERATOR_NOT" || part["type"] == "COMPARE_DISTINCT_FROM" && istrue(part["right"])
    alone = all(==("tags"), (lowercase(m[1]) for m in eachmatch(r"\"table_name\":\"([^\"]+)\"", text)))
    return FilterParts(filter, sql(parts), sql(Base.filter(hides, parts)), !all(hides, parts), alone)
end

# The SQL conditions on a row `s` of `states` that follow what a view asks: `grouped`, that the view
# groups by its kind, as `groupby` says, and the project for the other kinds, or that it groups by none
# for `nothing`; and `showing`, that the view shows the item, where `shelf` is `tree`, `failed` or
# `inbox` (see `shelf`), or `all` for `tree` with `failed`.
grouped_sql(::Nothing)::String = "false"
grouped_sql(groupby)::String = "(s.kind IS NOT NULL AND CASE WHEN s.kind IN $(sql_list(k for (k, on) in groupby if on)) THEN true " *
    "WHEN s.kind IN $(sql_list(k for (k, on) in groupby if !on)) THEN false ELSE s.groupby END)"
# Whether a view with the state `groupby` groups by `kind`, as `group_kind` gives it.
groups_kind(::Nothing, ::AbstractString)::Bool = false
groups_kind(groupby, kind::AbstractString)::Bool = get(groupby, chop(kind; head=1, tail=0), startswith(kind, '+'))
showing_sql(shelf)::String = shelf == "all" ? "s.shelf IN ('tree', 'failed')" : "s.shelf = $(sql_text(shelf))"
# That an item is in the table `_changed` of the items that changed (see `move!`).
const CHANGED_SQL = "s.position IN (SELECT _position FROM _changed)"

"""
    walk!(run, table, start, step) -> table

Internal. Make the temporary table `table` with the rows of the query `start`, then add the new rows
that the query `step(rows)` finds from the table `rows` of the rows added last, until it finds none.
So the tree goes up or down the groups, one level at a time. `run` runs a statement (see
[`read_tables`](@ref)).

A recursive query of SQL would do the same in one statement. However, DuckDB does not know how few
rows each level holds, and joins them with a hash table of every member of the workspace, which
takes hundreds of MiB for 1M items.
"""
function walk!(run, table::AbstractString, start::AbstractString, step)::String
    run("CREATE OR REPLACE TEMP TABLE $table AS SELECT DISTINCT * FROM ($start)")
    run("CREATE OR REPLACE TEMP TABLE _level AS SELECT * FROM $table")
    while only(run("SELECT count(*) AS n FROM _level").n) > 0
        run("CREATE OR REPLACE TEMP TABLE _next AS SELECT * FROM ($(step("_level"))) EXCEPT SELECT * FROM $table")
        run("INSERT INTO $table SELECT * FROM _next")
        run("CREATE OR REPLACE TEMP TABLE _level AS SELECT * FROM _next")
    end
    return table
end

# Make the table `ungrouped` of the view `id`, and give its name.
function ungrouped!(run, id, asked::OrderRequest)::String
    ungrouped = view_table(id, "ungrouped")
    run("CREATE OR REPLACE TEMP TABLE $ungrouped AS SELECT group_id FROM members EXCEPT SELECT s.id FROM states s WHERE $(grouped_sql(asked.groupby))")
    return ungrouped
end

"""
    under!(run, id, asked, table, parents; keep=parent -> "true", changed=false) -> table

Internal. Make the temporary table `table`, with the columns `_parent`, `_id` and `_position`, of the
items under each group that the query `parents` gives and that the view `id` groups by: the members
whose nearest group it is, and those of a group under it that the view does not group by. With `keep`, a
SQL condition on a row `e` of `members` under the group `parent`, the table holds only these members,
and with `changed`, only the items of the table `_changed`.
"""
function under!(run, id, asked::OrderRequest, table::AbstractString, parents::AbstractString; keep=parent -> "true", changed::Bool=false)::String
    ungrouped = view_table(id, "ungrouped")
    members = changed ? "(e.member_id IN (SELECT s.id FROM states s WHERE $CHANGED_SQL) OR e.member_id IN (FROM $ungrouped))" : "true"
    run("""
        CREATE OR REPLACE TEMP TABLE _direct AS
        SELECT e.group_id, e.member_id AS id FROM members e WHERE e.nearest AND $(keep("e.group_id")) AND $members
            AND e.group_id IN (SELECT s.id FROM states s WHERE $(grouped_sql(asked.groupby)) AND s.id IN ($parents))
        """)
    ## Only a group that the view does not group by passes its members on: most trees have none.
    walk!(run, "_through", "SELECT group_id, id FROM _direct WHERE id IN (FROM $ungrouped)", level -> """
        SELECT l.group_id, e.member_id AS id FROM $level l JOIN members e ON e.group_id = l.id
        WHERE e.nearest AND l.id IN (FROM $ungrouped) AND $(keep("l.group_id"))
        """)
    run("INSERT INTO _direct SELECT * FROM _through EXCEPT SELECT * FROM _direct")
    run("""
        CREATE OR REPLACE TEMP TABLE $table AS
        SELECT d.group_id AS _parent, s.id AS _id, s.position AS _position
        FROM _direct d JOIN states s ON s.id = d.id WHERE $(showing_sql(asked.shelf)) AND $(changed ? CHANGED_SQL : "true")
        """)
    return table
end

"""
    list_items!(run, id, asked, filters, parents; first_level=true, changed=false) -> rows

Internal. The items in the lists of the view `id`: the first level, and the lists of each group that the query
`parents` gives. `rows` is a table or a query with one row for each item of each list, with the
columns `_parent`, which is NULL at the first level, `_variant`, `_id`, `_position` and `_passes`. The
table `ungrouped` of the view is up to date, and so are those of its filter; the ids `asked.given`, if
any, are staged as `_given`. With `changed`, only the items of the table `_changed`.
"""
function list_items!(run, id, asked::OrderRequest, filters::FilterParts, parents::AbstractString; first_level::Bool=true, changed::Bool=false)::String
    (; shelf, groupby, given) = asked
    narrowed = narrows(filters)
    passing, hidden, above, whole, ungrouped = (view_table(id, part) for part in ("passing", "hidden", "above", "whole", "ungrouped"))
    showing, among = showing_sql(shelf), changed ? CHANGED_SQL : "true"
    ## With a filter, a list shows the items that pass and the groups above them, and every item
    ## under a group that passes.
    leads(x) = narrowed ? "$x IN (SELECT id FROM $passing UNION ALL SELECT id FROM $above)" : "true"
    if groupby === nothing
        run("CREATE OR REPLACE TEMP TABLE _items (_parent VARCHAR, _id VARCHAR, _position BIGINT)")
    else
        under!(run, id, asked, "_items", parents; changed,
            keep=parent -> narrowed ? "($(leads("e.member_id")) OR $parent IN (SELECT id FROM $whole))" : "true")
    end
    ## The first level: the ids of the input, or the items that are in no group that the view groups
    ## by, directly or through other groups.
    if !first_level
    elseif given !== nothing
        run("INSERT INTO _items SELECT NULL, _id, _position FROM _given WHERE $(leads("_id"))")
    elseif groupby === nothing
        run("INSERT INTO _items SELECT NULL, s.id, s.position FROM states s WHERE $showing AND $among AND $(leads("s.id"))")
    else
        ## The values of `group_kinds` that name a kind that the view groups by.
        inner = String[String(kinds) for kinds in run("SELECT DISTINCT group_kinds FROM states WHERE group_kinds IS NOT NULL").group_kinds
            if any(kind -> groups_kind(groupby, kind), split(kinds, '\n'))]
        outside = isempty(inner) ? "true" : "(s.group_kinds IS NULL OR s.group_kinds NOT IN $(sql_list(inner)))"
        ## The items that show under a group only through a group that the view does not group by.
        walk!(run, "_through", "SELECT s.id FROM states s WHERE NOT $outside AND s.id IN (FROM $ungrouped)",
            level -> "SELECT e.member_id AS id FROM members e WHERE e.nearest AND e.group_id IN (SELECT id FROM $level) AND e.group_id IN (FROM $ungrouped)")
        run("INSERT INTO _items SELECT NULL, s.id, s.position FROM states s WHERE $showing AND $outside AND $among AND $(leads("s.id")) AND s.id NOT IN (SELECT id FROM _through)")
    end
    narrowed || return "(SELECT _parent, 'all' AS _variant, _id, _position, false AS _passes FROM _items)"
    run("""
        CREATE OR REPLACE TEMP TABLE _filtered AS
        WITH keyed AS (
            SELECT *, _id IN (SELECT id FROM $passing) AS _passes, _id IN (SELECT id FROM $above WHERE holding) AS _holding
            FROM _items WHERE _id NOT IN (SELECT id FROM $hidden))
        SELECT _parent, 'passed' AS _variant, _id, _position, _passes FROM keyed WHERE _parent IN (SELECT id FROM $whole)
        UNION ALL
        SELECT _parent, 'seek' AS _variant, _id, _position, _passes FROM keyed WHERE _passes OR _holding
        """)
    return "_filtered"
end

# The groups that have lists in the view `id`: the expanded ones, and with a filter that looks for items, those
# that hold one. Each with its `position`, whether it has the variant `passed` (`whole`), and whether the
# view shows its members (`opens`): it is expanded, or the person did not collapse it.
function open_groups(run, id, asked::OrderRequest, filters::FilterParts)
    expanded = "s.id IN $(sql_list(asked.expanded))"
    holding = filters.seeks ? "s.id IN (SELECT id FROM $(view_table(id, "above")) WHERE holding)" : "false"
    whole = narrows(filters) ? "s.id IN (SELECT id FROM $(view_table(id, "whole")))" : "false"
    return run("""
        SELECT s.id, s.position, $whole AS whole, ($expanded) IS TRUE OR (s.id IN $(sql_list(asked.collapsed))) IS NOT TRUE AS opens
        FROM states s WHERE $(grouped_sql(asked.groupby)) AND ($expanded OR $holding)
        """)
end

# Make the tables `passing`, `hidden`, `above` and `whole` of the view `id`, or with `changed`, bring
# them up to date with the items of the table `_changed`.
function filter_items!(run, id, asked::OrderRequest, filters::FilterParts, project; changed::Bool=false)::Nothing
    passing, hidden, above, whole = (view_table(id, part) for part in ("passing", "hidden", "above", "whole"))
    grouped, showing = grouped_sql(asked.groupby), showing_sql(asked.shelf)
    ## A group passes only when another part of the filter than those that hide items accepts it.
    passes = filters.seeks ? filters.whole : "($(filters.whole)) AND NOT _group"
    ## The name of each kind, for the column `_kind`.
    kinds = String.(run("SELECT DISTINCT kind FROM states WHERE kind IS NOT NULL").kind)
    names = isempty(kinds) ? "SELECT NULL::VARCHAR AS kind, NULL::VARCHAR AS label WHERE false" :
        "SELECT * FROM (VALUES " * join(("($(sql_text(k)), $(sql_text(DataBrowserAPI.kind_label(project, Symbol(k)))))" for k in kinds), ", ") * ") AS k(kind, label)"
    inputs = asked.given === nothing ? "" : " OR s.id IN (SELECT _id FROM _given)"
    for (table, condition) in ((passing, passes), (hidden, "($(filters.hiding)) IS NOT TRUE"))
        changed && run("DELETE FROM $table WHERE position IN (SELECT _position FROM _changed)")
        run((changed ? "INSERT INTO $table" : "CREATE OR REPLACE TEMP TABLE $table AS") * """

            WITH kinds AS ($names)
            SELECT id, _position AS position, _showing AS showing FROM (
                SELECT i.* REPLACE (s.id AS id, coalesce(i.label, s.id) AS label), k.label AS _kind, s."group" AS _group, s.position AS _position, $showing AS _showing
                FROM states s LEFT JOIN items i ON i.id = s.id LEFT JOIN kinds k ON k.kind = s.kind WHERE ($showing$inputs) AND $(changed ? CHANGED_SQL : "true")) AS items
            WHERE $condition
            """)
    end
    ## Up from the items that pass, through the groups that the filter does not hide, and through
    ## those that the view does not group by.
    holders(ids) = "SELECT e.group_id AS id FROM members e WHERE e.nearest AND e.member_id IN ($ids)"
    walk!(run, above, holders("SELECT id FROM $passing WHERE showing"), level -> holders("""
        SELECT s.id FROM states s WHERE s.id IN (SELECT id FROM $level) AND (NOT $grouped OR $showing AND s.id NOT IN (SELECT id FROM $hidden))
        """))
    run("CREATE OR REPLACE TEMP TABLE $above AS SELECT a.id, coalesce($grouped, false) AS holding FROM $above a LEFT JOIN states s ON s.id = a.id")
    ## Down from the groups that pass, to the groups in them.
    run("CREATE OR REPLACE TEMP TABLE _groups AS SELECT DISTINCT group_id AS id FROM members")
    walk!(run, whole, "SELECT id FROM _groups WHERE id IN (SELECT id FROM $passing)", level -> """
        SELECT e.member_id AS id FROM members e WHERE e.nearest AND e.group_id IN (SELECT id FROM $level) AND e.member_id IN (SELECT id FROM _groups)
        """)
    return nothing
end
