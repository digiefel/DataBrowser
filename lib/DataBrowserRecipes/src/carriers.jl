"""
The types of the values of a registered project: its items and its groups.

The kind of a registration is a type parameter of its items, `K` in `RegisteredDataItem{K}`. So each
`process` method selects the callbacks of its registration by dispatch, and Julia compiles the call
for the types of one registration. `RegisteredDataItem{:trace,:made,DataFrame}` is a concrete type,
as the item type of a project written with its own types is. A second parameter, `S`, says how far a
value got, so that each `process` method takes it once.
"""

"""
The item type of a registered project: one item of a registration, made by its callbacks.

It holds the id, the data and the metadata. `K` is the kind of the registration, such as `:trace`.
The label of the item comes from the `label` callback of the registration, or is its id without
one. Its collection is the lowest collection that the `collection` callback names, and its id is
the metadata `collection` of the item. `S` says how far the item got, so
that each `process` takes it once: `:read` for the item that `read` and `expand` give when the
registration also has a `process` or `analyze` callback, `:made` once these ran, or from the start
without them, and `:collected` for its later version, with the new data and metadata that its
collection gives it. The member `process` of a collection takes only `:made` items.
"""
struct RegisteredDataItem{K,S,D} <: AbstractDataItem
    id::String
    data::D
    metadata::Dict{Symbol,Any}
end

RegisteredDataItem{K,S}(id::AbstractString, data::D, metadata::Dict{Symbol,Any}) where {K,S,D} =
    RegisteredDataItem{K,S,D}(String(id), data, metadata)

id(item::RegisteredDataItem)::String = item.id
label(::Type{<:RegisteredDataItem{K}}) where {K} = K

metadata(item::RegisteredDataItem)::Dict{Symbol,Any} = item.metadata
data(item::RegisteredDataItem) = item.data
groups(item::RegisteredDataItem) = haskey(item.metadata, :collection) ? (string(item.metadata[:collection]),) : ()

"""
Rebuild a value of a registered project from the data and the metadata kept in the cache. The kind
of the registration and the state `S` are parameters of the type, so the cache keeps them with the
type.
"""
reconstruct(::Type{<:RegisteredDataItem{K,S}}, id::AbstractString, data, metadata::Dict) where {K,S} =
    RegisteredDataItem{K,S}(String(id), data, metadata_dict(metadata))

"""
The group of a source item. A source item with members, such as a folder, lists the source items
that it holds, as the source gives them, and a source item that the `expand` callback turns into
several items lists these items. It has the id and the label of the source item.
"""
struct SourceItemGroup <: AbstractGroup
    ## The label comes from the source item when it is needed, so that the `read` that makes the
    ## group calls no `label` method, and an edit of one does not read the source item again.
    item::AbstractDataSourceItem
    members::Vector{String}
end

id(group::SourceItemGroup)::String = id(group.item)
label(group::SourceItemGroup)::String = label(group.item)
members(group::SourceItemGroup)::Vector{String} = group.members
data(::SourceItemGroup) = nothing

"""
One collection that a `collection` callback names, as a group. `Level` is the name the callback
gives the level, such as `:wafer`, and `name` is the value at that level, such as `"W1"`. Its id
names its levels from the top down, as `wafer:W1/device:A`, and the collection is a member of
`group`: the collection above it, whose id is the same without its last level, or at the top level
the group of the source. The items directly below it
name it in their metadata `collection`. The read of each item returns the collections above it,
and these are one value for all the items, since they are `isequal`. `data` holds the new data of items
below it, by id, that the collection `process` callbacks returned, and `member_metadata` the
metadata of items below it, by id, that the collection `analyze` callbacks returned. Once the
collection above it gives it its values, both also hold those, and where both collections have a
value for an item, the one above wins. The data of the collection holds both, as
`(data = ..., member_metadata = ...)`, or is `nothing` while both are empty. The collection has no
metadata of its own.

`S` says how far the collection got, so that each `process` takes it once: `:made` for the
collection that `read` gives, when its level has callbacks;
`:processed` once its own group `process` ran them, or from the start for a level without
callbacks; and `:collected` once the collection above it gave it its values.
"""
struct NamedCollection{Level,S} <: AbstractGroup
    id::String
    name::String
    group::String
    data::Dict{String,Any}
    member_metadata::Dict{String,Dict{Symbol,Any}}
end

NamedCollection{Level,S}(id::AbstractString, name::AbstractString, group::AbstractString) where {Level,S} =
    NamedCollection{Level,S}(String(id), String(name), String(group), Dict{String,Any}(), Dict{String,Dict{Symbol,Any}}())

id(collection::NamedCollection)::String = collection.id
label(collection::NamedCollection)::String = collection.name
label(::Type{<:NamedCollection{Level}}) where {Level} = Level
groups(collection::NamedCollection) = (collection.group,)
metadata(::NamedCollection)::Dict{Symbol,Any} = Dict{Symbol,Any}()
data(collection::NamedCollection) = isempty(collection.data) && isempty(collection.member_metadata) ?
    nothing : (data=collection.data, member_metadata=collection.member_metadata)

"""
Rebuild a collection below the top level from its id and its data. Its name is the value of the
last level in its id, as `A` in `wafer:W1/device:A`, and its group the id without that level. So a
store keeps only the results of the callbacks of such a collection, and nothing for a collection
without any. A collection at the top level cannot be rebuilt, since its id does not name the
source, so a store keeps it whole.
"""
function reconstruct(::Type{NamedCollection{L,S}}, id::AbstractString, data, ::Dict) where {L,S}
    at = findlast('/', id)
    at === nothing && return nothing
    name, group = chopprefix(id[nextind(id, at):end], "$L:"), id[1:prevind(id, at)]
    data === nothing && return NamedCollection{L,S}(id, name, group)
    return NamedCollection{L,S}(String(id), String(name), group, data.data, data.member_metadata)
end
