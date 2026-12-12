"""
The types of the values of a registered project: its items and its groups.

The kind of a registration is a type parameter of its items, `K` in `RegisteredDataItem{K}`. So each
`process` method selects the callbacks of its registration by dispatch, and Julia compiles the call
for the types of one registration. `RegisteredDataItem{:trace,:processed,1,DataFrame}` is a concrete
type, as the item type of a project written with its own types is. Two more parameters say how far a
value got, so that each `process` method takes it once: `S` is `:read` for what `read` gives and
`:processed` for what `process` gives, and the stage `N` counts the `process` calls that led to it.
"""

"""
The item type of a registered project: one item of a registration, made by its callbacks.

It holds the id, the data and the metadata. `K` is the kind of the registration, such as `:trace`.
The label of the item comes from the `label` callback of the registration, or is its id without
one. Its collection is the lowest collection that the `collection` callback names, and its id is
the metadata `collection` of the item. `S` and `N` say how far the item got:

- `RegisteredDataItem{K,:read,0}` is the item that `read` and `expand` give.
- `RegisteredDataItem{K,:processed,1}` is the item after the `process` and `analyze` callbacks of its
  registration, when it has any.
- One stage more is the item with the new data and metadata that its collection gives it. The member
  `process` of a collection takes the item after the callbacks of its registration.
"""
struct RegisteredDataItem{K,S,N,D} <: AbstractDataItem
    id::String
    data::D
    metadata::Dict{Symbol,Any}
end

RegisteredDataItem{K,S,N}(id::AbstractString, data::D, metadata::Dict{Symbol,Any}) where {K,S,N,D} =
    RegisteredDataItem{K,S,N,D}(String(id), data, metadata)

id(item::RegisteredDataItem)::String = item.id
label(::Type{<:RegisteredDataItem{K}}) where {K} = K

metadata(item::RegisteredDataItem)::Dict{Symbol,Any} = item.metadata
data(item::RegisteredDataItem) = item.data
groups(item::RegisteredDataItem) = haskey(item.metadata, :collection) ? (string(item.metadata[:collection]),) : ()

"""
Rebuild a value of a registered project from the data and the metadata kept in the cache. The kind
of the registration, `S` and `N` are parameters of the type, so the cache keeps them with the type.
"""
reconstruct(::Type{<:RegisteredDataItem{K,S,N}}, id::AbstractString, data, metadata::Dict) where {K,S,N} =
    RegisteredDataItem{K,S,N}(String(id), data, metadata_dict(metadata))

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

`S` and `N` say how far the collection got, as for [`RegisteredDataItem`](@ref):
`NamedCollection{Level,:read,0}` is the collection that `read` gives,
`NamedCollection{Level,:processed,1}` the collection after its group `process` ran the callbacks of
its level, when it has any, and one stage more the collection with the values of the collection
above it.
"""
struct NamedCollection{Level,S,N} <: AbstractGroup
    id::String
    name::String
    group::String
    data::Dict{String,Any}
    member_metadata::Dict{String,Dict{Symbol,Any}}
end

NamedCollection{Level,S,N}(id::AbstractString, name::AbstractString, group::AbstractString) where {Level,S,N} =
    NamedCollection{Level,S,N}(String(id), String(name), String(group), Dict{String,Any}(), Dict{String,Dict{Symbol,Any}}())

id(collection::NamedCollection)::String = collection.id
label(collection::NamedCollection)::String = collection.name
label(::Type{<:NamedCollection{Level}}) where {Level} = Level
groups(collection::NamedCollection) = (collection.group,)
metadata(::NamedCollection)::Dict{Symbol,Any} = Dict{Symbol,Any}()
data(collection::NamedCollection) = isempty(collection.data) && isempty(collection.member_metadata) ?
    nothing : (data=collection.data, member_metadata=collection.member_metadata)

"""
Rebuild a collection from its id and its data. Its name is the value of the last level in its id, as
`A` in `measurements/wafer:W1/device:A`, and its group the id without that level, which is the id of
the source for a collection at the top level. So a store keeps only the results of the callbacks of
a collection, and nothing for a collection without any.
"""
function reconstruct(::Type{NamedCollection{L,S,N}}, id::AbstractString, data, ::Dict) where {L,S,N}
    at = findlast("/$L:", id)
    name, group = id[nextind(id, last(at)):end], id[1:prevind(id, first(at))]
    data === nothing && return NamedCollection{L,S,N}(id, name, group)
    return NamedCollection{L,S,N}(String(id), String(name), group, data.data, data.member_metadata)
end
