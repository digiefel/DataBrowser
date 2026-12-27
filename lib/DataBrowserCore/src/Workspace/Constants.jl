# # The constants in the code
#
# A *constant* is a value that is written out in the code, such as `9`, `:crimson` or `DateTime(2026, 12, 20)`. A code view gives
# it a widget, such as a slider for a number, when a method of [`DataBrowserAPI.widget`](@ref) says which. This file finds the constants of a
# text, and lets a client change one of them while the plot follows.
#
# The user moves a slider through many values before one of them is right. Saving each value in the file would make Julia
# load the file, check what depends on it and compile the function again, which takes much longer than drawing the plot. So the values on the
# way go another way than the last one:
#
# ```text
#     the widget opens       Julia compiles the function once, with a `Tuned` object in place of the constant
#
#     while it moves         write!(…; new="11", trial=true) ──▶ the object gets the value 11 ──▶ the plot draws again
#                            write!(…; new="13", trial=true) ──▶ the object gets the value 13 ──▶ the plot draws again
#
#     when the user lets go  write!(…; new="13") ──▶ the file has 13
#
#     later                  Julia loads the function from the file, and the object is gone
# ```
#
# ## Finding the constants

const Constant = @NamedTuple{first::Int, last::Int, name::String, widget::Symbol, value::Any, parts::Vector{Any}}

"""
    code_constants(text, mod=Main) -> Vector{Constant}

Internal. The constants in the Julia code `text` that have a widget, in the order of the text. `mod` is the module in which the code runs. A
constant has its first and last character, the name that gets it, or `""`, and the widget with its value, as a method of `widget` gives them:

```text
    text                                     name          widget      value
    width = 9                    9           "width"      :number
    lines!(axis; visible=true)   true        "visible"    :switch
    color = (:gray, 0.5)         the pair    "color"      :color      "#80808080", with the opacity at the end
    linestyle = :dash            :dash       "linestyle"  :choice     (list=:linestyle, sample="3 3")
    Date(2026, 12, 20)           the call    ""           :date       "2026-12-20"
```

`parts` has the arguments of a call and the elements of a tuple or a vector as constants of their own. A part without a widget has the widget `Symbol("")`.

The search starts at the outermost expression and stops at the first one with a widget:

```text
    DateTime(2026, 12, 20)    widget(DateTime, 2026, 12, 20) gives :date ──▶ one constant with three parts
    DateTime(year, 12, 20)    `year` is a variable                       ──▶ two constants, 12 and 20
```

A symbol has a widget when a list of the loaded packages has it, wherever it stands (see [`DataBrowserAPI.choices`](@ref)). So a
column with such a name, such as `:gold`, gets one too. An index, such as the `1` in `figure[1, 1]`, has none.

If a method of `widget` throws, the constant has the widget `:failed`, and its value is the error.
"""
function code_constants(text::AbstractString, mod::Module=Main)::Vector{Constant}
    parsed = JuliaSyntax.parseall(JuliaSyntax.SyntaxNode, text; ignore_errors=true, ignore_warnings=true)
    ## A project can define a widget after the code view started to run.
    return Base.invokelatest(constants_in!, Constant[], parsed, "", mod, String(text))
end

# Add the constants in `node` to `found`. `name` is the name that gets the value of `node`.
function constants_in!(found, node, name::String, mod::Module, text::String)
    written = written_in(node, mod)
    if written !== nothing && written.widget !== nothing
        return push!(found, constant(node, name, written, text))
    end
    JuliaSyntax.is_leaf(node) && return found
    kind, children = kind_of(node), JuliaSyntax.children(node)
    ## A docstring, the text around `$(x)`, and a quoted name are parts of something else.
    kind in ("string", "cmdstring", "quote", "char", "import", "using", "export", "public") && return found
    kind == "doc" && return constants_in!(found, children[end], "", mod, text)
    kind in ("ref", "curly") && return constants_in!(found, children[1], "", mod, text)
    if kind == "=" && length(children) == 2
        ## In `f(x; width=9) = …`, the left side has constants of its own.
        constants_in!(found, children[1], "", mod, text)
        return constants_in!(found, children[2], given_name(children[1]), mod, text)
    end
    ## `color = peak > 2 ? :crimson : :steelblue` gives the color one of the last two.
    for (i, child) in enumerate(children)
        constants_in!(found, child, kind in ("?", "if", "block") && i > (kind == "block" ? 0 : 1) ? name : "", mod, text)
    end
    return found
end
# The name on the left side of `=`, also with a type, or `""` for another left side, such as `x[1]`.
given_name(node) = kind_of(node) == "Identifier" ? string(node.val) : startswith(kind_of(node), "::") && !JuliaSyntax.is_leaf(node) ? given_name(JuliaSyntax.children(node)[1]) : ""

function constant(node, name, written, text)::Constant
    widget, value = written.widget isa Pair ? written.widget : (something(written.widget, Symbol("")), nothing)
    ## The parser counts bytes, and a client counts characters.
    bytes = JuliaSyntax.byte_range(node)
    return (; first=length(text, 1, first(bytes)), last=length(text, 1, last(bytes)), name, widget, value, parts=Any[constant(part..., text) for part in written.parts])
end

# What `node` is when the code writes out all of it, or `nothing`: its `widget`, its `parts`, each the node, the name and what is written
# there, and its `value` for the call around it, as a function. That is `nothing` for a call without a widget, since computing it could do anything.
function written_in(node, mod::Module)
    kind = kind_of(node)
    plain(value) = (; widget=widget_of(() -> (value, (), ())), parts=(), value=() -> value)
    if kind == "quote"
        name = only(JuliaSyntax.children(node))
        return kind_of(name) == "Identifier" ? plain(Symbol(name.val)) : nothing
    elseif kind == "string"
        parts = JuliaSyntax.children(node)
        return length(parts) == 1 && kind_of(only(parts)) == "String" ? plain(String(only(parts).val)) : nothing
    elseif JuliaSyntax.is_leaf(node)
        return node.val isa Union{Real,Char} ? plain(node.val) : nothing
    end
    f, arguments = call_in(node, kind, mod)
    f === nothing && return nothing
    parts = []
    for argument in arguments, given in (kind_of(argument) == "parameters" ? JuliaSyntax.children(argument) : (argument,))
        name, value = kind_of(given) == "=" ? (given_name(JuliaSyntax.children(given)[1]), JuliaSyntax.children(given)[2]) : ("", given)
        written = written_in(value, mod)
        (written === nothing || written.value === nothing) && return nothing
        push!(parts, (value, name, written))
    end
    call() = (f, [part.value() for (_, name, part) in parts if name == ""], [Symbol(name) => part.value() for (_, name, part) in parts if name != ""])
    widget = widget_of(call)
    computed = f in (tuple, Base.vect) || kind == "call" && widget !== nothing && !(widget isa Pair && first(widget) === :failed)
    return (; widget, parts, value=computed ? (() -> ((f, given, named) = call(); f(given...; named...))) : nothing)
end
# The function that `node` calls, and the nodes of the arguments. A tuple and a vector are calls of `tuple` and `Base.vect`.
function call_in(node, kind::String, mod::Module)
    children = JuliaSyntax.children(node)
    kind == "tuple" && return tuple, children
    kind == "vect" && return Base.vect, children
    kind in ("call", "macrocall") || return nothing, ()
    JuliaSyntax.is_infix_op_call(node) && return named(children[2], mod), children[[1; 3:end]]
    return named(children[1], mod), children[2:end]
end
# The function or type with the name in `node`, such as `DateTime` or `Dates.DateTime`, as the code in `mod` finds it, or `nothing`.
function named(node, mod::Module)
    if !JuliaSyntax.is_leaf(node)
        kind_of(node) == "." || return nothing
        inner, last = JuliaSyntax.children(node)
        mod = named(inner, mod)
        mod isa Module || return nothing
        return named(kind_of(last) == "quote" ? only(JuliaSyntax.children(last)) : last, mod)
    end
    name = Symbol(node.val)
    return isdefined(mod, name) ? getglobal(mod, name) : nothing
end
# The widget for the call `(f, given, named)` that `call` gives, or for the value `f` alone, or `nothing`.
function widget_of(call)
    return try
        f, given, named = call()
        ## Without this, a method for `Pulse(2, 0.8)` would fail for `Pulse(2; height=0.8)`.
        hasmethod(DataBrowserAPI.widget, Base.typesof(f, given...), Tuple(map(first, named))) ? DataBrowserAPI.widget(f, given...; named...) : nothing
    catch error
        :failed => sprint(showerror, error)
    end
end

# ## Changing a constant

"""
    write_file(workspace, address, change)

Change a part of the file at `address`: `change` has the first and the last character of the part, `first` and `last`, its text now,
`old`, and its new text, `new`. The write fails if the file has another text there, as after an edit elsewhere.

With `trial=true`, the file stays as it is, and the functions of the project run with the new text for now, so that the user sees what a
value does before saving it. This works for a constant in a function that Revise tracks (see [`tune_constant!`](@ref)). In a file that Revise does not
track, such as that of a plot that the plot editor made, a trial saves the file, because its view reads the file itself. For any other
code, such as `const WIDTH = 9`, a trial does nothing, and the change shows once it is saved.
"""
function write_file(workspace::Workspace, address::AbstractString, change::Union{AbstractDict,NamedTuple})::Nothing
    (; first, last, old, new, trial) = (; trial=false, (Symbol(name) => value for (name, value) in pairs(change))...)
    path = file_path(workspace, address)
    (path === nothing || !isfile(path)) && error("'$address' names no file of the project")
    text = Base.read(path, String)
    (1 <= first <= last <= length(text) && text[nextind(text, 0, first):nextind(text, 0, last)] == old) ||
        error("'$address' has another text than '$old' at the characters $first to $last now")
    endswith(path, ".jl") && !(Meta.parse(new; raise=false) isa Union{Number,Symbol,QuoteNode,String,Expr} && is_complete(new)) &&
        error("'$new' is no value in Julia")
    changed = string(text[1:prevind(text, nextind(text, 0, first))], new, text[nextind(text, 0, last + 1):end])
    if trial
        return is_tracked(path) ? tune_constant!(path, text, first, last, new) : write_file(workspace, address, changed)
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
    notify(workspace.views.event)
    return nothing
end
is_complete(new) = !(Meta.isexpr(Meta.parse(new; raise=false), (:error, :incomplete)))

# What Julia runs instead of a function in a file, while the user changes a constant in it.
mutable struct Tuning
    const path::String
    const mod::Module
    ## The statement of the file that holds the constant: its line, and its text before and after the constant.
    const line::Int
    const before::String
    const after::String
    ## The constant as the file has it now, the object in its place, and the world age of Julia since then.
    constant::String
    const tuned::Tuned
    const world::UInt
    ## The text of the file as the workspace last read or wrote it, and the time of the last write.
    text::String
    used::Float64
end
# One statement at a time is tuned, for all workspaces of this Julia.
const TUNING = Base.Lockable(Ref{Union{Nothing,Tuning}}(nothing))
# How long after the last write Julia loads the function from the file again, in seconds.
const TUNING_KEPT = 30.0

is_at(tuning::Tuning, path, text, first, last) = tuning.path == path && tuning.text == text && tuning.world == Base.get_world_counter() &&
    ((; before) = statement_around(text, first, last); before == tuning.before)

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
    evaluate(mod, replaced(code, placeholder, Expr(:call, getindex, tuned)))
    return Tuning(path, mod, line, before, after, constant, tuned, Base.get_world_counter(), text, time())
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
