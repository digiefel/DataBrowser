# # Data views
#
# A *data view* shows one value, such as the data of an item: a table, an image, a text. It is a
# struct under [`AbstractDataView`](@ref DataBrowserAPI.AbstractDataView) whose fields are its state,
# and its method `output(value, view)` gives what a client needs to draw the value. In the
# workspace, a data view is a view as any other: it follows a selection, and its output holds one
# value for each item, the output of the data view for the data of that item. The author of the data
# view writes only its own state and `output`, and the workspace gives every data view the same three
# more fields, which `visualize!` takes:
#
# ```text
#     visualize!(workspace, TableView(); items="view/tree/selection", id="table")
#
#     view/table/output                  the items: (; total=2, items=[(id, label), …])
#     view/table/output/{item}           output(data of the item, TableView()), read in parts
#     view/table/state/range             the positions of the items that the output holds
#     view/table/selection               the parts of the data that the user selected
# ```
#
# The output of the view holds no data: its computation lists the items, and a read that reaches an
# item loads its data then, without waiting (see `loaded`). The output of the data view is computed
# at each read of the item, since most data views give the value itself, or a cast of it:
#
# ```text
#     read view/table/output/{item}; rows=1:30
#       └─▶ the output of the view (kept) ──▶ the item ──▶ loaded: its data
#             └─▶ output(data, TableView()) ──▶ the first 30 rows
# ```
#
# A [`SmartView`](@ref) is a data view that routes: for each value, it gives the output of the data
# view that the user chose for the type of the value, or else of the one that
# `AbstractDataView(value)` gives. The reply of a read of an item says which data view gave the output
# (see `DataShown`), so a client draws each value with the drawing of that data view.

"""
    OnItems(view; items=String[], selection=SelectionOutput{SubItem}(), range=1:20)

Internal. The data view `view` as the workspace keeps it: [`visualize!`](@ref) makes it from a data
view and the three fields that every data view has in the workspace. `items` is the input whose
items it shows, `selection` the output that holds the parts of their data that the user selected,
as the [`SubItem`](@ref DataBrowserAPI.SubItem)s of a [`Selection`](@ref), and `range` the state that
says which items the output holds: those at these positions of the input, counted from 1. The fields
of `view` are the other states, at `view/<id>/state/<name>`.

Its kind is `:data` for every data view, and its output gives `(; total, items)`: `total` is the
number of the items of the input, and `items` the `id` and the `label` of each item in `range`. The
address of the output continues by the id of an item into the output of the data view for the data
of that item (see `DataShown`). When the input follows a value that names no items, such as the
output of another view, the output holds one entry, `value`, for that value.
"""
struct OnItems{V<:AbstractDataView} <: AbstractView
    view::V
    items::ViewInput
    selection::SelectionOutput{SubItem}
    range::UnitRange{Int}
end
OnItems(view::AbstractDataView; items=String[], selection=SelectionOutput{SubItem}(), range=1:20) =
    OnItems(view, convert(ViewInput, items), convert(SelectionOutput{SubItem}, selection), convert(UnitRange{Int}, range))
DataBrowserAPI.kind(::Type{<:OnItems}) = :data
DataBrowserAPI.label(x::OnItems) = Base.invokelatest(DataBrowserAPI.label, x.view)
type_name(x::OnItems) = string(nameof(typeof(x.view)))

# The fields of a data view in the workspace: the three that every data view has, then its own, which
# are its states.
view_fields(x::OnItems) = ViewField[ViewField(:items, ViewInput, x.items), ViewField(:selection, SelectionOutput{SubItem}, x.selection),
    ViewField(:range, UnitRange{Int}, x.range),
    (ViewField(name, F, :state, getfield(x.view, name)) for (name, F) in zip(fieldnames(typeof(x.view)), fieldtypes(typeof(x.view))))...]
with_fields(x::OnItems, values) = OnItems(typeof(x.view)(values[4:end]...), values[1], values[2], values[3])
# The workspace saves the data view in `databrowser.toml` with its type, its own fields and the three others.
stored(x::OnItems) = merge(stored(x.view), Dict{String,Any}("items" => stored(x.items), "selection" => stored(x.selection), "range" => stored(x.range)))

# The view that `visualize!` and a client add for a type: a data view goes into the workspace with
# the fields of `OnItems`.
as_view(view::AbstractView) = view
as_view(view::AbstractDataView) = OnItems(view)

"""
    visualize!(workspace, view::AbstractDataView; items, selection, range, id, label, replace=false) -> ViewHandle

Add the data view `view` to `workspace`, to show the data of the items of `items`, as
`visualize!` adds any view (see [`visualize!`](@ref visualize!(::Workspace, ::AbstractView))).
`items`, `selection` and `range` are the fields that the workspace gives every data view (see
`OnItems`), and the fields of `view` are its states:

```julia
visualize!(workspace, TableView(); items="view/tree/selection", id="table")
visualize!(workspace, SmartView(); items="view/tree/selection", id="data")      # each value as fits it best
read(workspace, "view/table/output/map 3"; ranges=[1:30, 1:8])           # a part of the data of `map 3`
```
"""
visualize!(workspace::Workspace, view::AbstractDataView; id::AbstractString, label::Union{Nothing,AbstractString}=nothing,
    replace::Bool=false, fields...) = visualize!(workspace, OnItems(view; fields...); id, label, replace)

"""
    SmartView(; views=Dict())
    SmartView(view::AbstractDataView)

A data view that routes: it shows each value through another data view. For a value, it takes the
data view that `views` holds under the name of the type of the value, such as `"Matrix{Float64}"`,
or else under `"Any"`, or else the one that `AbstractDataView(value)` gives. So
`SmartView(TableView())` shows every value as a table, and the user can choose another data view
for one type. The data view chosen for a type keeps its own state there, such as the open fields of
a [`StructureView`](@ref).

```julia
visualize!(workspace, SmartView(); items="view/tree/selection", id="data")
write!(workspace, "view/data/state/views/Matrix{Float64}", ImageView())
```
"""
Base.@kwdef struct SmartView <: AbstractDataView
    views::Dict{String,AbstractDataView} = Dict{String,AbstractDataView}()
end
SmartView(view::AbstractDataView) = SmartView(Dict{String,AbstractDataView}("Any" => view))
DataBrowserAPI.label(::SmartView) = "Data"
DataBrowserAPI.output(value, view::SmartView) = output(value, routed(view, value))

# The data view that shows `value` in `view`: `view` itself, or for a `SmartView`, the data view
# that it chooses for the value.
routed(view::AbstractDataView, _) = view
routed(view::SmartView, value) = chosen(view.views, value)

function DataBrowserAPI.output(workspace::Workspace, x::OnItems)
    total, entries = shown_entries(workspace, x.items, x)
    return ShownItems(total, entries)
end

# The number of the items of `input`, and the entries of those in the range of `x`, each of which a
# read reaches as `reached` gives it.
function shown_entries(workspace::Workspace, input::ViewInput, x::OnItems)
    ids = items(workspace, input)
    return length(ids), Any[ItemShown(id, label(workspace, id), x.view) for id in ids[within(x.range, length(ids))]]
end
shown_entries(::Workspace, input::FollowedValue, x::OnItems) = 1, Any[ValueShown("value", input, x.view)]

"""
    ItemShown(id, label, view)

Internal. The entry of the item `id` in the output of a data view `view` of the workspace. It holds
no data: a read that reaches it loads the data of the item, and gives it as the data view shows it
(see `reached`).
"""
struct ItemShown
    id::String
    label::String
    view::AbstractDataView
end

# The entry `id` of the output of a data view for the value that the input `input` follows, such as
# the output of another view.
struct ValueShown
    id::String
    input::FollowedValue
    view::AbstractDataView
    ## Whether a read also gives the value as one line of text, for a client that shows it beside other text.
    line::Bool
end
ValueShown(id, input, view) = ValueShown(id, input, view, false)

# What a read of the whole output gives for an entry: its id and its label.
brief(x::ItemShown) = (; x.id, x.label)
brief(x::ValueShown) = (; x.id, label="")

"""
    ShownItems(total, items)

Internal. The output of a data view of the workspace: `total`, the number of the items of its input,
and `items`, the entry of each item in its range, in the order of the input, with the `id` and the
`label` of the item. A client gets `(; total, items)` with the id and the label of each item, and the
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
    found = loaded(walk.workspace, walk.base, x.id)
    found === nothing && return nothing
    (item, at) = something(found)
    value = item isa Failure ? item : Base.invokelatest(data, item)
    view = Base.invokelatest(routed, x.view, value)
    push!(walk.pinned, (x.id, at, repr(view)))
    return Some(shown(value, view, x.view))
end
# The value that the input of `x` follows, as its data view shows it. A read of it computes the value,
# such as the output of the view that it follows, and waits for it.
function reached(walk::Walk, x::ValueShown)
    value = try
        walk.workspace[x.input]
    catch error
        Failure(sprint(showerror, error))
    end
    view = Base.invokelatest(routed, x.view, value)
    found = shown(value, view, x.view)
    ## The line is for a value that the user has not given a data view.
    fits = x.line && x.view isa SmartView && isempty(filter(in((found.type, "Any")), keys(x.view.views))) && !(view isa Union{ImageView,PageView})
    fits || return Some(found)
    line = Base.invokelatest(one_line, value)
    return Some(DataShown(found; line, sketch=line === nothing ? Base.invokelatest(sketch, value) : nothing))
end

# The data view that `views`, the state of a `SmartView`, holds for `value`, or else the one that
# `AbstractDataView` gives.
chosen(views::Dict{String,AbstractDataView}, value) =
    get(() -> get(() -> Base.invokelatest(AbstractDataView, value), views, "Any"), views, printed(typeof(value)))

# What `sketch` gives: a curve or an image. `values` counts through one column after the other, as Julia does.
const Sketch = @NamedTuple{curve::Bool, size::Vector{Int}, low::Float64, high::Float64, values::Vector{Union{Nothing,Float64}}}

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
- `state`, the data view as saved in `databrowser.toml`, with the value of each of its states;
- `line`, the value as one line of text, where the view asks for it and the value is short enough (see `one_line`);
- `sketch`, a small drawing of a value too long for that line, such as a list of numbers (see `sketch`).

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
    line::Union{Nothing,String}
    sketch::Union{Nothing,Sketch}
end
DataShown(x::DataShown; line, sketch) = DataShown(x.output, x.view, x.type, x.views, x.itself, x.state, line, sketch)
kindof(x::DataShown) = kindof(x.output)
part(x::DataShown; asked...) = merge(part(x.output; asked...), (; shown=(; x.view, x.type, x.views, x.itself, x.state, x.line, x.sketch)))
field(x::DataShown, name::AbstractString) = field(x.output, name)

# `value` as the data view `view` shows it, in the view `whole`, which is `view` or a `SmartView`
# that chose it.
function shown(value, view::AbstractDataView, whole::AbstractDataView=view)
    found = value isa Failure ? value : try
        Base.invokelatest(output, value, view)
    catch error
        Failure(sprint(showerror, error))
    end
    names = value isa Failure || !(whole isa SmartView) ? String[] :
        [qualified(T) for T in concrete_types(AbstractDataView) if T !== SmartView && Base.invokelatest(applicable, output, value, T())]
    return DataShown(found, qualified(typeof(view)), printed(typeof(value)), names, found === value, stored(view), nothing, nothing)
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

const PART = 1000

"""
    sketch(value) -> Union{Nothing,Sketch}

Internal. A small drawing of a list or a matrix of real numbers for the end of a line of code, or `nothing` for another value:

```text
    signal = read(…)      ╭╮  ╭─╮            size = [2, 60]: the least and the greatest value in each of 60 parts of the
                        ──╯╰──╯ ╰──          list, so that a narrow peak stays visible
    parts = spectrum(…)   ▒▓█▓▒░             size = [12, 40]: at most 16 rows and 48 columns of the matrix, evenly spaced
```

`low` and `high` are the least and the greatest of `values`. A missing or infinite number is `nothing`. The cost has a limit: from a long list,
each part gives at most $PART evenly spaced values, so a peak narrower than that spacing can be missing.
"""
sketch(_) = nothing
sketch(values::AbstractVector{<:Union{Missing,Real}}) = isempty(values) ? nothing : drawn(true, 2, map(part -> finite_extrema(@view values[part]), evenly(eachindex(values), 60)))
sketch(values::AbstractMatrix{<:Union{Missing,Real}}) = isempty(values) ? nothing :
    (rows = thinned(axes(values, 1), 16); drawn(false, length(rows), [finite(values[i, j]) for i in rows, j in thinned(axes(values, 2), 48)]))

function drawn(curve::Bool, rows::Int, parts)::Union{Nothing,Sketch}
    values = collect(Union{Nothing,Float64}, Iterators.flatten(parts))
    known = filter(!isnothing, values)
    return isempty(known) ? nothing : (; curve, size=[rows, length(values) ÷ rows], low=minimum(known), high=maximum(known), values)
end
finite(x) = ismissing(x) || !isfinite(x) ? nothing : Float64(x)
function finite_extrema(values)
    known = filter(!isnothing, [finite(values[i]) for i in thinned(eachindex(values), PART)])
    return isempty(known) ? (nothing, nothing) : extrema(known)
end
# `range` in at most `count` parts of about the same length, and at most `count` evenly spaced places of it.
evenly(range, count) = (n = length(range); count = min(n, count); [range[(k-1)*n÷count+1:k*n÷count] for k in 1:count])
thinned(range, count) = length(range) <= count ? range : [range[round(Int, i)] for i in Base.range(1, length(range), count)]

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
StructUtils.make(::ViewStyle, ::Type{AbstractDataView}, x::AbstractDict) = rebuilt(x), StructUtils.defaultstate(ViewStyle())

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

DataBrowserAPI.AbstractDataView(value) = default_view(Val(kindof(value)), value)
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
which the output `selection` of the view then holds.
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
    StructureView(; expanded=String[])

A data view: the fields of a structure, such as a struct or a dictionary, one for each line. Its
output lists the fields as a read of a structure gives them, and the address of a field continues
into it: it gives the value of the field as the data view that `AbstractDataView` gives for it shows
it (see `DataShown`), so a field that holds a structure opens to its own fields. The state `expanded`
holds the open fields: each entry is the id of the item and the names that lead to the field, joined
by `/`, such as `"map 3/points"`.
"""
Base.@kwdef struct StructureView <: AbstractDataView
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
    return shown(value, Base.invokelatest(AbstractDataView, value))
end
