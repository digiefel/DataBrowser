# # Running the code of a view
#
# A view that runs code of the project, such as a plot, has a *mode*, which says when that code runs:
#
# ```text
#     continuous    a change ──▶ the code runs ──▶ the view shows the new result
#     single        a change ──▶ the view is behind ──▶ run!(view) ──▶ the code runs ──▶ the view shows the new result
# ```
#
# A change is anything that the result comes from: the code, the items selected, their data, or a state of the view. A view in the
# mode `single` keeps all of them as they were at its last run, so its result stays whole: the figure never shows new items with old code.
#
# The mode and how far the view is have the address `view/<view id>/run`:
#
# ```text
#     read(workspace, "view/<view id>/run")               (; mode = "single", state = "behind")
#     write!(workspace, "view/<view id>/run", "single")   waits for `run!` from now on
#     write!(workspace, "view/<view id>/run", "continuous")
#
#     state    current    the result has everything that changed
#              behind     something changed since the last run
#              running    the last `run!` waits for its items, or its code runs
# ```
#
# The state follows the values themselves. If the user selects other items and then the earlier ones again, the view is current again.
#
# ## What one run does
#
# ```text
#     run!(view) ── takes the ids of the items and the states of the view
#                ── waits until each of these items is computed, or failed          the view shows its old result
#                ── keeps them as those of the last run
#                ── gives `view/<view id>/output` a new revision ──▶ each window reads the output, which runs the code
# ```
#
# TODO: an input that follows a value, such as the output of another view, has no frozen copy. A window that reads the view with other values of its
# states than before, such as other rows, gets a result of the latest value.
# TODO: a change of the tags of an item does not make a view behind.
# TODO: when the workspace opens again, a view in the mode `single` runs once for its first window, because its last result is not saved.

const MODES = ("continuous", "single")

"""
    runs_code(view) -> Bool

Internal. Whether `view` runs code of the project or of a package on its items, and so has a mode and the address `view/<view id>/run`.
A tree or a table that comes with DataBrowser always shows the latest items. A [`CodeView`](@ref) always shows the latest code, and its mode covers the values of its
variables (see [`Variables.jl`](Variables.md)), or the script that it shows (see [`Scripts.jl`](Scripts.md)).
"""
runs_code(::AbstractView) = true
runs_code(::Union{TreeView,MetadataTable,ClientView}) = false
runs_code(x::OnItems) = runs_code(x.view)
runs_code(::AbstractDataView) = true
runs_code(::Union{SmartView,TableView,ImageView,TextView,PageView,StructureView}) = false

# What the view `x` keeps of its last run, or `nothing` in the mode `continuous`, and for a code view, whose code stays the latest. The caller holds the lock of the views.
holding(views::Views, x::AbstractString)::Union{Nothing,Held} =
    is_single(views, x) && !(views.views[x] isa CodeView) ? get!(Held, views.held, String(x)) : nothing
function is_single(views::Views, x::AbstractString)::Bool
    mode = get(views.values, string(ViewAddress(x, :run)), "")
    ## A script runs at each save only when someone chose so.
    return haskey(views.views, x) && (mode == "single" || mode != "continuous" && haskey(views.scripts, x))
end

run_state(::Nothing) = "current"
run_state(held::Held) = held.waiting || held.working > 0 ? "running" : held.behind ? "behind" : "current"
run_part(views::Views, x::AbstractString) = (; mode=is_single(views, x) ? "single" : "continuous", state=get(views.views, x, nothing) isa CodeView ? values_state(views, x) : run_state(holding(views, x)))
function values_state(views::Views, x::AbstractString)::String
    watched, script = views.watched, get(views.scripts, x, nothing)
    (script !== nothing && script.running || get(watched.working, x, 0) > 0) && return "running"
    return script !== nothing && script.behind || x in watched.waiting ? "behind" : "current"
end

# Change what the view `x` keeps, and give `view/<x>/run` a new revision if it reads otherwise then. The caller holds the lock of the views.
function change_run!(change, views::Views, x::AbstractString)
    before = run_part(views, x)
    result = change()
    run_part(views, x) == before || (raise!(views, string(ViewAddress(x, :run))); notify(views.event))
    return result
end

# `view` with the items that its inputs hold now.
frozen(workspace::Workspace, view::AbstractView) = with_fields(view, [frozen_input(workspace, field.value) for field in view_fields(view)])
frozen_input(workspace::Workspace, input::ViewInput) = FixedItems(copy(items(workspace, input)))
frozen_input(::Workspace, input::FollowedValue) = input
frozen_input(::Workspace, value) = value

# A number that differs when the inputs or the states of `view`, as `frozen` gives it, differ, or the data of its items. The caller holds the lock of the views.
run_stamp(workspace::Workspace, view::AbstractView)::UInt =
    foldl((seed, field) -> input_stamp(workspace, field.value, seed), view_fields(view); init=hash(repr(view)))
input_stamp(workspace::Workspace, input::FixedItems, seed::UInt) = hash(revision(workspace, input.ids), seed)
input_stamp(workspace::Workspace, input::FollowedValue, seed::UInt) = hash(origin(workspace.views, workspace, input), seed)
input_stamp(::Workspace, _, seed::UInt) = seed

"""
    raise_output!(workspace, x; other=false) -> Bool

Internal. Something that the output of the view `x` comes from changed. A view in the mode `continuous` gets a new revision of its output, and the answer
is `true`. In the mode `single`, the view compares its inputs and states with those of its last run, and is behind if one differs. `other` says that
something else changed too, such as the code. The caller holds the lock of the views.
"""
function raise_output!(workspace::Workspace, x::AbstractString; other::Bool=false)::Bool
    views = workspace.views
    held = holding(views, x)
    held === nothing && (raise!(views, string(ViewAddress(x, :output))); return true)
    ## A run that waits compares at its end.
    held.waiting && !other || held.last === nothing || change_run!(() -> compare!(workspace, x, held; other), views, x)
    return false
end
function compare!(workspace::Workspace, x::AbstractString, held::Held; other::Bool=false)::Nothing
    held.other |= other
    held.behind = held.other || run_stamp(workspace, frozen(workspace, plain_view(workspace.views, x))) != held.last.stamp
    return nothing
end

"""
    behind!(workspace, x)

The result that the view `x` shows is older than the code or a file that makes it. A client calls this when it finds such a change itself, as a plot window
does. In the mode `continuous`, nothing happens.
"""
behind!(workspace::Workspace, x::AbstractString)::Nothing =
    @lock workspace.views.lock (holding(workspace.views, x) === nothing || raise_output!(workspace, x; other=true); nothing)

# The run of the view `x` with `view`, its states, and `taken`, the same view with its items. The caller holds the lock of the views.
LastRun(workspace::Workspace, view::AbstractView, taken::AbstractView) = LastRun(view, taken, run_stamp(workspace, taken), Dict{String,Any}())

"""
    shown!(workspace, x)

The result of the view `x` already has the present states of the view, as after an edit in the plot editor, which draws the edited plot itself. So these states do not
make the view behind. Its items stay those of the last run.
"""
function shown!(workspace::Workspace, x::AbstractString)::Nothing
    views = workspace.views
    @lock views.lock begin
        held = holding(views, x)
        held === nothing || held.waiting || held.last === nothing || change_run!(views, x) do
            taken, view = held.last.taken, plain_view(views, x)
            ## The data of the items can be another one since the run.
            held.other |= run_stamp(workspace, taken) != held.last.stamp
            inputs = Dict(field.name => field.value for field in view_fields(taken) if field.role === :input)
            taken = with_fields(view, [get(inputs, field.name, field.value) for field in view_fields(view)])
            held.last = LastRun(workspace, view, taken)
            compare!(workspace, x, held)
        end
    end
    return nothing
end

# Write the mode of the view `x`. A view that gets the mode `single` runs once, so that it has a result to keep.
function write_mode!(workspace::Workspace, x::String, mode)::Nothing
    mode in MODES || throw(ArgumentError("The mode of a view is one of $(join(MODES, " and ")), not $(repr(mode))"))
    views, address = workspace.views, string(ViewAddress(x, :run))
    values_alone = @lock views.lock views.views[x] isa CodeView
    shown = script(workspace, x)
    @lock views.lock begin
        run_part(views, x).mode == mode && return nothing
        change_run!(views, x) do
            if mode == "continuous"
                shown !== nothing ? (views.values[address] = mode; shown.stopped = false) : delete!(views.values, address)
                delete!(views.held, x)
                raise_output!(workspace, x)
            else
                views.values[address] = "single"
            end
            ## A value that waits is asked for again.
            values_alone && (delete!(views.watched.waiting, x); raise!(views, string(ViewAddress(x, :output))))
        end
        raise!(views, string(ViewAddress(x, :view)))
        views.unsaved = true
    end
    notify(views.event)
    notify(views.changed)
    mode == "single" && !values_alone && errormonitor(Threads.@spawn run!(ViewHandle(workspace, x)))
    return nothing
end

# The items in the inputs of `view`, as `frozen` gives it.
frozen_ids(workspace::Workspace, view::AbstractView)::Vector{String} =
    String[id for field in view_fields(view) if field.value isa FixedItems for id in field.value.ids if haskey(workspace, id)]
# Whether the item `id` is computed, or failed.
settled(workspace::Workspace, id::AbstractString)::Bool = !haskey(workspace, id) || readiness(workspace, id) in (CURRENT, FAILED)

"""
    run!(view::ViewHandle)

Run the code of `view` on its present items, with its present states. The call returns when the view has the data of these items; a window that shows the view then draws
the new result, and `output(view)` gives it. A view in the mode `single` shows its last result until someone calls `run!`:

```julia
view = views(workspace)["<view id>"]
write!(workspace, "view/<view id>/run", "single")       # keep this result, whatever changes
select!(views(workspace)["<tree id>"], ["<item id>"])
read(workspace, "view/<view id>/run").state             # "behind"
run!(view)                                              # show the items selected now
write!(workspace, "view/<view id>/run", "continuous")   # follow each change again
```

For a [`CodeView`](@ref), `run!` runs the functions once more whose variables it shows, and returns when it has their values. When the code view shows a script, `run!` runs the
whole script (see [`Scripts.jl`](Scripts.md)).

[`stop!`](@ref) ends a run. In the mode `continuous`, the code runs at each change, and `run!` runs it once more.
"""
function run!(view::ViewHandle)::Nothing
    workspace, x = view.workspace, view.id
    views = workspace.views
    check_mode(views, x)
    shown = script(workspace, x)
    shown === nothing || return run_script!(workspace, x, shown)
    @lock(views.lock, views.views[x] isa CodeView) && return run_values!(workspace, x)
    started = @lock views.lock begin
        held = holding(views, x)
        if held === nothing
            raise_output!(workspace, x)
            nothing
        else
            next = plain_view(views, x)
            change_run!(() -> (held.waiting = true; held.working = 0), views, x)
            (held, held.number += 1, next, frozen(workspace, next))
        end
    end
    notify(views.event)
    started === nothing && return nothing
    held, number, next, taken = started
    ready = false
    try
        check_code!(workspace)
        wait_settled(() -> held.number == number, workspace, frozen_ids(workspace, taken))
        ready = true
    finally
        @lock views.lock held.number == number && holding(views, x) === held && change_run!(views, x) do
            held.waiting = false
            ## An error or Ctrl+C ended the wait: the view keeps the run before.
            ready || (held.behind = held.other = true; return)
            held.before, held.last, held.other = held.last, LastRun(workspace, next, taken), false
            compare!(workspace, x, held)
            raise!(views, string(ViewAddress(x, :output)))
        end
        notify(views.event)
    end
    return nothing
end

# Ask for the items `ids`, and wait until each is computed or failed, or until `wanted()` is false.
function wait_settled(wanted, workspace::Workspace, ids::Vector{String})::Nothing
    catalog = workspace.catalog
    while wanted()
        open = filter(id -> !settled(workspace, id), ids)
        isempty(open) && return nothing
        latest = onbookkeeper(workspace) do
            request_items!(workspace, filter(id -> !settled(workspace, id), open))
            [catalog.ids[id] for id in open]
        end
        ## A later version of an item that nothing asks for yet is asked for in the next round.
        waited(workspace) do
            !wanted() || all(n -> done(catalog, catalog.versions.latest[n]), latest) || !all(n -> asked(catalog, catalog.versions.latest[n]), latest)
        end
    end
    return nothing
end

"""
    stop!(view::ViewHandle)

End the run of `view` that [`run!`](@ref) started. The view keeps the result that it had, and is behind.

TODO: Julia can't end a function that computes without a pause. If the code of the view already runs, it runs to its end, and the view leaves out its result.
"""
function stop!(view::ViewHandle)::Nothing
    workspace, x = view.workspace, view.id
    views = workspace.views
    check_mode(views, x)
    shown = script(workspace, x)
    if shown !== nothing
        @lock views.lock change_run!(() -> shown.running && (shown.number += 1; shown.running = false; shown.stopped = shown.behind = true), views, x)
        @lock views.lock raise!(views, string(ViewAddress(x, :output)))
        notify(views.event)
        return nothing
    end
    held = @lock views.lock views.views[x] isa CodeView ? held_view(views, x) : nothing
    held === nothing || return stop!(ViewHandle(workspace, held))
    @lock views.lock begin
        held = holding(views, x)
        held === nothing || run_state(held) != "running" || change_run!(views, x) do
            held.number += 1
            ## The code of a run that has its items may run already: the result of the run before it comes back.
            held.waiting || held.before === nothing || ((held.last, held.before) = (held.before, nothing))
            held.waiting, held.working, held.other, held.behind = false, 0, true, true
        end
    end
    @lock workspace.items.lock notify(workspace.items.published)
    return nothing
end

check_mode(views::Views, x::AbstractString) = @lock views.lock haskey(views.views, x) && runs_code(views.views[x]) ||
    error("The view '$x' runs no code of the project")

"""
    running(f, workspace, x) -> Union{Nothing,Some}

Call `f()`, which runs the code of the view `x`, and give its result, or `nothing` if [`stop!`](@ref) or another run came in the meantime.
A view in the mode `single` is `running` meanwhile. A plot window draws its figure so.
"""
function running(f, workspace::Workspace, x::AbstractString)
    views = workspace.views
    held, number = @lock views.lock begin
        held = holding(views, x)
        held === nothing || change_run!(() -> held.working += 1, views, x)
        held, held === nothing ? 0 : held.number
    end
    held === nothing && return Some(f())
    try
        result = f()
        return @lock views.lock held.number == number ? (held.before = nothing; Some(result)) : nothing
    finally
        @lock views.lock held.number == number && change_run!(() -> held.working -= 1, views, x)
    end
end

"""
    run_view(workspace, x) -> Union{Nothing,AbstractView}

The view `x` as its code should take it: with its present states, or in the mode `single` with the items and the states of its last run. The answer is `nothing` when such a view had no run
yet; its first run then starts, and gives the address of the output a new revision at its end.
"""
function run_view(workspace::Workspace, x::AbstractString)::Union{Nothing,AbstractView}
    views = workspace.views
    @lock views.lock begin
        held = holding(views, x)
        held === nothing && return current_view(views, x)
        held.last === nothing || return with_states(held.last.taken) do field
            is_client_state(held.last.taken, field.name) ? copy_state(views.values[field_address(x, field)]) : field.value
        end
        held.waiting && return nothing
    end
    errormonitor(Threads.@spawn run!(ViewHandle(workspace, String(x))))
    return nothing
end

# The error that the code of a view threw at its last run.
struct Threw
    error::Any
end

# The output of a view in the mode `single`, from its last run: `given` makes the view with the values of the states that the reader gives.
function held_output(given, workspace::Workspace, x::AbstractString, held::Held)
    views = workspace.views
    if held.last === nothing
        @lock(views.lock, held.waiting) || run!(ViewHandle(workspace, String(x)))
        waited(() -> held.last !== nothing || !held.waiting, workspace)
    end
    last, number = @lock views.lock (held.last, held.number)
    last === nothing && error("The view '$x' has not run yet")
    key = repr(given(last.view))
    found = @lock views.lock get(last.results, key, nothing)
    if found === nothing
        found = running(workspace, x) do
            try
                compute(workspace, x, given(last.taken))
            catch error
                Threw(error)
            end
        end
        if found === nothing
            ## Another run came in the meantime, or `stop!`, which brings back the result before.
            @lock(views.lock, held.last === last && !held.waiting) && error("The view '$x' was stopped before it had a result")
            return held_output(given, workspace, x, held)
        end
        found = something(found)
        @lock views.lock held.number == number && (last.results[key] = found)
    end
    found isa Threw && throw(found.error)
    return safe_copy(found)
end
