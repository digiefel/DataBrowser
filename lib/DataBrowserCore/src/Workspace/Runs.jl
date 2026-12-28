# # When a view runs
#
# A view whose type takes the messages `Start` and `Stop` (see [`Messages.jl`](Messages.md)) has a *mode*, which says when it runs:
#
# ```text
#     continuous    a change ──▶ the view runs ──▶ it shows the new result
#     single        a change ──▶ the view is behind ──▶ send(view, Start()) ──▶ the view runs ──▶ it shows the new result
# ```
#
# A plot and a code view take them. A tree and a table do not, and always show the latest items.
#
# A change is anything that the result comes from: the code, the items selected, their data, or a state of the view. A view in the
# mode `single` keeps all of them as they were at its last run, so its result stays whole: the figure never shows new items with old code.
#
# The mode and how far the view is have the address `view/<view id>/run`:
#
# ```text
#     read(workspace, "view/<view id>/run")               (; mode = "single", state = "behind")
#     write!(workspace, "view/<view id>/run", "single")   waits for `Start` from now on
#     write!(workspace, "view/<view id>/run", "continuous")
#
#     state    current    the result has everything that changed
#              behind     something changed since the last run
#              running    the last run waits for its items, or its code runs
# ```
#
# The state follows the values themselves. If the user selects other items and then the earlier ones again, the view is current again.
#
# ## What one run of a plot does
#
# ```text
#     Start ──────── takes the ids of the items and the states of the view
#                ── waits until each of these items is computed, or failed          the view shows its old result
#                ── keeps them as those of the last run
#                ── gives `view/<view id>/output` a new revision ──▶ each window reads the output, which runs the code
# ```
#
# A code view shows the latest code in both modes. Its runs give the values of its variables (see [`Variables.jl`](Variables.md)), or are those of a script (see
# [`Scripts.jl`](Scripts.md)).
#
# TODO: an input that follows a value, such as the output of another view, has no frozen copy. A window that reads the view with other values of its
# states than before, such as other rows, gets a result of the latest value.
# TODO: a change of the tags of an item does not make a view behind.
# TODO: when the workspace opens again, a view in the mode `single` runs once for its first window, because its last result is not saved.

# Whether `view` runs something, and so has a mode and the address `view/<view id>/run`.
is_run(view::AbstractView)::Bool = Start in (types = message_types(view)) && Stop in types

const MODES = ("continuous", "single")

# What the view `x` keeps of its last run, or `nothing` when it shows the latest result, as in the mode `continuous` and for a code view. The caller holds the lock of the views.
holding(views::Views, x::AbstractString)::Union{Nothing,Held} =
    is_single(views, x) && keeps_output(views.views[x]) ? get!(Held, views.held, String(x)) : nothing
# Whether the mode of the view holds back its output. That of a code view holds back only the values in it: the code is always the latest.
keeps_output(::AbstractView) = true
keeps_output(::CodeView) = false
function is_single(views::Views, x::AbstractString)::Bool
    mode, held = get(views.values, string(ViewAddress(x, :run)), ""), get(views.held, x, nothing)
    ## A script runs at each save only when someone chose so.
    return haskey(views.views, x) && (mode == "single" ? is_run(views.views[x]) : mode != "continuous" && held !== nothing && held.script !== nothing)
end

run_state(::Nothing) = "current"
run_state(held::Held) = held.waiting || held.working > 0 ? "running" : held.behind ? "behind" : "current"
run_part(views::Views, x::AbstractString) = (; mode=is_single(views, x) ? "single" : "continuous", state=run_state(get(views.held, x, nothing)))

# Change what the view `x` keeps, and give `view/<x>/run` a new revision if it reads otherwise then. The caller holds the lock of the views.
function change_run!(change, views::Views, x::AbstractString)
    before = run_part(views, x)
    result = change()
    run_part(views, x) == before || (raise!(views, string(ViewAddress(x, :run))); notify(views.event))
    return result
end

# `view` with the items that its inputs hold now, and a number that differs when these items, their data or a state of the view differ. The caller holds the lock of the views.
function snapshot(workspace::Workspace, view::AbstractView)::Tuple{AbstractView,UInt}
    stamp = UInt(0)
    values = map(view_fields(view)) do (; value)
        value isa ViewInput || return value
        follows = value isa FollowedValue
        stamp = hash(follows ? origin(workspace.views, workspace, value) : revision(workspace, items(workspace, value)), stamp)
        return follows ? value : convert(ViewInput, item_address.(items(workspace, value)))
    end
    taken = with_fields(view, values)
    return taken, hash(repr(taken), stamp)
end
keep_run!(workspace::Workspace, held::Held, view::AbstractView) = ((held.last, held.stamp) = snapshot(workspace, view); held.results = Dict())

"""
    raise_output!(workspace, x; other=false) -> Bool

Internal. Something that the output of the view `x` comes from changed. A view in the mode `continuous` gets a new revision of its output, and the answer
is `true`. In the mode `single`, the view compares its items and states with those of its last run, and is behind if one differs. `other` says that
something else changed, such as the code or a file: a window that finds such a change itself, as that of a plot does, calls this function.
"""
function raise_output!(workspace::Workspace, x::AbstractString; other::Bool=false)::Bool
    views = workspace.views
    @lock views.lock begin
        held = holding(views, x)
        held === nothing && (raise!(views, string(ViewAddress(x, :output))); return true)
        held.last === nothing || change_run!(() -> compare!(workspace, x, held; other), views, x)
        return false
    end
end
function compare!(workspace::Workspace, x::AbstractString, held::Held; other::Bool=false)::Nothing
    held.other |= other
    held.behind = held.other || last(snapshot(workspace, plain_view(workspace.views, x))) != held.stamp
    return nothing
end

"""
    change_shown!(change, workspace, x)

Internal. Call `change()`, which changes states of the view `x` that its window shows already, as an edit in the plot editor does. So a view that was up to date stays so.
"""
function change_shown!(change, workspace::Workspace, x::AbstractString)::Nothing
    views = workspace.views
    @lock views.lock begin
        held = holding(views, x)
        current = held !== nothing && held.last !== nothing && run_state(held) == "current"
        change()
        current && change_run!(() -> (keep_run!(workspace, held, plain_view(views, x)); held.behind = false), views, x)
    end
    return nothing
end

# Write the mode of the view `x`. A view that gets the mode `single` runs once, so that it has a result to keep.
function write_mode!(workspace::Workspace, x::String, mode)::Nothing
    mode in MODES || throw(ArgumentError("The mode of a view is one of $(join(MODES, " and ")), not $(repr(mode))"))
    follow_code!(workspace, x)
    views = workspace.views
    @lock views.lock begin
        run_part(views, x).mode == mode && return nothing
        is_code = !keeps_output(views.views[x])
        change_run!(views, x) do
            address, held = string(ViewAddress(x, :run)), get(views.held, x, nothing)
            is_script = held !== nothing && held.script !== nothing
            ## `continuous` is the default of every view except a script.
            mode == "single" || is_script ? (views.values[address] = mode) : delete!(views.values, address)
            if is_code && held !== nothing
                ## A value that waits is asked for again, and a script that `Stop` ended runs again.
                is_script && held.other && (held.script = Script(held.script.path))
                held.other = held.behind = false
            elseif mode == "continuous"
                delete!(views.held, x)
            end
            mode == "continuous" && raise_output!(workspace, x)
        end
        raise!(views, string(ViewAddress(x, :view)))
        views.unsaved = true
    end
    notify(views.event)
    notify(views.changed)
    mode == "single" && start_run!(workspace, x)
    return nothing
end

"""
    run_output!(workspace, message)

Compute the output of the view that got `message` once more, with its present items and states, if the message is `Start()`, or end that run, if it is `Stop()`. With this method of
[`receive`](@ref DataBrowserAPI.receive), a type of view gets a Run button:

```julia
DataBrowserAPI.receive(workspace, view::<type of the view>, window, message::Union{Start,Stop}) = run_output!(workspace, message)
```

In the mode `continuous`, the output follows each change, and `Start()` gives one more run. It gives a task, which ends when the items have their data and the windows show the new output.
"""
run_output!(workspace::Workspace, ::Start)::Task = start_run!(workspace, READ_VIEW[])
run_output!(workspace::Workspace, ::Stop)::Nothing = stop_run!(workspace, READ_VIEW[])

function start_run!(workspace::Workspace, x::AbstractString)::Task
    views = workspace.views
    held, number, taken = @lock views.lock begin
        held = holding(views, x)
        held === nothing || change_run!(() -> (held.waiting = true; held.working = 0; held.number += 1), views, x)
        held === nothing ? (raise_output!(workspace, x); (held, 0, nothing)) : (held, held.number, first(snapshot(workspace, plain_view(views, x))))
    end
    notify(views.event)
    return errormonitor(Threads.@spawn if held !== nothing
        ready = false
        try
            check_code!(workspace)
            wait_settled(workspace, String[id for (; value) in view_fields(taken) if value isa ViewInput for id in items(workspace, value)])
            ready = true
        finally
            @lock views.lock held.number == number && holding(views, x) === held && change_run!(views, x) do
                held.waiting = false
                ## An error ended the wait: the view keeps the run before.
                held.other = held.behind = !ready
                ready || return
                keep_run!(workspace, held, taken)
                compare!(workspace, x, held)
                raise!(views, string(ViewAddress(x, :output)))
            end
            notify(views.event)
            @lock workspace.items.lock notify(workspace.items.published)
        end
    end)
end

# Wait until each of the items `ids` is computed or failed.
function wait_settled(workspace::Workspace, ids::Vector{String})::Nothing
    settled(id) = !haskey(workspace, id) || readiness(workspace, id) in (CURRENT, FAILED)
    while !all(settled, ids)
        try
            wait_processed(workspace, filter(!settled, ids))
        catch error
            ## The error of an item that failed is no error of the run.
            error isa InterruptException && rethrow()
        end
    end
    return nothing
end

# End the run of the view `x`. The window keeps what it shows, and the view is behind.
# TODO: Julia can't end a function that computes without a pause. If the code of the view already runs, it runs to its end, and its result is left out.
function stop_run!(workspace::Workspace, x::AbstractString)::Nothing
    views = workspace.views
    @lock views.lock begin
        held = holding(views, x)
        held === nothing || run_state(held) != "running" || change_run!(views, x) do
            held.number += 1
            held.waiting, held.working, held.other, held.behind = false, 0, true, true
        end
    end
    @lock workspace.items.lock notify(workspace.items.published)
    return nothing
end

"""
    run_code(f, workspace, x) -> Union{Nothing,Some}

Internal. Call `f()`, which runs the code of the view `x`, and give its result, or `nothing` if a `Stop` or another run came in the meantime.
A view in the mode `single` is `running` meanwhile. A plot window draws its figure so.
"""
function run_code(f, workspace::Workspace, x::AbstractString)
    views = workspace.views
    held, number = @lock views.lock begin
        held = holding(views, x)
        held === nothing || change_run!(() -> held.working += 1, views, x)
        held, held === nothing ? 0 : held.number
    end
    held === nothing && return Some(f())
    try
        result = f()
        return @lock(views.lock, held.number == number) ? Some(result) : nothing
    finally
        @lock views.lock held.number == number && change_run!(() -> held.working -= 1, views, x)
    end
end

"""
    view_to_run(workspace, x) -> Union{Nothing,AbstractView}

Internal. The view `x` as its code should take it: with its present states, or in the mode `single` with the items and the states of its last run. The answer is `nothing` when such a view had no run
yet; its first run then starts, and gives the address of the output a new revision at its end.
"""
function view_to_run(workspace::Workspace, x::AbstractString)::Union{Nothing,AbstractView}
    views = workspace.views
    @lock views.lock begin
        held = holding(views, x)
        held === nothing && return current_view(views, x)
        held.last === nothing || return with_states(held.last) do field
            is_client_state(held.last, field.name) ? copy_state(views.values[field_address(x, field)]) : field.value
        end
        held.waiting && return nothing
    end
    start_run!(workspace, x)
    return nothing
end

# The output of a view in the mode `single`, from its last run: `given` makes the view with the values of the states that the reader gives.
function held_output(given, workspace::Workspace, x::AbstractString, held::Held)
    views = workspace.views
    if held.last === nothing
        @lock(views.lock, held.waiting) || start_run!(workspace, x)
        waited(() -> held.last !== nothing || !held.waiting, workspace)
    end
    last, results = @lock views.lock (held.last, held.results)
    last === nothing && error("The view '$x' has not run yet")
    view = given(last)
    key = repr(view)
    @lock views.lock haskey(results, key) && return safe_copy(results[key])
    found = run_code(() -> compute(workspace, x, view), workspace, x)
    if found === nothing
        @lock(views.lock, held.last === last && !held.waiting) && error("The view '$x' was stopped before it had a result")
        return held_output(given, workspace, x, held)
    end
    @lock views.lock results[key] = something(found)
    return safe_copy(something(found))
end
