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
# The state `sort` of a tree view orders the members of each group, and the first level, by a list
# of keys: `[:label => false, :pulse => true]` sorts by label, and the items of one label by the
# metadata key `pulse`, the largest first. Each view has its own order, as each window of a file
# manager sorts its own folder.
#
# The workspace keeps the members of each group, in the order of the source, and the items that
# are in no group, as values join and leave groups. For each tree view, it also keeps these lists
# in the order of the view, and the positions of the expanded groups in them and the number of
# lines under each expanded group, until the groups or the state of the view change. A read finds
# the lines that it returns from these numbers, so it reads only the items of the lines that it
# returns. A read never waits for the work of the workspace.
#
# The bookkeeper keeps the place of each item in each tree view, as the state `groupby` of the view
# says. When an item joins or leaves a group, the bookkeeper places it again, and when a group of a
# kind that the view does not group by moves, its members move with it. After a change of the state
# `groupby`, the bookkeeper places every item again, in batches between its other work, so a read
# shows the items placed so far, and the others move to their places over the next reads.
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

Every item of the workspace. As the input of a [`TreeView`](@ref), it gives the tree the items
that are in no group that the tree groups by at its first level.
"""
struct AllItems <: ViewInput end
## TODO(scale): a view other than the tree, such as a table, lists every item at each read.
items(workspace::Workspace, ::AllItems)::Vector{String} = items(workspace)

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

# Whether the metadata value `value` of an item matches `condition`; `missing` is an item without
# the key.
function matches(condition::MetadataCondition, value)::Bool
    value === missing && return false
    isempty(condition.text) || occursin(lowercase(condition.text), lowercase(string(value))) || return false
    for (bound, holds) in ((condition.from, limit -> limit <= value), (condition.to, limit -> value <= limit))
        text = strip(bound)
        isempty(text) && continue
        limit = value isa Real ? tryparse(Float64, text) : value isa AbstractString ? text :
            applicable(tryparse, typeof(value), text) ? tryparse(typeof(value), text) : nothing
        limit !== nothing && applicable(<=, limit, value) && holds(limit) || return false
    end
    return true
end

"""
    TreeView(; items=AllItems(), expanded=String[], failed="hide", scrollTop=0.0, groupby=Dict(),
        sort=[:label => false], filter="", tags=Dict(), conditions=MetadataCondition[], collapsed=String[])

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
  otherwise, so by default the tree is a flat list of every item, the groups among them. After a
  change of `groupby`, the items move to their new places over the next reads, as the workspace
  places them again between its other work. The address `grouptypes` lists the kinds of the groups
  of the workspace.
- The input `items` gives the items at the first level of the tree. With [`AllItems`](@ref), they
  are the items of the workspace that are in no group that the tree groups by, so that every other
  item shows under its groups.
- The state `expanded` holds the ids of the expanded groups, and the state `scrollTop` how far the
  tree is scrolled, in pixels.
- The state `sort` orders the members of each group and the first level by a list of keys, each
  `key => descending`. A key is `:label`, `:id` or a metadata key, and `descending = true` puts
  the largest value first. The items sort by the first key, then by the second where the first is
  equal, and so on, and last by their ids. Numbers come before text, text sorts with the numbers in
  it by their value, so that `a2` comes before `a10`, and an item without a key comes after the
  items that have it, in both directions. With `sort=[]`, the items show in the order in which
  they came to the workspace, which is the order of the source for the items read from it.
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
- The output `selection` holds the ids of the items that a person selects in the tree. A write to
  it also selects these items in the workspace, as `select!` does.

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
visualize!(workspace, TreeView(; sort=[:pulse => true]); id="tree")
write!(workspace, "view/tree/state/expanded", ["run"])
write!(workspace, "view/tree/state/sort", [:label => false, :pulse => true])
write!(workspace, "view/tree/state/conditions", [MetadataCondition(:pulse; from="2", to="5")])
write!(workspace, "view/tree/state/groupby", Dict("Folder" => true))
read(workspace, "view/tree/input/items"; rows=1:40)
read(workspace, "inbox"; rows=1:40)
```

An item keeps its line while its computations run, finish or fail, and its place among the
members of a group while its label and metadata change, until the state `sort` changes. A read
never waits for the work of the workspace. It takes the time of the lines that it returns. After a
change of the groups, of the first level or of the state of the view, the next read also goes once
through the first level and through the members of each expanded group, and sorts the items that
joined them, or all of them after a change of `sort`. When the tree groups by some groups, it also
goes through every item to find the first level. With filters, it also goes through the members of
every group that holds an item that passes.
"""
## The defaults let a view that `databrowser.toml` kept without a state take its default.
StructUtils.@defaults struct TreeView <: AbstractView
    items::ViewInput
    selection::ViewOutput
    expanded::Vector{String} = String[]
    failed::String = "hide"
    scrollTop::Float64 = 0.0
    groupby::Dict{String,Bool} = Dict{String,Bool}()
    sort::Vector{Pair{Symbol,Bool}} = [:label => false]
    filter::String = ""
    tags::Dict{String,String} = Dict{String,String}()
    conditions::Vector{MetadataCondition} = MetadataCondition[]
    collapsed::Vector{String} = String[]
end
TreeView(; items::ViewInput=AllItems(), expanded::Vector{String}=String[], failed::AbstractString="hide", scrollTop::Real=0.0,
    groupby::AbstractDict=Dict{String,Bool}(), sort::AbstractVector=[:label => false], filter::AbstractString="",
    tags::AbstractDict=Dict{String,String}(), conditions::AbstractVector=MetadataCondition[], collapsed::Vector{String}=String[]) =
    TreeView(items, ViewOutput(LiveSelection()), expanded, failed, scrollTop, groupby,
        Pair{Symbol,Bool}[Symbol(key) => descending for (key, descending) in sort], filter, tags, conditions, collapsed)
DataBrowserAPI.kind(::Type{TreeView}) = :tree

# Where the trees show the value with the number `x`: `:inbox` for a source item whose read has
# given no result yet, `:failed` for a source item whose read failed, and `:tree` for any other.
function shelf(engine::Engine, x::Int32)::Symbol
    c = engine.read[x]
    (c != 0 && engine.state[c] != REMOVED && engine.versions.latest[x] == c && engine.outputs[c] < 0 &&
        engine.source_item[x] isa Union{Type,AbstractDataSourceItem}) ||
        return :tree
    return engine.state[c] == ERRORED ? :failed : :inbox
end

"""
    filed!(workspace, x)

Internal. Move the value with the number `x` to the inbox, to the failed reads or to the tree, as
its read says (see [`TreeView`](@ref)). `sync_item_row!` and `set_state!` call it, on the bookkeeper,
each time the versions of `x` or the state of its read change. It takes the time of the groups of
`x` when `x` moves, and no time otherwise.
"""
function filed!(workspace::Workspace, x::Int32)::Nothing
    engine = workspace.engine
    after = shelf(engine, x)
    before = @lock workspace.trees get(workspace.trees[].filed, x, :tree)
    after == before && return nothing
    ## `x` leaves the lists of its groups before it changes place, and joins them again after.
    foreach(g -> recount!(workspace, engine.ids[g], engine.ids[x], false), engine.groups[x])
    @lock workspace.trees begin
        trees = workspace.trees[]
        after == :tree ? delete!(trees.filed, x) : (trees.filed[x] = after)
        for (list, holds) in ((before, false), (after, true))
            list == :tree || push!(get!(Vector{Tuple{String,Int32,Bool}}, trees.moved, list), (engine.ids[x], x, holds))
        end
    end
    shown!(workspace, x)
    listed!(workspace, x)
    return nothing
end

"""
    recount!(workspace, group, x, holds)

Internal. Make the value `x` a member of `group` in the trees of `workspace`, or with
`holds = false` no longer one: in the list of the members of `group`, or of its failed reads when
`x` is one. A source item in the inbox is in no such list. `set_group_membership!` calls it, on the
bookkeeper, each time a value joins or leaves a group. The next read of a tree applies the change.
"""
function recount!(workspace::Workspace, group::String, x::String, holds::Bool)::Nothing
    n = workspace.engine.ids[x]
    @lock workspace.trees begin
        trees = workspace.trees[]
        list = get(trees.filed, n, :tree)
        list == :inbox && return nothing
        push!(get!(Vector{Tuple{String,Int32,Bool}}, trees.moved, list == :tree ? group : (:failed, group)), (x, n, holds))
    end
    return nothing
end

# Whether the value with the number `x` shows under its group `g`: unless another group of `x` is
# in `g`, as for a file in a folder that the group of the source also holds.
## TODO: two groups that hold each other and `x` hide `x` under both.
shows_under(engine::Engine, x::Int32, g::Int32)::Bool = !any(h -> h != g && g in engine.groups[h], engine.groups[x])

"""
    shown!(workspace, x)

Internal. Make the trees of `workspace` show the value with the number `x` under each of its
groups, except under a group that also holds another group of `x`: there, `x` shows only under that
other group. Then place `x` in each tree view (see [`place!`](@ref)). `set_group_membership!` calls
it, on the bookkeeper, each time the groups of `x` or of one of its groups change.
"""
function shown!(workspace::Workspace, x::Int32)::Nothing
    engine = workspace.engine
    for g in engine.groups[x]
        recount!(workspace, engine.ids[g], engine.ids[x], shows_under(engine, x, g))
    end
    @lock workspace.trees foreach(placement -> place!(workspace, placement, x), values(workspace.trees[].placements))
    return nothing
end

"""
    listed!(workspace, x)

Internal. Put the item with the number `x` in the list of every item that a tree can show when the
workspace has it, as a value or as a group with members, and take it out otherwise: in the list of
the failed reads for a failed read, and in no list for a source item in the inbox or for an item
assigned to a computation, such as a selection of a view (see `assign!`). `sync_item_row!` and
`set_group_membership!` call it, on the bookkeeper, each time the versions or the groups of an item
change. The next read of a tree applies the change.
"""
function listed!(workspace::Workspace, number::Int32)::Nothing
    engine = workspace.engine
    present = (engine.versions.latest[number] != 0 || haskey(engine.members, number)) && assigned(engine, number) == 0
    x = engine.ids[number]
    @lock workspace.trees begin
        trees = workspace.trees[]
        list = get(trees.filed, number, :tree)
        for (items, key, holds) in ((trees.items, :items, present && list == :tree), (trees.failed_items, (:failed, :items), present && list == :failed))
            holds == (x in items) && continue
            holds ? push!(items, x) : delete!(items, x)
            push!(get!(Vector{Tuple{String,Int32,Bool}}, trees.moved, key), (x, number, holds))
        end
    end
    return nothing
end

"""
    place!(workspace, placement, x; follow=true)

Internal. Place the value with the number `x` in the tree view of `placement`: under its *nearest
groups* of a kind that the view groups by. These are its groups of such a kind, and for each of its
other groups, the nearest groups of that group, at any depth. When `x` is a group of a kind that
the view does not group by and its place changes, its members take their places again too, unless
`follow = false`. The caller holds the lock of the trees, on the bookkeeper. A value takes the time
of the groups above it, up to its nearest groups, and a group whose place changes the time of the
members that take its place.

```text
    the groups                   groupby                place of `a`    place of `run`
    data (a SourceGroup)         Folder                 run             first level
     └ run (a Folder)            SourceGroup            data            data
        └ a                      Folder, SourceGroup    run             data
                                 nothing                first level     first level
```
"""
function place!(workspace::Workspace, placement::Placement, x::Int32; follow::Bool=true)::Nothing
    engine, trees = workspace.engine, workspace.trees[]
    filed = get(trees.filed, x, :tree)
    found, seen = Any[], Set{Int32}()
    function climb(y)
        for g in engine.groups[y]
            (g in seen || !shows_under(engine, y, g)) && continue
            push!(seen, g)
            groups_by(workspace, placement, g) ? push!(found, filed == :failed ? (:failed, engine.ids[g]) : engine.ids[g]) : climb(g)
        end
    end
    filed == :inbox || climb(x)
    id = engine.ids[x]
    before = get(placement.places, id, Any[])
    issetequal(found, before) && return nothing
    for (places, holds) in ((before, false), (found, true)), place in places
        place in (holds ? before : found) && continue
        push!(get!(Vector{Tuple{String,Int32,Bool}}, trees.moved, placement.view => place), (id, x, holds))
    end
    isempty(found) ? delete!(placement.places, id) : (placement.places[id] = found)
    ## The views that show `x` read it again, as after any change of an item.
    push!(workspace.changed, x)
    if follow && haskey(engine.members, x) && !groups_by(workspace, placement, x)
        for m in engine.members[x]
            x in engine.groups[m] && place!(workspace, placement, m)
        end
    end
    return nothing
end

# Whether the tree view of `placement` groups by the group with the number `g`: by the kind of its
# value, as the state `groupby` says, or as the project says when the state does not name the kind.
# A group without a value has no kind, and no tree groups by it.
function groups_by(workspace::Workspace, placement::Placement, g::Int32)::Bool
    T = workspace.engine.type[g]
    T <: AbstractDataItem || return false
    return get(placement.groupby, String(DataBrowserAPI.label(T))) do
        get!(() -> Base.invokelatest(DataBrowserAPI.groupby, workspace.project, T)::Bool, placement.hooked, T)
    end
end

# How long the bookkeeper places items again before it goes on with its other work.
const PLACING_NS = 1_000_000

"""
    regroup!(workspace, id)

Internal. Place every item again in the tree view `id`, as the last read of the view found its state
`groupby`, after a change of that state or of the methods of [`DataBrowserAPI.groupby`](@ref). The
bookkeeper places them in batches, each between two of its passes, and a read of the view shows
the items placed so far: the others keep their places until their batch. Placing the items again
takes the time of the items of the workspace.
"""
function regroup!(workspace::Workspace, id::String)::Nothing
    engine = workspace.engine
    sweep = @lock workspace.trees begin
        placement = get(workspace.trees[].placements, id, nothing)
        placement === nothing && return nothing
        placement.groupby = copy(placement.wanted)
        empty!(placement.hooked)
        placement.sweep += 1
    end
    next = Int32(1)
    function batch()
        @lock workspace.trees begin
            placement = get(workspace.trees[].placements, id, nothing)
            ## A later change of the state starts again from the first item.
            (placement === nothing || placement.sweep != sweep) && return nothing
            stop = time_ns() + PLACING_NS
            while next <= length(engine.ids) && time_ns() < stop
                ## An item in no group, which shows under no group yet, keeps its place.
                (isempty(engine.groups[next]) && !haskey(placement.places, engine.ids[next])) ||
                    place!(workspace, placement, next; follow=false)
                next += Int32(1)
            end
        end
        next <= length(engine.ids) && post!(batch, workspace)
        return nothing
    end
    return batch()
end

# The ids `ids`, sorted by their keys `ranks` in the order `order`, merged with `joined`, whose keys
# are `added`: the ids and the keys of both, sorted.
function merged(order, ids, ranks, joined, added)
    at = sortperm(added; order)
    joined, added = joined[at], added[at]
    found, keys = sizehint!(String[], length(ids) + length(joined)), sizehint!(Any[], length(ids) + length(joined))
    n, m = 1, 1
    while n <= length(ids) || m <= length(joined)
        if m > length(joined) || n <= length(ids) && !Base.Order.lt(order, added[m], ranks[n])
            push!(found, ids[n]); push!(keys, ranks[n]); n += 1
        else
            push!(found, joined[m]); push!(keys, added[m]); m += 1
        end
    end
    return found, keys
end

"""
    natural_key(text) -> Vector{Tuple{Bool,Int,String}}

Internal. A sort key for text that compares each run of digits in it as a whole number, so that
`"a2"` comes before `"a10"`, and the rest of the text without regard to case. A decimal point or a
minus sign counts as text, so `"1.5"` comes before `"1.25"`. Each run is `(false, 0, text)` or
`(true, number, "")`. The keys of all texts have one type, so that comparing two of them compiles
nothing new.
"""
natural_key(text::AbstractString)::Vector{Tuple{Bool,Int,String}} = [
    all(isdigit, part.match) ? (true, parse(Int, part.match), "") : (false, 0, lowercase(part.match))
    for part in eachmatch(r"\d+|\D+", String(text))]

# The sort key of the item `x` in `version` for the keys `sort` of a tree view: for each key, the
# value of the item as a number `(1, value, [])`, as text `(2, 0, natural_key(text))`, any other
# value as its text, or `missing`; then the `natural_key` of the id, and the id.
function rank(version::Version, x::String, sort::Vector{Pair{Symbol,Bool}})
    n = number(version, x)
    values = map(sort) do (key, _)
        value = key === :id ? x : key === :label ? (n == 0 ? x : version.columns.label[n]) :
            n == 0 || !haskey(version.metadata, key) ? missing : version.metadata[key][version.columns.value[n]]
        value isa Union{Missing,Real} ? (value === missing ? missing : (1, value, NO_RUNS)) :
            (2, 0, natural_key(value isa AbstractString ? value : string(value)))
    end
    return (values, natural_key(x), x)
end
const NO_RUNS = Tuple{Bool,Int,String}[]
const NO_NUMBERS = Int32[]

# Whether the sort key `a` of an item comes before the key `b` of another: the first key where they
# differ decides, in the direction of that key, with `missing` last. When every key is equal, the
# ids decide, so that no two items tie.
function before(sort::Vector{Pair{Symbol,Bool}}, a, b)::Bool
    for (x, y, (_, descending)) in zip(a[1], b[1], sort)
        isequal(x, y) && continue
        (ismissing(x) || ismissing(y)) && return ismissing(y)
        return descending ? isless(y, x) : isless(x, y)
    end
    return isless((a[2], a[3]), (b[2], b[3]))
end

"""
    lines(workspace, view::TreeView, id, rows) -> (total, table)

Internal. The lines `rows` of the tree view `view`, which the workspace holds under `id`, as the
`table` that [`read`](@ref read(::Workspace, ::AbstractString)) returns, and the number of all its lines. See [`TreeView`](@ref) for
the columns and for the time that it takes.
"""
function lines(workspace::Workspace, view::TreeView, id::AbstractString, rows; group=nothing)
    version, views = (@atomic workspace.items.version), workspace.views
    ## The states of the view, and their revisions, which tell a write that gives the same vector again.
    fields = (:expanded, :collapsed, :failed, :sort, :filter, :tags, :conditions, :groupby)
    states, revisions = @lock views.lock (map(name -> views.values["view/$id/state/$name"], fields),
        map(name -> get(views.revisions, "view/$id/state/$name", 0), fields))
    expanded = states[1]::Vector{String}
    collapsed = states[2]::Vector{String}
    failed = states[3]::String
    sort = states[4]::Vector{Pair{Symbol,Bool}}
    filter = states[5]::String
    tagged = states[6]::Dict{String,String}
    conditions = states[7]::Vector{MetadataCondition}
    groupby = states[8]::Dict{String,Bool}
    shared = @atomic workspace.shared
    ## TODO(scale): a `Link` gives a new vector at each read, so its first level is sorted each time.
    given = view.items isa AllItems ? nothing : items(workspace, view.items)
    table = (id=String[], label=String[], depth=Int[], group=Bool[], expanded=Bool[], count=Int[], readiness=String[],
        passes=Bool[], color=String[])
    ## The words of `filter`, each with whether it starts with `-`; and whether the filters look for
    ## items, so that a group passes them only by its own label, tags and metadata, and opens to
    ## show the items that pass.
    words = [startswith(word, '-') => lowercase(chop(word; head=startswith(word, '-'), tail=0))
        for word in strip.(split(filter, ',')) if !(word in ("", "-"))]
    seeks = !isempty(words) || "only" in values(tagged) || any(condition -> condition.show == "only", conditions)
    narrowed = !isempty(words) || !isempty(tagged) || any(condition -> condition.show != "show", conditions)
    ## The lock of the trees keeps the members of the groups as they are while a read goes through
    ## them. A worker waits for it only when a value joins or leaves a group meanwhile.
    total = @lock workspace.trees begin
        trees = workspace.trees[]
        view_id = String(id)
        ## The bookkeeper places the items of the view as its state `groupby` says, and places them
        ## all again after the state changes.
        placement = get!(() -> Placement(view_id), trees.placements, view_id)
        if !isequal(placement.wanted, groupby)
            placement.wanted = copy(groupby)
            post!(() -> regroup!(workspace, view_id), workspace)
        end
        moved!(trees)
        tree = get!(ViewTree, trees.views, view_id)
        ## Another order sorts every list again, and other filters or tags look at every item again.
        isequal(tree.sort, sort) || (tree.sort = copy(sort); empty!(tree.orders))
        filters = (filter, tagged, conditions, shared.tags)
        tree.filters === filters || (tree.filters = filters; empty!(tree.verdicts))
        ## Whether the filters hide the item `x`, and whether it passes them, as the last read that
        ## looked at it found.
        ## TODO: a change of the label or the metadata of an item leaves it as the filters found it.
        verdict(x) = get!(tree.verdicts, x) do
            n = number(version, x)
            type = n == 0 ? Any : version.columns.type[n]
            own = get(shared.tags.assignments, x, ())
            found(condition) = matches(condition, n == 0 || !haskey(version.metadata, condition.key) ? missing :
                version.metadata[condition.key][version.columns.value[n]])
            hidden = any(name -> get(tagged, name, "") == "hide", own) || any(c -> c.show == "hide" && found(c), conditions)
            passes = !hidden && (seeks || !(type <: AbstractGroup)) && all(((name, show),) -> show != "only" || name in own, tagged) &&
                all(c -> c.show != "only" || found(c), conditions)
            if !hidden && !isempty(words)
                label = n == 0 ? x : version.columns.label[n]
                text = lowercase(type === Any ? label :
                    string(label, "\n", DataBrowserAPI.kind_label(workspace.project, DataBrowserAPI.label(type))))
                ## The first word in the text decides, and a word that starts with `-` hides the item.
                at = findfirst(((_, word),) -> occursin(word, text), words)
                hidden = at !== nothing && first(words[at])
                passes &= !hidden && (at !== nothing || all(first, words))
            end
            (hidden, passes)
        end
        ## The ids of the list `list` in the order of the view, where `ids` holds them in the
        ## order of their numbers; the lists that this read sorted keep their orders.
        sorted = Set{Any}()
        function ordered(list, ids, source)
            (isempty(sort) || isempty(ids)) && return ids
            push!(sorted, list)
            return ordered!(tree, version, list, ids, source)
        end
        ## The ids of the list `key` of `trees` and their numbers. At the first level, these are
        ## only the items that the view places under no group.
        ## TODO(scale): after a change of the lists, a read with groups goes through every item of
        ## the workspace to find the first level, as `moved!` goes through each list that changed.
        function listed(key)
            ids, numbers = get(trees.members, key, NO_IDS), get(trees.numbers, key, NO_NUMBERS)
            (key isa Pair || isempty(placement.places)) && return ids, numbers
            kept = get(tree.unplaced, key, nothing)
            kept !== nothing && kept[1] == trees.changes[] && return kept[2], kept[3]
            at = findall(x -> !haskey(placement.places, x), ids)
            tree.unplaced[key] = (trees.changes[], ids[at], numbers[at])
            return ids[at], numbers[at]
        end
        ## The ids that show in the list `list`, the members of a group or `:items` for the first
        ## level, in the order of their numbers, with the failed reads when the tree shows these,
        ## and what they come from.
        function members_of(list)
            own, failing = list === :items ? (:items, (:failed, :items)) : (view_id => list, view_id => (:failed, list))
            ids, numbers = listed(own)
            failed == "show" || return ids, ids
            failures, at = listed(failing)
            isempty(failures) && return ids, ids
            return [ids; failures][sortperm([numbers; at])], (ids, failures)
        end
        ## The ids that show in the list `list`, in the order of the view.
        held(list) = ordered(list, members_of(list)...)
        ## The lists that the tree shows, as the last read found them, or found again after a
        ## change of the groups, of the first level, of the tags or of the state of the view.
        ## TODO(scale): a change finds them again in a pass through the members of each expanded
        ## group, and with filters that look for items, through every group that holds one; change
        ## only the lists that hold the groups that changed.
        key = (trees.changes[], given, states, revisions, shared.tags)
        if tree.key !== key
            ## Whether the group `x` holds an item that passes, directly or through members that no
            ## filter hides. While the answer for `x` is found, a group that holds `x` again counts
            ## as empty.
            holding = Dict{String,Bool}()
            function holds(x)
                haskey(holding, x) && return holding[x]
                holding[x] = false
                return holding[x] = any(m -> !verdict(m)[1] && (verdict(m)[2] || holds(m)), first(members_of(x)))
            end
            ## The items of `ids` that show below a group that passes the filters when `passed`:
            ## those that no filter hides; and else those that also pass, or hold an item that does.
            shows(ids, passed) = narrowed ? Base.filter(m -> !verdict(m)[1] && (passed || verdict(m)[2] || holds(m)), ids) : ids
            ## The members that show under the group `x` when it opens, and whether it, or a group
            ## above it, passes the filters. A group opens when it is expanded, and when it holds an
            ## item that passes and the person did not collapse it.
            open, closed = Set(expanded), Set(collapsed)
            function opened(x, passed)
                failed == "only" && return nothing
                passes = !narrowed || passed || verdict(x)[2]
                x in open || seeks && !passes && !(x in closed) || return nothing
                found = shows(held(x), passes)
                return isempty(found) ? nothing : (found, passes)
            end
            ## With `"only"`, the failed reads alone, one on each line.
            roots = failed == "only" ? ordered(:failed, get(trees.members, :failed, NO_IDS), get(trees.members, :failed, NO_IDS)) :
                given === nothing ? held(:items) : ordered(:given, unique(given), given)
            tree.key, tree.shape = key, shown(shows(roots, false), 0, !narrowed, opened, String[])
            ## The orders of the lists that the tree no longer shows are dropped.
            filter!(entry -> entry.first in sorted, tree.orders)
        end
        ## With `group`, the members of the group alone, each on one line.
        shape = group === nothing ? tree.shape : shown(held(String(group)), 0, true, (_, _) -> nothing, String[])
        range = rows === nothing ? (1:shape.height) : intersect(rows, 1:shape.height)
        sizehint!.(values(table), length(range))
        ## A group counts the ids that show under it.
        isempty(range) || add!(table, shape, 1, range, version, x -> length(first(members_of(x))), shared.tags, x -> verdict(x)[2])
        shape.height
    end
    return total, table
end

"""
    ordered!(tree::ViewTree, version, list, ids, source) -> Vector{String}

Internal. The ids `ids` of the list `list` of a view in the order of its keys `tree.sort`, where
`source` is what `ids` was taken from. The view keeps the order in `tree.orders`, so a later call
with the same `source` gives it back at once. After a change of `source`, the ids that joined the
list are sorted and merged with the others, which keep their place. The caller holds the lock of
the trees. A tree view sorts each of its lists so, and a table view its rows.
"""
# TODO: a change of the label or the metadata of an item leaves it where it was.
function ordered!(tree::ViewTree, version::Version, list, ids::Vector{String}, source)::Vector{String}
    isempty(tree.sort) && return ids
    kept = get(tree.orders, list, nothing)
    kept !== nothing && kept[1] === source && return kept[2]
    earlier, ranks = kept === nothing ? (NO_IDS, Any[]) : (kept[2], kept[3])
    present, known = Set(ids), Set(earlier)
    at = [n for n in eachindex(earlier) if earlier[n] in present]
    joined = String[x for x in ids if !(x in known)]
    order = Base.Order.Lt((a, b) -> before(tree.sort, a, b))
    found, keys = merged(order, earlier[at], ranks[at], joined, Any[rank(version, x, tree.sort) for x in joined])
    tree.orders[list] = (source, found, keys)
    return found
end

"""
    shelf_lines(workspace, list, rows) -> (total, table)

Internal. The lines `rows` of `list`, `:inbox` or `:failed`, which the addresses `inbox` and
`failed` give: the source items whose read has given no result yet, or whose read failed, in the
order of the source, with the columns of the lines of a tree. It takes the time of the lines that
it returns, and after a change of the list, of the length of the list.
"""
function shelf_lines(workspace::Workspace, list::Symbol, rows)
    version = @atomic workspace.items.version
    table = (id=String[], label=String[], depth=Int[], group=Bool[], expanded=Bool[], count=Int[], readiness=String[],
        passes=Bool[], color=String[])
    total = @lock workspace.trees begin
        trees = workspace.trees[]
        moved!(trees)
        shape = shown(get(trees.members, list, NO_IDS), 0, true, (_, _) -> nothing, String[])
        range = rows === nothing ? (1:shape.height) : intersect(rows, 1:shape.height)
        isempty(range) || add!(table, shape, 1, range, version, x -> length(get(trees.members, x, NO_IDS)), (@atomic workspace.shared).tags, _ -> true)
        shape.height
    end
    return total, table
end

# Apply to the lists of `trees` the values that joined or left them since the last read: each list
# keeps the order of the numbers of its values. The caller holds the lock of the trees.
function moved!(trees::Trees)::Nothing
    for (list, moved) in trees.moved
        last = Dict(x => (n, holds) for (x, n, holds) in moved)
        held, numbers = get(trees.members, list, String[]), get(trees.numbers, list, Int32[])
        kept = [n for n in eachindex(held) if !haskey(last, held[n])]
        held, numbers = [held[kept]; [x for (x, (_, holds)) in last if holds]], [numbers[kept]; [n for (n, holds) in values(last) if holds]]
        order = sortperm(numbers)
        isempty(held) ? (delete!(trees.members, list); delete!(trees.numbers, list)) :
            (trees.members[list] = held[order]; trees.numbers[list] = numbers[order])
    end
    isempty(trees.moved) || (trees.changes[] += 1)
    empty!(trees.moved)
    return nothing
end

# The list `list` at the depth `depth` as the tree shows it, where `passed` says whether a group
# above it passes the filters, and `path` holds the groups that hold `list`: these show collapsed
# in it. `opened(x, passed)` gives the list shown under `x` when `x` opens there, and whether `x`
# or a group above it passes, or `nothing` when `x` stays closed.
function shown(list::Vector{String}, depth::Int, passed::Bool, opened, path::Vector{String})::Shown
    positions, inner, after = Int[], Shown[], Int[]
    lines = length(list)
    for (n, group) in enumerate(list)
        group in path && continue
        found = opened(group, passed)
        found === nothing && continue
        push!(path, group)
        under = shown(found[1], depth + 1, found[2], opened, path)
        pop!(path)
        push!(positions, n)
        push!(inner, under)
        push!(after, n + lines - length(list) + under.height)
        lines += under.height
    end
    return Shown(list, depth, positions, inner, after, lines, passed)
end

# The text of each readiness, so that a line takes no new string for it.
const READINESS_TEXT = Tuple(string(r) for r in instances(Readiness))

# Add to `table` the lines of `shape` that are in `range`, where `at` is the number of the line of
# its first id. `counted(x)` gives the number of ids under the group `x`, and `passing(x)` tells
# whether the item `x` passes the filters. The ids between two
# expanded groups take one line each, so the first group that ends in `range` is found by a binary
# search, and the read goes through the lines of `range` alone.
function add!(table, shape::Shown, at::Int, range::AbstractRange{Int}, version::Version, counted, tagged::TagState, passing)::Nothing
    (; list, positions, inner, after) = shape
    k = searchsortedfirst(after, first(range) - at + 1)
    ## `extra` counts the lines under the expanded groups before the `k`-th, and `next` is the
    ## position of the first id after them.
    extra = k == 1 ? 0 : after[k-1] - positions[k-1]
    next = k == 1 ? 1 : positions[k-1] + 1
    while true
        through = k <= length(positions) ? positions[k] : length(list)
        for n in max(next, first(range) - at + 1 - extra):min(through, last(range) - at + 1 - extra)
            x = list[n]
            row = number(version, x)
            count = counted(x)
            ## The colour of the tag of the item with the highest priority.
            found = tags(tagged, x)
            push!(table.id, x)
            push!(table.label, row == 0 ? x : version.columns.label[row])
            push!(table.depth, shape.depth)
            push!(table.group, count > 0)
            push!(table.expanded, k <= length(positions) && n == through)
            push!(table.count, count)
            push!(table.readiness, READINESS_TEXT[Integer(readiness(version.engine, row == 0 ? Int32(0) : version.columns.version[row]))+1])
            push!(table.passes, shape.passed || passing(x))
            push!(table.color, isempty(found) ? "" : "#" * bytes2hex(collect(first(found).color)))
        end
        k > length(positions) && return nothing
        ## The lines under the `k`-th expanded group start after the line of the group.
        start = at + through + extra
        start > last(range) && return nothing
        start + inner[k].height > first(range) && add!(table, inner[k], start, range, version, counted, tagged, passing)
        extra += inner[k].height
        next = through + 1
        k += 1
    end
end
