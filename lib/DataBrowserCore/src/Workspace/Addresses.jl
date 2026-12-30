# # Reading and writing a workspace by address
#
# A workspace holds its views, its items, its files and its tags under the properties `views`, `items`, `files` and `tags`, each a
# dictionary (see [`Contents`](@ref)). An *address* is the same path as one text, with a `/` in place of each step, as the path of a
# file. So these two lines give the same view:
#
# ```julia
# workspace.views["<view id>"]
# workspace["views/<view id>"]
# ```
#
# An address can continue into the value, and it can come from elsewhere, such as from `databrowser.toml`, from an input of a view or
# from a client. An assignment to an address changes the value there. In an address, an id with a `/` writes it as `%2F`, since each
# `/` starts a new word: the item `lab/run 1` has the address `items/lab%2Frun 1`. The dictionaries take the id as it is.
#
# | Address | Value | Assign to it |
# |:---|:---|:---|
# | `views/<view id>` | the view, a [`ViewHandle`](@ref) | a view, or a view as saved in `databrowser.toml` |
# | `views/<view id>/input/<input>` | the items or the value that the input follows | the address to follow, or a list of addresses of items |
# | `views/<view id>/state/<field>` | the state | a value of the type of the field, or an `Address` to follow |
# | `views/<view id>/state/label` | its label | a text, or `""` for the label that its type gives |
# | `views/<view id>/state/selection` | what the user picked | ids of items, parts that `view(item, indices...)` gives, what [`selected`](@ref DataBrowserAPI.selected) takes for the view, or the `Address` of the selection of another view |
# | `views/<view id>/output` | what the view shows, as [`output`](@ref) computes it | |
# | `views/<view id>/output/selection` | what belongs to the pick of the user, a [`Selection`](@ref) | |
# | `views/<view id>/code` | the code that makes the output | the code of this view alone: a function, its text, the `Address` of a file, or a list of these; for a type with a field `code`, such as a `GraficoView`, a value of that field |
# | `items/<item id>` | the item | `view(item, indices...)` |
# | `items/<item id>/data` | its data | |
# | `items/<item id>/metadata`, `…/label`, `…/type`, `…/source`, `…/groups`, `…/readiness`, `…/failure`, `…/subitems` | what the workspace knows about it, without its data | |
# | `items/<item id>/tags` | the names of its tags | a list of names |
# | `files/<path>` | the text of a file of the project, or the names in a folder | a text |
# | `tags/<tag name>` | the [`Tag`](@ref) | a `Tag` |
# | `tags/<tag name>/items` | the ids of its items | a list of ids |
# | `clients/<client name>/<setting>` | a setting of a client, such as its layout | any value that JSON can hold |
# | `modules/<module name>` | whether the module is on | `true` or `false` |
# | `config/<setting>` | a setting of the [`ProjectConfig`](@ref) | a value of the setting |
# | `status`, `errors`, `commands` | what `workspace.status`, `workspace.errors` and `workspace.commands` give | |
#
# ## Each word is one step
#
# `workspace[address]` starts at the workspace and takes one step for each word: `entered` gives what a word leads to, by the type of
# the value before it. A step gives a value, or something that stands for a value that nothing has asked for yet, such as an
# [`ItemOf`](@ref). At the end, `reached` gives the value itself. So the label of an item needs no data, and the selection of a view
# does not compute the output of the view:
#
# ```text
#     workspace["views/<view id>/output/selection"]
#
#     workspace ─ views ─▶ Contents{:views} ─ <view id> ─▶ ViewHandle ─ output ─▶ ViewAddress(…, :output) ─ selection ─▶ ViewAddress(…, :selection)
#                                                                                                                             │ reached
#                                                                                                                             ▼
#                                                                                                                         Selection
# ```
#
# After the last such step, each word names a part of a plain value, as `field` finds it ([`Values.jl`](Values.md)). A client reads
# through the same steps, but never waits for an item (see [`Walk`](@ref)).
#
# An assignment takes these steps for all words but the last, and calls `change!(workspace, parent, word, value)`, which has a method
# for each type of `parent` that can change.

"""
    Walk(workspace, base=nothing)

Internal. A read on its way from the workspace to the value at an address, word by word (see [`walked`](@ref)). With the address
`base`, whose revision a client follows, the walk never waits for the data of an item: the data loads meanwhile, and `base` gets a new
revision when it is there. Without `base`, it waits, as a script does.

`pinned` holds, for each item whose data the walk reached, its id, the revision of the item that it read, and the data view that shows
it. The value that the walk reaches after these follows from them and the names alone, so a subscriber of the address compares them to
see whether the value changed (see [`subscribe`](@ref)).
"""
struct Walk
    workspace::Workspace
    base::Union{Nothing,String}
    pinned::Vector{Any}
end
Walk(workspace::Workspace, base=nothing) = Walk(workspace, base, Any[])
waits(walk::Walk)::Bool = walk.base === nothing

"""
    walked(walk, value, names) -> Union{Nothing,Some}

Internal. The value that `names` reach from `value`, or `nothing` while a value on the way, such as the data of an item, loads.
"""
function walked(walk::Walk, value, names)
    for name in names
        found = entered(walk, value, name)
        found === nothing && return nothing
        value = something(found)
    end
    return reached(walk, value)
end
# What `name` leads to in `value`, or `nothing` while `value` loads.
function entered(walk::Walk, value, name::AbstractString)
    found = reached(walk, value)
    return found === nothing ? nothing : Some(field(something(found), name))
end
# The value that `value` stands for, or `nothing` while it loads. Most values stand for themselves.
reached(::Walk, value) = Some(value)
# What a script gets for `value`, where its address ends.
resolved(value) = value

# The words of `address`, each in its plain form. A path of a file stands in an address as it is.
address_words(address::AbstractString)::Vector{String} =
    (words = split(address, '/'; keepempty=false); startswith(address, "files/") ? words : unescape_word.(words))

"""
    workspace[address]
    workspace[address] = value

The value at `address`, such as `workspace["views/<view id>/state/<field>"]`, or a new value there. The table above lists the
addresses.
"""
Base.getindex(workspace::Workspace, address::AbstractString) = resolved(something(walked(Walk(workspace), workspace, address_words(address))))
Base.getindex(contents::Contents, name::AbstractString) = resolved(something(reached(Walk(contents.workspace), field(contents, name))))

function Base.setindex!(workspace::Workspace, value, address::AbstractString)
    base, rest = split_address(address)
    at = view_address(base)
    if !isempty(rest) && at !== nothing
        write_piece!(workspace, base, rest, value)
    else
        parent, name = parent_of(workspace, address)
        change!(workspace, parent, name, value)
    end
    return workspace
end
Base.setindex!(contents::Contents, value, name::AbstractString) = (change!(contents.workspace, contents, name, value); contents)
change!(::Workspace, parent, name, value) = error("'$name' cannot be set to a value of the type $(typeof(value))")

"""
    delete!(workspace, address)

Remove the view, the tag or the assigned item at `address`, such as `"views/<view id>"`, as `delete!(workspace.views, "<view id>")` does.
A selection of the view stays while another view shares or follows it.
"""
Base.delete!(workspace::Workspace, address::AbstractString) = (delete!(parent_of(workspace, address)...); workspace)

# What holds the value at `address`, and the last word of `address`, which names the value in it.
function parent_of(workspace::Workspace, address::AbstractString)
    words, walk = address_words(address), Walk(workspace)
    isempty(words) && error("The address is empty")
    return foldl((value, name) -> something(entered(walk, value, name)), words[1:end-1]; init=workspace), last(words)
end

"""
    haskey(workspace, address) -> Bool

Whether the workspace has a value at `address`. For example, a script adds a view only when the workspace does not have it yet, so that
the view keeps what the user changed in it:

```julia
haskey(workspace, "views/<view id>") || (workspace["views/<view id>"] = view)
```
"""
function Base.haskey(workspace::Workspace, address::AbstractString)::Bool
    walk, value = Walk(workspace), workspace
    for name in address_words(address)
        has(walk, value, name) || return false
        value = something(entered(walk, value, name))
    end
    return true
end
has(::Walk, contents::Contents, name) = haskey(contents, name)
has(walk::Walk, value, name) = name in next_words(walk, value)

# The words that can follow an address that leads to `value`, for `haskey`. Only a word below the output of a view or the data of an item
# needs that value, and computes or loads it.
next_words(walk::Walk, value) = String[string(name) for name in part_names(something(reached(walk, value)))]
part_names(value) = propertynames(value)
part_names(value::AbstractDict) = keys(value)
part_names(value::AbstractArray) = Tables.istable(value) ? Tables.columnnames(Tables.columns(value)) : eachindex(value)
part_names(::Union{AbstractString,Number,Symbol}) = ()
next_words(::Walk, contents::Contents) = keys(contents)

# The words that can follow `address`, each as an address writes it, for Tab in the REPL.
function next_words(workspace::Workspace, address::AbstractString)::Vector{String}
    walk = Walk(workspace)
    value = foldl((value, name) -> something(entered(walk, value, name)), address_words(address); init=workspace)
    return startswith(address, "files") ? next_words(walk, value) : escape_word.(next_words(walk, value))
end

field(workspace::Workspace, name::AbstractString) = Symbol(name) in propertynames(workspace) ? getproperty(workspace, Symbol(name)) :
    name in FIXED_ADDRESSES ? read_address(workspace, Val(Symbol(name))).table : error("The workspace has nothing at the address '$name'")

# ## The dictionaries
Base.haskey(contents::Contents, name::AbstractString)::Bool = name in keys(contents)
Base.get(contents::Contents, name::AbstractString, default) = haskey(contents, name) ? contents[name] : default
Base.length(contents::Contents)::Int = length(keys(contents))
Base.iterate(contents::Contents, (names, n)=(keys(contents), 1)) = n > length(names) ? nothing : (names[n] => contents[names[n]], (names, n + 1))

# In the REPL, a dictionary shows its first names, and loads no item for that.
Base.show(io::IO, contents::Contents{name}) where {name} = print(io, "workspace.", name, " (", length(contents), ")")
function Base.show(io::IO, ::MIME"text/plain", contents::Contents{name}) where {name}
    names = keys(contents)
    print(io, length(names), " ", length(names) == 1 ? chop(String(name)) : name, isempty(names) ? "" : ":")
    foreach(x -> print(io, "\n  ", repr(x)), first(names, 20))
    length(names) > 20 && print(io, "\n  …")
end

# ## The items
"""
    ItemOf(id)

Internal. The item `id` on the way of a [`Walk`](@ref). It loads only when the walk needs the item itself or its data.
"""
struct ItemOf
    id::String
end
function field(items_of::Contents{:items}, x::AbstractString)
    haskey(items_of, x) || throw(KeyError(x))
    return ItemOf(x)
end
function reached(walk::Walk, x::ItemOf)
    found = item_of(walk, x.id)
    found === nothing && return nothing
    (item, at) = something(found)
    push!(walk.pinned, (x.id, at))
    return Some(item)
end
# The item `x` with its revision, or `nothing` while it loads.
item_of(walk::Walk, x::String) = waits(walk) ? Some((only(walk.workspace.items[[x]]), 0)) : loaded(walk.workspace, walk.base, x)

# What the workspace knows about an item without its data, by the word that follows the address of the item.
const ITEM_PARTS = (; metadata, label, type=valuetype, source=source_item_id, groups, readiness, failure, subitems=(_, x) -> SubitemsOf(x),
    tags=(workspace, x) -> String[tag.name for tag in tags(tag_state(workspace), x)])
# The subitems of an item, which need no data.
struct SubitemsOf
    id::String
end
reached(walk::Walk, x::SubitemsOf) = Some(Subitems(subitems(walk.workspace, x.id).subitems))
resolved(x::Subitems) = x.subitems
entered(walk::Walk, x::ItemOf, name::AbstractString) =
    haskey(ITEM_PARTS, Symbol(name)) ? Some(ITEM_PARTS[Symbol(name)](walk.workspace, x.id)) : invoke(entered, Tuple{Walk,Any,AbstractString}, walk, x, name)
next_words(::Walk, ::ItemOf) = ["data", map(String, keys(ITEM_PARTS))...]

# ## The views
Base.keys(views_of::Contents{:views})::Vector{String} = @lock views_of.workspace.view_table.lock copy(views_of.workspace.view_table.order)
function field(views_of::Contents{:views}, x::AbstractString)
    haskey(views_of, x) || error("The workspace has no view with the id '$x'")
    return ViewHandle(views_of.workspace, x)
end
const VIEW_PARTS = (:output, :input, :state, :code, :run, :messages)
next_words(::Walk, ::ViewHandle) = String[String(part) for part in VIEW_PARTS]
field(view::ViewHandle, name::AbstractString) = Symbol(name) in VIEW_PARTS ? ViewAddress(view.id, Symbol(name)) : error("A view has no '$name'")

function next_words(walk::Walk, at::ViewAddress)
    at.part in (:input, :state) && at.name === Symbol("") && return field_names(walk.workspace, at)
    words = next_words(walk, value_at(walk, at))
    return is_output(at) ? ["selection"; "failed"; words] : words
end
# The selection and the items that failed are parts of the output that need no other part of it.
has(walk::Walk, at::ViewAddress, name) = is_output(at) && name in ("selection", "failed") || name in next_words(walk, at)
is_output(at::ViewAddress)::Bool = at == ViewAddress(at.view, :output)
field_names(workspace::Workspace, at::ViewAddress) = String[String(field.name) for field in view_fields(declared(workspace, at.view)) if field.role in (at.part === :input ? (:input,) : (:state, :drawing, :selection, :label))]
entered(walk::Walk, at::ViewAddress, name::AbstractString) =
    at.name === Symbol("") && (at.part in (:input, :state) || at.part === :output && name == "selection") ? Some(ViewAddress(at.view, at.part, Symbol(name))) :
    is_output(at) && name == "failed" ? Some(left_out(walk.workspace, at.view)) :
    entered(walk, value_at(walk, at), name)
reached(walk::Walk, at::ViewAddress) = reached(walk, value_at(walk, at))
# The value at `at`, or the [`InputItems`](@ref) of an input that follows items, which nothing has loaded yet.
value_at(walk::Walk, at::ViewAddress) = at.name === Symbol("") ? view_value(walk.workspace, at.view, Val(at.part)) : field_value(walk, at)

view_value(workspace::Workspace, x::String, ::Val{:output}) = compute_output(workspace, x, (;))
view_value(workspace::Workspace, x::String, ::Val{:code}) = choices(workspace, current_view(workspace, x))
view_value(workspace::Workspace, x::String, ::Val{:run}) = (code_runs!(workspace, x); @lock(workspace.view_table.lock, run_status(workspace.view_table, x)))
view_value(workspace::Workspace, x::String, ::Val{:messages}) = messages(ViewHandle(workspace, x))
view_value(workspace::Workspace, x::String, ::Val{part}) where {part} =
    Dict{String,Any}(name => something(reached(Walk(workspace), ViewAddress(x, part, Symbol(name)))) for name in field_names(workspace, ViewAddress(x, part)))

# The value of the input, the state or the selection at `at`.
function field_value(walk::Walk, at::ViewAddress)
    (; workspace) = walk
    _, field = @lock workspace.view_table.lock located(workspace.view_table, string(at))
    return field_value(walk, at, field, Val(field.role))
end
field_value(walk::Walk, ::ViewAddress, field::ViewField, ::Val{:input}) =
    field.value === nothing || followed_value(walk.workspace, field.value) === nothing ? InputItems(something(field.value, ViewInput(String[]))) : walk.workspace[field.value]
field_value(walk::Walk, at::ViewAddress, ::ViewField, ::Val{:label}) = view_label(@lock(walk.workspace.view_table.lock, label_from(walk.workspace.view_table, at.view)), at.view)
# A client gets what is selected in the form that it writes.
field_value(walk::Walk, at::ViewAddress, ::ViewField, ::Val{:selection}) =
    at.part === :output && waits(walk) ? selection(ViewHandle(walk.workspace, at.view)) : at.part === :output ? written_selection(walk.workspace, at.view) : picked_value(walk.workspace, at.view)
field_value(walk::Walk, at::ViewAddress, ::ViewField, ::Val) = copy_state(@lock walk.workspace.view_table.lock walk.workspace.view_table.values[string(at)])

"""
    InputItems(input)

Internal. The items that the input of a view follows. An address continues into them by the id of an item, and loads only that item.
"""
struct InputItems
    input::ViewInput
end
next_words(walk::Walk, x::InputItems) = items(walk.workspace, x.input)
reached(walk::Walk, x::InputItems) = Some(walk.workspace[x.input])
entered(walk::Walk, given::InputItems, x::AbstractString) = has(walk, given, x) ? Some(ItemOf(x)) : throw(KeyError(x))

# ## The settings of the clients
struct ClientOf
    name::String
end
client_settings(workspace::Workspace)::Vector{ClientSetting} =
    @lock workspace.view_table.lock ClientSetting[found for found in map(client_setting, collect(keys(workspace.view_table.values))) if found !== nothing]
Base.keys(clients_of::Contents{:clients})::Vector{String} = unique!(sort!([setting.client for setting in client_settings(clients_of.workspace)]))
field(::Contents{:clients}, name::AbstractString) = ClientOf(name)
reached(walk::Walk, x::ClientOf) = Some(Dict{String,Any}(setting.name => @lock(walk.workspace.view_table.lock, walk.workspace.view_table.values[string(setting)])
    for setting in client_settings(walk.workspace) if setting.client == x.name))
change!(workspace::Workspace, client::ClientOf, name::AbstractString, value)::Nothing = write_setting!(workspace, ClientSetting(client.name, name), value)

change!(::Workspace, config::ProjectConfig, name::AbstractString, value)::Nothing = (setproperty!(config, Symbol(name), value); nothing)
