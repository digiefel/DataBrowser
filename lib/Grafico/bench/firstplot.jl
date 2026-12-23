# Time to first figure: how long a fresh Julia session takes to load Grafico and draw typical figures.
#
#     julia --project=bench bench/firstplot.jl           # Grafico first
#     julia --project=bench bench/firstplot.jl makie     # the same figures in plain Makie first
#
# Run each in a fresh process: the first figure of a session is the one that compiles. For each
# figure the script prints two times, in this order, as a user meets them:
#
#   figure  `Figure(plot)`: Grafico builds the description of the figure, a `Makie.SpecApi` value,
#           and Makie builds the figure from it
#   draw    CairoMakie draws the figure into an image (`colorbuffer`)
#
# Each time is followed by the share that Julia spent compiling, from `@timed`. The figures are drawn
# twice: the first round compiles, the second ("warm") shows the cost of the work itself.
#
# With `makie`, the script first draws figures of the same kind with plain Makie, so that the
# Grafico figures after them pay only for what Grafico adds on top of Makie.
#
# To measure Grafico without its precompile workload, write a file `bench/LocalPreferences.toml`
# with the two lines `[Grafico]` and `precompile_workload = false`; Julia then precompiles Grafico
# again. Git ignores that file.

using SnoopCompileCore
t_using = @timed using Grafico, CairoMakie
const MAKIE_FIRST = "makie" in ARGS

include("figures.jl")

# Print each line as soon as it is known, also when the output goes to a file.
say(parts...) = (println(parts...); flush(stdout))

seconds(t) = rpad(string(round(t.time; digits = 2), " s"), 9) *
             lpad(string(round(Int, 100 * t.compile_time / max(t.time, 1e-9)), "%"), 4)

say("using Grafico, CairoMakie   ", seconds(t_using))

if MAKIE_FIRST
    for round_name in ("first", "warm")
        say("\nplain Makie, $round_name round")
        for (name, make) in makie_figures()
            fig = Ref{Any}()
            tf = @timed (fig[] = make())
            td = @timed colorbuffer(fig[])
            say("  ", rpad(name, 32), "figure ", seconds(tf), "   draw ", seconds(td))
        end
    end
end

# With `why`, the script only prints, for the first `figure` of each plot, the calls that started
# inference by the line of Grafico that made them, with the time of all they infer, and the method
# instances whose inference took longest, which show the types they were compiled for.
const WHY = "why" in ARGS
if WHY
    ## SnoopCompile loads after the figures, because loading it discards code that Grafico's workload compiled.
    snooped = [(name, @snoop_inference Figure(plot)) for (name, plot) in grafico_figures()]
    @eval using SnoopCompile
    grafico_src = joinpath(pkgdir(Grafico), "src")
    for (name, tinf) in snooped
        say("\n", name, ": inference ", round(sum(SnoopCompile.exclusive, SnoopCompile.flatten(tinf)) - SnoopCompile.exclusive(tinf); digits = 2), " s")
        by_line = Dict{String,Float64}()
        for child in tinf.children
            trace = child.bt === nothing ? StackTraces.StackFrame[] : stacktrace(child.bt)
            frame = findfirst(sf -> startswith(string(sf.file), grafico_src), trace)
            line = frame === nothing ? "(no line of Grafico)" :
                "$(trace[frame].func)  $(relpath(string(trace[frame].file), pkgdir(Grafico))):$(trace[frame].line)"
            by_line[line] = get(by_line, line, 0.0) + SnoopCompile.inclusive(child)
        end
        for (line, t) in first(sort!(collect(by_line); by = last, rev = true), 8)
            say("    ", rpad(round(t; digits = 2), 6), line)
        end
        for node in first(sort(SnoopCompile.flatten(tinf)[2:end]; by = SnoopCompile.inclusive, rev = true), 4)
            say("      ", rpad(round(SnoopCompile.inclusive(node); digits = 2), 6), first(string(Core.MethodInstance(node).specTypes), 260))
        end
    end
end

for round_name in (WHY ? () : ("first", "warm"))
    say("\nGrafico, $round_name round")
    tb = @timed grafico_figures()
    say("  ", rpad("build the six plots", 32), seconds(tb))
    total = tb.time
    for (name, plot) in tb.value
        fig = Ref{Any}()
        tf = @timed (fig[] = Figure(plot))
        td = @timed colorbuffer(fig[])
        total += tf.time + td.time
        say("  ", rpad(name, 32), "figure ", seconds(tf), "   draw ", seconds(td))
    end
    say("  ", rpad("total", 32), round(total; digits = 2), " s")
end
