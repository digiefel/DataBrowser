@testsetup module StorageTests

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
    text::Any
    metadata::Dict
end
API.id(item::TextItem) = item.id
API.data(item::TextItem) = item.text
API.metadata(item::TextItem) = item.metadata
API.reconstruct(::Type{TextItem}, id::AbstractString, text, metadata::Dict) =
    TextItem(id, text, metadata)
table(id, values) = TableItem(id, (x=values,), Dict{Symbol,Any}())

# A module whose name is not an identifier, as the ones that a notebook or a test runner makes.
const NOTEBOOK = Core.eval(Main, :(module $(Symbol("##notebook#1")) struct Point; x::Int; y::Int; end end))

mutable struct Counter <: API.AbstractDataItem
    id::String
    n::Int
end
API.id(item::Counter) = item.id
API.data(item::Counter) = item.n
API.metadata(::Counter) = Dict{Symbol,Any}()
API.reconstruct(::Type{Counter}, id::AbstractString, n, ::Dict) = Counter(id, n)

mutable struct Box
    values::Vector{Vector{Float64}}
    note::Any
end
struct Holder
    box::Box
    table::NamedTuple
    lookup::Dict{Symbol,Any}
end

mutable struct Node
    name::String
    parent::Union{Nothing,Node}
    children::Vector{Node}
end

export API, Box, Counter, Holder, NOTEBOOK, Node, TableItem, TextItem, table

end

@testitem "native memory storage" setup=[StorageTests] begin
    store = MemoryCache()
    write(store, 1, table("one", zeros(1000)))
    @test read(store, TableItem, 1).data.x == zeros(1000)
    @test API.stored_size(store, TableItem, 1) >= 8000
    @test_throws KeyError read(store, TableItem, 2)
    @test isnothing.(read(store, TableItem, [1, 2])) == [false, true]
    # An item is saved under its type and its key.
    write(store, 1, TextItem("one", "text", Dict()))
    @test read(store, TextItem, 1).text == "text"
    @test haskey(store, TableItem, 1)
    delete!(store, TextItem, 1)
    @test !haskey(store, TextItem, 1)
    # Data can refer to itself, as a figure does.
    itself = IdDict{Symbol,Any}()
    itself[:itself] = itself
    write(store, 3, TextItem("three", "text", Dict(:data => itself)))
    copied = read(store, TextItem, 3).metadata[:data]
    @test copied !== itself && copied[:itself] === copied
end

@testitem "a value taken out of the memory cache is the one written, and no reader sees its later changes" setup=[StorageTests] begin
    cache = MemoryCache()
    for key in 1:200
        write(cache, key, table("one", ones(10_000)))
        readers = [Threads.@spawn only(read(cache, TableItem, [key])) for _ in 1:3]
        taken = pop!(cache, TableItem, key)
        taken.data.x .= 2.0
        @test !haskey(cache, TableItem, key)
        # Each reader got the value as it was written, or came after it left.
        @test all(found -> found === nothing || all(==(1.0), found.data.x), fetch.(readers))
    end
    @test pop!(cache, TableItem, 1) === nothing
    @test cache.bytes[] == 0
end

@testitem "the memory cache drops first what no job needs, then what is quick to compute, then what was used longest ago" setup=[StorageTests] begin
    cache = MemoryCache()
    for key in 1:4
        write(cache, key, table("slow", [1.0]))
        write(cache, key, TextItem("quick", "text", Dict()))
    end
    read(cache, TextItem, 2)
    kept(T) = filter(key -> haskey(cache, T, key), 1:4)
    # A job waits for the values with the key 1. Each step drops two values, one at a time.
    speeds = IdDict{Type,Float64}(TableItem => 10.0, TextItem => 0.01)
    drop() = for _ in 1:2 DataBrowserCache.drop!(cache, cache.bytes[] - 1, Set(UInt64[1]), speeds) end
    drop()
    @test kept(TextItem) == [1, 2] && kept(TableItem) == 1:4
    drop()
    @test kept(TextItem) == [1] && kept(TableItem) == [1, 3, 4]
end

@testitem "DuckDB storage keeps values after closing" setup=[StorageTests] begin
    mktempdir() do dir
        path = joinpath(dir, "values.duckdb")
        store = DuckDBStore(path)
        write(store, 4, TableItem("table", (x=[1.0, 2.0], y=[3, 4]), Dict{Symbol,Any}(:n => 2)))
        # A group that `reconstruct` cannot rebuild is kept whole.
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

@testitem "a store gives back lists, dictionaries and named tuples in the metadata, also empty ones" setup=[StorageTests] begin
    mktempdir() do dir
        path = joinpath(dir, "values.duckdb")
        full = Dict{Symbol,Any}(:units => ["µm", "Ω cm"], :levels => [1.5, missing], :gains => Dict("µ" => 2.5), :probe => (tip="W", angles=[45.0]))
        empty = Dict{Symbol,Any}(:units => String[], :levels => Union{Missing,Float64}[], :gains => Dict{String,Float64}(), :probe => (tip="", angles=Float64[]))
        store = DuckDBStore(path)
        write(store, 1, TextItem("one", "text", empty))
        write(store, 2, TextItem("two", "text", full))
        # The first reads take the values that wait to be written.
        waiting = [read(store, TextItem, key).metadata for key in 1:2]
        close(store)
        store = DuckDBStore(path)
        saved = [read(store, TextItem, key).metadata for key in 1:2]
        close(store)
        @test isequal(waiting, [empty, full]) && isequal(saved, [empty, full])
    end
end

@testitem "a DuckDB store refuses metadata that its column cannot hold, and keeps the other values" setup=[StorageTests] begin
    mktempdir() do dir
        path = joinpath(dir, "values.duckdb")
        store = DuckDBStore(path)
        write(store, 1, TextItem("one", "text", Dict(:limits => Any[1.0])))
        # The first list of this type gave the column its type.
        write(store, 2, TextItem("two", "text", Dict(:limits => Any["high"])))
        write(store, 3, TextItem("three", "text", Dict(:limits => Any[3.0])))
        close(store)
        store = DuckDBStore(path)
        @test !haskey(store, TextItem, 2)
        @test [read(store, TextItem, key).metadata[:limits] for key in (1, 3)] == [[1.0], [3.0]]
        close(store)
    end
end

@testitem "a DuckDB store reads back the lists and the text of a table as they were" setup=[StorageTests] begin
    using DataFrames
    mktempdir() do dir
        path = joinpath(dir, "values.duckdb")
        # More rows than the 2,048 of one chunk of DuckDB.
        rows = repeat(1:4, 1_000)
        lists = DataFrame(
            names=[["µ", "é"], String[], ["a"], ["long text that DuckDB keeps outside the row"]][rows],
            points=[[1.0, missing], Union{Missing,Float64}[], [NaN], [2.0]][rows],
            nested=[[[1], Int[]], Vector{Int}[], [[2, 3]], [[4]]][rows],
            optional=[[1], missing, Int[], [2]][rows],
            text=["a\0b", "", "µ", "c"][rows],
            bytes=[UInt8[0, 255], UInt8[], UInt8[1], UInt8[2]][rows])
        # Text in Latin-1, as some instruments write it.
        latin = DataFrame(unit=["\xb5m", "nm"])
        store = DuckDBStore(path)
        write(store, 1, TextItem("lists", lists, Dict()))
        write(store, 2, TextItem("latin", latin, Dict()))
        close(store)
        store = DuckDBStore(path)
        @test isequal(read(store, TextItem, 1).text, lists)
        @test read(store, TextItem, 2).text == latin
        close(store)
    end
end

@testitem "a DuckDB store reads back data of any shape and size as it was" setup=[StorageTests] begin
    using DataFrames, Dates
    mktempdir() do dir
        path = joinpath(dir, "values.duckdb")
        curve = DataFrame(V=rand(50_000), I=rand(50_000))
        point(n) = (at=(n, 2n), z=complex(n, 0.5))
        values = Any[
            [1.0 2.0; 3.0 4.0], zeros(0, 3), rand(UInt8, 300, 200, 3), rand(ComplexF64, 200, 100), rand(50, 50) .> 0.5,
            rand(100_000), [missing; rand(20_000)], 1:10^9, transpose(rand(2, 3)), view(rand(9, 9), 2:3, :),
            (map=rand(300, 300), curve=curve, gain=2.0), Dict{String,Any}("a" => curve, "b" => [1 2], "c" => nothing),
            Dict("item $n" => n for n in 1:20_000), [point(n) for n in 1:20_000], [Symbol("s", n) for n in 1:20_000],
            [(t=Date(2026) + Day(n), n=n) for n in 1:20_000], (x=[1.0, 2.0], y=[3.0]), DataFrame("Voltage (V)" => [1.0, nothing]),
            "µ"^100_000, typemax(UInt64), big"2"^100, big"0.1", 'µ', sin]
        store = DuckDBStore(path)
        foreach(n -> write(store, n, TextItem("$n", values[n], Dict())), eachindex(values))
        close(store)
        store = DuckDBStore(path)
        for (value, item) in zip(values, read(store, TextItem, eachindex(values)))
            @test typeof(item.text) === typeof(value) && isequal(item.text, value)
        end
        close(store)
    end
end

@testitem "a DuckDB store refuses data that exists only while Julia runs, and keeps the other values" setup=[StorageTests] begin
    mktempdir() do dir
        path = joinpath(dir, "values.duckdb")
        store = DuckDBStore(path)
        write(store, 1, TextItem("one", "kept", Dict()))
        itself = Any[]
        push!(itself, itself)
        scale = 2
        open(joinpath(dir, "log.txt"), "w") do file
            for data in (file, (table=(x=[1],), log=file), x -> scale * x, C_NULL, itself)
                @test_throws ArgumentError write(store, 2, TextItem("two", data, Dict()))
            end
        end
        @test !haskey(store, TextItem, 2)
        @test read(store, TextItem, 1).text == "kept"
        close(store)
    end
end

@testitem "a DuckDB store reads back the data of a type from a module whose name is not an identifier" setup=[StorageTests] begin
    mktempdir() do dir
        path = joinpath(dir, "values.duckdb")
        store = DuckDBStore(path)
        write(store, 1, TextItem("point", NOTEBOOK.Point(1, 2), Dict()))
        close(store)
        store = DuckDBStore(path)
        @test read(store, TextItem, 1).text == NOTEBOOK.Point(1, 2)
        close(store)
    end
end

@testitem "a DuckDB store writes the changes of one key in their order" setup=[StorageTests] begin
    mktempdir() do dir
        path = joinpath(dir, "values.duckdb")
        store = DuckDBStore(path)
        # Whether the file has every change made to the store. The store merges the changes of a
        # key that wait in memory, so each change waits for the one before it to be in the file.
        written() = isempty(Dict(store.queue.pending)) && all(@atomic store.writer.stores) do table
            buffers = @atomic table.buffers
            isempty(buffers.queued) && buffers.writing === nothing
        end
        wait_for_write() = @test timedwait(written, 30) === :ok
        text(c) = string(c)^(2^20)
        for key in 1:3
            write(store, key, TextItem("first", text('a'), Dict()))
            wait_for_write()
            delete!(store, TextItem, key)
            wait_for_write()
            key == 3 && continue
            write(store, key, TextItem("second", text('b'), Dict()))
            wait_for_write()
        end
        close(store)
        store = DuckDBStore(path)
        @test [read(store, TextItem, key).text for key in 1:2] == [text('b'), text('b')]
        @test !haskey(store, TextItem, 3)
        close(store)
    end
end

@testitem "a DuckDB store saves what it could not write once it can write again" setup=[StorageTests] begin
    using Logging
    mktempdir() do dir
        path = joinpath(dir, "values.duckdb")
        errors = TestLogger(min_level=Logging.Error)
        store = with_logger(() -> DuckDBStore(path), errors)
        rename(from, to) = DataBrowserCache._run(store.connection, "ALTER TABLE $from RENAME TO $to")

        # Without one of its tables, each write of the file fails.
        rename("stored_tables", "hidden")
        write(store, 1, table("a", [1, 2]))
        @test timedwait(() -> !isempty(errors.logs), 60) == :ok
        @test read(store, TableItem, 1).data.x == [1, 2]

        rename("hidden", "stored_tables")
        write(store, 2, table("b", [3, 4]))
        close(store)
        store = DuckDBStore(path)
        @test [item.data.x for item in read(store, TableItem, [1, 2])] == [[1, 2], [3, 4]]
        close(store)
    end
end

@testitem "a DuckDB store saves and reads more data than fits in its memory" setup=[StorageTests] begin
    mktempdir() do dir
        path, limit = joinpath(dir, "values.duckdb"), DataBrowserCache.CACHE_MEMORY_LIMIT_MIB[]
        set_cache_memory_limit!(64)
        try
            array(n) = TextItem("array", fill(n, 100, 100, 1000), Dict{Symbol,Any}())
            series(n) = TextItem("series", (values=fill(n, 1_000_000), note="a"), Dict{Symbol,Any}())
            items = [array(1.0); series.(2.0:9.0)]
            store = DuckDBStore(path)
            foreach(n -> write(store, n, items[n]), eachindex(items))
            close(store)
            store = DuckDBStore(path)
            @test [item.text for item in read(store, TextItem, eachindex(items))] == [item.text for item in items]
            close(store)
        finally
            set_cache_memory_limit!(limit)
        end
    end
end

@testitem "a reopened DuckDB store replaces, deletes and prunes values that it did not read" setup=[StorageTests] begin
    mktempdir() do dir
        path = joinpath(dir, "values.duckdb")
        item(id, x) = TableItem(id, (x=[x],), Dict{Symbol,Any}(:x => x))
        store = DuckDBStore(path)
        write(store, 1, item("a", 1.0))
        write(store, 2, TextItem("text", "removed", Dict()))
        write(store, 3, item("a", 3.0))
        write(store, 5, item("b", 5.0))
        close(store)
        # The store opens without reading these values, so each change finds them by key.
        store = DuckDBStore(path)
        write(store, 1, item("a", 9.0))
        delete!(store, TextItem, 2)
        # The revision 3 of the item "a" is an earlier version, which closing deletes.
        DataBrowserCache.prune!(store, Dict{Type,Set{UInt64}}(TableItem => Set{UInt64}([1, 5])))
        close(store)
        store = DuckDBStore(path)
        @test read(store, TableItem, 1).data.x == [9.0]
        @test read(store, TableItem, 1).metadata[:x] == 9.0
        @test read(store, TableItem, 5).data.x == [5.0]
        @test !haskey(store, TextItem, 2)
        @test !haskey(store, TableItem, 3)
        close(store)
        # No rows of the deleted values stay in the file.
        DuckDB = DataBrowserCache.DuckDB
        database = DuckDB.DB(path)
        count(table) = only(DuckDB.DBInterface.execute(database, "SELECT count(*) AS n FROM $table")).n
        @test [count(table) for table in ("stored_tables", "stored_items", "stored_item_metadata")] == [2, 2, 2]
        @test count("table_0") == 2
        DuckDB.DBInterface.close!(database)
    end
end

@testitem "a read of a DuckDB store waits for no other thread" setup=[StorageTests] begin
    mktempdir() do dir
        path = joinpath(dir, "values.duckdb")
        store = DuckDBStore(path)
        write(store, 1, table("one", [1.0, 2.0]))
        close(store)
        store = DuckDBStore(path)
        # The code of a project keeps every other thread busy until the read has ended.
        ended = Threads.Atomic{Bool}(false)
        busy = [Threads.@spawn(while !ended[]; GC.safepoint(); end) for _ in 2:Threads.nthreads()]
        found = try
            read(store, TableItem, 1)
        finally
            ended[] = true
            foreach(wait, busy)
        end
        @test found.data.x == [1.0, 2.0]
        close(store)
    end
end

@testitem "a value never changes once it is in a store" setup=[StorageTests] begin
    mktempdir() do dir
        for store in (MemoryCache(), DuckDBStore(joinpath(dir, "values.duckdb")))
            # Changing a value after `write` leaves the stored value as it was written.
            written = table("one", [1.0, 2.0])
            write(store, 1, written)
            written.data.x[1] = 99.0
            push!(written.metadata, :changed => true)
            @test read(store, TableItem, 1).data.x == [1.0, 2.0]
            @test isempty(read(store, TableItem, 1).metadata)
            # Changing a value after `read` leaves the stored value as it was written.
            given = read(store, TableItem, 1)
            given.data.x[2] = 99.0
            @test read(store, TableItem, 1).data.x == [1.0, 2.0]
            # The same holds for a list in the metadata.
            limits = [1, 2]
            write(store, 3, TextItem("three", "text", Dict(:limits => limits)))
            limits[1] = 99
            read(store, TextItem, 3).metadata[:limits][2] = 99
            @test read(store, TextItem, 3).metadata[:limits] == [1, 2]
            # The same holds for a mutable value.
            counter = Counter("two", 1)
            write(store, 2, counter)
            counter.n = 2
            read(store, Counter, 2).n = 3
            @test read(store, Counter, 2).n == 1
            store isa DuckDBStore && close(store)
        end
    end
end

@testitem "safe_copy copies everything that can change, and nothing else" setup=[StorageTests] begin
    import DataBrowserCache: safe_copy
    original = Holder(Box([[1.0], [2.0]], Dict(:a => [3])), (x=[4.0], name="t"), Dict{Symbol,Any}(:v => [5]))
    copied = safe_copy(original)
    @test isequal(copied.box.values, original.box.values) && copied.box.note == original.box.note
    @test copied.table == original.table && copied.lookup == original.lookup
    # Changing any part of the copy leaves the original as it was.
    copied.box.values[1][1] = 0.0
    push!(copied.box.values, [9.0])
    push!(copied.box.note[:a], 9)
    copied.table.x[1] = 0.0
    push!(copied.lookup[:v], 9)
    copied.box.note = nothing
    @test original.box.values == [[1.0], [2.0]] && original.box.note == Dict(:a => [3])
    @test original.table.x == [4.0] && original.lookup[:v] == [5]
    # A value that holds nothing that can change is its own copy.
    immutable = (1, "two", :three, 4.0)
    @test safe_copy(immutable) === immutable
    # An unassigned element stays unassigned, and a mutable key gets hashed again.
    sparse = Vector{Vector{Int}}(undef, 2)
    sparse[2] = [1]
    @test !isassigned(safe_copy(sparse), 1) && safe_copy(sparse)[2] == [1]
    keyed = Dict([1] => "one")
    @test safe_copy(keyed)[[1]] == "one"
end

@testitem "safe_copy takes a value that refers to itself, and a Regex" setup=[StorageTests] begin
    import DataBrowserCache: safe_copy
    root = Node("root", nothing, Node[])
    push!(root.children, Node("leaf", root, Node[]))
    copied = safe_copy(root)
    @test copied.children[1].parent === copied && copied.children[1].name == "leaf"
    copied.children[1].name = "changed"
    @test root.children[1].name == "leaf"
    # The copy of a Regex still matches once the original is gone.
    copy_of_regex() = safe_copy(Regex("a+b"))
    pattern = copy_of_regex()
    GC.gc(true)
    @test occursin(pattern, "xaab")
end

@testitem "a DuckDB store reads on several tasks at once" setup=[StorageTests] begin
    mktempdir() do dir
        path = joinpath(dir, "values.duckdb")
        store = DuckDBStore(path)
        foreach(k -> write(store, k, table("v$k", [Float64(k)])), 1:200)
        close(store)
        # Reopened, the store reads every value from the file, four tasks at once.
        store = DuckDBStore(path)
        found = fetch.([Threads.@spawn([read(store, TableItem, k).data.x for k in task:4:200]) for task in 1:4])
        @test all(task -> found[task] == [[Float64(k)] for k in task:4:200], 1:4)
        close(store)
    end
end

@testitem "a ring takes the values of many tasks in their order" setup=[StorageTests] begin
    ring = DataBrowserCache.Ring{Tuple{Int,Int}}(8)
    # Four tasks put 10,000 values each into a ring of 8 places, so they wait for room most of the time.
    taken = Tuple{Int,Int}[]
    taker = Threads.@spawn while (found = take!(ring)) !== nothing
        push!(taken, something(found))
    end
    @sync for task in 1:4
        Threads.@spawn foreach(n -> put!(ring, (task, n)), 1:10_000)
    end
    close(ring)
    wait(taker)
    @test length(taken) == 40_000
    @test all(task -> [n for (t, n) in taken if t == task] == 1:10_000, 1:4)
    @test_throws InvalidStateException put!(ring, (0, 0))
end

@testitem "a ring gives every value of a put! that returned, also while it closes" setup=[StorageTests] begin
    # A `put!` that claims its place just before `close` fills it after: one round in many.
    lost = 0
    for _ in 1:200
        ring = DataBrowserCache.Ring{Tuple{Int,Int}}(8)
        taken = Tuple{Int,Int}[]
        taker = Threads.@spawn while (found = take!(ring)) !== nothing
            push!(taken, something(found))
        end
        # Four tasks put until the ring closes, and keep what each `put!` that returned put.
        put = [Tuple{Int,Int}[] for _ in 1:4]
        putters = [Threads.@spawn try
            for n in 1:1_000_000
                put!(ring, (task, n))
                push!(put[task], (task, n))
            end
        catch error
            error isa InvalidStateException || rethrow()
        end for task in 1:4]
        sleep(0.001)
        close(ring)
        foreach(wait, putters)
        wait(taker)
        lost += sort(taken) != sort(reduce(vcat, put))
    end
    @test lost == 0
end

@testitem "a DuckDB store reads at once what tasks write and delete" setup=[StorageTests] begin
    mktempdir() do dir
        path = joinpath(dir, "values.duckdb")
        store = DuckDBStore(path)
        # Four tasks write, delete and write again their own keys, and read each key at once.
        @sync for task in 1:4
            Threads.@spawn for k in task:4:400
                write(store, k, table("a$k", [Float64(k)]))
                @assert read(store, TableItem, k).id == "a$k"
                delete!(store, TableItem, k)
                @assert !haskey(store, TableItem, k) && only(read(store, TableItem, [k])) === nothing
                k % 3 == 0 || write(store, k, table("b$k", [Float64(k)]))
            end
        end
        expected(k) = k % 3 == 0 ? nothing : "b$k"
        @test all(k -> something(only(read(store, TableItem, [k])), (id=nothing,)).id == expected(k), 1:400)
        close(store)
        store = DuckDBStore(path)
        @test all(k -> something(only(read(store, TableItem, [k])), (id=nothing,)).id == expected(k), 1:400)
        close(store)
    end
end

@testitem "a DuckDB store always finds a value that a task writes again and again" setup=[StorageTests] begin
    mktempdir() do dir
        store = DuckDBStore(joinpath(dir, "values.duckdb"))
        # The store writes to its file as often as it can, so that reads meet each step of a write.
        DataBrowserCache.set_write_limits!(store, DataBrowserCache.WriteLimits(interval=0.001))
        write(store, 1, table("a", [0.0]))
        writes = Threads.@spawn for n in 1:2000
            write(store, 1, table("a", [Float64(n)]))
            n % 5 == 0 && sleep(0.001)
        end
        missing_reads = 0
        while !istaskdone(writes)
            missing_reads += only(read(store, TableItem, [1])) === nothing
        end
        wait(writes)
        @test missing_reads == 0
        close(store)
    end
end

@testitem "a DuckDB store keeps a value computed again when a slower read found the old copy unreadable" setup=[StorageTests] begin
    mktempdir() do dir
        path = joinpath(dir, "values.duckdb")
        store = DuckDBStore(path)
        for k in 1:100
            write(store, k, TextItem("old", "old $k", Dict()))
        end
        close(store)
        store = DuckDBStore(path)
        @test all(k -> haskey(store, TextItem, k), 1:100)
        old = [DataBrowserCache.value_record(store, DataBrowserCache.stored_key(TextItem, k)) for k in 1:100]
        # A worker computes each value again and writes it. A slower read, which found the old copy
        # unreadable, then deletes what it found.
        for k in 1:100
            write(store, k, TextItem("new", "new $k", Dict()))
            DataBrowserCache.delete_unreadable!(store, TextItem, k, old[k])
        end
        @test all(k -> read(store, TextItem, k).text == "new $k", 1:100)
        close(store)
        store = DuckDBStore(path)
        @test all(k -> read(store, TextItem, k).text == "new $k", 1:100)
        # With no write since, the read deletes the unreadable copy.
        found = DataBrowserCache.value_record(store, DataBrowserCache.stored_key(TextItem, 1))
        DataBrowserCache.delete_unreadable!(store, TextItem, 1, found)
        close(store)
        store = DuckDBStore(path)
        @test !haskey(store, TextItem, 1)
        close(store)
    end
end

@testitem "a DuckDB store deletes the data of a value that it deletes while a read looks the value up" setup=[StorageTests] begin
    mktempdir() do dir
        path = joinpath(dir, "values.duckdb")
        store = DuckDBStore(path)
        for k in 1:2000
            write(store, k, table("a$k", [Float64(k)]))
        end
        close(store)
        # One task looks up all values in the file at once. As soon as the store knows the middle
        # one, another task deletes it and every value before it. Each value has one row of data.
        store = DuckDBStore(path)
        middle = DataBrowserCache.stored_key(TableItem, 1000)
        @sync begin
            Threads.@spawn read(store, TableItem, collect(1:2000))
            Threads.@spawn begin
                while !DataBrowserCache.known(store, middle) yield() end
                for k in 1000:-1:1
                    delete!(store, TableItem, k)
                end
            end
        end
        close(store)
        database = DataBrowserCache.DuckDB.DB(path)
        tables = [row.table_name for row in DataBrowserCache.DBInterface.execute(database,
            "SELECT table_name FROM information_schema.tables WHERE table_name LIKE 'table_%' AND table_name <> 'table_columns'")]
        @test sum(table -> only(DataBrowserCache.DBInterface.execute(database, "SELECT count(*) AS n FROM \"$table\"")).n,
            tables; init=0) == 1000
        close(database)
    end
end

@testitem "the tables of the items take changes while a read makes temporary tables" begin
    using DataBrowserCache: ItemDatabase, ItemRow, ValueEdit, checkpoint!, edit!, query, read_tables
    table = ItemDatabase(nothing, "project")
    reading = Threads.Atomic{Bool}(true)
    ## The statements of a read of a tree. While they run, DuckDB refuses about half of the checkpoints.
    reads = Threads.@spawn while reading[]
        read_tables(table) do run, stage
            stage("placed", (; id=["a", "b"]))
            run("CREATE OR REPLACE TEMP TABLE found AS SELECT * FROM tags JOIN placed USING (id)")
            run("INSERT INTO found SELECT * FROM tags")
            run("SELECT count(*) FROM items")
        end
    end
    try
        for n in 1:150
            edit!(table, Dict("a" => Set(["tag $n"])))
            edit!(table, ValueEdit[], ItemRow[], String[]; generation=n)
            checkpoint!(table)
        end
        @test query(table, "SELECT tag FROM tags").tag == ["tag 150"]
    finally
        reading[] = false
        wait(reads)
        close(table)
    end
end

@testitem "a value has the same key in the store whatever `Main` has imported" begin
    using DataBrowserCache: TYPE_TEXTS, stored_key
    library = gensym("Library")
    Core.eval(Main, :(module $library; export Sample; struct Sample end; end))
    Sample = getglobal(getglobal(Main, library), :Sample)
    before = stored_key(Sample, 1)
    Core.eval(Main, :(using .$library))
    # The next session starts without the texts that this one keeps.
    empty!(TYPE_TEXTS())
    @test stored_key(Sample, 1) == before
end
