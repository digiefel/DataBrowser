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

"""
    CodeView(; code=nothing)

A view of kind `:code`, which shows code. Its input `code` follows the address of that code:

- `view/<view id>/code` is the code that makes what another view shows, such as the function that draws
  the plot of a `MakieView` (see [`DataBrowserAPI.code`](@ref)).
- `file/<path>` is a file of the project, such as `file/plots/plot.jl` (see [`Files.jl`](Files.md)).

The output is a list of pieces of code, each a named tuple `(; file, line, text, colors)`: the path of the
file, from the folder of `databrowser.toml` when the file is in there; the line of that file where the text
starts; the text; and which characters of the text are a keyword, a string and so on (see
[`code_colors`](@ref)). A file is one piece. The list is empty when `code` is `nothing`, or when the
view that it follows shows no code of the project, such as a tree, or a plot view without items. The output gets a new
revision when the code changes, also when a text editor saves its file.

```julia
view = visualize!(workspace, CodeView(; code="view/<view id>/code"); id="code")
output(view)[1].text                                                  # the code, as text
write!(workspace, "view/code/input/code", "file/<path of a file>")    # show a file instead
```
"""
struct CodeView <: AbstractView
    code::Union{Nothing,ViewInput}
end
CodeView(; code=nothing) = CodeView(code)
DataBrowserAPI.kind(::Type{CodeView}) = :code
follows_workspace(::CodeView) = false
DataBrowserAPI.label(view::CodeView) = code_label(view.code)
code_label(_) = "Code"
code_label(input::FollowedValue) = file_address(input.address) === nothing ? "Code" : basename(input.address)
DataBrowserAPI.output(workspace::Workspace, view::CodeView) =
    [(; piece..., colors=code_colors(piece.file, piece.text)) for piece in code_pieces(workspace, view.code)]

const CodePiece = @NamedTuple{file::String, line::Int, text::String}
code_pieces(::Workspace, ::Nothing) = CodePiece[]
code_pieces(workspace::Workspace, input::FollowedAddress) =
    code_pieces(workspace, @lock workspace.views.lock taken_input(workspace.views, input.address))
code_pieces(workspace::Workspace, input::FollowedValue) = code_pieces(workspace[input], input.address)
code_pieces(pieces::Vector{CodePiece}, _) = pieces
code_pieces(text::AbstractString, address) =
    [CodePiece((file_address(address) === nothing ? "" : chopprefix(file_address(address), "file/"), 1, text))]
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
# A view with no Julia code, such as that of a mod, has the file that its client gave.
DataBrowserAPI.code(::Workspace, view::ClientView) = isempty(view.file) ? Method[] : [(; view.file)]

# The value at `view/<x>/code`. The project may have defined a method after this task started. The
# files that hold the code are kept, since a change of one of them changes the value (see `follow_file`).
function view_code(workspace::Workspace, x::AbstractString)::Vector{CodePiece}
    places = Base.invokelatest(DataBrowserAPI.code, workspace, current_view(workspace, x))
    files = String[file for file in map(whole_file, places) if file !== nothing]
    @lock workspace.views.lock workspace.views.code_files[x] = files
    foreach(file -> follow_file(workspace, file), files)
    return unique!(CodePiece[code_piece(workspace, place) for place in places])
end
whole_file(::Any) = nothing
whole_file(place::NamedTuple{(:file,)}) = file_address("file/" * place.file)

# The text of one place that `DataBrowserAPI.code` gives.
code_piece(::Workspace, place::NamedTuple{(:text,)}) = CodePiece(("", 1, place.text))
code_piece(workspace::Workspace, place::NamedTuple{(:file,)}) = CodePiece((place.file, 1, read_file(workspace, "file/" * place.file, 0).text))
# Revise tells CodeTracking where a method is after edits above it moved it. A method of a file that Revise
# does not track is at the line where Julia read it, so after such an edit the text can be another one.
# The text of a method defined in the REPL comes from the history of the REPL. If its text is
# nowhere, as in a script given to `julia -e`, the piece has only the place.
function code_piece(workspace::Workspace, method::Method)
    file, line = CodeTracking.whereis(method)
    source = try
        CodeTracking.src_from_file_or_REPL(file)
    catch
        nothing
    end
    source === nothing && return CodePiece((file, line, ""))
    first_line, text = statement_at(source, line)
    inside = relpath(file, workspace.folder)
    return CodePiece((isabspath(file) && !startswith(inside, "..") ? replace(inside, '\\' => '/') : file, first_line, text))
end

"""
    statement_at(source, line) -> (first_line, text)

Internal. The statement of the Julia code `source` that defines the function at `line`, with its
docstring. For a function that is part of a call, such as the function `draw` below, the statement
is the whole call, which says what the function is for:

```text
    line 10    register_plot!(project, :trace, "I–V";    ◀─ the statement starts here
    line 11        setup=(data, metadata) -> Figure(),
    line 12        draw=function (data, metadata, figure)   ◀─ the function at line 12
    line 13            ...
    line 14        end)                                  ◀─ and ends here
```
"""
function statement_at(source::AbstractString, line::Integer)::Tuple{Int,String}
    parsed = JuliaSyntax.parseall(JuliaSyntax.SyntaxNode, source; ignore_errors=true, ignore_warnings=true)
    lines(node) = first(JuliaSyntax.source_location(parsed.source, JuliaSyntax.first_byte(node))):first(JuliaSyntax.source_location(parsed.source, JuliaSyntax.last_byte(node)))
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
    found === nothing && return Int(line), ""
    return first(lines(found)), String(JuliaSyntax.sourcetext(found))
end

# Give the address of the code of each view a new revision when that code may be other than at the last pass of
# `tell!`: when the output of the view changed, since other items can have another plot, when a
# method was defined, or when Revise loaded a file, which can move a method. A change of a file that is
# itself the code of a view comes from `follow_file`. Return whether an input follows one of them.
# The caller holds the lock of the views.
function raise_code!(views::Views, told::Told, inputs)::Bool
    followed = false
    for x in keys(views.views)
        address = string(ViewAddress(x, :code))
        stamp = (get(views.revisions, string(ViewAddress(x, :output)), 0), Base.get_world_counter(), FILE_LOADS[])
        before = get(told.codes, x, nothing)
        told.codes[x] = stamp
        (before === nothing || before == stamp) && continue
        raise!(views, address)
        followed |= any(((_, input, _),) -> value_base(input) == address, inputs.declared)
    end
    filter!(found -> haskey(views.views, found.first), told.codes)
    return followed
end
