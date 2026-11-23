# A computation, `Computation(f, args...; settings...)`, is a function call before it runs: reading
# one source item, the `process` of one item, or a function of your own, such as a fit. The
# workspace keeps each computation in a row of its *catalog*, a table, with the state of the
# computation: missing, stale, current or failed ([`Catalogs.jl`](../Catalogs.md)). To compute a
# row, the workspace runs a *job*.
#
# The workspace adds a row for each call of the project's code ([`Pipeline.jl`](Pipeline.md)), and
# one row for each computation that a script or a window asks for:
#
# | ComputationKey            | Calls                                  |
# |:---------------|:---------------------------------------|
# | read           | `read(project, source, source_item)`   |
# | process        | `process(project, value)`              |
# | group process  | `process(project, group, members)`     |
# | member process | `process(project, member, group)`      |
#
# Windows show the *latest version* of a value: the value of that id at the end of the longest chain
# of these rows.
#
# Scripts ask for results with these functions:
#
# | Call                                | Gives                                  | Waits | Keeps in the workspace          |
# |:------------------------------------|:---------------------------------------|:------|:--------------------------------|
# | `materialize_items(workspace, ids)` | the latest version of each value       | yes   | nothing new                     |
# | `evaluate(workspace, computation)`  | the result of a computation            | yes   | its row, until the workspace closes |
#
# Three parts of the workspace keep information about a row:
#
# ```text
#     catalog, in memory          the state of each row, its inputs and its priority
#     cache, a DuckDB file        a record of each row, by its key: the revision of its last result,
#                                 or its error; and for a row of the pipeline, the values it gives,
#                                 with their metadata and labels. The next session knows from it
#                                 which rows are current, and has their values without running them
#     stores, one for each        each result, by its revision; for a row of the pipeline, each
#       type of result            value it gives, by the revision of the value. A MemoryStore, the
#                                 default, loses the results when Julia exits; a DuckDBStore, as a
#                                 project made with DataBrowserRecipes uses, keeps them in a file
# ```
#
# The key of a row is its position in the catalog. The cache saves each computation under its key
# (see "Names and revisions"), so that the computation gets the same key in the next session.
#
# Each worker takes a job from the catalog and runs it:
#
# ```text
#     take! a job ─▶ compute the revision of its row ─▶ did the cache save this revision?
#                                                        │ no                    │ yes
#                                                        ▼                       ▼
#                                    call the function with the       finish!: the row is current,
#                                    results of its inputs            or failed with the saved
#                                      │                │             error. The function does not
#                                      │ returns a      │ throws, or  run: the value comes from its
#                                      │ result of the  │ returns     store when something needs it
#                                      │ right type     │ another type
#                                      ▼                ▼
#                          keep the result in     save the error
#                          the store of its type  in the cache
#                          and its revision in
#                          the cache. A result
#                          isequal to the last
#                          result of the row
#                          keeps the revision of
#                          the last result
#                                      │                │
#                                      ▼                ▼
#                          finish!: the row is    finish!: the row is
#                          current                failed
#                                      │
#                                      ▼
#                          finished!: the pipeline adds the rows that the values of the result need
#
#     finish! belongs to the catalog: it ends the job and sets the state of the row.
#     finished! belongs to the pipeline: it adds rows, such as the process of each new value.
# ```
#
# The revision of a row identifies its result (see "Names and revisions"). A current row whose store
# no longer has its result runs again when something needs the result.

# ## Workers
#
# Worker tasks run the jobs: one for each Julia thread, and at least two. Jobs run in this order of
# priority, highest first:
#
# 1. what a window shows and what a script asks for: its values and computations (`VIEWED_ITEM`);
# 2. source items (`SOURCES_FIRST`);
# 3. the `process` methods, in the background (`BACKGROUND_ITEM`).
#
# By default, `open_workspace` sets `background_processing=false`: the workers read every source
# item, but run a `process` method only when a window or a script asks for its value.
#
# A `read` or a `process` must return a data item, or a vector of data items, each with an id that
# the row may give ([`Pipeline.jl`](Pipeline.md)); any other result fails the row. When a function
# throws, the row fails: the error is logged, the status panel of the browser shows the error next
# to its value, and the cache saves it. The `id`, `label`, `members` and `metadata` methods of the
# values count too, and so does a metadata value that the cache cannot hold, as a value of a type
# that DuckDB has no column type for. When reading a source item fails, its values leave the
# workspace until a later read succeeds. A `process` that fails gives no values, and the value it
# was given keeps the failed row as its latest version, until the row runs again. A failed row does
# not run again, even in a later session, until its revision changes: its code, an input or an
# argument changed. To run failed rows again without a change, open the workspace with
# `rebuild=true`, which empties its cache.
#
# When the store refuses a result, as a `DuckDBStore` refuses metadata that it cannot save, the row
# fails in the same way, but the cache does not save the error: the next session runs the row again.
#
# TODO: a way to run one failed row again, as after a file was locked for a moment.

"""
    start_workers!(workspace)

Start the worker tasks of the workspace: one for each Julia thread, and at least two.
"""
function start_workers!(workspace::Workspace)::Nothing
    Threads.nthreads(:interactive) == 0 && @warn("Julia runs without an interactive thread: a client waits while a computation runs. Start Julia with `--threads=auto,1`.", maxlog=1)
    for _ in 1:max(2, Threads.nthreads())
        push!(workspace.workers, Threads.@spawn work!(workspace))
    end
    return nothing
end

"""
    stop_workers!(workspace)

Close the catalog and wait until each worker task has finished its job and ended.
"""
function stop_workers!(workspace::Workspace)::Nothing
    close(workspace.catalog)
    foreach(wait, workspace.workers)
    empty!(workspace.workers)
    return nothing
end

"""
    work!(workspace)

The loop of one worker task: take the job of highest priority, run it, and wait when there is
none, until the catalog closes. Between two jobs, the worker lets the other tasks of its thread run. The worker counts the end of a job, even one that threw, in the
same take of the catalog lock as the next job, before it waits or returns. `work_counts` gives each
count at once.
"""
function work!(workspace::Workspace)::Nothing
    catalog = workspace.catalog
    job, yielded, started = nothing, time(), 0
    while true
        ## The other tasks of the default threads, such as `answer!` and the task that draws a
        ## plot, run between two jobs: with one default thread, they would wait for the last job.
        ## They run every 10 ms at most, so that short jobs do not wake them after each job.
        time() - yielded >= 0.01 && (yield(); yielded = time())
        job = @lock catalog.lock begin
            ended = job !== nothing
            ended && (workspace.running -= 1; workspace.completed += 1; called!(workspace, started, -1); notify(catalog.changed))
            while true
                waiting = queued(catalog)
                job = take!(catalog)
                job === nothing || catalog.closed || (workspace.running += 1; started = workspace.epoch; called!(workspace, started, 1))
                ## The counts and `keep!` follow the end of a job, the start of one, and the queued
                ## rows that `take!` drops because they can no longer start, which may be the last
                ## work of the workspace.
                if ended || job !== nothing || queued(catalog) < waiting
                    @atomic workspace.work = (workspace.completed, workspace.completed + workspace.running + queued(catalog), workspace.running)
                    changed!(workspace)
                end
                (job !== nothing || catalog.closed) && break
                ended = false
                wait(catalog.changed)
            end
            catalog.closed ? nothing : job
        end
        job === nothing && return nothing
        try
            ## The latest world, so that a job runs the code defined after the worker started.
            Base.invokelatest(run!, workspace, job)
        catch error
            @error "A job of the workspace failed" exception=(error, catch_backtrace())
        end
    end
end

"""
    run!(workspace, job)

Compute the row of `job`, keep its result, and add the rows that its values need. A row whose
current revision is the one the cache saved becomes current, or failed, without running, with the
revision of its saved result. When only the code that describes its values changed (see
[`revision`](@ref)), the row takes its values from their stores, and computes their ids, labels,
members and metadata again; it runs when a store no longer has one of them. A result `isequal` to
the last result of the row keeps the revision of the last result, so that the rows that read it
find the revisions they last ran with. A result of the wrong type fails the row: a `read` or a
`process` must return an `AbstractDataItem`, or a vector of them. So does a result that gives one id
twice, or a metadata value that the cache cannot hold. A result whose id conflicts with the result
of another row is kept, but gives no version of that id (see [`given!`](@ref)).
"""
function run!(workspace::Workspace, job::Job)::Nothing
    catalog, row = workspace.catalog, job.row
    ## Until `finish!` ends the job, every error fails the row, so that no row stays running without
    ## a job. The cache saves only the errors of the project's code, under the revision of the row:
    ## after any other error, the next session runs the row again.
    value, depth, at, record, current, previous = try
        @timed_dbg "job.revision" @lock catalog.lock @timed_dbg "job.revision.held" begin
            at = revision(workspace, row)
            record = get(workspace.cache.db, row.index, nothing)
            previous = (revision=Catalogs.revision(catalog, row), type=Catalogs.result_type(catalog, row))
            if record !== nothing && record.revision != at
                ## A row that runs no longer gives the result that the cache saved in an earlier
                ## session: the result or its values leave the stores.
                ## TODO: a row outside the pipeline that failed keeps its last result in its store, and
                ## the cache saves the failure without the revision of that result: when the session
                ## ends before the row has a result again, the store keeps that result for good.
                if previous.revision == 0 && isempty(record.failure)
                    workspace.items.rows.depth[row] === nothing && forget!(workspace, record.type, record.result_revision)
                    foreach(x -> forget!(workspace, x.type, value_revision(item_identity(workspace.cache.db, x.key).hash, record.result_revision)), record.items)
                end
                record = nothing
            end
            catalog[row], workspace.items.rows.depth[row], at, record, record !== nothing && described(workspace, row, record), previous
        end
    catch error
        return failed!(workspace, job, nothing, error, catch_backtrace())
    end
    pipeline = depth !== nothing
    pipeline && depth > MAX_VERSIONS && return failed!(workspace, job, nothing,
        ErrorException("$(@lock catalog.lock version_of(workspace, value)) did not converge: its versions keep changing after $MAX_VERSIONS calls"), backtrace())
    if current
        @timed_dbg "job.restore" @lock catalog.lock begin
            finish!(catalog, job; failed=!isempty(record.failure), revision=record.result_revision, type=record.type) &&
                restored!(workspace, row, record)
            publish!(workspace)
        end
        return nothing
    end
    ## When only the code that describes the values changed, the row takes them from their stores.
    found = record === nothing || !isempty(record.failure) ? [nothing] :
        only(kept(workspace, [Tuple{Type,UInt64}[(x.type, value_revision(item_identity(workspace.cache.db, x.key).hash, record.result_revision))
            for x in record.items]]))
    reuse = !isempty(found) && all(!isnothing, found)
    output = try
        reuse ? (record.type <: AbstractVector ? convert(record.type, something.(found)) : something(only(found))) :
            @timed_dbg "job.call" call(workspace, row, value)
    catch error
        return failed!(workspace, job, at, error, catch_backtrace())
    end
    given = output isa AbstractVector ? output : [output]
    pipeline && !all(x -> x isa AbstractDataItem, given) && return failed!(workspace, job, at,
        ErrorException("$(function_name(value.f)) returned a $(typeof(output)), not an item or a vector of items"), backtrace())
    ## A value `isequal` to the version that a call of `process` takes is no new version: the chain
    ## of versions of its id ends there.
    taken_id = pipeline && value.f === process ? @lock(catalog.lock, workspace.items.values.id[value.args[2]::ItemKey]) : nothing
    if !reuse && taken_id !== nothing && any(x -> id(x) == taken_id, given)
        taken = try
            resolved(workspace, value.args[2])
        catch error
            return failed!(workspace, job, nothing, error, catch_backtrace())
        end
        new = filter(x -> !(id(x) == id(taken) && Base.invokelatest(isequal, x, taken)), given)
        length(new) == length(given) || (output = given = new)
    end
    ## The ids, labels, members and metadata of the values are the project's code too: when it
    ## throws, the cache saves the failure with the types of the values, whose code describes them.
    ## Each value gets the key that the cache gives to its id among the values of the row.
    ## TODO: when the row is removed while it runs, the new keys given here are never freed.
    db, ids, items, item_metadata = workspace.cache.db, String[], SavedItem[], Dict{Symbol,Any}[]
    try
        pipeline && append!(ids, id(x) for x in given)
        pipeline && append!(items, (; key=item_key!(db, row.index, x), depth, label=label(workspace.project, v), type=typeof(v),
            members=v isa AbstractGroup ? members(v) : nothing) for (x, v) in zip(ids, given))
        pipeline && append!(item_metadata, metadata_dict(metadata(x)) for x in given)
        allunique(ids) || error("it gives the id \"$(first(x for x in ids if count(==(x), ids) > 1))\" twice")
    catch error
        return failed!(workspace, job, at, error, catch_backtrace(), unique(typeof.(given)))
    end
    ## A result `isequal` to the last result of the row, which its store still has, is the same
    ## result: the row keeps the revision of the last result. The readers of a row of the pipeline
    ## find its values by id, so the ids count too. `isequal` is the project's code: when it throws,
    ## the results differ.
    ## TODO: compare each value of a row of the pipeline on its own. The revision of a value follows
    ## the revision of the whole row, so one changed value of a read runs the `process` of every value
    ## again.
    ## TODO: when the values from the stores get other ids, those under the old ids stay in the stores.
    same = reuse ? isequal([x.key for x in items], [x.key for x in record.items]) :
        previous.revision != 0 && typeof(output) === previous.type && @timed_dbg "job.compare" try
            found = only(kept(workspace, [row]))
            before = found === nothing ? nothing : output isa AbstractVector ? something(found) : [something(found)]
            before !== nothing && Base.invokelatest(isequal, before, given) && (!pipeline || isequal(id.(before), ids))
        catch
            false
        end
    ## The same result keeps its revision, under which its store has it already.
    result = !same ? at : reuse ? record.result_revision : previous.revision
    ## A row of the pipeline keeps each value under its own revision.
    outputs = Given[(; key=ItemKey(x.key), id=v, x.type, x.label, x.members,
        revision=value_revision(item_identity(db, x.key).hash, result)) for (x, v) in zip(items, ids)]
    kept_as = pipeline ? UInt64[x.revision for x in outputs] : result
    written = !same && keepable(catalog, job)
    try
        @timed_dbg "job.keep" written && keep!(workspace, value, output, kept_as)
    catch error
        return failed!(workspace, job, nothing, error, catch_backtrace())
    end
    saved = false
    @timed_dbg "job.finish" @lock catalog.lock @timed_dbg "job.finish.held" try
        ## A result that the row does not keep leaves the store.
        finish!(catalog, job; revision=result, type=typeof(output)) ||
            return written ? keep!(workspace, value, output, kept_as; forget=true) : nothing
        ## The last result of the row leaves its store; for a row of the pipeline, `given!` does the
        ## same with each value.
        pipeline || previous.revision in (0, result) || forget!(workspace, previous.type, previous.revision)
        haskey(workspace.errors, row) && (workspace.errors = Base.delete(workspace.errors, row))
        ## The cache saves the record of the row whole, or throws and changes nothing when it cannot
        ## hold one of the metadata values. The table `items` then takes the same metadata.
        @timed_dbg "job.finish.record" db[row.index] = (; revision=at, result_revision=result,
            item_revision=revision(workspace, row, [x.type for x in items]), type=typeof(output), failure="", items,
            metadata=item_metadata)
        saved = true
        if pipeline
            @timed_dbg "job.finish.finished!" finished!(workspace, row, outputs)
            foreach((output, x) -> store!(workspace.items, output.key, x), outputs, item_metadata)
        end
        @timed_dbg "job.finish.publish!" publish!(workspace)
    catch error
        ## When the cache cannot hold a metadata value, the row fails, and the cache saves the
        ## failure.
        written && keep!(workspace, value, output, kept_as; forget=true)
        failed!(workspace, job, saved ? nothing : at, error, catch_backtrace(), unique(typeof.(given)))
    end
    return nothing
end

"""
    failed!(workspace, job, revision, error, backtrace, types=())

Fail the row of `job` and save its message in the cache under `revision`, so that the next session
shows the same failure without running the row. `types` are the types of the values that the row
gave when describing them failed: the cache saves the failure until their `label`, `id`, `members`
or `metadata` methods change too. A `revision` of `nothing` removes the record of the row from the
cache instead, so that the next session runs the row. The message goes to `report_error`, and the
status panel of the browser shows the message next to the value. A row of the pipeline that fails
gives no values.
"""
function failed!(workspace::Workspace, job::Job, at::Union{Nothing,UInt64}, error, backtrace, types=())::Nothing
    catalog, row = workspace.catalog, job.row
    context = @lock catalog.lock begin
        depth, f = workspace.items.rows.depth[row], catalog[row].f
        about = depth == 0 ? "Source item: $(subject(workspace, row))" :
            depth !== nothing ? "Function: $(function_name(f))\n  Item: $(subject(workspace, row))" :
            "Computation: $(subject(workspace, row))"
        "A computation failed\n  $about\n  Source: $(DataBrowserAPI.source_description(workspace.source))"
    end
    message = DataBrowserAPI.error_summary(error, backtrace) * "\n\n" * context
    @lock catalog.lock begin
        finish!(catalog, job; failed=true) || return nothing
        workspace.errors = Base.PersistentDict(workspace.errors, row => subject(workspace, row) => "$(function_name(catalog[row].f)) failed: " * message)
        ## TODO: a record removed here may leave its values in the stores.
        at === nothing ? delete!(workspace.cache.db, row.index) : (workspace.cache.db[row.index] = (;
            revision=at, result_revision=UInt64(0), item_revision=revision(workspace, row, types), type=Tuple{types...},
            failure=message, items=SavedItem[], metadata=Dict{Symbol,Any}[]))
        workspace.items.rows.depth[row] === nothing || finished!(workspace, row, nothing)
        publish!(workspace)
    end
    DataBrowserAPI.report_error(context, error, backtrace)
    return nothing
end

"""
    failure(workspace, row) -> String

The message of the failed row that `row` waits for, or of `row` itself when it failed.
"""
function failure(workspace::Workspace, row::ComputationKey)::String
    catalog = workspace.catalog
    @lock catalog.lock while Catalogs.state(catalog, row) != Catalogs.FAILED
        stuck = findfirst(input -> Catalogs.stuck(catalog, input), Catalogs.inputs(catalog, row))
        stuck === nothing && return catalog.closed ? "The workspace was closed" : "The computation was removed from the workspace"
        row = Catalogs.inputs(catalog, row)[stuck]
    end
    return last(get(workspace.errors, row, "" => "The computation failed"))
end

"""
    call(workspace, row, computation)

Call the function of `computation`, the value of `row`, with the results of its inputs, and record
how long it took and whether it threw.
"""
function call(workspace::Workspace, row::ComputationKey, value::Computation)
    args = map(x -> resolved(workspace, row, x), value.args)
    started, succeeded = time_ns(), false
    try
        output = Base.invokelatest(value.f, args...; value.settings...)
        succeeded = true
        return output
    finally
        execution = ComputationExecution((time_ns() - started) / 1.0e9, now(), succeeded)
        @lock workspace.catalog.lock row in workspace.catalog && write!(workspace.items, workspace.items.rows.execution, row.index, execution)
    end
end

"""
    Members{T}

The values of the members of a group that its `process` receives: a vector that reads each value from
its store when the code reads it, so that a group process holds only the members that its code
keeps. The vector reads `MEMBER_BATCH` values at a time and keeps only the last batch.
"""
mutable struct Members{T} <: AbstractVector{T}
    const workspace::Workspace
    ## The id of each member value, the row that gives it, and its type and revision in its store.
    const ids::Vector{String}
    const rows::Vector{ComputationKey}
    const keys::Vector{Tuple{Type,UInt64}}
    const lock::ReentrantLock
    batch::Int
    values::Vector{Any}
end

# TODO(scale): a batch of a number of values, whatever their size.
const MEMBER_BATCH = 256

Base.size(members::Members) = (length(members.ids),)

function Base.getindex(members::Members{T}, index::Int)::T where {T}
    @boundscheck checkbounds(members, index)
    batch = cld(index, MEMBER_BATCH)
    @lock members.lock begin
        if members.batch != batch
            numbers = (batch - 1) * MEMBER_BATCH + 1:min(batch * MEMBER_BATCH, length(members))
            found = kept(members.workspace, [Tuple{Type,UInt64}[members.keys[n]] for n in numbers])
            ## A value missing from its store is computed again, with the other values of its row.
            members.values = Any[only(value) === nothing ? pick(computed!(members.workspace, members.rows[n]), members.ids[n]) :
                something(only(value)) for (value, n) in zip(found, numbers)]
            members.batch = batch
        end
        return members.values[index - (batch - 1) * MEMBER_BATCH]
    end
end

# The value that a function receives for an argument: the key of a row stands for its result, an
# `ItemKey` for the value with that key, and the values of members that the row takes are a
# `Members` vector, in the order of the members.
function resolved(workspace::Workspace, row::ComputationKey, ::MemberValues{T}) where {T}
    catalog, values = workspace.catalog, workspace.items.values
    ids, rows, keys = String[], ComputationKey[], Tuple{Type,UInt64}[]
    @lock catalog.lock for (x, at) in member_values(workspace, row)
        found = output(workspace, at, x)
        found === nothing && continue
        ## A group process that takes a version made by a member process with the same group would
        ## make a later version of the group, then of the member, without end: the project fails.
        group, version = version_of(workspace, row), at
        while catalog[version].f === process
            value = catalog[version]
            length(value.args) == 3 && value.args[3] isa ItemKey && values.id[value.args[3]] == group &&
                error("the member process of \"$x\" in \"$group\" gives the version of \"$x\" that this group process takes, so each gives a later version of the other without end: change the type that one of them returns")
            version = catalog.call(value.args[2])::ComputationKey
        end
        push!(ids, x); push!(rows, at); push!(keys, (values.type[found], values.revision[found]))
    end
    return Members{T}(workspace, ids, rows, keys, ReentrantLock(), 0, Any[])
end
resolved(workspace::Workspace, ::ComputationKey, x) = resolved(workspace, x)
resolved(workspace::Workspace, x::ComputationKey) = only(results(workspace, [x]))
# A value missing from its store is computed again, with the other values of its row.
function resolved(workspace::Workspace, x::ItemKey)
    values = workspace.items.values
    x_id, key = @lock workspace.catalog.lock (values.id[x], (values.type[x], values.revision[x]))
    found = only(only(kept(workspace, [Tuple{Type,UInt64}[key]])))
    return found === nothing ? pick(computed!(workspace, workspace.catalog.call(x)::ComputationKey), x_id) : something(found)
end
resolved(workspace::Workspace, x::Tuple) = map(v -> resolved(workspace, v), x)
function resolved(workspace::Workspace, x::AbstractVector)
    ## Results of rows, read together, in a vector of their common type.
    eltype(x) === ComputationKey && return identity.(results(workspace, x))
    return any(v -> v isa Union{ComputationKey,ItemKey,Tuple,AbstractVector}, x) ? map(v -> resolved(workspace, v), x) : x
end
resolved(::Workspace, x) = x
resolved(::Workspace, x::Selection) = x

# ## Names and revisions
#
# The cache saves the computation of each row under its key: the number of its function, and its
# arguments and settings, written with `Serialization`. An argument that is the result of another row
# is the key of that row, and an argument that is one value of another row is the `ItemKey` of that
# value, so the saved `fit(a/1)` holds the key of the value `a/1` that a row of the pipeline gives,
# whatever the number of rows that the computation reads through it. The next session finds the
# saved computation by integers: the number of its function, of the source item that it reads, and
# its first `ItemKey` and `ComputationKey`. These integers say everything about a read and about a
# `process`, so the cache reads saved arguments back, when it opens, only for other computations,
# such as a fit (see [`computation_key!`](@ref)). A row has the same key in the next session while the cache has its
# record, so a row that reads it finds its own record too. A computation whose function or arguments
# cannot be saved or read back, such as an anonymous function, is not found, and runs again. When the
# workspace closes, the cache keeps only the computations of this session.
#
# Before a row runs, the workspace computes its revision, a hash of the name of its
# function, the code revision of the function, the revisions of the results of its inputs, and its
# other arguments and settings: the same revision means the same result, even in another session. A
# source item contributes its id and its fingerprint, such as the modification time of a file; a
# source item without a fingerprint gives a new revision each time, so that it is always read again.
#
# The result of the row gets this revision, unless the row had a result before and the new result is
# `isequal` to it: then the row keeps the revision of its last result. For a row of the pipeline,
# the ids of its values must be equal too. The readers of the row then compute the revisions they
# last ran with, and become current without calling their functions: when an edit of a `process`
# method changes nothing in what it returns, the rows that read its values do not call their
# functions again. Each value that a row of the pipeline gives has a revision of its own, a hash of
# its id and the revision of the result of the row, which the `process` of the value uses as the
# revision of its input (see [`value_revision`](@ref)).
#
# The cache saves a *record* of each row under its key: its computation, the revision that it
# computed before it ran, the revision of its result, its error when it failed, and the
# values it gives, with their labels and metadata. The record also holds the *item revision* of the
# row, the code revision of the `label`, `id`, `members` and `metadata` methods of the types of its
# values. The next session gives the key to the first row with that computation, and each value that
# the row gives the same `ItemKey` as before.
#
# The *code revision* of a function, which the revision of a row uses, is a hash of the code that
# the function can reach; the workspace keeps it in memory (see "Code changes"). The catalog also
# counts the *changes* of each row: the number rises when the code, an input or the computation of
# the row changes, so that the workspace drops the result of a job that started before (see
# [`Catalogs.jl`](../Catalogs.md)).
#
# `revision(workspace, computation)` and `revision(workspace, ids)` are numbers that a window
# compares to know when to draw again; they follow the changes of the rows. `cache[key] = record`
# saves the record of a row whole, and `get(cache, key, nothing)` reads it.
#
# When a workspace opens again, a row whose saved revision and item revision are those it computes
# now is current, with the revision of its saved result, or failed with its saved error, without
# running. Its metadata is the metadata that the cache saved, and its value comes from its store;
# when the store no longer has it, as a `MemoryStore` after a restart, the row runs again when
# something needs its value. When only the item revision differs, as after an edit of a `label`
# method, the row takes its values from their stores and computes their labels, ids, members and
# metadata again, without calling its function (see [`run!`](@ref)).

"""
    revision(workspace, row) -> UInt64

The revision of `row`, which it computes before it runs: the same revision means the same result,
even in another session. It follows the code of its function, the revisions of the results of its
inputs, and its other arguments and settings. Its result gets this revision, or keeps the revision
of the last result when the two are `isequal` (see [`run!`](@ref)). The caller holds the catalog
lock.
"""
function revision(workspace::Workspace, row::ComputationKey)::UInt64
    value = workspace.catalog[row]
    signature = Tuple{typeof(value.f),map(x -> argument_type(workspace, x), value.args)...}
    get!(() -> Type[signature], workspace.signatures, row)[1] = signature
    ## Types and symbols hash differently in another session; their names do not.
    seed = hash(asked(workspace, function_name, value.f), hash(code!(workspace, signature, value.f).revision.hash))
    for x in value.args
        seed = hash(argument_revision(workspace, row, x), seed)
    end
    return isempty(value.settings) ? seed : hash(repr(value.settings), seed)
end

"""
    revision(workspace, row, types) -> UInt64

The item revision of `row`: the code revision of the `label`, `id`, `members` and `metadata`
methods of `types`, the types of the values that the row gives. When it changes, the row computes
the labels, ids, members and metadata of its values again (see [`run!`](@ref)). The caller holds
the catalog lock, and computed `revision(workspace, row)` before.
"""
function revision(workspace::Workspace, row::ComputationKey, types)::UInt64
    ## The signature of the call stays first, followed by one signature for each type.
    signatures, seed = resize!(workspace.signatures[row], 1), UInt64(0)
    for T in types
        signature = Tuple{typeof(label),typeof(workspace.project),T}
        signature in Iterators.drop(signatures, 1) && continue
        push!(signatures, signature)
        seed = hash(code!(workspace, signature, label).revision.hash, seed)
    end
    return seed
end

"""
    value_revision(id_hash, revision) -> UInt64

The revision of a value that a row of the pipeline gives, from `id_hash`, the `hash` of its id, and
`revision`, the revision of the result of the row: the rows that read the value, and the store of its
type, use it. The cache keeps the hash of the id of each value with its key (see `item_identity`).
"""
value_revision(id_hash::UInt64, at::UInt64)::UInt64 = hash(id_hash, at)

argument_type(workspace::Workspace, x::ComputationKey) = Catalogs.result_type(workspace.catalog, x)
argument_type(workspace::Workspace, x::ItemKey) = workspace.items.values.type[x]
argument_type(::Workspace, ::MemberValues{T}) where {T} = Members{T}
argument_type(::Workspace, x) = typeof(x)

# The values of members count as the sum of a hash of the id and the revision of each, which the
# workspace keeps as they change (see `input!`).
argument_revision(workspace::Workspace, row::ComputationKey, ::MemberValues)::UInt64 = workspace.taken[row].revision
argument_revision(workspace::Workspace, ::ComputationKey, x)::UInt64 = argument_revision(workspace, x)
argument_revision(workspace::Workspace, x::ComputationKey)::UInt64 = Catalogs.revision(workspace.catalog, x)
argument_revision(workspace::Workspace, x::ItemKey)::UInt64 = workspace.items.values.revision[x]
argument_revision(workspace::Workspace, x::Union{Tuple,AbstractVector{<:Union{ComputationKey,ItemKey}}})::UInt64 =
    foldl((seed, v) -> hash(argument_revision(workspace, v), seed), x; init=UInt64(0))
argument_revision(workspace::Workspace, x::Selection)::UInt64 = foldl((seed, row) -> hash(Catalogs.revision(workspace.catalog, row), seed),
    Catalogs.input_keys(workspace.catalog, x); init=hash(argument_id(x)))
# A source item without a fingerprint may have changed at any time: its result is never the saved
# one.
argument_revision(::Workspace, x::AbstractDataSourceItem)::UInt64 =
    fingerprint(x) === nothing ? rand(UInt64) : hash(id(x), hash(repr(fingerprint(x))))
argument_revision(::Workspace, x)::UInt64 = hash(argument_id(x))

"""
    code!(workspace, signature, f) -> Code

The code that the rows of `signature` run, followed from the roots that [`code_roots`](@ref) gives,
with its code revision. It is computed once for each signature, and again after a code change. The
caller holds the catalog lock.
"""
function code!(workspace::Workspace, signature::Type, f)::Code
    return get!(workspace.code, signature) do
        roots = code_roots(workspace.project, signature, f)
        code = Code(f, roots, Base.get_world_counter(), code_revision(roots))
        warn_untracked(signature, code)
        code
    end
end

"""
    code_roots(project, signature, f) -> Vector

The functions, methods and types whose code runs when a function is called with the argument
types of `signature`. For `read` and `process`, these are the types of the arguments after the
project, and the methods of the project that can apply to them; the values of the members of a
group count as their type. For the signature `Tuple{typeof(label),P,T}`, which describes the values
of type `T` (see [`revision`](@ref)), these are `T` and its `label`, `id`, `members` and `metadata`
methods. Else the root is the function. A callable object that is not a function, such as a fit,
runs the methods that make its type callable, whose parameters include the types of the functions
it holds. A type, such as `SourceGroup`, runs its constructors.
"""
function code_roots(project::AbstractProject, signature::Type, f)::Vector
    if f === read || f === process
        types = Any[T <: Members ? eltype(T) : T for T in fieldtypes(signature)[3:end]]
        return Any[types; collect(methods(f, Tuple{fieldtypes(signature)[2:end]...}))]
    end
    return f isa Function ? Any[f] : Any[f isa Type ? f : typeof(f); collect(methods(f))]
end
function code_roots(project::AbstractProject, ::Type{<:Tuple{typeof(label),Any,T}}, f)::Vector where {T}
    signatures = [(label, Tuple{typeof(project),T}), (label, Tuple{T}), (id, Tuple{T}), (members, Tuple{T}), (metadata, Tuple{T})]
    return Any[T; [method for (g, types) in signatures for method in methods(g, types)]]
end

"""
    restore!(workspace, row) -> Bool

Give `row` the result that the cache saved for it, with the revision of that result, when the
revision and the item revision of the row are those of its record, and its inputs are current,
without a job. Return whether it did. The caller holds the catalog lock.
"""
function restore!(workspace::Workspace, row::ComputationKey)::Bool
    catalog = workspace.catalog
    Catalogs.state(catalog, row) in (Catalogs.MISSING, Catalogs.STALE) || return false
    all(input -> Catalogs.state(catalog, input) == Catalogs.CURRENT, Catalogs.inputs(catalog, row)) || return false
    ## The revision of the row is computed only when the cache saved a record for the row.
    record = get(workspace.cache.db, row.index, nothing)
    record === nothing && return false
    @timed_dbg("restore.revision", record.revision == revision(workspace, row) && described(workspace, row, record)) || return false
    Catalogs.restore!(catalog, row; failed=!isempty(record.failure), revision=record.result_revision, type=record.type) || return false
    @timed_dbg "restore.restored!" restored!(workspace, row, record)
    return true
end

# Whether the code that describes the values of `record`, the record of `row`, is the code that
# describes them now. A row that failed while describing its values saved their types as the type
# of its result, a `Tuple`.
described(workspace::Workspace, row::ComputationKey, record)::Bool = record.item_revision ==
    revision(workspace, row, isempty(record.failure) ? (x.type for x in record.items) : fieldtypes(record.type))

# The values of a row, or its error, as its record holds them; the table `items` took their metadata
# from the cache when the workspace opened.
function restored!(workspace::Workspace, row::ComputationKey, record)::Nothing
    failed = !isempty(record.failure)
    failed && (workspace.errors = Base.PersistentDict(workspace.errors,
        row => subject(workspace, row) => "$(function_name(workspace.catalog[row].f)) failed: " * record.failure))
    workspace.items.rows.depth[row] === nothing && return nothing
    outputs = @timed_dbg "restored.outputs" Given[let identity = item_identity(workspace.cache.db, x.key)
        (; key=ItemKey(x.key), identity.id, x.type, x.label, x.members, revision=value_revision(identity.hash, record.result_revision))
    end for x in record.items]
    @timed_dbg "restored.finished!" finished!(workspace, row, failed ? nothing : outputs)
    return nothing
end

# ## Results
#
# A store keeps each result under its revision, so that a row that is current does not run again
# for each task that needs its value. Each value that a row of the pipeline gives goes to the store
# of its own type, under the revision of the value. The same revision means the same result, in any
# workspace and session: workspaces can share a store, and a store can keep its results from one
# session to the next. When a row gets a result with another revision, its last result leaves the
# store. `storage(project, T)` chooses the store for results of type `T`: items, or any other Julia
# value. By default, each result type has its own `MemoryStore` of 64 MiB, which removes the least
# recently used results first, and loses them when Julia exits.
# A project made with DataBrowserRecipes keeps the results of every type in one `DuckDBStore`, the
# file `values.duckdb` in the folder of its Julia environment, which all such projects of that
# environment share, so the results stay from one session to the next. A project can choose another
# size, or another store:
#
# ```julia
# DataBrowserAPI.storage(::MyProject, ::Type{MyItem}) = MemoryStore(; max_bytes=512 * 1024^2)
# DataBrowserAPI.storage(::MyProject, ::Type{MyFit}) = DuckDBStore(joinpath(@__DIR__, "results.duckdb"))
# ```
#
# A store of `nothing` keeps no results of that type: the row runs again when something needs its
# value. When `storage` throws, as when another Julia process has the file of a `DuckDBStore` open,
# the workspace warns and keeps the results of that type in a `MemoryStore`. A result that its
# store cannot read counts as lost: the row runs again. A store receives each result as the
# project's code returned it, and gives copies, so that a reader that changes its copy never changes
# the stored result; the docstring of `AbstractStore` gives its methods. Four kinds of results never go
# to a store:
#
# - `nothing`;
# - a `Selection`, which reads the workspace each time something takes an item from it;
# - the result of `view(item, selection)`, the part of an item that a window chose;
# - the result of `pick`, one value taken from the result of another row, whose store has it.

"""
    store(workspace, type) -> Union{Nothing,AbstractStore}

The store that the project chooses for results of `type`, asked once for each type. It is `nothing`
for the types of results that never go to a store, `Nothing` and `Selection`, and when `storage`
gives `nothing`. When `storage` throws, it is a `MemoryStore`, with a warning. [`keep!`](@ref) also
skips the result of `view`.

A store file written by an older version of DataBrowser is handled as an old cache file: while the
cache rebuilds, its file is deleted and the store starts over; otherwise, the results stay in
memory, and the workspace keeps the error, so that the browser offers a rebuild.
"""
function store(workspace::Workspace, type::Type)::Union{Nothing,AbstractStore}
    type <: Union{Nothing,Selection} && return nothing
    return @lock workspace.stores_lock get!(workspace.stores, type) do
        try
            try
                Base.invokelatest(DataBrowserAPI.storage, workspace.project, type)
            catch error
                error isa ProjectCacheSchemaError && workspace.cache.operation === :rebuild || rethrow()
                DataBrowserCache._remove_cache_files!(error.path)
                Base.invokelatest(DataBrowserAPI.storage, workspace.project, type)
            end
        catch error
            if error isa ProjectCacheSchemaError
                @atomicreplace workspace.cache.disk_error nothing => error
                @warn("A store file is out of date: its results are kept in memory until the cache rebuilds",
                    store=error.path, maxlog=1)
            else
                @warn("The store of a result type cannot be used: its results are kept in memory", type,
                    exception=(error, catch_backtrace()), maxlog=1)
            end
            DataBrowserCache.MemoryStore()
        end
    end
end

"""
    keep!(workspace, computation, result, revision; forget=false)
    keep!(workspace, computation, result, revisions; forget=false)

Save `result`, the result of `computation`, in the store of its type, under `revision`,
the revision of the result. For a row of the pipeline, save each value of the result in the store of
the type of the value, under its revision in the vector `revisions` (see [`value_revision`](@ref)).
The result of `view(item, selection)`, and one value picked from the result of another row, is not
saved: it is made again when needed, and another copy of the item would push other results out.
With `forget=true`, delete from the stores what `keep!` saves for `result`.
"""
keep!(workspace::Workspace, value::Computation, output, at::UInt64; forget::Bool=false)::Nothing =
    keep!(workspace, value, [output], [at]; forget)
function keep!(workspace::Workspace, value::Computation, output, revisions::Vector{UInt64}; forget::Bool=false)::Nothing
    value.f in (view, pick) && return nothing
    for (key, x) in zip(revisions, output isa AbstractVector ? output : [output])
        place = store(workspace, typeof(x))
        place === nothing || (forget ? delete!(place, typeof(x), key) : write(place, key, x))
    end
    return nothing
end

# Delete the result of type `type` and revision `at` from its store.
function forget!(workspace::Workspace, type::Type, at::UInt64)::Nothing
    place = store(workspace, type)
    place === nothing || delete!(place, type, at)
    return nothing
end

# The type and the revision under which the stores keep the result of a row, or for a row of the
# pipeline, each value that it gives, from its depth, the keys of the values that it gave, with the
# cells `values` of these values, and `stored`, the type and the revision of its result.
store_keys(values, depth, outputs, stored::Tuple{Type,UInt64})::Vector{Tuple{Type,UInt64}} = depth !== nothing ?
    Tuple{Type,UInt64}[(values.type[x], values.revision[x]) for x in something(outputs, ())] : [stored]

"""
    results(workspace, rows) -> Vector{Any}

The results of `rows`, which are current: from their stores, read together for each type, or else
computed again with [`computed!`](@ref).
"""
function results(workspace::Workspace, rows::Vector{ComputationKey})::Vector{Any}
    found = kept(workspace, rows)
    return Any[value === nothing ? computed!(workspace, row) : something(value) for (row, value) in zip(rows, found)]
end

"""
    kept(workspace, rows) -> Vector{Union{Nothing,Some}}

The results of `rows` that a store still has, as `Some(result)`, and `nothing` for each result that
must be computed again. The result of a row of the pipeline is read from the stores of its values,
and must be computed again when one of them is missing, or when the row has no values, as after it
failed. The results of `view` and `pick`, which `keep!` does not save, are always computed again.
"""
function kept(workspace::Workspace, rows::Vector{ComputationKey})::Vector{Union{Nothing,Some}}
    catalog, items = workspace.catalog, workspace.items
    return kept(workspace, @lock catalog.lock [let depth = items.rows.depth[row], outputs = items.rows.outputs[row],
            stored = (Catalogs.result_type(catalog, row), Catalogs.revision(catalog, row))
        (catalog[row].f, depth, outputs, stored, store_keys(items.values, depth, outputs, stored))
    end for row in rows])
end
# The results of `rows`, which `version` shows current, from the cells of `version`: without the
# catalog lock.
kept(workspace::Workspace, version::Version, rows::Vector{ComputationKey})::Vector{Union{Nothing,Some}} = kept(workspace,
    [let depth = version.rows.depth[row], outputs = version.rows.outputs[row], stored = something(version.rows.stored[row])
        (something(version.rows.computation[row]).f, depth, outputs, stored, store_keys(version.values, depth, outputs, stored))
    end for row in rows])
# The results of rows, each given as its function, its depth, the values that it gave, the type and
# the revision of its result, and the types and revisions under which the stores keep it.
function kept(workspace::Workspace, facts::Vector)::Vector{Union{Nothing,Some}}
    vectors = [depth !== nothing && first(stored) <: AbstractVector for (_, depth, _, stored, _) in facts]
    found = kept(workspace, Vector{Tuple{Type,UInt64}}[parts for (_, _, _, _, parts) in facts])
    ## Any other result has one part, or none when a row of the pipeline failed.
    return Union{Nothing,Some}[f in (view, pick) || vector && outputs === nothing || any(isnothing, values) ? nothing :
        vector ? Some(identity.(something.(values))) : get(values, 1, nothing) for ((f, _, outputs, _, _), values, vector) in zip(facts, found, vectors)]
end

"""
    kept(workspace, parts) -> Vector{Vector{Union{Nothing,Some}}}

The values kept by the stores under each type and revision of `parts`, as `Some(value)`, and
`nothing` for each value missing from its store. The values of one type are read together, outside
any lock.
"""
function kept(workspace::Workspace, parts::Vector{Vector{Tuple{Type,UInt64}}})::Vector{Vector{Union{Nothing,Some}}}
    found = [Vector{Union{Nothing,Some}}(nothing, length(part)) for part in parts]
    by_type = IdDict{Type,Vector{Tuple{Int,Int}}}()
    for (position, part) in enumerate(parts), (index, (type, _)) in enumerate(part)
        type === Nothing ? (found[position][index] = Some(nothing)) : push!(get!(Vector{Tuple{Int,Int}}, by_type, type), (position, index))
    end
    for (type, places) in by_type
        place = store(workspace, type)
        place === nothing && continue
        read_values = try
            read(place, type, [parts[position][index][2] for (position, index) in places])
        catch error
            @warn("A store could not read results: they are computed again", type, exception=(error, catch_backtrace()), maxlog=1)
            continue
        end
        for ((position, index), value) in zip(places, read_values)
            value === nothing || (found[position][index] = Some(value))
        end
    end
    return found
end

"""
    computed!(workspace, row)

Compute the result of a current row again, once for all the tasks that ask for it at the same
time, and keep it. The row stays current: it ran before with the same revision, and its store had
dropped the result.
"""
function computed!(workspace::Workspace, row::ComputationKey)
    ## TODO: this reads the catalog under its lock, so a client that asks for a result that its
    ## store lacks waits for the lock.
    catalog = workspace.catalog
    one = @lock catalog.lock get!(ReentrantLock, workspace.row_locks, row)
    @lock one begin
        found = only(kept(workspace, [row]))
        found === nothing || return something(found)
        value, pipeline, before, at, started = @lock catalog.lock (catalog[row], workspace.items.rows.depth[row] !== nothing,
            Catalogs.changes(catalog, row), Catalogs.revision(catalog, row), (called!(workspace, workspace.epoch, 1); workspace.epoch))
        output = try
            call(workspace, row, value)
        finally
            @lock catalog.lock called!(workspace, started, -1)
        end
        @lock catalog.lock Catalogs.changes(catalog, row) == before || return output
        keep!(workspace, value, output, pipeline ?
            UInt64[value_revision(hash(id(x)), at) for x in (output isa AbstractVector ? output : [output])] : at)
        return output
    end
end

"""
    publish!(workspace)

Delete the results in the stores and the records in the cache of the rows that were removed, forget
what the workspace kept in memory for the rows that lost their result, free the keys of the values
that nothing takes or returns any more, and wake the tasks that wait for the workspace, and the
browser. The caller holds the catalog lock.
"""
function publish!(workspace::Workspace)::Nothing
    catalog = workspace.catalog
    for row in lost!(catalog)
        write!(workspace.items, workspace.items.rows.execution, row.index, nothing)
        haskey(workspace.errors, row) && (workspace.errors = Base.delete(workspace.errors, row))
        Catalogs.state(catalog, row) == Catalogs.REMOVED || continue
        forget!(workspace, Catalogs.result_type(catalog, row), Catalogs.revision(catalog, row))
        delete!(workspace.cache.db, row.index)
        foreach(found -> delete!(found, row), (workspace.signatures, workspace.row_locks, workspace.evaluated))
        ## The cells of a removed row go back to the defaults, those of `NOWHERE`.
        foreach(column -> write!(workspace.items, column, row.index, column[Catalogs.NOWHERE]), workspace.items.rows)
    end
    ## A value that no row takes and no record of the cache returns frees its key. The key goes to
    ## another value once every call that started before has ended, as such a call may still read
    ## the value: then the cells of the value go back to the defaults, those of `NO_VALUE`.
    db, freed = workspace.cache.db, false
    for x in [Catalogs.unused!(catalog); ItemKey.(DataBrowserCache.unreturned!(db))]
        Catalogs.uses(catalog, x) == 0 && DataBrowserCache.free_item_key!(db, x.index, workspace.epoch) && (freed = true)
    end
    freed && (workspace.epoch += 1)
    for key in DataBrowserCache.reuse_item_keys!(db, isempty(workspace.calls) ? workspace.epoch : minimum(keys(workspace.calls)))
        store!(workspace.items, ItemKey(key), Dict{Symbol,Any}())
        foreach(column -> write!(workspace.items, column, key, column[NO_VALUE]), workspace.items.values)
    end
    ## Wakes the tasks that wait for the scan or for the workspace to be idle.
    notify(catalog.changed)
    changed!(workspace)
    return nothing
end

# Count one more call that runs, or one less (`change` -1), that started in `epoch`. The caller
# holds the catalog lock.
function called!(workspace::Workspace, epoch::Int, change::Int)::Nothing
    count = get(workspace.calls, epoch, 0) + change
    count == 0 ? delete!(workspace.calls, epoch) : (workspace.calls[epoch] = count)
    return nothing
end

# ## Code changes
#
# Each signature of a row, its function and the types of its arguments, has a code revision: a
# content hash of the code it can reach from its roots ([`CodeRevisions.jl`](../CodeRevisions.md)).
# The roots of a row of the pipeline are the types of its arguments and the methods of the project
# that can apply to them. A Recipes project defines these methods from its registrations, with the callbacks in
# them, so a changed callback is changed code too. The values that the row gives add a signature for
# each of their types, whose roots are the type and its `label`, `id`, `members` and `metadata`
# methods: when only these change, the row computes the labels, ids, members and metadata of its
# values again, from the values in the stores. The roots of any other row are its function. A callable
# object that is not a function, such as a fit, has as roots its type and the methods that make the
# type callable: the parameters of the type include the types of the functions it holds, such as the
# curve of the fit. The workspace follows the code only into `Main` and into packages developed from
# a local folder (`Pkg.develop`); for every other package, the Julia version and the Manifest count
# instead.
#
# The revision of each row includes the code revision of its signature. The workspace looks 50
# times a second for saved files that Revise tracks, including files tracked with `includet`, and
# asks Revise to load them, even when the REPL is idle. It checks the code right after a load, and
# twice a second otherwise. In a check, the workspace computes the code revision again after a
# method definition, or when the roots differ; `evaluate`, `select(workspace, ids)` and
# `materialize_items` do the same check first when a method was defined since the last check. When
# the code revision changed, the rows of that signature become stale, and with them
# every row that reads them: source items are read again, as if the source had changed them, and
# items are processed again when a window shows them or a script reads them, or in the background
# with `background_processing=true`. The same code defined again, as when a script runs again,
# changes nothing.
#
# The code revision does not see a mutable value changed in place, nor a change to a macro: the
# functions that use a macro keep their old expansion until they are defined again. The workspace
# warns about code that it cannot follow: a non-constant global, a call through `eval`,
# `invokelatest` or a computed name, a generated function, and a value it cannot read. The warning
# shows the way from the root to it.

"""
    check_code!(workspace)

Make the rows whose code changed stale, so that they are computed again, and add or release the
rows of the pipeline whose methods apply now, or no longer apply. The code revision of a signature
is computed again only when a method was defined since the last check, or when
[`code_roots`](@ref) gives other roots.
"""
function check_code!(workspace::Workspace)::Nothing
    catalog = workspace.catalog
    world = Base.get_world_counter()
    ## The roots and the methods that apply change only with a method definition, which changes the
    ## world counter.
    @lock(catalog.lock, all(code -> code.world == world, values(workspace.code))) && return nothing
    known, asked = @lock catalog.lock (copy(workspace.code), copy(workspace.methods))
    current = IdDict{Type,Code}()
    for (signature, code) in known
        roots = code_roots(workspace.project, signature, code.f)
        code.world == world && isequal(code.roots, roots) && continue
        current[signature] = Code(code.f, roots, world, code_revision(roots))
        warn_untracked(signature, current[signature], code)
    end
    isempty(current) && return nothing
    answers = IdDict{Any,Any}(question => first(question)(Base.tail(question)...) for question in keys(asked))
    @lock catalog.lock begin
        workspace.closed && return nothing
        ## The calls of every version are made again when a method applies now that did not, or
        ## the other way around.
        if !isequal(answers, asked)
            workspace.methods = answers
            for x in collect(keys(workspace.versions)), row in copy(get(workspace.versions, x, ComputationKey[]))
                calls!(workspace, x, row)
            end
        end
        changed = Set{Type}(signature for (signature, code) in current
            if code.revision.hash != workspace.code[signature].revision.hash)
        for signature in changed
            before, after = workspace.code[signature].revision.parts, current[signature].revision.parts
            @info("The code of a computation changed: its results are computed again",
                signature, changes=sort!(unique!(first.(symdiff(before, after)))))
        end
        merge!(workspace.code, current)
        for (row, signatures) in workspace.signatures
            any(in(changed), signatures) && Catalogs.invalidate!(catalog, row)
        end
        publish!(workspace)
    end
    return nothing
end

"""
Warn when code that a computation runs may change without the workspace noticing, once for each
new reason.

TODO: show this in the browser, next to the computation.
"""
function warn_untracked(signature::Type, code::Code, previous=nothing)::Nothing
    reasons = setdiff(code.revision.untracked, previous === nothing ? String[] : previous.revision.untracked)
    isempty(reasons) || @warn("Some code of a computation is not tracked: after changing it, reopen the workspace",
        signature, reasons)
    return nothing
end

# ## Computations
#
# Scripts and windows ask the workspace for results with computations:
#
# ```julia
# item = only(materialize_items(workspace, ["a/1"]))
# fitted = evaluate(workspace, Computation(fit, item))
# ```
#
# `fit` is a function of your own. `evaluate` adds the computation as a row, keeps the row until the
# workspace closes, runs it ahead of background work, and waits for its result. A value of the
# workspace among the arguments stands for its latest version, so the next `evaluate` computes it
# again after that value changed:
#
# ```text
#   Computation(fit, item)  ──bound──▶  fit(the value a/1 of the row of its latest version)
# ```
#
# A `Selection` can hold computations, as the values that a visualizer passes through a function:
# the data of each is its result. `computation(workspace, id)` gives the computation of the latest
# version of a value. A visualizer computes its value again when the `revision` of its input
# changes.
#
# Give computations named functions. An anonymous function has a generated name, such as `#3`,
# which can change from one session to the next: its result is then computed again.
#
# TODO: a way to let go of the rows that `evaluate` keeps; each computation stays, with its result,
# until the workspace closes.

"""
    bound(workspace, computation, table=workspace.items, latest) -> Computation

`computation` with each data item among its arguments that is a value of the workspace replaced by
the `ItemKey` of its latest version, so that it follows the changes of that value, and each
`Computation(pick, c, id)` whose `c` has a row replaced by the `ItemKey` of the value `id` of that
row. `table` is the draft of the table `items`, or a version of it, which holds the values of each
row. `latest(id)` gives the row of the latest version of a value, or `Catalogs.NOWHERE`; by
default, it reads the versions in the catalog, and the caller holds the catalog lock.
"""
bound(workspace::Workspace, value::Computation, table=workspace.items,
    latest=x -> last(get(workspace.versions, x, [Catalogs.NOWHERE]))) =
    Computation(value.f, map(x -> bound_argument(workspace, x, table, latest), value.args), value.settings)
function bound_argument(workspace::Workspace, x::Computation, table, latest)
    x.f === pick && length(x.args) == 2 && x.args[1] isa Computation && x.args[2] isa AbstractString || return bound(workspace, x, table, latest)
    of = bound(workspace, x.args[1], table, latest)
    row = findfirst(isequal(of), workspace.catalog)
    found = row === nothing ? nothing : value_of(table, row, x.args[2])
    return found === nothing ? Computation(pick, (of, x.args[2]), x.settings) : found
end
function bound_argument(workspace::Workspace, x::AbstractDataItem, table, latest)
    row = latest(id(x))
    return something(row == Catalogs.NOWHERE ? nothing : value_of(table, row, id(x)), x)
end
bound_argument(workspace::Workspace, x::Tuple, table, latest) = map(v -> bound_argument(workspace, v, table, latest), x)
bound_argument(workspace::Workspace, x::AbstractVector, table, latest) =
    any(v -> v isa Union{AbstractDataItem,Computation}, x) ? map(v -> bound_argument(workspace, v, table, latest), x) : x
bound_argument(::Workspace, x::Selection, _, _) = x
bound_argument(::Workspace, x, _, _) = x

# The key of the value with id `x` among the values of `row` in `table`, or `nothing`.
function value_of(table, row::ComputationKey, x::AbstractString)::Union{Nothing,ItemKey}
    for value in something(table.rows.outputs[row], ())
        table.values.id[value] == x && return value
    end
    return nothing
end

"""
    public(workspace, version, computation) -> Computation

`computation`, the computation of a row, as scripts see it: the key of a row among its arguments
becomes the computation of that row, and the `ItemKey` of a value becomes
`Computation(pick, c, id)`, where `c` is the computation of the row that gives the value and `id` its
id. [`bound`](@ref) turns it back into the computation of the row.
"""
public(workspace::Workspace, version::Version, value::Computation)::Computation =
    Computation(value.f, map(x -> public_argument(workspace, version, x), value.args), value.settings)
public_argument(workspace::Workspace, version::Version, x::ComputationKey) =
    public(workspace, version, something(version.rows.computation[x]))
public_argument(workspace::Workspace, version::Version, x::ItemKey) =
    Computation(pick, public_argument(workspace, version, workspace.catalog.call(x)::ComputationKey), version.values.id[x])
public_argument(workspace::Workspace, version::Version, x::Tuple) = map(v -> public_argument(workspace, version, v), x)
function public_argument(workspace::Workspace, version::Version, x::AbstractVector{T}) where {T}
    isconcretetype(T) && !(T <: Union{ComputationKey,ItemKey,Tuple,AbstractVector}) && return x
    return map(v -> public_argument(workspace, version, v), x)
end
public_argument(::Workspace, ::Version, x) = x

# A selection reads the latest version of each of its values, and the result of each of its
# computations.
function Catalogs.input_keys(catalog::Catalogs.Catalog, selection::Selection)::Vector{ComputationKey}
    data = selection.data::ItemData
    workspace = getfield(data, :workspace)
    found = ComputationKey[]
    for x in getfield(data, :items)
        row = x isa String ? last(get(workspace.versions, x, [Catalogs.NOWHERE])) :
            something(findfirst(isequal(bound(workspace, x)), catalog), Catalogs.NOWHERE)
        row == Catalogs.NOWHERE || push!(found, row)
    end
    return found
end
Catalogs.argument(::Catalogs.Catalog, x::Selection, ::Bool) = x
DataBrowserCore.computation_inputs(selection::Selection) = Computation[computation(selection, i) for i in eachindex(selection)]
DataBrowserCore.evaluated(selection::Selection) = selection

"""
    evaluate(workspace, computation)

The result of `computation`, computed ahead of background work with the results that the workspace
keeps, and kept for later calls of `evaluate`. The workspace keeps the computation until it closes.
A failed computation, or one whose input failed, throws its error. Once `evaluate` returns or
throws, `last_execution`, `cache_info` and `revision` show the computation as it ended.
"""
function evaluate(workspace::Workspace, value::Computation)
    items = workspace.items
    ## The task `keep!` adds the computation to the catalog and requests its row, and puts the row
    ## in `added` once a version shows it. The call then waits, without the catalog lock, for a
    ## version where the row is current or failed, so that many calls wait at the same time.
    added = Ref{Any}(value)
    version = @lock items.lock try
        push!(items.readers, added)
        notify(items.event)
        while true
            items.closed && error("The workspace was closed")
            added[] isa Exception && throw(added[])
            version = @atomic items.version
            added[] isa ComputationKey && version.rows.readiness[added[]] in (CURRENT, FAILED) && break
            wait(items.published)
        end
        version
    finally
        deleteat!(items.readers, findfirst(reader -> reader === added, items.readers))
    end
    row = added[]
    version.rows.readiness[row] == FAILED && error(version.rows.failure[row])
    ## The result from its store, as the version shows it, or else computed again.
    found = only(kept(workspace, version, [row]))
    return found === nothing ? computed!(workspace, row) : something(found)
end

"""
    computation(workspace, id) -> Computation

The computation that gives the latest version of a value, given as its id or as a data item: the
`read` or the `process` of the project that gave it. Its result can hold other values too. Its
[`inputs`](@ref) lead back to the source item the value comes from. `computation` gives the
computation without running it.
"""
function computation(workspace::Workspace, value::Union{AbstractString,AbstractDataItem})::Computation
    x = value isa AbstractDataItem ? id(value) : String(value)
    version = @atomic workspace.items.version
    row = cell(version, x, :version, Catalogs.NOWHERE)
    row == Catalogs.NOWHERE && error("The workspace has no value with the id \"$x\"")
    return public(workspace, version, something(version.rows.computation[row]))
end

"""
    computation(selection, index) -> Computation

The computation that gives one value of a selection, without loading its data.
"""
function computation(selection::Selection, index::Integer)::Computation
    data = selection.data::ItemData
    item = getfield(data, :items)[index]
    item isa Computation && return item
    ## The call that gives a value can give other values too: pick the value from its result.
    return Computation(pick, computation(getfield(data, :workspace), item), item)
end

# The row of a computation, with the latest versions of the values in `version`, or
# `Catalogs.NOWHERE` when the workspace does not have it, in the catalog of `version`. The catalog
# stays as it is, and no lock is taken.
row(workspace::Workspace, version::Version, value::Computation)::ComputationKey =
    something(findfirst(isequal(bound(workspace, value, version, x -> cell(version, x, :version, Catalogs.NOWHERE))),
        version.catalog), Catalogs.NOWHERE)

# The time of an execution covers the call of the function, with compilation and waits, and not the
# evaluation of its inputs or the storage of its result.
# The method of `DataBrowserAPI.last_execution` for a workspace.
function last_execution(workspace::Workspace, value::Computation)::Union{Nothing,ComputationExecution}
    version = @atomic workspace.items.version
    found = row(workspace, version, value)
    return version.rows.readiness[found] in (CURRENT, FAILED) ? version.rows.execution[found] : nothing
end

# The method of `DataBrowserAPI.cache_info` for a workspace: whether the stores have the result of a
# current computation, or each value of a row of the pipeline, and its size.
function cache_info(workspace::Workspace, value::Computation)
    version = @atomic workspace.items.version
    found = row(workspace, version, value)
    version.rows.readiness[found] == CURRENT || return (cached=false, bytes=nothing)
    bytes = 0
    for (type, key) in store_keys(version.values, version.rows.depth[found], version.rows.outputs[found], something(version.rows.stored[found]))
        place = store(workspace, type)
        (place !== nothing && haskey(place, type, key)) || return (cached=false, bytes=nothing)
        bytes += DataBrowserAPI.stored_size(place, type, key)
    end
    return (cached=true, bytes)
end

"""
    revision(workspace, computation) -> UInt

A number that changes when the result of `computation` changes: when it becomes current, or stops
being so. A visualizer keeps the number it computed its value with, and computes the value again
when it differs. Reading it computes nothing.
"""
function revision(workspace::Workspace, value::Computation)::UInt
    version = @atomic workspace.items.version
    return revision(version, row(workspace, version, value))
end

# The name of the function of a computation: the start of its id, under which the cache keeps the
# key of its row. A package whose computations call values of its own type gives them a name.
# TODO: an anonymous function gets its generated name, such as `#3`, which changes from session to
# session; make its name from the content of its code (docs/plans/processing.md, "Functions
# identified by their code").
function_name(f) = string(nameof(f))

# The function, then the id of each argument, then the settings.
id(value::Computation) = string(function_name(value.f), "(",
    join(map(argument_id, value.args), ", "),
    isempty(value.settings) ? "" : "; " * join(("$name = $(repr(setting))" for (name, setting) in pairs(value.settings)), ", "),
    ")")
argument_id(x::Computation) = id(x)
argument_id(x::AbstractDataItem) = id(x)
argument_id(x::AbstractProject) = project_name(x)
argument_id(x::Union{AbstractDataSource,AbstractDataSourceItem}) = id(x)
# A computation in a selection is named by its own id: the item it gives may have the id of an item
# of the workspace, as a part of an item that a table passes on.
argument_id(selection::Selection) = "[" * join(map(selection.id, getfield(selection.data::ItemData, :items)) do name, x
    x isa Computation ? id(x) : name
end, ", ") * "]"
argument_id(xs::Union{AbstractVector,Tuple}) = "[" * join(map(argument_id, xs), ", ") * "]"
argument_id(x) = repr(x)

"""
    computation_key!(cache, project, source, computation) -> Int32

The key that the cache gives to `computation`, a computation of the workspace of `project` on
`source` whose computations among its arguments are replaced by their keys. The cache file belongs
to one project and one source, so in the arguments that the cache saves, `AbstractProject` stands
for `project` and `AbstractDataSource` for `source`. A source item that a read takes is its number
in the cache, found by its id, so that a read finds its saved computation also after the source item
changed. The integers of a read of a source item, and of a `process` of one value, say everything
about the computation; any other computation gives the cache its arguments and settings too.
"""
function DataBrowserCache.computation_key!(cache::CacheDB, project::AbstractProject, source::AbstractDataSource, value::Computation)::Int32
    args = value.args
    if isempty(value.settings) && length(args) == 3 && args[1] === project && args[2] === source && args[3] isa AbstractDataSourceItem
        return computation_key!(cache, value.f; source_item=source_item_key!(cache, id(args[3])))
    elseif isempty(value.settings) && length(args) == 2 && args[1] === project && args[2] isa ItemKey
        return computation_key!(cache, value.f; item=args[2].index)
    end
    item = findfirst(x -> x isa ItemKey, args)
    input = findfirst(x -> x isa ComputationKey, args)
    saved = map(x -> x === project ? AbstractProject : x === source ? AbstractDataSource : x, args)
    return computation_key!(cache, value.f; item=item === nothing ? 0 : args[item].index,
        input=input === nothing ? 0 : args[input].index, arguments=(saved, value.settings))
end
label(value::Computation) = function_name(value.f)

# ## Values

"""
    materialize_items(workspace, ids) -> Vector{AbstractDataItem}

The latest version of the values with the ids `ids`, in the same order.

A version that is not computed yet is computed now, ahead of background work, and
`materialize_items` waits for it. A failed value throws its error.

The data and the metadata of each delivered value belong together: when a value changes while it is
loaded, it is loaded again.
"""
function materialize_items(workspace::Workspace, ids::AbstractVector{<:AbstractString})::Vector{AbstractDataItem}
    while true
        version = wait_processed(workspace, ids)
        columns, numbers = version.columns, [number(version, x) for x in ids]
        ## Read each value from the store of its type, by its revision. A value missing from its
        ## store is computed again, together with the other values of its catalog row.
        found = kept(workspace, [Tuple{Type,UInt64}[(columns.type[n], version.values.revision[columns.value[n]])] for n in numbers])
        delivered = AbstractDataItem[only(value) === nothing ? pick(computed!(workspace, columns.version[n]), x) : something(only(value))
            for (value, n, x) in zip(found, numbers, ids)]
        revision(workspace, ids) == revision(version, ids) && return delivered
    end
end

"""
    processed(workspace, ids) -> Bool

Ask for the values `ids` ahead of background work, as `materialize_items` does, and tell whether the
latest version of each is computed now, or failed. The call does not wait, so a window can keep
showing what it showed until the values are ready.
"""
function processed(workspace::Workspace, ids::AbstractVector{<:AbstractString})::Bool
    items = workspace.items
    version = @atomic items.version
    waiting = filter(x -> !(readiness(version, x) in (CURRENT, FAILED)), ids)
    (items.closed || isempty(waiting)) && return true
    ## A request ends with the next publish, so a window asks again at each call.
    @lock items.lock union!(items.requested, waiting)
    notify(items.event)
    return false
end

"""
    wait_processed(workspace, ids) -> Version

Ask for the values `ids` ahead of background work, wait until the latest version of each is
computed, and return the version of the table `items` where they are. A failed value throws its
error. The version follows the workspace as it was when the call started, or later.
"""
function wait_processed(workspace::Workspace, ids::AbstractVector{<:AbstractString})::Version
    items = workspace.items
    ## The latest version of each id when the call last asked for it.
    asked = Dict{String,ComputationKey}()
    @lock items.lock try
        push!(items.readers, ids)
        while true
            items.closed && error("The workspace was closed")
            version, waiting, asking = (@atomic items.version), false, false
            for x in ids
                ## The cells of an id follow the catalog once a version is published after the call
                ## asked for it.
                x in items.requested && (waiting = true; continue)
                n = number(version, x)
                if haskey(asked, x)
                    n == 0 && error("The workspace has no value with the id \"$x\"")
                    row = version.columns.version[n]
                    version.rows.readiness[row] == FAILED && error(version.rows.failure[row])
                    version.rows.readiness[row] == CURRENT && continue
                    waiting = true
                    ## A request ends with the next publish: the call asks again when the latest
                    ## version moved to another row, or when nothing wants it.
                    version.rows.readiness[row] == WORKING && row == asked[x] && continue
                end
                push!(items.requested, x)
                asked[x] = n == 0 ? Catalogs.NOWHERE : version.columns.version[n]
                waiting = asking = true
            end
            waiting || return version
            asking && notify(items.event)
            wait(items.published)
        end
    finally
        deleteat!(items.readers, findfirst(isequal(ids), items.readers))
    end
end

"""
    revision(workspace, ids) -> UInt

A number that changes when `materialize_items` would deliver other values for `ids`: a value has a
later version, or its latest version was computed again. A visualizer keeps the number it computed
its value with, and computes the value again when it differs.
"""
revision(workspace::Workspace, ids::AbstractVector{<:AbstractString})::UInt = revision((@atomic workspace.items.version), ids)

revision(version::Version, ids::AbstractVector{<:AbstractString})::UInt =
    foldl((seed, x) -> hash(revision(version, cell(version, x, :version, Catalogs.NOWHERE)), seed), ids; init=UInt(0))

# The part of a row in `revision`: it changes when the row becomes current, or stops being so.
revision(version::Version, row::ComputationKey)::UInt = row == Catalogs.NOWHERE ? UInt(0) :
    hash(row.index, hash(version.rows.readiness[row] == CURRENT, hash(version.rows.changes[row])))

"""
    work_counts(workspace) -> (completed, total, running)

The jobs that ended, all jobs (ended, running and waiting), and the jobs that run now, as the
workers counted them at the start or the end of the last job. The performance window of the browser
shows them.
"""
work_counts(workspace::Workspace)::Tuple{Int,Int,Int} = @atomic workspace.work
