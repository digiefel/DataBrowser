# Values under keys, in tries that no task waits for

# The root of one trie, which a write swaps.
mutable struct Root
    @atomic node::Any
end

"""
Values under keys of type `K`, which any number of tasks write, read and delete at once, and no
task ever waits for another. The last 12 bits of the hash of a key choose one of 4,096 *tries*,
trees that find a key by the next five bits of its hash at each level, so a million values are two
levels deep. A trie never changes once built: a write builds a new path from the root to the new
value, sharing every other node with the old trie, and swaps the root with one compare-and-swap. A
read loads the root and follows the bits of the hash, so it never waits, and it sees the values as
they were when it loaded the root. When two writes swap one root at once, the one that fails builds
its path again on the new root.

```text
  roots[last 12 bits] ──▶ node(bits 13–17) ──▶ node(bits 18–22) ──▶ … ──▶ entry (key, value, last use)
  write:  copy each node on the path, point the copy at the new entry, swap the root
  read:   load the root, follow the path, no copy, no wait
```
"""
struct KeyedValues{K,R}
    ## The roots of `ROOTS` tries, each for the keys whose hash ends with its place, so that writes
    ## of different keys seldom swap the same root.
    roots::Vector{Root}
end

const ROOTS = 4096

KeyedValues{K,R}() where {K,R} = KeyedValues{K,R}([Root(EMPTY) for _ in 1:ROOTS])

# The root of the trie that holds the keys with the hash `h`.
root(values::KeyedValues, h::UInt64)::Root = values.roots[(h & (ROOTS - 1)) + 1]

"""
Values in memory under keys of type `K`, as [`KeyedValues`](@ref), which keep the machine's memory
safe: after each garbage collection that leaves more than [`memory_limit`](@ref) bytes alive in the
process, `append!` removes the least recently used quarter of the values, keeping the newest.
Nothing measures the values. A value removed stays alive for the code that still holds it.
"""
struct RecentValues{K,R}
    values::KeyedValues{K,R}
    ## The number of garbage collections when `append!` last looked at the memory of the process.
    collections::Threads.Atomic{Int}
end

RecentValues{K,R}() where {K,R} = RecentValues{K,R}(KeyedValues{K,R}(), Threads.Atomic{Int}(0))

# A value with its key, and the time of its last use, which a read changes in place.
mutable struct Entry{K,R}
    const key::K
    const value::R
    const hash::UInt64
    @atomic use::Int
end

# A node of the trie: `children` holds one child for each bit set in `bitmap`, in the order of the
# bits. A child is a `Node`, an `Entry`, or, past the last bits of the hash, a `Collision`.
struct Node
    bitmap::UInt32
    children::Memory{Any}
end

# The entries whose keys have the same 64 bits of hash.
struct Collision
    entries::Vector{Any}
end

const EMPTY = Node(UInt32(0), Memory{Any}(undef, 0))
const BITS = 5
# The bits of the hash that the levels of a trie use start after those that choose the trie.
const FIRST_SHIFT = trailing_zeros(ROOTS)

# The bit of `node.bitmap` for the hash `h` at the level `shift`, and the place of its child.
@inline bit(h::UInt64, shift::Int)::UInt32 = UInt32(1) << ((h >> shift) & 0x1f)
@inline place(node::Node, b::UInt32)::Int = count_ones(node.bitmap & (b - UInt32(1))) + 1

function find(node::Node, h::UInt64, key, shift::Int=FIRST_SHIFT)
    while true
        b = bit(h, shift)
        node.bitmap & b == 0 && return nothing
        child = node.children[place(node, b)]
        if child isa Node
            node, shift = child, shift + BITS
        elseif child isa Entry
            return child.hash == h && isequal(child.key, key) ? child : nothing
        else
            for entry in (child::Collision).entries
                isequal(entry.key, key) && return entry
            end
            return nothing
        end
    end
end

# A copy of `node` with `entry` in place of the entry of its key, or added.
function inserted(node::Node, entry::Entry, shift::Int=FIRST_SHIFT)::Node
    b = bit(entry.hash, shift)
    i = place(node, b)
    if node.bitmap & b == 0
        children = Memory{Any}(undef, length(node.children) + 1)
        copyto!(children, 1, node.children, 1, i - 1)
        children[i] = entry
        copyto!(children, i + 1, node.children, i, length(node.children) - i + 1)
        return Node(node.bitmap | b, children)
    end
    child = node.children[i]
    replacement = if child isa Node
        inserted(child, entry, shift + BITS)
    elseif child isa Entry
        if child.hash == entry.hash
            isequal(child.key, entry.key) ? entry : Collision(Any[child, entry])
        else
            ## Two keys that share the bits so far: a node below takes both.
            inserted(inserted(EMPTY, child, shift + BITS), entry, shift + BITS)
        end
    else
        entries = filter(other -> !isequal(other.key, entry.key), (child::Collision).entries)
        Collision(push!(entries, entry))
    end
    children = copy(node.children)
    children[i] = replacement
    return Node(node.bitmap, children)
end

# A copy of `node` without the entry of `key`, or `node` itself when it has none.
function removed(node::Node, h::UInt64, key, shift::Int=FIRST_SHIFT)::Node
    b = bit(h, shift)
    node.bitmap & b == 0 && return node
    i = place(node, b)
    child = node.children[i]
    replacement = if child isa Node
        below = removed(child, h, key, shift + BITS)
        below === child && return node
        isempty(below.children) ? nothing : below
    elseif child isa Entry
        child.hash == h && isequal(child.key, key) || return node
        nothing
    else
        entries = filter(other -> !isequal(other.key, key), (child::Collision).entries)
        length(entries) == length(child.entries) && return node
        isempty(entries) ? nothing : Collision(entries)
    end
    if replacement === nothing
        children = Memory{Any}(undef, length(node.children) - 1)
        copyto!(children, 1, node.children, 1, i - 1)
        copyto!(children, i, node.children, i + 1, length(node.children) - i)
        return Node(node.bitmap & ~b, children)
    end
    children = copy(node.children)
    children[i] = replacement
    return Node(node.bitmap, children)
end

# Call `f` on each entry under `node`.
function each_entry(f, node::Node)::Nothing
    for child in node.children
        child isa Node ? each_entry(f, child) : child isa Entry ? f(child) : foreach(f, (child::Collision).entries)
    end
    return nothing
end

# Swap the node of `root` for `change(node)`, built again on the newer node while another write
# swaps it first.
function swap_root!(change, root::Root)::Nothing
    node = @atomic root.node
    while true
        changed = change(node::Node)
        changed === node && return nothing
        node, done = @atomicreplace root.node node => changed
        done && return nothing
    end
end

# Call `f` on each entry of `values`, as each trie is when this reaches it.
each_entry(f, values::KeyedValues)::Nothing = foreach(root -> each_entry(f, (@atomic root.node)::Node), values.roots)

# The entry of `key`, or `nothing`.
entry(values::KeyedValues, key)::Union{Nothing,Entry} = (h = hash(key); find((@atomic root(values, h).node)::Node, h, key))

"""Put `value` under `key` in `values`, in place of the value there."""
function Base.setindex!(values::KeyedValues{K,R}, value::R, key::K)::Nothing where {K,R}
    entry = Entry{K,R}(key, value, hash(key), Int(time_ns()))
    swap_root!(node -> inserted(node, entry), root(values, entry.hash))
    return nothing
end

"""The value under `key`, or `default` when `values` has none."""
function Base.get(values::KeyedValues, key, default)
    found = entry(values, key)
    return found === nothing ? default : found.value
end

Base.haskey(values::KeyedValues, key) = entry(values, key) !== nothing

function Base.delete!(values::KeyedValues{K}, key::K)::Nothing where {K}
    h = hash(key)
    swap_root!(node -> removed(node, h, key), root(values, h))
    return nothing
end

"""Delete the value under `key` from `values` if it is `value` itself, and not a value put since."""
function delete_if!(values::KeyedValues{K}, key::K, value)::Nothing where {K}
    h = hash(key)
    swap_root!(root(values, h)) do node
        found = find(node, h, key)
        found !== nothing && found.value === value ? removed(node, h, key) : node
    end
    return nothing
end

Base.length(values::KeyedValues) = (n = Ref(0); each_entry(_ -> n[] += 1, values); n[])

function Base.append!(store::RecentValues{K,R}, key::K, value::R)::Nothing where {K,R}
    store.values[key] = value
    ## The live bytes of the process change only at a garbage collection, so the values that this
    ## removes count once, by the task that first sees the collection.
    collections = Int(Base.gc_num().pause)
    seen = store.collections[]
    (collections == seen || Threads.atomic_cas!(store.collections, seen, collections) != seen) && return nothing
    Base.gc_live_bytes() > memory_limit() || return nothing
    ## The quarter of the values used least recently, but never the one just written, from the
    ## values as they are now.
    uses = Int[]
    each_entry(entry -> push!(uses, @atomic entry.use), store.values)
    removed_count = min(length(uses) ÷ 4 + 1, length(uses) - 1)
    removed_count > 0 || return nothing
    last_use = partialsort!(uses, removed_count)
    each_entry(store.values) do entry
        ## A value read since keeps its place.
        (@atomic entry.use) <= last_use && delete_if!(store.values, entry.key, entry.value)
    end
    return nothing
end

Base.delete!(store::RecentValues{K}, key::K) where {K} = delete!(store.values, key)

"""
`Some` copy of the value under `key` (see `safe_copy`), or `nothing` when the store has no value
under `key`. The value becomes the most recently used.
"""
function read_hit(store::RecentValues{K,R}, key::K)::Union{Nothing,Some} where {K,R}
    found = entry(store.values, key)
    found === nothing && return nothing
    @atomic found.use = Int(time_ns())
    return Some(safe_copy(found.value))
end

Base.haskey(store::RecentValues{K}, key::K) where {K} = haskey(store.values, key)

"""The size in bytes of the value under `key`, measured now, or 0 when there is none."""
function DataBrowserAPI.stored_size(store::RecentValues{K}, key::K)::Int where {K}
    found = entry(store.values, key)
    return found === nothing ? 0 : Base.summarysize(found.value)
end

Base.length(store::RecentValues) = length(store.values)

# A map that never changes

"""
A map from keys of type `K` to values of type `V` that never changes: `set` and `without` give a new
map, which shares with the old one every node of its trie (see [`KeyedValues`](@ref)) but those on
the path to the key. A store keeps such a map in an atomic field and swaps it whole, so that a reader
sees every change of one swap, or none.
"""
struct PersistentMap{K,V}
    root::Node
    length::Int
end

PersistentMap{K,V}() where {K,V} = PersistentMap{K,V}(EMPTY, 0)

Base.length(map::PersistentMap) = map.length
Base.isempty(map::PersistentMap) = map.length == 0
Base.empty(::PersistentMap{K,V}) where {K,V} = PersistentMap{K,V}()

function Base.get(map::PersistentMap, key, default)
    found = find(map.root, hash(key), key, 0)
    return found === nothing ? default : found.value
end

Base.haskey(map::PersistentMap, key) = find(map.root, hash(key), key, 0) !== nothing

"""A copy of `map` with `value` under `key`."""
function set(map::PersistentMap{K,V}, key::K, value::V)::PersistentMap{K,V} where {K,V}
    h = hash(key)
    added = find(map.root, h, key, 0) === nothing
    return PersistentMap{K,V}(inserted(map.root, Entry{K,V}(key, value, h, 0), 0), map.length + added)
end

"""A copy of `map` without `key`, or `map` itself when it has no value under `key`."""
function without(map::PersistentMap{K,V}, key)::PersistentMap{K,V} where {K,V}
    root = removed(map.root, hash(key), key, 0)
    return root === map.root ? map : PersistentMap{K,V}(root, map.length - 1)
end

"""Call `f(key, value)` for each entry of `map`."""
each_pair(f, map::PersistentMap)::Nothing = each_entry(entry -> f(entry.key, entry.value), map.root)

Base.Dict(map::PersistentMap{K,V}) where {K,V} =
    (dict = sizehint!(Dict{K,V}(), length(map)); each_pair((key, value) -> dict[key] = value, map); dict)
