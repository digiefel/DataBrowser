# # When a view runs
#
# Three messages say when the output of a view is computed (see [`Messages.jl`](Messages.md)). `Start` and `Stop` change its *mode*:
#
# ```text
#     mode
#     continuous    a change ──▶ the view runs ──▶ it shows the new result
#        │  ▲
#   Stop │  │ Start
#        ▼  │
#     single        a change ──▶ the view is behind ──▶ send(view, Run()) ──▶ the view runs ──▶ it shows the new result
# ```
#
# A change is anything that the result comes from: the code, the items selected, their data, or a state of the view. A view in the
# mode `single` keeps all of them as they were at its last run, or when it stopped, so its result stays whole: a plot never shows new items with old code.
#
# The mode and how far the view is have the address `view/<view id>/run`:
#
# ```text
#     read(workspace, "view/<view id>/run")    (; mode = "single", state = "behind")
#
#     state    current    the result has everything that changed
#              behind     something changed since the last run
#              running    the last run waits for its items, or its code runs
# ```
#
# The state follows the values themselves. If the user selects other items and then the earlier ones again, the view is current again.
#
# ## What one run does
#
# ```text
#     Run ────────── takes the ids of the items and the states of the view
#                ── waits until each of these items is computed, or failed          the view shows its old result
#                ── keeps them as those of the last run
#                ── gives `view/<view id>/output` a new revision ──▶ each window reads the output, which runs the code
# ```
#
# ## When a window asks for more
#
# A window can ask for a part of the output that the last run did not give, such as the next items of a tree when the user scrolls. The view keeps the ids of its items and not their data,
# so it can compute that part only from the present data. If the data or the code changed since the last run, the view runs once more, so that no window shows old items next to new ones:
#
# ```text
#     a stopped tree shows items 1 to 40 ──▶ the user scrolls to 41 to 80 ──┬── nothing changed ──▶ computes 41 to 80
#                                                                           └── an item changed ──▶ runs, and the windows read the output again
# ```
#
# TODO: a change of the tags of an item does not make a view behind.
# TODO: when the workspace opens again, a view in the mode `single` runs once for its first window, because its last result is not saved.

const MODES = ("continuous", "single")

# What the view `x` keeps of its last run, or `nothing` when it shows the latest result, as in the mode `continuous`. The caller holds the lock of the views.
holding(views::Views, x::AbstractString)::Union{Nothing,Held} = is_single(views, x) ? get!(Held, views.held, String(x)) : nothing
is_single(views::Views, x::AbstractString)::Bool = haskey(views.views, x) && get(views.values, string(ViewAddress(x, :run)), "") == "single"

run_state(::Nothing) = "current"
run_state(held::Held) = held.waiting || held.working > 0 ? "running" : held.behind ? "behind" : "current"
run_part(views::Views, x::AbstractString) = (; mode=is_single(views, x) ? "single" : "continuous", state=run_state(holding(views, x)))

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
keep_run!(workspace::Workspace, held::Held, view::AbstractView) = ((held.last, held.stamp) = snapshot(workspace, view); held.shown = false; empty!(held.results))

# Something that the output of the view `x` comes from changed. A view in the mode `continuous` gets a new revision of its output, and the answer
# is `true`. In the mode `single`, the view compares its items and states with those of its last run, and is behind if one differs. `other` says that
# something else changed, such as the code (see `check_outputs!`).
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

# ## The code of a view
#
# The output of a view also follows its code: the methods of `output`, and the files that `DataBrowserAPI.code` gives. Each run remembers what they were, and the workspace compares
# them again after each new method and each change of such a file:
#
# ```text
#     a run ──▶ made_from: the code now ──▶ views.made
#     Revise loads an edit, a method in the REPL, a saved file ──▶ check_outputs!: made_from differs ──▶ a new revision of the output, or `behind`
# ```

"""
    made_from(workspace, view::AbstractView)

A value that is another one when `output` can give something else for `view`, although its items and states are the same. The default follows the methods of `output` for the type of
the view, with all that they call, and the files that [`DataBrowserAPI.code`](@ref) gives. A view type whose output runs other code, such as a plot of the project, has a method of its own.
"""
function made_from(workspace::Workspace, view::AbstractView)
    (; hash, objects) = code_revision(code_roots(workspace.project, Tuple{typeof(view_output),OutputOf{typeof(view)}}, view_output))
    return hash, objects, file_versions(workspace, view)
end
# A code view follows the code that it shows as its input.
made_from(::Workspace, ::CodeView) = nothing

file_versions(workspace::Workspace, view::AbstractView) =
    [read_file(workspace, file, 0).version for file in map(whole_file, DataBrowserAPI.code(workspace, view)) if file !== nothing]

# Code that fails gives its error, so that a repair counts as a change.
code_now(workspace::Workspace, view::AbstractView) = try
    Base.invokelatest(made_from, workspace, view)
catch error
    sprint(showerror, error)
end

output_revision(views::Views, x::AbstractString)::Int = get(views.revisions, string(ViewAddress(x, :output)), 0)

# Remember what the output of the view `x` is made from, as `view` runs. The first run at a revision counts: a later one could hide a change that the windows have not heard of.
function remember_code!(workspace::Workspace, x::AbstractString, view::AbstractView)::Nothing
    views = workspace.views
    at = @lock views.lock output_revision(views, x)
    first(@lock views.lock get(views.made, x, (-1, nothing))) == at && return nothing
    code_places(workspace, x, view)
    now = code_now(workspace, view)
    @lock views.lock haskey(views.views, x) && (views.made[x] = (at, now))
    return nothing
end

# Give the output of each view a new revision if its code changed since it ran. A view in the mode `single` is behind then.
function check_outputs!(workspace::Workspace)::Nothing
    views = workspace.views
    latest = @lock views.lock [(x, at, ran(views, x)) for (x, (at, _)) in views.made if output_revision(views, x) == at]
    for (x, at, view) in latest
        now = code_now(workspace, view)
        @lock views.lock begin
            known = get(views.made, x, nothing)
            known !== nothing && first(known) == at == output_revision(views, x) && !isequal(last(known), now) && raise_output!(workspace, x; other=true)
        end
    end
    notify(views.event)
    return nothing
end
# The view `x` as it last ran. The caller holds the lock of the views.
function ran(views::Views, x::AbstractString)::AbstractView
    held = holding(views, x)
    return held === nothing || held.last === nothing ? plain_view(views, x) : held.last
end

"""
    change_shown!(change, workspace, x) -> Pair{Int,Int}

Call `change()`, which changes states or the code of the view `x` in a way that the window that calls it shows already, as an edit in the plot editor does. The answer holds the revision of
the output before and after: a window that showed the first one shows the second one too, and the other windows read the output again. A view that is behind stays behind.
"""
function change_shown!(change, workspace::Workspace, x::AbstractString)::Pair{Int,Int}
    views = workspace.views
    return @lock views.lock begin
        held, before = holding(views, x), output_revision(views, x)
        current = held === nothing || held.last !== nothing && run_state(held) == "current"
        change()
        held !== nothing && current && change_run!(() -> (keep_run!(workspace, held, plain_view(views, x)); held.behind = false), views, x)
        current && raise!(views, string(ViewAddress(x, :output)))
        view = ran(views, x)
        code_places(workspace, x, view)
        views.made[x] = (output_revision(views, x), code_now(workspace, view))
        notify(views.event)
        before => output_revision(views, x)
    end
end

# The three messages that say when a view runs. A type of view can have methods of its own for them.
receive(workspace, ::Union{AbstractView,AbstractDataView}, window, ::Run) = start_run!(workspace, window.view)
receive(workspace, ::Union{AbstractView,AbstractDataView}, window, ::Start) = write_mode!(workspace, window.view, "continuous")
receive(workspace, ::Union{AbstractView,AbstractDataView}, window, ::Stop) = stop_run!(workspace, window.view)

# Write the mode of the view `x`.
function write_mode!(workspace::Workspace, x::String, mode::String)::Nothing
    views = workspace.views
    ## Whether the items that a view shows when it stops are computed or failed. Otherwise the view is behind at once.
    ready = mode == "continuous" || all(is_settled(workspace), input_ids(workspace, current_view(workspace, x)))
    @lock views.lock begin
        run_part(views, x).mode == mode && return nothing
        change_run!(views, x) do
            address = string(ViewAddress(x, :run))
            if mode == "single"
                views.values[address] = mode
                held = views.held[x] = Held()
                keep_run!(workspace, held, plain_view(views, x))
                ## The windows show the result of the continuous run.
                held.shown = true
                held.other = held.behind = !ready
            else
                ## `continuous` is the default.
                delete!(views.values, address)
                delete!(views.held, x)
                raise_output!(workspace, x)
            end
        end
        raise!(views, string(ViewAddress(x, :view)))
        views.unsaved = true
    end
    notify(views.event)
    notify(views.changed)
    return nothing
end

# Compute the output of the view `x` once. The task that it gives ends when the items have their data and the windows show the new output.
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
            wait_settled(workspace, input_ids(workspace, taken))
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

input_ids(workspace::Workspace, view::AbstractView)::Vector{String} = String[id for (; value) in view_fields(view) if value isa ViewInput for id in items(workspace, value)]
is_settled(workspace::Workspace) = id -> !haskey(workspace, id) || readiness(workspace, id) in (CURRENT, FAILED)

# Wait until each of the items `ids` is computed or failed.
function wait_settled(workspace::Workspace, ids::Vector{String})::Nothing
    settled = is_settled(workspace)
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

# End what the view `x` runs. After the continuous run, its windows keep what they show. After a single run that has not ended, they keep the result before it, and the view is behind.
# TODO: Julia can't end a function that computes without a pause. If the code of the view already runs, it runs to its end, and its result is left out.
function stop_run!(workspace::Workspace, x::String)::Nothing
    views = workspace.views
    @lock(views.lock, is_single(views, x)) || return write_mode!(workspace, x, "single")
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
    RunStopped(view)

The error of a read of the output of the view with the id `view` when a `Stop` came while its code ran.
"""
struct RunStopped <: Exception
    view::String
end
Base.showerror(io::IO, error::RunStopped) = print(io, "The view '", error.view, "' was stopped before it had a result")

# Call `f()`, which runs the code of the view `x`, and give its result, or `nothing` if a `Stop` or another run came in the meantime.
# A view in the mode `single` is `running` meanwhile.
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

# Whether the windows show a result of the last run, and another part of it computed now would come from other data or code. The caller holds the lock of the views.
is_mixed(workspace::Workspace, held::Held)::Bool = held.shown && (held.other || last(snapshot(workspace, held.last)) != held.stamp)

# The output of a view in the mode `single`, from its last run: `given` makes the view with the values of the states that the reader gives. If that part would not
# match what the windows show, the view runs first, unless `renew` is false.
function held_output(given, workspace::Workspace, x::AbstractString, held::Held; renew::Bool=true)
    views = workspace.views
    if held.last === nothing
        @lock(views.lock, held.waiting) || start_run!(workspace, x)
        waited(() -> held.last !== nothing || !held.waiting, workspace)
    end
    ran, results = @lock views.lock (held.last, held.results)
    ran === nothing && error("The view '$x' has not run yet")
    view = given(ran)
    key = repr(view)
    @lock views.lock begin
        at = findfirst(found -> first(found) == key, results)
        at === nothing || return safe_copy(last(results[at]))
    end
    if renew && @lock views.lock held.last === ran && is_mixed(workspace, held)
        @lock(views.lock, held.waiting) || start_run!(workspace, x)
        waited(() -> !held.waiting, workspace)
        return held_output(given, workspace, x, held; renew=false)
    end
    found = run_code(() -> compute(workspace, x, view), workspace, x)
    if found === nothing
        @lock(views.lock, held.last === ran && !held.waiting) && throw(RunStopped(x))
        return held_output(given, workspace, x, held; renew)
    end
    ## The result of an earlier run does not belong to the present one.
    @lock views.lock if held.last === ran
        held.shown = true
        shares_output(view) && push!(results, key => something(found))
        length(results) > KEPT_OUTPUTS && popfirst!(results)
    end
    shares_output(view) || return something(found)
    return safe_copy(something(found))
end
