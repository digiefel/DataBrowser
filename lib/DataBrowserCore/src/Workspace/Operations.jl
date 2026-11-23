"""
Start cache loading and source scanning for one new workspace.
With `cache=false`, keep the cache in memory and discard it on close; the project cache file is untouched.

Close the workspace with [`close_workspace!`](@ref). A workspace that is still open when Julia exits
is closed then.

Saved edits to code tracked by Revise, including files loaded with `Revise.includet`, are loaded
automatically while the workspace is open. The workspace then reads the affected source items
again, in the background. It processes the affected items again when a window shows them or a
script reads them, or in the background with `background_processing=true`, and computes a
computation given to `evaluate` again at its next call.
"""
function open_workspace(
    project::AbstractProject,
    source::AbstractDataSource;
    rebuild::Bool=false,
    cache::Bool=true,
    background_processing::Bool=false,
)::Workspace
    ## The first opening logs a line, so that a script run from a shell shows that it goes on.
    @info "Opening workspace" maxlog=1
    opened_source = open_source(source)
    workspace = try
        Workspace(project, opened_source; rebuild, cache, background_processing)
    catch
        close_source!(opened_source)
        rethrow()
    end
    try
        start!(workspace; rebuild)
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
Rebuild `workspace` in place. The project cannot change. Omitted `source`, `cache` and
`background_processing` stay as they are. Omitted `source` is a `copy` of the current source so the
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
    background_processing::Union{Nothing,Bool}=nothing,
)::Nothing
    lock(workspace.lifecycle_lock) do
        workspace.closed && error("Cannot modify a closed workspace")
        opened_source = open_source(source === nothing ? copy(workspace.source) : source)
        stop!(workspace)
        try
            fresh = Workspace(workspace.project, opened_source; rebuild,
                cache=something(cache, workspace.disk_cache),
                background_processing=something(background_processing, workspace.background_processing))
            ## What a browser keeps of the workspace stays: its lock, its shared state, its views, its
            ## generation. The table `items` comes last, with its catalog: a frame that finds it open
            ## reads the other fields of the rebuilt workspace.
            for field in fieldnames(typeof(workspace))
                field in (:lifecycle_lock, :shared, :shared_lock, :views, :generation, :status, :work, :sleeping, :items) ||
                    setfield!(workspace, field, getfield(fresh, field))
            end
            workspace.items = fresh.items
            workspace.calls.workspace = workspace
            @atomic workspace.status = -1 => WorkspaceStatus()
            @atomic workspace.work = (0, 0, 0)
            changed!(workspace)
            start!(workspace; rebuild)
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
Empty the cache and scan the source again: every source item is read again, and each metadata name
takes the type of its first new value. The selection, the tags and the order set by `sort!` stay.
"""
function rebuild_cache!(workspace::Workspace)::Nothing
    can_rebuild_cache(workspace) || error("The cache can be rebuilt only while the workspace is open and no scan runs")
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

# Start the tasks that keep the table `items` and the answers of `select`, that call the
# subscribers of the views and that write the views to their file, the bookkeeper and the workers,
# the scan, and the watchers of the source and of the code.
#
# The workers run the code of the project on the default threads, and a job does not stop for
# another task. So the tasks that a client waits for, `keep!`, `tell!` and the bookkeeper, run on
# the interactive thread, where no job runs: with one default thread, a client still gets its
# revisions while a job runs. Without an interactive thread, as with `--threads=4,0`, Julia runs
# them on the default threads.
function start!(workspace::Workspace; rebuild::Bool)::Nothing
    track_task!(workspace, Threads.@spawn :interactive keep!(workspace.items, workspace))
    track_task!(workspace, Threads.@spawn answer!(workspace.items, workspace))
    @atomic workspace.views.closed = false
    track_task!(workspace, Threads.@spawn :interactive tell!(workspace.views, workspace))
    track_task!(workspace, Threads.@spawn save!(workspace.views, workspace))
    start_workers!(workspace)
    scan_source!(workspace; rebuild)
    watch_source(workspace.source, event -> publish_source_event!(workspace, event);
        cancel_token=get_token(workspace.cancel_source))
    track_task!(workspace, watch_code(workspace))
    return nothing
end

# Stop all work, write the views to their file, and close the stores, the cache and the source.
# Kept results stay in their stores for the next opening.
# TODO: values of items removed while the workspace was closed stay in the stores.
function stop!(workspace::Workspace)::Nothing
    cancel(workspace.cancel_source)
    cancel_scan!(workspace)
    close(workspace.items)
    @atomic workspace.views.closed = true
    notify(workspace.views.event)
    notify(workspace.views.changed)
    foreach(task -> istaskdone(task) || wait(task), lock(copy, workspace.background_tasks))
    lock(empty!, workspace.background_tasks)
    save(workspace.views, workspace)
    stop_workers!(workspace)
    try
        stores = @lock workspace.stores_lock unique(values(workspace.stores))
        foreach(store -> store === nothing || close(store), stores)
        close_cache_db!(workspace.cache.db)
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
    notify(workspace.views.event)
    return nothing
end

source_scan_running(workspace::Workspace)::Bool =
    workspace.scan.state in (:discovering, :canceling)

"""
    can_rebuild_cache(workspace) -> Bool

Whether `rebuild_cache!` may be requested now: the workspace is open, and no source scan runs.
"""
can_rebuild_cache(workspace::Workspace)::Bool =
    !workspace.closed && !source_scan_running(workspace)

cache_work_running(workspace::Workspace)::Bool =
    workspace.cache_state in (:loading, :canceling)

"""Keep a background task alive until workspace shutdown. Any thread may call it."""
function track_task!(workspace::Workspace, task::Task)::Task
    lock(workspace.background_tasks) do tasks
        filter!(!istaskdone, tasks)
        push!(tasks, task)
    end
    return task
end

"""
Request cancellation of a running source scan. Only a scan that runs moves into `:canceling`: the
check and the change share the catalog lock with the end of the scan, so a scan that ended never
moves back into `:canceling`.
"""
function cancel_scan!(workspace::Workspace)::Nothing
    @lock workspace.catalog.lock begin
        scan = workspace.scan
        scan.state === :discovering || return nothing
        scan.cancel_token === nothing || cancel(scan.cancel_token)
        scan.state = :canceling
        publish!(workspace)
    end
    return nothing
end

"""
Scan the source once. The walk lists the source items, and after it each gets its row: a source
item that is unchanged since the cache saved it is current at once, with the values the cache saved
for it, and so are the rows of `process` whose inputs are current. The cache forgets what it saved
for the rows that the workspace no longer has, such as those of source items that the walk no
longer finds. The [`SourceGroup`](@ref) of the source holds the source items found. `rebuild=true` means the cache was just
emptied.
"""
function scan_source!(workspace::Workspace; rebuild::Bool=false)::Nothing
    scan, catalog, db = workspace.scan, workspace.catalog, workspace.cache.db
    ## Under the catalog lock, so that `cancel_scan!` sees the scan once it runs.
    cancel_source = @lock catalog.lock begin
        source_scan_running(workspace) && error("A source scan is already running")
        workspace.closed && error("The workspace is closed")
        scan.state, scan.error, scan.discovered[] = :discovering, "", 0
        workspace.cache_state, workspace.cache_error = :loading, ""
        workspace.cache.operation = rebuild ? :rebuild : :update
        reset_build_metrics!(workspace.metrics)
        scan.cancel_token = CancellationTokenSource(get_token(workspace.cancel_source))
        publish!(workspace)
        scan.cancel_token
    end
    token = get_token(cancel_source)
    canceled() = is_cancellation_requested(token) && throw(OperationCanceledException(token))
    task = Threads.@spawn @timed_dbg "scan_source" try
        @lock catalog.lock begin
            workspace.cache_state = rebuild ? :missing : :ready
            publish!(workspace)
        end
        ## Jobs that start during the walk slow it down: the source items get their rows after it.
        walked = AbstractDataSourceItem[]
        listed = @timed_dbg "source_walk" items(workspace.source; cancel_token=token,
            on_progress=count -> (scan.discovered[] = count; changed!(workspace)),
            on_item=item -> push!(walked, item))
        ## A source that ignores `on_item` gives its source items when the walk ends.
        isempty(walked) && (walked = collect(AbstractDataSourceItem, listed))
        read_again = 0
        for batch in Iterators.partition(walked, 256)
            canceled()
            @lock catalog.lock begin
                for source_item in batch
                    source!(workspace, source_item)
                    read_again += Catalogs.state(catalog, workspace.calls[(READ, number(workspace, id(source_item)), Int32(0), Int32(0))]) in (Catalogs.MISSING, Catalogs.STALE)
                end
                publish!(workspace)
            end
        end
        canceled()
        @lock catalog.lock begin
            ## The source group comes after the rows of its members, so that its group `process`
            ## finds their versions, and the cache restores it when they are unchanged.
            source_group!(workspace, unique(String[id(x) for x in walked]))
            ## The rows of `process` that the cache did not restore run now.
            workspace.background_processing && foreach(row -> want!(catalog, row, BACKGROUND_ITEM), values(workspace.calls))
            gone = 0
            ## TODO: this also forgets the rows that the workspace adds after the walk, when a job
            ## restores one of their inputs, such as the rows below a group that a source lists before
            ## its members: they run again.
            for key in keys(db)
                record = get(db, key, nothing)
                (ComputationKey(key) in catalog || isempty(record.items)) && continue
                gone += first(record.items).depth == 0
                delete!(db, key)
            end
            scan.state = read_again == 0 && gone == 0 ? :unchanged : :done
            workspace.cache_state = :ready
            scan.cancel_token = nothing
            publish!(workspace)
        end
    catch error
        backtrace = catch_backtrace()
        @lock catalog.lock begin
            if error isa OperationCanceledException
                scan.state = :canceled
                cache_work_running(workspace) && (workspace.cache_state = :stale)
            else
                scan.state, scan.error = :error, "Source scan failed. See the console for full details."
                cache_work_running(workspace) && (workspace.cache_state = :error)
                @error "Source scan failed" source=id(workspace.source) exception=(error, backtrace)
            end
            scan.cancel_token = nothing
            publish!(workspace)
        end
    end
    track_task!(workspace, task)
    return nothing
end

"""
Return the ids of the items that satisfy a SQL predicate.

The predicate can use the metadata names that project code gave the values, and the columns the
cache keeps for every value: `id`, `label` and `type_hex`. It reads the latest version of each value
that the cache saved.
The query reads what the cache has written to disk, so a value from the last 2 seconds may be
missing. A workspace without a cache returns an empty vector.
"""
query_items(workspace::Workspace, predicate::AbstractString)::Vector{String} =
    query_items(workspace.cache.db, predicate)

"""Return the stable IDs of all values currently published in a workspace, sorted."""
query_items(workspace::Workspace)::Vector{String} = sort!(items(workspace))

"""
Block until the workspace has no running scan, no cache loading and no queued or running work, and
the latest version of the table `items` shows it, and return the workspace. When `timeout` seconds
pass while work remains, throw an error. Cache writes still flushing do not delay it: reads overlay
the write buffer, and closing the workspace drains it.
"""
function wait_workspace_idle!(workspace::Workspace; timeout::Real=60)::Workspace
    deadline = time() + Float64(timeout)
    items = workspace.items
    ## The call waits, without the catalog lock, for a pass of `keep!` that ends after it and finds
    ## no work left.
    idle = @lock items.lock begin
        timer = Timer(_ -> @lock(items.lock, notify(items.published)), max(deadline - time(), 0))
        try
            asked = items.passes
            notify(items.event)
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

"""Apply one batch of changes that the source watcher reported; clears any source error."""
function publish_source_event!(workspace::Workspace, changes::SourceChanges)::Nothing
    @lock workspace.catalog.lock begin
        is_cancellation_requested(get_token(workspace.cancel_source)) && return nothing
        workspace.source_error = ""
        apply!(workspace, changes)
        publish!(workspace)
    end
    return nothing
end

"""Publish one recoverable source failure; the next good update clears it."""
function publish_source_event!(workspace::Workspace, error::SourceError)::Nothing
    @lock workspace.catalog.lock begin
        is_cancellation_requested(get_token(workspace.cancel_source)) && return nothing
        workspace.source_error = error.message
        publish!(workspace)
    end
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
    return Threads.@spawn try
        loads, checked, world = -1, -Inf, Base.get_world_counter()
        while true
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
            sleep(0.02, token)
        end
    catch error
        error isa OperationCanceledException || rethrow()
    end
end

"""
    generation(workspace) -> Int

A number that increases whenever the workspace publishes a change: new items, results, errors, scan
progress, or jobs that start and end. Compare it with a value read earlier to tell whether anything
changed.
"""
generation(workspace::Workspace)::Int = workspace.generation[]

"""
    changed!(workspace)

Record that the workspace changed, for `generation` and `workspace_status`, and wake the task that
keeps the table `items`, [`keep!`](@ref).
"""
function changed!(workspace::Workspace)::Nothing
    Base.Threads.atomic_add!(workspace.generation, 1)
    notify(workspace.items.event)
    return nothing
end
