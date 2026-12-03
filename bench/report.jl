using Printf

"""
Write the latest measured metrics of `sections` with their input identities and measurement dates
to `status.txt`, and keep the other sections of the file as they were. A metric that failed its
check shows its limit.
"""
function write_report(records; sections=("precompile", "engine"))
    path = joinpath(@__DIR__, "status.txt")
    ## The text of each section of the file, by its name.
    kept = Dict{String,String}()
    for part in split(isfile(path) ? read(path, String) : "", r"^(?=# \w+: )"m)
        found = match(r"^# (\w+): ", part)
        found === nothing || (kept[found[1]] = part)
    end
    open(path, "w") do io
        println(io, "# Julia $(VERSION); $(Threads.nthreads()) threads; $(Sys.CPU_NAME); $(Sys.KERNEL)/$(Sys.ARCH)")
        for name in ("precompile", "engine")
            if !(name in sections) || !haskey(records, name)
                print(io, get(kept, name, ""))
                continue
            end
            record = records[name]
            println(io, "# $name: $(record["measured_at"]); inputs $(record["inputs"])")
            values = name == "precompile" ? Dict("precompile_s" => record["seconds"]) : record["result"]
            failed = get(values, "failed", Dict())
            names = sort(filter(!=("failed"), collect(keys(values))))
            width = maximum(length, names)
            for key in names
                @printf(io, "%s %12.4f", rpad(key, width), values[key])
                haskey(failed, key) ? @printf(io, "   FAILED: limit %.1f\n", failed[key]) : println(io)
            end
        end
    end
    print(read(path, String))
end
