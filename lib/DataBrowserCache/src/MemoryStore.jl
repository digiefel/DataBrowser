"""
    MemoryStore()

Store complete native computation results in memory, for one workspace opening. `write` keeps the
value that the project's code returned, without copying or measuring it, and reads return a copy of
it. To keep the machine's memory safe, the least recently written or read values leave the store
when the process holds more than [`memory_limit`](@ref) bytes after a garbage collection. A value
that left is computed again when needed.

`MemoryStore` is the default store of every type. To keep the values of a type across sessions,
define `DataBrowserAPI.storage(project, ::Type{MyItem}) = DuckDBStore(path)`.
"""
struct MemoryStore <: DataBrowserAPI.AbstractStore
    values::RecentValues{Tuple{Type,UInt64},Any}
end

MemoryStore() = MemoryStore(RecentValues{Tuple{Type,UInt64},Any}())

DataBrowserAPI.storage(::Type) = MemoryStore()

Base.write(store::MemoryStore, key::Integer, item) = append!(store.values, (typeof(item), UInt64(key)), item)

function Base.read(store::MemoryStore, ::Type{T}, keys::AbstractVector)::Vector{Union{Nothing,T}} where {T}
    found = Vector{Union{Nothing,T}}(nothing, length(keys))
    copy = !unchangeable(T)
    for (n, key) in enumerate(keys)
        hit = read_hit(store.values, (T, UInt64(key)); copy)
        hit === nothing || (found[n] = something(hit)::T)
    end
    return found
end

Base.haskey(store::MemoryStore, ::Type{T}, key::Integer) where {T} = haskey(store.values, (T, UInt64(key)))

function Base.delete!(store::MemoryStore, ::Type{T}, key::Integer) where {T}
    delete!(store.values, (T, UInt64(key)))
    return store
end

DataBrowserAPI.stored_size(store::MemoryStore, ::Type{T}, key::Integer) where {T} =
    DataBrowserAPI.stored_size(store.values, (T, UInt64(key)))
