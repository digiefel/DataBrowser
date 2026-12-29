# A workspace holds *views*: declarations of what a client can show, such as a table of the selected
# items. A view computes its output from its input and its state, with a method of `output` as its code (see
# `AbstractView`), and `workspace.views["<view id>"] = view` adds it to the workspace. The workspace holds a view
# whether or not a client shows it.
#
# Each input, each state, the code and the output of a view has an *address*, a string that names it, and a
# *revision*, a number that increases each time the value changes. The list of the views has the
# address `views`, and the address `status` holds the [`WorkspaceStatus`](@ref) of the workspace.
# Besides, each client keeps settings of its own in the workspace, at the addresses
# `clients/<client name>/<setting>`. For example, the desktop client, DataBrowserLive, keeps its
# *layout*, which windows it shows and where, at `clients/DataBrowserLive/layout`. These are the
# addresses of a workspace with one view, a `MetadataTable`:
#
# ```text
#     address                           value                           what gives it a new revision
#     views                             the views                       a view added or removed
#     clients/<client name>/<setting>   what the client wrote last      an assignment
#     status                            how far the workspace has got   a read, a process, a batch
#     views/<view id>/output            what the view shows             its items, tags, its states
#     views/<view id>/state/selection   what the user selected          an assignment, by the user or a script
#     views/<view id>/output/selection  the items that belong to it     another selection, or other items
#     views/<view id>/code              the code that makes the output  the plot chosen, an edit
#     views/<view id>/run               when the output is computed     Run, Start, Stop, a change after the last run
#     views/<view id>/state/range       what the view wrote last        an assignment
# ```
#
# A value is any Julia value: a list of items, a number, a text, a table, an array or a struct.
# [`Values.jl`](Values.md) describes the kinds of values and the part of each that a client can ask
# for. An address continues into its value, as a path of a file system continues into a folder:
# `views/<view id>/output/total` is one field of the output, and `items/<item id>/data` is the data of an
# item; see [The data of an item](#The-data-of-an-item).
#
# `workspace[address]` gives a value and `workspace[address] = value` changes it (see [`Addresses.jl`](Addresses.md)). A client needs
# two more functions: `subscribe` calls a function each time the value at an address has a new revision, and `read` gives a part of the
# value, such as the items that fit on the screen, without waiting for data that still loads.
#
# An input of a view follows the value at an address: a selection, an item, or a value of another
# view, such as its output. A change of that value gives the input a new revision, and the output of
# the view with it. So a view can follow the output of another view, forming a chain, and each view
# in it has its own code in its method of `output`:
#
# ```text
#     the user selects items                one view computes             another view shows
#     in a view                             a value from them             that value
#     views/<view id>/output/selection ────▶ views/<view id>/output ──────▶ views/<view id>/output
# ```
#
# The workspace saves the views and the values written to them in the file
# `databrowser.toml`, so that a workspace that closes and opens again has the same views with the same
# values; see [Keeping the views in a file](#Keeping-the-views-in-a-file).
#
# One task of the workspace, `tell!`, gives each input its revisions and calls the functions given
# to `subscribe`. An input gets a new revision when it holds other ids, or when one of its items
# gets a new result, label, tags, metadata or readiness, so a change of an item wakes only the subscribers of
# the inputs that hold it. The task sleeps until a value may have changed: a new selection or tag wakes it when it is in the shared state,
# the bookkeeper wakes it after each pass in which `publish!` ([`Items.jl`](Items.md)) publishes a
# version of the table `items`, which also follows a change of the project's code, and each other
# assignment wakes it too.
#
# ```text
#     workspace[address] = value ──┐
#                                  ├─ wake ─▶ tell! ── the revision of each subscribed address ──▶ f(revision)
#     publish! ────────────────────┘
#       the items that changed
# ```

"""
    MetadataTable(; range=1:100, columns=String[], filter="", sort="",
        widths=Dict(), order=String[], hidden=["id", "readiness"])

A view of kind `:metadata`: one table of the metadata of the items of its input `items`, or of every item of the
workspace while nothing is assigned to that input. It has one row for each item, groups included,
and one column for its id, its label, its groups, its tags, each metadata key of the workspace and
its readiness. A client shows the row of an item that failed as failed. A data view, such as a
[`TableView`](@ref), shows the data of items. The user selects items in the table, and the table can share this
selection with a tree.

The fields are the state of the table. A client writes them as the user changes the table,
and a script can write them too:

- `range` says which part of the table to read: the items at these positions, counted from 1. A window
  writes the range of the items on screen to `range` once a scroll stops.
- `columns` holds the names of the columns to read, and every column when it is empty.
- `filter` is a SQL condition on the items, as in a [`TreeView`](@ref), and the table leaves out the items
  that do not meet it.
- `widths` gives the width of a column in pixels, by the name of the column. A column without
  an entry has the width that the client chooses.
- `order` holds the names of the columns in the order in which the table shows them. The columns
  that `order` leaves out follow, in the order of the input.
- `hidden` holds the names of the columns that the table does not show.
- `sort` orders the rows: it is the text of a SQL `ORDER BY` over the table `items` of
  `catalog.duckdb`, which has the columns `id`, `label` and one for each metadata key, such as
  `"pulse DESC, label"` (see [`query`](@ref)). With `sort=""`, the rows have the order of
  the input.

`output(workspace, items, table)`, where `nothing` as `items` stands for every item, gives `(; total, names, cells)`: `cells` is the table of the items in `range`
with the columns asked for, `names` holds the names of all the columns, and `total` is the number of all the
items. A read takes the time of the cells that it gives. An item that is not computed yet has the label and the metadata of its
latest version that has a result, and an id that the workspace does not have has empty cells.

```julia
using DataBrowserCore: output
output(workspace, nothing, MetadataTable(; range=1:30, columns=["label", "pulse"], sort="pulse DESC, label")).cells
workspace.views["<view id>"] = MetadataTable(; hidden=["id", "groups"])
workspace["views/<view id>/state/order"] = ["label", "device"]
workspace["views/<view id>/state/sort"] = "pulse DESC, label"
```
"""
Base.@kwdef struct MetadataTable <: AbstractView
    range::UnitRange{Int} = 1:100
    columns::Vector{String} = String[]
    filter::String = ""
    sort::String = ""
    widths::Dict{String,Float64} = Dict{String,Float64}()
    order::Vector{String} = String[]
    hidden::Vector{String} = ["id", "readiness"]
end
DataBrowserAPI.kind(::Type{MetadataTable}) = :metadata
DataBrowserAPI.label(::MetadataTable) = "Items"
DataBrowserAPI.client_states(::MetadataTable) = (:widths, :order, :hidden)
function DataBrowserAPI.output(workspace::Workspace, items::Union{Nothing,ViewInput}, table::MetadataTable)
    (; range, filter, sort) = table
    version, given = published(workspace), items === nothing ? nothing : DataBrowserAPI.items(workspace, items)
    ## The items of an input have an order of their own, which no query has to find.
    found = given === nothing || !isempty(strip(sort)) || !isempty(strip(filter)) ?
        page(workspace; range, filter, sort, given, shelf="all") : (; total=length(given), id=given[within(range, length(given))])
    names = item_columns(workspace)
    return (; found.total, names=String.(names), cells=TablePart(workspace, version, found.id, isempty(table.columns) ? names : Symbol.(table.columns)))
end

# The names of the columns of the items of `workspace`. The metadata keys that the columns of the items take for
# their own names are left out.
const OWN_COLUMNS = (:id, :label, :groups, :tags, :readiness)
item_columns(workspace::Workspace)::Vector{Symbol} =
    Symbol[:id, :label, :groups, :tags, [key for key in metadata_keys(workspace) if !(key in OWN_COLUMNS) && key !== :data]..., :readiness]

# The cells of the items `ids` in `version`, in the columns `names` (see `item_columns`). An id
# that the workspace does not have has empty cells. Each cell is read alone, so the part takes the
# time of its cells, whatever the number of items and of metadata keys.
function TablePart(workspace::Workspace, version::Version, ids::Vector{String}, names::Vector{Symbol})
    idkeys = IdKey[idkey(version, x) for x in ids]
    tagged = (@atomic workspace.shared).tags
    ## The labels and the metadata of the items, read once for all the columns that need them.
    rows = Ref{Vector{Union{Nothing,ValueRow}}}()
    known = Ref{Vector{Symbol}}()
    function cells(name)
        name === :id && return ids
        name === :label && return item_labels(workspace, version, idkeys)
        name === :groups && return Vector{String}[copy(version.columns.groups[n]) for n in idkeys]
        name === :tags && return Vector{String}[[tag.name for tag in tags(tagged, x)] for x in ids]
        name === :readiness && return String[READINESS_TEXT[Integer(readiness(version.catalog, version.columns.version[n]))+1] for n in idkeys]
        isassigned(known) || (known[] = metadata_keys(workspace))
        name in known[] || throw(ArgumentError("The items have no column '$name'"))
        ## The metadata of an item is that of its latest value that has a result.
        isassigned(rows) || (rows[] = value_rows(workspace, ItemKey[version.columns.value[n] for n in idkeys]))
        return identity.(Any[row === nothing ? missing : get(last(row), name, missing) for row in rows[]])
    end
    return TablePart(names, AbstractVector[cells(name) for name in names])
end

"""
    ClientView(type, kind, states, file="")

A view of a view type that a client describes, with no Julia type behind it, such as a mod of
DataBrowserLive that keeps a file name: `ClientView("Typst", :Typst, [:file => ""])`. `type` is the
name that the client gives the type, `kind` the kind of its views, `states` the name and the
starting value of each state, and `file` the path of the file that draws the view, such as
`mods/typst.js`, from the folder of `databrowser.toml`. The workspace keeps such a view as it keeps a view of a Julia type:
each state has its address `views/<view id>/state/<name>`, the windows of the view share it, and
`databrowser.toml` saves it. A client describes the type with [`describe_view!`](@ref). The view has
no output of its own: its client draws it from its states.
"""
struct ClientView <: AbstractView
    type::String
    kind::Symbol
    states::Vector{Pair{Symbol,Any}}
    file::String
end
ClientView(type, kind, states) = ClientView(type, kind, states, "")
DataBrowserAPI.kind(view::ClientView) = view.kind
DataBrowserAPI.label(view::ClientView) = view.type

# ## A view in the workspace
#
# The author of a view writes its state, as the fields of a struct, and its code, as a method of `output`. The workspace adds the rest: the input, a selection and a
# label. It keeps each view in a `PlacedView`:
#
# ```text
#     @kwdef struct HistogramView <: AbstractView            PlacedView
#         bins::Int = 20                                         view         HistogramView(20)
#     end                                          ──────▶       inputs       items ─▶ "views/<id of the view to follow>/output/selection"
#     output(items, view::HistogramView) = …                     selection    ""
# ```

"""
    parameters(f, V) -> Vector{Pair{Symbol,Type}}

Internal. The name and the type of each argument that the methods of `f`, such as `output`, take before a view of the type `V`. If several methods take such a view, the names are those of the first
one, and each type is the union of theirs. The result stays until Julia defines something new, which changes the world counter.
"""
function parameters(f, V::Type)::Vector{Pair{Symbol,Type}}
    world = Base.get_world_counter()
    return @lock PARAMETERS begin
        known = get(PARAMETERS[], (f, V), nothing)
        known !== nothing && first(known) == world && return last(known)
        found = Pair{Symbol,Type}[]
        for (i, method) in enumerate(view_methods(f, V))
            types = Any[Base.rewrap_unionall(T, method.sig) for T in Base.unwrap_unionall(method.sig).parameters[2:end] if !Base.isvarargtype(T)]
            types = types[1:findlast(T -> T <: AbstractView && T !== Union{}, types)-1]
            i == 1 ? append!(found, Pair{Symbol,Type}[name => T for (name, T) in zip(Base.method_argnames(method)[2:end], types)]) :
                length(types) == length(found) && (found .= Pair{Symbol,Type}[name => Union{S,T} for ((name, S), T) in zip(found, types)])
        end
        PARAMETERS[][(f, V)] = world => found
        found
    end
end
const PARAMETERS = Base.Lockable(Dict{Tuple{Any,Type},Pair{UInt,Vector{Pair{Symbol,Type}}}}())

# The inputs of a view of the type `V`, each with the type of its argument. An argument of the type `Workspace` gets the workspace itself. The
# workspace gives every data view the same input.
view_inputs(V::Type{<:AbstractView})::Vector{Pair{Symbol,Type}} = filter(((_, T),) -> T !== Workspace, parameters(output, V))
view_inputs(::Type{<:AbstractDataView})::Vector{Pair{Symbol,Type}} = [:items => ViewInput]
# What an input follows at first: nothing, or every item for an input that can be `nothing`, as that of a `MetadataTable`.
is_optional(T::Type)::Bool = T !== Any && Nothing <: T
unset(T::Type)::Union{Nothing,ViewInput} = is_optional(T) ? nothing : ViewInput(String[])

"""
    PlacedView(view, inputs, selection, range)

Internal. The view `view` as the workspace keeps it: with what each of its `inputs` follows, and with the id of the selection that it shares with another view, or `""` for one of its own.
A data view also has a `range`, the positions of the items that its output holds, which is `nothing` for any other view.
"""
struct PlacedView{V<:AbstractView} <: AbstractView
    view::V
    inputs::Vector{Pair{Symbol,Union{Nothing,ViewInput}}}
    selection::String
    range::Union{Nothing,UnitRange{Int}}
end
PlacedView(view::AbstractView, range=nothing) = PlacedView(view, Pair{Symbol,Union{Nothing,ViewInput}}[name => unset(T) for (name, T) in view_inputs(typeof(view))], "", range)
PlacedView(view::AbstractDataView) = PlacedView(view, 1:20)
DataBrowserAPI.kind(x::PlacedView) = kind(x.view)
DataBrowserAPI.label(x::PlacedView) = Base.invokelatest(DataBrowserAPI.label, x.view)
DataBrowserAPI.client_states(x::PlacedView) = client_states(x.view)

# What the input `name` of `x` follows. An edit of the code can bring an input that the workspace has not added yet.
input(x::PlacedView, name::Symbol)::Union{Nothing,ViewInput} =
    (at = findfirst(given -> first(given) === name, x.inputs)) === nothing ? ViewInput(String[]) : last(x.inputs[at])

# The arguments that `f`, a function such as `output`, takes before the view of `x`.
arguments(f, workspace::Workspace, x::PlacedView)::Vector{Any} = Any[argument(T, workspace, x, name) for (name, T) in parameters(f, typeof(x.view))]
argument(::Type{Workspace}, workspace::Workspace, ::PlacedView, ::Symbol) = workspace
argument(::Type{<:Union{Nothing,ViewInput}}, ::Workspace, x::PlacedView, name::Symbol) = input(x, name)
argument(::Type, workspace::Workspace, x::PlacedView, name::Symbol) = (given = input(x, name); given === nothing ? nothing : workspace[given])

# Whether the output of `x` holds items of the whole workspace, as a tree does.
follows_workspace(x::PlacedView)::Bool = all(isnothing ∘ last, x.inputs) && any(T -> T === Workspace, last.(parameters(output, typeof(x.view))))

"""
    ViewField

Internal. A value of a view with an address of its own, as [`view_fields`](@ref) gives it: its `name`, its `type`, its
`role`, and its `value` in the view as declared. The role is `:input`, `:state`, `:code` for the field `code` of a view whose code can be set, `:selection` or `:label`.
"""
struct ViewField
    name::Symbol
    type::Type
    role::Symbol
    value::Any
end
ViewField(name::Symbol, T::Type, value) = ViewField(name, T, name === :code ? :code : :state, value)
# Whether the value of `field` is in the struct of the view.
is_state(field::ViewField)::Bool = field.role in (:state, :code)

"""
    view_fields(view) -> Vector{ViewField}

Internal. The fields of `view`: for a view of a Julia type, the fields of the type; for a [`ClientView`](@ref), one state of the type `Any` for each
state that its client gave; and for a view in the workspace, also its inputs, its selection and its label.
"""
view_fields(view::AbstractView) = ViewField[ViewField(name, F, getfield(view, name)) for (name, F) in zip(fieldnames(typeof(view)), fieldtypes(typeof(view)))]
view_fields(view::ClientView) = ViewField[ViewField(name, Any, value) for (name, value) in view.states]
view_fields(x::PlacedView) = ViewField[(ViewField(name, ViewInput, :input, given) for (name, given) in x.inputs)...,
    ViewField(:selection, String, :selection, x.selection), ViewField(:label, String, :label, ""),
    (x.range === nothing ? () : (ViewField(:range, UnitRange{Int}, x.range),))..., view_fields(x.view)...]

# `view` with `values` in place of the values of its fields, in the order of `view_fields`.
with_fields(view::AbstractView, values) = typeof(view)(values...)
with_fields(view::ClientView, values) = ClientView(view.type, view.kind, [name => value for ((name, _), value) in zip(view.states, values)], view.file)
function with_fields(x::PlacedView, values)
    n = length(x.inputs)
    states = values[n+3:end]
    return PlacedView(with_fields(x.view, x.range === nothing ? states : states[2:end]), Pair{Symbol,Union{Nothing,ViewInput}}[name => value for ((name, _), value) in zip(x.inputs, values)],
        values[n+1], x.range === nothing ? nothing : first(states))
end

# `view` with `f(field)` in place of the value of each of its states.
with_states(f, view::AbstractView) = with_fields(view, Any[is_state(field) ? f(field) : field.value for field in view_fields(view)])

"""
    ViewAddress(view, part, name=Symbol(""))

Internal. An address of a value of the view with the id `view`. `string` writes it, and
[`view_address`](@ref) reads it back. `part` says which value:

| `part` | `name` | address | the value |
|:---|:---|:---|:---|
| `:view` | none | `views/<view id>` | the view as saved in `databrowser.toml` |
| `:output` | none | `views/<view id>/output` | what `output` gives for the view |
| `:code` | none | `views/<view id>/code` | the code of the project that makes the output (see [`Code.jl`](Code.md)) |
| `:run` | none | `views/<view id>/run` | when that code runs, and whether the output is up to date (see [`Runs.jl`](Runs.md)) |
| `:messages` | none | `views/<view id>/messages` | the messages between the host part and the client part of the view (see [`Messages.jl`](Messages.md)) |
| `:output` | `:selection` | `views/<view id>/output/selection` | the items, or the parts of their data, that are selected in the view |
| `:input` | an input | `views/<view id>/input/<input>` | what the input follows, such as `items` |
| `:state` | a field | `views/<view id>/state/<field>` | a state, such as `sort` |
| `:state` | `:selection` | `views/<view id>/state/selection` | what the user picked in the view |
| `:state` | `:label` | `views/<view id>/state/label` | its label |
"""
struct ViewAddress
    view::String
    part::Symbol
    name::Symbol
end
ViewAddress(view::AbstractString, part::Symbol) = ViewAddress(String(view), part, Symbol(""))
ViewAddress(view::AbstractString, field::ViewField) =
    field.role === :code ? ViewAddress(view, :code) : ViewAddress(String(view), field.role === :input ? :input : :state, field.name)
Base.string(a::ViewAddress) =
    a.part === :view ? "views/$(a.view)" :
    a.part in (:code, :run, :messages) ? "views/$(a.view)/$(a.part)" :
    a.part === :output && a.name === Symbol("") ? "views/$(a.view)/output" :
    "views/$(a.view)/$(a.part)/$(a.name)"
Base.print(io::IO, a::ViewAddress) = print(io, string(a))

# The address of the value of the field `field` of the view `x`, as text.
field_address(x::AbstractString, field::ViewField)::String = string(ViewAddress(x, field))

"""
    view_address(address) -> Union{Nothing,ViewAddress}

Internal. The [`ViewAddress`](@ref) that the text `address` writes, or `nothing` for an address of
another kind, such as `status`. Whether the view and its field exist is not checked.
"""
function view_address(address::AbstractString)::Union{Nothing,ViewAddress}
    words = split(address, '/')
    (length(words) in 2:4 && words[1] == "views" && !isempty(words[2])) || return nothing
    x = String(words[2])
    length(words) == 2 && return ViewAddress(x, :view)
    if length(words) == 3
        words[3] == "output" && return ViewAddress(x, :output)
        words[3] == "code" && return ViewAddress(x, :code)
        words[3] == "run" && return ViewAddress(x, :run)
        words[3] == "messages" && return ViewAddress(x, :messages)
        return nothing
    end
    return words[3] in ("input", "state") || words[3] == "output" && words[4] == "selection" ? ViewAddress(x, Symbol(words[3]), Symbol(words[4])) : nothing
end

"""
    ClientSetting(client, name)

Internal. The address of the setting `name` of the client `client`, `clients/<client name>/<setting>`,
in its parts. `string` writes the address, and [`client_setting`](@ref) reads one. For example,
`ClientSetting("DataBrowserLive", "layout")` is `clients/DataBrowserLive/layout`.
"""
struct ClientSetting
    client::String
    name::String
end
Base.string(x::ClientSetting) = "clients/$(escape_word(x.client))/$(escape_word(x.name))"

"""
    client_setting(address) -> Union{Nothing,ClientSetting}

Internal. The [`ClientSetting`](@ref) that the text `address` writes, or `nothing` for an address of
another kind. A client can write any setting, so every such address exists.
"""
function client_setting(address::AbstractString)::Union{Nothing,ClientSetting}
    words = split(address, '/')
    (length(words) == 3 && words[1] == "clients" && !isempty(words[2]) && !isempty(words[3])) || return nothing
    return ClientSetting(unescape_word(words[2]), unescape_word(words[3]))
end

# The address of the setting of a client that `address` names, in its one form, or `nothing`.
function setting_address(address::AbstractString)::Union{Nothing,String}
    setting = client_setting(address)
    return setting === nothing ? nothing : string(setting)
end

# The view and the field whose value is at `address`, such as "views/<view id>/input/items" or
# "views/<view id>/state/<field>". The caller holds the lock of the views.
function located(views::Views, address::AbstractString)
    found = view_address(address)
    view = found === nothing ? nothing : get(views.views, found.view, nothing)
    selected = found !== nothing && found.part === :output && found.name === :selection
    fields = view === nothing ? ViewField[] : view_fields(view)
    at = findfirst(field -> selected ? field.role === :selection : field_address(found.view, field) == address, fields)
    at === nothing && error("The workspace has no value at the address '$address'")
    return view, fields[at]
end

# The id of the view whose value `part` is at `address`, such as "views/<view id>" for `:view`, or
# "views/<view id>/run" for `:run`, or `nothing`. The caller holds the lock of the views.
function viewed(views::Views, address::AbstractString, part::Symbol)
    found = view_address(address)
    return found !== nothing && found.part === part && found.name === Symbol("") && haskey(views.views, found.view) ? found.view : nothing
end

# Whether only the clients of `view` use its state `name`. The method can be newer than the task that asks.
is_client_state(view::AbstractView, name::Symbol)::Bool = name in Base.invokelatest(client_states, view)

# Give `address` a new revision. The caller holds the lock of the views.
raise!(views::Views, address::AbstractString)::Int = views.revisions[address] = get(views.revisions, address, 0) + 1

# ## An address continues into its value
#
# An address names a value as a path names a file, and it continues into the value: each word after
# the address of a value names a part of it, as `field` finds it: a field of a struct or a named
# tuple, a key of a dictionary, a column of a table, an element of an array by its number. So a
# client reads a piece of a value without the rest, and the whole value and each piece are read in
# the same way:
#
# ```text
#     views/<view id>/output                  (; total, items)       the output of a view
#     views/<view id>/output/total            1204                   a piece of it
#     views/<view id>/state/limits/1,1        [0.0, 0.0, 5.0, 2.0]   a piece of a state
#     items/<item id>                         (; data, metadata)     an item
#     items/<item id>/data/points/x           a column of the data   a piece of its data
#     items/<item id>/metadata/pulse          3                      a value of its metadata
#     items/<item id>/subitems                the subitems of the item, with where each is in its data
# ```
#
# The part of an address that Core keeps a revision for is its *base*: a fixed address such as
# `errors`, the address of a file, the address of a value of a view, such as `views/<view id>/output` or
# `views/<view id>/state/<field>`, or the address of an item, `items/<item id>`. The words that follow the base
# are the *rest*. A word that holds `/` or `%`, such as the id `lab/run 1`, writes them as `%2F` and
# `%25`: `items/lab%2Frun 1/data`. A word may also write any other byte as `%XX`, as the function
# `encodeURIComponent` of JavaScript does.
#
# A read never waits on its way into a value. When it reaches the data of an item that is not loaded,
# it gives `missing` with `working=true`, as a read of the data does (see `loaded`).

# `escape_word` and `unescape_word` of DataBrowserAPI write and read one word of an address.

"""
    split_address(address) -> Tuple{String,Vector{String}}

Internal. The base of `address`, the address whose revision Core keeps, and the rest, the names that
lead from the value at the base into it, each in its plain form, such as
`split_address("items/lab%2Frun 1/data/x")`, which gives `("items/lab%2Frun 1", ["data", "x"])`. An
address that Core does not know is its own base, and has no rest.
"""
function split_address(address::AbstractString)::Tuple{String,Vector{String}}
    found = one_form(address)
    (found in FIXED_ADDRESSES || startswith(found, "files/")) && return (found, String[])
    words = split(found, '/')
    length(words) >= 2 && words[1] == "items" && !isempty(words[2]) &&
        return ("items/" * escape_word(unescape_word(words[2])), String[unescape_word(word) for word in words[3:end]])
    (length(words) >= 3 && words[1] == "views") || return (found, String[])
    ## What is selected in a view is a part of its output with a revision of its own.
    ## TODO: an output with a piece of that name, such as a data view of an item with the id "selection", hides the piece.
    n = words[3] in ("input", "state") || length(words) > 3 && words[3] == "output" && words[4] == "selection" ? 4 : 3
    length(words) >= n || return (found, String[])
    return (join(words[1:n], '/'), String[unescape_word(word) for word in words[n+1:end]])
end

# The id of the item whose address is `base`, such as "lab/run 1" for "items/lab%2Frun 1".
item_id(base::AbstractString)::String = unescape_word(chopprefix(base, "items/"))
"""
    item_address(id) -> String

The address of the item with the id `id`, such as `"items/lab%2Frun 1"` for the id `"lab/run 1"`. The
address continues into the item: `item_address(id) * "/data"` is the address of its data.
"""
item_address(x::AbstractString)::String = "items/" * escape_word(x)
is_item_address(base::AbstractString)::Bool = startswith(base, "items/") && base != "items/"

"""
    ViewHandle

A view of a workspace, as `workspace.views["<view id>"]` gives it. `id(view)` is its id, and [`output`](@ref) and [`selection`](@ref)
give what it shows and what is selected in it. The REPL shows the addresses of its values, to read or assign with `workspace[address]`:

```julia-repl
julia> workspace.views["plot"]
MakieView "plot" · I–V
  output  views/plot/output
  input   views/plot/input/items  views/tree/output/selection
  state   views/plot/state/plot   "iv"
```
"""
struct ViewHandle
    workspace::Workspace
    id::String
end
id(view::ViewHandle) = view.id

# The name of the type of a view, as a script writes it.
type_name(view::AbstractView) = string(nameof(typeof(view)))
type_name(view::ClientView) = view.type
type_name(x::PlacedView) = type_name(x.view)

function Base.show(io::IO, handle::ViewHandle)
    view = @lock handle.workspace.view_table.lock get(handle.workspace.view_table.views, handle.id, nothing)
    print(io, "ViewHandle(", repr(handle.id), ", ", view === nothing ? "removed" : type_name(view), ")")
end

# A view shows its label and every address that `workspace[address]` and `subscribe` take for it, with
# what each input follows and the value of each state.
function Base.show(io::IO, ::MIME"text/plain", handle::ViewHandle)
    views, x = handle.workspace.view_table, handle.id
    found = @lock views.lock haskey(views.views, x) ? (current_view(views, x), label_from(views, x)) : nothing
    found === nothing && return show(io, handle)
    view, from = found
    print(io, type_name(view), " ", repr(x), " · ", view_label(from, x))
    values = @lock views.lock Dict(address => source for (address, source) in views.follows)
    shown(field, address) = haskey(values, address) ? "follows " * values[address] : field.role === :input ? field.value === nothing ? "every item" : described(io, field.value) :
        field.role === :selection ? isempty(field.value) ? "" : "follows " * state_address(field.value) : field.role === :label ? repr(view_label(from, x)) : described(io, field.value)
    rows = [(field.role in (:input, :code) ? field.role : :state, field_address(x, field), shown(field, field_address(x, field))) for field in view_fields(view)]
    pushfirst!(rows, (:output, string(ViewAddress(x, :output)), ""), (:output, own_selection(x), ""))
    Run in message_types(view) && insert!(rows, 3, (:run, string(ViewAddress(x, :run)), join(@lock(views.lock, run_status(views, x)), ", ")))
    width = maximum(row -> textwidth(row[2]), rows)
    for (role, address, value) in rows
        print(io, "\n  ", rpad(role, 8), isempty(value) ? address : rpad(address, width + 2) * value)
    end
end

# What an input follows, or the value of a state, in one short text.
described(io::IO, input::ViewInput) = isempty(input.addresses) ? "no items" : length(input.addresses) == 1 ? only(input.addresses) :
    "$(length(input.addresses)) addresses"
function described(io::IO, value)
    text = sprint(show, value; context=IOContext(io, :limit => true, :compact => true))
    return textwidth(text) <= 60 ? text : first(text, 59) * "…"
end

# The views of a workspace show as a list: the id, the type and the label of each, what its inputs
# follow, and the selection that it shares with another view.
Base.show(io::IO, views::Views) = print(io, "Views(", length(@lock views.lock copy(views.order)), ")")
function Base.show(io::IO, ::MIME"text/plain", views::Views)
    found = @lock views.lock [(x, views.views[x], label_from(views, x)) for x in views.order]
    print(io, length(found), " view", length(found) == 1 ? "" : "s", isempty(found) ? "" : ":")
    links(x, view) = join([["follows " * described(io, field.value) for field in view_fields(view) if field.value isa ViewInput && !isempty(field.value.addresses)];
        isempty(view.selection) ? String[] : ["shares " * view.selection]], ", ")
    rows = [(repr(x), type_name(view), view_label(from, x), links(x, view)) for (x, view, from) in found]
    widths = [maximum(row -> textwidth(row[column]), rows; init=0) for column in 1:3]
    for row in rows
        print(io, "\n  ", rstrip(join((rpad(row[column], widths[column] + 2) for column in 1:3)) * row[4]))
    end
end

# ## Adding and removing views
#
# `workspace.views["<view id>"] = view` adds a view, or replaces the one with this id. The id cannot hold a `/`. The view then shows
# what `view` says: each state has the value of its field, nothing is selected, and its inputs follow nothing until something assigns them an address. So a view that a
# script assigns at each start is as the script says, and a script that keeps what the user changed assigns only when the workspace does not have the
# view yet (see [`haskey`](@ref)).
#
# The workspace holds the view from then on, whether or not a client shows it, and also after it closes and opens again. A view has a
# *label*, the name that a client shows for it, such as in the title of its window: the text assigned to `views/<view id>/state/label`, or
# else what `DataBrowserAPI.label` gives for the view, which can follow its states.
#
# A view as saved in `databrowser.toml`, a dictionary, brings the values of its states, its label and its selection along. Another view
# of the workspace gives a copy, with the same inputs, present states, label and selection:
#
# ```julia
# workspace.views["<id of the copy>"] = workspace.views["<view id>"]
# ```

change!(workspace::Workspace, ::Contents{:views}, id::AbstractString, view::AbstractView)::Nothing = add_view!(workspace, String(id), PlacedView(view), ViewValues())
change!(workspace::Workspace, ::Contents{:views}, id::AbstractString, view::PlacedView)::Nothing = add_view!(workspace, String(id), view, ViewValues())
function change!(workspace::Workspace, ::Contents{:views}, id::AbstractString, view::ViewHandle)::Nothing
    views, from = view.workspace.view_table, view.id
    copied, values = @lock views.lock begin
        ## The states are copies, as a later write can change the same vector.
        copied = with_states(field -> copy_state(views.values[field_address(from, field)]), views.views[from])
        kept = ViewValues()
        for field in view_fields(copied)
            address = field_address(from, field)
            haskey(views.follows, address) && (kept[field.name] = Address(views.follows[address]))
        end
        haskey(views.values, "views/$from/state/label") && get!(kept, :label, views.values["views/$from/state/label"])
        haskey(views.values, "views/$from/run") && (kept[:run] = views.values["views/$from/run"])
        isempty(copied.selection) && (kept[:selection] = picked_value(view.workspace, from))
        copied, kept
    end
    return add_view!(workspace, String(id), copied, values)
end
function change!(workspace::Workspace, ::Contents{:views}, id::AbstractString, saved::AbstractDict)::Nothing
    found = @lock workspace.view_table.lock restored(workspace.view_table, saved, "the view '$id'")
    found === nothing && error("The workspace has no view type $(repr(get(get(saved, "view", Dict()), "type", nothing)))")
    return add_view!(workspace, String(id), found...)
end

# Values of a view beside those of its struct, by the names of its fields and `:run`. A state that follows another value has an `Address`.
const ViewValues = Dict{Symbol,Any}

# Add `view` under `id`, with `values` in place of what the view declares.
function add_view!(workspace::Workspace, id::String, view::PlacedView, values::ViewValues)::Nothing
    views = workspace.view_table
    (isempty(id) || occursin('/', id)) && error("The id of a view cannot be empty or hold a '/': '$id'")
    for name in (:selection, :label)
        count(field -> field.name === name, view_fields(view)) == 1 || throw(ArgumentError("A $(type_name(view)) has a field '$name', which every view has already"))
    end
    @lock views.lock begin
        ## The view that had the id, with its runs, leaves whole.
        place_view!(workspace, id, view)
        end_runs!(views, id)
        filter!(kept -> kept.first != id, views.lost)
        remove_values!(views, id, view)
        set_values!(views, id, view, values)
        foreach(field -> field.role === :input || raise!(views, field_address(id, field)), view_fields(view))
    end
    foreach(file -> follow_file(workspace, file), followed_files(view))
    ## A selection that the view shares stays as it is.
    isempty(view.selection) && pick!(workspace, id, get(values, :selection, String[]))
    onbookkeeper(() -> release_selections!(workspace), workspace)
    haskey(values, :run) && write_mode!(workspace, id, values[:run])
    notify(views.event)
    notify(views.changed)
    return nothing
end
# Give `view`, the view `x`, the values `values`. A state that follows an address has the value that was saved, or its declared one, until `tell!` finds the new one, and
# what the user picked goes to `pick!`, or while the workspace opens, to `restore_outputs!`. The caller holds the lock of the views.
function set_values!(views::Views, x::String, view::PlacedView, values::ViewValues)::Nothing
    haskey(values, :selection) && (views.values["views/$x/state/selection"] = values[:selection])
    for field in view_fields(view)
        field.role in (:state, :code, :label) || continue
        address, value = field_address(x, field), get(values, field.name, field.value)
        if is_followed(field, value)
            views.follows[address] = one_form(value.text)
            value = get(values, Symbol(field.name, " before"), field.value)
        end
        field.role === :label && isempty(value) || (views.values[address] = value)
    end
    return nothing
end
# Remove the values of the view `id`, which has the fields of `view`. The revisions stay, so that a view added later under the same id counts on from
# them. The caller holds the lock of the views.
function remove_values!(views::Views, id::String, view::PlacedView)::Nothing
    for address in ("views/$id/run", (field_address(id, field) for field in view_fields(view))...)
        delete!(views.values, address)
        delete!(views.follows, address)
    end
    delete!(views.picked_at, id)
    return nothing
end

# Put `view` under `id`, or refuse it. The values of its states stay as they are. The caller holds the lock of the views.
function place_view!(workspace::Workspace, id::String, view::PlacedView)::Nothing
    views = workspace.view_table
    foreach(field -> field.value isa ViewInput && check_input(views, field.value), view_fields(view))
    refuse_cycle(views, id, view)
    before = get(views.views, id, nothing)
    before === nothing && push!(views.order, id)
    before isa PlacedView{CodeView} && view isa PlacedView{CodeView} && input(before, :code) != input(view, :code) && leave_code!(views, id)
    views.views[id] = view
    foreach(field -> field.role === :input && raise!(views, field_address(id, field)), view_fields(view))
    raise!(views, string(ViewAddress(id, :view)))
    raise_output!(workspace, id)
    raise!(views, "views")
    views.unsaved = true
    return nothing
end

# Whether the id `id` belongs to a view, also to one that could not open, or that left a selection which other views still use.
is_taken(workspace::Workspace, id::AbstractString)::Bool = @lock workspace.view_table.lock (views = workspace.view_table; haskey(views.views, id) || any(kept -> kept.first == id, views.lost) ||
    any(found -> found !== nothing && found.view == id, map(view_address, collect(used_selections(views)))))

# Remove the view `id` with its values, also from `databrowser.toml`. A saved view that could not open, because its type is not defined, has
# only its entry in that file.
function Base.delete!(views_of::Contents{:views}, id::AbstractString)
    workspace = views_of.workspace
    views = workspace.view_table
    @lock views.lock begin
        lost = findfirst(kept -> kept.first == id, views.lost)
        view = get(views.views, id, nothing)
        lost === nothing && view === nothing && error("The workspace has no view with the id '$id'")
        views.unsaved = true
        if view === nothing
            deleteat!(views.lost, lost)
        else
            foreach(table -> delete!(table, id), (views.views, views.code_files, views.made, views.thrown))
            filter!(!=(id), views.order)
            end_runs!(views, id)
            remove_values!(views, id, view)
            raise!(views, "views")
        end
    end
    @lock workspace.orders delete!(workspace.orders[].views, id)
    post!(() -> release_selections!(workspace), workspace)
    notify(views.event)
    notify(views.changed)
    return views_of
end

"""
    describe_view!(workspace, type, kind, states; file="") -> Nothing

Add the view type that a client describes, such as a mod of DataBrowserLive: its name `type`, the
kind of its views, the name and starting value of each state, and the path of the `file` that draws
the views, whose code a [`CodeView`](@ref) can show, as in
`describe_view!(workspace, "Typst", :Typst, [:file => ""])`. From then on its views are
[`ClientView`](@ref)s, which the workspace keeps, shares between windows and saves as it does the
views of a Julia type: `viewtypes` lists the type, and the request `view.add` adds a view of it.

A description of a type that the workspace has already replaces it. Each view of the type then
takes the new states, and keeps the value of each state that something wrote. A view that
is saved in `databrowser.toml` comes back when the description of its type arrives.
"""
function describe_view!(workspace::Workspace, type::AbstractString, kind::Symbol, states::AbstractVector{<:Pair{Symbol}}; file::AbstractString="")::Nothing
    views, described = workspace.view_table, ClientView(String(type), kind, Pair{Symbol,Any}[states...], String(file))
    existing, kept = @lock views.lock begin
        views.described[described.type] = described
        views.descriptions += 1
        views.revisions["viewtypes"] = viewtypes_revision(views)
        [x => stored(workspace, x) for (x, view) in views.views if view.view isa ClientView && view.view.type == described.type],
        [x => entry for (x, entry) in views.lost if get(get(entry, "view", Dict()), "described", nothing) == described.type]
    end
    foreach(((x, entry),) -> workspace.views[x] = entry, [existing; kept])
    notify(views.event)
    return nothing
end

"""
    items(workspace, input::ViewInput) -> Vector{String}

The ids of the items at the addresses of `input`, each once: the members of each selection, and each other
item, also while the workspace does not have it yet. An input that follows another value, such as the output of a view, gives no
items: `workspace[input]` gives its value.
"""
function items(workspace::Workspace, input::ViewInput)::Vector{String}
    found = @lock workspace.view_table.lock [followed_item(workspace.view_table, address) for address in input.addresses]
    ids = [item_ids(workspace, x) for x in found if x !== nothing]
    ## One selection gives its own vector, since it can have a million members.
    return length(ids) == 1 ? only(ids) : unique!(reduce(vcat, ids; init=String[]))
end

# The ids that the item `x` stands for: the members of a selection, or `x` itself. The id of the selection of a view that
# left, and that no other view uses, stands for none.
function item_ids(workspace::Workspace, x::String)::Vector{String}
    found = selection(workspace, x)
    return found !== nothing ? found.members : view_address(x) === nothing ? [x] : NO_IDS
end

# The id of the item at `address`: of an item, such as "items/<item id>", or of the selection of a view. It is `nothing` for
# another value. Views can share one selection, so the ids at the addresses of two selections can be
# the same. The selection of a view that left stays while another view uses it, under its address. The caller
# holds the lock of the views.
function followed_item(views::Views, address::AbstractString)::Union{Nothing,String}
    base, rest = split_address(address)
    isempty(rest) || return nothing
    is_item_address(base) && return item_id(base)
    found = selection_id(views, base)
    found === nothing || return found
    at = view_address(base)
    return at !== nothing && at.part === :output && at.name !== Symbol("") && !haskey(views.views, at.view) ? base : nothing
end

# The address of the value that `input` follows, such as the output of a view, or `nothing` for an input of items.
# The caller holds the lock of the views.
followed_value(views::Views, input::ViewInput)::Union{Nothing,String} =
    length(input.addresses) == 1 && followed_item(views, only(input.addresses)) === nothing ? only(input.addresses) : nothing
followed_value(workspace::Workspace, input::ViewInput) = @lock workspace.view_table.lock followed_value(workspace.view_table, input)
followed_value(::Workspace, ::Nothing) = nothing

"""
    getindex(workspace, input::ViewInput)

The value of `input`, as the `output` of a view gets it: the items that it gives, as
`workspace.items[ids]` gives them, or the value that it follows, such as the output of another view. A
view that follows the output of another view so runs the code of that view first, and waits for its
result:

```julia
DataBrowserAPI.output(items, view::<type of the view>) = length(items)    # the number of items
```
"""
function Base.getindex(workspace::Workspace, input::ViewInput)
    address = followed_value(workspace, input)
    address === nothing || return workspace[address]
    return workspace.items[filter(x -> haskey(workspace.items, x), items(workspace, input))]
end
"""
    revision(workspace, address) -> Int

The revision of the value at `address`: a number that increases each time the value changes.

- `views` counts the views added and removed, and the labels written.
- `viewtypes` and `commands` count the methods defined in the Julia process.
- `config`, a setting of a client, an output, a state or a label counts its writes. An output that holds a selection
  counts the changes of the selection, whichever view or script makes them.
- `status`, `types`, `errors`, `inbox`, `failed` and `grouptypes` count the changes
  of the workspace: a read, a `process` or a batch of source items.
- `timeline` counts its windows, one each second.
- An input counts its changes: other ids, as after a new selection in the view that it
  follows, and a new result, label, tags, metadata or readiness of one of its items. An
  input that follows another value, such as the output of a view, counts the revisions of that
  value. The task [`tell!`](@ref) counts them, shortly after each change.
- An item, at `items/<item id>`, counts the changes of the item, also of its subitems, while a function subscribes to it, and
  each time its data, which a read asked for, is loaded.
- An address that continues into a value has the revision of its base, the address of that value
  (see [`split_address`](@ref)).
"""
function revision(workspace::Workspace, address::AbstractString)::Int
    views, (base, _) = workspace.view_table, split_address(address)
    ## An address without a value throws here.
    is_item_address(base) && !haskey(workspace.items, item_id(base)) && error("The workspace has no item with the id '$(item_id(base))'")
    @lock views.lock begin
        is_item_address(base) || base in FIXED_ADDRESSES || client_setting(base) !== nothing ||
            file_address(base) !== nothing || folder_address(base) !== nothing || viewed(views, base, :output) !== nothing || viewed(views, base, :code) !== nothing || viewed(views, base, :run) !== nothing || viewed(views, base, :view) !== nothing || located(views, base)
        return get(views.revisions, base, 0)
    end
end

"""
    subscribe(f, workspace, address) -> Subscription

Call `f(revision)` with the revision of the value at `address`: once at the start, and again each
time the value has a new revision. `close` on the returned subscription ends the calls.

`f` gets the latest revision only. While a call of `f` runs, the workspace calls it no second time:
when the call returns, and the value changed in the meantime, one call follows with the latest
revision, however many times the value changed. `f` reads the value with [`read`](@ref read(::Workspace, ::AbstractString)).

The workspace calls `f` on the interactive thread of Julia, where the clients are answered, so
that the call does not wait for the computations of the workspace. `f` should therefore return
quickly: for work that takes long, such as drawing a figure, start a task with `Threads.@spawn`.

```julia
subscription = subscribe(workspace, "views/<view id>/output") do revision
    (; output) = read(workspace, "views/<view id>/output"; range=1:30)
    # draw output.cells
end
close(subscription)
```

At the address `views/<view id>/messages`, `f` gets each message that the view sends to its window, in order (see [`send`](@ref)), and an assignment to that address of the subscription, `subscription["views/<view id>/messages"] = message`, sends the view a message from that window.

A client that draws a view follows its output and its states, each at its own address. A zoom of a plot
changes the state `limits` alone, because it is one of the [`client_states`](@ref DataBrowserAPI.client_states) of the view:

```julia
subscribe(draw_again, workspace, "views/<view id>/output")
subscribe(set_limits, workspace, "views/<view id>/state/limits")
```

An address that continues into a value, such as `views/<view id>/output/<item id>`, has the revision of
the address of that value, but `f` is called only when the piece itself changed. At each new revision, the
workspace reaches the piece as a read does, which computes the output of a view and loads the data of
an item when needed, and compares it with the piece before. A piece that holds the data of an item
counts as changed when the item, or the data view that shows it, changed, and any other piece when it
is no longer `isequal` to the piece before.
"""
function subscribe(f, workspace::Workspace, address::AbstractString)::Union{Subscription,ViewWindow}
    views, address = workspace.view_table, one_form(address)
    shown = @lock views.lock viewed(views, address, :messages)
    shown === nothing || return ViewWindow(f, workspace, shown, nothing, false)
    ## An address without a value throws here.
    revision(workspace, address)
    base, rest = split_address(address)
    stamp_of = isempty(rest) ? nothing : () -> piece_stamp(workspace, address)
    subscription = Subscription(f, address, base, stamp_of, NOT_STAMPED, -1, false, false, views.event)
    @lock views.lock push!(get!(() -> Subscription[], views.subscriptions, address), subscription)
    (file_address(address) === nothing && folder_address(address) === nothing) || follow_file(workspace, address)
    notify(views.event)
    return subscription
end

# What a subscription holds before its first call.
struct NotStamped end
const NOT_STAMPED = NotStamped()

"""
    piece_stamp(workspace, address)

Internal. What the value at `address`, an address that continues into a value, follows from: for a
piece that holds the data of an item, the items that the read reached, with their revisions and the
data views that show them; for any other piece, the value itself; and `:working` while the data
loads. Two equal stamps give the same piece.
"""
function piece_stamp(workspace::Workspace, address::AbstractString)
    walk = Walk(workspace, first(split_address(address)))
    found = walked(walk, workspace, address_words(address))
    found === nothing && return :working
    return isempty(walk.pinned) ? something(found) : copy(walk.pinned)
end

Base.close(subscription::Subscription)::Nothing = (@atomic subscription.closed = true; notify(subscription.event); nothing)

"""
    request(target, address, name, arguments)

Ask `target` to do what `name` says with the value at `address`, with the dictionary `arguments`,
and return the result. A package that adds its own addresses to the runtime interface adds a
method for its type, as it does for [`subscribe`](@ref) and `read`.
"""
function request end

# What `tell!` keeps from one pass to the next, which its task alone uses: for each input, the value
# that its ids were read from (see `origin`) and the ids as a set; the tags that it read last; and
# the inputs that changed while a computation that takes them ran.
mutable struct Told
    const followed::Dict{ViewInput,@NamedTuple{from::Vector{Any}, ids::Set{String}}}
    ## What the code of each view was found from, by the id of the view: see `raise_code!`.
    const codes::Dict{String,Tuple{Int,UInt,Int,UInt}}
    ## The address that each state follows, with the revision of the value there: see `follow_values!`.
    const states::Dict{String,Tuple{String,Int}}
    tagged::Any
end
Told() = Told(Dict{ViewInput,@NamedTuple{from::Vector{Any}, ids::Set{String}}}(), Dict{String,Tuple{Int,UInt,Int}}(), Dict{String,Tuple{String,Int}}(), nothing)

# What `input` holds at each of its addresses: another value there means other ids, or another value of the
# input. For a selection, its members, which stay the same vector while they are the same; for another
# item, its id, whether or not the workspace has the item yet; for another value, the revision of its base.
# The caller holds the lock of the views.
origin(views::Views, workspace::Workspace, input::ViewInput) = Any[origin(views, workspace, address) for address in input.addresses]
function origin(views::Views, workspace::Workspace, address::String)
    x = followed_item(views, address)
    x === nothing && return get(views.revisions, first(split_address(address)), 0)
    found = selection(workspace, x)
    return found === nothing ? x : found.members
end

# The ids of an input, from the values that `origin` gave.
function origin_ids(from::Vector{Any})::Set{String}
    ids = Set{String}()
    foreach(x -> x isa String ? push!(ids, x) : x isa Vector{String} && union!(ids, x), from)
    return ids
end

"""
    tell!(views, workspace)

Internal. The task that gives the inputs of the views their revisions and calls the functions
given to [`subscribe`](@ref), until the workspace stops. The workspace starts this task when it
opens. The task sleeps until `views.event` wakes it, and then

1. takes the items that changed since it last woke: the items that `publish!` gave it, which were
   added or removed, or got a new result, label, groups, metadata or readiness; the items
   whose tags changed; and the items whose subitems changed, which gives only their own addresses a new revision (see
   [The subitems of an item](#The-subitems-of-an-item));
2. gives a new revision to each input that holds one of these items, and to each input whose value
   changed: other members of the selection that it follows, or a new revision of the value that it
   follows, such as the output of another view; and to the output of each view with such an input. A state that follows a value gets the new one, and
   what the user picked in a view stands for the items that belong to it now (see [`selected`](@ref DataBrowserAPI.selected));
3. reads the revision of each subscribed address, and calls each function that did not get that
   revision yet, unless a call of the function still runs. Each call runs in its own task, which
   wakes this task when it ends, so that a slow function delays no other and gets the latest
   revision next. The task and the calls run on the interactive thread, so that a subscriber is
   called while the workers run jobs on the default threads.

The task keeps the ids of each input as a set, so one pass takes the time of the number of items
that changed and of the number of addresses, for each input, and of the number of subscriptions, whatever
the number of items in the workspace. An input that gets other ids also takes the time of their number, once.

When an output that an input follows gets a new revision, the task runs another pass at once, so
that a change goes down a chain of views, one view each pass.

TODO(scale): a change of the tags takes the time of the number of items that have a tag.
"""
function tell!(views::Views, workspace::Workspace)::Nothing
    told = Told()
    while true
        taken = wait(views.event)
        (@atomic views.closed) && return nothing
        version, changed, parts = changed_items!(told, workspace)
        inputs = declared_inputs(views, workspace)
        moved = moved_inputs!(told, workspace, inputs, changed)
        @lock views.lock begin
            ## The next pass gives the inputs that follow a raised value their new revisions.
            outputs, codes = raise_revisions!(views, workspace, inputs, moved, changed, parts), raise_code!(views, told, inputs)
            (outputs || codes) && notify(views.event)
            follow_values!(told, views, workspace)
            pick_again!(views, workspace)
            closed = call_subscribers!(views)
            unshow!(views, workspace, version, told, inputs, moved, closed)
        end
        ## A pass of the bookkeeper sees that this one ended, for `wait_workspace_idle!`.
        handled!(views.event, taken)
        wake_bookkeeper!(workspace)
    end
end

# Tell the subscribers of `status` that the workspace failed to open, until it closes. The other
# addresses have no value then.
function tell_status!(views::Views, workspace::Workspace)::Nothing
    while !(@atomic views.closed)
        @lock views.lock begin
            views.revisions["status"] = generation(workspace)
            call_subscribers!(views)
        end
        wait(views.event)
    end
    return nothing
end

# The items that changed since the last pass, with a version of the table `items` that shows the
# changes: the items that `publish!` gave, and those whose tags changed.
function changed_items!(told::Told, workspace::Workspace)
    table = workspace.item_table
    version, idkeys, parts = @lock table.lock begin
        idkeys, table.untold = table.untold, Set{IdKey}()
        parts, table.untold_parts = table.untold_parts, Set{IdKey}()
        (@atomic table.version), idkeys, parts
    end
    shared = @atomic workspace.shared
    changed = String[version.columns.id[n] for n in idkeys]
    if told.tagged !== nothing && shared.tags !== told.tagged
        before, after, defined = told.tagged.assignments, shared.tags.assignments, isequal(told.tagged.catalog, shared.tags.catalog)
        append!(changed, x for x in union(keys(before), keys(after))
            if !(defined && isequal(get(before, x, nothing), get(after, x, nothing))))
    end
    told.tagged = shared.tags
    return version, changed, String[version.columns.id[n] for n in parts]
end

# The inputs of the views: `declared`, each input with its address and its origin; and `every`, the
# origin of each input.
function declared_inputs(views::Views, workspace::Workspace)
    declared = @lock views.lock [(field_address(x, field), field.value, origin(views, workspace, field.value))
        for (x, view) in views.views for field in view_fields(view) if field.value isa ViewInput]
    every = Dict{ViewInput,Vector{Any}}(input => from for (_, input, from) in declared)
    return (; declared, every)
end

# The inputs that hold other ids than at the last pass, or one of the items `changed`.
function moved_inputs!(told::Told, workspace::Workspace, inputs, changed::Vector{String})::Set{ViewInput}
    moved, followed = Set{ViewInput}(), told.followed
    for (input, from) in inputs.every
        before = get(followed, input, nothing)
        if before === nothing || !all(splat(===), zip(before.from, from))
            followed[input] = (; from, ids=origin_ids(from))
            before === nothing || push!(moved, input)
        elseif any(in(before.ids), changed)
            push!(moved, input)
        end
    end
    filter!(found -> haskey(inputs.every, found.first), followed)
    return moved
end

# The end of a task counted in `views.tasks`. The pass of `tell!` that it wakes then wakes the
# bookkeeper, which sees the lower count.
done_task!(views::Views) = (@atomic views.tasks -= 1; notify(views.event); nothing)

# The revision of the address `viewtypes`. A view type that a package or a script defines adds a
# method of `kind`, and a description of a client's view type adds to `views.descriptions`.
viewtypes_revision(views::Views)::Int = Int(Base.get_world_counter()) + views.descriptions

# Give a new revision to each input that moved, to the output of each view that follows it, and to
# the addresses that follow the whole workspace. Return whether a value that an input follows got a
# new revision, so that the next pass gives that input its own. The caller holds the lock of the views.
function raise_revisions!(views::Views, workspace::Workspace, inputs, moved::Set{ViewInput}, changed::Vector{String}, parts::Vector{String})::Bool
    for address in ("status", "types", "errors", "inbox", "failed", "tags", "metadata", "grouptypes")
        views.revisions[address] = generation(workspace)
    end
    views.revisions["viewtypes"] = viewtypes_revision(views)
    ## A command that a project adds or edits comes with a new method too.
    views.revisions["commands"] = Int(Base.get_world_counter())
    for (address, input, _) in inputs.declared
        input in moved && raise!(views, address)
    end
    ## The output of a view follows its inputs, or every item when the view has none.
    raised = Set{String}()
    for (x, view) in views.views
        given = [field.value for field in view_fields(view) if field.value isa ViewInput]
        (isempty(given) ? !isempty(changed) && follows_workspace(view) : any(in(moved), given)) || continue
        raise_output!(workspace, x; needs_run=isempty(given)) && push!(raised, string(ViewAddress(x, :output)))
    end
    ## An item that a function subscribes to, or that an input follows a piece of, follows its changes.
    values_followed = Set{String}(first(split_address(address)) for address in Iterators.flatten(((followed_value(views, input) for (_, input, _) in inputs.declared), values(views.follows))) if address !== nothing)
    if !isempty(changed) || !isempty(parts)
        followed = union(Set{String}(first(list).base for list in values(views.subscriptions) if is_item_address(first(list).base)),
            filter(is_item_address, values_followed))
        changed_ids = union!(Set{String}(changed), parts)
        for base in followed
            item_id(base) in changed_ids && (raise!(views, base); push!(raised, base))
        end
    end
    return any(in(values_followed), raised)
end

# Call each subscriber that did not get the latest revision of the base of its address, unless a
# call of it still runs, and forget the closed subscriptions. A subscriber of a piece of a value is
# called only when its stamp changed (see `piece_stamp`). Return the bases that no function
# subscribes to anymore. The caller holds the lock of the views.
function call_subscribers!(views::Views)::Set{String}
    closed, live = Set{String}(), Set{String}()
    for (address, subscriptions) in views.subscriptions
        base = first(subscriptions).base
        filter!(subscription -> !(@atomic subscription.closed), subscriptions)
        isempty(subscriptions) && (push!(closed, base); continue)
        push!(live, base)
        latest = get(views.revisions, base, 0)
        for subscription in subscriptions
            (subscription.running || subscription.sent >= latest) && continue
            subscription.sent, subscription.running = latest, true
            @atomic views.tasks += 1
            Threads.@spawn :interactive Base.disable_sigint(() -> try
                (@atomic subscription.closed) && return
                if subscription.stamp_of !== nothing
                    stamp = try
                        Base.invokelatest(subscription.stamp_of)
                    catch error
                        ## `f` reads the error itself.
                        error
                    end
                    isequal(stamp, subscription.stamp) && return
                    subscription.stamp = stamp
                end
                ## The latest world, so that `f` can be a function defined after the
                ## workspace opened.
                Base.invokelatest(subscription.f, latest)
            catch error
                @error "A subscriber of '$address' failed" exception = (error, catch_backtrace())
            finally
                @lock views.lock subscription.running = false
                done_task!(views)
            end)
        end
    end
    filter!(found -> !isempty(found.second), views.subscriptions)
    return setdiff!(closed, live)
end

# An input, or the output of a view with an input, shows the data of an item until the last window
# of its view closes, the view leaves, or the input holds the item no more. The address of an item
# shows its data while a function subscribes to it. The caller holds the lock of the views.
function unshow!(views::Views, workspace::Workspace, version::Version, told::Told, inputs, moved::Set{ViewInput}, closed::Set{String})::Nothing
    by_address = Dict{String,ViewInput}(address => input for (address, input, _) in inputs.declared)
    for (x, view) in views.views, field in view_fields(view)
        field.value isa ViewInput && (by_address[string(ViewAddress(x, :output))] = field.value)
    end
    live = Set{String}(first(list).base for list in values(views.subscriptions))
    for (address, shown) in collect(views.shown)
        showing(address) || continue
        input = address in closed ? nothing : get(by_address, address, nothing)
        ## The address of an item keeps showing it while a function subscribes to it, or, after a
        ## read alone, while the item is loaded.
        is_item_address(address) && (address in live || any(kept -> kept.key in shown, views.loaded)) && continue
        input === nothing || input in moved || continue
        shows!(workspace, address, input === nothing ? Set{IdKey}() : filter(n -> version.columns.id[n] in told.followed[input].ids, shown))
    end
    ## A read that nothing follows, as in a script, still has to take the item that it asked for.
    filter!(kept -> followed(views, kept) ||
        !kept.taken[] && any(((address, shown),) -> showing(address) && kept.key in shown, views.shown), views.loaded)
    return nothing
end
# Whether a function subscribes to the data of the loaded item `kept`: at the address of the item, at what a view shows of it, such as
# `views/<view id>/output/<item id>`, or at the whole output of a view that shows it.
followed(views::Views, kept)::Bool = any(values(views.subscriptions)) do list
    (; address, base) = first(list)
    kept.key in get(Set{IdKey}, views.shown, base) || return false
    _, rest = split_address(address)
    return is_item_address(base) || isempty(rest) || first(rest) == kept.id
end
# Whether `address` shows the data of items: an address of a view or of an item.
showing(address::AbstractString)::Bool = view_address(address) !== nothing || is_item_address(address)

# ## The data of an item
#
# The address `items/<item id>` holds the item with that id, with its data, which is what `data(item)`
# returns and can be of any type, and its metadata. The address continues into them:
#
# ```text
#     read(workspace, "items/<item id>")                          the item: data, metadata
#     read(workspace, "items/<item id>/data"; ranges=[1:30])      the first 30 rows of its data, a matrix
#     read(workspace, "items/<item id>/metadata/pulse")           a value of its metadata
#     read(workspace, "views/<view id>/input/items")              the items of an input, with their metadata
#     read(workspace, "views/<view id>/output/<item id>")         what a data view shows of the item
# ```
#
# The workspace keeps the data that a read loaded while a client follows it: while the output of a
# data view, such as a [`TableView`](@ref), holds the item, or while a function
# subscribes to the address of the item. If nothing follows the item, the data stays until a read
# took it. The address that the read named gets a new revision when the data is there.
#
# The item is the latest version of the value with that id: the result of the project's `read`, or of the last
# `process` method that gave a value with its id. A read does not wait for it:
#
# ```text
#     read ── the item is not computed ──▶ asks for it ahead of background work ──▶ working=true
#          ── the item is not loaded ────▶ a task reads it from its store ────────▶ working=true
#          ── the item is loaded ────────▶ the part asked for
#
#     a new result, or the end of the task ──▶ a new revision of the address ──▶ the subscriber reads again
# ```

"""
    Failure(message)

What an item that failed has in place of its data: the message of the error of the computation
that gives its latest version, as its `process`. [`read`](@ref read(::Workspace, ::AbstractString)) gives it as a
reply of the kind `:failure`.
"""
struct Failure
    message::String
end
kindof(::Failure) = :failure
part(failure::Failure, ::Val{:failure}; _...) = (; kind=:failure, message=failure.message)
# An address that continues into the data of a failed item leads to its failure.
field(failure::Failure, ::AbstractString) = failure

"""
    loaded(workspace, address, id) -> Union{Nothing,Some}

Internal. The latest version of the item `id`, with the revision of the item that it is, as
`Some((item, revision))`, for a read of its data at `address`, or `nothing` while the item is
computed or read from its store. The call never waits:
it asks for the item ahead of background work, as `processed` does, a task then reads it with
`materialize_items`, and `address` gets a new revision when the item is there, so that its
subscribers read again. An item that failed gives its [`Failure`](@ref) in place of the item.

The item stays loaded while a function subscribes to it, as a client does for each item on screen,
so the reads that follow take the time of the part that they read.
"""
function loaded(workspace::Workspace, address::AbstractString, id::AbstractString)
    views = workspace.view_table
    haskey(workspace.items, id) || error("The workspace has no item with the id '$id'")
    ## The address shows the item from now on, so its data stays in the cache once it is there.
    n = workspace.catalog.ids[id]
    @lock views.lock begin
        shown = get(Set{IdKey}, views.shown, address)
        n in shown || shows!(workspace, address, union(shown, (n,)))
    end
    processed(workspace, [id]) || return nothing
    c = cell(workspace, id, :version, NO_COMPUTATION)
    at = revision(workspace, [id])
    readiness(workspace.catalog, c) == FAILED && return Some((Failure(last(get(workspace.catalog.errors, c, "" => ""))), at))
    @lock views.lock begin
        found = findfirst(kept -> kept.id == id && kept.at == at, views.loaded)
        if found === nothing
            ## An earlier version of the item leaves.
            filter!(kept -> kept.id != id, views.loaded)
            kept = (; id=String(id), key=n, at, result=Ref{Any}(nothing), waiting=Set([String(address)]), taken=Ref(false))
            push!(views.loaded, kept)
            ## Closing waits for the task, which reads the stores.
            @atomic views.tasks += 1
            track_task!(workspace, Threads.@spawn try
                result = try
                    Some(only(materialize_items(workspace, [kept.id])))
                catch error
                    Some(Failure(sprint(showerror, error)))
                end
                @lock views.lock begin
                    kept.result[] = result
                    foreach(x -> views.revisions[x] = get(views.revisions, x, 0) + 1, kept.waiting)
                end
            finally
                done_task!(views)
            end)
            return nothing
        end
        kept = views.loaded[found]
        kept.result[] === nothing && (push!(kept.waiting, address); return nothing)
        kept.taken[] = true
        return Some((something(kept.result[]), at))
    end
end

# ## The subitems of an item
#
# A window that shows the data of an item highlights the parts that its subitems hold: the subitems
# that a view makes of the item when the user selects a part of its data (see
# [The selection](#The-selection)), and those that a script
# assigns, as `workspace.items["peak"] = view(item, 3:5, :)`. A read of `items/<item id>/subitems` gives, for
# each subitem, its id and where it is in the data of the item, as its value gives it with
# `parentindices`: for each dimension, the positions as sorted ranges.
#
# ```text
#     workspace["views/<view id>/state/selection"] = Dict("<item id>" => [[3, 4, 5], ":"])
#
#     read(workspace, "items/<item id>/subitems").subitems
#         [(id = "views/<view id>/output/selection/<item id>", indices = [[3:1:5], [1:1:2]])]
# ```
#
# A worker finds these positions once, when it describes the value of the subitem, and the catalog
# keeps them with the value, and the values of the subitems of each item (see `set_parent!`). A read
# takes them from there, without the data of the item, so it takes the time of the number of
# subitems and of their ranges, whatever the size of the data; an item without subitems costs one
# cell of a column. A change of the subitems of an item gives the address of the item a new revision (see [`tell!`](@ref)).
# The inputs that hold the item keep theirs, so a selection never draws a plot of the same data again.

# The subitems of an item as a read gives them, a value of the kind `:subitems`.
struct Subitems
    subitems::Vector{@NamedTuple{id::String, indices::Vector{Vector{StepRange{Int,Int}}}}}
end
kindof(::Subitems) = :subitems
part(x::Subitems, ::Val{:subitems}; _...) = (; kind=:subitems, x.subitems)
"""
    subitems(workspace, id) -> NamedTuple

Internal. The reply to a read of `items/<item id>/subitems`: of the kind `:subitems`, with `subitems`, one
entry for each subitem of the item `id`, its `id` and its `indices`, for each dimension of the data
the positions of the subitem as sorted ranges. The read asks for the subitems whose value is stale
ahead of background work, as after a new version of the item; until then, they keep the positions
of their last value.
"""
function subitems(workspace::Workspace, x::AbstractString)
    catalog = workspace.catalog
    n = catalog.ids[x]
    isnone(n) && error("The workspace has no item with the id '$x'")
    found = @NamedTuple{id::String, indices::Vector{Vector{StepRange{Int,Int}}}}[]
    stale = ComputationKey[]
    ## The bookkeeper replaces the cell at each change, so the vector stays as it is read; an item
    ## freed in the meantime has no id key.
    for v in catalog.subitems[n]
        m = catalog.idkey[v]
        isnone(m) && continue
        push!(found, (; id=catalog.ids[m], indices=catalog.value_parentindices[v]))
        catalog.state[catalog.maker[v]] in (MISSING, STALE) && push!(stale, catalog.maker[v])
    end
    isempty(stale) || post!(() -> foreach(c -> request!(catalog, c, INTERACTIVE), stale), workspace)
    return (; kind=:subitems, subitems=found)
end

"""
    read(workspace, address; asked...) -> NamedTuple

Read a part of the value at `address`. The value is any Julia value. The reply says what kind of
value it holds in `kind`, and `asked` names the part in the terms of that kind. Every reply also
holds `revision`, the revision that the part shows, or an earlier one, and `working`, which tells
whether a later value is on its way.

| Address | Value | `kind` |
|:---|:---|:---|
| `items/<item id>` | an item: its `data` and its `metadata` | `:structure` |
| `items/<item id>/subitems` | the subitems of the item, with where each is in its data | `:subitems` |
| an input of items | the items, each with its metadata | `:items` |
| an input that follows another value, such as the output of a view | that value | the kind of the value |
| `views/<view id>/output` | what the method of [`output`](@ref DataBrowserAPI.output) gives | `:output` |
| an output that holds a selection | the ids of the selected items, or for parts of data, the indices for the id of each item, as a client writes them | `:array` or `:structure` |
| a state | what was written last | the kind of that value |
| `views` | the views of the workspace | `:views` |
| `clients/<client name>/<setting>` | a setting of a client: what was written last, as JSON text, or `missing` before the first write | `:text` |
| `config` | the settings of the project (see [`ProjectConfig`](@ref)), as JSON text | `:text` |
| `status` | the [`WorkspaceStatus`](@ref) of the workspace, with its workers and the bytes of its Julia heap and of its cache, as JSON text | `:text` |
| `types` | one row for each type of value that a computation of the pipeline takes | `:table` |
| `errors` | one row for each computation that failed | `:table` |
| `timeline` | one row for each second of the last 10 minutes: what the engine did in it (see [`Window`](@ref)) | `:table` |
| `tags` | one row for each tag, with its `name`, `color` as `"#rrggbb"` and `priority`, the highest priority first | `:table` |
| `metadata` | one row for each metadata key, with whether its values are numbers (`number`) and whether they have a `range`, as numbers and dates do | `:table` |
| `grouptypes` | one row for each kind of the groups of the workspace, sorted by `label`: the `kind` that the state `groupby` of a [`TreeView`](@ref) names, its `label` in the browser, and `groupby`, whether the project groups by it | `:table` |

A read of a list of the workspace, such as `errors`, `inbox` or an input of items, takes `range`,
the positions of the entries to give, counted from 1, and `columns`, the names of the columns:
`read(workspace, "errors"; range=1:10, columns=["id", "summary"])`.

**An address continues into its value.** After the address of an item, of an output, of a state,
of an output that holds a selection or of an input, each word names a part of the value: the name of a
field of a structure, the text of a key of a dictionary, the name of a column of a table, or the
number of an element of an array. An input continues by the id of one of its items. A word that holds
`/` or `%` writes them as `%2F` and `%25`. So the address of a piece of a value is read as any other,
and gives that piece alone:

```julia
read(workspace, "items/<item id>/data"; ranges=[1:30, 1:8])    # a part of the data of an item
read(workspace, "items/<item id>/metadata/pulse").value        # one value of its metadata
read(workspace, "items/lab%2Frun 1/data/points/x")             # the column `x` of the field `points`
read(workspace, "views/<view id>/output/total").value          # one field of the output of a view
read(workspace, "views/<view id>/input/items/<item id>/data")  # the data of an item of an input
```

A read of a piece of the output of a view computes the output with the states written last, and
`asked` names the part of the piece.

**The kinds of value.** The kind comes from the type of the value. Every range counts from 1, and
a request without a range asks for the whole value.

| `kind` | The value is | The request names | The reply holds |
|:---|:---|:---|:---|
| `:table` | a Tables.jl table | `rows`, a range, and `columns`, a list of names | `table`, a [`TablePart`](@ref) with one vector for each column asked for; `total`, the number of rows of the table; `columns`, the names of all its columns |
| `:array` | any other `AbstractArray` | `ranges`, a range for each dimension, where `nothing` or a missing entry is the whole dimension | `values`, the array of the elements in the ranges; `ranges`, the ranges read; `size`, the size of the array |
| `:text` | an `AbstractString` | `range`, a range of bytes | `text`, the characters that start in the range; `range`, the bytes that they take; `total`, the number of bytes of the text |
| `:bytes` | an `AbstractVector{UInt8}` | `range` | `bytes`; `range`, the range read; `total`, the number of bytes |
| `:scalar` | a number, a symbol, a character, `nothing` or `missing` | nothing | `value` |
| `:structure` | anything else | `fields`, a range | `fields`, one entry for each field in the range; `total`, the number of fields |

A range with a step reads an array at a reduced resolution: `ranges=[1:10:4000, 1:10:3000]` reads
every tenth row and column, which is what a client asks for when its window has fewer pixels than
the array has elements.

The fields of a structure are the fields of a struct, the entries of a dictionary by the text of
their keys, or the elements of a tuple by their positions. Each entry of `fields` holds the `name`
of the field, its `kind`, its `summary` and its `value` when the field is a scalar or a text of
at most 200 bytes. The `summary` of any other value that Julia writes in one short line is that text,
such as `"(0.0, 8.0)"`; or else it is the name of the type of the field, after its size for an array, such as
`"201×11 Matrix{Float64}"`.

**Representations.** `read(workspace, address; mime)` gives a reply of the kind
`:representation`, which holds `mime` and `bytes`: the bytes that `show` writes for the value and
the MIME type `mime`. Every reply holds `type`, the name of the type of the value, and `representations`, the MIME types
that the value supports among `text/plain`, `text/html`, `image/svg+xml` and `image/png`. Every
value supports `text/plain`, so a value of a type that has no method of its own, such as a
function, still shows as text and through its fields.

**Another kind.** `read(workspace, address; as="table")` first casts the value to the kind
`as`, with [`cast`](@ref DataBrowserAPI.cast), and then gives the part asked for. It throws when the
value cannot be cast. `type` and `representations` still describe the value itself:

```julia
read(workspace, "items/<item id>/data"; as="table", rows=1:30)
```

**The items of an input.** A reply of the kind `:items` holds `table`, a [`TablePart`](@ref) with
one entry for each item in `range` and one column for each name in `columns`, and `total`, the
number of items of the input. The columns are `id`, `label`, `groups`, `tags` and one for each
metadata key of the workspace, and the column `readiness`, which
holds `"CURRENT"`, `"WORKING"`, `"UNPROCESSED"`, `"OUTDATED"` or `"FAILED"` (see [`readiness`](@ref)).
A read gives only the items and the columns asked for, in the order of the input.

This table is one way to show the items; the items
themselves are reached by their ids. `read` never waits for an item: an item that is not computed
yet shows the label and metadata of its latest version that has a result, and an id that the
workspace does not have shows empty cells.

**The output of a view.** The address `views/<view id>/output` gives what the view shows, with the kind `:output`:
`output` is what the method of [`output`](@ref DataBrowserAPI.output) returns for the type of the view. `asked` gives
values to the states of the view, for this read alone, and each other state has the value written last:

```julia
read(workspace, "views/<view id>/output"; range=1:30, columns=["label", "pulse"], sort="pulse DESC, label").output.cells
```

The address gets a new revision when an item of an input of the view changes, or when any item of the workspace changes for a
view without inputs, and when a state of the view is written. A data view, such as a [`TableView`](@ref), shows the
data of items: its output lists them, and continues by the id of an item into what the data view shows of its data, at
`views/<view id>/output/<item id>`.

**The data of an item.** The address `items/<item id>/data` gives the [`data`](@ref) of the latest
version of the item, which is the result of the project's `read` or of the last
`process` method. The data is a value of any type, and the address continues into it.

`read` never waits for the data. While the item is computed, or read from its store, the reply
holds `missing` as a scalar with `working=true`, and the address that the read went through, of the
item, of an input or of an output, gets a new revision when the data is there. The workspace
computes the item ahead of background work, and keeps its data while a function subscribes to it;
see [`loaded`](@ref).

**The subitems of an item.** The address `items/<item id>/subitems` gives the subitems of the item,
whose parts of its data a window highlights: a reply of the kind `:subitems`, which holds
`subitems`, one entry for each subitem, with its `id` and its `indices`. `indices` holds, for each
dimension of the data, the positions of the subitem as sorted ranges, from `parentindices` of its
value. A subitem is made by a view when a user selects a part of the data,
or by a script, as `workspace.items["peak"] = view(item, 3:5, :)`. A subitem whose data has no method
of `parentindices` is left out. A read of the subitems loads no data:

```julia
workspace["views/<view id>/state/selection"] = Dict("<item id>" => [[3, 4, 5], ":"])
read(workspace, "items/<item id>/subitems").subitems
# [(id = "views/<view id>/output/selection/<item id>", indices = [[3:1:5], [1:1:8]])]
```

**An item that failed.** When the computation of the latest version of the item failed, as its
`process`, a read of its data, or of a piece of it, gives a reply of the kind `:failure` that holds
`message`, the text of the error. A client shows the message where it would show the data.

**A value that an input follows.** An input that follows the output of another view gives that
output, computed as a read of the output computes it, and waits for it. When its computation
failed, `read` throws its error.

**The work by type.** The table at `types` counts the computations of the pipeline by the type
of the value that each takes: a read takes a source item, and a call of `process` takes an item.
Its columns are `type`, the name of the type: for an item type, its `label`, and types of one name
share a row; `read` and `reads`, the reads that are done, as
current or failed, and all the reads; `processed` and `processes`, the same for the calls of
`process`; `failed`, the computations that failed; and `seconds` and `jobs`, the time that the jobs
of these computations took in this session, and their number. The workspace keeps these counts as
the computations change, so a read takes the time of the number of types.

**The errors.** The table at `errors` has one row for each computation that failed, ordered by
`id`, the id of the item that it gives, or of the source item that it reads. Its other columns
are `call`, `"read"`, `"process"` or `"evaluate"`; `summary`, the error: the second line of the
message, after the line that names the call; and `message`, the whole message, with the stack trace. A read
of a range of errors takes the time of these errors, after a change of the errors orders them again.

**The inbox and the failed reads.** The address `inbox` gives the source items whose read has
given no result yet, and the address `failed` those whose read failed, as a reply of the kind
`:items`, with the columns of the items of a [`TreeView`](@ref), in the order of the source. A tree shows the source items of neither, unless its state `failed` says
so. A read takes the time of the items that it gives, and after a change
of the list, of the length of the list.

**The views.** A reply of the kind `:views` holds `table`, with one row for each view in the order
in which they were added: its `id`, its `kind`, and `inputs`, `outputs` and `state`, each a
dictionary from the name of a field to its address; and `total`, the number of views.

**A view.** The address `views/<view id>` gives the view as saved in `databrowser.toml`, with the
kind `:view`: `view` is a dictionary with the view as it was declared under `"view"`, its label,
and the value of each output and state that was written, under `"output"` and `"state"`.
An assignment of this dictionary, `workspace.views["<view id>"] = dictionary`, adds the view again, or a copy of it. The address
gets a new revision when the view is assigned and when one of its values is written.

**The view types.** The address `viewtypes` gives a table of the view types that a client can add
to the workspace, with one row for each: `type`, its name with the modules that hold it, such as
`"DataBrowserCore.MetadataTable"`, and `kind`. These are the concrete subtypes of
`AbstractView`, in the loaded modules, that have a method of `kind` and that their keyword
constructor makes with no arguments, sorted by kind. A read goes through the names of every loaded
module, and the address gets a new revision when a method is defined.

**The commands.** The table at `commands` has one row for each command of the project, with the
columns `name` and `title`. [`run_command`](@ref) runs one of them. The address gets a new revision when
a method is defined.

`read` takes the time of the part that it returns, whatever the number of items and the size of
the value, with these exceptions:

- a piece of the data of an item that a data view casts, such as a structure that a `TableView`
  shows as a table, is cast whole at each read;
- a table whose type keeps its rows one by one, such as a vector of named tuples, is turned into
  columns whole at each read;
- a dictionary is walked from its first entry to the last entry of `fields`;
- with `as`, each read casts the whole value. A cast of a structure to a table goes through every
  field, and a cast of a table to an array takes only the time of its columns;
- `text/plain` shows an array or a dictionary cut to one screen, as the REPL does, and any other
  representation takes the time of the whole value;
- the first read of the output of a view that lists items, and the first after another `sort`, sorts every item.
  The workspace keeps the last order of each view, also when it closes, and moves only
  the items that change. A view with items of its own sorts them again after a change;
- the first read of the data of an item reads the whole item from its store.
"""
function read(workspace::Workspace, address::AbstractString; asked...)
    ## A file of the project needs nothing of the workspace.
    file = file_address(address)
    file === nothing || return read_file(workspace, file, revision(workspace, file); asked...)
    folder = folder_address(address)
    folder === nothing || return (; part(folder_names(workspace, folder), Val(:array))..., revision=revision(workspace, folder), working=false)
    setting = client_setting(address)
    setting === nothing || return read_setting(workspace, setting; asked...)
    ## Until the bookkeeper has finished opening, the outputs of the views are not restored yet. The
    ## status never waits.
    address == "status" || published(workspace)
    ## The revision is read before the value: when the value changes in between, its subscribers get
    ## a later revision and read again.
    at = revision(workspace, address)
    found, working = address in FIXED_ADDRESSES ? (read_address(workspace, Val(Symbol(address)); asked...), false) :
        read_value(workspace, address; asked...)
    return merge(found, (; revision=at, working))
end

# What an input with one address follows, as the list of the views gives it: the id of a selection, or the address of another
# value. An input that holds items gives `nothing`.
followed(::Workspace, _) = nothing
function followed(workspace::Workspace, input::ViewInput)::Union{Nothing,String}
    length(input.addresses) == 1 || return nothing
    address = only(input.addresses)
    x = @lock workspace.view_table.lock followed_item(workspace.view_table, address)
    return x === nothing ? address : is_item_address(address) && selection(workspace, x) === nothing ? nothing : x
end

# The addresses of the workspace that hold one value each, which a method of `read_address` reads:
# `read_address(workspace, Val(:status); columns, asked...)` gives the reply to a read of
# `status`, without `revision` and `working`.
const FIXED_ADDRESSES = ("views", "viewtypes", "commands", "config", "status", "types", "errors", "timeline", "inbox", "failed",
    "tags", "grouptypes", "metadata", "modules", "mods")

function read_address(workspace::Workspace, ::Val{:views}; range=nothing, columns=nothing, _...)
    views = workspace.view_table
    total, declared, from = @lock views.lock let declared = Pair{String,AbstractView}[x => views.views[x] for x in views.order]
        shown = declared[within(range, length(declared))]
        length(declared), shown, Union{String,AbstractView}[label_from(views, x) for (x, _) in shown]
    end
    addresses(x, view, roles) = Dict{String,String}(String(field.name) => field_address(x, field)
        for field in view_fields(view) if field.role in roles && !(field.role === :input && field.value === nothing))
    labels = String[view_label(found, x) for ((x, _), found) in zip(declared, from)]
    table = (id=String[x for (x, _) in declared], label=labels, kind=String[kind_name(view) for (_, view) in declared],
        inputs=[addresses(x, view, (:input,)) for (x, view) in declared],
        state=[addresses(x, view, (:state, :selection, :label)) for (x, view) in declared],
        follows=[Dict{String,String}(String(field.name) => found for (field, found) in ((field, followed(workspace, field.value)) for field in view_fields(view))
            if found !== nothing) for (_, view) in declared],
        selects=[(; id=selection_id(view, x), of=lists_items(view) ? "items" : "parts") for (x, view) in declared],
        messages=[String[string(nameof(T)) for T in message_types(view)] for (_, view) in declared])
    return (; kind=:views, table=TablePart(table, columns === nothing ? collect(Symbol, keys(table)) : Symbol.(columns)), total)
end

function read_address(workspace::Workspace, ::Val{:viewtypes}; range=nothing, columns=nothing, _...)
    views = workspace.view_table
    ## A script may have defined the type and its methods after this task started, so the search runs in the latest world.
    types = Base.invokelatest(() -> sort!([String(kind(T)) => qualified(T) for T in concrete_types(AbstractView)]))
    ## The view types that clients described follow, by their names.
    described = @lock views.lock sort!([String(view.kind) => name for (name, view) in views.described])
    types = [types; described]
    return part((; type=last.(types), kind=first.(types)); rows=range, columns)
end

# The reply to a read of a setting of a client. The revision is read before the value, as `read` does.
function read_setting(workspace::Workspace, setting::ClientSetting; columns=nothing, asked...)
    address = string(setting)
    at = revision(workspace, address)
    value = @lock workspace.view_table.lock get(workspace.view_table.values, address, missing)
    return merge(part(value === missing ? missing : JSON.json(value); asked...), (; revision=at, working=false))
end

read_address(workspace::Workspace, ::Val{:config}; columns=nothing, asked...) =
    part(JSON.json(settings(workspace.config)); asked...)

function read_address(workspace::Workspace, ::Val{:status}; columns=nothing, asked...)
    ## The errors are counted, not listed: the address `errors` lists them.
    version = @atomic workspace.item_table.version
    level, label, detail, busy = activity(workspace, version.counts, !isempty(version.errors))
    completed, total, _ = work_counts(workspace)
    ## The counts of the source items found and read, of the items, and of the calls done and
    ## asked for; the workers, and those with a job now.
    return part(JSON.json((; level, label, detail, busy, finding=!sources_listed(workspace),
        version.counts.sources, version.counts.read, version.counts.items, completed, total,
        errors=length(version.errors), workers=length(workspace.workers),
        working=count(worker -> (@atomic worker.started) != 0, workspace.workers), heap=Base.gc_live_bytes(),
        cache=workspace.stores.cache.bytes[])); asked...)
end

function read_address(workspace::Workspace, ::Val{:types}; range=nothing, columns=nothing, _...)
    ## The types of one name, as the stages of a registration of DataBrowserRecipes, share a row.
    types = Pair{String,TypeCounts}[]
    for (T, x) in published(workspace).types
        name = type_name(workspace, T)
        at = findfirst(row -> first(row) == name, types)
        at === nothing && (push!(types, name => TypeCounts()); at = length(types))
        row = last(types[at])
        row.reads .+= x.reads
        row.processes .+= x.processes
        row.seconds += x.seconds
        row.jobs += x.jobs
    end
    settled(states) = states[Int(COMPUTED) + 1] + states[Int(ERRORED) + 1]
    return part((; type=String[name for (name, _) in types],
        read=Int[settled(x.reads) for (_, x) in types], reads=Int[sum(x.reads) for (_, x) in types],
        processed=Int[settled(x.processes) for (_, x) in types], processes=Int[sum(x.processes) for (_, x) in types],
        failed=Int[x.reads[Int(ERRORED) + 1] + x.processes[Int(ERRORED) + 1] for (_, x) in types],
        seconds=Float64[x.seconds for (_, x) in types], jobs=Int[x.jobs for (_, x) in types]); rows=range, columns)
end

function read_address(workspace::Workspace, ::Val{:errors}; range=nothing, columns=nothing, _...)
    views, errors = workspace.view_table, published(workspace).errors
    ## The list is ordered again only after the errors changed.
    order = @lock views.lock begin
        views.failures.first === errors ||
            (views.failures = errors => last.(sort!([(first(x), c) for (c, x) in errors])))
        last(views.failures)
    end
    shown = order[within(range, length(order))]
    kinds = workspace.catalog.kind
    cells = (; id=String[first(errors[c]) for c in shown],
        call=String[kinds[c] == READ ? "read" : kinds[c] in (EVALUATE, ASSIGNED) ? "evaluate" : "process" for c in shown],
        summary=String[split(last(errors[c]), '\n'; limit=3)[2] for c in shown], message=String[last(errors[c]) for c in shown])
    table = TablePart(cells, columns === nothing ? collect(Symbol, keys(cells)) : Symbol.(columns))
    return (; kind=:table, table, total=length(order), columns=String.(collect(keys(cells))))
end

function read_address(workspace::Workspace, ::Val{:timeline}; range=nothing, columns=nothing, _...)
    ## One row for each second of the last 10 minutes, oldest first; see `Window`.
    recorded = windows(workspace.timeline)
    cells = NamedTuple{fieldnames(Window)}(Tuple([getfield(x, name) for x in recorded] for name in fieldnames(Window)))
    return part(cells, Val(:table); rows=range, columns)
end

# The source items whose read has given no result yet, or whose read failed, in the order of the source.
read_address(workspace::Workspace, ::Val{:inbox}; range=nothing, columns=nothing, _...) = read_shelf(workspace, "inbox", range, columns)
read_address(workspace::Workspace, ::Val{:failed}; range=nothing, columns=nothing, _...) = read_shelf(workspace, "failed", range, columns)
function read_shelf(workspace::Workspace, shelf::String, range, columns)
    shown = page(workspace; shelf, id="/$shelf", range)
    return (; kind=:items, table=tree_items(workspace, shown, something(columns, ())), shown.total)
end

function read_address(workspace::Workspace, ::Val{:tags}; range=nothing, columns=nothing, _...)
    ## The tags of the workspace, with the highest priority first.
    sorted = sort((@atomic workspace.shared).tags.catalog; by=tag -> -tag.priority)
    return part((; name=String[tag.name for tag in sorted], color=String["#" * bytes2hex(collect(tag.color)) for tag in sorted],
        priority=Int[tag.priority for tag in sorted]); rows=range, columns)
end

function read_address(workspace::Workspace, ::Val{:grouptypes}; range=nothing, columns=nothing, _...)
    ## The kinds of the groups of the workspace, each with whether the project groups by it.
    types = read_tables(written_table(workspace)) do run, _
        run("SELECT kind, bool_or(groupby) AS groupby FROM states WHERE kind IS NOT NULL AND id IN (SELECT group_id FROM members) GROUP BY kind")
    end
    named = Dict(String(kind) => DataBrowserAPI.kind_label(workspace.project, Symbol(kind)) for kind in types.kind)
    kinds = sort!(collect(keys(named)); by=kind -> named[kind])
    on = Dict(zip(String.(types.kind), types.groupby))
    return part((; kind=kinds, label=String[named[kind] for kind in kinds], groupby=Bool[on[kind] for kind in kinds]); rows=range, columns)
end

function read_address(workspace::Workspace, ::Val{:metadata}; range=nothing, columns=nothing, _...)
    ## The metadata keys in alphabetical order, each with whether its values have a range: whether
    ## Julia reads them from text and compares them, as numbers and dates.
    types = Dict(metadata_types(workspace))
    names = sort!(collect(keys(types)))
    ranged(T) = T <: Real || !(T <: AbstractString) && isconcretetype(T) && hasmethod(tryparse, Tuple{Type{T},String}) && hasmethod(isless, Tuple{T,T})
    return part((; key=String.(names), number=Bool[types[name] <: Real for name in names], range=Bool[ranged(types[name]) for name in names]); rows=range, columns)
end

# The reply to a read of an address of a view or of an item, and whether a later value is on its
# way. An address without a rest that has a reply of its own gives it, and any other address gives the
# part of the value that the read reaches.
function read_value(workspace::Workspace, address::AbstractString; asked...)
    base, rest = split_address(address)
    if !is_item_address(base) && isempty(rest)
        at = view_address(base)
        at === nothing && error("The workspace has no value at the address '$address'")
        whole = read_whole(workspace, base, at; asked...)
        whole === nothing || return whole
    end
    found = walked(Walk(workspace, base), workspace, address_words(address))
    found === nothing && return part(missing), true
    return part(something(found); asked...), false
end

# The reply to a read of the address `base` of a view, `at`, when the address has a reply of its
# own: the view itself, its output, or the items of an input; else `nothing`, as for its code.
function read_whole(workspace::Workspace, base::AbstractString, at::ViewAddress; columns=nothing, asked...)
    views = workspace.view_table
    x = at.name !== Symbol("") ? nothing : @lock views.lock viewed(views, base, at.part)
    if x !== nothing
        state = (; (found for found in pairs((; columns)) if found.second !== nothing)..., asked...)
        at.part === :code && return nothing
        at.part === :run && return (; kind=:run, view_value(workspace, x, Val(:run))...), false
        at.part === :output && return (; kind=:output, output=compute_output(workspace, x, state)), false
        return (; kind=:view, view=@lock(views.lock, stored(workspace, x))), false
    end
    _, field = @lock views.lock located(views, base)
    return read_input(workspace, field.value; columns, asked...)
end
# The reply to a read of a whole input, `input`, that holds items: the items, with their metadata.
# Any other field gives `nothing`, and so does an input that follows another value.
read_input(::Workspace, ::Any; _...) = nothing
read_input(workspace::Workspace, input::ViewInput; asked...) =
    followed_value(workspace, input) === nothing ? (read_items(workspace, input; asked...), false) : nothing

# The items of `input` in `range`, with their metadata in `columns`.
function read_items(workspace::Workspace, input::ViewInput; range=nothing, columns=nothing, _...)
    version, ids = published(workspace), items(workspace, input)
    return (; kind=:items, table=TablePart(workspace, version, ids[within(range, length(ids))],
        columns === nothing ? item_columns(workspace) : Symbol.(columns)), total=length(ids))
end

"""
    output(view::ViewHandle; state...)

The output of the view of the workspace that `view` stands for, as the method [`output`](@ref
DataBrowserAPI.output) of its type computes it. Each state has the value written last, and
`state` gives others for this call alone. For example, a [`TreeView`](@ref) gives a part of its items as a
table, and a [`MetadataTable`](@ref) the cells of some of them:

```julia
workspace.views["tree"] = TreeView()
output(workspace.views["tree"]; range=101:150)                                # with the sort and the filter of the window
```

A window reads the same output at the address `views/<view id>/output`, and gives its states in the same way.
"""
DataBrowserAPI.output(view::ViewHandle; state...) = compute_output(view.workspace, view.id, (; state...))

# ## The output of a view is a computation
#
# The output of the view `x`, read with some values of its states, is the result of a computation,
# `Computation(view_output, OutputOf(x, view))`, where `view` is a copy of the view with those values.
# The workers compute it, with the priority of what a window shows, and the workspace keeps the result
# with its revision. Two windows that read the view with the same values share one result:
#
# ```text
#     window 1: range=1:40 ──┐
#                            ├─▶ Computation(view_output, OutputOf("tree", TreeView(range=1:40)))
#     window 2: range=1:40 ──┘                     │
#     window 3: range=41:80 ───▶ another computation, with its own result
# ```
#
# The revision of the computation follows the code of the method `output` of the view, the values of
# the copy, and the revision of the address `views/<x>/output`, which [`tell!`](@ref) raises when an
# input of the view changes, or any item for a view without inputs. A read with the same values and
# the same revision of the address takes the result that the workspace keeps, and calls nothing.
#
# The workspace keeps the last `KEPT_OUTPUTS` outputs of each view, and forgets the older ones and
# those of the views that left. If [`shares_output`](@ref) is `false` for a view, as for a plot, each read calls `output` instead.
const KEPT_OUTPUTS = 8

"""
    OutputOf(x, view)

Internal. The argument of the computation of the output of the view `x`, read with the values of
the copy `view`. It compares and hashes by the values of `view`, as `repr` writes them, since a view
may hold vectors, which Julia compares by identity.
"""
struct OutputOf{V<:AbstractView}
    view_id::String
    view::V
    form::String
end
OutputOf(x::AbstractString, view::AbstractView) = OutputOf(String(x), view, repr(view))
Base.isequal(a::OutputOf, b::OutputOf) = a.view_id == b.view_id && a.form == b.form
Base.hash(x::OutputOf, h::UInt) = hash(x.form, hash(x.view_id, hash(:OutputOf, h)))

# What the job of an output gets for its `OutputOf`: the workspace in which it reads.
struct OutputRead{V<:AbstractView}
    workspace::Workspace
    output::OutputOf{V}
end
fetch_argument(workspace::Workspace, x::OutputOf) = OutputRead(workspace, x)
argument_id(x::OutputOf) = string(ViewAddress(x.view_id, :output)) * " " * x.form
function argument_revision(workspace::Workspace, x::OutputOf)::UInt64
    views, address = workspace.view_table, string(ViewAddress(x.view_id, :output))
    return hash(argument_id(x), hash(@lock views.lock get(views.revisions, address, 0)))
end

"""
    view_output(read::OutputRead)

Internal. The function of the computation of an output: the method `output` of
the view, with the id of the view known to the views that keep an order of their items (see `page`).
The error that `output` throws is kept, so that a script or a client that reads the output gets it
as `output` threw it, such as the `ArgumentError` of a sort that DuckDB cannot run.
"""
function view_output(x::OutputRead)
    views, view = x.workspace.view_table, x.output.view
    view.view isa AbstractDataView || !isempty(view_methods(output, typeof(view.view))) ||
        error("A view of the type $(type_name(view)) has no output: `output` has no method for it")
    try
        run() = with(() -> shown_output(x.workspace, view), READ_VIEW => x.output.view_id)
        found = view isa PlacedView{CodeView} ? run() : recorded(run, x.workspace, x.output.view_id)
        ## The address of such a field would be that of the selection.
        hasproperty(found, :selection) && error("The output of a $(type_name(view)) has a field 'selection', which every view has already")
        return found
    catch error
        @lock views.lock views.thrown[x.output.view_id] = x.output.form => error
        rethrow()
    end
end

# What the code of `x` gives for its input and its state.
shown_output(workspace::Workspace, x::PlacedView) = Base.invokelatest(output, arguments(output, workspace, x)..., x.view)

"""
    shares_output(view::AbstractView) -> Bool

Whether the workspace keeps the output of `view` and gives each reader a copy of it. The default is `true`. It is `false` for a view whose output Julia can't copy, as the figure of a plot: each call
of `output(view)` then runs the code of the view, with the present values of its [`client_states`](@ref DataBrowserAPI.client_states) too, and the host part of the view keeps the
output that its windows show (see [`Messages.jl`](Messages.md)).
"""
shares_output(::AbstractView)::Bool = true
shares_output(x::PlacedView)::Bool = shares_output(x.view)

# The code that an output runs: the type of the view and the methods of `output` that it can call.
code_roots(::AbstractProject, ::Type{<:Tuple{typeof(view_output),OutputOf{PlacedView{V}}}}, f) where {V} = Any[V; view_methods(output, V)]
code_roots(::AbstractProject, ::Type{<:Tuple{typeof(view_output),OutputOf{PlacedView{V}}}}, f) where {V<:AbstractDataView} = Any[V; data_view_code(V)]

# Keep the output `c` of the view `x` as the latest one, and forget the oldest beyond
# `KEPT_OUTPUTS`, and those of the views that left. The bookkeeper runs it.
function keep_output!(workspace::Workspace, x::String, c::ComputationKey)::Nothing
    kept, views = workspace.view_table.kept, workspace.view_table
    present = @lock views.lock Set{String}(keys(views.views))
    for (other, others) in collect(kept)
        other in present && continue
        foreach(k -> forget_output!(workspace, k), others)
        delete!(kept, other)
    end
    latest = get!(Vector{ComputationKey}, kept, x)
    at = findfirst(==(c), latest)
    if at === nothing
        hold!(workspace, c)
    else
        deleteat!(latest, at)
    end
    push!(latest, c)
    while length(latest) > KEPT_OUTPUTS
        forget_output!(workspace, popfirst!(latest))
    end
    return nothing
end
forget_output!(workspace::Workspace, c::ComputationKey)::Nothing = (release!(workspace, c); delete_computation!(workspace, c))

# Refuse a read of `view` that gives a value to a state which the view does not have.
function check_states(view::AbstractView, names)::Nothing
    states = [field.name for field in view_fields(view) if is_state(field)]
    for name in names
        name in states || throw(ArgumentError("A $(type_name(view)) has no state '$name': its states are $(join(states, ", "))"))
    end
    return nothing
end

# The output of the view `x` of `workspace`, with the values `given` in place of those of its states. The
# method `output` of the view gets a copy with these values. A method defined after this task started can be called too.
function compute_output(workspace::Workspace, x::AbstractString, given::NamedTuple)
    views = workspace.view_table
    taken(view) = with_states(view) do field
        haskey(given, field.name) || return copy_state(shares_output(view) || !is_client_state(view, field.name) ? field.value : @lock views.lock views.values[field_address(x, field)])
        try
            taken_state(field.type, given[field.name])
        catch error
            throw(ArgumentError("The state '$(field.name)' of the view '$x' takes a value of the type $(field.type), not $(repr(given[field.name])): $(sprint(showerror, error))"))
        end
    end
    view, runs = @lock views.lock begin
        haskey(views.views, x) || error("The workspace has no view '$x'")
        view = view_for_output(views, x)
        check_states(view, keys(given))
        view, single_runs(views, x)
    end
    return runs === nothing ? compute(workspace, x, taken(view)) : last_output(taken, workspace, x, runs)
end

# The view `x` with its present states. The output uses no client state, so each of these has its declared value, and every value of it shares one computation.
# The states are copies, as a later write can change the same vector. The caller holds the lock of the views.
function view_for_output(views::Views, x::AbstractString)::AbstractView
    declared = views.views[x]
    return with_states(field -> copy_state(is_client_state(declared, field.name) ? field.value : views.values[field_address(x, field)]), declared)
end

# The output of `view`, whose states have their values, as a computation for the view `x` of `workspace`.
function compute(workspace::Workspace, x::AbstractString, view::AbstractView)
    check_code!(workspace)
    remember_code!(workspace, x, view)
    shares_output(view) || return view_output(OutputRead(workspace, OutputOf(x, view)))
    views, catalog, value = workspace.view_table, workspace.catalog, Computation(view_output, OutputOf(x, view))
    while true
        c = onbookkeeper(workspace) do
            ## The view can leave the workspace during the read. `keep_output!` forgets the outputs of such a
            ## view, so two reads of it would forget each other's computation and ask again without end.
            @lock views.lock haskey(views.views, x) || error("The workspace has no view '$x'")
            c = intern_evaluated!(workspace, value)
            keep_output!(workspace, String(x), c)
            ## An output computed before follows the latest revision of its address: when that
            ## changed, the output computes its revision again, and runs only if it differs.
            done(catalog, c) && mark_stale!(workspace, c)
            request!(catalog, c, INTERACTIVE)
            c
        end
        waited(() -> !asked(catalog, c) || done(catalog, c), workspace)
        state, message, stored = onbookkeeper(workspace) do
            catalog.kind[c] == EVALUATE || return (MISSING, "", nothing)
            catalog.state[c], last(get(catalog.errors, c, "" => "")), Stored(workspace, c)
        end
        if state == ERRORED
            thrown = @lock workspace.view_table.lock get(workspace.view_table.thrown, String(x), nothing)
            thrown !== nothing && first(thrown) == value.args[1].form && throw(last(thrown))
            error(message)
        end
        state == COMPUTED && return fetch_argument(workspace, stored)
    end
end
copy_state(x) = x isa Union{AbstractVector,AbstractDict} ? copy(x) : x

# The name of the type `T` that a computation of the pipeline takes, as `types` shows it: the
# kind of an item type, which DataBrowserRecipes makes the name of a registration, such as
# `trace`; any other type as Julia writes it, without the names of modules. The read of the whole
# source takes the ids of its source items, and shows the types of the sources.
type_name(workspace::Workspace, T::Type)::String = T <: AbstractDataItem ? String(kind(T)) :
    replace(T === Vector{String} ? join(unique(string(typeof(opened.source)) for opened in workspace.sources), ", ") : string(T), r"\b(?:[A-Za-z_][A-Za-z0-9_!]*\.)+(?=[A-Za-z_])" => "")

# ## The selection
#
# Every view has a selection. What the user picks is the state `views/<view id>/state/selection`, and the items or the parts of their data that belong to it are
# `views/<view id>/output/selection`, which other views follow:
#
# ```text
#     the user picks something in the view
#         └─▶ views/<view id>/state/selection
#                 ├── ids of items, or parts of their data ─────────────────────────────┬─▶ views/<view id>/output/selection ──▶ each input that follows it
#                 └── anything else, such as a bar ── selected(<input>…, view, bar) ────┘
# ```
#
# The members of `output/selection` are in an item, a `Selection`, whose id is that address. A view that shares the selection of another view uses the item of that view.
# A client writes ids and parts as JSON holds them:
#
# - the ids of items, `["<item id>", "<item id>"]`;
# - the indices of the part of the data of each item, one for each dimension, by the id of the item: `{"<item id>": [[3, 4, 5], ":"]}`. Each index is
#   a list of positions, `":"` for all of them, or a value with the name of its type under `type`,
#   such as `{"type": "Grafico.Within", "x": "V", "from": 0.2, "to": 0.5}`, built as `rebuilt`
#   builds it. The members of the selection are then one `SubItem` for each item:
#
# ```text
#     workspace["views/<view id>/state/selection"] = Dict("<item id>" => [[3, 4, 5], ":"])
#
#     item "views/<view id>/output/selection"              Selection, members: ["views/<view id>/output/selection/<item id>"]
#     item "views/<view id>/output/selection/<item id>"    SubItem of the item at ([3, 4, 5], :), which follows the item
# ```
#
# The bookkeeper assigns these items, and a read of the state makes the written form from them. `catalog.lmdb` keeps them, as it keeps every item that a script assigns. When
# the workspace has no such file, it saves the written form in `databrowser.toml` instead, and
# makes the items from it when it opens (see `restore_outputs!`). A pick that is something else is always in `databrowser.toml`.

# The id of the selection of the view `x`: that of the selection that the view shares, or else the address of its own.
own_selection(x::AbstractString)::String = "views/$x/output/selection"
selection_id(view::PlacedView, x::AbstractString)::String = isempty(view.selection) ? own_selection(x) : view.selection
# The same for the view whose selection is at `address`, or `nothing` for another address. The caller holds the lock of the views.
function selection_id(views::Views, address::AbstractString)::Union{Nothing,String}
    at = view_address(address)
    view = at === nothing || at.part === :input || at.name !== :selection ? nothing : get(views.views, at.view, nothing)
    return view === nothing ? nothing : selection_id(view, at.view)
end
# The address of the state that holds what the user picked for the selection with the id `x`.
state_address(x::AbstractString)::String = "views/$(view_address(x).view)/state/selection"

# Whether the user picks items of the whole workspace in `x`, as in a tree. A client then links other views to the selection.
lists_items(x::PlacedView)::Bool = all(is_optional ∘ last, view_inputs(typeof(x.view))) && any(T -> T === Workspace, last.(parameters(output, typeof(x.view))))

# The view of the input at `at` with `value` as that input, an address or a list of addresses. The caller holds the lock of the views.
function with_input(views::Views, at::ViewAddress, value)::AbstractView
    view, _ = located(views, string(at))
    ## `nothing` is what the input follows at first.
    given = value === nothing ? unset(Dict(view_inputs(typeof(view.view)))[at.name]) : taken_input(value)
    return with_inputs(view, [name => name === at.name ? given : before for (name, before) in view.inputs])
end
with_inputs(view::PlacedView, inputs) = PlacedView(view.view, Pair{Symbol,Union{Nothing,ViewInput}}[inputs...], view.selection, view.range)
# The input that a client or a script gives as `value`.
taken_input(value::ViewInput)::ViewInput = value
taken_input(value::Address)::ViewInput = ViewInput(value)
function taken_input(value)::ViewInput
    value isa AbstractString || value isa AbstractVector && all(x -> x isa AbstractString, value) ||
        throw(ArgumentError("An input takes an address, or a list of addresses"))
    return ViewInput(value)
end

# Refuse an input with an address that no view can follow. The caller holds the lock of the views.
function check_input(views::Views, input::ViewInput)::Nothing
    for address in input.addresses
        followed_item(views, address) === nothing || continue
        length(input.addresses) == 1 || throw(ArgumentError("'$address' is not the address of an item or of a selection, and a list takes only these"))
        base, rest = split_address(address)
        file_address(base) === nothing || isempty(rest) && continue
        ## An input holds addresses, which a view follows itself, so no input follows another one.
        at = view_address(base)
        whole = viewed(views, base, :output) !== nothing || viewed(views, base, :code) !== nothing
        view = at === nothing || at.part !== :state ? nothing : get(views.views, at.view, nothing)
        is_item_address(base) || whole || view !== nothing && any(field -> field_address(at.view, field) == base, view_fields(view)) ||
            throw(ArgumentError("'$address' is not the address of an item, of a value of a view, or of a file"))
    end
    return nothing
end

# Refuse the view `view`, which is to have the id `x`, when it follows the output of a view that
# follows its own, directly or through other views: the output of each would wait for the other. The
# caller holds the lock of the views.
function refuse_cycle(views::Views, x::String, view::PlacedView)::Nothing
    seen, next = Set{String}(), followed_outputs(views, x, view)
    while !isempty(next)
        other = pop!(next)
        other == x && throw(ArgumentError("The view '$x' cannot follow the output of a view that follows its own"))
        other in seen && continue
        push!(seen, other)
        found = get(views.views, other, nothing)
        found === nothing || append!(next, followed_outputs(views, other, found))
    end
    return nothing
end
# The ids of the views whose outputs the inputs and the states of `view`, the view `x`, follow, or whose code, which changes with the output.
followed_outputs(views::Views, x::String, view::PlacedView)::Vector{String} =
    String[found for found in map(output_of, followed_addresses(views, x, view)) if found !== nothing]
# The addresses that the inputs and the states of `view`, the view `x`, follow.
followed_addresses(views::Views, x::String, view::PlacedView)::Vector{String} =
    String[(address for (_, given) in view.inputs if given !== nothing for address in given.addresses)...,
        (views.follows[address] for field in view_fields(view) for address in (field_address(x, field),) if haskey(views.follows, address))...]
function output_of(address::String)::Union{Nothing,String}
    at = view_address(first(split_address(address)))
    return at !== nothing && at.part in (:output, :code) && at.name === Symbol("") ? at.view : nothing
end

# A view of the view type that `viewtypes` lists as `type`, with its defaults: a `ClientView` of a type
# that a client described, or else the view that the keyword constructor of the Julia type makes.
function default_view(workspace::Workspace, type::AbstractString)::PlacedView
    described = @lock workspace.view_table.lock get(workspace.view_table.described, type, nothing)
    return PlacedView(described === nothing ? named(type)() : described)
end

# `view`, which has its defaults, for a client that adds it beside views that use the selection with the id `x`. Its inputs follow the
# selection. A view that lists the items of the workspace shares it instead.
linked(::Workspace, view::PlacedView, ::Nothing) = view
function linked(workspace::Workspace, view::PlacedView, x::AbstractString)
    lists_items(view) || return with_inputs(view, [name => ViewInput(x) for (name, _) in view.inputs])
    return holds_parts(selection(workspace, x)) ? view : PlacedView(view.view, view.inputs, String(x), view.range)
end

# The ids of the selections that the views use, as their own or a shared one, or as an input.
function used_selections(views::Views)::Set{String}
    used = Set{String}()
    for (x, view) in views.views
        push!(used, selection_id(view, x))
        for field in view_fields(view)
            field.value isa ViewInput && union!(used, (x for x in (followed_item(views, address) for address in field.value.addresses) if x !== nothing))
        end
    end
    return used
end

# What the user picked in the view `x`, in the form that a client writes: ids, parts by the ids of their items, or anything else that the view has a method of `selected` for.
# TODO: of two parts of one item, which only a script can select, the value holds one.
function picked_value(workspace::Workspace, x::AbstractString)
    found = selection(workspace, own_selection(x))
    found === nothing && return nothing
    @lock workspace.view_table.lock begin
        address = state_address(found.id)
        haskey(workspace.view_table.values, address) && return copy_state(workspace.view_table.values[address])
    end
    return written_selection(workspace, x)
end
# The items or the parts that are selected in the view `x`, in that form.
function written_selection(workspace::Workspace, x::AbstractString)
    found = selection(workspace, own_selection(x))
    holds_parts(found) || return found.members
    assigned, parts = (@atomic workspace.catalog.assigned), Dict{String,Any}()
    for x in found.members
        sub = get(assigned, x, nothing)
        sub !== nothing && sub.f === SubItem && (parts[sub.args[2].id] = Any[written(i) for i in sub.args[3]])
    end
    return parts
end
# Whether the members of `found` are parts of items, which the workspace made for the selection.
holds_parts(found::Selection)::Bool = !isempty(found.members) && startswith(first(found.members), "$(found.id)/")
holds_parts(::Nothing)::Bool = false

# The selection with the id `x`, or that of the view whose selection has the address `x`, with its members; or `nothing` when `x` is
# neither. The members stay the same vector until they change, which `tell!` and the orders of the tables count on,
# so only a copy leaves the workspace.
function selection(workspace::Workspace, x::AbstractString)::Union{Nothing,Selection}
    found = @lock workspace.view_table.lock selection_id(workspace.view_table, x)
    made = get((@atomic workspace.catalog.assigned), something(found, x), nothing)
    members = made !== nothing && made.f === Selection ? made.args[2] : nothing
    return found === nothing && members === nothing ? nothing : Selection(something(found, x), something(members, NO_IDS))
end

# An index as Julia takes it, from what a client writes, and back.
index(x::AbstractString) = x == ":" ? Colon() : error("An index is a list of positions, \":\" or a value with a type, not \"$x\"")
index(x::AbstractVector) = Int[i for i in x]
index(x::AbstractDict) = rebuilt(x)
written(::Colon) = ":"
written(x::AbstractVector{<:Integer}) = collect(Int, x)
written(x) = stored(x)

# The members that `value` gives the selection with the id `x`, each with the computation that makes it, or `nothing` for an item of the workspace: a selection, ids, items,
# parts that `view(item, indices...)` gives, or what a client writes.
picked(::Workspace, ::String, ::Nothing) = Pair{String,Nothing}[]
picked(workspace::Workspace, x::String, value::Selection) = picked(workspace, x, value.members)
picked(::Workspace, ::String, value::AbstractVector) = Pair{String,Nothing}[String(id) => nothing for id in convert(Vector{String}, value)]
picked(::Workspace, x::String, value::AbstractDict) = Pair{String,Computation}[part_of(x, String(parent), Tuple(index.(indices))) for (parent, indices) in value]
function picked(workspace::Workspace, x::String, value::AbstractVector{<:AbstractDataItem})
    found = Pair{String,Union{Nothing,Computation}}[picked_member(workspace, x, item) for item in value]
    return allunique(first.(found)) ? found : error("A view selects one part of each item")
end
picked_member(::Workspace, x::String, part::SubItem) = part_of(x, parent(part), part.indices)
# An item that a view made itself, such as a table of the points in a plot, is copied under the id of the selection.
picked_member(workspace::Workspace, x::String, item::AbstractDataItem) =
    haskey(workspace.items, id(item)) ? id(item) => nothing : "$x/$(id(item))" => Computation(copy_item, "$x/$(id(item))", item)
part_of(x::String, parent::AbstractString, indices::Tuple) = "$x/$parent" => Computation(SubItem, "$x/$parent", Latest(String(parent)), indices)

# Make `members`, as `picked` gives them, the members of the selection with the id `x`. The subitems that an earlier call made for the selection leave with it. The
# bookkeeper runs this function.
function assign_selection!(workspace::Workspace, x::String, members::AbstractVector{<:Pair})::Nothing
    ids = String[first(member) for member in members]
    ## An empty selection becomes an item only once something was selected.
    isempty(ids) && !haskey((@atomic workspace.catalog.assigned), x) && return nothing
    before = filter(startswith("$x/"), item_ids(workspace, x))
    ## Each part is made ahead of background work, so that the windows that show its parent highlight it.
    for (member, value) in members
        value === nothing || request!(workspace.catalog, assign!(workspace, member, value), INTERACTIVE)
    end
    assign!(workspace, x, Computation(Selection, x, ids))
    foreach(sub -> unassign!(workspace, sub), setdiff(before, ids))
    reselected!(workspace, x)
    return nothing
end

# Remove the assigned item `x`, and the subitems that `assign_selection!` made for it. The
# bookkeeper runs it.
function unassign_selection!(workspace::Workspace, x::String)::Nothing
    subs = filter(startswith("$x/"), item_ids(workspace, x))
    unassign!(workspace, x)
    foreach(sub -> unassign!(workspace, sub), subs)
    reselected!(workspace, x)
    return nothing
end

# Give a new revision to the selection of each view whose selection has the id `x`, or holds the subitem `x`, and
# to the view. The bookkeeper runs it after each change of an assigned item.
function reselected!(workspace::Workspace, x::AbstractString)::Nothing
    views = workspace.view_table
    @lock views.lock for (id, view) in views.views
        found = selection_id(view, id)
        found == x || startswith(x, "$found/") && x in selection(workspace, found).members || continue
        for address in (own_selection(id), "views/$id/state/selection", "views/$id")
            raise!(views, address)
        end
        views.unsaved = true
    end
    notify(views.event)
    notify(views.changed)
    return nothing
end

# Remove each selection that a removed view had, once no view uses it. The bookkeeper runs it. A
# view whose type is not defined keeps its selections, as the view stays in `databrowser.toml`.
function release_selections!(workspace::Workspace)::Nothing
    used, lost = @lock workspace.view_table.lock used_selections(workspace.view_table), first.(workspace.view_table.lost)
    for (x, value) in (@atomic workspace.catalog.assigned)
        value.f === Selection && !(x in used) || continue
        at = view_address(x)
        at === nothing || at.view in lost || unassign_selection!(workspace, x)
    end
    return nothing
end

"""
    restore_outputs!(workspace)

Make the selections saved in `databrowser.toml`, as a workspace without `catalog.lmdb` keeps them. The
workspace calls `restore_outputs!` once, when it opens. A selection that cannot be made is dropped
with a warning.
"""
function restore_outputs!(workspace::Workspace)::Nothing
    views = workspace.view_table
    for (x, view) in views.views
        address = "views/$x/state/selection"
        haskey(views.values, address) || continue
        try
            if is_pick(view, views.values[address])
                ## `catalog.lmdb` has the items that belong to it. Without them, the task `tell!` finds them.
                haskey((@atomic workspace.catalog.assigned), own_selection(x)) && (views.picked_at[x] = output_revision(views, x))
            else
                assign_selection!(workspace, own_selection(x), picked(workspace, own_selection(x), pop!(views.values, address)))
            end
        catch error
            @warn "The selection of the view '$x' cannot be made: it is dropped" exception = error
        end
    end
    return nothing
end

"""
    selection(view::ViewHandle) -> Selection

What is selected in `view`, as a [`Selection`](@ref), whose `members` are the ids of the selected
items, or of the selected parts of their data. `workspace.items[members(selection(view))]` gives these
items:

```julia
workspace.items[members(selection(workspace.views["<view id>"]))]
```
"""
function selection(view::ViewHandle)::Selection
    (; workspace, id) = view
    ## The workspace makes the saved selections while it opens.
    published(workspace)
    found = selection(workspace, own_selection(id))
    return found === nothing ? error("The workspace has no view with the id '$id'") : copy(found)
end

# ## Changing a view
#
# An assignment to the address of an input, a state or the code of a view ends here. A value also comes from a client as JSON
# gives it: a state is made as the type of its field, and an `Address` is `{"address": "<address>"}`.
#
# ## A state can follow another value
#
# `views.follows` holds the address that each state with an `Address` follows, and `views.values` its present value. What the other address holds decides what a new value does:
#
# ```text
#     workspace["views/<view id>/state/sort"] = Address("views/<id of another view>/state/sort")
#
#     the other one is a state            both share it: a new value for either one goes to the other state, and from there to each state that follows it
#     the other one is another value      `tell!` copies each new value to the state, and a new value for the state itself ends that
#     the address is that of the state    the state has a value of its own again
# ```

function change!(workspace::Workspace, view::ViewHandle, part::AbstractString, value)::Nothing
    part == "messages" && return (without_client(window -> window["messages"] = value, workspace, view.id); nothing)
    part == "code" && return change_state!(workspace, string(ViewAddress(view.id, :code)), value)
    error("The '$part' of a view cannot be set")
end
change!(workspace::Workspace, at::ViewAddress, name::AbstractString, value)::Nothing = change!(workspace, ViewAddress(at.view, at.part, Symbol(name)), Val(at.part), value)
change!(::Workspace, at::ViewAddress, ::Val, _)::Nothing = error("The value at '$at' cannot be set")

copy_item(x::String, item::AbstractDataItem) = reconstruct(typeof(item), x, data(item), Dict{Symbol,Any}(metadata(item)))

# A new input replaces the view with one that follows it, and the states stay.
function change!(workspace::Workspace, at::ViewAddress, ::Val{:input}, value)::Nothing
    views = workspace.view_table
    view = @lock views.lock begin
        view = with_input(views, at, value)
        place_view!(workspace, at.view, view)
        view
    end
    foreach(file -> follow_file(workspace, file), followed_files(view))
    post!(() -> release_selections!(workspace), workspace)
    notify(views.event)
    notify(views.changed)
    return nothing
end
change!(workspace::Workspace, at::ViewAddress, ::Val{:state}, value)::Nothing =
    at.name === :selection ? pick!(workspace, at.view, as_given(value)) : change_state!(workspace, string(at), value)

# The value that a script or a client gives, which writes an `Address` as `{"address": "<address>"}`.
as_given(value) = value
as_given(value::AbstractDict) = length(value) == 1 && get(value, "address", nothing) isa AbstractString ? Address(value["address"]) : value
# Whether `value`, given to `field`, is an address to follow. The code of a view can be an address itself, that of its file.
is_followed(field::ViewField, value)::Bool = value isa Address && (field.role !== :code || view_address(value.text) !== nothing)

# Give the state, the label or the code at `address` the value `value`, which can be an `Address`.
function change_state!(workspace::Workspace, address::String, value)::Nothing
    views, value = workspace.view_table, as_given(value)
    _, field = @lock views.lock located(views, address)
    is_followed(field, value) && return follow!(workspace, address, value)
    @lock views.lock begin
        shared = shared_state(views, address)
        ## Any other value that the state follows gives way to this one.
        haskey(views.follows, shared) && delete!(views.follows, shared)
        address = shared
    end
    return put_values!(workspace, address, value)
end
# The address of the state that holds the value of the state at `address`: its own, or that of the state that it follows.
function shared_state(views::Views, address::String)::String
    source = get(views.follows, address, nothing)
    return source === nothing || !haskey(views.values, source) ? address : shared_state(views, source)
end

# Let the state at `address` follow the value at `source`.
function follow!(workspace::Workspace, address::String, source::Address)::Nothing
    views, source, x = workspace.view_table, one_form(source.text), view_address(address).view
    source == address && return (@lock(views.lock, (delete!(views.follows, address); views.unsaved = true)); notify(views.changed))
    ## An address without a value throws here, and a value of another type in `put_values!`.
    value = followed_state(workspace, source)
    before = @lock views.lock begin
        before, next = get(views.follows, address, nothing), source
        while next !== nothing
            next == address && throw(ArgumentError("The state '$address' cannot follow a state that follows it"))
            next = get(views.follows, next, nothing)
        end
        views.follows[address] = source
        before
    end
    try
        @lock views.lock refuse_cycle(views, x, views.views[x])
        put_values!(workspace, address, value)
    catch
        @lock views.lock before === nothing ? delete!(views.follows, address) : (views.follows[address] = before)
        rethrow()
    end
    file_address(source) === nothing || follow_file(workspace, source)
    return nothing
end
# The value at `source`, for a state. The code of a view is that which was given to it, where `workspace[address]` gives its text.
function followed_state(workspace::Workspace, source::AbstractString)
    views = workspace.view_table
    value = @lock views.lock get(views.values, source, views)
    return value === views ? workspace[source] : copy_state(value)
end

# Give the state or the setting at `address` the value `value`, and each state that follows it too.
function put_values!(workspace::Workspace, address::String, value)::Nothing
    views = workspace.view_table
    before = Dict{String,Union{String,AbstractView}}()
    after = @lock views.lock begin
        put_value!(workspace, address, value, before)
        views.unsaved = true
        Dict(x => label_from(views, x) for x in keys(before))
    end
    ## A label can follow the states, and the table `views` holds the label.
    any(x -> view_label(before[x], x) != view_label(after[x], x), keys(before)) && @lock views.lock raise!(views, "views")
    notify(views.event)
    notify(views.changed)
    return nothing
end
# `labels` gets what the label of each view that changes came from. The caller holds the lock of the views.
function put_value!(workspace::Workspace, address::String, value, labels::Dict)::Nothing
    views, at = workspace.view_table, view_address(address)
    if at === nothing
        views.values[address] = value
    else
        view, field = located(views, address)
        value = taken_state(field.type, value)
        get!(() -> label_from(views, at.view), labels, at.view)
        field.role === :label && isempty(value) ? delete!(views.values, address) : (views.values[address] = value)
        field.role === :label || is_client_state(view, field.name) || raise_output!(workspace, at.view)
        ## The view as a whole changes with each of its values.
        raise!(views, "views/$(at.view)")
    end
    raise!(views, address)
    for (follower, source) in collect(views.follows)
        source == address && !isequal(get(views.values, follower, nothing), value) || continue
        try
            put_value!(workspace, follower, copy_state(value), labels)
        catch error
            @error "The state '$follower' cannot take the value of '$address': it keeps the one before" exception = error
        end
    end
    return nothing
end

# Give each state that follows a value of another kind than a state, such as an output, its latest value. Its first value after the workspace opened comes from here too. The caller
# holds the lock of the views.
function follow_values!(told::Told, views::Views, workspace::Workspace)::Nothing
    for (address, source) in views.follows
        at = (source, get(views.revisions, first(split_address(source)), 0))
        get(told.states, address, nothing) == at && continue
        told.states[address] = at
        @atomic views.tasks += 1
        Threads.@spawn try
            value = followed_state(workspace, source)
            changed = @lock views.lock begin
                get(views.follows, address, nothing) == source && !isequal(get(views.values, address, missing), taken_state(last(located(views, address)).type, value))
            end
            changed && put_values!(workspace, address, value)
        catch error
            @error "The state '$address' cannot follow '$source': it keeps the value before" exception = (error, catch_backtrace())
        finally
            done_task!(views)
        end
    end
    filter!(found -> haskey(views.follows, found.first), told.states)
    return nothing
end

# ## What the user picks

# The type of what the user picks in `view`, as the method `selected` of the view takes it, or `Union{}` if it has none.
function pick_type(view::PlacedView)::Type
    found = view_methods(selected, typeof(view.view))
    isempty(found) && return Union{}
    T = last(Base.unwrap_unionall(first(found).sig).parameters)
    return T isa Type ? T : Any
end
# Whether `value`, given to the selection of `view`, is something that only the method `selected` of the view turns into items. Ids of items are none, unless the method takes texts.
is_pick(view::PlacedView, value)::Bool = pick_type(view) !== Union{} && !(value isa Union{Nothing,Selection,AbstractVector{<:AbstractDataItem}}) &&
    !(value isa Union{AbstractVector,AbstractDict} && isempty(value)) &&
    !(value isa AbstractVector && all(x -> x isa AbstractString, value) && !(Vector{String} <: pick_type(view)))

# Give the view `x` the selection `value`: the address of the selection of another view to share, or what the user picked.
function pick!(workspace::Workspace, x::String, value::Address)::Nothing
    views, own = workspace.view_table, own_selection(x)
    kept = picked_value(workspace, x)
    shares = @lock views.lock begin
        found = selection_id(views, one_form(value.text))
        found === nothing && throw(ArgumentError("'$(value.text)' is not the address of the selection of a view"))
        view = views.views[x]
        shares = value.text != "views/$x/state/selection" && found != own
        place_view!(workspace, x, PlacedView(view.view, view.inputs, shares ? found : "", view.range))
        foreach(address -> raise!(views, address), (own, "views/$x/state/selection"))
        shares
    end
    ## A selection of its own starts with what the view shows.
    shares || pick!(workspace, x, kept)
    post!(() -> release_selections!(workspace), workspace)
    notify(views.event)
    notify(views.changed)
    return nothing
end
function pick!(workspace::Workspace, x::String, value)::Nothing
    views = workspace.view_table
    view, revision = @lock views.lock (haskey(views.views, x) || error("The workspace has no view '$x'"); (current_view(views, x), output_revision(views, x)))
    found = selection_id(view, x)
    pick = is_pick(view, value)
    ## The windows of a plot find what is in the rectangle themselves, in the figure that they show.
    members = pick && draws_itself(workspace, x) ? nothing : picked(workspace, found, pick ? items_picked(workspace, x, view, value) : value)
    ## A new revision comes once the state reads as the new value: ids and parts are read from the items of the selection.
    announce() = for (other, view) in views.views
        selection_id(view, other) == found && foreach(address -> raise!(views, address), ("views/$other/state/selection", "views/$other"))
    end
    address = state_address(found)
    replaces = @lock views.lock begin
        replaces = !pick && haskey(views.values, address)
        pick ? (views.values[address] = value) : delete!(views.values, address)
        views.picked_at[x] = revision
        pick && announce()
        views.unsaved = true
        replaces
    end
    members === nothing || onbookkeeper(() -> assign_selection!(workspace, found, members), workspace)
    replaces && @lock views.lock announce()
    notify(views.event)
    notify(views.changed)
    return nothing
end
# The items or the parts that belong to `value`, which the user picked in `view`, the view `x`.
function items_picked(workspace::Workspace, x::String, view::PlacedView, value)
    return with(() -> Base.invokelatest(selected, arguments(selected, workspace, view)..., view.view, taken_state(pick_type(view), value)), READ_VIEW => x)
end
# Give the selection of the view `x` the items `value`, for what the user picked before, as the windows of a plot find them.
select!(workspace::Workspace, x::String, value)::Nothing = onbookkeeper(workspace) do
    views = workspace.view_table
    found = @lock views.lock (views.picked_at[x] = output_revision(views, x); selection_id(views.views[x], x))
    assign_selection!(workspace, found, picked(workspace, found, value))
end

# Find the items that belong to what the user picked again, for each view whose output has another revision than when they were found. The caller holds the lock of the views.
function pick_again!(views::Views, workspace::Workspace)::Nothing
    for (x, view) in views.views
        value, revision = get(views.values, "views/$x/state/selection", nothing), output_revision(views, x)
        (value === nothing || get(views.picked_at, x, -1) == revision || haskey(views.hosts, x)) && continue
        views.picked_at[x] = revision
        @atomic views.tasks += 1
        Threads.@spawn try
            view = current_view(workspace, x)
            found = picked(workspace, own_selection(x), items_picked(workspace, x, view, value))
            onbookkeeper(() -> assign_selection!(workspace, own_selection(x), found), workspace)
        catch error
            @error "Failed to select in the view '$x' again" exception = (error, catch_backtrace())
        finally
            done_task!(views)
        end
    end
    return nothing
end

write_setting!(workspace::Workspace, setting::ClientSetting, value)::Nothing = put_values!(workspace, string(setting), value)

# Write `value` to the piece `rest` of the state at `base`, as a write of the whole state with that
# piece changed.
function write_piece!(workspace::Workspace, base::AbstractString, rest::Vector{String}, value)::Nothing
    views = workspace.view_table
    whole = @lock views.lock begin
        _, field = located(views, base)
        field.role === :state || error("A write to a piece of a value takes a state, and '$base' is none")
        copy_state(views.values[base])
    end
    workspace[base] = with_piece(whole, rest, value)
    return nothing
end
# `x` with `value` in place of the piece `rest`: the entry of a dictionary under the key `rest[1]`,
# which `nothing` removes.
function with_piece(x::AbstractDict, rest::Vector{String}, value)
    key = convert(keytype(x), first(rest))
    if length(rest) > 1
        haskey(x, key) || error("The state has no entry '$key'")
        x[key] = with_piece(x[key], rest[2:end], value)
        return x
    end
    value === nothing ? delete!(x, key) : (x[key] = taken_state(valtype(x), value))
    return x
end
# A data view inside a state, such as one that a code view shows, has states of its own.
function with_piece(x::AbstractDataView, rest::Vector{String}, value)
    any(field -> string(field.name) == first(rest), view_fields(x)) || error("A $(typeof(x)) has no state '$(first(rest))'")
    return with_fields(x, [string(field.name) != first(rest) ? field.value :
        length(rest) == 1 ? taken_state(field.type, value) : with_piece(copy_state(field.value), rest[2:end], value) for field in view_fields(x)])
end
with_piece(x, rest::Vector{String}, _) = error("A write to a piece of a value takes a key of a dictionary, and a value of the type $(typeof(x)) has none")

# Follow a change of the config of the project: the cache takes its new limit at once, the clients
# read the settings again, and the workspace saves them in `databrowser.toml`.
function apply_config!(workspace::Workspace)::Nothing
    views = workspace.view_table
    @atomic workspace.cache_limit = byte_count(workspace.config.cache_memory_limit)
    @atomic workspace.item_table.row_byte_limit = byte_count(workspace.config.store_write_memory_limit, Val(:store_write_memory_limit))
    limits = write_limits(workspace.config)
    for store in @lock(workspace.stores.lock, collect(values(workspace.stores.by_type)))
        store === nothing || DataBrowserCache.set_write_limits!(store, limits)
    end
    @lock views.lock begin
        raise!(views, "config")
        views.unsaved = true
    end
    notify(views.event)
    notify(views.changed)
    wake_bookkeeper!(workspace)
    ## A change of `save` moves the saved data to another folder.
    workspace.config.save == saves(workspace) || modify_workspace!(workspace)
    return nothing
end

"""
    current_view(workspace, id) -> AbstractView

The view `id` of `workspace` with the current value of each of its states, such as the axis limits
that the user last zoomed to in a plot view. Throws a `KeyError` when the workspace has no view `id`.
"""
current_view(workspace::Workspace, x::AbstractString)::AbstractView = @lock workspace.view_table.lock current_view(workspace.view_table, x)

# The view `x` with the current value of each of its states. Under the lock of `views`.
function current_view(views::Views, x::AbstractString)::AbstractView
    return with_states(field -> get(views.values, field_address(x, field), field.value), views.views[x])
end

# What the label of the view `x` comes from: the label written to its address `views/<x>/state/label`, or
# else the view with its current states, which `DataBrowserAPI.label` names. Under the lock of
# `views`.
function label_from(views::Views, x::AbstractString)::Union{String,AbstractView}
    written = get(views.values, "views/$x/state/label", nothing)
    return written === nothing ? current_view(views, x) : written
end

kind_name(view::AbstractView)::String = String(Base.invokelatest(kind, view))

# The label of the view `x`, from what `label_from` gave. `DataBrowserAPI.label` is code of a
# project or a script, which can be slow or wait for the workspace, so it runs outside the lock of
# `views`. A method that fails gives the kind of the view.
view_label(written::String, ::AbstractString)::String = written
function view_label(view::AbstractView, x::AbstractString)::String
    return try
        ## The method may come from a script that ran after this task started.
        String(Base.invokelatest(DataBrowserAPI.label, view))
    catch error
        @error "The label of the view '$x' failed: it shows its kind" exception = (error, catch_backtrace())
        uppercasefirst(kind_name(view))
    end
end

# `value`, as a client or a script gives it, as the type `T` of a state.
taken_state(T::Type, value) = value isa T ? value : StructUtils.make(T, value, ViewStyle())

# The addresses of the files of the project that the inputs of `view` follow.
followed_files(view::PlacedView)::Vector{String} = String[file for (_, given) in view.inputs if given !== nothing for file in map(file_address, given.addresses) if file !== nothing]

# ## Keeping the views in a file
#
# The views live in `databrowser.toml`, the file of the settings of the workspace, in the folder of
# the workspace, next to `tags.txt`. The file has one table for each project, by its name. That
# table holds the ids of the views in their order, the settings of the project that differ from those
# that its code gives (see `Config.jl`), one table for each client with its settings, at
# `[<project name>.clients.<client name>]`, and one table for each view. The table of a view holds
# the view as it was declared, with the name of its type and the fields
# that differ from the defaults of the type; the address that each input follows; and the value of
# its label, of its selection, and of each state that differs from the declared one. A state that follows an address has a table with the `address`, and with the last `value`. A value that was never
# written has no key, and neither does a field that holds `nothing`, since TOML has no null. For
# example, for a project named `wafers`, with one view that DataBrowserLive shows in one window:
#
# ```toml
# [wafers]
# order = ["metadata1"]
#
# [wafers.config]
# cache_memory_limit = "2 GB"
#
# [wafers.clients.DataBrowserLive.layout]
# id = "w-metadata1"
# view = "metadata1"
#
# [wafers.views.metadata1.view]
# type = "DataBrowserCore.MetadataTable"
# columns = ["thickness", "date"]
#
# [wafers.views.metadata1.input]
# items = "views/tree/output/selection"
#
# [wafers.views.metadata1.state]
# label = "Wafers"
# range = [11, 110]
# selection = ["w1"]                     # without a catalog, which otherwise keeps the selection
# sort = {address = "views/tree/state/sort", value = "label"}
# ```
#
# A workspace reads the file when it opens. An assignment only marks the views as
# changed, and the task `save!` writes the file afterwards, so a value that changes 60 times a
# second, such as a scroll position, costs one write of the file each second. When a write fails, as
# when the disk is full, the workspace tries again each second. A workspace also writes the file when
# it closes.
#
# TODO: TOML has no null: a selection and a setting of a client keep a list without the `nothing` that it held.

const SETTINGS_FILENAME = "databrowser.toml"

# Held for each write of `databrowser.toml`: a write reads the tables of the other projects in the
# file first, and would lose what another workspace of this process writes meanwhile.
const SETTINGS_LOCK = ReentrantLock()

# The style in which a view takes the values that `databrowser.toml` and the clients give, as
# StructUtils makes them, except for a list of pairs. JSON and TOML hold it as a list of lists of two
# values, `[["label", false]]`, which StructUtils would otherwise read as a dictionary, without its
# order.
struct ViewStyle <: StructUtils.StructStyle end
StructUtils.dictlike(::ViewStyle, ::Type{<:AbstractVector{<:Pair}}) = false
# A range of positions, such as the state `range` of a `TreeView`, is the list `[first, last]` that
# a client sends for any range: `first` counts from 0, and `last` is left out, so `[0, 100]` is `1:100`.
StructUtils.make(::ViewStyle, ::Type{UnitRange{Int}}, x::AbstractVector) =
    (Int(x[1]) + 1):Int(x[2]), StructUtils.defaultstate(ViewStyle())

# The name of a type or a function with the modules that hold it, such as "DataBrowserCore.TableView",
# which `named` finds again.
qualified(x)::String = join((fullname(parentmodule(x))..., nameof(x)), '.')

"""
    stored(value)

`value` as saved in `databrowser.toml`, made from what `StructUtils.lower` gives: numbers and
strings as they are, a symbol as its text, a function as its name, a list element by element, a
pair as a list of its two values, and a dictionary as a table. Any other value is a table of its
fields with the name of its type under `type`, such as "DataBrowserCore.TableView", so that the workspace
finds the type again when it opens. A field, a key or an element that `stored` gives as `nothing` is
left out, so a type whose values are never saved in the file defines `stored` to give `nothing`:

```julia
DataBrowserCore.stored(::MyPlot) = nothing
```
"""
function stored(value)
    lowered = StructUtils.lower(value)
    lowered isa Symbol && return String(lowered)
    lowered isa Union{Nothing,Missing,Real,AbstractString} && return lowered
    lowered isa Function && return qualified(lowered)
    lowered isa Pair && return Any[stored(lowered.first), stored(lowered.second)]
    kept(x) = x !== nothing && x !== missing
    lowered isa Union{AbstractVector,Tuple} && return Any[x for x in (stored(x) for x in lowered) if kept(x)]
    fields = lowered isa Union{AbstractDict,NamedTuple} ? pairs(lowered) :
        merge(StructUtils.make(Dict{String,Any}, lowered), Dict("type" => qualified(typeof(lowered))))
    return Dict{String,Any}(key => x for (key, x) in ((string(key), stored(field)) for (key, field) in fields) if kept(x))
end

# A range as a client sends it, which `StructUtils.make` reads back.
stored(range::UnitRange{Int}) = Any[first(range) - 1, last(range)]
stored(view::ClientView) = Dict{String,Any}("described" => view.type)
# An input is its address, or the list of them.
stored(input::ViewInput) = length(input.addresses) == 1 ? only(input.addresses) : input.addresses
stored(address::Address) = Dict{String,Any}("address" => address.text)

# The type or the function with the name `name`, such as "DataBrowserCore.TableView", searched in the
# loaded modules. A name that they do not define throws.
# TODO: a view type with parameters is not found.
function named(name::AbstractString)
    path, loaded = Symbol.(split(name, '.')), Base.loaded_modules_array()
    return foldl(getglobal, path[2:end]; init=loaded[findfirst(m -> nameof(m) == path[1], loaded)])
end

# The value that `stored` wrote as `kept`: `StructUtils.make` builds each table that has the name of a Julia type under
# `type` from its fields, which are rebuilt first. `qualified` writes such a name with its module, so a `type` without a
# dot is a field of a dictionary, such as the one of a shape `{"type": "circle", "radius": 2}`.
# TODO: a dictionary whose own field `type` holds a text with a dot is taken for a table of a Julia type.
function rebuilt(kept)
    kept isa AbstractVector && return map(rebuilt, kept)
    kept isa AbstractDict || return kept
    as_given(kept) isa Address && return as_given(kept)
    name = get(kept, "type", nothing)
    name isa AbstractString && '.' in name || return Dict{String,Any}(key => rebuilt(field) for (key, field) in kept)
    fields = Dict{String,Any}(key => rebuilt(field) for (key, field) in kept if key != "type")
    T = named(name)
    ## A client that chooses a data view can give its name alone: each state that it leaves out has its default.
    if T isa Type && T <: AbstractDataView && Base.invokelatest(hasmethod, T, Tuple{})
        default = Base.invokelatest(T)
        foreach(field -> get!(fields, string(field), getfield(default, field)), fieldnames(T))
    end
    return StructUtils.make(T, fields, ViewStyle())
end

# The view that `entry` keeps, in the form that `stored(views, x)` gives, with the values that `add_view!` takes;
# `nothing` when the type of the view is not defined, or no client has described it yet. The code decides which views can exist, and
# `entry` gives their settings. A setting that cannot be read, such as a
# value of another type, takes the value that the keyword
# constructor of the type gives, with a warning that names `whose`, the view and where it comes
# from. After such a repair, the views are marked as changed, so the workspace writes the file again.
function restored(views::Views, entry::AbstractDict, whose::AbstractString)
    declared = get(entry, "view", Dict{String,Any}())
    defaults = haskey(declared, "described") ? get(views.described, declared["described"], nothing) : try
        named(declared["type"])()
    catch
        nothing
    end
    defaults isa AbstractView || return nothing
    ## The value of the field `name`, of type `F`, from what `entry` keeps, or `default`.
    function setting(name, F, saved, default)
        try
            value = rebuilt(saved)
            ## `Vector{Any}` does not hold the type `Vector{Mark}` that a list of `Mark` has.
            F <: Vector && value isa Vector && all(x -> x isa eltype(F), value) && return convert(F, value)
            return value isa F ? value : StructUtils.make(F, saved, ViewStyle())
        catch error
            @warn "The setting '$name' of $whose takes its default: it cannot be read" exception = error
            views.unsaved = true
            return default
        end
    end
    fields = view_fields(defaults)
    view = PlacedView(with_fields(defaults, Any[haskey(declared, String(field.name)) ? setting(field.name, field.type, declared[String(field.name)], field.value) :
        ## The file leaves out a field that can hold `nothing` when it holds `nothing`, and any other
        ## field when it holds its default.
        Nothing <: field.type && field.type !== Any ? nothing : field.value for field in fields]))
    given, written, values = get(entry, "input", Dict()), get(entry, "state", Dict()), ViewValues()
    view = with_inputs(view, [name => haskey(given, String(name)) ? taken_input(given[String(name)]) : before for (name, before) in view.inputs])
    for (unknown, known) in ((setdiff(keys(declared), ["type", "described"]), fields), (keys(given), view_fields(view)), (keys(written), view_fields(view)))
        for name in setdiff(unknown, (String(field.name) for field in known))
            @warn "The setting '$name' of $whose is left out: a $(type_name(view)) has no such field"
            views.unsaved = true
        end
    end
    for field in view_fields(view)
        saved = field.role === :input ? nothing : get(written, String(field.name), nothing)
        saved === nothing && continue
        followed = saved isa AbstractDict && haskey(saved, "address") && issubset(keys(saved), ("address", "value")) ? saved : nothing
        if field.role === :selection
            followed === nothing ? (values[:selection] = saved) : (view = PlacedView(view.view, view.inputs, own_selection(view_address(followed["address"]).view), view.range))
        elseif followed !== nothing && field.role !== :code
            values[field.name] = Address(followed["address"])
            haskey(followed, "value") && (values[Symbol(field.name, " before")] = setting(field.name, field.type, followed["value"], field.value))
        else
            values[field.name] = setting(field.name, field.type, saved, field.value)
        end
    end
    get(entry, "run", "") in MODES && (values[:run] = entry["run"])
    return view, values
end

# The views of `project` in the `databrowser.toml` of `folder`, with their values. Their revisions
# start again from 0: a client of the earlier session saw them, and the clients of this one read each
# address at its first revision.
# A view whose type is not defined, such as one of a package that is not loaded yet, does not open:
# its entry stays in the file until a view with its id replaces it, or until `delete!` removes
# it. A client describes the types of its mods after it connects, and their views open then.
function Views(project::AbstractProject, folder::String)
    views = Views(ReentrantLock(), Dict{String,AbstractView}(), String[], Dict{String,Any}(), Dict{String,Int}(),
        Dict{String,Vector{Subscription}}(), Any[], Dict{String,Set{IdKey}}(), Pair{String,Any}[], false, false, nothing => ComputationKey[], Wake(), Base.Event(true), false, Dict{String,FileWatching.FolderMonitor}(),
        Dict{String,AbstractView}(), 0, Dict{String,Vector{ComputationKey}}(), Dict{String,Pair{String,Any}}(), Dict{String,Vector{String}}(), Dict{String,Tuple{Int,Any}}(),
        Dict{String,@NamedTuple{text::String, tried::String, used::Float64}}(), Set{String}(), Dict{String,ViewRuns}(), Dict{String,Any}(), WatchedRuns(), Dict{String,String}(), Dict{String,Int}(), 0)
    path = joinpath(folder, SETTINGS_FILENAME)
    table = isfile(path) ? get(TOML.parsefile(path), project_name(project), nothing) : nothing
    table === nothing || union!(views.modules_off, (name for (name, on) in get(table, "modules", Dict()) if !on))
    ## A module can hold the types of the saved views.
    open_modules!(folder, views.modules_off)
    table === nothing && return views
    for (client, written) in get(table, "clients", Dict()), (name, value) in written
        views.values[string(ClientSetting(client, name))] = value
    end
    for x in get(table, "order", String[])
        entry = get(get(table, "views", Dict()), x, Dict{String,Any}())
        found = restored(views, entry, "the view '$x' of $path")
        if found === nothing
            declared = get(entry, "view", Dict())
            haskey(declared, "described") ||
                @warn "Could not open the saved view '$x': its type, $(get(declared, "type", "which $path does not name")), is not defined."
            push!(views.lost, x => entry)
            continue
        end
        view, values = found
        set_values!(views, x, view, values)
        haskey(values, :run) && (views.values["views/$x/run"] = values[:run])
        views.views[x] = view
        push!(views.order, x)
    end
    ## `save!` writes the repaired file once the workspace runs.
    views.unsaved && notify(views.changed)
    return views
end

# The view `x` as saved in `databrowser.toml`: a table with the view as it was declared under
# `view`, without the fields that hold the defaults of its type, what its inputs follow under `input`, and the values of its states under `state`, for each one
# that differs from the declared one. A value that was never written has no key. Without `selections`, the ids and the parts that are selected
# are left out. The caller holds the lock of the views.
function stored(workspace::Workspace, x::AbstractString; selections::Bool=true)::Dict{String,Any}
    views = workspace.view_table
    view = views.views[x]
    declared = stored(view.view)
    ## The file leaves out a field that holds the default of its type. A field that can hold
    ## `nothing` stays, since the file leaves it out when it holds `nothing`, and a view of a type
    ## without a constructor that takes no arguments keeps every field.
    T = typeof(view.view)
    defaults = hasmethod(T, Tuple{}) ? stored(T()) : Dict{String,Any}()
    nullable(name) = hasfield(T, Symbol(name)) && Nothing <: fieldtype(T, Symbol(name))
    entry = Dict{String,Any}("view" => filter(((name, value),) -> name in ("type", "described") || nullable(name) || get(defaults, name, nothing) != value, declared))
    haskey(views.values, "views/$x/run") && (entry["run"] = views.values["views/$x/run"])
    given = Dict{String,Any}(String(name) => stored(value) for (name, value) in view.inputs if value !== nothing && !isempty(value.addresses))
    isempty(given) || (entry["input"] = given)
    state = Dict{String,Any}()
    for field in view_fields(view)
        address = field_address(x, field)
        saved = field.role === :input ? nothing :
            field.role === :selection ? (isempty(field.value) ? stored(selections ? picked_value(workspace, x) : get(views.values, address, nothing)) : stored(Address(state_address(field.value)))) :
            stored(get(views.values, address, nothing))
        if haskey(views.follows, address)
            saved = saved === nothing ? stored(Address(views.follows[address])) : Dict{String,Any}("address" => views.follows[address], "value" => saved)
        elseif is_state(field) && saved == stored(field.value)
            continue
        end
        saved === nothing || saved === missing || field.role === :selection && isempty(saved) || (state[String(field.name)] = saved)
    end
    isempty(state) || (entry["state"] = state)
    return entry
end

# Write the views of `workspace` and their values to `databrowser.toml`, when one of them changed
# since the last write and the workspace saves. The tables of the other projects in the file stay.
function save(views::Views, workspace::Workspace)::Nothing
    saves(workspace) || return nothing
    table = @lock views.lock begin
        views.unsaved || return nothing
        views.unsaved = false
        entries = Dict{String,Any}(views.lost)
        ## `catalog.lmdb` keeps the selections, when the workspace saves to it.
        for x in views.order
            entries[x] = stored(workspace, x; selections=workspace.catalog_file === nothing)
        end
        table = Dict{String,Any}("order" => [views.order; first.(views.lost)], "views" => entries)
        clients = Dict{String,Any}()
        for (address, value) in views.values
            setting = client_setting(address)
            ## A setting of `nothing`, such as the layout after the last window closed, has no key.
            (setting === nothing || value === nothing) && continue
            get!(Dict{String,Any}, clients, setting.client)[setting.name] = stored(value)
        end
        isempty(clients) || (table["clients"] = clients)
        isempty(views.modules_off) || (table["modules"] = Dict(name => false for name in views.modules_off))
        given = settings(project_call(DataBrowserAPI.config, workspace.project))
        changed = filter(((name, value),) -> value != given[name], settings(workspace.config))
        isempty(changed) || (table["config"] = changed)
        table
    end
    path = joinpath(workspace.folder, SETTINGS_FILENAME)
    failure = @lock SETTINGS_LOCK try
        projects = isfile(path) ? TOML.parsefile(path) : Dict{String,Any}()
        projects[project_name(workspace.project)] = table
        ## The text goes to a second file first, so that a write that stops halfway leaves the
        ## earlier file whole.
        open(io -> TOML.print(io, projects; sorted=true), path * ".tmp", "w")
        mv(path * ".tmp", path; force=true)
        nothing
    catch error
        (error, catch_backtrace())
    end
    failed = @lock views.lock begin
        failed = views.failed
        views.failed = failure !== nothing
        views.failed && (views.unsaved = true)
        failed
    end
    if failure === nothing
        failed && @info "The views are written to $path again"
    elseif @atomic views.closed
        @error "The last changes of the views and settings could not be written to $path, and the next session does not have them" exception = failure
    else
        ## The log gets one error, however many times the write fails again.
        failed || @error "The views and settings could not be written to $path: the workspace tries again" exception = failure
        notify(views.changed)
    end
    return nothing
end

"""
    save!(views, workspace)

Internal. The task that writes the views of `workspace` to `databrowser.toml`, until the workspace
stops. The workspace starts this task when it opens. The task sleeps until `views.changed` wakes
it, waits one second for the changes that follow, and writes the file once for all of them. When the
write fails, `save` wakes the task again. A workspace that stops writes the file itself.
"""
function save!(views::Views, workspace::Workspace)::Nothing
    while true
        wait(views.changed)
        timedwait(() -> (@atomic views.closed), 1; pollint=0.05)
        (@atomic views.closed) && return nothing
        save(views, workspace)
    end
end
