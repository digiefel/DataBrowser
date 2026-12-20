"""
Supertype for views. A *view* is a declaration of something that a client can show, such as a
table: a struct whose fields give its inputs, its outputs and its state.

- A field of type [`ViewInput`](@ref) is an *input*. It takes the address that its items come
  from: a selection, which the input follows, or a list of items, which it keeps. A
  [`Computed`](@ref) gives the result of a function instead.
- A field of type [`SelectionOutput`](@ref) is an *output* that holds what is selected in the view.
- A field of type [`ViewOutput`](@ref) is an output that holds any other value that the view
  writes, such as the range that a person draws in a plot.
- Every other field is *state*, a value that the workspace keeps for the view, such as the
  sort of a table. The field holds the first value of the state.

[`kind`](@ref) names the kind of the view, and a client draws each view of a kind that it has a
renderer for. A view of a list of items with one input, one output and one state:

```julia
struct ItemList <: AbstractView
    items::ViewInput
    selection::SelectionOutput{AbstractDataItem}
    sort::String
end
DataBrowserAPI.kind(::Type{ItemList}) = :list
```

`visualize!` of DataBrowserCore adds a view to a workspace.
"""
abstract type AbstractView end

"""
    kind(::Type{<:AbstractView}) -> Symbol
    kind(view::AbstractView) -> Symbol

The kind of a view, such as `:table`. Every view type defines the first method: there is no
default.
"""
function kind end
kind(view::AbstractView)::Symbol = kind(typeof(view))

"""
    label(view::AbstractView) -> String
    label(view::AbstractDataView) -> String

The name that a client shows for `view` until a person names it, such as in the title of its
window. `view` holds the current value of each state, so the name can follow what the view
shows, as a plot view shows the name of its plot. The default is the kind of the view as a word,
such as `"Table"` for the kind `:table`, and for a data view, the name of its type without `View`,
such as `"Table"` for `TableView`. A view type defines a method for a better name.
"""
label(view::AbstractView)::String = uppercasefirst(String(kind(view)))

"""
    output(workspace, view::AbstractView)
    output(value, view::AbstractDataView)

What `view` shows, its *output*: for a view of the workspace, computed from the items of
`workspace`, and for a data view, from one value (see [`AbstractDataView`](@ref)). A view type that shows
items of the workspace defines a method, such as a list of the items whose id contains a text:

```julia
@kwdef struct Matching <: AbstractView
    text::String = ""
end
DataBrowserAPI.output(workspace, view::Matching) = filter(x -> occursin(view.text, id(x)), items(workspace))
```

The fields of `view` hold the values of its states, so the method takes no other arguments. The
workspace computes the output as a computation, keeps the result, and computes it again when the
items or the states change. A client reads it at the address `view/<id>/output`, and a piece of it
at the address that continues into it, such as `view/<id>/output/total` for the field `total` of a
named tuple.
"""
function output end

"""
Supertype for data views. A *data view* shows one value, such as the data of an item: a table, an
image, a text. It defines `output(value, view)`, what a window needs to draw `value`, and its fields
are its state:

```julia
struct Shouting <: AbstractDataView end
DataBrowserAPI.output(text::AbstractString, ::Shouting) = uppercase(text)

output("some text", Shouting())   # a data view needs no workspace: "SOME TEXT"
```

In a workspace, a data view follows a selection as any view does, and shows the data of each of
its items: `visualize!(workspace, Shouting(); items="view/tree/selection", id="loud")`. The workspace
gives every data view the fields for its items, so its author writes only its state and `output`. A
`SmartView` of DataBrowserCore is a data view that shows each value through the data view that the
user chose for its type, or else the one that `AbstractDataView(value)` gives. A data view can show
every value for which `output` has a method, so the methods say which data views a user can choose
for a value.

    AbstractDataView(value) -> AbstractDataView

The data view that shows `value` until the user chooses another one. DataBrowserCore defines it for
tables, arrays, texts and other values, and a package or a project adds a method for its own types:

```julia
DataBrowserAPI.AbstractDataView(::Spectrum) = SpectrumView()
```
"""
abstract type AbstractDataView end
label(view::AbstractDataView)::String = replace(String(nameof(typeof(view))), r"View$" => "")

"""
Supertype for where an input of a view takes its items from. A field of this type is an *input*,
and it takes an address, as a client writes it:

- the address of a selection, such as `"view/tree/selection"`, or of an item that is a
  [`Selection`](@ref), such as `"item/picked"`: the input follows it as it changes;
- a list of the addresses of items, such as `["item/a.csv", "item/b.csv"]`: the input keeps these
  items, with their latest data, whatever the selections do. `String[]` holds no items.

A [`Computed`](@ref) gives the result of a function of other inputs. The workspace keeps each input
as a value of an internal subtype.

```julia
visualize!(workspace, MakieView(; items="view/tree/selection"); id="plot")
visualize!(workspace, TableView(); items=["item/a.csv"], id="table")
```
"""
abstract type ViewInput end

# Internal: the address of a selection, which the workspace turns into the `SelectedItems` of that
# selection when the view is added.
struct FollowedAddress <: ViewInput
    address::String
end
Base.convert(::Type{ViewInput}, address::AbstractString) = FollowedAddress(address)

# Internal: the members of the selection with the id `id`. The input follows the selection as it
# changes, and has no items while the workspace has no such selection.
struct SelectedItems <: ViewInput
    id::String
end

# Internal: the items with the ids `ids`.
struct FixedItems <: ViewInput
    ids::Vector{String}
end
function Base.convert(::Type{ViewInput}, addresses::AbstractVector)
    for x in addresses
        x isa AbstractString && startswith(x, "item/") && length(x) > 5 ||
            throw(ArgumentError("An input keeps items by their addresses, such as \"item/a.csv\", and $(repr(x)) is none"))
    end
    return FixedItems(String[unescape_word(chopprefix(x, "item/")) for x in addresses])
end

# `word` as one word of an address, with `%` and `/` written as `%25` and `%2F`.
escape_word(word::AbstractString)::String = replace(word, '%' => "%25", '/' => "%2F")
# The word that `escape_word` wrote, or that has any byte written as `%XX`, as the function
# `encodeURIComponent` of JavaScript writes it.
function unescape_word(word::AbstractString)::String
    occursin('%', word) || return String(word)
    units, bytes, i = codeunits(word), UInt8[], 1
    while i <= length(units)
        if units[i] == UInt8('%') && i + 2 <= length(units)
            push!(bytes, parse(UInt8, String(units[i+1:i+2]); base=16))
            i += 3
        else
            push!(bytes, units[i])
            i += 1
        end
    end
    return String(bytes)
end

# Internal: the value of the output `output` of the view with the id `view`. As an argument of a
# `Computed`, it gives any value that the view writes. As an input of its own, it gives the items
# whose ids the output holds.
struct Link <: ViewInput
    view::String
    output::Symbol
end

"""
    Computed(f, args...; settings...)
    Computed(computation)

The result of `Computation(f, args...; settings...)`, which the workspace computes again each time
one of the arguments changes. An argument can be another input, and `f` then receives the value of
that input:

- for a selection such as `selection(tree)`, its items, in a vector as `workspace[ids]` gives
  them, such as `Vector{IVCurve}`.

An argument can also be a `Computation`, and any other value, which `f` receives as it is. For
example, a table of the voltages of the selected curves:

```julia
visualize!(workspace, TableView(); items=Computed(voltages, selection(tree)), id="voltages")
```

TODO: give the arguments of a computation by address too, once computations have addresses of their
own (see docs/plans/views.md).

When `f` returns a vector of ids, the input has these items, as a list of items has. Any other result is the value of the input as it is: a table, an array, a text or any other
Julia value, which a client reads by its kind (see `read` of DataBrowserCore).

Give `f` a name: the workspace finds a named function again in the next session.
"""
struct Computed <: ViewInput
    computation::Computation
    Computed(computation::Computation) = new(computation)
end
Computed(f, args...; settings...) =
    Computed(Computation(f, map(x -> x isa Selection ? SelectedItems(id(x)) : x, args)...; settings...))

"""
    ViewOutput()

Marks a field of a view as an output. An output has no value until the view first writes it. An
output that holds what is selected in the view is a [`SelectionOutput`](@ref).
"""
struct ViewOutput end

"""
    SelectionOutput{AbstractDataItem}()
    SelectionOutput{SubItem}()

Marks a field of a view as an output that holds what is selected in the view: items, such as those
selected in a tree, or with `SubItem`, parts of the data of items, such as rows of a table.

The workspace keeps what is selected as an item, a [`Selection`](@ref). The field takes one:

- `Selection(ids)` gives the view a selection of its own, with the ids that are selected at first.
- A selection that has an id, such as `selection(tree)`, is the selection of this view too. Both
  views then select together. Views of items and views of parts of data cannot share a selection.

`SelectionOutput{T}()` gives the view a selection of its own, where nothing is selected at first.
"""
struct SelectionOutput{T<:AbstractDataItem}
    ## The id of the selection that the view shares, or "" for a selection of its own.
    id::String
    ## The ids that are selected at first, and a hash of them, "" without ids. `databrowser.toml`
    ## keeps the hash alone, which shows whether a script gives other ids than in the last session.
    members::Vector{String}
    start::String
end
SelectionOutput{T}() where {T} = SelectionOutput{T}("", String[], "")
## `foldr` goes through every id, and `hash` of a long vector through some of them.
Base.convert(::Type{SelectionOutput{T}}, selection::Selection) where {T} = isempty(id(selection)) ?
    SelectionOutput{T}("", members(selection), isempty(members(selection)) ? "" : string(foldr(hash, members(selection); init=UInt(0)); base=16)) :
    SelectionOutput{T}(id(selection), String[], "")

"""
    cast(::Val{kind}, value)

`value` as a value of the kind `kind`, so that a data view can show it: the output of a `TableView`
is a `:table` in place of a value that is neither a table nor an array, and that of an `ImageView`
an `:array` in place of a value that is no array and has no image of its own. `read` of
DataBrowserCore lists the kinds. It also calls `cast` when a read asks for another kind with the
option `as`, and it then gives the part of the result that the read asks for.

DataBrowserCore casts a table to an array, which holds its cells, and a structure, such as a struct
or a dictionary, to a table with one row for each field. Any other cast throws. A project adds a
method for a type of its own:

```julia
DataBrowserAPI.cast(::Val{:table}, spectrum::Spectrum) = (; energy=spectrum.energy, counts=spectrum.counts)
```

Each read that casts calls the method again, so let the result refer to the data of `value` where
you can, as the vectors of this example do.
"""
function cast end
