"""
    open_workspace(project; rebuild=false) -> Workspace

Open `project`, and return its workspace: the project while it is open. The workspace reads the
source items of each of the project's [`sources`](@ref DataBrowserAPI.sources), and follows their
changes, until it closes.

A project has one workspace at a time: `open_workspace` throws when the project is already open, in
this Julia process or in another one. If Julia crashed, the project opens again as usual.

With `rebuild=true`, empty the cache first.

Close the workspace with [`close_workspace!`](@ref). A workspace that is still open when Julia exits
is closed then.

The project saves what it computes in its catalog, `catalog.lmdb` in its
[`project_folder`](@ref DataBrowserAPI.project_folder), as it computes, and its next opening reuses
it. When a source was added since then, only its source items are read. When a source was removed,
its items leave. So a session that ends in any way, even when Julia is killed, loses only the work
of its last fraction of a second.

If the setting `save` of the [`ProjectConfig`](@ref) is `false`, the project saves nothing, and each
opening computes everything again. Such a project can also be open more than once at a time.

Saved edits to code tracked by Revise, including files loaded with `Revise.includet`, are loaded
automatically while the workspace is open. The workspace then reads the affected source items
again, in the background. It processes the affected items again when a window shows them, a
script reads them, or the project makes them [`eager`](@ref), and computes a computation given to
`evaluate` again at its next call.
"""
function open_workspace(project::AbstractProject; rebuild::Bool=false)::Workspace
    ## The first opening logs a line, so that a script run from a shell shows that it goes on.
    @info "Opening workspace" maxlog=1
    folder = project_folder(project)
    config = saved_config(project, folder)
    saved = saved_folder(config, folder)
    locked = lock_project(saved, project)
    workspace = try
        open_sources(opened -> Workspace(project, opened, config, folder, saved, locked; rebuild), project)
    catch
        close_modules!(folder)
        leave_folder(saved, folder, locked)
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

# Open the sources of `project`, and return what `f` gives for them. They close again when one of
# them does not open, or `f` throws.
function open_sources(f, project::AbstractProject)
    found = sources(project)
    ids = String[project_call(id, source) for source in found]
    allunique(ids) || error("The sources of the project '$(project_name(project))' need different ids; they have the ids ", join(ids, ", "))
    opened = AbstractDataSource[]
    try
        foreach(source -> push!(opened, open_source(source)), found)
        return f(opened)
    catch
        foreach(close_source!, opened)
        rethrow()
    end
end

"""
    modify_workspace!(workspace; rebuild=false)

Rebuild `workspace` in place, with the sources that its project has now. `rebuild=true` empties the
cache first. The selections, the tags and the config stay. When the setting `save` changed, the
workspace continues in the other folder with the catalog that is there: it computes what that
catalog lacks, and with `save=true` it also saves the tags and the views. If a source does not open,
the workspace closes.

A failed rebuild leaves the workspace closed. Changes to project code do not need a rebuild: an open
workspace notices them (see [`check_code!`](@ref)).
"""
function modify_workspace!(workspace::Workspace; rebuild::Bool=false)::Nothing
    lock(workspace.lifecycle_lock) do
        workspace.closed && error("Cannot modify a closed workspace")
        config, folder, left, unlocked = workspace.config, workspace.folder, workspace.saved_folder, workspace.locked
        moves = config.save != saves(workspace)
        saved = moves ? saved_folder(config, folder) : left
        ## Another workspace can have the project open in `folder`: this one then stays as it is.
        locked = try
            moves ? lock_project(saved, workspace.project) : unlocked
        catch
            setfield!(config, :save, !config.save)
            rethrow()
        end
        ## Whether the workspace is stopped: it stops only once, since that closes its files.
        stopped = true
        try
            ## The sources close before they open again, since the project may give the same ones.
            stop!(workspace)
            engine = open_sources(workspace.project) do opened
                EngineState(workspace.project, opened, config, folder, saved, locked; rebuild)
            end
            assigned = @atomic workspace.catalog.assigned
            ## What a browser keeps of the workspace stays: its lock, its shared state, its views, its
            ## generation. Everything else is in the engine state, which a frame that reads the
            ## workspace finds old or new, whole.
            @atomic workspace.engine = engine
            stopped = false
            moves && leave_folder(left, folder, unlocked)
            moves && config.save && save_all(workspace)
            changed!(workspace)
            start!(workspace)
            ## The items that views and scripts assigned stay, such as selections: the catalog of
            ## another folder does not have them. The bookkeeper assigns them once it has finished
            ## opening.
            onbookkeeper(() -> foreach(((x, value),) -> assign!(workspace, x, value), assigned), workspace)
        catch
            workspace.closed = true
            try
                stopped || stop!(workspace)
            catch
            end
            moves && workspace.saved_folder == left && leave_folder(saved, folder, locked)
            leave_folder(workspace.saved_folder, folder, workspace.locked)
            rethrow()
        end
    end
    return nothing
end

# Unlock the project, and delete `saved`, the folder with its saved data, unless it is `folder`, the
# folder of the project itself. The files in `saved` are closed already.
function leave_folder(saved::String, folder::String, locked::IOStream)::Nothing
    close(locked)
    saved == folder || rm(saved; recursive=true, force=true)
    return nothing
end

# Save what a workspace that saved nothing until now has in memory: its tags and its views.
function save_all(workspace::Workspace)::Nothing
    ## A `tags.txt` that could not be read stays as it is.
    isempty((@atomic workspace.shared).tags_error) && change_tags!(identity, workspace)
    @lock workspace.views.lock workspace.views.unsaved = true
    save(workspace.views, workspace)
    return nothing
end

"""
Empty the cache and read the sources again: every source item is read again, and each metadata name
takes the type of its first new value. The selections and the tags stay.
"""
function rebuild_cache!(workspace::Workspace)::Nothing
    workspace.closed && error("The cache can be rebuilt only while the workspace is open")
    return modify_workspace!(workspace; rebuild=true)
end

"""
Cancel all work owned by a workspace and wait for it to stop.
"""
function close_workspace!(workspace::Workspace)::Nothing
    lock(workspace.lifecycle_lock) do
        workspace.closed && return nothing
        workspace.closed = true
        try
            stop!(workspace)
        finally
            close_modules!(workspace.folder)
            leave_folder(workspace.saved_folder, workspace.folder, workspace.locked)
        end
        return nothing
    end
end

# Start the tasks that write the items to `catalog.duckdb`, that
# call the subscribers of the views and that write the views to their file, the bookkeeper and the workers, the task that records the timeline,
# and the watchers of the sources and of the code.
#
# The background workers run the code of the project on the default threads, and a job does not
# stop for another task. So the tasks that a client waits for, `tell!` and the bookkeeper, run on the
# interactive thread, with the worker of what a person selects: with one default thread, a client
# still gets its revisions while a background job runs, and waits only while a job that a person
# asked for runs. With two interactive threads, as with `--threads=auto,2`, it never waits. Without
# an interactive thread, as with `--threads=4,0`, Julia runs them on the default threads.
function start!(workspace::Workspace)::Nothing
    ## After a rebuild, the tasks of the views start again. The bookkeeper is not running yet, so if the workspace
    ## closes while it opens, this comes before `stop!`.
    @atomic workspace.views.closed = false
    start_workers!(workspace)
    return nothing
end

# Start the tasks that serve windows and scripts, and the one that watches the code of the project,
# once the bookkeeper has finished opening (see `finish_opening!`). If the workspace closes before that,
# each of these tasks ends as soon as it starts.
function start_tasks!(workspace::Workspace)::Nothing
    track_task!(workspace, Threads.@spawn :interactive Base.disable_sigint(() -> tell!(workspace.views, workspace)))
    follow_modules(workspace)
    ## A rebuild stopped following the files that subscribers and the code of views need.
    views = workspace.views
    foreach(address -> follow_file(workspace, address), @lock views.lock union(keys(views.subscriptions), values(views.code_files)...))
    track_task!(workspace, Threads.@spawn save!(workspace.views, workspace))
    track_task!(workspace, Threads.@spawn :interactive Base.disable_sigint(() -> record!(workspace.timeline, workspace)))
    track_task!(workspace, watch_code(workspace))
    return nothing
end

# Stop all work, write the views to their file, save both files of the catalog, and close the stores and the
# source. Kept results stay in their stores for the next opening. A
# task that failed shows its error, and the workspace still closes.
# TODO: values of items removed while the workspace was closed stay in the stores.
function stop!(workspace::Workspace)::Nothing
    cancel(workspace.cancel_source)
    notify(workspace.timeline.wake)
    close(workspace.items)
    @atomic workspace.views.closed = true
    unfollow_files(workspace.views)
    @lock workspace.views.lock (empty!(workspace.views.watched.wanted); forget_values!(workspace.views))
    notify(workspace.views.event)
    notify(workspace.views.changed)
    for task in lock(copy, workspace.background_tasks)
        ## On SIGTERM, Julia runs the hook of `open_workspace` in the task that thread 1 runs, which
        ## can be one of these. That task cannot finish before this function returns.
        task === current_task() && continue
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
    ## too.
    items, catalog = workspace.items, workspace.catalog
    try
        hand_rows!(workspace)
        write_items!(workspace, Version(catalog, catalog.errors, WorkspaceCounts(), (@atomic items.version).generation + 1),
            union!(items.unwritten, workspace.changed, catalog.linked), union!(items.linked, catalog.linked))
        edit!(fetch(items.table), (@atomic workspace.shared).tags.assignments)
    catch error
        @error "The workspace could not write $QUERY_FILENAME" exception=(error, catch_backtrace())
    end
    close(fetch(items.table))
    try
        ## A workspace that closes before it finished opening has not read all its values, so the
        ## stores keep every value; its catalog closes all the same, with its stamp.
        opened = workspace.pending_sources === nothing
        ## A session that closes deletes each value that it replaced, so only a session that ended
        ## in another way, such as a killed Julia, leaves earlier versions of values in the stores.
        ## After such a session, the stores delete those versions now, which takes the time of every
        ## value.
        catalog, live = workspace.catalog, Dict{Type,Set{UInt64}}()
        if opened && workspace.catalog_file !== nothing && !workspace.catalog_file.closed
            for v in eachkey(ItemKey, catalog.values)
                catalog.value_revision[v] == 0 || push!(get!(Set{UInt64}, live, catalog.value_type[v]), catalog.value_revision[v])
            end
        end
        close_catalog!(workspace)
        foreach(place -> place === nothing || DataBrowserCache.prune!(place, live), unique!(Any[workspace.stores[T] for T in keys(live)]))
        close(workspace.stores)
    finally
        ## The sources of a workspace whose opening failed are still in `pending_sources`.
        sources = AbstractDataSource[opened.source for opened in workspace.sources]
        workspace.pending_sources === nothing || append!(sources, workspace.pending_sources)
        foreach(close_source!, unique!(objectid, sources))
    end
    return nothing
end

"""
    share!(change, workspace)

Internal. Replace the [`Shared`](@ref) state of `workspace` with the current one merged with
`change(shared)`, a named tuple of the parts that change, at the next generation, and wake
[`tell!`](@ref) and the writer of `catalog.duckdb`. Writers take `workspace.shared_lock`, one at a time, and `change` runs under it,
so that `tag!` writes `tags.txt` in the order of the changes.
"""
function share!(change::Function, workspace::Workspace)::Nothing
    @lock workspace.shared_lock begin
        shared = @atomic workspace.shared
        @atomic workspace.shared =
            merge(shared, change(shared), (; generation=Threads.atomic_add!(workspace.generation, 1) + 1))
    end
    ## `write_items!` copies the tags, and `query` waits for it.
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
Block until each source reported every source item, the workspace has no queued or running work,
the views have taken every change, no function given to `subscribe` runs, the cache has dropped
what it holds beyond its limit, and the latest version of the table `items` shows it, and return
the workspace. When `timeout` seconds
pass while work remains, throw an error. Cache writes still flushing do not delay it: reads overlay
the write buffer, and closing the workspace drains it.
"""
function wait_workspace_idle!(workspace::Workspace; timeout::Real=60)::Workspace
    deadline = time() + Float64(timeout)
    items = workspace.items
    ## The call waits for a pass of the bookkeeper that starts after it and finds no work left: a pass
    ## that runs already may have taken a step, such as `relieve_memory!`, before the last change.
    idle = @lock items.lock begin
        timer = Timer(_ -> @lock(items.lock, notify(items.published)), max(deadline - time(), 0))
        try
            asked = @atomic items.passes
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
    watch!(workspace, opened)

Internal. The task that takes the source items of the source `opened` from [`watch_source`](@ref): the
bookkeeper applies each batch with [`apply!`](@ref), the batches found when the workspace opens and
those that come later alike. A failure of the source shows in the status of the workspace.

Until its first complete batch, a source reports again the source items that `catalog.lmdb` saved.
This task compares them with the file, on the default threads, and the bookkeeper gets only those that
are new or changed; it only counts the others as reported. The bookkeeper applies the
rest of a large batch in slices of at most `SLICE_NS`, so that between two slices it serves windows
and scripts, as when a source with a million files opens.
"""
function watch!(workspace::Workspace, opened::OpenSource)::Nothing
    watch = SourceWatch(workspace, opened, get_token(workspace.cancel_source), workspace.catalog_file !== nothing,
        false, BitSet(), Set{String}())
    try
        project_call(watch_source, opened.source, changes -> take_changes!(watch, changes); cancel_token=watch.token)
    catch error
        error isa OperationCanceledException && return nothing
        @error "The source failed" source=opened.id exception=(error, catch_backtrace())
        report(() -> opened.error = sprint(showerror, error), watch)
    end
    ## A source that stops reports nothing more: the workspace has every source item it gets.
    watch.comparing && want_kept!(watch)
    report(() -> opened.listed = true, watch)
    return nothing
end

"""
The task of [`watch!`](@ref) for the source `opened`. While it is `comparing`, until the first
complete batch, the source items that the source reports are compared with `catalog.lmdb`: `kept`
holds the keys of the source items found unchanged, and `handed` the ids that a listing removed or
gave to the bookkeeper, which the file may not have yet, so they are not compared again.
`incomplete` says whether the session before ended before the list of the source was complete.
"""
mutable struct SourceWatch
    const workspace::Workspace
    const opened::OpenSource
    const token::CancellationToken
    comparing::Bool
    incomplete::Bool
    const kept::BitSet
    const handed::Set{String}
end

# Run `f()` on the bookkeeper, show the change to windows, and return what `f` gives; once the
# workspace closes, return `closed` without running `f`.
function report(f, watch::SourceWatch, closed=nothing)
    is_cancellation_requested(watch.token) && return closed
    return onbookkeeper(watch.workspace) do
        result = f()
        changed!(watch.workspace)
        return result
    end
end

# Run `f(i)` for each `i` from 1 to `last()` on the bookkeeper, in slices of at most `SLICE_NS`, as
# `in_slices!` does, but from the task of `watch`, which waits for each slice. Stop once the
# workspace closes.
function in_slices(f, watch::SourceWatch, last)::Nothing
    next = 1
    while next > 0
        from = next
        next = report(watch, 0) do
            n = run_slice(f, from, last)
            n <= last() ? n : 0
        end
    end
    return nothing
end

# Once the comparing ends, the missing and stale reads of the unchanged source items run too:
# opening left them without a want (see `finish_opening!`). Their stores have these source items by
# now, so a computation that lost one before runs again, and so does one whose job runs, which may
# have looked for its source item too early. The bookkeeper takes the computations of one page at a
# time.
function want_kept!(watch::SourceWatch)::Nothing
    catalog = watch.workspace.catalog
    for page in report(() -> findall(>(0), catalog.unfinished), watch, Int[])
        report(watch) do
            for k in unfinished_keys(catalog, page)
                if haskey(catalog.lost, k) && catalog.ids[catalog.lost[k]].index in watch.kept
                    delete!(catalog.lost, k)
                    run_again!(watch.workspace, k)
                elseif catalog.running[k]
                    mark_stale!(watch.workspace, k)
                end
                catalog.kind[k] == READ && catalog.state[k] in (MISSING, STALE) && catalog.target[k].index in watch.kept && want!(catalog, k, 0x02)
            end
        end
    end
    watch.comparing = false
    return nothing
end

# Take one batch of changes of the source: the removals, then the new and changed source items, then
# after a complete batch the source items that the source no longer reports.
function take_changes!(watch::SourceWatch, changes)
    workspace, opened, catalog = watch.workspace, watch.opened, watch.workspace.catalog
    changes isa SourceError && return report(() -> opened.error = changes.message, watch)
    upserts, unchanged, upserted, gone = changes.upserts, empty(changes.upserts), String[], String[]
    ## The removals come first, as when an id is both removed and upserted in one batch.
    watch.comparing && union!(watch.handed, changes.removals)
    upserts, keys, found = watch.comparing ? compare_saved!(watch, upserts) : (upserts, Int32[], unchanged)
    ## A session that ended before the list of the source was complete left no fingerprint.
    watch.comparing && (watch.incomplete |= report(() -> catalog.fingerprint[opened.idkey] == 0, watch, false))
    isempty(changes.removals) || report(() -> apply!(workspace, opened, SourceChanges(empty(upserts), changes.removals, false)), watch)
    if watch.comparing
        keep!(watch, upserts, keys, found)
        opened.gives_again || append!(unchanged, found)
    end
    store_source_items!(workspace, upserts, unchanged)
    ## The source items of the batch, 64 at a time until the slice ends.
    isempty(upserts) || in_slices(watch, () -> cld(length(upserts), 64)) do k
        part = (64(k - 1) + 1):min(64k, length(upserts))
        append!(upserted, upsert_batch!(workspace, opened, view(upserts, part)))
    end
    if changes.complete && watch.comparing
        append!(gone, left_since_saved(watch))
        ## The unchanged source items join a list that the last session left incomplete.
        watch.incomplete && report(watch) do
            opened.added = true
            append!(upserted, (catalog.ids[IdKey(k)] for k in watch.kept if catalog.owner[IdKey(k)] == opened.idkey))
        end
        want_kept!(watch)
    elseif changes.complete
        ## After a later complete batch, the source items of this source that it did not report
        ## since its last complete batch leave.
        ## TODO(catalog): this reads the owner of every item, and so every page of the items.
        in_slices(watch, () -> length(catalog.ids)) do n
            x = IdKey(n)
            catalog.owner[x] == opened.idkey && x != opened.idkey && !(n in opened.reported) && push!(gone, catalog.ids[x])
        end
    end
    report(() -> apply!(workspace, opened, SourceChanges(empty(upserts), String[], changes.complete); upserted, gone), watch)
end

# The source items that one task compares at a time with those that `catalog.lmdb` saved.
const COMPARED = 4096

# Compare the source items `upserts` with those that `catalog.lmdb` saved. A source item is
# unchanged when the file gives it to this source, with the same fingerprint: its read keeps the
# result that it has, and the bookkeeper never sees it. Return the other source items, and the
# unchanged ones with their keys. The tasks of all default threads share the work, as each call of
# `read` does: a source can report a million source items at once when the workspace opens.
function compare_saved!(watch::SourceWatch, upserts::AbstractVector)
    known = Vector{Int32}(undef, length(upserts))
    parts = collect(Iterators.partition(eachindex(upserts), COMPARED))
    taken = Threads.Atomic{Int}(0)
    compare() = while (n = Threads.atomic_add!(taken, 1) + 1) <= length(parts)
        compare_part!(known, watch, upserts, parts[n])
    end
    helpers = [Threads.@spawn(:default, compare()) for _ in 2:min(Threads.nthreads(:default), length(parts))]
    try
        compare()
        foreach(wait, helpers)
    catch error
        ## The other tasks stop after their part.
        taken[] = length(parts)
        foreach(task -> wait(task; throw=false), helpers)
        throw(error isa TaskFailedException ? error.task.result : error)
    end
    ## An id that the batch holds again after a change goes to the bookkeeper again.
    changed, others = Int[], BitSet()
    keys, unchanged = Int32[], empty(upserts)
    for (i, k) in zip(eachindex(upserts), known)
        if k > 0 && !(k in others)
            push!(keys, k)
            push!(unchanged, upserts[i])
        else
            k == 0 || push!(others, abs(k))
            push!(changed, i)
            push!(watch.handed, String(project_call(id, upserts[i])))
        end
    end
    return upserts[changed], keys, unchanged
end

# Set `known[i]` for each `i` of `part` to the key of the source item `upserts[i]`: positive when
# the source item is unchanged, negative when it changed, and 0 when the file does not have its id.
function compare_part!(known::Vector{Int32}, watch::SourceWatch, upserts::AbstractVector, part)::Nothing
    catalog_file, owner = watch.workspace.catalog_file, watch.opened.idkey.index
    transaction(catalog_file.env; flags=LMDB.MDB_RDONLY) do txn
        for i in part
            source_item = upserts[i]
            x = String(project_call(id, source_item))
            k = LMDB.get(txn, catalog_file.ids, x, Int32, Int32(0))
            same = k != 0 && !(x in watch.handed) &&
                LMDB.get(txn, catalog_file.listed, Ref(UInt32(k)), UInt128, UInt128(0)) == listed_entry(owner, stable_hash(repr(project_call(fingerprint, source_item))))
            known[i] = same ? k : -k
        end
    end
    return nothing
end

# Count the unchanged source items, with the keys `keys`, as reported. The bookkeeper may have given
# one to another source that reported its id in this session, before the file has it: such a source
# item joins `upserts`, as the bookkeeper shows that two sources give one id.
function keep!(watch::SourceWatch, upserts::AbstractVector, keys::Vector{Int32}, unchanged::AbstractVector)::Nothing
    catalog, opened, moved = watch.workspace.catalog, watch.opened, Int[]
    parts = collect(Iterators.partition(eachindex(keys), COMPARED))
    in_slices(watch, () -> length(parts)) do n
        for i in parts[n]
            k = keys[i]
            ## An item whose page no task read yet has the owner that the file gives it.
            if is_unread(catalog.owner, k) || catalog.owner[IdKey(k)] == opened.idkey
                push!(opened.reported, k)
                push!(opened.seen, k)
            else
                push!(moved, i)
            end
        end
    end
    append!(upserts, unchanged[moved])
    foreach(source_item -> push!(watch.handed, String(project_call(id, source_item))), unchanged[moved])
    deleteat!(unchanged, moved)
    deleteat!(keys, moved)
    union!(watch.kept, keys)
    return nothing
end

# Write each source item that the bookkeeper gets to the store of its type, where its read finds it
# (see `Reported`); the catalog keeps only its type. A `MemoryCache` starts empty in each session,
# so it also gets the `unchanged` source items of a source that has no method to give them again:
# their reads run when the code changes. A store that refuses a source item leaves its read to ask
# the source for it.
# TODO: after the first complete batch, a source item that did not change goes to its store again
# each time the source reports it.
function store_source_items!(workspace::Workspace, upserts::AbstractVector, unchanged::AbstractVector)::Nothing
    filter!(source_item -> workspace.stores[typeof(source_item)] isa MemoryCache, unchanged)
    places = IdDict{Type,Union{Nothing,AbstractStore}}()
    for source_item in Iterators.flatten((upserts, unchanged))
        place = get!(() -> workspace.stores[typeof(source_item)], places, typeof(source_item))
        place === nothing && continue
        x = String(project_call(id, source_item))
        try
            write(place, source_item_revision(x, stable_hash(repr(project_call(fingerprint, source_item)))), source_item)
        catch error
            @warn("A store refused a source item: its read asks the source for it", type=typeof(source_item), exception=(error, catch_backtrace()), maxlog=1)
        end
    end
    return nothing
end

# After the first complete batch, the source items of this source that it did not report since its
# last complete batch: those that the file gives to this source and that were not unchanged. The
# bookkeeper sets apart those that it took.
function left_since_saved(watch::SourceWatch)::Vector{String}
    catalog, catalog_file, opened = watch.workspace.catalog, watch.workspace.catalog_file, watch.opened
    left = Int32[]
    transaction(catalog_file.env; flags=LMDB.MDB_RDONLY) do txn
        each_entry(txn, catalog_file.listed) do k, io
            owner = (read(io, UInt128) >> 64) % Int32
            owner == opened.idkey.index && k != owner && !(k in watch.kept) && push!(left, k)
        end
    end
    return report(watch, String[]) do
        String[catalog.ids[IdKey(k)] for k in left if catalog.owner[IdKey(k)] == opened.idkey && !(k in opened.reported)]
    end
end

## The number of times that a workspace of this process loaded saved edits of code. After each
## load, every open workspace checks its code at once.
const CODE_LOADS = Threads.Atomic{Int}(0)
# How many times Revise looked at saved files, also when they defined nothing new: a new comment above a method
# moves it to another line, which a view of its code shows.
const FILE_LOADS = Threads.Atomic{Int}(0)
# Whether Revise is loading saved files. It deletes the old method before it defines the new one, so a view has no code for a moment.
const LOADING = Threads.Atomic{Bool}(false)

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
        loads, files, checked, age = -1, FILE_LOADS[], -Inf, code_age()
        while !is_cancellation_requested(token)
            try
                ## Revise's file watchers add each saved file to this queue. The task reads the
                ## queue because `Revise.revision_event` wakes only one of the tasks that wait for
                ## it, and other tools wait for it too.
                ## A file whose only change is a constant that the user tunes has nothing new for Julia.
                if !loads_can_wait() && !isempty(Revise.revision_queue)
                    before = Base.get_world_counter()
                    ## Load the edits even when the REPL is idle. Revise serializes concurrent
                    ## callers, including other workspaces and the REPL. A file saved in several
                    ## steps is loaded at each step, so a call that needs a method of the missing
                    ## part fails until the last step.
                    LOADING[] = true
                    try
                        Base.invokelatest(Revise.revise)
                    finally
                        LOADING[] = false
                    end
                    ## A load that defines nothing keeps the world counter.
                    before == Base.get_world_counter() || Threads.atomic_add!(CODE_LOADS, 1)
                    Threads.atomic_add!(FILE_LOADS, 1)
                end
                if FILE_LOADS[] != files
                    files = FILE_LOADS[]
                    notify(workspace.views.event)
                end
                if CODE_LOADS[] != loads || time() - checked >= 0.5
                    loads, checked = CODE_LOADS[], time()
                    Base.invokelatest(keep_off!)
                    age == code_age() || Base.invokelatest(renew_recorders!, workspace)
                    end_old_trials!(workspace)
                    ## The latest world, so the check sees methods defined after the workspace opened.
                    Base.invokelatest(check_code!, workspace)
                    ## A method was defined, or a constant tuned, since the last look.
                    if age != code_age()
                        age = code_age()
                        @lock CODE_CHANGED notify(CODE_CHANGED)
                        ## The view types and the commands of the project can be others now.
                        notify(workspace.views.event)
                    end
                end
            catch error
                @error "Could not check the project code for changes" exception=(error, catch_backtrace()) maxlog=1
            end
            wait(ticks)
        end
    finally
        close(ticks)
        stop_tuning!()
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
