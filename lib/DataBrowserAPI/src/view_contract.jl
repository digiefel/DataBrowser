"""
Supertype for views. A *view* is a declaration of something that a client can show, such as a
table: a struct whose fields give its inputs, its outputs and its state.

- A field of type [`ViewInput`](@ref) is an *input*. It takes the address of the value that it
  follows, such as a selection or the output of another view, or a list of items, which it keeps.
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
DataBrowserAPI.output(workspace, view::Matching) = filter(x -> occursin(view.text, x), items(workspace))
```

The fields of `view` hold the values of its states, so the method takes no other arguments. The
workspace computes the output as a computation, keeps the result, and computes it again when the
items or the states change, except for the [`client_states`](@ref) of the view. A client reads it at the address `view/<id>/output`, and a piece of it
at the address that continues into it, such as `view/<id>/output/total` for the field `total` of a
named tuple.
"""
function output end

"""
    code(workspace, view::AbstractView) -> Vector

Where the code of the project is that makes what `view` shows, so that a client can show it: a `CodeView` of
DataBrowserCore follows it at the address `view/<view id>/code`. Each entry is one of:

- a `Method`, whose text the workspace finds in its file
- `(; file)`, a whole file, by its path from the folder of `databrowser.toml`
- `(; text)`, code that is in no file

The default gives the method of [`output`](@ref) for `view`. A view type whose `output` calls
functions that the user chooses, such as the plots of a project, defines a method that gives these:

```julia
DataBrowserAPI.code(workspace, view::<type of the view>) = collect(methods(view.<field with a function>))
```

As for `output`, the fields of `view` hold the values of its states.
"""
function code end

"""
    calls(workspace, view::AbstractView) -> Vector

The function calls that make what `view` shows, each as a tuple of the function and its arguments. A code view
makes these calls again to show the value of each variable in the code (see `CodeView` of DataBrowserCore),
so they must be safe to repeat, and an argument that a function changes, such as a figure, must be a new one
each time. Only the variables of functions that [`code`](@ref) gives as a `Method` get a value.

The default gives the call of [`output`](@ref), and a view type with a method of `code` needs a method of `calls` as well:

```julia
DataBrowserAPI.calls(workspace, view::<type of the view>) = [(view.<field with a function>, <its arguments>...)]
```
"""
calls(workspace, view::AbstractView)::Vector = [(output, workspace, view)]

"""
    client_states(view::AbstractView) -> Tuple

The names of the states of `view` that only its clients use, and `output` does not. For example, a
table of metadata has the same output whatever the width of its columns, and the client draws them wider:

```julia
DataBrowserAPI.client_states(::MetadataTable) = (:widths, :order, :hidden)
```

When such a state changes, every window that follows the state gets its new value, and the output of the view
keeps its revision, so the windows need no new one. A change of any other state gives the output a new revision:

```text
    the user widens a column ──▶ view/<view id>/state/widths ──▶ each window draws the column wider

    the user sorts the table ──▶ view/<view id>/state/sort ────▶ each window marks the sorted column
                             └─▶ view/<view id>/output ────────▶ each window reads the rows again
```

The default is `()`: `output` may use every state. A state that is missing here only costs reads
that bring nothing new. A state that is here although `output` uses it leaves the windows with an old
output. To make this mistake show at once, `output` gets the value that the view was declared with for each of these
states, unless a read gives another one. A plot is the exception: its windows change the zoom and the size of the open figure
themselves, and a script that calls `output` gets a figure with both.

## The size of a view

The browser lays out most views, such as a table, for the size of each window. A view whose output has a size of its own, such as a
figure or an image, needs a state `size`, a `Vector{Int}` with the width and the height in logical pixels. The view has this one size, whatever the
number of its windows, and the window that the user works in writes it. A window of another size shows the output scaled to fit:

```text
    window on a computer, in use:   900 × 600 ──▶ view/<view id>/state/size = [900, 600] ──▶ the output is 900 × 600
    window on a phone:              380 × 600 ◀── shows it as 380 × 253, with empty space above and below
```

If `size` is no client state, each new size gives the output a new revision, and `output` finds the size in `view.size`.
"""
client_states(::AbstractView)::Tuple = ()

"""
    receive(workspace, view, window, message)

What the host part of `view`, its Julia code, does when it gets `message`. A *message* says one thing that happened, and its fields hold the values for it. The type of the message says what it is:

```julia
"Move the stage to a position in mm."
struct MoveTo
    position::Float64
end
DataBrowserAPI.receive(workspace, view::<type of the view>, window, message::MoveTo) = <move the stage to message.position>
```

`window` is the window of the client that sent the message: `window.view` is the id of the view, and `send(window, message)` sends a message back to the part of the view that draws there.
`messages(view)` lists the messages that a view takes, with their fields and documentation. A script sends one with `send(view, MoveTo(2.5))`; what the view sends back then goes to no window.

The messages of a client wait for each other, so a method that takes long starts a task with `Threads.@spawn` and returns.

DataBrowser has methods for three messages: [`Run`](@ref), [`Start`](@ref) and [`Stop`](@ref).
"""
function receive end

"""
    Run()

The message that computes the output of a view once, with its present items and states.
"""
struct Run end

"""
    Start()

The message that starts the continuous run of a view: from then on, its output is computed again at each change of its code, its items or its states. Every view starts so.
"""
struct Start end

"""
    Stop()

The message that ends what a view runs: the continuous run, or the one that [`Run`](@ref) began. The view keeps the result that it has, whatever changes, until it gets `Run` or [`Start`](@ref).
"""
struct Stop end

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
Supertype for where an input of a view takes its value from. A field of this type is an *input*,
and it takes an address, as a client writes it:

- the address of a value, which the input follows as it changes: a selection, such as
  `"view/tree/selection"`; an item, such as `"item/a.csv"`, or one that is a [`Selection`](@ref),
  such as `"item/picked"`; the output of a view, such as `"view/merged/output"`, or a piece of it;
- a list of the addresses of items, such as `["item/a.csv", "item/b.csv"]`: the input keeps these
  items, with their latest data, whatever the selections do. `String[]` holds no items.

A view can follow the output of another view, forming a chain, and each view in it has the code of
its own `output`:

```julia
visualize!(workspace, Merged(; runs="view/tree/selection"); id="merged")   # its `output` merges the runs
visualize!(workspace, TableView(); items="view/merged/output", id="table")  # shows the merged table
```

The workspace keeps each input as a value of an internal subtype.
"""
abstract type ViewInput end

# Internal: an address, as a client or a script gives it. The workspace turns it into the input that
# follows the value at that address when it adds the view.
struct FollowedAddress <: ViewInput
    address::String
end
Base.convert(::Type{ViewInput}, address::AbstractString) = FollowedAddress(address)

# Internal: the item with the id `id`. When the item is a `Selection`, such as the selection of a
# view, the input follows its members as they change. The input has no items while the workspace
# has no such item.
struct FollowedItem <: ViewInput
    id::String
end

# Internal: the value at the address `address`, such as the output of a view, which the input
# follows as it changes.
struct FollowedValue <: ViewInput
    address::String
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
