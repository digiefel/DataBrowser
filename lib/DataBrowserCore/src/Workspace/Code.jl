# # The code of a view
#
# The address `view/<view id>/code` holds the Julia code that makes what a view shows, as a list of
# pieces, each with its `file`, the `line` where it starts, and its `text`. The function
# `DataBrowserAPI.code` of the view says where that code is, and this file finds the text:
#
# ```text
#     view                            code(workspace, view)               a piece
#     a view of the project           its method of `output`              the method, in its file
#     a view of a mod without Julia   the file of the mod                 the whole file
#     a MakieView                     the functions that draw its plot    the call of `register_plot!`
#     a GraficoView with a file       the file                            the whole file
#     a GraficoView without a file    the plot, printed as code           the text, with no file
#     a TreeView, a TableView, ...    nowhere in the project              none
# ```
#
# A `CodeView` shows code: that of a view or of a file. Its input `code` follows an address,
# so the view shows other code as soon as the user chooses another plot, or saves the file:
#
# ```text
#     view/<view id>/code ──┐
#                           ├──▶ view/<id of the code view>/input/code ──▶ its output, a list of pieces
#     file/<path> ──────────┘
# ```
#
# A code view can also run the code and show the value of each variable, in the code or in another
# view (see [The values of the variables](#The-values-of-the-variables)).

"""
    CodeView(; code=nothing, items=nothing, views=Dict())

A view of kind `:code`, which shows code. Its input `code` follows the address of that code:

- `view/<view id>/code` is the code that makes what another view shows, such as the function that draws
  the plot of a `MakieView` (see [`DataBrowserAPI.code`](@ref)).
- `file/<path>` is a file of the project, such as `file/plots/plot.jl` (see [`Files.jl`](Files.md)).

The input `items` holds the items that the code runs on, for the values of its variables. While it is
`nothing`, these are the items of the view whose code this view shows.

The state `views` says which variables show their value in the code. It holds a data view for each of
them, by the path of the variable, such as `"1/total"` for the variable `total` of the first
function (see [`variable_places`](@ref)). A click on a variable adds a `SmartView` or removes it again.

The output is `(; pieces, variables, shown)`:

- `pieces` is a list of pieces of code, each a named tuple `(; file, version, line, start, text, variables, colors, parts)`: the path of the
  file, from the folder of `databrowser.toml` when the file is in there; the version of the file, which is another one after each edit; the line of that file where the text
  starts, and the character; the text; the variables in it; which characters of the text are a keyword, a string and so on (see
  [`code_colors`](@ref)); and the parts with a view that changes them (see [`CodePart`](@ref)), none for a file outside the project. A file is one piece. The list is empty when `code` is `nothing`, or when the
  view that it follows shows no code of the project, such as a tree, or a plot view without items.
- `variables` leads to the value of each variable: `view/<view id>/output/variables/1/total` is
  an address that any view can follow, and `variables[1]["total"]` is that value in Julia. If the function gives `total`
  a value at several places, this is the last one, and `total:1` is the value from the first place. The code runs when
  something first reads a value.
- `shown` leads to what the data view of each variable in `views` shows.

The output gets a new revision when the code or the items change, also when a text editor saves the file of the code.

```julia
view = visualize!(workspace, CodeView(; code="view/<view id>/code"); id="code")
output(view).pieces[1].text                                           # the code, as text
output(view).variables[1]["<name>"]                                   # the value of a variable
write!(workspace, "view/code/state/views/1%2F<name>", SmartView())    # show it in the code
write!(workspace, "view/code/input/code", "file/<path of a file>")    # show a file instead
```
"""
struct CodeView <: AbstractView
    code::Union{Nothing,ViewInput}
    items::Union{Nothing,ViewInput}
    views::Dict{String,AbstractDataView}
end
CodeView(; code=nothing, items=nothing, views=Dict{String,AbstractDataView}()) = CodeView(code, items, views)
DataBrowserAPI.kind(::Type{CodeView}) = :code
follows_workspace(::CodeView) = false
DataBrowserAPI.label(view::CodeView) = code_label(code_address(view))
code_label(::Nothing) = "Code"
code_label(address::String) = file_address(address) === nothing ? "Code" : basename(address)
# The address of the code that `view` shows, or `nothing` when it shows none.
code_address(view::CodeView)::Union{Nothing,String} = view.code === nothing || isempty(view.code.addresses) ? nothing : first(view.code.addresses)
function DataBrowserAPI.output(workspace::Workspace, view::CodeView)
    pieces = [(; piece..., colors=code_colors(piece.file, piece.text), parts=parts_of(workspace, piece))
              for piece in code_pieces(workspace, code_address(view))]
    x = READ_VIEW[]
    return CodeOutput(pieces, Variables(() -> run_code(workspace, x, view)), ShownVariables(x, view.views), CodeParts(pieces))
end

const CodePiece = @NamedTuple{file::String, version::String, line::Int, start::Int, text::String, variables::Vector{Tuple{Int,Int,String}}}
CodePiece(file, line, text) = CodePiece((file, text_version(text), line, 1, text, []))
# The parts of `piece` with a view: only in a Julia file of the project, since a view changes the file, and not in one of a package elsewhere.
function parts_of(workspace::Workspace, piece)::Vector{CodePart}
    path = endswith(piece.file, ".jl") ? file_path(workspace, "file/" * piece.file) : nothing
    return path === nothing || !isfile(path) ? CodePart[] : all_code_parts(piece.text, module_of(path, piece.line, piece.text))
end
code_pieces(::Workspace, ::Nothing) = CodePiece[]
code_pieces(workspace::Workspace, address::String) = code_pieces(workspace[ViewInput(address)], address)
code_pieces(pieces::Vector{CodePiece}, _) = pieces
code_pieces(text::AbstractString, address) =
    [CodePiece(file_address(address) === nothing ? "" : chopprefix(file_address(address), "file/"), 1, text)]
code_pieces(_, address) = throw(ArgumentError("A code view shows the code of a view, such as 'view/plot/code', or a text, such as 'file/plots/plot.jl', and '$address' is none"))

"""
    code_colors(file, text) -> Vector{Tuple{Int,Int,Symbol}}

Internal. What each part of the Julia code `text` is, for a client to give it a color: the first
character, the last character, and the kind, in the order of the text. For example:

```text
    text      x = sin(1)  # up
              1 3 5   9   13

    colors    (3, 3, :assignment)  (5, 7, :funcall)  (9, 9, :number)  (13, 16, :comment)
```

The kinds are those of `JuliaSyntaxHighlighting`, the package with which the REPL of Julia colors its input,
without their prefix `julia_`. It reads the text with Julia's own parser, so the colors are right for all
code that Julia accepts, and unfinished code gets colors too. Names of variables and brackets
have no kind. A file of another language, such as the JavaScript of a mod, gives an empty list.
"""
function code_colors(file::AbstractString, text::AbstractString)
    colors = Tuple{Int,Int,Symbol}[]
    lowercase(splitext(file)[2]) in ("", ".jl") || return colors
    found = filter(mark -> mark.label === :face, Base.annotations(JuliaSyntaxHighlighting.highlight(text)))
    ## The regions count bytes, and a client counts characters.
    character = cumsum(isvalid(text, byte) for byte in 1:ncodeunits(text))
    colored = 0
    for (; region, value) in sort!(found; by=mark -> first(mark.region))
        kind = chopprefix(String(value), "julia_")
        ## The type `Vector{Int}` has a region of its own, and so does the `Int` in it.
        (first(region) <= colored || startswith(kind, "rainbow") || kind == "parentheses") && continue
        colored = last(region)
        push!(colors, (character[first(region)], character[last(region)], Symbol(kind)))
    end
    return colors
end

# A view that a project or a package adds shows what its method of `output` gives. The views that come with
# DataBrowserCore show no code of the project.
DataBrowserAPI.code(::Workspace, view::AbstractView) = collect(methods(output, Tuple{Workspace,typeof(view)}))
DataBrowserAPI.code(::Workspace, ::Union{TreeView,MetadataTable,CodeView}) = Method[]
DataBrowserAPI.code(::Workspace, x::OnItems) = data_view_code(x.view)
data_view_code(view::AbstractDataView) = collect(methods(output, Tuple{Any,typeof(view)}))
data_view_code(::Union{SmartView,TableView,ImageView,TextView,PageView,StructureView}) = Method[]
# A data view shows each of its items with a call of its own. The code runs on the first item that did not fail,
# once its data is computed.
function DataBrowserAPI.calls(workspace::Workspace, x::OnItems)
    followed_value(workspace, x.items) === nothing || return [(output, workspace[x.items], x.view)]
    ids = items(workspace, x.items)
    for id in ids[within(x.range, length(ids))]
        processed(workspace, [id]) || return []
        readiness(workspace, id) == FAILED || return [(output, data(only(workspace[[id]])), x.view)]
    end
    return []
end
# A view with no Julia code, such as that of a mod, has the file that its client gave.
DataBrowserAPI.code(::Workspace, view::ClientView) = isempty(view.file) ? Method[] : [(; view.file)]

# What `DataBrowserAPI.code` gives for `view`, the view `x`. The project may have defined a method after this task started. The
# files that hold the code are kept, since a change of one of them changes the code and the output (see `follow_file`).
function code_places(workspace::Workspace, x::AbstractString, view::AbstractView)::Vector
    places = Base.invokelatest(DataBrowserAPI.code, workspace, view)
    files = String[file for file in map(whole_file, places) if file !== nothing]
    @lock workspace.views.lock workspace.views.code_files[x] = files
    foreach(file -> follow_file(workspace, file), files)
    return places
end

# The value at `view/<x>/code`.
function view_code(workspace::Workspace, x::AbstractString)::Vector{CodePiece}
    places = code_places(workspace, x, current_view(workspace, x))
    pieces = CodePiece[]
    for (number, place) in enumerate(places)
        piece = code_piece(workspace, place, number)
        ## The functions `setup` and `draw` of a plot are in one call, and so in one piece.
        at = findfirst(other -> (other.file, other.line, other.text) == (piece.file, piece.line, piece.text), pieces)
        at === nothing ? push!(pieces, piece) : union!(pieces[at].variables, piece.variables)
    end
    foreach(piece -> sort!(piece.variables), pieces)
    return pieces
end
whole_file(::Any) = nothing
whole_file(place::NamedTuple{(:file,)}) = file_address("file/" * place.file)

# The text of one place that `DataBrowserAPI.code` gives, the `number`th.
code_piece(::Workspace, place::NamedTuple{(:text,)}, _) = CodePiece("", 1, place.text)
code_piece(workspace::Workspace, place::NamedTuple{(:file,)}, _) = CodePiece(place.file, 1, read_file(workspace, "file/" * place.file, 0).text)
function code_piece(workspace::Workspace, method::Method, number)
    (; file, version, first_line, start, text, line) = method_source(method)
    inside = relpath(file, workspace.folder)
    return CodePiece((isabspath(file) && !startswith(inside, "..") ? replace(inside, '\\' => '/') : file, version, first_line, start, text,
        code_variables(text, line, number)))
end
# The statement that defines `method`: its file with the version of its text, its first line and first character there, its text, and the line of the text where the function starts.
# Revise tells CodeTracking where a method is after edits above it moved it. A method of a file that Revise
# does not track is at the line where Julia read it, so after such an edit the text can be another one.
# The text of a method defined in the REPL comes from the history of the REPL. If its text is
# nowhere, as in a script given to `julia -e`, it is empty.
function method_source(method::Method)
    file, line = CodeTracking.whereis(method)
    source = try
        CodeTracking.src_from_file_or_REPL(file)
    catch
        nothing
    end
    source === nothing && return (; file, version="", first_line=line, start=1, text="", line=1)
    first_line, start, text = statement_at(source, line)
    return (; file, version=text_version(source), first_line, start, text, line=line - first_line + 1)
end

"""
    statement_at(source, line) -> (first_line, start, text)

Internal. The statement of the Julia code `source` that defines the function at `line`, with its
docstring, and the line and the character of `source` where it starts. For a function that is part of a call, such as the function `draw` below, the statement
is the whole call, which says what the function is for:

```text
    line 10    register_plot!(project, :trace, "I–V";    ◀─ the statement starts here
    line 11        setup=(data, metadata) -> Figure(),
    line 12        draw=function (data, metadata, figure)   ◀─ the function at line 12
    line 13            ...
    line 14        end)                                  ◀─ and ends here
```
"""
function statement_at(source::AbstractString, line::Integer)::Tuple{Int,Int,String}
    parsed = JuliaSyntax.parseall(JuliaSyntax.SyntaxNode, source; ignore_errors=true, ignore_warnings=true)
    lines(node) = node_lines(parsed.source, node)
    ## From the whole file inwards: the last statement on the way to the node that starts at `line`.
    node, found = parsed, nothing
    while !JuliaSyntax.is_leaf(node)
        inner = findfirst(child -> line in lines(child), JuliaSyntax.children(node))
        inner === nothing && break
        in_block = JuliaSyntax.kind(node) in (JuliaSyntax.Kind("toplevel"), JuliaSyntax.Kind("block"))
        node = JuliaSyntax.children(node)[inner]
        in_block && (found = node)
        first(lines(node)) == line && break
    end
    found === nothing && return Int(line), 1, ""
    return first(lines(found)), length(source, 1, JuliaSyntax.first_byte(found)), String(JuliaSyntax.sourcetext(found))
end

node_lines(source, node) = first(JuliaSyntax.source_location(source, JuliaSyntax.first_byte(node))):first(JuliaSyntax.source_location(source, JuliaSyntax.last_byte(node)))

# Give the address of the code of each view a new revision when that code may be other than at the last pass of
# `tell!`: when the output of the view changed, since other items can have another plot, when a
# method was defined, when the user tunes a constant, or when Revise loaded a file, which can move a method. A change of a file that is
# itself the code of a view comes from `follow_file`. Return whether an input follows one of them.
# The caller holds the lock of the views.
function raise_code!(views::Views, told::Told, inputs)::Bool
    ## The task that loads the files wakes `tell!` again at the end.
    LOADING[] && return false
    followed = false
    for (x, view) in views.views
        address = string(ViewAddress(x, :code))
        stamp = (get(views.revisions, string(ViewAddress(x, :output)), 0), code_age(), FILE_LOADS[], Base.get_world_counter())
        before = get(told.codes, x, nothing)
        told.codes[x] = stamp
        (before === nothing || before == stamp) && continue
        raise!(views, address)
        ## The new method can be one of `code_parts`, or one that such a method calls.
        if view isa CodeView && last(before) != last(stamp)
            raise!(views, string(ViewAddress(x, :output)))
            followed = true
        end
        followed |= any(((_, input, _),) -> address in input.addresses, inputs.declared)
    end
    filter!(found -> haskey(views.views, found.first), told.codes)
    return followed
end

# ## The values of the variables
#
# A code view knows the variables of the functions that it shows, and runs these functions to get their
# values, so that the user can look inside a computation. A click on a variable shows its value below
# the line, and any other view can follow the address of the value. For the code of a plot:
#
# ```text
#     the code of the plot, at view/<view id>/code ──────┐
#                          ┌───────────────────────────┘
#                          ▼
#     items ──▶ view/<id of the code view>/output/variables ─── one run of the functions `setup` and `draw` of the plot with these items
#                 ├─ 1/<variable>    of the first function, `setup`
#                 └─ 2/<variable>    of the second function, `draw`
#                        ├──▶ any other view that follows this address
#                        └──▶ below its line in the code view, at view/<id of the code view>/output/shown/2%2F<variable>
# ```
#
# The function `DataBrowserAPI.calls` of the view gives the calls to run. One run serves every variable,
# and runs only when something reads a variable. It has the priority of what a window shows, and the
# workspace keeps its result as it keeps the output of a view. The next read runs the code again if the
# items, the states of the view, the code itself or a function that it calls changed since.
#
# TODO: the values of a run stay in memory after the user hides the last variable, until the code view leaves.

const VariablePlace = @NamedTuple{name::String, path::String, first::Int, last::Int, lines::UnitRange{Int}, argument::Bool, written::Bool}

"""
    variable_places(text, line, number) -> Vector{VariablePlace}

Internal. The places where the function at the line `line` of the Julia code `text`, counted from 1, gives a variable a value, in the
order of the text. Each has the first and the last character of the name, and a *path*: the number `number` of the function and
the name, joined by `/`. A variable that gets a value at several places has the number of the place after its name:

```text
    function draw(data, figure)         2/data:1    2/figure    arguments
        data = only(data)               2/data:2
        width = 9                       2/width                 written: the code already shows the value
        total = 0                       2/total:1               written
        for x in data                   2/x
            total += x                  2/total:2
        end
    end
```

`lines` are the lines of the assignment, where the first line of the function is 0. The variables of a function inside this one, such
as `x -> x + 1`, are left out, since they get a value at each of its calls.
"""
function variable_places(text::AbstractString, line::Integer, number::Integer)::Vector{VariablePlace}
    parsed = JuliaSyntax.parseall(JuliaSyntax.SyntaxNode, text; ignore_errors=true, ignore_warnings=true)
    places = VariablePlace[]
    f = function_at(parsed, parsed.source, line)
    f === nothing && return places
    signature, body = f
    add(node, lines; argument=false, written=false) = for name in names_in(node)
        span = JuliaSyntax.byte_range(name)
        push!(places, (; name=string(name.val), path="", first=length(text, 1, first(span)), last=length(text, 1, last(span)), lines, argument, written))
    end
    foreach(node -> add(node, 0:0; argument=true), signature)
    assigned(add, body, node -> node_lines(parsed.source, node) .- line)
    sort!(places; by=place -> place.first)
    several = Dict{String,Int}()
    return map(places) do place
        path = "$number/$(place.name)"
        count(==(place.name), (other.name for other in places)) == 1 && return (; place..., path)
        several[place.name] = get(several, place.name, 0) + 1
        return (; place..., path="$path:$(several[place.name])")
    end
end

"""
    code_variables(text, line, number) -> Vector{Tuple{Int,Int,String}}

Internal. The places of [`variable_places`](@ref) whose value a reader can't see in the code: for each one the
first and the last character of the name, and the path. This leaves out a variable whose only value is written out, as in `width = 9`,
`color = (:gray, 0.5)` or `f = x -> x + 1`. When a variable has several places, all of them are in, since each also tells whether the
run came there.
"""
function code_variables(text::AbstractString, line::Integer, number::Integer)
    places = variable_places(text, line, number)
    return [(place.first, place.last, place.path) for place in places if !(place.written && place.path == "$number/$(place.name)")]
end

kind_of(node) = string(JuliaSyntax.kind(node))
# Whether `node` makes a function. An operation with `do` has one in its last part.
makes_function(node) = kind_of(node) in ("function", "->", "do", "macro", "generator")

# The arguments and the body of the function in `node` that starts at `line`: the outermost one, as a
# function can start with another one on its line; or else the innermost one around `line`.
function function_at(node, source, line)
    JuliaSyntax.is_leaf(node) && return nothing
    if kind_of(node) in ("function", "->", "do") && first(node_lines(source, node)) == line
        return signature_and_body(node)
    end
    for child in JuliaSyntax.children(node)
        line in node_lines(source, child) || continue
        found = function_at(child, source, line)
        found === nothing || return found
    end
    return kind_of(node) in ("function", "->", "do") ? signature_and_body(node) : nothing
end
function signature_and_body(node)
    children = JuliaSyntax.children(node)
    length(children) < 2 && return nothing
    signature = children[1]
    while kind_of(signature) == "where" || startswith(kind_of(signature), "::") && kind_of(JuliaSyntax.children(signature)[1]) in ("call", "where")
        signature = JuliaSyntax.children(signature)[1]
    end
    JuliaSyntax.is_leaf(signature) && return [signature], children[2]
    ## The first child of `draw(data)` is the name of the function; `(data, figure)` has none.
    return JuliaSyntax.children(signature)[(kind_of(signature) == "call" ? 2 : 1):end], children[2]
end

# The names that get a value in `node`, an argument or the left side of `=`: a name, a name
# with a type or a default, or several of them.
function names_in(node)::Vector{Any}
    kind = kind_of(node)
    kind == "Identifier" && return [node]
    JuliaSyntax.is_leaf(node) && return []
    children = JuliaSyntax.children(node)
    ## `::Int` names no variable.
    kind in ("::", "=", "...") && return kind == "::" && length(children) == 1 ? [] : names_in(children[1])
    return kind in ("tuple", "parameters", "cartesian_iterator") ? reduce(vcat, map(names_in, children); init=[]) : []
end

# Call `add(names, lines; written)` for each assignment in the code of `node`, outside the functions in it. `lines` gives the lines of a node.
function assigned(add, node, lines)::Nothing
    kind = kind_of(node)
    (JuliaSyntax.is_leaf(node) || makes_function(node) || kind in ("quote", "global")) && return nothing
    children = JuliaSyntax.children(node)
    kind in ("=", "op=", "in") && add(children[1], lines(node); written=kind == "=" && is_written(children[2]))
    kind == "catch" && add(children[1], lines(children[1]))
    ## In `plot(x; color=:red)` and `(color=:red,)`, `=` gives a name to a value. In `(x = f()) > 1`, it is an assignment.
    names_values = kind in ("call", "dotcall", "tuple", "parameters", "ref", "curly", "vect") && !JuliaSyntax.is_infix_op_call(node)
    for child in (kind in ("=", "op=", "in") ? children[2:end] : children)
        if names_values && kind_of(child) == "=" && !JuliaSyntax.is_leaf(child)
            foreach(inner -> assigned(add, inner, lines), JuliaSyntax.children(child)[2:end])
        else
            assigned(add, child, lines)
        end
    end
    return nothing
end

# Whether `node` is a value written out, such as `9`, `"text"`, `:red`, `(1, 2)` or a function, so that running it shows nothing new.
function is_written(node)::Bool
    kind = kind_of(node)
    JuliaSyntax.is_leaf(node) && return kind == "Identifier" ? node.val in (:nothing, :missing) :
        kind in ("Integer", "BinInt", "OctInt", "HexInt", "Float", "Float32", "Bool", "Char", "String")
    children = JuliaSyntax.children(node)
    kind in ("->", "function") && return true
    kind == "quote" && return all(JuliaSyntax.is_leaf, children)
    kind == "=" && return is_written(children[end])
    return kind in ("string", "char", "tuple", "parameters", "vect", "vcat", "hcat", "row") && all(is_written, children)
end

"""
    ShownVariables(view_id, views)

Internal. The variables that the code view `view_id` shows in the code, each with its data view, by the path of the variable.
The address `view/<view id>/output/shown/<path>` gives the value of a variable as its data view shows it, in the form that an item has in
the output of a data view, so a client draws both in the same way.
"""
struct ShownVariables
    view_id::String
    views::Dict{String,AbstractDataView}
end
function field(x::ShownVariables, path::AbstractString)
    view = get(() -> error("The code view shows no variable '$path'"), x.views, path)
    return VariableShown(ValueShown(path, "view/$(x.view_id)/output/variables/$path", view))
end

"""
    CodeRun(view_id, shown, items, code)

Internal. A run of the code of the view `shown` for the code view `view_id`, whose input `items` is `items`. `code` is the
[`code_version`](@ref) of the functions. The workspace computes its [`output`](@ref DataBrowserAPI.output) as it computes that of
a view: a [`RunValues`](@ref) with a dictionary for each function of the code, in the order of `DataBrowserAPI.code`.
"""
struct CodeRun <: AbstractView
    view_id::String
    shown::String
    items::Union{Nothing,ViewInput}
    code::String
end

# The values of a run are current while the version of the code, the output of the view and the items of the code view
# stay the same. The output of the code view itself gets a new revision after every new method in Julia, so it does not count here.
function argument_revision(workspace::Workspace, x::OutputOf{CodeRun})::UInt64
    addresses = ("view/$(x.view.shown)/output", "view/$(x.view_id)/input/items")
    return hash(argument_id(x), hash(@lock workspace.views.lock map(address -> get(workspace.views.revisions, address, 0), addresses)))
end

# The values of the variables of the code that the code view `view`, with the id `x`, shows.
function run_code(workspace::Workspace, x::AbstractString, view::CodeView)::Vector{Dict{String,Any}}
    found = code_address(view)
    address = found === nothing ? nothing : view_address(found)
    address !== nothing && address.part === :code || return []
    places = Base.invokelatest(DataBrowserAPI.code, workspace, run_on(current_view(workspace, address.view), view.items))
    return compute(workspace, x, CodeRun(x, address.view, view.items, code_version(filter(place -> place isa Method, places)))).values
end

"""
    code_version(methods) -> String

Internal. A text that changes when Julia evaluates one of `methods` again, or when a function that they can call changes (see
[`CodeRevisions.jl`](../CodeRevisions.md)).
"""
code_version(methods::Vector)::String = join((code_revision(methods).hash, (method.primary_world for method in methods)...), ' ')

"""
    Variables(values)

Internal. The values that a run of the code gives. The code runs when something first reads a value: at the address of a variable, or
in Julia as `output(view).variables[2]["peak"]`.
"""
struct Variables
    ## The function that runs the code. With a `Workspace` here instead, the code revision of the output would follow
    ## the code of the whole workspace.
    values::Function
end
# A copy of the function would copy the workspace that it holds.
DataBrowserCache.safe_copy(x::Variables, ::Ref{Int}) = x
Base.getindex(x::Variables, number::Integer) = x.values()[number]
field(x::Variables, number::AbstractString) = x[parse(Int, number)]
kindof(::Variables) = :structure
part(x::Variables, ::Val{:structure}; asked...) = part(Tuple(x.values()), Val(:structure); asked...)
Base.show(io::IO, x::Variables) = print(io, "the values of the variables, such as `variables[1][\"<name>\"]`")

"""
    CodeOutput(pieces, variables, shown, parts)

Internal. The output of a [`CodeView`](@ref). A read of it gives the pieces alone. Its address continues into the
values of the variables, as `view/<view id>/output/variables/2/peak`, and into what the data view of a
variable shows, as `view/<view id>/output/shown/2%2Fpeak`, and into the output of a view in the code, as
`view/<view id>/output/parts/1/3` for the third part of the first piece.
"""
struct CodeOutput{P}
    pieces::P
    variables::Variables
    shown::ShownVariables
    parts::CodeParts
end
brief(x::CodeOutput) = (; pieces=[(; piece..., parts=map(described_part, piece.parts)) for piece in x.pieces])
part(x::CodeOutput, kind::Val{:structure}; asked...) = part(brief(x), kind; asked...)

"""
    RunValues(values)

Internal. The value of each variable of a run, by its name, for each function of the code. Every read gets the values themselves. A copy
for each read, as other results have, would copy all variables to show one, and some values, such as a task, have no copy.
So a view that follows a variable must not change it.

TODO: the memory cache does not count the bytes of these values.
"""
struct RunValues
    values::Vector{Dict{String,Any}}
end
DataBrowserCache.safe_copy(x::RunValues, ::Ref{Int}) = x

function DataBrowserAPI.output(workspace::Workspace, x::CodeRun)
    ## A view in the mode `single` shows its last run, so its variables have the values of the same items.
    view = run_on(something(view_to_run(workspace, x.shown), current_view(workspace, x.shown)), x.items)
    places = Base.invokelatest(DataBrowserAPI.code, workspace, view)
    values = Dict{String,Any}[Dict() for _ in places]
    variables = [place isa Method ? variable_places((source = method_source(place); source.text), source.line, number) : VariablePlace[] for (number, place) in enumerate(places)]
    ## A function that does not run leaves its variables without a value.
    for (number, places) in enumerate(variables), name in value_names(places)
        values[number][name] = Failure("No value: the items of the view are not computed yet, or this function does not run for them")
    end
    for (f, args...) in Base.invokelatest(DataBrowserAPI.calls, workspace, view)
        number = findfirst(==(Base.invokelatest(which, f, Base.typesof(args...))), places)
        number === nothing || merge!(values[number], local_values(f, args, variables[number], places[number].line))
    end
    return RunValues(values)
end

# `view` with the items `items` in its first input, or `view` itself when `items` is `nothing`.
run_on(view::AbstractView, ::Nothing) = view
function run_on(view::AbstractView, items::ViewInput)
    fields = view_fields(view)
    first_input = findfirst(field -> field.role === :input, fields)
    return with_fields(view, [i == first_input ? items : field.value for (i, field) in enumerate(fields)])
end

# `JuliaInterpreter` keeps the code of the functions that it ran, and two runs at once can disturb each other.
const RUNS_LOCK = ReentrantLock()

# The names of the values of a run: each variable, for its last value, and each of its places when it has several.
value_names(places) = unique!([(place.name for place in places)..., (value_name(place) for place in places)...])
value_name(place::VariablePlace) = String(split(place.path, '/'; limit=2)[2])

"""
    local_values(f, args, places, line) -> Dict{String,Any}

Internal. The values that the variables at `places` get in the call `f(args...)`, where `f` starts at the line `line` of
its file:

```text
    total = 0             "total:1" => 0
    for x in [2, 3]       "x" => 3                a loop leaves the value of its last pass
        total += x        "total:2" => 5          and "total" => 5, the last value of all
    end
```

The call runs in `JuliaInterpreter`, one statement at a time, and every function that `f` calls runs compiled, so the
run takes about as long as a normal call. If the call throws an error, the variables have the values from just before it,
and those that have none yet hold the error, so that the user can see what led to it.

A value is not copied. If the code changes it later, as `push!(values, x)` does, it shows as it is at the end.

TODO: a loop in `f` itself runs in the interpreter too, which is much slower than compiled code.
"""
function local_values(@nospecialize(f), @nospecialize(args::Tuple), places::Vector{VariablePlace}, line::Integer)::Dict{String,Any}
    ## With `@nospecialize`, Julia compiles this function once, and not again for the items of each plot, which takes seconds.
    values = Dict{String,Any}()
    got(place, value) = (values[place.name] = values[value_name(place)] = value)
    reason = "No value: this run of the function did not get to it"
    @lock RUNS_LOCK try
        frame = JuliaInterpreter.enter_call(f, args...)
        ## A function with keywords calls another one, which holds its code.
        frame = JuliaInterpreter.maybe_step_through_wrapper!(frame)
        for variable in JuliaInterpreter.locals(frame), place in places
            place.argument && place.name == String(variable.name) && got(place, variable.value)
        end
        targets = [assignment(frame, at, places, line) for at in eachindex(frame.framecode.src.code)]
        interpreter = JuliaInterpreter.NonRecursiveInterpreter()
        while true
            at = frame.pc
            next = JuliaInterpreter.step_expr!(interpreter, frame)
            next isa Int || break
            ## After an error that the function catches, the run goes on elsewhere.
            (targets[at] === nothing || next != at + 1) && continue
            slot, place = targets[at]
            value = something(frame.framedata.locals[slot])
            ## Julia keeps a variable that a function inside `f` changes in a box, which is empty at first.
            value isa Core.Box ? isdefined(value, :contents) && got(place, value.contents) : got(place, value)
        end
    catch error
        reason = "No value: the function failed before. " * sprint(showerror, error)
    end
    foreach(name -> get!(values, name, Failure(reason)), value_names(places))
    return values
end

# The slot to which the statement `at` of the code of `frame` gives a value, and the place in the text where this happens, or `nothing`
# for another statement. A slot is where the interpreter keeps a variable. Among several places of one variable, it is the
# innermost one around the line of the statement, as in `x = if a; x = 1; else 2 end`.
function assignment(frame, at::Int, places::Vector{VariablePlace}, line::Integer)::Union{Nothing,Tuple{Int,VariablePlace}}
    slot = assigned_slot(frame.framecode.src.code[at], frame.framecode.src.code)
    slot === nothing && return nothing
    name = String(frame.framecode.src.slotnames[slot])
    named = filter(place -> !place.argument && place.name == name, places)
    length(named) == 1 && return slot, only(named)
    found = something(JuliaInterpreter.linenumber(frame, at), line) - line
    around = filter(place -> found in place.lines, named)
    return isempty(around) ? nothing : (slot, last(sort!(around; by=place -> (first(place.lines), -last(place.lines)))))
end
assigned_slot(_, _) = nothing
function assigned_slot(statement::Expr, code)
    statement.head === :(=) && return slot_number(statement.args[1], code)
    ## A variable in a box gets its value through `setfield!(box, :contents, value)`.
    sets = statement.head === :call && length(statement.args) == 4 && statement.args[1] == QuoteNode(setfield!) && statement.args[3] == QuoteNode(:contents)
    return sets ? slot_number(statement.args[2], code) : nothing
end
slot_number(_, _) = nothing
slot_number(slot::JuliaInterpreter.SlotNumber, _) = slot.id
## The result of an earlier statement, which can be a slot itself.
slot_number(result::JuliaInterpreter.SSAValue, code) = code[result.id] isa JuliaInterpreter.SlotNumber ? code[result.id].id : nothing
