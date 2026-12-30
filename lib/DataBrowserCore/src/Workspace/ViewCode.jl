# # The code of one view
#
# Every table has the same method of `output`. A view can also have *code* of its own, a function for what the user does to the data in this view alone, such as a merge or a
# filter. The function runs on the input, and the method of `output` gets the result:
#
# ```text
#     input ──▶ merged ──▶ strong ──▶ output(result, view) ──▶ the window
#     items     strong ∘ merged       the method for the type of the view and of the result
#               the code of the view
# ```
#
# The code can also be a list of functions, and the type of the view decides what the list means:
#
# | The view type | What a list means |
# |:---|:---|
# | has a field `choice`, as `SmartView`, `TableView`, `MakieView` and `GraficoView` have | choices: the window shows them in a menu, and the field holds the label of the picked one, or `""` for the first. A `MakieView` holds a label for each type of item |
# | has a field `code` | what its method of `output` does with `view.code` |
# | has neither | an error, since the code is one function |
#
# A script sets both, and `code(view)` gives the list back:
#
# ```julia
# workspace["views/<view id>/code"] = [merged, strong ∘ merged]    # `nothing` removes them
# workspace["views/<view id>/state/choice"] = "strong ∘ merged"
# ```
#
# | A function | Its label | Saved in `databrowser.toml` as |
# |:---|:---|:---|
# | a function with a name | the name | the name with its module |
# | functions combined with `∘` | their names | their names with their modules |
# | `Address("files/<path>")`, a file whose last value is a function | the name of the file | the address |
# | a plot of the project | its label | the variable that holds it, as `Main.linear` after `linear = register_plot!(…)` |
# | a function without a name, `x -> …` | `function` | the variable that holds it, as `Main.positive` after `positive = x -> …`. Without one, the code is gone after the workspace opens again, and a warning says so when it is assigned |
#
# If nothing set the code of a view, the method `DataBrowserAPI.code` of its type gives it, and it runs in the same way. For a `MakieView` it is the list of plots that the project has for
# its items: each is a function that takes the items and gives a figure. The code of a `GraficoView` is its plot, or a list of plots to choose from, and its method of `output` draws the picked one.
#
# A tree and a metadata table list items of the workspace, so their code gets a list of items, and gives back those to show. The states `sort` and `filter` then apply to these items, and an empty `sort` keeps the order of the code:
#
# ```text
#     all items, or those of the input ──▶ the picked code ──▶ the items at the first level of the tree, or in the table
# ```

const CodeFunction = Union{Function,String,Address}
const OwnCode = Union{Nothing,Vector{CodeFunction}}

taken_code(::Nothing) = nothing
taken_code(code::AbstractVector) = isempty(code) ? nothing : CodeFunction[taken_choice(as_given(f)) for f in code]
taken_code(code) = CodeFunction[taken_choice(code)]
taken_choice(code::Union{Function,Address}) = code
# A text is the name of a function, such as `Main.merged`, or several names with `∘` between them, as `databrowser.toml` has them.
taken_choice(name::AbstractString) = all(contains(r"^\S+\.\S+$"), split(name, " ∘ ")) ? String(name) : throw(ArgumentError("$(repr(name)) is not the name of a function with its module"))
taken_choice(code) = throw(ArgumentError("The code of a view is a function, the `Address` of a file, or a list of these, not a $(typeof(code))"))
StructUtils.make(::ViewStyle, ::Type{OwnCode}, code) = taken_code(rebuilt(code)), StructUtils.defaultstate(ViewStyle())

# A function in a field of a view type, such as one of a list in its field `code`, comes back by its name.
StructUtils.make(::ViewStyle, ::Type{Function}, name::AbstractString) = named_function(taken_choice(name)), StructUtils.defaultstate(ViewStyle())

# The code as saved in `databrowser.toml`. A list without one of its choices would be another list, so it is left out whole.
stored_code(code) = stored(code)
stored_code(f::Function) = startswith(string(nameof(f)), '#') ? variable_of(f) : qualified(f)
stored_code(f::ComposedFunction) = (names = stored_code.((f.outer, f.inner)); any(isnothing, names) ? nothing : join(names, " ∘ "))
stored_code(code::AbstractVector) = (kept = Any[stored_code(f) for f in code]; any(isnothing, kept) ? nothing : kept)

# The global variable that holds `f`, with its module, or `nothing`. The search goes through `Main`, the packages of the user and the module where `f` was made.
variable_of(f::Function) = Base.invokelatest(find_variable, f)
function find_variable(f)
    for mod in unique!([Main; parentmodule(typeof(f)); filter(changeable, Base.loaded_modules_array())]), name in names(mod; all=true)
        name !== :ans && isdefined(mod, name) && (value = getglobal(mod, name); value isa typeof(f) && value == f) && return join((fullname(mod)..., name), '.')
    end
    return nothing
end

# Whether a view of the type `V` can have code of its own: its first input is a value, such as a list of items, or it lists items.
takes_code(::Type{MetadataTable})::Bool = true
takes_code(V::Type{<:AbstractView})::Bool = !hasfield(V, :code) && (given = parameters(output, V); !isempty(given) && !(last(first(given)) <: Union{Nothing,Workspace,ViewInput}))

# The label of a choice in the menu.
choice_label(f::Function) = startswith(string(nameof(f)), '#') ? "function" : string(nameof(f))
choice_label(f::ComposedFunction) = choice_label(f.outer) * " ∘ " * choice_label(f.inner)
choice_label(name::String) = join((last(split(part, '.')) for part in split(name, " ∘ ")), " ∘ ")
choice_label(file::Address) = basename(file.text)
# The labels of `choices`. Choices with the same label get a number.
choice_labels(choices)::Vector{String} = (found = String[Base.invokelatest(choice_label, choice) for choice in choices]; String[count(==(label), found) == 1 ? label : "$label $(count(==(label), found[1:n]))" for (n, label) in enumerate(found)])

# The choice of `choices` with this label. It is the first one for `""`, and when no choice has the label, as after the items of a plot became others that have other plots. An empty list gives `nothing`.
picked_choice(choices, label) = isempty(choices) ? nothing : choices[something(isempty(label) ? 1 : findfirst(==(label), choice_labels(choices)), 1)]
has_choice(x::PlacedView)::Bool = hasfield(typeof(x.view), :choice)
# The label of the picked choice of `x`, one of `labels`, or `""` for the first; and the value of the field `choice` after the user picks `label`, or `nothing` if there is nothing to pick for. A view type whose field
# `choice` holds more than one label has methods of its own, as `MakieView`, which has one for each type of item.
picked_label(::Workspace, x::PlacedView, _)::String = x.view.choice
choice_with(::Workspace, ::PlacedView, label) = label
picked_choice(workspace::Workspace, x::PlacedView, found) = picked_choice(found, Base.invokelatest(picked_label, workspace, x, choice_labels(found)))

# The functions in the code of `x` that run: the picked one of the list, or the only one for a view type without a field `choice`. A view type with a field `code` runs all of its list, in its own way.
function running_code(workspace::Workspace, x::PlacedView)::Vector{Any}
    found = has_own_code(x) ? something(x.code) : choices(workspace, x)
    has_choice(x) && return isempty(found) ? Any[] : Any[picked_choice(workspace, x, found)]
    x.code === nothing || length(found) <= 1 || throw(ArgumentError("The code of a $(type_name(x.view)) is one function, not a list of $(length(found))"))
    return found
end
has_own_code(x::PlacedView)::Bool = x.code !== nothing && something(x.code) !== nothing
# The functions that run on the input of `x`, in the order in which they run. It is empty for a view without code, and for a view type with a field `code`, whose method of `output` runs the code itself.
code_functions(workspace::Workspace, x::PlacedView)::Vector{Any} = x.code === nothing ? Any[] : reduce(vcat, functions_of.(Ref(workspace), running_code(workspace, x)); init=Any[])
functions_of(::Workspace, f::Function) = Any[f]
functions_of(workspace::Workspace, f::ComposedFunction) = [functions_of(workspace, f.inner); functions_of(workspace, f.outer)]
functions_of(::Workspace, name::String) = named_functions(name)
functions_of(workspace::Workspace, file::Address) = Any[evaluated(tried_text(workspace, file.text), chopprefix(file_address(file.text), "files/"))]
named_function(name::String)::Function = foldl((f, g) -> g ∘ f, named_functions(name))
named_functions(name::String) = Any[named(part)::Function for part in reverse(split(name, " ∘ "))]

# The code of the view `x` as a list: what something gave to it, or else that of its type.
function choices(workspace::Workspace, x::PlacedView)::Vector{Any}
    has_own_code(x) && return Any[choice isa String ? named_function(choice) : choice for choice in something(x.code)]
    return with(() -> Base.invokelatest(DataBrowserAPI.code, x), RUN_IN => workspace)
end
# The view as the workspace keeps it, with its input. A view type defines its method for its own struct, and a method for `PlacedView{<view type>}` also reads the input; the workspace is `RUN_IN[]`.
DataBrowserAPI.code(x::PlacedView) = DataBrowserAPI.code(x.view)

"""
    code(view::ViewHandle) -> Vector

The code of `view` as a list, as the address `views/<view id>/code` has it: the functions that something assigned to that address, or else those of the type of the view, such as the plots
that a project has for the items of a `MakieView`.
"""
DataBrowserAPI.code(view::ViewHandle) = view_value(view.workspace, view.id, Val(:code))

# The function that the Julia code `text` of the file `path` gives. It runs in `Main`, as a script does. The same text gives the same function, so that Julia compiles it once.
function evaluated(text::String, path::AbstractString)::Function
    return @lock EVALUATED get!(EVALUATED[], (text, String(path))) do
        found = include_string(Main, text, path)
        found isa Function || error("The $path gives a $(typeof(found)), and no function")
        found
    end
end
# TODO: every text that was ever tried stays until Julia closes.
const EVALUATED = Base.Lockable(Dict{Tuple{String,String},Function}())

# What the code of `x` makes of `given`, its input. Items that the code only chose or sorted stay items of the workspace, so each one still shows on its own.
after_code(workspace::Workspace, x::PlacedView, given) = same_items(given, foldl((value, f) -> Base.invokelatest(f, value), code_functions(workspace, x); init=given))
same_items(_, made) = made
function same_items(given::GivenItems, made::AbstractVector{<:AbstractDataItem})
    made === given && return given
    known = IdDict{Any,Nothing}(item => nothing for item in loaded_items(given))
    return all(item -> haskey(known, item), made) ? GivenItems(String[id(item) for item in made], () -> made, Ref{Union{Nothing,Vector}}(made)) : made
end

# Where the text of a choice is: each entry is a `Method`, `(; at, text)` for the statement with this text at or near a line, `(; file)` for a whole file, or `(; text)` for code that is in no file.
places_of(name::String) = reduce(vcat, places_of.(named_functions(name)))
places_of(file::Address) = [(; file=String(chopprefix(file_address(file.text), "files/")))]
places_of(f::ComposedFunction) = [places_of(f.inner); places_of(f.outer)]
# A function of a package, such as `reverse`, shows as its name.
places_of(f::Function) = (own = filter(method -> changeable(method.module), collect(methods(f))); isempty(own) ? [(; text=qualified(f))] : own)

# The ids of the items that a tree or a metadata table shows: those that the code of `x` gives for the items `ids`. A window that scrolls asks again for the same items, so the ids stay until an item or the code changes.
# TODO: the code gets every item again after each change of one of them, and each of them is computed for it.
function coded_ids(workspace::Workspace, x::PlacedView, ids)::Vector{String}
    ids = collect(String, ids)
    key = (published(workspace), code_functions(workspace, x), Base.get_world_counter(), ids)
    views = workspace.view_table
    kept = @lock views.lock get(views.coded, READ_VIEW[], nothing)
    kept !== nothing && isequal(first(kept), key) && return last(kept)
    given = GivenItems(ids, () -> working_items(workspace, ids), Ref{Union{Nothing,Vector}}(nothing))
    made = after_code(workspace, x, given)
    made isa GivenItems || isempty(made) || throw(ArgumentError("The code of a $(type_name(x.view)) gave a $(typeof(made)), and no items of the workspace"))
    found = made isa GivenItems ? made.ids : String[]
    @lock views.lock haskey(views.views, READ_VIEW[]) && (views.coded[READ_VIEW[]] = key => found)
    return found
end
