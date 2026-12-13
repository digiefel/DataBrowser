# The *tree view* shows items as a tree in which a group is the parent of its members. A client
# draws the tree line by line: `read` of the input of a `TreeView` gives one row for each *line*,
# an item at one place of the tree. An item that is a member of two groups has a line under each
# of them, except when one of the two groups holds the other: then the item shows only under the
# inner group. For a folder `run` with two files, beside a third file, all in the group `data` of
# the source, when the tree groups by both:
#
# ```text
#     line  id       depth  group  expanded  count
#     1     data     0      true   true      2       ▾ data        the group of the source holds
#     2     run      1      true   true      2         ▾ run       every file, but `a` and `b`
#     3     a        2      false  false     0             a       show only under `run`, which
#     4     b        2      false  false     0             b       `data` holds too
#     5     c        1      false  false     0           c
# ```
#
# The state `groupby` of the view says which groups the tree groups by, by the kind of their value.
# An item shows under its nearest groups of these kinds, and at the first level when it has none. A
# group of another kind is an item like any other: it shows as a line, with nothing under it.
#
# ```text
#     groupby                           the tree
#     Dict()                            data, run, a, b and c, all at the first level
#     Dict("Folder" => true)            data
#                                       ▾ run
#                                           a
#                                           b
#                                       c
# ```
#
# The state `expanded` of the view holds the ids of the expanded groups: a client expands or
# collapses a group by writing this state, and then reads the lines again. The tree follows the
# groups to any depth: a group that is a member of another group shows under it, and a group that
# holds itself, directly or through other groups, shows collapsed inside itself.
#
# An item takes its place in the tree when the read of its source item gives it, and keeps it while
# its computations run, finish or fail: only its readiness changes. A source item whose read has
# given no result yet shows in no tree: it waits in the *inbox*, a list that the address `inbox`
# gives. A source item whose read failed is a *failed read*: the address `failed` lists these,
# and the state `failed` of a tree view hides them (`"hide"`), shows them in their place among the
# members of their groups (`"show"`), or makes the tree show them alone (`"only"`):
#
# ```text
#     source item ── read ──▶ an item, in the tree under its groups
#        │             └────▶ fails: a failed read, in the tree with "show", alone with "only"
#        └── in the inbox until then
# ```
#
# The state `sort` of a tree view orders the members of each group, and the first level: it is the
# text of a SQL `ORDER BY` over the table `items` of `catalog.duckdb`, as for a `MetadataTable`.
#
# The tree reads its lines from `catalog.duckdb`: the table `members` holds the groups of each
# item, and the table `states` where the tree shows the item, the kind of its value and whether
# the project groups by that kind. The bookkeeper places nothing: a read asks DuckDB for the lists
# that it shows, and for the ids of the lines that it returns (see "Reading the lines of a tree").
# A read waits until `catalog.duckdb` holds the items as the workspace published them last.
#
# The filters of a tree view are its states `filter`, `tags` and `conditions`. An item *passes* them
# when it has every tag and matches every condition that the view shows alone, and matches the
# words of `filter`; the filters *hide* an item that has a hidden tag or matches a hidden condition.
# A group that holds an item that passes shows above it, opened, so that the item shows in its
# place:
#
# ```text
#     filter = "a1"         line      passes
#     ▾ data                data      no: it holds a1
#         ▾ w1              w1        no: it holds a1
#             a1            a1        yes
#         a10               a10       yes
# ```

"""
    AllItems()

Every item that the sources and `process` give, groups included, in the order in which they came to
the workspace. A source item whose read failed is one of them, and one whose read has given no
result yet joins them once it has. Items that a script or a view assigns, such as a selection, are
left out. As the input of a [`TreeView`](@ref), it gives the tree the items that are in no group
that the tree groups by at its first level.

`read` of an `AllItems` input queries `catalog.duckdb`, and with `rows`, gives only these rows.
With a `sort`, DuckDB orders the items, as [`read`](@ref read(::Workspace, ::AbstractString))
describes.
"""
struct AllItems <: ViewInput end
items(workspace::Workspace, ::AllItems)::Vector{String} = last(sorted_items(written_table(workspace), "", nothing))

"""
    MetadataCondition(key; text="", from="", to="", show="only")

A condition of a [`TreeView`](@ref) on the metadata key `key`. An item *matches* it when it has the
key, and its value holds `text`, ignoring case, and lies from `from` to `to`, both included. The
bounds are read as values of the type of the value, as `tryparse` reads them, and as numbers for a
number; an empty text or bound sets no limit, and a bound that cannot be read or compared matches
nothing.
With `show="only"`, the tree shows only the items that match, with `show="hide"`, it hides them, and
with `show="show"`, the condition changes nothing.

```julia
MetadataCondition(:pulse; from="2", to="5")                  # the items with 2 ≤ pulse ≤ 5
MetadataCondition(:date; from="2026-11-05")                  # from 5 November 2026 on, for a `Date`
MetadataCondition(:wafer; text="w1", show="hide")            # hide the items whose wafer holds w1
```
"""
struct MetadataCondition
    key::Symbol
    text::String
    from::String
    to::String
    show::String
end
MetadataCondition(key; text::AbstractString="", from::AbstractString="", to::AbstractString="", show::AbstractString="only") =
    MetadataCondition(Symbol(key), text, from, to, show)

"""
    TreeView(; items=AllItems(), expanded=String[], failed="hide", scrollTop=0.0, groupby=Dict(),
        sort="label", filter="", tags=Dict(), conditions=MetadataCondition[], collapsed=String[])

A view of kind `:tree`: a tree of the items of its input `items`, in which a group holds its members,
for the groups that the tree groups by. An item shows under its nearest groups that the tree groups
by, and at the first level when it has none. An item in two groups, one of which holds the other,
counts only the inner group. A group that is a member of itself, directly or through other groups,
shows collapsed inside itself.

- The state `groupby` says which groups the tree groups by, by their *kind*, the `label` of the
  type of their value, such as `Folder`. It maps a kind to `true` or `false`, and a kind that it
  does not name follows the project, as [`DataBrowserAPI.groupby`](@ref) says. A group that the
  tree does not group by shows as a line like any other item, with nothing under it, and its
  members show under their own nearest groups. A project groups by no kind unless it says
  otherwise, so by default the tree is a flat list of every item, the groups among them. The
  address `grouptypes` lists the kinds of the groups of the workspace.
- The input `items` gives the items at the first level of the tree. With [`AllItems`](@ref), they
  are the items of the workspace that are in no group that the tree groups by, so that every other
  item shows under its groups.
- The state `expanded` holds the ids of the expanded groups, and the state `scrollTop` how far the
  tree is scrolled, in pixels.
- The state `sort` orders the members of each group and the first level. It is the text of a
  SQL `ORDER BY` over the table `items` of `catalog.duckdb`, which has the columns `id`, `label`
  and one for each metadata key, such as `"pulse DESC, label"` (see [`query_items`](@ref)). Items
  that tie keep the order in which they came to the workspace, and with `sort=""`, every item
  does, which is the order of the source for the items read from it.
- The states `filter`, `tags` and `conditions` filter the items. `filter` holds words separated by
  commas, such as `"run, -old"`: an item passes when its label or the name of its kind holds one
  of the words, ignoring case, and the first word that it holds decides. A word that starts with
  `-` hides the items that hold it. `tags` maps the name of a tag to `"hide"`, which hides the items
  with the tag, or to `"only"`, which shows only the items with the tag. `conditions` holds
  [`MetadataCondition`](@ref)s, each of which hides the items that match it or shows only them.
  An item shows when no filter hides it and it passes the others, and below a group that passes,
  every member shows that no filter hides. A group that holds an item that passes shows above
  it, opened unless the state `collapsed` holds its id, and a client empties `collapsed` when it
  changes the filters.
- The state `failed` says what the tree does with the source items whose read failed: `"hide"`
  leaves them out, `"show"` shows them under their groups, and `"only"` shows them alone, one on
  each line. The address `failed` lists them, and the address `inbox` lists the source items whose
  read has given no result yet, which no tree shows.
- The output `selection` holds the ids of the items selected in the tree, as a [`Selection`](@ref).
  `TreeView(; selection=Selection(ids))` gives the ids that are selected at first.

`read` of the input gives one row for each *line* of the tree, an item at one place of it, from the
top down. Its columns are `id`; `label`; `depth`, which is 0 at the first level; `group`, whether
ids show under the item, as under a group that the tree groups by; `expanded`; `count`, the number
of the ids that show under the item;
`readiness`, one of `"CURRENT"`, `"WORKING"`, `"UNPROCESSED"`, `"OUTDATED"` and `"FAILED"`;
`passes`, whether the item, or a group above it, passes the filters; and `color`, the colour of the
tag of the item with the highest priority, as `"#rrggbb"`, or `""`. `total` is the number of lines,
which counts the members of the opened groups only. A read with `group`, the id of a group, gives
instead one line for each id that shows under the group, whatever the filters.

```julia
visualize!(workspace, TreeView(; sort="pulse DESC"); id="tree")
write!(workspace, "view/tree/state/expanded", ["run"])
write!(workspace, "view/tree/state/sort", "label, pulse DESC")
write!(workspace, "view/tree/state/conditions", [MetadataCondition(:pulse; from="2", to="5")])
write!(workspace, "view/tree/state/groupby", Dict("Folder" => true))
read(workspace, "view/tree/input/items"; rows=1:40)
read(workspace, "inbox"; rows=1:40)
```

An item keeps its line while its computations run, finish or fail. A read waits until
`catalog.duckdb` holds the items as the workspace published them last. After a change of the items
or of the state of the view, the next read has DuckDB find the first level, the members of each
expanded group, and with filters, the groups that hold an item that passes, and order these lists;
the reads that follow take the time of the lines that they return.
"""
## The defaults let a view that `databrowser.toml` kept without a state take its default.
StructUtils.@defaults struct TreeView <: AbstractView
    items::ViewInput
    selection::SelectionOutput{AbstractDataItem}
    expanded::Vector{String} = String[]
    failed::String = "hide"
    scrollTop::Float64 = 0.0
    groupby::Dict{String,Bool} = Dict{String,Bool}()
    sort::String = "label"
    filter::String = ""
    tags::Dict{String,String} = Dict{String,String}()
    conditions::Vector{MetadataCondition} = MetadataCondition[]
    collapsed::Vector{String} = String[]
end
TreeView(; items=AllItems(), selection=SelectionOutput{AbstractDataItem}(), expanded::Vector{String}=String[], failed::AbstractString="hide", scrollTop::Real=0.0,
    groupby::AbstractDict=Dict{String,Bool}(), sort::AbstractString="label", filter::AbstractString="",
    tags::AbstractDict=Dict{String,String}(), conditions::AbstractVector=MetadataCondition[], collapsed::Vector{String}=String[]) =
    TreeView(items, selection, expanded, failed, scrollTop, groupby,
        sort, filter, tags, conditions, collapsed)
DataBrowserAPI.kind(::Type{TreeView}) = :tree

# Where the trees show the item with the id key `x`: `:inbox` for a source item whose read has
# given no result yet, `:failed` for a source item whose read failed, and `:tree` for any other.
function shelf(catalog::Catalog, x::IdKey)::Symbol
    c = catalog.read[x]
    (c != NO_COMPUTATION && catalog.state[c] != REMOVED && catalog.versions.latest[x] == c && catalog.outputs[c] < 0 &&
        catalog.source_item[x] isa Type) ||
        return :tree
    return catalog.state[c] == ERRORED ? :failed : :inbox
end

# The column `shelf` of the row of the item with the id key `x` in `catalog.duckdb`: its `shelf`,
# or `assigned` for an item that a script or a view assigns, which no tree shows.
shelf_name(catalog::Catalog, x::IdKey)::String = assigned(catalog, x) != NO_COMPUTATION ? "assigned" : String(shelf(catalog, x))

"""
    filed!(workspace, x)

Internal. Write the row of the item with the id key `x` to `catalog.duckdb` again, after a change
that can move it between the tree, the inbox and the failed reads (see [`TreeView`](@ref)). The
bookkeeper calls it each time the versions of `x` or the state of its read change.
"""
filed!(workspace::Workspace, x::IdKey)::Nothing = (push!(workspace.changed, x); nothing)

# Whether the project groups by the kind of the values of the type `T`, as
# `DataBrowserAPI.groupby` answers, which the workspace asks once for each type (see `check_code!`).
groups_by(workspace::Workspace, T::Type)::Bool =
    @lock workspace.trees get!(() -> Base.invokelatest(DataBrowserAPI.groupby, workspace.project, T)::Bool, workspace.trees[].hooked, T)

# The kind of the type `T` as the column `group_kinds` of `catalog.duckdb` holds it: its label after
# `+` when the project groups by it, and after `-` when it does not, or `nothing` for a type of a
# value that is not an item.
group_kind(workspace::Workspace, T::Type)::Union{Nothing,String} =
    T <: AbstractDataItem ? (groups_by(workspace, T) ? "+" : "-") * String(DataBrowserAPI.label(T)) : nothing

"""
    placement(workspace, catalog, x) -> (groups, group_kinds)

Internal. Where the item with the id key `x` shows in a tree, for its row of `catalog.duckdb`: the ids
of its groups, each with whether it is one of the *nearest*, which hold no other group of the item,
and the kinds of the nearest groups (see [`group_kind`](@ref)), or `missing`. It depends on the
groups of `x`, and on the kinds and the groups of these groups: when one of them changes, the
bookkeeper has the rows of the members of the group written again.

```text
    a file `a` in the folder `run`, both in the group `data` of the source:
        a     groups  data (not nearest, since `run` is in `data` too), run (nearest)
              group_kinds  "+Folder"
```
"""
function placement(workspace::Workspace, catalog::Catalog, x::IdKey)
    groups = collect(catalog.groups[x])
    nearest = Bool[!any(other -> other != g && g in catalog.groups[other], groups) for g in groups]
    kinds = String[]
    for (g, near) in zip(groups, nearest)
        kind = near ? group_kind(workspace, catalog.type[g]) : nothing
        kind === nothing || kind in kinds || push!(kinds, kind)
    end
    return Pair{String,Bool}[catalog.ids[g] => near for (g, near) in zip(groups, nearest)],
        isempty(kinds) ? missing : join(sort!(kinds), '\n')
end

# ## Reading the lines of a tree
#
# The row of each item in `catalog.duckdb` says which of its groups are the nearest, and of which
# kinds these are (see `placement`). So a read looks only for the items at the first level, for the
# members of the expanded groups, and for the number of the members of the groups that it returns.
# After a change of the items or of the state of the view, the first read makes temporary tables of
# DuckDB for the view, as a database keeps a materialized view, and the reads that follow take
# their lines from these:
#
# ```text
#     table      one row for                             columns
#     passing    with filters, each item that passes     id, showing (whether the tree shows it
#                                                        under its groups)
#     hidden     with filters, each item that they hide  id, showing
#     above      with filters, each group that holds     id, holding (whether the view groups by
#                an item that passes                     it)
#     whole      with filters, each group that passes,   id
#                and each group in it
#     ungrouped  each group that has members, of a       group_id
#                kind that the view does not group by
#     lists      each id at the first level, and each    _parent (NULL at the first level),
#                id under each group that can open;      _id, _position
#                with filters, only the ids that pass or
#                are in `above`, and all those under a
#                group of `whole`
#     ranked     each id of `lists` that can show,       _parent, _variant, _id, _n (its place
#                for each filter that applies to it      in the order of the view), _passes,
#                                                        _candidate (whether it can open)
# ```
#
# `lists` follows the state `groupby` of the view: a member shows under its group when the tree
# groups by the kind of the group, and through a group of another kind, under the groups that hold
# that group. Without filters, each list has one *variant*, `all`. With filters, a list has the
# variant `passed` under a group that passes them, where it holds the items that no filter hides,
# and else the variant `seek`, where it holds only the items that pass or hold an item that passes.
# Julia keeps only the shape of the opened groups (see `Shown`), and a read asks DuckDB for the
# ids of the lines that it returns.

# A SQL string literal of `text`, and a SQL list of such literals for `IN`.
sql_text(text::AbstractString)::String = "'" * replace(text, "'" => "''") * "'"
sql_list(texts)::String = isempty(texts) ? "(NULL)" : "(" * join(map(sql_text, collect(texts)), ", ") * ")"
# A name of a temporary table of the tree view `view`.
tree_table(view::AbstractString, part::AbstractString)::String = DataBrowserCache._quote_identifier("_tree $view $part")

# The SQL condition on the columns of `items`, as `i`, under which an item matches `condition` (see
# [`MetadataCondition`](@ref)), where `columns` gives the DuckDB type of each metadata column. A
# bound is read as a value of the type of the column, as a number for a number.
function condition_sql(condition::MetadataCondition, columns::AbstractDict{Symbol,String})::String
    sql = get(columns, condition.key, nothing)
    sql === nothing && return "false"
    column = "i." * DataBrowserCache._quote_identifier(String(condition.key))
    parts = ["$column IS NOT NULL"]
    isempty(condition.text) || push!(parts, "contains(lower(CAST($column AS VARCHAR)), $(sql_text(lowercase(condition.text))))")
    bound_type = sql in ("BIGINT", "DOUBLE") ? "DOUBLE" : sql
    for (bound, operator) in ((condition.from, ">="), (condition.to, "<="))
        text = strip(bound)
        isempty(text) || push!(parts, "$column $operator TRY_CAST($(sql_text(text)) AS $bound_type)")
    end
    return "(" * join(parts, " AND ") * ") IS TRUE"
end

# The SQL conditions on a row `s` of `states` that follow the states of a tree view: `grouped`, that
# the view groups by its kind, as its state `groupby` says, and the project for the other kinds, and
# `showing`, that a tree shows the item.
grouped_sql(groupby)::String = "(s.kind IS NOT NULL AND CASE WHEN s.kind IN $(sql_list(k for (k, on) in groupby if on)) THEN true " *
    "WHEN s.kind IN $(sql_list(k for (k, on) in groupby if !on)) THEN false ELSE s.groupby END)"
# Whether a view with the state `groupby` groups by `kind`, as `group_kind` gives it.
groups_kind(groupby, kind::AbstractString)::Bool = get(groupby, chop(kind; head=1, tail=0), startswith(kind, '+'))
showing_sql(failed)::String = failed == "show" ? "s.shelf IN ('tree', 'failed')" : failed == "only" ? "s.shelf = 'failed'" : "s.shelf = 'tree'"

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

"""
    under!(run, view, states, table, parents; keep=parent -> "true") -> table

Internal. Make the temporary table `table`, with the columns `_parent`, `_id` and `_position`, of the
items under each group that the query `parents` gives and that the tree view `view` groups by: the
members whose nearest group it is, and those of a group under it that the view does not group by.
Groups show nothing when the tree shows the failed reads alone. With `keep`, a SQL condition on a
row `e` of `members` under the group `parent`, the table holds only these members.
"""
function under!(run, view, states, table::AbstractString, parents::AbstractString; keep=parent -> "true")::String
    ungrouped = tree_table(view, "ungrouped")
    run("""
        CREATE OR REPLACE TEMP TABLE _direct AS
        SELECT e.group_id, e.member_id AS id FROM members e WHERE e.nearest AND $(states.failed != "only") AND $(keep("e.group_id"))
            AND e.group_id IN (SELECT s.id FROM states s WHERE $(grouped_sql(states.groupby)) AND s.id IN ($parents))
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
        FROM _direct d JOIN states s ON s.id = d.id WHERE $(showing_sql(states.failed))
        """)
    return table
end

"""
    tree_tables!(run, view, states, given, kinds, columns, words, seeks, narrowed)

Internal. Make the temporary tables of the tree view `view` (see "Reading the lines of a tree"), for its
states, where `given` holds the ids of its input, or `nothing` for `AllItems`, staged as `_given`,
and `kinds` gives the label of each kind. `words`, `seeks`, `narrowed` and the states `tagged` and
`conditions` describe the filters, as `lines` finds them.
"""
function tree_tables!(run, view, states, given, kinds, columns, words, seeks, narrowed)::Nothing
    (; expanded, collapsed, failed, sort, tagged, conditions, groupby) = states
    passing, hidden, above, whole, ungrouped, lists, ranked = (tree_table(view, part)
        for part in ("passing", "hidden", "above", "whole", "ungrouped", "lists", "ranked"))
    showing = showing_sql(failed)
    sort_sql = isempty(strip(sort)) ? "" : "$sort, "
    run("CREATE OR REPLACE TEMP TABLE $ungrouped AS SELECT group_id FROM members EXCEPT SELECT s.id FROM states s WHERE $(grouped_sql(groupby))")
    narrowed && filter_tables!(run, view, states, given, kinds, columns, words, seeks)
    ## With filters, the first level shows the items that pass and the groups above them, and so
    ## does each group that can open, unless it passes or is in a group that does.
    leads(id) = narrowed ? "$id IN (SELECT id FROM $passing UNION ALL SELECT id FROM $above)" : "true"
    ## The groups that can open: the expanded ones, and when the filters look for items, those that
    ## hold one.
    under!(run, view, states, lists, "SELECT id FROM states WHERE id IN $(sql_list(expanded))" * (seeks ? " UNION SELECT id FROM $above WHERE holding" : "");
        keep=parent -> narrowed ? "($(leads("e.member_id")) OR $parent IN (SELECT id FROM $whole))" : "true")
    ## The first level: the failed reads alone, the ids of the input, or the items that are in no
    ## group that the view groups by, directly or through other groups.
    if failed == "only" || given !== nothing
        run("INSERT INTO $lists " * (failed == "only" ? "SELECT NULL, s.id, s.position FROM states s WHERE $showing AND $(leads("s.id"))" :
            "SELECT NULL, _id, _position FROM _given WHERE $(leads("_id"))"))
    else
        ## The values of `group_kinds` that name a kind that the view groups by.
        inner = String[String(kinds) for kinds in run("SELECT DISTINCT group_kinds FROM states WHERE group_kinds IS NOT NULL").group_kinds
            if any(kind -> groups_kind(groupby, kind), split(kinds, '\n'))]
        outside = isempty(inner) ? "true" : "(s.group_kinds IS NULL OR s.group_kinds NOT IN $(sql_list(inner)))"
        ## The items that show under a group only through a group that the view does not group by.
        walk!(run, "_through", "SELECT s.id FROM states s WHERE NOT $outside AND s.id IN (FROM $ungrouped)",
            level -> "SELECT e.member_id AS id FROM members e WHERE e.nearest AND e.group_id IN (SELECT id FROM $level) AND e.group_id IN (FROM $ungrouped)")
        run("INSERT INTO $lists SELECT NULL, s.id, s.position FROM states s WHERE $showing AND $outside AND $(leads("s.id")) AND s.id NOT IN (SELECT id FROM _through)")
    end
    if !narrowed
        run("""
            CREATE OR REPLACE TEMP TABLE $ranked AS
            SELECT _parent, 'all' AS _variant, _id, false AS _passes, _id IN $(sql_list(expanded)) AS _candidate,
                row_number() OVER (PARTITION BY _parent ORDER BY $(sort_sql)_position) AS _n
            FROM $lists LEFT JOIN items ON items.id = _id
            """)
        return nothing
    end
    run("""
        CREATE OR REPLACE TEMP TABLE $ranked AS
        WITH
        keyed AS (
            SELECT *, _id IN (SELECT id FROM $passing) AS _passes, _id IN (SELECT id FROM $above WHERE holding) AS _holding
            FROM $lists WHERE _id NOT IN (SELECT id FROM $hidden)),
        variants AS (
            SELECT *, 'passed' AS _variant FROM keyed WHERE _parent IN (SELECT id FROM $whole)
            UNION ALL
            SELECT *, 'seek' AS _variant FROM keyed WHERE _passes OR _holding)
        SELECT _parent, _variant, _id, _passes,
            _id IN $(sql_list(expanded)) OR $seeks AND _holding AND _id NOT IN $(sql_list(collapsed)) AS _candidate,
            row_number() OVER (PARTITION BY _parent, _variant ORDER BY $(sort_sql)_position) AS _n
        FROM variants LEFT JOIN items ON items.id = _id
        """)
    return nothing
end

# Make the tables `passing`, `hidden`, `above` and `whole` of the tree view `view`, with the arguments
# of `tree_tables!`.
function filter_tables!(run, view, states, given, kinds, columns, words, seeks)::Nothing
    (; failed, tagged, conditions, groupby) = states
    passing, hidden, above, whole = (tree_table(view, part) for part in ("passing", "hidden", "above", "whole"))
    grouped, showing = grouped_sql(groupby), showing_sql(failed)
    ## Whether a filter hides the item, and whether it passes them: the first word of `filter`
    ## that its label or the label of its kind holds decides, and a word that starts with `-`
    ## hides it.
    text = "lower(coalesce(i.label, s.id) || coalesce(chr(10) || k.label, ''))"
    word = isempty(words) ? "NULL" : "CASE " * join(("WHEN contains($text, $(sql_text(w))) THEN $(negative)" for (negative, w) in words), " ") * " END"
    tag(name) = "EXISTS (SELECT 1 FROM tags g WHERE g.id = s.id AND g.tag = $(sql_text(name)))"
    hides = join(["false"; [tag(name) for (name, show) in tagged if show == "hide"];
        [condition_sql(c, columns) for c in conditions if c.show == "hide"]; "($word) IS TRUE"], " OR ")
    passes = join(["NOT ($hides)"; seeks ? String[] : ["NOT s.\"group\""]; [tag(name) for (name, show) in tagged if show == "only"];
        [condition_sql(c, columns) for c in conditions if c.show == "only"];
        "(($word) = false OR ($word) IS NULL AND $(all(first, words)))"], " AND ")
    kinds_sql = isempty(kinds) ? "SELECT NULL::VARCHAR AS kind, NULL::VARCHAR AS label WHERE false" :
        "SELECT * FROM (VALUES " * join(("($(sql_text(k)), $(sql_text(lowercase(label))))" for (k, label) in kinds), ", ") * ") AS k(kind, label)"
    for (table, condition) in ((passing, passes), (hidden, hides))
        run("""
            CREATE OR REPLACE TEMP TABLE $table AS
            WITH kinds AS ($kinds_sql)
            SELECT s.id, $showing AS showing FROM states s LEFT JOIN items i ON i.id = s.id LEFT JOIN kinds k ON k.kind = s.kind
            WHERE ($showing$(given === nothing ? "" : " OR s.id IN (SELECT _id FROM _given)")) AND ($condition)
            """)
    end
    ## Up from the items that pass, through the groups that the filters do not hide, and through
    ## those that the view does not group by.
    holders(ids) = "SELECT e.group_id AS id FROM members e WHERE e.nearest AND $(failed != "only") AND e.member_id IN ($ids)"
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

"""
    lines(workspace, view::TreeView, id, rows) -> (total, table)

Internal. The lines `rows` of the tree view `view`, which the workspace holds under `id`, as the
`table` that [`read`](@ref read(::Workspace, ::AbstractString)) returns, and the number of all its lines. See [`TreeView`](@ref) for
the columns and for the time that it takes.
"""
function lines(workspace::Workspace, view::TreeView, id::AbstractString, rows; group=nothing)
    version, views = published(workspace), workspace.views
    ## The states of the view, and their revisions, which tell a write that gives the same vector again.
    fields = (:expanded, :collapsed, :failed, :sort, :filter, :tags, :conditions, :groupby)
    values, revisions = @lock views.lock (map(name -> views.values["view/$id/state/$name"], fields),
        map(name -> get(views.revisions, "view/$id/state/$name", 0), fields))
    states = (; expanded=values[1]::Vector{String}, collapsed=values[2]::Vector{String}, failed=values[3]::String, sort=values[4]::String,
        tagged=values[6]::Dict{String,String}, conditions=values[7]::Vector{MetadataCondition}, groupby=values[8]::Dict{String,Bool})
    filter = values[5]::String
    shared = @atomic workspace.shared
    ## TODO(scale): a `Link` gives its ids to DuckDB after each change.
    given = view.items isa AllItems ? nothing : unique(items(workspace, view.items))
    table = (id=String[], label=String[], depth=Int[], group=Bool[], expanded=Bool[], count=Int[], readiness=String[],
        passes=Bool[], color=String[])
    ## The words of `filter`, each with whether it starts with `-`; and whether the filters look for
    ## items, so that a group passes them only by its own label, tags and metadata, and opens to
    ## show the items that pass.
    words = [startswith(word, '-') => lowercase(chop(word; head=startswith(word, '-'), tail=0))
        for word in strip.(split(filter, ',')) if !(word in ("", "-"))]
    seeks = !isempty(words) || "only" in Base.values(states.tagged) || any(condition -> condition.show == "only", states.conditions)
    narrowed = !isempty(words) || !isempty(states.tagged) || any(condition -> condition.show != "show", states.conditions)
    database = written_table(workspace)
    written = @lock workspace.items.lock workspace.items.written
    view_id = String(id)
    ranked = tree_table(view_id, "ranked")
    total = read_tables(database) do run, stage
        tree = @lock workspace.trees get!(ViewTree, workspace.trees[].views, view_id)
        ## The tables of the view, and its shape, after a change of the items or of the view.
        key = (written, given, values, revisions)
        if !isequal(tree.key, key)
            given === nothing || stage("_given", given)
            kinds = narrowed ? Dict(String(k) => DataBrowserAPI.kind_label(workspace.project, Symbol(k))
                for k in run("SELECT DISTINCT kind FROM states WHERE kind IS NOT NULL").kind) : Dict{String,String}()
            found = run("SELECT name, sql FROM metadata_columns")
            columns = Dict(Symbol(name) => String(sql) for (name, sql) in zip(found.name, found.sql))
            ## A sort is any `ORDER BY` that a person writes, and DuckDB says what is wrong with it.
            try
                tree_tables!(run, view_id, states, given, kinds, columns, words, seeks, narrowed)
            catch error
                error isa ErrorException || rethrow()
                throw(ArgumentError("The tree cannot be read with the sort \"$(states.sort)\": $(sprint(showerror, error))"))
            end
            totals = run("SELECT _parent, _variant, count(*) AS n FROM $ranked GROUP BY ALL")
            found = run("SELECT _parent, _variant, _id, _n, _passes FROM $ranked WHERE _candidate ORDER BY _n")
            sizes = Dict(zip(zip(totals._parent, totals._variant), totals.n))
            opening = Dict{Tuple{Any,String},Vector{Tuple{Int,String,Bool}}}()
            for (parent, variant, x, n, passes) in zip(found._parent, found._variant, found._id, found._n, found._passes)
                push!(get!(Vector{Tuple{Int,String,Bool}}, opening, (parent, variant)), (n, x, passes))
            end
            tree.key, tree.shape = key, shaped(sizes, opening, states, seeks, narrowed)
            empty!(tree.counts)
        end
        ## With `group`, the members of the group alone, each on one line.
        if group !== nothing
            sort_sql = isempty(strip(states.sort)) ? "" : "$(states.sort), "
            run("CREATE OR REPLACE TEMP TABLE $ranked AS SELECT _parent, 'all' AS _variant, _id, false AS _passes, false AS _candidate, " *
                "row_number() OVER (ORDER BY $(sort_sql)_position) AS _n FROM $(under!(run, view_id, states, "_under", "SELECT $(sql_text(group))")) LEFT JOIN items ON items.id = _id")
            tree.key = nothing
            n = only(run("SELECT count(*) AS n FROM $ranked").n)
            shape = Shown(String(group), "all", 0, n, Int[], Shown[], Int[], n, true)
        else
            shape = tree.shape
        end
        range = rows === nothing ? (1:shape.height) : intersect(rows, 1:shape.height)
        ## The ids of the positions `span` of the list of `shape`, with whether each passes the filters.
        function fetch(shape, span)
            found = run("SELECT _id, _passes FROM $ranked WHERE _parent IS NOT DISTINCT FROM ? AND _variant = ? AND _n BETWEEN ? AND ? ORDER BY _n",
                (shape.group, shape.variant, first(span), last(span)))
            return found._id, found._passes
        end
        isempty(range) || add!(table, shape, 1, range, version, fetch, shared.tags)
        ## A group counts the ids that show under it.
        counted = tree.counts
        for x in table.id
            ## Only an item of a kind that the view groups by has ids under it.
            row = idkey(version, x)
            kind = isnone(row) ? nothing : group_kind(workspace, version.columns.type[row])
            (kind === nothing || !groups_kind(states.groupby, kind)) && (counted[x] = 0)
        end
        uncounted = unique!(String[x for x in table.id if !haskey(counted, x)])
        if !isempty(uncounted)
            found = run("SELECT _parent, count(*) AS n FROM $(under!(run, view_id, states, "_under", "SELECT id FROM states WHERE id IN $(sql_list(uncounted))")) GROUP BY _parent")
            foreach(x -> counted[x] = 0, uncounted)
            foreach((x, n) -> counted[x] = n, found._parent, found.n)
        end
        table.count .= [counted[x] for x in table.id]
        table.group .= table.count .> 0
        shape.height
    end
    return total, table
end

# The shape of a tree view from the tables of the view: `sizes` gives the length of each list, by
# its parent and its variant, and `opening` the ids of each list that can open, with their places
# in it and whether they pass the filters. A group that holds itself, directly or through other
# groups, shows collapsed inside itself.
function shaped(sizes, opening, states, seeks::Bool, narrowed::Bool)::Shown
    function shape(parent, variant, depth, passed, path)
        size = get(sizes, (parent, variant), 0)
        positions, inner, after = Int[], Shown[], Int[]
        height = size
        for (n, x, passes) in get(opening, (parent, variant), ())
            x in path && continue
            ## A group opens when it is expanded, and when it holds an item that passes and the
            ## person did not collapse it.
            passes = !narrowed || passed || passes
            (x in states.expanded || seeks && !passes && !(x in states.collapsed)) || continue
            next = narrowed ? (passes ? "passed" : "seek") : "all"
            get(sizes, (x, next), 0) == 0 && continue
            push!(path, x)
            under = shape(x, next, depth + 1, passes, path)
            pop!(path)
            push!(positions, n)
            push!(inner, under)
            push!(after, n + height - size + under.height)
            height += under.height
        end
        return Shown(parent, variant, depth, size, positions, inner, after, height, passed)
    end
    return shape(missing, narrowed ? "seek" : "all", 0, !narrowed, String[])
end

"""
    shelf_lines(workspace, list, rows) -> (total, table)

Internal. The lines `rows` of `list`, `:inbox` or `:failed`, which the addresses `inbox` and
`failed` give: the source items whose read has given no result yet, or whose read failed, in the
order of the source, with the columns of the lines of a tree. It takes the time of the lines that
it returns.
"""
function shelf_lines(workspace::Workspace, list::Symbol, rows)
    version = published(workspace)
    table = (id=String[], label=String[], depth=Int[], group=Bool[], expanded=Bool[], count=Int[], readiness=String[],
        passes=Bool[], color=String[])
    total = read_tables(written_table(workspace)) do run, _
        n = only(run("SELECT count(*) AS n FROM states WHERE shelf = ?", (String(list),)).n)
        range = rows === nothing ? (1:n) : intersect(rows, 1:n)
        fetch(_, span) = (found = run("SELECT id FROM states WHERE shelf = ? ORDER BY position LIMIT ? OFFSET ?",
            (String(list), length(span), first(span) - 1)); (found.id, fill(true, length(found.id))))
        isempty(range) || add!(table, Shown(missing, "all", 0, n, Int[], Shown[], Int[], n, true), 1, range, version, fetch, (@atomic workspace.shared).tags)
        n
    end
    return total, table
end

# The text of each readiness, so that a line takes no new string for it.
const READINESS_TEXT = Tuple(string(r) for r in instances(Readiness))

# Add to `table` the lines of `shape` that are in `range`, where `at` is the number of the line of
# its first id. `fetch(shape, span)` gives the ids at the positions `span` of the list of `shape`,
# and whether each passes the filters. The ids between two expanded groups take one line each, so
# the first group that ends in `range` is found by a binary search, and the read goes through the
# lines of `range` alone. The lines count no ids under them: the caller counts them.
function add!(table, shape::Shown, at::Int, range::AbstractRange{Int}, version::Version, fetch, tagged::TagState)::Nothing
    (; positions, inner, after) = shape
    k = searchsortedfirst(after, first(range) - at + 1)
    ## `extra` counts the lines under the expanded groups before the `k`-th, and `next` is the
    ## position of the first id after them.
    extra = k == 1 ? 0 : after[k-1] - positions[k-1]
    next = k == 1 ? 1 : positions[k-1] + 1
    while true
        through = k <= length(positions) ? positions[k] : shape.length
        span = max(next, first(range) - at + 1 - extra):min(through, last(range) - at + 1 - extra)
        ids, passing = isempty(span) ? (String[], Bool[]) : fetch(shape, span)
        for (n, x, passes) in zip(span, ids, passing)
            row = idkey(version, x)
            ## The colour of the tag of the item with the highest priority.
            found = tags(tagged, x)
            push!(table.id, x)
            push!(table.label, isnone(row) ? x : version.columns.label[row])
            push!(table.depth, shape.depth)
            push!(table.group, false)
            push!(table.expanded, k <= length(positions) && n == through)
            push!(table.count, 0)
            push!(table.readiness, READINESS_TEXT[Integer(readiness(version.catalog, isnone(row) ? NO_COMPUTATION : version.columns.version[row]))+1])
            push!(table.passes, shape.passed || passes)
            push!(table.color, isempty(found) ? "" : "#" * bytes2hex(collect(first(found).color)))
        end
        k > length(positions) && return nothing
        ## The lines under the `k`-th expanded group start after the line of the group.
        start = at + through + extra
        start > last(range) && return nothing
        start + inner[k].height > first(range) && add!(table, inner[k], start, range, version, fetch, tagged)
        extra += inner[k].height
        next = through + 1
        k += 1
    end
end
