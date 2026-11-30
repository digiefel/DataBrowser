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
# A version without a result has the value `NO_RESULT`, of type [`NoResult`](@ref), which no method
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
# same group gave: each would give a later version of the other without end. To fix any of these,
# change the type or the id that one of the methods returns.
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
# A member that names a source item stands for the items that it gives that are in no group of
# their own: a folder that lists its files holds the items read from them, and the group of the
# source that lists every file holds the files not read yet, but not the items that a read puts in
# a device. A group that a source item gives shows only under its own groups.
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

# The number of versions after which the next call of an id fails, because its results keep
# changing.
# TODO: no call fails after `MAX_VERSIONS` versions yet.
const MAX_VERSIONS = 100

# ## Source items

# The first 8 bytes of the SHA-1 of `text`: unlike `hash`, the same in every session, so that the
# catalog can save it.
stable_hash(text::AbstractString)::UInt64 = reinterpret(UInt64, sha1(text)[1:8])[1]

"""
    upsert_source_item!(workspace, source_item)

Add the read of a source item that the source reports for the first time. A source item that has a
read already makes it stale when its *fingerprint*, the value that a source gives to tell whether a
source item changed, such as the modification time of a file, changed.
"""
function upsert_source_item!(workspace::Workspace, source_item::AbstractDataSourceItem)::Nothing
    engine = workspace.engine
    x = get!(engine.ids, id(source_item))
    at = stable_hash(repr(fingerprint(source_item)))
    push!(workspace.reported, x)
    engine.source_item[x] = source_item
    c = engine.read[x]
    if c == 0
        c = add_read!(workspace, x)
    elseif engine.fingerprint[x] != at
        mark_stale!(workspace, c)
    end
    engine.fingerprint[x] = at
    want!(engine, c, SOURCES_FIRST)
    ## Before its read has a result, a source item has the label that the source gives it.
    engine.versions.latest[x] == c && engine.value[x] == 0 && (engine.label[x] = label(source_item); push!(workspace.changed, x))
    return nothing
end

# A new read of the source item, or of the source, with the number `x`.
function add_read!(workspace::Workspace, x::Int32)::Int32
    engine = workspace.engine
    c = alloc_computation!(workspace, READ, x)
    engine.read[x], engine.depth[c], engine.origin[c] = c, 0, x
    replace_outputs!(workspace, c, nothing)
    return c
end

"""
    read_source!(workspace, ids)

Make the read of the whole source take the source items `ids`, in their order: it runs again when
they change.
"""
function read_source!(workspace::Workspace, ids::Vector{String})::Nothing
    engine = workspace.engine
    x = get!(engine.ids, id(workspace.source))
    ## The ids, which the catalog saves without their source items, are the fingerprint. The same
    ## ids are not written again, so that the catalog does not save them again.
    isequal(engine.source_item[x], ids) || (engine.source_item[x] = ids)
    engine.label[x] = label(workspace.source)
    at, engine.fingerprint[x] = engine.fingerprint[x], stable_hash(join(ids, '\n'))
    engine.read[x] == 0 ? add_read!(workspace, x) : at == engine.fingerprint[x] || mark_stale!(workspace, engine.read[x])
    ## It runs before the reads queued earlier, which the queue takes last in first out, so that
    ## the source items show under the group of the source as soon as they arrive.
    ## TODO: the group of the source made by the workspace, with the groups design, replaces this.
    delete!(engine.queue, engine.read[x])
    want!(engine, engine.read[x], SOURCES_FIRST)
    return nothing
end

"""
    remove_source_item!(workspace, source_item_id)

Remove a source item that the source no longer has, with its read: its values leave the workspace,
the groups and the selection.
"""
function remove_source_item!(workspace::Workspace, read_id::AbstractString)::Nothing
    engine = workspace.engine
    x = engine.ids[read_id]
    c = engine.read[x]
    (x == 0 || c == 0) && return nothing
    delete_pipeline_tree!(workspace, c)
    engine.read[x] = 0
    engine.source_item[x] = nothing
    filed!(workspace, x)
    ## The group processes that take it no longer take its read.
    foreach(group -> sync_group_call_member!(workspace, group, x), collect(engine.group_calls[x]))
    return nothing
end

"""
    apply!(workspace, changes::SourceChanges)

Apply one batch of changes that the source reported: the source items that were removed, and the
source items that are new or may have changed (the field `upserts`). After a complete batch, the
source items that the source did not report since the last complete batch leave. The read of the
whole source follows them.
"""
function apply!(workspace::Workspace, changes::SourceChanges)::Nothing
    engine = workspace.engine
    workspace.source_error = ""
    foreach(source -> remove_source_item!(workspace, source), changes.removals)
    foreach(source_item -> upsert_source_item!(workspace, source_item), changes.upserts)
    gone = String[]
    if changes.complete
        for x in 1:length(engine.ids)
            engine.read[x] != 0 && engine.source_item[x] isa Union{Type,AbstractDataSourceItem} && !(x in workspace.reported) &&
                push!(gone, engine.ids[x])
        end
        foreach(x -> remove_source_item!(workspace, x), gone)
        empty!(workspace.reported)
        workspace.listed = true
    end
    ## TODO(scale): the read of the source runs again over every source item for each batch of
    ## changes, so each added file costs the time of all of them; this needs an incremental design.
    x = engine.ids[id(workspace.source)]
    ids = x == 0 ? String[] : something(engine.source_item[x], String[])
    read_source!(workspace, union(setdiff(ids, changes.removals, gone), String[id(x) for x in changes.upserts]))
    return nothing
end

# ## Items assigned to computations
#
# `workspace[id] = view(item, indices...)` assigns a computation to the item `id`,
# `Computation(SubItem, id, Latest(parent), indices)`: the computation gives the item, as the read of
# a source item gives its items, and the calls of `process` take its versions. `Latest(parent)`
# stands for the latest version of the parent, so the computation becomes stale when the parent gets
# a later version. The item comes from no source item, so it is in no group of its parent.

"""
    assign!(workspace, x, computation) -> Int32

Make `computation` the computation of the item with the id `x`, and return its key: a new
computation, or the one that the item has, stale when `computation` makes another call, so that
the item gets a new version when something needs it. The catalog keeps it in its selections.
"""
function assign!(workspace::Workspace, x::String, value::Computation)::Int32
    engine = workspace.engine
    n = get!(engine.ids, x)
    ## TODO: a computation among the arguments, which `evaluate` would keep until the workspace
    ## closes, and which the selections of the catalog cannot name.
    any(arg -> arg isa Computation, value.args) && error("A computation assigned to an item cannot take another computation")
    c = assigned(engine, n)
    if c == 0
        any(version -> engine.kind[version] != ASSIGNED, engine.versions[n]) && error("The workspace has an item with the id \"$x\" already")
        c = alloc_computation!(workspace, ASSIGNED, n)
        engine.depth[c], engine.origin[c] = 0, n
        replace_outputs!(workspace, c, nothing)
    end
    before = get(engine.computation, c, nothing)
    isequal(before, value) && return c
    before === nothing || follow_items!(engine, c, before, false)
    engine.computation[c] = value
    follow_items!(engine, c, value, true)
    push!(engine.written.selections, n)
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
    engine = workspace.engine
    n = engine.ids[x]
    c = n == 0 ? Int32(0) : assigned(engine, n)
    c == 0 && error("The workspace has no item with the id \"$x\" that a computation assigned to it gives")
    value = get(engine.computation, c, nothing)
    value === nothing || follow_items!(engine, c, value, false)
    push!(engine.written.selections, n)
    delete_pipeline_tree!(workspace, c)
    return nothing
end

# The computation assigned to the item with the number `x`, or 0, also for `x = 0`.
function assigned(engine::Engine, x::Integer)::Int32
    x == 0 && return Int32(0)
    for version in engine.versions[x]
        engine.kind[version] == ASSIGNED && engine.target[version] == x && return version
    end
    return Int32(0)
end

# The computation `c`, assigned to an item, joins the followers of each item among the arguments of
# `value`, or with `on = false`, leaves them.
function follow_items!(engine::Engine, c::Int32, value::Computation, on::Bool)::Nothing
    for arg in value.args
        arg isa Latest || continue
        n = get!(engine.ids, arg.id)
        found = get!(Vector{Int32}, engine.followers, n)
        on ? (c in found || push!(found, c)) : filter!(!=(c), found)
        isempty(found) && delete!(engine.followers, n)
    end
    return nothing
end

"""
    follow!(workspace, c)

Make the computation `c`, assigned to an item, read the latest version of each item among its
arguments that does not come from its own result, and become stale when one of them changed.
"""
function follow!(workspace::Workspace, c::Integer)::Nothing
    engine = workspace.engine
    versions = Int32[]
    for arg in engine.computation[c].args
        arg isa Latest || continue
        version = latest(workspace, get!(engine.ids, arg.id); skip=c)
        version == 0 || version in versions || push!(versions, version)
    end
    edges = collect(input_edges(engine, c))
    length(edges) == length(versions) && all(e -> engine.edge_input[e] in versions, edges) && return nothing
    foreach(e -> remove_edge!(engine, e), edges)
    foreach(version -> add_edge!(engine, version, c), versions)
    mark_stale!(workspace, c)
    return nothing
end

# The value that the computation `c` takes for its argument `x`: for a `Latest`, the key of the value
# of the latest version of its item, `NO_RESULT` when that version has none.
function taken(workspace::Workspace, c::Integer, x::Latest)::ItemKey
    n = workspace.engine.ids[x.id]
    return n == 0 ? NO_RESULT : ItemKey(find_value(workspace, latest(workspace, n; skip=c), n))
end
taken(::Workspace, ::Integer, x) = x

"""
    values(workspace, source_item) -> Vector{Int32}

The numbers of the values of a source item, by its number: the values that reading it gives, and
the new values that the calls of `process` give from them, at any depth. Until its read has a
result, the source item is a value of its own.
"""
function Base.values(workspace::Workspace, x::Int32)::Vector{Int32}
    engine = workspace.engine
    read = engine.read[x]
    found = Int32[]
    read == 0 && return found
    engine.outputs[read] < 0 && engine.versions.latest[x] != 0 && push!(found, x)
    ## `found` grows while the loop walks it, so the loop reaches the new values too.
    pending = Int32[read]
    while !isempty(pending)
        c = pop!(pending)
        foreach(v -> engine.number[v] in found || push!(found, engine.number[v]), values_of(engine, c))
        append!(pending, calls_of(engine, c))
    end
    return found
end

# ## Values and their versions

"""
    set_outputs!(workspace, c, outs; same=false)

Make `outs` the values that the computation `c` of the pipeline gives, each an [`Out`](@ref) that a
worker described, and add, change or delete the calls that take them. With `same`, the result is
the last one, or `isequal` to it, and keeps its revision.
"""
function set_outputs!(workspace::Workspace, c::Integer, outs::Vector{Out}; same::Bool=false)::Nothing
    engine = workspace.engine
    haskey(engine.errors, c) && (engine.errors = Base.delete(engine.errors, c); mark!(engine.written.computations, c))
    set_state!(workspace, c, COMPUTED)
    same || (engine.result[c] = engine.revision[c])
    replace_outputs!(workspace, c, outs; follow=true)
    engine.described[c] = description_revision(workspace, c)
    ## A value that no store keeps and no call waits for leaves the memory at once.
    foreach(v -> release_held!(workspace, v), values_of(engine, c))
    return nothing
end

"""
    clear_outputs!(workspace, c)

Clear the values of the computation `c` of the pipeline, for a computation that did not run yet or
failed, and update the calls and groups that depend on it.
"""
clear_outputs!(workspace::Workspace, c::Integer)::Nothing = replace_outputs!(workspace, c, nothing; follow=true)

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
function replace_outputs!(workspace::Workspace, c::Integer, outs::Union{Nothing,Vector{Out}}; follow::Bool=false)::Nothing
    engine = workspace.engine
    before, ids = append!(empty!(engine.old_values), values_of(engine, c)), empty!(engine.output_ids)
    same = engine.outputs[c] >= 0 && outs !== nothing && length(before) == length(outs) &&
        all(((v, out),) -> engine.ids[engine.number[v]] == out.id && engine.value_type[v] === typeof(out.value) &&
            engine.value_eager[v] == out.eager, zip(before, outs))
    ## Each value that `c` gives again keeps its key, and joins the chain of the values of `c`
    ## again; the values still marked -1 leave.
    foreach(v -> engine.next_value[v] = -1, before)
    engine.first_value[c], last = 0, Int32(0)
    for out in something(outs, ())
        ## The ids that a worker describes are distinct.
        x = get!(engine.ids, out.id)
        push!(ids, x)
        at = findfirst(v -> engine.number[v] == x, before)
        v = at === nothing ? alloc_value!(workspace, c, x) : before[at]
        revision = hash(hash(out.id), engine.result[c])
        ## A value equal to a shared value that another computation stands for goes to no store:
        ## the store keeps the value of that computation, and a call computes this one again if `c`
        ## comes to stand for it. A hash of 0 is not known yet, and one of an earlier session
        ## compares only with the hashes of that session.
        r = out.hash == 0 || engine.target[c] == x ? nothing : get(engine.shared, x, nothing)
        w = r === nothing || r.rep == 0 || r.rep == c ? Int32(0) : find_raw(engine, r.rep, x)
        duplicate = w != 0 && !(w in engine.earlier_hash) && get(engine.value_hash, w, UInt64(0)) == out.hash
        ## A value whose members changed keeps its revision, since `isequal` leaves members out,
        ## but the store gets the new value.
        (revision == engine.value_revision[v] && isequal(engine.value_members[v], out.members) && engine.value_groups[v] == out.groups) ||
            hold_value!(workspace, c, v, out.value, revision; store=!duplicate)
        engine.value_type[v] = typeof(out.value)
        engine.type_number[v] = type_number!(workspace, typeof(out.value))
        engine.value_label[v] = out.label
        engine.value_members[v] = out.members
        engine.value_groups[v] = out.groups
        engine.value_eager[v] = out.eager
        set_parent!(workspace, v, isempty(out.parent) ? Int32(0) : get!(engine.ids, out.parent), out.parentindices)
        engine.metadata[ItemKey(v)] = out.metadata
        delete!(engine.earlier_hash, v)
        if at === nothing || get(engine.value_hash, v, UInt64(0)) != out.hash
            at === nothing || count_root!(workspace, v, false)
            out.hash == 0 ? delete!(engine.value_hash, v) : (engine.value_hash[v] = out.hash)
            count_root!(workspace, v, true)
        end
        last == 0 ? (engine.first_value[c] = v) : (engine.next_value[last] = v)
        engine.next_value[v], last = 0, v
    end
    for v in before
        engine.next_value[v] == -1 || continue
        push!(ids, engine.number[v])
        free_value!(workspace, v)
    end
    engine.target[c] in ids || push!(ids, engine.target[c])
    engine.outputs[c] = outs === nothing ? -1 : length(outs)
    ## The other computations that give these ids follow from the results now.
    foreach(x -> resolve!(workspace, x, c, follow), ids)
    update_conflicts!(workspace, c)
    given = versions_given!(workspace, c)
    foreach(x -> sync_versions!(workspace, c, x, given, follow, follow && !same), ids)
    ## A value that `c` shares with the computation that stands for it states its memberships when
    ## the shared value is the latest value of its id.
    for v in values_of(engine, c)
        x = engine.number[v]
        r = get(engine.shared, x, nothing)
        r === nothing || is_root(engine, v) && r.rep != c && restate_value!(workspace, v, r.shared_on && !root_conflict(engine, x))
    end
    return nothing
end

"""
    resolve!(workspace, x, c, follow)

Make the other computations that give the id with the number `x` follow the results of `c`: the
computation that stands for a shared value of `x`, to which the calls of the last one move; the
conflicts of the computations that take no version of `x`, when they started or stopped to
conflict; and the conflicts of the versions of `x`. Its time is that of the versions of `x`, and
that of the computations that give `x` when their conflict starts or ends.
"""
function resolve!(workspace::Workspace, x::Int32, c::Integer, follow::Bool)::Nothing
    engine = workspace.engine
    ## Follow the conflicts and the versions of `other`, for each id that it gives.
    function sync_other!(other)
        (other == c || engine.state[other] == REMOVED) && return
        update_conflicts!(workspace, other)
        given = versions_given!(workspace, other)
        foreach(v -> sync_versions!(workspace, other, engine.number[v], given, follow, true), values_of(engine, other))
        sync_versions!(workspace, other, engine.target[other], given, follow, true)
    end
    ## An id that one computation at most gives without taking a version of it shares nothing.
    r = get(engine.shared, x, nothing)
    if r !== nothing
        conflicted = root_conflict(engine, x)
        if conflicted != r.conflicted
            r.conflicted = conflicted
            mark!(engine.written.items, x)
            for v in collect(claims_of(engine, x))
                is_root(engine, v) || continue
                sync_other!(engine.maker[v])
                restate_value!(workspace, v, !conflicted && r.shared_on && r.rep != engine.maker[v])
            end
        end
        ## The computation that stands for the shared value: the one before, as long as it gives it.
        old = r.rep
        rep = conflicted ? Int32(0) : old != 0 && find_raw(engine, old, x) != 0 && engine.target[old] != x ? old : first_root(engine, x)
        if rep != old
            old != 0 && rep != 0 && move_calls!(workspace, old, rep, x)
            r.rep = rep
            mark!(engine.written.items, x)
            old != 0 && sync_other!(old)
            rep != 0 && sync_other!(rep)
        end
        ## Back to one computation, which stands for the value.
        r.count <= 1 && !r.shared_on && (delete!(engine.shared, x); mark!(engine.written.items, x))
    end
    ## The versions of `x` that no call replaced conflict. Most ids have no such other version, and
    ## the list is copied only when one may change.
    any(other -> engine.target[other] == x && other != c, engine.versions[x]) || return nothing
    for other in collect(engine.versions[x])
        engine.target[other] == x && other != c && update_conflicts!(workspace, other) && sync_other!(other)
    end
    return nothing
end

"""
    sync_versions!(workspace, c, x, given, follow, refresh)

Make `c` a version of the id with the number `x` when `x` is among `given`, the sorted ids of which
`c` gives a version, and else no version of it. The cells of `x` and the group processes that take
`x` follow. When `x` gets its first version or loses its last, the groups that hold it follow (in
[`propagate!`](@ref)); with `follow`, the group processes that take its source item take it too, or
no longer. With `refresh`, the calls of the version follow it (in `propagate!`).
"""
function sync_versions!(workspace::Workspace, c::Integer, x::Int32, given::Vector{Int32}, follow::Bool, refresh::Bool)::Nothing
    engine = workspace.engine
    had = engine.versions.latest[x] != 0
    gives = insorted(x, given)
    if gives != (c in engine.versions[x])
        gives ? push!(engine.versions, x, c, engine.depth) : delete!(engine.versions, x, c)
        ## The computations assigned to items that take the latest version of `x` follow it.
        isempty(engine.followers) || foreach(f -> follow!(workspace, f), get(engine.followers, x, ()))
    end
    if had != (engine.versions.latest[x] != 0)
        origin = engine.origin[c]
        push!(engine.joins, x)
        follow && x != origin && !isempty(engine.group_calls[origin]) &&
            foreach(group -> sync_group_call_member!(workspace, group, x, had ? -1 : 1), collect(engine.group_calls[origin]))
    end
    sync_item_row!(workspace, x)
    ## The group processes that take this value take its latest version now.
    isempty(engine.group_calls[x]) || foreach(group -> sync_group_call_member!(workspace, group, x), collect(engine.group_calls[x]))
    refresh && push!(engine.refreshes, (Int32(c), x))
    return nothing
end

# The computations whose values have the id with the number `x`, and these values.
claimers(engine::Engine, x::Integer) = (engine.maker[v] for v in Chain(engine.next_claim, engine.claims[x]))
claims_of(engine::Engine, x::Integer) = Chain(engine.next_claim, engine.claims[x])

# The keys of the values of the computation `c`, and the calls that take them.
values_of(engine::Engine, c::Integer) = Chain(engine.next_value, engine.first_value[c])
calls_of(engine::Engine, c::Integer) = Chain(engine.next_call, engine.first_call[c])

# Whether the computation that gave the value `v` takes no version of its id: a read, or a call
# whose value has a new id. Only such values are shared.
is_root(engine::Engine, v::Integer)::Bool = engine.target[engine.maker[v]] != engine.number[v]

# Whether the computations that take no version of the id `x` give values that are not all equal,
# or whose hashes are not all known yet. One such value alone is in no conflict.
root_conflict(engine::Engine, x::Integer)::Bool = (r = get(engine.shared, x, nothing); r !== nothing && r.count > 1 && r.count != r.matching)

# The first computation that gives `x` and takes no version of it, or 0.
function first_root(engine::Engine, x::Integer)::Int32
    for v in claims_of(engine, x)
        is_root(engine, v) && return engine.maker[v]
    end
    return Int32(0)
end

"""
    count_root!(workspace, v, on)

Count the value `v` among the values of its id that come from computations that take no version of
it, by its hash, or with `on = false`, no longer. Most ids have one such value, which needs no
count: the counts start in `engine.shared` when a second one arrives, as a [`SharedRoots`](@ref),
and [`resolve!`](@ref) ends them when one is left. A hash of 0 is not known yet: the worker hashes
only groups, and the values that a job describes again. So when a value without its hash meets
another, the computations of the values without one describe them again. A value with a hash of an
earlier session counts as equal to the values of that session with the same hash, and to the
first value of this session that meets them, until it is described again. Each step takes a
constant time, but the first count, a value that leaves while no other has its hash, a value of
this session that meets those of an earlier one, and a conflict take the time of the values of the
id.
"""
function count_root!(workspace::Workspace, v::Int32, on::Bool)::Nothing
    engine = workspace.engine
    x = engine.number[v]
    (x == 0 || !is_root(engine, v)) && return nothing
    r = get(engine.shared, x, nothing)
    if r === nothing
        on || return nothing
        ## The first other value of the id that no version of it takes, if any, starts the counts.
        other = Int32(0)
        for w in claims_of(engine, x)
            w != v && is_root(engine, w) && (other = w; break)
        end
        other == 0 && return nothing
        r = engine.shared[x] = SharedRoots(0, 0, 0, engine.maker[other], false, false)
        add_root!(r, get(engine.value_hash, other, UInt64(0)))
    end
    mark!(engine.written.items, x)
    h = get(engine.value_hash, v, UInt64(0))
    if on
        ## Values of an earlier session with the hash `r.hash` were equal in that session. When no
        ## value of this session has that hash, `v` takes their place, with its hash, and they are
        ## described again, which tells whether they equal `v`.
        if h != 0 && r.hash != 0 && h != r.hash && !any(w -> is_root(engine, w) && !(w in engine.earlier_hash) &&
                get(engine.value_hash, w, UInt64(0)) == r.hash, claims_of(engine, x))
            for w in claims_of(engine, x)
                (is_root(engine, w) && w in engine.earlier_hash && get(engine.value_hash, w, UInt64(0)) == r.hash) || continue
                engine.value_hash[w] = h
                mark!(engine.written.values, w)
                c = engine.maker[w]
                engine.described[c] == 0 || (engine.described[c] = 0; mark_stale!(workspace, c))
            end
            r.hash = h
        end
        add_root!(r, h)
        ## Values without their hash in this session are described again, once, to get it.
        if root_conflict(engine, x)
            for w in claims_of(engine, x)
                c = engine.maker[w]
                (is_root(engine, w) && (!haskey(engine.value_hash, w) || w in engine.earlier_hash) && engine.described[c] != 0) || continue
                engine.described[c] = 0
                mark_stale!(workspace, c)
            end
        end
        return nothing
    end
    r.count -= Int32(1)
    h != 0 && h == r.hash && (r.matching -= Int32(1))
    if r.matching == 0
        r.hash = 0
        for w in claims_of(engine, x)
            (w != v && is_root(engine, w) && haskey(engine.value_hash, w)) || continue
            r.hash == 0 && (r.hash = engine.value_hash[w])
            engine.value_hash[w] == r.hash && (r.matching += Int32(1))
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

Move the calls that take the value with the number `x` from the computation `old`, which no longer
stands for that shared value, to `new`, which gives an equal value. The calls keep their
computations, with the values that they gave, and take the value of `new`; they run again when
their revision changed.
"""
function move_calls!(workspace::Workspace, old::Integer, new::Integer, x::Int32)::Nothing
    engine = workspace.engine
    for call in collect(calls_of(engine, old))
        engine.target[call] == x || continue
        unlink_call!(engine, old, call)
        engine.next_call[call], engine.first_call[new] = engine.first_call[new], call
        engine.input[call], engine.argument[call] = new, find_raw(engine, new, x)
        foreach(e -> engine.edge_input[e] == old && retarget_edge!(engine, e, new), collect(input_edges(engine, call)))
        ## The calls below it come from the source item of `new` now.
        pending = Int32[call]
        while !isempty(pending)
            at = pop!(pending)
            engine.origin[at] = engine.origin[new]
            foreach(v -> push!(engine.joins, engine.number[v]), values_of(engine, at))
            append!(pending, calls_of(engine, at))
        end
        mark_stale!(workspace, call)
    end
    return nothing
end

# The call `call` leaves the calls of the computation `input`.
function unlink_call!(engine::Engine, input::Integer, call::Integer)::Nothing
    if engine.first_call[input] == call
        engine.first_call[input] = engine.next_call[call]
    else
        before = engine.first_call[input]
        while engine.next_call[before] != call
            before = engine.next_call[before]
        end
        engine.next_call[before] = engine.next_call[call]
    end
    engine.next_call[call] = 0
    return nothing
end

# Before the computation `c` leaves, each shared value for which it stands passes, with its calls,
# to another computation that gives it.
function hand_over!(workspace::Workspace, c::Integer)::Nothing
    engine = workspace.engine
    for v in values_of(engine, c)
        x = engine.number[v]
        r = get(engine.shared, x, nothing)
        (r === nothing || r.rep != c) && continue
        other = Int32(0)
        for w in claims_of(engine, x)
            engine.maker[w] != c && is_root(engine, w) && (other = engine.maker[w]; break)
        end
        (other == 0 || root_conflict(engine, x)) && continue
        move_calls!(workspace, c, other, x)
        r.rep = other
        mark!(engine.written.items, x)
        for at in (other, c)
            given = versions_given!(workspace, at)
            sync_versions!(workspace, at, x, given, true, true)
        end
    end
    return nothing
end

# A new value of `c` with the number `x`, among the claims of its id.
function alloc_value!(workspace::Workspace, c::Integer, x::Int32)::Int32
    engine = workspace.engine
    v = isempty(engine.free_values) ? (engine.values += Int32(1)) : pop!(engine.free_values)
    engine.number[v], engine.maker[v] = x, c
    ## The one value of a computation given to `evaluate` has no id.
    x == 0 && return v
    engine.next_claim[v] = engine.claims[x]
    engine.claims[x] = v
    return v
end

# The value `v` leaves: its memberships, its claim and its result in its store. When it stood for a
# shared value, its calls pass to another computation that gives the value. A computation given to
# `evaluate` that takes it keeps its key until it leaves too.
function free_value!(workspace::Workspace, v::Int32)::Nothing
    engine = workspace.engine
    x = engine.number[v]
    if x != 0
        hand_over!(workspace, engine.maker[v])
        restate_value!(workspace, v, false)
        get(engine.stating, x, 0) == v && delete!(engine.stating, x)
        count_root!(workspace, v, false)
        if engine.claims[x] == v
            engine.claims[x] = engine.next_claim[v]
        else
            at = engine.claims[x]
            while engine.next_claim[at] != v
                at = engine.next_claim[at]
            end
            engine.next_claim[at] = engine.next_claim[v]
        end
    end
    set_parent!(workspace, v, Int32(0), NO_PARENTINDICES)
    forget!(workspace, engine.value_type[v], engine.value_revision[v], engine.maker[v])
    delete!(workspace.unwritten, v)
    delete!(engine.metadata, ItemKey(v))
    delete!(engine.value_hash, v)
    delete!(engine.earlier_hash, v)
    for column in (engine.maker, engine.value_type, engine.type_number, engine.value_label, engine.value_members, engine.value_groups,
            engine.value_eager, engine.value_revision, engine.held, engine.next_value, engine.next_claim)
        column[v] = column.default
    end
    ## TODO: a key that a computation given to `evaluate` takes stays taken until the workspace closes.
    engine.uses[v] == 0 ? (engine.number[v] = 0; push!(engine.free_values, v)) : (engine.number[v] = x)
    return nothing
end

"""
    set_parent!(workspace, v, parent, indices)

Make the value `v` a part of the data of the item with the number `parent`, at `indices`, or with
`parent = 0`, a part of no item: `v` leaves the subitems of the item before, and joins those of
`parent`. An item whose subitems or their `indices` change counts as changed, so the inputs that
hold it get a new revision at the next publish, and the windows that show it highlight them again.
"""
function set_parent!(workspace::Workspace, v::Int32, parent::Int32, indices::Vector{Vector{StepRange{Int,Int}}})::Nothing
    engine = workspace.engine
    before = engine.value_parent[v]
    before == parent == 0 && return nothing
    before == parent && engine.value_parentindices[v] == indices && return nothing
    ## Each change puts a new vector in the cell, which a window may be reading.
    if before != parent && before != 0
        found = filter(!=(v), engine.subitems[before])
        engine.subitems[before] = isempty(found) ? NO_SUBITEMS : found
        push!(workspace.changed, before)
    end
    before != parent && parent != 0 && (engine.subitems[parent] = push!(copy(engine.subitems[parent]), v))
    engine.value_parent[v], engine.value_parentindices[v] = parent, indices
    parent == 0 || push!(workspace.changed, parent)
    return nothing
end

# The value `value` of `c` under the key `v` gets the revision `revision`, and with `store`, goes to
# the store of its type; the store forgets the last value under that key.
function hold_value!(workspace::Workspace, c::Integer, v::Int32, @nospecialize(value), revision::UInt64; store::Bool=true)::Nothing
    engine = workspace.engine
    engine.value_revision[v] == 0 || forget!(workspace, engine.value_type[v], engine.value_revision[v], c)
    engine.value_revision[v] = revision
    engine.held[v] = value
    place = store ? workspace.stores[typeof(value)] : nothing
    place === nothing || (push!(workspace.writes, Write(place, typeof(value), revision, value, c, v)); push!(workspace.unwritten, v))
    return nothing
end

"""
    update_conflicts!(workspace, c) -> Bool

Make the conflicts of `c` follow the results of the computations that give its ids, with their
message in the errors of the workspace. A value of `c` conflicts when `c` takes no version of its
id and the values of the other computations that take none are not all equal, or when `c` gives a
version that no call replaced, and so does another computation. Returns whether they changed.
"""
function update_conflicts!(workspace::Workspace, c::Integer)::Bool
    engine = workspace.engine
    ## Without a conflict, which is the usual case, nothing is allocated.
    found, messages = nothing, nothing
    for v in values_of(engine, c)
        x = engine.number[v]
        message = if is_root(engine, v)
            root_conflict(engine, x) || continue
            other = first(engine.maker[w] for w in claims_of(engine, x) if is_root(engine, w) && engine.maker[w] != c)
            "the item \"$(engine.ids[x])\" also comes from \"$(subject(workspace, other))\", with a value that is not isequal"
        else
            (unreplaced(engine, c, x) && any(other -> other != c && engine.target[other] == x && find_raw(engine, other, x) != 0 &&
                unreplaced(engine, other, x), engine.versions[x])) || continue
            "two calls of process give a version of \"$(engine.ids[x])\" that no call replaced: change the id or the type of the result of one of them"
        end
        found = push!(something(found, Int32[]), x)
        messages = push!(something(messages, String[]), message)
    end
    changed = found === nothing ? haskey(engine.conflicts, c) : get(engine.conflicts, c, nothing) != found
    found === nothing ? delete!(engine.conflicts, c) : (engine.conflicts[c] = found)
    mark!(engine.written.computations, c)
    ## A computation without a result keeps the message of its failure.
    if engine.outputs[c] >= 0 && found !== nothing
        engine.errors = Base.PersistentDict(engine.errors, Int32(c) => subject(workspace, c) => failed_call(workspace, c) * "\n" * join(messages, "\n"))
    elseif engine.outputs[c] >= 0 && haskey(engine.errors, c)
        engine.errors = Base.delete(engine.errors, c)
    end
    return changed
end

# Whether no call replaced the version of `x` that `c` gives: no call of `c` gives `x`, or will.
function unreplaced(engine::Engine, c::Integer, x::Integer)::Bool
    for call in calls_of(engine, c)
        engine.target[call] == x && (engine.outputs[call] < 0 || find_raw(engine, call, x) != 0) && return false
    end
    return true
end

# The type of the source item `item`. In a workspace that opened from its catalog, the source item
# is only its type until the source gives it again.
source_item_type(item) = item isa Type ? item : typeof(item)

# Whether the read of `x` can run: its source item, or each of the source, came from the source in
# this session.
function given(engine::Engine, x::Integer)::Bool
    item = engine.source_item[x]
    item isa Vector{String} || return !(item isa Type)
    return !any(y -> engine.source_item[engine.ids[y]] isa Type, item)
end

# What the read of `x` takes: its source item, or for the source, the vector of its source items.
function read_item(workspace::Workspace, x::Integer)
    item = workspace.engine.source_item[x]
    item isa Vector{String} || return item
    return AbstractDataSourceItem[workspace.engine.source_item[workspace.engine.ids[y]] for y in item]
end

# The numbers of the ids of which `c` gives a version: those of its values that are in no conflict
# and that it does not share with another computation that stands for them, or, for a computation
# without a result or with only values in conflict, the value whose version it takes; sorted, in a
# vector that the next call reuses.
function versions_given!(workspace::Workspace, c::Integer)::Vector{Int32}
    engine = workspace.engine
    given = empty!(engine.given_ids)
    engine.outputs[c] < 0 && return push!(given, engine.target[c])
    conflicts = get(engine.conflicts, c, ())
    for v in values_of(engine, c)
        x = engine.number[v]
        (x in conflicts || is_root(engine, v) && haskey(engine.shared, x) && engine.shared[x].rep != c) || push!(given, x)
    end
    isempty(given) && !isempty(conflicts) && push!(given, engine.target[c])
    return sort!(given)
end

"""
    sync_item_row!(workspace, x)

Make the cells of the item with the number `x` follow its versions: the key of its latest value that
has a result, its label, type and source item. Its memberships follow too (in [`propagate!`](@ref)).
Windows and scripts see the item change at the next publish.
"""
function sync_item_row!(workspace::Workspace, x::Int32)::Nothing
    engine = workspace.engine
    v = latest_value(workspace, x)
    version = engine.versions.latest[x]
    engine.value[x] = v
    ## Before its read has a result, a source item, or the source, has the label that the source
    ## gives it.
    item = engine.source_item[x]
    engine.label[x] = v != 0 ? engine.value_label[v] : item isa AbstractDataSourceItem ? label(item) :
        item isa AbstractDataSource ? label(item) : item isa Type ? engine.label[x] : engine.ids[x]
    engine.type[x] = v == 0 ? Any : engine.value_type[v]
    source = version == 0 ? Int32(0) : engine.origin[last(engine.versions[x])]
    source == engine.source[x] || (engine.source[x] = source; push!(engine.joins, x))
    push!(workspace.changed, x)
    push!(engine.restates, x)
    filed!(workspace, x)
    rooted!(workspace, x)
    return nothing
end

"""
    sync_downstream!(workspace, c, x)

Add, change or delete the calls of the version of the value with the number `x` that `c` gives,
after its versions changed (see [`sync_process_calls!`](@ref)). When `x` is a group, the member
processes of its members take its latest version: this takes the time of the number of its members.
"""
function sync_downstream!(workspace::Workspace, c::Integer, x::Int32)::Nothing
    engine = workspace.engine
    sync_process_calls!(workspace, x, c)
    for m in collect(get(engine.members, x, ())), v in each_value(workspace, m)
        x in engine.groups[v] || continue
        foreach(version -> sync_member_call!(workspace, v, version, x), collect(engine.versions[v]))
    end
    return nothing
end

# ## Memberships

"""
    restate!(workspace, x)

Make the memberships of the id with the number `x` follow its latest value that has a result: that
value states its memberships now, and the value that stated them before no longer does, unless it
is a value that the latest one shares. When the latest value is a shared value, every computation
that gives it states the memberships of its own value; this changes in the time of their number.
"""
function restate!(workspace::Workspace, x::Int32)::Nothing
    engine = workspace.engine
    w = latest_value(workspace, x)
    r = get(engine.shared, x, nothing)
    on = r !== nothing && w != 0 && r.rep == engine.maker[w] && is_root(engine, w)
    before = get(engine.stating, x, Int32(0))
    before != 0 && before != w && restate_value!(workspace, before, on && is_root(engine, before) && !root_conflict(engine, x))
    w != 0 && restate_value!(workspace, w, true)
    ## Only a value that states memberships is kept, as most state none.
    stating = w != 0 && haskey(engine.stated, w) ? w : Int32(0)
    if stating != before
        stating == 0 ? delete!(engine.stating, x) : (engine.stating[x] = stating)
        mark!(engine.written.items, x)
    end
    if r !== nothing && on != r.shared_on
        r.shared_on = on
        mark!(engine.written.items, x)
        for v in claims_of(engine, x)
            v != w && is_root(engine, v) && !root_conflict(engine, x) && restate_value!(workspace, v, on)
        end
        r.count <= 1 && !r.shared_on && !r.conflicted && (delete!(engine.shared, x); mark!(engine.written.items, x))
    end
    return nothing
end

"""
    restate_value!(workspace, v, on)

Count the memberships that the value `v` states (see [`statements`](@ref)), or with `on = false`,
no longer: only the memberships that changed since its last count change their counts. It takes the
time of the memberships of `v`.
"""
function restate_value!(workspace::Workspace, v::Int32, on::Bool)::Nothing
    engine = workspace.engine
    before = get(engine.stated, v, nothing)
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
    after === nothing ? delete!(engine.stated, v) : (engine.stated[v] = after)
    mark!(engine.written.values, v)
    return nothing
end

"""
    statements(workspace, v) -> Union{Nothing,Vector{Tuple{Int32,Int32}}}

The memberships that the value `v` of the id `x` states, sorted, as pairs of numbers: `(m, x)` for
each member `m` that its `members` gives, and `(x, g)` for each group `g` that its `groups` gives.
When `v` comes from a member process of `g`, or from a later call, the membership of `x` in `g` is
the one that the version taken by the first such member process states. `nothing` when it states
none. It takes the time of the memberships of `v` and of the calls of its chain of versions.
"""
function statements(workspace::Workspace, v::Int32)::Union{Nothing,Vector{Tuple{Int32,Int32}}}
    engine = workspace.engine
    x, listed, named = engine.number[v], engine.value_members[v], engine.value_groups[v]
    ## Most values state nothing, and come from no member process: they allocate nothing.
    if (listed === nothing || isempty(listed)) && isempty(named)
        at = engine.maker[v]
        while engine.target[at] == x && engine.kind[at] in (PROCESS, GROUP, MEMBER)
            engine.kind[at] == MEMBER && break
            at = engine.input[at]
        end
        (engine.target[at] == x && engine.kind[at] == MEMBER) || return nothing
    end
    found = Tuple{Int32,Int32}[(get!(engine.ids, m), x) for m in something(listed, NO_IDS)]
    foreach(g -> push!(found, (x, get!(engine.ids, g))), named)
    ## The member processes along the versions of `x`, back from `v`: for each group, the first
    ## one decides, from the groups of the version that it took.
    at = engine.maker[v]
    while engine.target[at] == x && engine.kind[at] in (PROCESS, GROUP, MEMBER)
        if engine.kind[at] == MEMBER
            group = engine.group[at]
            filter!(!=((x, group)), found)
            taken = find_value(workspace, engine.input[at], x)
            taken != 0 && engine.ids[group] in engine.value_groups[taken] && push!(found, (x, group))
        end
        at = engine.input[at]
    end
    return isempty(found) ? nothing : unique!(sort!(found))
end

"""
    count_membership!(workspace, m, g, change)

Add `change`, 1 or -1, to the count of the membership of `m` in the group `g`, both by their
numbers. A count of 1 is `g` among the `parents` of `m`, and only a higher count takes a place in
`memberships`. When the count leaves 0 or comes back to 0, `m` joins or leaves `g` (in
[`propagate!`](@ref), see [`join!`](@ref)).
"""
function count_membership!(workspace::Workspace, m::Int32, g::Int32, change::Int)::Nothing
    engine = workspace.engine
    before = g in engine.parents[m] ? get(engine.memberships, (m, g), Int32(1)) : Int32(0)
    n = before + Int32(change)
    before == 0 && push!(engine.parents, m, g)
    n == 0 && delete!(engine.parents, m, g)
    n > 1 ? (engine.memberships[(m, g)] = n) : before > 1 && delete!(engine.memberships, (m, g))
    (n > 1 || before > 1) && mark!(engine.written.items, m)
    (n == 0 || before == 0) && push!(engine.moves, (m, g))
    return nothing
end

"""
    join!(workspace, m, g)

Make the membership of `m` in the group `g` follow its count, by their numbers: `m` joins `g` when
some value states it, and leaves it when none does. The values that `m` stands for, and the group
processes of `g`, follow.
"""
function join!(workspace::Workspace, m::Int32, g::Int32)::Nothing
    engine = workspace.engine
    held = g in engine.parents[m]
    held == (m in get(engine.members, g, ())) && return nothing
    members = get!(Set{Int32}, engine.members, g)
    had = !isempty(members)
    held ? push!(members, m) : delete!(members, m)
    isempty(members) && delete!(engine.members, g)
    push!(engine.written.members, (g, m))
    ## A member without values of its own, such as a source item not read yet, stands for itself.
    engine.read[m] == 0 || engine.outputs[engine.read[m]] < 0 ? set_group_membership!(workspace, m, g, holds(engine, m, g)) :
        foreach(v -> set_group_membership!(workspace, v, g, holds(engine, v, g)), values(workspace, m))
    for version in engine.versions[g]
        call = find_call(engine, GROUP, g, version)
        call == 0 || sync_group_call_member!(workspace, call, m, held ? 1 : -1)
    end
    ## A group that no call gives shows while it has members.
    had == haskey(engine.members, g) || (sync_item_row!(workspace, g); push!(engine.joins, g))
    ## A group of `m` can decide whether its other memberships hold (see `holds`).
    (engine.read[m] != 0 || engine.source[m] != 0 && engine.source[m] != m) && rejoin!(workspace, m)
    return nothing
end

# The values that the member `m` stands for: those that its source item gives, or else `m` itself.
each_value(workspace::Workspace, m::Int32) = workspace.engine.read[m] != 0 ? values(workspace, m) : (m,)

# Whether the value `v` is in the group `g`, by their numbers: `v` exists, as a value or as a group
# with members, and a value states the membership of `v` in `g`, or, when no value states a group of
# `v` and `v` is no group that a source item gives, of the source item of `v`. A source item stands
# only for the items in no group of their own, so when `v` has the id of a source item and its own
# value names groups, `v` is in those groups only, whatever group lists the source item.
function holds(engine::Engine, v::Int32, g::Int32)::Bool
    (engine.versions.latest[v] != 0 || haskey(engine.members, v)) || return false
    if g in engine.parents[v]
        engine.read[v] == 0 && return true
        w = get(engine.stating, v, Int32(0))
        own = w == 0 ? () : engine.stated[w]
        return !any(((m, _),) -> m == v, own) || (v, g) in own
    end
    source = engine.source[v]
    return source != 0 && source != v && isempty(engine.parents[v]) && !(engine.type[v] <: AbstractGroup) &&
        g in engine.parents[source]
end

"""
    rejoin!(workspace, x)

Make the id with the number `x` a member of each group that holds it now, and of no other, after it
got its first version, lost its last, or changed its source item.
"""
function rejoin!(workspace::Workspace, x::Int32)::Nothing
    engine = workspace.engine
    ## Joining changes only `groups[x]`, so the other lists need no copy.
    foreach(g -> set_group_membership!(workspace, x, g, holds(engine, x, g)), engine.parents[x])
    engine.source[x] == 0 || foreach(g -> set_group_membership!(workspace, x, g, holds(engine, x, g)), engine.parents[engine.source[x]])
    any(g -> !holds(engine, x, g), engine.groups[x]) &&
        foreach(g -> set_group_membership!(workspace, x, g, holds(engine, x, g)), collect(engine.groups[x]))
    rooted!(workspace, x)
    return nothing
end

"""
    set_group_membership!(workspace, x, group, holds)

Make the value `x` a member of `group`, both by their numbers, with the member calls of its
versions, or with `holds = false` no longer one.
"""
function set_group_membership!(workspace::Workspace, x::Int32, group::Int32, holds::Bool)::Nothing
    engine = workspace.engine
    if holds != (group in engine.groups[x])
        holds ? push!(engine.groups, x, group) : delete!(engine.groups, x, group)
        push!(workspace.changed, x)
        holds || recount!(workspace, engine.ids[group], engine.ids[x], false)
        shown!(workspace, x)
        rooted!(workspace, x)
        ## The members of `x` that `group` also holds show under `group` only through `x` now.
        for m in get(engine.members, x, ()), v in each_value(workspace, m)
            group in engine.groups[v] && shown!(workspace, v)
        end
    end
    for version in collect(engine.versions[x])
        holds ? sync_member_call!(workspace, x, version, group) : delete_pipeline_tree!(workspace, find_call(engine, MEMBER, x, version, group))
    end
    return nothing
end
# The call of `kind` that takes the version of `x` that `c` gives, for the group `group`, or 0.
function find_call(engine::Engine, kind::UInt8, x::Integer, c::Integer, group::Integer=0)::Int32
    for call in calls_of(engine, c)
        engine.kind[call] == kind && engine.target[call] == x && engine.group[call] == group && return call
    end
    return Int32(0)
end

"""
    upsert_process_call!(workspace, kind, x, c, argument, group=0, group_value=0)

The call of `kind` that takes the value `argument`, the version of `x` that `c` gives: a new
computation, or the one that exists, stale when it takes another value now. A new call is a version
of `x` one deeper than `c`, without a result. A call runs without being asked when the value that it
takes is [`eager`](@ref).
"""
function upsert_process_call!(workspace::Workspace, kind::UInt8, x::Int32, c::Integer, argument::Integer, group::Integer=0, group_value::Integer=0)::Nothing
    engine = workspace.engine
    found = find_call(engine, kind, x, c, group)
    wanted = engine.value_eager[argument] ? BACKGROUND_ITEM : 0x00
    if found != 0
        engine.want[found] == wanted || want!(engine, found, wanted)
        ## A group process takes the members that its group has now, and a member process reads
        ## the computation of the group value that it takes: the edge of its inputs that is not
        ## the one to `c`.
        if kind == MEMBER
            skipped = false
            for e in input_edges(engine, found)
                engine.edge_input[e] == c && !skipped && (skipped = true; continue)
                engine.edge_input[e] == engine.maker[group_value] || retarget_edge!(engine, e, engine.maker[group_value])
            end
        end
        (engine.argument[found], engine.group_value[found]) == (argument, group_value) && return nothing
        engine.argument[found], engine.group_value[found] = argument, group_value
        mark_stale!(workspace, found)
        return nothing
    end
    found = alloc_computation!(workspace, kind, x, argument)
    engine.input[found], engine.group[found], engine.group_value[found] = c, group, group_value
    engine.depth[found], engine.origin[found] = engine.depth[c] + 1, engine.origin[c]
    engine.next_call[found], engine.first_call[c] = engine.first_call[c], found
    add_edge!(engine, c, found)
    kind == MEMBER && add_edge!(engine, engine.maker[group_value], found)
    wanted == 0 || want!(engine, found, wanted)
    kind == GROUP && set_group_call_members!(workspace, found, true)
    replace_outputs!(workspace, found, nothing)
    return nothing
end

"""
    delete_pipeline_tree!(workspace, c)

Delete a computation of the pipeline, with the calls that take its versions: its values leave the
workspace, and the stores forget them.
"""
function delete_pipeline_tree!(workspace::Workspace, c::Integer)::Nothing
    c == 0 && return nothing
    engine = workspace.engine
    ## Each step deletes a computation without calls: the first one found down the first calls.
    ## Before that, each computation on the way hands the shared values for which it stands, with
    ## their calls, to another computation that gives them.
    while true
        at = c
        hand_over!(workspace, at)
        while engine.first_call[at] != 0
            at = engine.first_call[at]
            hand_over!(workspace, at)
        end
        ## Without values, it is no version of any id, and in no conflict.
        replace_outputs!(workspace, at, Out[])
        haskey(engine.group_members, at) && set_group_call_members!(workspace, at, false)
        ## The call leaves the calls of its input.
        engine.input[at] == 0 || unlink_call!(engine, engine.input[at], at)
        delete_computation!(workspace, at)
        at == c && return nothing
    end
end

"""
    sync_process_calls!(workspace, x, c)

Add, change or delete the calls of `process` for the version `v` of the value `x`, by its number,
that `c` gives: `process(project, v)`; `process(project, v, members)` when `v` is a group; and
`process(project, v, group)` for each group of `x`. Each call exists when a method of the project
takes the types of its arguments.
"""
function sync_process_calls!(workspace::Workspace, x::Int32, c::Integer)::Nothing
    engine = workspace.engine
    ## A computation that gives no version of `x`, such as one that shares its value with the
    ## computation that stands for it, has no calls for it.
    v = c in engine.versions[x] ? find_value(workspace, c, x) : Int32(0)
    found = engine.process_methods[engine.type_number[v]]
    found.alone ? upsert_process_call!(workspace, PROCESS, x, c, v) : delete_pipeline_tree!(workspace, find_call(engine, PROCESS, x, c))
    found.member_type !== nothing && engine.value_type[v] <: AbstractGroup ? upsert_process_call!(workspace, GROUP, x, c, v) :
        delete_pipeline_tree!(workspace, find_call(engine, GROUP, x, c))
    foreach(group -> sync_member_call!(workspace, x, c, group), engine.groups[x])
    return nothing
end

"""
    sync_member_call!(workspace, x, c, group)

Add, change or delete the member call `process(project, v, g)` of the version `v` of `x` that `c`
gives, where `g` is the latest version of `group` that does not come from the result of the call
(see [`latest`](@ref)). `x` and `group` are numbers of ids. A version that a member call of `group`
gives has no member call of `group`: each would give a later version of the last one, as long as
the two are not `isequal`.
"""
function sync_member_call!(workspace::Workspace, x::Int32, c::Integer, group::Int32)::Nothing
    engine = workspace.engine
    v = c in engine.versions[x] ? find_value(workspace, c, x) : Int32(0)
    found = engine.process_methods[engine.type_number[v]]
    existing = find_call(engine, MEMBER, x, c, group)
    engine.kind[c] == MEMBER && engine.group[c] == group && return delete_pipeline_tree!(workspace, existing)
    ## Without a computation to delete and without a method of `process` that may take the value
    ## and a group, there is no call: the latest version of the group is not needed.
    existing == 0 && !found.with_group && return nothing
    taken = find_value(workspace, latest(workspace, group; T=Any, skip=existing), group)
    takes(found, engine.value_type[taken]) ? upsert_process_call!(workspace, MEMBER, x, c, v, group, taken) : delete_pipeline_tree!(workspace, existing)
    return nothing
end

"""
    latest(workspace, x; T=nothing, skip=0) -> Int32

The computation of the latest version of the value with the number `x`. With `T`, the latest
computation that gave a value of type `T`; without, also a computation without a result. A version
that reads the computation `skip`, directly or through others, is left out: the call of `skip`
takes its other inputs this way, so that it never takes a version that comes from its own result.
0 when there is none.
"""
function latest(workspace::Workspace, x::Int32; T=nothing, skip::Integer=0)::Int32
    engine = workspace.engine
    for version in engine.versions[x]
        if skip == 0 || !reads(workspace, version, skip)
            T === nothing && return version
            v = find_value(workspace, version, x)
            v != 0 && engine.value_type[v] <: T && return version
        end
    end
    return Int32(0)
end

# Whether `c` reads `other`, directly or through other computations. A computation that reads
# `other` is higher than it, so the walk leaves out the lower ones.
function reads(workspace::Workspace, c::Integer, other::Integer)::Bool
    engine = workspace.engine
    engine.height[c] > engine.height[other] || return c == other
    seen, next = Set{Int32}(), Int32[c]
    while !isempty(next)
        at = pop!(next)
        at == other && return true
        (engine.height[at] > engine.height[other] && !(at in seen)) || continue
        push!(seen, at)
        foreach(e -> push!(next, engine.edge_input[e]), input_edges(engine, at))
    end
    return false
end

# The key of the value with the number `x` that `c` gave, or 0, also when it conflicts with the
# value of another computation (see `replace_outputs!`).
function find_value(workspace::Workspace, c::Integer, x::Integer)::Int32
    engine = workspace.engine
    c == 0 && return Int32(0)
    haskey(engine.conflicts, c) && x in engine.conflicts[c] && return Int32(0)
    return find_raw(engine, c, x)
end

# The key of the value with the number `x` that `c` gave, or 0, whether it conflicts or not. The
# value is both among the values of `c` and among the values with the id, and either list can be
# long: a read can give many items, and the group of a device can come from the read of each of its
# files. So the walk takes a step in each list in turn, and ends with the shorter one. The value of
# a computation given to `evaluate` has no id, and is only among the values of `c`.
function find_raw(engine::Engine, c::Integer, x::Integer)::Int32
    c == 0 && return Int32(0)
    if x == 0
        for v in values_of(engine, c)
            engine.number[v] == 0 && return v
        end
        return Int32(0)
    end
    mine, claim = engine.first_value[c], engine.claims[x]
    while mine > 0 && claim > 0
        engine.number[mine] == x && return mine
        engine.maker[claim] == c && return claim
        mine, claim = engine.next_value[mine], engine.next_claim[claim]
    end
    return Int32(0)
end

# The key of the latest version of the value with the number `x` that has a result, or 0.
latest_value(workspace::Workspace, x::Integer)::Int32 = find_value(workspace, latest(workspace, Int32(x); T=Any), x)

"""
    set_group_call_members!(workspace, c, on)

Make a group process take the values of the members of its group, of the type `T` of its member
values, or with `on = false`, take none, for a group process that leaves. It changes nothing when
the group process takes them already with the same `T`, and else takes the time of the number of
members. The members that join or leave the group later follow one by one (see [`join!`](@ref)).
"""
function set_group_call_members!(workspace::Workspace, c::Integer, on::Bool)::Nothing
    engine = workspace.engine
    before = get(engine.group_members, c, nothing)
    T = on ? engine.process_methods[engine.type_number[engine.argument[c]]].member_type : nothing
    before !== nothing && before.T == T && return nothing
    ## Leave every value that it takes, also those that it took after it got its members.
    for (x, taken) in something(before, (; versions=Dict())).versions
        push!(engine.written.taken, (Int32(c), x))
        delete!(engine.group_calls, x, c)
        taken.edge == 0 || remove_edge!(engine, taken.edge)
    end
    delete!(engine.group_members, c)
    mark!(engine.written.computations, c)
    on || return nothing
    ## The revision sums a term for each value taken, so it does not depend on the order in which
    ## the members join.
    engine.group_members[c] = GroupCallMembers(T, Dict(), UInt64(0))
    foreach(x -> sync_group_call_member!(workspace, c, x, 1), collect(get(engine.members, engine.target[c], ())))
    mark_stale!(workspace, c)
    return nothing
end

"""
    member_values(workspace, c) -> Vector{Pair{Int32,Int32}}

The numbers of the values that a group process takes, each with the computation of the version that
it takes, in the order of their ids: each member, the values that it gives when it is a source
item, and the members of a group that stands for its members. It takes the time of the number of
members and of sorting them, as the call that reads these values does.
"""
function member_values(workspace::Workspace, c::Integer)::Vector{Pair{Int32,Int32}}
    engine = workspace.engine
    versions, found, seen = engine.group_members[c].versions, Pair{Int32,Int32}[], Set{Int32}()
    function visit(x)
        (x in seen || !haskey(versions, x)) && return
        push!(seen, x)
        versions[x].edge == 0 ? foreach(visit, get(engine.members, x, ())) : push!(found, x => engine.edge_input[versions[x].edge])
        foreach(visit, values(workspace, x))
    end
    foreach(visit, get(engine.members, engine.target[c], ()))
    return sort!(found; by=((x, _),) -> engine.ids[x])
end

"""
    sync_group_call_member!(workspace, group, x, change=0)

Follow the value with the number `x` among the values that the group process `group` takes, after
its versions changed, or after one more (`change` 1) or one fewer (`change` -1) of the ids above it
lead to it. The group process takes the latest version of the type `T` of its member values that
does not come from its own result (see [`latest`](@ref)), or a later version that did not run yet
but will: it has a priority or runs, or it failed, and the group fails with it. A source item stands for
the values that it gives, and for its read while that will run, and a group without such a version
stands for its members. The revision of the group process follows the revisions of what it takes;
when it changes, the group process is stale.
"""
function sync_group_call_member!(workspace::Workspace, group::Integer, x::Int32, change::Int=0)::Nothing
    engine = workspace.engine
    taken = engine.group_members[group]
    mark!(engine.written.computations, group)
    runs(other) = engine.state[other] == ERRORED || engine.state[other] in (MISSING, STALE) && (engine.running[other] || engine.priority[other] > 0)
    ## A group without a version to take stands for its members.
    stands(found, count) = count > 0 && found == 0
    ## The ids that the change reaches next wait in `followed`, the first one last.
    followed = push!(engine.followed, (x, Int32(change)))
    while !isempty(followed)
        x, delta = pop!(followed)
        before = get(taken.versions, x, (edge=Int32(0), term=UInt64(0), paths=Int32(0)))
        taken_before = before.edge == 0 ? Int32(0) : engine.edge_input[before.edge]
        paths, after = before.paths + delta, Int32(0)
        read = engine.read[x]
        if paths > 0
            for version in engine.versions[x]
                if !reads(workspace, version, group)
                    v = find_value(workspace, version, x)
                    (v == 0 ? runs(version) : engine.value_type[v] <: taken.T) && (after = version; break)
                end
            end
            after == 0 && read != 0 && runs(read) && (after = read)
        end
        ## The id, which stays the same in the next session, makes the revision.
        term = after == 0 ? UInt64(0) : hash(hash(engine.ids[x]), engine.result[after])
        taken.revision += term - before.term
        ## The edge of the group process follows the version that it takes.
        edge = before.edge
        if after == 0
            edge == 0 || (remove_edge!(engine, edge); edge = Int32(0))
        elseif edge == 0
            edge = add_edge!(engine, after, group; weak=true)
        elseif taken_before != after
            retarget_edge!(engine, edge, after)
        end
        push!(engine.written.taken, (Int32(group), x))
        if paths > 0
            taken.versions[x] = (edge, term, paths)
            before.paths > 0 || push!(engine.group_calls, x, group)
        else
            delete!(taken.versions, x)
            delete!(engine.group_calls, x, group)
        end
        term == before.term && after == taken_before || mark_stale!(workspace, group)
        ## The members of `x` come next, then the values of a source item, each in its order.
        if read != 0 && (before.paths > 0) != (paths > 0)
            foreach(v -> v == x || push!(followed, (v, paths > 0 ? 1 : -1)), Iterators.reverse(values(workspace, x)))
        end
        if stands(taken_before, before.paths) != stands(after, paths)
            foreach(m -> push!(followed, (m, stands(after, paths) ? 1 : -1)), get(engine.members, x, ()))
        end
    end
    return nothing
end

"""
    ask_members!(workspace, group)

Request, at the priority of the request of the group process `group`, each member value that it
takes once computed: the latest version of the value that does not come from the result of
`group`, and the read of a source item when it is not current. The group process then waits
for these, and runs once with all its members. `propagate!` calls it for each group process that a
request reaches.
"""
function ask_members!(workspace::Workspace, group::Integer)::Nothing
    engine = workspace.engine
    p = engine.request[group]
    (p == 0 || engine.state[group] in (COMPUTED, ERRORED, REMOVED)) && return nothing
    taken = get(engine.group_members, group, nothing)
    taken === nothing && return nothing
    for x in collect(keys(taken.versions))
        asked = false
        for version in engine.versions[x]
            reads(workspace, version, group) && continue
            done(engine, version) || (request!(engine, version, p); asked = true)
            break
        end
        read = engine.read[x]
        read != 0 && !done(engine, read) && (request!(engine, read, p); asked = true)
        asked || continue
        ## The group process now takes the version that runs, and waits for it.
        sync_group_call_member!(workspace, group, x)
        edge = get(taken.versions, x, (edge=Int32(0),)).edge
        edge == 0 || mark_edge_pending!(engine, edge)
    end
    return nothing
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
    engine = workspace.engine
    for (n, found) in enumerate(engine.process_methods)
        found.T === T && return Int32(n)
    end
    push!(engine.process_methods, ProcessMethods(workspace.project, T))
    return engine.type_numbers[T] = Int32(length(engine.process_methods))
end
