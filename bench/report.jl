using Printf

"""
Write the measured metrics of the engine benchmark, with the commit and the date of the measurement,
to `status.txt`, in the order in which the benchmark took them. A metric with a check shows its
limit, and is marked when it failed.
"""
function write_report(record)
    path = joinpath(@__DIR__, "status.txt")
    open(path, "w") do io
        println(io, "# Julia $(VERSION); $(Threads.nthreads()) threads; $(Sys.CPU_NAME); $(Sys.KERNEL)/$(Sys.ARCH)")
        println(io, "# engine: $(record["measured_at"]); commit $(record["commit"])")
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
