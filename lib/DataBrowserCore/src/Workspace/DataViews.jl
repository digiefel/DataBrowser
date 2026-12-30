# # Data views
#
# A *data view* gets the items that it shows. A histogram computes one output from all of them. The views on this page, such as a
# table or an image, show each item on its own instead, so their output holds one value for each item. So does the output of a view of a project whose
# method returns a generator, as `(table(item) for item in items)`:
#
# ```text
#     workspace.views["<view id>"] = view::AbstractView
#     workspace["views/<view id>/input/items"] = "views/<id of the view to follow>/output/selection"
#
#     views/<view id>/output              the items: (; total=2, items=[(id, label), …])
#     views/<view id>/output/<item id>    what the view shows of the item, read in parts
#     views/<view id>/state/range         the positions of the items that the output holds
#     views/<view id>/output/selection    the parts of the data that the user selected
# ```
#
# The output of the view holds no data: its computation lists the items, and a read that reaches an
# item loads its data then, without waiting (see `loaded`). What the view shows of an item is computed
# at each read of the item, since most data views give the value itself, or a cast of it:
#
# ```text
#     read views/<view id>/output/<item id>; rows=1:30
#       └─▶ the output of the view (kept) ──▶ the item ──▶ loaded: its data
#             └─▶ output(data, view), or the entry of the generator for the item ──▶ the first 30 rows
# ```
#
# A [`SmartView`](@ref) is a data view that routes: for each value, it gives the output of the data
# view that the user chose for the type of the value, or else of the one that
# `AbstractView(value)` gives. The reply of a read of an item says which data view gave the output
# (see `DataShown`), so a client draws each value with the drawing of that data view.

"""
    SmartView(; views=Dict())
    SmartView(view::AbstractView)

A data view that routes: it shows each value through another data view. For a value, it takes the
data view that `views` holds under the name of the type of the value, such as `"Matrix{Float64}"`,
or else under `"Any"`, or else the one that `AbstractView(value)` gives. So
`SmartView(TableView())` shows every value as a table, and the user can choose another data view
for one type. The data view chosen for a type keeps its own state there, such as the open fields of
a [`StructureView`](@ref).

```julia
workspace.views["<view id>"] = SmartView()
workspace["views/<view id>/input/items"] = "views/<id of the view to follow>/output/selection"
workspace["views/<view id>/state/views/Matrix{Float64}"] = ImageView()
```
"""
Base.@kwdef struct SmartView <: AbstractView
    views::Dict{String,AbstractView} = Dict{String,AbstractView}()
end
SmartView(view::AbstractView) = SmartView(Dict{String,AbstractView}("Any" => view))
DataBrowserAPI.label(::SmartView) = "Data"
DataBrowserAPI.output(value, view::SmartView) = output(value, routed(view, value))

# The data view that shows `value` in `view`: `view` itself, or for a `SmartView`, the data view
# that it chooses for the value.
routed(view::AbstractView, _) = view
routed(view::SmartView, value) = chosen(view.views, value)

# The items of an input, as `output` gets them, without those that failed. They are computed and loaded at the first look at one of them, so a generator over them costs nothing. A function
# loads them, because with a `Workspace` here, the code revision of the output would follow the code of the whole workspace.
struct GivenItems <: AbstractVector{AbstractDataItem}
    ids::Vector{String}
    load::Function
    loaded::Ref{Union{Nothing,Vector}}
end
# An output can hold the items, for example in a function. A copy of `load` would copy the workspace.
DataBrowserCache.safe_copy(x::GivenItems, ::Ref{Int}) = x
# The number of items is known once each is computed or failed, so `length(items)` waits for them.
Base.size(x::GivenItems) = size(loaded_items(x))
loaded_items(x::GivenItems)::Vector = x.loaded[] === nothing ? (x.loaded[] = x.load()) : x.loaded[]
Base.getindex(x::GivenItems, n::Int) = loaded_items(x)[n]
Base.iterate(x::GivenItems, state...) = iterate(loaded_items(x), state...)
# What an argument of the type `T` gets for the input `given`: a method for a list of one type of items, such as `Vector{<item type>}`, gets that list.
function given_value(T::Type, workspace::Workspace, given::ViewInput)
    followed_value(workspace, given) === nothing || return workspace[given]
    ids = items(workspace, given)
    return GivenItems <: T ? GivenItems(ids, () -> working_items(workspace, ids), Ref{Union{Nothing,Vector}}(nothing)) : working_items(workspace, ids)
end

# ## Items that failed
#
# A `read` or a `process` can fail for some of the items that a view gets. The view then computes its output from the others:
#
# ```text
#     items a, b, c; b failed ──▶ output([a, c], view) ──▶ views/<view id>/output
#                                 b and its error      ──▶ views/<view id>/output/failed ──▶ the title of the window: "Left out 1 failed item"
# ```
#
# If every item failed, the output is the error of the first one. A view that shows each item on its own, such as a `TableView`, shows the error in the place of the item instead,
# and a tree or a metadata table lists the item.

# The items `ids`, without those that failed. It waits until each is computed or failed.
function working_items(workspace::Workspace, ids::Vector{String})::Vector
    present = filter(x -> haskey(workspace.items, x), ids)
    wait_settled(workspace, present)
    working = filter(x -> readiness(workspace, x) != FAILED, present)
    isempty(working) && !isempty(present) && error(all_failed(workspace, present))
    return workspace.items[working]
end
# What a view says when all of its items, `ids`, failed.
all_failed(workspace::Workspace, ids::Vector{String})::String =
    "$(length(ids) == 1 ? "The item" : "All $(length(ids)) items") failed. $(label(workspace, first(ids))): $(failure_line(workspace, first(ids)))"
# Why the item `x` failed, in one line. The first line of its error says which call failed, such as `Failed to process a.csv`, the second one why, and the others are the stack trace.
failure_line(workspace::Workspace, x::AbstractString)::String = (lines = split(failure(workspace, x), '\n'); lines[min(2, end)])

# The items that the output of the view `x` leaves out because they failed, as a table.
function left_out(workspace::Workspace, x::AbstractString)
    views = workspace.view_table
    view = @lock views.lock ran(views, x)
    ids = takes_data(view) ? filter(id -> readiness(workspace, id) == FAILED, input_ids(workspace, view)) : String[]
    return (; id=ids, label=String[label(workspace, id) for id in ids], error=String[failure_line(workspace, id) for id in ids])
end
# Whether `output` gets the items of `x` themselves, all at once.
# TODO: a plot made by `@plot` with data of its own reads no items, but still counts those that failed.
takes_data(x::PlacedView)::Bool = any(((_, T),) -> !(T <: Union{Nothing,Workspace,ViewInput}), parameters(output, typeof(x.view)))

# What the workspace keeps for `found`, what `output` gave: for a generator with one entry for each item, these entries, and for the items themselves, a vector of them. A generator with an
# `if` or a second `for` gives a vector too, since its entries belong to no single item.
listed(::Workspace, ::PlacedView, found) = found
listed(::Workspace, ::PlacedView, found::GivenItems) = loaded_items(found)
listed(::Workspace, ::PlacedView, found::Union{Base.Generator,Iterators.Flatten}) = collect(found)
# TODO: this takes the label of every item, also of those beyond the screen.
listed(workspace::Workspace, x::PlacedView, found::Base.Generator{GivenItems}) =
    ShownItems(length(found.iter.ids), Any[ItemShown(id, label(workspace, id), x.view, found.f) for id in found.iter.ids])

"""
    ItemShown(id, label, view, f)

Internal. The entry of the item `id` in the output of the view `view` of the workspace. It holds
no data: a read that reaches it loads the data of the item, and gives it as the view shows it, `f(item)`, or
`output(data(item), view)` if `f` is `nothing` (see `reached`).
"""
struct ItemShown
    id::String
    label::String
    view::AbstractView
    f::Any
end
# A copy of the function would copy the items and the workspace behind them.
DataBrowserCache.safe_copy(x::ItemShown, ::Ref{Int}) = x

# The entry `id` of the output of a data view for the value at `address`, which its input follows, such as
# the output of another view.
struct ValueShown
    id::String
    address::String
    view::AbstractView
end

# The entry `id` of the output of a data view for `value`, which the code of this view made.
struct ValueMade
    id::String
    label::String
    value::Any
    view::AbstractView
end

# What a read of the whole output gives for an entry: its id, its label, and whether it is an item of the workspace, in which the user can select parts.
brief(x::ItemShown) = (; x.id, x.label, item=true)
brief(x::ValueShown) = (; x.id, label="", item=false)
brief(x::ValueMade) = (; x.id, x.label, item=false)

"""
    ShownItems(total, items)

Internal. The output of a data view of the workspace: `total`, the number of the items of its input,
and `items`, the entry of each item in its range, in the order of the input, with the `id` and the
`label` of the item. A client gets `(; total, items)` with the id and the label of each item and whether it is an item of the workspace, and the
address of the output continues by the id of an item into what the data view shows of it.
"""
struct ShownItems
    total::Int
    items::Vector{Any}
end
brief(x::ShownItems) = (; x.total, items=[brief(entry) for entry in x.items])
kindof(::ShownItems) = :structure
part(x::ShownItems, ::Val{:structure}; asked...) = part(brief(x), Val(:structure); asked...)
function field(x::ShownItems, name::AbstractString)
    found = findfirst(entry -> entry.id == name, x.items)
    found === nothing && error("The view shows no item with the id '$name'")
    return x.items[found]
end

# The data of the item of `x` as its data view shows it, or `nothing` while the data loads.
function reached(walk::Walk, x::ItemShown)
    found = item_of(walk, x.id)
    found === nothing && return nothing
    (item, at) = something(found)
    value = item isa Failure ? item : Base.invokelatest(data, item)
    view = Base.invokelatest(routed, x.view, value)
    push!(walk.pinned, (x.id, at, repr(view)))
    return Some(x.f === nothing ? shown(value, view, x.view) : shown(value, view, x.view, () -> x.f(item)))
end
# The value at the address of `x`, as its data view shows it. A read of it computes the value,
# such as the output of the view that it follows, and waits for it.
function reached(walk::Walk, x::ValueShown)
    value = value_or_failure(walk.workspace, x.address)
    return Some(shown(value, Base.invokelatest(routed, x.view, value), x.view))
end
reached(::Walk, x::ValueMade) = Some(shown(x.value, Base.invokelatest(routed, x.view, x.value), x.view))

# The value at `address`, or the error of its computation.
value_or_failure(workspace::Workspace, address::AbstractString) = try
    workspace[address]
catch error
    Failure(sprint(showerror, error))
end

# The data view that `views`, the state of a `SmartView`, holds for `value`, or else the one that
# `AbstractView` gives.
chosen(views::Dict{String,AbstractView}, value) =
    get(() -> get(() -> Base.invokelatest(AbstractView, value), views, "Any"), views, printed(typeof(value)))

"""
    DataShown

Internal. A value as a data view shows it: `output`, what `output(value, view)` gives, and how it
came to be, which a read of it gives under `shown`, beside the part of the output:

- `view`, the name of the type of the data view, with its modules, so that a client draws the output
  with the drawing of that data view;
- `type`, the name of the type of the value;
- `views`, the names of the data views that a `SmartView` can choose for the value;
- `itself`, whether the output is the value itself, so that a position in the output, such as a
  selected row, is a position in the value;
- `state`, the data view as saved in `databrowser.toml`, with the value of each of its states.

An error of `output` gives a [`Failure`](@ref) in place of the output, and so does an item that
failed. The address of a `DataShown` continues into its output.
"""
struct DataShown
    output::Any
    view::String
    type::String
    views::Vector{String}
    itself::Bool
    state::Dict{String,Any}
end
kindof(x::DataShown) = kindof(x.output)
part(x::DataShown; asked...) = merge(part(x.output; asked...), (; shown=(; x.view, x.type, x.views, x.itself, x.state)))
field(x::DataShown, name::AbstractString) = field(x.output, name)
resolved(x::DataShown) = x.output

# `value` as the data view `view` shows it, in the view `whole`, which is `view` or a `SmartView`
# that chose it.
function shown(value, view::AbstractView, whole::AbstractView=view, compute=() -> output(value, view))
    found = value isa Failure ? value : try
        Base.invokelatest(compute)
    catch error
        Failure(sprint(showerror, error))
    end
    names = value isa Failure || !(whole isa SmartView) ? String[] :
        [qualified(T) for T in concrete_types(AbstractView) if T !== SmartView && shows_values(T) && Base.invokelatest(applicable, output, value, T())]
    return DataShown(found, qualified(typeof(view)), printed(typeof(value)), names, found === value, stored(view))
end

"""
    one_line(value) -> Union{Nothing,String}

Internal. The text of `value` as Julia writes it in code, such as `1.41491`, `:red`, `0.0:0.1:8.0` or `(x = 1, y = 2)`, if it fits in one line
of 60 characters, or else `nothing`. The text comes from the `show` method of the type, so this works for every type, also one of a project. A long value
costs no more than a short one, since the writing stops at the end of the line.
"""
function one_line(value)
    line = Line(IOBuffer())
    try
        show(IOContext(line, :compact => true, :limit => true, :displaysize => (24, LINE)), value)
    catch
        return nothing
    end
    text = String(take!(line.text))
    return length(text) <= LINE ? text : nothing
end
one_line(value::Failure) = length(value.message) <= LINE && !contains(value.message, '\n') ? value.message : nothing
const LINE = 60

# A stream that takes one line of text and throws an error at anything more.
struct Line <: IO
    text::IOBuffer
end
function Base.write(line::Line, byte::UInt8)
    ## A character has up to four bytes.
    byte == UInt8('\n') || position(line.text) >= 4LINE ? error("The text is longer than a line") : write(line.text, byte)
end
Base.unsafe_write(line::Line, bytes::Ptr{UInt8}, count::UInt) = sum(i -> write(line, unsafe_load(bytes, i)), 1:Int(count); init=0)

# The concrete subtypes of `S`, in every loaded module, that their constructor makes with no arguments, sorted by name. The
# search takes about 40 ms, so its result stays until Julia defines something new, which changes the world counter.
const CONCRETE_TYPES = Base.Lockable(Dict{Type,Pair{UInt,Vector{DataType}}}())
function concrete_types(S::Type)::Vector{DataType}
    world = Base.get_world_counter()
    return @lock CONCRETE_TYPES begin
        known = get(CONCRETE_TYPES[], S, nothing)
        known !== nothing && first(known) == world && return last(known)
        found = DataType[]
        add(T) = isabstracttype(T) ? foreach(add, InteractiveUtils.subtypes(T)) :
            isconcretetype(T) && Base.invokelatest(hasmethod, T, Tuple{}) && push!(found, T)
        add(S)
        CONCRETE_TYPES[][S] = world => sort!(found; by=qualified)
        found
    end
end

# A data view comes back from `databrowser.toml` and from a client as the table that `stored`
# gives, with the name of its type under `type`.
StructUtils.make(::ViewStyle, ::Type{AbstractView}, x::AbstractDict) = rebuilt(x), StructUtils.defaultstate(ViewStyle())

# ## The data views of DataBrowserCore
#
# The output of each data view below is the value, or a cast of it (see
# [`cast`](@ref DataBrowserAPI.cast)), which a read then gives in parts: rows of a table, elements of an
# array, bytes of a text. Only a `StructureView` has a state, its open fields. The default data view of
# a value follows its kind:
#
# ```text
#     a table, an array                          TableView
#     a text, bytes, a number or other scalar    TextView
#     a structure that Julia shows as an image   ImageView
#     a structure that Julia shows as HTML       PageView
#     a structure without fields, as a function  TextView
#     a date, a type, a regular expression       TextView
#     any other structure                        StructureView
# ```

DataBrowserAPI.AbstractView(value) = default_view(Val(kindof(value)), value)
default_view(::Val{:table}, _) = TableView()
default_view(::Val{:array}, _) = TableView()
default_view(::Union{Val{:text},Val{:bytes},Val{:scalar},Val{:failure}}, _) = TextView()
# The fields of these are internal to Julia, and their text says it all.
default_view(::Val{:structure}, ::Union{Dates.AbstractTime,Type,Regex,VersionNumber,Cmd,CartesianIndex}) = TextView()
function default_view(::Val{:structure}, value)
    any(mime -> showable(mime, value), ("image/png", "image/svg+xml")) && return ImageView()
    showable("text/html", value) && return PageView()
    return part(value, Val(:structure); fields=1:0).total == 0 ? TextView() : StructureView()
end

"""
    TableView()

A data view: a value as a table. An array shows as a grid of its elements, and any other value is
cast to a table (see [`cast`](@ref DataBrowserAPI.cast)): a structure, such as a struct or a
dictionary, has one row for each field. A user can select rows of a table that is the value itself,
which the selection of the view then holds.
"""
struct TableView <: AbstractView end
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
struct ImageView <: AbstractView end
DataBrowserAPI.output(value, ::ImageView) =
    kindof(value) === :array || any(mime -> showable(mime, value), ("image/png", "image/svg+xml")) ? value :
    Base.invokelatest(DataBrowserAPI.cast, Val(:array), value)

"""
    TextView()

A data view: a value as text. A text, bytes and a single value, such as a number, are their own
output, and any other value gives the text that the REPL prints for it, cut to one screen.
"""
struct TextView <: AbstractView end
DataBrowserAPI.output(value, ::TextView) = text_output(Val(kindof(value)), value)
text_output(::Union{Val{:text},Val{:bytes},Val{:scalar}}, value) = value
text_output(_, value) = represented(value, "text/plain")

"""
    PageView()

A data view: the HTML page that `show` writes for a value and the MIME type `text/html`, as text. A
client shows the page without running its scripts.
"""
struct PageView <: AbstractView end
DataBrowserAPI.output(value, ::PageView) = represented(value, "text/html")

"""
    StructureView(; expanded=String[])

A data view: the fields of a structure, such as a struct or a dictionary, one for each line. Its
output lists the fields as a read of a structure gives them, and the address of a field continues
into it: it gives the value of the field as the data view that `AbstractView` gives for it shows
it (see `DataShown`), so a field that holds a structure opens to its own fields. The state `expanded`
holds the open fields: each entry is the id of the item and the names that lead to the field, joined
by `/`, such as `"<item id>/points"`.
"""
Base.@kwdef struct StructureView <: AbstractView
    expanded::Vector{String} = String[]
end
DataBrowserAPI.output(value, ::StructureView) = Fields(value)

# The output of a `StructureView`: the fields of `value`.
struct Fields{T}
    value::T
end
kindof(::Fields) = :structure
part(x::Fields, ::Val{:structure}; asked...) = part(x.value, Val(:structure); asked...)
function field(x::Fields, name::AbstractString)
    value = field(x.value, name)
    return shown(value, Base.invokelatest(AbstractView, value))
end

# The views of DataBrowserCore that show the data of each item, whatever its type. One renderer draws them all.
const ValueView = Union{SmartView,TableView,ImageView,TextView,PageView,StructureView}
DataBrowserAPI.kind(::Type{<:ValueView}) = :data
PlacedView(view::ValueView) = PlacedView(view, 1:20)
view_inputs(::Type{<:ValueView})::Vector{Pair{Symbol,Type}} = [:items => ViewInput]
takes_data(x::PlacedView{<:ValueView})::Bool = has_code(x)
# Whether a view of the type `V` can show one value, such as the data of an item, beside a list of items.
shows_values(::Type{<:ValueView})::Bool = true
shows_values(V::Type{<:AbstractView})::Bool = (found = view_methods(output, V); any(takes_items, found) && !all(takes_items, found))

# The output of a `ValueView` is the list of the items in its range, each of which a
# read reaches as `reached` gives it. An input that follows a value that names no items, such as the
# output of another view, gives one entry, `value`, for that value. So does a value that the code of the view makes, such as one table of all the items.
function shown_output(workspace::Workspace, x::PlacedView{<:ValueView})
    given = input(x, :items)
    has_code(x) && return shown_items(workspace, x, after_code(workspace, x, given_value(AbstractVector, workspace, given)))
    address = followed_value(workspace, given)
    address === nothing || return ShownItems(1, Any[ValueShown("value", address, x.view)])
    return shown_ids(workspace, x, items(workspace, given))
end
shown_ids(workspace::Workspace, x::PlacedView, ids) =
    ShownItems(length(ids), Any[ItemShown(id, label(workspace, id), x.view, nothing) for id in ids[within(x.range, length(ids))]])
shown_items(::Workspace, x::PlacedView, value) = ShownItems(1, Any[ValueMade("value", "", value, x.view)])
shown_items(workspace::Workspace, x::PlacedView, given::GivenItems) = shown_ids(workspace, x, given.ids)
shown_items(::Workspace, x::PlacedView, made::AbstractVector{<:AbstractDataItem}) =
    ShownItems(length(made), Any[ValueMade(id(item), DataBrowserAPI.label(item), data(item), x.view) for item in made[within(x.range, length(made))]])

