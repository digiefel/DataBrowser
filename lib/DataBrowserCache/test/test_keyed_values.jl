using Test, DataBrowserCache
import DataBrowserCache: KeyedValues

@testset "keyed values keep every write of many tasks at once" begin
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

@testset "keyed values tell apart keys with equal hashes" begin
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
