# Windows and scripts read the items of a workspace from the columns of its engine, the table of the
# items with one entry for each id, as in a spreadsheet ([`Tables.jl`](Tables.md)). Several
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
# increases by one each time, so that `select(workspace, f)` can wait for an answer that shows a
# given change. It publishes at most once every `PUBLISH_INTERVAL`, which is 0.05 s, while work
# runs, and at once when the work ends. Besides the items, windows and scripts read the *shared
# state*, which holds the items selected in the browser, the tags and the order of the items.
#
# Windows and scripts *ask for* an item when they need its result: a window for the items that it
# shows, through `select(workspace, ids)`, and a script with `select(workspace, ids)` or with
# `evaluate`, which gives the value of a `Computation`. The bookkeeper then runs it ahead of the
# background work. A second task, `answer!`, updates the answers of `select(workspace, f)`:
#
# ```text
#  bookkeeper ── writes ─▶ the columns ── read by ──▶ items, haskey, label, metadata, readiness
#        │
#        │ publishes a version, with the items that changed
#        ▼
#     answer! ◀── the shared state: selection, tags, order ◀── published by tag!, untag!, sort!,
#        │                                                     select!, with the next generation
#        ▼
#     the answers of select(workspace, f)
# ```

const PUBLISH_INTERVAL = 0.05

"""
    publish!(workspace)

Publish a new [`Version`](@ref) of the items, with the next generation, when an item changed and
`PUBLISH_INTERVAL` passed since the last publish, or the work ended. Give [`answer!`](@ref) and
[`tell!`](@ref) the items that changed. The bookkeeper calls it after each pass that did something.
"""
function publish!(workspace::Workspace)::Nothing
    engine, items = workspace.engine, workspace.items
    working = workspace.running > 0 || !isempty(engine.queue) || !workspace.listed
    ## The status of the workspace follows the start and the end of the work.
    changed = !isempty(workspace.changed) || engine.errors !== (@atomic items.version).errors || working != items.working
    (changed && (!(working && items.working) || time() - items.published_at >= PUBLISH_INTERVAL)) || return nothing
    ## The time since the last publish, while work remained, for the timeline.
    items.working && @atomic :monotonic workspace.timeline.counters.gap max round(UInt64, (time() - items.published_at) * 1e9)
    count(kinds, states) = sum(engine.counts[k + 1, s + 1] for k in kinds for s in states)
    computed, errored = Int(COMPUTED), Int(ERRORED)
    counts = WorkspaceCounts(count((READ,), 0:3), count((READ,), (computed, errored)), length(engine.versions),
        count((PROCESS, GROUP, MEMBER), (computed,)))
    ## The counts of each type that some computation took, by the number of the type.
    types = Pair{Type,TypeCounts}[engine.process_methods[t].T => copy(found)
        for (t, found) in enumerate(engine.type_counts) if any(!iszero, found.reads) || any(!iszero, found.processes)]
    @lock items.lock begin
        @atomic items.version = Version(engine, engine.errors, counts, Threads.atomic_add!(workspace.generation, 1) + 1, types)
        isempty(items.answers) || (union!(items.pending, workspace.changed); notify(items.asking))
        union!(items.untold, workspace.changed)
        union!(items.unwritten, workspace.changed)
        ## `write_items!` reads `working` under the lock.
        items.published_at, items.working = time(), working
        notify(items.published)
    end
    empty!(workspace.changed)
    ## `tell!` gives a new revision to each input of a view that holds one of these items.
    notify(workspace.views.event)
    return nothing
end

# ## The answers of `select(workspace, f)`
#
# `select(workspace, f)` gives the items for which `f` returns `true`, such as the items with a
# tag, in the order set by `sort!` ([`Selection.jl`](Selection.md)). Its *answer* is a `Selection`,
# a table with one row for each of these items, as in a spreadsheet. The answer comes from a task of
# the workspace, which runs `f` again only on the items that change. For example, with
#
# ```julia
# checked(x) = "check" in x.tags
# ```
#
# a first call of `select(workspace, checked)` runs `checked` on every item. When a script then adds
# the tag `check` to the item `a2`, `tag!` publishes the shared state at the next generation, say
# 413, before it returns. The next call of `select(workspace, checked)` waits for an answer of
# generation 413 or later, which the task makes by running `checked` on `a2` alone, and
# so the answer holds `a2`. Each call of `select(workspace, f)` waits in this way for an answer that
# shows every change published before the call. A new result counts once the bookkeeper publishes it.
#
# The task recognizes a function of an earlier call when the two are `===`, and runs a new function
# on every item. After that, an item changes when it is added or removed, when it gets a new result,
# or when its label, groups, metadata or tags change. So a function that reads anything other than
# what `select` gives it, such as the readiness of the item or a global variable, can give an
# answer that is out of date.

"""
    answer!(items, workspace)

Internal. The task that updates the answers of `select(workspace, f)`, until `close(items)`. The
workspace starts this task when it opens. The task wakes each time the bookkeeper publishes a version of
the table, the shared state changes, or a call of `select` finds its answer out of date (through
`items.asking`), and then

1. finds the items that changed since it last woke: the items that the bookkeeper gave it, and the items
   whose tags changed;
2. runs each function on these items, and merges the items for which the function
   returns `true` into its answer, in the order set by `sort!`. A function that is new to the task,
   with no earlier function `===` to it, runs on every item, and a new order sorts every item again;
3. gives each answer the generation that it shows: the higher of two generations, that of the
   version of the table that it read, and that of the shared state.

When `f` throws on an item, the task leaves the item out, and logs the first error of `f`. When the
order set by `sort!` throws, the task logs the error and sets the order by labels again.

The task runs the functions one after another, so a slow function delays the answers of the others.
However, it takes no lock of the catalog, so a slow function delays neither the publishing task nor
the bookkeeper. The task holds the answer of each function until 10 seconds after the last call of
`select` with it, and then drops it, so that it stops running the functions that no window or script
uses any more. A later call with the function runs it on every item again.
"""
function answer!(items::Items, workspace::Workspace)::Nothing
    ## Owned by this task: the sort key of each item, by its number, the order of those keys, the
    ## numbers of every item in that order, the place of each number in it, for each function the
    ## sorted numbers of the items that pass it, and the tags that it last read.
    keys_of, sorted_by, ranked, place = Dict{Int32,Any}(), nothing, Int32[], Int32[]
    passed, tagged = Dict{Any,Vector{Int32}}(), nothing
    try
        while true
            wait(items.asking)
            items.closed && return nothing
            ## The answers that nobody asked for in the last 10 seconds are dropped.
            version, shared, changed, functions = @lock items.lock begin
                filter!(answer -> time() - answer.second.asked < 10, items.answers)
                changed, items.pending = items.pending, Set{Int32}()
                (@atomic items.version), (@atomic workspace.shared), changed, collect(keys(items.answers))
            end
            order, generation = shared.order, max(version.generation, shared.generation)
            ## The items whose tags changed count as changed, and when the tags were defined again,
            ## every item with a tag, whose tags may sort in another order.
            if tagged !== nothing && shared.tags !== tagged
                before, after, defined = tagged.assignments, shared.tags.assignments, isequal(tagged.catalog, shared.tags.catalog)
                for x in union(keys(before), keys(after))
                    defined && isequal(get(before, x, nothing), get(after, x, nothing)) && continue
                    n = number(version, x)
                    n == 0 || push!(changed, n)
                end
            end
            tagged = shared.tags
            filter!(found -> found.first in functions, passed)
            ## Without functions, the task keeps nothing, and the next function runs on every item.
            isempty(functions) && (empty!(keys_of); empty!(ranked); sorted_by = nothing; continue)
            ## With another order, every item counts as changed.
            present(n) = version.columns.version[n] != 0
            isequal(order, sorted_by) || union!(changed, Int32(1):Int32(length(version.columns.id)))
            foreach(n -> present(n) || delete!(keys_of, n), changed)
            ## The answers stay as they are when no item that `select` shows changed.
            remade = Any[]
            if !isempty(changed) || any(f -> !haskey(passed, f), functions)
                ## What `select` gives each function, with `missing` for each metadata key that an
                ## item does not have: of the changed items, or of every item when a function is
                ## new.
                ## TODO(scale): a new function runs on every item.
                asked = any(f -> !haskey(passed, f), functions) ? filter(present, Int32(1):Int32(length(version.columns.id))) :
                    filter(present, collect(changed))
                table = Selection(workspace, version, shared, asked; every=true)
                ## The functions of a script run in the latest world, so that they can call the code
                ## that the script defined after the workspace opened.
                try
                    for (n, row) in zip(asked, table)
                        n in changed && (keys_of[n] = Base.invokelatest(order.by, row))
                    end
                    ## The changed items leave the order of every item, and join it again sorted.
                    ## Comparing two sort keys is a dynamic call, so only the changed items are
                    ## compared, once for all the functions.
                    if !isempty(changed)
                        filter!(!in(changed), ranked)
                        sorted = Base.invokelatest(sort!, filter(present, collect(changed)); by=n -> keys_of[n], order=order.order)
                        merged, next = sizehint!(Int32[], length(ranked) + length(sorted)), 1
                        for n in sorted
                            stop = Base.invokelatest(searchsortedlast, ranked, n; by=m -> keys_of[m], order=order.order)
                            append!(merged, @view ranked[next:stop])
                            push!(merged, n)
                            next = stop + 1
                        end
                        append!(merged, @view ranked[next:end])
                        copy!(ranked, merged)
                        resize!(place, length(version.columns.id))
                        foreach(((at, n),) -> place[n] = at, enumerate(ranked))
                    end
                    for f in functions
                        before = get(passed, f, nothing)
                        moved = Int32[]
                        for (n, row) in zip(asked, table)
                            before === nothing || n in changed || continue
                            pass = try
                                Base.invokelatest(f, row) === true
                            catch error
                                @error("A function given to `select` failed: the items it fails on are left out",
                                    item = version.columns.id[n], exception = (error, catch_backtrace()), _id = objectid(f), maxlog = 1)
                                false
                            end
                            pass && push!(moved, n)
                        end
                        ## The items that did not change stay, and the others that pass join them,
                        ## sorted by their place in the order of every item.
                        ## TODO(scale): this goes through all the items of the answer.
                        numbers = before === nothing ? moved : append!(filter(!in(changed), before), moved)
                        sort!(numbers; by=n -> place[n])
                        passed[f] = numbers
                        (before === nothing || before != numbers || any(in(changed), numbers)) && push!(remade, f)
                    end
                    sorted_by = order
                catch error
                    @error("The order that `sort!` set failed: the items sort by their labels",
                        exception = (error, catch_backtrace()), _id = objectid(order.by), maxlog = 1)
                    sort!(workspace)
                    continue
                end
            end
            ## The answers that are new, or whose items or cells changed, copy the cells of this
            ## version. Typed, so that a new function compiles nothing here.
            answers = Dict{Any,Any}(f => Selection(workspace, version, shared, passed[f]) for f in remade)
            @lock items.lock begin
                for f in functions
                    answer = items.answers[f]
                    items.answers[f] = (; selection=get(answers, f, answer.selection), generation, answer.asked)
                end
                notify(items.published)
            end
        end
    catch error
        @error "The answers of `select` stopped following the workspace" exception = (error, catch_backtrace())
    finally
        close(items)
    end
    return nothing
end

"""
    close(items::Items)

Internal. Stop the task [`answer!`](@ref) of the table `items`, and wake
the calls that wait for them:

- `select`, `evaluate` and `materialize_items`, which reads items from their stores, throw the error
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
# `PUBLISH_INTERVAL`, 0.05 s. To wait until an item is computed, call `select(workspace, ids)`
# instead, which also asks for the item.
#
# The *number* of the item `x` in `version` is the position of its row in that version of the
# table, or 0 when `version` does not have the item.
function number(version::Version, x::AbstractString)::Int32
    n = version.engine.ids[x]
    return n != 0 && version.columns.version[n] != 0 ? n : Int32(0)
end

# The cell of the item `x` in the column `name` of `version`, or `default` when `version` does not
# have the item. The second method reads the version of the table published last. When `name` is a
# literal symbol, such as `:label`, the compiler knows the type of the cell.
Base.@constprop :aggressive function cell(version::Version, x::AbstractString, name::Symbol, default)
    n = number(version, x)
    return n == 0 ? default : getfield(version.columns, name)[n]
end
Base.@constprop :aggressive cell(workspace::Workspace, x::AbstractString, name::Symbol, default) =
    cell((@atomic workspace.items.version), x, name, default)

"""
    items(workspace) -> Vector{String}

The ids of the items of the workspace, groups included, in the order of their rows in the table: the
ids for which `haskey` is true. To read the label, tags and metadata of many items, call
[`select`](@ref).
"""
function items(workspace::Workspace)::Vector{String}
    columns = (@atomic workspace.items.version).columns
    return [columns.id[number] for number in eachindex(columns.id) if columns.version[number] != 0]
end

"""
    haskey(workspace, id) -> Bool

Whether the workspace has an item with the id `id`, so that [`select`](@ref) can give it. The ids
that come from the browser, such as the items selected in it or a view that it saved, can include
items that the workspace does not have yet, or no longer has. `select(workspace, ids)` throws for
such an id, so check these ids with `haskey` first.
"""
Base.haskey(workspace::Workspace, x::AbstractString)::Bool = number((@atomic workspace.items.version), x) != 0

# TODO(query model): the browser reads the groups that hold an item with the internal `groups`,
# until `select` can find them with the query model planned in the roadmap (0.5.0).
"""
    groups(workspace, id) -> Vector{String}

Internal. The ids of the groups that hold the item `id` among their members, as in the column
`groups` of a [`Selection`](@ref).
"""
groups(workspace::Workspace, x::AbstractString)::Vector{String} = copy(cell(workspace, x, :groups, String[]))

# ## The order of the items
#
# `sort!` sets the order of the items in the answers of `select(workspace, f)`, and so in the tree
# of the browser. The order is part of the shared state, and `answer!` sorts by it.

"""
    natural_key(text) -> Vector{Tuple{Bool,Int,String}}

Internal. A sort key for text that compares each run of digits in it as a whole number, so that
`"a2"` comes before `"a10"`, and the rest of the text without regard to case. A decimal point or a
minus sign counts as text, so `"1.5"` comes before `"1.25"`. Each run is `(false, 0, text)` or
`(true, number, "")`. The keys of all texts have one type, so that comparing two of them compiles
nothing new.
"""
natural_key(text::AbstractString)::Vector{Tuple{Bool,Int,String}} = [
    all(isdigit, part.match) ? (true, parse(Int, part.match), "") : (false, 0, lowercase(part.match))
    for part in eachmatch(r"\d+|\D+", String(text))]

"""
    SortKeys(keys)

Internal. The order that the Sort menu of the browser sets, with
`sort!(workspace; by=order, lt=order)` for `order = SortKeys(keys)`. `keys` holds `key => reverse`
pairs, where `key` is `:label`, `:id` or a metadata key, and `reverse` is `true` for a descending
order. The items sort by the first key, then by the second where the first is equal, and so on, and
last by their ids. Text sorts with the numbers in it by their value (see `natural_key`), and an item
that lacks a key sorts after the items that have it, whether the order of the key is ascending or
descending. With `SortKeys([:gap => true])`, the items with a metadata key `gap` come first, the
largest gap first, and the items without one follow. Before the first call to `sort!`, the workspace
sorts by `SortKeys([:label => false])`. A `SortKeys` serves as both `by`, which gives a tuple for each
item, and `lt`, which compares two such tuples.
"""
struct SortKeys
    keys::Vector{Pair{Symbol,Bool}}
end

# Called as `by`, a `SortKeys` gives a tuple: the value of each of its keys for the item,
# with text as its `natural_key`, then the `natural_key` of the id together with the id. A key that
# the workspace does not have, such as one in a view that the browser saved, gives `missing`.
(order::SortKeys)(row) = (Tuple(
    (value = hasproperty(row, key) ? getproperty(row, key) : missing; value isa AbstractString ? natural_key(value) : value)
    for (key, _) in order.keys)..., (natural_key(row.id), row.id))

# Called with two such tuples, as `lt`, a `SortKeys` compares them key by key: the first key where
# they differ decides, in the direction of that key, with `missing` last. When every key is equal,
# the ids decide, so that no two items tie.
function (order::SortKeys)(a::Tuple, b::Tuple)::Bool
    for (x, y, (_, reverse)) in zip(a, b, order.keys)
        isequal(x, y) && continue
        (ismissing(x) || ismissing(y)) && return ismissing(y)
        return reverse ? isless(y, x) : isless(x, y)
    end
    return isless(last(a), last(b))
end

"""
    sort!(workspace; by, lt=isless, rev=false) -> workspace
    sort!(workspace) -> workspace

Set the order of the items in every answer of `select(workspace, f)`, with the keywords `by`, `lt`
and `rev`, as in `sort`. The tree of the browser shows its items in this order too. `by` takes what
[`select`](@ref) gives to `f` for each item: its id, label, groups, tags and metadata, with
`missing` for a metadata key that the item does not have.

Before the first call to `sort!`, and again after `sort!(workspace)` without `by`, the items sort
by their labels, with the numbers in them by their value: `a2` comes before `a10`. A `by` of your
own compares with `isless`, which puts `a10` before `a2`, and puts `missing` last, or first with
`rev=true`:

```julia
using NaturalSort
sort!(workspace; by=x -> x.label, lt=natural)    # a2 before a10
sort!(workspace; by=x -> x.timestamp, rev=true)  # no timestamp first, then the latest
```

`sort!` returns immediately, and the workspace sorts the answers afterwards. When `by` or `lt`
throws later, the workspace logs the error and sets the order by labels again.
"""
function Base.sort!(workspace::Workspace; by=nothing, lt=isless, rev::Bool=false)::Workspace
    by === nothing && (by = lt = SortKeys([:label => false]))
    share!(_ -> (; order=(; by, order=Base.Order.ord(lt, identity, rev))), workspace)
    return workspace
end

"""
    order(workspace)

Internal. The `by` of the order set by [`sort!`](@ref): the `by` of its last call, or
`SortKeys([:label => false])` before the first call and after an order that threw.
"""
order(workspace::Workspace) = (@atomic workspace.shared).order.by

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

The label of the item `id`, as in the column `label` of a [`Selection`](@ref), or the id itself
while no version of the item has a result, and for an id that the workspace does not have.
"""
label(workspace::Workspace, x::AbstractString)::String = cell(workspace, x, :label, String(x))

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

The metadata of the item `id`, as in the metadata columns of a [`Selection`](@ref), in a new
dictionary that the caller may change. The dictionary leaves out the keys that the item does not
have, where a `Selection` has `missing`. An id that the workspace does not have gives an empty
dictionary.
"""
function metadata(workspace::Workspace, x::AbstractString)::Dict{Symbol,Any}
    version, found = (@atomic workspace.items.version), Dict{Symbol,Any}()
    key = cell(version, x, :value, Int32(0))
    for (name, cells) in version.metadata
        value = cells[key]
        value === missing || (found[name] = value isa Vector ? copy(value) : value)
    end
    return found
end

"""
    metadata_keys(workspace) -> Vector{Symbol}

Internal. The metadata keys that have a column in the latest version of the table, in alphabetical
order.
"""
metadata_keys(workspace::Workspace)::Vector{Symbol} = sort!(collect(keys((@atomic workspace.items.version).metadata)))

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
readiness(workspace::Workspace, x::AbstractString)::Readiness = readiness((@atomic workspace.items.version), x)
readiness(version::Version, x::AbstractString)::Readiness = readiness(version.engine, cell(version, x, :version, Int32(0)))
function readiness(engine::Engine, c::Integer)::Readiness
    c == 0 && return UNPROCESSED
    state = engine.state[c]
    return state == COMPUTED ? CURRENT : state == ERRORED ? FAILED : engine.running[c] || engine.priority[c] > 0 ? WORKING :
        state == STALE ? OUTDATED : UNPROCESSED
end

"""
    failure(workspace, id) -> String

The message of the error that the item `id` failed with: the error of the computation of its latest
version, or of a computation that it waits for. It is empty unless the readiness of the item is
`FAILED`. Its first line says what failed, and a stack trace follows.
"""
function failure(workspace::Workspace, x::AbstractString)::String
    engine = workspace.engine
    c = cell(workspace, x, :version, Int32(0))
    return c != 0 && engine.state[c] == ERRORED ? last(get(engine.errors, c, "" => "")) : ""
end
