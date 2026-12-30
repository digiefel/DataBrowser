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
# that it shows, sorts them once, and takes its lines from them (see `page` in Orders.jl).
# A read waits until `catalog.duckdb` holds the items as the workspace published them last.
#
# The state `filter` of a tree view is a SQL condition over the same table. An item *passes* when it meets
# the condition. A part of it that starts with `NOT`, joined to the others by `AND`, *hides* the items
# that do not meet it: they show nowhere, not even under a group that passes (see `split_filter`).
# A group that holds an item that passes shows above it, opened, so that the item shows in its
# place:
#
# ```text
#     filter = "contains(label, 'a1')"
#                           line      passes
#     ▾ data                data      no: it holds a1
#         ▾ w1              w1        no: it holds a1
#             a1            a1        yes
#         a10               a10       yes
# ```

"""
    TreeView(; range=1:100, columns=String[], group="", groupby=Dict(), expanded=String[],
        collapsed=String[], failed="hide", filter="", search="", sort="label")

A view of kind `:tree`: a tree of every item that the sources and `process` give, in which a group holds
its members, for the groups that the tree groups by. Items that a script or a view assigns, such as a
selection, are left out. An item shows under its nearest groups that the tree groups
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
- The state `range` says which part of the tree to read: the items at these positions, counted from 1
  at the top. A window writes the range of the items on screen to `range` once a scroll stops.
- The state `columns` holds the names of the columns to read, and every column when it is empty.
- The state `group`, the id of a group, gives the members of this group instead of the tree, whatever the
  filter.
- The state `expanded` holds the ids of the expanded groups.
- The state `sort` orders the members of each group and the first level. It is the text of a
  SQL `ORDER BY` over the table `items` of `catalog.duckdb`, which has the columns `id`, `label`
  and one for each metadata key, such as `"pulse DESC, label"` (see [`query`](@ref)). Items
  that tie keep the order in which they came to the workspace, and with `sort=""`, every item
  does, which is the order of the source for the items read from it.
- The state `filter` is a SQL condition on the items, such as `"pulse >= 2 AND contains(wafer, 'w1')"`,
  and with `filter=""`, every item shows. Its columns are those of `sort`, and `_kind`, the name of
  the kind of an item. It can also ask other tables of `catalog.duckdb`:
  `"id IN (SELECT id FROM tags WHERE tag = 'check')"` gives the items with the tag `check`. An item
  passes when it meets the condition, and below a group that passes, every member shows. A group that
  holds an item that passes shows above it, opened unless the state `collapsed` holds its id, and a
  client empties `collapsed` when it changes the filter. The condition is a list of parts joined by
  `AND`. A part that is a `NOT`, or that ends with `IS NOT TRUE`, hides the items that do not meet it,
  also below a group that passes. `NOT contains(wafer, 'w1')` hides the items without a `wafer` too,
  as SQL does for a missing value, and `contains(wafer, 'w1') IS NOT TRUE` keeps them. DuckDB reads
  `NOT pulse < 3` as `pulse >= 3`, which looks for items; `(pulse < 3) IS NOT TRUE` hides them.
- The state `search` holds words separated by commas, as the user types them, such as `"run, -old"`.
  An item passes when its label or the name of its kind contains one of the words, and the words
  that start with `-` hide the items that contain them. Case does not matter. With both `filter`
  and `search`, an item has to meet both.
- The state `failed` says what the tree does with the source items whose read failed: `"hide"`
  leaves them out, `"show"` shows them under their groups, and `"only"` shows them alone, one on
  each line. The address `failed` lists them, and the address `inbox` lists the source items whose
  read has given no result yet, which no tree shows.

`output(workspace, tree)` gives `(; total, items, metadata)`. `items` is a table of the items in `range`, from
the top of the tree down: an item that shows under two groups is there twice. Its columns are
`id`; `label`; `depth`, which is 0 at the first level; `group`, whether ids show under the item, as under a
group that the tree groups by; `expanded`; `count`, the number of the ids that show under the item;
`readiness`, one of `"CURRENT"`, `"WORKING"`, `"UNPROCESSED"`, `"OUTDATED"` and `"FAILED"`;
`passes`, whether the item, or a group above it, passes the filter; and `color`, the colour of the
tag of the item with the highest priority, as `"#rrggbb"`, or `""`. `total` is the number of all the items that
the tree shows, which counts the members of the opened groups only.

```julia
output(workspace, TreeView(; range=101:150, sort="pulse DESC"))      # 50 items, with no window
workspace.views["tree"] = TreeView(; sort="pulse DESC")
workspace["views/tree/state/expanded"] = ["run"]
workspace["views/tree/state/filter"] = "pulse BETWEEN 2 AND 5 AND NOT contains(label, 'old')"
workspace["views/tree/state/search"] = "run, -old"
workspace["views/tree/state/groupby"] = Dict("Folder" => true)
tree = workspace.views["tree"]
output(tree; range=1:40).items                                        # what a window shows
output(tree; group="w1", range=1:1000, columns=["id"]).items.id       # the members of `w1`
```

An item keeps its place while its computations run, finish or fail. A read waits until
`catalog.duckdb` holds the items as the workspace published them last. The workspace keeps the order
of the items of each of its views, also when it closes: after a change of the items, the next read moves only the items
that changed, and after a group is expanded, it sorts only the members of that group. After a change
of the sort or of the filter, the next read sorts every item. So does a change of the items when the
filter compares an item with others, as `pulse > (SELECT avg(pulse) FROM items)` does.
"""
Base.@kwdef struct TreeView <: AbstractView
    range::UnitRange{Int} = 1:100
    columns::Vector{String} = String[]
    group::String = ""
    groupby::Dict{String,Bool} = Dict{String,Bool}()
    expanded::Vector{String} = String[]
    collapsed::Vector{String} = String[]
    failed::String = "hide"
    filter::String = ""
    search::String = ""
    sort::String = "label"
end
DataBrowserAPI.kind(::Type{TreeView}) = :tree

# Where the trees show the item with the id key `x`: `:inbox` for a source item whose read has
# given no result yet, `:failed` for a source item whose read failed, and `:tree` for any other.
function shelf(catalog::Catalog, x::IdKey)::Symbol
    c = catalog.read[x]
    (c != NO_COMPUTATION && catalog.state[c] != REMOVED && catalog.versions.latest[x] == c && catalog.outputs[c] < 0 &&
        catalog.source_item_type[x] !== Nothing) ||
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
    @lock workspace.grouped get!(() -> Base.invokelatest(DataBrowserAPI.groupby, workspace.project, T)::Bool, workspace.grouped[], T)

# The kind of the type `T` as the column `group_kinds` of `catalog.duckdb` holds it: its label after
# `+` when the project groups by it, and after `-` when it does not, or `nothing` for a type of a
# value that is not an item.
group_kind(workspace::Workspace, T::Type)::Union{Nothing,String} =
    T <: AbstractDataItem ? (groups_by(workspace, T) ? "+" : "-") * String(DataBrowserAPI.kind(T)) : nothing

"""
    placement(workspace, catalog, x; listed=true) -> (groups, group_kinds)

Internal. Where the item with the id key `x` shows in a tree, for its row of `catalog.duckdb`: the ids
of its groups, each with whether it is one of the *nearest*, which hold no other group of the item,
or `nothing` without `listed`; and the kinds of the nearest groups (see [`group_kind`](@ref)), or `missing`. It depends on the
groups of `x`, and on the kinds and the groups of these groups: when one of them changes, the
bookkeeper has the rows of the members of the group written again.

```text
    a file `a` in the folder `run`, both in the group `data` of the source:
        a     groups  data (not nearest, since `run` is in `data` too), run (nearest)
              group_kinds  "+Folder"
```
"""
function placement(workspace::Workspace, catalog::Catalog, x::IdKey; listed::Bool=true)
    groups = catalog.groups[x]
    found = listed ? Pair{String,Bool}[] : nothing
    ## The kinds of the nearest groups: most items have one, which needs no list.
    kind, kinds = missing, nothing
    for g in groups
        near = !any(other -> other != g && g in catalog.groups[other], groups)
        found === nothing || push!(found, catalog.ids[g] => near)
        near || continue
        k = group_kind(workspace, catalog.type[g])
        (k === nothing || k === kind || (kinds !== nothing && k in kinds)) && continue
        if kind === missing
            kind = k
        else
            kinds === nothing && (kinds = String[kind])
            k == kind || k in kinds || push!(kinds, k)
        end
    end
    return found, kinds === nothing ? kind : join(sort!(kinds), '\n')
end

takes_code(::Type{TreeView})::Bool = true
DataBrowserAPI.output(workspace::Workspace, tree::TreeView) = tree_output(workspace, tree, nothing)
# The code of the view chooses the items at the first level of the tree. A group among them shows its members as usual.
shown_output(workspace::Workspace, x::PlacedView{TreeView}) = tree_output(workspace, x.view, isempty(code_functions(workspace, x)) ? nothing : coded_ids(workspace, x, keys(workspace.items)))
function tree_output(workspace::Workspace, tree::TreeView, given::Union{Nothing,Vector{String}})
    (; failed) = tree
    found = page(workspace; tree.range, tree.sort, filter=search_filter(tree.filter, tree.search), tree.expanded, tree.collapsed, tree.group, given,
        shelf=failed == "only" ? "failed" : failed == "show" ? "all" : "tree", groupby=failed == "only" ? nothing : tree.groupby)
    ## A client offers the metadata keys for the filter and the sort.
    return (; found.total, items=tree_items(workspace, found, tree.columns), metadata=read_address(workspace, Val(:metadata)).table)
end

# The text of each readiness, so that an item takes no new string for it.
const READINESS_TEXT = Tuple(string(r) for r in instances(Readiness))

# The items of `found`, a page (see `page`), with what a tree shows of each, as a table with the columns
# `names`, or with every column when `names` is empty.
function tree_items(workspace::Workspace, found, names)::TablePart
    version, tagged = published(workspace), (@atomic workspace.shared).tags
    rows = IdKey[idkey(version, x) for x in found.id]
    ## The colour of the tag of the item with the highest priority.
    color(shown) = isempty(shown) ? "" : "#" * bytes2hex(collect(first(shown).color))
    labels = String.(found.id)
    known = findall(!isnone, rows)
    labels[known] = item_labels(workspace, version, rows[known])
    table = (; found.id, label=labels,
        found.depth, group=found.count .> 0, found.expanded, found.count,
        readiness=String[READINESS_TEXT[Integer(readiness(version.catalog, isnone(row) ? NO_COMPUTATION : version.columns.version[row]))+1] for row in rows],
        found.passes, color=String[color(tags(tagged, x)) for x in found.id])
    return TablePart(table, isempty(names) ? collect(Symbol, keys(table)) : Symbol.(names))
end
