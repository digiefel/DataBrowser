# # Changing the code
#
# A view in the code, such as a slider below `width = 9`, changes a part of the text that is a value written out in the code. This file lets it
# try many values while the plot follows, and save the last one.
#
# The user moves a slider through many values before one of them is right. Saving each value in the file would make Julia
# load the file, check what depends on it and compile the function again, which takes much longer than drawing the plot. So the values on the
# way go another way than the last one:
#
# ```text
#     the view opens         Julia compiles the function once, with a `Tuned` object in place of the constant
#
#     while it moves         a write with new="11", trial=true ──▶ the object gets the value 11 ──▶ the plot draws again
#                            a write with new="13", trial=true ──▶ the object gets the value 13 ──▶ the plot draws again
#
#     when the user lets go  a write with new="13" ──▶ the file has 13
#
#     later                  Julia loads the function from the file, and the object is gone
# ```
#
"""
    write_file(workspace, address, change)

Change a part of the file at `address`: `change` has the first and the last character of the part, `first` and `last`, its new text,
`new`, and the `version` of the file in which these characters were counted. If the file has changed since, the write fails, because the same
characters can be another part of the code now:

```text
    width = 9          the user opens a slider for the 9 of `width`, the character 9 of the file
    delay = 9

    delay = 9          someone swaps the lines, and the character 9 is the 9 of `delay`
    width = 9
```

With `trial=true`, the file stays as it is, and the functions of the project run with the new text for now, so that the user sees what a
value does before saving it. This works for a constant in a function that Revise tracks (see [`tune_constant!`](@ref)). The view of a plot that the plot editor made
runs the text of its file, and takes the text with the value from [`tried_text`](@ref). For any other
code, such as `const WIDTH = 9`, a trial does nothing, and the change shows once it is saved.
"""
function write_file(workspace::Workspace, address::AbstractString, change::Union{AbstractDict,NamedTuple})::Nothing
    (; version, first, last, new, trial) = (; trial=false, (Symbol(name) => value for (name, value) in pairs(change))...)
    (; path, text) = text_of_version(workspace, address, version)
    1 <= first <= last <= length(text) || error("'$address' has no characters $first to $last")
    endswith(path, ".jl") && !(Meta.parse(new; raise=false) isa Union{Number,Symbol,QuoteNode,String,Expr} && is_complete(new)) &&
        error("'$new' is no value in Julia")
    changed = spliced(text, first, last, new)
    if trial
        return is_tracked(path) ? tune_constant!(path, text, first, last, new) : try_text!(workspace, address, text, changed)
    end
    @lock TUNING begin
        tuning = TUNING[][]
        ## The function has the value already, or gets it here, so Julia can load the file later.
        if tuning !== nothing && is_at(tuning, path, text, first, last)
            tune_constant!(path, text, first, last, new)
            tuning = TUNING[][]
            tuning.constant, tuning.text = String(new), changed
        end
        write_file(workspace, address, changed)
    end
    ## The code views read the file again.
    Threads.atomic_add!(FILE_LOADS, 1)
    notify(workspace.view_table.event)
    return nothing
end

"""
    tried_text(workspace, address) -> String

Internal. The text of the file at `address`, with the value that the user tries in it now, if there is one. A view that runs the text of a file, as a
`GraficoView` does, reads it here.
"""
function tried_text(workspace::Workspace, address::AbstractString)::String
    text = read_file(workspace, address, 0).text
    trial = @lock workspace.view_table.lock get(workspace.view_table.trials, file_address(address), nothing)
    ## Any change of the file ends the trial.
    return trial !== nothing && trial.text == text ? trial.tried : text
end

# Let the views that run the file at `address`, whose text is `text`, run `tried` for now.
function try_text!(workspace::Workspace, address::AbstractString, text::String, tried::String)::Nothing
    ## The mouse left the choices, so the views show the file again.
    tried == text && return end_trials!(workspace, address)
    views, file = workspace.view_table, file_address(address)
    @lock views.lock begin
        views.trials[file] = (; text, tried, used=time())
        raise!(views, file)
    end
    check_outputs!(workspace)
    return nothing
end

# End the trials of the file at `address`, as the file gets a new text, or those whose last try is too long ago.
end_trials!(workspace::Workspace, address::AbstractString)::Nothing = end_trials!((file, _) -> file == file_address(address), workspace)
end_old_trials!(workspace::Workspace)::Nothing = end_trials!((_, trial) -> time() - trial.used > TUNING_KEPT, workspace)
function end_trials!(ends, workspace::Workspace)::Nothing
    views = workspace.view_table
    @lock views.lock begin
        ended = String[file for (file, trial) in views.trials if ends(file, trial)]
        isempty(ended) && return nothing
        foreach(file -> (delete!(views.trials, file); raise!(views, file)), ended)
    end
    check_outputs!(workspace)
    return nothing
end

# The path and the text of the file at `address`, which must have the version `version`.
function text_of_version(workspace::Workspace, address::AbstractString, version::AbstractString)
    path = file_path(workspace, address)
    (path === nothing || !isfile(path)) && error("'$address' names no file of the project")
    text = Base.read(path, String)
    text_version(text) == version || error("'$address' has changed")
    return (; path, text)
end
# `text` with `new` in place of the characters `first` to `last`.
spliced(text, first, last, new) = string(text[1:prevind(text, nextind(text, 0, first))], new, text[nextind(text, 0, last + 1):end])
is_complete(new) = !(Meta.isexpr(Meta.parse(new; raise=false), (:error, :incomplete)))

# What Julia runs instead of a function in a file, while the user changes a constant in it.
mutable struct Tuning
    const path::String
    const mod::Module
    ## The statement of the file that holds the constant: its line, and its text before and after the constant.
    const line::Int
    const before::String
    const after::String
    ## The constant as the file has it now, the object in its place, and the methods that the statement defined with it.
    constant::String
    const tuned::Tuned
    const methods::Vector{Method}
    ## The text of the file as the workspace last read or wrote it, and the time of the last write.
    text::String
    used::Float64
end
# One statement at a time is tuned, for all workspaces of this Julia.
const TUNING = Base.Lockable(Ref{Union{Nothing,Tuning}}(nothing))
# How long after the last write a trial ends and Julia loads the function from the file again, in seconds.
const TUNING_KEPT = 30.0

is_at(tuning::Tuning, path, text, first, last) = tuning.path == path && tuning.text == text && all(is_live, tuning.methods) &&
    ((; before) = statement_around(text, first, last); before == tuning.before)

# Whether no later definition took the place of `method`, as a load of its file makes one.
is_live(method::Method)::Bool = any(found -> found.method === method, Base._methods_by_ftype(method.sig, -1, Base.get_world_counter()))

"""
    tune_constant!(path, text, first, last, new)

Internal. Let the function that has the characters `first` to `last` of the file at `path` run with the constant `new` in their place. `text` is the
text of the file. The first call for a constant compiles the function with a [`Tuned`](@ref) object there, and each later call only
gives that object another value. The workspaces then compute again what depends on the function, as after an edit.
"""
function tune_constant!(path::AbstractString, text::AbstractString, first::Integer, last::Integer, new::AbstractString)::Nothing
    @lock TUNING begin
        tuning = TUNING[][]
        if tuning === nothing || !is_at(tuning, path, text, first, last)
            tuning === nothing || tuning.path == path && tuning.line == statement_around(text, first, last).line || stop_tuning!()
            ## The object of another constant of the same statement stays until this one replaces it, or its time is over.
            tuning = started(path, text, first, last, new)
            tuning === nothing && return nothing
            TUNING[][] = tuning
        end
        tuning.used = time()
        value = Core.eval(tuning.mod, Meta.parse(new))
        if value isa valuetype(tuning.tuned)
            isequal(value, tuning.tuned[]) || tune!(tuning.tuned, value)
        else
            ## Another type of number needs another object, as `9.5` after `9`.
            TUNING[][] = started(path, text, first, last, new)
        end
    end
    ## Every workspace checks its code at once.
    Threads.atomic_add!(CODE_LOADS, 1)
    return nothing
end
valuetype(::Tuned{T}) where {T} = T

# Compile the statement of the file at `path` around the characters `first` to `last` with an object that has the value of `new` in their place. The
# result is `nothing` for a statement that defines no method, and for a constant that a macro takes, since the macro can need its text.
function started(path, text, first, last, new)::Union{Nothing,Tuning}
    (; line, before, after, constant, in_macro) = statement_around(text, first, last)
    mod = module_at(path, line, before * constant * after)
    (in_macro || mod === nothing) && return nothing
    value = Core.eval(mod, Meta.parse(new))
    ## Compiled code reads a number faster when its type is known. A color can become a value of any type.
    tuned = value isa Number ? Tuned{typeof(value)}(value) : Tuned{Any}(value)
    placeholder = gensym("constant")
    code = Meta.parseall("$before(var\"$placeholder\")$after"; filename=path, lineno=line)
    age = Base.get_world_counter()
    evaluate(mod, replaced(code, placeholder, Expr(:call, getindex, tuned)))
    return Tuning(path, mod, line, before, after, constant, tuned, filter(method -> method.primary_world > age, methods_in(path)), text, time())
end
replaced(x, name, value) = x === name ? value : x isa Expr ? Expr(x.head, (replaced(arg, name, value) for arg in x.args)...) : x
evaluate(mod::Module, code::Expr) = foreach(statement -> Core.eval(mod, statement), code.args)

"""
    stop_tuning!()

Internal. Let the function whose constant the user tuned come from its file again. The caller loads the saved files with Revise after this if there are any.
Revise evaluates only statements that changed, and the constant can have its first value again, so this evaluates the statement itself.
"""
function stop_tuning!()::Nothing
    @lock TUNING begin
        tuning = TUNING[][]
        tuning === nothing && return nothing
        TUNING[][] = nothing
        statement = tuning.before * tuning.constant * tuning.after
        ## If the user edited the statement elsewhere, Revise evaluates it.
        isfile(tuning.path) && occursin(statement, Base.read(tuning.path, String)) || return nothing
        evaluate(tuning.mod, Meta.parseall(statement; filename=tuning.path, lineno=tuning.line))
    end
    Threads.atomic_add!(CODE_LOADS, 1)
    return nothing
end

# Whether the saved files that Revise found can wait, because their only change is a constant whose value Julia has already. When a
# tuning is over, or another file or another part of the file changed, this ends it.
function loads_can_wait()::Bool
    @lock TUNING begin
        tuning = TUNING[][]
        tuning === nothing && return false
        saved = Set(joinpath(Revise.basedir(package), file) for (package, file) in copy(Revise.revision_queue))
        issubset(saved, (tuning.path,)) && time() - tuning.used < TUNING_KEPT && isfile(tuning.path) &&
            Base.read(tuning.path, String) == tuning.text && return true
        stop_tuning!()
        return false
    end
end

# The statement of the Julia code `text` around the characters `first` to `last`: its line, its text before, in and after these characters, and
# whether they are an argument of a macro.
function statement_around(text::AbstractString, first::Integer, last::Integer)
    bytes = nextind(text, 0, first):nextind(text, 0, last)
    parsed = JuliaSyntax.parseall(JuliaSyntax.SyntaxNode, text; ignore_errors=true, ignore_warnings=true)
    node, found, in_macro = parsed, parsed, false
    while !JuliaSyntax.is_leaf(node)
        ## The statements of a file, and of a module in it.
        outside = kind_of(node) == "toplevel" || kind_of(node) == "module" || kind_of(node) == "block" && kind_of(found) == "module"
        inner = findfirst(child -> bytes ⊆ JuliaSyntax.byte_range(child), JuliaSyntax.children(node))
        inner === nothing && break
        node = JuliaSyntax.children(node)[inner]
        outside && (found = node)
        JuliaSyntax.byte_range(node) == UnitRange(Base.first(bytes), nextind(text, 0, last + 1) - 1) && break
        in_macro |= kind_of(node) == "macrocall"
    end
    span = JuliaSyntax.byte_range(found)
    return (; line=Base.first(node_lines(parsed.source, found)), before=text[Base.first(span):prevind(text, Base.first(bytes))], constant=text[bytes],
        after=text[nextind(text, Base.last(bytes)):thisind(text, Base.last(span))], in_macro)
end

# Whether Revise loads the file at `path` after each save.
is_tracked(path::AbstractString)::Bool = try
    CodeTracking.signatures_at(path, 1)
    true
catch error
    error isa ArgumentError || rethrow()
    false
end
# The module in which the code `text` runs, which starts at the line `line` of the file at `path`: that of the first method in it. For a file
# that Revise does not track, such as that of a plot, it is `Main`.
module_of(path::AbstractString, line::Integer, text::AbstractString)::Module = is_tracked(path) ? something(module_at(path, line, text), Main) : Main
# The module of the methods that the statement `statement` at the line `line` of the file at `path` defines, or `nothing` when it defines none.
function module_at(path::AbstractString, line::Integer, statement::AbstractString)::Union{Nothing,Module}
    for at in line:line+count('\n', statement)
        found = Base.invokelatest(CodeTracking.signatures_at, path, at)
        ## A statement that defines a type has other entries, without a signature.
        for definition in something(found, ()), sig in (hasproperty(definition, :sig) ? (definition.sig,) : ())
            method = Base.invokelatest(Base._which, sig; raise=false)
            method === nothing || return method.method.module
        end
    end
    return nothing
end
