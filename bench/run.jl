using TOML
include("memory.jl")

"""Run a worker and give the most memory that it used, in MiB, read every 100 ms."""
function run_worker(command::Cmd)
    process = run(pipeline(command; stdout=stdout, stderr=stderr); wait=false)
    peak = 0
    try
        while process_running(process)
            peak = max(peak, something(used_memory(getpid(process)), 0))
            sleep(0.1)
        end
        success(process) || error("Benchmark worker failed")
    finally
        if process_running(process)
            kill(process)
            wait(process)
        end
    end
    return peak / 2^20
end

"""Measure the engine workload in a fresh Julia process using the supplied Julia command."""
function measure_benchmark(julia::Cmd)
    worker = joinpath(@__DIR__, "worker.jl")
    return mktempdir() do dir
        output = joinpath(dir, "result.toml")
        started = time()
        peak = run_worker(`$julia $worker $output`)
        result = TOML.parsefile(output)
        result["benchmark_s"] = time() - started
        result["peak_memory_mib"] = peak
        # The timeline of the run, which `bench/timeline.jl` shows: the spans that the worker saved,
        # and the loading of the worker until its first span. Like `status.txt`, each run overwrites
        # the file, and git keeps the timeline of each committed run.
        spans = TOML.parsefile(output * ".timeline")["spans"]
        push!(spans, Dict("row" => "run", "name" => "load", "start" => started, "stop" => minimum(p -> p["start"], spans)),
            Dict("row" => "benchmark", "name" => "benchmark", "start" => started, "stop" => started + result["benchmark_s"]))
        open(io -> TOML.print(io, Dict("spans" => spans)), joinpath(@__DIR__, "timeline.toml"), "w")
        return result
    end
end
