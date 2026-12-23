# Which Grafico functions make Julia infer the most code for one plot.
#
#     julia --project=bench bench/blame.jl
#
# Run it in a fresh session, with Grafico precompiled without its workload: write a file
# `bench/LocalPreferences.toml` with the two lines `[Grafico]` and `precompile_workload = false`.
# Otherwise the workload has already compiled most of what the plot needs.
#
# The script times type inference of `spec` for a scatter with groups and a legend. It charges the
# inference of each method to the nearest Grafico function that leads to it: the function itself, or
# the Grafico function that called the methods of Base or Makie that were inferred for it. So the
# time of a Grafico function includes the versions of `collect`, `map` or `Dict` that it needs.

using SnoopCompileCore
using Grafico
using Makie: Scatter

rows = [(x = x, y = 2x + offset, chip = chip) for (chip, offset) in (("A", 1.0), ("B", 3.0)) for x in (1.0, 2.0, 3.0)]
plot = data(rows) * mapping(:x, :y; color = binned(:chip)) * visual(Scatter)
elapsed = @elapsed (tinf = @snoop_inference spec(plot))

using SnoopCompile
using SnoopCompile: exclusive

in_grafico(m) = m isa Method && (m.module === Grafico || parentmodule(m.module) === Grafico)
method_of(node) = (mi = Core.MethodInstance(node); mi.def isa Method ? mi.def : nothing)
location(m) = "$(m.name)  $(relpath(string(m.file), pkgdir(Grafico))):$(m.line)"

seconds = Dict{String,Float64}()
frames = Dict{String,Int}()
function charge(node, owner)
    m = method_of(node)
    in_grafico(m) && (owner = location(m))
    seconds[owner] = get(seconds, owner, 0.0) + exclusive(node)
    frames[owner] = get(frames, owner, 0) + 1
    foreach(child -> charge(child, owner), node.children)
end
foreach(child -> charge(child, "(outside Grafico)"), tinf.children)

total = sum(values(seconds))
println("spec of a scatter: ", round(elapsed; digits = 1), " s, of which type inference ", round(total; digits = 1),
    " s in ", sum(values(frames)), " method instances")
println("\nGrafico functions by the inference they lead to (seconds, share, method instances):")
for (owner, t) in first(sort!(collect(seconds); by = last, rev = true), 40)
    println("  ", rpad(round(t; digits = 2), 6), rpad(string(round(Int, 100t / total), " %"), 6), rpad(frames[owner], 7), owner)
end

# The same inference by the function that was inferred, in any package: many versions of one function of Base
# point to a pattern of Grafico's code, such as comprehensions or `map` over closures.
by_function = Dict{String,Tuple{Float64,Int}}()
for node in flatten(tinf)[2:end]
    m = method_of(node)
    key = m === nothing ? "(top level)" : "$(m.module).$(m.name)"
    t, n = get(by_function, key, (0.0, 0))
    by_function[key] = (t + exclusive(node), n + 1)
end
println("\nInferred functions by their time (seconds, share, method instances):")
for (key, (t, n)) in first(sort!(collect(by_function); by = first ∘ last, rev = true), 40)
    println("  ", rpad(round(t; digits = 2), 6), rpad(string(round(Int, 100t / total), " %"), 6), rpad(n, 7), key)
end
by_module = Dict{Module,Tuple{Float64,Int}}()
for node in flatten(tinf)[2:end]
    m = method_of(node)
    m === nothing && continue
    t, n = get(by_module, m.module, (0.0, 0))
    by_module[m.module] = (t + exclusive(node), n + 1)
end
println("\nInferred functions by module:")
for (mod, (t, n)) in first(sort!(collect(by_module); by = first ∘ last, rev = true), 12)
    println("  ", rpad(round(t; digits = 2), 6), rpad(string(round(Int, 100t / total), " %"), 6), rpad(n, 7), mod)
end
