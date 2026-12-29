# A workspace holds *views*: declarations of what a client can show, such as a table of the selected
# items. A view is a struct whose fields are its inputs, its outputs and its state (see
# `AbstractView`), and `visualize!` adds it to the workspace under an id. The workspace holds a view
# whether or not a client shows it.
#
# Each input, output and state of a view is a value with an *address*, a string that names it, and a
# *revision*, a number that increases each time the value changes. The list of the views has the
# address `views`, and the address `status` holds the [`workspace_status`](@ref) of the workspace.
# Besides, each client keeps settings of its own in the workspace, at the addresses
# `client/<client name>/<setting>`. For example, the desktop client, DataBrowserLive, keeps its
# *layout*, which windows it shows and where, at `client/DataBrowserLive/layout`. These are the
# addresses of a workspace with one view, a `MetadataTable`:
#
# ```text
#     address                         value                                   new revision
#     views                           the views                               visualize!
#     client/<client name>/<setting>  what the client wrote last              write!
#     status                          how far the workspace has got           a read, a process, a batch
#     view/<view id>/output           what the view shows                     its items, tags, its states
#     view/<view id>/output/selection what is selected in the view            select!, write!
#     view/<view id>/code             the code that makes the output          the plot chosen, an edit
#     view/<view id>/run              when the output is computed             Run, Start, Stop, a change after the last run
#     view/<view id>/state/range      what the view wrote last                write!
# ```
#
# A value is any Julia value: a list of items, a number, a text, a table, an array or a struct.
# [`Values.jl`](Values.md) describes the kinds of values and the part of each that a client can ask
# for. An address continues into its value, as a path of a file system continues into a folder:
# `view/<view id>/output/total` is one field of the output, and `item/<item id>/data` is the data of an
# item; see [The data of an item](#The-data-of-an-item).
#
# A client reads and writes these values with three functions. `subscribe` calls a function each
# time the value at an address has a new revision, `read` gives a part of the value, such as the
# items that fit on the screen, and `write!` gives an output or a state a new value.
#
# An input of a view follows the value at an address: a selection, an item, or a value of another
# view, such as its output. A change of that value gives the input a new revision, and the output of
# the view with it. So a view can follow the output of another view, forming a chain, and each view
# in it has its own code in its method of `output`:
#
# ```text
#     the user selects items                one view computes             another view shows
#     in a view                             a value from them             that value
#     view/<view id>/output/selection ────▶ view/<view id>/output ──────▶ view/<view id>/output
# ```
#
# The workspace saves the views and the values written to them in the file
# `databrowser.toml`, so that a workspace that closes and opens again has the same views with the same
# values; see [Keeping the views in a file](#Keeping-the-views-in-a-file).
#
# One task of the workspace, `tell!`, gives each input its revisions and calls the functions given
# to `subscribe`. An input gets a new revision when it holds other ids, or when one of its items
# gets a new result, label, tags, metadata or readiness, so a change of an item wakes only the subscribers of
# the inputs that hold it. The task sleeps until a value may have changed: `select!` and `tag!` wake it when they publish the shared state,
# the bookkeeper wakes it after each pass in which `publish!` ([`Items.jl`](Items.md)) publishes a
# version of the table `items`, which also follows a change of the project's code, and `write!` and
# `visualize!` wake it too.
#
# ```text
#     select!, tag! ─────────┐
#     publish! ──────────────┼─ wake ─▶ tell! ── the revision of each subscribed address ──▶ f(revision)
#       the items that changed
#     write!, visualize! ────┘
# ```

"""
    MetadataTable(; items=nothing, range=1:100, columns=String[], filter="", sort="",
        widths=Dict(), order=String[], hidden=["id", "readiness"], selection=Selection([]))

A view of kind `:metadata`: one table of the metadata of every item of the workspace, or with the input
`items`, of these items alone. It has one row for each item, groups included,
and one column for its id, its label, its groups, its tags, each metadata key of the workspace and
its readiness. A client shows the row of an item that failed as failed. A data view, such as a
[`TableView`](@ref), shows the data of items. The output `selection` holds the ids of the items selected in the table,
as a [`Selection`](@ref), which the table can share with a tree.

The other fields are the state of the table. A client writes them as the user changes the table,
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

`output(workspace, table)` gives `(; total, names, cells)`: `cells` is the table of the items in `range`
with the columns asked for, `names` holds the names of all the columns, and `total` is the number of all the
items. A read takes the time of the cells that it gives. An item that is not computed yet has the label and the metadata of its
latest version that has a result, and an id that the workspace does not have has empty cells.

```julia
using DataBrowserCore: output, write!
output(workspace, MetadataTable(; range=1:30, columns=["label", "pulse"], sort="pulse DESC, label")).cells
visualize!(workspace, MetadataTable(; hidden=["id", "groups"]); id="<view id>", replace=true)
write!(workspace, "view/<view id>/state/order", ["label", "device"])
write!(workspace, "view/<view id>/state/sort", "pulse DESC, label")
```
"""
Base.@kwdef struct MetadataTable <: AbstractView
    items::Union{Nothing,ViewInput} = nothing
    selection::Selection{AbstractDataItem} = Selection{AbstractDataItem}()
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
function DataBrowserAPI.output(workspace::Workspace, table::MetadataTable)
    (; range, filter, sort) = table
    version, given = published(workspace), table.items === nothing ? nothing : items(workspace, table.items)
    ## The items of an input have an order of their own, which no query has to find.
    found = given === nothing || !isempty(strip(sort)) || !isempty(strip(filter)) ?
        page(workspace; range, filter, sort, given, shelf="all") : (; total=length(given), id=given[within(range, length(given))])
    names = item_columns(workspace)
    return (; found.total, names=String.(names), cells=TablePart(workspace, version, found.id, isempty(table.columns) ? names : Symbol.(table.columns)))
end

# Whether a change of an item gives the output of `view`, a view without inputs, a new revision.
follows_workspace(::AbstractView) = true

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
each state has its address `view/<view id>/state/<name>`, the windows of the view share it, and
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

# The role of a field of the type `T` in its view: `:input`, `:output` or `:state`.
role(::Type{<:Union{Nothing,ViewInput}}) = :input
role(::Type{<:Selection}) = :output
role(::Type) = :state

"""
    ViewField

Internal. A field of a view, as [`view_fields`](@ref) gives it: its `name`, its `type`, its
`role`, `:input`, `:output` or `:state`, and its `value` in the view as declared.
"""
struct ViewField
    name::Symbol
    type::Type
    role::Symbol
    value::Any
end
ViewField(name::Symbol, T::Type, value) = ViewField(name, T, role(T), value)

"""
    view_fields(view) -> Vector{ViewField}

Internal. The fields of `view`: its inputs, its outputs and its states, in order. A view of a Julia
type has the fields of the type, and a [`ClientView`](@ref) has one state of the type `Any` for each
state that its client gave.
"""
view_fields(view::Union{AbstractView,AbstractDataView}) = ViewField[ViewField(name, F, getfield(view, name)) for (name, F) in zip(fieldnames(typeof(view)), fieldtypes(typeof(view)))]
view_fields(view::ClientView) = ViewField[ViewField(name, Any, value) for (name, value) in view.states]

# `view` with `values` in place of the values of its fields, in the order of `view_fields`.
with_fields(view::Union{AbstractView,AbstractDataView}, values) = typeof(view)(values...)
with_fields(view::ClientView, values) = ClientView(view.type, view.kind, [name => value for ((name, _), value) in zip(view.states, values)], view.file)

# `view` with `f(field)` in place of the value of each of its states.
with_states(f, view::AbstractView) = with_fields(view, [field.role === :state ? f(field) : field.value for field in view_fields(view)])

# The field `name` of `view`, or `nothing` when `view` has no such field.
view_field(view::AbstractView, name::Symbol)::Union{Nothing,ViewField} =
    (found = findfirst(field -> field.name === name, view_fields(view))) === nothing ? nothing : view_fields(view)[found]

"""
    ViewAddress(view, part, name=Symbol(""))

Internal. An address of a value of the view with the id `view`. `string` writes it, and
[`view_address`](@ref) reads it back. `part` says which value:

| `part` | `name` | address | the value |
|:---|:---|:---|:---|
| `:view` | none | `view/<view id>` | the view as saved in `databrowser.toml` |
| `:label` | none | `view/<view id>/label` | its label |
| `:output` | none | `view/<view id>/output` | what `output(workspace, view)` gives |
| `:code` | none | `view/<view id>/code` | the code of the project that makes the output (see [`Code.jl`](Code.md)) |
| `:run` | none | `view/<view id>/run` | when that code runs, and whether the output is up to date (see [`Runs.jl`](Runs.md)) |
| `:messages` | none | `view/<view id>/messages` | the messages between the host part and the client part of the view (see [`Messages.jl`](Messages.md)) |
| `:output` | a field | `view/<view id>/output/selection` | what is selected in the view |
| `:input` | a field | `view/<view id>/input/<field>` | an input, such as `items` |
| `:state` | a field | `view/<view id>/state/<field>` | a state, such as `sort` |
"""
struct ViewAddress
    view::String
    part::Symbol
    name::Symbol
end
ViewAddress(view::AbstractString, part::Symbol) = ViewAddress(String(view), part, Symbol(""))
ViewAddress(view::AbstractString, field::ViewField) = ViewAddress(String(view), field.role, field.name)
Base.string(a::ViewAddress) =
    a.part === :view ? "view/$(a.view)" :
    a.part in (:label, :code, :run, :messages) ? "view/$(a.view)/$(a.part)" :
    a.part === :output && a.name === Symbol("") ? "view/$(a.view)/output" :
    "view/$(a.view)/$(a.part)/$(a.name)"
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
    (length(words) in 2:4 && words[1] == "view" && !isempty(words[2])) || return nothing
    x = String(words[2])
    length(words) == 2 && return ViewAddress(x, :view)
    if length(words) == 3
        words[3] == "label" && return ViewAddress(x, :label)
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

Internal. The address of the setting `name` of the client `client`, `client/<client name>/<setting>`,
in its parts. `string` writes the address, and [`client_setting`](@ref) reads one. For example,
`ClientSetting("DataBrowserLive", "layout")` is `client/DataBrowserLive/layout`.
"""
struct ClientSetting
    client::String
    name::String
end
Base.string(x::ClientSetting) = "client/$(escape_word(x.client))/$(escape_word(x.name))"

"""
    client_setting(address) -> Union{Nothing,ClientSetting}

Internal. The [`ClientSetting`](@ref) that the text `address` writes, or `nothing` for an address of
another kind. A client can write any setting, so every such address exists.
"""
function client_setting(address::AbstractString)::Union{Nothing,ClientSetting}
    words = split(address, '/')
    (length(words) == 3 && words[1] == "client" && !isempty(words[2]) && !isempty(words[3])) || return nothing
    return ClientSetting(unescape_word(words[2]), unescape_word(words[3]))
end

# The address of the setting of a client that `address` names, in its one form, or `nothing`.
function setting_address(address::AbstractString)::Union{Nothing,String}
    setting = client_setting(address)
    return setting === nothing ? nothing : string(setting)
end

# The view and the name of the field at `address`, such as "view/<view id>/input/items" or
# "view/<view id>/output/selection". A state can hold `nothing`, such as the state `plot` of a `GraficoView` whose plot
# is in a file, until something writes it. The caller holds the lock of the views.
function located(views::Views, address::AbstractString)
    found = view_address(address)
    view = found === nothing || found.name === Symbol("") ? nothing : get(views.views, found.view, nothing)
    field = view === nothing ? nothing : view_field(view, found.name)
    field !== nothing && field.role === found.part && (field.role === :state || field.value !== nothing) ||
        error("The workspace has no value at the address '$address'")
    return view, found.name
end

# The id of the view whose value `part` is at `address`, such as "view/<view id>" for `:view`, or
# "view/<view id>/label" for `:label`, or `nothing`. The caller holds the lock of the views.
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
#     view/<view id>/output                  (; total, items)       the output of a view
#     view/<view id>/output/total            1204                   a piece of it
#     view/<view id>/state/limits/1,1        [0.0, 0.0, 5.0, 2.0]   a piece of a state
#     item/<item id>                         (; data, metadata)     an item
#     item/<item id>/data/points/x           a column of the data   a piece of its data
#     item/<item id>/metadata/pulse          3                      a value of its metadata
#     item/<item id>/subitems                the subitems of the item, with where each is in its data
# ```
#
# The part of an address that Core keeps a revision for is its *base*: a fixed address such as
# `errors`, the address of a file, the address of a value of a view, such as `view/<view id>/output` or
# `view/<view id>/state/<field>`, or the address of an item, `item/<item id>`. The words that follow the base
# are the *rest*. A word that holds `/` or `%`, such as the id `lab/run 1`, writes them as `%2F` and
# `%25`: `item/lab%2Frun 1/data`. A word may also write any other byte as `%XX`, as the function
# `encodeURIComponent` of JavaScript does.
#
# A read never waits on its way into a value. When it reaches the data of an item that is not loaded,
# it gives `missing` with `working=true`, as a read of the data does (see `loaded`).

# `escape_word` and `unescape_word` of DataBrowserAPI write and read one word of an address.

"""
    split_address(address) -> Tuple{String,Vector{String}}

Internal. The base of `address`, the address whose revision Core keeps, and the rest, the names that
lead from the value at the base into it, each in its plain form, such as
`split_address("item/lab%2Frun 1/data/x")`, which gives `("item/lab%2Frun 1", ["data", "x"])`. An
address that Core does not know is its own base, and has no rest.
"""
function split_address(address::AbstractString)::Tuple{String,Vector{String}}
    found = one_form(address)
    (found in FIXED_ADDRESSES || startswith(found, "file/")) && return (found, String[])
    words = split(found, '/')
    length(words) >= 2 && words[1] == "item" && !isempty(words[2]) &&
        return ("item/" * escape_word(unescape_word(words[2])), String[unescape_word(word) for word in words[3:end]])
    (length(words) >= 3 && words[1] == "view" && words[3] != "label") || return (found, String[])
    ## What is selected in a view is a part of its output with a revision of its own.
    ## TODO: an output with a piece of that name, such as a data view of an item with the id "selection", hides the piece.
    n = words[3] in ("input", "state") || length(words) > 3 && words[3] == "output" && words[4] == "selection" ? 4 : 3
    length(words) >= n || return (found, String[])
    return (join(words[1:n], '/'), String[unescape_word(word) for word in words[n+1:end]])
end

# The id of the item whose address is `base`, such as "lab/run 1" for "item/lab%2Frun 1".
item_id(base::AbstractString)::String = unescape_word(chopprefix(base, "item/"))
"""
    item_address(id) -> String

The address of the item with the id `id`, such as `"item/lab%2Frun 1"` for the id `"lab/run 1"`. The
address continues into the item: `item_address(id) * "/data"` is the address of its data.
"""
item_address(x::AbstractString)::String = "item/" * escape_word(x)
is_item_address(base::AbstractString)::Bool = startswith(base, "item/") && base != "item/"

"""
    Walk(workspace, base)

Internal. A read on its way from the value at the address `base` into it: [`walked`](@ref) goes from
name to name. `pinned` holds, for each item whose data the walk reached, its id, the revision of the
item that it read, and the data view that shows it. The value that the walk reaches after these
follows from them and the names alone, so a subscriber of the address compares them to see whether
the value changed (see [`subscribe`](@ref)).
"""
struct Walk
    workspace::Workspace
    base::String
    pinned::Vector{Any}
end
Walk(workspace::Workspace, base::AbstractString) = Walk(workspace, String(base), Any[])

"""
    walked(walk, value, names) -> Union{Nothing,Some}

Internal. The value that `names` reach from `value`, or `nothing` while a value on the way, such as
the data of an item, loads.
"""
function walked(walk::Walk, value, names)
    for name in names
        found = entered(walk, value, name)
        found === nothing && return nothing
        value = something(found)
    end
    return reached(walk, value)
end

# The value that `name` reaches in `value`, or `nothing` while `value` loads.
function entered(walk::Walk, value, name::AbstractString)
    found = reached(walk, value)
    found === nothing && return nothing
    return Some(field(something(found), name))
end

# The value that `value` stands for once a read reaches it, or `nothing` while it loads. A value of
# the workspace stands for itself; an item that a read reaches by its id loads.
reached(::Walk, value) = Some(value)

# An item, which a read reaches by its id: its data loads when a read continues into it.
struct ItemOf
    id::String
end
function reached(walk::Walk, x::ItemOf)
    found = loaded(walk.workspace, walk.base, x.id)
    found === nothing && return nothing
    (item, at) = something(found)
    push!(walk.pinned, (x.id, at))
    return Some(item)
end

# The items of an input, which a read continues into by the id of an item.
struct InputItems end
field(::InputItems, name::AbstractString) = ItemOf(name)

"""
    ViewHandle

A view of a workspace, as [`visualize!`](@ref) and [`views`](@ref) give it. `id(view)` is its id.
[`selection`](@ref) gives what is selected in it, and [`select!`](@ref) changes that. The REPL
shows the addresses of its values, which [`read`](@ref read(::Workspace, ::AbstractString)) and
[`write!`](@ref) take:

```julia-repl
julia> views(workspace)["plot"]
MakieView "plot" · I–V
  output  view/plot/output
  input   view/plot/input/items  view/tree/output/selection
  state   view/plot/state/plot   "iv"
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

function Base.show(io::IO, handle::ViewHandle)
    view = @lock handle.workspace.views.lock get(handle.workspace.views.views, handle.id, nothing)
    print(io, "ViewHandle(", repr(handle.id), ", ", view === nothing ? "removed" : type_name(view), ")")
end

# A view shows its label and every address that `read`, `write!` and `subscribe` take for it, with
# what each input follows and the value of each state.
function Base.show(io::IO, ::MIME"text/plain", handle::ViewHandle)
    views, x = handle.workspace.views, handle.id
    found = @lock views.lock haskey(views.views, x) ? (current_view(views, x), label_from(views, x)) : nothing
    found === nothing && return show(io, handle)
    view, from = found
    print(io, type_name(view), " ", repr(x), " · ", view_label(from, x))
    rows = [(field.role, field_address(x, field), field.role === :output ? "" : field.role === :input && field.value === nothing ? "every item" : described(io, field.value)) for field in view_fields(view)]
    pushfirst!(rows, (:output, string(ViewAddress(x, :output)), ""))
    Run in message_types(view) && insert!(rows, 2, (:run, string(ViewAddress(x, :run)), join(@lock(views.lock, run_status(views, x)), ", ")))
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
        ["shares " * found.id for found in (selection(view, x),) if found !== nothing && found.id != string(ViewAddress(x, :output, :selection))]], ", ")
    rows = [(repr(x), type_name(view), view_label(from, x), links(x, view)) for (x, view, from) in found]
    widths = [maximum(row -> textwidth(row[column]), rows; init=0) for column in 1:3]
    for row in rows
        print(io, "\n  ", rstrip(join((rpad(row[column], widths[column] + 2) for column in 1:3)) * row[4]))
    end
end

"""
    views(workspace) -> Dict{String,ViewHandle}

The views of `workspace`, by their ids:

```julia
view = views(workspace)["<view id>"]
selection(view)
```
"""
views(workspace::Workspace)::Dict{String,ViewHandle} =
    @lock workspace.views.lock Dict(x => ViewHandle(workspace, x) for x in workspace.views.order)

"""
    visualize!(workspace, view; id, label, replace=false) -> ViewHandle

Add `view` to `workspace` under `id`, and return the view of the workspace. Whoever adds a view
gives its id, a script as a client does, and the id names the view for as long as it exists: in
the addresses of its values, such as `view/<view id>/input/items`, and in `databrowser.toml`. An id
cannot hold a `/`. If the workspace already has a view with the id `id`, or keeps one whose type is
not loaded, or another view still shares the selection of a view that had the id, the call fails,
unless `replace` is true.

As an item does, a view also has a *label*, the name that a client shows for it, such as in the
title of its window. The label is `label`, or without it the name that `DataBrowserAPI.label` gives
for the view, such as `"Plot"`, which follows the states of the view. A client renames a view by
writing its label to the address `view/<view id>/label`, and an empty label gives the view that name again.

The workspace holds the view from then on, whether or not a client shows it, and also after it
closes and opens again. With `replace=true`, `view` replaces the view with the id `id`, and each
output, state and label of `view` keeps the value that the earlier view had. However, a state takes
the value that `view` gives when the earlier view was declared with another one, and so does a
selection when `view` gives other ids, as `Selection(ids)`. So a script that runs at each start
replaces its views, finds the values of the last session, and shows a change of the script. Adding a view gives the address `views` a new
revision. [`unvisualize!`](@ref) removes a view.
"""
function visualize!(workspace::Workspace, view::AbstractView; id::AbstractString,
    label::Union{Nothing,AbstractString}=nothing, replace::Bool=false)::ViewHandle
    views = workspace.views
    ## Each selection that `view` starts with, by its id.
    for field in view_fields(view)
        field.value isa Selection && field.name !== :selection &&
            throw(ArgumentError("The field '$(field.name)' of a $(type_name(view)) holds what is selected in the view: its name must be 'selection'"))
    end
    ## What is selected at first goes to the workspace, and the view keeps only the id of a selection that it shares.
    starts = String[]
    view = with_fields(view, [field.value isa Selection ? begin
        isempty(field.value.id) && append!(starts, field.value.members)
        field.type(field.value.id, String[])
    end : field.value for field in view_fields(view)])
    (isempty(id) || occursin('/', id)) && error("The id of a view cannot be empty or hold a '/': '$id'")
    id = String(id)
    @lock views.lock begin
        foreach(field -> field.value isa ViewInput && check_input(views, field.value), view_fields(view))
        refuse_cycle(views, id, view)
        taken = haskey(views.views, id) || any(kept -> kept.first == id, views.lost) ||
            any(found -> found !== nothing && found.view == id, map(view_address, collect(used_selections(views))))
        taken && !replace && error("The workspace already has a view with the id '$id': give `replace=true` to replace it")
        found = selection(view, id)
        for (x, other) in views.views
            shared = selection(other, x)
            x != id && found !== nothing && shared !== nothing && found.id == shared.id && typeof(found) !== typeof(shared) &&
                error("The views '$id' and '$x' cannot share a selection: one selects items, and the other selects parts of their data")
        end
        haskey(views.views, id) || push!(views.order, id)
        before = get(views.views, id, nothing)
        if !isempty(starts)
            ## `foldr` goes through every id, and `hash` of a long vector through some of them.
            start = string(foldr(hash, starts; init=UInt(0)); base=16)
            before !== nothing && get(views.starts, id, "") == start && empty!(starts)
            views.starts[id] = start
        end
        ## A view that now shares a selection no longer has ids of its own.
        any(field -> field.value isa Selection && !isempty(field.value.id), view_fields(view)) && delete!(views.starts, id)
        views.views[id] = view
        ## A view of another type has a result and a mode of its own.
        before === nothing || typeof(before) == typeof(view) || (end_runs!(views, id); delete!(views.values, string(ViewAddress(id, :run))))
        before isa CodeView && view isa CodeView && repr(before.code) != repr(view.code) && leave_code!(views, id)
        filter!(kept -> kept.first != id, views.lost)
        label === nothing || isempty(label) || get!(views.values, string(ViewAddress(id, :label)), String(label))
        ## Each state starts with the value of its field. A state that has a value of its type
        ## already keeps it, unless the view before was declared with another value.
        for field in view_fields(view)
            address = field_address(id, field)
            ## An input counts as changed, for the subscribers of a view that `view` replaces.
            field.role === :input && raise!(views, address)
            field.role === :state || continue
            earlier = before === nothing ? nothing : view_field(before, field.name)
            declared = earlier !== nothing && !isequal(earlier.value, field.value)
            haskey(views.values, address) && views.values[address] isa field.type && !declared && continue
            views.values[address] = field.value
            raise!(views, address)
        end
        raise!(views, string(ViewAddress(id, :view)))
        raise_output!(workspace, id)
        raise!(views, "views")
        views.unsaved = true
    end
    stated!(workspace, id, view)
    onbookkeeper(workspace) do
        isempty(starts) || assign_selection!(workspace, string(ViewAddress(id, :output, :selection)), starts)
        release_selections!(workspace)
    end
    notify(views.event)
    notify(views.changed)
    return ViewHandle(workspace, id)
end

"""
    visualize!(workspace, stored::AbstractDict; id, replace=false) -> ViewHandle

Add the view that `stored` holds, with its label and the value of each of its outputs and states,
under `id`, and return the view of the workspace. A selection that other views still use keeps
what is selected now. `stored` is a view as saved in `databrowser.toml`, which
[`unvisualize!`](@ref) returns and a read of the address `view/<view id>` gives. `id` and `replace` are
as for a view of a type.

So a view that `unvisualize!` removed comes back as it was, and a view gets a copy:

```julia
removed = unvisualize!(workspace, "<view id>")
visualize!(workspace, removed; id="<view id>")                   # as it was

copy = visualize!(workspace, read(workspace, "view/<view id>").view; id="<id of the copy>")
```

A setting that cannot be read takes its default, with a warning, as when the workspace opens.
"""
function visualize!(workspace::Workspace, stored::AbstractDict; id::AbstractString, replace::Bool=false)::ViewHandle
    found = @lock workspace.views.lock restored(workspace.views, stored, "the view '$id'")
    found === nothing && error("The workspace has no view type $(repr(get(get(stored, "view", Dict()), "type", nothing)))")
    view, values = found
    added = visualize!(workspace, view; id, replace)
    start = pop!(values, (:start, Symbol("")), nothing)
    start === nothing || @lock workspace.views.lock workspace.views.starts[added.id] = start
    found = selection(view, added.id)
    selects = found !== nothing && haskey((@atomic workspace.catalog.assigned), found.id)
    for ((part, name), value) in values
        part === :run || part === :output && selects || write!(workspace, string(ViewAddress(added.id, part, name)), value)
    end
    haskey(values, (:run, Symbol(""))) && write_mode!(workspace, added.id, values[(:run, Symbol(""))])
    return added
end

"""
    unvisualize!(workspace, id) -> Dict{String,Any}

Remove the view `id` from `workspace`, with the values of its outputs, its states and its label,
also from `databrowser.toml`, and return the view as it was saved in `databrowser.toml`. The selection
of the view stays while another view shares or follows it, and otherwise leaves the workspace.
Removing a view gives the address `views` a new revision. A saved view that could not open, because
its type is not defined, leaves `databrowser.toml` in the same way.

```julia
visualize!(workspace, MakieView(); id="second")
removed = unvisualize!(workspace, "second")
visualize!(workspace, removed; id="second")    # back, with its values
```
"""
function unvisualize!(workspace::Workspace, id::AbstractString)::Dict{String,Any}
    views = workspace.views
    ## A saved view that could not open has only its entry in the file.
    entry = @lock views.lock begin
        found = findfirst(lost -> lost.first == id, views.lost)
        found === nothing ? nothing : (views.unsaved = true; popat!(views.lost, found).second)
    end
    entry === nothing || (notify(views.changed); return entry)
    removed = @lock views.lock begin
        view = get(views.views, id, nothing)
        view === nothing && error("The workspace has no view with the id '$id'")
        removed = stored(workspace, id)
        delete!(views.views, id)
        delete!(views.code_files, id)
        delete!(views.made, id)
        delete!(views.thrown, id)
        filter!(!=(id), views.order)
        delete!(views.values, string(ViewAddress(id, :label)))
        delete!(views.starts, id)
        delete!(views.values, string(ViewAddress(id, :run)))
        end_runs!(views, id)
        ## The revisions stay, so that a view added later under the same id counts on from them.
        foreach(field -> delete!(views.values, field_address(id, field)), view_fields(view))
        raise!(views, "views")
        views.unsaved = true
        removed
    end
    @lock workspace.orders delete!(workspace.orders[].views, id)
    post!(() -> release_selections!(workspace), workspace)
    notify(views.event)
    notify(views.changed)
    return removed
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
takes the new states, and keeps the value of each state that the description before gave the same
starting value, as when a script calls `visualize!` again with a changed view. A view that
is saved in `databrowser.toml` comes back when the description of its type arrives.
"""
function describe_view!(workspace::Workspace, type::AbstractString, kind::Symbol, states::AbstractVector{<:Pair{Symbol}}; file::AbstractString="")::Nothing
    views, described = workspace.views, ClientView(String(type), kind, Pair{Symbol,Any}[states...], String(file))
    existing, kept = @lock views.lock begin
        views.described[described.type] = described
        views.descriptions += 1
        views.revisions["viewtypes"] = viewtypes_revision(views)
        [x for (x, view) in views.views if view isa ClientView && view.type == described.type],
        [x => entry for (x, entry) in views.lost if get(get(entry, "view", Dict()), "described", nothing) == described.type]
    end
    foreach(x -> visualize!(workspace, described; id=x, replace=true), existing)
    foreach(((x, entry),) -> visualize!(workspace, entry; id=x, replace=true), kept)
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
    found = @lock workspace.views.lock [followed_item(workspace.views, address) for address in input.addresses]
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

# The id of the item at `address`: of an item, such as "item/<item id>", or of the selection of a view. It is `nothing` for
# another value. Views can share one selection, so the ids at the addresses of two selections can be
# the same. The selection of a view that left stays while another view uses it, under its address. The caller
# holds the lock of the views.
function followed_item(views::Views, address::AbstractString)::Union{Nothing,String}
    base, rest = split_address(address)
    isempty(rest) || return nothing
    is_item_address(base) && return item_id(base)
    found = selection(views, base)
    found === nothing || return found.id
    at = view_address(base)
    return at !== nothing && at.part === :output && at.name !== Symbol("") && !haskey(views.views, at.view) ? base : nothing
end

# The address of the value that `input` follows, such as the output of a view, or `nothing` for an input of items.
# The caller holds the lock of the views.
followed_value(views::Views, input::ViewInput)::Union{Nothing,String} =
    length(input.addresses) == 1 && followed_item(views, only(input.addresses)) === nothing ? only(input.addresses) : nothing
followed_value(workspace::Workspace, input::ViewInput) = @lock workspace.views.lock followed_value(workspace.views, input)
followed_value(::Workspace, ::Nothing) = nothing

"""
    getindex(workspace, input::ViewInput)

The value of `input`, as the `output` of a view reads it: the items that it gives, as
`workspace[ids]` gives them, or the value that it follows, such as the output of another view. A
view that follows the output of another view so runs the code of that view first, and waits for its
result:

```julia
DataBrowserAPI.output(workspace, view::<type of the view>) = length(workspace[view.items])    # the number of items
```
"""
function Base.getindex(workspace::Workspace, input::ViewInput)
    address = followed_value(workspace, input)
    address === nothing || return value_at(workspace, address)
    return workspace[filter(x -> haskey(workspace, x), items(workspace, input))]
end
# The value at `address`, which an input follows.
function value_at(workspace::Workspace, address::AbstractString)
    base, rest = split_address(address)
    return resolved(workspace, foldl((value, name) -> field(opened(workspace, value), name), rest; init=followed_base(workspace, base)))
end
# The value whose parts an address names after `value`, and what an input takes for `value`, where its address ends: both are `value` itself,
# except for a view in the code (see [`Parts.jl`](Parts.md)).
opened(::Workspace, value) = value
resolved(::Workspace, value) = value
# The value at `base`, which an input follows: the item, the text of a file, or a value of a view, such as its output.
followed_base(workspace::Workspace, base::AbstractString) =
    is_item_address(base) ? workspace[item_id(base)] :
    file_address(base) !== nothing ? read_file(workspace, base, 0).text : first(base_value(workspace, base))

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
- An input counts its changes: other ids, as after `select!` in the view whose selection it
  follows, and a new result, label, tags, metadata or readiness of one of its items. An
  input that follows another value, such as the output of a view, counts the revisions of that
  value. The task [`tell!`](@ref) counts them, shortly after each change.
- An item, at `item/<item id>`, counts the changes of the item, also of its subitems, while a function subscribes to it, and
  each time its data, which a read asked for, is loaded.
- An address that continues into a value has the revision of its base, the address of that value
  (see [`split_address`](@ref)).
"""
function revision(workspace::Workspace, address::AbstractString)::Int
    views, (base, _) = workspace.views, split_address(address)
    ## An address without a value throws here.
    is_item_address(base) && !haskey(workspace, item_id(base)) && error("The workspace has no item with the id '$(item_id(base))'")
    @lock views.lock begin
        is_item_address(base) || base in FIXED_ADDRESSES || client_setting(base) !== nothing ||
            file_address(base) !== nothing || folder_address(base) !== nothing || viewed(views, base, :label) !== nothing || viewed(views, base, :output) !== nothing || viewed(views, base, :code) !== nothing || viewed(views, base, :run) !== nothing || viewed(views, base, :view) !== nothing || located(views, base)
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
subscription = subscribe(workspace, "view/<view id>/output") do revision
    (; output) = read(workspace, "view/<view id>/output"; range=1:30)
    # draw output.cells
end
close(subscription)
```

At the address `view/<view id>/messages`, `f` gets each message that the view sends to its window, in order (see [`send`](@ref)), and `write!` on the result sends the view a message from that window.

A client that draws a view follows its output and its states, each at its own address. A zoom of a plot
changes the state `limits` alone, because it is one of the [`client_states`](@ref DataBrowserAPI.client_states) of the view:

```julia
subscribe(draw_again, workspace, "view/<view id>/output")
subscribe(set_limits, workspace, "view/<view id>/state/limits")
```

An address that continues into a value, such as `view/<view id>/output/<item id>`, has the revision of
the address of that value, but `f` is called only when the piece itself changed. At each new revision, the
workspace reaches the piece as a read does, which computes the output of a view and loads the data of
an item when needed, and compares it with the piece before. A piece that holds the data of an item
counts as changed when the item, or the data view that shows it, changed, and any other piece when it
is no longer `isequal` to the piece before.
"""
function subscribe(f, workspace::Workspace, address::AbstractString)::Union{Subscription,ViewWindow}
    views, address = workspace.views, one_form(address)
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
    walk, found, _ = walk_to(workspace, split_address(address)...)
    found === nothing && return :working
    return isempty(walk.pinned) ? something(found) : copy(walk.pinned)
end

Base.close(subscription::Subscription)::Nothing = (@atomic subscription.closed = true; notify(subscription.event); nothing)

"""
    request(target, address, name, arguments)

Ask `target` to do what `name` says with the value at `address`, with the dictionary `arguments`,
and return the result. A package that adds its own addresses to the runtime interface adds a
method for its type, as it does for [`subscribe`](@ref), `read` and [`write!`](@ref).
"""
function request end

# What `tell!` keeps from one pass to the next, which its task alone uses: for each input, the value
# that its ids were read from (see `origin`) and the ids as a set; the tags that it read last; and
# the inputs that changed while a computation that takes them ran.
mutable struct Told
    const followed::Dict{ViewInput,@NamedTuple{from::Vector{Any}, ids::Set{String}}}
    ## What the code of each view was found from, by the id of the view: see `raise_code!`.
    const codes::Dict{String,Tuple{Int,UInt,Int,UInt}}
    tagged::Any
end
Told() = Told(Dict{ViewInput,@NamedTuple{from::Vector{Any}, ids::Set{String}}}(), Dict{String,Tuple{Int,UInt,Int}}(), nothing)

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
   follows, such as the output of another view; and to the output of each view with such an input;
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
    table = workspace.items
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
    values_followed = Set{String}(first(split_address(address)) for address in (followed_value(views, input) for (_, input, _) in inputs.declared) if address !== nothing)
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
# `view/<view id>/output/<item id>`, or at the whole output of a view that shows it.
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
# The address `item/<item id>` holds the item with that id, with its data, which is what `data(item)`
# returns and can be of any type, and its metadata. The address continues into them:
#
# ```text
#     read(workspace, "item/<item id>")                          the item: data, metadata
#     read(workspace, "item/<item id>/data"; ranges=[1:30])      the first 30 rows of its data, a matrix
#     read(workspace, "item/<item id>/metadata/pulse")           a value of its metadata
#     read(workspace, "view/<view id>/input/items")              the items of an input, with their metadata
#     read(workspace, "view/<view id>/output/<item id>")         what a data view shows of the item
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
    views = workspace.views
    haskey(workspace, id) || error("The workspace has no item with the id '$id'")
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
# [Outputs that hold a selection](#Outputs-that-hold-a-selection)), and those that a script
# assigns, as `workspace["peak"] = view(a, 3:5, :)`. A read of `item/<item id>/subitems` gives, for
# each subitem, its id and where it is in the data of the item, as its value gives it with
# `parentindices`: for each dimension, the positions as sorted ranges.
#
# ```text
#     write!(workspace, "view/<view id>/output/selection", Dict("<item id>" => [[3, 4, 5], ":"]))
#
#     read(workspace, "item/<item id>/subitems").subitems
#         [(id = "view/<view id>/output/selection/<item id>", indices = [[3:1:5], [1:1:2]])]
# ```
#
# A worker finds these positions once, when it describes the value of the subitem, and the catalog
# keeps them with the value, and the values of the subitems of each item (see `set_parent!`). A read
# takes them from there, without the data of the item, so it takes the time of the number of
# subitems and of their ranges, whatever the size of the data; an item without subitems costs one
# cell of a column. A change of the subitems of an item gives the address of the item a new revision (see [`tell!`](@ref)).
# The inputs that hold the item keep theirs, so a selection never draws a plot of the same data again.

# The subitems of the item `id`, which a read reaches without the data of the item.
struct SubitemsOf
    id::String
end
reached(walk::Walk, x::SubitemsOf) = Some(Subitems(subitems(walk.workspace, x.id).subitems))
# The subitems of an item as a read gives them, a value of the kind `:subitems`.
struct Subitems
    subitems::Vector{@NamedTuple{id::String, indices::Vector{Vector{StepRange{Int,Int}}}}}
end
kindof(::Subitems) = :subitems
part(x::Subitems, ::Val{:subitems}; _...) = (; kind=:subitems, x.subitems)
# A read reaches the subitems of an item before its data loads.
entered(walk::Walk, x::ItemOf, name::AbstractString) = name == "subitems" ? Some(SubitemsOf(x.id)) : invoke(entered, Tuple{Walk,Any,AbstractString}, walk, x, name)

"""
    subitems(workspace, id) -> NamedTuple

Internal. The reply to a read of `item/<item id>/subitems`: of the kind `:subitems`, with `subitems`, one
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
| `item/<item id>` | an item: its `data` and its `metadata` | `:structure` |
| `item/<item id>/subitems` | the subitems of the item, with where each is in its data | `:subitems` |
| an input of items | the items, each with its metadata | `:items` |
| an input that follows another value, such as the output of a view | that value | the kind of the value |
| `view/<view id>/output` | what [`output(workspace, view)`](@ref DataBrowserAPI.output) gives | `:output` |
| an output that holds a selection | the ids of the selected items, or for parts of data, the indices for the id of each item, as [`write!`](@ref) takes them | `:array` or `:structure` |
| a state | what was written last | the kind of that value |
| `views` | the views of the workspace | `:views` |
| `client/<client name>/<setting>` | a setting of a client: what was written last, as JSON text, or `missing` before the first write | `:text` |
| `config` | the settings of the project (see [`ProjectConfig`](@ref)), as JSON text | `:text` |
| `status` | the [`workspace_status`](@ref) of the workspace, with its workers and the bytes of its Julia heap and of its cache, as JSON text | `:text` |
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
read(workspace, "item/<item id>/data"; ranges=[1:30, 1:8])    # a part of the data of an item
read(workspace, "item/<item id>/metadata/pulse").value        # one value of its metadata
read(workspace, "item/lab%2Frun 1/data/points/x")             # the column `x` of the field `points`
read(workspace, "view/<view id>/output/total").value          # one field of the output of a view
read(workspace, "view/<view id>/input/items/<item id>/data")  # the data of an item of an input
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
read(workspace, "item/<item id>/data"; as="table", rows=1:30)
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

**The output of a view.** The address `view/<view id>/output` gives what the view shows, with the kind `:output`:
`output` is what [`output(workspace, view)`](@ref DataBrowserAPI.output) returns for the type of the view. `asked` gives
values to the states of the view, for this read alone, and each other state has the value written last:

```julia
read(workspace, "view/<view id>/output"; range=1:30, columns=["label", "pulse"], sort="pulse DESC, label").output.cells
```

The address gets a new revision when an item of an input of the view changes, or when any item of the workspace changes for a
view without inputs, and when a state of the view is written. A data view, such as a [`TableView`](@ref), shows the
data of items: its output lists them, and continues by the id of an item into what the data view shows of its data, at
`view/<view id>/output/<item id>`.

**The data of an item.** The address `item/<item id>/data` gives the [`data`](@ref) of the latest
version of the item, which is the result of the project's `read` or of the last
`process` method. The data is a value of any type, and the address continues into it.

`read` never waits for the data. While the item is computed, or read from its store, the reply
holds `missing` as a scalar with `working=true`, and the address that the read went through, of the
item, of an input or of an output, gets a new revision when the data is there. The workspace
computes the item ahead of background work, and keeps its data while a function subscribes to it;
see [`loaded`](@ref).

**The subitems of an item.** The address `item/<item id>/subitems` gives the subitems of the item,
whose parts of its data a window highlights: a reply of the kind `:subitems`, which holds
`subitems`, one entry for each subitem, with its `id` and its `indices`. `indices` holds, for each
dimension of the data, the positions of the subitem as sorted ranges, from `parentindices` of its
value. A subitem is made by a view when a user selects a part of the data (see [`write!`](@ref)),
or by a script, as `workspace["peak"] = view(item, 3:5, :)`. A subitem whose data has no method
of `parentindices` is left out. A read of the subitems loads no data:

```julia
write!(workspace, "view/<view id>/output/selection", Dict("<item id>" => [[3, 4, 5], ":"]))
read(workspace, "item/<item id>/subitems").subitems
# [(id = "view/<view id>/output/selection/<item id>", indices = [[3:1:5], [1:1:8]])]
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

**A view.** The address `view/<view id>` gives the view as saved in `databrowser.toml`, with the
kind `:view`: `view` is a dictionary with the view as it was declared under `"view"`, its label,
and the value of each output and state that was written, under `"output"` and `"state"`.
[`visualize!`](@ref) takes this dictionary to add the view again, or a copy of it. The address
gets a new revision when `visualize!` adds the view and when one of its values is written.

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
    folder === nothing || return read_folder(workspace, folder, revision(workspace, folder); asked...)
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
    x = @lock workspace.views.lock followed_item(workspace.views, address)
    return x === nothing ? address : is_item_address(address) && selection(workspace, x) === nothing ? nothing : x
end

# The addresses of the workspace that hold one value each, which a method of `read_address` reads:
# `read_address(workspace, Val(:status); columns, asked...)` gives the reply to a read of
# `status`, without `revision` and `working`.
const FIXED_ADDRESSES = ("views", "viewtypes", "commands", "config", "status", "types", "errors", "timeline", "inbox", "failed",
    "tags", "grouptypes", "metadata", "modules", "mods")

function read_address(workspace::Workspace, ::Val{:views}; range=nothing, columns=nothing, _...)
    views = workspace.views
    total, declared, from = @lock views.lock let declared = Pair{String,AbstractView}[x => views.views[x] for x in views.order]
        shown = declared[within(range, length(declared))]
        length(declared), shown, Union{String,AbstractView}[label_from(views, x) for (x, _) in shown]
    end
    addresses(x, view, asked) = Dict{String,String}(String(field.name) => field_address(x, field)
        for field in view_fields(view) if field.role === asked && field.value !== nothing)
    labels = String[view_label(found, x) for ((x, _), found) in zip(declared, from)]
    table = (id=String[x for (x, _) in declared], label=labels, kind=String[kind_name(view) for (_, view) in declared],
        inputs=[addresses(x, view, :input) for (x, view) in declared],
        outputs=[addresses(x, view, :output) for (x, view) in declared],
        state=[addresses(x, view, :state) for (x, view) in declared],
        follows=[Dict{String,String}(String(field.name) => found for (field, found) in ((field, followed(workspace, field.value)) for field in view_fields(view))
            if found !== nothing) for (_, view) in declared],
        selects=[Dict{String,Any}("selection" => Dict("id" => found.id, "of" => found isa Selection{SubItem} ? "parts" : "items")
            for found in (selection(view, x),) if found !== nothing) for (x, view) in declared],
        messages=[String[string(nameof(T)) for T in message_types(view)] for (_, view) in declared])
    return (; kind=:views, table=TablePart(table, columns === nothing ? collect(Symbol, keys(table)) : Symbol.(columns)), total)
end

function read_address(workspace::Workspace, ::Val{:viewtypes}; range=nothing, columns=nothing, _...)
    views = workspace.views
    ## The view types that `kind` names, and the data views, whose kind is `data`. A script may have defined the type and
    ## its methods after this task started, so the search runs in the latest world.
    types = Base.invokelatest() do
        types = [String(kind(T)) => qualified(T) for T in concrete_types(AbstractView) if hasmethod(kind, Tuple{Type{T}})]
        append!(types, ["data" => qualified(T) for T in concrete_types(AbstractDataView)])
        sort!(types)
    end
    ## The view types that clients described follow, by their names.
    described = @lock views.lock sort!([String(view.kind) => name for (name, view) in views.described])
    types = [types; described]
    return part((; type=last.(types), kind=first.(types)); rows=range, columns)
end

# The reply to a read of a setting of a client. The revision is read before the value, as `read` does.
function read_setting(workspace::Workspace, setting::ClientSetting; columns=nothing, asked...)
    address = string(setting)
    at = revision(workspace, address)
    value = @lock workspace.views.lock get(workspace.views.values, address, missing)
    return merge(part(value === missing ? missing : JSON.json(value); asked...), (; revision=at, working=false))
end

read_address(workspace::Workspace, ::Val{:config}; columns=nothing, asked...) =
    part(JSON.json(settings(workspace.config)); asked...)

function read_address(workspace::Workspace, ::Val{:status}; columns=nothing, asked...)
    ## The errors are counted, not listed: the address `errors` lists them.
    version = @atomic workspace.items.version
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
    views, errors = workspace.views, published(workspace).errors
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
    _, found, working = walk_to(workspace, base, rest)
    found === nothing && return part(missing), true
    return part(something(found); asked...), working
end

# The reply to a read of the address `base` of a view, `at`, when the address has a reply of its
# own: the view itself, its label, its output, or the items of an input; else `nothing`, as for its code.
function read_whole(workspace::Workspace, base::AbstractString, at::ViewAddress; columns=nothing, asked...)
    views = workspace.views
    x = at.name !== Symbol("") ? nothing : @lock views.lock viewed(views, base, at.part)
    if x !== nothing
        state = (; (found for found in pairs((; columns)) if found.second !== nothing)..., asked...)
        at.part === :code && return nothing
        at.part === :run && (code_runs!(workspace, x); return (; kind=:run, @lock(views.lock, run_status(views, x))...), false)
        at.part === :output && return (; kind=:output, output=compute_output(workspace, x, state)), false
        return read_view(workspace, x, Val(at.part); asked...), false
    end
    view, name = @lock views.lock located(views, base)
    return read_input(workspace, view_field(view, name).value; columns, asked...)
end
read_view(workspace::Workspace, x::String, ::Val{:view}; _...) =
    (; kind=:view, view=@lock(workspace.views.lock, stored(workspace, x)))
read_view(workspace::Workspace, x::String, ::Val{:label}; asked...) =
    part(view_label(@lock(workspace.views.lock, label_from(workspace.views, x)), x); asked...)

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
    walk_to(workspace, base, rest) -> (walk, found, working)

Internal. The value that the names `rest` reach from the value at the address `base`, as
[`walked`](@ref) gives it with the [`Walk`](@ref) `walk`, and whether a later value of the base is on
its way. The value at `base` is the item, the output of the view computed with the states written
last, or the value of a field of a view: what an output or a state holds, the items of an input,
which `rest` continues into by the id of an item, or the value that an input follows, such as the
output of another view.
"""
function walk_to(workspace::Workspace, base::AbstractString, rest::AbstractVector{<:AbstractString})
    walk = Walk(workspace, base)
    is_item_address(base) && return walk, walked(walk, ItemOf(item_id(base)), rest), false
    value, working = base_value(workspace, base)
    return walk, walked(walk, value, rest), working
end

# The value at `base`, the address of a value of a view, and whether a later value is on its way.
function base_value(workspace::Workspace, base::AbstractString)
    views, at = workspace.views, view_address(base)
    at === nothing && error("The workspace has no value at the address '$base'")
    if at.name === Symbol("")
        x = @lock views.lock viewed(views, base, at.part)
        x !== nothing && at.part === :code && return view_code(workspace, x), false
        x !== nothing && at.part === :run && (code_runs!(workspace, x); return @lock(views.lock, run_status(views, x)), false)
        x !== nothing && at.part === :output || error("The value at the address '$base' has no parts")
        return compute_output(workspace, x, (;)), false
    end
    view, name = @lock views.lock located(views, base)
    return field_value(workspace, base, view_field(view, name).value)
end
field_value(workspace::Workspace, base::AbstractString, ::Any) = @lock(workspace.views.lock, address_value(workspace, base)), false
field_value(workspace::Workspace, ::AbstractString, input::ViewInput) =
    (followed_value(workspace, input) === nothing ? InputItems() : workspace[input]), false

"""
    output(view::ViewHandle; state...)

The output of the view of the workspace that `view` stands for, as [`output(workspace, view)`](@ref
DataBrowserAPI.output) of its type computes it. Each state has the value written last, and
`state` gives others for this call alone. For example, a [`TreeView`](@ref) gives a part of its items as a
table, and a [`MetadataTable`](@ref) the cells of some of them:

```julia
output(workspace, TreeView(; range=101:150, sort="pulse DESC"))         # a view that no window shows
tree = visualize!(workspace, TreeView(); id="tree")
output(tree; range=101:150)                                             # with the sort and the filter of the window
```

A window reads the same output at the address `view/<view id>/output`, and gives its states in the same way.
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
# the copy, and the revision of the address `view/<x>/output`, which [`tell!`](@ref) raises when an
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
    views, address = workspace.views, string(ViewAddress(x.view_id, :output))
    return hash(argument_id(x), hash(@lock views.lock get(views.revisions, address, 0)))
end

"""
    view_output(read::OutputRead)

Internal. The function of the computation of an output: the method `output(workspace, view)` of
the view, with the id of the view known to the views that keep an order of their items (see `page`).
The error that `output` throws is kept, so that a script or a client that reads the output gets it
as `output` threw it, such as the `ArgumentError` of a sort that DuckDB cannot run.
"""
function view_output(x::OutputRead)
    views, view = x.workspace.views, x.output.view
    Base.invokelatest(applicable, output, x.workspace, view) ||
        error("A view of the type $(typeof(view)) has no output: `output(workspace, view)` has no method for it")
    try
        run() = with(() -> Base.invokelatest(output, x.workspace, view), READ_VIEW => x.output.view_id)
        found = view isa CodeView ? run() : recorded(run, x.workspace, x.output.view_id)
        ## The address of such a field would be that of the selection.
        hasproperty(found, :selection) && view_field(view, :selection) !== nothing &&
            error("The output of a $(type_name(view)) has a field 'selection', but the view has a selection of its own")
        return found
    catch error
        @lock views.lock views.thrown[x.output.view_id] = x.output.form => error
        rethrow()
    end
end

"""
    shares_output(view::AbstractView) -> Bool

Whether the workspace keeps the output of `view` and gives each reader a copy of it. The default is `true`. It is `false` for a view whose output Julia can't copy, as the figure of a plot: each call
of `output(view)` then runs the code of the view, with the present values of its [`client_states`](@ref DataBrowserAPI.client_states) too, and the host part of the view keeps the
output that its windows show (see [`Messages.jl`](Messages.md)).
"""
shares_output(::AbstractView)::Bool = true

# The code that an output runs: the type of the view and the methods of `output` that it can call.
code_roots(::AbstractProject, ::Type{<:Tuple{typeof(view_output),OutputOf{V}}}, f) where {V} =
    Any[V; collect(methods(output, Tuple{Workspace,V}))]

# Keep the output `c` of the view `x` as the latest one, and forget the oldest beyond
# `KEPT_OUTPUTS`, and those of the views that left. The bookkeeper runs it.
function keep_output!(workspace::Workspace, x::String, c::ComputationKey)::Nothing
    kept, views = workspace.views.kept, workspace.views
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
    states = [field.name for field in view_fields(view) if field.role === :state]
    for name in names
        name in states || throw(ArgumentError("A $(nameof(typeof(view))) has no state '$name': its states are $(join(states, ", "))"))
    end
    return nothing
end

# The output of the view `x` of `workspace`, with the values `given` in place of those of its states. The
# method `output` of the view gets a copy with these values. A method defined after this task started can be called too.
function compute_output(workspace::Workspace, x::AbstractString, given::NamedTuple)
    views = workspace.views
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
    views, catalog, value = workspace.views, workspace.catalog, Computation(view_output, OutputOf(x, view))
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
            thrown = @lock workspace.views.lock get(workspace.views.thrown, String(x), nothing)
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

# ## Outputs that hold a selection
#
# What is selected in a view is an item, a `Selection`, and this item alone holds it. Its id is the
# address of the output, or for a view that shares a selection, the id of that selection:
#
# ```text
#     the user selects ─────▶ write! ─┐                                             ┌─▶ the output of each view that shares it
#                                     ├─▶ Selection                                 │
#     select!(view, ids) ─────────────┤   "view/<view id>/output/selection" ────────┤
#                                     │                                             │
#     workspace[id] = Selection(ids) ─┘                                             └─▶ each input that follows it
# ```
#
# A client writes the selection in one of two forms:
#
# - for a `Selection{AbstractDataItem}`, as of a tree or a table, the ids of the items:
#   `["<item id>", "<item id>"]`;
# - for a `Selection{SubItem}`, as of a table view, the indices of the part of the data of each
#   item, one for each dimension, by the id of the item: `{"<item id>": [[3, 4, 5], ":"]}`. Each index is
#   a list of positions, `":"` for all of them, or a value with the name of its type under `type`,
#   such as `{"type": "Grafico.Within", "x": "V", "from": 0.2, "to": 0.5}`, built as `rebuilt`
#   builds it. The members of the selection are then one `SubItem` for each item:
#
# ```text
#     write!(workspace, "view/<view id>/output/selection", Dict("<item id>" => [[3, 4, 5], ":"]))
#
#     item "view/<view id>/output/selection"              Selection, members: ["view/<view id>/output/selection/<item id>"]
#     item "view/<view id>/output/selection/<item id>"    SubItem of the item at ([3, 4, 5], :), which follows the item
# ```
#
# The bookkeeper assigns these items, and a read of the output makes the written form from them
# (see `output`). `catalog.lmdb` keeps them, as it keeps every item that a script assigns. When
# the workspace has no such file, it saves the written form in `databrowser.toml` instead, and
# makes the items from it when it opens (see `restore_outputs!`).

# The selection that `view`, which has the id `x`, declares, or `nothing` when nothing can be selected in it. It has the id of the
# selection that the view shares, or else the address of the view's own. The workspace has its members.
function selection(view::AbstractView, x::AbstractString)::Union{Nothing,Selection}
    field = view_field(view, :selection)
    field !== nothing && field.value isa Selection || return nothing
    return isempty(field.value.id) ? typeof(field.value)(field_address(x, field), NO_IDS) : field.value
end
# The same for the view whose selection is at `address`, or `nothing` for another address. The caller holds the
# lock of the views, here and in the next two functions.
function selection(views::Views, address::AbstractString)::Union{Nothing,Selection}
    at = view_address(address)
    view = at === nothing || at.part !== :output || at.name !== :selection ? nothing : get(views.views, at.view, nothing)
    return view === nothing ? nothing : selection(view, at.view)
end

# The id of the view whose input is at `address`, and the view with `value` as that input, or
# `nothing` when `address` is no input. `value` is an address or a list of addresses. The caller holds the
# lock of the views.
function input_at(views::Views, address::AbstractString, value)
    at = view_address(address)
    view = at === nothing || at.part !== :input ? nothing : get(views.views, at.view, nothing)
    view === nothing && return nothing
    field = view_field(view, at.name)
    field !== nothing && field.role === :input || error("The workspace has no value at the address '$address'")
    ## Only an input that can be empty, such as those of a code view, takes `nothing`.
    input = value === nothing && Nothing <: field.type ? nothing : taken_input(value)
    return at.view, with_fields(view, [field.name === at.name ? input : field.value for field in view_fields(view)])
end
# The input that a client or a script gives as `value`.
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
        view = at === nothing || at.part === :input ? nothing : get(views.views, at.view, nothing)
        field = view === nothing ? nothing : view_field(view, at.name)
        is_item_address(base) || whole || field !== nothing && field.role === at.part ||
            throw(ArgumentError("'$address' is not the address of an item, of a value of a view, or of a file"))
    end
    return nothing
end

# Refuse the view `view`, which is to have the id `x`, when it follows the output of a view that
# follows its own, directly or through other views: the output of each would wait for the other. The
# caller holds the lock of the views.
function refuse_cycle(views::Views, x::String, view::AbstractView)::Nothing
    seen, next = Set{String}(), followed_outputs(view)
    while !isempty(next)
        other = pop!(next)
        other == x && throw(ArgumentError("The view '$x' cannot follow the output of a view that follows its own"))
        other in seen && continue
        push!(seen, other)
        found = get(views.views, other, nothing)
        found === nothing || append!(next, followed_outputs(found))
    end
    return nothing
end
# The ids of the views whose outputs the inputs of `view` follow, or whose code, which changes with the output.
followed_outputs(view::AbstractView)::Vector{String} =
    String[x for field in view_fields(view) if field.value isa ViewInput for x in map(output_of, field.value.addresses) if x !== nothing]
function output_of(address::String)::Union{Nothing,String}
    at = view_address(first(split_address(address)))
    return at !== nothing && at.part in (:output, :code) && at.name === Symbol("") ? at.view : nothing
end

# A view of the type `T` with its defaults, for a client that adds it beside views that use the
# selection with the id `x`. Each input that has no items by default follows the selection. When
# the selection holds items, each output for items shares it.
linked(workspace::Workspace, ::Type{T}, x::Union{Nothing,AbstractString}) where {T<:AbstractView} = linked(workspace, T(), x)

# A view of the view type that `viewtypes` lists as `type`, with its defaults: a `ClientView` of a type
# that a client described, or else the view that the keyword constructor of the Julia type makes.
function default_view(workspace::Workspace, type::AbstractString)::AbstractView
    described = @lock workspace.views.lock get(workspace.views.described, type, nothing)
    return described === nothing ? as_view(named(type)()) : described
end
function linked(workspace::Workspace, view::AbstractView, x::Union{Nothing,AbstractString})
    views = workspace.views
    x === nothing && return view
    parts = @lock views.lock any(found isa Selection{SubItem} && found.id == x for found in (selection(other, id) for (id, other) in views.views))
    return with_fields(view, [field.value isa ViewInput && isempty(field.value.addresses) ? ViewInput(view_address(x) === nothing ? item_address(x) : x) :
        field.value isa Selection{AbstractDataItem} && !parts ? Selection(x, String[]) : field.value
        for field in view_fields(view)])
end

# The ids of the selections that the views use, as their own or a shared one, or as an input.
function used_selections(views::Views)::Set{String}
    used = Set{String}()
    for (x, view) in views.views
        found = selection(view, x)
        found === nothing || push!(used, found.id)
        for field in view_fields(view)
            field.value isa ViewInput && union!(used, (x for x in (followed_item(views, address) for address in field.value.addresses) if x !== nothing))
        end
    end
    return used
end

# The value of the output or the state at `address`, or `missing` when it has none. The value of a
# selection is made from its items, in the form that a client writes.
# TODO: of two parts of one item, which only a script can select, the value holds one.
function address_value(workspace::Workspace, address::AbstractString)
    found = selection(workspace, address)
    found === nothing && return get(workspace.views.values, address, missing)
    found isa Selection{SubItem} || return found.members
    assigned, parts = (@atomic workspace.catalog.assigned), Dict{String,Any}()
    for x in found.members
        sub = get(assigned, x, nothing)
        sub !== nothing && sub.f === SubItem && (parts[sub.args[2].id] = Any[written(i) for i in sub.args[3]])
    end
    return parts
end

# The selection with the id `x`, or that of the view whose selection has the address `x`, with its members; or `nothing` when `x` is
# neither. The members stay the same vector until they change, which `tell!` and the orders of the tables count on,
# so only a copy leaves the workspace.
function selection(workspace::Workspace, x::AbstractString)::Union{Nothing,Selection}
    found = @lock workspace.views.lock selection(workspace.views, x)
    made = get((@atomic workspace.catalog.assigned), found === nothing ? x : found.id, nothing)
    members = made !== nothing && made.f === Selection ? made.args[2] : nothing
    found === nothing || return typeof(found)(found.id, something(members, NO_IDS))
    return members === nothing ? nothing : Selection(x, members)
end

# An index as Julia takes it, from what a client writes, and back.
index(x::AbstractString) = x == ":" ? Colon() : error("An index is a list of positions, \":\" or a value with a type, not \"$x\"")
index(x::AbstractVector) = Int[i for i in x]
index(x::AbstractDict) = rebuilt(x)
written(::Colon) = ":"
written(x::AbstractVector{<:Integer}) = collect(Int, x)
written(x) = stored(x)

# The value that a client writes to a selection, as `assign_selection!` takes it.
picked(::Selection{AbstractDataItem}, value)::Vector{String} = convert(Vector{String}, value)
picked(::Selection{SubItem}, value)::Dict{String,Tuple} = Dict{String,Tuple}(x => Tuple(index.(indices)) for (x, indices) in value)

# Make `members` the members of the selection with the id `x`: ids, or for each item, the indices of
# a part of its data. The subitems that an earlier call made for the selection leave with it. The
# bookkeeper runs these functions.
function assign_selection!(workspace::Workspace, x::String, members::Vector{String})::Nothing
    before = filter(startswith("$x/"), item_ids(workspace, x))
    assign!(workspace, x, Computation(Selection, x, members))
    foreach(sub -> unassign!(workspace, sub), setdiff(before, members))
    reselected!(workspace, x)
    return nothing
end
assign_selection!(workspace::Workspace, x::String, parts::Dict{String,Tuple})::Nothing =
    assign_selection!(workspace, x, Dict{String,Computation}("$x/$parent" => Computation(SubItem, "$x/$parent", Latest(parent), indices) for (parent, indices) in parts))
# The computations give the members, by their ids.
function assign_selection!(workspace::Workspace, x::String, made::Dict{String,Computation})::Nothing
    ## Each member is made ahead of background work, so that the windows that show the parent of a subitem highlight it.
    for (member, value) in made
        request!(workspace.catalog, assign!(workspace, member, value), INTERACTIVE)
    end
    return assign_selection!(workspace, x, collect(String, keys(made)))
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

# Give a new revision to each output whose selection has the id `x`, or holds the subitem `x`, and
# to its view. The bookkeeper runs it after each change of an assigned item.
function reselected!(workspace::Workspace, x::AbstractString)::Nothing
    views = workspace.views
    @lock views.lock for (id, view) in views.views
        found = selection(view, id)
        found === nothing && continue
        found.id == x || found isa Selection{SubItem} && x in selection(workspace, found.id).members || continue
        for address in (string(ViewAddress(id, :output, :selection)), string(ViewAddress(id, :view)))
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
    used, lost = @lock workspace.views.lock used_selections(workspace.views), first.(workspace.views.lost)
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
    views = workspace.views
    for (x, view) in views.views
        found, address = selection(view, x), string(ViewAddress(x, :output, :selection))
        found !== nothing && haskey(views.values, address) || continue
        try
            assign_selection!(workspace, found.id, picked(found, pop!(views.values, address)))
        catch error
            @warn "The selection of the view '$x' cannot be made: it is dropped" exception = error
        end
    end
    return nothing
end

"""
    selection(view::ViewHandle) -> Selection

What is selected in `view`, as a [`Selection`](@ref), whose `members` are the ids of the selected
items, or of the selected parts of their data. `workspace[members(selection(view))]` gives the
table of them. A view that takes `selection(view)` follows it as it changes, as an input, or shares
it, as its own selection:

```julia
view = views(workspace)["<view id>"]
visualize!(workspace, <view type>(; items="view/<view id>/output/selection"); id="<id of another view>")    # shows what is selected in `view`
visualize!(workspace, <view type>(; selection=selection(view)); id="<id of another view>")           # selects together with `view`
```

It throws when nothing can be selected in the view, as in a code view.
"""
function selection(view::ViewHandle)::Selection
    (; workspace, id) = view
    found = selection(workspace, string(ViewAddress(id, :output, :selection)))
    found === nothing || return copy(found)
    error((@lock workspace.views.lock haskey(workspace.views.views, id)) ? "Nothing can be selected in the view '$id'" : "The workspace has no view with the id '$id'")
end

"""
    select!(view::ViewHandle, ids)
    select!(view::ViewHandle, parts)
    select!(view::ViewHandle, items)

Select the items with the ids `ids` in `view`, in place of what was selected, or in a view that
selects parts of the data of items, such as a [`TableView`](@ref), the `parts`, each made by
`view(item, indices...)`. Such a view can also select `items` that it made itself, such as a table of the points in a plot. The workspace then keeps a copy of each
one as `<selection id>/<item id>`, which [`reconstruct`](@ref DataBrowserAPI.reconstruct) makes, for as long as it is selected. An empty list clears the
selection. Every view that shares the selection or follows it changes too.

```julia
select!(views(workspace)["<view id>"], ["<item id>", "<item id>"])
select!(views(workspace)["<view id>"], [view(workspace["<item id>"], 3:5, :)])    # rows 3 to 5 of a table
```

When `select!` returns, [`selection`](@ref) gives what it selected.
"""
function select!(view::ViewHandle, ids::AbstractVector{<:AbstractString})::Nothing
    (; workspace), found = view, selection(view)
    unknown = filter(x -> !haskey(workspace, x), ids)
    isempty(unknown) || error("The workspace has no item with the id(s) ", join(unknown, ", "))
    onbookkeeper(() -> assign_selection!(workspace, found.id, collect(String, ids)), workspace)
    return nothing
end
function select!(view::ViewHandle, parts::AbstractVector{<:SubItem})::Nothing
    (; workspace), found = view, selection(view)
    found isa Selection{SubItem} || error("The view '$(view.id)' selects items: give their ids")
    allunique(parent.(parts)) || error("A view selects one part of each item")
    onbookkeeper(() -> assign_selection!(workspace, found.id, Dict{String,Tuple}(parent(sub) => sub.indices for sub in parts)), workspace)
    return nothing
end
function select!(view::ViewHandle, items::AbstractVector{<:AbstractDataItem})::Nothing
    (; workspace), found = view, selection(view)
    found isa Selection{SubItem} || error("The view '$(view.id)' selects items: give their ids")
    allunique(id.(items)) || error("Two of the items have the same id")
    made = Dict{String,Computation}()
    for item in items
        x = "$(found.id)/$(id(item))"
        made[x] = Computation(copy_item, x, item)
    end
    onbookkeeper(() -> assign_selection!(workspace, found.id, made), workspace)
    return nothing
end

copy_item(x::String, item::AbstractDataItem) = reconstruct(typeof(item), x, data(item), Dict{Symbol,Any}(metadata(item)))

"""
    write!(workspace, address, value)

Make `value` the value of the selection or the state at `address`, with a new revision. `write!`
returns at once: the subscribers of the address, and of each input that follows it, are called
afterwards, and the value reaches the file `databrowser.toml` within about a second. A state takes
`value` made into the type of its field, as `StructUtils.make` makes it, with a pair as a list of
its two values: `["label", false]` for `:label => false`.

The selection of a view, a [`Selection`](@ref), takes the ids of the selected items, or for parts of their data, a list
of indices for the id of each item:

```julia
write!(workspace, "view/<view id>/output/selection", ["<item id>", "<item id>"])
write!(workspace, "view/<view id>/output/selection", Dict("<item id>" => [[3, 4, 5], ":"]))    # rows 3 to 5 of a table
```

An index is a list of positions, `":"` for all of them, or a value with the name of its type under
`type`. Each part becomes a subitem, `view(workspace["<item id>"], [3, 4, 5], :)` here, which follows
the latest version of its item. The workspace makes the change of the selection shortly after
`write!` returns. In a script, [`select!`](@ref) waits for it.

A write to an input chooses what the view shows, by its address (see [`ViewInput`](@ref)):

```julia
write!(workspace, "view/<view id>/input/items", "view/<another view id>/output/selection")    # what the user selects there
write!(workspace, "view/<view id>/input/items", ["item/<item id>", "item/<item id>"])   # always these two items
```

A write to an address that continues into a state, by a key of a dictionary, changes that entry
alone, and `nothing` removes it:

```julia
write!(workspace, "view/<view id>/state/views/Matrix{Float64}", ImageView())    # a `SmartView` shows each matrix as an image
write!(workspace, "view/<view id>/state/views/Matrix{Float64}", nothing)
```

    write!(workspace, "client/<client name>/<setting>", value)

Make `value` the setting `<setting>` of the client `<client name>`. A client chooses its name and the
names of its settings, and `value` is any value that JSON can hold: dictionaries, vectors, strings and
numbers. The workspace keeps the value as it is, gives it revisions and subscribers as it does for
an output, and [`read`](@ref read(::Workspace, ::AbstractString)) returns it as JSON text. In
`databrowser.toml`, each client has a section with its settings. TOML has no null, so the workspace
leaves out each `nothing` when it saves a setting.

For example, DataBrowserLive keeps its layout, which windows it shows and where, in the setting
`layout`. This layout has one window, which shows one view:

```julia
write!(workspace, "client/DataBrowserLive/layout", (; id="w-<view id>", view="<view id>"))
```

    write!(workspace, "view/<view id>/messages", Dict("type" => type, "fields" => fields))

Send the view `<id>` a message, as [`send`](@ref) does: with the type `"Run"` and an empty dictionary, it is `Run()`.

    write!(workspace, "file/<path>", text)
    write!(workspace, "file/<path>", (; version, first, last, new, trial=false))

Replace the text of a file of the project, or only its characters from `first` to `last`, with `new`. `version`
is the version of the file in which these characters were counted, as a read of the file gives it, and the write fails if the file has changed since. With `trial=true`, the
functions of the project run with the new value of a constant for now, and the file stays as it is (see [`Constants.jl`](Constants.md)). The output of a
[`CodeView`](@ref) gives the parts of the code that a view can change, with their places.

    write!(workspace, "config", settings)

Change the `settings` of the project, a dictionary such as `Dict("cache_memory_limit" => "2 GB")`, as
a client does. A script sets them at `workspace.config` (see [`ProjectConfig`](@ref)).

    write!(workspace, "modules", Dict("<name>" => false))

Switch modules off or on (see [`modules`](@ref)).
"""
function write!(workspace::Workspace, address::AbstractString, value)::Nothing
    address == "modules" && return write_modules!(workspace, value)
    address == "config" && return foreach(((name, x),) -> setproperty!(workspace.config, Symbol(name), x), pairs(value))
    file = file_address(address)
    file === nothing || return write_file(workspace, file, value)
    setting = client_setting(address)
    setting === nothing || return write_setting!(workspace, setting, value)
    base, rest = split_address(address)
    isempty(rest) || return write_piece!(workspace, base, rest, value)
    views = workspace.views
    found = @lock views.lock viewed(views, address, :messages)
    found === nothing || return (without_client(window -> write!(window, address, value), workspace, found); nothing)
    ## The bookkeeper changes a selection, and gives its outputs their revisions. The value is
    ## checked first.
    found = @lock views.lock selection(views, address)
    if found !== nothing
        members = picked(found, value)
        return post!(() -> assign_selection!(workspace, found.id, members), workspace)
    end
    ## A new input replaces the view with one that takes its items from there.
    inputted = @lock views.lock input_at(views, address, value)
    if inputted !== nothing
        x, view = inputted
        visualize!(workspace, view; id=x, replace=true)
        return nothing
    end
    ## The view whose state `address` is, and for a state, what gave its label before and after
    ## the write: a label can follow the states.
    stated = relabeled = nothing
    @lock views.lock begin
        if viewed(views, address, :label) !== nothing
            ## The label is part of the table `views`, which so has a new revision too.
            isempty(value) ? delete!(views.values, address) : (views.values[address] = String(value))
            raise!(views, "views")
        else
            view, name = located(views, address)
            field, x = view_field(view, name), view_address(address).view
            before = label_from(views, x)
            views.values[address] = taken_state(field.type, value)
            stated, relabeled = view, (x, before, label_from(views, x))
            is_client_state(view, name) || raise_output!(workspace, x)
        end
        raise!(views, address)
        ## The view as a whole changes with each of its values.
        raise!(views, string(ViewAddress(view_address(address).view, :view)))
        views.unsaved = true
    end
    ## The table `views` holds the label, so a changed label gives it a new revision.
    if relabeled !== nothing
        x, before, after = relabeled
        view_label(before, x) == view_label(after, x) || @lock views.lock raise!(views, "views")
    end
    stated === nothing || stated!(workspace, view_address(address).view, stated)
    notify(views.event)
    notify(views.changed)
    return nothing
end

function write_setting!(workspace::Workspace, setting::ClientSetting, value)::Nothing
    views, address = workspace.views, string(setting)
    @lock views.lock begin
        views.values[address] = value
        raise!(views, address)
        views.unsaved = true
    end
    notify(views.event)
    notify(views.changed)
    return nothing
end

# Write `value` to the piece `rest` of the state at `base`, as a write of the whole state with that
# piece changed.
function write_piece!(workspace::Workspace, base::AbstractString, rest::Vector{String}, value)::Nothing
    views = workspace.views
    whole = @lock views.lock begin
        view, name = located(views, base)
        view_field(view, name).role === :state || error("A write to a piece of a value takes a state, and '$base' is none")
        copy_state(views.values[base])
    end
    return write!(workspace, base, with_piece(whole, rest, value))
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
    views = workspace.views
    @atomic workspace.cache_limit = byte_count(workspace.config.cache_memory_limit)
    @atomic workspace.items.row_byte_limit = byte_count(workspace.config.store_write_memory_limit, Val(:store_write_memory_limit))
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
current_view(workspace::Workspace, x::AbstractString)::AbstractView = @lock workspace.views.lock current_view(workspace.views, x)

# The view `x` with the current value of each of its states. Under the lock of `views`.
function current_view(views::Views, x::AbstractString)::AbstractView
    return with_states(field -> get(views.values, field_address(x, field), field.value), views.views[x])
end

# What the label of the view `x` comes from: the label written to its address `view/<x>/label`, or
# else the view with its current states, which `DataBrowserAPI.label` names. Under the lock of
# `views`.
function label_from(views::Views, x::AbstractString)::Union{String,AbstractView}
    written = get(views.values, string(ViewAddress(x, :label)), nothing)
    return written === nothing ? current_view(views, x) : written
end

# The kind of `view`. A view that only stands in the code, or whose module is off, has no method of `kind`: its type is its kind.
kind_name(view::AbstractView)::String = String(Base.invokelatest(hasmethod, kind, Tuple{Type{typeof(view)}}) ? Base.invokelatest(kind, view) : nameof(typeof(view)))
kind_name(view::ClientView)::String = String(kind(view))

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

"""
    stated!(workspace, id, view)

Internal. Let the view `view`, which `workspace` holds under `id`, follow its states:
[`visualize!`](@ref) calls it when it adds the view, and [`write!`](@ref) after each write to one of
its states. A view type defines a method when its states start work in the workspace, as a
[`TreeView`](@ref) does; the default follows the files of the inputs (see [`Files.jl`](Files.md)).
"""
stated!(workspace::Workspace, ::AbstractString, view::AbstractView)::Nothing = foreach(file -> follow_file(workspace, file), followed_files(view))
# The addresses of the files of the project that the inputs of `view` follow.
followed_files(view::AbstractView) = String[file for field in view_fields(view) if field.value isa ViewInput
    for file in map(file_address, field.value.addresses) if file !== nothing]

# ## Keeping the views in a file
#
# The views live in `databrowser.toml`, the file of the settings of the workspace, in the folder of
# the workspace, next to `tags.txt`. The file has one table for each project, by its name. That
# table holds the ids of the views in their order, the settings of the project that differ from those
# that its code gives (see `Config.jl`), one table for each client with its settings, at
# `[<project name>.clients.<client name>]`, and one table for each view. The table of a view holds its
# label, when it has one, and the view as it was declared, with the name of its type and the fields
# that differ from the defaults of the type. It also holds the value written last to
# each output, and to each state whose value differs from the declared one. A value that was never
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
# [wafers.views.metadata1]
# label = "Wafers"
#
# [wafers.views.metadata1.view]
# type = "DataBrowserCore.MetadataTable"
# columns = ["thickness", "date"]
#
# [wafers.views.metadata1.output]        # without a catalog, which otherwise keeps the selection
# selection = ["w1"]
#
# [wafers.views.metadata1.state]
# range = [11, 110]
# ```
#
# A workspace reads the file when it opens. `visualize!` and `write!` only mark the views as
# changed, and the task `save!` writes the file afterwards, so a value that changes 60 times a
# second, such as a scroll position, costs one write of the file each second. When a write fails, as
# when the disk is full, the workspace tries again each second. A workspace also writes the file when
# it closes.
#
# TODO: a value comes back from the file as TOML gives it: a state as the type of its field, and an
# output as lists, tables, strings and numbers. Give each output a type.
# TODO: TOML has no null: an output and a setting of a client keep a list without the `nothing` that it held.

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
# A selection is its id: that of the selection that the view shares, or "" for its own.
stored(selection::Selection) = selection.id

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

# The view that `entry` keeps, in the form that `stored(views, x)` gives, with the value of each of
# its states and outputs and of its label, by the part and the name of its `ViewAddress`, such as
# `(:state, :first)` or `(:label, Symbol(""))`; `nothing` when the type of the view is not defined. The code decides which views can exist, and
# `entry` gives their settings. A setting that cannot be read, such as a field that `entry` lacks, a
# value of another type, takes the value that the keyword
# constructor of the type gives, with a warning that names `whose`, the view and where it comes
# from. After such a repair, the views are marked as changed, so the workspace writes the file again.
function restored(views::Views, entry::AbstractDict, whose::AbstractString)
    declared = get(entry, "view", Dict{String,Any}())
    haskey(declared, "described") && return restored_described(views, entry, declared["described"])
    T = try
        named(declared["type"])
    catch
        nothing
    end
    T isa DataType && (T <: AbstractView || T <: AbstractDataView) && isconcretetype(T) && hasmethod(T, Tuple{}) || return nothing
    defaults = as_view(T())
    ## The value of the field `name`, of type `F`, from what `entry` keeps, or `default`.
    function setting(name, F, saved, default)
        try
            F <: Selection && return F(saved, String[])
            role(F) === :input && return convert(ViewInput, saved)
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
    for name in setdiff(keys(declared), ["type", (String(field.name) for field in fields)...])
        @warn "The setting '$name' of $whose is left out: the type $T has no such field"
        views.unsaved = true
    end
    ## The file leaves out a field that can hold `nothing` when it holds `nothing`, and any other
    ## field when it holds its default.
    view = with_fields(defaults, [haskey(declared, String(field.name)) ? setting(field.name, field.type, declared[String(field.name)], field.value) :
        Nothing <: field.type ? nothing : field.value for field in fields])
    ## Each state takes the type of its field again, and the value of its field when it was never
    ## written.
    values, written, outputs = Dict{Tuple{Symbol,Symbol},Any}(), get(entry, "state", Dict()), get(entry, "output", Dict())
    for field in view_fields(view)
        if field.role === :state
            values[(:state, field.name)] = haskey(written, String(field.name)) ?
                setting(field.name, field.type, written[String(field.name)], field.value) : field.value
        elseif field.role === :output && haskey(outputs, String(field.name))
            values[(:output, field.name)] = outputs[String(field.name)]
        end
    end
    haskey(entry, "label") && (values[(:label, Symbol(""))] = entry["label"])
    haskey(entry, "start") && (values[(:start, Symbol(""))] = entry["start"])
    get(entry, "run", "") in MODES && (values[(:run, Symbol(""))] = entry["run"])
    return view, values
end

# A view of the type that a client described under the name `type`, from what `entry` keeps, as
# `restored` gives it, or `nothing` while no client has described that type. A state that `entry`
# does not keep takes its starting value.
function restored_described(views::Views, entry::AbstractDict, type::AbstractString)
    view = get(views.described, type, nothing)
    view === nothing && return nothing
    values, written = Dict{Tuple{Symbol,Symbol},Any}(), get(entry, "state", Dict())
    for (name, value) in view.states
        values[(:state, name)] = get(written, String(name), value)
    end
    haskey(entry, "label") && (values[(:label, Symbol(""))] = entry["label"])
    return view, values
end

# The views of `project` in the `databrowser.toml` of `folder`, with their values. Their revisions
# start again from 0: a client of the earlier session saw them, and the clients of this one read each
# address at its first revision.
# A view whose type is not defined, such as one of a package that is not loaded yet, does not open:
# its entry stays in the file until a view with its id replaces it, or until `unvisualize!` removes
# it. A client describes the types of its mods after it connects, and their views open then.
function Views(project::AbstractProject, folder::String)
    views = Views(ReentrantLock(), Dict{String,AbstractView}(), String[], Dict{String,Any}(), Dict{String,Int}(),
        Dict{String,Vector{Subscription}}(), Any[], Dict{String,Set{IdKey}}(), Pair{String,Any}[], Dict{String,String}(), false, false, nothing => ComputationKey[], Wake(), Base.Event(true), false, Dict{String,FileWatching.FolderMonitor}(),
        Dict{String,AbstractView}(), 0, Dict{String,Vector{ComputationKey}}(), Dict{String,Pair{String,Any}}(), Dict{String,Vector{String}}(), Dict{String,Tuple{Int,Any}}(),
        Dict{String,@NamedTuple{text::String, tried::String, used::Float64}}(), Set{String}(), Dict{String,ViewRuns}(), Dict{String,Any}(), WatchedRuns(), 0)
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
                @warn "Could not open the saved view '$x': its type, $(get(declared, "type", "which $path does not name")), is not defined. If a package defines it, load that package before you open the workspace. If you no longer need the view, remove it with `unvisualize!(workspace, \"$x\")`."
            push!(views.lost, x => entry)
            continue
        end
        view, values = found
        haskey(values, (:start, Symbol(""))) && (views.starts[x] = pop!(values, (:start, Symbol(""))))
        for ((part, name), value) in values
            views.values[string(ViewAddress(x, part, name))] = value
        end
        views.views[x] = view
        push!(views.order, x)
    end
    ## `save!` writes the repaired file once the workspace runs.
    views.unsaved && notify(views.changed)
    return views
end

# The view `x` as saved in `databrowser.toml`: a table with the view as it was declared under
# `view`, without the fields that hold the defaults of its type, its label, and the value written
# last to each output, and to each state whose value differs from the declared one, under `output`
# and `state`. A value that was never written has no key. Without `selections`, the view has no
# values of its selections. The caller holds the lock of the views.
function stored(workspace::Workspace, x::AbstractString; selections::Bool=true)::Dict{String,Any}
    views = workspace.views
    view = views.views[x]
    declared = stored(view)
    ## The file leaves out a field that holds the default of its type. A field that can hold
    ## `nothing` stays, since the file leaves it out when it holds `nothing`, and a view of a type
    ## without a constructor that takes no arguments keeps every field.
    T = typeof(view) <: OnItems ? typeof(view.view) : typeof(view)
    defaults = hasmethod(T, Tuple{}) ? stored(as_view(T())) : Dict{String,Any}()
    nullable(name) = any(S -> hasfield(S, Symbol(name)) && Nothing <: fieldtype(S, Symbol(name)), (typeof(view), T))
    entry = Dict{String,Any}("view" => filter(((name, value),) -> name == "type" || nullable(name) || get(defaults, name, nothing) != value, declared))
    label = string(ViewAddress(x, :label))
    haskey(views.values, label) && (entry["label"] = views.values[label])
    haskey(views.starts, x) && (entry["start"] = views.starts[x])
    haskey(views.values, string(ViewAddress(x, :run))) && (entry["run"] = views.values[string(ViewAddress(x, :run))])
    for field in view_fields(view)
        part, address = String(field.role), field_address(x, field)
        field.type <: Selection && !selections && continue
        saved = stored(address_value(workspace, address))
        (saved === nothing || saved === missing || field.role === :state && saved == stored(field.value)) && continue
        get!(Dict{String,Any}, entry, part)[String(field.name)] = saved
    end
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
