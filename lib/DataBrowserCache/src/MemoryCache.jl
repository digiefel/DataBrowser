"""
    MemoryCache()

Keep values in memory while a workspace is open, so that they are not computed again each time
something needs them. `write` keeps a copy of the value, and `read` returns a copy of it, so the
value never changes once written. Unlike a `DuckDBStore`, the cache may drop a value: the workspace
then computes it again when something needs it.

A workspace drops a quarter of the values of its caches when the process still uses more than
[`memory_limit`](@ref) bytes after a full garbage collection. The values that no waiting job needs go
first. Among these go first the values of the types that are the quickest to compute, and within
them, those used longest ago.

`MemoryCache` is the default store of every type. To keep the values of a type across sessions,
define `DataBrowserAPI.storage(project, ::Type{MyItem}) = DuckDBStore(path)`.
"""
struct MemoryCache <: DataBrowserAPI.AbstractStore
    values::KeyedValues{Tuple{Type,UInt64},Any}
end

MemoryCache() = MemoryCache(KeyedValues{Tuple{Type,UInt64},Any}())

DataBrowserAPI.storage(::Type) = MemoryCache()

function Base.write(cache::MemoryCache, key::Integer, item)::Nothing
    cache.values[(typeof(item), UInt64(key))] = safe_copy(item)
    return nothing
end

function Base.read(cache::MemoryCache, ::Type{T}, keys::AbstractVector)::Vector{Union{Nothing,T}} where {T}
    found = Vector{Union{Nothing,T}}(nothing, length(keys))
    for (n, key) in enumerate(keys)
        hit = entry(cache.values, (T, UInt64(key)))
        hit === nothing && continue
        @atomic hit.use = Int(time_ns())
        found[n] = safe_copy(hit.value)::T
    end
    return found
end

Base.haskey(cache::MemoryCache, ::Type{T}, key::Integer) where {T} = haskey(cache.values, (T, UInt64(key)))

function Base.delete!(cache::MemoryCache, ::Type{T}, key::Integer) where {T}
    delete!(cache.values, (T, UInt64(key)))
    return cache
end

# The size of the value, measured now.
function DataBrowserAPI.stored_size(cache::MemoryCache, ::Type{T}, key::Integer)::Int where {T}
    found = entry(cache.values, (T, UInt64(key)))
    return found === nothing ? 0 : Base.summarysize(found.value)
end

"""
    memory_limit() -> Int

The bytes that the Julia process may still use after a full garbage collection before a workspace
drops values from its [`MemoryCache`](@ref)s: a quarter of the memory of the machine, or half the
heap size hint of Julia (`--heap-size-hint`) when it has one. The process can grow to about twice
what it uses before Julia collects the garbage again, so it stays within about half of the machine.
"""
function memory_limit()::Int
    hint = Int(Base.JLOptions().heap_size_hint)
    return hint > 0 ? hint ÷ 2 : Int(Sys.total_memory() ÷ 4)
end

"""
    drop!(caches, needed, seconds)

Internal. Drop a quarter of the values of `caches` together: first those whose keys are not in
`needed`, the keys of the values that waiting jobs take, then those of the types that take the
fewest `seconds` to compute, then those used longest ago. Types whose times are within the same
power of two count as equally quick, and types without a time go last.
"""
function drop!(caches::Vector{MemoryCache}, needed::Set{UInt64}, seconds::AbstractDict{Type,Float64})::Nothing
    speeds = IdDict{Type,Int}(T => exponent(max(time, 1e-9)) for (T, time) in seconds)
    ## A type without a time was not computed, as a source item. After its read, the cache holds one
    ## only when its source cannot give it again, so it counts as the slowest.
    order(entry) = (entry.key[2] in needed, get(speeds, entry.key[1], typemax(Int))::Int, @atomic entry.use)
    orders = Tuple{Bool,Int,Int}[]
    foreach(cache -> each_entry(entry -> push!(orders, order(entry)), cache.values), caches)
    isempty(orders) && return nothing
    last_dropped = partialsort!(orders, cld(length(orders), 4))
    ## A value read meanwhile has a later use, and stays.
    for cache in caches
        each_entry(entry -> order(entry) <= last_dropped && delete_if!(cache.values, entry.key, entry.value), cache.values)
    end
    return nothing
end
