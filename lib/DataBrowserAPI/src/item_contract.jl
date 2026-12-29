"""
Supertype for the items of a project. An item is one value of the project, such as one measurement,
with an [`id`](@ref), a [`label`](@ref), [`data`](@ref) and [`metadata`](@ref).
"""
abstract type AbstractDataItem end

"""
    id(item)::String

The id of `item`, which names it in the tree, in the selection, in annotations and in the cache,
exactly as returned. Every item type defines `id`: there is no default.

A `process` result with the id of its input is a later version of that value. Besides that, when
several calls return values with the same id, the values are one value if they are `isequal`, and
otherwise the workspace reports a conflict. Source items have ids under the same rules.
"""
id(item::AbstractDataItem)::String = error(
    "Item type $(typeof(item)) must implement id(::$(typeof(item)))::String")

"""
    label(project, item) -> String
    label(item) -> String

Human-readable label for an item.

The workspace calls `label` on each value that `read` or `process` gives, so each version of a
value gets a label from its own metadata. A label can use metadata that a later `process` method
adds: for the earlier versions, `get(metadata(item), key, nothing)` returns `nothing`.

The default is the item's id. Define `label(item)` for a more descriptive label, or the project form
when the label depends on the project.
"""
label(project::AbstractProject, item::AbstractDataItem)::String = label(item)

label(item::AbstractDataItem)::String = id(item)

"""
    kind(T::Type{<:AbstractDataItem}) -> Symbol

The kind of the item type `T`, such as `:IVCurve`: the name under which the tree groups its
items, the status of the workspace counts them, plots apply to them and the messages of stores
name them. The default is the name of the type. Several types can share a kind, as the stages of
one registration of DataBrowserRecipes do. A view has a kind too, with the method
`kind(::Type{<:AbstractView})`.
"""
kind(T::Type{<:AbstractDataItem})::Symbol = nameof(T)

"""
Supertype for the items that have members, as [`members`](@ref) and [`groups`](@ref) state them. A group has its own
data and metadata, as any item does: the members of a fit are the items whose points it fits, and
its data is the curve.
"""
abstract type AbstractGroup <: AbstractDataItem end

"""
    members(group::AbstractGroup) -> collection of ids

The ids of the members that `group` lists. The members of a group are these ids together with the
ids of the items whose [`groups`](@ref) name the group; neither their order nor repeats count.
`members` and `groups` state the same fact, that an item belongs to a group, from its two sides.
Each id is one member: an id that also names a source item is the item with that id, and not the
other items that its read gives.

There is no default: a group type without a `members` method gets its members only from
`groups`.
"""
members(::AbstractGroup)

"""
    groups(item::AbstractDataItem) -> collection of ids

The ids of the groups that `item` belongs to, such as the device that a measurement names in its
metadata. `item` is then a member of each of these groups, as if the group listed the id of `item`
in its [`members`](@ref); neither their order nor repeats count. The default gives no ids. This is
a method of the same function as `groups(workspace, id)`, which gives the groups that hold an item
in a workspace.

An id can name any item as a group, and the tree shows `item` under it, but only a value of a
subtype of `AbstractGroup` is taken by a group `process`. A group id that no call returns is a
group without a value: the tree shows it with its members, and no `process` method takes it. To
make the group a value, return it from the call that makes the item, as in
`read(project, source, s)` returning `[Item(...), Group("D1")]`. Several calls can return the same
group when the groups are `isequal`.
"""
groups(::AbstractDataItem) = ()

"""Return the metadata of a data item. The default is an empty `Dict`."""
metadata(::AbstractDataItem)::Dict = Dict()

"""
    data(item::AbstractDataItem)

The data of `item`, such as the table of a measurement. Every item type defines `data`: there is no
default.
"""
function data end

"""
    isequal(a::AbstractDataItem, b::AbstractDataItem) -> Bool
    hash(item::AbstractDataItem, h::UInt) -> UInt

Two items are equal when they have the same type, `isequal` [`data`](@ref) and `isequal`
[`metadata`](@ref); their ids are not compared, and neither are the [`members`](@ref) of a group.
`hash` gives equal items the same hash, as Julia requires of `isequal`.

`isequal` decides two things. When several calls return values with the same id, equal values are
one value, whose members are those of all of them, such as the group of a device that the read of
each of its measurements returns. When a `process` returns a value equal to the version that it
took, the chain of versions ends there, and the members of the result do not count. Define
`isequal` and `hash` for an item type that needs another notion of an unchanged value, such as a
tolerance on its data, or a group whose `process` changes only its members. A type whose `data` is
the item itself must define both: the default methods would call themselves without end.
"""
Base.isequal(a::AbstractDataItem, b::AbstractDataItem) = typeof(a) === typeof(b) && isequal((data(a), metadata(a)), (data(b), metadata(b)))
Base.hash(item::AbstractDataItem, h::UInt) = hash((typeof(item), data(item), metadata(item)), h)


"""
    select!(view, ids)

Select the items with the ids `ids` in `view`, a view of a workspace.
"""
function select! end

"""
    selection(view) -> Selection

What is selected in `view`, a view of a workspace.

    selection(workspace, view::AbstractView)

The value that the user chose in `view`, one of those that its [`output`](@ref) gives. A view that opens below a value in
the code, such as a list of line styles for `linestyle = :dash`, defines this method, since the code holds the chosen value. That list has all line styles as
its output, and `:dash` as its selection.
"""
function selection end

"""
    Selection(ids)
    Selection{AbstractDataItem}()
    Selection{SubItem}()

What is selected in a view, as a group whose members are the selected items: `Selection{AbstractDataItem}` holds the
ids of items, and `Selection{SubItem}` those of parts of the data of items, such as rows of a table. Its data is
`nothing`.

A view in which something can be selected has a field `selection` of one of these two types. What is selected is a part
of the output of the view, at the address `view/<view id>/output/selection`. The workspace computes the rest of
the output with [`output`](@ref), and the view sends the workspace what the user selects. So
a new selection leaves the rest of the output as it is, and `output` returns no field named `selection`.

The field takes one of these values when you add the view:

- `Selection(ids)` gives the view a selection of its own, with the ids that are selected at first. Without
  ids, as `Selection{SubItem}()` gives it, nothing is selected at first.
- A selection that has an id, such as `selection(view)` of another view, is the selection of this view too. Both
  views then select together. A view of items and a view of parts of data cannot share a selection.

```julia
view = visualize!(workspace, <view type>(; selection=Selection(["<item id>"])); id="<view id>")
visualize!(workspace, <view type>(; items="view/<view id>/output/selection"); id="<id of another view>")    # shows what is selected in `view`
visualize!(workspace, <view type>(; selection=selection(view)); id="<id of another view>")                  # shares the selection of `view`
```

[`selection`](@ref) gives what is selected now, as a `Selection` with an id.
`workspace[id] = Selection(ids)` gives a selection an id of your own, and the views that take
`workspace[id]` share it.

The workspace keeps a selection out of the groups of its members: the tree, `groups(workspace, id)`
and the calls of `process` on groups leave it out, so that selecting an item never moves it.
"""
struct Selection{T<:AbstractDataItem} <: AbstractGroup
    id::String
    members::Vector{String}
end
Selection(id::AbstractString, members::AbstractVector{<:AbstractString}) = Selection{AbstractDataItem}(id, members)
Selection(members::AbstractVector{<:AbstractString}) = Selection("", members)
Selection{T}() where {T} = Selection{T}("", String[])
Base.convert(::Type{Selection{T}}, selection::Selection) where {T} = Selection{T}(selection.id, selection.members)
Base.convert(::Type{Selection{T}}, selection::Selection{T}) where {T} = selection
Base.copy(selection::Selection) = typeof(selection)(selection.id, copy(selection.members))

id(selection::Selection) = selection.id
members(selection::Selection) = selection.members
data(::Selection) = nothing

"""
    view(item::AbstractDataItem, indices...) -> SubItem

The data of `item` at `indices`, `view(data(item), indices...)`, as an item: a `SubItem`, such as
some rows of a table that the user selects in a window. As `view(A, i)` gives a `SubArray` of the
array `A`, a `SubItem` is a view into its *parent*, `item`: `parent(sub)` gives the id of `item`,
and `parentindices(sub)` where `sub` is in the data of `item`, as the data of `sub` gives it.

`indices` holds one index for each dimension, as `view` takes them: `3:5, :` for rows of a
`DataFrame`, `10:50, 20:80` for a rectangle of an image, `7:11` for characters of a text. An index
can also be a value of a type that a package defines, with a method of `view` for it.

The subitem has no id yet: its id is `""` until the workspace gives it one, with
`workspace[id] = view(item, indices...)`. It has the metadata of its parent, and counts as the
same kind of item for plots, through [`label`](@ref) of its type. It belongs to no group of its
parent: [`groups`](@ref) gives no ids. A `process` method takes the subitems of one item type with
a signature such as `process(project::MyProject, sub::SubItem{<:MyMeasurement})`.
"""
Base.view(item::AbstractDataItem, indices...) = SubItem("", item, indices)

"""
    SubItem{T,I,D}

An item that holds the data of another item at some indices, as `view(item, indices...)` gives
it. `T` is the type of the parent, `I` the type of the indices and `D` the type of the data.
"""
struct SubItem{T<:AbstractDataItem,I<:Tuple,D} <: AbstractDataItem
    id::String
    parent::String
    indices::I
    data::D
    metadata::Dict{Symbol,Any}
end
function SubItem(id::AbstractString, item::T, indices::I) where {T<:AbstractDataItem,I<:Tuple}
    part = view(data(item), indices...)
    return SubItem{T,I,typeof(part)}(id, DataBrowserAPI.id(item), indices, part, Dict{Symbol,Any}(metadata(item)))
end

id(sub::SubItem) = sub.id
data(sub::SubItem) = sub.data
metadata(sub::SubItem) = sub.metadata
kind(::Type{<:SubItem{T}}) where {T} = kind(T)
Base.parent(sub::SubItem) = sub.parent
Base.parentindices(sub::SubItem) = parentindices(sub.data)
