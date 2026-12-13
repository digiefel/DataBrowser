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
    AllItems()

Every item that the sources and `process` give, groups included, in the order in which they came to
the workspace. A source item whose read failed is one of them, and one whose read has given no
result yet joins them once it has. Items that a script or a view assigns, such as a selection, are
left out. As the input of a [`TreeView`](@ref), it gives the tree the items that are in no group
that the tree groups by at its first level.

`read` of an `AllItems` input gives the items in the order that the view keeps, and with `rows`,
only these rows, as [`read`](@ref read(::Workspace, ::AbstractString)) describes.
"""
struct AllItems <: ViewInput end
items(workspace::Workspace, ::AllItems)::Vector{String} =
    read_tables((run, _) -> String.(run("SELECT id FROM states WHERE shelf IN ('tree', 'failed') ORDER BY position").id), written_table(workspace))

"""
    TreeView(; items=AllItems(), expanded=String[], failed="hide", scrollTop=0.0, groupby=Dict(),
        sort="label", filter="", collapsed=String[])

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
write!(workspace, "view/tree/state/filter", "pulse BETWEEN 2 AND 5 AND NOT contains(label, 'old')")
write!(workspace, "view/tree/state/groupby", Dict("Folder" => true))
read(workspace, "view/tree/input/items"; rows=1:40)
read(workspace, "inbox"; rows=1:40)
```

An item keeps its line while its computations run, finish or fail. A read waits until
`catalog.duckdb` holds the items as the workspace published them last. The workspace keeps the order
of the lines, also when it closes: after a change of the items, the next read moves only the items
that changed, and after a group is expanded, it sorts only the members of that group. After a change
of the sort or of the filter, the next read sorts every item. So does a change of the items when the
filter compares an item with others, as `pulse > (SELECT avg(pulse) FROM items)` does.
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
    collapsed::Vector{String} = String[]
end
TreeView(; items=AllItems(), selection=SelectionOutput{AbstractDataItem}(), expanded::Vector{String}=String[], failed::AbstractString="hide", scrollTop::Real=0.0,
    groupby::AbstractDict=Dict{String,Bool}(), sort::AbstractString="label", filter::AbstractString="",
    collapsed::Vector{String}=String[]) =
    TreeView(items, selection, expanded, failed, scrollTop, groupby,
        sort, filter, collapsed)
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

"""
    lines(workspace, view::TreeView, id, rows) -> (total, table)

Internal. The lines `rows` of the tree view `view`, which the workspace holds under `id`, as the
`table` that [`read`](@ref read(::Workspace, ::AbstractString)) returns, and the number of all its lines. See [`TreeView`](@ref) for
the columns and for the time that it takes. With `group`, the members of this group.
"""
function lines(workspace::Workspace, view::TreeView, id::AbstractString, rows; group=nothing)
    views = workspace.views
    ## Copies, as a later write can change the same vector.
    state(name) = copy_state(views.values["view/$id/state/$name"])
    (expanded, collapsed, sort, filter, groupby, failed) = @lock views.lock map(state, (:expanded, :collapsed, :sort, :filter, :groupby, :failed))
    ## TODO(scale): a `Link` gives its ids to DuckDB after each change.
    given = view.items isa AllItems || failed == "only" ? nothing : unique(items(workspace, view.items))
    return tree_lines(workspace, page(workspace, id; rows, sort, filter, expanded, collapsed, given, group,
        shelf=failed == "only" ? "failed" : failed == "show" ? "all" : "tree", groupby=failed == "only" ? nothing : groupby))
end
copy_state(x) = x isa Union{AbstractVector,AbstractDict} ? copy(x) : x

"""
    shelf_lines(workspace, list, rows) -> (total, table)

Internal. The lines `rows` of `list`, `inbox` or `failed`, which the addresses `inbox` and
`failed` give: the source items whose read has given no result yet, or whose read failed, in the
order of the source, with the columns of the lines of a tree.
"""
shelf_lines(workspace::Workspace, list::AbstractString, rows) = tree_lines(workspace, page(workspace, "/$list"; rows, shelf=list))

# The text of each readiness, so that a line takes no new string for it.
const READINESS_TEXT = Tuple(string(r) for r in instances(Readiness))

# The lines of the items of `found`, a page (see `page`), with what the workspace shows of each.
function tree_lines(workspace::Workspace, found)
    version, tagged = published(workspace), (@atomic workspace.shared).tags
    rows = IdKey[idkey(version, x) for x in found.id]
    ## The colour of the tag of the item with the highest priority.
    color(shown) = isempty(shown) ? "" : "#" * bytes2hex(collect(first(shown).color))
    return found.total, (; found.id, label=String[isnone(row) ? x : version.columns.label[row] for (x, row) in zip(found.id, rows)],
        found.depth, group=found.count .> 0, found.expanded, found.count,
        readiness=String[READINESS_TEXT[Integer(readiness(version.catalog, isnone(row) ? NO_COMPUTATION : version.columns.version[row]))+1] for row in rows],
        found.passes, color=String[color(tags(tagged, x)) for x in found.id])
end
