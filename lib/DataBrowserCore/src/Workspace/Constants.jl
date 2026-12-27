# # The constants in the code
#
# A *constant* is a value that is written out in the code, such as `9`, `:crimson` or `DateTime(2026, 12, 20)`. A code view gives
# each one a control that fits its kind: a slider for a number, a color picker for a color. This file finds the constants of a
# text, and lets a client change one of them while the plot follows.
#
# The user moves a slider through many values before one of them is right. Saving each value in the file would make Julia
# load the file, check what depends on it and compile the function again, which takes much longer than drawing the plot. So the values on the
# way go another way than the last one:
#
# ```text
#     the control opens      Julia compiles the function once, with a `Tuned` object in place of the constant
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

const Constant = @NamedTuple{first::Int, last::Int, kind::Symbol, name::String, value::String}

"""
    code_constants(text) -> Vector{Constant}

Internal. The constants in the Julia code `text` that a client can give a control, in the order of the text: the first and the last
character, the kind, the name that gets the constant, or `""`, and for some kinds the value in a form that every client reads:

```text
    text                                     kind       name           value
    width = 9                    9           :number    "width"
    lines!(axis; visible=true)   true        :switch    "visible"
    color = (:gray, 0.5)         the pair    :color     "color"        "#80808080", with the opacity at the end
    linestyle = :dash            :dash       :choice    "linestyle"    "linestyle", the list that has it
    Date(2026, 12, 20)           the call    :date      ""             "2026-12-20"
    inside = 0.5 .. 3            0.5 .. 3    :interval  "inside"
```

The search starts at the outermost expression and stops at the first constant that it finds, so `Date(2026, 12, 20)` is one date,
and its numbers get no control of their own. In `Date(year, 12, 20)`, where the date is known only when the code runs, the
`12` and the `20` are two numbers.

A symbol is a color or a choice when one of the lists of the loaded packages has it (see [`choices`](@ref)), wherever it stands. So a
column with such a name, such as `:gold`, gets a control too. Another symbol has none, and neither has an index, such as the `1`
in `figure[1, 1]`, or a text, which is edited as the rest of the code is.
"""
function code_constants(text::AbstractString)::Vector{Constant}
    parsed = JuliaSyntax.parseall(JuliaSyntax.SyntaxNode, text; ignore_errors=true, ignore_warnings=true)
    found = Tuple{UnitRange{Int},Symbol,String,String}[]
    constants_in!(found, parsed, "")
    ## The parser counts bytes, and a client counts characters.
    return [(; first=length(text, 1, first(bytes)), last=length(text, 1, last(bytes)), kind, name, value) for (bytes, kind, name, value) in found]
end

# Add the constants in `node` to `found`. `name` is the name that gets the value of `node`.
function constants_in!(found, node, name::String)::Nothing
    constant = constant_of(node)
    if constant !== nothing
        push!(found, (UnitRange{Int}(JuliaSyntax.byte_range(node)), constant.kind, name, constant.value))
        return nothing
    end
    JuliaSyntax.is_leaf(node) && return nothing
    kind, children = kind_of(node), JuliaSyntax.children(node)
    ## A docstring, the text around `$(x)`, and a quoted name are parts of something else.
    kind in ("string", "cmdstring", "quote", "char", "import", "using", "export", "public") && return nothing
    kind == "doc" && return constants_in!(found, children[end], "")
    kind in ("ref", "curly") && return constants_in!(found, children[1], "")
    if kind == "=" && length(children) == 2
        ## In `f(x; width=9) = …`, the left side has constants of its own.
        constants_in!(found, children[1], "")
        return constants_in!(found, children[2], given_name(children[1]))
    end
    ## `color = peak > 2 ? :crimson : :steelblue` gives the color one of the last two.
    for (i, child) in enumerate(children)
        constants_in!(found, child, kind in ("?", "if", "block") && i > (kind == "block" ? 0 : 1) ? name : "")
    end
    return nothing
end
# The name on the left side of `=`, also with a type, or `""` for another left side, such as `x[1]`.
given_name(node) = kind_of(node) == "Identifier" ? string(node.val) : startswith(kind_of(node), "::") && !JuliaSyntax.is_leaf(node) ? given_name(JuliaSyntax.children(node)[1]) : ""

# ### Adding a kind
#
# `constants_in!` asks `constant_of` about the whole expression first, and about its parts only when the answer is `nothing`:
#
# ```text
#     DateTime(2026, 12, 20)    a date         ──▶ one constant, and nobody asks about 2026, 12 and 20
#     DateTime(year, 12, 20)    `nothing`      ──▶ `year` is a variable, 12 is a number, 20 is a number
# ```
#
# So a new kind takes a line in `constant_of` with a function that recognizes how it is written, as `is_interval` does for `0.5 .. 3`. The
# client then needs a control for the kind, as `intervalParts` in controls.ts of DataBrowserLive. The control gets the text of the
# constant and gives back another text, such as `0.5 .. 4`. All that follows, below in this file, handles this text as Julia code of any type.

# The kind and the value of the constant that `node` is as a whole, or `nothing`.
function constant_of(node)
    kind = kind_of(node)
    kind == "Bool" && return (; kind=:switch, value="")
    ## A number with a base of its own, such as `0x1f`, is mostly a code, and not a quantity.
    kind in ("Integer", "Float", "Float32") && return (; kind=:number, value="")
    color = written_color(node, kind)
    color === nothing || return (; kind=:color, value=color)
    list = kind == "quote" ? list_of(symbol_of(node)) : nothing
    list === nothing || return (; kind=:choice, value=list)
    is_interval(node, kind) && return (; kind=:interval, value="")
    date = written_date(node, kind)
    return date === nothing ? nothing : (; kind=:date, value=date)
end

# The name in `:name`, or `nothing` for another node.
symbol_of(node) = kind_of(node) == "quote" && (child = only(JuliaSyntax.children(node)); kind_of(child) == "Identifier") ? string(child.val) : nothing
# The text of a string on one line without `$`, or `nothing` for another node.
text_of(node) = kind_of(node) == "string" && length(JuliaSyntax.children(node)) == 1 && (child = only(JuliaSyntax.children(node)); kind_of(child) == "String") &&
    !occursin('\n', child.val) && !startswith(JuliaSyntax.sourcetext(node), "\"\"\"") ? String(child.val) : nothing
number_of(node) = kind_of(node) in ("Integer", "Float", "Float32") ? node.val : nothing
hex(parts...) = "#" * join(string(round(Int, 255clamp(part, 0, 1)); base=16, pad=2) for part in parts)

# The color that `node` writes, such as `"#dc143cff"`, or `nothing`: a name, `"#dc143c"`, `colorant"red"`,
# `RGBf(1, 0, 0)`, or one of the first two with an opacity, as in `(:gray, 0.5)`.
function written_color(node, kind::String)::Union{Nothing,String}
    kind == "quote" && return color_named(symbol_of(node))
    kind == "string" && return color_named(text_of(node); names=false)
    JuliaSyntax.is_leaf(node) && return nothing
    children = JuliaSyntax.children(node)
    if kind == "tuple" && length(children) == 2
        color, opacity = written_color(children[1], kind_of(children[1])), number_of(children[2])
        (color === nothing || opacity === nothing || kind_of(children[1]) == "tuple") && return nothing
        return color[1:7] * hex(opacity)[2:3]
    elseif kind == "macrocall" && length(children) == 2 && JuliaSyntax.sourcetext(children[1]) == "colorant"
        return color_named(text_of(children[2]))
    elseif kind == "call" && kind_of(children[1]) == "Identifier" && string(children[1].val) in ("RGBf", "RGBAf", "RGB", "RGBA") && length(children) in (4, 5)
        parts = map(number_of, children[2:end])
        return any(isnothing, parts) ? nothing : hex(parts..., (length(parts) == 3 ? (1,) : ())...)
    end
    return nothing
end
color_named(::Nothing; _...) = nothing
function color_named(name::AbstractString; names=true)::Union{Nothing,String}
    if occursin(r"^#([0-9a-fA-F]{3}|[0-9a-fA-F]{4}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$", name)
        digits = length(name) < 7 ? join(digit^2 for digit in name[2:end]) : name[2:end]
        return "#" * lowercase(rpad(digits, 8, 'f'))
    end
    names && list_of(name) == "color" || return nothing
    return choice_of("color", name).sample * "ff"
end

# Whether `node` is an interval between two numbers, such as `0.5 .. 3`.
function is_interval(node, kind::String)::Bool
    kind == "call" && JuliaSyntax.is_infix_op_call(node) && length(JuliaSyntax.children(node)) == 3 || return false
    low, operator, high = JuliaSyntax.children(node)
    return JuliaSyntax.sourcetext(operator) == ".." && number_of(low) !== nothing && number_of(high) !== nothing
end

# The date or time that `node` writes, as ISO 8601 has it, or `nothing`: `Date(2026, 12, 20)`, `DateTime("2026-12-20T14:30:00")`
# or `Time(14, 30)`, also with `Dates.` before it.
function written_date(node, kind::String)::Union{Nothing,String}
    kind == "call" && !JuliaSyntax.is_infix_op_call(node) || return nothing
    f, arguments... = JuliaSyntax.children(node)
    T = get(DATE_TYPES, chopprefix(JuliaSyntax.sourcetext(f), "Dates."), nothing)
    (T === nothing || isempty(arguments)) && return nothing
    values = length(arguments) == 1 && kind_of(only(arguments)) == "string" ? [text_of(only(arguments))] : map(number_of, arguments)
    all(value -> value isa Union{Integer,String}, values) || return nothing
    return try
        string(T(values...))
    catch
        ## No such date, as the 31st of February.
        nothing
    end
end
const DATE_TYPES = Dict{String,Type}("Date" => Dates.Date, "DateTime" => Dates.DateTime, "Time" => Dates.Time)

# ## Symbols to choose from
#
# Some packages give a meaning to a few symbols, such as the line styles of Makie. The package that DataBrowser has for them adds
# their lists when it loads, as DataBrowserPlots does for Makie.

const Choice = @NamedTuple{text::String, sample::String}

"""
    CHOICES

The lists of symbols that a code view gives a control, each with its name. A package or a project adds a list of its own:

```julia
waveforms = [(text=":sine", sample="∿"), (text=":square", sample="⊓"), (text=":triangle", sample="△")]
@lock CHOICES push!(CHOICES[], "waveform" => waveforms)
```

`text` is the symbol as the code has it. The client draws `sample` beside it: a character, the lengths of the dashes and gaps of a
line, such as `"3 3"`, or colors, such as `"#440154 #21918c #fde725"`. If two lists have a symbol, the first one counts, as for `:gold`, which is a
color and a colormap. A function that returns a list can take its place, and runs at the first use.
"""
## The lock keeps a code revision from following the lists into Makie.
const CHOICES = Base.Lockable(Pair{String,Any}[])

"""
    choices(list) -> Vector{Choice}

Internal. The symbols in the list with the name `list`, each as it is written in the code, with a sample for a client to draw:
`(text=":crimson", sample="#dc143c")` in the list `"color"`, several colors for a colormap, and the length of each dash and
gap for a line style. A client reads it at the address `view/<view id>/output/choices/<list>`.
"""
function choices(list::AbstractString)::Vector{Choice}
    return @lock CHOICES begin
        i = findfirst(entry -> first(entry) == list, CHOICES[])
        i === nothing && return Choice[]
        found = last(CHOICES[][i])
        found isa Function || return found
        found = Base.invokelatest(found)
        CHOICES[][i] = list => found
        found
    end
end
choice_of(list::AbstractString, name::AbstractString) = (text = repr(Symbol(name)); i = findfirst(choice -> choice.text == text, choices(list)); i === nothing ? nothing : choices(list)[i])
# The first list with the symbol `name`, or `nothing`.
list_of(::Nothing) = nothing
function list_of(name::AbstractString)::Union{Nothing,String}
    lists = @lock CHOICES map(first, CHOICES[])
    i = findfirst(list -> choice_of(list, name) !== nothing, lists)
    return i === nothing ? nothing : lists[i]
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
