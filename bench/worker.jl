using TOML

output = ARGS[1]
# The engine alone: the workloads use DataBrowserAPI, DataBrowserCache and DataBrowserCore.

include("workloads.jl")
repeats = parse(Int, get(ENV, "MB_BENCH_REPEATS", "3"))
repeats > 0 || error("MB_BENCH_REPEATS must be positive")
# With `work`, only the scans with work, on the threads of this process; with `memory`, only the
# memory of an opening.
only_this = get(ARGS, 2, "")
result = only_this == "work" ? measure_work_scans(repeats) : only_this == "memory" ? measure_memory() : run_benchmark(repeats)

open(io -> TOML.print(io, result; sorted=true), output, "w")
open(io -> TOML.print(io, Dict("spans" => TIMELINE)), output * ".timeline", "w")
