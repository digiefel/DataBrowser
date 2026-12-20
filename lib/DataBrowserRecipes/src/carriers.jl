"""
The types of the values of a registered project: its items and its groups.

The kind of a registration is a type parameter of its items, `K` in `RegisteredDataItem{K}`. So each
`process` method selects the callbacks of its registration by dispatch, and Julia compiles the call
for the types of one registration. `RegisteredDataItem{:trace,Processed{1},DataFrame}` is a concrete
type, as the item type of a project written with its own types is. A second parameter, the stage,
says how far a value got, so that each `process` method takes it once.
"""

"""
How far a value of a registered project got: the second type parameter of
[`RegisteredDataItem`](@ref) and of [`NamedCollection`](@ref). Each `process` method takes a value
of one stage and gives a value of the stage after it, [`next_stage`](@ref).
"""
abstract type Stage end

"""The stage of what `read` gives."""
struct Read <: Stage end

"""The stage of a collection whose level no collection registration names."""
struct Unregistered <: Stage end

"""The stage of a value after `N` calls of `process`."""
struct Processed{N} <: Stage end

"""The stage of what `process` gives for a value of stage `S`."""
next_stage(::Type{<:Union{Read,Unregistered}}) = Processed{1}
next_stage(::Type{Processed{N}}) where {N} = Processed{N + 1}

"""
The item type of a registered project: one item of a registration, made by its callbacks.

It holds the id, the data and the metadata. `K` is the kind of the registration, such as `:trace`.
The label of the item comes from the `label` callback of the registration, or is its id without
one. Its collection is the lowest collection that the `collection` callback names, and its id is
the metadata `collection` of the item. The [`Stage`](@ref) `S` says how far the item got:

- `RegisteredDataItem{K,Read}` is the item that `read` and `expand` give.
- `RegisteredDataItem{K,Processed{1}}` is the item after the `process` and `analyze` callbacks of its
  registration, when it has any.
- One stage more is the item with the new data and metadata that its collection gives it. The member
  `process` of a collection takes the item after the callbacks of its registration.
"""
struct RegisteredDataItem{K,S<:Stage,D} <: AbstractDataItem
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
of the registration and the stage are parameters of the type, so the cache keeps them with the type.
"""
reconstruct(::Type{<:RegisteredDataItem{K,S}}, id::AbstractString, data, metadata::Dict) where {K,S} =
    RegisteredDataItem{K,S}(String(id), data, metadata_dict(metadata))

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

The [`Stage`](@ref) `S` says how far the collection got, as for [`RegisteredDataItem`](@ref):
`NamedCollection{Level,Read}` is the collection that `read` gives,
`NamedCollection{Level,Processed{1}}` the collection after its group `process` ran the callbacks of
its level, when it has any, and one stage more the collection with the values of the collection
above it. `read` gives a collection of a level that no collection registration names as
`NamedCollection{Level,Unregistered}`, which only takes the values of the collection above it.
"""
struct NamedCollection{Level,S<:Stage} <: AbstractGroup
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
Rebuild a collection from its id and its data. Its name is the value of the last level in its id, as
`A` in `measurements/wafer:W1/device:A`, and its group the id without that level, which is the id of
the source for a collection at the top level. So a store keeps only the results of the callbacks of
a collection, and nothing for a collection without any.
"""
function reconstruct(::Type{NamedCollection{L,S}}, id::AbstractString, data, ::Dict) where {L,S}
    at = findlast("/$L:", id)
    name, group = id[nextind(id, last(at)):end], id[1:prevind(id, first(at))]
    data === nothing && return NamedCollection{L,S}(id, name, group)
    return NamedCollection{L,S}(String(id), String(name), group, data.data, data.member_metadata)
end
