# The *tree view* shows items as a tree in which a group is the parent of its members. A client
# draws the tree line by line: `scan` of the input of a `TreeView` gives one row for each *line*,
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
# collapses a group by writing this state, and then scans the lines again. The workspace keeps, for
# each expanded group, the list of its members with the position of each one. A scan finds the
# lines that it returns from these positions and from the number of lines under each expanded
# group, so it reads only the items of the lines that it returns.

"""
    AllItems()

Every item of the workspace. As the input of a [`TreeView`](@ref), it gives the tree the items
that are in no group at its first level, in the order that `sort!(workspace; by)` sets.
"""
struct AllItems <: ViewInput end
## TODO(scale): a view other than the tree, such as a table, lists every item at each scan.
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

`scan` of the input gives one row for each *line* of the tree, an item at one place of it, from the
top down. Its columns are `id`; `label`; `depth`, which is 0 at the first level; `group`, whether
the item is a group; `expanded`; `count`, the number of members of a group; and `readiness`, one of
`"CURRENT"`, `"WORKING"`, `"UNPROCESSED"` and `"FAILED"`. `total` is the number of lines, which
counts the members of the expanded groups only.

```julia
visualize!(workspace, TreeView(); id="tree")
write!(workspace, "view/tree/state/expanded", ["run"])
scan(workspace, "view/tree/input/items"; rows=1:40)
```

A scan takes the time of the lines that it returns and of the number of expanded groups, whatever
the number of items and of members. The scan that follows the expanding of a group also lists the
members of that group once, which takes the time of their number, and so does the scan that
follows a change of the members of an expanded group. Collapsing a group lists nothing.
"""
struct TreeView <: AbstractView
    items::ViewInput
    selection::ViewOutput
    expanded::Vector{String}
    scrollTop::Float64
end
TreeView(; items::ViewInput=AllItems(), expanded::Vector{String}=String[], scrollTop::Real=0.0) =
    TreeView(items, ViewOutput(), expanded, scrollTop)
DataBrowserAPI.kind(::Type{TreeView}) = :tree

# A list of ids that the tree shows at one level, such as the members of a group, with the position
# of each id in it. `from` is the vector that it was made from: when a list comes from another
# vector, the tree makes it again.
struct Listed
    from::Vector{String}
    ids::Vector{String}
    position::Dict{String,Int}
end

# What the tree views of one workspace keep between scans: the list of the first level of each
# view and of the members of each group that a view expanded, and the number of members of each
# group.
# TODO: release the list of a group that no view expands any more.
struct Trees
    lists::Dict{Tuple{Symbol,String},Listed}
    counts::Dict{String,Int}
end
Trees() = Trees(Dict{Tuple{Symbol,String},Listed}(), Dict{String,Int}())

# TODO: make this a field of the workspace.
const TREES = Base.Lockable(WeakKeyDict{Workspace,Trees}())
const NO_IDS = String[]

"""
    recount!(workspace, group, holds)

Internal. Count one member more in `group`, or with `holds = false` one less, and forget the list
of its members, so that the next scan of a tree lists them again. `membership!` calls it, under the
catalog lock, each time a value joins or leaves a group.
"""
function recount!(workspace::Workspace, group::String, holds::Bool)::Nothing
    @lock TREES begin
        trees = get!(Trees, TREES[], workspace)
        trees.counts[group] = get(trees.counts, group, 0) + (holds ? 1 : -1)
        ## TODO(scale): while the members of an expanded group change, as when the workspace first
        ## reads its source, each scan lists all of them again.
        delete!(trees.lists, (:group, group))
    end
    return nothing
end

# An item at the first level of a tree of every item.
in_no_group(item)::Bool = isempty(item.groups)

"""
    lines(workspace, view::TreeView, id, rows) -> (total, table)

Internal. The lines `rows` of the tree view `view`, which the workspace holds under `id`, as the
`table` that [`scan`](@ref) returns, and the number of all its lines. See [`TreeView`](@ref) for
the columns and for the time that it takes.
"""
function lines(workspace::Workspace, view::TreeView, id::AbstractString, rows)
    version, views = (@atomic workspace.items.version), workspace.views
    expanded = @lock views.lock convert(Vector{String}, views.values["view/$id/state/expanded"])
    ## TODO(scale): the workspace runs `in_no_group` on every item at the first scan, and again when
    ## no scan asked for 10 seconds; afterwards only on the items that change.
    ## TODO(scale): a `Link` gives a new vector at each scan, so its first level is listed each time.
    given = view.items isa AllItems ? select(workspace, in_no_group).id : items(workspace, view.items)
    table = (id=String[], label=String[], depth=Int[], group=Bool[], expanded=Bool[], count=Int[], readiness=String[])
    ## The catalog lock keeps the members of the groups as they are while the scan reads them.
    total = @lock workspace.catalog.lock @lock TREES begin
        trees = get!(Trees, TREES[], workspace)
        function listed(resolve, key, from)
            found = get(trees.lists, key, nothing)
            found !== nothing && found.from === from && return found
            ids = unique!(resolve(from))
            return trees.lists[key] = Listed(from, ids, Dict(x => n for (n, x) in enumerate(ids)))
        end
        roots = listed(copy, (:view, String(id)), given)
        ## The members of each expanded group. A member that names a source item stands for the
        ## values that it gives.
        ## TODO: the members show in the order of `members`; show them in the order of `sort!`.
        inside = Dict{String,Listed}()
        for group in expanded
            cell(version, group, :type, Any) <: AbstractGroup || continue
            inside[group] = listed((:group, group), get(workspace.members, group, NO_IDS)) do from
                String[x for member in from for x in (haskey(workspace.sources, member) ? values(workspace, member) : (member,))]
            end
        end
        ## The expanded groups in each list, by their positions in it.
        open = IdDict{Listed,Vector{Pair{Int,String}}}()
        for group in keys(inside), list in [roots; [inside[x] for x in get(workspace.groups, group, NO_IDS) if haskey(inside, x)]]
            position = get(list.position, group, 0)
            position > 0 && push!(get!(Vector{Pair{Int,String}}, open, list), position => group)
        end
        foreach(sort!, values(open))
        ## The number of lines of `list`, whose groups in `path` hold it: those show collapsed.
        height(list, path) = length(list.ids) +
            sum(height(inside[group], [path; group]) for (_, group) in get(open, list, ()) if !(group in path); init=0)
        total = height(roots, String[])
        range = rows === nothing ? (1:total) : intersect(rows, 1:total)
        ## Add to the table the lines of `list` that are in `range`, where `at` is the number of
        ## the line of its first id. The ids between two expanded groups take one line each.
        function walk(list, depth, at, path)
            next = 1
            function plain(through, opened)
                for n in max(next, next + first(range) - at):min(through, next + last(range) - at)
                    x = list.ids[n]
                    push!(table.id, x)
                    push!(table.label, cell(version, x, :label, x))
                    push!(table.depth, depth)
                    push!(table.group, cell(version, x, :type, Any) <: AbstractGroup)
                    push!(table.expanded, opened && n == through)
                    push!(table.count, get(trees.counts, x, 0))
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
            plain(length(list.ids), false)
        end
        isempty(range) || walk(roots, 0, 1, String[])
        total
    end
    return total, table
end

"""
    written!(workspace, view, name, value)

Internal. What follows a write of `value` to the output or the state `name` of `view`, besides its
new revision. A write to the output `selection` of a [`TreeView`](@ref) selects in the workspace
the items that the workspace has among `value`.

TODO: declare on the view that an output is the selection of the workspace, in place of this
function, once a view can.
"""
written!(::Workspace, ::AbstractView, ::Symbol, value)::Nothing = nothing
function written!(workspace::Workspace, ::TreeView, name::Symbol, value)::Nothing
    name === :selection && select!(workspace, filter(x -> haskey(workspace, x), convert(Vector{String}, value)))
    return nothing
end
