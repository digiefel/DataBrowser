using Printf
import Pkg

"""
The machine of a run, as `Intel(R) Xeon(R) Processor @ 2.10GHz; 4 cores; 16 GB; GitHub`: the name that
its processor gives itself, the logical cores, the memory, and where it is, for a machine of GitHub Actions
or of Claude Code's cloud.
"""
function machine()
    ## The name comes from the processor, and `;` separates the parts of the line.
    model = replace(strip(first(Sys.cpu_info()).model), ';' => ',')
    parts = [model, "$(Sys.CPU_THREADS) cores", "$(round(Int, Sys.total_memory() / 2^30)) GB"]
    haskey(ENV, "GITHUB_ACTIONS") && push!(parts, "GitHub")
    haskey(ENV, "CLAUDE_CODE_REMOTE") && push!(parts, "Claude Code")
    return join(parts, "; ")
end

"""
The versions of the registered packages that the packages of this repository load, as
`Arrow 3.0.1, DuckDB 2.0.0`. No manifest is committed, so each run takes the newest versions that fit,
and a new version can change a measurement without a change of the code.
"""
function package_versions()
    packages = Pkg.dependencies()
    loaded = Set(uuid for info in values(packages) if info.is_tracking_path for uuid in values(info.dependencies))
    versions = [(info.name, info.version) for (uuid, info) in packages
        if uuid in loaded && info.is_tracking_registry && info.version !== nothing]
    return join(("$name $version" for (name, version) in sort!(versions)), ", ")
end

"""
Write the measured metrics of the engine benchmark, with the commit, the date of the measurement, the
machine and the versions of the packages, to `status.txt`, in the order in which the benchmark took
them. A metric with a check shows its limit, and is marked when it failed.
"""
function write_report(record)
    path = joinpath(@__DIR__, "status.txt")
    open(path, "w") do io
        println(io, "# Julia $(VERSION); $(Threads.nthreads()) threads; $(Sys.CPU_NAME); $(Sys.KERNEL)/$(Sys.ARCH)")
        println(io, "# engine: $(record["measured_at"]); commit $(record["commit"])")
        println(io, "# machine: $(machine())")
        println(io, "# packages: $(package_versions())")
        values = record["result"]
        failed, limits = get(values, "failed", Dict()), get(values, "limits", Dict())
        names = values["order"]
        width = maximum(length, names)
        for key in names
            @printf(io, "%s %12.4f", rpad(key, width), values[key])
            haskey(limits, key) ? @printf(io, "   %slimit %.1f\n", haskey(failed, key) ? "FAILED: " : "", limits[key]) : println(io)
        end
    end
    print(read(path, String))
end
