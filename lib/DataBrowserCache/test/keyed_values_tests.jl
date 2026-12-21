@testsetup module KeyedValueTests

using Test, DataBrowserCache
import DataBrowserCache: KeyedValues, next_table!, MOVE_SLOTS

export KeyedValues, MOVE_SLOTS, next_table!

end

@testitem "keyed values keep every write of many tasks at once" setup=[KeyedValueTests] begin
    store = KeyedValues{Tuple{Type,UInt64},Any}()
    # Four tasks write, read and delete their own keys at once; the keys of one task are those
    # whose remainder by 4 is its number.
    @sync for task in 0:3
        Threads.@spawn for k in UInt64(task):UInt64(4):UInt64(39_999)
            store[(Int, k)] = Int(k)
            @assert get(store, (Int, k), nothing) == k
            k % 3 == 0 && delete!(store, (Int, k))
        end
    end
    @test all(k -> haskey(store, (Int, k)) == (k % 3 != 0), UInt64(0):UInt64(39_999))
    @test all(k -> k % 3 == 0 || get(store, (Int, k), nothing) == k, UInt64(0):UInt64(39_999))
    @test length(store) == count(k -> k % 3 != 0, 0:39_999)
    # A key of another type is another key, and a write replaces the value of its key.
    @test get(store, (Float64, UInt64(1)), nothing) === nothing
    store[(Int, UInt64(1))] = "one"
    @test get(store, (Int, UInt64(1)), nothing) == "one"
    @test length(store) == count(k -> k % 3 != 0, 0:39_999)
end

@testitem "keyed values tell apart keys with equal hashes" setup=[KeyedValueTests] begin
    struct SameHash
        n::Int
    end
    Base.hash(::SameHash, h::UInt) = h
    store = KeyedValues{SameHash,Int}()
    foreach(n -> store[SameHash(n)] = n, 1:5)
    @test all(n -> get(store, SameHash(n), nothing) == n, 1:5)
    delete!(store, SameHash(3))
    @test get(store, SameHash(3), nothing) === nothing && length(store) == 4
end

@testitem "keyed values lose no change of many tasks while the table grows" setup=[KeyedValueTests] begin
    values = KeyedValues{Int,Int}()
    # Eight tasks add one to each of 20,000 keys, four times each, while the table grows from 16
    # slots; then four tasks delete the even keys, and four others put them back once.
    @sync for _ in 1:8
        Threads.@spawn for round in 1:4, k in 1:20_000
            DataBrowserCache.update!(n -> something(n, 0) + 1, values, k)
        end
    end
    @test all(k -> get(values, k, 0) == 32, 1:20_000)
    @sync for task in 1:4
        Threads.@spawn for k in task:4:20_000
            iseven(k) && delete!(values, k)
        end
    end
    @test length(values) == 10_000 && !haskey(values, 2) && get(values, 3, 0) == 32
    @sync for _ in 1:4
        Threads.@spawn for k in 2:2:20_000
            DataBrowserCache.insert_new!(values, k, -k)
        end
    end
    @test Dict(values) == Dict(k => (iseven(k) ? -k : 32) for k in 1:20_000)
end

@testitem "a new key written during a move has one entry" setup=[KeyedValueTests] begin
    values = KeyedValues{Int,Int}(4096)
    old = @atomic values.table
    next_table!(values, old)
    # A key whose slot is past the first part of the move, which the write itself moves.
    k = findfirst(k -> DataBrowserCache.slot(hash(k), old) > 2MOVE_SLOTS, 1:10_000)
    values[k] = 1
    # The write goes to the next table and closes the free slot of the key here, so that a task
    # that saw no next table and comes late cannot make a second entry of the key in it.
    @test (@atomic old.slots[DataBrowserCache.slot(hash(k), old)]) === DataBrowserCache.CLOSED
    @test get(values, k, nothing) == 1 && length(values) == 1
end

@testitem "a write of keyed values makes no object besides the entry that stays" setup=[KeyedValueTests] begin
    values = KeyedValues{Int,String}(1_000)
    text, other = "a", "b"
    write(k, value) = (values[k] = value; nothing)
    write(1, text); delete!(values, 1); write(1, text)
    kept = Ref{Any}()
    keep_entry() = (kept[] = DataBrowserCache.Entry{Int,String}(2, hash(2), text, 0); nothing)
    keep_entry()
    entry_bytes = @allocated keep_entry()
    # A new key makes its entry, and a later write or deletion of the key makes nothing.
    @test @allocated(write(2, text)) == entry_bytes
    @test @allocated(write(2, other)) == 0
    @test @allocated(delete!(values, 2)) == 0
    @test @allocated(write(2, text)) == 0
end

@testitem "keyed values grow while a task that moves slots has stopped" setup=[KeyedValueTests] begin
    values = KeyedValues{Int,Int}(4096)
    foreach(k -> values[k] = k, 1:3_000)
    # A task starts the move to a larger table and takes on the first slots, then stops: it moves
    # none of them. Other tasks must still read, write and finish the move.
    table = @atomic values.table
    next_table!(values, table)
    @atomic table.claimed += MOVE_SLOTS
    @sync for task in 1:4
        Threads.@spawn for k in task:4:10_000
            values[k] = -k
        end
    end
    @test (@atomic values.table) !== table
    @test Dict(values) == Dict(k => -k for k in 1:10_000)
end

@testitem "once every part of a move is taken on, each call goes over one part, in turn" setup=[KeyedValueTests] begin
    values = KeyedValues{Int,Int}(8 * MOVE_SLOTS)
    foreach(k -> values[k] = k, 1:5 * MOVE_SLOTS)
    table = @atomic values.table
    next_table!(values, table)
    # Every part is taken on, and a task that took on the third part stopped: the others are done.
    @atomic table.claimed = length(table.slots)
    for i in eachindex(table.slots)
        2MOVE_SLOTS < i <= 3MOVE_SLOTS || DataBrowserCache.move_slot!(values, table, i)
    end
    # The first two calls go over the first two parts, which are done: the third part still waits.
    DataBrowserCache.help_move!(values, table)
    DataBrowserCache.help_move!(values, table)
    @test (@atomic table.moved) == length(table.slots) - MOVE_SLOTS
    DataBrowserCache.help_move!(values, table)
    @test (@atomic table.moved) == length(table.slots) && (@atomic values.table) !== table
    @test Dict(values) == Dict(k => k for k in 1:5 * MOVE_SLOTS)
end
