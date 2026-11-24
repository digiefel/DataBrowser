# The *tree view* shows items as a tree in which a group is the parent of its members. A client
# draws the tree line by line: `read` of the input of a `TreeView` gives one row for each *line*,
# an item at one place of the tree. An item that is a member of two groups has a line under each
# of them. For a folder `run` with two files, beside a third file, all in the folder `data`:
#
# ```text
#     line  id       depth  group  expanded  count
#     1     data     0      true   true      4       ▾ data        the group of the source holds
#     2     a        1      false  false     0           a         every item read from it,
#     3     b        1      false  false     0           b         so `a` and `b` show under
#     4     run      1      true   true      2         ▾ run       `data` and under `run`
#     5     a        2      false  false     0             a
#     6     b        2      false  false     0             b
#     7     c        1      false  false     0           c
# ```
#
# The state `expanded` of the view holds the ids of the expanded groups: a client expands or
# collapses a group by writing this state, and then reads the lines again. The tree follows the
# groups to any depth: a group that is a member of another group shows under it, and a group that
# holds itself, directly or through other groups, shows collapsed inside itself.
#
# The workspace keeps the members of each group, in the order of the source, and the items that
# are in no group, as values join and leave groups. A read finds the lines that it returns from the
# positions of the expanded groups in these lists and from the number of lines under each expanded
# group, so it reads only the items of the lines that it returns. A read never waits for the work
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
members. An item that is a member of several groups shows under each of them, and a group that is
a member of itself, directly or through other groups, shows collapsed inside itself.

- The input `items` gives the items at the first level of the tree. With [`AllItems`](@ref), they
  are the items of the workspace that are in no group, so that every other item shows under its
  groups.
- The state `expanded` holds the ids of the expanded groups, and the state `scrollTop` how far the
  tree is scrolled, in pixels.
- The output `selection` holds the ids of the items that a person selects in the tree. A write to
  it also selects these items in the workspace, as `select!` does.

`read` of the input gives one row for each *line* of the tree, an item at one place of it, from the
top down. Its columns are `id`; `label`; `depth`, which is 0 at the first level; `group`, whether
the item is a group; `expanded`; `count`, the number of members of a group; and `readiness`, one of
`"CURRENT"`, `"WORKING"`, `"UNPROCESSED"` and `"FAILED"`. `total` is the number of lines, which
counts the members of the expanded groups only.

```julia
visualize!(workspace, TreeView(); id="tree")
write!(workspace, "view/tree/state/expanded", ["run"])
read(workspace, "view/tree/input/items"; rows=1:40)
```

The members of a group show in the order in which their items came to the workspace, which is the
order of the source for the items read from it. A read never waits for the work of the
workspace. It takes the time of the lines that it returns, and of a search for each expanded group
in the lists that hold it.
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

# What the tree views of one workspace keep, as values join and leave groups:
#
# - `members`, the members of each group, in the order in which their items first came to the
#   workspace, which is the order of the source for the items read from it. A member that names a
#   source item stands for the values that it gives, so these are values of the workspace.
#   `numbers` holds the number of each member in the table `items`, which gives that order.
#   `moved` holds, for each group, the values that joined or left it since the last read, with
#   their numbers; a read applies them, so that a value takes no time to join or leave.
# - `roots`, the items that are in no group: the first level of a tree of every item. `sorted`
#   holds them in the order of `sort!`, with the sort key of each in `ranks`, as the last read of a
#   tree sorted them with the order `order`. `stale` holds the items that joined or left `roots`
#   since then.
# TODO: the members of a group show in the order of the source, and not in the order of `sort!`.
struct Trees
    members::Dict{String,Vector{String}}
    numbers::Dict{String,Vector{Int32}}
    moved::Dict{String,Vector{Tuple{String,Int32,Bool}}}
    roots::Set{String}
    sorted::Vector{String}
    ranks::Vector{Any}
    order::Base.RefValue{Any}
    stale::Set{String}
end
Trees() = Trees(Dict{String,Vector{String}}(), Dict{String,Vector{Int32}}(), Dict{String,Vector{Tuple{String,Int32,Bool}}}(), Set{String}(), String[], Any[], Ref{Any}(nothing), Set{String}())

# TODO: make this a field of the workspace.
const TREES = Base.Lockable(WeakKeyDict{Workspace,Trees}())
const NO_IDS = String[]

"""
    recount!(workspace, group, x, holds)

Internal. Make the value `x` a member of `group` in the trees of `workspace`, or with
`holds = false` no longer one. `membership!` calls it, on the bookkeeper, each time a value
joins or leaves a group. The next read of a tree applies the change.
"""
function recount!(workspace::Workspace, group::String, x::String, holds::Bool)::Nothing
    n = get(workspace.engine.index, x, Int32(0))
    @lock TREES push!(get!(Vector{Tuple{String,Int32,Bool}}, get!(Trees, TREES[], workspace).moved, group), (x, n, holds))
    return nothing
end

"""
    rooted!(workspace, x)

Internal. Make the trees of `workspace` show the item with the number `x` at their first level when the workspace
has it and it is in no group, and not otherwise. `write!` and `membership!` call it, on the
bookkeeper, each time the versions or the groups of an item change.
"""
function rooted!(workspace::Workspace, number::Int32)::Nothing
    engine = workspace.engine
    root = engine.latest[number] != 0 && isempty(engine.groups[number])
    x = engine.id[number]
    @lock TREES begin
        trees = get!(Trees, TREES[], workspace)
        root == (x in trees.roots) && return nothing
        root ? push!(trees.roots, x) : delete!(trees.roots, x)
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
    expanded = @lock views.lock convert(Vector{String}, views.values["view/$id/state/expanded"])
    shared = @atomic workspace.shared
    ## TODO(scale): a `Link` gives a new vector at each read, so its first level is listed each time.
    given = view.items isa AllItems ? nothing : items(workspace, view.items)
    table = (id=String[], label=String[], depth=Int[], group=Bool[], expanded=Bool[], count=Int[], readiness=String[])
    ## The lock of the trees keeps the members of the groups as they are while a read goes through
    ## them. A worker waits for it only when a value joins or leaves a group meanwhile.
    total = @lock TREES begin
        trees = get!(Trees, TREES[], workspace)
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
        empty!(trees.moved)
        ## The items in no group, in the order of `sort!`: the items that joined them since the
        ## last read are sorted, and merged with the others. Another order sorts all of them.
        ## TODO(scale): a change of their labels or metadata leaves them in the order they had.
        if given === nothing && (trees.order[] !== shared.order || !isempty(trees.stale))
            if trees.order[] !== shared.order
                union!(trees.stale, trees.roots, trees.sorted)
                trees.order[] = shared.order
            end
            kept = [n for n in eachindex(trees.sorted) if !(trees.sorted[n] in trees.stale)]
            joined = String[x for x in trees.stale if x in trees.roots]
            found = Selection(workspace, version, shared, Int32[number(version, x) for x in joined]; every=true)
            ranks = Any[Base.invokelatest(shared.order.by, row) for row in found]
            ids, ranks = Base.invokelatest(merged, shared.order.order, trees.sorted[kept], trees.ranks[kept], joined, ranks)
            copy!(trees.sorted, ids)
            copy!(trees.ranks, ranks)
            empty!(trees.stale)
        end
        roots = given === nothing ? trees.sorted : unique(given)
        ## The members of each expanded group, and the expanded groups in each list with their
        ## positions in it.
        inside = Dict{String,Vector{String}}(group => trees.members[group] for group in expanded if haskey(trees.members, group))
        open = IdDict{Vector{String},Vector{Pair{Int,String}}}()
        for group in keys(inside), list in Any[roots, (inside[x] for x in cell(version, group, :groups, NO_IDS) if haskey(inside, x))...]
            position = findfirst(==(group), list)
            position === nothing || push!(get!(Vector{Pair{Int,String}}, open, list), position => group)
        end
        foreach(sort!, values(open))
        ## The number of lines of `list`, whose groups in `path` hold it: those show collapsed.
        height(list, path) = length(list) +
            sum(height(inside[group], [path; group]) for (_, group) in get(open, list, ()) if !(group in path); init=0)
        total = height(roots, String[])
        range = rows === nothing ? (1:total) : intersect(rows, 1:total)
        ## Add to the table the lines of `list` that are in `range`, where `at` is the number of
        ## the line of its first id. The ids between two expanded groups take one line each.
        function walk(list, depth, at, path)
            next = 1
            function plain(through, opened)
                for n in max(next, next + first(range) - at):min(through, next + last(range) - at)
                    x = list[n]
                    push!(table.id, x)
                    push!(table.label, cell(version, x, :label, x))
                    push!(table.depth, depth)
                    held = get(trees.members, x, NO_IDS)
                    push!(table.group, !isempty(held) || cell(version, x, :type, Any) <: AbstractGroup)
                    push!(table.expanded, opened && n == through)
                    push!(table.count, length(held))
                    push!(table.readiness, string(readiness(version, x)))
                end
                at += through - next + 1
                next = through + 1
            end
            for (position, group) in get(open, list, ())
                (group in path || at > last(range)) && continue
                plain(position, true)
                under = height(inside[group], [path; group])
                at + under > first(range) && at <= last(range) && walk(inside[group], depth + 1, at, [path; group])
                at += under
            end
            plain(length(list), false)
        end
        isempty(range) || walk(roots, 0, 1, String[])
        total
    end
    return total, table
end
