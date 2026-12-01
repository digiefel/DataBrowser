using DataBrowserAPI
using DataBrowserCache: MemoryStore, DuckDBStore
import DataBrowserAPI as API
import DataBrowserCore.Workspace as Workspace
using Statistics: cov, median, var
using TOML

const BENCH_TIMEOUT = 120.0
# 200 items keep the peak memory of the benchmark below 3 GB.
const PAYLOAD_ITEMS = 200
const PAYLOAD_ROWS = 10_000
# Numbers of one-row items in the scaling sweep. Times per item are recorded at the largest.
const SCALING_ITEMS = (2_500, 10_000, 40_000)
# The stores of the items in the scaling sweep: the default `MemoryStore`, and a `DuckDBStore` file.
const SCALING_STORES = (:memory, :duckdb)
# An exponent of 1 is time proportional to the number of items, 2 is quadratic growth. Timing noise
# and n log n growth (about 1.1 over these sizes) stay below this limit.
const MAX_EXPONENT = 1.3
# The overhead of the workspace for each item of the scaling sweep, whose `read` and `process` do
# nearly nothing: the time and the bytes allocated by all threads, at the largest size. Allocations
# do not depend on the machine, so they fail the benchmark above their limit; time is noisy, so it
# fails only above twice its limit. The limits are the budget of the workspace: a fixed cost for
# each item, whatever the project's code does and whatever the size of its results.
const OVERHEAD_LIMITS = (scan_us_per_item=3.0, scan_bytes_per_item=2_000.0,
    reopen_us_per_item=3.0, reopen_bytes_per_item=2_000.0)
const SELECTION_SIZE = 10
const SELECTION_REPEATS = 5
# The items of the scan whose `process` works for `WORK_NS` nanoseconds on each item.
const WORK_ITEMS = 2_000
const WORK_NS = 1_000_000
# The environment of the benchmark, which the processes of `measure_startup` load.
const BENCH_PROJECT = Base.active_project()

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
end
API.id(::PreparedSource) = "prepared-benchmark"
API.label(::PreparedSource) = "Prepared benchmark data"
API.watch_source(source::PreparedSource, on_change; cancel_token) = on_change(API.SourceChanges(source.items; complete=true))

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
# The 64 MiB of tables of the cache workload fit in memory with their metadata.
API.storage(project::BenchProject, ::Type{<:BenchItem}) = project.values === nothing ?
    MemoryStore() : DuckDBStore(project.values)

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
    items = [BenchSourceItem(BenchItem("item_$(lpad(i, 6, '0'))", data,
        Dict{Symbol,Any}(:number => i))) for i in 1:n]
    return PreparedSource(items)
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
    Workspace.select!(ws, ids)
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
Time of the first opening, which reads and processes every item and saves the index at close, and
of a reopen from that index, for sources of increasing size; callbacks only return prepared data.
`store` is `:memory` to keep the items in a `MemoryStore`, or `:duckdb` to keep them in a
`DuckDBStore` file. Each exponent is the least-squares slope of log(time) against log(number of
items). The time and the bytes allocated for each item are those of the largest source. The name of
each measurement ends with `store`.
"""
function measure_scaling(sources, store::Symbol)
    scan_s, reopen_s, scan_bytes, reopen_bytes = Float64[], Float64[], Int[], Int[]
    for source in sources
        ids = sort([API.id(x.item) for x in source.items])
        with_benchmark_cache() do
            ws = nothing
            file = store === :duckdb ? joinpath(dirname(Base.active_project()), "values.duckdb") : nothing
            try
                project = BenchProject(; source, values=file, eager=true)
                allocated = Base.gc_bytes()
                scan = @elapsed begin
                    ws = Workspace.open_workspace(project)
                    settle!(ws)
                end
                sort(setdiff(Workspace.query_items(ws), [id(source)])) == ids || error("Incorrect indexed items")
                push!(scan_s, scan + @elapsed(Workspace.close_workspace!(ws)))
                push!(scan_bytes, Base.gc_bytes() - allocated)
                callback_counts(project) == (length(ids), length(ids)) || error("Unexpected scan callbacks")
                project = BenchProject(; source, values=file, eager=true)
                allocated = Base.gc_bytes()
                reopen = @elapsed begin
                    ws = Workspace.open_workspace(project)
                    settle!(ws)
                end
                push!(reopen_s, reopen)
                push!(reopen_bytes, Base.gc_bytes() - allocated)
                sort(setdiff(Workspace.query_items(ws), [id(source)])) == ids || error("Reopen lost items")
                callback_counts(project) == (0, 0) || error("Reopen reran user callbacks")
            finally
                ws === nothing || Workspace.close_workspace!(ws)
            end
        end
    end
    items = [length(source.items) for source in sources]
    measured = (scan_exponent=cov(log.(items), log.(scan_s)) / var(log.(items)),
        scan_us_per_item=last(scan_s) * 1e6 / last(items),
        scan_bytes_per_item=last(scan_bytes) / last(items),
        reopen_exponent=cov(log.(items), log.(reopen_s)) / var(log.(items)),
        reopen_us_per_item=last(reopen_s) * 1e6 / last(items),
        reopen_bytes_per_item=last(reopen_bytes) / last(items))
    return NamedTuple{Symbol.(keys(measured), "_", store)}(Tuple(measured))
end

"""
The time per item that a scan takes beyond a plain loop of the same `process` calls on the same
threads, when each call works for `WORK_NS`. The scan goes from the opening of the workspace until
it is idle.
"""
function measure_work(source)
    loop = @elapsed Threads.@threads :dynamic for x in source.items
        work(WORK_NS)
    end
    with_benchmark_cache() do
        project = BenchProject(; source, eager=true, work_ns=WORK_NS)
        ws = nothing
        try
            scan = @elapsed begin
                ws = Workspace.open_workspace(project)
                settle!(ws)
            end
            callback_counts(project) == (length(source.items), length(source.items)) || error("Unexpected work callbacks")
            return (work_overhead_us_per_item=(scan - loop) * 1e6 / length(source.items),)
        finally
            ws === nothing || Workspace.close_workspace!(ws)
        end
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
            run(`$julia $script $folder $output`)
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
            sort(setdiff(Workspace.query_items(ws), [id(source)])) == sort(ids) || error("Restore lost items")
            read_s = timed_materialize(ws, ids, PAYLOAD_ROWS)
            cached_samples = [timed_materialize(ws, selected, PAYLOAD_ROWS) for _ in 1:SELECTION_REPEATS]
            settle!(ws)
            callback_counts(project) == saved_counts || error("Cache hits reran user callbacks")
            bytes_per_item = PAYLOAD_ROWS * 4 * sizeof(Float64)
            return (write_mib_s=length(remaining) * bytes_per_item / 1024^2 / write_s,
                read_mib_s=length(ids) * bytes_per_item / 1024^2 / read_s,
                cached_materialize_ms=median(cached_samples) * 1e3,
                concurrent_materialize_ms=median(concurrent_samples) * 1e3,
                reopen_ms=reopen_s * 1e3)
        finally
            ws === nothing || Workspace.close_workspace!(ws)
            bulk === nothing || wait(bulk; throw=false)
        end
    end
end

"""
Warm each operation once, then measure identical workloads with fresh caches. Return the median of
each measurement, and under `failed` the measurements that fail their check, each with its limit:
time that grows faster than the number of items, or an overhead for each item above
`OVERHEAD_LIMITS`.
"""
function run_benchmark(repeats::Int)
    payload_source = prepared_source(PAYLOAD_ITEMS, PAYLOAD_ROWS)
    scaling_sources = [prepared_source(n, 1) for n in SCALING_ITEMS]
    work_source = prepared_source(WORK_ITEMS, 1)
    measure_cache(payload_source)
    foreach(store -> measure_scaling(scaling_sources, store), SCALING_STORES)
    measure_work(work_source)
    samples = NamedTuple[]
    for _ in 1:repeats
        GC.gc()
        push!(samples, merge(measure_cache(payload_source),
            (measure_scaling(scaling_sources, store) for store in SCALING_STORES)..., measure_work(work_source)))
    end
    result = Dict{String,Any}(String(name) => median(getproperty.(samples, name))
        for name in keys(first(samples)))
    ## Compile time is the same in each new process: one measurement.
    merge!(result, Dict(String(name) => value for (name, value) in pairs(measure_startup())))
    failed = Dict{String,Float64}()
    for store in SCALING_STORES
        for name in ("scan_exponent_$store", "reopen_exponent_$store")
            result[name] <= MAX_EXPONENT || (failed[name] = MAX_EXPONENT)
        end
        for (name, limit) in pairs(OVERHEAD_LIMITS)
            ## Time fails only above twice its limit.
            limit = endswith(String(name), "us_per_item") ? 2limit : limit
            name = "$(name)_$store"
            result[name] <= limit || (failed[name] = limit)
        end
    end
    ## The overhead of the workspace has the budget of a scan, whatever the time of each call.
    limit = 2OVERHEAD_LIMITS.scan_us_per_item
    result["work_overhead_us_per_item"] <= limit || (failed["work_overhead_us_per_item"] = limit)
    result["failed"] = failed
    return result
end
