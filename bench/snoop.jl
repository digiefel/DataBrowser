# Where the compile time of the first figures goes, by type inference of each method.
#
#     julia --project=bench -i bench/snoop.jl
#
# Run it in a fresh session. It loads Grafico and CairoMakie while it watches for invalidations,
# draws the six figures of `figures.jl` while it times type inference, and prints:
#
#   - the total time of inference, and the share that starts in a Grafico method
#   - the lines of Grafico that make Julia infer new code while the figures are drawn: a function
#     call whose types inference could not know in advance, followed by the time of that inference
#   - the methods that inference handles most often, which shows many specializations
#   - the methods whose definition invalidates the most compiled code when the packages load
#
# With Grafico as of this commit, the convert method for `Makie.LayoutableSpec` makes inference of
# the first figure take minutes, and the script about half an hour; see firstplot.jl.
#
# The session keeps `tinf` (the inference timings) and `invs` (the invalidations) for SnoopCompile's
# own tools, such as `flamegraph(tinf)` or `ascend` with Cthulhu.

using SnoopCompileCore
invs = @snoop_invalidations using Grafico, CairoMakie
include("figures.jl")
tinf = @snoop_inference for (name, plot) in grafico_figures()
    colorbuffer(Figure(plot))
end

using SnoopCompile
using SnoopCompile: exclusive, inclusive, countchildren

method_of(node) = (mi = Core.MethodInstance(node); mi.def isa Method ? mi.def : nothing)
in_grafico(m) = m isa Method && (m.module === Grafico || parentmodule(m.module) === Grafico)
grafico_src = joinpath(pkgdir(Grafico), "src")
top(pairs, n) = first(sort!(collect(pairs); by = last, rev = true), n)
seconds(t) = rpad(round(t; digits = 2), 6)

inference_total = sum(exclusive, flatten(tinf)) - exclusive(tinf)
under_grafico = Ref(0.0)
function count_under_grafico(node, inside)
    inside |= in_grafico(method_of(node))
    inside && (under_grafico[] += exclusive(node))
    foreach(child -> count_under_grafico(child, inside), node.children)
end
foreach(child -> count_under_grafico(child, false), tinf.children)
println("type inference while drawing: ", seconds(inference_total), "s, of which ",
        seconds(under_grafico[]), "s in Grafico methods and the methods they call")

# Inference starts again each time a call's types are known only at run time. The first line of
# Grafico in the backtrace of that moment is the line to change.
by_line = Dict{String,Float64}()
callees = Dict{String,Dict{String,Float64}}()
for child in tinf.children
    child.bt === nothing && continue
    frame = findfirst(sf -> startswith(string(sf.file), grafico_src), stacktrace(child.bt))
    line = frame === nothing ? "(no Grafico line)" : let sf = stacktrace(child.bt)[frame]
        "$(sf.func)  $(relpath(string(sf.file), pkgdir(Grafico))):$(sf.line)"
    end
    by_line[line] = get(by_line, line, 0.0) + inclusive(child)
    m = method_of(child)
    callee = m === nothing ? "?" : "$(m.module).$(m.name)"
    d = get!(callees, line, Dict{String,Float64}())
    d[callee] = get(d, callee, 0.0) + inclusive(child)
end
println("\nLines that start inference, by its time in seconds, with the functions inferred:")
for (line, t) in top(by_line, 30)
    println("  ", seconds(t), line, "   → ", join(("$c $(round(s; digits = 2))" for (c, s) in top(callees[line], 3)), ", "))
end

println("\nMethods that inference handles most often (specializations, seconds):")
counts = Dict{Method,Int}()
times = Dict{Method,Float64}()
for node in flatten(tinf)
    m = method_of(node)
    m === nothing && continue
    counts[m] = get(counts, m, 0) + 1
    times[m] = get(times, m, 0.0) + exclusive(node)
end
for (m, n) in top(counts, 20)
    println("  ", rpad(n, 5), seconds(times[m]), m.module, ".", m.name, "  ", basename(string(m.file)), ":", m.line)
end

trees = invalidation_trees(invs)
println("\nInvalidations while loading: ", length(uinvalidated(invs)), " method instances; the largest:")
for tree in last(trees, 8)
    println("  ", rpad(countchildren(tree), 6), tree.method)
end
