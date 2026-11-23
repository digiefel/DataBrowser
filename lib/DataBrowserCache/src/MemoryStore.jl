"""
    MemoryStore(; max_bytes=64 * 1024^2)

Store complete native computation results in memory. When their estimated total size exceeds
`max_bytes`, the least recently written or read values are removed first. One value larger
than the limit remains available until another value arrives. Reads return a copy of the stored
value.

`write` only adds the value to a queue of at most $(WRITE_QUEUE_LENGTH) values, and waits while the
queue is full. A task of the store takes the values from the queue and measures each with
`Base.summarysize`, so the store may hold up to that many values beyond `max_bytes` for a moment.
Until the task has measured a value, `read` gives a copy of it from the queue.

Each default store keeps the results of one type for one workspace opening. To configure the store
of a type, define `DataBrowserAPI.storage(project, ::Type{MyItem}) = MemoryStore(; max_bytes=...)`.
"""
struct MemoryStore <: DataBrowserAPI.AbstractStore
    ## Held for `queue.pending` and while a measured value moves from `queue` to `values`.
    lock::ReentrantLock
    values::RecentValues{Tuple{Type,UInt64},Any}
    queue::WriteQueue
end

function MemoryStore(; max_bytes::Integer=64 * 1024^2)
    lock = ReentrantLock()
    store = MemoryStore(lock, RecentValues{Tuple{Type,UInt64},Any}(; capacity=Int(max_bytes)), WriteQueue(lock))
    start!(store.queue, store)
    return store
end

DataBrowserAPI.storage(::Type) = MemoryStore()

Base.write(store::MemoryStore, key::Integer, item) = put!(store.queue, UInt64(key), item)

# Measure `value`, given to `write` under `key`, and move it from the queue to `values`, unless a later
# `write` or a `delete!` of its key replaced it in the queue.
function prepare!(store::MemoryStore, key::UInt64, value)::Nothing
    waiting(store.queue, key, value) || return nothing
    weight = Base.summarysize(value)
    @lock store.lock begin
        waiting(store.queue, key, value) || return nothing
        append!(store.values, (typeof(value), key), value, weight)
        delete!(store.queue, typeof(value), key)
    end
    return nothing
end

function Base.read(store::MemoryStore, ::Type{T}, keys::AbstractVector)::Vector{Union{Nothing,T}} where {T}
    return map(keys) do key
        ## A value that waits in the queue is newer than the one in `values`.
        found = read_hit(store.queue, T, UInt64(key))
        found === nothing && (found = read_hit(store.values, (T, UInt64(key))))
        return something(found, Some(nothing))
    end
end

Base.haskey(store::MemoryStore, ::Type{T}, key::Integer) where {T} =
    haskey(store.queue, T, UInt64(key)) || haskey(store.values, (T, UInt64(key)))

function Base.delete!(store::MemoryStore, ::Type{T}, key::Integer) where {T}
    @lock store.lock begin
        delete!(store.queue, T, UInt64(key))
        delete!(store.values, (T, UInt64(key)))
    end
    return store
end

# A value that waits in the queue has no size yet.
DataBrowserAPI.stored_size(store::MemoryStore, ::Type{T}, key::Integer) where {T} =
    something(stored_weight(store.values, (T, UInt64(key))), 0)

Base.close(store::MemoryStore) = close(store.queue)
