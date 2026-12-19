# Windows and scripts read the items of a workspace from the columns of its catalog, the table of the
# items with one entry for each id, as in a spreadsheet ([`Tables.jl`](Tables.md)), and the labels
# and the metadata of their values from `catalog.duckdb` (see `value_rows`). Several
# computations can give an item with the same id, such as the `read` and the `process` of a
# measurement, and the last of them, here the `process`, gives the *latest version* of the item. For
# a measurement `a2`:
#
# ```text
#     the computations                   the item a2
#     17: read of a2           ──┐       label, type and metadata from 42 once it has its result,
#     42: process of a2        ──┴──▶    and from 17 before; readiness: that of 42, its latest
#                                        version
# ```
#
# The *readiness* of an item says whether the result of its latest version is ready (`CURRENT`),
# waits to run or runs (`WORKING`), is not asked for yet (`UNPROCESSED`, or `OUTDATED` when it had a
# result before an input changed) or failed (`FAILED`).
#
# The bookkeeper writes the columns in place, and windows and scripts read them without a lock. Each
# time something changed, the bookkeeper also *publishes* a `Version`: the columns, with the
# metadata, the errors and the counts as they were then, and the next *generation*, a number that
# increases by one each time, so that `filter(f, workspace)` can wait for an answer that shows a
# given change. It publishes at most once every `PUBLISH_INTERVAL`, which is 0.05 s, while work
# runs, and at once when the work ends. Besides the items, windows and scripts read the *shared
# state*, which holds the items selected in the browser and the tags.
#
# Windows and scripts *ask for* an item when they need its result: a window for the items that it
# shows, through `workspace[ids]`, and a script with `workspace[id]`, `workspace[ids]` or
# `evaluate`, which gives the value of a `Computation`. The bookkeeper then runs it ahead of the
# background work. A second task, `answer!`, updates the answers of `filter(f, workspace)`:
#
# ```text
#  bookkeeper ── writes ─▶ the columns ── read by ──▶ items, haskey, label, metadata, readiness
#        │
#        │ publishes a version, with the items that changed
#        ▼
#     answer! ◀── the shared state: tags ◀── published by tag!, untag!,
#        │                                   with the next generation
#        ▼
#     the answers of filter(f, workspace)
# ```

const PUBLISH_INTERVAL = 0.05

"""
    publish!(workspace)

Publish a new [`Version`](@ref) of the items, with the next generation, when an item changed and
`PUBLISH_INTERVAL` passed since the last publish, or the work ended. Give [`answer!`](@ref) and
[`tell!`](@ref) the items that changed. The bookkeeper calls it after each pass that did something.
"""
function publish!(workspace::Workspace)::Nothing
    catalog, items = workspace.catalog, workspace.items
    hand_rows!(workspace)
    working = workspace.running > 0 || !isempty(catalog.queue) || !sources_listed(workspace) || !(@atomic items.checked)
    ## The status of the workspace follows the start and the end of the work.
    changed = !isempty(workspace.changed) || !isempty(catalog.linked) || catalog.errors !== (@atomic items.version).errors || working != items.working
    (changed && (!(working && items.working) || time() - items.published_at >= PUBLISH_INTERVAL)) || return nothing
    ## The time since the last publish, while work remained, for the timeline.
    items.working && @atomic :monotonic workspace.timeline.counters.gap max round(UInt64, (time() - items.published_at) * 1e9)
    count(kinds, states) = sum(catalog.counts[k + 1, s + 1] for k in kinds for s in states)
    computed, errored = Int(COMPUTED), Int(ERRORED)
    counts = WorkspaceCounts(count((READ,), 0:3), count((READ,), (computed, errored)), length(catalog.versions),
        count((PROCESS, GROUP, MEMBER), (computed,)))
    ## The counts of each type that some computation took, by the number of the type.
    types = Pair{Type,TypeCounts}[catalog.process_methods[t].T => copy(found)
        for (t, found) in enumerate(catalog.type_counts) if any(!iszero, found.reads) || any(!iszero, found.processes)]
    @lock items.lock begin
        @atomic items.version = Version(catalog, catalog.errors, counts, Threads.atomic_add!(workspace.generation, 1) + 1, types)
        isempty(items.answers) || (union!(items.pending, workspace.changed); notify(items.asking))
        union!(items.untold, workspace.changed)
        union!(items.unwritten, workspace.changed)
        union!(items.unwritten, catalog.linked)
        union!(items.linked, catalog.linked)
        ## `write_items!` reads `working` under the lock.
        items.published_at, items.working = time(), working
        notify(items.published)
    end
    workspace.catalog_file === nothing || union!(workspace.catalog_file.changed, workspace.changed)
    empty!(workspace.changed)
    empty!(catalog.linked)
    ## While as many rows wait for the writer of `catalog.duckdb` as the stores let values wait, the
    ## writer writes at once, and the bookkeeper waits for it.
    @lock items.lock while length(items.rows) >= workspace.config.store_write_item_limit && !items.closed && items.written != typemax(Int)
        notify(items.published)
        wait(items.published)
    end
    ## `tell!` gives a new revision to each input of a view that holds one of these items.
    notify(workspace.views.event)
    return nothing
end

"""
    hand_rows!(workspace)

Internal. Hand the labels and the metadata of the values that the bookkeeper described or removed
since the last call, and the labels of the items without a value, to the writer of
`catalog.duckdb`. Until it writes them, windows and scripts read them from `items.rows` and
`items.labels` (see [`value_rows`](@ref)).
"""
function hand_rows!(workspace::Workspace)::Nothing
    catalog, items = workspace.catalog, workspace.items
    isempty(catalog.value_rows) && isempty(catalog.placeholders) && return nothing
    @lock items.lock begin
        for (v, row) in catalog.value_rows
            x = catalog.idkey[v]
            ## A removed value that an item no longer holds deletes nothing.
            row === nothing && first(get(items.rows, x, v => nothing)) != v && continue
            items.rows[x] = v => row
        end
        for (x, text) in catalog.placeholders
            items.labels[x] = text
        end
    end
    empty!(catalog.value_rows)
    empty!(catalog.placeholders)
    return nothing
end

"""
    value_rows(workspace, keys) -> Vector{Union{Nothing,ValueRow}}

Internal. The label and the metadata of each value of `keys`, or `nothing` for a value that has
none, such as `NO_ITEM`. The rows that wait for the writer of `catalog.duckdb` come from memory, and
the others from its last commit. A caller copies a dictionary before it changes it.
"""
function value_rows(workspace::Workspace, keys::AbstractVector{ItemKey})::Vector{Union{Nothing,ValueRow}}
    items = workspace.items
    found = Vector{Union{Nothing,ValueRow}}(nothing, length(keys))
    saved = Int[]
    idkey = workspace.catalog.idkey
    @lock items.lock for (i, v) in enumerate(keys)
        v == NO_ITEM && continue
        x = idkey[v]
        entry = get(items.rows, x, nothing)
        (entry === nothing || first(entry) != v) && (entry = get(items.writing, x, nothing))
        entry !== nothing && first(entry) == v ? (found[i] = last(entry)) : push!(saved, i)
    end
    if !isempty(saved)
        rows = read_values(fetch(items.table), Int[idkey[keys[i]].index for i in saved], Int[keys[i].index for i in saved])
        foreach(i -> found[i] = get(rows, Int(keys[i].index), nothing), saved)
    end
    return found
end

"""
    item_labels(workspace, version, idkeys) -> Vector{String}

Internal. The label of each item of `idkeys`: the label of its latest value that has a result in
`version`, or, for an item without one, such as a source item before its read, the label that it
has meanwhile, or its id.
"""
function item_labels(workspace::Workspace, version::Version, idkeys::AbstractVector{IdKey})::Vector{String}
    items, columns = workspace.items, version.columns
    rows = value_rows(workspace, ItemKey[columns.value[n] for n in idkeys])
    labels, unlabeled = Vector{String}(undef, length(idkeys)), Int[]
    @lock items.lock for (i, n) in enumerate(idkeys)
        if rows[i] !== nothing
            labels[i] = first(rows[i])
        else
            text = get(items.labels, n, nothing)
            text === nothing && (text = get(items.writing_labels, n, nothing))
            text === nothing ? push!(unlabeled, i) : (labels[i] = text)
        end
    end
    if !isempty(unlabeled)
        ids = String[columns.id[idkeys[i]] for i in unlabeled]
        saved = read_labels(fetch(items.table), ids)
        foreach(((i, x),) -> labels[i] = get(saved, x, x), zip(unlabeled, ids))
    end
    return labels
end

# ## The answers of `filter(f, workspace)`
#
# `filter(f, workspace)` gives the items for which `f` returns `true`, such as the items with a
# tag, in the order of their rows in the table ([`ItemTable.jl`](ItemTable.md)). Its *answer* is an `ItemTable`,
# a table with one row for each of these items, as in a spreadsheet. The answer comes from a task of
# the workspace, which runs `f` again only on the items that change. For example, with
#
# ```julia
# checked(x) = "check" in x.tags
# ```
#
# a first call of `filter(checked, workspace)` runs `checked` on every item. When a script then adds
# the tag `check` to the item `a2`, `tag!` publishes the shared state at the next generation, say
# 413, before it returns. The next call of `filter(checked, workspace)` waits for an answer of
# generation 413 or later, which the task makes by running `checked` on `a2` alone, and
# so the answer holds `a2`. Each call of `filter(f, workspace)` waits in this way for an answer that
# shows every change published before the call. A new result counts once the bookkeeper publishes it.
#
# The task recognizes a function of an earlier call when the two are `===`, and runs a new function
# on every item. After that, an item changes when it is added or removed, when it gets a new result,
# or when its label, groups, metadata or tags change. So a function that reads anything other than
# what `filter` gives it, such as the readiness of the item or a global variable, can give an
# answer that is out of date.

"""
    answer!(items, workspace)

Internal. The task that updates the answers of `filter(f, workspace)`, until `close(items)`. The
workspace starts this task when it opens. The task wakes each time the bookkeeper publishes a version of
the table, the shared state changes, or a call of `filter` finds its answer out of date (through
`items.asking`), and then

1. finds the items that changed since it last woke: the items that the bookkeeper gave it, and the items
   whose tags changed;
2. runs each function on these items, and merges the items for which the function
   returns `true` into its answer, in the order of their rows in the table. A function that is new
   to the task, with no earlier function `===` to it, runs on every item;
3. gives each answer the generation that it shows: the higher of two generations, that of the
   version of the table that it read, and that of the shared state.

When `f` throws on an item, the task leaves the item out, and logs the first error of `f`.

The task runs the functions one after another, so a slow function delays the answers of the others.
However, it takes no lock of the catalog, so a slow function delays neither the publishing task nor
the bookkeeper. The task holds the answer of each function until 10 seconds after the last call of
`filter` with it, and then drops it, so that it stops running the functions that no window or script
uses any more. A later call with the function runs it on every item again.
"""
function answer!(items::Items, workspace::Workspace)::Nothing
    ## Owned by this task: for each function the sorted id keys of the items that pass it, and the
    ## tags that it last read.
    passed, tagged = Dict{Any,Vector{IdKey}}(), nothing
    try
        while true
            wait(items.asking)
            items.closed && return nothing
            ## The answers that nobody asked for in the last 10 seconds are dropped.
            version, shared, changed, functions = @lock items.lock begin
                filter!(answer -> time() - answer.second.asked < 10, items.answers)
                changed, items.pending = items.pending, Set{IdKey}()
                (@atomic items.version), (@atomic workspace.shared), changed, collect(keys(items.answers))
            end
            generation = max(version.generation, shared.generation)
            ## The items whose tags changed count as changed, and when the tags were defined again,
            ## every item with a tag.
            if tagged !== nothing && shared.tags !== tagged
                before, after, defined = tagged.assignments, shared.tags.assignments, isequal(tagged.catalog, shared.tags.catalog)
                for x in union(keys(before), keys(after))
                    defined && isequal(get(before, x, nothing), get(after, x, nothing)) && continue
                    n = idkey(version, x)
                    isnone(n) || push!(changed, n)
                end
            end
            tagged = shared.tags
            filter!(found -> found.first in functions, passed)
            ## Without functions, the task keeps nothing, and the next function runs on every item.
            isempty(functions) && continue
            present(n) = version.columns.version[n] != NO_COMPUTATION
            ## The answers stay as they are when no item that `filter` shows changed.
            remade = Any[]
            if !isempty(changed) || any(f -> !haskey(passed, f), functions)
                ## What `filter` gives each function, with `missing` for each metadata key that an
                ## item does not have: of the changed items, or of every item when a function is
                ## new.
                ## TODO(scale): a new function runs on every item.
                asked = any(f -> !haskey(passed, f), functions) ? filter(present, eachkey(IdKey, length(version.columns.id))) :
                    filter(present, collect(changed))
                table = ItemTable(workspace, version, shared, asked; every=true)
                ## The functions of a script run in the latest world, so that they can call the code
                ## that the script defined after the workspace opened.
                for f in functions
                    before = get(passed, f, nothing)
                    moved = IdKey[]
                    for (n, row) in zip(asked, table)
                        before === nothing || n in changed || continue
                        pass = try
                            Base.invokelatest(f, row) === true
                        catch error
                            @error("A function given to `filter` failed: the items it fails on are left out",
                                item = version.columns.id[n], exception = (error, catch_backtrace()), _id = objectid(f), maxlog = 1)
                            false
                        end
                        pass && push!(moved, n)
                    end
                    ## The items that did not change stay, and the others that pass join them, in
                    ## the order of their rows.
                    ## TODO(scale): this goes through all the items of the answer.
                    idkeys = before === nothing ? moved : sort!(append!(filter(!in(changed), before), moved))
                    passed[f] = idkeys
                    (before === nothing || before != idkeys || any(in(changed), idkeys)) && push!(remade, f)
                end
            end
            ## The answers that are new, or whose items or cells changed, copy the cells of this
            ## version. Typed, so that a new function compiles nothing here.
            answers = Dict{Any,Any}(f => ItemTable(workspace, version, shared, passed[f]) for f in remade)
            @lock items.lock begin
                for f in functions
                    answer = items.answers[f]
                    items.answers[f] = (; selection=get(answers, f, answer.selection), generation, answer.asked)
                end
                notify(items.published)
            end
        end
    catch error
        @error "The answers of `filter` stopped following the workspace" exception = (error, catch_backtrace())
    finally
        close(items)
    end
    return nothing
end

"""
    close(items::Items)

Internal. Stop the task [`answer!`](@ref) of the table `items`, and wake
the calls that wait for them:

- `filter`, `workspace[ids]`, `evaluate` and `materialize_items`, which reads items from their stores, throw the error
  "The workspace was closed";
- `wait_workspace_idle!`, which waits until the workspace has no work left, returns.

The functions that read an item by its id keep reading the version of the table published last. The
workspace calls `close` when it closes, and when `modify_workspace!` rebuilds it with a new table.
"""
function Base.close(items::Items)::Nothing
    @lock items.lock (items.closed = true; notify(items.published))
    notify(items.asking)
    return nothing
end

# ## Reading an item by its id
#
# The functions below read one item from the version of the table published last, without a lock and
# without waiting. A change of the item shows in them once the publishing task publishes it:
# immediately while a call waits or when no work is left, and otherwise within about
# `PUBLISH_INTERVAL`, 0.05 s. To wait until an item is computed, read `workspace[id]` instead,
# which also asks for the item.
#
# The key of the id `x`, the position of its row in the table, or `NO_ID` when `version` does not
# have the item.
function idkey(version::Version, x::AbstractString)::IdKey
    n = version.catalog.ids[x]
    return !isnone(n) && version.columns.version[n] != NO_COMPUTATION ? n : NO_ID
end

# The cell of the item `x` in the column `name` of `version`, or `default` when `version` does not
# have the item. The second method reads the version of the table published last. When `name` is a
# literal symbol, such as `:label`, the compiler knows the type of the cell.
Base.@constprop :aggressive function cell(version::Version, x::AbstractString, name::Symbol, default)
    n = idkey(version, x)
    return isnone(n) ? default : getfield(version.columns, name)[n]
end
Base.@constprop :aggressive cell(workspace::Workspace, x::AbstractString, name::Symbol, default) =
    cell(published(workspace), x, name, default)

"""
    items(workspace) -> Vector{String}

The ids of the items of the workspace, groups included, in the order of their rows in the table: the
ids for which `haskey` is true. To read the label, tags and metadata of many items, index the
workspace with their ids, `workspace[ids]`.
"""
function items(workspace::Workspace)::Vector{String}
    columns = published(workspace).columns
    return [columns.id[x] for x in eachindex(columns.id) if columns.version[x] != NO_COMPUTATION]
end

"""
    haskey(workspace, id) -> Bool

Whether the workspace has an item with the id `id`, so that `workspace[id]` can give it. The ids
that come from the browser, such as the items selected in it or a view that it saved, can include
items that the workspace does not have yet, or no longer has. `workspace[ids]` throws a `KeyError`
for such an id, so check these ids with `haskey` first.
"""
Base.haskey(workspace::Workspace, x::AbstractString)::Bool = !isnone(idkey(published(workspace), x))

# TODO(query model): the browser reads the groups that hold an item with the internal `groups`,
# until `filter` can find them with the query model planned in the roadmap (0.5.0).
"""
    groups(workspace, id) -> Vector{String}

Internal. The ids of the groups that hold the item `id` among their members, as in the column
`groups` of an [`ItemTable`](@ref).
"""
groups(workspace::Workspace, x::AbstractString)::Vector{String} = copy(cell(workspace, x, :groups, String[]))

# ## The label, type, metadata and readiness of an item
#
# The label, the type and the metadata of an item come from its latest version that has a result,
# and its readiness from its latest version. So for a measurement that `read` gave and that
# `process` changes:
#
# | The `process` of the measurement | `label`, `valuetype`, `metadata` | `readiness`   |
# |:---------------------------------|:---------------------------------|:--------------|
# | is not asked for yet             | from its `read`                  | `UNPROCESSED` |
# | waits to run, or runs            | from its `read`                  | `WORKING`     |
# | failed                           | from its `read`                  | `FAILED`      |
# | finished                         | from its `process`               | `CURRENT`     |
# | finished, then its input changed | from its `process`               | `OUTDATED`    |

"""
    label(workspace, id) -> String

The label of the item `id`, as in the column `label` of an [`ItemTable`](@ref), or the id itself
while no version of the item has a result, and for an id that the workspace does not have.
"""
function label(workspace::Workspace, x::AbstractString)::String
    version = published(workspace)
    n = idkey(version, x)
    return isnone(n) ? String(x) : only(item_labels(workspace, version, [n]))
end

"""
    valuetype(workspace, id) -> Type

The type of the item `id`, a subtype of `AbstractDataItem` such as one that the project defines, or
`Any` while no version of the item has a result, and for an id that the workspace does not have.
"""
valuetype(workspace::Workspace, x::AbstractString)::Type = cell(workspace, x, :type, Any)

"""
    source_item_id(workspace, id) -> String

The id of the source item, such as a file, that the item `id` comes from, or `""` when the
workspace does not have the item.
"""
source_item_id(workspace::Workspace, x::AbstractString)::String = cell(workspace, x, :source, "")

"""
    metadata(workspace, id) -> Dict{Symbol,Any}

The metadata of the item `id`, as in the metadata columns of an [`ItemTable`](@ref), in a new
dictionary that the caller may change. The dictionary leaves out the keys that the item does not
have, where an `ItemTable` has `missing`. An id that the workspace does not have gives an empty
dictionary.
"""
function metadata(workspace::Workspace, x::AbstractString)::Dict{Symbol,Any}
    row = only(value_rows(workspace, [cell(workspace, x, :value, NO_ITEM)]))
    row === nothing && return Dict{Symbol,Any}()
    return Dict{Symbol,Any}(name => value isa Vector ? copy(value) : value for (name, value) in last(row))
end

"""
    metadata_keys(workspace) -> Vector{Symbol}

Internal. The metadata keys that have a column in the latest version of the table, in alphabetical
order.
"""
metadata_keys(workspace::Workspace)::Vector{Symbol} = sort!(unique!(first.(metadata_types(workspace))))

# The metadata names of the items, each with a type that its values have: those of the columns of
# `catalog.duckdb`, and those of the rows that wait for its writer.
function metadata_types(workspace::Workspace)::Vector{Pair{Symbol,Type}}
    items = workspace.items
    found = Set{Pair{Symbol,Type}}(metadata_types(fetch(items.table)))
    @lock items.lock for rows in (items.rows, items.writing), (_, row) in values(rows)
        row === nothing || foreach(((name, value),) -> value === missing || push!(found, name => typeof(value)), last(row))
    end
    return collect(found)
end

"""
    readiness(workspace, id) -> Readiness

How far the work on the latest version of the item `id` is, as a value of the type
[`Readiness`](@ref):

- `CURRENT`: the latest version has its result;
- `WORKING`: the latest version waits to run, or runs;
- `UNPROCESSED`: the latest version never had a result, and nothing asks for it yet, as when the
  workspace runs `process` only for the items that windows and scripts ask for;
- `OUTDATED`: the latest version had a result, or failed, but an input changed since, and nothing
  asks for it yet;
- `FAILED`: its computation failed, or one that it needs failed.

An id that the workspace does not have is `UNPROCESSED` too, and `haskey` tells the two apart.
"""
readiness(workspace::Workspace, x::AbstractString)::Readiness = readiness(published(workspace), x)
readiness(version::Version, x::AbstractString)::Readiness = readiness(version.catalog, cell(version, x, :version, NO_COMPUTATION))
function readiness(catalog::Catalog, c::ComputationKey)::Readiness
    c == NO_COMPUTATION && return UNPROCESSED
    state = catalog.state[c]
    return state == COMPUTED ? CURRENT : state == ERRORED ? FAILED : catalog.running[c] || catalog.priority[c] > 0 ? WORKING :
        state == STALE ? OUTDATED : UNPROCESSED
end

"""
    failure(workspace, id) -> String

The message of the error that the item `id` failed with: the error of the computation of its latest
version, or of a computation that it waits for. It is empty unless the readiness of the item is
`FAILED`. Its first line says what failed, and a stack trace follows.
"""
function failure(workspace::Workspace, x::AbstractString)::String
    catalog = workspace.catalog
    c = cell(workspace, x, :version, NO_COMPUTATION)
    return c != NO_COMPUTATION && catalog.state[c] == ERRORED ? last(get(catalog.errors, c, "" => "")) : ""
end
