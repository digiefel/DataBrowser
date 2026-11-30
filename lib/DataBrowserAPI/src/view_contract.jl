"""
Supertype for views. A *view* is a declaration of something that a client can show, such as a
table: a struct whose fields give its inputs, its outputs and its state.

- A field of type [`ViewInput`](@ref) is an *input*. The field holds where the value of the input
  comes from: [`LiveSelection`](@ref), [`FixedItems`](@ref), a [`Link`](@ref) to an output of
  another view, or [`Computed`](@ref), the result of a function of these.
- A field of type [`ViewOutput`](@ref) is an *output*, a value that the view writes, such as the
  items that a person selects in it. `ViewOutput(LiveSelection())` makes these items the selection
  of the workspace too.
- Every other field is *state*, a value that the workspace keeps for the view, such as how far a
  table is scrolled. The field holds the first value of the state.

[`kind`](@ref) names the kind of the view, and a client draws each view of a kind that it has a
renderer for. A table view with one input, one output and one state:

```julia
struct TableView <: AbstractView
    rows::ViewInput
    selection::ViewOutput
    scrollTop::Float64
end
DataBrowserAPI.kind(::Type{TableView}) = :table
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
Supertype for where the value of an input of a view comes from: [`LiveSelection`](@ref),
[`FixedItems`](@ref), [`Link`](@ref) or [`Computed`](@ref). The value of an input is a list of
items, or for a `Computed`, the result of its function, which is any Julia value.
"""
abstract type ViewInput end

"""
    LiveSelection()

The items selected in the workspace, which `select!` sets. The input follows the selection as it
changes.
"""
struct LiveSelection <: ViewInput end

"""
    FixedItems(ids)

The items with the ids `ids`, whatever the workspace selects.
"""
struct FixedItems <: ViewInput
    ids::Vector{String}
end

"""
    Link(view, output)

The value of the output `output` of the view with the id `view`, which holds the ids of items. For
example, `Link("tree", :selection)` gives a table the items selected in the view `tree`.
"""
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

- for a [`Link`](@ref), the value written to the output, or `missing` before the first write;
- for a [`LiveSelection`](@ref), a [`FixedItems`](@ref) or any other input, its items as an
  `ItemTable`.

An argument can also be a `Computation`, and any other value, which `f` receives as it is. For
example, a table of the points inside the rectangle that a person draws in the plot `plot`:

```julia
TableView(; rows=Computed(points_in, LiveSelection(), Link("plot", :brush)))
```

When `f` returns an `ItemTable` or a vector of ids, the input has these items, as a `FixedItems`
has. Any other result is the value of the input as it is: a table, an array, a text or any other
Julia value, which a client reads by its kind (see `read` of DataBrowserCore).

Give `f` a name: the workspace finds a named function again in the next session.
"""
struct Computed <: ViewInput
    computation::Computation
    Computed(computation::Computation) = new(computation)
end
Computed(f, args...; settings...) = Computed(Computation(f, args...; settings...))

"""
    ViewOutput()
    ViewOutput(LiveSelection())

Marks a field of a view as an output. An output has no value until the view first writes it.

With `LiveSelection()`, the output is also the selection of the workspace: a write of ids to it
selects these items in the workspace, as `select!` does, and so every input that is a
[`LiveSelection`](@ref) follows. For example, a table declared with
`TableView(; selection=ViewOutput(LiveSelection()))` selects in the workspace the items that a
person selects in it.
"""
struct ViewOutput
    to::Union{Nothing,LiveSelection}
end
ViewOutput() = ViewOutput(nothing)
