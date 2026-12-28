# # Views in the code
#
# A package or a mod can put views into the code of a [`CodeView`](@ref): a view for a part of the text, which opens below the line after a click on
# that part, and which can change it. DataBrowserWidgets does this for the values that are written out in the code, such as the `9` below:
#
# ```text
#     code_parts(Val(:widgets), "width = 9", mod)     a method of the package finds the parts, and gives each a view
#                    │
#                    ▼
#     CodePart(9, 9, NumberView("9"))                 the client marks the `9`, and a click opens the view below the line
#                    │  the user moves the slider: the view is NumberView("12") now
#                    ▼
#     as_code(NumberView("12"))                       a method of the package gives the code of the view
#                    │
#                    ▼
#     width = 12                                      the code view tries this while the user moves, and then saves it
# ```
#
# These views are like all others: a struct with states, an `output`, and a renderer or a mod that draws it.
# However, their states are in the code, so the workspace keeps nothing about them.
#
# The output of such a view is the value that the user sets with it, and any other view can follow it. If the user chooses among values,
# the output is all of them, and the selection the chosen one:
#
# ```text
#     code                  output                                 selection
#     width = 9             9                                      none
#     linestyle = :dash     :solid, :dash, :dot, … with samples    :dash
# ```
#
# Their addresses follow that of the code view. `<piece>` and `<part>` are the positions of the piece in the code view and of the part in the
# piece, counted from 1:
#
# ```text
#     view/<id of the code view>/output/parts/<piece>/<part>/output
#     view/<id of the code view>/output/parts/<piece>/<part>/selection
# ```
#
# TODO: after an edit that adds a part above, the same address belongs to another part.

"""
    CodePart(first, last, view; name="", sample="", click=nothing)

The part of a code from the character `first` to the character `last`, and the view that opens below its line after a click. `name` is what the view may show
as its name. `sample` is what the client draws after the part: a character, colors such as `"#dc143c"` or `"#440154 #fde725"`, or the lengths of the
dashes and gaps of a line, such as `"3 3"`. If `click` is a text, a click writes this text in place of the part, and opens nothing.
"""
struct CodePart
    first::Int
    last::Int
    view::AbstractView
    name::String
    sample::String
    click::Union{Nothing,String}
end
CodePart(first, last, view; name="", sample="", click=nothing) = CodePart(first, last, view, name, sample, click)

"""
    code_parts(::Val{extension}, text, mod) -> Vector{CodePart}

The parts of the Julia code `text` that get a view, in the order of the text. `mod` is the module in which the code runs. A package or a project adds a
method, with a name of its own for `extension`:

```julia
DataBrowserCore.code_parts(::Val{:todos}, text, mod) =
    [DataBrowserCore.CodePart(length(text, 1, at.offset), length(text, 1, at.offset) + 3, TodoView()) for at in eachmatch(r"TODO", text)]
```

`methods(DataBrowserCore.code_parts)` shows all extensions. If the parts of two extensions overlap, the one that starts first counts. If a
method throws, the code view shows the other parts, and the log has the error.
"""
function code_parts end

"""
    as_code(view) -> String or a Julia expression

The code that the view `view` in a code view stands for, such as `:(Pulse(\$(view.width), \$(view.height)))`. When the user changes the view, this
code replaces the part. If it is a call of the same function as before, each argument with the same value keeps its text, and so do the comments.
"""
function as_code end

# The parts of `text` from all extensions. A project can define an extension after the code view started to run.
function code_parts(text::AbstractString, mod::Module)::Vector{CodePart}
    found = CodePart[]
    for method in methods(code_parts)
        extension = Base.unwrap_unionall(method.sig).parameters[2]
        extension isa DataType && extension <: Val && isconcretetype(extension) || continue
        try
            append!(found, Base.invokelatest(code_parts, extension(), text, mod))
        catch error
            @error "The extension $(extension.parameters[1]) of the code view failed" exception = (error, catch_backtrace()) maxlog = 1
        end
    end
    sort!(found; by=part -> part.first)
    ends = 0
    return filter!(part -> part.first > ends && (ends = part.last; true), found)
end

# What a client gets of a part.
described_part((; first, last, view, name, sample, click)::CodePart) = (; first, last, name, sample, click,
    type=qualified(typeof(view)), kind=part_kind(view), state=Dict{String,Any}(String(field.name) => stored(field.value) for field in view_fields(view)))
# A view that only stands in the code needs no method of `kind`: its type is its kind.
part_kind(view::AbstractView) = hasmethod(DataBrowserAPI.kind, Tuple{Type{typeof(view)}}) ? String(DataBrowserAPI.kind(view)) : String(nameof(typeof(view)))

# The view `view` with the values `given` in place of those of its states.
with_values(view::AbstractView, given) = with_fields(view, [haskey(given, field.name) ? taken_state(field.type, given[field.name]) : field.value for field in view_fields(view)])
symbol_keys(given) = Dict{Symbol,Any}(Symbol(name) => value for (name, value) in pairs(given))
# A client sends `3` as a `UInt8`, which Julia would write into the code as `0x03`.
sent(value) = value
sent(value::Base.BitUnsigned) = value > typemax(Int) ? value : Int(value)
sent(values::AbstractVector) = map(sent, values)

"""
    change_part!(workspace, address, change) -> (; text, sample, version)

Internal. Change the part of the file at `address` that a view in the code stands for. `change` has the first and the last character of the part,
`first` and `last`, the `version` of the file in which these characters were counted, and either the new values of the states of the view, `state`, or
the new text of the part, `new`. With `trial=true`, the file stays as it is (see [`write_file`](@ref)). The result is the new text of the part, with
its sample, and the version of the file after the change, so that a client can tell its own changes from those of others.
"""
function change_part!(workspace::Workspace, address::AbstractString, change)
    (; version, first, last, state, new, trial) = (; trial=false, state=nothing, new=nothing, symbol_keys(change)...)
    (; path, text) = text_of_version(workspace, address, version)
    1 <= first <= last <= length(text) || error("'$address' has no characters $first to $last")
    ## An extension can need the code around the part, such as the name that gets the value.
    (; line, before, constant, after) = statement_around(text, first, last)
    old = String(constant)
    mod = module_of(path, line, before * old * after)
    function part_of(code)
        found = code_parts(before * code * after, mod)
        at = findfirst(part -> (part.first, part.last) == length(before) .+ (1, length(code)), found)
        return at === nothing ? nothing : found[at]
    end
    part = part_of(old)
    part === nothing && error("'$old' has no view in the code now")
    new = new !== nothing ? String(new) : Base.invokelatest(rewritten, old, Base.invokelatest(as_code, with_values(part.view, Dict(name => sent(value) for (name, value) in symbol_keys(state)))), mod)
    new == old && trial || write_file(workspace, address, (; version, first, last, new, trial))
    changed = part_of(new)
    return (; text=new, sample=changed === nothing ? "" : changed.sample, version=trial && is_tracked(path) ? version : text_version(spliced(text, first, last, new)))
end

# The text of the code `new`, which replaces `old`. In a call with the same function and as many arguments, only the arguments with other values change.
rewritten(::AbstractString, new::AbstractString, ::Module)::String = new
rewritten(::AbstractString, new, ::Module)::String = repr(new)
function rewritten(old::AbstractString, new::Expr, mod::Module)::String
    whole = sprint(Base.show_unquoted, new)
    before = Meta.parse(old; raise=false)
    parsed = JuliaSyntax.parsestmt(JuliaSyntax.SyntaxNode, old; ignore_errors=true, ignore_warnings=true)
    (Meta.isexpr(new, :call) && Meta.isexpr(before, :call) && new.args[1] == before.args[1] && length(new.args) == length(before.args)) || return whole
    any(arg -> Meta.isexpr(arg, :parameters) || Meta.isexpr(arg, :kw), [new.args; before.args]) && return whole
    nodes = JuliaSyntax.children(parsed)
    JuliaSyntax.is_infix_op_call(parsed) && (nodes = nodes[[2, 1, 3]])
    text = old
    for (node, was, now) in sort!(collect(zip(nodes, before.args, new.args)); by=((node, _, _),) -> -first(JuliaSyntax.byte_range(node)))
        was == now && continue
        span = JuliaSyntax.byte_range(node)
        text = string(text[1:prevind(text, first(span))], sprint(Base.show_unquoted, now), text[nextind(text, last(span)):end])
    end
    return text
end

# The parts of the code that a code view shows, for the outputs and selections of their views.
struct CodeParts
    pieces::Vector{Vector{CodePart}}
end
CodeParts(pieces::Vector{<:NamedTuple}) = CodeParts([piece.parts for piece in pieces])
field(x::CodeParts, piece::AbstractString) = x.pieces[parse(Int, piece)]
field(x::Vector{CodePart}, number::AbstractString) = x[parse(Int, number)]
# A view in the code. The workspace is in here only during a read. In the output of the code view, it would make the code revision follow all of its code.
struct PartView
    workspace::Workspace
    view::AbstractView
end
with_workspace(workspace::Workspace, x::CodePart) = PartView(workspace, x.view)
reached(walk::Walk, x::CodePart) = Some(with_workspace(walk.workspace, x))
field(x::PartView, name::AbstractString) = name == "output" ? PartOutput(x.workspace, x.view) :
    name == "selection" ? Base.invokelatest(selection, x.workspace, x.view) : error("A view in the code has an output and a selection, and no '$name'")

# The output of a view in the code. A client can read it for other values of the states too, since the user can have moved the view on.
struct PartOutput
    workspace::Workspace
    view::AbstractView
end
output_of(x::PartOutput; asked...) = Base.invokelatest(output, x.workspace, with_values(x.view, symbol_keys(asked)))
with_workspace(::Workspace, x::PartOutput) = output_of(x)
field(x::PartOutput, name::AbstractString) = field(output_of(x), name)
kindof(::PartOutput) = :output
part(x::PartOutput; asked...) = (; kind=:output, output=output_of(x; asked...))

# A new method of these makes no item compute again.
__init__() = CodeRevisions.leave_out!(code_parts, as_code)
