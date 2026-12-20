# # Data views
#
# A *data view* shows one value, such as the data of an item: a table, an image, a text. It is a
# struct under [`AbstractDataView`](@ref DataBrowserAPI.AbstractDataView) whose fields are its state,
# and its method `output(value, view)` gives what a window needs to draw the value. A data view is
# no view of the workspace: a [`SmartView`](@ref), which is one, shows the data of each of its items
# through a data view.
#
# For each value, the `SmartView` takes the data view that the user chose for the type of the value,
# and else the one that `AbstractDataView(value)` gives. Its output holds, for each item, the output
# of that data view, which a client reads at the address that continues into the output:
#
# ```text
#     view/data/output                                (; total=2, items=[a.csv, b.png])
#     view/data/output/items/a.csv                    (; label, type="DataFrame", view="…TableView",
#                                                        views=[…], itself=true, output=the table)
#     view/data/output/items/a.csv/view               "DataBrowserCore.Workspace.TableView"
#     view/data/output/items/a.csv/output; rows=1:30  the first 30 rows of the table
# ```
#
# The output of the `SmartView` itself holds no data: its computation lists the items, and a read
# that reaches an item loads its data then, without waiting (see `loaded`). So a read of the whole
# output gives each item as its id and label, and a read of an item gives the rest. The output of
# the data view is computed at each read of the item, since most data views give the value itself,
# or a cast of it.
#
# ```text
#     read view/data/output/items/a.csv/output
#       └─▶ the output of the SmartView (kept) ──▶ the entry of a.csv ──▶ loaded: the data of a.csv
#             └─▶ the data view chosen for DataFrame ──▶ output(data, TableView()) ──▶ the part asked for
# ```

"""
    SmartView(; items=FixedItems([]), selection=Selection([]), views=Dict(), expanded=String[], range=1:20)
    SmartView(view::AbstractDataView; options...)

A view of kind `:smart`: it shows the data of each item of its input `items`, which is what
`data(item)` returns, whatever its type, through a data view (see
[`AbstractDataView`](@ref DataBrowserAPI.AbstractDataView)). For each value, it takes the data view
that `views` holds under the name of the type of the value, such as `"Matrix{Float64}"`, or else
under `"Any"`, or else the one that `AbstractDataView(value)` gives. So
`SmartView(TableView(); items=selection(tree))` shows every value as a table, and the user can
choose another data view for one type.

The output `selection` holds the selected rows, as the [`SubItem`](@ref DataBrowserAPI.SubItem)s of
a [`Selection`](@ref). A client writes them for the id of each item: `{"a.csv": [[3, 4, 5], ":"]}`
(see [`write!`](@ref)). The other fields are the state of the view:

- `views` holds the data view that the user chose for the values of a type, by the name of the
  type.
- `expanded` holds the open fields of a [`StructureView`](@ref). Each entry is the id of an item and
  the names that lead to the field, joined by `/`, such as `"map 3/points"`.
- `range` says which items to show: those at these positions of the input, counted from 1.

`output(workspace, view)` gives `(; total, items)`: `total` is the number of the items of the input,
and `items` has one entry for each item in `range`. A read of the whole output gives each entry as
the `id` and the `label` of its item. The entry of an item, at `view/<id>/output/items/<item id>`, is
`(; label, type, view, views, itself, output)`: the name of the type of its data, the name of the
data view that shows it, the names of all the data views that can show it, whether the output is the
data itself, and the output of that data view.
A read of the entry never waits: while the data loads, it gives `missing` with `working=true`, as a read
of the data of an item does. When the input is a `Computed` whose result is no list of items, `items`
has one entry, `result`, for that result.

```julia
visualize!(workspace, SmartView(; items=selection(tree)); id="data")
write!(workspace, "view/data/state/views", Dict("Matrix{Float64}" => ImageView()))
read(workspace, "view/data/output/items/map 3/output"; ranges=[1:30, 1:8])
```
"""
Base.@kwdef struct SmartView <: AbstractView
    items::ViewInput = FixedItems(String[])
    selection::SelectionOutput{SubItem} = SelectionOutput{SubItem}()
    views::Dict{String,AbstractDataView} = Dict{String,AbstractDataView}()
    expanded::Vector{String} = String[]
    range::UnitRange{Int} = 1:20
end
SmartView(view::AbstractDataView; options...) = SmartView(; views=Dict{String,AbstractDataView}("Any" => view), options...)
DataBrowserAPI.kind(::Type{SmartView}) = :smart
DataBrowserAPI.label(::SmartView) = "Data"

function DataBrowserAPI.output(workspace::Workspace, view::SmartView)
    total, entries = shown_entries(workspace, view.items, view)
    return (; total, items=ShownItems(entries))
end

# The number of the items of `input`, and the entries of those in the range of `view`, each of
# which a read reaches as `reached` gives it.
function shown_entries(workspace::Workspace, input::ViewInput, view::SmartView)
    ids = items(workspace, input)
    return length(ids), Any[ItemShown(x, label(workspace, x), view.views) for x in ids[within(view.range, length(ids))]]
end
function shown_entries(workspace::Workspace, input::Computed, view::SmartView)
    computed = @lock workspace.views.lock get(workspace.views.computed, input, nothing)
    computed === nothing || computed.ids !== nothing || computed.failure !== nothing ||
        return 1, Any[ResultShown("result", input, view.views)]
    return invoke(shown_entries, Tuple{Workspace,ViewInput,SmartView}, workspace, input, view)
end

"""
    ItemShown(id, label, views)

Internal. The entry of the item `id` in the output of a [`SmartView`](@ref) whose state `views` is
`views`. It holds no data: a read that reaches it loads the data of the item, and gives it as the
data view shows it (see `reached`).
"""
struct ItemShown
    id::String
    label::String
    views::Dict{String,AbstractDataView}
end

# The entry `id` of the output of a `SmartView` for the result of the `Computed` input `input`,
# which is no list of items.
struct ResultShown
    id::String
    input::Computed
    views::Dict{String,AbstractDataView}
end

# What a read of the whole output gives for an entry: its id and its label.
brief(x::ItemShown) = (; x.id, x.label)
brief(x::ResultShown) = (; x.id, label="")

# The entries of the output of a `SmartView`, in the order of its input. A read continues into the
# entry of an item by the id of the item.
struct ShownItems <: AbstractVector{Any}
    entries::Vector{Any}
end
Base.size(x::ShownItems) = size(x.entries)
Base.getindex(x::ShownItems, i::Int) = x.entries[i]
function field(x::ShownItems, name::AbstractString)
    found = findfirst(entry -> entry.id == name, x.entries)
    found === nothing && error("The view shows no item with the id '$name'")
    return x.entries[found]
end

# The data of the item of `x` as its data view shows it, or `nothing` while the data loads.
function reached(walk::Walk, x::ItemShown)
    found = loaded(walk.workspace, walk.base, x.id)
    found === nothing && return nothing
    (item, at) = something(found)
    value = item isa Failure ? item : Base.invokelatest(data, item)
    view = chosen(x.views, value)
    push!(walk.pinned, (x.id, at, repr(view)))
    return Some((; x.label, shown(value, view)...))
end
function reached(walk::Walk, x::ResultShown)
    computed = @lock walk.workspace.views.lock get(walk.workspace.views.computed, x.input, nothing)
    computed === nothing && return nothing
    computed.failure === nothing || return Some(Failure(computed.failure))
    return Some((; label="", shown(computed.value, chosen(x.views, computed.value))...))
end

# The data view that `views`, the state of a `SmartView`, holds for `value`, or else the one that
# `AbstractDataView` gives.
chosen(views::Dict{String,AbstractDataView}, value) =
    get(() -> get(() -> Base.invokelatest(AbstractDataView, value), views, "Any"), views, printed(typeof(value)))

"""
    shown(value, view::AbstractDataView) -> NamedTuple

Internal. `value` as the data view `view` shows it: `type`, the name of the type of `value`; `view`,
the name of the type of `view`, with its modules; `views`, the names of the data views that can
show `value`; `itself`, whether the output is `value` itself, so that a position in the output, such
as a selected row, is a position in `value`; and `output`, what `output(value, view)` gives. An
error of `output` gives a [`Failure`](@ref) in place of the output, and so does an item that failed.
"""
function shown(value, view::AbstractDataView)
    found = value isa Failure ? value : try
        Base.invokelatest(output, value, view)
    catch error
        Failure(sprint(showerror, error))
    end
    names = value isa Failure ? String[] : [qualified(T) for T in data_view_types() if Base.invokelatest(applicable, output, value, T())]
    return (; type=printed(typeof(value)), view=qualified(typeof(view)), views=names, itself=found === value, output=found)
end

# The data view types that a user can choose: the concrete subtypes of `AbstractDataView`, in the
# loaded modules, that their constructor makes with no arguments, sorted by name. They are found
# again after a method is defined, as the view types of `viewtypes` are.
const DATA_VIEW_TYPES = Base.Lockable(Ref{Pair{UInt,Vector{DataType}}}(UInt(0) => DataType[]))
function data_view_types()::Vector{DataType}
    world = Base.get_world_counter()
    @lock DATA_VIEW_TYPES begin
        kept = DATA_VIEW_TYPES[]
        first(kept[]) == world && return last(kept[])
        found = DataType[]
        concrete(T) = T isa DataType && isconcretetype(T) ? (Base.invokelatest(hasmethod, T, Tuple{}) && push!(found, T)) : foreach(concrete, InteractiveUtils.subtypes(T))
        concrete(AbstractDataView)
        kept[] = world => sort!(found; by=qualified)
        return last(kept[])
    end
end

# A data view comes back from `databrowser.toml` and from a client as the table that `stored`
# gives, with the name of its type under `type`.
StructUtils.make(::ViewStyle, ::Type{AbstractDataView}, x::AbstractDict) = rebuilt(x), StructUtils.defaultstate(ViewStyle())

# ## The data views of DataBrowserCore
#
# Each data view below has no state, and its output is the value, or a cast of it (see
# [`cast`](@ref DataBrowserAPI.cast)), which a read then gives in parts: rows of a table, elements of an
# array, bytes of a text. The default data view of a value follows its kind:
#
# ```text
#     a table, an array                          TableView
#     a text, bytes, a number or other scalar    TextView
#     a structure that Julia shows as an image   ImageView
#     a structure that Julia shows as HTML       PageView
#     a structure without fields, as a function  TextView
#     any other structure                        StructureView
# ```

DataBrowserAPI.AbstractDataView(value) = default_view(Val(kindof(value)), value)
default_view(::Val{:table}, _) = TableView()
default_view(::Val{:array}, _) = TableView()
default_view(::Union{Val{:text},Val{:bytes},Val{:scalar},Val{:failure}}, _) = TextView()
function default_view(::Val{:structure}, value)
    any(mime -> showable(mime, value), ("image/png", "image/svg+xml")) && return ImageView()
    showable("text/html", value) && return PageView()
    return part(value, Val(:structure); fields=1:0).total == 0 ? TextView() : StructureView()
end

"""
    TableView()

A data view: a value as a table. An array shows as a grid of its elements, and any other value is
cast to a table (see [`cast`](@ref DataBrowserAPI.cast)): a structure, such as a struct or a
dictionary, has one row for each field. A user can select rows of a table, which the output
`selection` of the [`SmartView`](@ref) then holds.
"""
struct TableView <: AbstractDataView end
DataBrowserAPI.output(value, ::TableView) = table_output(Val(kindof(value)), value)
table_output(::Union{Val{:table},Val{:array}}, value) = value
table_output(_, value) = Base.invokelatest(DataBrowserAPI.cast, Val(:table), value)

"""
    ImageView()

A data view: a value as an image. A value with a PNG or SVG representation shows as that image.
Any other value shows as an array of two or three dimensions, with one pixel for each element, and
is cast to an array when it is none (see [`cast`](@ref DataBrowserAPI.cast)), as a table is. A
third dimension of 3 or 4 elements holds the colors red, green, blue and opacity. A client reads a
large array at a lower resolution.
"""
struct ImageView <: AbstractDataView end
DataBrowserAPI.output(value, ::ImageView) =
    kindof(value) === :array || any(mime -> showable(mime, value), ("image/png", "image/svg+xml")) ? value :
    Base.invokelatest(DataBrowserAPI.cast, Val(:array), value)

"""
    TextView()

A data view: a value as text. A text, bytes and a single value, such as a number, are their own
output, and any other value gives the text that the REPL prints for it, cut to one screen.
"""
struct TextView <: AbstractDataView end
DataBrowserAPI.output(value, ::TextView) = text_output(Val(kindof(value)), value)
text_output(::Union{Val{:text},Val{:bytes},Val{:scalar}}, value) = value
text_output(_, value) = represented(value, "text/plain")

"""
    PageView()

A data view: the HTML page that `show` writes for a value and the MIME type `text/html`, as text. A
client shows the page without running its scripts.
"""
struct PageView <: AbstractDataView end
DataBrowserAPI.output(value, ::PageView) = represented(value, "text/html")

"""
    StructureView()

A data view: the fields of a structure, such as a struct or a dictionary, one for each line. Its
output lists the fields as a read of a structure gives them, and the address of a field continues
into it: it gives the field as a [`SmartView`](@ref) gives an item, `(; type, view, views, output)`,
through the data view that `AbstractDataView` gives for the value of the field.
"""
struct StructureView <: AbstractDataView end
DataBrowserAPI.output(value, ::StructureView) = Fields(value)

# The output of a `StructureView`: the fields of `value`.
struct Fields{T}
    value::T
end
kindof(::Fields) = :structure
part(x::Fields, ::Val{:structure}; asked...) = part(x.value, Val(:structure); asked...)
function field(x::Fields, name::AbstractString)
    value = field(x.value, name)
    return shown(value, Base.invokelatest(AbstractDataView, value))
end
