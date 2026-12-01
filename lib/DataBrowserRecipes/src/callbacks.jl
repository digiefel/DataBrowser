"""
The functions that the methods of a registration call, with the callbacks of the registration as
arguments. `read` runs the `detect`, `read` and `expand` callbacks of a registration, and the
`process` of its items runs its `process` and `analyze` callbacks. The group `process` of each
collection runs the callbacks of its level, and the member `process` of each
collection gives the items and the collections directly below it their new data and metadata.
"""

"""
The error of a callback that threw: `callback` names the callback, such as `:expand`, and
`registration` the item registration that holds it, such as `:pund`, or with `level`, the level of
the collection registration. It is thrown while the error of the callback is handled, so the error
says where it occurred, as in ``In the `expand` callback of `pund`: ArgumentError: …``.
"""
struct CallbackError <: Exception
    callback::Symbol
    registration::Symbol
    level::Bool
end
CallbackError(callback::Symbol, registration::Symbol) = CallbackError(callback, registration, false)

function Base.showerror(io::IO, e::CallbackError)
    print(io, "In the `", e.callback, "` callback")
    e.level ? print(io, " of the level `", e.registration, "`") :
        e.registration === UNNAMED_ITEM_REGISTRATION || print(io, " of `", e.registration, "`")
end

"""Call the callback `f` with `arguments`, and throw `failure` when it throws."""
function _call(f, failure::CallbackError, arguments...)
    try
        return f(arguments...)
    catch
        throw(failure)
    end
end

"""
Split a callback result of the form `(data=..., metadata=...)` into its data and its metadata. Any
other result is data with no metadata.
"""
function _data_and_metadata(value)::Tuple{Any,Dict{Symbol,Any}}
    if value isa NamedTuple && keys(value) == (:data, :metadata)
        return value.data, metadata_dict(value.metadata)
    end
    return value, Dict{Symbol,Any}()
end


"""
Make the item of one entry that the `expand` callback returned. Its metadata is the metadata of
`read` with the metadata of the entry. Its id joins the id of the source item, the kind and a key,
as `a.csv#trace:2`: the key is what the `id` callback returns, or the position of the entry when
there is no `id` callback or it returns `nothing` or `""`.
"""
function _registered_item(
    kind::Symbol,
    state::Symbol,
    id,
    value,
    inherited_metadata::Dict{Symbol,Any},
    source_item_id::AbstractString,
    position::Integer,
)::RegisteredDataItem
    data, entry_metadata = _data_and_metadata(value)
    local_metadata = merge(copy(inherited_metadata), entry_metadata)
    supplied_key = id === nothing ? nothing : _call(id, CallbackError(:id, kind), data, local_metadata)
    key = supplied_key === nothing || supplied_key == "" ?
        string(position) : string(supplied_key)
    item_id = "$(source_item_id)#$(kind):$(key)"
    return RegisteredDataItem{kind,state}(item_id, data, local_metadata)
end


project_name(project::Project)::String = project.name
project_description(project::Project)::String = project.description
project_folder(project::Project)::String = project.folder
sources(project::Project)::Vector{AbstractDataSource} = project.sources

"""
Process one item of a registration with its `process` callback, then its `analyze` callback, whose
metadata the processed item gets. A callback that is `nothing` is left out.
"""
function _processed_item(item::RegisteredDataItem{K,:read}, process, analyze) where {K}
    data = process === nothing ? item.data : _call(process, CallbackError(:process, K), item.data, item.metadata)
    analyze === nothing && return RegisteredDataItem{K,:made}(item.id, data, item.metadata)
    analysis = @timed_dbg "recipe.analyze" metadata_dict(_call(analyze, CallbackError(:analyze, K), data, item.metadata))
    return RegisteredDataItem{K,:made}(item.id, data, merge(item.metadata, analysis))
end

"""
Run the `read` callback of the registration of kind `K` on a source item, and make its items in the
state `S`. Without an `expand` callback, the one item has the id of the source item, and the data
and the metadata of what `read` gave; with one, `expand` and `id` make the items, and the source item
is a [`SourceItemGroup`](@ref) of them. The metadata of each item also holds the metadata of the
source item. With a `collection` callback, each item also names its collection, and the collections
above it come with the items (see [`_collections!`](@ref)), under the group of `source`.
"""
function _read(::Val{K}, ::Val{S}, read, expand, id_callback, collection, levels::Tuple, source::AbstractDataSource,
        source_item::AbstractDataSourceItem) where {K,S}
    data, read_metadata = _data_and_metadata(@timed_dbg "read" _call(read, CallbackError(:read, K), source_item))
    item_metadata = merge(metadata_dict(metadata(source_item)), read_metadata)
    if expand === nothing
        items = [RegisteredDataItem{K,S}(id(source_item), data, item_metadata)]
        found = AbstractDataItem[]
    else
        entries = @timed_dbg "expand" _call(expand, CallbackError(:expand, K), data, item_metadata)
        entries isa AbstractVector || error(
            "expand callback for registration $K must return a vector; got $(typeof(entries))")
        items = RegisteredDataItem{K,S}[_registered_item(K, S, id_callback, entry, item_metadata, id(source_item), position)
            for (position, entry) in pairs(entries)]
        found = AbstractDataItem[SourceItemGroup(source_item, map(id, items))]
    end
    collection === nothing || append!(found, _collections!(items, collection, levels, id(source)))
    return isempty(found) ? only(items) : AbstractDataItem[items; found]
end

"""
Put each of `items` in the collection that the `collection` callback names for it, through its
metadata `collection`, and return the collections that they name, each once, with those above them.
A collection of one of the `levels` waits for the callbacks of its level. The id of a collection
starts with the id `source` of the source and names its levels from the top down, as
`measurements/wafer:W1/device:A`, so each source has collections of its own. The collections at the
top level are in the group of the source.
"""
function _collections!(items::AbstractVector, collection, levels::Tuple, source::String)::Vector{NamedCollection}
    found = Dict{String,NamedCollection}()
    for item in items
        path = _call(collection, CallbackError(:collection, label(typeof(item))), item.data, item.metadata)
        path isa NamedTuple || throw(ArgumentError(
            "a register_item! collection callback must return a named tuple that names each level, " *
            "such as (wafer = \"W1\", device = \"A\"); got $(repr(path))"))
        x = source
        for (level, name) in pairs(path)
            above, x = x, "$x/$level:$name"
            haskey(found, x) || (found[x] = NamedCollection{level,level in levels ? :made : :processed}(x, string(name), above))
        end
        isempty(path) || (item.metadata[:collection] = x)
    end
    return collect(values(found))
end

"""
Run the callbacks registered for the level of `collection` over the `items` below it, and return
the `:processed` version of the collection, which holds their results. `levels` holds the level,
the members, and the `process` and `analyze` callbacks of each collection registration.
"""
function _processed(collection::NamedCollection{L}, items::AbstractVector, levels::Tuple) where {L}
    processed = NamedCollection{L,:processed}(collection.id, collection.name, collection.group)
    for (level, members, process, analyze) in levels
        level === L || continue
        group = members === nothing ? collect(items) : filter(item -> label(typeof(item)) === members, items)
        isempty(group) && continue
        outputs = data.(group)
        if process !== nothing
            outputs = _call(process, CallbackError(:process, level, true), outputs, metadata.(group))
            outputs isa AbstractVector && length(outputs) == length(group) || error(
                "collection process for level $level must return a vector with one value per " *
                "member; got $(typeof(outputs)) for $(length(group)) members")
            for (item, output) in zip(group, outputs)
                processed.data[item.id] = output
            end
        end
        if analyze !== nothing
            analysis = _call(analyze, CallbackError(:analyze, level, true), outputs, metadata.(group))
            analysis isa AbstractVector && length(analysis) == length(group) || error(
                "collection analyze for level $level must return a vector with one metadata set " *
                "per member; got $(typeof(analysis)) for $(length(group)) members")
            for (item, item_metadata) in zip(group, analysis)
                merge!(get!(Dict{Symbol,Any}, processed.member_metadata, item.id), metadata_dict(item_metadata))
            end
        end
    end
    return processed
end

# A collection whose members can take its data: its level ran its callbacks, or has none.
const Processed = Union{NamedCollection{<:Any,:processed},NamedCollection{<:Any,:collected}}

"""A registered item gets the new data and the metadata that its collection has for it."""
process(::Project, member::RegisteredDataItem{K,:made}, collection::Processed) where {K} =
    RegisteredDataItem{K,:collected}(member.id, get(collection.data, member.id, member.data),
        merge(member.metadata, get(collection.member_metadata, member.id, Dict{Symbol,Any}())))

"""
A collection gets the new data and the metadata that the collection above it has for the items
below it. Where both have a value, the one above wins.
"""
process(::Project, member::NamedCollection{L,:processed}, collection::Processed) where {L} =
    NamedCollection{L,:collected}(member.id, member.name, member.group,
        merge(member.data, collection.data), mergewith(merge, member.member_metadata, collection.member_metadata))
