# The pipeline of a project is the calls of its code: `read` for each source item, and `process` for
# every value that a call gives. The workspace runs each call as a computation of its tables
# ([`Tables.jl`](Tables.md)), and the bookkeeper runs them ([`Engine.jl`](Engine.md)).
#
# Each value has an *id*, a string that the project chooses and that stays the same from one session
# to the next. A call that takes a value and gives a value with the same id gives a later *version*
# of it, and *replaces* the version that it took; a call that has not run yet, or that failed,
# counts as a version without a result, which replaces the version that it takes too. The windows
# show the *latest version*: the version that no call replaced. A value with another id is a new
# value. One rule makes every call of `process`, for each version `v`:
#
# | Call                           | When                                                               |
# | ------------------------------ | ------------------------------------------------------------------ |
# | `process(project, v)`          | a method of the project takes `v`                                  |
# | `process(project, v, members)` | `v` is a group, and a method of the project takes it               |
# | `process(project, v, group)`   | `v` is a member of `group`, and a method of the project takes both |
#
# A version without a result has the value `NO_ITEM`, of type [`NoResult`](@ref), which no method
# takes. Each value that a call gives is a version with calls of its own, so a chain of calls has any
# length, and each call runs as soon as its inputs have results. A call that gives a value
# `isequal` to the version that it took gives no new version and replaces nothing: the chain of that
# id ends there. This also ends a `process` method that returns the type that it takes, once its
# result stops changing.
#
# A call takes the version that it is for, and its other inputs at their latest version that does
# not come from the call itself: the group of a member `process`, and the members of a group
# `process`. So when a member `process` gives a later version of a member, the group process keeps
# the version that it took.
#
# Several computations can give a value with one id when none of them takes a version of it, as
# the reads of two measurements that each give the group of their device. When their values are
# `isequal`, they are one value, *shared* by these computations: the first of them stands for it,
# the calls that take it hang from that one, and when it leaves, they move to the next one. The
# worker gives the `hash` of each such group at once, and of any other such value when a second one
# arrives, by describing it again. Equal hashes count as `isequal`. However, `hash` can differ from
# one session to the next, as the hash of a type does once its package is compiled again. So a
# hash that the catalog kept compares only with the other hashes of its session: values that were
# equal there stay one value with the first value of this session that meets them, until they are
# described again. Only the value of the computation that stands for a shared value goes to its
# store: when another computation comes to stand for it, a call that needs its value computes it
# again.
#
# The workspace gives the same values whatever the order in which the calls finish. So when two
# results claim one id and any choice between them would depend on that order, neither counts:
#
# - Two calls give a value with one id, neither takes a version of it, and the values are not
#   `isequal`: for example, two files hold different items with the same id.
# - Two versions of one id that no call replaced: for example, `process(project, v)` and
#   `process(project, v, group)` on the same `v`.
#
# Each call keeps its result, but gives no version of that id; a call whose values are all in such
# a conflict stands for the version that it takes, as a call without a result does. The status
# panel of the browser shows the conflict next to both calls. When one of them no longer gives the
# id, the other gives its version again, without running.
#
# A group process also fails when it takes a version of a member that a member process with the
# same group gave. The value of the group would then depend on itself, and its final value on the
# order in which the source items arrive. To fix any of these, change the type or the id that one
# of the methods returns.
#
# A computation fails when it gives one id twice. Like any failure, a failed computation gives no
# values, and the status panel of the browser shows the error next to it.
#
# ## Groups and members
#
# A *membership* is a pair of a member and a group, both ids. A value states memberships from
# either side: a group lists its members with [`members`](@ref), and an item names its groups with
# [`groups`](@ref). The workspace counts, for each membership, the values that state it: the member
# joins the group when the count leaves 0, and leaves it when the count comes back to 0. An id
# states its memberships through its latest value that has a result, and when a shared value is the
# latest value, through every computation that gives it, so that the members of a group are those
# of every group that the reads give.
#
# A membership in a group `G` is read from the last version of the member that does not come from a
# member process of `G`: a member process that names other groups does not take its member out of
# `G`, which would take the member process away with it.
#
# A group process takes the values of its members of the type `T` that its method takes: for each
# member, its latest version of type `T`, in the order of their ids. A member that is a
# group with no value of type `T` gives the values of type `T` of its own members instead, and so
# on below them. The workspace reads `T` from the signature of the method, and asks again when the
# code changes.
#
# A group process reads the computations of the versions that it takes, and runs again when one of
# them gives a later version. It also takes a later version that did not run yet but will: one that
# is queued or runs. A `process` that nothing wants does not run for its group: the group takes the
# version before it. When the latest version of a member failed, the group process fails with it.
#
# The values under one metadata name can have several types. When `a/1` gives `temperature = 300`,
# an `Int`, and `a/2` gives `temperature = 300.5`, a `Float64`, the column `temperature` holds both,
# with the element type `Union{Missing,Int,Float64}`, whatever the order in which the calls finish.
#
# Changes reach the pipeline from three places, each run by the bookkeeper:
#
# ```text
#     the source                              ─▶ apply!, upsert_source_item!, remove_source_item!   reads
#     the bookkeeper, when a computation ends ─▶ set_outputs!, clear_outputs!                       the calls that take its values
#     a code change                           ─▶ check_code! (Evaluate.jl)
# ```

# The most calls of `process` in a row, each on a value that the one before gave. The next call fails (see
# `Job`), since a `process` that changes its value at each call, as with the time, would run without end.
const MAX_VERSIONS = 100

# ## Source items

# The 64-bit FNV-1a hash of the bytes of `text`: unlike `hash`, the same in every session, so that
# `catalog.lmdb` can save it.
function stable_hash(text::AbstractString)::UInt64
    h = 0xcbf29ce484222325
    for byte in codeunits(text)
        h = (h ⊻ byte) * 0x00000100000001b3
    end
    return h
end

"""
    upsert_source_item!(workspace, opened, source_item)

Add the read of a source item that the source `opened` reports for the first time. A source item that has a
read already makes it stale when its *fingerprint*, the value that a source gives to tell whether a
source item changed, such as the modification time of a file, changed.
"""
function upsert_source_item!(workspace::Workspace, opened::OpenSource, source_item::AbstractDataSourceItem)::Nothing
    catalog = workspace.catalog
    x = get!(catalog.ids, project_call(id, source_item))
    at = stable_hash(repr(project_call(fingerprint, source_item)))
    push!(opened.reported, x.index)
    push!(opened.seen, x.index)
    ## The catalog keeps the type of the source item; `watch!` wrote the source item to its store.
    catalog.source_item_type[x] = typeof(source_item)
    catalog.owner[x] == opened.idkey || (catalog.owner[x] = opened.idkey)
    c = catalog.read[x]
    ## The computations that lost this source item can run again: its store has it now. The read
    ## runs with the want below; any other, such as a process whose input left its store, runs again
    ## here, since no new version of its input comes when the fingerprint is the same.
    isempty(catalog.lost) || for (lost, lost_id) in collect(catalog.lost)
        lost_id == project_call(id, source_item) || continue
        delete!(catalog.lost, lost)
        lost == c || run_again!(workspace, lost)
    end
    if c == NO_COMPUTATION
        c = add_read!(workspace, x)
    elseif catalog.fingerprint[x] != at
        mark_stale!(workspace, c)
    end
    catalog.fingerprint[x] = at
    want!(catalog, c, 0x02)
    ## Before its read has a result, a source item has the label that the source gives it.
    catalog.versions.latest[x] == c && catalog.value[x] == NO_ITEM && (row!(catalog, x, NO_ITEM, project_call(label, source_item)); push!(workspace.changed, x))
    return nothing
end

# A new read of the source item, or of the source, with the id key `x`.
function add_read!(workspace::Workspace, x::IdKey)::ComputationKey
    catalog = workspace.catalog
    c = alloc_computation!(workspace, READ, x)
    catalog.read[x], catalog.depth[c], catalog.origin[c] = c, 0, x
    replace_outputs!(workspace, c, nothing)
    return c
end

"""
    read_source!(workspace, opened, ids)

Make the read of the whole source `opened` take the source items `ids`, in their order: it runs again when
they change.
"""
function read_source!(workspace::Workspace, opened::OpenSource, ids::Vector{String})::Nothing
    catalog, x = workspace.catalog, opened.idkey
    ## The ids, which `catalog.lmdb` saves without their source items, are the fingerprint. The same
    ## ids are not written again, so that `catalog.lmdb` does not save them again. The list that the
    ## catalog has already keeps its fingerprint.
    at = catalog.fingerprint[x]
    if ids !== catalog.source_ids[x] || at == 0
        isequal(catalog.source_ids[x], ids) || (catalog.source_ids[x] = ids)
        catalog.fingerprint[x] = stable_hash(join(ids, '\n'))
    end
    ## The row of the source changes only with its label; a new read, or one that runs again, changes
    ## its state, which marks it changed (see `set_state!`). So a reopen that finds the same ids
    ## writes no row of the source to `catalog.duckdb`.
    catalog.value[x] == NO_ITEM && (row!(catalog, x, NO_ITEM, opened.label); push!(workspace.changed, x))
    catalog.read[x] == NO_COMPUTATION ? add_read!(workspace, x) : at == catalog.fingerprint[x] || mark_stale!(workspace, catalog.read[x])
    ## It runs before the reads queued earlier, which the queue takes last in first out, so that
    ## the source items show under the group of the source as soon as they arrive.
    ## TODO: the group of the source made by the workspace, with the groups design, replaces this.
    delete!(catalog.queue, catalog.read[x])
    want!(catalog, catalog.read[x], 0x02)
    return nothing
end

"""
    remove_source_item!(workspace, source_item_id)

Remove a source item that its source no longer has, or a source that the project no longer has,
with its read: its values leave the workspace,
the groups and the selection.
"""
function remove_source_item!(workspace::Workspace, read_id::AbstractString)::Nothing
    catalog = workspace.catalog
    x = catalog.ids[read_id]
    c = catalog.read[x]
    (isnone(x) || c == NO_COMPUTATION) && return nothing
    delete_pipeline_tree!(workspace, c)
    catalog.read[x] = NO_COMPUTATION
    catalog.source_item_type[x] = Nothing
    isempty(catalog.source_ids[x]) || (catalog.source_ids[x] = NO_IDS)
    ## A source loses its list of source items before the source items leave, in slices. If Julia is
    ## killed between two slices and the project has the source again, no fingerprint tells `watch!`
    ## to complete the list.
    is_source(catalog, x) && (catalog.fingerprint[x] = 0)
    catalog.owner[x] = NO_ID
    filed!(workspace, x)
    ## The group processes that take it no longer take its read.
    foreach(group -> sync_group_call_member!(workspace, group, x), collect(catalog.group_calls[x]))
    return nothing
end

"""
    upsert_batch!(workspace, opened, upserts) -> Vector{String}

Internal. Add or update the source items `upserts` that the source `opened` reported, and give the
ids of those it takes: a source item whose id another source gave in this session is not read (see
[`apply!`](@ref)).
"""
function upsert_batch!(workspace::Workspace, opened::OpenSource, upserts::AbstractVector{<:AbstractDataSourceItem})::Vector{String}
    catalog = workspace.catalog
    moved = IdKey[]
    taken = filter(upserts) do source_item
        x = catalog.ids[project_call(id, source_item)]
        isnone(x) && return (opened.added = true)
        delete!(opened.conflicts, x.index)
        catalog.owner[x] == opened.idkey && return true
        opened.added = true
        catalog.owner[x] == NO_ID && return true
        ## The source that has the id did not report it in this session. A complete batch empties
        ## `reported`, so `seen` keeps what each source reported since it opened.
        any(other -> other.idkey == catalog.owner[x] && x.index in other.seen, workspace.sources) || (push!(moved, x); return true)
        ## TODO: once the other source removes its source item, this one stays unread until its
        ## source reports it again.
        push!(opened.conflicts, x.index)
        push!(opened.reported, x.index)
        return false
    end
    ## A source item that moved is read again from this source. The list of the source that had it
    ## changes, unless the project no longer has that source.
    owners = IdKey[catalog.owner[x] for x in moved]
    foreach(x -> remove_source_item!(workspace, catalog.ids[x]), moved)
    for other in workspace.sources
        ids = String[catalog.ids[x] for (x, owner) in zip(moved, owners) if owner == other.idkey]
        isempty(ids) || read_source!(workspace, other, setdiff(catalog.source_ids[other.idkey], ids))
    end
    foreach(source_item -> upsert_source_item!(workspace, opened, source_item), taken)
    ## The list of the source misses its new source items until `apply!` ends the batch, and
    ## `catalog.lmdb` can save them before: without a fingerprint, the next session completes the list
    ## (see `watch!`).
    opened.added && (catalog.fingerprint[opened.idkey] = 0)
    return String[project_call(id, x) for x in taken]
end

"""
    apply!(workspace, opened, changes::SourceChanges; upserted=String[], gone=String[])

Apply one batch of changes that the source `opened` reported: the source items that were removed,
and the source items that are new or may have changed (the field `upserts`). After a complete batch,
the source items `gone`, which this source did not report since its last complete batch, leave. The
read of the whole source follows them.

Two sources cannot give one id. A source item that another source gave in this session keeps its
source: the one reported later is not read, and is an error of its source. A source item that the
catalog has from another source moved between them while the project was closed.

[`watch!`](@ref) splits a large batch into slices, so that no call holds the bookkeeper for long:
`upserted` holds the ids of the source items of the same batch that [`upsert_batch!`](@ref) added
before, and `gone` the source items that `watch!` found gone.
"""
function apply!(workspace::Workspace, opened::OpenSource, changes::SourceChanges;
        upserted::Vector{String}=String[], gone::Vector{String}=String[])::Nothing
    catalog = workspace.catalog
    foreach(x -> delete!(opened.conflicts, catalog.ids[x].index), changes.removals)
    removals = filter(changes.removals) do source_item_id
        x = catalog.ids[source_item_id]
        !isnone(x) && catalog.owner[x] == opened.idkey
    end
    foreach(x -> remove_source_item!(workspace, x), removals)
    foreach(x -> delete!(opened.seen, catalog.ids[x].index), removals)
    upserts = upsert_batch!(workspace, opened, changes.upserts)
    if changes.complete
        foreach(x -> remove_source_item!(workspace, x), gone)
        foreach(x -> isnone(catalog.ids[x]) || delete!(opened.seen, catalog.ids[x].index), gone)
        intersect!(opened.conflicts, opened.reported)
        empty!(opened.reported)
        opened.listed = true
    end
    ## The list of the source items changes only when one left or is new to this source. Comparing
    ## a million ids again would hold the bookkeeper for a large part of a second.
    ## TODO(scale): a change still makes the read of the source go over every source item, so each
    ## added file costs the time of all of them; this needs an incremental design.
    ids = catalog.source_ids[opened.idkey]
    if opened.added || !isempty(removals) || !isempty(gone)
        ids = union(setdiff(ids, removals, gone), upserted, upserts)
    end
    opened.added = false
    read_source!(workspace, opened, ids)
    opened.error = isempty(opened.conflicts) ? "" :
        "$(length(opened.conflicts)) source items are not read, because another source has their ids, such as $(catalog.ids[IdKey(first(opened.conflicts))])"
    return nothing
end

# ## Items assigned to computations
#
# `workspace.items[id] = view(item, indices...)` assigns a computation to the item `id`,
# `Computation(SubItem, id, Latest(parent), indices)`: the computation gives the item, as the read of
# a source item gives its items, and the calls of `process` take its versions. `Latest(parent)`
# stands for the latest version of the parent, so the computation becomes stale when the parent gets
# a later version. The item comes from no source item, so it is in no group of its parent.

"""
    assign!(workspace, x, computation) -> ComputationKey

Make `computation` the computation of the item with the id `x`, and return its key: a new
computation, or the one that the item has, stale when `computation` makes another call, so that
the item gets a new version when something needs it. The catalog keeps it in its selections.
"""
function assign!(workspace::Workspace, x::String, value::Computation)::ComputationKey
    catalog = workspace.catalog
    n = get!(catalog.ids, x)
    ## TODO: a computation among the arguments, which `evaluate` would keep until the workspace
    ## closes, and which the selections of the catalog cannot name.
    any(arg -> arg isa Computation, value.args) && error("A computation assigned to an item cannot take another computation")
    c = assigned(catalog, n)
    if c == NO_COMPUTATION
        any(version -> catalog.kind[version] != ASSIGNED, catalog.versions[n]) && error("The workspace has an item with the id \"$x\" already")
        c = alloc_computation!(workspace, ASSIGNED, n)
        catalog.depth[c], catalog.origin[c] = 0, n
        replace_outputs!(workspace, c, nothing)
    end
    before = get(catalog.computation, c, nothing)
    isequal(before, value) && return c
    before === nothing || follow_items!(catalog, c, before, false)
    catalog.computation[c] = value
    @atomic catalog.assigned = Base.PersistentDict(catalog.assigned, x => value)
    follow_items!(catalog, c, value, true)
    push!(catalog.written.selections, n)
    follow!(workspace, c)
    mark_stale!(workspace, c)
    return c
end

"""
    unassign!(workspace, x)

Remove the item with the id `x`, which a computation assigned to it gives, as a removed source item
leaves: with its computation, its values and the calls that take its versions.
"""
function unassign!(workspace::Workspace, x::AbstractString)::Nothing
    catalog = workspace.catalog
    n = catalog.ids[x]
    c = isnone(n) ? NO_COMPUTATION : assigned(catalog, n)
    c == NO_COMPUTATION && error("The workspace has no item with the id \"$x\" that a computation assigned to it gives")
    value = get(catalog.computation, c, nothing)
    value === nothing || follow_items!(catalog, c, value, false)
    push!(catalog.written.selections, n)
    delete_pipeline_tree!(workspace, c)
    return nothing
end

# The computation assigned to the item with the id key `x`, or `NO_COMPUTATION`, also for `NO_ID`.
function assigned(catalog::Catalog, x::IdKey)::ComputationKey
    isnone(x) && return NO_COMPUTATION
    for version in catalog.versions[x]
        catalog.kind[version] == ASSIGNED && catalog.target[version] == x && return version
    end
    return NO_COMPUTATION
end

# The computation `c`, assigned to an item, joins the followers of each item among the arguments of
# `value`, or with `on = false`, leaves them.
function follow_items!(catalog::Catalog, c::ComputationKey, value::Computation, on::Bool)::Nothing
    for arg in value.args
        arg isa Latest || continue
        n = get!(catalog.ids, arg.id)
        found = get!(Vector{ComputationKey}, catalog.followers, n)
        on ? (c in found || push!(found, c)) : filter!(!=(c), found)
        isempty(found) && delete!(catalog.followers, n)
    end
    return nothing
end

"""
    follow!(workspace, c)

Make the computation `c`, assigned to an item, read the latest version of each item among its
arguments that does not come from its own result, and become stale when one of them changed.
"""
function follow!(workspace::Workspace, c::ComputationKey)::Nothing
    catalog = workspace.catalog
    versions = ComputationKey[]
    for arg in catalog.computation[c].args
        arg isa Latest || continue
        version = latest(workspace, get!(catalog.ids, arg.id); skip=c)
        version == NO_COMPUTATION || version in versions || push!(versions, version)
    end
    edges = collect(input_edges(catalog, c))
    length(edges) == length(versions) && all(e -> catalog.edge_input[e] in versions, edges) && return nothing
    foreach(e -> remove_edge!(catalog, e), edges)
    foreach(version -> add_edge!(catalog, version, c), versions)
    mark_stale!(workspace, c)
    return nothing
end

# The value that the computation `c` takes for its argument `x`: for a `Latest`, the key of the value
# of the latest version of its item, `NO_ITEM` when that version has none.
function taken(workspace::Workspace, c::ComputationKey, x::Latest)::ItemKey
    n = workspace.catalog.ids[x.id]
    return isnone(n) ? NO_ITEM : find_value(workspace, latest(workspace, n; skip=c), n)
end
taken(::Workspace, ::ComputationKey, x) = x

# ## Values and their versions

"""
    set_outputs!(workspace, c, outs; same=false)

Make `outs` the values that the computation `c` of the pipeline gives, each an [`Out`](@ref) that a
worker described, and add, change or delete the calls that take them. With `same`, the result is
the last one, or `isequal` to it, and keeps its revision.
"""
function set_outputs!(workspace::Workspace, c::ComputationKey, outs::Vector{Out}; same::Bool=false)::Nothing
    catalog = workspace.catalog
    haskey(catalog.errors, c) && (catalog.errors = Base.delete(catalog.errors, c); push!(catalog.written.notes, c))
    set_state!(workspace, c, COMPUTED)
    same || (catalog.result[c] = catalog.revision[c])
    replace_outputs!(workspace, c, outs; follow=true)
    catalog.described[c] = description_revision(workspace, c)
    return nothing
end

"""
    clear_outputs!(workspace, c)

Clear the values of the computation `c` of the pipeline, for a computation that did not run yet or
failed, and update the calls and groups that depend on it.
"""
clear_outputs!(workspace::Workspace, c::ComputationKey)::Nothing = replace_outputs!(workspace, c, nothing; follow=true)

"""
    replace_outputs!(workspace, c, outs; follow=false)

Make `outs` the values of `c`. Each is a version of its id, unless it conflicts with the value of
another computation or is shared (see [`update_conflicts!`](@ref) and [`resolve!`](@ref)): a
computation that gives only ids in conflict counts as a computation without a result.

With `outs = nothing`, for a computation without a result, `c` is a version of the value whose
version it takes: for a read, the source item itself, with its id. A value that `c` gave before
keeps its key when `c` gives its id again, and its cells follow the new value; the stores forget
the values that `c` no longer gives with the same revision.

The other computations that give these ids follow, and so do the calls of their versions, in
[`propagate!`](@ref). With `follow`, the calls of the versions that `c` gives follow too, unless `c`
gives values of the same ids and types as before; and the group processes that take a source item
take each value that it gives now.
"""
function replace_outputs!(workspace::Workspace, c::ComputationKey, outs::Union{Nothing,Vector{Out}}; follow::Bool=false)::Nothing
    catalog = workspace.catalog
    before, ids = append!(empty!(catalog.old_values), values_of(catalog, c)), empty!(catalog.output_ids)
    ## The types of the values before, whose lists of `catalog.lmdb` `c` may leave (see `code_lists`).
    types = append!(empty!(catalog.old_types), (catalog.type_number[v] for v in before))
    same = catalog.outputs[c] >= 0 && outs !== nothing && length(before) == length(outs) &&
        all(((v, out),) -> catalog.ids[catalog.idkey[v]] == out.id && catalog.value_type[v] === typeof(out.value) &&
            catalog.value_eager[v] == out.eager, zip(before, outs))
    ## Each value that `c` gives again keeps its key, and joins the chain of the values of `c`
    ## again; the values still marked `ItemKey(-1)` leave.
    foreach(v -> catalog.next_value[v] = ItemKey(-1), before)
    catalog.first_value[c], last = NO_ITEM, NO_ITEM
    for out in something(outs, ())
        ## The ids that a worker describes are distinct.
        x = get!(catalog.ids, out.id)
        push!(ids, x)
        at = findfirst(v -> catalog.idkey[v] == x, before)
        v = at === nothing ? alloc_value!(workspace, c, x) : before[at]
        ## The worker wrote the value to its store under this revision (see `value_revision`).
        set_value_revision!(workspace, v, value_revision(out.id, catalog.result[c]))
        catalog.value_type[v] = typeof(out.value)
        catalog.type_number[v] = type_number!(workspace, typeof(out.value))
        catalog.value_members[v] = out.members
        catalog.value_groups[v] = out.groups
        catalog.value_eager[v] = out.eager
        set_parent!(workspace, v, isempty(out.parent) ? NO_ID : get!(catalog.ids, out.parent), out.parentindices)
        ## The row shares the list of names and types with every value that has the same ones.
        signature = set_signature!(catalog, v, out.metadata.types)
        row!(catalog, x, v, out.label, SavedMetadata(signature, out.metadata.values, out.metadata.bytes))
        push!(catalog.hashed, v.index)
        if at === nothing || catalog.value_hash[v] != out.hash
            at === nothing || count_root!(workspace, v, false)
            catalog.value_hash[v] = out.hash
            count_root!(workspace, v, true)
        end
        last == NO_ITEM ? (catalog.first_value[c] = v) : (catalog.next_value[last] = v)
        catalog.next_value[v], last = NO_ITEM, v
    end
    for v in before
        catalog.next_value[v] == ItemKey(-1) || continue
        push!(ids, catalog.idkey[v])
        free_value!(workspace, v)
    end
    catalog.target[c] in ids || push!(ids, catalog.target[c])
    catalog.outputs[c] = outs === nothing ? -1 : length(outs)
    ## Windows and scripts find the labels and the metadata of the values once their items point
    ## to them, which the calls below make.
    hand_rows!(workspace)
    ## `c` leaves the lists of the types that it gives no more, and joins those of the new ones.
    ## `catalog.written.coded` keeps each pair once, so a type that repeats needs no check.
    foreach(T -> any(v -> catalog.type_number[v] == T, values_of(catalog, c)) || push!(catalog.written.coded, ((DESCRIBE, T, Int32(0)), c)), types)
    foreach(v -> catalog.type_number[v] in types || push!(catalog.written.coded, ((DESCRIBE, catalog.type_number[v], Int32(0)), c)), values_of(catalog, c))
    ## The other computations that give these ids follow from the results now.
    foreach(x -> resolve!(workspace, x, c, follow), ids)
    update_conflicts!(workspace, c)
    follow_names!(workspace)
    given = versions_given!(workspace, c)
    foreach(x -> sync_versions!(workspace, c, x, given, follow, follow && !same), ids)
    ## A value that `c` shares with the computation that stands for it states its memberships when
    ## the shared value is the latest value of its id.
    for v in values_of(catalog, c)
        x = catalog.idkey[v]
        r = catalog.shared[x]
        r === nothing || is_root(catalog, v) && r.rep != c && restate_value!(workspace, v, r.shared_on && !root_conflict(catalog, x))
    end
    return nothing
end

"""
    resolve!(workspace, x, c, follow)

Make the other computations that give the id with the key `x` follow the results of `c`: the
computation that stands for a shared value of `x`, to which the calls of the last one move; the
conflicts of the computations that take no version of `x`, when they started or stopped to
conflict; and the conflicts of the versions of `x`. Its time is that of the versions of `x`, and
that of the computations that give `x` when their conflict starts or ends.
"""
function resolve!(workspace::Workspace, x::IdKey, c::ComputationKey, follow::Bool)::Nothing
    catalog = workspace.catalog
    ## Follow the conflicts and the versions of `other`, for each id that it gives.
    function sync_other!(other)
        (other == c || catalog.state[other] == REMOVED) && return
        update_conflicts!(workspace, other)
        given = versions_given!(workspace, other)
        foreach(v -> sync_versions!(workspace, other, catalog.idkey[v], given, follow, true), values_of(catalog, other))
        sync_versions!(workspace, other, catalog.target[other], given, follow, true)
    end
    ## An id that one computation at most gives without taking a version of it shares nothing.
    r = catalog.shared[x]
    if r !== nothing
        conflicted = root_conflict(catalog, x)
        if conflicted != r.conflicted
            r.conflicted = conflicted
            mark!(catalog.written.items, x)
            for v in collect(claims_of(catalog, x))
                is_root(catalog, v) || continue
                sync_other!(catalog.maker[v])
                restate_value!(workspace, v, !conflicted && r.shared_on && r.rep != catalog.maker[v])
            end
        end
        ## The computation that stands for the shared value: the one before, as long as it gives it.
        old = r.rep
        rep = conflicted ? NO_COMPUTATION : old != NO_COMPUTATION && find_raw(catalog, old, x) != NO_ITEM && catalog.target[old] != x ? old : first_root(catalog, x)
        if rep != old
            old != NO_COMPUTATION && rep != NO_COMPUTATION && move_calls!(workspace, old, rep, x)
            r.rep = rep
            mark!(catalog.written.items, x)
            old != NO_COMPUTATION && sync_other!(old)
            rep != NO_COMPUTATION && sync_other!(rep)
        end
        ## Back to one computation, which stands for the value.
        r.count <= 1 && !r.shared_on && (catalog.shared[x] = nothing; mark!(catalog.written.items, x))
    end
    ## The versions of `x` that no call replaced conflict. Most ids have no such other version, and
    ## the list is copied only when one may change.
    any(other -> catalog.target[other] == x && other != c, catalog.versions[x]) || return nothing
    for other in collect(catalog.versions[x])
        catalog.target[other] == x && other != c && update_conflicts!(workspace, other) && sync_other!(other)
    end
    return nothing
end

"""
    sync_versions!(workspace, c, x, given, follow, refresh)

Make `c` a version of the id with the key `x` when `x` is among `given`, the sorted ids of which
`c` gives a version, and else no version of it. The cells of `x` and the group processes that take
`x` follow. When `x` gets its first version or loses its last, the groups that hold it follow (in
[`propagate!`](@ref)); with `follow`, the group processes that take its source item take it too, or
no longer. With `refresh`, the calls of the version follow it (in `propagate!`).
"""
function sync_versions!(workspace::Workspace, c::ComputationKey, x::IdKey, given::Vector{IdKey}, follow::Bool, refresh::Bool)::Nothing
    catalog = workspace.catalog
    had = catalog.versions.latest[x] != NO_COMPUTATION
    gives = insorted(x, given)
    if gives != (c in catalog.versions[x])
        gives ? push!(catalog.versions, x, c, catalog.depth) : delete!(catalog.versions, x, c)
        push!(catalog.linked, x)
        ## The computations assigned to items that take the latest version of `x` follow it.
        isempty(catalog.followers) || foreach(f -> follow!(workspace, f), get(catalog.followers, x, ()))
    end
    if had != (catalog.versions.latest[x] != NO_COMPUTATION)
        origin = catalog.origin[c]
        push!(catalog.joins, x)
        follow && x != origin && !isempty(catalog.group_calls[origin]) &&
            foreach(group -> sync_group_call_member!(workspace, group, x, had ? -1 : 1), collect(catalog.group_calls[origin]))
    end
    sync_item_row!(workspace, x)
    ## The group processes that take this value take its latest version now.
    isempty(catalog.group_calls[x]) || foreach(group -> sync_group_call_member!(workspace, group, x), collect(catalog.group_calls[x]))
    refresh && push!(catalog.refreshes, (c, x))
    return nothing
end

# The items that have the id with the key `x`.
claims_of(catalog::Catalog, x::IdKey) = Chain(catalog.next_claim, catalog.claims[x])

# The keys of the values of the computation `c`, and the calls that take them.
values_of(catalog::Catalog, c::ComputationKey) = Chain(catalog.next_value, catalog.first_value[c])
calls_of(catalog::Catalog, c::ComputationKey) = Chain(catalog.next_call, catalog.first_call[c])

# Whether the computation that gave the value `v` takes no version of its id: a read, or a call
# whose value has a new id. Only such values are shared.
is_root(catalog::Catalog, v::ItemKey)::Bool = catalog.target[catalog.maker[v]] != catalog.idkey[v]

# Whether the computations that take no version of the id `x` give values that are not all equal,
# or whose hashes are not all known yet. One such value alone is in no conflict.
# Whether the value `w` has the hash that an earlier session gave (see `hashed`).
earlier_hash(catalog::Catalog, w::ItemKey)::Bool = catalog.value_hash[w] != 0 && !(w.index in catalog.hashed)

root_conflict(catalog::Catalog, x::IdKey)::Bool = (r = catalog.shared[x]; r !== nothing && r.count > 1 && r.count != r.matching)

# The first computation that gives `x` and takes no version of it, or `NO_COMPUTATION`.
function first_root(catalog::Catalog, x::IdKey)::ComputationKey
    for v in claims_of(catalog, x)
        is_root(catalog, v) && return catalog.maker[v]
    end
    return NO_COMPUTATION
end

"""
    count_root!(workspace, v, on)

Count the value `v` among the values of its id that come from computations that take no version of
it, by its hash, or with `on = false`, no longer. Most ids have one such value, which needs no
count: the counts start in `catalog.shared` when a second one arrives, as a [`SharedRoots`](@ref),
and [`resolve!`](@ref) ends them when one is left. A hash of 0 is not known yet: the worker hashes
only groups, and the values that a job describes again. So when a value without its hash meets
another, the computations of the values without one describe them again. A value with a hash of an
earlier session counts as equal to the values of that session with the same hash, and to the
first value of this session that meets them, until it is described again. Each step takes a
constant time, but the first count, a value that leaves while no other has its hash, a value of
this session that meets those of an earlier one, and a conflict take the time of the values of the
id.
"""
function count_root!(workspace::Workspace, v::ItemKey, on::Bool)::Nothing
    catalog = workspace.catalog
    x = catalog.idkey[v]
    (isnone(x) || !is_root(catalog, v)) && return nothing
    ## `r` is assigned once, so that the functions below that read it keep it unboxed.
    found = catalog.shared[x]
    if found === nothing
        on || return nothing
        ## The first other value of the id that no version of it takes, if any, starts the counts.
        other = NO_ITEM
        for w in claims_of(catalog, x)
            w != v && is_root(catalog, w) && (other = w; break)
        end
        other == NO_ITEM && return nothing
        found = catalog.shared[x] = SharedRoots(0, 0, 0, catalog.maker[other], false, false)
        add_root!(found, catalog.value_hash[other])
    end
    r = found
    mark!(catalog.written.items, x)
    h = catalog.value_hash[v]
    if on
        ## Values of an earlier session with the hash `r.hash` were equal in that session. When no
        ## value of this session has that hash, `v` takes their place, with its hash, and they are
        ## described again, which tells whether they equal `v`.
        if h != 0 && r.hash != 0 && h != r.hash && !any(w -> is_root(catalog, w) && !earlier_hash(catalog, w) &&
                catalog.value_hash[w] == r.hash, claims_of(catalog, x))
            for w in claims_of(catalog, x)
                (is_root(catalog, w) && earlier_hash(catalog, w) && catalog.value_hash[w] == r.hash) || continue
                catalog.value_hash[w] = h
                mark!(catalog.written.values, w)
                c = catalog.maker[w]
                catalog.described[c] == 0 || (catalog.described[c] = 0; mark_stale!(workspace, c))
            end
            r.hash = h
        end
        add_root!(r, h)
        ## Values without their hash in this session are described again, once, to get it.
        if root_conflict(catalog, x)
            for w in claims_of(catalog, x)
                c = catalog.maker[w]
                (is_root(catalog, w) && (catalog.value_hash[w] == 0 || earlier_hash(catalog, w)) && catalog.described[c] != 0) || continue
                catalog.described[c] = 0
                mark_stale!(workspace, c)
            end
        end
        return nothing
    end
    r.count -= Int32(1)
    h != 0 && h == r.hash && (r.matching -= Int32(1))
    if r.matching == 0
        r.hash = 0
        for w in claims_of(catalog, x)
            (w != v && is_root(catalog, w) && catalog.value_hash[w] != 0) || continue
            r.hash == 0 && (r.hash = catalog.value_hash[w])
            catalog.value_hash[w] == r.hash && (r.matching += Int32(1))
        end
    end
    return nothing
end

# One more value with the hash `h`, 0 when not known, among the counts `r`.
function add_root!(r, h::UInt64)::Nothing
    r.count += Int32(1)
    h == 0 && return nothing
    r.hash == 0 ? (r.hash = h; r.matching = 1) : h == r.hash && (r.matching += Int32(1))
    return nothing
end

"""
    move_calls!(workspace, old, new, x)

Move the calls that take the item with the id key `x` from the computation `old`, which no longer
stands for that shared value, to `new`, which gives an equal value. The calls keep their
computations, with the values that they gave, and take the value of `new`; they run again when
their revision changed.
"""
function move_calls!(workspace::Workspace, old::ComputationKey, new::ComputationKey, x::IdKey)::Nothing
    catalog = workspace.catalog
    for call in collect(calls_of(catalog, old))
        catalog.target[call] == x || continue
        unlink_call!(catalog, old, call)
        catalog.next_call[call], catalog.first_call[new] = catalog.first_call[new], call
        catalog.input[call], catalog.argument[call] = new, find_raw(catalog, new, x)
        foreach(e -> catalog.edge_input[e] == old && retarget_edge!(catalog, e, new), collect(input_edges(catalog, call)))
        ## The calls below it come from the source item of `new` now.
        pending = ComputationKey[call]
        while !isempty(pending)
            at = pop!(pending)
            catalog.origin[at] = catalog.origin[new]
            foreach(v -> push!(catalog.joins, catalog.idkey[v]), values_of(catalog, at))
            append!(pending, calls_of(catalog, at))
        end
        mark_stale!(workspace, call)
    end
    return nothing
end

# The call `call` leaves the calls of the computation `input`.
function unlink_call!(catalog::Catalog, input::ComputationKey, call::ComputationKey)::Nothing
    if catalog.first_call[input] == call
        catalog.first_call[input] = catalog.next_call[call]
    else
        before = catalog.first_call[input]
        while catalog.next_call[before] != call
            before = catalog.next_call[before]
        end
        catalog.next_call[before] = catalog.next_call[call]
    end
    catalog.next_call[call] = NO_COMPUTATION
    return nothing
end

# Before the computation `c` leaves, each shared value for which it stands passes, with its calls,
# to another computation that gives it.
function hand_over!(workspace::Workspace, c::ComputationKey)::Nothing
    catalog = workspace.catalog
    for v in values_of(catalog, c)
        x = catalog.idkey[v]
        r = catalog.shared[x]
        (r === nothing || r.rep != c) && continue
        other = NO_COMPUTATION
        for w in claims_of(catalog, x)
            catalog.maker[w] != c && is_root(catalog, w) && (other = catalog.maker[w]; break)
        end
        (other == NO_COMPUTATION || root_conflict(catalog, x)) && continue
        move_calls!(workspace, c, other, x)
        r.rep = other
        mark!(catalog.written.items, x)
        for at in (other, c)
            given = versions_given!(workspace, at)
            sync_versions!(workspace, at, x, given, true, true)
        end
    end
    return nothing
end

# A new item of `c` with the id key `x`, among the claims of its id.
function alloc_value!(workspace::Workspace, c::ComputationKey, x::IdKey)::ItemKey
    catalog = workspace.catalog
    v = isempty(catalog.free_values) ? ItemKey(catalog.values += Int32(1)) : pop!(catalog.free_values)
    catalog.idkey[v], catalog.maker[v] = x, c
    ## The one value of a computation given to `evaluate` has no id.
    isnone(x) && return v
    catalog.next_claim[v] = catalog.claims[x]
    catalog.claims[x] = v
    return v
end

# The value `v` leaves: its memberships, its claim and its result in its store. When it stood for a
# shared value, its calls pass to another computation that gives the value. A computation given to
# `evaluate` that takes it keeps its key until it leaves too.
function free_value!(workspace::Workspace, v::ItemKey)::Nothing
    catalog = workspace.catalog
    x = catalog.idkey[v]
    if !isnone(x)
        hand_over!(workspace, catalog.maker[v])
        restate_value!(workspace, v, false)
        catalog.stating[x] == v && (catalog.stating[x] = NO_ITEM)
        count_root!(workspace, v, false)
        if catalog.claims[x] == v
            catalog.claims[x] = catalog.next_claim[v]
        else
            at = catalog.claims[x]
            while catalog.next_claim[at] != v
                at = catalog.next_claim[at]
            end
            catalog.next_claim[at] = catalog.next_claim[v]
        end
    end
    set_parent!(workspace, v, NO_ID, NO_PARENTINDICES)
    set_signature!(catalog, v, NO_METADATA.types)
    forget!(workspace, catalog.value_type[v], catalog.value_revision[v])
    catalog.value_hash[v] = 0
    push!(catalog.hashed, v.index)
    for column in (catalog.maker, catalog.value_type, catalog.type_number, catalog.value_members, catalog.value_groups,
            catalog.value_eager, catalog.value_revision, catalog.next_value, catalog.next_claim)
        column[v] = column.default
    end
    ## TODO: a key that a computation given to `evaluate` takes stays taken until the workspace closes.
    catalog.uses[v] == 0 ? (catalog.idkey[v] = NO_ID; push!(catalog.free_values, v)) : (catalog.idkey[v] = x)
    return nothing
end

"""
    set_parent!(workspace, v, parent, indices)

Make the value `v` a part of the data of the item with the id key `parent`, at `indices`, or with
`parent = NO_ID`, a part of no item: `v` leaves the subitems of the item before, and joins those of
`parent`. The address of an item whose subitems or their `indices` change gets a new revision at the next publish, so that the windows that show it
highlight them again. The views that take the item keep their output, since its data is the same.
"""
function set_parent!(workspace::Workspace, v::ItemKey, parent::IdKey, indices::Vector{Vector{StepRange{Int,Int}}})::Nothing
    catalog = workspace.catalog
    before = catalog.value_parent[v]
    before == parent == NO_ID && return nothing
    before == parent && catalog.value_parentindices[v] == indices && return nothing
    ## Each change puts a new vector in the cell, which a window may be reading.
    if before != parent && !isnone(before)
        found = filter(!=(v), catalog.subitems[before])
        catalog.subitems[before] = isempty(found) ? NO_SUBITEMS : found
        push!(workspace.selected_parts, before)
    end
    before != parent && !isnone(parent) && (catalog.subitems[parent] = push!(copy(catalog.subitems[parent]), v))
    catalog.value_parent[v], catalog.value_parentindices[v] = parent, indices
    isnone(parent) || push!(workspace.selected_parts, parent)
    return nothing
end

# The value under the key `v` gets the revision `revision`; its store forgets the value of the
# revision before.
function set_value_revision!(workspace::Workspace, v::ItemKey, revision::UInt64)::Nothing
    catalog = workspace.catalog
    catalog.value_revision[v] == revision && return nothing
    catalog.value_revision[v] == 0 || forget!(workspace, catalog.value_type[v], catalog.value_revision[v])
    catalog.value_revision[v] = revision
    return nothing
end

"""
    value_revision(id, result)

The revision under which a store keeps the value with the id `id` of a result with the revision
`result`. The worker that runs the job writes the value under it, and the bookkeeper gives it to the
value (see [`run_job!`](@ref)).
"""
value_revision(id::AbstractString, result::UInt64)::UInt64 = hash(hash(id), result)

"""
    update_conflicts!(workspace, c) -> Bool

Make the conflicts of `c` follow the results of the computations that give its ids, with their
message in the errors of the workspace. A value of `c` conflicts when `c` takes no version of its
id and the values of the other computations that take none are not all equal, or when `c` gives a
version that no call replaced, and so does another computation. A value with a metadata name that
other values give with another type is an error too, but stays a version (see `name_conflict`).
Returns whether the conflicts changed.
"""
function update_conflicts!(workspace::Workspace, c::ComputationKey)::Bool
    catalog = workspace.catalog
    ## Without a conflict, which is the usual case, nothing is allocated.
    found, messages = nothing, nothing
    for v in values_of(catalog, c)
        x = catalog.idkey[v]
        message = if is_root(catalog, v) && root_conflict(catalog, x)
            other = first(catalog.maker[w] for w in claims_of(catalog, x) if is_root(catalog, w) && catalog.maker[w] != c)
            "the item \"$(catalog.ids[x])\" also comes from \"$(subject(workspace, other))\", with a value that is not isequal"
        elseif !is_root(catalog, v) && unreplaced(catalog, c, x) && any(other -> other != c && catalog.target[other] == x &&
                find_raw(catalog, other, x) != NO_ITEM && unreplaced(catalog, other, x), catalog.versions[x])
            "two calls of process give a version of \"$(catalog.ids[x])\" that no call replaced: change the id or the type of the result of one of them"
        end
        message === nothing || (found = push!(something(found, IdKey[]), x))
        message = something(message, name_conflict(catalog, v), Some(nothing))
        message === nothing || (messages = push!(something(messages, String[]), message))
    end
    changed = found === nothing ? haskey(catalog.conflicts, c) : get(catalog.conflicts, c, nothing) != found
    found === nothing ? delete!(catalog.conflicts, c) : (catalog.conflicts[c] = found)
    (changed || haskey(catalog.errors, c) || messages !== nothing) && push!(catalog.written.notes, c)
    ## A computation without a result keeps the message of its failure.
    if catalog.outputs[c] >= 0 && messages !== nothing
        catalog.errors = Base.PersistentDict(catalog.errors, c => subject(workspace, c) => failed_call(workspace, c) * "\n" * join(messages, "\n"))
    elseif catalog.outputs[c] >= 0 && haskey(catalog.errors, c)
        catalog.errors = Base.delete(catalog.errors, c)
    end
    return changed
end

# Whether no call replaced the version of `x` that `c` gives: no call of `c` gives `x`, or will.
function unreplaced(catalog::Catalog, c::ComputationKey, x::IdKey)::Bool
    for call in calls_of(catalog, c)
        catalog.target[call] == x && (catalog.outputs[call] < 0 || find_raw(catalog, call, x) != NO_ITEM) && return false
    end
    return true
end

# Whether the id key `x` is that of a source, whose read takes all its source items.
is_source(catalog::Catalog, x::IdKey)::Bool = !isnone(x) && catalog.owner[x] == x

# The type of what the read of the id key `x` takes, by which its code is listed: the type of its
# source item, or for a source, the vector of the ids of its source items.
read_type(catalog::Catalog, x::IdKey)::Type = is_source(catalog, x) ? Vector{String} : catalog.source_item_type[x]

# What the read of `x` takes, as a worker gets it (see `Reported`): its source item, or for the
# source, the vector of its source items.
function read_item(workspace::Workspace, x::IdKey)
    catalog = workspace.catalog
    is_source(catalog, x) || return Reported(workspace, x)
    return Reported[Reported(workspace, catalog.ids[y]) for y in catalog.source_ids[x]]
end

# the keys of the ids of which `c` gives a version: those of its values that are in no conflict
# and that it does not share with another computation that stands for them, or, for a computation
# without a result or with only values in conflict, the value whose version it takes; sorted, in a
# vector that the next call reuses.
function versions_given!(workspace::Workspace, c::ComputationKey)::Vector{IdKey}
    catalog = workspace.catalog
    given = empty!(catalog.given_ids)
    catalog.outputs[c] < 0 && return push!(given, catalog.target[c])
    conflicts = get(catalog.conflicts, c, ())
    for v in values_of(catalog, c)
        x = catalog.idkey[v]
        (x in conflicts || is_root(catalog, v) && catalog.shared[x] !== nothing && catalog.shared[x].rep != c) || push!(given, x)
    end
    isempty(given) && !isempty(conflicts) && push!(given, catalog.target[c])
    return sort!(given)
end

"""
    sync_item_row!(workspace, x)

Make the cells of the item with the id key `x` follow its versions: the key of its latest value that
has a result, its type and source item, and the label of an item without such a value. Its memberships follow too (in [`propagate!`](@ref)).
Windows and scripts see the item change at the next publish.
"""
function sync_item_row!(workspace::Workspace, x::IdKey)::Nothing
    catalog = workspace.catalog
    v = latest_value(workspace, x)
    version = catalog.versions.latest[x]
    ## `catalog.duckdb` keeps the row of one value of each item: an item that falls back to an
    ## older value, as when a `process` method goes away, has that value described again.
    v == NO_ITEM || catalog.row_value[x] == v || describe_again!(workspace, v)
    catalog.value[x] = v
    ## Before its read has a result, a source item, or the source, has the label that the source
    ## gives it, which `read!` gave a source item; an item with a value has the label of the value.
    v == NO_ITEM && catalog.source_item_type[x] === Nothing &&
        row!(catalog, x, NO_ITEM, is_source(catalog, x) ? opened_source(workspace, x).label : catalog.ids[x])
    type = v == NO_ITEM ? Any : catalog.value_type[v]
    ## The rows of the members of a group hold its kind (see `placement`).
    haskey(catalog.members, x) && group_kind(workspace, type) != group_kind(workspace, catalog.type[x]) &&
        append!(workspace.changed, catalog.members[x])
    catalog.type[x] = type
    source = version == NO_COMPUTATION ? NO_ID : catalog.origin[last(catalog.versions[x])]
    source == catalog.source[x] || (catalog.source[x] = source; push!(catalog.joins, x))
    push!(workspace.changed, x)
    push!(catalog.restates, x)
    return nothing
end

# Make the row of `catalog.duckdb` of the item `x`: the label and the metadata of its value `v`, or
# for `NO_ITEM` its label while it has no value (see `hand_rows!`).
function row!(catalog::Catalog, x::IdKey, v::ItemKey, text::AbstractString, metadata::SavedMetadata=NO_METADATA)::Nothing
    push!(catalog.value_rows, x => (v => (String(text) => column_metadata(catalog, metadata))))
    catalog.row_value[x] = v
    return nothing
end

# ## Metadata names with values of two types
#
# All the values under one metadata name have one type. When values of two types share a name,
# which value came first must not decide which one is right, so every value that has the name shows
# the error. The values stay versions, and the calls that take them run: if the error took them
# away, a value and one that a `process` gives from it could take turns removing each other.

# The number of the signature `signature`, a list of names and types sorted by name, which no one
# changes.
function signature_number!(catalog::Catalog, signature::Vector{Pair{Symbol,Type}})::Int32
    isempty(signature) && return Int32(0)
    n = get(catalog.signature_numbers, signature, Int32(0))
    n == 0 || return n
    push!(catalog.metadata_signatures, signature)
    push!(catalog.signature_counts, 0)
    return catalog.signature_numbers[last(catalog.metadata_signatures)] = Int32(length(catalog.metadata_signatures))
end

# Count `n` more values with the signature `s`. When the first value takes it, or the last leaves
# it, count it by name and type, and note each name whose conflict starts or ends.
function count_signature!(catalog::Catalog, s::Int32, n::Int)::Nothing
    s == 0 && return nothing
    taken = catalog.signature_counts[s] == 0
    taken == ((catalog.signature_counts[s] += n) == 0) && return nothing
    for (name, T) in catalog.metadata_signatures[s]
        types = get!(Dict{Type,Int}, catalog.name_types, name)
        before = length(types)
        (types[T] = get(types, T, 0) + (taken ? 1 : -1)) == 0 && delete!(types, T)
        (before > 1) == (length(types) > 1) || push!(catalog.changed_names, name)
        isempty(types) && delete!(catalog.name_types, name)
    end
    return nothing
end

# Give the value `v` the metadata names and types `signature`, sorted by name, and return the same
# list as `catalog.metadata_signatures` has it.
function set_signature!(catalog::Catalog, v::ItemKey, signature::Vector{Pair{Symbol,Type}})::Vector{Pair{Symbol,Type}}
    s, before = signature_number!(catalog, signature), catalog.value_signature[v]
    if s != before
        count_signature!(catalog, before, -1)
        count_signature!(catalog, s, 1)
        catalog.value_signature[v] = s
    end
    return s == 0 ? signature : catalog.metadata_signatures[s]
end

# The message of the conflict of the value `v` when one of its metadata names has values of
# another type too, or `nothing`.
function name_conflict(catalog::Catalog, v::ItemKey)::Union{Nothing,String}
    s = catalog.value_signature[v]
    s == 0 && return nothing
    signatures = catalog.metadata_signatures
    for (name, T) in signatures[s]
        types = catalog.name_types[name]
        length(types) > 1 || continue
        others = join((string(U) for U in keys(types) if U !== T), ", ")
        return "metadata type conflict: `$(name)` is a $(T) in item \"$(catalog.ids[catalog.idkey[v]])\" and a $(others) elsewhere"
    end
    return nothing
end

# The metadata of a row of `catalog.duckdb`: each name has the type of its column there, which its
# first value gives, or a value of a name with one type gives once the values of the type of the
# column are gone. A value of another type, of a name in conflict, is left out.
function column_metadata(catalog::Catalog, metadata::SavedMetadata)::SavedMetadata
    kept = nothing
    for (i, (name, T)) in enumerate(metadata.types)
        T === (U = get(catalog.column_types, name, nothing)) && continue
        if U === nothing || !(name in catalog.changed_names) && length(get(catalog.name_types, name, ())) == 1
            catalog.column_types[name] = T
        else
            kept === nothing && (kept = trues(length(metadata.types)))
            kept[i] = false
        end
    end
    return kept === nothing ? metadata : SavedMetadata(metadata.types[kept], metadata.values[kept], metadata.bytes)
end

# Make the errors of the computations whose values have a name whose conflict started or ended
# follow it. When a conflict ends with a type other than that of the column of the name, the column
# takes it, and the values of that type, whose rows left out the name, are described again. Finding
# them reads every value, which only such a change does.
function follow_names!(workspace::Workspace)::Nothing
    catalog = workspace.catalog
    isempty(catalog.changed_names) && return nothing
    names = collect(catalog.changed_names)
    empty!(catalog.changed_names)
    retyped = Pair{Symbol,Type}[]
    for name in names
        types = get(catalog.name_types, name, nothing)
        types === nothing || length(types) != 1 || (T = only(keys(types))) === get(catalog.column_types, name, nothing) ||
            push!(retyped, name => (catalog.column_types[name] = T))
    end
    has_name(s) = s != 0 && any(((name, _),) -> name in names, catalog.metadata_signatures[s])
    for v in eachkey(ItemKey, catalog.values)
        (isnone(catalog.idkey[v]) || !has_name(catalog.value_signature[v])) && continue
        update_conflicts!(workspace, catalog.maker[v])
        any(in(retyped), catalog.metadata_signatures[catalog.value_signature[v]]) && describe_again!(workspace, v)
    end
    return nothing
end

# Make the computation that gave the value `v` describe its values again, without running: its
# description revision then differs (see `build_job`).
function describe_again!(workspace::Workspace, v::ItemKey)::Nothing
    catalog = workspace.catalog
    c = catalog.maker[v]
    (c == NO_COMPUTATION || catalog.described[c] == 0) && return nothing
    catalog.described[c] = 0
    mark_stale!(workspace, c; downstream=false)
    return nothing
end

"""
    sync_downstream!(workspace, c, x)

Add, change or delete the calls of the version of the item with the id key `x` that `c` gives,
after its versions changed (see [`sync_process_calls!`](@ref)). When `x` is a group, the member
processes of its members take its latest version: this takes the time of the number of its members.
"""
function sync_downstream!(workspace::Workspace, c::ComputationKey, x::IdKey)::Nothing
    catalog = workspace.catalog
    sync_process_calls!(workspace, x, c)
    for m in collect(get(catalog.members, x, ()))
        x in catalog.groups[m] || continue
        foreach(version -> sync_member_call!(workspace, m, version, x), collect(catalog.versions[m]))
    end
    return nothing
end

# ## Memberships

"""
    restate!(workspace, x)

Make the memberships of the id with the key `x` follow its latest value that has a result: that
value states its memberships now, and the value that stated them before no longer does, unless it
is a value that the latest one shares. When the latest value is a shared value, every computation
that gives it states the memberships of its own value; this changes in the time of their number.
"""
function restate!(workspace::Workspace, x::IdKey)::Nothing
    catalog = workspace.catalog
    w = latest_value(workspace, x)
    r = catalog.shared[x]
    on = r !== nothing && w != NO_ITEM && r.rep == catalog.maker[w] && is_root(catalog, w)
    before = catalog.stating[x]
    before != NO_ITEM && before != w && restate_value!(workspace, before, on && is_root(catalog, before) && !root_conflict(catalog, x))
    w != NO_ITEM && restate_value!(workspace, w, true)
    ## Only a value that states memberships is kept, as most state none.
    stating = w != NO_ITEM && catalog.stated[w] !== nothing ? w : NO_ITEM
    if stating != before
        catalog.stating[x] = stating
        mark!(catalog.written.items, x)
    end
    if r !== nothing && on != r.shared_on
        r.shared_on = on
        mark!(catalog.written.items, x)
        for v in claims_of(catalog, x)
            v != w && is_root(catalog, v) && !root_conflict(catalog, x) && restate_value!(workspace, v, on)
        end
        r.count <= 1 && !r.shared_on && !r.conflicted && (catalog.shared[x] = nothing; mark!(catalog.written.items, x))
    end
    return nothing
end

"""
    restate_value!(workspace, v, on)

Count the memberships that the value `v` states (see [`statements`](@ref)), or with `on = false`,
no longer: only the memberships that changed since its last count change their counts. It takes the
time of the memberships of `v`.
"""
function restate_value!(workspace::Workspace, v::ItemKey, on::Bool)::Nothing
    catalog = workspace.catalog
    before = catalog.stated[v]
    after = on ? statements(workspace, v) : nothing
    before === nothing && after === nothing && return nothing
    before == after && return nothing
    ## Both lists are sorted: one walk finds the memberships of one and not the other.
    old, new = something(before, ()), something(after, ())
    i, j = 1, 1
    while i <= length(old) || j <= length(new)
        if j > length(new) || i <= length(old) && old[i] < new[j]
            count_membership!(workspace, old[i]..., -1); i += 1
        elseif i > length(old) || new[j] < old[i]
            count_membership!(workspace, new[j]..., 1); j += 1
        else
            i += 1; j += 1
        end
    end
    catalog.stated[v] = after
    mark!(catalog.written.values, v)
    return nothing
end

"""
    statements(workspace, v) -> Union{Nothing,Vector{Tuple{IdKey,IdKey}}}

The memberships that the value `v` of the id `x` states, sorted, as pairs of id keys: `(m, x)` for
each member `m` that its `members` gives, and `(x, g)` for each group `g` that its `groups` gives.
When `v` comes from a member process of `g`, or from a later call, the membership of `x` in `g` is
the one that the version taken by the first such member process states. `nothing` when it states
none. It takes the time of the memberships of `v` and of the calls of its chain of versions.
"""
function statements(workspace::Workspace, v::ItemKey)::Union{Nothing,Vector{Tuple{IdKey,IdKey}}}
    catalog = workspace.catalog
    x, listed, named = catalog.idkey[v], catalog.value_members[v], catalog.value_groups[v]
    ## Most values state nothing, and come from no member process: they allocate nothing.
    if (listed === nothing || isempty(listed)) && isempty(named)
        at = catalog.maker[v]
        while catalog.target[at] == x && catalog.kind[at] in (PROCESS, GROUP, MEMBER)
            catalog.kind[at] == MEMBER && break
            at = catalog.input[at]
        end
        (catalog.target[at] == x && catalog.kind[at] == MEMBER) || return nothing
    end
    found = Tuple{IdKey,IdKey}[(get!(catalog.ids, m), x) for m in something(listed, NO_IDS)]
    foreach(g -> push!(found, (x, get!(catalog.ids, g))), named)
    ## The member processes along the versions of `x`, back from `v`: for each group, the first
    ## one decides, from the groups of the version that it took.
    at = catalog.maker[v]
    while catalog.target[at] == x && catalog.kind[at] in (PROCESS, GROUP, MEMBER)
        if catalog.kind[at] == MEMBER
            group = catalog.group[at]
            filter!(!=((x, group)), found)
            taken = find_value(workspace, catalog.input[at], x)
            taken != NO_ITEM && catalog.ids[group] in catalog.value_groups[taken] && push!(found, (x, group))
        end
        at = catalog.input[at]
    end
    return isempty(found) ? nothing : unique!(sort!(found))
end

# How many values state that `m` is a member of the group `g`, when `g` is among the `parents` of
# `m`: 1, unless `memberships` holds a higher count.
function membership_count(catalog::Catalog, m::IdKey, g::IdKey)::Int32
    at = findfirst(((h, _),) -> h == g, catalog.memberships[m])
    return at === nothing ? Int32(1) : catalog.memberships[m][at][2]
end

"""
    count_membership!(workspace, m, g, change)

Add `change`, 1 or -1, to the count of the membership of `m` in the group `g`, both by their
id keys. A count of 1 is `g` among the `parents` of `m`, and only a higher count takes a place in
`memberships`. When the count leaves 0 or comes back to 0, `m` joins or leaves `g` (in
[`propagate!`](@ref), see [`join!`](@ref)).
"""
function count_membership!(workspace::Workspace, m::IdKey, g::IdKey, change::Int)::Nothing
    catalog = workspace.catalog
    before = g in catalog.parents[m] ? membership_count(catalog, m, g) : Int32(0)
    n = before + Int32(change)
    before == 0 && push!(catalog.parents, m, g)
    n == 0 && delete!(catalog.parents, m, g)
    if n > 1 || before > 1
        others = filter(((h, _),) -> h != g, catalog.memberships[m])
        catalog.memberships[m] = n > 1 ? push!(others, (g, n)) : others
    end
    (n == 0 || before == 0) && push!(catalog.moves, (m, g))
    return nothing
end

"""
    join!(workspace, m, g)

Make the membership of `m` in the group `g` follow its count, by their id keys: `m` joins `g` when
some value states it, and leaves it when none does. The trees and the group processes of `g`, and
of the groups above it, follow.
"""
function join!(workspace::Workspace, m::IdKey, g::IdKey)::Nothing
    catalog = workspace.catalog
    held = g in catalog.parents[m]
    held == (m in get(catalog.members, g, ())) && return nothing
    members = get!(Set{IdKey}, catalog.members, g)
    had = !isempty(members)
    held ? push!(members, m) : delete!(members, m)
    isempty(members) && delete!(catalog.members, g)
    push!(catalog.written.members, (g, m))
    set_group_membership!(workspace, m, g, holds(catalog, m, g))
    for version in catalog.versions[g]
        call = find_call(catalog, GROUP, g, version)
        call == NO_COMPUTATION || sync_group_call_member!(workspace, call, m, held ? 1 : -1)
    end
    ## So do the group processes of the groups above `g` that take the members of `g` in its place.
    for call in collect(catalog.group_calls[g])
        taken = catalog.group_members[call].versions[g]
        taken.edge == NO_EDGE && sync_group_call_member!(workspace, call, m, held ? 1 : -1)
    end
    ## A group that no call gives shows while it has members.
    had == haskey(catalog.members, g) || (sync_item_row!(workspace, g); push!(catalog.joins, g))
    return nothing
end

# Whether the value `v` is in the group `g`, by their id keys: `v` exists, as a value or as a group
# with members, and a value states the membership of `v` in `g`.
holds(catalog::Catalog, v::IdKey, g::IdKey)::Bool =
    (catalog.versions.latest[v] != NO_COMPUTATION || haskey(catalog.members, v)) && g in catalog.parents[v]

"""
    rejoin!(workspace, x)

Make the id with the key `x` a member of each group that holds it now, and of no other, after it
got its first version, lost its last, or changed its source item.
"""
function rejoin!(workspace::Workspace, x::IdKey)::Nothing
    catalog = workspace.catalog
    ## Joining changes only `groups[x]`, so the other lists need no copy.
    foreach(g -> set_group_membership!(workspace, x, g, holds(catalog, x, g)), catalog.parents[x])
    any(g -> !holds(catalog, x, g), catalog.groups[x]) &&
        foreach(g -> set_group_membership!(workspace, x, g, holds(catalog, x, g)), collect(catalog.groups[x]))
    return nothing
end

"""
    set_group_membership!(workspace, x, group, holds)

Make the value `x` a member of `group`, both by their id keys, with the member calls of its
versions, or with `holds = false` no longer one.
"""
function set_group_membership!(workspace::Workspace, x::IdKey, group::IdKey, holds::Bool)::Nothing
    catalog = workspace.catalog
    if holds != (group in catalog.groups[x])
        holds ? push!(catalog.groups, x, group) : delete!(catalog.groups, x, group)
        push!(workspace.changed, x)
        ## The nearest groups of the members of `x` can change too (see `placement`).
        append!(workspace.changed, get(catalog.members, x, ()))
        push!(catalog.linked, x)
        union!(catalog.linked, get(catalog.members, x, ()))
    end
    for version in collect(catalog.versions[x])
        holds ? sync_member_call!(workspace, x, version, group) : delete_pipeline_tree!(workspace, find_call(catalog, MEMBER, x, version, group))
    end
    return nothing
end
# The call of `kind` that takes the version of `x` that `c` gives, for the group `group`, or
# `NO_COMPUTATION`.
function find_call(catalog::Catalog, kind::UInt8, x::IdKey, c::ComputationKey, group::IdKey=NO_ID)::ComputationKey
    for call in calls_of(catalog, c)
        catalog.kind[call] == kind && catalog.target[call] == x && catalog.group[call] == group && return call
    end
    return NO_COMPUTATION
end

"""
    upsert_process_call!(workspace, kind, x, c, argument, group=NO_ID, group_value=NO_ITEM)

The call of `kind` that takes the value `argument`, the version of `x` that `c` gives: a new
computation, or the one that exists, stale when it takes another value now. A new call is a version
of `x` one deeper than `c`, without a result. A call runs without being asked when the value that it
takes is [`eager`](@ref).
"""
function upsert_process_call!(workspace::Workspace, kind::UInt8, x::IdKey, c::ComputationKey, argument::ItemKey, group::IdKey=NO_ID, group_value::ItemKey=NO_ITEM)::Nothing
    catalog = workspace.catalog
    found = find_call(catalog, kind, x, c, group)
    wanted = catalog.value_eager[argument] ? 0x01 : 0x00
    if found != NO_COMPUTATION
        catalog.want[found] == wanted || want!(catalog, found, wanted)
        ## A group process takes the members that its group has now, and a member process reads
        ## the computation of the group value that it takes: the edge of its inputs that is not
        ## the one to `c`.
        if kind == MEMBER
            skipped = false
            for e in input_edges(catalog, found)
                catalog.edge_input[e] == c && !skipped && (skipped = true; continue)
                catalog.edge_input[e] == catalog.maker[group_value] || retarget_edge!(catalog, e, catalog.maker[group_value])
            end
        end
        (catalog.argument[found], catalog.group_value[found]) == (argument, group_value) && return nothing
        catalog.argument[found], catalog.group_value[found] = argument, group_value
        mark_stale!(workspace, found)
        return nothing
    end
    found = alloc_computation!(workspace, kind, x, argument)
    catalog.input[found], catalog.group[found], catalog.group_value[found] = c, group, group_value
    catalog.depth[found], catalog.origin[found] = catalog.depth[c] + 1, catalog.origin[c]
    catalog.next_call[found], catalog.first_call[c] = catalog.first_call[c], found
    add_edge!(catalog, c, found)
    kind == MEMBER && add_edge!(catalog, catalog.maker[group_value], found)
    wanted == 0 || want!(catalog, found, wanted)
    kind == GROUP && set_group_call_members!(workspace, found, true)
    replace_outputs!(workspace, found, nothing)
    return nothing
end

"""
    delete_pipeline_tree!(workspace, c)

Delete a computation of the pipeline, with the calls that take its versions: its values leave the
workspace, and the stores forget them.
"""
function delete_pipeline_tree!(workspace::Workspace, c::ComputationKey)::Nothing
    c == NO_COMPUTATION && return nothing
    catalog = workspace.catalog
    ## Each step deletes a computation without calls: the first one found down the first calls.
    ## Before that, each computation on the way hands the shared values for which it stands, with
    ## their calls, to another computation that gives them.
    while true
        at = c
        hand_over!(workspace, at)
        while catalog.first_call[at] != NO_COMPUTATION
            at = catalog.first_call[at]
            hand_over!(workspace, at)
        end
        ## Without values, it is no version of any id, and in no conflict.
        replace_outputs!(workspace, at, Out[])
        haskey(catalog.group_members, at) && set_group_call_members!(workspace, at, false)
        ## The call leaves the calls of its input.
        catalog.input[at] == NO_COMPUTATION || unlink_call!(catalog, catalog.input[at], at)
        delete_computation!(workspace, at)
        at == c && return nothing
    end
end

"""
    sync_process_calls!(workspace, x, c)

Add, change or delete the calls of `process` for the version `v` of the item with the id key `x`,
that `c` gives: `process(project, v)`; `process(project, v, members)` when `v` is a group; and
`process(project, v, group)` for each group of `x`. Each call exists when a method of the project
takes the types of its arguments.
"""
function sync_process_calls!(workspace::Workspace, x::IdKey, c::ComputationKey)::Nothing
    catalog = workspace.catalog
    ## A computation that gives no version of `x`, such as one that shares its value with the
    ## computation that stands for it, has no calls for it.
    v = c in catalog.versions[x] ? find_value(workspace, c, x) : NO_ITEM
    found = catalog.process_methods[catalog.type_number[v]]
    found.alone ? upsert_process_call!(workspace, PROCESS, x, c, v) : delete_pipeline_tree!(workspace, find_call(catalog, PROCESS, x, c))
    found.member_type !== nothing && catalog.value_type[v] <: AbstractGroup ? upsert_process_call!(workspace, GROUP, x, c, v) :
        delete_pipeline_tree!(workspace, find_call(catalog, GROUP, x, c))
    foreach(group -> sync_member_call!(workspace, x, c, group), catalog.groups[x])
    return nothing
end

"""
    sync_member_call!(workspace, x, c, group)

Add, change or delete the member call `process(project, v, g)` of the version `v` of `x` that `c`
gives, where `g` is the latest version of `group` that does not come from the result of the call
(see [`latest`](@ref)). `x` and `group` are keys of ids. A version that a member call of `group`
gives has no member call of `group`: each would give a later version of the last one, as long as
the two are not `isequal`.
"""
function sync_member_call!(workspace::Workspace, x::IdKey, c::ComputationKey, group::IdKey)::Nothing
    catalog = workspace.catalog
    v = c in catalog.versions[x] ? find_value(workspace, c, x) : NO_ITEM
    found = catalog.process_methods[catalog.type_number[v]]
    existing = find_call(catalog, MEMBER, x, c, group)
    catalog.kind[c] == MEMBER && catalog.group[c] == group && return delete_pipeline_tree!(workspace, existing)
    ## Without a computation to delete and without a method of `process` that may take the value
    ## and a group, there is no call: the latest version of the group is not needed.
    existing == NO_COMPUTATION && !found.with_group && return nothing
    taken = find_value(workspace, latest(workspace, group; T=Any, skip=existing), group)
    takes(found, catalog.value_type[taken]) ? upsert_process_call!(workspace, MEMBER, x, c, v, group, taken) : delete_pipeline_tree!(workspace, existing)
    return nothing
end

"""
    latest(workspace, x; T=nothing, skip=NO_COMPUTATION) -> ComputationKey

The computation of the latest version of the item with the id key `x`. With `T`, the latest
computation that gave a value of type `T`; without, also a computation without a result. A version
that reads the computation `skip`, directly or through others, is left out: the call of `skip`
takes its other inputs this way, so that it never takes a version that comes from its own result.
`NO_COMPUTATION` when there is none.
"""
function latest(workspace::Workspace, x::IdKey; T=nothing, skip::ComputationKey=NO_COMPUTATION)::ComputationKey
    catalog = workspace.catalog
    for version in catalog.versions[x]
        if skip == NO_COMPUTATION || !reads(workspace, version, skip)
            T === nothing && return version
            v = find_value(workspace, version, x)
            v != NO_ITEM && catalog.value_type[v] <: T && return version
        end
    end
    return NO_COMPUTATION
end

# Whether `c` reads `other`, directly or through other computations. A computation that reads
# `other` is higher than it, so the walk leaves out the lower ones.
function reads(workspace::Workspace, c::ComputationKey, other::ComputationKey)::Bool
    catalog = workspace.catalog
    catalog.height[c] > catalog.height[other] || return c == other
    seen, next = Set{ComputationKey}(), ComputationKey[c]
    while !isempty(next)
        at = pop!(next)
        at == other && return true
        (catalog.height[at] > catalog.height[other] && !(at in seen)) || continue
        push!(seen, at)
        foreach(e -> push!(next, catalog.edge_input[e]), input_edges(catalog, at))
    end
    return false
end

# The key of the item with the id key `x` that `c` gave, or `NO_ITEM`, also when it conflicts with the
# value of another computation (see `replace_outputs!`).
function find_value(workspace::Workspace, c::ComputationKey, x::IdKey)::ItemKey
    catalog = workspace.catalog
    c == NO_COMPUTATION && return NO_ITEM
    haskey(catalog.conflicts, c) && x in catalog.conflicts[c] && return NO_ITEM
    return find_raw(catalog, c, x)
end

# The key of the item with the id key `x` that `c` gave, or `NO_ITEM`, whether it conflicts or not. The
# value is both among the values of `c` and among the values with the id, and either list can be
# long: a read can give many items, and the group of a device can come from the read of each of its
# files. So the walk takes a step in each list in turn, and ends with the shorter one. The value of
# a computation given to `evaluate` has no id, and is only among the values of `c`.
function find_raw(catalog::Catalog, c::ComputationKey, x::IdKey)::ItemKey
    c == NO_COMPUTATION && return NO_ITEM
    if isnone(x)
        for v in values_of(catalog, c)
            isnone(catalog.idkey[v]) && return v
        end
        return NO_ITEM
    end
    mine, claim = catalog.first_value[c], catalog.claims[x]
    while mine.index > 0 && claim.index > 0
        catalog.idkey[mine] == x && return mine
        catalog.maker[claim] == c && return claim
        mine, claim = catalog.next_value[mine], catalog.next_claim[claim]
    end
    return NO_ITEM
end

# The key of the latest version of the item with the id key `x` that has a result, or `NO_ITEM`.
latest_value(workspace::Workspace, x::IdKey)::ItemKey = find_value(workspace, latest(workspace, x; T=Any), x)

"""
    set_group_call_members!(workspace, c, on)

Make a group process take the values of the members of its group, of the type `T` of its member
values, or with `on = false`, take none, for a group process that leaves. It changes nothing when
the group process takes them already with the same `T`, and else takes the time of the number of
members. The members that join or leave the group later follow one by one (see [`join!`](@ref)).
"""
function set_group_call_members!(workspace::Workspace, c::ComputationKey, on::Bool)::Nothing
    catalog = workspace.catalog
    before = get(catalog.group_members, c, nothing)
    T = on ? catalog.process_methods[catalog.type_number[catalog.argument[c]]].member_type : nothing
    before !== nothing && before.T == T && return nothing
    ## Leave every value that it takes, also those that it took after it got its members.
    for (x, taken) in something(before, (; versions=Dict())).versions
        push!(catalog.written.taken, (c, x))
        delete!(catalog.group_calls, x, c)
        taken.edge == NO_EDGE || remove_edge!(catalog, taken.edge)
    end
    delete!(catalog.group_members, c)
    ## The pair with no item holds `T` and the revision (see `encode_taken`).
    push!(catalog.written.taken, (c, NO_ID))
    on || return nothing
    ## The revision sums a term for each value taken, so it does not depend on the order in which
    ## the members join.
    catalog.group_members[c] = GroupCallMembers(T, Dict(), UInt64(0))
    foreach(x -> sync_group_call_member!(workspace, c, x, 1), collect(get(catalog.members, catalog.target[c], ())))
    mark_stale!(workspace, c)
    return nothing
end

"""
    member_values(workspace, c) -> Vector{Pair{IdKey,ComputationKey}}

The id keys of the items that a group process takes, each with the computation of the version that
it takes, in the order of their ids: each member, and the members of a group that stands for its
members. It takes the time of the number of members and of sorting them, as the call that reads
these values does.
"""
function member_values(workspace::Workspace, c::ComputationKey)::Vector{Pair{IdKey,ComputationKey}}
    catalog = workspace.catalog
    versions, found, seen = catalog.group_members[c].versions, Pair{IdKey,ComputationKey}[], Set{IdKey}()
    function visit(x)
        (x in seen || !haskey(versions, x)) && return
        push!(seen, x)
        versions[x].edge == NO_EDGE ? foreach(visit, get(catalog.members, x, ())) : push!(found, x => catalog.edge_input[versions[x].edge])
    end
    foreach(visit, get(catalog.members, catalog.target[c], ()))
    return sort!(found; by=((x, _),) -> catalog.ids[x])
end

"""
    sync_group_call_member!(workspace, group, x, change=0)

Follow the item with the id key `x` among the values that the group process `group` takes, after
its versions changed, or after one more (`change` 1) or one fewer (`change` -1) of the ids above it
lead to it. The group process takes the latest version of the type `T` of its member values that
does not come from its own result (see [`latest`](@ref)), or a later version that did not run yet
but will: it has a priority or runs, or it failed, and the group fails with it. A member that has no
value yet stands for its read while that will run, and a group without such a version stands for
its members. The revision of the group process follows the revisions of what it takes;
when it changes, the group process is stale.
"""
function sync_group_call_member!(workspace::Workspace, group::ComputationKey, x::IdKey, change::Int=0)::Nothing
    catalog = workspace.catalog
    taken = catalog.group_members[group]
    push!(catalog.written.taken, (group, NO_ID))
    runs(other) = catalog.state[other] == ERRORED || will_run(catalog, other)
    ## A group without a version to take stands for its members.
    stands(found, count) = count > 0 && found == NO_COMPUTATION
    ## The ids that the change reaches next wait in `followed`, the first one last.
    followed = push!(catalog.followed, (x, Int32(change)))
    while !isempty(followed)
        x, delta = pop!(followed)
        before = get(taken.versions, x, (edge=NO_EDGE, term=UInt64(0), paths=Int32(0)))
        taken_before = before.edge == NO_EDGE ? NO_COMPUTATION : catalog.edge_input[before.edge]
        paths, after = before.paths + delta, NO_COMPUTATION
        read = catalog.read[x]
        if paths > 0
            for version in catalog.versions[x]
                if !reads(workspace, version, group)
                    v = find_value(workspace, version, x)
                    (v == NO_ITEM ? runs(version) : catalog.value_type[v] <: taken.T) && (after = version; break)
                end
            end
            ## A read that just gave its value counts as running until `settle!`.
            after == NO_COMPUTATION && read != NO_COMPUTATION && runs(read) && find_value(workspace, read, x) == NO_ITEM && (after = read)
        end
        ## The id, which stays the same in the next session, makes the revision.
        term = after == NO_COMPUTATION ? UInt64(0) : value_revision(catalog.ids[x], catalog.result[after])
        taken.revision += term - before.term
        ## The edge of the group process follows the version that it takes.
        edge = before.edge
        if after == NO_COMPUTATION
            edge == NO_EDGE || (remove_edge!(catalog, edge); edge = NO_EDGE)
        elseif edge == NO_EDGE
            edge = add_edge!(catalog, after, group; weak=true)
        elseif taken_before != after
            retarget_edge!(catalog, edge, after)
        end
        push!(catalog.written.taken, (group, x))
        if paths > 0
            taken.versions[x] = (edge, term, paths)
            before.paths > 0 || push!(catalog.group_calls, x, group)
        else
            delete!(taken.versions, x)
            delete!(catalog.group_calls, x, group)
        end
        term == before.term && after == taken_before || mark_stale!(workspace, group)
        ## The members of `x` come next, in their order.
        if stands(taken_before, before.paths) != stands(after, paths)
            foreach(m -> push!(followed, (m, stands(after, paths) ? 1 : -1)), get(catalog.members, x, ()))
        end
    end
    return nothing
end

"""
    ask_members!(workspace, group, p) -> Vector{ComputationKey}
    ask_members!(workspace, group)

Request each member value that the group process `group` takes once computed, and return the
computations requested: the latest version of the value that does not come from the result of
`group`, and the read of a source item when it is not current. The group process then waits
for these, and runs once with all its members. Without the priority `p`, the priority is that of the
request of `group`, and nothing happens if `group` has none or is done. `propagate!` calls it so for
each group process that a request reaches.
"""
function ask_members!(workspace::Workspace, group::ComputationKey)::Nothing
    catalog = workspace.catalog
    p = catalog.request[group]
    p == 0 || catalog.state[group] in (COMPUTED, ERRORED, REMOVED) || ask_members!(workspace, group, p)
    return nothing
end
function ask_members!(workspace::Workspace, group::ComputationKey, p::UInt8)::Vector{ComputationKey}
    catalog, requested = workspace.catalog, ComputationKey[]
    taken = get(catalog.group_members, group, nothing)
    taken === nothing && return requested
    for x in collect(keys(taken.versions))
        asked = false
        for version in catalog.versions[x]
            reads(workspace, version, group) && continue
            done(catalog, version) || (request!(catalog, version, p); push!(requested, version); asked = true)
            break
        end
        read = catalog.read[x]
        read != NO_COMPUTATION && !done(catalog, read) && (request!(catalog, read, p); push!(requested, read); asked = true)
        asked || continue
        ## The group process now takes the version that runs, and waits for it.
        sync_group_call_member!(workspace, group, x)
        edge = get(taken.versions, x, (edge=NO_EDGE,)).edge
        edge == NO_EDGE || mark_edge_pending!(catalog, edge)
    end
    return requested
end

"""
    member_type(f, types...) -> Union{Nothing,Type}

The type `T` of the member values that a method of the project for `f` takes after arguments of
`types`: the method that Julia calls for `f(::types..., ::Vector{T})`, whose last argument is an
`AbstractVector{T}`. `nothing` when no method of the project takes one.
"""
function member_type(f, types...)::Union{Nothing,Type}
    for method in methods(f, Tuple{types...,AbstractVector})
        vector = Base.unwrap_unionall(Base.unwrap_unionall(method.sig).parameters[end])
        element = vector isa DataType && !isempty(vector.parameters) ? vector.parameters[1] : Any
        T = element isa TypeVar ? element.ub : element
        T isa Type || continue
        called = try which(f, Tuple{types...,Vector{T}}) catch; nothing end
        called === method && return T
    end
    return nothing
end

# The number of the type `T` of a value, a new number for a type seen first, with what the methods
# of `process` say about it. The types are few, and a loop finds one faster than a hash of it.
function type_number!(workspace::Workspace, T::Type)::Int32
    catalog = workspace.catalog
    for (n, found) in enumerate(catalog.process_methods)
        found.T === T && return Int32(n)
    end
    push!(catalog.process_methods, ProcessMethods(workspace.project, T))
    return catalog.type_numbers[T] = Int32(length(catalog.process_methods))
end
