# # The code of one view
#
# The method of `output` belongs to a type of view, so every table shares it. Each view can also have code of its own, for what the user does to the data in this view alone, such as a merge or a
# filter. It is one function or a list of functions. The workspace calls them in order, and the method of `output` gets the result:
#
# ```text
#     input ──▶ merge ──▶ filter ──▶ output(result, view) ──▶ the window
#     items     code of this view    the method for the type of the view and of the result
# ```
#
# An assignment to `views/<view id>/code` sets it, and `nothing` removes it:
#
# ```julia
# workspace["views/<view id>/code"] = items -> reduce(vcat, data.(items))
# workspace["views/<view id>/code"] = [Address("files/merge.jl"), <function of the project>]
# ```
#
# | A function given as | Saved in `databrowser.toml` as | Its text in a code view |
# |:---|:---|:---|
# | a function with a name | its name | the methods in the project |
# | a function without a name, `x -> …` | nothing, so it is gone after the workspace opens again | its method |
# | `Address("files/<path>")`, a file whose last value is a function | the address | the whole file |
#
# A view whose type has a field `code`, such as a plot made by `@plot`, uses that field instead. A tree and a metadata table get the workspace and no data, so they have no such code.

const CodeFunction = Union{Function,String,Address}
const OwnCode = Union{Nothing,CodeFunction,Vector{CodeFunction}}

taken_code(code::Union{Nothing,Function,Address}) = code
# A text is the name of a function, such as `Main.merged`, as `databrowser.toml` has it.
taken_code(name::AbstractString) = occursin(r"^\S+\.\S+$", name) ? String(name) : throw(ArgumentError("$(repr(name)) is not the name of a function with its module"))
taken_code(code::AbstractVector) = CodeFunction[taken_code(as_given(f)) for f in code]
taken_code(code) = throw(ArgumentError("The code of a view is a function, the `Address` of a file, or a list of these, not a $(typeof(code))"))
StructUtils.make(::ViewStyle, ::Type{OwnCode}, code) = taken_code(rebuilt(code)), StructUtils.defaultstate(ViewStyle())

# The code as saved in `databrowser.toml`. A list without one of its functions would do something else, so it is left out whole.
# TODO: a function without a name is lost when the workspace opens again.
stored_code(code) = stored(code)
stored_code(f::Function) = startswith(string(nameof(f)), '#') ? nothing : qualified(f)
stored_code(code::Vector{CodeFunction}) = (kept = Any[stored_code(f) for f in code]; any(isnothing, kept) ? nothing : kept)

# Whether a view of the type `V` can have code of its own: its first input is a value, such as a list of items.
takes_code(V::Type{<:AbstractView})::Bool = !hasfield(V, :code) && (given = parameters(output, V); !isempty(given) && !(last(first(given)) <: Union{Nothing,Workspace,ViewInput}))

# The functions in the code of `x`, as they were given.
own_code(x::PlacedView)::Vector{CodeFunction} = x.code === nothing ? CodeFunction[] : listed_code(something(x.code))
listed_code(::Nothing) = CodeFunction[]
listed_code(f::CodeFunction) = CodeFunction[f]
listed_code(code::Vector{CodeFunction}) = code

code_functions(workspace::Workspace, x::PlacedView)::Vector{Any} = Any[code_function(workspace, f) for f in own_code(x)]
code_function(::Workspace, f::Function) = f
code_function(::Workspace, name::String) = named(name)::Function
code_function(workspace::Workspace, file::Address) = evaluated(tried_text(workspace, file.text), chopprefix(file_address(file.text), "files/"))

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

# Where the text of a function in the code of a view is, as `DataBrowserAPI.code` gives it.
places_of(name::String) = places_of(named(name))
places_of(file::Address) = [(; file=String(chopprefix(file_address(file.text), "files/")))]
# A function of a package, such as `reverse`, shows as its name.
places_of(f::Function) = (own = filter(method -> changeable(method.module), collect(methods(f))); isempty(own) ? [(; text=qualified(f))] : own)
