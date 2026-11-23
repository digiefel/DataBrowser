# The pipeline of a project is the calls of its code: `read` for each source item, and `process` for
# every value that a call gives. The workspace runs each call as a computation of its *catalog*, a
# table that holds the state of each computation (missing, stale, current or failed) and the
# computations that it reads ([`Catalogs.jl`](../Catalogs.md)). The table [`Calls`](@ref) gives the
# computation of each call.
# The workspace *holds* a computation to keep it in the catalog, and *wants* it, with a priority, so
# that a worker runs it, and runs it again when it is *stale*: when its code, an input or the
# computation itself changed since it ran. A window or a script that reads a computation *requests*
# it: a worker runs it ahead of the wanted computations, until it has a result.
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
# Each call keeps its result, also in the cache, but gives no version of that id; a call whose
# values are all in such a conflict stands for the version that it takes, as a call without a
# result does. The status panel of the browser shows the conflict next to both calls. When one of
# them no longer gives the id, the other gives its version again, without running.
#
# A group process also fails when it takes a version of a member that a member process with the
# same group gave: each would give a later version of the other without end. To fix any of these,
# change the type or the id that one of the methods returns.
#
# Besides the reads of the source items, the workspace reads the source itself: the *source group*,
# the [`SourceGroup`](@ref) of the whole source, whose members are all the source items.
#
# A computation fails when it gives one id twice. Like any failure, a failed computation gives no
# values, the status panel of the browser shows the error next to it, and the cache saves the
# failure.
#
# A group is a value with members: [`members`](@ref) gives their ids. Each of these ids names a
# value, or a source item, which stands for the values that it gives: a group that a source item
# gives can name the source items that it holds, and holds the items read from them. A group process
# takes the values of its members of the type `T` that its method takes: for each member, its latest
# version of type `T`, in the order of the members. A member that is a group with no value of type
# `T` gives the values of type `T` of its own members instead, and so on below them. The workspace
# reads `T` from the signature of the method, and asks again when the code changes.
#
# A group process reads the computations of the versions that it takes, so it runs after all of
# them, and again when one of them gives a later version. It also takes a later version that did not
# run yet but will: one that is wanted or requested, and does not read a failed computation. A
# `process` that nothing wants does not run for its group: the group takes the version before it,
# and runs again when a window or a script asks for that `process`. When the latest version of a
# member fails, the group takes the version before it; a member whose read fails is left out until
# the read runs again. When a member gets a later version, the workspace changes what the group
# takes for that member alone, and the revision of the group follows from a sum over its members, so
# that the change takes the same time whatever the number of members.
#
# Windows come first: the computations of the values that a window shows run before all others (see
# [`Bookkeeper.jl`](Bookkeeper.md)). Reads always run in the background. The calls of `process` run
# in the background only with the option `background_processing` of `open_workspace`, which is off
# by default. Without `background_processing`, they run only when a window or a script asks for
# them.
#
# When a workspace opens again, the cache gives back the values of each computation, with their
# metadata and labels, and its revision; a computation whose revision is the saved one is current
# without running. The results themselves come from the stores ([`Evaluate.jl`](Evaluate.md)).
#
# The values under one metadata name can have several types. When `a/1` gives `temperature = 300`,
# an `Int`, and `a/2` gives `temperature = 300.5`, a `Float64`, the column `temperature` of the
# table `items` holds both, with the element type `Union{Missing,Int,Float64}`, whatever the order
# in which the two calls finish.
#
# Changes reach the pipeline from three places:
#
# ```text
#     the scan, the source watcher            ─▶ source!, remove_source_item!, apply!   reads
#     the bookkeeper, when a computation ends ─▶ finished!                              the calls that take its values
#     a code change                           ─▶ check_code! (Evaluate.jl)
# ```
#
# When you edit a `process` method, the computations that call it become stale. They run again when
# a window shows their value or a script reads it, or in the background with
# `background_processing=true`. When you edit a `label`, `id`, `members` or `metadata` method, the
# computations that give values of its type take these values from their stores, without running,
# and compute their labels, ids, members and metadata again; a computation whose store no longer has
# one of them runs again.
#
# Each function on this page runs inside `@lock catalog.lock` while it changes the catalog, so that a
# window never sees half a change. When the change is complete, the workspace calls `publish!`,
# which forgets what the workspace kept for removed computations and tells the windows that
# something changed.

# The number of versions after which the next call of an id fails, because its results keep
# changing.
const MAX_VERSIONS = 100

# ## Calls

"""
    setindex!(calls::Calls, value::Computation, call)

Make `value` the computation of `call`. A new call adds its computation to the catalog, which is
current at once when the cache saved its result. A read gives the first version of its source item,
and a call of `process` gives a version one deeper than the version that it takes; until it has a
result, it is a version of that value, without a result. A group process takes the values of the
members of the group.
"""
function Base.setindex!(calls::Calls{Workspace}, value::Computation, call::NTuple{4,Int32})
    workspace = calls.workspace
    catalog, items = workspace.catalog, workspace.items
    held = call[1] == GROUP ? Int32[number!(workspace, m) for m in items.values.members[value.args[2]]] : Int32[]
    computation = get(calls, call, nothing)
    if computation !== nothing
        isequal(catalog[computation], value) || replace!(catalog, computation, value)
        call[1] == GROUP && members!(workspace, computation, held)
        return calls
    end
    computation = add!(catalog, value)
    read, taken = call[1] == READ, ComputationKey(call[3])
    read ? (calls.reads[call[2]] = computation) :
        push!(get!(Vector{Tuple{Int32,Int32,Int32,ComputationKey}}, calls.processes, taken), (call[1], call[2], call[4], computation))
    numbers!(workspace, computation, call[2], read ? call[2] : source(workspace, taken))
    hold!(catalog, computation)
    write!(items, items.computations.depth, computation.index, read ? 0 : items.computations.depth[taken] + 1)
    ## Reads come first. During a scan, the cache restores what it can first: the scan wants the
    ## calls of `process` when it ends.
    if read
        want!(catalog, computation, SOURCES_FIRST)
    elseif workspace.background_processing && !source_scan_running(workspace)
        want!(catalog, computation, BACKGROUND_ITEM)
    end
    call[1] == GROUP && members!(workspace, computation, held)
    restore!(workspace, computation) || finished!(workspace, computation, nothing)
    return calls
end

"""
    delete!(calls::Calls, call)

Release the computation of `call`: its values leave the workspace, and the cache forgets them.
"""
function Base.delete!(calls::Calls{Workspace}, call::NTuple{4,Int32})
    computation = get(calls, call, nothing)
    computation === nothing && return calls
    release!(calls.workspace, computation)
    if call[1] == READ
        delete!(calls.reads, call[2])
    else
        found = filter!(!=((call[1], call[2], call[4], computation)), calls.processes[ComputationKey(call[3])])
        isempty(found) && delete!(calls.processes, ComputationKey(call[3]))
    end
    return calls
end

# ## Source items

"""
    source!(workspace, source_item)

Add the read of a source item that the source reports for the first time. A source item that has a
read already gets a new computation when it changed, or when it has no *fingerprint*, the value
that a source gives to tell whether a source item changed, such as the modification time of a file.
"""
function source!(workspace::Workspace, source_item::AbstractDataSourceItem)::Nothing
    call = (READ, number!(workspace, id(source_item)), Int32(0), Int32(0))
    found = get(workspace.calls, call, nothing)
    ## A source item without a fingerprint may have changed whenever it is reported.
    found !== nothing && fingerprint(source_item) !== nothing &&
        isequal(fingerprint(workspace.catalog[found].args[3]), fingerprint(source_item)) && return nothing
    workspace.calls[call] = Computation(read, (workspace.project, workspace.source, source_item), (;))
    return nothing
end

"""
    source_group!(workspace, ids)

Make the [`SourceGroup`](@ref) of the source hold the source items `ids`, in their order.
"""
function source_group!(workspace::Workspace, ids::Vector{String})::Nothing
    workspace.calls[(READ, number!(workspace, id(workspace.source)), Int32(0), Int32(0))] =
        Computation(SourceGroup, id(workspace.source), label(workspace.source), ids)
    return nothing
end

"""
    remove_source_item!(workspace, source_item_id)

Remove a source item that the source no longer has, with its read: its values leave the workspace,
the groups and the selection.
"""
function remove_source_item!(workspace::Workspace, read_id::String)::Nothing
    x = number(workspace, read_id)
    call = (READ, x, Int32(0), Int32(0))
    haskey(workspace.calls, call) || return nothing
    delete!(workspace.calls, call)
    ## The group processes that take it no longer take its read.
    foreach(group -> input!(workspace, group, x), copy_of(workspace.takers, x))
    return nothing
end

"""
    apply!(workspace, changes::SourceChanges)

Apply one batch of changes that the source watcher reported: the source items that were removed,
and the source items that are new or changed (the field `upserts`). The source group follows them.
"""
function apply!(workspace::Workspace, changes::SourceChanges)::Nothing
    foreach(source -> remove_source_item!(workspace, source), changes.removals)
    foreach(source_item -> source!(workspace, source_item), changes.upserts)
    ## TODO: this takes the time of the number of source items, for each batch of changes.
    found = get(workspace.calls, (READ, number(workspace, id(workspace.source)), Int32(0), Int32(0)), nothing)
    found === nothing ||
        source_group!(workspace, union(setdiff(workspace.catalog[found].args[3], changes.removals), String[id(x) for x in changes.upserts]))
    return nothing
end

"""
    values(workspace, source_item) -> Vector{Int32}

The numbers of the values of a source item, by its number: the values that reading it gives, and
the new values that the calls of `process` give from them, at any depth. Until its read has a
result, the source item is a value of its own.
"""
function Base.values(workspace::Workspace, read_id::Int32)::Vector{Int32}
    outputs, numbers = workspace.items.computations.outputs, workspace.items.values.number
    read = get(workspace.calls, (READ, read_id, Int32(0), Int32(0)), Catalogs.NOWHERE)
    found = Int32[numbers[value] for value in something(outputs[read], ())]
    outputs[read] === nothing && read in get(workspace.versions, read_id, ()) && push!(found, read_id)
    function add(call)
        for value in something(outputs[get(workspace.calls, call, Catalogs.NOWHERE)], ())
            numbers[value] in found || push!(found, numbers[value])
        end
    end
    ## `found` grows while the loop walks it, so the loop reaches the new values too.
    for x in found, version in get(workspace.versions, x, ())
        add((PROCESS, x, version.index, Int32(0)))
        add((GROUP, x, version.index, Int32(0)))
        foreach(group -> add((MEMBER, x, version.index, group)), get(workspace.groups, x, ()))
    end
    return found
end

# ## Values and their versions

"""
    Given

One value that a computation of the pipeline gives: its [`ItemKey`](@ref), id, type and label, the
ids of its members when it is a group, and its revision, under which the store of its type keeps it
(see [`value_revision`](@ref)). [`given!`](@ref) writes them in the cells of the value.
"""
const Given = @NamedTuple{key::ItemKey, id::String, type::Type, label::String,
    members::Union{Nothing,Vector{String}}, revision::UInt64}

"""
    finished!(workspace, computation, outputs)

Make `outputs` the values that a computation of the pipeline gives, each a [`Given`](@ref), and
add, change or release the calls that take them. `nothing` stands for a computation without a
result, which did not run yet or failed. The bookkeeper calls `finished!` when the computation
finishes, and so does `restore!` when the cache saved its result.
"""
function finished!(workspace::Workspace, computation::ComputationKey, outputs::Union{Nothing,Vector{Given}})::Nothing
    ids, joined = @timed_dbg "finished.given!" given!(workspace, computation, outputs)
    @timed_dbg "finished.refresh!" refresh!(workspace, computation, ids)
    ## The groups that name a source item hold the values that it gives now, and so do the group
    ## processes that take it.
    for (x, read_id, holds) in something(joined, ())
        for group in copy_of(workspace.parents, read_id)
            membership!(workspace, x, group, holds)
        end
        x == read_id && continue
        for group in copy_of(workspace.takers, read_id)
            input!(workspace, group, x, holds ? 1 : -1)
        end
    end
    return nothing
end

"""
    given!(workspace, computation, outputs) -> (ids, joined)

Make `outputs` the values of `computation`, each a version of its id at the depth of
`computation`, unless it conflicts with the value of another computation. Two computations conflict
on an id that they both give when neither takes a version of it, as two reads that give one id, or
when they give versions of it at the same depth. Each of them keeps its results, but gives no
version of the ids in conflict, and the status of the workspace shows the conflict next to it; a
computation that gives only such ids counts as a computation without a result. The conflict is a
property of the results, so it does not depend on the order in which the computations finish, and
it ends when one of them no longer gives the id.

With `outputs = nothing`, for a computation without a result, `computation` is a version of the
value whose version it takes: for a read, the source item itself, with its id. The table `items`
forgets the metadata of the ids that `computation` no longer gives. The stores forget the values
that `computation` no longer gives with the same revision. Returns the numbers of the values whose
versions changed, or none when `computation` gives values of the same ids, types and members as
before; and `joined`, for each value that got its first version or lost its last, its number, the
number of its source item and whether it has a version now, or `nothing` when there is none.
"""
function given!(workspace::Workspace, computation::ComputationKey, outputs::Union{Nothing,Vector{Given}})
    joined::Union{Nothing,Vector{Tuple{Int32,Int32,Bool}}} = nothing
    items, values = workspace.items, workspace.items.values
    given, before = something(outputs, ()), items.computations.outputs[computation]
    numbers = Int32[number!(workspace, output.id) for output in given]
    ids = Int32[]
    for value in something(before, ()); values.number[value] in ids || push!(ids, values.number[value]); end
    for x in numbers; x in ids || push!(ids, x); end
    version_of(workspace, computation) in ids || push!(ids, version_of(workspace, computation))
    for x in ids
        claims = filter!(!=(computation), get!(Vector{ComputationKey}, workspace.claims, x))
        x in numbers && push!(claims, computation)
        isempty(claims) && delete!(workspace.claims, x)
    end
    ## Whether the computation gives values of the same ids, types and members as before.
    same = before !== nothing && outputs !== nothing && length(before) == length(given) &&
        all(((a, b),) -> values.id[a] == b.id && values.type[a] == b.type && isequal(values.members[a], b.members), zip(before, given))
    ## The table `items` forgets the metadata of the ids that the computation no longer gives. The
    ## stores forget the values that it gave before, unless it gives them again with the same
    ## revision.
    for value in something(before, ())
        any(found -> found.key == value, given) || store!(items, value, Dict{Symbol,Any}())
        any(found -> (found.type, found.revision) == (values.type[value], values.revision[value]), given) ||
            forget!(workspace, values.type[value], values.revision[value])
    end
    for (output, x) in zip(given, numbers)
        write!(items, values.id, output.key.index, output.id)
        write!(items, values.number, output.key.index, x)
        write!(items, values.type, output.key.index, output.type)
        write!(items, values.type_number, output.key.index, type_number!(workspace, output.type))
        write!(items, values.label, output.key.index, output.label)
        write!(items, values.members, output.key.index, output.members)
        write!(items, values.revision, output.key.index, output.revision)
    end
    write!(items, items.computations.outputs, computation.index, outputs === nothing ? nothing : ItemKey[output.key for output in given])
    ## The conflicts of the computation, and of each other computation that gives one of these ids,
    ## follow from their results now. The computation itself gives versions of `ids`; another
    ## changes only when its conflicts do.
    moved = Pair{ComputationKey,Vector{Int32}}[computation => ids]
    others = ComputationKey[]
    for x in ids, other in get(workspace.claims, x, ())
        other == computation || other in others || push!(others, other)
    end
    for other in others
        conflicted!(workspace, other) && push!(moved, other => unique!(Int32[[values.number[value] for value in something(items.computations.outputs[other], ())]; version_of(workspace, other)]))
    end
    conflicted!(workspace, computation)
    for (c, xs) in moved, x in xs
        had = haskey(workspace.versions, x)
        versions = filter!(!=(c), get!(Vector{ComputationKey}, workspace.versions, x))
        x in versions_given(workspace, c) &&
            insert!(versions, something(findfirst(other -> items.computations.depth[other] > items.computations.depth[c], versions), length(versions) + 1), c)
        isempty(versions) && delete!(workspace.versions, x)
        if had == isempty(versions)
            joined === nothing && (joined = Tuple{Int32,Int32,Bool}[])
            push!(joined, (x, source(workspace, c), !isempty(versions)))
        end
        write!(workspace, x)
        ## The group processes that take this value take its latest version now.
        foreach(group -> input!(workspace, group, x), get(workspace.takers, x, ()))
    end
    ## The calls of the versions of another computation follow its conflicts.
    for (c, xs) in Iterators.drop(moved, 1)
        refresh!(workspace, c, xs)
    end
    return same ? Int32[] : ids, joined
end

"""
    conflicted!(workspace, computation) -> Bool

Make the conflicts of `computation` follow the results of the computations that give its ids (see
[`given!`](@ref)), with their message in the status of the workspace. Returns whether they changed.
"""
function conflicted!(workspace::Workspace, computation::ComputationKey)::Bool
    catalog, items, outputs = workspace.catalog, workspace.items, workspace.items.computations.outputs[computation]
    conflict(x, other) = other != computation &&
        (version_of(workspace, computation) != x && version_of(workspace, other) != x ||
         items.computations.depth[other] == items.computations.depth[computation])
    found, messages = nothing, String[]
    for value in something(outputs, ())
        x = items.values.number[value]
        claims = get(workspace.claims, x, nothing)
        at = claims === nothing ? nothing : findfirst(other -> conflict(x, other), claims)
        at === nothing && continue
        found === nothing && (found = Int32[])
        push!(found, x)
        push!(messages, version_of(workspace, claims[at]) == x ?
            "two calls of process give a version of \"$(items.values.id[value])\" at the same depth: change the id or the type of the result of one of them" :
            "the item \"$(items.values.id[value])\" also comes from \"$(subject(workspace, claims[at]))\"")
    end
    before = get(workspace.conflicts, computation, nothing)
    changed = something(found, ()) != something(before, ())
    found === nothing ? before === nothing || delete!(workspace.conflicts, computation) : (workspace.conflicts[computation] = found)
    ## A computation without a result keeps the message of its failure.
    if outputs !== nothing && found !== nothing
        workspace.errors = Base.PersistentDict(workspace.errors,
            computation => subject(workspace, computation) => "$(function_name(catalog[computation].f)) failed: " * join(messages, "\n"))
    elseif outputs !== nothing && haskey(workspace.errors, computation)
        workspace.errors = Base.delete(workspace.errors, computation)
    end
    return changed
end

# The numbers of the ids of which `computation` gives a version: those of its values that are in no
# conflict, or, for a computation without a result or with only values in conflict, the value whose
# version it takes.
function versions_given(workspace::Workspace, computation::ComputationKey)::Vector{Int32}
    outputs, numbers = workspace.items.computations.outputs[computation], workspace.items.values.number
    conflicts = get(workspace.conflicts, computation, ())
    outputs === nothing && return Int32[version_of(workspace, computation)]
    kept = Int32[numbers[value] for value in outputs if !(numbers[value] in conflicts)]
    return isempty(kept) && !isempty(conflicts) ? Int32[version_of(workspace, computation)] : kept
end

"""
    number!(workspace, id) -> Int32

The number of `id` in the table `items`: a new id takes the next number, which it keeps until the
workspace closes. The caller holds the catalog lock.
"""
function number!(workspace::Workspace, x::AbstractString)::Int32
    items = workspace.items
    found = get(items.index, x, Int32(0))
    found == 0 || return found
    found = items.count += Int32(1)
    x = String(x)
    @lock items.index_lock items.index[x] = found
    write!(items, items.columns.id, found, x)
    return found
end

# The number of `id` in the table `items`, or 0 when the workspace never saw it. The caller holds the
# catalog lock.
number(workspace::Workspace, x::AbstractString)::Int32 = get(workspace.items.index, x, Int32(0))

"""
    write!(workspace, x)

Make the cells of the item with the number `x` in the draft of the table `items` follow the
workspace: its latest version, label, type, the key and the revision of its value, groups and source
item. It also tells the trees whether the item is in no group (see [`rooted!`](@ref)). The caller
holds the catalog lock.
"""
function write!(workspace::Workspace, x::Int32)::Nothing
    items, columns = workspace.items, workspace.items.columns
    versions = get(workspace.versions, x, nothing)
    value = output(workspace, x)
    version = versions === nothing ? Catalogs.NOWHERE : versions[end]
    ## The cells that `select` shows: whether the workspace has the item, its label and groups,
    ## and a new result.
    shown = (columns.version[x] == Catalogs.NOWHERE) != (version == Catalogs.NOWHERE)
    write!(items, columns.version, x, version)
    ## Before its read has a result, a source item, or the source, has the label that the source
    ## gives it.
    read = get(workspace.calls, (READ, x, Int32(0), Int32(0)), nothing)
    shown |= write!(items, columns.label, x, value != NO_RESULT ? items.values.label[value] :
        read === nothing ? columns.id[x] : last(read_of(workspace.catalog[read])))
    shown |= write!(items, columns.groups, x, String[columns.id[group] for group in get(workspace.groups, x, ())])
    write!(items, columns.type, x, items.values.type[value])
    write!(items, columns.source, x, versions === nothing ? "" : columns.id[source(workspace, versions[1])])
    shown |= write!(items, columns.value, x, value)
    shown && push!(items.shown, x)
    rooted!(workspace, x)
    return nothing
end

"""
    store!(items, value, values) -> Bool

Replace the metadata of the value with the [`ItemKey`](@ref) `value` in the draft of `items` with
`values`, keeping a copy of each vector value, and return whether a cell changed. An item whose
value it is shows the change in `select`. The column of a metadata name holds the types of all its
values: a value of another type gives the column a wider element type, such as
`Union{Missing,Int,Float64}`. The caller holds the catalog lock.
"""
function store!(items::Items, value::ItemKey, values::AbstractDict{Symbol})::Bool
    for (name, value) in values
        value === missing && continue
        column = get(items.metadata, name, nothing)
        if column === nothing
            items.metadata[name] = Column{Union{Missing,typeof(value)}}(missing)
        elseif !(value isa eltype(column.empty.cells))
            ## A copy of each block, so that the published versions keep theirs.
            T = Union{eltype(column.empty.cells),typeof(value)}
            items.metadata[name] = Column{T}([Block{T}(items.draft, block.cells) for block in column.blocks],
                items.draft, Block{T}(0, column.empty.cells))
        end
    end
    changed = false
    for (name, column) in items.metadata
        changed |= write!(items, column, value.index, get(values, name, missing))
    end
    ## `select` shows the metadata of the value of an item.
    number = items.values.number[value]
    changed && number != 0 && items.columns.value[number] == value && push!(items.shown, number)
    return changed
end

"""
    refresh!(workspace, computation, ids)

Add, change or release the calls of the versions of the values `ids`, by their numbers, that
`computation` gives, after their versions changed (see [`calls!`](@ref)). Also make each value whose
latest version is a group hold the members of that version, and a member that names a source item
stands for the values that it gives.
"""
function refresh!(workspace::Workspace, computation::ComputationKey, ids::Vector{Int32})::Nothing
    for x in ids
        calls!(workspace, x, computation)
        named = workspace.items.values.members[output(workspace, x)]
        held = named === nothing ? Int32[] : Int32[number!(workspace, m) for m in named]
        before = get(workspace.members, x, Int32[])
        ## A value that is not a group, and was not one, has no members to follow.
        isempty(held) && isempty(before) && continue
        ## A member that names a source item stands for the values that it gives.
        values_of(ids) = Int32[v for m in ids for v in (haskey(workspace.calls, (READ, m, Int32(0), Int32(0))) ? values(workspace, m) : (m,))]
        foreach(v -> membership!(workspace, v, x, false), setdiff(values_of(before), values_of(held)))
        for m in setdiff(before, held)
            above = get(workspace.parents, m, Int32[])
            filter!(!=(x), above)
            isempty(above) && delete!(workspace.parents, m)
        end
        ## An id that names no source item yet may name one later, when the source reports it.
        for m in held
            above = get!(Vector{Int32}, workspace.parents, m)
            x in above || push!(above, x)
        end
        isempty(held) ? delete!(workspace.members, x) : (workspace.members[x] = held)
        ## A group process that takes the members of `x` in its place takes its members now.
        for group in get(workspace.takers, x, ComputationKey[])
            workspace.taken[group].versions[x].version == Catalogs.NOWHERE || continue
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
    groups = get(workspace.groups, x, nothing)
    changed = holds != (groups !== nothing && group in groups)
    if changed && holds
        groups === nothing ? (workspace.groups[x] = Int32[group]) : push!(groups, group)
    elseif changed
        filter!(!=(group), groups)
        isempty(groups) && delete!(workspace.groups, x)
    end
    changed && write!(workspace, x)
    changed && recount!(workspace, workspace.items.columns.id[group], workspace.items.columns.id[x], holds)
    for version in copy_of(workspace.versions, x)
        holds ? member!(workspace, x, version, group) : delete!(workspace.calls, (MEMBER, x, version.index, group))
    end
    return nothing
end

"""
    calls!(workspace, x, version)

Add, change or release the calls of `process` for the version `v` of the value `x`, by its number,
that the computation `version` gives: `process(project, v)`; `process(project, v, members)` when
`v` is a group; and `process(project, v, group)` for each group of `x`. Each call exists when a
method of the project takes the types of its arguments.
"""
function calls!(workspace::Workspace, x::Int32, version::ComputationKey)::Nothing
    project, calls, values = workspace.project, workspace.calls, workspace.items.values
    value = output(workspace, version, x)
    found = workspace.process_methods[values.type_number[value]]
    call = (PROCESS, x, version.index, Int32(0))
    found.alone ? (calls[call] = Computation(process, (project, value), (;))) : delete!(calls, call)
    call, T = (GROUP, x, version.index, Int32(0)), found.member_type
    T !== nothing && values.members[value] !== nothing ?
        (calls[call] = Computation(process, (project, value, MemberValues{T}(values.id[value])), (;))) : delete!(calls, call)
    foreach(group -> member!(workspace, x, version, group), copy_of(workspace.groups, x))
    return nothing
end

"""
    member!(workspace, x, version, group)

Add, change or release the member call `process(project, v, g)` of the version `v` of `x` that the
computation `version` gives, where `g` is the latest version of `group` that does not come from the
result of the call (see [`latest`](@ref)). `x` and `group` are numbers of ids.
"""
function member!(workspace::Workspace, x::Int32, version::ComputationKey, group::Int32)::Nothing
    project, calls, values = workspace.project, workspace.calls, workspace.items.values
    value = output(workspace, version, x)
    found = workspace.process_methods[values.type_number[value]]
    call = (MEMBER, x, version.index, group)
    ## Without a computation to release and without a method of `process` that may take the value
    ## and a group, there is no call: the latest version of the group is not needed.
    haskey(calls, call) || found.with_group || return nothing
    taken = output(workspace, latest(workspace, group; T=Any, skip=get(calls, call, Catalogs.NOWHERE)), group)
    takes(found, values.type[taken]) ? (calls[call] = Computation(process, (project, value, taken), (;))) : delete!(calls, call)
    return nothing
end

"""
    release!(workspace, computation)

Release a computation of the pipeline: its values leave the workspace, and the cache forgets them.
"""
function Catalogs.release!(workspace::Workspace, computation::ComputationKey)::Nothing
    finished!(workspace, computation, Given[])
    haskey(workspace.taken, computation) && members!(workspace, computation, nothing)
    write!(workspace.items, workspace.items.computations.depth, computation.index, nothing)
    release!(workspace.catalog, computation)
    return nothing
end

"""
    latest(workspace, x; T=nothing, skip=NOWHERE) -> ComputationKey

The computation of the latest version of the value with the number `x`. With `T`, the latest
computation that gave a value of type `T`; without, also a computation without a result. A version
that reads the computation `skip`, directly or through others, is left out: the call of `skip`
takes its other inputs this way, so that it never takes a version that comes from its own result.
`NOWHERE` when there is none.
"""
function latest(workspace::Workspace, x::Int32; T=nothing, skip::ComputationKey=Catalogs.NOWHERE)::ComputationKey
    for version in Iterators.reverse(get(workspace.versions, x, ()))
        skip != Catalogs.NOWHERE && Catalogs.reads(workspace.catalog, version, skip) && continue
        T === nothing && return version
        found = output(workspace, version, x)
        found != NO_RESULT && workspace.items.values.type[found] <: T && return version
    end
    return Catalogs.NOWHERE
end

# The key of the value with the number `x` that `computation` gave, or `NO_RESULT`, also when it
# conflicts with the value of another computation (see `given!`).
@inline function output(workspace::Workspace, computation::ComputationKey, x::Int32)::ItemKey
    x in get(workspace.conflicts, computation, ()) && return NO_RESULT
    for value in something(workspace.items.computations.outputs[computation], ())
        workspace.items.values.number[value] == x && return value
    end
    return NO_RESULT
end

# The key of the latest version of the value `x` that has a result, or `NO_RESULT`.
@inline output(workspace::Workspace, x::Int32)::ItemKey = output(workspace, latest(workspace, x; T=Any), x)

"""
    members!(workspace, computation, ids)

Make a group process take the values of the members `ids`, by their numbers, in their order, of the
type `T` of its argument `MemberValues{T}`, in place of those it took. `nothing` takes none, for a
group process that leaves. It changes nothing when the group process takes these members already,
and else takes the time of the number of members.
"""
function members!(workspace::Workspace, computation::ComputationKey, ids::Union{Nothing,Vector{Int32}})::Nothing
    catalog, before = workspace.catalog, get(workspace.taken, computation, nothing)
    T = ids === nothing ? nothing : eltype(catalog[computation].args[end])
    before !== nothing && before.T == T && isequal(before.root, ids) && return nothing
    ## Leave every value that it takes, also those that it took after it got its members.
    for (x, found) in (before === nothing ? () : before.versions)
        found.version == Catalogs.NOWHERE || Catalogs.disconnect!(catalog, computation, found.version)
        takers = filter!(!=(computation), workspace.takers[x])
        isempty(takers) && delete!(workspace.takers, x)
    end
    delete!(workspace.taken, computation)
    ids === nothing && return nothing
    ## The order of the members counts in the revision, as the values do; the ids, which stay the
    ## same in the next session, make it.
    workspace.taken[computation] = Taken(T, ids, Dict(), hash(String[workspace.items.columns.id[x] for x in ids]))
    foreach(x -> input!(workspace, computation, x, 1), ids)
    return nothing
end

"""
    member_values(workspace, computation) -> Vector{Pair{Int32,ComputationKey}}

The numbers of the values that a group process takes, each with the computation of the version that
it takes, in the order of the members: each member, then the values that it gives when it is a
source item, and the members of a group that stands for its members. It takes the time of the
number of members, as the call that reads these values does.
"""
function member_values(workspace::Workspace, computation::ComputationKey)::Vector{Pair{Int32,ComputationKey}}
    versions, found, seen = workspace.taken[computation].versions, Pair{Int32,ComputationKey}[], Set{Int32}()
    function visit(x)
        (x in seen || !haskey(versions, x)) && return
        push!(seen, x)
        versions[x].version == Catalogs.NOWHERE ? foreach(visit, get(workspace.members, x, Int32[])) : push!(found, x => versions[x].version)
        foreach(visit, values(workspace, x))
    end
    foreach(visit, workspace.taken[computation].root)
    return found
end

"""
    input!(workspace, group, x, change=0)

Follow the value with the number `x` among the values that the group process `group` takes, after
its versions changed, or after one more (`change` 1) or one fewer (`change` -1) of the ids above it
lead to it. The group process takes the latest version of the type `T` of its argument
`MemberValues{T}` that does not come from its own result (see [`latest`](@ref)), or a later version
that did not run yet but will: it is wanted or requested, and does not read a failed computation. A
source item stands for the values that it gives, and for its read while that will run, and a group
without such a version stands for its members. The group process reads the computation of each
version that it takes, and its revision follows theirs.
"""
function input!(workspace::Workspace, group::ComputationKey, x::Int32, change::Int=0)::Nothing
    catalog, taken = workspace.catalog, workspace.taken[group]
    before = get(taken.versions, x, (version=Catalogs.NOWHERE, term=UInt64(0), paths=Int32(0)))
    paths, after = before.paths + change, Catalogs.NOWHERE
    runs(other) = Catalogs.state(catalog, other) in (Catalogs.MISSING, Catalogs.STALE) &&
        Catalogs.wanted(catalog, other) && !Catalogs.stuck(catalog, other)
    read = get(workspace.calls, (READ, x, Int32(0), Int32(0)), Catalogs.NOWHERE)
    if paths > 0
        for version in Iterators.reverse(get(workspace.versions, x, ComputationKey[]))
            Catalogs.reads(catalog, version, group) && continue
            found = output(workspace, version, x)
            (found == NO_RESULT ? runs(version) : workspace.items.values.type[found] <: taken.T) && (after = version; break)
        end
        after == Catalogs.NOWHERE && read != Catalogs.NOWHERE && runs(read) && (after = read)
    end
    ## The new version is connected first, so that a version that the group reads twice stays.
    after == before.version || after == Catalogs.NOWHERE || Catalogs.connect!(catalog, group, after)
    after == before.version || before.version == Catalogs.NOWHERE || Catalogs.disconnect!(catalog, group, before.version)
    ## The id, which stays the same in the next session, makes the revision.
    term = after == Catalogs.NOWHERE ? UInt64(0) : value_revision(hash(workspace.items.columns.id[x]), Catalogs.revision(catalog, after))
    taken.revision += term - before.term
    if paths > 0
        taken.versions[x] = (version=after, term, paths)
        before.paths > 0 || push!(get!(Vector{ComputationKey}, workspace.takers, x), group)
    else
        delete!(taken.versions, x)
        takers = filter!(!=(group), workspace.takers[x])
        isempty(takers) && delete!(workspace.takers, x)
    end
    ## A group without a version to take stands for its members.
    stands(found, count) = count > 0 && found == Catalogs.NOWHERE
    stands(before.version, before.paths) == stands(after, paths) ||
        foreach(member -> input!(workspace, group, member, stands(after, paths) ? 1 : -1), get(workspace.members, x, Int32[]))
    read != Catalogs.NOWHERE && (before.paths > 0) != (paths > 0) &&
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
# of `process` say about it. The caller holds the catalog lock.
type_number!(workspace::Workspace, T::Type)::Int32 = get!(workspace.type_numbers, T) do
    push!(workspace.process_methods, ProcessMethods(workspace.project, T))
    Int32(length(workspace.process_methods))
end

# A copy of the vector under `key`, which the caller may change while it walks the copy, or no
# elements.
copy_of(dict::AbstractDict, key) = haskey(dict, key) ? copy(dict[key]) : ()

# The number of the value whose version a computation of the pipeline takes, and of the source item
# that its values come from: for a read, the source item that it reads, and for the source group,
# the source. `numbers!` writes them when the computation is added.
version_of(workspace::Workspace, computation::ComputationKey)::Int32 = workspace.version_numbers[computation.index]
source(workspace::Workspace, computation::ComputationKey)::Int32 = workspace.source_numbers[computation.index]
function numbers!(workspace::Workspace, computation::ComputationKey, x::Int32, source::Int32)::Nothing
    for numbers in (workspace.version_numbers, workspace.source_numbers)
        length(numbers) < computation.index && resize!(numbers, max(computation.index, 2length(numbers)))
    end
    workspace.version_numbers[computation.index], workspace.source_numbers[computation.index] = x, source
    return nothing
end

# The id and the label of what a read reads: a source item, or for the source group, the source.
read_of(value::Computation) = value.f === SourceGroup ? (value.args[1], value.args[2]) : (id(value.args[3]), label(value.args[3]))
