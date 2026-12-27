# # The values of the variables in a code view
#
# A code view shows the value that a variable got in the run that made what the user sees, so that they can look inside a computation. The value and the plot, or the
# value and the item, are two results of one run:
#
# ```text
#     view/plot/code ──────┐                      a click on `peak`, or a read of view/code/output/variables/2/peak
#                          ▼                        │
#     view/code: the functions `setup` and `draw`   ▼
#                                     `draw` gets a recorder ──▶ `draw` runs once more ──┬──▶ the figure in the plot window
#                                                                                        └──▶ 2/trace   a DataFrame
#                                                                                             2/peak    3.02
# ```
#
# Each later run of the plot gives the figure and the values again. The functions with a *recorder*, which keeps the values, are in [`Recorders.jl`](Recorders.md).
#
# ## Which run gives the values
#
# | The code view shows | The run |
# |:--|:--|
# | the code of a view, such as a plot | the last run of that view |
# | the same, with an input `items` of its own | a run for this code view, on those items |
# | the code of a data view | a run for this code view, on the first item that did not fail |
# | a script, a file that no other code loads | the last run of that script (see [`Scripts.jl`](Scripts.md)) |
# | another file | the last call of `read` or `process` behind the item in `items` that ran the function, or else the last run of an open view that did |
#
# For example, when `process` of a project makes the item `Star 04.csv`, and the user opens the file with `process` in a code view whose input `items` follows the
# selection, a click on a variable shows its value for `Star 04.csv`, and another one after the user selects another item. `helper` below has the values of its call
# from `process`:
#
# ```text
#     read(source, "Star 04.csv")  ──▶  process(raw) ──▶ helper(raw.y)  ──▶  the item `Star 04.csv`
# ```
#
# When the user asks for the first value of a function, its last run has none yet. Then the function runs once more: a view gets a new revision of its output, and for an item
# the workspace makes the call again and leaves its result out.
#
# ## Waiting for a run
#
# A value never starts a run that the user holds back (see [`Runs.jl`](Runs.md)). When the plot is in the mode `single`, the value reads "Waits for Run" until
# the plot runs. A code view has a mode of its own, which covers these values alone:
#
# ```text
#     plot          code view     after a click on a variable
#     continuous    continuous    the plot runs once, and gives the value
#     continuous    single        the value comes with the next run of the plot, or with `run!` of the code view
#     single        any           the value comes with `run!` of the plot or of the code view, which are the same then
# ```
#
# TODO: when a run calls a function several times, as `process` can call a helper, the values are those of the call that began last, and a loop leaves those of its last pass.
# TODO: the values stay in memory after the user hides the last variable, until the code view leaves or shows other code.
# TODO: the output of a data view runs at each read of a client, so its values come from a run of their own.

const WAITS = Failure("Waits for Run")

# A run of the code of the view `view` for the code view `code_view` alone.
struct OwnRun
    code_view::String
    view::String
end
# The run of the script that the code view `code_view` shows (see `Scripts.jl`).
struct ScriptRun
    code_view::String
end
# What a run made: an output of a view, by its id, the result of a computation, the values of a code view alone, or what a script gave.
const RunKey = Union{String,ComputationKey,OwnRun,ScriptRun}

"""
    recorded(f, workspace, run)

Give `f()`, which is the run `run`: the code of a view, with its id, or of a computation. If a code view asked for values of this run, keep them, and tell it.
"""
function recorded(f, workspace::Workspace, run::RunKey)
    views, watched = workspace.views, workspace.views.watched
    wanted, number = @lock views.lock (run in watched.runs, run_number(views, run))
    ## The code of an item can run during the run of a view that reads it.
    wanted || return RECORDING[] === nothing ? f() : with(f, RECORDING => nothing)
    return recording(f) do kept
        @lock views.lock run in watched.runs && run_number(views, run) == number && keep_recording!(views, run, kept)
        notify(views.event)
        @lock workspace.items.lock notify(workspace.items.published)
    end
end
# A run that `stop!` ended, or that another one replaced, has no result.
run_number(::Views, _) = 0
run_number(views::Views, x::String) = (held = holding(views, x); held === nothing ? 0 : held.number)

function keep_recording!(views::Views, run::RunKey, kept::Recording)::Nothing
    watched = views.watched
    watched.recordings[run] = kept
    asked = pop!(watched.asked, run, nothing)
    asked === nothing || (@atomic asked.done = true)
    for (x, wanted) in watched.wanted
        any(function_ -> run in function_.runs, values(wanted.functions)) || continue
        run isa OwnRun || raise!(views, string(ViewAddress(x, :output)))
        change_run!(() -> delete!(watched.waiting, x), views, x)
    end
    return nothing
end

# ## The functions of the code

# The view whose code the code view `view` shows, or `nothing` for a file.
function shown_view(view::CodeView)::Union{Nothing,String}
    address = view.code isa FollowedValue ? view_address(view.code.address) : nothing
    return address !== nothing && address.part === :code ? String(address.view) : nothing
end

# The functions of the code that `view` shows which run together with the function `key`, each with its methods, by their keys: `"2"` is the second function of the code of a view, and
# `"process"` the first function of this name in a file.
function functions_with(workspace::Workspace, view::CodeView, key::String)::Dict{String,Vector{Method}}
    shown = shown_view(view)
    if shown !== nothing
        code = methods_to_show(workspace, taken_view(workspace, shown, view.items))
        return Dict(string(number) => [place] for (number, place) in enumerate(code) if place isa Method)
    end
    path = view.code isa FollowedValue ? file_path(workspace, view.code.address) : nothing
    path === nothing && return Dict{String,Vector{Method}}()
    return Dict(f.key => f.methods for f in file_functions(path, Base.read(path, String)) if f.key == key)
end
# The runs that can give the values of the function with `methods`, the best one first.
function runs_of(workspace::Workspace, x::String, view::CodeView, methods::Vector{Method})::Vector{RunKey}
    shown = shown_view(view)
    if shown !== nothing
        alone = view.items !== nothing || @lock(workspace.views.lock, workspace.views.views[shown]) isa OnItems
        return RunKey[alone ? OwnRun(x, shown) : shown]
    end
    @lock(workspace.views.lock, haskey(workspace.views.scripts, x)) && return RunKey[ScriptRun(x)]
    ids = view.items === nothing ? String[] : items(workspace, view.items)
    return RunKey[behind(workspace, ids, first(methods)); views_that_run(workspace, x, first(methods))]
end
methods_to_show(workspace::Workspace, view::AbstractView) = Base.invokelatest(DataBrowserAPI.code, workspace, view)
# The view `x` as its last run took it, or with other items.
taken_view(workspace::Workspace, x::String, ::Nothing) = something(run_view(workspace, x), current_view(workspace, x))
taken_view(workspace::Workspace, x::String, items::ViewInput) = run_on(current_view(workspace, x), items)
# `view` with the items `items` in its first input.
function run_on(view::AbstractView, items::ViewInput)
    fields = view_fields(view)
    first_input = findfirst(field -> field.role === :input, fields)
    return with_fields(view, [i == first_input ? items : field.value for (i, field) in enumerate(fields)])
end

# Whether code with the revision `code` can call `method`.
calls_method(code::CodeRevision, method::Method)::Bool = (name = content(code_method(whole_method(method))).name; any(part -> first(part) == name, code.parts))

# The computations that made the first of the items `ids` and that can call `method`, the last one first. A failed one counts too, so that the user sees the values before the error.
function behind(workspace::Workspace, ids::Vector{String}, method::Method)::Vector{ComputationKey}
    (isempty(ids) || !haskey(workspace, first(ids))) && return ComputationKey[]
    wait_settled(() -> true, workspace, [first(ids)])
    return onbookkeeper(workspace) do
        catalog, found = workspace.catalog, ComputationKey[]
        c = catalog.versions.latest[catalog.ids[first(ids)]]
        while c != NO_COMPUTATION
            calls_method(code!(workspace, c).revision, method) && push!(found, c)
            v = catalog.kind[c] in (PROCESS, GROUP, MEMBER) ? catalog.argument[c] : NO_ITEM
            c = v == NO_ITEM ? NO_COMPUTATION : catalog.maker[v]
        end
        found
    end
end

# The views whose code can call `method`.
function views_that_run(workspace::Workspace, x::String, method::Method)::Vector{RunKey}
    declared = @lock workspace.views.lock [id => view for (id, view) in workspace.views.views if runs_code(view) && !(view isa CodeView)]
    found = RunKey[]
    for (id, view) in declared
        roots = Any[place for place in methods_to_show(workspace, current_view(workspace, id)) if place isa Method]
        isempty(roots) || calls_method(code_revision(roots), method) && push!(found, view isa OnItems ? OwnRun(x, id) : id)
    end
    return found
end

"""
    file_functions(path, text)

Internal. The functions of the file at `path` with the text `text` that Julia has loaded, each with a `key`, its `methods` and its `line` in the text, in the order of the text. The key is
the name of the function, with a number from the second one of this name on:

```text
    process(project, raw::Sweep) = ...                          process
    process(project, item::Trace) = ...                         process:2
    register_plot!(project, :trace; draw=function (data) ...)   draw
```
"""
function file_functions(path::AbstractString, text::AbstractString)
    methods = methods_in(path)
    isempty(methods) && return []
    parsed = JuliaSyntax.parseall(JuliaSyntax.SyntaxNode, text; ignore_errors=true, ignore_warnings=true)
    found, several = [], Dict{String,Int}()
    each_function(parsed, "function") do node, name, named
        line = first(node_lines(parsed.source, node))
        ## Julia gives a function without a name one that starts with `#`. Revise can evaluate such a function a second time to learn its signature, and there is no telling which
        ## of the two the project holds. So both count as this function.
        is_it(method) = (named ? String(method.name) == name : startswith(String(method.name), '#')) && takes_names(method, node) && last(CodeTracking.whereis(method)) == line
        its = filter(is_it, methods)
        isempty(its) && return
        n = several[name] = get(several, name, 0) + 1
        push!(found, (; key=n == 1 ? name : "$name:$n", methods=its, line, node, parsed.source))
        setdiff!(methods, its)
    end
    return found
end
# Call `f(node, name, named)` for each function of the code of `node` that is in no other function. `name` is its own name, or else what the code around it calls it.
function each_function(f, node, name::String)::Nothing
    kind = kind_of(node)
    if kind in ("function", "->", "do")
        own = name_of_function(node)
        f(node, something(own, name), own !== nothing)
        return nothing
    end
    (JuliaSyntax.is_leaf(node) || makes_function(node) || kind == "quote") && return nothing
    children = JuliaSyntax.children(node)
    kind == "=" && kind_of(children[1]) == "Identifier" && (name = string(children[1].val))
    foreach(child -> each_function(f, child, name), children)
    return nothing
end
function name_of_function(node)::Union{Nothing,String}
    signature = JuliaSyntax.children(node)[1]
    while !JuliaSyntax.is_leaf(signature) && (kind_of(signature) == "where" || startswith(kind_of(signature), "::"))
        signature = JuliaSyntax.children(signature)[1]
    end
    kind_of(signature) == "call" || return nothing
    ## `Base.show(io, x)` is `show`.
    called = JuliaSyntax.children(signature)[1]
    while !JuliaSyntax.is_leaf(called)
        called = last(JuliaSyntax.children(called))
    end
    return called.val === nothing ? nothing : string(called.val)
end

# The methods whose code is in the file at `path`.
function methods_in(path::AbstractString)::Vector{Method}
    found, name = Method[], basename(path)
    Base.visit(Core.methodtable) do method
        ## Most methods are of another file. A deleted method has the status 0.
        endswith(String(method.file), name) && changeable(method.module) && samefile_as(path, String(method.file)) && method.dispatch_status != 0 && push!(found, method)
    end
    return found
end
samefile_as(path::AbstractString, other::AbstractString)::Bool = normpath(path) == normpath(other) || ispath(other) && samefile(path, other)

# ## The values

"""
    function_values(workspace, x, view, key) -> Dict{String,Any}

Internal. The values of the variables of the function `key` in the code that the code view `view` with the id `x` shows, by their names. If the last run of
the function has none, it runs once more, unless a view is in the mode `single`.
"""
function function_values(workspace::Workspace, x::String, view::CodeView, key::String)::Dict{String,Any}
    key == SCRIPT && shown_view(view) === nothing && return script_values(workspace, x)
    methods = Base.invokelatest(functions_with, workspace, view, key)
    haskey(methods, key) || error("The code has no function '$key'")
    ## One run gives the values of all functions of a view.
    recorders = Dict{String,Vector{Recorder}}(name => recorders_of(its) for (name, its) in methods)
    own = recorders[key]
    isempty(own) && return Dict{String,Any}()
    every = first(own).every
    runs = Base.invokelatest(runs_of, workspace, x, view, methods[key])
    want_values!(workspace, x, view, recorders, runs)
    isempty(runs) && return Dict{String,Any}(name => Failure("No value: this function did not run for the selected items or an open view") for name in every)
    ## A run can end between two reads, or fail before it calls the function.
    for _ in 1:3
        missed = RunKey[]
        for run in runs
            found = last_recording(workspace, x, run)
            at = found === nothing ? nothing : findfirst(recorder -> called(found, recorder), own)
            at === nothing || return values_in(found, own[at])
            found !== nothing && all(recorder -> covers(found, recorder), own) || push!(missed, run)
        end
        isempty(missed) && return values_in(last_recording(workspace, x, last(runs)), first(own))
        ## All of them are asked, so that none is left out.
        if !any([run_for_values!(workspace, x, run, own) for run in missed])
            @lock workspace.views.lock change_run!(() -> push!(workspace.views.watched.waiting, x), workspace.views, x)
            notify(workspace.views.event)
            return Dict{String,Any}(name => WAITS for name in every)
        end
    end
    return Dict{String,Any}(name => Failure("No value: the run ended before it called this function") for name in every)
end

recorders_of(methods::Vector{Method})::Vector{Recorder} = filter!(!isnothing, Any[recorder!(method) for method in methods])

# Say that the code view `x` shows values of the functions with `recorders`, which come from one of `runs`. If it showed other code before, nothing wants the values of that code any more.
function want_values!(workspace::Workspace, x::String, view::CodeView, recorders::Dict, runs::Vector{RunKey})::Nothing
    views, watched = workspace.views, workspace.views.watched
    @lock views.lock begin
        haskey(views.views, x) || error("The workspace has no view '$x'")
        code = repr(view.code)
        found = get(watched.wanted, x, nothing)
        before = found !== nothing && found.code == code ? found.functions : Dict{String,WantedFunction}()
        now = merge(before, Dict{String,WantedFunction}(key => (; signatures=Any[recorder.method.sig for recorder in its], runs) for (key, its) in recorders))
        found !== nothing && now == found.functions && return nothing
        watched.wanted[x] = WantedValues(code, now)
        forget_values!(views)
    end
    return nothing
end

"""
    renew_recorders!(workspace)

Internal. Put recorders into the functions that Julia defined again since, as after an edit of their file. It runs right after a load of files, before
the new code does, so the next run of a function has the values of its variables.
"""
function renew_recorders!(workspace::Workspace)::Nothing
    for (x, wanted) in @lock workspace.views.lock collect(workspace.views.watched.wanted)
        view = try
            current_view(workspace, x)
        catch
            ## The view left.
            continue
        end
        repr(view.code) == wanted.code || continue
        for (key, (; runs)) in wanted.functions
            try
                methods = get(functions_with(workspace, view, key), key, nothing)
                methods === nothing || want_values!(workspace, x, view, Dict(key => recorders_of(methods)), Vector{RunKey}(runs))
            catch error
                @error "The code view '$x' lost the values of the function $key" exception = (error, catch_backtrace())
            end
        end
    end
    return nothing
end

# Forget the recordings that no code view wants any more, and take the recorders out of these functions. The caller holds the lock of the views.
function forget_values!(views::Views)::Nothing
    watched = views.watched
    filter!(((x, _),) -> haskey(views.views, x), watched.wanted)
    wanted = [function_ for found in values(watched.wanted) for function_ in values(found.functions)]
    empty!(watched.runs)
    foreach(function_ -> union!(watched.runs, function_.runs), wanted)
    filter!(((run, _),) -> run in watched.runs, watched.recordings)
    for run in setdiff(collect(keys(watched.asked)), watched.runs)
        @atomic pop!(watched.asked, run).done = true
    end
    signatures = Set{Any}(signature for function_ in wanted for signature in function_.signatures)
    @lock RECORDERS begin
        isempty(signatures) ? delete!(RECORDED_BY, objectid(views)) : (RECORDED_BY[objectid(views)] = signatures)
        keep_recorders!(union(Set{Any}(), values(RECORDED_BY)...))
    end
    return nothing
end
# The functions whose values each workspace wants, by their signatures. Two workspaces can show the same function. The lock of `RECORDERS` protects it.
const RECORDED_BY = Dict{UInt,Set{Any}}()

# The values of the last run `run`, after an update of a run that only a read starts.
function last_recording(workspace::Workspace, x::String, run::RunKey)::Union{Nothing,Recording}
    views = workspace.views
    recording_of() = @lock views.lock get(views.watched.recordings, run, nothing)
    holds_back(workspace, x, run) && return recording_of()
    try
        read_run(workspace, x, run)
    catch
        ## The recording has the error.
    end
    return recording_of()
end
read_run(::Workspace, _, ::Union{ComputationKey,ScriptRun}) = nothing
read_run(workspace::Workspace, _, run::String) = draws_itself(workspace, run) || compute(workspace, run, @lock workspace.views.lock plain_view(workspace.views, run))
function read_run(workspace::Workspace, x::String, run::OwnRun)
    view = @lock workspace.views.lock workspace.views.views[x]
    code = methods_to_show(workspace, taken_view(workspace, run.view, view.items))
    methods = Any[place for place in code if place isa Method]
    return compute(workspace, x, CodeRun(run, view.items, code_revision(methods).hash))
end

# Whether the user holds back the run `run`, so that the code view `x` can't start it: the view that runs is in the mode `single`, or this code view is.
holds_back(workspace::Workspace, x::String, run::RunKey)::Bool = @lock workspace.views.lock begin
    views = workspace.views
    !(x in views.watched.forced) && run_part(views, x).mode == "single" || run isa String && holding(views, run) !== nothing
end

# Start the run `run` and wait for its values. The answer is `false` when the user holds it back.
function run_for_values!(workspace::Workspace, x::String, run::RunKey, recorders::Vector{Recorder})::Bool
    holds_back(workspace, x, run) && return false
    views, watched = workspace.views, workspace.views.watched
    asked, new = @lock views.lock begin
        found = get(watched.asked, run, nothing)
        if found !== nothing && issubset(recorders, found.recorders)
            found, false
        else
            ## A run that started before this function had its recorder says nothing about it.
            found === nothing || (@atomic found.done = true)
            watched.asked[run] = AskedRun(Set{Any}(recorders), false)
            watched.asked[run], true
        end
    end
    new && start_run!(workspace, x, run)
    waited(() -> (@atomic asked.done) || run isa String && !draws_itself(workspace, run), workspace)
    return true
end
# A window draws its plot again at the new revision, and else the next read computes the output.
start_run!(workspace::Workspace, _, run::String) = (@lock workspace.views.lock raise_output!(workspace, run); notify(workspace.views.event); nothing)
# The computation of an own run without values gets another revision at each read (see `argument_revision`).
start_run!(workspace::Workspace, _, run::OwnRun) = @lock workspace.views.lock (@atomic pop!(workspace.views.watched.asked, run).done = true; nothing)
start_run!(workspace::Workspace, x::String, ::ScriptRun) = (errormonitor(Threads.@spawn run_script!(workspace, x, script(workspace, x))); nothing)
# The call of an item runs again, and its result is left out: the workspace has it already.
function start_run!(workspace::Workspace, _, run::ComputationKey)
    asked = @lock workspace.views.lock get(workspace.views.watched.asked, run, nothing)
    @atomic workspace.views.tasks += 1
    Threads.@spawn :default try
        job = onbookkeeper(() -> Job(workspace, run, workspace.catalog.kind[run], nothing), workspace)
        arguments = fetch_arguments(workspace, job.arguments)
        recorded(() -> call_job(job, arguments), workspace, run)
    catch
        ## The recording has the error.
    finally
        asked === nothing || (@atomic asked.done = true)
        @lock workspace.items.lock notify(workspace.items.published)
        done_task!(workspace.views)
    end
    return nothing
end

"""
    draws!(workspace, x, windows)

Internal. `windows` more windows, or fewer, run the code of the view `x` themselves at each new revision of its output, as a plot window does. While there is one, a code view waits for it instead of running
the code once more.
"""
function draws!(workspace::Workspace, x::AbstractString, windows::Int)::Nothing
    views = workspace.views
    @lock views.lock begin
        count = get(views.watched.drawers, x, 0) + windows
        count == 0 ? delete!(views.watched.drawers, String(x)) : (views.watched.drawers[String(x)] = count)
    end
    @lock workspace.items.lock notify(workspace.items.published)
    return nothing
end
draws_itself(workspace::Workspace, x::String)::Bool = @lock workspace.views.lock haskey(workspace.views.watched.drawers, x)

# ## A run for a code view alone

"""
    CodeRun(run, items, code)

Internal. A run of the code of another view for one code view, whose input `items` is `items`. `code` is the revision of the code. The workspace computes its [`output`](@ref DataBrowserAPI.output)
as it computes that of a view, with the priority of what a window shows, and the values go to the recording of `run`.
"""
struct CodeRun <: AbstractView
    run::OwnRun
    items::Union{Nothing,ViewInput}
    code::String
end

# The values are current while the code, the output of the view and the items of the code view stay the same. The output of the code view itself gets a new revision
# after every new method in Julia, so it does not count here. Without a recording that has the values of all functions, each read runs the code.
function argument_revision(workspace::Workspace, x::OutputOf{CodeRun})::UInt64
    addresses = ("view/$(x.view.run.view)/output", "view/$(x.view_id)/input/items")
    views = workspace.views
    @lock views.lock begin
        found, wanted = get(views.watched.recordings, x.view.run, nothing), get(views.watched.wanted, x.view_id, nothing)
        signatures = wanted === nothing ? [] : [signature for function_ in values(wanted.functions) for signature in function_.signatures]
        complete = found !== nothing && issubset(signatures, (recorder.method.sig for recorder in found.recorders))
        return hash(complete ? 0 : rand(UInt), hash(argument_id(x), hash(map(address -> get(views.revisions, address, 0), addresses))))
    end
end

function DataBrowserAPI.output(workspace::Workspace, x::CodeRun)
    recorded(() -> run_once(workspace, taken_view(workspace, x.run.view, x.items)), workspace, x.run)
    return true
end
run_once(workspace::Workspace, view::AbstractView) = Base.invokelatest(output, workspace, view)
# A data view shows each of its items with a call of its own. The code runs on the first item that did not fail, once its data is computed.
function run_once(workspace::Workspace, x::OnItems)
    x.items isa FollowedValue && return Base.invokelatest(output, workspace[x.items], x.view)
    ids = items(workspace, x.items)
    for id in ids[within(x.range, length(ids))]
        processed(workspace, [id]) || return nothing
        readiness(workspace, id) == FAILED || return Base.invokelatest(output, data(only(workspace[[id]])), x.view)
    end
    return nothing
end

# ## Run in a code view

# The view whose code the code view `x` shows, if it is in the mode `single`: `run!` and `stop!` of the code view are those of this view.
function held_view(views::Views, x::String)::Union{Nothing,String}
    shown = shown_view(views.views[x])
    return shown !== nothing && holding(views, shown) !== nothing ? shown : nothing
end

# Run each function whose values the code view `x` shows once more.
function run_values!(workspace::Workspace, x::String)::Nothing
    views, watched = workspace.views, workspace.views.watched
    held, functions = @lock views.lock begin
        change_run!(() -> watched.working[x] = get(watched.working, x, 0) + 1, views, x)
        push!(watched.forced, x)
        held_view(views, x), haskey(watched.wanted, x) ? collect(watched.wanted[x].functions) : []
    end
    notify(views.event)
    try
        if held !== nothing
            run!(ViewHandle(workspace, held))
        else
            for run in unique!(RunKey[run for (_, function_) in functions for run in function_.runs])
                @lock views.lock delete!(watched.recordings, run)
            end
            view = current_view(workspace, x)
            foreach(((key, _),) -> function_values(workspace, x, view, key), functions)
        end
    finally
        @lock views.lock begin
            delete!(watched.forced, x)
            haskey(views.views, x) && change_run!(() -> (watched.working[x] -= 1), views, x)
            raise!(views, string(ViewAddress(x, :output)))
        end
        notify(views.event)
    end
    return nothing
end
