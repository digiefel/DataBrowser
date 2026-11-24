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
# item that the source lists: by default, it gives the *source group*, the [`SourceGroup`](@ref)
# of the whole source, whose members are all the source items. The reads of the source items start
# as soon as the source lists them, and the read of the source runs once the list is complete.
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
#     the scan, the source watcher            ─▶ source!, remove_source_item!, apply!   reads
#     the bookkeeper, when a computation ends ─▶ finished!                              the calls that take its values
#     a code change                           ─▶ check_code! (Evaluate.jl)
# ```

# The number of versions after which the next call of an id fails, because its results keep
# changing.
const MAX_VERSIONS = 100

# ## Ids

"""
    number!(workspace, id) -> Int32

The number of `id`: a new id takes the next number, which it keeps until the workspace closes.
"""
function number!(workspace::Workspace, x::AbstractString)::Int32
    engine = workspace.engine
    found = get(engine.index, x, Int32(0))
    found == 0 || return found
    x = String(x)
    found = @lock engine.index_lock (engine.index[x] = Int32(length(engine.index) + 1))
    engine.id[found] = x
    return found
end

# The number of `id`, or 0 when the workspace never saw it.
number(workspace::Workspace, x::AbstractString)::Int32 = @lock workspace.engine.index_lock get(workspace.engine.index, x, Int32(0))

# ## Source items

"""
    source!(workspace, source_item)

Add the read of a source item that the source reports for the first time. A source item that has a
read already makes it stale when it changed, or when it has no *fingerprint*, the value that a
source gives to tell whether a source item changed, such as the modification time of a file.
"""
function source!(workspace::Workspace, source_item::AbstractDataSourceItem)::Nothing
    engine = workspace.engine
    x = number!(workspace, id(source_item))
    found = fingerprint(source_item)
    at = found === nothing ? rand(UInt64) : hash(found)
    engine.source_item[x] = source_item
    c = engine.read[x]
    if c == 0
        c = read!(workspace, x)
    elseif engine.fingerprint[x] != at
        stale!(workspace, c)
    end
    engine.fingerprint[x] = at
    want!(engine, c, SOURCES_FIRST)
    ## Before its read has a result, a source item has the label that the source gives it.
    engine.latest[x] == c && engine.value[x] == 0 && (engine.label[x] = label(source_item); push!(workspace.changed, x))
    return nothing
end

# A new read of the source item, or of the source, with the number `x`.
function read!(workspace::Workspace, x::Int32)::Int32
    engine = workspace.engine
    c = computation!(workspace, READ, x)
    engine.read[x], engine.depth[c], engine.origin[c] = c, 0, x
    given!(workspace, c, nothing)
    return c
end

"""
    read_source!(workspace, ids)

Make the read of the whole source take the source items `ids`, in their order: it runs again when
they change.
"""
function read_source!(workspace::Workspace, ids::Vector{String})::Nothing
    engine = workspace.engine
    x = number!(workspace, id(workspace.source))
    ## The ids, which the catalog saves without their source items, are the fingerprint.
    engine.source_item[x] = ids
    engine.label[x] = label(workspace.source)
    at, engine.fingerprint[x] = engine.fingerprint[x], hash(ids)
    engine.read[x] == 0 ? read!(workspace, x) : at == engine.fingerprint[x] || stale!(workspace, engine.read[x])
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
    x = number(workspace, read_id)
    c = engine.read[x]
    (x == 0 || c == 0) && return nothing
    release!(workspace, c)
    engine.read[x] = 0
    engine.source_item[x] = nothing
    ## The group processes that take it no longer take its read.
    foreach(group -> input!(workspace, group, x), collect(engine.takers[x]))
    return nothing
end

"""
    apply!(workspace, changes::SourceChanges)

Apply one batch of changes that the source watcher reported: the source items that were removed,
and the source items that are new or changed (the field `upserts`). The read of the whole source
follows them.
"""
function apply!(workspace::Workspace, changes::SourceChanges)::Nothing
    foreach(source -> remove_source_item!(workspace, source), changes.removals)
    foreach(source_item -> source!(workspace, source_item), changes.upserts)
    ## TODO(scale): the read of the source runs again over every source item for each batch of
    ## changes, so each added file costs the time of all of them; this needs an incremental design.
    ids = workspace.engine.source_item[number(workspace, id(workspace.source))]
    ids isa Vector{String} &&
        read_source!(workspace, union(setdiff(ids, changes.removals), String[id(x) for x in changes.upserts]))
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
    engine.outputs[read] < 0 && engine.latest[x] != 0 && push!(found, x)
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
    finished!(workspace, c, outs, same)

Make `outs` the values that the computation `c` of the pipeline gives, each an [`Out`](@ref) that a
worker described, and add, change or release the calls that take them. `nothing` stands for a
computation without a result, which did not run yet or failed. With `same`, the result is the last
one, or `isequal` to it, and keeps its revision.
"""
function finished!(workspace::Workspace, c::Integer, outs::Union{Nothing,Vector{Out}}, same::Bool)::Nothing
    engine = workspace.engine
    if outs !== nothing
        haskey(engine.errors, c) && (engine.errors = Base.delete(engine.errors, c))
        state!(workspace, c, COMPUTED)
        same || (engine.result[c] = engine.revision[c])
    end
    ids, joined = given!(workspace, c, outs)
    outs === nothing || (engine.described[c] = described(workspace, c))
    refresh!(workspace, c, ids)
    ## The groups that name a source item hold the values that it gives now, and so do the group
    ## processes that take it.
    for (x, read_id, holds) in joined
        for group in collect(engine.parents[read_id])
            membership!(workspace, x, group, holds)
        end
        x == read_id && continue
        for group in collect(engine.takers[read_id])
            input!(workspace, group, x, holds ? 1 : -1)
        end
    end
    ## A value that no store keeps and no call waits for leaves the memory at once.
    foreach(v -> let_go!(workspace, v), values_of(engine, c))
    return nothing
end

"""
    given!(workspace, c, outs) -> (ids, joined)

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
the values that `c` no longer gives with the same revision. Returns the numbers of the values whose
versions changed, or none when `c` gives values of the same ids, types and members as before; and
`joined`, for each value that got its first version or lost its last, its number, the number of
its source item and whether it has a version now.
"""
function given!(workspace::Workspace, c::Integer, outs::Union{Nothing,Vector{Out}})
    engine = workspace.engine
    joined = Tuple{Int32,Int32,Bool}[]
    before = collect(values_of(engine, c))
    had = engine.outputs[c] >= 0
    ## The ids that a worker describes are distinct.
    ids = outs === nothing ? Int32[] : Int32[number!(workspace, out.id) for out in outs]
    same = had && outs !== nothing && length(before) == length(outs) &&
        all(((v, out),) -> engine.id[engine.number[v]] == out.id && engine.value_type[v] === typeof(out.value) &&
            isequal(engine.value_members[v], out.members) && engine.value_eager[v] == out.eager, zip(before, outs))
    ## Each value that `c` gives again keeps its key, found among the claims of its id, and joins
    ## the chain of the values of `c` again; the values still marked -1 leave.
    foreach(v -> engine.next_value[v] = -1, before)
    engine.first_value[c], last = 0, Int32(0)
    for (x, out) in zip(ids, something(outs, ()))
        v = engine.claims[x]
        while v != 0 && engine.maker[v] != c
            v = engine.next_claim[v]
        end
        v == 0 && (v = value!(workspace, c, x))
        revision = hash(hash(out.id), engine.result[c])
        revision == engine.value_revision[v] || place!(workspace, c, v, out.value, revision)
        engine.value_type[v] = typeof(out.value)
        engine.type_number[v] = type_number!(workspace, typeof(out.value))
        engine.value_label[v] = out.label
        engine.value_members[v] = out.members
        engine.value_eager[v] = out.eager
        metadata!(workspace, v, out.metadata)
        last == 0 ? (engine.first_value[c] = v) : (engine.next_value[last] = v)
        engine.next_value[v], last = 0, v
    end
    for v in before
        engine.next_value[v] == -1 && (push!(ids, engine.number[v]); released!(workspace, v))
    end
    engine.x[c] in ids || push!(ids, engine.x[c])
    engine.outputs[c] = outs === nothing ? -1 : length(outs)
    ## The conflicts of `c`, and of each other computation that gives one of these ids, follow from
    ## their results now. `c` itself gives versions of `ids`; another changes only when its
    ## conflicts do.
    moved = Pair{Int32,Vector{Int32}}[Int32(c) => ids]
    for x in ids
        for other in claimers(engine, x)
            (other == c || any(m -> m.first == other, moved)) && continue
            conflicted!(workspace, other) || continue
            push!(moved, other => unique!(Int32[[engine.number[v] for v in values_of(engine, other)]; engine.x[other]]))
        end
    end
    conflicted!(workspace, c)
    for (k, xs) in moved
        given = sort!(versions_given(workspace, k))
        for x in xs
            had = engine.latest[x] != 0
            unversion!(engine, x, k)
            insorted(x, given) && version!(engine, x, k)
            if had != (engine.latest[x] != 0)
                push!(joined, (x, engine.origin[k], engine.latest[x] != 0))
            end
            write!(workspace, x)
            ## The group processes that take this value take its latest version now.
            foreach(group -> input!(workspace, group, x), collect(engine.takers[x]))
        end
    end
    ## The calls of the versions of another computation follow its conflicts.
    for (k, xs) in Iterators.drop(moved, 1)
        refresh!(workspace, k, xs)
    end
    return same ? Int32[] : ids, joined
end

# The computations whose values have the id with the number `x`.
claimers(engine::Engine, x::Integer) = (engine.maker[v] for v in Chain(engine.next_claim, engine.claims[x]))

# The keys of the values of the computation `c`, and the calls that take them.
values_of(engine::Engine, c::Integer) = Chain(engine.next_value, engine.first_value[c])
calls_of(engine::Engine, c::Integer) = Chain(engine.next_call, engine.first_call[c])

# A new value of `c` with the number `x`, among the claims of its id.
function value!(workspace::Workspace, c::Integer, x::Int32)::Int32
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
function released!(workspace::Workspace, v::Int32)::Nothing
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
    metadata!(workspace, v, nothing)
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
function place!(workspace::Workspace, c::Integer, v::Int32, value, revision::UInt64)::Nothing
    engine = workspace.engine
    engine.value_revision[v] == 0 || forget!(workspace, engine.value_type[v], engine.value_revision[v], c)
    engine.value_revision[v] = revision
    engine.held[v] = value
    place = store(workspace, typeof(value))
    place === nothing || (push!(workspace.writes, Write(place, typeof(value), revision, value, c, v)); push!(workspace.unwritten, v))
    return nothing
end

"""
    metadata!(workspace, v, values)

Make `values` the metadata of the value `v`, or none with `nothing`. The column of a metadata name
holds the types of all its values: a value of another type gives the column a wider element type,
such as `Union{Missing,Int,Float64}`.
"""
function metadata!(workspace::Workspace, v::Integer, values::Union{Nothing,AbstractDict{Symbol}})::Nothing
    engine = workspace.engine
    for (name, value) in something(values, ())
        value === missing && continue
        column = get(engine.metadata, name, nothing)
        column === nothing && (engine.metadata[name] = column = Column{Union{Missing,typeof(value)}}(missing))
        metadata!(engine, name, column, v, value)
    end
    for (name, column) in engine.metadata
        (values === nothing || !haskey(values, name)) && column[v] !== missing && (column[v] = missing)
    end
    return nothing
end

# The value `value` of the metadata `name` of `v` goes to its column, which takes a wider type when
# `value` does not fit. A method of its own, so that the type of the column is known in it.
function metadata!(engine::Engine, name::Symbol, column::Column{T}, v::Integer, value)::Nothing where {T}
    value isa T || (engine.metadata[name] = column = convert(Column{Union{T,typeof(value)}}, column))
    column[v] = value isa Vector ? copy(value) : value
    return nothing
end

"""
    conflicted!(workspace, c) -> Bool

Make the conflicts of `c` follow the results of the computations that give its ids (see
[`given!`](@ref)), with their message in the errors of the workspace. Returns whether they changed.
"""
function conflicted!(workspace::Workspace, c::Integer)::Bool
    engine = workspace.engine
    conflict(x, other) = other != c &&
        (engine.x[c] != x && engine.x[other] != x || engine.depth[other] == engine.depth[c])
    ## Without a conflict, which is the usual case, nothing is allocated.
    found, messages = nothing, nothing
    for v in values_of(engine, c)
        x = engine.number[v]
        for other in claimers(engine, x)
            conflict(x, other) || continue
            found = push!(something(found, Int32[]), x)
            messages = push!(something(messages, String[]), engine.x[other] == x ?
                "two calls of process give a version of \"$(engine.id[x])\" at the same depth: change the id or the type of the result of one of them" :
                "the item \"$(engine.id[x])\" also comes from \"$(subject(workspace, other))\"")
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
    return AbstractDataSourceItem[workspace.engine.source_item[number(workspace, y)] for y in item]
end

# The numbers of the ids of which `c` gives a version: those of its values that are in no
# conflict, or, for a computation without a result or with only values in conflict, the value whose
# version it takes.
function versions_given(workspace::Workspace, c::Integer)::Vector{Int32}
    engine = workspace.engine
    engine.outputs[c] < 0 && return Int32[engine.x[c]]
    conflicts = get(engine.conflicts, c, ())
    kept = Int32[engine.number[v] for v in values_of(engine, c) if !(engine.number[v] in conflicts)]
    return isempty(kept) && !isempty(conflicts) ? Int32[engine.x[c]] : kept
end

# The computations of the versions of the item with the number `x`, the latest first, in the order
# of their depth.
versions(engine::Engine, x::Integer) = Links(engine.latest, engine.older)[x]

# Add `c` to the versions of `x`, in the order of their depth, or remove it.
function version!(engine::Engine, x::Int32, c::Integer)::Nothing
    found = versions(engine, x)
    at = length(found) + 1
    for (n, v) in enumerate(found)
        engine.depth[v] <= engine.depth[c] && (at = n; break)
    end
    isempty(found) && (engine.items_count += 1)
    if at == 1
        isempty(found) || pushfirst!(get!(Vector{Int32}, engine.older, x), engine.latest[x])
        engine.latest[x] = c
    else
        insert!(get!(Vector{Int32}, engine.older, x), at - 1, c)
    end
    return nothing
end
function unversion!(engine::Engine, x::Int32, c::Integer)::Nothing
    c in versions(engine, x) || return nothing
    delete!(Links(engine.latest, engine.older), x, c)
    engine.latest[x] == 0 && (engine.items_count -= 1)
    return nothing
end

"""
    write!(workspace, x)

Make the cells of the item with the number `x` follow its versions: the key of its latest value that
has a result, its label, type and source item. Windows and scripts see the item change at the next
publish.
"""
function write!(workspace::Workspace, x::Int32)::Nothing
    engine = workspace.engine
    v = output(workspace, x)
    version = engine.latest[x]
    engine.value[x] = v
    ## Before its read has a result, a source item, or the source, has the label that the source
    ## gives it.
    item = engine.source_item[x]
    engine.label[x] = v != 0 ? engine.value_label[v] : item isa AbstractDataSourceItem ? label(item) :
        item isa Vector{String} ? label(workspace.source) : engine.id[x]
    engine.type[x] = v == 0 ? Any : engine.value_type[v]
    engine.source[x] = version == 0 ? 0 : engine.origin[last(versions(engine, x))]
    push!(workspace.changed, x)
    rooted!(workspace, x)
    return nothing
end

"""
    refresh!(workspace, c, ids)

Add, change or release the calls of the versions of the values `ids`, by their numbers, that `c`
gives, after their versions changed (see [`calls!`](@ref)). Also make each value whose latest
version is a group hold the members of that version, and a member that names a source item stands
for the values that it gives.
"""
function refresh!(workspace::Workspace, c::Integer, ids::Vector{Int32})::Nothing
    engine = workspace.engine
    for x in ids
        calls!(workspace, x, c)
        named = engine.value_members[output(workspace, x)]
        ## A value that is not a group, and was not one, has no members to follow.
        (named === nothing || isempty(named)) && !haskey(engine.members, x) && continue
        held = named === nothing ? Int32[] : Int32[number!(workspace, m) for m in named]
        before = get(engine.members, x, Int32[])
        ## A member that names a source item stands for the values that it gives.
        values_of(ids) = Int32[v for m in ids for v in (engine.read[m] != 0 ? values(workspace, m) : (m,))]
        foreach(v -> membership!(workspace, v, x, false), setdiff(values_of(before), values_of(held)))
        foreach(m -> delete!(engine.parents, m, x), setdiff(before, held))
        ## An id that names no source item yet may name one later, when the source reports it.
        foreach(m -> x in engine.parents[m] || push!(engine.parents, m, x), held)
        isempty(held) ? delete!(engine.members, x) : (engine.members[x] = held)
        ## A group process that takes the members of `x` in its place takes its members now.
        for group in collect(engine.takers[x])
            engine.taken[group].versions[x].edge == 0 || continue
            foreach(member -> input!(workspace, group, member, 1), setdiff(held, before))
            foreach(member -> input!(workspace, group, member, -1), setdiff(before, held))
        end
        ## The member calls in `x` take its latest version.
        foreach(v -> membership!(workspace, v, x, true), values_of(held))
    end
    return nothing
end

"""
    membership!(workspace, x, group, holds)

Make the value `x` a member of `group`, both by their numbers, with the member calls of its
versions, or with `holds = false` no longer one.
"""
function membership!(workspace::Workspace, x::Int32, group::Int32, holds::Bool)::Nothing
    engine = workspace.engine
    if holds != (group in engine.groups[x])
        holds ? push!(engine.groups, x, group) : delete!(engine.groups, x, group)
        push!(workspace.changed, x)
        holds || recount!(workspace, engine.id[group], engine.id[x], false)
        shown!(workspace, x)
        rooted!(workspace, x)
        ## The members of `x` that `group` also holds show under `group` only through `x` now.
        for m in get(engine.members, x, ()), v in (engine.read[m] != 0 ? values(workspace, m) : (m,))
            group in engine.groups[v] && shown!(workspace, v)
        end
    end
    for version in versions(engine, x)
        holds ? member!(workspace, x, version, group) : release!(workspace, call(engine, MEMBER, x, version, group))
    end
    return nothing
end

# The call of `kind` that takes the version of `x` that `c` gives, for the group `group`, or 0.
function call(engine::Engine, kind::UInt8, x::Integer, c::Integer, group::Integer=0)::Int32
    for call in calls_of(engine, c)
        engine.kind[call] == kind && engine.x[call] == x && engine.group[call] == group && return call
    end
    return Int32(0)
end

"""
    call!(workspace, kind, x, c, argument, group=0, group_value=0)

The call of `kind` that takes the value `argument`, the version of `x` that `c` gives: a new
computation, or the one that exists, stale when it takes another value now. A new call is a version
of `x` one deeper than `c`, without a result. A call runs without being asked when the value that it
takes is [`eager`](@ref); the calls made during the scan wait for its end.
"""
function call!(workspace::Workspace, kind::UInt8, x::Int32, c::Integer, argument::Integer, group::Integer=0, group_value::Integer=0)::Nothing
    engine = workspace.engine
    found = call(engine, kind, x, c, group)
    wanted = engine.value_eager[argument] ? BACKGROUND_ITEM : 0x00
    if found != 0
        source_scan_running(workspace) || engine.want[found] == wanted || want!(engine, found, wanted)
        ## A group process takes the members that its group has now, and a member process reads
        ## the computation of the group value that it takes: the edge of its inputs that is not
        ## the one to `c`.
        kind == GROUP && members!(workspace, found, Int32[number!(workspace, m) for m in something(engine.value_members[argument], ())])
        if kind == MEMBER
            skipped = false
            for e in input_edges(engine, found)
                engine.edge_input[e] == c && !skipped && (skipped = true; continue)
                engine.edge_input[e] == engine.maker[group_value] || retarget!(engine, e, engine.maker[group_value])
            end
        end
        (engine.argument[found], engine.group_value[found]) == (argument, group_value) && return nothing
        engine.argument[found], engine.group_value[found] = argument, group_value
        stale!(workspace, found)
        return nothing
    end
    found = computation!(workspace, kind, x)
    engine.input[found], engine.argument[found], engine.group[found], engine.group_value[found] = c, argument, group, group_value
    engine.depth[found], engine.origin[found] = engine.depth[c] + 1, engine.origin[c]
    engine.next_call[found], engine.first_call[c] = engine.first_call[c], found
    edge!(engine, c, found)
    kind == MEMBER && edge!(engine, engine.maker[group_value], found)
    wanted == 0 || source_scan_running(workspace) || want!(engine, found, wanted)
    kind == GROUP && members!(workspace, found, Int32[number!(workspace, m) for m in something(engine.value_members[argument], ())])
    given!(workspace, found, nothing)
    return nothing
end

"""
    release!(workspace, c)

Release a computation of the pipeline, with the calls that take its versions: its values leave the
workspace, and the stores forget them.
"""
function release!(workspace::Workspace, c::Integer)::Nothing
    c == 0 && return nothing
    engine = workspace.engine
    while engine.first_call[c] != 0
        release!(workspace, engine.first_call[c])
    end
    ids, joined = given!(workspace, c, Out[])
    for (x, read_id, holds) in joined, group in collect(engine.parents[read_id])
        membership!(workspace, x, group, holds)
    end
    for x in versions_given(workspace, c)
        unversion!(engine, x, c)
        write!(workspace, x)
    end
    unversion!(engine, engine.x[c], c)
    write!(workspace, engine.x[c])
    haskey(engine.taken, c) && members!(workspace, c, nothing)
    delete!(engine.conflicts, c)
    ## The call leaves the calls of its input.
    input = engine.input[c]
    if input != 0
        if engine.first_call[input] == c
            engine.first_call[input] = engine.next_call[c]
        else
            at = engine.first_call[input]
            while engine.next_call[at] != c
                at = engine.next_call[at]
            end
            engine.next_call[at] = engine.next_call[c]
        end
    end
    remove!(workspace, c)
    return nothing
end

"""
    calls!(workspace, x, c)

Add, change or release the calls of `process` for the version `v` of the value `x`, by its number,
that `c` gives: `process(project, v)`; `process(project, v, members)` when `v` is a group; and
`process(project, v, group)` for each group of `x`. Each call exists when a method of the project
takes the types of its arguments.
"""
function calls!(workspace::Workspace, x::Int32, c::Integer)::Nothing
    engine = workspace.engine
    v = output(workspace, c, x)
    found = engine.process_methods[engine.type_number[v]]
    found.alone ? call!(workspace, PROCESS, x, c, v) : release!(workspace, call(engine, PROCESS, x, c))
    found.member_type !== nothing && engine.value_members[v] !== nothing ? call!(workspace, GROUP, x, c, v) :
        release!(workspace, call(engine, GROUP, x, c))
    foreach(group -> member!(workspace, x, c, group), collect(engine.groups[x]))
    return nothing
end

"""
    member!(workspace, x, c, group)

Add, change or release the member call `process(project, v, g)` of the version `v` of `x` that `c`
gives, where `g` is the latest version of `group` that does not come from the result of the call
(see [`latest`](@ref)). `x` and `group` are numbers of ids. A version that a member call of `group`
gives has no member call of `group`: each would give a later version of the last one, as long as
the two are not `isequal`.
"""
function member!(workspace::Workspace, x::Int32, c::Integer, group::Int32)::Nothing
    engine = workspace.engine
    v = output(workspace, c, x)
    found = engine.process_methods[engine.type_number[v]]
    existing = call(engine, MEMBER, x, c, group)
    engine.kind[c] == MEMBER && engine.group[c] == group && return release!(workspace, existing)
    ## Without a computation to release and without a method of `process` that may take the value
    ## and a group, there is no call: the latest version of the group is not needed.
    existing == 0 && !found.with_group && return nothing
    taken = output(workspace, latest(workspace, group; T=Any, skip=existing), group)
    takes(found, engine.value_type[taken]) ? call!(workspace, MEMBER, x, c, v, group, taken) : release!(workspace, existing)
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
    for version in versions(engine, x)
        if skip == 0 || !reads(workspace, version, skip)
            T === nothing && return version
            v = output(workspace, version, x)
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
# value of another computation (see `given!`).
function output(workspace::Workspace, c::Integer, x::Integer)::Int32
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
output(workspace::Workspace, x::Integer)::Int32 = output(workspace, latest(workspace, Int32(x); T=Any), x)

"""
    members!(workspace, c, ids)

Make a group process take the values of the members `ids`, by their numbers, in their order, of the
type `T` of its member values. `nothing` takes none, for a group process that leaves. It changes
nothing when the group process takes these members already, and else takes the time of the number
of members.
"""
function members!(workspace::Workspace, c::Integer, ids::Union{Nothing,Vector{Int32}})::Nothing
    engine = workspace.engine
    before = get(engine.taken, c, nothing)
    T = ids === nothing ? nothing : engine.process_methods[engine.type_number[engine.argument[c]]].member_type
    before !== nothing && before.T == T && isequal(before.root, ids) && return nothing
    ## Leave every value that it takes, also those that it took after it got its members.
    for (x, taken) in something(before, (; versions=Dict())).versions
        delete!(engine.takers, x, c)
        taken.edge == 0 || unlink!(engine, taken.edge)
    end
    delete!(engine.taken, c)
    ids === nothing && return nothing
    ## The order of the members counts in the revision, as the values do; the ids, which stay the
    ## same in the next session, make it.
    engine.taken[c] = Taken(T, ids, Dict(), hash(String[engine.id[x] for x in ids]))
    foreach(x -> input!(workspace, c, x, 1), ids)
    stale!(workspace, c)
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
    versions, found, seen = engine.taken[c].versions, Pair{Int32,Int32}[], Set{Int32}()
    function visit(x)
        (x in seen || !haskey(versions, x)) && return
        push!(seen, x)
        versions[x].edge == 0 ? foreach(visit, get(engine.members, x, Int32[])) : push!(found, x => engine.edge_input[versions[x].edge])
        foreach(visit, values(workspace, x))
    end
    foreach(visit, engine.taken[c].root)
    return found
end

"""
    input!(workspace, group, x, change=0)

Follow the value with the number `x` among the values that the group process `group` takes, after
its versions changed, or after one more (`change` 1) or one fewer (`change` -1) of the ids above it
lead to it. The group process takes the latest version of the type `T` of its member values that
does not come from its own result (see [`latest`](@ref)), or a later version that did not run yet
but will: it is queued or runs, or it failed, and the group fails with it. A source item stands for
the values that it gives, and for its read while that will run, and a group without such a version
stands for its members. The revision of the group process follows the revisions of what it takes;
when it changes, the group process is stale.
"""
function input!(workspace::Workspace, group::Integer, x::Int32, change::Int=0)::Nothing
    engine = workspace.engine
    taken = engine.taken[group]
    before = get(taken.versions, x, (edge=Int32(0), term=UInt64(0), paths=Int32(0)))
    taken_before = before.edge == 0 ? Int32(0) : engine.edge_input[before.edge]
    paths, after = before.paths + change, Int32(0)
    runs(other) = engine.state[other] == ERRORED || engine.state[other] in (MISSING, STALE) && (engine.running[other] || engine.queued[other] != 0)
    read = engine.read[x]
    if paths > 0
        for version in versions(engine, x)
            if !reads(workspace, version, group)
                v = output(workspace, version, x)
                (v == 0 ? runs(version) : engine.value_type[v] <: taken.T) && (after = version; break)
            end
        end
        after == 0 && read != 0 && runs(read) && (after = read)
    end
    ## The id, which stays the same in the next session, makes the revision.
    term = after == 0 ? UInt64(0) : hash(hash(engine.id[x]), engine.result[after])
    taken.revision += term - before.term
    ## The edge of the group process follows the version that it takes.
    edge = before.edge
    if after == 0
        edge == 0 || (unlink!(engine, edge); edge = Int32(0))
    elseif edge == 0
        edge = edge!(engine, after, group; weak=true)
    elseif taken_before != after
        retarget!(engine, edge, after)
    end
    if paths > 0
        taken.versions[x] = (edge, term, paths)
        before.paths > 0 || push!(engine.takers, x, group)
    else
        delete!(taken.versions, x)
        delete!(engine.takers, x, group)
    end
    term == before.term && after == taken_before || stale!(workspace, group)
    ## A group without a version to take stands for its members.
    stands(found, count) = count > 0 && found == 0
    stands(taken_before, before.paths) == stands(after, paths) ||
        foreach(member -> input!(workspace, group, member, stands(after, paths) ? 1 : -1), get(engine.members, x, Int32[]))
    read != 0 && (before.paths > 0) != (paths > 0) &&
        foreach(v -> v == x || input!(workspace, group, v, paths > 0 ? 1 : -1), values(workspace, x))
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
# of `process` say about it.
type_number!(workspace::Workspace, T::Type)::Int32 = get!(workspace.engine.type_numbers, T) do
    push!(workspace.engine.process_methods, ProcessMethods(workspace.project, T))
    Int32(length(workspace.engine.process_methods))
end
