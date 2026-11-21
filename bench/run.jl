using TOML

"""Run a worker and sample its resident memory, including native allocations, every 100 ms."""
function run_worker(command::Cmd)
    process = run(pipeline(command; stdout=stdout, stderr=stderr); wait=false)
    peak_kib = 0
    try
        while process_running(process)
            rss = try
                read(pipeline(`ps -o rss= -p $(getpid(process))`, stderr=devnull), String)
            catch
                process_running(process) && rethrow()
                ""
            end
            isempty(strip(rss)) || (peak_kib = max(peak_kib, parse(Int, strip(rss))))
            sleep(0.1)
        end
        success(process) || error("Benchmark worker failed")
    finally
        if process_running(process)
            kill(process)
            wait(process)
        end
    end
    return peak_kib / 1024
end

"""Measure the engine workload in a fresh Julia process using the supplied Julia command."""
function measure_benchmark(julia::Cmd)
    worker = joinpath(@__DIR__, "worker.jl")
    return mktempdir() do dir
        output = joinpath(dir, "result.toml")
        rss = run_worker(`$julia $worker $output`)
        result = TOML.parsefile(output)
        result["peak_rss_mib"] = rss
        return result
    end
end
