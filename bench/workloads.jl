using DataBrowserAPI
using DataBrowserCache: MemoryCache, DuckDBStore
import DataBrowserAPI as API
import DataBrowserCore.Workspace as Workspace
using Statistics: cov, median, var
using TOML
import Dates
include("memory.jl")

const BENCH_TIMEOUT = 600.0
# 200 items keep the peak memory of the benchmark below 3 GB.
const PAYLOAD_ITEMS = 200
const PAYLOAD_ROWS = 10_000
# Numbers of one-row items in the scaling sweep. Times per item are recorded at the largest.
const SCALING_ITEMS = (2_500, 10_000, 40_000)
# The stores of the items in the scaling sweep: a `MemoryCache`, and a `DuckDBStore` file.
const SCALING_STORES = (:memory, :duckdb)
# An exponent of 1 is time proportional to the number of items, 2 is quadratic growth. Timing noise
# and n log n growth (about 1.1 over these sizes) stay below this limit.
const MAX_EXPONENT = 1.3
# The overhead of the workspace for each item of the scaling sweep, whose `read` and `process` do
# nearly nothing: the time and the bytes allocated by all threads, at the largest size. Allocations
# do not depend on the machine, so they fail the benchmark above their limit; time is noisy, so it
# fails only above twice its limit. The limits are the budget of the workspace: a fixed cost for
# each item, whatever the project's code does and whatever the size of its results.
const OVERHEAD_LIMITS = (process0_us_per_item=3.0, process0_bytes_per_item=30_000.0)
# The large workspace that `measure_reopen` reopens, and the longest that its reopen may take,
# whatever its number of items: until `open_workspace` returns and lists every item, and until a
# client got what it asks for first.
# TODO: 10 million items, once the scan that builds the workspace is cheap enough.
const REOPEN_ITEMS = 1_000_000
const OPEN_LIMIT_S = 1.0
# The items of the opening that `measure_memory` measures.
const MEMORY_ITEMS = 200_000
const USABLE_LIMIT_S = 2.0
# The lines of the tree that DataBrowserLive reads in a window 800 pixels tall: three pages of 38.
const TREE_ROWS = 114
# The longest that closing an idle workspace may take, in seconds, whatever its number of items.
const CLOSE_LIMIT_S = 5.0
const SELECTION_SIZE = 10
const SELECTION_REPEATS = 5
# The scans whose `process` works on each item, as the code of a project does. Many short calls show
# the overhead for each item, and a few long calls show whether every worker thread stays busy. The
# short calls add up to 2 s of work on one thread, and the long ones to 2.5 s: 25 calls split into
# whole rounds of as many calls as threads with little left over, from 1 to 10 threads.
const SHORT_CALLS = (items=20_000, ns=100_000)
const LONG_CALLS = (items=25, ns=100_000_000)
# The scans with work also run with these numbers of threads, each in a Julia process of its own.
# With one thread, only the long calls run: the short calls take as long, and the scan of the
# scaling sweep already shows the overhead for each item.
# TODO: the two processes take about 20 s each to start; load them faster.
const WORK_THREADS = (1, 4)
# The longest that a scan with long calls may take, as a multiple of the fastest scan possible.
# TODO: decide this limit; at 10 threads the loop takes about 0.2 s, so its noise is large.
const LONG_CALLS_LIMIT = 1.2

"""
The time of the fastest scan with long calls on `threads` threads, as a multiple of the plain loop:
the loop runs its calls on every thread, and the workspace on its workers for background work, one
for each thread less the first worker, which runs only what a person asks for, when there are two
or more. On 4 threads, 4/3.
"""
function fastest_long_scan(threads::Int)
    background = threads > 1 ? threads - 1 : 1
    return threads / background
end
# The environment of the benchmark, which the processes of `measure_startup` load.
const BENCH_PROJECT = Base.active_project()

# The timeline of the run: one *span* for each call of `span`, with the row of the timeline of
# `bench/timeline.jl` that shows it and the Unix times when it started and stopped.
const TIMELINE = Dict{String,Any}[]
function span(f, row, name)
    started = time()
    try
        return f()
    finally
        push!(TIMELINE, Dict{String,Any}("row" => row, "name" => name, "start" => started, "stop" => time()))
    end
end

"""
Prepared user value: the benchmark times engine work, not generating or analyzing this data. `S` is
`:read` for what `read` gives, and `:processed` for what `process` gives, so that `process` takes
only what `read` gives.
"""
struct BenchItem{S} <: API.AbstractDataItem
    identity::String
    data::Any
    metadata::Dict{Symbol,Any}
end
BenchItem(identity, data, metadata) = BenchItem{:read}(identity, data, metadata)
API.id(item::BenchItem) = item.identity
API.label(item::BenchItem) = item.identity
API.data(item::BenchItem) = item.data
API.metadata(item::BenchItem) = item.metadata
API.reconstruct(::Type{T}, id::AbstractString, data, metadata::Dict) where {T<:BenchItem} = T(id, data, metadata)

struct BenchSourceItem <: API.AbstractDataSourceItem
    item::BenchItem{:read}
end
# A source item has the id of a file, and its read gives an item with another id, as for most projects.
API.id(item::BenchSourceItem) = API.id(item.item) * ".csv"
API.label(item::BenchSourceItem) = API.id(item)
API.fingerprint(::BenchSourceItem) = 1

struct PreparedSource <: API.AbstractDataSource
    items::Vector{BenchSourceItem}
    ## The source items by their ids, so that the source gives them again, as a folder does.
    by_id::Dict{String,BenchSourceItem}
end
PreparedSource(items::Vector{BenchSourceItem}) = PreparedSource(items, Dict(API.id(x) => x for x in items))
API.id(::PreparedSource) = "prepared-benchmark"
API.label(::PreparedSource) = "Prepared benchmark data"
API.watch_source(source::PreparedSource, on_change; cancel_token) = on_change(API.SourceChanges(source.items; complete=true))
Base.read(source::PreparedSource, ids::Vector{String}) = [get(source.by_id, x, nothing) for x in ids]

"""
Callback counts are correctness checks, not performance measurements. With `values`, the items are
kept in a DuckDB file at that path, so that they remain after a reopen. With `eager`, every item is
processed as soon as it is read.
"""
Base.@kwdef struct BenchProject <: API.AbstractProject
    source::PreparedSource
    reads::Threads.Atomic{Int} = Threads.Atomic{Int}(0)
    processes::Threads.Atomic{Int} = Threads.Atomic{Int}(0)
    values::Union{Nothing,String} = nothing
    eager::Bool = false
    ## The nanoseconds that each `process` works for.
    work_ns::Int = 0
end
API.sources(project::BenchProject) = [project.source]
API.eager(project::BenchProject, ::BenchItem) = project.eager
# What `process` gives goes to the `DuckDBStore` of the workload that has one; what `read` gives goes
# to the default store. The 64 MiB of tables of the cache workload fit in memory with their metadata.
API.storage(project::BenchProject, ::Type{BenchItem{:processed}}) = project.values === nothing ?
    MemoryCache() : DuckDBStore(project.values)

function API.read(project::BenchProject, ::PreparedSource, item::BenchSourceItem)
    Threads.atomic_add!(project.reads, 1)
    return item.item
end
function API.process(project::BenchProject, item::BenchItem{:read})
    Threads.atomic_add!(project.processes, 1)
    work(project.work_ns)
    return BenchItem{:processed}(item.identity, item.data, item.metadata)
end
callback_counts(project::BenchProject) = (project.reads[], project.processes[])

# Work for `ns` nanoseconds that allocates, as the code of a project does.
function work(ns)
    started = time_ns()
    while time_ns() - started < ns
        sort!(rand(256))
    end
end

"""Fixed four-column Float64 tables, prepared before timing and shared by source items."""
function prepared_source(n, rows)
    data = (time=Float64.(1:rows), voltage=sin.(Float64.(1:rows)),
        current=cos.(Float64.(1:rows)), charge=Float64.(0:rows-1) ./ max(rows-1, 1))
    items = [BenchSourceItem(BenchItem("item_$(lpad(i, 6, '0'))", data, header(i))) for i in 1:n]
    return PreparedSource(items)
end

"""
The metadata of item `i`, as the header of a measurement file gives it: 24 values of the types that
real projects use, a few of them shared by many items, such as the sample, and others different for
each item, such as the time of the measurement.
"""
function header(i::Int)::Dict{Symbol,Any}
    started = Dates.DateTime(2025, 1, 1) + Dates.Second(37i)
    return Dict{Symbol,Any}(:number => i, :sample => "RuO2-$(i % 40)", :wafer => "W$(i % 7)",
        :device => "D$(lpad(i % 400, 3, '0'))", :operator => ("anna", "davide", "li")[i % 3 + 1],
        :instrument => "Keithley 2636B", :comment => "Vsweep $(i % 5 + 1) of the series, after anneal",
        :date => Dates.Date(started), :started => started, :temperature_K => 300.0 + 0.25 * (i % 400),
        :field_T => 0.1 * (i % 11), :gate_V => -5.0 + 0.5 * (i % 21), :compliance_A => 1e-3,
        :rate_V_s => 0.05, :points => 201, :repeat => i % 5, :channel => i % 4 + 1,
        :valid => i % 13 != 0, :annealed => i % 2 == 0, :thickness_nm => 12.5 + 0.1 * (i % 9),
        :width_um => 10.0 * (i % 4 + 1), :length_um => 50.0, :voltages_V => [-1.0, -0.5, 0.0, 0.5, 1.0],
        :channels => [1, 2, 3, 4])
end

"""Wait for engine completion and reject timeouts/errors. Close separately waits for disk writes."""
function settle!(ws)
    Workspace.wait_workspace_idle!(ws; timeout=BENCH_TIMEOUT)
    status = Workspace.workspace_status(ws)
    status.busy && error("Benchmark workspace timed out")
    status.level === :error && error("Benchmark workspace failed: $status")
    isempty(status.errors) || error("Benchmark failures: $(status.errors)")
    return nothing
end

"""Materialize exact public IDs; check data outside the timed call."""
function materialize(ws, ids)
    return Workspace.materialize_items(ws, ids)
end
function validate_items(items, ids, rows)
    API.id.(items) == ids || error("Materialization lost or reordered items")
    for item in items
        data = API.data(item)
        length(data.time) == rows || error("Incorrect payload row count")
        (data.time[1], data.time[end]) == (1.0, Float64(rows)) || error("Incorrect payload values")
    end
    return nothing
end
function timed_materialize(ws, ids, rows)
    sample = @timed materialize(ws, ids)
    validate_items(sample.value, ids, rows)
    return sample.time
end

"""
Give each scenario a fresh catalog and store: a workspace keeps them in the folder of the active
environment, so a new temporary folder is the active environment while the scenario runs.
"""
function with_benchmark_cache(f)
    environment = Base.active_project()
    mktempdir() do folder
        Base.set_active_project(joinpath(folder, "Project.toml"))
        try
            return f()
        finally
            Base.set_active_project(environment)
        end
    end
end

"""
Time of the first opening until idle, which reads and processes every item, of closing that idle
workspace, and of a reopen from its index until idle, for sources of increasing size; callbacks only
return prepared data. `store` is `:memory` to keep the items in a `MemoryCache`, or `:duckdb` to keep
them in a `DuckDBStore` file. Each exponent is the least-squares slope of log(time) against
log(number of items). The time to close, and the time and the bytes allocated for each item, are
those of the largest source. The name of each measurement ends with `store`.
"""
function measure_scaling(sources, store::Symbol)
    scan_s, close_s, reopen_s, scan_bytes, reopen_bytes = Float64[], Float64[], Float64[], Int[], Int[]
    for source in sources
        ids = sort([API.id(x.item) for x in source.items])
        with_benchmark_cache() do
            ws = nothing
            file = store === :duckdb ? joinpath(dirname(Base.active_project()), "values.duckdb") : nothing
            try
                project = BenchProject(; source, values=file, eager=true)
                allocated = Base.gc_bytes()
                scan = span("scaling $store", "open $(length(ids))") do
                    @elapsed begin
                        ws = Workspace.open_workspace(project)
                        settle!(ws)
                    end
                end
                push!(scan_s, scan)
                push!(scan_bytes, Base.gc_bytes() - allocated)
                sort(setdiff(Workspace.items(ws), [id(source)])) == ids || error("Incorrect indexed items")
                push!(close_s, span(() -> @elapsed(Workspace.close_workspace!(ws)), "scaling $store", "close $(length(ids))"))
                callback_counts(project) == (length(ids), length(ids)) || error("Unexpected scan callbacks")
                project = BenchProject(; source, values=file, eager=true)
                allocated = Base.gc_bytes()
                reopen = span("scaling $store", "reopen $(length(ids))") do
                    @elapsed begin
                        ws = Workspace.open_workspace(project)
                        settle!(ws)
                    end
                end
                push!(reopen_s, reopen)
                push!(reopen_bytes, Base.gc_bytes() - allocated)
                sort(setdiff(Workspace.items(ws), [id(source)])) == ids || error("Reopen lost items")
                callback_counts(project) == (0, 0) || error("Reopen reran user callbacks")
            finally
                ws === nothing || Workspace.close_workspace!(ws)
            end
        end
    end
    items = [length(source.items) for source in sources]
    measured = (process0_exponent=cov(log.(items), log.(scan_s)) / var(log.(items)),
        process0_us_per_item=last(scan_s) * 1e6 / last(items),
        process0_bytes_per_item=last(scan_bytes) / last(items),
        close_s=last(close_s),
        reopen_exponent=cov(log.(items), log.(reopen_s)) / var(log.(items)),
        reopen_us_per_item=last(reopen_s) * 1e6 / last(items),
        reopen_bytes_per_item=last(reopen_bytes) / last(items))
    return NamedTuple{Symbol.(keys(measured), "_", store)}(Tuple(measured))
end

"""
The time of a plain loop of `process` calls that each work for `ns` nanoseconds, on the threads of
this process, and the time of a scan of the same items, from the opening of the workspace until it
is idle.
"""
function measure_work(source, ns)
    row = "work $(Threads.nthreads(:default))t"
    calls = "$(length(source.items)) × $(ns ÷ 1000) µs"
    loop = span(row, "loop $calls") do
        @elapsed Threads.@threads :dynamic for x in source.items
            work(ns)
        end
    end
    with_benchmark_cache() do
        project = BenchProject(; source, eager=true, work_ns=ns)
        ws = nothing
        try
            scan = span(row, "scan $calls") do
                @elapsed begin
                    ws = Workspace.open_workspace(project)
                    settle!(ws)
                end
            end
            callback_counts(project) == (length(source.items), length(source.items)) || error("Unexpected work callbacks")
            return (; loop, scan)
        finally
            ws === nothing || Workspace.close_workspace!(ws)
        end
    end
end

"""
The scans with work on the threads of this process, each warmed once, then the median of `repeats`
samples: with long calls, the time of the scan divided by the time of the plain loop, and with
short calls, the time for each item beyond the loop. The name of each measurement ends with the
number of threads, as in `process100ms_ratio_4t`.
"""
function measure_work_scans(repeats)
    threads = Threads.nthreads(:default)
    function samples(calls)
        source = prepared_source(calls.items, 1)
        measure_work(source, calls.ns)
        return [(GC.gc(); measure_work(source, calls.ns)) for _ in 1:repeats]
    end
    result = Dict{String,Any}("process100ms_ratio_$(threads)t" => median(s.scan / s.loop for s in samples(LONG_CALLS)))
    if threads > 1
        result["process100us_us_per_item_$(threads)t"] =
            median((s.scan - s.loop) * 1e6 / SHORT_CALLS.items for s in samples(SHORT_CALLS))
    end
    return result
end

"""The scans with work in a new Julia process for each number of threads in `WORK_THREADS`."""
function measure_work_threads(repeats)
    worker = joinpath(@__DIR__, "worker.jl")
    return mktempdir() do folder
        result = Dict{String,Any}()
        for threads in WORK_THREADS
            output = joinpath(folder, "work_$threads.toml")
            julia = `$(Base.julia_cmd()) --startup-file=no --project=$BENCH_PROJECT --threads=$threads,$(Threads.nthreads(:interactive))`
            span("processes", "work $(threads)t") do
                run(addenv(`$julia $worker $output work`, "MB_BENCH_REPEATS" => string(repeats)))
            end
            merge!(result, TOML.parsefile(output))
            append!(TIMELINE, TOML.parsefile(output * ".timeline")["spans"])
        end
        result
    end
end

"""
The memory that the first opening of `MEMORY_ITEMS` one-row items adds to the process, in bytes per
item: the most that the process uses until the workspace is idle, less what it used before. `read`
results stay in the default store, and `process` results go to a `DuckDBStore`. It runs in a new
Julia process, as memory that other workloads freed would hide what the opening takes.
"""
function measure_memory()
    ## A small opening loads the code and the libraries that every opening needs.
    with_benchmark_cache() do
        first_opening(prepared_source(1_000, 1), joinpath(dirname(Base.active_project()), "values.duckdb"), String[])
    end
    source = prepared_source(MEMORY_ITEMS, 1)
    GC.gc(true)
    before = used_memory()
    with_benchmark_cache() do
        ws, idle, peak = nothing, Threads.Atomic{Bool}(false), before
        sampler = Threads.@spawn :interactive while !idle[]
            peak = max(peak, used_memory())
            sleep(0.05)
        end
        try
            ws = Workspace.open_workspace(BenchProject(; source, values=joinpath(dirname(Base.active_project()), "values.duckdb"), eager=true))
            settle!(ws)
        finally
            idle[] = true
            wait(sampler)
            ws === nothing || Workspace.close_workspace!(ws)
        end
        return Dict{String,Any}("process0_memory_bytes_per_item" => (peak - before) / MEMORY_ITEMS)
    end
end

"""The result of [`measure_memory`](@ref) in a new Julia process."""
function measure_memory_process()
    return mktempdir() do folder
        output = joinpath(folder, "memory.toml")
        julia = `$(Base.julia_cmd()) --startup-file=no --project=$BENCH_PROJECT --threads=$(Threads.nthreads(:default)),$(Threads.nthreads(:interactive))`
        span(() -> run(`$julia $(joinpath(@__DIR__, "worker.jl")) $output memory`), "processes", "memory")
        TOML.parsefile(output)
    end
end

"""
The compile time of `startup.jl` in a new Julia process: the first opening of its project, then the
opening of the same workspace again in another process.
"""
function measure_startup()
    script = joinpath(@__DIR__, "startup.jl")
    julia = `$(Base.julia_cmd()) --startup-file=no --project=$BENCH_PROJECT --threads=$(Threads.nthreads(:default)),$(Threads.nthreads(:interactive))`
    return mktempdir() do folder
        seconds = map(("open", "reopen")) do opening
            output = joinpath(folder, "$opening.toml")
            span(() -> run(`$julia $script $folder $output`), "processes", "startup $opening")
            TOML.parsefile(output)["compile_s"]
        end
        (open_compile_s=seconds[1], reopen_compile_s=seconds[2])
    end
end

"""Cache throughput and materialization latency, with identity processing."""
function measure_cache(source)
    with_benchmark_cache() do
        project = BenchProject(; source, values=joinpath(dirname(Base.active_project()), "values.duckdb"))
        ids = [API.id(x.item) for x in source.items]
        selected, remaining = ids[1:SELECTION_SIZE], ids[SELECTION_SIZE+1:end]
        ws = nothing
        bulk = nothing
        try
            # Persist the selected items before the write probe, so concurrent reads are cache hits.
            ws = Workspace.open_workspace(project)
            settle!(ws)
            timed_materialize(ws, selected, PAYLOAD_ROWS)
            settle!(ws)
            Workspace.close_workspace!(ws)
            ws = Workspace.open_workspace(project)
            settle!(ws)
            started = time_ns()
            bulk = Threads.@spawn begin
                result = Workspace.materialize_items(ws, remaining)
                settle!(ws)
                result
            end
            # Submit the same reads alongside every bulk write; either operation may finish first.
            concurrent_samples = [timed_materialize(ws, selected, PAYLOAD_ROWS) for _ in 1:SELECTION_REPEATS]
            written_items = fetch(bulk)
            bulk = nothing
            project.processes[] == length(ids) || error("Expected $(length(ids)) process calls, got $(project.processes[])")
            Workspace.close_workspace!(ws)
            ws = nothing
            write_s = (time_ns() - started) / 1e9
            validate_items(written_items, remaining, PAYLOAD_ROWS)
            written_items = nothing

            saved_counts = callback_counts(project)
            reopen_s = @elapsed begin
                ws = Workspace.open_workspace(project)
                settle!(ws)
            end
            sort(setdiff(Workspace.items(ws), [id(source)])) == sort(ids) || error("Restore lost items")
            read_s = timed_materialize(ws, ids, PAYLOAD_ROWS)
            cached_samples = [timed_materialize(ws, selected, PAYLOAD_ROWS) for _ in 1:SELECTION_REPEATS]
            settle!(ws)
            callback_counts(project) == saved_counts || error("Cache hits reran user callbacks")
            bytes_per_item = PAYLOAD_ROWS * 4 * sizeof(Float64)
            return (concurrent_materialize_ms=median(concurrent_samples) * 1e3,
                write_mib_s=length(remaining) * bytes_per_item / 1024^2 / write_s,
                reopen_ms=reopen_s * 1e3,
                read_mib_s=length(ids) * bytes_per_item / 1024^2 / read_s,
                cached_materialize_ms=median(cached_samples) * 1e3)
        finally
            ws === nothing || Workspace.close_workspace!(ws)
            bulk === nothing || wait(bulk; throw=false)
        end
    end
end

"""
What DataBrowserLive asks for when it opens `examples/planets.jl`, from a tree that selects the
items `selected` and a plot of the metadata of the items `fixed`: the layout, the views and the
status; a page of the tree, its states and its selection; the tables of the kinds of groups, the
tags and the metadata keys; the failed items and the inbox; and the values that the plots draw,
the data of the selected items and the metadata of the fixed ones.
"""
function client!(ws, selected, fixed)
    foreach(address -> Workspace.read(ws, address), ("layout", "views", "status"))
    Workspace.read(ws, "view/tree/output"; count=TREE_ROWS)
    for state in ("first", "expanded", "failed", "collapsed", "sort", "groupby", "filter", "search")
        Workspace.read(ws, "view/tree/state/$state")
    end
    Workspace.read(ws, "view/tree/selection")
    foreach(address -> Workspace.read(ws, address), ("grouptypes", "tags", "metadata"))
    Workspace.read(ws, "failed"; count=0)
    Workspace.read(ws, "inbox"; count=TREE_ROWS)
    ## The two plots of the selected items, and the plot of the metadata of the fixed items.
    foreach(API.data, Workspace.materialize_items(ws, selected))
    ws[fixed]
    return nothing
end

# The first opening of the workspace of `measure_reopen`, which reads and processes every item, then
# shows them in a tree that selects `selected`: the number of items and the time until it closed.
# A function of its own, so that the closed workspace is freed before the reopen: Julia keeps a
# value that a function got alive until the function returns, even after its variable changes.
@noinline function first_opening(source, file, selected)
    started = time()
    ws = Workspace.open_workspace(BenchProject(; source, values=file, eager=true))
    local listed
    try
        settle!(ws)
        Workspace.visualize!(ws, Workspace.TreeView(; selection=API.Selection(selected)); id="tree")
        settle!(ws)
        listed = length(Workspace.items(ws))
    finally
        Workspace.close_workspace!(ws)
    end
    return listed, time() - started
end

"""
The reopen of a workspace of `n` one-row items in a `DuckDBStore`, with a tree that
selects two items, as a person leaves it. `reopen_open_s` is the time until `open_workspace` returns
and lists every item; `reopen_usable_s`, until [`client!`](@ref) got what it asks for; and
`reopen_idle_s`, until the workspace confirmed every computation current. `reopen_scan_s` is the
time of the first opening, which reads and processes every item.
"""
function measure_reopen(n=REOPEN_ITEMS)
    source = prepared_source(n, 1)
    ids = [API.id(x.item) for x in source.items]
    selected, fixed = ids[1:2], ids[round.(Int, range(1, length(ids); length=12))]
    with_benchmark_cache() do
        file = joinpath(dirname(Base.active_project()), "values.duckdb")
        listed, scan_s = first_opening(source, file, selected)
        project = BenchProject(; source, values=file, eager=true)
        started = time()
        ws = Workspace.open_workspace(project)
        try
            open_s = time() - started
            length(Workspace.items(ws)) == listed || error("The reopened workspace does not list every item")
            client!(ws, selected, fixed)
            usable_s = time() - started
            settle!(ws)
            idle_s = time() - started
            callback_counts(project) == (0, 0) || error("Reopen reran user callbacks")
            return (reopen_scan_s=scan_s, reopen_open_s=open_s, reopen_usable_s=usable_s, reopen_idle_s=idle_s)
        finally
            Workspace.close_workspace!(ws)
        end
    end
end

# Add the measurements of `measured` to `result`, and their names to `order`, the order of the lines
# of `status.txt`: the order in which the benchmark takes them. A `Dict` has no order, so its
# measurements follow the order of their names. A measurement taken again, as the work scans on the
# threads of this process and then in a process with the same threads, keeps its first place and
# takes the later value.
function add!(result::Dict{String,Any}, order::Vector{String}, measured)
    for (name, value) in in_order(measured)
        haskey(result, String(name)) || push!(order, String(name))
        result[String(name)] = value
    end
    return result
end
in_order(measured::NamedTuple) = pairs(measured)
in_order(measured::AbstractDict) = sort!(collect(pairs(measured)); by=first)

"""
Warm each operation once, then measure identical workloads with fresh caches. Return the median of
each measurement, under `order` their names in the order in which the benchmark took them, and
under `failed` the measurements that fail their check, each with its limit: time that grows faster
than the number of items, an overhead for each item above `OVERHEAD_LIMITS`, closing that takes more than `CLOSE_LIMIT_S`, a scan with long calls that
takes more than `LONG_CALLS_LIMIT` times the loop, or a reopen of the large workspace that takes
more than `OPEN_LIMIT_S` to open or `USABLE_LIMIT_S` to answer a client. The large workspace is
reopened once, as its scan takes about half a minute.
"""
function run_benchmark(repeats::Int)
    payload_source, scaling_sources = span("run", "prepare") do
        prepared_source(PAYLOAD_ITEMS, PAYLOAD_ROWS), [prepared_source(n, 1) for n in SCALING_ITEMS]
    end
    span("run", "warmup") do
        span(() -> measure_cache(payload_source), "cache", "cache")
        foreach(store -> measure_scaling(scaling_sources, store), SCALING_STORES)
    end
    samples = NamedTuple[]
    for repeat in 1:repeats
        span("run", "repeat $repeat") do
            span(GC.gc, "run", "GC")
            push!(samples, merge(span(() -> measure_cache(payload_source), "cache", "cache"),
                (measure_scaling(scaling_sources, store) for store in SCALING_STORES)...))
        end
    end
    result, order = Dict{String,Any}(), String[]
    add!(result, order, map((measured...) -> median(collect(measured)), samples...))
    add!(result, order, span(measure_reopen, "run", "reopen"))
    add!(result, order, span(() -> measure_work_scans(repeats), "run", "work scans"))
    add!(result, order, span(() -> measure_work_threads(repeats), "run", "work processes"))
    add!(result, order, span(measure_memory_process, "run", "memory process"))
    ## Compile time is the same in each new process: one measurement.
    add!(result, order, span(measure_startup, "run", "startup"))
    result["order"] = order
    ## The limit of each checked measurement; a measurement above its limit fails.
    limits = Dict{String,Float64}()
    for store in SCALING_STORES
        limits["process0_exponent_$store"] = MAX_EXPONENT
        limits["close_s_$store"] = CLOSE_LIMIT_S
        for (name, limit) in pairs(OVERHEAD_LIMITS)
            ## Time fails only above twice its limit.
            limits["$(name)_$store"] = endswith(String(name), "us_per_item") ? 2limit : limit
        end
    end
    limits["reopen_open_s"], limits["reopen_usable_s"] = OPEN_LIMIT_S, USABLE_LIMIT_S
    for name in keys(result)
        ## The overhead of the workspace has the budget of a scan, whatever the time of each call.
        startswith(name, "process100us_us_per_item") && (limits[name] = 2OVERHEAD_LIMITS.process0_us_per_item)
        startswith(name, "process100ms_ratio") &&
            (limits[name] = LONG_CALLS_LIMIT * fastest_long_scan(parse(Int, chop(last(split(name, "_"))))))
    end
    result["limits"] = limits
    result["failed"] = filter(((name, limit),) -> result[name] > limit, limits)
    return result
end
