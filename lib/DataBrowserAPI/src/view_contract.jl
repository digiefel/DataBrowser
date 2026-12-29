"""
Supertype for views. A *view* is something that a client can show, such as a table or a plot. Its output is what its code computes from its
input and its state:

```text
input    state (with state/selection)
   │       │
   ▼       ▼
     code
       │
       ▼
output (with output/selection)
```

The struct holds the *state*, which changes as the user works in the view. The method of [`output`](@ref) is the *code*, and its first
arguments are the *input*, the data that the view gets from elsewhere and only reads:

```julia
@kwdef struct HistogramView <: AbstractView
    bins::Int = 20
end
DataBrowserAPI.output(items, view::HistogramView) = (; counts=<the number of values of `items` in each of `view.bins` bins>)

workspace.views["<view id>"] = HistogramView()
workspace["views/<view id>/input/items"] = "views/<id of the view to follow>/output/selection"
workspace["views/<view id>/state/bins"] = 40
```

Each field needs a default, which `@kwdef` gives. The workspace gives every view an address for each input, by the name of the argument, a label, and a
selection (see [`selected`](@ref)). It saves the view, and computes the output again when the input or the state changes.
"""
abstract type AbstractView end

"""
    kind(::Type{<:AbstractView}) -> Symbol
    kind(view::AbstractView) -> Symbol

The kind of a view, by which a client finds its renderer. The default is the name of the type.
"""
kind(view::AbstractView)::Symbol = kind(typeof(view))
kind(T::Type{<:AbstractView})::Symbol = nameof(T)

"""
    label(view::AbstractView) -> String

The name that a client shows for `view` until the user names it, such as in the title of its
window. `view` holds the current value of each state, so the name can follow what the view
shows, as a plot view shows the name of its plot. The default is the name of its type without `View`,
such as `"Table"` for `TableView`. A view type defines a method for a better name.
"""
label(view::AbstractView)::String = replace(String(nameof(typeof(view))), r"View$" => "")

"""
    output(<input>..., view::AbstractView)
    output(value, view::AbstractDataView)

What `view` shows, its *output*, computed from its input and its state. The arguments before `view` are the inputs, and the name of each is a word of its address:

```julia
DataBrowserAPI.output(items, view::<view type>) = <what the client draws>                  # views/<view id>/input/items
DataBrowserAPI.output(items, reference, view::<view type>) = <what the client draws>       # also views/<view id>/input/reference
DataBrowserAPI.output(view::<view type>) = <what the client draws>                         # a view without input
```

An input that follows items, such as the selection of another view, gives the method a vector of these items, with their data. An input that follows another value,
such as the output of another view, gives that value. If the type of an argument is `Workspace`, the method gets the whole workspace, as for a tree of all items.

The fields of `view` hold the present state. The names `selection` and `label` belong to the workspace, so no field has them. The workspace keeps the result, and computes it again when the input or the state changes, except for the
[`client_states`](@ref) of the view. The output has the address `views/<view id>/output`, and a piece of it the address that continues into it, such as
`views/<view id>/output/counts` for the field `counts` of a named tuple.
"""
function output end

"""
    selected(<input>..., view::AbstractView, picked)

The items, or the parts of their data, that belong to what the user picked in `view`. The renderer of the view writes what the user picked to `views/<view id>/state/selection`, and
other views follow the result at `views/<view id>/output/selection`.

A view in which the user picks items or parts of their data needs no method. If the user picks something else, such as a bar of a histogram, the view defines a method,
which takes the same input as [`output`](@ref):

```julia
DataBrowserAPI.selected(items, view::<view type>, bar) = <the parts `view(item, indices...)` of the items with a value in the bar>
```
"""
function selected end

"""
    code(<input>..., view::AbstractView) -> Vector

Where the code of the project is that makes what `view` shows, so that a client can show it: a `CodeView` of
DataBrowserCore follows it at the address `views/<view id>/code`. Each entry is one of:

- a `Method`, whose text the workspace finds in its file
- `(; file)`, a whole file, by its path from the folder of `databrowser.toml`
- `(; text)`, code that is in no file

The default gives the methods of [`output`](@ref) for the type of `view`. A view type whose `output` calls
functions that the user chooses, such as the plots of a project, defines a method that gives these. It can take the same input as `output`:

```julia
DataBrowserAPI.code(view::<type of the view>) = collect(methods(view.<field with a function>))
```

If the user can choose the whole code of a view, its type has a field `code`, which holds an [`Address`](@ref) or the code itself. An assignment to `views/<view id>/code` then sets it.
"""
code(view::AbstractView) = view_methods(output, typeof(view))

"""
    view_methods(f, V) -> Vector{Method}

The methods of `f`, such as [`output`](@ref), whose last positional argument is a view of the type `V`. If some are for `V` and others for a supertype of it, only the former.
"""
function view_methods(f, V::Type)::Vector{Method}
    found = filter(m -> V <: viewed_type(m), collect(methods(f)))
    return filter(m -> !any(other -> viewed_type(other) != viewed_type(m) && viewed_type(other) <: viewed_type(m), found), found)
end
# The type of the last argument of `m` that is a view, or `Union{}`.
function viewed_type(m::Method)::Type
    types = Any[Base.rewrap_unionall(T, m.sig) for T in Base.unwrap_unionall(m.sig).parameters[2:end] if !Base.isvarargtype(T)]
    at = findlast(T -> T <: AbstractView && T !== Union{}, types)
    return at === nothing ? Union{} : types[at]
end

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
    the user widens a column ──▶ views/<view id>/state/widths ──▶ each window draws the column wider

    the user sorts the table ──▶ views/<view id>/state/sort ────▶ each window marks the sorted column
                             └─▶ views/<view id>/output ────────▶ each window reads the rows again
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
    window on a computer, in use:   900 × 600 ──▶ views/<view id>/state/size = [900, 600] ──▶ the output is 900 × 600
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

`window` is the window of the client that sent the message: `window.view_id` is the id of the view, and `send(window, message)` sends a message back to the part of the view that draws there.
`messages(view)` lists the messages that a view takes, with their fields and documentation. A script sends one with `send(view, MoveTo(2.5))`; what the view sends back then goes to no window.

The messages of a client wait for each other, so a method that takes long starts a task with `Threads.@spawn` and returns.

Three messages say when a view computes its output: [`Run`](@ref), [`Start`](@ref) and [`Stop`](@ref). Only a view whose type has methods for them takes them, such as a plot, and a client shows
the buttons for them only at such a view.
"""
function receive end

"""
    Run()

The message that computes the output of a view once, with its present items and states. `send(view, Run())` gives a task, and `wait` on it waits until the items have their data.
"""
struct Run end

"""
    Start()

The message that starts the continuous run of a view: from then on, its output is computed again at each change of its code, its items or its states. Every view is in the continuous run at first.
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
struct <data view type> <: AbstractDataView end
DataBrowserAPI.output(value::<type of the data>, view::<data view type>) = <what the client draws>

output(value, view::AbstractDataView)   # a data view needs no workspace
```

In a workspace, a data view follows a selection as any view does, and shows the data of each of
its items. The workspace gives every data view the input `items`, so its author writes only its state and `output`:

```julia
workspace.views["<view id>"] = view::AbstractDataView
workspace["views/<view id>/input/items"] = "views/<id of the view to follow>/output/selection"
```

A `SmartView` of DataBrowserCore is a data view that shows each value through the data view that the
user chose for its type, or else the one that `AbstractDataView(value)` gives. A data view can show
every value for which `output` has a method, so the methods say which data views a user can choose
for a value.

    AbstractDataView(value) -> AbstractDataView

The data view that shows `value` until the user chooses another one. DataBrowserCore defines it for
tables, arrays, texts and other values, and a package or a project adds a method for its own types:

```julia
DataBrowserAPI.AbstractDataView(::AbstractMatrix) = ImageView()    # show each matrix as an image
```
"""
abstract type AbstractDataView <: AbstractView end
kind(::Type{<:AbstractDataView}) = :data

"""
    Address(text)

An address in place of a value: a text that says where in the workspace something is, as a path says where a file is. Whatever holds an `Address` follows the value there:

```julia
workspace["views/<view id>/state/sort"] = Address("views/<id of another view>/state/sort")    # both views have one sort
workspace["views/<view id>/code"] = Address("files/<path>")                                   # the code is in this file
workspace["views/<view id>/input/items"] = "views/<id of another view>/output/selection"      # an input is always an address
```

A state can be a text itself, such as a sort, so only `Address(…)` is an address there. If the value there is a state too, both views share it: a change in either one
changes both. A new value for a state that follows something else, such as an output, replaces the address. `nothing` ends the following, and the state keeps the value that it has.
"""
struct Address
    text::String
end
Base.print(io::IO, x::Address) = print(io, x.text)

"""
    ViewInput(address)
    ViewInput(addresses)

Internal. What an input of a view follows, as addresses. `workspace["views/<view id>/input/<input>"] = address` makes it:

| What the view should show | The address |
| --- | --- |
| the items that the user selects in another view | `"views/<id of the view to follow>/output/selection"` |
| always the same item | `"items/<item id>"`, as `item_address` gives it |
| one item, and beside it the items that the user selects | `["items/<item id>", "views/<id of the view to follow>/output/selection"]` |
| the output of another view | `"views/<id of the view to follow>/output"`, or one field of it, `"views/<id of the view to follow>/output/<field>"` |
| a file of the project, in a code view | `"files/<path>"` |
| nothing | `String[]` |

If the item is a [`Selection`](@ref), the view shows its members. A list holds only addresses of items and of
selections. When what is at the address changes, the view shows the new value.
"""
struct ViewInput
    addresses::Vector{String}
end
ViewInput(address::AbstractString) = ViewInput([String(address)])
ViewInput(address::Address) = ViewInput(address.text)
Base.convert(::Type{ViewInput}, addresses::Union{AbstractString,AbstractVector,Address}) = ViewInput(addresses)
Base.:(==)(a::ViewInput, b::ViewInput) = a.addresses == b.addresses
Base.hash(x::ViewInput, h::UInt) = hash(x.addresses, hash(:ViewInput, h))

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
    cast(::Val{kind}, value)

`value` as a value of the kind `kind`, so that a data view can show it: the output of a `TableView`
is a `:table` in place of a value that is neither a table nor an array, and that of an `ImageView`
an `:array` in place of a value that is no array and has no image of its own. `read` of
DataBrowserCore lists the kinds. It also calls `cast` when a read asks for another kind with the
option `as`, and it then gives the part of the result that the read asks for.

DataBrowserCore casts a table to an array, which holds its cells, and a structure, such as a struct
or a dictionary, to a table with one row for each field. Any other cast throws. A project adds a
method for a type of its own. This one makes a table with two columns:

```julia
DataBrowserAPI.cast(::Val{:table}, value::<type of the data>) = (; <column>=value.<field>, <another column>=value.<another field>)
```

Each read that casts calls the method again, so let the result refer to the data of `value` where
you can, as the vectors of this example do.
"""
function cast end
