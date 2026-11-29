"""
Open a workspace of `project` on `source`: it reads the source items that the source reports, and
follows their changes, until it closes.
With `cache=false`, keep the cache in memory and discard it on close; the project cache file is untouched.

Close the workspace with [`close_workspace!`](@ref). A workspace that is still open when Julia exits
is closed then.

The workspace saves what it computed in its catalog, `catalog.lmdb` in the folder of the active
Julia environment, as it computes, and the next opening of the project on the same source reuses it.
So a session that ends in any way, even when Julia is killed, loses only the work of its last
fraction of a second.

Saved edits to code tracked by Revise, including files loaded with `Revise.includet`, are loaded
automatically while the workspace is open. The workspace then reads the affected source items
again, in the background. It processes the affected items again when a window shows them, a
script reads them, or the project makes them [`eager`](@ref), and computes a computation given to
`evaluate` again at its next call.
"""
function open_workspace(
    project::AbstractProject,
    source::AbstractDataSource;
    rebuild::Bool=false,
    cache::Bool=true,
)::Workspace
    ## The first opening logs a line, so that a script run from a shell shows that it goes on.
    @info "Opening workspace" maxlog=1
    opened_source = open_source(source)
    workspace = try
        Workspace(project, opened_source; rebuild, cache)
    catch
        close_source!(opened_source)
        rethrow()
    end
    try
        start!(workspace)
        ## A workspace that is still open when Julia exits is closed, so the cache keeps its results.
        open_at_exit = WeakRef(workspace)
        atexit(() -> open_at_exit.value === nothing || close_workspace!(open_at_exit.value))
        return workspace
    catch
        close_workspace!(workspace)
        rethrow()
    end
end

"""
Rebuild `workspace` in place. The project cannot change. Omitted `source` and `cache` stay as they
are. Omitted `source` is a `copy` of the current source so the
closed source's watchers are not reused. `rebuild=true` empties the cache
first; it is not a stored setting. The selection, the tags and the order set by `sort!` stay.

A failed rebuild leaves the workspace closed. Changes to project code do not need a rebuild: an open
workspace notices them (see [`check_code!`](@ref)).
"""
function modify_workspace!(
    workspace::Workspace;
    source::Union{Nothing,AbstractDataSource}=nothing,
    rebuild::Bool=false,
    cache::Union{Nothing,Bool}=nothing,
)::Nothing
    lock(workspace.lifecycle_lock) do
        workspace.closed && error("Cannot modify a closed workspace")
        opened_source = open_source(source === nothing ? copy(workspace.source) : source)
        stop!(workspace)
        try
            fresh = Workspace(workspace.project, opened_source; rebuild,
                cache=something(cache, workspace.disk_cache))
            ## What a browser keeps of the workspace stays: its lock, its shared state, its views, its
            ## generation. The table `items` comes last, with its catalog: a frame that finds it open
            ## reads the other fields of the rebuilt workspace.
            for (n, field) in enumerate(fieldnames(Workspace))
                field in (:lifecycle_lock, :shared, :shared_lock, :views, :generation, :status, :work, :items) && continue
                Base.isfieldatomic(Workspace, n) ? setfield!(workspace, field, getfield(fresh, field), :sequentially_consistent) :
                    setfield!(workspace, field, getfield(fresh, field))
            end
            workspace.items = fresh.items
            @atomic workspace.status = -1 => WorkspaceStatus()
            @atomic workspace.work = (0, 0, 0)
            changed!(workspace)
            start!(workspace)
        catch
            workspace.closed = true
            try
                stop!(workspace)
            catch
            end
            rethrow()
        end
    end
    return nothing
end

"""
Empty the cache and read the source again: every source item is read again, and each metadata name
takes the type of its first new value. The selection, the tags and the order set by `sort!` stay.
"""
function rebuild_cache!(workspace::Workspace)::Nothing
    workspace.closed && error("The cache can be rebuilt only while the workspace is open")
    ## The same source, so that a source without `copy` can rebuild too.
    return modify_workspace!(workspace; source=workspace.source, rebuild=true)
end

"""
Cancel all work owned by a workspace and wait for it to stop.
"""
function close_workspace!(workspace::Workspace)::Nothing
    lock(workspace.lifecycle_lock) do
        workspace.closed && return nothing
        workspace.closed = true
        stop!(workspace)
        return nothing
    end
end

# Start the tasks that keep the answers of `select`, that write the items to `catalog.duckdb`, that
# call the subscribers of the views and that write the views to their file, the bookkeeper and the workers, the task that records the timeline,
# and the watchers of the source and of the code.
#
# The workers run the code of the project on the default threads, and a job does not stop for
# another task. So the tasks that a client waits for, `tell!` and the bookkeeper, run on the
# interactive thread, where no job runs: with one default thread, a client still gets its revisions
# while a job runs. Without an interactive thread, as with `--threads=4,0`, Julia runs them on the
# default threads.
function start!(workspace::Workspace)::Nothing
    track_task!(workspace, Threads.@spawn answer!(workspace.items, workspace))
    track_task!(workspace, Threads.@spawn write_items!(workspace.items, workspace))
    @atomic workspace.views.closed = false
    track_task!(workspace, Threads.@spawn :interactive tell!(workspace.views, workspace))
    track_task!(workspace, Threads.@spawn save!(workspace.views, workspace))
    start_workers!(workspace)
    track_task!(workspace, Threads.@spawn :interactive record!(workspace.timeline, workspace))
    track_task!(workspace, Threads.@spawn watch!(workspace))
    track_task!(workspace, watch_code(workspace))
    return nothing
end

# Stop all work, write the views to their file, save both files of the catalog, and close the stores and the
# source. Kept results stay in their stores for the next opening, and their earlier versions go. A
# task that failed shows its error, and the workspace still closes.
# TODO: values of items removed while the workspace was closed stay in the stores.
function stop!(workspace::Workspace)::Nothing
    cancel(workspace.cancel_source)
    notify(workspace.timeline.wake)
    close(workspace.items)
    @atomic workspace.views.closed = true
    notify(workspace.views.event)
    notify(workspace.views.changed)
    for task in lock(copy, workspace.background_tasks)
        try
            wait(task)
        catch error
            @error "A task of the workspace failed" exception=(error, catch_backtrace())
        end
    end
    lock(empty!, workspace.background_tasks)
    save(workspace.views, workspace)
    stop_workers!(workspace)
    ## The items and the tags that changed since the task `write_items!` stopped reach their tables
    ## too. Both files of the catalog then save the same stamp, unless writing failed.
    items, engine = workspace.items, workspace.engine
    stamp = workspace.catalog === nothing ? UInt64(0) : rand(UInt64(1):typemax(UInt64))
    try
        write_items!(items, Version(engine, engine.errors, WorkspaceCounts(), (@atomic items.version).generation),
            union!(items.unwritten, workspace.changed))
        edit!(fetch(items.table), (@atomic workspace.shared).tags.assignments)
    catch error
        @error "The workspace could not write $QUERY_FILENAME" exception=(error, catch_backtrace())
        stamp = UInt64(0)
    end
    close(fetch(items.table), stamp)
    try
        if workspace.cache.persistent
            close_catalog!(workspace, stamp)
            ## TODO(catalog): the catalog plan replaces this pass over every value with the notes
            ## of the values that each store must forget (see docs/plans/catalog.md).
            ## The stores delete the earlier versions of the values, which a session that saved no
            ## catalog leaves behind. A workspace without a catalog file leaves the stores as they
            ## are, for the catalog of the project.
            engine, live = workspace.engine, Dict{Type,Set{UInt64}}()
            for v in eachindex(engine.value_revision)
                engine.value_revision[v] == 0 || push!(get!(Set{UInt64}, live, engine.value_type[v]), engine.value_revision[v])
            end
            foreach(place -> place === nothing || DataBrowserCache.prune!(place, live), unique(values(workspace.stores.by_type)))
        end
        close(workspace.stores)
    finally
        close_source!(workspace.source)
    end
    return nothing
end

"""
    select!(workspace, ids)

Make the values with the public `ids` the workspace's selection. A browser open on the workspace
follows it, and reveals the values. An empty list clears the selection. [`selection`](@ref) reads
it.
"""
function select!(workspace::Workspace, ids::AbstractVector{<:AbstractString})::Nothing
    unknown = filter(x -> !haskey(workspace, x), ids)
    isempty(unknown) || error("The workspace has no item with the id(s) ", join(unknown, ", "))
    share!(_ -> (; selection=collect(String, ids)), workspace)
    return nothing
end

"""
    share!(change, workspace)

Internal. Replace the [`Shared`](@ref) state of `workspace` with the current one merged with
`change(shared)`, a named tuple of the parts that change, at the next generation, and wake
[`answer!`](@ref) and [`tell!`](@ref). Writers take `workspace.shared_lock`, one at a time, and `change` runs under it,
so that `tag!` writes `tags.txt` in the order of the changes. A browser restores its saved selection
this way.
"""
function share!(change::Function, workspace::Workspace)::Nothing
    @lock workspace.shared_lock begin
        shared = @atomic workspace.shared
        @atomic workspace.shared =
            merge(shared, change(shared), (; generation=Threads.atomic_add!(workspace.generation, 1) + 1))
    end
    notify(workspace.items.asking)
    ## `write_items!` copies the tags, and `query_items` waits for it.
    @lock workspace.items.lock notify(workspace.items.published)
    notify(workspace.views.event)
    return nothing
end

"""Keep a background task alive until workspace shutdown. Any thread may call it."""
function track_task!(workspace::Workspace, task::Task)::Task
    lock(workspace.background_tasks) do tasks
        filter!(!istaskdone, tasks)
        push!(tasks, task)
    end
    return task
end

"""
Block until the source reported every source item, the workspace has no queued or running work,
and the latest version of the table `items` shows it, and return the workspace. When `timeout` seconds
pass while work remains, throw an error. Cache writes still flushing do not delay it: reads overlay
the write buffer, and closing the workspace drains it.
"""
function wait_workspace_idle!(workspace::Workspace; timeout::Real=60)::Workspace
    deadline = time() + Float64(timeout)
    items = workspace.items
    ## The call waits for a pass of the bookkeeper that ends after it and finds no work left.
    idle = @lock items.lock begin
        timer = Timer(_ -> @lock(items.lock, notify(items.published)), max(deadline - time(), 0))
        try
            asked = items.passes
            wake_bookkeeper!(workspace)
            while items.idle <= asked && !items.closed && time() < deadline
                wait(items.published)
            end
            items.idle > asked || items.closed
        finally
            close(timer)
        end
    end
    completed, total, running = work_counts(workspace)
    idle || error("The workspace still works after the timeout of $timeout seconds: $completed of $total jobs done, $running running")
    return workspace
end

"""
    watch!(workspace)

Internal. The task that takes the source items of the workspace from [`watch_source`](@ref): the
bookkeeper applies each batch with [`apply!`](@ref), the batches found when the workspace opens and
those that come later alike. A failure of the source shows in the status of the workspace.
"""
function watch!(workspace::Workspace)::Nothing
    token = get_token(workspace.cancel_source)
    report(f) = is_cancellation_requested(token) || onbookkeeper(() -> (f(); changed!(workspace)), workspace)
    try
        watch_source(workspace.source, changes -> report(() -> changes isa SourceError ?
            (workspace.source_error = changes.message) : apply!(workspace, changes)); cancel_token=token)
    catch error
        error isa OperationCanceledException && return nothing
        @error "The source failed" source=id(workspace.source) exception=(error, catch_backtrace())
        report(() -> workspace.source_error = sprint(showerror, error))
    end
    ## A source that stops reports nothing more: the workspace has every source item it gets.
    report(() -> workspace.listed = true)
    return nothing
end

## The number of times that a workspace of this process loaded saved edits of code. After each
## load, every open workspace checks its code at once.
const CODE_LOADS = Threads.Atomic{Int}(0)

"""
    CODE_CHANGED

A condition that each workspace notifies when a method was defined since it last looked, after it
loaded the saved edits of code and checked its own code (see [`watch_code`](@ref)). A task that
follows code outside the computations of a workspace, such as the plot of a plot view, waits for it:

```julia
@lock CODE_CHANGED wait(CODE_CHANGED)
```
"""
const CODE_CHANGED = Threads.Condition()

"""
Load the edits of code that the user saves, and check the project's code for changes, until the
workspace stops: see [`check_code!`](@ref). The task looks for saved files 50 times a second. It
checks the code at once after a load, and twice a second otherwise, for code that changes without
a save, such as a method defined in the REPL.
"""
function watch_code(workspace::Workspace)::Task
    token = get_token(workspace.cancel_source)
    ## One timer for every look: an idle workspace then allocates nothing between two checks.
    ticks = Timer(0; interval=0.02)
    return Threads.@spawn try
        loads, checked, world = -1, -Inf, Base.get_world_counter()
        while !is_cancellation_requested(token)
            try
                ## Revise's file watchers add each saved file to this queue. The task reads the
                ## queue because `Revise.revision_event` wakes only one of the tasks that wait for
                ## it, and other tools wait for it too.
                if !isempty(Revise.revision_queue)
                    before = Base.get_world_counter()
                    ## Load the edits even when the REPL is idle. Revise serializes concurrent
                    ## callers, including other workspaces and the REPL. A file saved in several
                    ## steps is loaded at each step, so a call that needs a method of the missing
                    ## part fails until the last step.
                    Base.invokelatest(Revise.revise)
                    ## A load that defines nothing keeps the world counter.
                    before == Base.get_world_counter() || Threads.atomic_add!(CODE_LOADS, 1)
                end
                if CODE_LOADS[] != loads || time() - checked >= 0.5
                    loads, checked = CODE_LOADS[], time()
                    ## The latest world, so the check sees methods defined after the workspace opened.
                    Base.invokelatest(check_code!, workspace)
                    ## A method was defined since the last look.
                    if world != Base.get_world_counter()
                        world = Base.get_world_counter()
                        @lock CODE_CHANGED notify(CODE_CHANGED)
                    end
                end
            catch error
                @error "Could not check the project code for changes" exception=(error, catch_backtrace()) maxlog=1
            end
            wait(ticks)
        end
    finally
        close(ticks)
    end
end

"""
    generation(workspace) -> Int

A number that increases whenever the workspace publishes a change: new items, results, errors,
source items reported, or jobs that start and end. Compare it with a value read earlier to tell whether anything
changed.
"""
generation(workspace::Workspace)::Int = workspace.generation[]

"""
    changed!(workspace)

Record that the workspace changed, for `generation` and `workspace_status`, and wake the
bookkeeper, which publishes the change, and the task that tells the subscribers of `status`.
"""
function changed!(workspace::Workspace)::Nothing
    Base.Threads.atomic_add!(workspace.generation, 1)
    wake_bookkeeper!(workspace)
    notify(workspace.views.event)
    return nothing
end
