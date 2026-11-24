# The *tree view* shows items as a tree in which a group is the parent of its members. A client
# draws the tree line by line: `read` of the input of a `TreeView` gives one row for each *line*,
# an item at one place of the tree. An item that is a member of two groups has a line under each
# of them, except when one of the two groups holds the other: then the item shows only under the
# inner group. For a folder `run` with two files, beside a third file, all in the folder `data`:
#
# ```text
#     line  id       depth  group  expanded  count
#     1     data     0      true   true      2       ▾ data        the group of the source holds
#     2     run      1      true   true      2         ▾ run       every item read from it, but
#     3     a        2      false  false     0             a       `a` and `b` show only under
#     4     b        2      false  false     0             b       `run`, which `data` holds too
#     5     c        1      false  false     0           c
# ```
#
# The state `expanded` of the view holds the ids of the expanded groups: a client expands or
# collapses a group by writing this state, and then reads the lines again. The tree follows the
# groups to any depth: a group that is a member of another group shows under it, and a group that
# holds itself, directly or through other groups, shows collapsed inside itself.
#
# The workspace keeps the members of each group, in the order of the source, and the items that
# are in no group, as values join and leave groups. For each tree view, it also keeps the positions
# of the expanded groups in these lists and the number of lines under each expanded group, until
# the groups or the expanded groups change. A read finds the lines that it returns from these
# numbers, so it reads only the items of the lines that it returns. A read never waits for the work
# of the workspace.

"""
    AllItems()

Every item of the workspace. As the input of a [`TreeView`](@ref), it gives the tree the items
that are in no group at its first level, in the order that `sort!(workspace; by)` sets.
"""
struct AllItems <: ViewInput end
## TODO(scale): a view other than the tree, such as a table, lists every item at each read.
items(workspace::Workspace, ::AllItems)::Vector{String} = items(workspace)

"""
    TreeView(; items=AllItems(), expanded=String[], scrollTop=0.0)

A view of kind `:tree`: a tree of the items of its input `items`, in which each group holds its
members. An item that is a member of several groups shows under each of them, except under a group
that also holds another of these groups: there, it shows only under that other group. A group that
is a member of itself, directly or through other groups, shows collapsed inside itself.

- The input `items` gives the items at the first level of the tree. With [`AllItems`](@ref), they
  are the items of the workspace that are in no group, so that every other item shows under its
  groups.
- The state `expanded` holds the ids of the expanded groups, and the state `scrollTop` how far the
  tree is scrolled, in pixels.
- The output `selection` holds the ids of the items that a person selects in the tree. A write to
  it also selects these items in the workspace, as `select!` does.

`read` of the input gives one row for each *line* of the tree, an item at one place of it, from the
top down. Its columns are `id`; `label`; `depth`, which is 0 at the first level; `group`, whether
the item is a group; `expanded`; `count`, the number of members that show under a group; and `readiness`, one of
`"CURRENT"`, `"WORKING"`, `"UNPROCESSED"` and `"FAILED"`. `total` is the number of lines, which
counts the members of the expanded groups only.

```julia
visualize!(workspace, TreeView(); id="tree")
write!(workspace, "view/tree/state/expanded", ["run"])
read(workspace, "view/tree/input/items"; rows=1:40)
```

The members of a group show in the order in which their items came to the workspace, which is the
order of the source for the items read from it. A read never waits for the work of the
workspace. It takes the time of the lines that it returns. After a change of the groups, of the
first level or of the expanded groups, the next read also goes once through the first level and
through the members of each expanded group.
"""
struct TreeView <: AbstractView
    items::ViewInput
    selection::ViewOutput
    expanded::Vector{String}
    scrollTop::Float64
end
TreeView(; items::ViewInput=AllItems(), expanded::Vector{String}=String[], scrollTop::Real=0.0) =
    TreeView(items, ViewOutput(LiveSelection()), expanded, scrollTop)
DataBrowserAPI.kind(::Type{TreeView}) = :tree

"""
    recount!(workspace, group, x, holds)

Internal. Make the value `x` a member of `group` in the trees of `workspace`, or with
`holds = false` no longer one. `set_group_membership!` calls it, on the bookkeeper, each time a value
joins or leaves a group. The next read of a tree applies the change.
"""
function recount!(workspace::Workspace, group::String, x::String, holds::Bool)::Nothing
    n = workspace.engine.ids[x]
    @lock workspace.trees push!(get!(Vector{Tuple{String,Int32,Bool}}, workspace.trees[].moved, group), (x, n, holds))
    return nothing
end

"""
    shown!(workspace, x)

Internal. Make the trees of `workspace` show the value with the number `x` under each of its
groups, except under a group that also holds another group of `x`: there, `x` shows only under that
other group. `set_group_membership!` calls it, on the bookkeeper, each time the groups of `x` or of
one of its groups change.
"""
function shown!(workspace::Workspace, x::Int32)::Nothing
    groups = workspace.engine.groups
    ## TODO: two groups that hold each other and `x` hide `x` under both.
    for g in groups[x]
        recount!(workspace, workspace.engine.ids[g], workspace.engine.ids[x], !any(h -> h != g && g in groups[h], groups[x]))
    end
    return nothing
end

"""
    rooted!(workspace, x)

Internal. Make the trees of `workspace` show the item with the number `x` at their first level when the workspace
has it, as a value or as a group with members, and it is in no group, and not otherwise. The groups
without a value come first, in the order of their ids. `sync_item_row!` and `set_group_membership!`
call it, on the bookkeeper, each time the versions or the groups of an item change.
"""
function rooted!(workspace::Workspace, number::Int32)::Nothing
    engine = workspace.engine
    valued = engine.versions.latest[number] != 0
    root = (valued || haskey(engine.members, number)) && isempty(engine.groups[number])
    bare = root && !valued
    x = engine.ids[number]
    @lock workspace.trees begin
        trees = workspace.trees[]
        root == (x in trees.roots) && bare == (x in trees.bare) && return nothing
        root ? push!(trees.roots, x) : delete!(trees.roots, x)
        bare ? push!(trees.bare, x) : delete!(trees.bare, x)
        push!(trees.stale, x)
    end
    return nothing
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
    lines(workspace, view::TreeView, id, rows) -> (total, table)

Internal. The lines `rows` of the tree view `view`, which the workspace holds under `id`, as the
`table` that [`read`](@ref read(::Workspace, ::AbstractString)) returns, and the number of all its lines. See [`TreeView`](@ref) for
the columns and for the time that it takes.
"""
function lines(workspace::Workspace, view::TreeView, id::AbstractString, rows)
    version, views = (@atomic workspace.items.version), workspace.views
    ## The revision of `expanded` tells a write that gives the same vector again.
    expanded, revision = @lock views.lock begin
        address = "view/$id/state/expanded"
        convert(Vector{String}, views.values[address]), get(views.revisions, address, 0)
    end
    shared = @atomic workspace.shared
    ## TODO(scale): a `Link` gives a new vector at each read, so its first level is listed each time.
    given = view.items isa AllItems ? nothing : items(workspace, view.items)
    table = (id=String[], label=String[], depth=Int[], group=Bool[], expanded=Bool[], count=Int[], readiness=String[])
    ## The lock of the trees keeps the members of the groups as they are while a read goes through
    ## them. A worker waits for it only when a value joins or leaves a group meanwhile.
    total = @lock workspace.trees begin
        trees = workspace.trees[]
        ## The members of each group, with the values that joined it and without those that left
        ## since the last read, in the order of their numbers.
        for (group, moved) in trees.moved
            last = Dict(x => (n, holds) for (x, n, holds) in moved)
            held, numbers = get(trees.members, group, String[]), get(trees.numbers, group, Int32[])
            kept = [n for n in eachindex(held) if !haskey(last, held[n])]
            held, numbers = [held[kept]; [x for (x, (_, holds)) in last if holds]], [numbers[kept]; [n for (n, holds) in values(last) if holds]]
            order = sortperm(numbers)
            isempty(held) ? (delete!(trees.members, group); delete!(trees.numbers, group)) :
                (trees.members[group] = held[order]; trees.numbers[group] = numbers[order])
        end
        isempty(trees.moved) || (trees.changes[] += 1)
        empty!(trees.moved)
        ## The items in no group, in the order of `sort!`: the items that joined them since the
        ## last read are sorted, and merged with the others. Another order sorts all of them.
        ## TODO(scale): a change of their labels or metadata leaves them in the order they had.
        if given === nothing && (trees.order[] !== shared.order || !isempty(trees.stale))
            if trees.order[] !== shared.order
                union!(trees.stale, trees.roots, trees.sorted)
                trees.order[] = shared.order
            end
            ## The groups without a value have no row to sort by: they come first.
            kept = [n for n in eachindex(trees.sorted) if !(trees.sorted[n] in trees.stale) && !(trees.sorted[n] in trees.bare)]
            joined = String[x for x in trees.stale if x in trees.roots && !(x in trees.bare)]
            found = Selection(workspace, version, shared, Int32[number(version, x) for x in joined]; every=true)
            ranks = Any[Base.invokelatest(shared.order.by, row) for row in found]
            ids, ranks = Base.invokelatest(merged, shared.order.order, trees.sorted[kept], trees.ranks[kept], joined, ranks)
            bare = sort!(collect(trees.bare))
            copy!(trees.sorted, [bare; ids])
            copy!(trees.ranks, [fill(nothing, length(bare)); ranks])
            empty!(trees.stale)
            trees.changes[] += 1
        end
        roots = given === nothing ? trees.sorted : unique(given)
        ## The lists that the tree shows, as the last read found them, or found again after a
        ## change of the groups, of the first level or of the expanded groups.
        ## TODO(scale): a change finds them again in a pass through the members of each expanded
        ## group; change only the lists that hold the groups that changed.
        cached = get(trees.shapes, id, nothing)
        shape = if cached !== nothing && cached[1] == trees.changes[] && cached[2] === roots && cached[3] === expanded && cached[4] == revision
            cached[5]
        else
            inside = Dict{String,Vector{String}}(group => trees.members[group] for group in expanded if haskey(trees.members, group))
            found = shown(roots, 0, inside, String[])
            trees.shapes[String(id)] = (trees.changes[], roots, expanded, revision, found)
            found
        end
        range = rows === nothing ? (1:shape.height) : intersect(rows, 1:shape.height)
        sizehint!.(values(table), length(range))
        isempty(range) || add!(table, shape, 1, range, version, trees.members)
        shape.height
    end
    return total, table
end

# The list `list` at the depth `depth` as the tree shows it, where `inside` holds the members of
# each expanded group and `path` the groups that hold `list`: these show collapsed in it.
function shown(list::Vector{String}, depth::Int, inside::Dict{String,Vector{String}}, path::Vector{String})::Shown
    positions, inner, after = Int[], Shown[], Int[]
    lines = length(list)
    for (n, group) in enumerate(list)
        (haskey(inside, group) && !(group in path)) || continue
        push!(path, group)
        under = shown(inside[group], depth + 1, inside, path)
        pop!(path)
        push!(positions, n)
        push!(inner, under)
        push!(after, n + lines - length(list) + under.height)
        lines += under.height
    end
    return Shown(list, depth, positions, inner, after, lines)
end

# The text of each readiness, so that a line takes no new string for it.
const READINESS_TEXT = Tuple(string(r) for r in instances(Readiness))

# Add to `table` the lines of `shape` that are in `range`, where `at` is the number of the line of
# its first id. The ids between two expanded groups take one line each, so the first group that
# ends in `range` is found by a binary search, and the read goes through the lines of `range` alone.
function add!(table, shape::Shown, at::Int, range::AbstractRange{Int}, version::Version, members::Dict{String,Vector{String}})::Nothing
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
            held = get(members, x, NO_IDS)
            push!(table.id, x)
            push!(table.label, row == 0 ? x : version.columns.label[row])
            push!(table.depth, shape.depth)
            push!(table.group, !isempty(held) || row != 0 && version.columns.type[row] <: AbstractGroup)
            push!(table.expanded, k <= length(positions) && n == through)
            push!(table.count, length(held))
            push!(table.readiness, READINESS_TEXT[Integer(readiness(version.engine, row == 0 ? Int32(0) : version.columns.version[row]))+1])
        end
        k > length(positions) && return nothing
        ## The lines under the `k`-th expanded group start after the line of the group.
        start = at + through + extra
        start > last(range) && return nothing
        start + inner[k].height > first(range) && add!(table, inner[k], start, range, version, members)
        extra += inner[k].height
        next = through + 1
        k += 1
    end
end
