# # The code of a view
#
# A `CodeView` shows code, as a list of pieces, each with its `file`, the `line` where it starts, and its `text`. For a view, it shows the picked one of the choices at
# `views/<view id>/code` (see [`ViewCode.jl`](ViewCode.md)), and then the code of the type of the view:
#
# ```text
#     view                            the picked choice                              the code of its type
#     a view of the project           the functions that the user gave to it, if any  the methods of `output`
#     a view of a mod without Julia   none                                           the file of the mod
#     a MakieView                     where its plot was made, `setup` and `draw`    none
#     a GraficoView with a file       the file                                       none
#     a GraficoView without a file    the plot, printed as code                      none
#     a TreeView, a MetadataTable     none                                           none
# ```
#
# The input `code` of the code view follows an address, so it shows other code as soon as the user picks another choice, or saves the file. A list shows all that is in it:
#
# ```text
#     views/<view id>/code ──┐
#     files/<path> ──────────┼──▶ views/<id of the code view>/input/code ──▶ its output, a list of pieces
#     a function ────────────┘
# ```
#
# A code view can also show the value that each variable got when the code last ran, in the code or in another
# view (see [`Variables.jl`](Variables.md)).

"""
    CodeView(; views=Dict())

A view of kind `:code`, which shows code. Its input `code` follows the address of that code:

- `views/<view id>/code` is the code that makes what another view shows, such as the functions that draw
  the plot of a `MakieView`: the picked one of its choices (see [`DataBrowserAPI.code`](@ref)), and the code of its type.
- `files/<path>` is a file of the project, such as `files/plots/plot.jl` (see [`Files.jl`](Files.md)).
- A list shows all that is in it, one below the other. It can also hold functions, as in `[<function>, "files/<path>"]`, which no view needs to use.
  TODO: a list of several has no values for its variables.

The values of the variables come from the last run of the code (see [`Variables.jl`](Variables.md)). For a view, that is the run that made what
the view shows. With the input `items`, the code runs for this code view alone, on these items. For a file, `items` holds one item, and
the functions in the file show the values from the calls of `read` and `process` that made it.
When no Julia code has loaded the file, it is a *script*, which the message `Run` runs as a whole (see [`Scripts.jl`](Scripts.md)).

The state `views` says which variables show their value in the code. It holds a data view for each of
them, by the path of the variable, such as `"1/total"` for the variable `total` of the first
function (see [`variable_places`](@ref)). A click on a variable adds a `SmartView` or removes it again.

The output is `(; pieces, variables, shown, script)`:

- `pieces` is a list of pieces of code, each a named tuple `(; file, version, line, start, text, variables, colors, parts)`: the path of the
  file, from the folder of `databrowser.toml` when the file is in there; the version of the file, which is another one after each edit; the line of that file where the text
  starts, and the character; the text; the variables in it; which characters of the text are a keyword, a string and so on (see
  [`code_colors`](@ref)); and the parts with a view that changes them (see [`CodePart`](@ref)), none for a file outside the project. A file is one piece. The list is empty when the input `code` follows nothing, or when the
  view that it follows shows no code of the project, such as a tree, or a plot view without items.
- `variables` leads to the value of each variable: `views/<view id>/output/variables/1/total` is
  an address that any view can follow, and `variables[1]["total"]` is that value in Julia. In a file, the name of the function
  replaces the number: `variables["process"]["total"]`. If the function gives `total`
  a value at several places, this is the last one, and `total:1` is the value from the first place. When something first reads a value,
  the code runs once more, unless the mode of the view or of the code view is `single` (see [`send`](@ref)).
- `shown` leads to what the data view of each variable in `views` shows.
- `script` is `nothing` for other code than a script. For a script it is `(; error)`: the error that ended its last run, as
  `(; message, line)`, or `nothing`. The variables outside its functions are in `variables["top-level"]`.

The output gets a new revision when the code or the items change, also when a text editor saves the file of the code.

```julia
workspace.views["<view id>"] = CodeView()
workspace["views/<view id>/input/code"] = "views/<id of the view to follow>/code"
view = workspace.views["<view id>"]
output(view).pieces[1].text                                                          # the code, as text
output(view).variables[1]["<name>"]                                                  # the value of a variable
workspace["views/<view id>/state/views/1%2F<name>"] = SmartView()                     # show it in the code
workspace["views/<view id>/input/code"] = "files/<path>"                              # show a file instead
workspace["views/<view id>/input/items"] = ["items/<item id>"]                        # with the values for this item
output(view).variables["process"]["<name>"]                                          # of a variable in the function `process`
```
"""
struct CodeView <: AbstractView
    views::Dict{String,AbstractView}
end
CodeView(; views=Dict{String,AbstractView}()) = CodeView(views)
DataBrowserAPI.kind(::Type{CodeView}) = :code
DataBrowserAPI.label(x::PlacedView{CodeView}) = code_label(code_address(x))
code_label(::Nothing) = "Code"
# A new code view shows no code until the user gives it some.
linked(::Workspace, view::PlacedView{CodeView}, ::AbstractString) = view
code_label(address::String) = file_address(address) === nothing ? "Code" : basename(address)
# An input of a code view holds a function as its name, such as `Main.merged`.
is_function_name(address::AbstractString)::Bool = !occursin('/', address) && occursin('.', address)
# The address of the code that `view` shows, or `nothing` when it shows none.
code_address(view::PlacedView{CodeView})::Union{Nothing,String} = code_address(input(view, :code))
code_address(given::ViewInput)::Union{Nothing,String} = isempty(given.addresses) ? nothing : first(given.addresses)
function DataBrowserAPI.output(workspace::Workspace, code::ViewInput, items::ViewInput, view::CodeView)
    pieces = [(; piece..., colors=code_colors(piece.file, piece.text), parts=parts_of(workspace, piece))
              for piece in shown_pieces(workspace, code.addresses)]
    x = READ_VIEW[]
    ## A code view that is not in the workspace has the code alone.
    x == "" || run_changed_script!(workspace, x)
    script = x == "" ? nothing : code_runs!(workspace, x).script
    script === nothing || foreach(piece -> sort!(prepend!(piece.variables, script_variables(piece.text))), pieces)
    functions = unique!(String[first(eachsplit(path, '/')) for piece in pieces for (_, _, path) in piece.variables])
    return CodeOutput(pieces, Variables(key -> x == "" ? error("The workspace does not have this code view, so its variables have no values") : function_values(workspace, x, current_view(workspace, x), key), functions), ShownVariables(x, view.views), CodeParts(pieces),
        script === nothing ? nothing : (; error=@lock(workspace.view_table.lock, run_status(workspace.view_table, x)).state == "current" ? script.failure : nothing))
end

const CodePiece = @NamedTuple{file::String, version::String, line::Int, start::Int, text::String, variables::Vector{Tuple{Int,Int,String}}}
CodePiece(file, line, text) = CodePiece((file, text_version(text), line, 1, text, []))
# The parts of `piece` with a view: only in a Julia file of the project, since a view changes the file, and not in one of a package elsewhere.
function parts_of(workspace::Workspace, piece)::Vector{CodePart}
    path = endswith(piece.file, ".jl") ? file_path(workspace, "files/" * piece.file) : nothing
    return path === nothing || !isfile(path) ? CodePart[] : all_code_parts(piece.text, module_of(path, piece.line, piece.text))
end
# The pieces at one address have the values of their variables. Those of several addresses have none, since the paths of the variables count the functions of one.
shown_pieces(workspace::Workspace, addresses)::Vector{CodePiece} = length(addresses) == 1 ? code_pieces(workspace, only(addresses)) :
    CodePiece[(; piece..., variables=[]) for address in addresses for piece in code_pieces(workspace, address)]
code_pieces(pieces::Vector{CodePiece}, _) = pieces
code_pieces(text::AbstractString, address) =
    [CodePiece(file_address(address) === nothing ? "" : chopprefix(file_address(address), "files/"), 1, text)]
# A Julia file that is loaded also has the variables of its functions.
function code_pieces(workspace::Workspace, address::String)
    at = view_address(address)
    at !== nothing && at.part === :code && return view_code(workspace, at.view)
    is_function_name(address) && return pieces_of(workspace, places_of(address))
    found = code_pieces(workspace[ViewInput(address)], address)
    path = endswith(address, ".jl") && file_address(address) !== nothing ? file_path(workspace, address) : nothing
    path === nothing || !isfile(path) || length(found) != 1 || append!(only(found).variables, file_variables(path, only(found).text))
    return found
end
code_pieces(_, address) = throw(ArgumentError("A code view shows the code of a view, at 'views/<view id>/code', or a text, such as a file at 'files/<path>', and '$address' is none"))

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
    character = characters(text)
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

# Where the code of `x` is: that of the picked choice, and that of its type.
function code_of(workspace::Workspace, x::PlacedView)::Vector{Any}
    ## The project may have defined a method after this task started.
    return [has_code(x) ? Base.invokelatest(places_of, picked_code(x)) : []; with(() -> Base.invokelatest(type_code, x), RUN_IN => workspace)]
end
# The code of the type of `view`, or for a plot view, that of the picked plot. As for `DataBrowserAPI.code`, a method for `PlacedView{<view type>}` also reads the input. The views that come with DataBrowserCore show no code of the project.
type_code(x::PlacedView) = type_code(x.view)
type_code(view::AbstractView) = sort(view_methods(output, typeof(view)); by=method -> (string(method.file), method.line))
type_code(::Union{TreeView,MetadataTable,CodeView,ValueView}) = Method[]
# A view with no Julia code, such as that of a mod, has the file that its client gave.
type_code(view::ClientView) = isempty(view.file) ? Method[] : [(; view.file)]

# Where the code of `view`, the view `x`, is. The
# files that hold the code are kept, since a change of one of them changes the code and the output (see `follow_file`).
function code_places(workspace::Workspace, x::AbstractString, view::PlacedView)::Vector
    places = code_of(workspace, view)
    files = String[file for file in map(whole_file, places) if file !== nothing]
    @lock workspace.view_table.lock workspace.view_table.code_files[x] = files
    foreach(file -> follow_file(workspace, file), files)
    return places
end

# The code of the view `x`, as a code view shows it.
view_code(workspace::Workspace, x::AbstractString)::Vector{CodePiece} = pieces_of(workspace, code_places(workspace, x, current_view(workspace, x)))
# The text at each of `places`. The functions count from 1, for the paths of their variables.
function pieces_of(workspace::Workspace, places)::Vector{CodePiece}
    pieces, number = CodePiece[], 0
    for place in places
        number += place isa Method
        piece = code_piece(workspace, place, number)
        ## The functions `setup` and `draw` of a plot are in one call, and so in one piece.
        at = findfirst(other -> (other.file, other.line, other.text) == (piece.file, piece.line, piece.text), pieces)
        at === nothing ? push!(pieces, piece) : union!(pieces[at].variables, piece.variables)
    end
    foreach(piece -> sort!(piece.variables), pieces)
    return pieces
end

# The choices of the view `x` for a client: the label of each, whether it is the picked one, the state that a client writes the label to, its file, and its text.
function choice_table(workspace::Workspace, x::AbstractString)
    view = current_view(workspace, x)
    found = choices(workspace, view)
    picked = has_code(view) ? something(picked_choice(found, view.choice), first(found)) : picked_choice(found, Base.invokelatest(picked_label, view.view))
    pieces = [pieces_of(workspace, Base.invokelatest(places_of, choice)) for choice in found]
    state = has_code(view) ? :choice : Base.invokelatest(picking_state, view.view)
    return (; label=choice_labels(found), state=fill(String(state), length(found)), picked=Bool[choice === picked for choice in found],
        file=String[first(shown).file for shown in pieces], text=String[join((piece.text for piece in shown), "\n\n") for shown in pieces])
end

whole_file(::Any) = nothing
whole_file(place::NamedTuple{(:file,)}) = file_address("files/" * place.file)

# The text at one place. `number` is that of its function.
code_piece(::Workspace, place::NamedTuple{(:text,)}, _) = CodePiece("", 1, place.text)
code_piece(workspace::Workspace, place::NamedTuple{(:file,)}, _) = CodePiece(place.file, 1, read_file(workspace, "files/" * place.file, 0).text)
function code_piece(workspace::Workspace, method::Method, number)
    (; file, version, first_line, start, text, line) = method_source(method)
    return CodePiece((shown_file(workspace, file), version, first_line, start, text,
        code_variables(text, line, number, method)))
end
# A statement that made a value, such as a plot, was at the line `at` when Julia ran it. After an edit above it, it is where its text is now.
function code_piece(workspace::Workspace, (; at, text)::NamedTuple{(:at, :text)}, _)
    file = String(at.file)
    source = isfile(file) ? Base.read(file, String) : ""
    near = sort!(findall(contains(text), split(source, '\n')); by=line -> abs(line - at.line))
    first_line, start, text = something(iterate(found for found in (statement_at(source, line) for line in (at.line, near...)) if contains(last(found), text)), (statement_at(source, at.line),))[1]
    return CodePiece((shown_file(workspace, file), text_version(source), first_line, start, text, []))
end
# The path of `file` from the folder of `databrowser.toml`, if it is in there.
shown_file(workspace::Workspace, file::AbstractString)::String =
    (inside = relpath(file, workspace.folder); isabspath(file) && !startswith(inside, "..") ? replace(inside, '\\' => '/') : file)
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
        if view isa PlacedView{CodeView} && last(before) != last(stamp)
            raise!(views, string(ViewAddress(x, :output)))
            followed = true
        end
        followed |= any(((_, input, _),) -> address in input.addresses, inputs.declared)
    end
    filter!(found -> haskey(views.views, found.first), told.codes)
    all(x -> haskey(views.views, x), keys(views.watched.wanted)) || forget_values!(views)
    return followed
end

# ## The variables in the code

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
function variable_places(text::AbstractString, line::Integer, number, method::Union{Nothing,Method}=nothing)::Vector{VariablePlace}
    parsed = JuliaSyntax.parseall(JuliaSyntax.SyntaxNode, text; ignore_errors=true, ignore_warnings=true)
    return places_in(parsed.source, characters(text), function_at(parsed, parsed.source, line, method), line, number)
end
# The number of the character at each byte of `text`.
characters(text::AbstractString)::Vector{Int} = cumsum(isvalid(text, byte) for byte in 1:ncodeunits(text))
places_in(source, character, ::Nothing, line, number) = VariablePlace[]
function places_in(source, character::Vector{Int}, (signature, body)::Tuple, line::Integer, number; globals::Bool=false)::Vector{VariablePlace}
    places = VariablePlace[]
    add(node, lines; argument=false, written=false) = for name in names_in(node)
        span = JuliaSyntax.byte_range(name)
        push!(places, (; name=string(name.val), path="", first=character[first(span)], last=character[last(span)], lines, argument, written))
    end
    foreach(node -> add(node, 0:0; argument=true), signature)
    assigned(add, body, node -> node_lines(source, node) .- line; globals)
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
code_variables(text::AbstractString, line::Integer, number::Integer, method=nothing) = unseen(variable_places(text, line, number, method))
unseen(places) = Tuple{Int,Int,String}[(place.first, place.last, place.path) for place in places if !(place.written && endswith(place.path, "/$(place.name)"))]
# The same for each function of the file at `path` (see `file_functions`).
function file_variables(path::AbstractString, text::AbstractString)
    character = characters(text)
    return Tuple{Int,Int,String}[variable for f in Base.invokelatest(file_functions, path, text)
        for variable in unseen(places_in(f.source, character, signature_and_body(f.node), f.line, f.key))]
end

kind_of(node) = string(JuliaSyntax.kind(node))
# Whether `node` makes a function. An operation with `do` has one in its last part.
makes_function(node) = kind_of(node) in ("function", "->", "do", "macro", "generator")

# The arguments and the body of the function in `node` that starts at `line`: the first one with the arguments of `method`, or else the outermost one, as a
# function can start with another one on its line; or else the innermost one around `line`.
function function_at(node, source, line, method=nothing)
    found = functions_at(node, source, line)
    starts(node) = first(node_lines(source, node)) == line
    at = something(findfirst(node -> starts(node) && method !== nothing && takes_names(method, node), found), findfirst(starts, found), Some(nothing))
    return isempty(found) ? nothing : signature_and_body(at === nothing ? last(found) : found[at])
end
# The functions in `node` around `line`, each before those inside it.
function functions_at(node, source, line)::Vector{Any}
    JuliaSyntax.is_leaf(node) && return []
    inside = [functions_at(child, source, line) for child in JuliaSyntax.children(node) if line in node_lines(source, child)]
    return reduce(vcat, inside; init=kind_of(node) in ("function", "->", "do") ? Any[node] : [])
end
# Whether the arguments of `method` have the names of those of the function in `node`. A package can define methods of its own at a line of the file, as `register_item!` does.
function takes_names(method::Method, node)::Bool
    found = signature_and_body(node)
    found === nothing && return false
    arguments = [string(name.val) for argument in first(found) if kind_of(argument) != "parameters" for name in names_in(argument)]
    given = filter(!startswith('#'), String.(Base.method_argnames(method)[2:end]))
    return length(given) <= length(arguments) && all(splat(==), zip(given, arguments))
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
    ## `_` takes a value that the code does not use.
    kind == "Identifier" && return string(node.val) == "_" ? [] : [node]
    JuliaSyntax.is_leaf(node) && return []
    children = JuliaSyntax.children(node)
    ## `::Int` names no variable.
    kind in ("::", "=", "...") && return kind == "::" && length(children) == 1 ? [] : names_in(children[1])
    return kind in ("tuple", "parameters", "cartesian_iterator") ? reduce(vcat, map(names_in, children); init=[]) : []
end

# Call `add(names, lines; written)` for each assignment in the code of `node`, outside the functions in it. `lines` gives the lines of a node. An assignment such as
# `global n = 1` counts with `globals`: a function gives no variable of its own a value there, and a script does.
function assigned(add, node, lines; globals::Bool=false)::Nothing
    kind = kind_of(node)
    (JuliaSyntax.is_leaf(node) || makes_function(node) || kind == "quote" || kind == "global" && !globals) && return nothing
    children = JuliaSyntax.children(node)
    kind in ("=", "op=", "in") && add(children[1], lines(node); written=kind == "=" && is_written(children[2]))
    kind == "catch" && add(children[1], lines(children[1]))
    ## In `plot(x; color=:red)` and `(color=:red,)`, `=` gives a name to a value. In `(x = f()) > 1`, it is an assignment.
    names_values = kind in ("call", "dotcall", "tuple", "parameters", "ref", "curly", "vect") && !JuliaSyntax.is_infix_op_call(node)
    for child in (kind in ("=", "op=", "in") ? children[2:end] : children)
        if names_values && kind_of(child) == "=" && !JuliaSyntax.is_leaf(child)
            foreach(inner -> assigned(add, inner, lines; globals), JuliaSyntax.children(child)[2:end])
        else
            assigned(add, child, lines; globals)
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

# The names of the values of a run: each variable, for its last value, and each of its places when it has several.
value_names(places) = unique!([(place.name for place in places)..., (value_name(place) for place in places)...])
value_name(place::VariablePlace) = String(split(place.path, '/'; limit=2)[2])

# ## The output

"""
    ShownVariables(view_id, views)

Internal. The variables that the code view `view_id` shows in the code, each with its data view, by the path of the variable.
The address `views/<view id>/output/shown/<path>` gives the value of a variable as its data view shows it, in the form that an item has in
the output of a data view, so a client draws both in the same way.
"""
struct ShownVariables
    view_id::String
    views::Dict{String,AbstractView}
end
function field(x::ShownVariables, path::AbstractString)
    view = get(() -> error("The code view shows no variable '$path'"), x.views, path)
    return VariableShown(ValueShown(path, "views/$(x.view_id)/output/variables/$path", view))
end

"""
    Variables(values, functions)

Internal. The values of the variables of the code, for each function. The code runs when something first reads a value: at the address of a variable, or
in Julia as `output(view).variables[2]["peak"]`, or for a file as `output(view).variables["process"]["peak"]`.
"""
struct Variables
    ## The function that gives the values of a function. With a `Workspace` here instead, the code revision of the output would follow
    ## the code of the whole workspace.
    values::Function
    functions::Vector{String}
end
# A copy of the function would copy the workspace that it holds. The values are no copies either: some, such as a task, have none, so a view that follows a variable must not change it.
DataBrowserCache.safe_copy(x::Variables, ::Ref{Int}) = x
Base.getindex(x::Variables, key::AbstractString) = x.values(String(key))
Base.getindex(x::Variables, number::Integer) = x[string(number)]
Base.keys(x::Variables) = x.functions
field(x::Variables, key::AbstractString) = x[key]
kindof(::Variables) = :structure
part(x::Variables, ::Val{:structure}; asked...) = part(Dict(key => x[key] for key in x.functions), Val(:structure); asked...)
Base.show(io::IO, x::Variables) = print(io, "the values of the variables, such as `variables[$(isempty(x.functions) || all(isdigit, first(x.functions)) ? 1 : repr(first(x.functions)))][\"<name>\"]`")

"""
    CodeOutput(pieces, variables, shown, parts)

Internal. The output of a [`CodeView`](@ref). A read of it gives the pieces alone. Its address continues into the
values of the variables, as `views/<view id>/output/variables/2/peak`, and into what the data view of a
variable shows, as `views/<view id>/output/shown/2%2Fpeak`, and into the output and the selection of a view in the code, as
`views/<view id>/output/parts/1/3/output` for the third part of the first piece.
"""
struct CodeOutput{P}
    pieces::P
    variables::Variables
    shown::ShownVariables
    parts::CodeParts
    ## For a script, `(; error)`, with the message and the line of the error that ended its last run.
    script::Union{Nothing,NamedTuple}
end
brief(x::CodeOutput) = (; pieces=[(; piece..., parts=map(described_part, piece.parts)) for piece in x.pieces], x.script)
part(x::CodeOutput, kind::Val{:structure}; asked...) = part(brief(x), kind; asked...)
