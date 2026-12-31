# The *cache* of a workspace holds the data whose type has no store: by default, what `read` and
# `process` give. Data stays in the cache while it has a *consumer*, something that still has to
# take it, and leaves when the last consumer is done. These are the consumers:
#
# | Consumer                                              | Until                                        |
# |:------------------------------------------------------|:---------------------------------------------|
# | a computation that runs or waits to run, for the data of its inputs | it is computed, or nothing asks for it |
# | a view, for the items that it shows                   | it shows other items, or closes              |
# | a script, for the items that it waits for             | it has them                                  |
#
# So a `process` that nothing asks for is no consumer, and one that the project makes
# [`eager`](@ref) is a consumer until it ran:
#
# ```text
#   read("a.csv") ──▶ data of "a" in the cache ──▶ process("a"), eager ──▶ data of "a", processed
#                     └── leaves once process("a") has run               └── leaves at once when
#                                                                           nothing takes it
# ```
#
# When something needs data that left, the workspace makes it again (see
# [`recompute_unstored!`](@ref)). A project that wants its data later chooses a store for it with
# `storage`, and a store keeps its data whatever the consumers are. The items that one `read` gives
# stay or leave together, since one `read` makes them all again.
#
# The setting `cache_memory_limit` of the [`ProjectConfig`](@ref) says how much data the cache holds at most, 1 GB
# by default. When the consumers together need more, `relieve_memory!` drops first the data that no
# waiting computation takes, then the data that is the quickest to make again.
#
# The result of `evaluate` stays in the cache until the workspace closes: the script that called
# `evaluate` asked the workspace to keep it.
#
# The bookkeeper counts the consumers of each computation as their state changes, so it finds the
# data to drop without a search: `needs` says whether a computation needs its inputs, and
# `consumers` counts the computations that need each one.

# Whether the computation `c` needs the data of its inputs: it runs or waits to run, or its result goes
# to no store, as a `SubItem`, and is made from its inputs each time that a consumer takes it.
function needs_inputs(workspace::Workspace, c::ComputationKey)::Bool
    catalog = workspace.catalog
    will_run(catalog, c) && return true
    return made_each_time(catalog, c) && consumed(catalog, c)
end

# Whether the result of `c` is made from its inputs each time that something takes it: a part of an
# item, or one of the items that a computation gave.
made_each_time(catalog::Catalog, c::ComputationKey)::Bool = catalog.kind[c] == ASSIGNED ||
    catalog.kind[c] == EVALUATE && haskey(catalog.computation, c) && catalog.computation[c].f in (view, pick)

# Whether the cache keeps the result of `c` until the workspace closes, as `evaluate` asked.
kept(catalog::Catalog, c::ComputationKey)::Bool = catalog.kind[c] == EVALUATE && !made_each_time(catalog, c)

# Whether something still has to take the data of the computation `c`.
function consumed(catalog::Catalog, c::ComputationKey)::Bool
    return catalog.consumers[c] > 0 || shown(catalog, c)
end

# Whether a view shows a value of the computation `c`, or a script waits for one.
function shown(catalog::Catalog, c::ComputationKey)::Bool
    held = catalog.held
    isempty(held) && return false
    ## A view or a script takes the latest value of an item.
    return haskey(held, c) || any(v -> (x = catalog.idkey[v]; !isnone(x) && catalog.value[x] == v && haskey(held, x)), values_of(catalog, c))
end

"""
    only_consumer(workspace, c) -> Bool

Whether the `process` call `c`, which starts now, is the only consumer of the data of its input. The
cache would delete that data once the call has run. So the call takes the data out of the cache and
gets it without a copy:

```text
  read("a.csv") ──▶ copy in the cache ──▶ process("a") takes it, and the cache has it no more
```

If a view asks for the same data after the call started, the workspace makes the data again. When a
`read` gives several items, its last call that runs is the only consumer, and the others get copies.
"""
function only_consumer(workspace::Workspace, c::ComputationKey)::Bool
    catalog = workspace.catalog
    ## The calls that became consumers in this pass count too.
    follow_needs!(workspace)
    input = catalog.maker[catalog.argument[c]]
    return catalog.needs[c] && catalog.consumers[input] == 1 && !shown(catalog, input) && !kept(catalog, input)
end

# Count the consumers of the inputs of each computation that started or stopped to need them.
function follow_needs!(workspace::Workspace)::Nothing
    catalog = workspace.catalog
    while !isempty(catalog.turned)
        c = pop!(catalog.turned)
        now = needs_inputs(workspace, c)
        now == catalog.needs[c] && continue
        catalog.needs[c] = now
        foreach(e -> count_consumers!(catalog, catalog.edge_input[e], now ? 1 : -1), input_edges(catalog, c))
    end
    return nothing
end

# Count `n` consumers more, or fewer, of the data of `c`.
function count_consumers!(catalog::Catalog, c::ComputationKey, n::Int)::Nothing
    catalog.consumers[c] += Int32(n)
    push!(catalog.turned, c)
    catalog.consumers[c] == 0 && push!(catalog.released, c)
    return nothing
end

"""
    drop_unneeded!(workspace)

Follow the computations that started or stopped to need their inputs in this pass, then delete from
the cache the data of each computation that lost its last consumer, or that just gave data that has
none.
"""
function drop_unneeded!(workspace::Workspace)::Nothing
    catalog, cache = workspace.catalog, workspace.stores.cache
    ## Whether the cache holds the values of the last type: the values of one type follow each other.
    last_type, cached = Nothing, false
    while !isempty(catalog.turned) || !isempty(catalog.released)
        follow_needs!(workspace)
        isempty(catalog.released) && break
        c = pop!(catalog.released)
        (catalog.state[c] == REMOVED || kept(catalog, c) || consumed(catalog, c)) && continue
        for v in values_of(catalog, c)
            type = catalog.value_type[v]
            type === last_type || ((last_type, cached) = (type, workspace.stores[type] === cache))
            cached && delete!(cache, type, catalog.value_revision[v])
        end
    end
    return nothing
end

"""
    hold!(workspace, x)
    release!(workspace, x)

Count one consumer more, or one fewer, for the data of `x`: the latest value of an item, given by its id
key, or the result of a computation, given by its key. Only the bookkeeper calls them.
"""
function hold!(workspace::Workspace, x::Union{IdKey,ComputationKey})::Nothing
    held = workspace.catalog.held
    held[x] = get(held, x, 0) + 1
    turn_held!(workspace.catalog, x)
    return nothing
end
function release!(workspace::Workspace, x::Union{IdKey,ComputationKey})::Nothing
    held = workspace.catalog.held
    held[x] == 1 ? delete!(held, x) : (held[x] -= 1)
    turn_held!(workspace.catalog, x)
    return nothing
end
function turn_held!(catalog::Catalog, x::Union{IdKey,ComputationKey})::Nothing
    c = x isa ComputationKey ? x : (v = catalog.value[x]; v == NO_ITEM ? NO_COMPUTATION : catalog.maker[v])
    c == NO_COMPUTATION || (push!(catalog.turned, c); push!(catalog.released, c))
    return nothing
end

"""
    shows!(workspace, place, ids)

Say that `place`, the address of an input or of the output of a view, shows the data of the items `ids`,
in place of the items that it showed before. Their data stays in the cache until `place` shows
other items. A place that closes shows none: `shows!(workspace, place, String[])`.
"""
shows!(workspace::Workspace, place::AbstractString, ids::AbstractVector{<:AbstractString})::Nothing =
    shows!(workspace, place, Set{IdKey}(n for x in ids for n in (workspace.catalog.ids[x],) if !isnone(n)))
function shows!(workspace::Workspace, place::AbstractString, after::Set{IdKey})::Nothing
    shown = workspace.view_table.shown
    ## The functions reach the bookkeeper in the order of the changes, under the lock.
    @lock workspace.view_table.lock begin
        before = get(Set{IdKey}, shown, place)
        (before == after || workspace.failure !== nothing) && return nothing
        isempty(after) ? delete!(shown, place) : (shown[String(place)] = after)
        post!(workspace) do
            foreach(x -> x in before || hold!(workspace, x), after)
            foreach(x -> x in after || release!(workspace, x), before)
        end
    end
    return nothing
end
