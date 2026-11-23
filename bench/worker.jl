using TOML

output = ARGS[1]
# The engine alone: the workloads use DataBrowserAPI, DataBrowserCache and DataBrowserCore.

include("workloads.jl")
repeats = parse(Int, get(ENV, "MB_BENCH_REPEATS", "3"))
repeats > 0 || error("MB_BENCH_REPEATS must be positive")
result = run_benchmark(repeats)

open(io -> TOML.print(io, result; sorted=true), output, "w")
