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
#     single        at each message `Run`. Every script starts in this mode, so to look at a file never runs it
#     continuous    at once, and again after each save, while a window shows the code view
# ```
#
# `Start` and `Stop` change the mode. When the code view shows another file, the mode is `single` again.
#
# A script runs in `Main`, as with `include` in the REPL, so it sees the variables of the REPL, such as the one that holds the open workspace, and the REPL sees those of the script afterwards. One
# statement of the file runs after another. For the values, each statement gets the same recorder as a function (see [`Recorders.jl`](Recorders.md)).
#
# TODO: `Stop` ends a script before its next statement, since Julia can't end code that computes without a pause.
# TODO: what the script prints goes to the terminal where Julia started.
# TODO: in the mode `continuous`, a change of a file that the script includes, or of an item that it reads, starts no run.

# The key of the values outside the functions of a script: `variables["script"]["ids"]`.
const SCRIPT = "script"

# The scripts that ran in this Julia. Their functions are loaded since, and they still count as scripts.
const SCRIPTS = Base.Lockable(Set{String}())

# Whether the Julia file at `path` is a script: Julia and Revise have not loaded it, no function comes from it, and no view has it as its code.
function is_script(workspace::Workspace, path::AbstractString)::Bool
    endswith(path, ".jl") && isfile(path) || return false
    @lock(SCRIPTS, path in SCRIPTS[]) && return true
    code = [file_path(workspace, file) for files in @lock(workspace.views.lock, collect(values(workspace.views.code_files))) for file in files]
    return !any(file -> file !== nothing && samefile_as(path, file), [CodeRevisions.loaded_files(); code]) && isempty(methods_in(path))
end

"""
    follow_code!(workspace, x; start=false) -> Union{Nothing,Held}

Internal. What the code view `x` keeps of its runs, or `nothing` for another view. If it shows a script, this compares the file with the text of the last run, so a script that changed is behind,
and with `start`, runs it again in the mode `continuous`.
"""
function follow_code!(workspace::Workspace, x::AbstractString; start::Bool=false)::Union{Nothing,Held}
    views = workspace.views
    view, known = @lock views.lock (get(views.views, x, nothing), haskey(views.held, x) ? views.held[x].script : nothing)
    view isa CodeView || return nothing
    path = view.code isa FollowedValue ? file_path(workspace, view.code.address) : nothing
    path === nothing || known !== nothing && known.path == path || is_script(workspace, path) || (path = nothing)
    text = path === nothing ? "" : Base.read(path, String)
    held, runs = @lock views.lock begin
        held = get!(Held, views.held, String(x))
        script = held.script
        change_run!(views, x) do
            if script === nothing ? path !== nothing : script.path != path
                ## The run that goes on ends before its next statement.
                held.number += 1
                held.working, held.other, held.behind = 0, false, false
                mode = string(ViewAddress(x, :run))
                script === nothing || get(views.values, mode, "") != "continuous" || delete!(views.values, mode)
                script = held.script = path === nothing ? nothing : Script(path)
            end
            script === nothing && return
            ## The values of the last run now read "Waits for Run".
            script.text != text && !held.behind && raise!(views, string(ViewAddress(x, :output)))
            held.behind = held.other || script.text != text
        end
        held, start && script !== nothing && script.text != text && held.working == 0 && !is_single(views, x)
    end
    if runs
        @atomic views.tasks += 1
        errormonitor(Threads.@spawn try
            run_script!(workspace, String(x))
        finally
            done_task!(views)
        end)
    end
    return held
end

# The continuous run of a code view gives the values at each change, or runs its script at each save.
function receive(workspace, ::CodeView, window, ::Run)
    runs! = follow_code!(workspace, window.view).script === nothing ? run_values! : run_script!
    return errormonitor(Threads.@spawn runs!(workspace, window.view))
end
receive(workspace, ::CodeView, window, ::Start) = write_code_mode!(workspace, window.view, "continuous")
function receive(workspace, ::CodeView, window, ::Stop)
    x, views = window.view, workspace.views
    held = follow_code!(workspace, x)
    shown = @lock views.lock held_view(views, x)
    shown !== nothing && @lock(views.lock, run_state(views.held[shown])) == "running" && return stop_run!(workspace, shown)
    @lock views.lock held.script === nothing || run_state(held) != "running" || change_run!(views, x) do
        held.number += 1
        held.working, held.other, held.behind = 0, true, true
        held.script = Script(held.script.path, held.script.text, Dict{String,Any}(), nothing)
        raise!(views, string(ViewAddress(x, :output)))
    end
    notify(views.event)
    return write_code_mode!(workspace, x, "single")
end
# Write the mode of the code view `x`.
function write_code_mode!(workspace::Workspace, x::String, mode::String)::Nothing
    views, held = workspace.views, follow_code!(workspace, x)
    return change_mode!(workspace, x, mode) do address
        ## `continuous` is the default, except for a script.
        mode == "single" || held.script !== nothing ? (views.values[address] = mode) : delete!(views.values, address)
        mode == "single" && return
        ## A value that waits is asked for again, and a script that `Stop` ended runs again.
        held.script !== nothing && held.other && (held.script = Script(held.script.path))
        held.other = held.behind = false
        raise_output!(workspace, x)
    end
end

# Run the script of the code view `x`, after its run before has ended.
function run_script!(workspace::Workspace, x::String)::Nothing
    views, held = workspace.views, follow_code!(workspace, x)
    path, number = @lock views.lock begin
        held.script === nothing && return nothing
        change_run!(() -> (held.working = 1; held.other = false; held.number += 1), views, x)
        held.script.path, held.number
    end
    notify(views.event)
    goes_on() = @lock views.lock held.number == number
    @lock held.turn begin
        goes_on() || return nothing
        text, values, failure = Base.read(path, String), Dict{String,Any}(), nothing
        ## A save during the run makes the script behind.
        @lock views.lock held.script = Script(path, text, held.script.values, held.script.failure)
        @lock SCRIPTS push!(SCRIPTS[], path)
        try
            recording(kept -> @lock(views.lock, goes_on() && x in views.watched.runs && keep_recording!(views, x, kept)), () ->
                task_local_storage(() -> run_statements!(goes_on, values, workspace, x, path, text), :SOURCE_PATH, path))
        catch error
            failure = script_failure(error, catch_backtrace(), path)
        end
        @lock views.lock goes_on() && change_run!(views, x) do
            held.script = Script(path, text, values, failure)
            held.working, held.other, held.behind = 0, false, false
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
    return [byte[place.first] => place for place in places_in(parsed.source, characters(text), ([], parsed), 0, SCRIPT; globals=true)]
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
    @lock(workspace.views.lock, x in workspace.views.watched.runs) || return nothing
    Base.invokelatest(renew_recorders!, workspace)
    recording = RECORDING[]
    recorders = @lock RECORDERS collect(values(RECORDERS[]))
    @lock recording.lock union!(recording.recorders, recorders)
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
    script = follow_code!(workspace, x).script
    script === nothing && error("The code view '$x' shows no script")
    text = Base.read(script.path, String)
    names = value_names(script_places(text))
    behind = script.text != text
    ## In the mode `continuous`, the values of the last run stay until the next run has ended.
    behind && @lock(workspace.views.lock, is_single(workspace.views, x)) && return Dict{String,Any}(name => WAITS for name in names)
    reason = behind ? WAITS : Failure(script.failure === nothing ? "No value: the script did not get to it" : "No value: the script failed")
    return Dict{String,Any}(name => get(script.values, name, reason) for name in names)
end
