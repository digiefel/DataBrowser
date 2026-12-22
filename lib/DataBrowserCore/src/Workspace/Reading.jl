# A script reads a workspace in two steps. `query(workspace, sql)` finds items by their labels,
# metadata, states, groups and tags: it runs SQL on the tables of the items in `catalog.duckdb`
# ([`Catalog.jl`](Catalog.md)) and gives the result as a `DataFrame`, which holds no data of items.
# Then `workspace[ids]` gives the items with those ids, each as the project made it, with its data.
# For two measurements of the type `IVCurve`, `IV_A` of the device `D2` and `IV_B` of the device
# `D3`:
#
# ```julia
# found = query(workspace, "SELECT id, device FROM items WHERE device IN ('D2', 'D3') ORDER BY id")
# found.id                       # ["IV_A", "IV_B"]
# curves = workspace[found.id]   # Vector{IVCurve}
# data(curves[1])                # the data of IV_A, such as (V = [0.0, 1.0], I = [0.0, 1e-3])
# ```
#
# The ids can also come from anywhere else, such as `items(workspace)`, which gives the ids of every
# item, or the members of a selection: `workspace[members(selection(tree))]`.
#
# `workspace[id]` and `workspace[ids]` *ask for* the items that are not computed yet: they move
# these items to the front of the background work, wait for them, and throw the error of an item
# that failed. An item is *computed* when its *latest version*, the result of the last function
# call that gives the item, such as its `process` after its `read`, is ready ([`Items.jl`](Items.md)
# shows how the workspace tracks it).
#
# ## A part of the data of one item
#
# Besides whole items, a window can show a part of the data of one item, such as the rows of a
# table that a person selects in a table window. `view(item, indices...)` gives that part as a
# `SubItem` of DataBrowserAPI, and `workspace[id] = view(item, indices...)` makes it an item of the
# workspace with the id `id` (see [`Evaluate.jl`](Evaluate.md)).

"""
    workspace[id] -> AbstractDataItem
    workspace[ids] -> Vector

The latest version of the item `id`, as its project made it; or the items with the ids `ids`, in
the same order, in a vector whose element type is the narrowest type of the items, such as
`Vector{IVCurve}`:

```julia
measurement = workspace["IV_A"]
measurements = workspace[["IV_A", "IV_B"]]
```

The workspace moves the items that are not computed yet to the front of the background work, and
waits for them. When an item failed, it throws an error with the message of its failure, without
waiting for the other items, and for an id that it does not have, a `KeyError`. To find ids by
labels, metadata, states, groups or tags, use [`query`](@ref).
"""
Base.getindex(workspace::Workspace, x::AbstractString)::AbstractDataItem = only(materialize_items(workspace, [x]))

## Narrow the element type, so that methods can dispatch on the type of the items.
Base.getindex(workspace::Workspace, ids::AbstractVector{<:AbstractString})::Vector =
    narrowed(materialize_items(workspace, ids))

# The items `found` in a vector of their type, when they all have one. The loop runs the same compiled
# code for each type of item, which `identity.(found)` would compile again.
function narrowed(found::Vector{AbstractDataItem})::Vector
    isempty(found) && return found
    T = typeof(first(found))
    all(x -> typeof(x) === T, found) || return identity.(found)
    narrow = Vector{T}(undef, length(found))
    for n in eachindex(found)
        narrow[n] = found[n]
    end
    return narrow
end
