# Whether the code that Grafico's workload compiles stays valid once Grafico and CairoMakie are loaded.
#
#     julia --project=bench bench/invalidations.jl
#
# Run it in a fresh session. It loads the packages while SnoopCompile watches for invalidations, the
# compiled code that a new method makes Julia discard, and prints how many method instances each
# package loses, with the methods that caused the most. Then it checks whether the main entry points
# of a figure still have valid compiled code, as the workload left them.

using SnoopCompileCore
invalidations = @snoop_invalidations using Grafico, CairoMakie
# A method instance has valid compiled code when its newest compiled version is valid in the current world.
# The check runs before SnoopCompile loads, because loading it discards more compiled code.
valid(mi) = isdefined(mi, :cache) && mi.cache.max_world == typemax(UInt)
entry_points = map((Grafico._compile_plain_plot, Grafico.panels_spec, Grafico.getlabeledarray)) do f
    found = [mi for m in methods(f) for mi in Base.specializations(m) if isdefined(mi, :cache)]
    (nameof(f), count(valid, found), length(found))
end
# All the method instances of Grafico and its extension that have compiled code, most of which the
# workload compiled, and how many of them are still valid.
own = Core.MethodInstance[]
Base.visit(Core.methodtable) do m
    parentmodule(m.module) === Grafico || m.module === Grafico || return
    append!(own, mi for mi in Base.specializations(m) if isdefined(mi, :cache))
end
own_valid = count(valid, own)

using SnoopCompile

lost = uinvalidated(invalidations)
by_module = Dict{Module,Int}()
for mi in lost
    mi isa Core.MethodInstance && mi.def isa Method || continue
    by_module[mi.def.module] = get(by_module, mi.def.module, 0) + 1
end
println("invalidated method instances: ", length(lost))
for (mod, n) in sort!(collect(by_module); by = last, rev = true)
    println("  ", rpad(n, 7), mod)
end
trees = invalidation_trees(invalidations)
println("\nthe methods whose definition invalidated the most:")
for tree in last(trees, 10)
    println("  ", rpad(SnoopCompile.countchildren(tree), 7), tree.method)
end

println("\nentry points with valid compiled code:")
for (name, n_valid, n) in entry_points
    println("  ", rpad(name, 22), n_valid, " of ", n, " compiled instances")
end
println("\nmethod instances of Grafico with valid compiled code: ", own_valid, " of ", length(own))
