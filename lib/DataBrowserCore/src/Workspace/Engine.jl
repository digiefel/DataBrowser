# The *engine* of a workspace runs its computations. Two kinds of tasks share the work:
#
# - the *bookkeeper*, one task, the only one that writes the tables of the workspace
#   ([`Tables.jl`](Tables.md)): it decides which computations run, gives them to the workers as
#   jobs, and applies their results;
# - the *workers*, one for each Julia thread that runs project code, which run the code of the
#   project. A worker never reads or writes the tables.
#
# ```text
#   source, windows, scripts ──▶ inbox: functions for the bookkeeper to run
#                                                │
#                       ┌────────────────────────▼─────────────────────────┐
#                       │ bookkeeper: applies the functions and the results │
#                       │ of the jobs to the tables, gives the next jobs     │
#                       └──┬──────────────▲─────────────────────────┬──────┘
#               jobs (ring)│              │ results (ring)          │ values forgotten
#                          ▼              │                         ▼
#                       worker 1 … worker n: run read,         a task deletes them
#                       process, evaluate, write the values    from their stores
#                       to their stores
# ```
#
# Each worker has three queues of fixed size, each with one task that pushes and one task that pops,
# so that neither takes a lock: the jobs that the bookkeeper gives it, the jobs that it gives back,
# and the values of these jobs. A result wakes the bookkeeper at once. Other tasks change the
# tables by giving the bookkeeper a function to run: `post!` gives it and returns, `onbookkeeper`
# waits for its result. Windows and scripts read the columns of the tables without a lock, and the
# bookkeeper publishes a [`Version`](@ref) after each pass that changed something.
#
# A computation runs when something wants or requests it, it is missing or stale, and its inputs
# are current.
#
# Every job has a *priority*, a number. A free worker takes the waiting job with the highest one.
# The output of a view and what the user selects have the highest, `IMMEDIATE`. The items that a window
# shows or a script asks for have the next one, `INTERACTIVE`. Background work has lower
# numbers: 2 for the reads of source items, which all other work needs, and 1 for the calls of
# `process` on the values that the project makes [`eager`](@ref).
#
# Each worker also has a lowest priority that it accepts: `IMMEDIATE` for the first worker,
# `INTERACTIVE` for the second, 1 for the others. The first two run on Julia's interactive thread, with
# the bookkeeper, where no background call runs, so what the user selects starts at once, whatever
# background calls run. The first worker leaves the items to the others, so a tree still scrolls while
# the items selected in it take minutes to compute.
#
# However, the interactive thread also answers the windows, and a long call there would freeze all of
# them. So the second worker runs a call there only if the last call of its kind was short. Any other
# call goes to the threads for project code (see `do_job!`), and the worker waits for it while the
# interactive thread goes on. The first call of a function is always such a call, since Julia then
# compiles the function, which can take seconds.
#
# The other workers run background calls on the threads for project code, `WORKERS_PER_THREAD` for
# each thread. Julia never interrupts a task, so a worker gets a thread only when a call on it waits
# or ends: while a background call waits, for a slow network drive or for another computation,
# another worker runs the next job on its thread. When every background worker runs a call that
# waits, the other background work waits too.
#
# ```text
#   worker 1, from IMMEDIATE             ▐ tree ▌        ▐ tree ▌▐ table ▌
#   worker 2, from INTERACTIVE           ▐ the items that the user selected ▌
#   worker 3, from 1     ▐ read ▌▐ read ▌▐ process ▌▐ process ▌▐ process ▌
#   worker 4, from 1     ▐ read ▌▐ long process ────────────────────▌
# ```
#
# A computation whose input is not current yet requests it with its own priority, and waits for it.
# A group process waits only for the member computations that are queued or run already: it takes
# the latest version of each member that has a result, or that will have one soon.
#
# Before a computation runs, the bookkeeper computes its *revision*, a hash of its code and of the
# revisions of its inputs (see [`Evaluate.jl`](Evaluate.md)). When the revision is the one it had
# when it last ran, its result is still current: the computation becomes current again without a
# job. So a computation can be marked stale freely, as all the computations below one whose code
# changed are, and only those whose inputs really changed run again.
#
# When a computation becomes stale while its job runs, the job keeps its result, the computation is
# stale again, and one more job follows. So a group process whose members keep changing runs once
# more after each run, never once for each change, and takes the latest members when it starts.
#
# The worker that runs a job writes its values to their stores before giving the job back, and
# every job that takes a value reads it from its store. A value whose type has no store goes to the
# cache of the workspace, where it stays while something still has to take it (see
# [`Consumers.jl`](Consumers.md)). A value that left the cache or its store is computed again when
# needed: by the job that takes it, or for a view or a script, by an `INTERACTIVE` job.
# Each store copies a value when it takes it and when it gives it out, so no computation can change
# a value that another one receives.
# TODO: a store that saves more slowly than the workers compute, as a `DuckDBStore` with large
# tables, holds up the workers, also those that could run the jobs of what a window shows.
#
# A worker that has no job left *steals* one: it takes a job that waits in the queue of another
# worker, as the schedulers of Go, Tokio and Rayon do. So a long computation holds up no other one:
# the jobs behind it go to the workers that are free. The bookkeeper fills the queue of one worker
# at a time, and wakes one more worker to steal while a queue has jobs waiting; that worker wakes the
# next when it finds a job. So a few long calls run on every worker, and many short calls run on as
# many workers as they keep busy, while the others sleep.
#
# ```text
#   worker 3   ▐ process 1 ───────▌▐ process 3 ───────▌
#   worker 4     ▐ steals process 2 ───────▌▐ steals process 4 ───────▌
# ```

# The jobs in the queue of a worker, at most.
const DEPTH = 32
# The background workers for each thread that runs project code.
const WORKERS_PER_THREAD = 4
# How long a task that finds no work looks again before it sleeps.
const SPIN_NS = 50_000
# The longest call that the interactive thread makes for the items that a window shows: the windows get no
# answer meanwhile, and a pause of this length is one that nobody sees.
const SHORT_CALL_NS = 20_000_000
# How long a call for a window waits for a free thread, in seconds, before the interactive thread makes it.
const FREE_THREAD_WAIT = 0.1
# The longest time that the bookkeeper keeps the interactive thread while it has work (see `bookkeep!`).
const YIELD_NS = 2_000_000
# The longest that one function given to the bookkeeper runs when it splits a long task into
# slices, such as comparing a listing of a million source items with the catalog (see `watch!`).
const SLICE_NS = 1_000_000

# Run `f(i)` for each `i` from `from` while `i <= last()`, until `SLICE_NS` passed, and return the
# next `i`. The bookkeeper runs it, so `last` reads its tables.
function run_slice(f, from::Int, last)::Int
    stop = time_ns() + SLICE_NS
    i = from
    while i <= last() && time_ns() < stop
        f(i)
        i += 1
    end
    return i
end

"""
    in_slices!(f, workspace, from, last, then)

Internal. Run `f(i)` for each `i` from `from` to `last()` on the bookkeeper, in slices of at most
`SLICE_NS`: each slice gives the bookkeeper the next one with [`post!`](@ref), so that windows and
scripts are served between two slices. `then()` runs after the last slice. The bookkeeper runs it.
"""
function in_slices!(f, workspace::Workspace, from::Int, last, then)::Nothing
    next = run_slice(f, from, last)
    next <= last() ? post!(() -> in_slices!(f, workspace, next, last, then), workspace) : then()
    return nothing
end
# The values that the queue `outs` of a worker holds.
const OUTS = 4096
# The states of a job in the queue of a worker: waiting, taken by the worker, taken back by the
# bookkeeper, taken by another worker.
const QUEUED, CLAIMED, REVOKED, STOLEN = 0x00, 0x01, 0x02, 0x03

# The claim of the job at `position` in the queue of a worker, in the state `state`. A claim holds the
# position, so that a worker that steals the job of a slot that has meanwhile been given another job
# finds another claim there, and takes nothing.
claim(position::Int, state::UInt8)::UInt64 = UInt64(position) << 2 | state
# The claim of a slot that has held no job yet, which no position matches.
const NO_CLAIM = typemax(UInt64)
function no_claims(n::Int)::AtomicMemory{UInt64}
    claims = AtomicMemory{UInt64}(undef, n)
    for i in 1:n
        @atomic claims[i] = NO_CLAIM
    end
    return claims
end

# ## The queues

function trypush!(ring::Ring{T}, x::T)::Int where {T}
    head = @atomic :monotonic ring.head.value
    if head - ring.head.seen > ring.mask
        ring.head.seen = @atomic :acquire ring.tail.value
        head - ring.head.seen > ring.mask && return 0
    end
    slot = (head & ring.mask) + 1
    @inbounds ring.buffer[slot] = x
    @atomic :release ring.head.value = head + 1
    return slot
end

# The next entry and its slot, or `nothing`. The slot keeps `empty`, so that the queue keeps no
# reference to a value that left it.
function trypop!(ring::Ring{T}, empty::T)::Union{Nothing,Tuple{T,Int}} where {T}
    tail = @atomic :monotonic ring.tail.value
    if tail == ring.tail.seen
        ring.tail.seen = @atomic :acquire ring.head.value
        tail == ring.tail.seen && return nothing
    end
    slot = (tail & ring.mask) + 1
    x = @inbounds ring.buffer[slot]
    @inbounds ring.buffer[slot] = empty
    @atomic :release ring.tail.value = tail + 1
    return (x, slot)
end

Base.isempty(ring::Ring)::Bool = (@atomic :acquire ring.head.value) == (@atomic :acquire ring.tail.value)

# ## The inbox

"""
    post!(f, workspace)

Give the bookkeeper the function `f` to run, with no argument, and return at once. The functions
run in the order they were given, between two passes of the bookkeeper. Before the bookkeeper
starts, and after [`stop_workers!`](@ref), `f` runs at once. While the bookkeeper stops, and after
it failed, `post!` throws: the error of the bookkeeper, or an error that says the workspace closed.
"""
function post!(f, workspace::Workspace)::Nothing
    if workspace.bookkeeper === nothing
        f()
        propagate!(workspace)
        return nothing
    end
    @lock workspace.inbox_lock begin
        workspace.failure === nothing || throw(workspace.failure)
        push!(workspace.inbox, f)
    end
    wake_bookkeeper!(workspace)
    return nothing
end

"""
    onbookkeeper(f, workspace)

Run `f()` on the bookkeeper, between two of its passes, and return its result, or throw its error.
The tables do not change while `f` runs.
"""
function onbookkeeper(f, workspace::Workspace)
    current_task() === workspace.bookkeeper && return f()
    if workspace.bookkeeper === nothing
        result = f()
        propagate!(workspace)
        return result
    end
    result = Ref{Any}(nothing)
    done = Base.Event()
    post!(workspace) do
        try
            result[] = Some(f())
        catch error
            result[] = CapturedException(error, catch_backtrace())
        finally
            notify(done)
        end
    end
    wait(done)
    found = result[]
    found isa CapturedException && throw(found.ex)
    return something(found)
end

# ## Starting and stopping

"""
    start_workers!(workspace)

Start the bookkeeper and the workers of the workspace: one worker that accepts only `IMMEDIATE`
jobs, one that also accepts `INTERACTIVE` jobs, and `WORKERS_PER_THREAD` background workers for each
Julia thread that runs project code. The bookkeeper and the first two workers run on the interactive
thread when Julia has one, where no background call runs, so that a long background job never holds up
what the user selects or the results of the others.
"""
function start_workers!(workspace::Workspace)::Nothing
    interactive = Threads.nthreads(:interactive) > 0
    interactive || @warn("Julia runs without an interactive thread: a client waits while a computation runs. Start Julia with `--threads=auto,1`.", maxlog=1)
    pool = interactive ? :interactive : :default
    ## Ctrl+C stops the code of the user, and never these tasks (see `Interrupts.jl`).
    DataBrowserCore.pass_interrupts()
    ## A worker that runs looks for jobs in the queues of the others, so the list is complete first.
    append!(workspace.workers, [new_worker(lowest) for lowest in [IMMEDIATE, INTERACTIVE, fill(0x01, WORKERS_PER_THREAD * Threads.nthreads(:default))...]])
    for worker in workspace.workers
        worker.task = Threads.@spawn((worker.lowest >= INTERACTIVE ? pool : :default), Base.disable_sigint(() -> work!(workspace, worker)))
    end
    @atomic workspace.stopping = false
    workspace.failure = nothing
    empty!(workspace.remaking)
    workspace.bookkeeper = Threads.@spawn(pool, Base.disable_sigint(() -> bookkeep!(workspace)))
    return nothing
end

"""
    stop_workers!(workspace)

Stop the bookkeeper and wait until each worker has finished its job and the bookkeeper has applied
the results, and the results have gone to their stores.
"""
function stop_workers!(workspace::Workspace)::Nothing
    @atomic workspace.stopping = true
    notify(workspace.wake)
    ## At exit, this function can run in the bookkeeper itself (see `stop!`).
    workspace.bookkeeper in (nothing, current_task()) || wait(workspace.bookkeeper)
    workspace.bookkeeper = nothing
    empty!(workspace.workers)
    return nothing
end

# A worker that accepts jobs of the priority `lowest` or a higher one, with empty queues.
new_worker(lowest::UInt8)::Worker =
    Worker(lowest, 0, Ring{Job}(2DEPTH, NO_JOB), Ring{Done}(4DEPTH, NO_DONE), Ring{Out}(OUTS, NO_OUT),
        Base.Event(true), false, false, 0, 0, NO_JOB, no_claims(2DEPTH), 0, Tuple{Int,Job}[], Out[], nothing, Set{Tuple{Int,Vector{Any}}}())

# Wake a task that sleeps, or that is about to: the fence orders the push of a job before the read
# of `sleeping`, as the sleeping task orders the write of `sleeping` before its last look.
function wake!(worker::Worker)::Nothing
    Threads.atomic_fence()
    (@atomic :monotonic worker.sleeping) && (@atomicswap worker.sleeping = false) && notify(worker.wake)
    return nothing
end
function wake_bookkeeper!(workspace::Workspace)::Nothing
    Threads.atomic_fence()
    (@atomic :monotonic workspace.sleeping) && (@atomicswap workspace.sleeping = false) && notify(workspace.wake)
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
    ## A job of this task that waits for another result finds its worker here (see `nested_job!`).
    task_local_storage(:databrowser_worker, (workspace, worker))
    yielded, idle = time_ns(), UInt64(0)
    while true
        ## The other tasks of the default threads, such as the writer of `catalog.duckdb`, which a tree waits for, and the task that draws a
        ## plot, run between two jobs, every 10 ms at most.
        ## TODO: when calls that compute for seconds hold all the default threads, these tasks wait for them, and so do the
        ## windows. A thread that no background call takes would repair this, but such calls would then have one thread less.
        time_ns() - yielded >= 10_000_000 && (yield(); yielded = time_ns())
        ## A first call that a person waits for gets a thread before the next background job.
        first_call = @atomic workspace.first_call
        first_call === nothing || worker.lowest >= INTERACTIVE || wait(first_call)
        (@atomic worker.stop) && return nothing
        if isempty(worker.jobs)
            job = steal!(workspace, worker)
            if job === NO_JOB
                now = time_ns()
                idle == 0 && (idle = now)
                now - idle < SPIN_NS && (yield(); continue)
                ## The worker looks again once `sleeping` is set: a job given meanwhile wakes it.
                @atomic worker.sleeping = true
                Threads.atomic_fence()
                if isempty(worker.jobs) && !(@atomic worker.stop)
                    job = steal!(workspace, worker)
                    job === NO_JOB && wait(worker.wake)
                end
                @atomic worker.sleeping = false
                idle = UInt64(0)
                job === NO_JOB && continue
            end
        else
            job = take_job!(worker)
            job === NO_JOB && continue
        end
        idle = UInt64(0)
        started = time_ns()
        @atomic worker.started = started
        ## The latest world, so that a job runs the code defined after the worker started. The job
        ## goes in the worker, since an argument of `invokelatest` would be allocated on the heap.
        ## The queue of jobs given back has room: at most `DEPTH` jobs of the worker are out, and it
        ## steals only while the queue is at most half full.
        worker.job = job
        Base.invokelatest(run!, workspace, worker) == 0 && error("The queue of a worker is full")
        @atomic :monotonic worker.busy += time_ns() - started
        @atomic worker.started = UInt64(0)
        wake_bookkeeper!(workspace)
    end
end

# The next job of the queue of `worker`, which leaves the queue, or `NO_JOB` when the bookkeeper took
# it back or another worker stole it. The worker claims the job before the slot is emptied, so that a
# worker that steals reads the slot only while it still holds the job.
function take_job!(worker::Worker)::Job
    ring = worker.jobs
    position = @atomic :monotonic ring.tail.value
    slot = (position & ring.mask) + 1
    job = @inbounds ring.buffer[slot]
    taken = (@atomicreplace worker.claims[slot] claim(position, QUEUED) => claim(position, CLAIMED)).success
    @inbounds ring.buffer[slot] = NO_JOB
    @atomic :release ring.tail.value = position + 1
    return taken ? job : NO_JOB
end

"""
    steal!(workspace, worker) -> Job

Take a job that waits in the queue of another worker, the one that waited longest, or `NO_JOB`. When it
finds one, it wakes another worker that sleeps, which looks for the next. The first two workers,
which run only what the user asks for, steal nothing; and a worker whose queue of jobs given
back is half full steals nothing either, until the bookkeeper empties it.
"""
function steal!(workspace::Workspace, worker::Worker)::Job
    workers = workspace.workers
    worker.lowest >= INTERACTIVE && return NO_JOB
    done = worker.done
    (@atomic :monotonic done.head.value) - (@atomic :acquire done.tail.value) > (done.mask + 1) ÷ 2 && return NO_JOB
    job = NO_JOB
    for other in workers
        other === worker && continue
        ring = other.jobs
        head = @atomic :acquire ring.head.value
        for position in (@atomic :acquire ring.tail.value):head-1
            slot = (position & ring.mask) + 1
            (@atomic other.claims[slot]) == claim(position, QUEUED) || continue
            found = @inbounds ring.buffer[slot]
            if (@atomicreplace other.claims[slot] claim(position, QUEUED) => claim(position, STOLEN)).success
                job = found
                break
            end
        end
        job === NO_JOB || break
    end
    job === NO_JOB || wake_thief!(workspace)
    return job
end

# Wake one worker that sleeps and may steal.
function wake_thief!(workspace::Workspace)::Nothing
    for worker in workspace.workers
        worker.lowest >= INTERACTIVE && continue
        (@atomic :monotonic worker.sleeping) || continue
        wake!(worker)
        return nothing
    end
    return nothing
end

# Run the job of the worker and give its end back to the bookkeeper, in the queue `done` of the
# worker: the slot, or 0 when the queue is full. The `Done` is pushed here, since a `Done` that
# `invokelatest` returned would be allocated on the heap.
run!(workspace::Workspace, worker::Worker)::Int = trypush!(worker.done, do_job!(workspace, worker, worker.job))

"""
    do_job!(workspace, worker, job) -> Done

Run `job` for `worker` with [`run_job!`](@ref). Two kinds of calls would keep the interactive thread
from answering the windows, so a task of the threads for project code makes them:

- the first call of a function with arguments of these types, or the first since the code changed,
  since Julia compiles the function then;
- a call of the project's code whose last call took longer than `SHORT_CALL_NS`.

The worker waits for that task, and the interactive thread answers the windows meanwhile. The
background workers start no job until the task has started, so it gets the first thread on which a
background call ends. An output that a window waits for does not wait that long: if no thread took the task
after `FREE_THREAD_WAIT` seconds, because calls of the project's code hold them all, the worker makes
the call itself.

TODO: a call that takes long after a short one of its kind, as for a much larger file, still freezes
the windows once.
"""
function do_job!(workspace::Workspace, worker::Worker, job::Job)::Done
    Threads.threadpool() === :interactive || return run_job!(workspace, worker, job)
    call = (@atomic(workspace.code_changes), call_types(job.kind == REMAKE ? job.f.job : job))
    if call in worker.called
        done, taken = timed_job!(workspace, worker, job)
    else
        ## `claimed` is true once the task or the worker makes the call.
        started, claimed = Base.Event(), Threads.Atomic{Bool}(false)
        function begins()
            Threads.atomic_xchg!(claimed, true) && return false
            @atomic workspace.first_call = nothing
            notify(started)
            return true
        end
        @atomic workspace.first_call = started
        task = Threads.@spawn :default if begins()
            task_local_storage(:databrowser_worker, (workspace, worker))
            timed_job!(workspace, worker, job)
        end
        worker.lowest == IMMEDIATE && timedwait(() -> claimed[], FREE_THREAD_WAIT; pollint=0.005)
        done, taken = (worker.lowest == IMMEDIATE && begins() ? timed_job!(workspace, worker, job) : fetch(task))::Tuple{Done,UInt64}
    end
    ## An output stays on the interactive thread however long it takes: on the others, it would wait
    ## for the calls of the project's code.
    worker.lowest == IMMEDIATE || taken <= SHORT_CALL_NS ? push!(worker.called, call) : delete!(worker.called, call)
    return done
end
# The end of `job`, and the nanoseconds that it took.
function timed_job!(workspace::Workspace, worker::Worker, job::Job)::Tuple{Done,UInt64}
    started = time_ns()
    return run_job!(workspace, worker, job), time_ns() - started
end

# What Julia compiles the function of `job` for: the function, the types of its arguments, and the
# types of the values that it gave last. One `read` of a project can call another function for each
# kind of file, and only the types of its values tell these files apart.
function call_types(job::Job)::Vector{Any}
    found = Any[typeof(job.f)]
    add!(x) = x isa Stored ? append!(found, (first(part) for part in x.parts)) : push!(found, typeof(x))
    foreach(n -> add!(job.arguments[n]), 1:job.arguments.count)
    job.previous === nothing || add!(job.previous)
    return unique!(found)
end

"""
    run_job!(workspace, worker, job) -> Done

Run `job` on a worker: call its function, describe the values that it gives (their ids, labels,
members, groups, metadata and `eager`, which are the project's code too) into the queue `outs` of the worker, and
give its end. A value `isequal` to the version that a `process` takes is no new version: the chain
of versions of its id ends there. A result of the wrong type fails the job: a `read` or a `process`
must return an `AbstractDataItem`, or a vector of them. So does a result that gives one id twice.
A result `isequal` to the last result of the computation is the `same`: the computation keeps the
revision of its last result.
"""
function run_job!(workspace::Workspace, worker::Worker, job::Job)::Done
    if job.kind == REMAKE
        (@atomicreplace job.f.claimed false => true).success && make_again!(workspace, job.f)
        return remade(job)
    end
    started = time_ns()
    ## A source that fails to give a source item again fails the read, as `read` would.
    arguments = try
        fetch_arguments(workspace, job.arguments)
    catch error
        error isa LostSourceItem && return source_item_lost(job, error.id)
        return failed_call(job, 0, nothing, current_exceptions(), failed_execution(started))
    end
    previous = job.previous === nothing ? nothing : only(read_stored(workspace, [job.previous]))
    ## A job that only describes the values again calls the function when they left their stores.
    described = job.kind == DESCRIBE && previous !== nothing
    output = try
        described ? something(previous) : call_job(job, arguments)
    catch
        return failed_call(job, 0, nothing, current_exceptions(), failed_execution(started))
    end
    execution = job.kind == DESCRIBE ? nothing : ComputationExecution((time_ns() - started) / 1.0e9, now(), true)
    ## A `Bool`, so that the `Done` below is built without a dynamic call.
    same = previous !== nothing && try Base.invokelatest(isequal, something(previous), output) === true catch; false end
    if job.kind == EVALUATE
        ## `view` and `pick` give values that are made again when needed.
        refused = same || job.f in (view, pick) ? nothing : store_value!(workspace, output, job.revision)
        refused === nothing || return store_refused(job, 0, nothing, refused, execution)
        return gave_result(job, 0, nothing, output, same, execution)
    end
    given = values_of_output(job, output)
    ## The values keep the revision of the last result when the job gives one `isequal` to it (see
    ## `set_outputs!`). A job that describes the values of `previous` writes nothing, and a result
    ## `isequal` to the last one writes only its groups again, since `isequal` leaves members out,
    ## and each value whose metadata or groups differ from those of its last version, since a
    ## project's `isequal` may compare only the data.
    at = job.kind == DESCRIBE || same ? job.result : job.revision
    last_versions = same ? Dict(String(id(v)) => v for v in (something(previous) isa AbstractVector ?
        something(previous) : (something(previous),)) if v isa AbstractDataItem) : nothing
    writes = !described
    ## The value whose version a `process` takes, for the end of the chain of its id.
    taken = job.kind in (PROCESS, GROUP, MEMBER) ? arguments[2] : nothing
    count, seen, more = 0, length(given) > 1 ? Set{String}() : nothing, nothing
    try
        all(x -> x isa AbstractDataItem, given) ||
            error("$(function_name(job.f)) returned a $(typeof(output)), not an item or a vector of items")
        for x in given
            value_id = String(id(x))::String
            seen === nothing || (value_id in seen ? error("it gives the id \"$value_id\" twice") : push!(seen, value_id))
            ## A `process` that changes its argument and returns it gives no new version: `x` is then
            ## `taken` itself. Keeping a hash or a copy of `taken` would cost every call for a rare case.
            taken !== nothing && value_id == id(taken) && Base.invokelatest(isequal, x, taken) && continue
            ## A group type without a method of `members` gets its members only from `groups`. A
            ## `Selection` joins no group of the workspace, so that selecting an item never moves it.
            listed = x isa AbstractGroup && !(x isa Selection) && applicable(members, x) ? distinct_ids(members(x)) : nothing
            ## Values that several computations may give, with an id that is not that of the value
            ## that the call takes, are one value when their hashes are equal. Only groups, which
            ## reads often share, get their hash at once: the bookkeeper asks for the hash of
            ## another value by describing it again (see `count_root!`). 0 is no hash.
            shared = (x isa AbstractGroup || job.kind == DESCRIBE) && (taken === nothing || value_id != id(taken)) ?
                Base.invokelatest(hash, x)::UInt64 : UInt64(0)
            ## A subitem says once where it is in the data of its parent, so that the windows that
            ## show the parent highlight it without its value (see `set_parent!`). Data without a
            ## method of `parentindices` makes it a part of no item.
            within, indices = x isa SubItem ? try
                String(parent(x)), Vector{StepRange{Int,Int}}[positions(index) for index in parentindices(x)]
            catch
                "", NO_PARENTINDICES
            end : ("", NO_PARENTINDICES)
            out = Out(x, value_id, String(label(workspace.project, x)), listed, distinct_ids(groups(x)), shared,
                SavedMetadata(metadata_dict(metadata(x))), eager(workspace.project, x)::Bool, within, indices)
            ## The value goes to its store before the bookkeeper learns of it, so every job that
            ## takes it reads it there.
            if writes && (!same || x isa AbstractGroup || described_otherwise(get(last_versions, value_id, nothing), out))
                refused = store_value!(workspace, x, value_revision(value_id, at))
                refused === nothing || return store_refused(job, count, more, refused, execution)
            end
            ## Once the queue is full, the values go with the end of the job: the bookkeeper takes
            ## them out of the queue only then.
            if more !== nothing || trypush!(worker.outs, out) == 0
                more === nothing && (more = Out[])
                push!(more, out)
            end
            count += 1
        end
    catch
        ## The values pushed already stay in the queue: the bookkeeper takes them out.
        return failed_call(job, count, more, current_exceptions(), execution)
    end
    return gave_result(job, count, more, typeof(output), same, execution)
end

# Call the function of `job` with its fetched `arguments`, in the latest world.
call_job(job::Job, arguments::Arguments) = call_latest(job.f, arguments, job.settings)

# The execution of a call that started at the `time_ns` `started` and failed.
failed_execution(started::UInt64) = ComputationExecution((time_ns() - started) / 1.0e9, now(), false)

# The values that the result `output` of `job` gives: the result itself for `evaluate`, also when it
# is a vector, and each item of a vector for a `read` or a `process`.
values_of_output(job::Job, @nospecialize(output)) =
    job.kind != EVALUATE && output isa AbstractVector ? output : (output,)

# Whether the last version `last` of a value has other metadata or other groups than the value
# that `out` describes, or there is no last version.
described_otherwise(::Nothing, ::Out)::Bool = true
described_otherwise(last::AbstractDataItem, out::Out)::Bool =
    !isequal(SavedMetadata(metadata_dict(metadata(last))), out.metadata) || !isequal(distinct_ids(groups(last)), out.groups)

# Write `value` to the store of its type under `revision`. Return the errors when the store refuses
# it, as a `DuckDBStore` refuses metadata that it cannot save.
function store_value!(workspace::Workspace, @nospecialize(value), revision::UInt64)::Union{Nothing,Base.ExceptionStack}
    place = workspace.stores[typeof(value)]
    place === nothing && return nothing
    started = time_ns()
    try
        write(place, revision, value)
    catch
        return current_exceptions()
    finally
        counters = workspace.timeline.counters
        @atomic :monotonic counters.store += time_ns() - started
        @atomic :monotonic counters.written += 1
    end
    return nothing
end

# The ids of a collection that `members` or `groups` gave, each once.
distinct_ids(found)::Vector{String} = isempty(found) ? NO_IDS : unique!(collect(String, found))

# ## The bookkeeper

"""
    bookkeep!(workspace)

The loop of the bookkeeper: run the functions of the inbox, apply the results that the workers give
back, give the workers the jobs of highest priority that can run, and sleep when there is nothing
to do, until the workspace stops. Then it stops the workers, waits for their last jobs, applies
them, and waits for the results to go to their stores.
"""
function bookkeep!(workspace::Workspace)::Nothing
    idle, yielded, failure = UInt64(0), time_ns(), ErrorException("The workspace was closed")
    try
        ## `start_workers!` may not have stored the task yet, and `onbookkeeper` needs it during the opening.
        workspace.bookkeeper = current_task()
        workspace.pending_sources === nothing || finish_opening!(workspace)
        counters = workspace.timeline.counters
        while !(@atomic workspace.stopping)
            started = time_ns()
            if pass!(workspace)
                ## The time of a pass that did something, and the queues after it, for the timeline.
                took = time_ns() - started
                @atomic :monotonic counters.bookkeeper += took
                @atomic :monotonic counters.pass max took
                @atomic :monotonic counters.queued max length(workspace.catalog.queue)
                @atomic :monotonic counters.given max sum(worker -> worker.out, workspace.workers)
                idle = UInt64(0)
                ## The other tasks of the interactive thread, such as a script that waits for the
                ## workspace to open, run between two passes, once every `YIELD_NS` at most: a
                ## task switch at each short pass would slow the bookkeeper down.
                now = time_ns()
                now - yielded > YIELD_NS && (yield(); yielded = now)
                continue
            end
            ## A worker that gives back a job wakes the bookkeeper; until it sleeps, it looks again.
            now = time_ns()
            idle == 0 && (idle = now)
            now - idle < SPIN_NS && (yield(); continue)
            idle = UInt64(0)
            @atomic workspace.sleeping = true
            Threads.atomic_fence()
            if all(worker -> isempty(worker.done), workspace.workers) && isempty(workspace.inbox) && !(@atomic workspace.stopping)
                release_memory!(workspace)
                ## Items that changed are published after `PUBLISH_INTERVAL`, and a failed write of
                ## the catalog is tried again after `WRITE_INTERVAL`.
                file = workspace.catalog_file
                delay = !isempty(workspace.changed) ? PUBLISH_INTERVAL :
                    file !== nothing && (@atomic file.failed) ? WRITE_INTERVAL : 0.0
                timer = delay > 0 ? Timer(_ -> notify(workspace.wake), delay) : nothing
                wait(workspace.wake)
                timer === nothing || close(timer)
            end
            @atomic workspace.sleeping = false
        end
    catch error
        @error "The bookkeeper of the workspace stopped" exception=(error, catch_backtrace())
        failure = CapturedException(error, catch_backtrace())
    finally
        for worker in workspace.workers
            @atomic worker.stop = true
            notify(worker.wake)
        end
        ## Until the workers stop and the stores have deleted the values forgotten, the bookkeeper
        ## applies the jobs that end and runs the functions given meanwhile, also by the jobs.
        try
            while !all(worker -> worker.task === nothing || istaskdone(worker.task), workspace.workers) ||
                    (@atomic workspace.deleting) > 0 || !isempty(workspace.forgotten) || !isempty(workspace.inbox)
                pass!(workspace; dispatch=false) || sleep(0.001)
            end
        catch error
            @error "The bookkeeper of the workspace stopped" exception=(error, catch_backtrace())
            failure isa CapturedException || (failure = CapturedException(error, catch_backtrace()))
        end
        ## The functions given from now on throw, and the pass below runs the ones given before.
        @lock workspace.inbox_lock workspace.failure = failure
        ## Windows and scripts that wait for the opening learn that it failed (see `published`).
        notify(workspace.opened)
        if failure isa CapturedException
            changed!(workspace)
            ## When the opening failed, `tell!` never started.
            workspace.pending_sources === nothing || track_task!(workspace, Threads.@spawn :interactive Base.disable_sigint(() -> tell_status!(workspace.views, workspace)))
        end
        try
            pass!(workspace; dispatch=false)
        catch error
            @error "The bookkeeper of the workspace stopped" exception=(error, catch_backtrace())
        end
        foreach(worker -> worker.task === nothing || wait(worker.task), workspace.workers)
    end
    return nothing
end

"""
    pass!(workspace; dispatch=true) -> Bool

One pass of the bookkeeper: run the functions of the inbox, apply the results that the workers
gave back, follow the changes through the computations that read them (see [`propagate!`](@ref)),
give the jobs that wait behind a long job to another worker, and fill the queue of each
worker with the jobs of highest priority that can run. Then hand the values forgotten to a task
that deletes them from their stores, and publish a version when something changed. Return whether anything happened.
"""
function pass!(workspace::Workspace; dispatch::Bool=true)::Bool
    catalog, reports = workspace.catalog, Any[]
    @atomic workspace.items.passes += 1
    busy = false
    if !isempty(workspace.inbox)
        functions = @lock workspace.inbox_lock (found = copy(workspace.inbox); empty!(workspace.inbox); found)
        for f in functions
            try
                ## The latest world, so that a function defined after the bookkeeper started runs.
                Base.invokelatest(f)
            catch error
                @error "A change of the workspace failed" exception=(error, catch_backtrace())
            end
        end
        busy = true
    end
    for worker in workspace.workers
        while (found = trypop!(worker.done, NO_DONE)) !== nothing
            done = first(found)
            given_back!(workspace, worker, done.job)
            apply_done!(workspace, worker, done, reports)
            busy = true
        end
    end
    propagate!(workspace)
    ## Once the workers stop, the tasks that wait for a result make it themselves.
    dispatch || foreach(remake -> notify(remake.turn), values(workspace.remaking))
    if dispatch
        busy |= revoke!(workspace)
        waits = held(workspace.items)
        for worker in workspace.workers
            given = false
            ## A worker whose job waits for other results gets no other job.
            (@atomic worker.waiting) > 0 && continue
            ## A worker that ran every job of its queue keeps up: the next workers get jobs only
            ## while the ones before them do not, and the others steal the jobs that wait.
            drained = isempty(worker.jobs)
            while worker.out < DEPTH
                job = next_job!(workspace, reports, waits ? max(INTERACTIVE, worker.lowest) : worker.lowest)
                job === NO_JOB && break
                ## The slot that the job takes waits before the worker can see the job.
                ring = worker.jobs
                head = @atomic :monotonic ring.head.value
                slot = (head & ring.mask) + 1
                if head - (@atomic :acquire ring.tail.value) > ring.mask
                    push!(workspace.prepared, job)
                    break
                end
                @atomic worker.claims[slot] = claim(head, QUEUED)
                trypush!(ring, job)
                push!(worker.sent, (head, job))
                worker.out += 1
                given = true
            end
            given && (wake!(worker); busy = true)
            ## A job waits behind the one that runs: another worker may steal it.
            worker.out > 1 && wake_thief!(workspace)
            drained && worker.lowest < INTERACTIVE && break
        end
        ## A computation that failed as it started is followed in the next pass.
        busy |= propagate!(workspace)
    end
    drop_unneeded!(workspace)
    flush!(workspace)
    relieve_memory!(workspace)
    save_changes!(workspace)
    if busy || !isempty(workspace.changed)
        @atomic workspace.work = (workspace.completed, workspace.completed + workspace.running + length(catalog.queue), workspace.running)
        publish!(workspace)
    end
    foreach(report -> DataBrowserAPI.report_error(report...), reports)
    record_pass!(workspace, busy)
    return busy
end

# Count `job`, which `worker` gave back, as no longer out: in the queue of `worker`, or of the worker
# that it was stolen from.
function given_back!(workspace::Workspace, worker::Worker, job::Job)::Nothing
    for owner in Iterators.flatten(((worker,), workspace.workers))
        i = findfirst(sent -> last(sent) === job, owner.sent)
        i === nothing && continue
        deleteat!(owner.sent, i)
        owner.out -= 1
        return nothing
    end
    return nothing
end

# The priority of a job.
priority(workspace::Workspace, job::Job)::UInt8 = job.kind == REMAKE ? INTERACTIVE : workspace.catalog.priority[job.computation]

"""
    next_job!(workspace, reports, lowest) -> Job

The waiting job of highest priority, at least `lowest`, or `NO_JOB`: one of the jobs `prepared`, which
go first among equals, or of the computations in the queue.
"""
function next_job!(workspace::Workspace, reports::Vector{Any}, lowest::UInt8)::Job
    catalog, prepared = workspace.catalog, workspace.prepared
    while true
        c = pop!(catalog.queue, lowest)
        if !isempty(prepared) && priority(workspace, last(prepared)) >= max(lowest, c == NO_COMPUTATION ? 0x00 : catalog.priority[c])
            c == NO_COMPUTATION || enqueue!(catalog, c)
            return pop!(prepared)
        end
        c == NO_COMPUTATION && return NO_JOB
        job = prepare_job!(workspace, c, reports)
        job === NO_JOB || return job
    end
end

# When an `INTERACTIVE` or `IMMEDIATE` job came, take back all jobs of lower priority that wait, so that none runs
# before it. A worker skips a job taken back.
function revoke!(workspace::Workspace)::Bool
    workspace.catalog.queue.rush || return false
    workspace.catalog.queue.rush = false
    revoked = false
    for worker in workspace.workers
        revoked |= take_back!(workspace, worker; all=false)
    end
    ## Someone may ask now for a job taken back before: it runs before the others.
    sort_prepared!(workspace)
    return revoked
end

# Take back the jobs that wait in the queue of `worker`: all of them, or those of a priority lower
# than `INTERACTIVE`. Return whether it took any: `sort_prepared!` then puts them in order.
function take_back!(workspace::Workspace, worker::Worker; all::Bool=true)::Bool
    revoked = false
    filter!(worker.sent) do (position, job)
        all || priority(workspace, job) < INTERACTIVE || return true
        slot = (position & worker.jobs.mask) + 1
        (@atomicreplace worker.claims[slot] claim(position, QUEUED) => claim(position, REVOKED)).success || return true
        pushfirst!(workspace.prepared, job)
        worker.out -= 1
        revoked = true
        return false
    end
    return revoked
end

# Sort the jobs taken back. The last one runs first: the one of highest priority, and the first taken
# back among equals.
function sort_prepared!(workspace::Workspace)::Nothing
    sort!(workspace.prepared; by=job -> priority(workspace, job), alg=Base.Sort.DEFAULT_STABLE)
    return nothing
end

"""
    nested_job!(workspace, worker) -> Job

Internal. The next job that the job of `worker` can run on its own task while it waits for other
results, as when the function of a computation calls [`evaluate`](@ref) or reads `workspace[ids]`:
a job of the priority `INTERACTIVE`, which the computation that it waits for gave to the
computations that it needs, or `NO_JOB`. The bookkeeper runs it.

```text
    worker 2   read of a plot ── evaluate(fit) ── runs the fit ── the read goes on
```

So a wait is a recursive call: it needs no other worker, and a chain of waits longer than the
number of workers ends. Before the first such job, the bookkeeper applies the jobs that `worker`
finished before, so that its queue of values holds only those of the jobs that it runs while it
waits, which [`apply_nested!`](@ref) applies at once. Jobs that wait in the queue of `worker` go
back to the others when its wait starts (see [`waiting!`](@ref)).
"""
function nested_job!(workspace::Workspace, worker::Worker)::Job
    reports = Any[]
    while (found = trypop!(worker.done, NO_DONE)) !== nothing
        given_back!(workspace, worker, first(found).job)
        apply_done!(workspace, worker, first(found), reports)
    end
    propagate!(workspace)
    job = next_job!(workspace, reports, INTERACTIVE)
    foreach(report -> DataBrowserAPI.report_error(report...), reports)
    return job
end

"""
    apply_nested!(workspace, worker, done)

Internal. Apply the end of a job that the job of `worker` ran while it waited (see
[`nested_job!`](@ref)). The bookkeeper runs it.
"""
function apply_nested!(workspace::Workspace, worker::Worker, done::Done)::Nothing
    reports = Any[]
    apply_done!(workspace, worker, done, reports)
    propagate!(workspace)
    foreach(report -> DataBrowserAPI.report_error(report...), reports)
    return nothing
end

"""
    waiting!(workspace, worker, change)

Internal. Count a wait of the job of `worker` that starts (`change` is 1) or ends (-1). While the
job waits, the bookkeeper gives `worker` no other job, and the jobs that wait in its queue go back
to the others. The bookkeeper runs it.
"""
function waiting!(workspace::Workspace, worker::Worker, change::Int)::Nothing
    @atomic worker.waiting += change
    change > 0 && take_back!(workspace, worker) && sort_prepared!(workspace)
    return nothing
end

"""
    flush!(workspace)

Hand the values forgotten to a new `delete_from_stores!` task, unless one runs: it takes them all,
and the next pass hands what came meanwhile.
"""
function flush!(workspace::Workspace)::Nothing
    isempty(workspace.forgotten) && return nothing
    (@atomic workspace.deleting) == 0 || return nothing
    ## A copy, so that the vector of the bookkeeper keeps its room for the next values.
    forgotten = copy(workspace.forgotten)
    empty!(workspace.forgotten)
    @atomic workspace.deleting = 1
    Threads.@spawn try
        delete_from_stores!(forgotten)
    finally
        @atomic workspace.deleting = 0
        wake_bookkeeper!(workspace)
    end
    return nothing
end

# Delete each value of `forgotten`, given by its store, its type and its revision, in their order.
# A store that fails to delete a value keeps it, which costs only its room.
function delete_from_stores!(forgotten::Vector{Tuple{AbstractStore,Type,UInt64}})::Nothing
    for (place, type, at) in forgotten
        try
            delete!(place, type, at)
        catch error
            @warn("A store could not delete a value", type, exception=(error, catch_backtrace()), maxlog=1)
        end
    end
    return nothing
end

"""
    relieve_memory!(workspace)

Start a task that drops values from the cache of `workspace` when it holds more than the
`cache_memory_limit` of its [`ProjectConfig`](@ref), until it holds three quarters of it.
"""
function relieve_memory!(workspace::Workspace)::Nothing
    cache, limit = workspace.stores.cache, @atomic workspace.cache_limit
    cache.bytes[] > limit && !(@atomic workspace.dropping) || return nothing
    seconds = IdDict{Type,Float64}(T => total / jobs for (T, (total, jobs)) in workspace.computed)
    ## The bookkeeper alone changes the tables, so it lists the needed values before the task starts.
    needed = needed_values(workspace)
    @atomic workspace.dropping = true
    track_task!(workspace, Threads.@spawn try
        drop!(cache, limit ÷ 4 * 3, needed, seconds)
    catch error
        @error "The workspace could not drop values from memory" exception=(error, catch_backtrace())
    finally
        @atomic workspace.dropping = false
        wake_bookkeeper!(workspace)
    end)
    return nothing
end

# The keys of the values that the computations that run or wait to run take from their stores. Only
# the bookkeeper calls it, because it reads the tables that the bookkeeper changes.
function needed_values(workspace::Workspace)::Set{UInt64}
    catalog, needed = workspace.catalog, Set{UInt64}()
    for c in unfinished_keys(catalog)
        will_run(catalog, c) || continue
        kind, argument = catalog.kind[c], catalog.argument[c]
        if kind == READ
            x = catalog.target[c]
            push!(needed, source_item_revision(catalog.ids[x], catalog.fingerprint[x]))
        elseif kind in (PROCESS, MEMBER)
            push!(needed, catalog.value_revision[argument])
            kind == MEMBER && push!(needed, catalog.value_revision[catalog.group_value[c]])
        else
            ## A group process, and a computation given to `evaluate`, take the results of their inputs.
            argument == NO_ITEM || push!(needed, catalog.value_revision[argument])
            for e in input_edges(catalog, c)
                input = catalog.edge_input[e]
                push!(needed, catalog.result[input])
                foreach(v -> push!(needed, catalog.value_revision[v]), values_of(catalog, input))
            end
        end
    end
    return needed
end

# At the end of a pass of the bookkeeper: when it found no work and none is left, keep its number for
# `wait_workspace_idle!`.
function record_pass!(workspace::Workspace, busy::Bool)::Nothing
    items = workspace.items
    quiet = !busy && workspace.running == 0 && isempty(workspace.catalog.queue) && isempty(workspace.forgotten) &&
        (@atomic workspace.deleting) == 0 && !(@atomic workspace.dropping) && sources_listed(workspace) &&
        (@atomic items.checked) && handled(workspace.views.event) && (@atomic workspace.views.tasks) == 0
    ## Without a reader that waits, a pass takes no lock.
    (quiet || busy) || return nothing
    @lock items.lock begin
        quiet && (items.idle = @atomic items.passes)
        notify(items.published)
    end
    return nothing
end

# ## Edges

# The edges of the computations that `c` reads, and of the computations that read `c`.
input_edges(catalog::Catalog, c::ComputationKey) = Chain(catalog.next_input, catalog.first_input[c])
reader_edges(catalog::Catalog, c::ComputationKey) = Chain(catalog.next_reader, catalog.first_reader[c])

"""
    add_edge!(catalog, input, reader; weak=false) -> EdgeKey

A new edge: the computation `reader` reads the result of the computation `input`. A weak edge goes
from a member version to a group process. The reader waits for the input when the input may give
another result (see [`mark_edge_pending!`](@ref)).
"""
function add_edge!(catalog::Catalog, input::ComputationKey, reader::ComputationKey; weak::Bool=false)::EdgeKey
    e = isempty(catalog.free_edges) ? EdgeKey(catalog.edges += Int32(1)) : pop!(catalog.free_edges)
    catalog.edge_input[e], catalog.edge_reader[e], catalog.weak[e] = input, reader, weak
    link!(catalog.first_input, catalog.next_input, catalog.prev_input, reader, e)
    link!(catalog.first_reader, catalog.next_reader, catalog.prev_reader, input, e)
    mark_edge_pending!(catalog, e)
    raise_height!(catalog, reader, catalog.height[input] + Int32(1))
    catalog.needs[reader] && count_consumers!(catalog, input, 1)
    push!(catalog.linked, catalog.target[reader])
    return e
end

# The edge `e` now goes from the computation `input`.
function retarget_edge!(catalog::Catalog, e::EdgeKey, input::ComputationKey)::Nothing
    clear_edge_pending!(catalog, e)
    if catalog.needs[catalog.edge_reader[e]]
        count_consumers!(catalog, catalog.edge_input[e], -1)
        count_consumers!(catalog, input, 1)
    end
    unlink!(catalog.first_reader, catalog.next_reader, catalog.prev_reader, catalog.edge_input[e], e)
    catalog.edge_input[e] = input
    push!(catalog.linked, catalog.target[catalog.edge_reader[e]])
    link!(catalog.first_reader, catalog.next_reader, catalog.prev_reader, input, e)
    mark_edge_pending!(catalog, e)
    raise_height!(catalog, catalog.edge_reader[e], catalog.height[input] + Int32(1))
    return nothing
end

# Make the height of `c` at least `height`, and the heights of its readers above it. A height never
# goes down. One above the number of computations means that two computations read each other.
function raise_height!(catalog::Catalog, c::ComputationKey, height::Int32)::Nothing
    catalog.height[c] >= height && return nothing
    catalog.height[c] = height
    next = push!(empty!(catalog.raising), c)
    while !isempty(next)
        c = pop!(next)
        catalog.height[c] > catalog.computations && error("computations read each other without end")
        for e in reader_edges(catalog, c)
            reader = catalog.edge_reader[e]
            catalog.height[reader] > catalog.height[c] && continue
            catalog.height[reader] = catalog.height[c] + Int32(1)
            push!(next, reader)
        end
    end
    return nothing
end

# The edge `e` leaves, and its key goes to a later edge.
function remove_edge!(catalog::Catalog, e::EdgeKey)::Nothing
    clear_edge_pending!(catalog, e)
    catalog.needs[catalog.edge_reader[e]] && count_consumers!(catalog, catalog.edge_input[e], -1)
    push!(catalog.linked, catalog.target[catalog.edge_reader[e]])
    unlink!(catalog.first_input, catalog.next_input, catalog.prev_input, catalog.edge_reader[e], e)
    unlink!(catalog.first_reader, catalog.next_reader, catalog.prev_reader, catalog.edge_input[e], e)
    catalog.edge_input[e] = catalog.edge_reader[e] = NO_COMPUTATION
    catalog.weak[e] = false
    push!(catalog.free_edges, e)
    return nothing
end

# Put the edge `e` first in the list of `c`, or take it out, in a list linked both ways.
function link!(first::Column{EdgeKey}, next::Column{EdgeKey}, prev::Column{EdgeKey}, c::ComputationKey, e::EdgeKey)::Nothing
    next[e], prev[e] = first[c], NO_EDGE
    first[c] == NO_EDGE || (prev[first[c]] = e)
    first[c] = e
    return nothing
end
function unlink!(first::Column{EdgeKey}, next::Column{EdgeKey}, prev::Column{EdgeKey}, c::ComputationKey, e::EdgeKey)::Nothing
    prev[e] == NO_EDGE ? (first[c] = next[e]) : (next[prev[e]] = next[e])
    next[e] == NO_EDGE || (prev[next[e]] = prev[e])
    next[e] = prev[e] = NO_EDGE
    return nothing
end

"""
    mark_edge_pending!(catalog, e) -> Bool

Make the reader of the edge `e` wait for its input, when the input may give another result: it is
missing or stale, or its job runs. A group process waits for a member version only when the
version will run: it has a priority, or its job runs. The input runs with the priority of its
reader. Return whether the reader waits for it now and did not before.

TODO: a group process whose members keep getting new work, with no gap, waits without end. It could
wait only for the member versions that will run when it became stale, and run once more for the
later ones.
"""
function mark_edge_pending!(catalog::Catalog, e::EdgeKey)::Bool
    input, reader = catalog.edge_input[e], catalog.edge_reader[e]
    catalog.pending[e] && return false
    catalog.running[input] || catalog.state[input] in (MISSING, STALE) || return false
    catalog.weak[e] && !catalog.running[input] && catalog.priority[input] == 0 && return false
    catalog.pending[e] = true
    catalog.waiting[reader] += Int32(1)
    !catalog.weak[e] && catalog.priority[reader] > catalog.priority[input] && request!(catalog, input, catalog.priority[reader])
    return true
end

# The reader of the edge `e` waits no more for its input, and may be decided when it waits for no
# other input.
function clear_edge_pending!(catalog::Catalog, e::EdgeKey)::Nothing
    catalog.pending[e] || return nothing
    reader = catalog.edge_reader[e]
    catalog.pending[e] = false
    catalog.waiting[reader] -= Int32(1)
    catalog.waiting[reader] == 0 && push!(catalog.ready, reader)
    return nothing
end

# ## Priorities

"""
    enqueue!(catalog, c)

Put the computation `c` in the priority queue at its priority, when it is missing or stale, has a
priority, and no job runs for it; take it out when it has no priority now.
"""
function enqueue!(catalog::Catalog, c::ComputationKey)::Nothing
    (catalog.running[c] || !(catalog.state[c] in (MISSING, STALE))) && return nothing
    push!(catalog.queue, c, catalog.priority[c])
    return nothing
end

"""
    want!(catalog, c, priority)
    request!(catalog, c, priority)

Want the computation `c` with `priority`, as background work wants it, or with 0 no longer, or
request it, as a window or a script does. A want lasts; a request ends when the computation is
current or failed. The
computation runs at the highest of the two, and so do the inputs that it waits for, at `INTERACTIVE` at most. A request of a
group process also requests its members (see [`ask_members!`](@ref)), and it runs once they are
all computed; a want runs it with the member versions that are current or run anyway.
"""
function want!(catalog::Catalog, c::ComputationKey, p::UInt8)::Nothing
    catalog.want[c] = p
    demand!(catalog, c)
    return nothing
end
function request!(catalog::Catalog, c::ComputationKey, p::UInt8)::Nothing
    catalog.state[c] in (COMPUTED, ERRORED, REMOVED) && return nothing
    catalog.request[c] = max(catalog.request[c], p)
    demand!(catalog, c)
    return nothing
end

# Set the priority of `c` to the higher of its want and its request, and return it. The cache
# counts the consumers of the inputs of `c` again in this pass (see `needs_inputs`).
function refresh_priority!(catalog::Catalog, c::ComputationKey)::UInt8
    p = catalog.priority[c] = max(catalog.want[c], catalog.request[c])
    push!(catalog.turned, c)
    return p
end

# Whether a job for `c` runs, or will run: it has a priority and is missing or stale.
will_run(catalog::Catalog, c::ComputationKey)::Bool =
    catalog.running[c] || catalog.priority[c] > 0 && catalog.state[c] in (MISSING, STALE)

# Whether `c` can be decided or start a job now: it is missing or stale, waits for no input, and no
# job runs for it.
runnable(catalog::Catalog, c::ComputationKey)::Bool =
    catalog.state[c] in (MISSING, STALE) && catalog.waiting[c] == 0 && !catalog.running[c]

# Give `c` the priority of its want and request, and the inputs that it waits for the same priority, or
# `INTERACTIVE` if it is higher: a call of the project's code must not hold up the first worker.
# A computation that waits for nothing is decided (see `decide!`).
function demand!(catalog::Catalog, c::ComputationKey)::Nothing
    demanded = push!(catalog.demanded, c)
    while !isempty(demanded)
        c = pop!(demanded)
        p = refresh_priority!(catalog, c)
        ## Its job may wait at a worker, behind others.
        p >= INTERACTIVE && catalog.running[c] && (catalog.queue.rush = true)
        catalog.kind[c] == GROUP && catalog.request[c] > 0 && push!(catalog.asks, c)
        if catalog.waiting[c] == 0
            push!(catalog.ready, c)
            continue
        end
        for e in input_edges(catalog, c)
            input = catalog.edge_input[e]
            asked = min(p, INTERACTIVE)
            (catalog.pending[e] && !catalog.weak[e] && catalog.priority[input] < asked) || continue
            catalog.request[input] = max(catalog.request[input], asked)
            push!(demanded, input)
        end
    end
    return nothing
end

# ## States

"""
    set_state!(workspace, c, state)

Set the state of the computation `c`, and keep the counts of each kind of computation in each
state, and for the pipeline, of each type of value that its computations take (see `TypeCounts`).
"""
function set_state!(workspace::Workspace, c::ComputationKey, state::State)::Nothing
    catalog = workspace.catalog
    before = catalog.state[c]
    before == state && return nothing
    ## The readiness of the item whose latest version `c` is changes with it.
    catalog.kind[c] != EVALUATE && catalog.versions.latest[catalog.target[c]] == c && push!(workspace.changed, catalog.target[c])
    count_state!(catalog, c, before, -1)
    ## The lists of `catalog.lmdb` that hold `c` change when it is added or removed, when it fails or
    ## stops failing, and when the type that it takes changes (see `code_lists`).
    tally, listed = catalog.tally[c], (before == REMOVED) != (state == REMOVED) || (before == ERRORED) != (state == ERRORED)
    listed && foreach(key -> push!(catalog.written.coded, (key, c)), code_lists(catalog, c; values=false))
    if catalog.kind[c] != EVALUATE
        ## `c` leaves the counts of the type that it was counted under, and joins those of the type
        ## that it takes now: the type of its source item, or of the value that it takes.
        argument = catalog.argument[c]
        catalog.tally[c] = state == REMOVED ? Int32(0) : catalog.kind[c] == READ ? type_number!(workspace, read_type(catalog, catalog.target[c])) :
            argument == NO_ITEM ? Int32(0) : catalog.type_number[argument]
    end
    count_state!(catalog, c, state, 1)
    catalog.state[c] = state
    push!(catalog.turned, c)
    if listed || catalog.tally[c] != tally
        foreach(key -> push!(catalog.written.coded, (key, c)), code_lists(catalog, c; values=false))
        ## The list of the type that `c` took before leaves it.
        k = catalog.kind[c]
        k in (EVALUATE, ASSIGNED) || push!(catalog.written.coded, ((k, tally, k == READ ? catalog.owner[catalog.target[c]].index : Int32(0)), c))
    end
    ## A source item whose read fails, or runs again after it failed, moves between the inbox and
    ## the failed reads.
    catalog.kind[c] == READ && filed!(workspace, catalog.target[c])
    return nothing
end

# Add `n` computations, 1 or -1, to the counts of the computations in `state`: those of the kind of
# `c`, of the type that it takes, and of its page. A removed computation is in no count.
function count_state!(catalog::Catalog, c::ComputationKey, state::State, n::Int)::Nothing
    state == REMOVED && return nothing
    catalog.counts[min(Int(catalog.kind[c]) + 1, size(catalog.counts, 1)), Int(state) + 1] += n
    t = catalog.tally[c]
    t == 0 || ((catalog.kind[c] == READ ? type_counts!(catalog, t).reads : type_counts!(catalog, t).processes)[Int(state) + 1] += n)
    state in (MISSING, STALE) || return nothing
    page = (Int(c.index) - 1) >> PAGE_BITS + 1
    while length(catalog.unfinished) < page
        push!(catalog.unfinished, Int32(0))
    end
    catalog.unfinished[page] += Int32(n)
    return nothing
end

# The keys of the computations in the page `page`, or in every page where one is missing or stale.
unfinished_keys(catalog::Catalog, page::Int) = Iterators.map(ComputationKey, PAGE * (page - 1) + 1:min(PAGE * page, Int(catalog.computations)))
unfinished_keys(catalog::Catalog) = Iterators.flatten(unfinished_keys(catalog, page) for page in eachindex(catalog.unfinished) if catalog.unfinished[page] > 0)

"""
    mark_stale!(workspace, c; downstream=true)

Make the computation `c` stale, because what it reads may have changed: before it runs, it computes
its revision, and becomes current without a job when its inputs did not change after all. With
`downstream`, every computation that reads its result waits for it. A computation whose job runs
gets one more job after it.
"""
function mark_stale!(workspace::Workspace, c::ComputationKey; downstream::Bool=true)::Nothing
    catalog = workspace.catalog
    catalog.state[c] == REMOVED && return nothing
    catalog.changed[c] = true
    mark_dirty!(workspace, c; downstream)
    catalog.waiting[c] == 0 && push!(catalog.ready, c)
    return nothing
end

# The computation `c` may give another result: a current or failed one becomes stale, and with
# `downstream`, its readers wait for it (see `propagate!`); one whose job runs gets one more job.
function mark_dirty!(workspace::Workspace, c::ComputationKey; downstream::Bool=true)::Nothing
    catalog = workspace.catalog
    state = catalog.state[c]
    state == REMOVED && return nothing
    catalog.changes[c] += UInt32(1)
    if catalog.running[c]
        catalog.again[c] = true
    elseif state in (COMPUTED, ERRORED)
        set_state!(workspace, c, STALE)
        refresh_priority!(catalog, c)
        downstream && push!(catalog.marks, c)
    end
    return nothing
end

"""
    propagate!(workspace) -> Bool

Follow the changes of this pass through the pipeline and the computations, in this order, until
none is left:

1. *the pipeline*: the calls of each version whose values changed follow them (see
   [`sync_downstream!`](@ref)), the memberships of each id follow its latest value (see
   [`restate!`](@ref)), and the groups hold each value that they name, directly or through its
   source item, or no longer (see [`rejoin!`](@ref));
2. *marks*: the readers of each computation that became stale wait for it, and become stale too;
3. *settles*: the readers of each computation that is current or failed now wait for it no more,
   and when its result changed, they compute their revision before they run;
4. *asks*: each group process that a request reached asks for its members (see
   [`ask_members!`](@ref)), so that it waits for them before it is decided;
5. *ready*: each computation that waits for no input is decided (see [`decide!`](@ref)).

The marks come before the settles, so that a computation that waits for no input waits for none
until the next pass. Return whether anything happened.
"""
function propagate!(workspace::Workspace)::Bool
    catalog = workspace.catalog
    busy = false
    while true
        if !isempty(catalog.refreshes)
            c, x = pop!(catalog.refreshes)
            catalog.state[c] == REMOVED || sync_downstream!(workspace, c, x)
        elseif !isempty(catalog.restates)
            restate!(workspace, pop!(catalog.restates))
        elseif !isempty(catalog.moves)
            join!(workspace, pop!(catalog.moves)...)
        elseif !isempty(catalog.joins)
            rejoin!(workspace, pop!(catalog.joins))
        elseif !isempty(catalog.marks)
            c = pop!(catalog.marks)
            for e in reader_edges(catalog, c)
                mark_edge_pending!(catalog, e) && mark_dirty!(workspace, catalog.edge_reader[e])
            end
        elseif !isempty(catalog.settles)
            c, change = pop!(catalog.settles)
            for e in reader_edges(catalog, c)
                reader = catalog.edge_reader[e]
                clear_edge_pending!(catalog, e)
                change || continue
                ## A reader that did not wait for `c`, as a group process for a member version that
                ## got a priority after the group process became stale, runs once more.
                mark_stale!(workspace, reader)
            end
        elseif !isempty(catalog.asks)
            ask_members!(workspace, pop!(catalog.asks))
        elseif !isempty(catalog.ready)
            decide!(workspace, pop!(catalog.ready))
        else
            return busy
        end
        busy = true
    end
end

"""
    decide!(workspace, c)

Decide the computation `c`, missing or stale, which waits for no input: it becomes current, or
failed, again without a job when its revision is the one of its last run (see
[`reuse_if_unchanged!`](@ref)); it fails with an input that failed; or it goes to the bucket of its
priority, when it has one, to run.
"""
function decide!(workspace::Workspace, c::ComputationKey)::Nothing
    catalog = workspace.catalog
    runnable(catalog, c) || return nothing
    reuse_if_unchanged!(workspace, c) && return nothing
    for e in input_edges(catalog, c)
        input = catalog.edge_input[e]
        if catalog.state[input] == ERRORED
            fail_computation!(workspace, c, nothing, Any[]; from=input)
            settle!(workspace, c, true)
            return nothing
        end
    end
    enqueue!(catalog, c)
    return nothing
end

# The computation `c` is current or failed now: its request ends, and its readers wait for it no
# more. `change` says whether its result changed.
function settle!(workspace::Workspace, c::ComputationKey, change::Bool)::Nothing
    catalog = workspace.catalog
    catalog.changed[c] = false
    catalog.request[c] = 0x00
    refresh_priority!(catalog, c)
    delete!(catalog.queue, c)
    push!(catalog.settles, (c, change))
    return nothing
end

"""
    prepare_job!(workspace, c, reports) -> Job

Start the computation `c`, which waited in the queue: the job for a worker, or `NO_JOB` when it no
longer needs one, as when an input became stale since.
"""
function prepare_job!(workspace::Workspace, c::ComputationKey, reports::Vector{Any})::Job
    catalog = workspace.catalog
    runnable(catalog, c) || return NO_JOB
    job = try
        build_job(workspace, c)
    catch
        fail_computation!(workspace, c, current_exceptions(), reports; saved=false)
        settle!(workspace, c, true)
        return NO_JOB
    end
    job === NO_JOB && return NO_JOB
    catalog.running[c] = true
    workspace.running += 1
    return job
end

"""
    apply_done!(workspace, worker, done, reports)

Apply the end of a job: the computation becomes current with the revision of its result, its values
take their places in the pipeline, and its results go to the stores; or it fails. A computation
that became stale while the job ran keeps the result, and runs once more: its readers wait until
then.
"""
function apply_done!(workspace::Workspace, worker::Worker, done::Done, reports::Vector{Any})::Nothing
    catalog, job = workspace.catalog, done.job
    c = job.computation
    ## The values of the job, which leave the queue in any case.
    outs = empty!(worker.popped_outs)
    for _ in 1:done.outputs - (done.more === nothing ? 0 : length(done.more))
        push!(outs, first(something(trypop!(worker.outs, NO_OUT))))
    end
    done.more === nothing || append!(outs, done.more)
    workspace.running -= 1
    workspace.completed += 1
    done.ending == REMADE && return nothing
    counters = workspace.timeline.counters
    job.kind == READ ? (@atomic :monotonic counters.reads += 1) :
        job.kind in (PROCESS, GROUP, MEMBER) && (@atomic :monotonic counters.processes += 1)
    done.execution === nothing || @atomic :monotonic counters.job max round(UInt64, done.execution.duration * 1e9)
    catalog.running[c] = false
    again = catalog.again[c]
    catalog.again[c] = false
    ## The data that the job gave leaves the cache in this pass when nothing takes it.
    push!(catalog.turned, c)
    push!(catalog.released, c)
    ## The values of a job that failed, or whose computation left, belong to no computation.
    if (failed(done) || catalog.state[c] == REMOVED) && job.kind != DESCRIBE && !done.same
        foreach(outs) do out
            workspace.stores[typeof(out.value)] === workspace.stores.cache &&
                delete!(workspace.stores.cache, typeof(out.value), value_revision(out.id, job.revision))
        end
    end
    if catalog.state[c] == REMOVED
        recycle_computation!(workspace, c)
        return nothing
    end
    ## Neither its store nor its source gave the source item of a read: the read stays stale until
    ## the source reports the source item again, and a request for it fails meanwhile. A report that
    ## came while the read ran put the source item in its store, so the read runs once more.
    if done.ending == SOURCE_ITEM_LOST
        if again
            run_again!(workspace, c)
        else
            catalog.lost[c] = done.lost
            settle!(workspace, c, false)
            ## Its values may still wait to be described again, so the next pass that decides it has
            ## to compare its revisions (see `reuse_if_unchanged!`).
            catalog.changed[c] = true
        end
        return nothing
    end
    delete!(catalog.lost, c)
    if done.execution !== nothing
        catalog.execution[c] = done.execution
        t = catalog.tally[c]
        t == 0 || (found = catalog.type_counts[t]; found.seconds += done.execution.duration; found.jobs += 1)
        counted = Nothing
        done.ending == GAVE_RESULT && for T in (job.kind == EVALUATE ? (typeof(done.result),) : (typeof(out.value) for out in outs))
            T === counted && continue
            seconds, jobs = get(workspace.computed, T, (0.0, 0))
            workspace.computed[T] = (seconds + done.execution.duration, jobs + 1)
            counted = T
        end
    end
    ## The computation takes the revision of the job only now: one whose job did not end before the
    ## workspace closed keeps the revision of its last result.
    catalog.revision[c] = job.revision
    if failed(done)
        fail_computation!(workspace, c, something(done.errors), reports; saved=done.ending != STORE_REFUSED)
    elseif catalog.kind[c] == ASSIGNED && !(length(outs) == 1 && only(outs).id == catalog.ids[catalog.target[c]])
        ## A computation assigned to an item gives that item alone.
        fail_computation!(workspace, c, try
            error("it gives no item with the id \"$(catalog.ids[catalog.target[c]])\" alone")
        catch
            current_exceptions()
        end, reports)
    elseif job.kind == EVALUATE
        set_evaluate_result!(workspace, c, done.result, done.same)
    else
        job.kind == DESCRIBE || (catalog.result_type[c] = done.result)
        set_outputs!(workspace, c, outs; same=job.kind == DESCRIBE || done.same)
    end
    ## A source item that was read leaves the cache when its source has a method that gives it
    ## again: only another run of the read needs it. Any other source item stays.
    reported = job.kind == READ ? job.arguments[3] : nothing
    if reported isa Reported && workspace.stores[reported.type] === workspace.stores.cache &&
            any(opened -> opened.source === reported.source && opened.gives_again, workspace.sources)
        forget!(workspace, reported.type, reported.at)
    end
    change = failed(done) || !(job.kind == DESCRIBE || done.same)
    if again
        ## The next run may find that nothing changed since this job, so the readers learn now that
        ## the result changed. They still wait for that run.
        change && foreach(e -> mark_stale!(workspace, catalog.edge_reader[e]), collect(reader_edges(catalog, c)))
        run_again!(workspace, c)
    else
        settle!(workspace, c, change)
    end
    ## The worker keeps no value of its last job.
    empty!(outs)
    return nothing
end

# The computation `c`, whose job ended, became stale while the job ran: it runs once more.
function run_again!(workspace::Workspace, c::ComputationKey)::Nothing
    catalog = workspace.catalog
    set_state!(workspace, c, STALE)
    refresh_priority!(catalog, c)
    catalog.changed[c] = true
    catalog.waiting[c] == 0 && push!(catalog.ready, c)
    return nothing
end

"""
    fail_computation!(workspace, c, errors, reports; saved=true, from=0)

Fail the computation `c` with `errors`, as `current_exceptions()` gives them, or with the failure of
its input `from`. Its message says which call failed (see [`failed_call`](@ref)), then gives the
error with its stack trace. It goes to the errors of the workspace, which the status panel of the
browser shows next to its value, and to `reports`, which the bookkeeper logs. A computation that
fails gives no values. With `saved`, the failure stays until the revision of `c` changes, also in the next
session; else the next session runs `c` again.
"""
function fail_computation!(workspace::Workspace, c::ComputationKey, errors, reports::Vector{Any}; saved::Bool=true, from::ComputationKey=NO_COMPUTATION)::Nothing
    catalog = workspace.catalog
    kind = catalog.kind[c]
    message = if from != NO_COMPUTATION
        ## The computation shows the error of the input that failed.
        last(catalog.errors[from])
    else
        push!(reports, (failed_call(workspace, c), errors))
        failed_call(workspace, c) * "\n" * DataBrowserAPI.error_summary(errors)
    end
    catalog.errors = Base.PersistentDict(catalog.errors, c => subject(workspace, c) => message)
    push!(catalog.written.notes, c)
    set_state!(workspace, c, ERRORED)
    catalog.result[c] = 0
    ## A failure that the next session must not take keeps no revision.
    saved && from == NO_COMPUTATION || (catalog.revision[c] = 0)
    if kind == EVALUATE
        catalog.first_value[c] == NO_ITEM || free_value!(workspace, catalog.first_value[c])
        catalog.first_value[c], catalog.outputs[c] = NO_ITEM, -1
    else
        clear_outputs!(workspace, c)
    end
    return nothing
end

# The computation `c` given to `evaluate` is current, with `result`, `isequal` to its last result
# when `same`. The result is its one value.
function set_evaluate_result!(workspace::Workspace, c::ComputationKey, result, same::Bool)::Nothing
    catalog = workspace.catalog
    haskey(catalog.errors, c) && (catalog.errors = Base.delete(catalog.errors, c); push!(catalog.written.notes, c))
    set_state!(workspace, c, COMPUTED)
    same && return nothing
    catalog.result[c], catalog.result_type[c] = catalog.revision[c], typeof(result)
    v = catalog.first_value[c]
    v == NO_ITEM && (v = catalog.first_value[c] = alloc_value!(workspace, c, NO_ID); catalog.outputs[c] = 1)
    ## The worker wrote the result to its store, except for `view` and `pick`.
    set_value_revision!(workspace, v, catalog.revision[c])
    catalog.value_type[v] = typeof(result)
    return nothing
end

"""
    recycle_computation!(workspace, c)

Recycle the computation `c`, whose job ended or which has none: its key goes to a later
computation.
"""
function recycle_computation!(workspace::Workspace, c::ComputationKey)::Nothing
    catalog = workspace.catalog
    catalog.running[c] && return nothing
    for column in (catalog.kind, catalog.target, catalog.input, catalog.argument, catalog.group, catalog.group_value, catalog.depth, catalog.origin, catalog.height,
            catalog.priority, catalog.want, catalog.request, catalog.revision, catalog.result, catalog.result_type,
            catalog.described, catalog.first_value, catalog.outputs, catalog.first_call, catalog.next_call, catalog.execution)
        column[c] = column.default
    end
    haskey(catalog.errors, c) && (catalog.errors = Base.delete(catalog.errors, c); push!(catalog.written.notes, c))
    ## The source item that the computation lost is not the one of the next computation that takes the key.
    delete!(catalog.lost, c)
    push!(catalog.free_computations, c)
    return nothing
end

"""
    alloc_computation!(workspace, kind, x, argument=NO_ITEM) -> ComputationKey

A new computation of `kind`, which takes a version of the item with the id key `x`, the value with
the key `argument`, or reads the source item `x`: missing, with no priority.
"""
function alloc_computation!(workspace::Workspace, kind::UInt8, x::IdKey, argument::ItemKey=NO_ITEM)::ComputationKey
    catalog = workspace.catalog
    c = isempty(catalog.free_computations) ? ComputationKey(catalog.computations += Int32(1)) : pop!(catalog.free_computations)
    catalog.kind[c] = kind
    catalog.target[c] = x
    catalog.argument[c] = argument
    catalog.state[c] = REMOVED
    set_state!(workspace, c, MISSING)
    catalog.changes[c] += UInt32(1)
    catalog.changed[c] = true
    return c
end

"""
    delete_computation!(workspace, c)

Remove the computation `c` from the workspace. When its job runs, its key stays taken until the job
ends, and the job's result is dropped.
"""
function delete_computation!(workspace::Workspace, c::ComputationKey)::Nothing
    catalog = workspace.catalog
    delete!(catalog.queue, c)
    catalog.changes[c] += UInt32(1)
    while catalog.first_input[c] != NO_EDGE
        remove_edge!(catalog, catalog.first_input[c])
    end
    ## The computations that waited for it wait no more.
    while catalog.first_reader[c] != NO_EDGE
        e = catalog.first_reader[c]
        ## A group process that still takes a version from `c` takes none from it now.
        members_state = get(catalog.group_members, catalog.edge_reader[e], nothing)
        if members_state !== nothing
            for (x, t) in members_state.versions
                t.edge == e || continue
                members_state.versions[x] = (edge=NO_EDGE, term=t.term, paths=t.paths)
                push!(catalog.written.taken, (catalog.edge_reader[e], x))
            end
        end
        remove_edge!(catalog, e)
    end
    if haskey(catalog.computation, c)
        delete!(catalog.evaluated, catalog.computation[c])
        delete!(catalog.computation, c)
        push!(catalog.written.notes, c)
        catalog.kind[c] == ASSIGNED && (@atomic catalog.assigned = Base.delete(catalog.assigned, catalog.ids[catalog.target[c]]))
    end
    set_state!(workspace, c, REMOVED)
    recycle_computation!(workspace, c)
    return nothing
end
