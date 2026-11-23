# The rows of the catalog run as *jobs*. Two kinds of tasks share the work of a job:
#
# - the *bookkeeper*, one task, which takes the jobs from the catalog, gives them to the workers,
#   and applies their results to the catalog, the cache and the table `items`;
# - the *workers*, one for each Julia thread and at least two, which run the code of the project
#   and read and write the stores. A worker never reads or changes the catalog.
#
# Each worker has two queues of fixed size, each with one task that pushes and one that pops, so
# that neither takes a lock: one for the jobs that the bookkeeper gives it, and one for the jobs it
# gives back with their results.
#
# ```text
#                  take! a job, compute the revision of its row:
#                  did the cache save this revision?
#                   │ yes                    │ no
#                   ▼                        ▼
#     the bookkeeper finishes it      the job, with its arguments ──▶ a worker: reads the arguments
#     without a worker: the row is    as the stores keep them         from the stores, calls the
#     current, or failed with the                                     function, writes the result
#     saved error                                                     to the store of its type
#                                                                          │
#     the bookkeeper: finish!, the record of the cache, finished!  ◀───────┘
#     (the pipeline adds the rows that the values need), publish!
# ```
#
# A worker runs one job at a time, in the order the bookkeeper gave them. When a job of a worker runs
# for more than `REVOKE_SECONDS`, the bookkeeper takes back the jobs that wait behind it and gives
# them to another worker, so that a long computation holds up no other one: a computation that waits
# for another one, as a visualizer that reads items, finds it run by another worker.
#
# The bookkeeper runs on the interactive thread when Julia has one, where no project code runs, so
# that a long job never holds up the results of the others.
#
# Jobs run in this order of priority, highest first:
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

# The jobs in the queue of a worker, at most. The bookkeeper gives a worker a job only when fewer
# than `DEPTH` of its jobs are out, so the queue of the jobs it gives back never fills.
const DEPTH = 8
# How long a job runs before the bookkeeper gives the jobs that wait behind it to another worker.
const REVOKE_SECONDS = 0.001
# How long a task that finds no work looks again before it sleeps.
const SPIN_NS = 20_000

# ## The queues

function trypush!(ring::Ring{T}, x::T)::Bool where {T}
    head = @atomic :monotonic ring.head.value
    if head - ring.head.seen > ring.mask
        ring.head.seen = @atomic :acquire ring.tail.value
        head - ring.head.seen > ring.mask && return false
    end
    @inbounds ring.buffer[(head & ring.mask) + 1] = x
    @atomic :release ring.head.value = head + 1
    return true
end

function trypop!(ring::Ring{T})::Union{Nothing,T} where {T}
    tail = @atomic :monotonic ring.tail.value
    if tail == ring.tail.seen
        ring.tail.seen = @atomic :acquire ring.head.value
        tail == ring.tail.seen && return nothing
    end
    slot = (tail & ring.mask) + 1
    x = @inbounds ring.buffer[slot]
    ## The queue keeps no reference to a value that left it.
    @inbounds ring.buffer[slot] = nothing
    @atomic :release ring.tail.value = tail + 1
    return x
end

Base.isempty(ring::Ring)::Bool = (@atomic :acquire ring.head.value) == (@atomic :acquire ring.tail.value)
Base.length(ring::Ring)::Int = (@atomic :acquire ring.head.value) - (@atomic :acquire ring.tail.value)

# ## Starting and stopping

"""
    start_workers!(workspace)

Start the bookkeeper and the workers of the workspace: one worker for each Julia thread that runs
project code, and at least two.
"""
function start_workers!(workspace::Workspace)::Nothing
    interactive = Threads.nthreads(:interactive) > 0
    interactive || @warn("Julia runs without an interactive thread: a client waits while a computation runs. Start Julia with `--threads=auto,1`.", maxlog=1)
    ## Without an interactive thread, the bookkeeper takes one of the default threads.
    for _ in 1:max(2, Threads.nthreads(:default) - !interactive)
        worker = Worker(Ring{Work}(2DEPTH), Ring{Work}(DEPTH), Base.Event(true), false, false, 0, Work[], nothing)
        worker.task = Threads.@spawn work!(workspace, worker)
        push!(workspace.workers, worker)
    end
    workspace.bookkeeper = interactive ? (Threads.@spawn :interactive bookkeep!(workspace)) : (Threads.@spawn bookkeep!(workspace))
    return nothing
end

"""
    stop_workers!(workspace)

Close the catalog and wait until each worker has finished its job and the bookkeeper has applied
the results.
"""
function stop_workers!(workspace::Workspace)::Nothing
    close(workspace.catalog)
    workspace.bookkeeper === nothing || wait(workspace.bookkeeper)
    workspace.bookkeeper = nothing
    empty!(workspace.workers)
    return nothing
end

# Wake a task that sleeps, or that is about to: the fence orders the push of a job before the read
# of `sleeping`, as the sleeping task orders the write of `sleeping` before its last look.
function wake!(worker::Worker)::Nothing
    Threads.atomic_fence()
    (@atomic :monotonic worker.sleeping) && (@atomicswap worker.sleeping = false) && notify(worker.wake)
    return nothing
end
function wake_bookkeeper!(workspace::Workspace)::Nothing
    Threads.atomic_fence()
    (@atomic :monotonic workspace.sleeping) && (@atomicswap workspace.sleeping = false) && notify(workspace.catalog.changed)
    return nothing
end

# ## The workers

"""
    work!(workspace, worker)

The loop of one worker: run the jobs of its queue in their order, give each back to the bookkeeper,
and sleep while it has none, until the bookkeeper stops it. A job that the bookkeeper took back is
skipped. Between two jobs, the worker lets the other tasks of its thread run.
"""
function work!(workspace::Workspace, worker::Worker)::Nothing
    yielded, idle = time(), UInt64(0)
    while true
        ## The other tasks of the default threads, such as `answer!` and the task that draws a
        ## plot, run between two jobs, every 10 ms at most.
        time() - yielded >= 0.01 && (yield(); yielded = time())
        (@atomic worker.stop) && return nothing
        work = trypop!(worker.jobs)
        if work === nothing
            now = time_ns()
            idle == 0 && (idle = now)
            now - idle < SPIN_NS && (yield(); continue)
            @atomic worker.sleeping = true
            Threads.atomic_fence()
            if isempty(worker.jobs) && !(@atomic worker.stop)
                wait(worker.wake)
            end
            @atomic worker.sleeping = false
            idle = UInt64(0)
            continue
        end
        idle = UInt64(0)
        (@atomicreplace work.state QUEUED => CLAIMED).success || continue
        @atomic worker.started = time_ns()
        try
            ## The latest world, so that a job runs the code defined after the worker started.
            Base.invokelatest(execute!, workspace, work)
        catch error
            work.failure = (nothing, error, catch_backtrace(), Type[])
        end
        @atomic worker.started = UInt64(0)
        ## Fewer than `DEPTH` jobs of the worker are out, so its queue of jobs given back has room.
        trypush!(worker.done, work) || error("The queue of a worker is full")
        wake_bookkeeper!(workspace)
    end
end

"""
    execute!(workspace, work)

Run the job `work` on a worker: read its arguments from the stores, call its function, and write
the outcome into `work`. When only the code that describes the values of the row changed (see
[`revision`](@ref)), the row takes them from their stores, and computes their ids, labels, members
and metadata again; it calls its function when a store no longer has one of them. A result
`isequal` to the last result of the row keeps the revision of the last result, so that the rows that
read it find the revisions they last ran with. A result of the wrong type fails the row: a `read`
or a `process` must return an `AbstractDataItem`, or a vector of them. So does a result that gives
one id twice.
"""
function execute!(workspace::Workspace, work::Work)::Nothing
    value, pipeline, at = work.value, work.depth !== nothing, work.at
    fail(revision, error, backtrace, types=Type[]) = (work.failure = (revision, error, backtrace, types); nothing)
    found = isempty(work.parts) ? Union{Nothing,Some}[] : only(kept(workspace, [work.parts]))
    reuse = !isempty(found) && all(!isnothing, found)
    record = work.record
    execution = Ref{Union{Nothing,ComputationExecution}}(nothing)
    output = try
        reuse ? (record.type <: AbstractVector ? convert(record.type, something.(found)) : something(only(found))) :
            @timed_dbg "job.call" call(workspace, value, work.arguments, execution)
    catch error
        work.execution = execution[]
        return fail(at, error, catch_backtrace())
    end
    work.execution = execution[]
    given = output isa AbstractVector ? output : [output]
    pipeline && !all(x -> x isa AbstractDataItem, given) && return fail(at,
        ErrorException("$(function_name(value.f)) returned a $(typeof(output)), not an item or a vector of items"), backtrace())
    ## A value `isequal` to the version that a call of `process` takes is no new version: the chain
    ## of versions of its id ends there.
    if !reuse && work.taken !== nothing && any(x -> id(x) == work.taken, given)
        taken = try
            fetched(workspace, work.arguments[2])
        catch error
            return fail(nothing, error, catch_backtrace())
        end
        new = filter(x -> !(id(x) == id(taken) && Base.invokelatest(isequal, x, taken)), given)
        length(new) == length(given) || (output = given = new)
    end
    ## The ids, labels, members and metadata of the values are the project's code too: when it
    ## throws, the cache saves the failure with the types of the values, whose code describes them.
    described, item_metadata = similar(work.described, 0), Dict{Symbol,Any}[]
    try
        if pipeline
            for x in given
                push!(described, (; id=id(x), label=label(workspace.project, x), type=typeof(x),
                    members=x isa AbstractGroup ? members(x) : nothing))
                push!(item_metadata, metadata_dict(metadata(x)))
            end
        end
        ids = [x.id for x in described]
        allunique(ids) || error("it gives the id \"$(first(x for x in ids if count(==(x), ids) > 1))\" twice")
    catch error
        return fail(at, error, catch_backtrace(), unique(Type[typeof(x) for x in given]))
    end
    ## A result `isequal` to the last result of the row, which its store still has, is the same
    ## result: the row keeps the revision of the last result. The readers of a row of the pipeline
    ## find its values by id, so the ids count too. `isequal` is the project's code: when it throws,
    ## the results differ.
    ## TODO: compare each value of a row of the pipeline on its own. The revision of a value follows
    ## the revision of the whole row, so one changed value of a read runs the `process` of every value
    ## again.
    ## TODO: when the values from the stores get other ids, those under the old ids stay in the stores.
    (previous, previous_type) = work.previous
    same = reuse ? isequal([x.id for x in described], work.record_ids) :
        work.before !== nothing && typeof(output) === previous_type && @timed_dbg "job.compare" try
            found = only(kept(workspace, [work.before]))
            before = found === nothing ? nothing : output isa AbstractVector ? something(found) : [something(found)]
            before !== nothing && Base.invokelatest(isequal, before, given) &&
                (!pipeline || isequal(id.(before), [x.id for x in described]))
        catch
            false
        end
    ## The same result keeps its revision, under which its store has it already.
    result = !same ? at : reuse ? record.result_revision : previous
    ## A row of the pipeline keeps each value under its own revision.
    try
        @timed_dbg "job.keep" same || keep!(workspace, value, output,
            pipeline ? UInt64[value_revision(hash(x.id), result) for x in described] : result)
    catch error
        return fail(nothing, error, catch_backtrace())
    end
    work.output, work.described, work.item_metadata, work.same, work.result = output, described, item_metadata, same, result
    return nothing
end

# ## The bookkeeper

"""
    bookkeep!(workspace)

The loop of the bookkeeper: apply the results that the workers give back, give the workers the
jobs of highest priority that can run, and sleep when there is nothing to do, until the catalog
closes. Then it stops the workers, waits for their last jobs, and applies them.
"""
function bookkeep!(workspace::Workspace)::Nothing
    catalog, idle = workspace.catalog, UInt64(0)
    try
        while !catalog.closed
            pass!(workspace) && (idle = UInt64(0); continue)
            ## A worker that gives back a job wakes the bookkeeper; until it sleeps, it looks again.
            now = time_ns()
            idle == 0 && (idle = now)
            now - idle < SPIN_NS && (yield(); continue)
            idle = UInt64(0)
            @atomic workspace.sleeping = true
            Threads.atomic_fence()
            if all(worker -> isempty(worker.done), workspace.workers) && !catalog.closed
                ## A job that waits behind a long one goes to another worker after `REVOKE_SECONDS`.
                timer = any(worker -> length(worker.sent) > 1, workspace.workers) ?
                    Timer(_ -> notify(catalog.changed), REVOKE_SECONDS) : nothing
                wait(catalog.changed)
                timer === nothing || close(timer)
            end
            @atomic workspace.sleeping = false
        end
    catch error
        @error "The bookkeeper of the workspace stopped" exception=(error, catch_backtrace())
    finally
        for worker in workspace.workers
            @atomic worker.stop = true
            notify(worker.wake)
        end
        foreach(worker -> worker.task === nothing || wait(worker.task), workspace.workers)
        ## The jobs that ended before the workers stopped keep their results.
        pass!(workspace; dispatch=false)
    end
    return nothing
end

"""
    pass!(workspace; dispatch=true) -> Bool

One pass of the bookkeeper, under one take of the catalog lock: apply the results that the workers
gave back, give the jobs that waited behind a long job to another worker, and fill the queue of
each worker with the jobs of highest priority that can run. Return whether anything happened.
"""
function pass!(workspace::Workspace; dispatch::Bool=true)::Bool
    catalog, workers = workspace.catalog, workspace.workers
    returned = Work[]
    for worker in workers
        while (work = trypop!(worker.done)) !== nothing
            push!(returned, work)
            popfirst!(worker.sent) === work || error("A worker gave back a job out of order")
        end
    end
    dispatch && revoke!(workspace)
    reports, given = Any[], falses(length(workers))
    ended = length(returned)
    @lock catalog.lock begin
        foreach(work -> apply!(workspace, work, reports), returned)
        if dispatch
            for (index, worker) in enumerate(workers)
                ## A worker whose job runs for long gets no other job.
                started = @atomic worker.started
                started != 0 && time_ns() - started > REVOKE_SECONDS * 1e9 && continue
                while length(worker.sent) < DEPTH && length(worker.jobs) < length(worker.jobs.buffer)
                    work = isempty(workspace.revoked) ? nothing : pop!(workspace.revoked)
                    if work === nothing
                        job = take!(catalog)
                        job === nothing && break
                        workspace.running += 1
                        called!(workspace, workspace.epoch, 1)
                        work = dispatched!(workspace, job, reports)
                        ## A job that needs no worker ends here.
                        work === nothing && (ended += 1; called!(workspace, workspace.epoch, -1); continue)
                    end
                    push!(worker.sent, work)
                    trypush!(worker.jobs, work)
                    given[index] = true
                end
            end
        end
        for work in returned
            called!(workspace, work.epoch, -1)
        end
        workspace.running -= ended
        workspace.completed += ended
        if ended > 0 || any(given)
            publish!(workspace)
            @atomic workspace.work = (workspace.completed, workspace.completed + workspace.running + queued(catalog), workspace.running)
        end
    end
    for (worker, gave) in zip(workers, given)
        gave && wake!(worker)
    end
    foreach(report -> DataBrowserAPI.report_error(report...), reports)
    return ended > 0 || any(given)
end

# Take back the jobs that wait behind a job that runs for longer than `REVOKE_SECONDS`, to give
# them to another worker. A worker skips a job taken back.
function revoke!(workspace::Workspace)::Nothing
    for worker in workspace.workers
        started = @atomic worker.started
        (started != 0 && length(worker.sent) > 1 && time_ns() - started > REVOKE_SECONDS * 1e9) || continue
        filter!(worker.sent) do work
            (@atomicreplace work.state QUEUED => REVOKED).success || return true
            push!(workspace.revoked, Work(work.job, work.value, work.depth, work.at, work.arguments, work.previous,
                work.before, work.record, work.record_ids, work.parts, work.taken, work.epoch, QUEUED, nothing,
                similar(work.described, 0), Dict{Symbol,Any}[], false, UInt64(0), nothing, nothing))
            return false
        end
    end
    return nothing
end

"""
    dispatched!(workspace, job, reports) -> Union{Nothing,Work}

Prepare `job` for a worker: compute the revision of its row, and the arguments of its computation
as the stores keep them. A row whose revision is the one the cache saved becomes current, or failed,
without a worker, with the revision of its saved result, and gives `nothing`; so does a row that
fails here. The caller holds the catalog lock.
"""
function dispatched!(workspace::Workspace, job::Job, reports::Vector{Any})::Union{Nothing,Work}
    catalog, row, db = workspace.catalog, job.row, workspace.cache.db
    ## Until `finish!` ends the job, every error fails the row, so that no row stays running without
    ## a job. The cache saves only the errors of the project's code, under the revision of the row:
    ## after any other error, the next session runs the row again.
    value, depth, at, record, current, previous = try
        @timed_dbg "job.revision" begin
            at = revision(workspace, row)
            record = get(db, row.index, nothing)
            previous = (Catalogs.revision(catalog, row), Catalogs.result_type(catalog, row))
            if record !== nothing && record.revision != at
                ## A row that runs no longer gives the result that the cache saved in an earlier
                ## session: the result or its values leave the stores.
                ## TODO: a row outside the pipeline that failed keeps its last result in its store, and
                ## the cache saves the failure without the revision of that result: when the session
                ## ends before the row has a result again, the store keeps that result for good.
                if first(previous) == 0 && isempty(record.failure)
                    workspace.items.computations.depth[row] === nothing && forget!(workspace, record.type, record.result_revision)
                    foreach(x -> forget!(workspace, x.type, value_revision(item_identity(db, x.key).hash, record.result_revision)), record.items)
                end
                record = nothing
            end
            catalog[row], workspace.items.computations.depth[row], at, record, record !== nothing && described(workspace, row, record), previous
        end
    catch error
        failed!(workspace, job, nothing, error, catch_backtrace(), reports)
        return nothing
    end
    pipeline = depth !== nothing
    if pipeline && depth > MAX_VERSIONS
        failed!(workspace, job, nothing, ErrorException("$(workspace.items.columns.id[version_of(workspace, row)]) did not converge: its versions keep changing after $MAX_VERSIONS calls"),
            backtrace(), reports)
        return nothing
    end
    if current
        @timed_dbg "job.restore" finish!(catalog, job; failed=!isempty(record.failure), revision=record.result_revision, type=record.type) &&
            restored!(workspace, row, record)
        return nothing
    end
    ## When only the code that describes the values changed, the row takes them from their stores.
    reuse = record !== nothing && isempty(record.failure)
    identities = reuse ? [item_identity(db, x.key) for x in record.items] : ()
    parts = reuse ? Tuple{Type,UInt64}[(x.type, value_revision(identity.hash, record.result_revision)) for (x, identity) in zip(record.items, identities)] :
        Tuple{Type,UInt64}[]
    arguments = try
        prepared(workspace, row, value.args)
    catch error
        failed!(workspace, job, at, error, catch_backtrace(), reports)
        return nothing
    end
    taken = pipeline && value.f === process ? workspace.items.values.id[value.args[2]::ItemKey] : nothing
    return Work(job, value, depth, at, arguments, previous, first(previous) == 0 ? nothing : facts(workspace, row),
        record, String[identity.id for identity in identities], parts, taken, workspace.epoch, QUEUED,
        nothing, @NamedTuple{id::String, label::String, type::Type, members::Union{Nothing,Vector{String}}}[],
        Dict{Symbol,Any}[], false, UInt64(0), nothing, nothing)
end

"""
    apply!(workspace, work, reports)

Apply the outcome of `work`, a job that a worker ran: the row becomes current with the revision
of its result, the cache saves its record, and for a row of the pipeline, the pipeline adds the rows
that its values need. Each value gets the key that the cache gives to its id among the values of the
row. A result whose metadata the cache cannot hold fails the row. When the row changed while the
job ran, its result is dropped and leaves the store. The caller holds the catalog lock.
"""
function apply!(workspace::Workspace, work::Work, reports::Vector{Any})::Nothing
    catalog, job, db = workspace.catalog, work.job, workspace.cache.db
    row, pipeline, output = job.row, work.depth !== nothing, work.output
    work.execution === nothing || row in catalog && write!(workspace.items, workspace.items.computations.execution, row.index, work.execution)
    if work.failure !== nothing
        at, error, backtrace, types = work.failure
        return failed!(workspace, job, at, error, backtrace, reports, types)
    end
    written = !work.same
    ## The types of the values, which the cache saves with a failure.
    types() = unique(Type[x.type for x in work.described])
    ## TODO: when the row is removed while it ran, the new keys given here are never freed.
    items = try
        SavedItem[(; key=item_key!(db, row.index, x.id), work.depth, x.label, x.type, x.members) for x in work.described]
    catch error
        written && keep!(workspace, work.value, output, value_revisions(work); forget=true)
        return failed!(workspace, job, work.at, error, catch_backtrace(), reports, types())
    end
    outputs = Given[(; key=ItemKey(x.key), id=v.id, x.type, x.label, x.members, revision=value_revision(hash(v.id), work.result))
        for (x, v) in zip(items, work.described)]
    ## A result that the row does not keep leaves the store.
    if !finish!(catalog, job; revision=work.result, type=typeof(output))
        written && keep!(workspace, work.value, output, value_revisions(work); forget=true)
        return nothing
    end
    (previous, previous_type) = work.previous
    ## The last result of the row leaves its store; for a row of the pipeline, `given!` does the same
    ## with each value.
    pipeline || previous in (0, work.result) || forget!(workspace, previous_type, previous)
    haskey(workspace.errors, row) && (workspace.errors = Base.delete(workspace.errors, row))
    saved = false
    try
        ## The cache saves the record of the row whole, or throws and changes nothing when it cannot
        ## hold one of the metadata values. The table `items` then takes the same metadata.
        @timed_dbg "job.finish.record" db[row.index] = (; revision=work.at, result_revision=work.result,
            item_revision=revision(workspace, row, [x.type for x in items]), type=typeof(output), failure="", items,
            metadata=work.item_metadata)
        saved = true
        if pipeline
            @timed_dbg "job.finish.finished!" finished!(workspace, row, outputs)
            foreach((output, x) -> store!(workspace.items, output.key, x), outputs, work.item_metadata)
        end
    catch error
        ## When the cache cannot hold a metadata value, the row fails, and the cache saves the
        ## failure.
        written && keep!(workspace, work.value, output, value_revisions(work); forget=true)
        failed!(workspace, job, saved ? nothing : work.at, error, catch_backtrace(), reports, types())
    end
    return nothing
end

# The revisions under which the worker wrote the result of `work` to the stores.
value_revisions(work::Work) = work.depth === nothing ? work.result : UInt64[value_revision(hash(x.id), work.result) for x in work.described]
