# The pipeline of a project is the calls of its code: `read` for each source item, and `process` for
# every value that a call gives. The workspace runs each call as a computation of its tables
# ([`Tables.jl`](Tables.md)), and the bookkeeper runs them ([`Engine.jl`](Engine.md)).
#
# Each value has an *id*, a string that the project chooses and that stays the same from one session
# to the next. A call that takes a value and gives a value with the same id gives a later *version*
# of it. The *depth* of a version is the number of calls of `process` between it and the read of
# its source item, and the windows show the *latest version*: the deepest one. A value with another
# id is a new value. One rule makes every call of `process`, for each version `v`:
#
# | Call                           | When                                                               |
# | ------------------------------ | ------------------------------------------------------------------ |
# | `process(project, v)`          | a method of the project takes `v`                                  |
# | `process(project, v, members)` | `v` is a group, and a method of the project takes it               |
# | `process(project, v, group)`   | `v` is a member of `group`, and a method of the project takes both |
#
# A version without a result, because its computation did not run yet or failed, has the value
# `NO_RESULT`, of type [`NoResult`](@ref), which no method takes. Each value that a call gives is a
# version with calls of its own, so a chain of calls has any length, and each call runs as soon as
# its inputs have results. A call that gives a value `isequal` to the version that it took gives no
# new version: the chain of that id ends there. This also ends a `process` method that returns the
# type that it takes, once its result stops changing. After `MAX_VERSIONS` calls in a chain from its
# source item, the next call fails instead.
#
# A call takes the version that it is for, and its other inputs at their latest version that does
# not come from the call itself: the group of a member `process`, and the members of a group
# `process`. So when a member `process` gives a later version of a member, the group process keeps
# the version that it took.
#
# The workspace gives the same values whatever the order in which the calls finish. So when two
# results claim one id and any choice between them would depend on that order, neither counts:
#
# - Two calls give a value with one id, and neither takes a version of it: for example, two files
#   hold an item with the same id.
# - Two calls give versions of one id at the same depth: for example, `process(project, v)` and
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
# The reads of the source items hang from the read of the whole source, which takes every source
# item that the source reported: by default, it gives the *source group*, the [`SourceGroup`](@ref)
# of the whole source, whose members are all the source items. The reads of the source items start
# as soon as the source reports them, and the read of the source runs again after each batch.
#
# A computation fails when it gives one id twice. Like any failure, a failed computation gives no
# values, and the status panel of the browser shows the error next to it.
#
# A group is a value with members: [`members`](@ref) gives their ids. Each of these ids names a
# value, or a source item, which stands for the values that it gives: a group that a source item
# gives can name the source items that it holds, and holds the items read from them. A group process
# takes the values of its members of the type `T` that its method takes: for each member, its latest
# version of type `T`, in the order of the members. A member that is a group with no value of type
# `T` gives the values of type `T` of its own members instead, and so on below them. The workspace
# reads `T` from the signature of the method, and asks again when the code changes.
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
const MAX_VERSIONS = 100

# ## Source items

"""
    upsert_source_item!(workspace, source_item)

Add the read of a source item that the source reports for the first time. A source item that has a
read already makes it stale when its *fingerprint*, the value that a source gives to tell whether a
source item changed, such as the modification time of a file, changed.
"""
function upsert_source_item!(workspace::Workspace, source_item::AbstractDataSourceItem)::Nothing
    engine = workspace.engine
    x = get!(engine.ids, id(source_item))
    at = hash(fingerprint(source_item))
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
    ## The ids, which the catalog saves without their source items, are the fingerprint.
    engine.source_item[x] = ids
    engine.label[x] = label(workspace.source)
    at, engine.fingerprint[x] = engine.fingerprint[x], hash(ids)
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
            engine.read[x] != 0 && engine.source_item[x] isa AbstractDataSourceItem && !(x in workspace.reported) &&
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
    haskey(engine.errors, c) && (engine.errors = Base.delete(engine.errors, c))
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

Make `outs` the values of `c`, each a version of its id at the depth of `c`, unless it conflicts
with the value of another computation. Two computations conflict on an id that they both give when
neither takes a version of it, as two reads that give one id, or when they give versions of it at
the same depth. Each of them keeps its results, but gives no version of the ids in conflict, and
the status of the workspace shows the conflict next to it; a computation that gives only such ids
counts as a computation without a result. The conflict is a property of the results, so it does
not depend on the order in which the computations finish, and it ends when one of them no longer
gives the id.

With `outs = nothing`, for a computation without a result, `c` is a version of the value whose
version it takes: for a read, the source item itself, with its id. A value that `c` gave before
keeps its key when `c` gives its id again, and its cells follow the new value; the stores forget
the values that `c` no longer gives with the same revision.

The versions of the other computations that give these ids follow their conflicts, and so do the
calls of these versions, in [`propagate!`](@ref). With `follow`, the calls of the versions that
`c` gives follow too, unless `c` gives values of the same ids, types and members as before; and the
group processes that take a source item take each value that it gives now.
"""
function replace_outputs!(workspace::Workspace, c::Integer, outs::Union{Nothing,Vector{Out}}; follow::Bool=false)::Nothing
    engine = workspace.engine
    before, ids = append!(empty!(engine.old_values), values_of(engine, c)), empty!(engine.output_ids)
    same = engine.outputs[c] >= 0 && outs !== nothing && length(before) == length(outs) &&
        all(((v, out),) -> engine.ids[engine.number[v]] == out.id && engine.value_type[v] === typeof(out.value) &&
            isequal(engine.value_members[v], out.members) && engine.value_eager[v] == out.eager, zip(before, outs))
    ## Each value that `c` gives again keeps its key, found among the claims of its id, and joins
    ## the chain of the values of `c` again; the values still marked -1 leave.
    foreach(v -> engine.next_value[v] = -1, before)
    engine.first_value[c], last = 0, Int32(0)
    for out in something(outs, ())
        ## The ids that a worker describes are distinct.
        x = get!(engine.ids, out.id)
        push!(ids, x)
        v = engine.claims[x]
        while v != 0 && engine.maker[v] != c
            v = engine.next_claim[v]
        end
        v == 0 && (v = alloc_value!(workspace, c, x))
        revision = hash(hash(out.id), engine.result[c])
        revision == engine.value_revision[v] || hold_value!(workspace, c, v, out.value, revision)
        engine.value_type[v] = typeof(out.value)
        engine.type_number[v] = type_number!(workspace, typeof(out.value))
        engine.value_label[v] = out.label
        engine.value_members[v] = out.members
        engine.value_eager[v] = out.eager
        engine.metadata[ItemKey(v)] = out.metadata
        last == 0 ? (engine.first_value[c] = v) : (engine.next_value[last] = v)
        engine.next_value[v], last = 0, v
    end
    for v in before
        engine.next_value[v] == -1 && (push!(ids, engine.number[v]); free_value!(workspace, v))
    end
    engine.target[c] in ids || push!(ids, engine.target[c])
    engine.outputs[c] = outs === nothing ? -1 : length(outs)
    ## The conflicts of each other computation that gives one of these ids follow from the results
    ## now; when they change, so do its versions and their calls.
    for x in ids, other in claimers(engine, x)
        (other != c && update_conflicts!(workspace, other)) || continue
        given = versions_given!(workspace, other)
        foreach(v -> sync_versions!(workspace, other, engine.number[v], given, follow, true), values_of(engine, other))
        sync_versions!(workspace, other, engine.target[other], given, follow, true)
    end
    update_conflicts!(workspace, c)
    given = versions_given!(workspace, c)
    foreach(x -> sync_versions!(workspace, c, x, given, follow, follow && !same), ids)
    return nothing
end

"""
    sync_versions!(workspace, c, x, given, follow, refresh)

Make `c` a version of the id with the number `x` when `x` is among `given`, the sorted ids of which
`c` gives a version, and else no version of it. The cells of `x` and the group processes that take
`x` follow. When `x` gets its first version or loses its last, the groups that name its source
item hold it from now on, or no longer (in [`propagate!`](@ref)); with `follow`, the group
processes that take its source item take it too, or no longer. With `refresh`, the calls of the
version follow it (in `propagate!`).
"""
function sync_versions!(workspace::Workspace, c::Integer, x::Int32, given::Vector{Int32}, follow::Bool, refresh::Bool)::Nothing
    engine = workspace.engine
    had = engine.versions.latest[x] != 0
    gives = insorted(x, given)
    gives == (c in engine.versions[x]) || (gives ? push!(engine.versions, x, c, engine.depth) : delete!(engine.versions, x, c))
    if had != (engine.versions.latest[x] != 0)
        origin = engine.origin[c]
        push!(engine.joins, (x, origin))
        follow && x != origin && !isempty(engine.group_calls[origin]) &&
            foreach(group -> sync_group_call_member!(workspace, group, x, had ? -1 : 1), collect(engine.group_calls[origin]))
    end
    sync_item_row!(workspace, x)
    ## The group processes that take this value take its latest version now.
    isempty(engine.group_calls[x]) || foreach(group -> sync_group_call_member!(workspace, group, x), collect(engine.group_calls[x]))
    refresh && push!(engine.refreshes, (Int32(c), x))
    return nothing
end

# The computations whose values have the id with the number `x`.
claimers(engine::Engine, x::Integer) = (engine.maker[v] for v in Chain(engine.next_claim, engine.claims[x]))

# The keys of the values of the computation `c`, and the calls that take them.
values_of(engine::Engine, c::Integer) = Chain(engine.next_value, engine.first_value[c])
calls_of(engine::Engine, c::Integer) = Chain(engine.next_call, engine.first_call[c])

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

# The value `v` leaves: its cells, its claim and its result in its store. A computation given to
# `evaluate` that takes it keeps its key until it leaves too.
function free_value!(workspace::Workspace, v::Int32)::Nothing
    engine = workspace.engine
    x = engine.number[v]
    if x == 0
    elseif engine.claims[x] == v
        engine.claims[x] = engine.next_claim[v]
    else
        at = engine.claims[x]
        while engine.next_claim[at] != v
            at = engine.next_claim[at]
        end
        engine.next_claim[at] = engine.next_claim[v]
    end
    forget!(workspace, engine.value_type[v], engine.value_revision[v], engine.maker[v])
    delete!(workspace.unwritten, v)
    delete!(engine.metadata, ItemKey(v))
    for column in (engine.maker, engine.value_type, engine.type_number, engine.value_label, engine.value_members, engine.value_eager,
            engine.value_revision, engine.held, engine.next_value, engine.next_claim)
        column[v] = column.default
    end
    ## TODO: a key that a computation given to `evaluate` takes stays taken until the workspace closes.
    engine.uses[v] == 0 ? (engine.number[v] = 0; push!(engine.free_values, v)) : (engine.number[v] = x)
    return nothing
end

# The value `value` of `c` under the key `v` gets the revision `revision`, and goes to the store of its
# type; the store forgets the last value under that key.
function hold_value!(workspace::Workspace, c::Integer, v::Int32, @nospecialize(value), revision::UInt64)::Nothing
    engine = workspace.engine
    engine.value_revision[v] == 0 || forget!(workspace, engine.value_type[v], engine.value_revision[v], c)
    engine.value_revision[v] = revision
    engine.held[v] = value
    place = workspace.stores[typeof(value)]
    place === nothing || (push!(workspace.writes, Write(place, typeof(value), revision, value, c, v)); push!(workspace.unwritten, v))
    return nothing
end

"""
    update_conflicts!(workspace, c) -> Bool

Make the conflicts of `c` follow the results of the computations that give its ids (see
[`replace_outputs!`](@ref)), with their message in the errors of the workspace. Returns whether
they changed.
"""
function update_conflicts!(workspace::Workspace, c::Integer)::Bool
    engine = workspace.engine
    conflict(x, other) = other != c &&
        (engine.target[c] != x && engine.target[other] != x || engine.depth[other] == engine.depth[c])
    ## Without a conflict, which is the usual case, nothing is allocated.
    found, messages = nothing, nothing
    for v in values_of(engine, c)
        x = engine.number[v]
        for other in claimers(engine, x)
            conflict(x, other) || continue
            found = push!(something(found, Int32[]), x)
            messages = push!(something(messages, String[]), engine.target[other] == x ?
                "two calls of process give a version of \"$(engine.ids[x])\" at the same depth: change the id or the type of the result of one of them" :
                "the item \"$(engine.ids[x])\" also comes from \"$(subject(workspace, other))\"")
            break
        end
    end
    changed = found === nothing ? haskey(engine.conflicts, c) : get(engine.conflicts, c, nothing) != found
    found === nothing ? delete!(engine.conflicts, c) : (engine.conflicts[c] = found)
    ## A computation without a result keeps the message of its failure.
    if engine.outputs[c] >= 0 && found !== nothing
        engine.errors = Base.PersistentDict(engine.errors, Int32(c) => subject(workspace, c) => "$(function_name(engine.kind[c] == READ ? read : process)) failed: " * join(messages, "\n"))
    elseif engine.outputs[c] >= 0 && haskey(engine.errors, c)
        engine.errors = Base.delete(engine.errors, c)
    end
    return changed
end

# What the read of `x` takes: its source item, or for the source, the vector of its source items.
function read_item(workspace::Workspace, x::Integer)
    item = workspace.engine.source_item[x]
    item isa Vector{String} || return item
    return AbstractDataSourceItem[workspace.engine.source_item[workspace.engine.ids[y]] for y in item]
end

# The numbers of the ids of which `c` gives a version: those of its values that are in no
# conflict, or, for a computation without a result or with only values in conflict, the value whose
# version it takes; sorted, in a vector that the next call reuses.
function versions_given!(workspace::Workspace, c::Integer)::Vector{Int32}
    engine = workspace.engine
    given = empty!(engine.given_ids)
    engine.outputs[c] < 0 && return push!(given, engine.target[c])
    conflicts = get(engine.conflicts, c, ())
    foreach(v -> engine.number[v] in conflicts || push!(given, engine.number[v]), values_of(engine, c))
    isempty(given) && !isempty(conflicts) && push!(given, engine.target[c])
    return sort!(given)
end

"""
    sync_item_row!(workspace, x)

Make the cells of the item with the number `x` follow its versions: the key of its latest value that
has a result, its label, type and source item. Windows and scripts see the item change at the next
publish.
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
        item isa Vector{String} ? label(workspace.source) : engine.ids[x]
    engine.type[x] = v == 0 ? Any : engine.value_type[v]
    engine.source[x] = version == 0 ? 0 : engine.origin[last(engine.versions[x])]
    push!(workspace.changed, x)
    rooted!(workspace, x)
    return nothing
end

"""
    sync_downstream!(workspace, c, x)

Add, change or delete the calls of the version of the value with the number `x` that `c` gives,
after its versions changed (see [`sync_process_calls!`](@ref)). Also make the value, when its
latest version is a group, hold the members of that version, and a member that names a source item
stands for the values that it gives.
"""
function sync_downstream!(workspace::Workspace, c::Integer, x::Int32)::Nothing
    engine = workspace.engine
    sync_process_calls!(workspace, x, c)
    named = engine.value_members[latest_value(workspace, x)]
    ## A value that is not a group, and was not one, has no members to follow.
    (named === nothing || isempty(named)) && !haskey(engine.members, x) && return nothing
    held = named === nothing ? Int32[] : Int32[get!(engine.ids, m) for m in named]
    before = get(engine.members, x, Int32[])
    ## A member that names a source item stands for the values that it gives.
    values_of(ids) = Int32[v for m in ids for v in (engine.read[m] != 0 ? values(workspace, m) : (m,))]
    foreach(v -> set_group_membership!(workspace, v, x, false), setdiff(values_of(before), values_of(held)))
    foreach(m -> delete!(engine.parents, m, x), setdiff(before, held))
    ## An id that names no source item yet may name one later, when the source reports it.
    foreach(m -> x in engine.parents[m] || push!(engine.parents, m, x), held)
    isempty(held) ? delete!(engine.members, x) : (engine.members[x] = held)
    ## A group process that takes the members of `x` in its place takes its members now.
    for group in collect(engine.group_calls[x])
        engine.group_members[group].versions[x].edge == 0 || continue
        foreach(member -> sync_group_call_member!(workspace, group, member, 1), setdiff(held, before))
        foreach(member -> sync_group_call_member!(workspace, group, member, -1), setdiff(before, held))
    end
    ## The member calls in `x` take its latest version.
    foreach(v -> set_group_membership!(workspace, v, x, true), values_of(held))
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
        for m in get(engine.members, x, ()), v in (engine.read[m] != 0 ? values(workspace, m) : (m,))
            group in engine.groups[v] && shown!(workspace, v)
        end
    end
    for version in engine.versions[x]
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
        kind == GROUP && set_group_call_members!(workspace, found, Int32[get!(engine.ids, m) for m in something(engine.value_members[argument], ())])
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
    found = alloc_computation!(workspace, kind, x)
    engine.input[found], engine.argument[found], engine.group[found], engine.group_value[found] = c, argument, group, group_value
    engine.depth[found], engine.origin[found] = engine.depth[c] + 1, engine.origin[c]
    engine.next_call[found], engine.first_call[c] = engine.first_call[c], found
    add_edge!(engine, c, found)
    kind == MEMBER && add_edge!(engine, engine.maker[group_value], found)
    wanted == 0 || want!(engine, found, wanted)
    kind == GROUP && set_group_call_members!(workspace, found, Int32[get!(engine.ids, m) for m in something(engine.value_members[argument], ())])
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
    while true
        at = c
        while engine.first_call[at] != 0
            at = engine.first_call[at]
        end
        ## Without values, it is no version of any id, and in no conflict.
        replace_outputs!(workspace, at, Out[])
        haskey(engine.group_members, at) && set_group_call_members!(workspace, at, nothing)
        ## The call leaves the calls of its input.
        input = engine.input[at]
        if input != 0
            if engine.first_call[input] == at
                engine.first_call[input] = engine.next_call[at]
            else
                before = engine.first_call[input]
                while engine.next_call[before] != at
                    before = engine.next_call[before]
                end
                engine.next_call[before] = engine.next_call[at]
            end
        end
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
    v = find_value(workspace, c, x)
    found = engine.process_methods[engine.type_number[v]]
    found.alone ? upsert_process_call!(workspace, PROCESS, x, c, v) : delete_pipeline_tree!(workspace, find_call(engine, PROCESS, x, c))
    found.member_type !== nothing && engine.value_members[v] !== nothing ? upsert_process_call!(workspace, GROUP, x, c, v) :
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
    v = find_value(workspace, c, x)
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
    ## The values with the id are few; the value of a computation given to `evaluate` has none.
    for v in (x == 0 ? values_of(engine, c) : Chain(engine.next_claim, engine.claims[x]))
        engine.number[v] == x && engine.maker[v] == c && return v
    end
    return Int32(0)
end

# The key of the latest version of the value with the number `x` that has a result, or 0.
latest_value(workspace::Workspace, x::Integer)::Int32 = find_value(workspace, latest(workspace, Int32(x); T=Any), x)

"""
    set_group_call_members!(workspace, c, ids)

Make a group process take the values of the members `ids`, by their numbers, in their order, of the
type `T` of its member values. `nothing` takes none, for a group process that leaves. It changes
nothing when the group process takes these members already, and else takes the time of the number
of members.
"""
function set_group_call_members!(workspace::Workspace, c::Integer, ids::Union{Nothing,Vector{Int32}})::Nothing
    engine = workspace.engine
    before = get(engine.group_members, c, nothing)
    T = ids === nothing ? nothing : engine.process_methods[engine.type_number[engine.argument[c]]].member_type
    before !== nothing && before.T == T && isequal(before.root, ids) && return nothing
    ## Leave every value that it takes, also those that it took after it got its members.
    for (x, taken) in something(before, (; versions=Dict())).versions
        delete!(engine.group_calls, x, c)
        taken.edge == 0 || remove_edge!(engine, taken.edge)
    end
    delete!(engine.group_members, c)
    ids === nothing && return nothing
    ## The order of the members counts in the revision, as the values do; the ids, which stay the
    ## same in the next session, make it.
    engine.group_members[c] = GroupCallMembers(T, ids, Dict(), hash(String[engine.ids[x] for x in ids]))
    foreach(x -> sync_group_call_member!(workspace, c, x, 1), ids)
    mark_stale!(workspace, c)
    return nothing
end

"""
    member_values(workspace, c) -> Vector{Pair{Int32,Int32}}

The numbers of the values that a group process takes, each with the computation of the version that
it takes, in the order of the members: each member, then the values that it gives when it is a
source item, and the members of a group that stands for its members. It takes the time of the
number of members, as the call that reads these values does.
"""
function member_values(workspace::Workspace, c::Integer)::Vector{Pair{Int32,Int32}}
    engine = workspace.engine
    versions, found, seen = engine.group_members[c].versions, Pair{Int32,Int32}[], Set{Int32}()
    function visit(x)
        (x in seen || !haskey(versions, x)) && return
        push!(seen, x)
        versions[x].edge == 0 ? foreach(visit, get(engine.members, x, Int32[])) : push!(found, x => engine.edge_input[versions[x].edge])
        foreach(visit, values(workspace, x))
    end
    foreach(visit, engine.group_members[c].root)
    return found
end

"""
    sync_group_call_member!(workspace, group, x, change=0)

Follow the value with the number `x` among the values that the group process `group` takes, after
its versions changed, or after one more (`change` 1) or one fewer (`change` -1) of the ids above it
lead to it. The group process takes the latest version of the type `T` of its member values that
does not come from its own result (see [`latest`](@ref)), or a later version that did not run yet
but will: it is queued or runs, or it failed, and the group fails with it. A source item stands for
the values that it gives, and for its read while that will run, and a group without such a version
stands for its members. The revision of the group process follows the revisions of what it takes;
when it changes, the group process is stale.
"""
function sync_group_call_member!(workspace::Workspace, group::Integer, x::Int32, change::Int=0)::Nothing
    engine = workspace.engine
    taken = engine.group_members[group]
    runs(other) = engine.state[other] == ERRORED || engine.state[other] in (MISSING, STALE) && (engine.running[other] || other in engine.queue)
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
            foreach(m -> push!(followed, (m, stands(after, paths) ? 1 : -1)), Iterators.reverse(get(engine.members, x, Int32[])))
        end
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
