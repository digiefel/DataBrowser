# The *timeline* of a workspace: what its engine did in each second, such as the reads that ended,
# the time of the garbage collector and the length of the queues. A client draws it, as the status
# window of DataBrowserLive does, and people and agents read it in a file to find out why a scan
# slows down or pauses.
#
# The bookkeeper, the workers and the task that writes to the stores add to the `Counters` of the
# workspace as they work, in place: an atomic addition, or an atomic maximum for the longest pass or
# job and for the longest queues. Once a second, the task `record!` reads the counters and Julia's
# own counters of the garbage collector and of the compiler, and adds one `Window` to the timeline:
# in memory, where the address `timeline` gives the last `WINDOWS` of them, and as one line of the
# file `timeline.tsv` next to the catalog, which each opening of the workspace starts again.

# The seconds of a window, and the windows that the workspace keeps in memory: the last 10 minutes.
const WINDOW_SECONDS = 1.0
const WINDOWS = 600
# How often `record!` looks at the time: its lateness shows that its thread was held up.
const TICK_SECONDS = 0.1

"""
What the engine adds to as it works. The counts and the times grow; the longest times and the
longest queues hold their maximum since the last window, and `record!` takes them back to 0.
"""
mutable struct Counters
    ## The jobs of `read`, and of `process` on a value, a group or a member, that ended.
    @atomic reads::Int
    @atomic processes::Int
    ## The nanoseconds of the passes of the bookkeeper that did something, and the longest pass.
    @atomic bookkeeper::UInt64
    @atomic pass::UInt64
    ## The longest job that ended, in nanoseconds.
    @atomic job::UInt64
    ## The longest time between two publishes of the items while work remained, in nanoseconds.
    @atomic gap::UInt64
    ## The nanoseconds of the writes to the stores, and the results written.
    @atomic store::UInt64
    @atomic written::Int
    ## The passes that gave the workers no job other than the viewed ones, because too many
    ## results waited for their stores (see `UNWRITTEN`).
    @atomic held::Int
    ## The longest queues: computations ready to run, jobs given to the workers and not given back,
    ## and results that wait for their stores.
    @atomic queued::Int
    @atomic given::Int
    @atomic unwritten::Int
end
Counters() = Counters(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)

"""
One window of the timeline. `time` is the end of the window, in seconds since the workspace opened.
`reads` and `processes` count the jobs that ended. Times are in seconds: `bookkeeper` is the time of
the passes of the bookkeeper that did something, `pass` the longest of them, `workers` the number of
workers that ran a job, on average, `job` the longest job that ended, `gap` the longest time between
two publishes of the items while work remained, and `store` the time of the writes to the stores.
`gc` is the time of the garbage collector in `collections` collections, of which `full` were full;
`safepoint` is the time that the threads took to stop for it. `compile` is the time of the
compiler, and `late` how late the task that records the timeline woke up, at most. `queued`,
`given` and `unwritten` are the longest queues (see [`Counters`](@ref)), `held` the passes that held
back the jobs, `written` the results written, and `allocated` and `heap` megabytes.
"""
struct Window
    time::Float64
    reads::Int
    processes::Int
    bookkeeper::Float64
    pass::Float64
    workers::Float64
    job::Float64
    gap::Float64
    store::Float64
    written::Int
    held::Int
    queued::Int
    given::Int
    unwritten::Int
    gc::Float64
    collections::Int
    full::Int
    safepoint::Float64
    compile::Float64
    late::Float64
    allocated::Float64
    heap::Float64
end

"""
The timeline of a workspace: its counters, and its last windows, under `lock`. `count` is the
number of windows since the workspace opened, and `file` the file that holds them all. `wake`
wakes `record!` before its time, when the workspace stops.
"""
mutable struct Timeline
    const counters::Counters
    const windows::Vector{Window}
    count::Int
    const lock::ReentrantLock
    const file::String
    const wake::Base.Event
end
Timeline(file::AbstractString) = Timeline(Counters(), Window[], 0, ReentrantLock(), String(file), Base.Event(true))

"""The last `WINDOWS` windows of the timeline, oldest first."""
function windows(timeline::Timeline)::Vector{Window}
    @lock timeline.lock begin
        at = timeline.count % WINDOWS
        return length(timeline.windows) < WINDOWS ? copy(timeline.windows) : [timeline.windows[at+1:end]; timeline.windows[1:at]]
    end
end

"""
    record!(timeline, workspace)

Add a window to the timeline of `workspace` each second, in memory and in its file, and a last one
when the workspace stops. Each new window gives the address `timeline` a new revision.
"""
function record!(timeline::Timeline, workspace)::Nothing
    counters, token = timeline.counters, get_token(workspace.cancel_source)
    mkpath(dirname(timeline.file))
    io = open(timeline.file, "w")
    println(io, join(fieldnames(Window), '\t'))
    flush(io)
    Base.cumulative_compile_timing(true)
    try
        opened = start = time_ns()
        gc, compile, allocated = Base.gc_num(), sum(Base.cumulative_compile_time_ns()), Base.gc_bytes()
        reads, processes, bookkeeper, store, written, held = 0, 0, UInt64(0), UInt64(0), 0, 0
        busy = sum(worker -> worker_busy(worker, start), workspace.workers; init=UInt64(0))
        late = 0.0
        while true
            ## The last window, shorter, ends when the workspace stops.
            stopping = is_cancellation_requested(token)
            planned = time_ns() + round(UInt64, TICK_SECONDS * 1e9)
            if !stopping
                timer = Timer(_ -> notify(timeline.wake), TICK_SECONDS)
                wait(timeline.wake)
                close(timer)
            end
            now = time_ns()
            stopping || (late = max(late, (Int(now) - Int(planned)) / 1e9))
            stopping || now - start >= WINDOW_SECONDS * 1e9 || continue
            seconds = (now - start) / 1e9
            ## Each count is read once, and the next window counts from it.
            new_gc, new_compile, new_allocated = Base.gc_num(), sum(Base.cumulative_compile_time_ns()), Base.gc_bytes()
            new_reads, new_processes = (@atomic counters.reads), (@atomic counters.processes)
            new_bookkeeper, new_store = (@atomic counters.bookkeeper), (@atomic counters.store)
            new_written, new_held = (@atomic counters.written), (@atomic counters.held)
            new_busy = sum(worker -> worker_busy(worker, now), workspace.workers; init=UInt64(0))
            window = Window((now - opened) / 1e9,
                new_reads - reads, new_processes - processes,
                (new_bookkeeper - bookkeeper) / 1e9, (@atomicswap counters.pass = 0) / 1e9,
                max(0, Int(new_busy) - Int(busy)) / 1e9 / max(seconds, 1e-3), (@atomicswap counters.job = 0) / 1e9,
                (@atomicswap counters.gap = 0) / 1e9, (new_store - store) / 1e9,
                new_written - written, new_held - held,
                (@atomicswap counters.queued = 0), (@atomicswap counters.given = 0), (@atomicswap counters.unwritten = 0),
                (new_gc.total_time - gc.total_time) / 1e9, new_gc.pause - gc.pause, new_gc.full_sweep - gc.full_sweep,
                (new_gc.total_time_to_safepoint - gc.total_time_to_safepoint) / 1e9,
                (new_compile - compile) / 1e9, late, (new_allocated - allocated) / 2^20, Base.gc_live_bytes() / 2^20)
            start, late, gc, compile, allocated = now, 0.0, new_gc, new_compile, new_allocated
            reads, processes, bookkeeper, store, written, held, busy =
                new_reads, new_processes, new_bookkeeper, new_store, new_written, new_held, new_busy
            @lock timeline.lock begin
                length(timeline.windows) < WINDOWS ? push!(timeline.windows, window) :
                    (timeline.windows[timeline.count % WINDOWS + 1] = window)
                timeline.count += 1
            end
            println(io, join((x isa Float64 ? @sprintf("%.4g", x) : string(x) for x in (getfield(window, i) for i in 1:fieldcount(Window))), '\t'))
            flush(io)
            views = workspace.views
            @lock views.lock views.revisions["timeline"] = get(views.revisions, "timeline", 0) + 1
            notify(views.event)
            stopping && break
        end
    finally
        Base.cumulative_compile_timing(false)
        close(io)
    end
    return nothing
end

# The nanoseconds that `worker` ran jobs until `now`, with the part of its current job.
function worker_busy(worker, now::UInt64)::UInt64
    started = @atomic worker.started
    return (@atomic worker.busy) + (started != 0 && now > started ? now - started : UInt64(0))
end
