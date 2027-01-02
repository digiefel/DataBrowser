# # Scripts
#
# A *script* is a Julia file of the project that no Julia code has loaded, for example one that exports a figure. A code view that shows a script can run it:
#
# ```text
#     ids = keys(workspace.items)                     ids = [...]     a click on `ids` shows the value
#     for id in ids
#         peak = maximum(data(workspace.items[id]).y) peak = 3.02     from the last pass
#     end
#     save("<file name>.svg", figure)                 UndefVarError   the error shows below its line, and the script ends there
# ```
#
# The mode of a code view (see [`Runs.jl`](Runs.md)) says when its script runs:
#
# ```text
#     single        at each message `Run`. Every script starts in this mode, so to look at a file never runs it
#     continuous    at once, and again after each save, while a window shows the code view
# ```
#
# The workspace saves the mode. So when the project opens again with the code view of a script in the mode `continuous`, the script runs once.
#
# `Start` and `Stop` change the mode. When the code view shows another file, the mode is `single` again.
#
# A script runs in `Main`, as with `include` in the REPL, so it sees the variables of the REPL, such as the one that holds the open workspace, and the REPL sees those of the script afterwards. One
# statement of the file runs after another. For the values, each statement gets the same recorder as a function (see [`Recorders.jl`](Recorders.md)).
#
# TODO: `Stop` ends a script before its next statement, since Julia can't end code that computes without a pause.
# TODO: what the script prints goes to the terminal where Julia started.
# TODO: in the mode `continuous`, a change of a file that the script includes, or of an item that it reads, starts no run.

# The key of the values outside the functions of a script: `variables["top-level"]["ids"]`. No function can have this name.
const TOP_LEVEL = "top-level"

# The scripts that ran in this Julia. Their functions are loaded since, and they still count as scripts.
const SCRIPTS = Base.Lockable(Set{String}())

# Whether the Julia file at `path` is a script: Julia and Revise have not loaded it, no function comes from it, no view has it as its code, and it is no module of the folder `mods`,
# which the user can have switched off.
function is_script(workspace::Workspace, path::AbstractString)::Bool
    endswith(path, ".jl") && isfile(path) || return false
    @lock(SCRIPTS, path in SCRIPTS[]) && return true
    startswith(path, joinpath(workspace.folder, "mods", "")) && return false
    views = @lock workspace.view_table.lock [x for (x, view) in workspace.view_table.views if !(view isa PlacedView{CodeView}) && !haskey(workspace.view_table.code_files, x)]
    for x in views
        try
            ## This finds the files of the code of the view.
            view_code(workspace, x)
        catch error
            ## The view left, or its method `code` failed, which says nothing about this file.
            error isa InterruptException && rethrow()
        end
    end
    code = [file_path(workspace, file) for files in @lock(workspace.view_table.lock, collect(values(workspace.view_table.code_files))) for file in files]
    return !any(file -> file !== nothing && samefile_as(path, file), [CodeRevisions.loaded_files(); code]) && isempty(methods_in(path))
end

"""
    code_runs!(workspace, x) -> Union{Nothing,ViewRuns}

Internal. What the workspace keeps of the runs of the code view `x`, or `nothing` for another view. If the code view shows a script, this compares the file with the text of the last run, so
a script that changed is behind.
"""
code_runs!(workspace::Workspace, x::AbstractString) = code_runs!(workspace, declared(workspace, x), String(x))
code_runs!(::Workspace, ::AbstractView, _) = nothing
function code_runs!(workspace::Workspace, view::PlacedView{CodeView}, x::String)::ViewRuns
    views = workspace.view_table
    script = @lock views.lock haskey(views.runs, x) ? views.runs[x].script : nothing
    path = script === nothing ? shown_path(workspace, view) : script.path
    script === nothing && path !== nothing && !is_script(workspace, path) && (path = nothing)
    ## A script that was deleted has no text, and its next run fails.
    text = path === nothing || !isfile(path) ? "" : Base.read(path, String)
    return @lock views.lock begin
        haskey(views.views, x) || error("The workspace has no view '$x'")
        runs = get!(ViewRuns, views.runs, x)
        change_run!(views, x) do
            runs.script === nothing && path !== nothing && (runs.script = Script(path))
            runs.script === nothing && return
            ## The values of the last run now read "Waits for Run".
            runs.script.text != text && !runs.behind && raise!(views, string(ViewAddress(x, :output)))
            runs.behind = runs.needs_run || runs.script.text != text
        end
        runs
    end
end

# The code view `x` shows other code from now on. The mode `continuous` of a script holds for that script alone. The caller holds the lock of the views.
function leave_code!(views::Views, x::AbstractString)::Nothing
    mode = string(ViewAddress(x, :run))
    return change_run!(views, x) do
        end_runs!(views, x)
        get(views.values, mode, "") == "continuous" && delete!(views.values, mode)
        nothing
    end
end

# Start the script of the code view `x` if it changed since its last run and the mode is `continuous`.
function run_changed_script!(workspace::Workspace, x::String)::Nothing
    views, runs = workspace.view_table, code_runs!(workspace, x)
    @lock(views.lock, runs.script !== nothing && runs.behind && runs.computing == 0 && !is_single(views, x)) || return nothing
    @atomic views.tasks += 1
    errormonitor(Threads.@spawn try
        run_script!(workspace, x)
    finally
        done_task!(views)
    end)
    return nothing
end

# The continuous run of a code view gives the values at each change, or runs its script at each save.
function receive(workspace, ::CodeView, window, ::Run)
    runs! = code_runs!(workspace, window.view_id).script === nothing ? run_values! : run_script!
    return errormonitor(Threads.@spawn runs!(workspace, window.view_id))
end
receive(workspace, ::CodeView, window, ::Start) = write_mode!(workspace, window.view_id, "continuous")
function receive(workspace, ::CodeView, window, ::Stop)
    x, views = window.view_id, workspace.view_table
    runs = code_runs!(workspace, x)
    shown = @lock views.lock stopped_view(views, x)
    shown !== nothing && @lock(views.lock, run_state(views.runs[shown])) == "running" && return stop_run!(workspace, shown)
    @lock views.lock runs.script === nothing || run_state(runs) != "running" || change_run!(views, x) do
        runs.run_number += 1
        runs.computing, runs.needs_run, runs.behind = 0, true, true
        runs.script = Script(runs.script.path, runs.script.text, Dict{String,Any}(), nothing)
        raise!(views, string(ViewAddress(x, :output)))
    end
    notify(views.event)
    return write_mode!(workspace, x, "single")
end
# Write the mode of the code view `x`.
function write_mode!(workspace::Workspace, ::PlacedView{CodeView}, x::String, mode::String)::Nothing
    views, runs = workspace.view_table, code_runs!(workspace, x)
    return change_mode!(workspace, x, mode) do address
        ## `continuous` is the default, except for a script.
        mode == "single" || runs.script !== nothing ? (views.values[address] = mode) : delete!(views.values, address)
        mode == "single" && return
        ## A value that waits is asked for again, and a script that `Stop` ended runs again.
        runs.script !== nothing && runs.needs_run && (runs.script = Script(runs.script.path))
        runs.needs_run = runs.behind = false
        raise_output!(workspace, x)
    end
end

# Run the script of the code view `x`, after its run before has ended.
function run_script!(workspace::Workspace, x::String)::Nothing
    views, runs = workspace.view_table, code_runs!(workspace, x)
    path, number = @lock views.lock begin
        runs.script === nothing && return nothing
        change_run!(() -> (runs.computing = 1; runs.needs_run = false; runs.run_number += 1), views, x)
        runs.script.path, runs.run_number
    end
    notify(views.event)
    goes_on() = @lock views.lock runs.run_number == number
    @lock runs.run_lock begin
        goes_on() || return nothing
        text, values, failure = isfile(path) ? Base.read(path, String) : "", Dict{String,Any}(), nothing
        ## A save during the run makes the script behind.
        @lock views.lock runs.script = Script(path, text, runs.script.values, runs.script.failure)
        @lock SCRIPTS push!(SCRIPTS[], path)
        try
            isfile(path) || error("The file $path does not exist")
            recording(kept -> @lock(views.lock, goes_on() && x in views.watched.runs && keep_recording!(views, x, kept)), () ->
                task_local_storage(() -> run_statements!(goes_on, values, workspace, x, path, text), :SOURCE_PATH, path))
        catch error
            failure = script_failure(error, catch_backtrace(), path)
        end
        @lock views.lock goes_on() && change_run!(views, x) do
            runs.script = Script(path, text, values, failure)
            runs.computing, runs.needs_run, runs.behind = 0, false, false
            raise!(views, string(ViewAddress(x, :output)))
        end
    end
    notify(views.event)
    return nothing
end

# Run each statement of `text`, the script at `path`, in `Main` while `goes_on()`, and put the values of the variables outside its functions into `values`.
function run_statements!(goes_on, values::Dict{String,Any}, workspace::Workspace, x::String, path::String, text::String)::Nothing
    ## An error in the syntax anywhere leaves the whole script out.
    parsed = JuliaSyntax.parseall(JuliaSyntax.SyntaxNode, text; filename=path)
    places = script_places(parsed, text)
    for node in statements(parsed)
        goes_on() || return nothing
        line = LineNumberNode(first(node_lines(parsed.source, node)), Symbol(path))
        first_byte, last_byte = JuliaSyntax.first_byte(node), JuliaSyntax.last_byte(node)
        inside = [place for (byte, place) in places if first_byte <= byte <= last_byte]
        recorder = isempty(inside) ? nothing : statement_recorder(Expr(:block, line, Expr(node)), inside)
        try
            Core.eval(Main, recorder === nothing ? Expr(:toplevel, line, Expr(node)) : Expr(:thunk, recorder.source))
        finally
            call = recorder === nothing ? nothing : @lock RECORDING[].lock get(RECORDING[].calls, recorder, nothing)
            call === nothing || fill_values!(values, recorder, call)
        end
        ## A function that the script calls later has its recorder by then.
        defines_function(node) && record_new_functions!(workspace, x)
    end
    return nothing
end

# The statements of a file. In `a = 1; b = 2`, there are two on a line.
statements(node)::Vector{Any} = reduce(vcat, (kind_of(child) == "toplevel" ? statements(child) : Any[child] for child in something(JuliaSyntax.children(node), ())); init=Any[])

# The variables outside the functions of the script `text`, each with the byte where its name starts (see `variable_places`).
function script_places(parsed, text::AbstractString)
    byte = [i for i in 1:ncodeunits(text) if isvalid(text, i)]
    return [byte[place.first] => place for place in places_in(parsed.source, characters(text), ([], parsed), 0, TOP_LEVEL; globals=true)]
end

# The same of a text that can have errors, as while the user writes it, and those of them that a click can show, as in `code_variables`.
script_places(text::AbstractString) =
    VariablePlace[last(place) for place in script_places(JuliaSyntax.parseall(JuliaSyntax.SyntaxNode, text; ignore_errors=true, ignore_warnings=true), text)]
script_variables(text::AbstractString) = unseen(script_places(text))

function defines_function(node)::Bool
    found = Ref(false)
    each_function((_...) -> found[] = true, node, "")
    return found[]
end
function record_new_functions!(workspace::Workspace, x::String)::Nothing
    @lock(workspace.view_table.lock, x in workspace.view_table.watched.runs) || return nothing
    Base.invokelatest(renew_recorders!, workspace)
    recording = RECORDING[]
    @lock recording.lock union!(recording.recorders, recorders_in_use())
    return nothing
end

# The recorder of the statement `code`, whose variables have the places `places`. Its `source` is the lowered code that keeps the values, or `nothing` is the answer when Julia
# has no such code, as for a statement that only defines a type.
function statement_recorder(code::Expr, places::Vector{VariablePlace})::Union{Nothing,Recorder}
    lowered = Base.invokelatest(Meta.lower, Main, code)
    lowered isa Expr && lowered.head === :thunk || return nothing
    source = copy(lowered.args[1])
    names, inserted = Vector{String}[], Vector{Any}[[] for _ in 0:length(source.code)]
    for (at, statement) in enumerate(source.code)
        name, value = script_assignment(statement, source)
        name === nothing && continue
        place = place_at(places, name, statement_line(source, 0, at))
        place === nothing || (push!(names, unique([place.name, value_name(place)])); push!(inserted[at+1], (length(names), value)))
    end
    recorder = Recorder(nothing, names, value_names(places), source, source.debuginfo)
    with_calls(source, recorder, inserted)
    return recorder
end

# As `assignment`, with the name of the variable. A variable outside each loop is a global.
function script_assignment(statement, source::Core.CodeInfo)
    if statement isa Expr && statement.head === :call && length(statement.args) >= 4 && statement.args[1] in (GlobalRef(Core, :setglobal!), GlobalRef(Core, :declare_const))
        name = statement.args[3]
        return name isa QuoteNode ? String(name.value) : name isa Symbol ? String(name) : nothing, statement.args[4]
    end
    slot, value = assignment(statement, source.code)
    return slot === nothing ? nothing : String(source.slotnames[slot]), value
end

# The error of a script and the line where it left the file, or line 0 when the error is in no line of it.
function script_failure(error, trace, path::AbstractString)
    error isa JuliaSyntax.ParseError && !isempty(error.diagnostics) &&
        return (; message=string("ParseError: ", first(error.diagnostics).message), line=first(JuliaSyntax.source_location(error.source, first(error.diagnostics).first_byte)))
    while error isa LoadError
        error = error.error
    end
    frame = findfirst(frame -> String(frame.file) == path, stacktrace(trace))
    return (; message=Base.invokelatest(sprint, showerror, error), line=frame === nothing ? 0 : Int(stacktrace(trace)[frame].line))
end

# The values of the variables outside the functions of the script that the code view `x` shows.
function script_values(workspace::Workspace, x::String)::Dict{String,Any}
    script = code_runs!(workspace, x).script
    script === nothing && error("The code view '$x' shows no script")
    text = Base.read(script.path, String)
    names = value_names(script_places(text))
    behind = script.text != text
    ## In the mode `continuous`, the values of the last run stay until the next run has ended.
    behind && @lock(workspace.view_table.lock, is_single(workspace.view_table, x)) && return Dict{String,Any}(name => WAITS for name in names)
    reason = behind ? WAITS : Failure(script.failure === nothing ? "No value: the script did not get to it" : "No value: the script failed")
    return Dict{String,Any}(name => get(script.values, name, reason) for name in names)
end
