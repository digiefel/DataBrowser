using Test, DataBrowserCache
import DataBrowserAPI as API

struct TableItem <: API.AbstractDataItem
    id::String
    data::NamedTuple
    metadata::Dict{Symbol,Any}
end
API.id(item::TableItem) = item.id
API.data(item::TableItem) = item.data
API.metadata(item::TableItem) = item.metadata
API.reconstruct(::Type{TableItem}, id::AbstractString, data, metadata::Dict) =
    TableItem(id, NamedTuple(pairs(data)), metadata)

struct TextItem <: API.AbstractDataItem
    id::String
    text::String
    metadata::Dict
end
API.id(item::TextItem) = item.id
API.data(item::TextItem) = item.text
API.metadata(item::TextItem) = item.metadata
API.reconstruct(::Type{TextItem}, id::AbstractString, text, metadata::Dict) =
    TextItem(id, text, metadata)
table(id, values) = TableItem(id, (x=values,), Dict{Symbol,Any}())

@testset "native memory storage" begin
    store = MemoryStore(; max_bytes=20_000)
    write(store, 1, table("one", zeros(1000)))
    write(store, 2, table("two", ones(1000)))
    # The store measures the items on a task of its own: an item has a size once measured.
    @test timedwait(() -> API.stored_size(store, TableItem, 2) > 0, 10) === :ok
    # Reading the item of key 1 makes the item of key 2 the least recently used, so it goes first.
    @test read(store, TableItem, 1).data.x == zeros(1000)
    write(store, 3, table("three", fill(3.0, 1000)))
    @test timedwait(() -> !haskey(store, TableItem, 2), 10) === :ok
    @test haskey(store, TableItem, 1)
    @test !haskey(store, TableItem, 2)
    @test haskey(store, TableItem, 3)
    @test_throws KeyError read(store, TableItem, 2)
    @test isnothing.(read(store, TableItem, [3, 2])) == [false, true]
    # An item is saved under its type and its key.
    write(store, 1, TextItem("one", "text", Dict()))
    @test read(store, TextItem, 1).text == "text"
    @test haskey(store, TableItem, 1)
    delete!(store, TextItem, 1)
    @test !haskey(store, TextItem, 1)
    @test_throws ArgumentError MemoryStore(; max_bytes=-1)
end

@testset "DuckDB storage keeps values after closing" begin
    mktempdir() do dir
        path = joinpath(dir, "values.duckdb")
        store = DuckDBStore(path)
        write(store, 4, TableItem("table", (x=[1.0, 2.0], y=[3, 4]), Dict{Symbol,Any}(:n => 2)))
        # Data that is not a table is serialized. A group that `reconstruct` cannot rebuild is
        # serialized whole.
        write(store, 1, TextItem("one", "kept", Dict(:words => 1)))
        write(store, 2, TextItem("two", "removed", Dict()))
        write(store, 3, API.SourceGroup("group", "group", ["one"]))
        delete!(store, TextItem, 2)
        close(store)
        store = DuckDBStore(path)
        kept = read(store, TextItem, 1)
        @test (kept.text, kept.metadata[:words]) == ("kept", 1)
        @test API.members(read(store, API.SourceGroup, 3)) == ["one"]
        table = read(store, TableItem, 4)
        @test (table.data.x, table.data.y, table.metadata[:n]) == ([1.0, 2.0], [3, 4], 2)
        @test !haskey(store, TextItem, 2)
        @test_throws KeyError read(store, TextItem, 2)
        close(store)
    end
end

@testset "a DuckDB store writes the changes of one key in their order" begin
    mktempdir() do dir
        path = joinpath(dir, "values.duckdb")
        # With a small memory limit, a value of 1 MiB fills the queue of the store, so its write
        # starts at once, and the delete and the next write of its key come in later writes.
        limit = DataBrowserCache.CACHE_MEMORY_LIMIT_MIB[]
        set_cache_memory_limit!(8)
        store = try DuckDBStore(path) finally set_cache_memory_limit!(limit) end
        text(c) = string(c)^(2^20)
        for key in 1:3
            write(store, key, TextItem("first", text('a'), Dict()))
            delete!(store, TextItem, key)
            key == 3 || write(store, key, TextItem("second", text('b'), Dict()))
        end
        close(store)
        store = DuckDBStore(path)
        @test [read(store, TextItem, key).text for key in 1:2] == [text('b'), text('b')]
        @test !haskey(store, TextItem, 3)
        close(store)
    end
end

@testset "a DuckDB store that fails to write a value keeps what it wrote before" begin
    mktempdir() do dir
        path = joinpath(dir, "values.duckdb")
        store = DuckDBStore(path)
        write(store, 1, TextItem("small", "kept", Dict()))
        close(store)
        # DuckDB cannot hold a value larger than its memory limit while it writes it.
        limit = DataBrowserCache.CACHE_MEMORY_LIMIT_MIB[]
        set_cache_memory_limit!(8)
        store = try DuckDBStore(path) finally set_cache_memory_limit!(limit) end
        write(store, 2, TextItem("large", "x"^(32 * 2^20), Dict()))
        close(store)
        store = DuckDBStore(path)
        @test read(store, TextItem, 1).text == "kept"
        @test read(store, TextItem, [2]) == [nothing]
        close(store)
    end
end
