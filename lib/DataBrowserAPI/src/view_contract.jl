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

What `view` shows, its *output*, computed from its input and its state. The arguments before `view` are the inputs, and the name of each is a word of its address:

```julia
DataBrowserAPI.output(items, view::<view type>) = <what the client draws>                  # views/<view id>/input/items
DataBrowserAPI.output(items, reference, view::<view type>) = <what the client draws>       # also views/<view id>/input/reference
DataBrowserAPI.output(view::<view type>) = <what the client draws>                         # a view without input
```

A *data view*, such as a table, an image or a histogram, gets the items that it shows. A *workspace view*, such as a tree of all items, gets the whole workspace instead: the type of its
argument is `Workspace`.

An input that follows items, such as the selection of another view, gives the method a vector of these items, with their data. Items that failed are left out. An input that follows another value,
such as the output of another view, gives that value.

The fields of `view` hold the present state. The names `selection` and `label` belong to the workspace, so no field has them, and the output has no field `selection`. The workspace keeps the result, and computes it again when the input or any field changes.
A state that only the drawing uses, such as the width of a column, is no field: the renderer declares it, with its starting value. It is shared and saved in the same way, and a change of it
only goes to the windows:

```text
    the user widens a column ──▶ views/<view id>/state/widths ──▶ each window draws the column wider

    the user sorts the table ──▶ views/<view id>/state/sort ────▶ each window marks the sorted column
                             └─▶ views/<view id>/output ────────▶ each window reads the rows again
```

The output has the address `views/<view id>/output`, and a piece of it the address that continues into it, such as
`views/<view id>/output/counts` for the field `counts` of a named tuple.

## Each item on its own

If a data view shows its items one below the other, return a generator over them. It looks like a list in round brackets, and Julia computes an entry only when something reads it. So the
first item shows while the others still load, one that fails leaves the others, and each has an address of its own, `views/<view id>/output/<item id>`:

```julia
DataBrowserAPI.output(items, view::<view type>) = (<what the client draws for `item`> for item in items)
```

With a method for the data of one item too, a `SmartView` can choose the view for items of this type:

```julia
DataBrowserAPI.output(value::<type of the data>, view::<view type>) = <what the client draws>
DataBrowserAPI.output(items::AbstractVector{<:AbstractDataItem}, view::<view type>) = (output(data(item), view) for item in items)
```

## The size of a view

The browser lays out most views, such as a table, for the size of each window. A view whose output has a size of its own, such as a
figure or an image, needs a state `size`, a `Vector{Int}` with the width and the height in logical pixels. If `output` draws for this size, as for an image, `size` is a field. The view has this one size, whatever the
number of its windows, and the window that the user works in writes it. A window of another size shows the output scaled to fit:

```text
    window on a computer, in use:   900 × 600 ──▶ views/<view id>/state/size = [900, 600] ──▶ the output is 900 × 600
    window on a phone:              380 × 600 ◀── shows it as 380 × 253, with empty space above and below
```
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
    code(view::AbstractView) -> Vector

The functions that make up the code of `view` as its type gives it, as long as nothing assigned others to `views/<view id>/code`. The default is an empty list, since most
views run only their method of [`output`](@ref). A `MakieView` gives the plots that the project has for its items, and a `GraficoView` its plot.

The user can give a view code of its own, by an assignment to `views/<view id>/code`. This code changes the input before `output` gets it, for example with a merge or a filter, and a view type
needs no method for that.

The code can also be a list of functions, and the view type says what the list means:

```julia
@kwdef struct <view type> <: AbstractView    # choices: one of the list runs, and the window shows a menu
    choice::String = ""                      # the label of the picked one, or "" for the first
end

@kwdef struct <view type> <: AbstractView    # any other meaning: `output` gets the items as they are, and reads `view.code`
    code::Vector{Function} = Function[]
end
```

For a view type with neither field, the code is one function. A type with a field `code` can also take another kind of value than functions, as a `GraficoView` takes plots.
"""
code(view::AbstractView) = hasfield(typeof(view), :code) ? code_list(view.code) : []
code_list(::Nothing) = []
code_list(code::AbstractVector) = code
code_list(code) = [code]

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
    AbstractView(value) -> AbstractView

The view that shows `value`, such as the data of an item, until the user chooses another one: a `SmartView` of DataBrowserCore shows each item in this way. DataBrowserCore
defines it for tables, arrays, texts and other values, and a package or a project adds a method for its own types:

```julia
DataBrowserAPI.AbstractView(::AbstractMatrix) = ImageView()    # show each matrix as an image
```

The user can choose among the views that show the data of one item (see [`output`](@ref)) and have a method for this type.
"""
AbstractView(value)

"""
    Address(text)

An address in place of a value: a text that says where in the workspace something is, as a path says where a file is. Whatever holds an `Address` follows the value there:

```julia
workspace["views/<view id>/state/sort"] = Address("views/<id of another view>/state/sort")    # both views have one sort
workspace["views/<view id>/code"] = Address("files/<path>")                                   # the code is in this file
workspace["views/<view id>/input/items"] = "views/<id of another view>/output/selection"      # an input is always an address
```

A state can be a text itself, such as a sort, so only `Address(…)` is an address there. If the value there is a state too, both views share it: a change in either one
changes both. A new value for a state that follows something else, such as an output, replaces the address. Its own address also ends the following, and the state then keeps the value that it has.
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
