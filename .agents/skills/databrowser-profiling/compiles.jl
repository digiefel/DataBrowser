# Sum a compile trace by the module of each compiled function, and tell apart the methods compiled
# for types that a project shapes: the types of its script (`Main`), and the types of
# DataBrowserRecipes that carry its names, such as `Project{:var"RuO2 v4"}` or
# `NamedCollection{:site, DataBrowserRecipes.Processed{1}}`. Then list the largest compiles.
#
#     julia compiles.jl <trace> [count]
#
# The trace is the output of `--trace-compile=<file> --trace-compile-timing`, or the standard error
# of a session that called `ccall(:jl_force_trace_compile_timing_enable, Cvoid, ())` after its
# `using` lines, which leaves out the compiling of the packages as they load.
trace = ARGS[1]
count = length(ARGS) > 1 ? parse(Int, ARGS[2]) : 25
shaped = r"Main\.|Project\{:|RegisteredDataItem\{:|NamedCollection\{:"
compiles = Tuple{Float64,String}[]
for line in eachline(trace)
    found = match(r"^#=\s*([\d.]+) ms =# precompile\(Tuple\{(.*)\}\)", line)
    found === nothing || push!(compiles, (parse(Float64, found[1]) / 1e3, found[2]))
end
# The module of the function: the first word of the first type of the signature, as in
# `typeof(DataBrowser.batch)` or `DataBrowser.var"#serve##10"{…}`. A call with keywords starts with
# `typeof(Core.kwcall)` and the named tuple of the keywords; the function follows them.
function owner(signature)
    found = match(r"^(?:typeof\(Core\.kwcall\), .*?, (?=typeof\())?(?:typeof\(|Type\{)?([A-Za-z]\w*)", signature)
    return found === nothing ? "?" : found[1]
end
total = sum(first, compiles; init=0.0)
println("$(round(total; digits=1)) s in $(length(compiles)) compiles; ",
    "$(round(sum(first, filter(c -> occursin(shaped, c[2]), compiles); init=0.0); digits=1)) s for types that the project shapes")
modules = Dict{String,Vector{Float64}}()
for (seconds, signature) in compiles
    times = get!(modules, owner(signature), [0.0, 0.0])
    times[1] += seconds
    occursin(shaped, signature) && (times[2] += seconds)
end
for (name, (seconds, project)) in first(sort(collect(modules); by=x -> -x[2][1]), 15)
    println(rpad("  $name", 32), lpad(round(seconds; digits=2), 7), " s, of which for the project's types ", round(project; digits=2), " s")
end
println("largest:")
for (seconds, signature) in first(sort(compiles; rev=true), count)
    println(lpad(round(Int, 1e3 * seconds), 8), " ms  ", first(signature, 180))
end
