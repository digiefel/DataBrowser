# # Scripts
#
# A *script* is a Julia file of the project that no Julia code has loaded, for example one that exports a figure. A code view that shows a script can run it:
#
# ```text
#     ids = items(workspace)                    ids = [...]     a click on `ids` shows the value
#     for id in ids
#         peak = maximum(data(workspace[id]).y) peak = 3.02     from the last pass
#     end
#     save("<file name>.svg", figure)           UndefVarError   the error shows below its line, and the script ends there
# ```
#
# The mode of a code view (see [`Runs.jl`](Runs.md)) says when its script runs:
#
# ```text
#     single        at each `run!`, or click on Run. Every script starts in this mode, so to look at a file never runs it
#     continuous    at once, and again after each save, while a window shows the code view
# ```
#
# When the code view shows another file, the mode is `single` again.
#
# ## Where the script runs
#
# Each code view has a module for its script, which holds the variables and functions of the script, and the variable `workspace`. The script does not see the names of `Main`. The next run
# uses the same module, as a second `include` of the file does: a view that calls a function of the script calls the new one, and a type stays the
# same type. The workspace first removes every variable, so a run cannot use a value from a line that is gone, and each function and type whose name the file does not contain any more.
#
# Code runs one statement of the file after another. For the values, each statement gets the same recorder as a function (see [`Recorders.jl`](Recorders.md)).
#
# TODO: `stop!` ends a script before its next statement, since Julia can't end code that computes without a pause.
# TODO: what the script prints goes to the terminal where Julia started.
# TODO: in the mode `continuous`, a change of a file that the script includes, or of an item that it reads, starts no run.

# The key of the values outside the functions of a script: `variables["script"]["ids"]`.
const SCRIPT = "script"

# A module for the script at `path`. A module holds its own name, so the name has the ending `.jl`, which no variable of the script has.
function script_module(path::AbstractString)::Module
    made = Module(Symbol(basename(path)))
    Core.eval(made, :(eval(code) = Core.eval($made, code); include(path::AbstractString) = Base.include($made, path)))
    return made
end

# Whether the Julia file at `path` is a script: Julia and Revise have not loaded it, no function of a package comes from it, and no view has it as its code.
function is_script(workspace::Workspace, path::AbstractString)::Bool
    endswith(path, ".jl") && isfile(path) || return false
    any(file -> samefile_as(path, file), CodeRevisions.loaded_files()) && return false
    any(((_, files),) -> any(file -> (found = file_path(workspace, file)) !== nothing && samefile_as(path, found), files), @lock workspace.views.lock collect(workspace.views.code_files)) && return false
    modules = @lock workspace.views.lock Module[script.mod for script in values(workspace.views.scripts)]
    return all(method -> method.module in modules, methods_in(path))
end

"""
    script(workspace, x) -> Union{Nothing,Script}

Internal. The script that the code view `x` shows, or `nothing` when it shows other code. It compares the file with the text of the last run, so that a script that changed is behind.
"""
function script(workspace::Workspace, x::AbstractString)::Union{Nothing,Script}
    views = workspace.views
    view = @lock views.lock get(views.views, x, nothing)
    path = view isa CodeView && view.code isa FollowedValue ? script_path(workspace, x, view) : nothing
    text = path === nothing ? "" : Base.read(path, String)
    return @lock views.lock begin
        found = get(views.scripts, x, nothing)
        if found !== nothing && found.path != path
            change_run!(views, x) do
                ## The run that goes on ends before its next statement.
                found.number += 1
                delete!(views.scripts, x)
                get(views.values, string(ViewAddress(x, :run)), "") == "continuous" && delete!(views.values, string(ViewAddress(x, :run)))
            end
            found = nothing
        end
        path === nothing && return nothing
        found === nothing && (found = change_run!(() -> views.scripts[x] = Script(path, script_module(path)), views, x))
        ## In the mode `continuous`, a script that `stop!` ended runs again after the next save.
        found.stopped &= found.text == text
        behind = found.stopped || found.text != text
        ## The values of the last run now read "Waits for Run".
        behind && !found.behind && raise!(views, string(ViewAddress(x, :output)))
        change_run!(() -> found.behind = behind, views, x)
        found
    end
end
function script_path(workspace::Workspace, x::AbstractString, view::CodeView)::Union{Nothing,String}
    path = file_path(workspace, view.code.address)
    path === nothing && return nothing
    known = @lock workspace.views.lock get(workspace.views.scripts, x, nothing)
    return known !== nothing && known.path == path || is_script(workspace, path) ? path : nothing
end

# Run the script of the code view `x`, if it is in the mode `continuous` and its file is another than at its last run.
function follow_script!(workspace::Workspace, x::AbstractString, script::Script)::Nothing
    views = workspace.views
    due = @lock views.lock run_part(views, x).mode == "continuous" && script.behind && !script.stopped && !script.running
    due || return nothing
    @atomic views.tasks += 1
    errormonitor(Threads.@spawn try
        run_script!(workspace, String(x), script)
    finally
        done_task!(views)
    end)
    return nothing
end

# Run `script` for the code view `x`, after its run before has ended.
function run_script!(workspace::Workspace, x::String, script::Script)::Nothing
    views = workspace.views
    number = @lock views.lock change_run!(() -> (script.running = true; script.stopped = false; script.number += 1), views, x)
    notify(views.event)
    goes_on() = @lock views.lock script.number == number
    @lock script.turn begin
        goes_on() || return nothing
        text, values, failure = Base.read(script.path, String), Dict{String,Any}(), nothing
        ## A save during the run makes the script behind.
        @lock views.lock script.text = text
        try
            recording(kept -> keep_script_values!(views, ScriptRun(x), kept), () ->
                task_local_storage(() -> run_statements!(goes_on, values, workspace, x, script, text), :SOURCE_PATH, script.path))
        catch error
            failure = script_failure(error, catch_backtrace(), script.path)
        end
        @lock views.lock begin
            goes_on() || return nothing
            change_run!(views, x) do
                script.values, script.failure, script.running = values, failure, false
                script.behind = false
            end
            raise!(views, string(ViewAddress(x, :output)))
        end
    end
    notify(views.event)
    return nothing
end
keep_script_values!(views::Views, run::ScriptRun, kept::Recording) = @lock views.lock (run in views.watched.runs && keep_recording!(views, run, kept); nothing)

# Run each statement of `text` in the module of `script` while `goes_on()`, and put the values of the variables outside its functions into `values`.
function run_statements!(goes_on, values::Dict{String,Any}, workspace::Workspace, x::String, script::Script, text::String)::Nothing
    ## An error in the syntax anywhere leaves the whole script out.
    parsed = JuliaSyntax.parseall(JuliaSyntax.SyntaxNode, text; filename=script.path)
    remove_names!(script.mod, parsed)
    Core.eval(script.mod, :(workspace = $workspace))
    places = script_places(parsed, text)
    for node in statements(parsed)
        goes_on() || return nothing
        line = LineNumberNode(first(node_lines(parsed.source, node)), Symbol(script.path))
        first_byte, last_byte = JuliaSyntax.first_byte(node), JuliaSyntax.last_byte(node)
        inside = [place for (byte, place) in places if first_byte <= byte <= last_byte]
        recorder = isempty(inside) ? nothing : statement_recorder(script.mod, Expr(:block, line, Expr(node)), inside)
        try
            Core.eval(script.mod, recorder === nothing ? Expr(:toplevel, line, Expr(node)) : Expr(:thunk, recorder.source))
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
    return [byte[place.first] => place for place in places_in(parsed.source, characters(text), ([], parsed), 0, SCRIPT; globals=true)]
end

function defines_function(node)::Bool
    found = Ref(false)
    each_function((_...) -> found[] = true, node, "")
    return found[]
end
function record_new_functions!(workspace::Workspace, x::String)::Nothing
    ScriptRun(x) in @lock(workspace.views.lock, copy(workspace.views.watched.runs)) || return nothing
    Base.invokelatest(renew_recorders!, workspace)
    recording = RECORDING[]
    recorders = @lock RECORDERS collect(values(RECORDERS[]))
    @lock recording.lock union!(recording.recorders, recorders)
    return nothing
end

# Remove the variables from `mod`, and the functions and types whose names the script does not contain any more.
function remove_names!(mod::Module, parsed)::Nothing
    fixed, found = (:eval, :include, nameof(mod)), words!(Set{Symbol}(), parsed)
    for name in names(mod; all=true)
        (name in fixed || startswith(String(name), '#') || !Base.invokelatest(isdefined, mod, name)) && continue
        name in found && Base.invokelatest(getglobal, mod, name) isa Union{Function,Type,Module} || Base.delete_binding(mod, name)
    end
    return nothing
end
function words!(found::Set{Symbol}, node)::Set{Symbol}
    children = JuliaSyntax.children(node)
    children === nothing ? (node.val isa Symbol && push!(found, node.val)) : foreach(child -> words!(found, child), children)
    return found
end

# The recorder of the statement `code`, whose variables have the places `places`. Its `source` is the lowered code that keeps the values, or `nothing` is the answer when Julia
# has no such code, as for a statement that only defines a type.
function statement_recorder(mod::Module, code::Expr, places::Vector{VariablePlace})::Union{Nothing,Recorder}
    lowered = Base.invokelatest(Meta.lower, mod, code)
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

# As `assignment`, with the name of the variable. A variable outside each loop is a global of the module.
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

# The places of these variables that a click can show, as in `code_variables`.
script_variables(text::AbstractString) =
    unseen([last(place) for place in script_places(JuliaSyntax.parseall(JuliaSyntax.SyntaxNode, text; ignore_errors=true, ignore_warnings=true), text)])

# The values of the variables outside the functions of the script that the code view `x` shows.
function script_values(workspace::Workspace, x::String)::Dict{String,Any}
    found = script(workspace, x)
    found === nothing && error("The code view '$x' shows no script")
    text = Base.read(found.path, String)
    names = value_names([last(place) for place in script_places(JuliaSyntax.parseall(JuliaSyntax.SyntaxNode, text; ignore_errors=true, ignore_warnings=true), text)])
    return @lock workspace.views.lock begin
        ## In the mode `continuous`, the values of the last run stay until the next run has ended.
        found.behind && is_single(workspace.views, x) && return Dict{String,Any}(name => WAITS for name in names)
        reason = found.behind ? WAITS : Failure(found.failure === nothing ? "No value: the script did not get to it" : "No value: the script failed")
        Dict{String,Any}(name => get(found.values, name, reason) for name in names)
    end
end
