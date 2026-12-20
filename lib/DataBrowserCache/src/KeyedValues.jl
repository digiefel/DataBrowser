# Values under keys, in a hash table that no task waits for

# The marks that a slot or an entry holds besides keys and values. A mark is never a value.
struct Mark
    name::Symbol
end

# A slot that no entry took yet.
const FREE = Mark(:free)
# A slot that a move to the next table closed while it was free: no entry comes here any more.
const CLOSED = Mark(:closed)
# The value of an entry whose value was deleted. A later write of the key puts a value in its place.
const DELETED = Mark(:deleted)
# The value of a deleted entry that a move left behind: no write puts a value in it any more, and the
# key goes to the next table.
const GONE = Mark(:gone)

"""
The entry of a key in a `KeyedValues`: the key, its hash, its value, and the time of the last use
of the value, which `MemoryCache` sets. An entry is made once, by the first write of its key, and
every later write or deletion of the key changes its value with one compare-and-swap. When the table
grows, the next table takes the same entry, so a write lands in it whichever table the writing
task holds.
"""
mutable struct Entry{K,R}
    const key::K
    const hash::UInt64
    ## A value of type `R`, `DELETED` or `GONE`.
    @atomic value::Any
    @atomic use::Int
end

# One table of slots. A slot holds `FREE`, `CLOSED` or an entry; once it holds an entry, it keeps it
# for the life of the table, so that every task that looks for a key meets the same entry.
mutable struct Table
    const slots::AtomicMemory{Any}
    ## The slots that hold an entry.
    @atomic taken::Int
    ## The table that the entries move to once this one is three quarters full.
    @atomic next::Union{Nothing,Table}
    ## Whether the move of each slot is done (1) or not (0), the slots whose move a task took on,
    ## the slots whose move is done, and the slots that tasks went over again once every part was
    ## taken on (see `help_move!`).
    @atomic moving::Union{Nothing,AtomicMemory{UInt8}}
    @atomic claimed::Int
    @atomic moved::Int
    @atomic swept::Int
end

function Table(size::Int)::Table
    slots = AtomicMemory{Any}(undef, size)
    for i in 1:size
        @atomic :monotonic slots[i] = FREE
    end
    return Table(slots, 0, nothing, nothing, 0, 0, 0)
end

"""
Values under keys of type `K`, which any number of tasks write, read and delete at once, and no
task ever waits for another: a hash table of slots, each changed by compare-and-swap.

The first write of a key makes its entry, an object with the key and its value, and puts it in the
first free slot from the place that the hash of the key gives (*linear probing*). Every later write
of the key, a deletion included, swaps the value inside that entry. A write therefore makes no
object besides the entry, and besides the value when `R` is a type that Julia keeps inline, such as
a `Pair` or an `Int`: that object stays as long as the value.

When three quarters of the slots hold entries, the table gets a next table, large enough for the
entries whose value was not deleted. Each task that then writes the table first moves a part of the
slots: it puts the entry of each into the next table, the same object, and closes each free slot.
Once every slot moved, the next table becomes the table. No task waits for a move: a write of a key
that has an entry changes the entry in either table, and a write of a new key goes to the next
table. A task that stops half way through its part holds back no other, as other tasks then move the
same slots again.

```text
  write k:  slot = hash(k) mod size, then the slots after it, until one holds the entry of k
            ──▶ compare-and-swap the value of the entry
            or until a free slot ──▶ new entry, compare-and-swap the slot
  read k:   the same slots, no write, no wait
  full:     next table ──▶ each writing task moves 1,024 slots: the entry itself, not a copy
```
"""
mutable struct KeyedValues{K,R}
    @atomic table::Table
    ## The entries whose value was not deleted, as the writes counted them.
    @atomic count::Int
end

KeyedValues{K,R}(size::Int=16) where {K,R} = KeyedValues{K,R}(Table(nextpow(2, max(size, 4))), 0)

# The slots that a task moves at once.
const MOVE_SLOTS = 1024

@inline slot(h::UInt64, table::Table)::Int = Int(h & UInt64(length(table.slots) - 1)) + 1
@inline after(i::Int, table::Table)::Int = i == length(table.slots) ? 1 : i + 1

# The entry of `key` in `table` or the tables after it, `nothing` when it has none. The entry may
# hold `DELETED`, but never `GONE`.
function entry_in(::Type{E}, table::Table, key, h::UInt64)::Union{Nothing,E} where {E<:Entry}
    i = slot(h, table)
    for _ in 1:length(table.slots)
        found = @atomic table.slots[i]
        if found isa E
            if found.hash == h && isequal(found.key, key)
                (@atomic found.value) === GONE || return found
                break
            end
        else
            ## A free or closed slot: no entry of `key` is in this table, but a write may have put
            ## one in the next table.
            break
        end
        i = after(i, table)
    end
    next = @atomic table.next
    return next === nothing ? nothing : entry_in(E, next, key, h)
end

# The entry of `key` in `values`, with a value, or `nothing`.
function entry(values::KeyedValues{K,R}, key)::Union{Nothing,Entry{K,R}} where {K,R}
    found = entry_in(Entry{K,R}, (@atomic values.table), key, hash(key))
    return found === nothing || (@atomic found.value) === DELETED ? nothing : found
end

# The value of `entry`, or `nothing` once it is deleted.
current(entry::Entry{K,R}) where {K,R} = (value = @atomic entry.value; value isa Mark ? nothing : value::R)

# The next table of `table`, made now if it has none: twice as large as the entries with a value
# need to fill a quarter of it.
function next_table!(values::KeyedValues, table::Table)::Table
    next = @atomic table.next
    next === nothing || return next
    size = max(16, nextpow(2, 4 * max(@atomic(values.count), 1)))
    moving = AtomicMemory{UInt8}(undef, length(table.slots))
    for i in eachindex(moving)
        @atomic :monotonic moving[i] = 0x00
    end
    ## The flags of the move are in place before any task can see the next table.
    @atomicreplace table.moving nothing => moving
    next, _ = @atomicreplace table.next nothing => Table(size)
    return something(next, @atomic table.next)
end

# Move a part of the slots of `table` to its next table.
function help_move!(values::KeyedValues, table::Table)::Nothing
    size = length(table.slots)
    first = (@atomic table.claimed += MOVE_SLOTS) - MOVE_SLOTS
    ## Once every part was taken on and slots still wait, each call goes over the next part again,
    ## in turn, and moves the slots not yet done, so that a task that stopped half way holds back no
    ## other, and no call goes over more than one part.
    if first >= size
        (@atomic table.moved) < size || return nothing
        first = mod((@atomic table.swept += MOVE_SLOTS) - MOVE_SLOTS, size)
    end
    range = (first + 1):min(first + MOVE_SLOTS, size)
    for i in range
        move_slot!(values, table, i)
        GC.safepoint()
    end
    return nothing
end

# Move the slot `i` of `table` to its next table: close it while it is free, or put its entry in the
# next table unless its value is deleted. Any number of tasks may move one slot at once; the one
# that marks the slot done counts it, and makes the next table the table of `values` once every slot
# is done.
function move_slot!(values::KeyedValues{K,R}, table::Table, i::Int)::Nothing where {K,R}
    moving = (@atomic table.moving)::AtomicMemory{UInt8}
    (@atomic moving[i]) == 0x01 && return nothing
    next = (@atomic table.next)::Table
    found = @atomic table.slots[i]
    while found === FREE
        found, _ = @atomicreplace table.slots[i] FREE => CLOSED
    end
    if found isa Entry{K,R}
        value = @atomic found.value
        ## A deleted value is left behind: `GONE` keeps any write from bringing it back here.
        while value === DELETED
            value, _ = @atomicreplace found.value DELETED => GONE
        end
        value === GONE || put_entry!(values, next, found)
    end
    _, done = @atomicreplace moving[i] 0x00 => 0x01
    done && (@atomic table.moved += 1) == length(table.slots) && promote!(values, table)
    return nothing
end

# Make the next table of `table` the table of `values`, and so on while the next table finished
# its own move too. A table can finish its move before the table before it: the task that
# promotes the table before it promotes it then.
function promote!(values::KeyedValues, table::Table)::Nothing
    while (@atomic table.moved) == length(table.slots)
        next = (@atomic table.next)::Table
        _, done = @atomicreplace values.table table => next
        done || return nothing
        table = next
    end
    return nothing
end

# Put `entry` in `table`, or in a table after it, unless it is there already.
function put_entry!(values::KeyedValues, table::Table, entry::Entry)::Nothing
    i = slot(entry.hash, table)
    for _ in 1:length(table.slots)
        found = @atomic table.slots[i]
        if found === FREE
            found, done = @atomicreplace table.slots[i] FREE => entry
            done && ((@atomic table.taken += 1); return nothing)
        end
        found === entry && return nothing
        found === CLOSED && break
        i = after(i, table)
    end
    next = next_table!(values, table)
    help_move!(values, table)
    return put_entry!(values, next, entry)
end

# The entry of `key` in `table` or the tables after it, made and put in a slot when `make` and the
# key has none; `nothing` when it has none and not `make`. The entry never holds `GONE`.
function find_or_make!(values::KeyedValues{K,R}, table::Table, key::K, h::UInt64, make::Bool)::Union{Nothing,Entry{K,R}} where {K,R}
    i = slot(h, table)
    for _ in 1:length(table.slots)
        found = @atomic table.slots[i]
        if found === FREE
            next = @atomic table.next
            next === nothing && !make && return nothing
            if next === nothing && 4 * ((@atomic table.taken) + 1) <= 3 * length(table.slots)
                entry = Entry{K,R}(key, h, DELETED, 0)
                found, done = @atomicreplace table.slots[i] FREE => entry
                done && ((@atomic table.taken += 1); return entry)
            else
                ## A new key goes to the next table once a move started, so that the move ends.
                ## Every task that looks for the key meets this slot first, so closing it keeps a
                ## task that saw no next table from making a second entry of the key here.
                next === nothing && next_table!(values, table)
                found, done = @atomicreplace table.slots[i] FREE => CLOSED
                done && break
            end
        end
        if found isa Entry{K,R}
            if found.hash == h && isequal(found.key, key)
                (@atomic found.value) === GONE || return found
                break
            end
        else
            break
        end
        i = after(i, table)
    end
    next = @atomic table.next
    next === nothing && !make && return nothing
    next = next_table!(values, table)
    make && help_move!(values, table)
    return find_or_make!(values, next, key, h, make)
end

"""
Put under `key` in `values` the value that `change(previous)` gives, where `previous` is the value
there or `nothing`, or delete `key` when it gives `nothing`; the previous value and the new one.
While another task changes the value of `key` first, `change` runs again on the newer value.
"""
function update!(change, values::KeyedValues{K,R}, key::K)::Tuple{Union{Nothing,R},Union{Nothing,R}} where {K,R}
    h = hash(key)
    while true
        ## A deletion of a key without an entry makes none.
        entry = find_or_make!(values, (@atomic values.table), key, h, change(nothing) !== nothing)
        entry === nothing && return (nothing, nothing)
        found = @atomic entry.value
        while found !== GONE
            previous = found isa Mark ? nothing : found::R
            new = change(previous)::Union{Nothing,R}
            new === nothing && previous === nothing && return (nothing, nothing)
            found, done = @atomicreplace entry.value found => something(new, DELETED)
            if done
                new === nothing || (@atomic entry.use = Int(time_ns()))
                (previous === nothing) != (new === nothing) && (@atomic values.count += new === nothing ? -1 : 1)
                return (previous, new)
            end
        end
        ## A move left the deleted entry behind: the key gets a new entry in the next table.
    end
end

"""Put `value` under `key` in `values`, in place of the value there."""
Base.setindex!(values::KeyedValues{K,R}, value::R, key::K) where {K,R} =
    (update!(Returns(value), values, key); nothing)

"""The value under `key`, or `default` when `values` has none."""
function Base.get(values::KeyedValues{K,R}, key, default) where {K,R}
    found = entry(values, key)
    found === nothing && return default
    value = @atomic found.value
    return value isa Mark ? default : value::R
end

Base.haskey(values::KeyedValues, key) = entry(values, key) !== nothing

Base.delete!(values::KeyedValues{K}, key::K) where {K} = (update!(Returns(nothing), values, key); nothing)

"""Delete the value under `key` from `values` if it is `value` itself, and not a value put since."""
delete_if!(values::KeyedValues{K}, key::K, value) where {K} =
    (update!(previous -> previous === value ? nothing : previous, values, key); nothing)

"""Put `value` under `key` in `values` unless it has a value there; whether it put it."""
insert_new!(values::KeyedValues{K,R}, key::K, value::R) where {K,R} =
    first(update!(previous -> something(previous, Some(value)), values, key)) === nothing

"""
Call `f` on the entry of each value of `values`, once each. A key that a task writes for the first
time meanwhile may be left out, and a value that a task changes meanwhile may be the one before or
after the change.
"""
function each_entry(f, values::KeyedValues{K,R})::Nothing where {K,R}
    ## A move that started is finished first, as the keys written during a move are only in the
    ## next table. A move that starts after this keeps every entry in the slots of this table.
    table = @atomic values.table
    while (@atomic table.next) !== nothing
        help_move!(values, table)
        GC.safepoint()
        table = @atomic values.table
    end
    for i in eachindex(table.slots)
        found = @atomic table.slots[i]
        found isa Entry{K,R} && !((@atomic found.value) isa Mark) && f(found)
    end
    return nothing
end

"""The values of `values`; exact while no task writes it."""
Base.length(values::KeyedValues) = (n = Ref(0); each_entry(_ -> n[] += 1, values); n[])

Base.Dict(values::KeyedValues{K,R}) where {K,R} =
    (dict = Dict{K,R}(); each_entry(entry -> (value = current(entry); value === nothing || (dict[entry.key] = value)), values); dict)
