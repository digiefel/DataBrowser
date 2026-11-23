using DataBrowserAPI: AbstractDataItem
using Test, DataBrowserCache, DataBrowserAPI, Tables

struct CacheItem <: AbstractDataItem end

"""Save the record of a computation, by default the first, with key 1, which gives one item for each metadata dictionary."""
function store_fixture_item!(cache, metadata...; key=computation_key!(cache, Int64[7]))
    cache[key] = (; revision=UInt64(1), result_revision=UInt64(1), item_revision=UInt64(0), type=Vector{CacheItem}, failure="",
        items=SavedItem[(; key=item_key!(cache, key, "item$i"), depth=Int8(1), label="item", type=CacheItem, members=nothing)
            for i in eachindex(metadata)], metadata=Dict{Symbol,Any}[Dict{Symbol,Any}(x) for x in metadata])
end
saved(cache) = only(values(read(cache.item_metadata)))

@testset "in-memory storage supports queries without touching the cache file" begin
    mktempdir() do dir
        path = joinpath(dir, "cache.duckdb")
        existing = "existing cache file"
        write(path, existing)
        identity = ProjectCacheIdentity("memory", "source", "source", path)
        cache = open_cache_db(identity; persistent=false, rebuild=true)
        try
            store_fixture_item!(cache, Dict{Symbol,Any}(:total => 2))
            @test saved(cache)[:total] == 2
            @test timedwait(() -> !cache_has_pending_writes(cache), 20) === :ok
            @test query_items(cache, "total = 2") == ["item1"]
        finally
            close_cache_db!(cache)
        end
        @test read(path, String) == existing
        cache = open_cache_db(identity; persistent=false)
        try
            @test isempty(keys(cache))
        finally
            close_cache_db!(cache)
        end
    end
end

@testset "item records survive reopening" begin
    mktempdir() do dir
        identity = ProjectCacheIdentity("test", "source", "source", joinpath(dir, "cache.duckdb"))
        cache = open_cache_db(identity)
        try
            @test isempty(keys(cache))
            store_fixture_item!(cache, Dict{Symbol,Any}(:total => 5))
        finally
            close_cache_db!(cache)
        end
        other_source = ProjectCacheIdentity("test", "other", "other", identity.cache_path)
        other_project = ProjectCacheIdentity("other", "source", "source", identity.cache_path)
        @test_throws ProjectCacheError open_cache_db(other_source)
        @test_throws ProjectCacheError open_cache_db(other_project)
        cache = open_cache_db(identity)
        try
            @test saved(cache)[:total] == 5
            delete!(cache, 1)
        finally
            close_cache_db!(cache)
        end
        cache = open_cache_db(identity)
        try
            @test isempty(keys(cache))
        finally
            close_cache_db!(cache)
        end
        @test_throws ProjectCacheError open_cache_db(other_source)
        cache = open_cache_db(other_source; rebuild=true)
        try
            @test isempty(keys(cache))
        finally
            close_cache_db!(cache)
        end
        @test_throws ProjectCacheError open_cache_db(identity)
    end
end

@testset "a cache file opens only once in a session" begin
    mktempdir() do dir
        identity = ProjectCacheIdentity("test", "source", "source", joinpath(dir, "cache.duckdb"))
        cache = open_cache_db(identity)
        try
            @test_throws ErrorException open_cache_db(identity)
            @test_throws ErrorException open_cache_db(identity; rebuild=true)
        finally
            close_cache_db!(cache)
        end
        close_cache_db!(open_cache_db(identity))
    end
end

@testset "the cache saves a record whole, or throws and keeps none of it" begin
    mktempdir() do dir
        cache = open_cache_db(ProjectCacheIdentity("test", "source", "source", joinpath(dir, "cache.duckdb")))
        try
            key = computation_key!(cache, Int64[7])
            @test_throws ErrorException store_fixture_item!(cache, Dict(:x => 1), Dict(:x => sin); key)
            @test get(cache, key, nothing) === nothing
            store_fixture_item!(cache, Dict(:x => 1.5); key)
            @test saved(cache)[:x] == 1.5
        finally
            close_cache_db!(cache)
        end
    end
end

@testset "a dictionary in the metadata keeps the keys of each item after reopening" begin
    mktempdir() do dir
        identity = ProjectCacheIdentity("test", "source", "source", joinpath(dir, "cache.duckdb"))
        fits = [Dict(:slope => 1.0, :offset => 2.0), Dict(:slope => 3.0, :curvature => 4.0)]
        cache = open_cache_db(identity)
        try
            store_fixture_item!(cache, (Dict{Symbol,Any}(:fit => fit) for fit in fits)...)
        finally
            close_cache_db!(cache)
        end
        cache = open_cache_db(identity)
        try
            metadata = read(cache.item_metadata)
            @test [metadata[item.key][:fit] for item in get(cache, 1, nothing).items] == fits
            @test [item_identity(cache, item.key).id for item in get(cache, 1, nothing).items] == ["item1", "item2"]
        finally
            close_cache_db!(cache)
        end
    end
end
