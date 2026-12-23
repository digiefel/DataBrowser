# A value of a `MemoryCache`, with its size in bytes, as `safe_copy` counts it. `readers` is the
# number of tasks that copy the value now, or -1 once `pop!` gave the value itself away.
mutable struct CachedValue
    const value::Any
    const bytes::Int
    @atomic readers::Int
end

"""
    MemoryCache()

Values in memory, by their types and keys. `write` keeps a copy of the value, and `read` returns a
copy of it, so the value never changes once written.

Each workspace has one for the values without a store, and deletes each value once nothing has to
take it any more. A project whose `storage` method gives a `MemoryCache()` for a type keeps the
values of that type until the workspace closes. To keep them across sessions, define
`DataBrowserAPI.storage(project, ::Type{MyItem}, folder) = DuckDBStore(joinpath(folder, "items.duckdb"))`.
"""
struct MemoryCache <: DataBrowserAPI.AbstractStore
    values::KeyedValues{Tuple{Type,UInt64},CachedValue}
    bytes::Threads.Atomic{Int}
end

MemoryCache() = MemoryCache(KeyedValues{Tuple{Type,UInt64},CachedValue}(), Threads.Atomic{Int}(0))

function Base.write(cache::MemoryCache, key::Integer, item)::Nothing
    bytes = Ref(0)
    copied = safe_copy(item, bytes)
    replace!(cache, (typeof(item), UInt64(key)), CachedValue(copied, bytes[], 0))
    return nothing
end

# Put `value` under `key`, or delete what is there with `nothing`, and follow the size of the cache.
function replace!(cache::MemoryCache, key::Tuple{Type,UInt64}, value::Union{Nothing,CachedValue})::Nothing
    before, _ = update!(Returns(value), cache.values, key)
    size(x) = x === nothing ? 0 : x.bytes
    Threads.atomic_add!(cache.bytes, size(value) - size(before))
    return nothing
end

function Base.read(cache::MemoryCache, ::Type{T}, keys::AbstractVector)::Vector{Union{Nothing,T}} where {T}
    found = Vector{Union{Nothing,T}}(nothing, length(keys))
    for (n, key) in enumerate(keys)
        hit = entry(cache.values, (T, UInt64(key)))
        cached = hit === nothing ? nothing : current(hit)
        cached === nothing && continue
        @atomic hit.use = Int(time_ns())
        found[n] = copy_cached(cached)::Union{Nothing,T}
    end
    return found
end

# A copy of the value of `cached`, or `nothing` when `pop!` gave the value away.
function copy_cached(cached::CachedValue)
    readers = @atomic cached.readers
    while true
        readers < 0 && return nothing
        readers, counted = @atomicreplace cached.readers readers => readers + 1
        counted && break
    end
    try
        return safe_copy(cached.value)
    finally
        @atomic cached.readers -= 1
    end
end

"""
    pop!(cache::MemoryCache, T, key) -> Union{Nothing,T}

Internal. Delete the value of type `T` under `key`, and return it, or `nothing` when `cache` has
none. The value left the cache, so the caller gets the value itself and may change it. If another
task copies the value at that moment, the caller gets a copy too.
"""
function Base.pop!(cache::MemoryCache, ::Type{T}, key::Integer)::Union{Nothing,T} where {T}
    hit = entry(cache.values, (T, UInt64(key)))
    cached = hit === nothing ? nothing : current(hit)
    cached === nothing && return nothing
    given = (@atomicreplace cached.readers 0 => -1).success ? cached.value : copy_cached(cached)
    ## A value written since under the same key stays.
    before, after = update!(value -> value === cached ? nothing : value, cache.values, (T, UInt64(key)))
    before === cached && after === nothing && Threads.atomic_sub!(cache.bytes, cached.bytes)
    return given
end

Base.haskey(cache::MemoryCache, ::Type{T}, key::Integer) where {T} = haskey(cache.values, (T, UInt64(key)))

function Base.delete!(cache::MemoryCache, ::Type{T}, key::Integer) where {T}
    replace!(cache, (T, UInt64(key)), nothing)
    return cache
end

function DataBrowserAPI.stored_size(cache::MemoryCache, ::Type{T}, key::Integer)::Int where {T}
    found = get(cache.values, (T, UInt64(key)), nothing)
    return found === nothing ? 0 : found.bytes
end

"""
    drop!(cache, bytes, needed, seconds)

Internal. Drop values of `cache` until it holds at most `bytes`: first those whose keys are not in
`needed`, the keys of the values that waiting jobs take, then those of the types that take the
fewest `seconds` to compute, then those used longest ago. Types whose times are within the same
power of two count as equally quick, and types without a time go last.
"""
function drop!(cache::MemoryCache, bytes::Int, needed::Set{UInt64}, seconds::AbstractDict{Type,Float64})::Nothing
    speeds = IdDict{Type,Int}(T => exponent(max(time, 1e-9)) for (T, time) in seconds)
    ## A type without a time was not computed, as a source item. After its read, the cache holds one
    ## only when its source cannot give it again, so it counts as the slowest.
    order(entry) = (entry.key[2] in needed, get(speeds, entry.key[1], typemax(Int))::Int, @atomic entry.use)
    orders = Pair{Tuple{Bool,Int,Int},Tuple{Type,UInt64}}[]
    each_entry(entry -> push!(orders, order(entry) => entry.key), cache.values)
    for (_, key) in sort!(orders; by=first)
        cache.bytes[] <= bytes && break
        replace!(cache, key, nothing)
    end
    return nothing
end
