# # The constants in the code
#
# A *constant* is a value that is written out in the code, such as `9`, `:crimson` or `DateTime(2026, 12, 20)`. This file finds the constants
# that have a widget, and gives them to the code view.

using Base: JuliaSyntax

"""
    code_parts(::Val{:widgets}, text, mod) -> Vector{CodePart}

The constants in the Julia code `text` that have a widget, in the order of the text, each with its view:

```text
    text                                     name          view
    width = 9                    9           "width"      NumberView("9", "width")
    lines!(axis; visible=true)   true        "visible"    SwitchView(true)
    color = (:gray, 0.5)         the pair    "color"      ColorView("(:gray, 0.5)", "#80808080")
    Date(2026, 12, 20)           the call    ""           DateView("Date(2026, 12, 20)", "2026-12-20")
```

The search starts at the outermost expression and stops at the first one with a widget:

```text
    DateTime(2026, 12, 20)    widget(DateTime, 2026, 12, 20) gives a view    ──▶ one constant
    DateTime(year, 12, 20)    `year` is a variable                           ──▶ two constants, 12 and 20
```

A symbol has a widget when it is in a list (see [`choices`](@ref)), wherever it stands. So a column with such a name, such as `:gold`, has one too.
An index, such as the `1` in `figure[1, 1]`, has none. If a method of `widget` throws, a click on the constant shows the error.
"""
function DataBrowserCore.code_parts(::Val{:widgets}, text, mod)
    parsed = JuliaSyntax.parseall(JuliaSyntax.SyntaxNode, text; ignore_errors=true, ignore_warnings=true)
    return constants_in!(CodePart[], parsed, "", mod, String(text))
end

kind_of(node) = string(JuliaSyntax.kind(node))

# Add the constants in `node` to `found`. `name` is the name that gets the value of `node`.
function constants_in!(found, node, name::String, mod::Module, text::String)
    written = written_in(node, mod)
    if written !== nothing && written.widget !== nothing
        return push!(found, constant(node, name, written.widget, text))
    end
    JuliaSyntax.is_leaf(node) && return found
    kind, children = kind_of(node), JuliaSyntax.children(node)
    ## A docstring, the text around `$(x)`, and a quoted name are parts of something else.
    kind in ("string", "cmdstring", "quote", "char", "import", "using", "export", "public") && return found
    kind == "doc" && return constants_in!(found, children[end], "", mod, text)
    kind in ("ref", "curly") && return constants_in!(found, children[1], "", mod, text)
    if kind in ("=", "function") && length(children) == 2
        ## In `Pulse(; width=9) = …`, the left side has constants of its own, and is no call.
        signature = kind_of(children[1]) == "call" ? JuliaSyntax.children(children[1]) : children[1:1]
        foreach(part -> constants_in!(found, part, "", mod, text), signature)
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

function constant(node, name, widget, text)::CodePart
    view = try
        widget isa AbstractView ? widget : widget(String(JuliaSyntax.sourcetext(node)), name)
    catch error
        FailedView(sprint(showerror, error))
    end
    ## The parser counts bytes, and a client counts characters.
    bytes = JuliaSyntax.byte_range(node)
    return CodePart(length(text, 1, first(bytes)), length(text, 1, last(bytes)), view; name, sample=sample(view), click=click(view))
end

# What `node` is when the code writes out all of it, or `nothing`: its `widget`, and its `value` for the call around it, as a function. That is
# `nothing` for a call without a widget, since computing it could do anything.
function written_in(node, mod::Module)
    kind = kind_of(node)
    plain(value) = (; widget=widget_of(() -> (value, (), ())), value=() -> value)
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
        push!(parts, name => written.value)
    end
    call() = (f, [value() for (name, value) in parts if name == ""], [Symbol(name) => value() for (name, value) in parts if name != ""])
    widget = widget_of(call)
    computed = f in (tuple, Base.vect) || kind == "call" && widget !== nothing && !(widget isa FailedView)
    return (; widget, value=computed ? (() -> ((f, given, named) = call(); f(given...; named...))) : nothing)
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
        hasmethod(widget, Base.typesof(f, given...), Tuple(map(first, named))) ? widget(f, given...; named...) : nothing
    catch error
        FailedView(sprint(showerror, error))
    end
end
