# # When a view runs
#
# Three messages say when the output of a view is computed (see [`Messages.jl`](Messages.md)). A view takes them if its type has methods of `receive` for them, as a plot does, which
# call the functions below. Any other view is always in the mode `continuous`. `Start` and `Stop` change the *mode* of a view:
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
# The mode and how far the view is have the address `views/<view id>/run`:
#
# ```text
#     read(workspace, "views/<view id>/run")    (; mode = "single", state = "behind")
#
#     state    current    the result has everything that changed; always so in the mode `continuous`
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
#                ── gives `views/<view id>/output` a new revision ──▶ each window reads the output, which runs the code
# ```
#
# A code view shows the latest code in both modes. Its runs give the values of its variables (see [`Variables.jl`](Variables.md)), or are those of a script (see
# [`Scripts.jl`](Scripts.md)).
#
# TODO: an input that follows a value, such as the output of another view, has no frozen copy. A window that reads the view with other values of its
# states than before, such as other rows, gets a result of the latest value.
# TODO: a change of the tags of an item does not make a view behind.
# TODO: when the workspace opens again, a view in the mode `single` runs once for its first window, because its last result is not saved.

const MODES = ("continuous", "single")

# What the workspace keeps of the view `x` in the mode `single`, or `nothing` in the mode `continuous` and for a code view, whose output is always the latest. The caller holds the lock of the views.
single_runs(views::Views, x::AbstractString)::Union{Nothing,ViewRuns} =
    is_single(views, x) && keeps_output(views.views[x]) ? get!(views.runs, String(x)) do
        ## A view without a run is behind, as after the workspace opened again.
        runs = ViewRuns()
        runs.behind = true
        runs
    end : nothing
# Whether the mode of the view holds back its output. That of a code view holds back only the values in it: the code is always the latest.
keeps_output(::PlacedView) = true
keeps_output(::PlacedView{CodeView}) = false
function is_single(views::Views, x::AbstractString)::Bool
    mode, runs = get(views.values, string(ViewAddress(x, :run)), ""), get(views.runs, x, nothing)
    ## A script runs at each save only when someone chose so.
    return haskey(views.views, x) && (mode == "single" || mode != "continuous" && runs !== nothing && runs.script !== nothing)
end

run_state(::Nothing) = "current"
run_state(runs::ViewRuns) = runs.waiting || runs.computing > 0 ? "running" : runs.behind ? "behind" : "current"
run_status(views::Views, x::AbstractString) =
    (; mode=is_single(views, x) ? "single" : "continuous", state=run_state(something(single_runs(views, x), get(views.runs, x, nothing), Some(nothing))))

# Forget the runs of the view `x`, as when it leaves or shows something else. A script that runs ends before its next statement.
end_runs!(views::Views, x::AbstractString)::Nothing = (haskey(views.runs, x) && (pop!(views.runs, x).run_number += 1); nothing)

# Change what the view `x` keeps, and give `views/<x>/run` a new revision if it reads otherwise then. The caller holds the lock of the views.
function change_run!(change, views::Views, x::AbstractString)
    before = run_status(views, x)
    result = change()
    run_status(views, x) == before || (raise!(views, string(ViewAddress(x, :run))); notify(views.event))
    return result
end

# `view` with the items that its inputs hold now, as a run that has no outputs yet. The caller holds the lock of the views.
function LastRun(workspace::Workspace, view::AbstractView)::LastRun
    stamp = hash(:LastRun)
    values = map(view_fields(view)) do (; value)
        value isa ViewInput || return value
        follows = followed_value(workspace.view_table, value) !== nothing
        stamp = hash(follows ? origin(workspace.view_table, workspace, value) : revision(workspace, items(workspace, value)), stamp)
        return follows ? value : ViewInput(item_address.(items(workspace, value)))
    end
    return LastRun(with_fields(view, values), stamp, Dict())
end
state_values(view::AbstractView)::Vector{Any} = Any[field.value for field in view_fields(view) if is_state(field)]

# Something that the output of the view `x` comes from changed. A view in the mode `continuous` gets a new revision of its output, and the answer
# is `true`. In the mode `single`, the view compares its items and states with those of its last run, and is behind if one differs. With `needs_run`, it is behind until its next run,
# as after a change of its code (see `check_outputs!`).
function raise_output!(workspace::Workspace, x::AbstractString; needs_run::Bool=false)::Bool
    views = workspace.view_table
    @lock views.lock begin
        runs = single_runs(views, x)
        runs === nothing && (raise!(views, string(ViewAddress(x, :output))); return true)
        runs.last === nothing || change_run!(() -> compare!(workspace, x, runs; needs_run), views, x)
        return false
    end
end
function compare!(workspace::Workspace, x::AbstractString, runs::ViewRuns; needs_run::Bool=false)::Nothing
    runs.needs_run |= needs_run
    views, last = workspace.view_table, runs.last
    now = LastRun(workspace, view_for_output(views, x))
    runs.behind = runs.needs_run || now.stamp != last.stamp ||
        !isequal(state_values(now.view), state_values(last.view))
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
    made_from(workspace, view::AbstractView, placed)

A value that is another one when `output` can give something else for `view`, although its items and states are the same. `placed` is the view in the workspace, with its inputs. The default follows the methods of `output` for the type of
the view, with all that they call, and the files that [`DataBrowserAPI.code`](@ref) gives. A view type whose output runs other code, such as a plot of the project, has a method of its own.
"""
function made_from(workspace::Workspace, view::AbstractView, placed)
    roots = code_roots(workspace.project, Tuple{typeof(view_output),OutputOf{typeof(placed)}}, view_output)
    (; hash, objects) = code_revision([roots; [f for given in running_code(workspace, placed) if given isa CodeFunction for f in functions_of(workspace, given)]])
    return hash, objects, file_versions(workspace, placed)
end
# A code view follows the code that it shows as its input.
made_from(::Workspace, ::CodeView, _) = nothing

# The versions of the files whose code `view` runs, each with the value that the user tries in it.
file_versions(workspace::Workspace, view::PlacedView) =
    [text_version(tried_text(workspace, file)) for file in map(whole_file, code_of(workspace, view)) if file !== nothing]

# Code that fails gives its error, so that a repair counts as a change.
code_now(workspace::Workspace, view::AbstractView) = try
    Base.invokelatest(made_from, workspace, view.view, view)
catch error
    sprint(showerror, error)
end

output_revision(views::Views, x::AbstractString)::Int = get(views.revisions, string(ViewAddress(x, :output)), 0)

# Remember what the output of the view `x` is made from, as `view` runs. The first run at a revision counts: a later one could hide a change that the windows have not heard of.
function remember_code!(workspace::Workspace, x::AbstractString, view::AbstractView)::Nothing
    views = workspace.view_table
    at = @lock views.lock output_revision(views, x)
    first(@lock views.lock get(views.made, x, (-1, nothing))) == at && return nothing
    code_places(workspace, x, view)
    now = code_now(workspace, view)
    @lock views.lock haskey(views.views, x) && (views.made[x] = (at, now))
    return nothing
end

# Give the output of each view a new revision if its code changed since it ran. A view in the mode `single` is behind then.
function check_outputs!(workspace::Workspace)::Nothing
    views = workspace.view_table
    renew_views!(workspace)
    ## An edit can give `output` other arguments, which are the inputs of the view.
    @lock views.lock for (x, view) in views.views
        given = [name => get(Dict(view.inputs), name, unset(T)) for (name, T) in view_inputs(typeof(view.view))]
        first.(given) == first.(view.inputs) || place_view!(workspace, x, with_inputs(view, given))
    end
    latest = @lock views.lock [(x, at, ran(views, x)) for (x, (at, _)) in views.made if output_revision(views, x) == at]
    for (x, at, view) in latest
        now = code_now(workspace, view)
        @lock views.lock begin
            known = get(views.made, x, nothing)
            known !== nothing && first(known) == at == output_revision(views, x) && !isequal(last(known), now) && raise_output!(workspace, x; needs_run=true)
        end
    end
    notify(views.event)
    return nothing
end
# An edit of the fields of a struct makes a new type with the same name. Give each view of the old type the new one, with its input and the values of its states. A load of a file in
# progress ends first, since Julia has only some of its methods until then.
function renew_views!(workspace::Workspace)::Nothing
    views = workspace.view_table
    @lock Revise.revise_lock begin
        edited = @lock views.lock [x => stored(workspace, x) for (x, view) in views.views if is_replaced(typeof(view.view))]
        isempty(edited) && return nothing
        ## A kept output has a key with the text of its view, which can be the same for both types.
        onbookkeeper(() -> foreach(((x, _),) -> foreach(c -> forget_output!(workspace, c), pop!(views.kept, x, ComputationKey[])), edited), workspace)
        ## The load can have ended after this task started, and the new type is in the latest world only.
        foreach(((x, entry),) -> Base.invokelatest(setindex!, workspace.views, entry, x), edited)
    end
    return nothing
end
# Whether the name of the type `T` now stands for another type.
is_replaced(T::Type)::Bool = Base.invokelatest(isdefined, parentmodule(T), nameof(T)) && Base.invokelatest(getglobal, parentmodule(T), nameof(T)) !== Base.typename(T).wrapper
# The view `x` as it last ran. The caller holds the lock of the views.
function ran(views::Views, x::AbstractString)::AbstractView
    runs = single_runs(views, x)
    return runs === nothing || runs.last === nothing ? view_for_output(views, x) : runs.last.view
end

"""
    change_shown!(change, workspace, x) -> Pair{Int,Int}

Call `change()`, which changes states or the code of the view `x` in a way that its windows show already, as an edit in the plot editor does. The answer holds the revision of
the output before and after: windows that showed the first one show the second one too, and everything else that follows the output reads it again. A view that is behind stays behind.
"""
function change_shown!(change, workspace::Workspace, x::AbstractString)::Pair{Int,Int}
    views = workspace.view_table
    return @lock views.lock begin
        runs, before = single_runs(views, x), output_revision(views, x)
        current = runs === nothing || runs.last !== nothing && run_state(runs) == "current"
        change()
        runs !== nothing && current && change_run!(() -> (runs.last = LastRun(workspace, view_for_output(views, x)); runs.behind = false), views, x)
        current && raise!(views, string(ViewAddress(x, :output)))
        view = ran(views, x)
        code_places(workspace, x, view)
        views.made[x] = (output_revision(views, x), code_now(workspace, view))
        notify(views.event)
        before => output_revision(views, x)
    end
end

# Write the mode of the view `x`. A code view has a method of its own.
write_mode!(workspace::Workspace, x::String, mode::String)::Nothing = write_mode!(workspace, declared(workspace, x), x, mode)
function write_mode!(workspace::Workspace, ::AbstractView, x::String, mode::String)::Nothing
    ## Whether the items that a view shows when it stops are computed or failed. Otherwise the view is behind at once.
    ready = mode == "continuous" || all(is_settled(workspace), input_ids(workspace, current_view(workspace, x)))
    outputs, at = mode == "single" ? current_outputs(workspace, x) : (nothing, 0)
    views = workspace.view_table
    return change_mode!(workspace, x, mode) do address
        if mode == "single"
            views.values[address] = mode
            runs = views.runs[x] = ViewRuns()
            runs.last = LastRun(workspace, view_for_output(views, x))
            get(views.revisions, string(ViewAddress(x, :output)), 0) == at && merge!(runs.last.outputs, outputs)
            runs.needs_run = runs.behind = !ready
        else
            ## `continuous` is the default.
            delete!(views.values, address)
            delete!(views.runs, x)
            raise_output!(workspace, x)
        end
    end
end
# Call `change` with the address of the mode of the view `x`, if the mode is another one than `mode`, and tell the windows and the file of the views.
function change_mode!(change, workspace::Workspace, x::String, mode::String)::Nothing
    views = workspace.view_table
    @lock views.lock begin
        run_status(views, x).mode == mode && return nothing
        change_run!(() -> change(string(ViewAddress(x, :run))), views, x)
        raise!(views, string(ViewAddress(x, :view)))
        views.unsaved = true
    end
    notify(views.event)
    notify(views.changed)
    return nothing
end

# The outputs of the view `x` that the workspace has for its present code and items, by the values of the states, with the revision of the address of the output.
# So a view that stops shows what it showed, also when its code changes before the next read.
function current_outputs(workspace::Workspace, x::AbstractString)
    views, catalog = workspace.view_table, workspace.catalog
    at = @lock views.lock get(views.revisions, string(ViewAddress(x, :output)), 0)
    stored = onbookkeeper(workspace) do
        [state_values(catalog.computation[c].args[1].view) => Stored(workspace, c) for c in get(views.kept, x, ComputationKey[])
         if catalog.kind[c] == EVALUATE && catalog.state[c] == COMPUTED && revision(workspace, c) == catalog.revision[c]]
    end
    return Dict{Vector{Any},Any}(key => fetch_argument(workspace, value) for (key, value) in stored), at
end

# Compute the output of the view `x` once. The task that this function gives ends when the items have their data. From then on, a read of the output runs the code with them.
function start_run!(workspace::Workspace, x::AbstractString)::Task
    views = workspace.view_table
    runs, number, taken = @lock views.lock begin
        runs = single_runs(views, x)
        runs === nothing || change_run!(() -> (runs.waiting = true; runs.computing = 0; runs.run_number += 1), views, x)
        runs === nothing ? (raise_output!(workspace, x); (runs, 0, nothing)) : (runs, runs.run_number, LastRun(workspace, view_for_output(views, x)).view)
    end
    notify(views.event)
    return errormonitor(Threads.@spawn if runs !== nothing
        ready = false
        try
            check_code!(workspace)
            wait_settled(workspace, input_ids(workspace, taken))
            ready = true
        finally
            @lock views.lock runs.run_number == number && single_runs(views, x) === runs && change_run!(views, x) do
                runs.waiting = false
                ## An error ended the wait: the view keeps the run before.
                runs.needs_run = runs.behind = !ready
                ready || return
                runs.last = LastRun(workspace, taken)
                compare!(workspace, x, runs)
                raise!(views, string(ViewAddress(x, :output)))
            end
            notify(views.event)
            @lock workspace.item_table.lock notify(workspace.item_table.published)
        end
    end)
end

input_ids(workspace::Workspace, view::AbstractView)::Vector{String} = String[id for (; value) in view_fields(view) if value isa ViewInput for id in items(workspace, value)]
is_settled(workspace::Workspace) = id -> !haskey(workspace.items, id) || readiness(workspace, id) in (CURRENT, FAILED)

# Wait until each of the items `ids` is computed or failed. An item that leaves the workspace, or a workspace that closes, ends the wait for it.
function wait_settled(workspace::Workspace, ids::Vector{String})::Nothing
    waiting = filter(!is_settled(workspace), ids)
    ## An item without a value yet and a lost source item throw here; the others are still asked for.
    quietly(f) = try f() catch error; error isa InterruptException && rethrow() end
    quietly(() -> onbookkeeper(() -> foreach(x -> quietly(() -> request_items!(workspace, [x])), waiting), workspace))
    foreach(x -> quietly(() -> wait_processed(workspace, [x])), waiting)
    return nothing
end

# End what the view `x` runs. After the continuous run, its windows keep what they show, and still show the result of the code that runs already. After a single run that
# has not ended, they keep the result before it, and the view is behind.
# TODO: Julia can't end a function that computes without a pause. If the code of the view already runs, it runs to its end, and its result is left out.
function stop_run!(workspace::Workspace, x::String)::Nothing
    views = workspace.view_table
    @lock(views.lock, is_single(views, x)) || return write_mode!(workspace, x, "single")
    @lock views.lock begin
        runs = single_runs(views, x)
        runs === nothing || run_state(runs) != "running" || change_run!(views, x) do
            runs.run_number += 1
            runs.waiting, runs.computing, runs.needs_run, runs.behind = false, 0, true, true
        end
    end
    @lock workspace.item_table.lock notify(workspace.item_table.published)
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
    views = workspace.view_table
    runs, number = @lock views.lock begin
        runs = single_runs(views, x)
        runs === nothing || change_run!(() -> runs.computing += 1, views, x)
        runs, runs === nothing ? 0 : runs.run_number
    end
    runs === nothing && return Some(f())
    try
        result = f()
        return @lock(views.lock, runs.run_number == number) ? Some(result) : nothing
    finally
        @lock views.lock runs.run_number == number && change_run!(() -> runs.computing -= 1, views, x)
    end
end

"""
    view_to_run(workspace, x) -> Union{Nothing,AbstractView}

Internal. The view `x` as its code should take it: with its present states, or in the mode `single` with the items and the states of its last run. The answer is `nothing` when such a view had no run
yet; its first run then starts, and gives the address of the output a new revision at its end.
"""
function view_to_run(workspace::Workspace, x::AbstractString)::Union{Nothing,AbstractView}
    views = workspace.view_table
    @lock views.lock begin
        runs = single_runs(views, x)
        runs === nothing && return current_view(views, x)
        runs.last === nothing || return with_states(field -> copy_state(field.value), runs.last.view)
        runs.waiting && return nothing
    end
    start_run!(workspace, x)
    return nothing
end

# The output of a view in the mode `single`, from its last run: `given` makes the view with the values of the states that the reader gives.
function last_output(given, workspace::Workspace, x::AbstractString, runs::ViewRuns)
    views = workspace.view_table
    if runs.last === nothing
        @lock(views.lock, runs.waiting) || start_run!(workspace, x)
        waited(() -> runs.last !== nothing || !runs.waiting, workspace)
    end
    last = @lock views.lock runs.last
    last === nothing && error("The view '$x' has not run yet")
    view = given(last.view)
    key = state_values(view)
    @lock views.lock haskey(last.outputs, key) && return safe_copy(last.outputs[key])
    found = run_code(() -> compute(workspace, x, view), workspace, x)
    if found === nothing
        @lock(views.lock, runs.last === last && !runs.waiting) && throw(RunStopped(x))
        return last_output(given, workspace, x, runs)
    end
    shares_output(view) || return something(found)
    @lock views.lock last.outputs[key] = something(found)
    return safe_copy(something(found))
end
