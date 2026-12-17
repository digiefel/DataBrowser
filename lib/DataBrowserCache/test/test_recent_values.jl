using Test, DataBrowserCache
import DataBrowserCache: RecentValues, read_hit

@testset "recent values keep every write of many tasks at once" begin
    store = RecentValues{Tuple{Type,UInt64},Any}()
    # Four tasks write, read and delete their own keys at once; the keys of one task are those
    # whose remainder by 4 is its number.
    @sync for task in 0:3
        Threads.@spawn for k in UInt64(task):UInt64(4):UInt64(39_999)
            append!(store, (Int, k), Int(k))
            @assert something(read_hit(store, (Int, k))) == k
            k % 3 == 0 && delete!(store, (Int, k))
        end
    end
    @test all(k -> haskey(store, (Int, k)) == (k % 3 != 0), UInt64(0):UInt64(39_999))
    @test all(k -> k % 3 == 0 || something(read_hit(store, (Int, k))) == k, UInt64(0):UInt64(39_999))
    @test length(store) == count(k -> k % 3 != 0, 0:39_999)
    # A key of another type is another key, and a write replaces the value of its key.
    @test read_hit(store, (Float64, UInt64(1))) === nothing
    append!(store, (Int, UInt64(1)), "one")
    @test something(read_hit(store, (Int, UInt64(1)))) == "one"
    @test length(store) == count(k -> k % 3 != 0, 0:39_999)
end

@testset "recent values tell apart keys with equal hashes" begin
    struct SameHash
        n::Int
    end
    Base.hash(::SameHash, h::UInt) = h
    store = RecentValues{SameHash,Int}()
    foreach(n -> append!(store, SameHash(n), n), 1:5)
    @test all(n -> something(read_hit(store, SameHash(n))) == n, 1:5)
    delete!(store, SameHash(3))
    @test read_hit(store, SameHash(3)) === nothing && length(store) == 4
end
