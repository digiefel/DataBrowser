# How long Grafico compiles when a user changes one thing in a plot that is already drawn.
#
#     julia --project=bench bench/variations.jl            # the times
#     julia --project=bench bench/variations.jl why        # also what each change makes Julia infer
#
# Run it in a fresh session, with Grafico precompiled as users get it, with its workload. The script
# draws a scatter, then the same scatter with one change each, such as a label of an axis or other
# column names, and then each other kind of plot of `figures.jl`. A change of a value keeps the types
# of the plot and should compile nothing. A change that only adds a setting should compile little: the
# types that carry the settings stay the same.
#
# With `why`, each change also prints the calls that started inference, by the line of Grafico that
# made them, and their time with all they infer.

using SnoopCompileCore
using Grafico, CairoMakie
const WHY = "why" in ARGS

rows = [(x = x, y = 2x + offset, chip = chip) for (chip, offset) in (("A", 1.0), ("B", 3.0)) for x in (1.0, 2.0, 3.0)]
base = data(rows) * mapping(:x, :y; color = binned(:chip)) * visual(Scatter)
other_rows = [(a = i, b = 2.0i, g = isodd(i) ? "A" : "B") for i in 1:6]

variations = [
    "scatter" => base,
    "scatter again" => base,
    "* Axes(x = (; label = \"X\"))" => base * Axes(x = (; label = "X")),
    "* Axes(x = (; label = \"Other\"))" => base * Axes(x = (; label = "Other")),
    "* Axes(x = (; label = \"X\", ticks = 1:3))" => base * Axes(x = (; label = "X", ticks = 1:3)),
    "* Axes(y = (; scale = log10))" => base * Axes(y = (; scale = log10)),
    "* Theme(fontsize = 20)" => base * Theme(fontsize = 20),
    "* Theme(Axis = (; xgridvisible = false))" => base * Theme(Axis = (; xgridvisible = false)),
    "* Layout(legendposition = :bottom)" => base * Layout(legendposition = :bottom),
    "visual(Scatter; markersize = 12)" => data(rows) * mapping(:x, :y; color = binned(:chip)) * visual(Scatter; markersize = 12),
    "* Scales(color = (; palette = [:red, :blue]))" => base * Scales(color = (; palette = [:red, :blue])),
    "other column names" => data(other_rows) * mapping(:a, :b; color = binned(:g)) * visual(Scatter),
]
# Then each other kind of plot of `figures.jl`, after the scatter and all the changes above.
include("figures.jl")
append!(variations, ["kind: " * name => plot for (name, plot) in grafico_figures()[2:end]])

WHY && using SnoopCompile
grafico_src = joinpath(pkgdir(Grafico), "src")
function why(tinf)
    by_line = Dict{String,Float64}()
    for child in tinf.children
        trace = child.bt === nothing ? StackTraces.StackFrame[] : stacktrace(child.bt)
        frame = findfirst(sf -> startswith(string(sf.file), grafico_src), trace)
        line = frame === nothing ? "(no line of Grafico)" :
            "$(trace[frame].func)  $(relpath(string(trace[frame].file), pkgdir(Grafico))):$(trace[frame].line)"
        by_line[line] = get(by_line, line, 0.0) + SnoopCompile.inclusive(child)
    end
    for (line, t) in first(sort!(collect(by_line); by = last, rev = true), 10)
        println("      ", rpad(round(t; digits = 2), 6), line)
    end
end

for (name, plot) in variations
    s = WHY ? (tinf = @snoop_inference(spec(plot)); nothing) : nothing
    t = WHY ? @timed(nothing) : @timed spec(plot)
    f = @timed Figure(plot)
    println(rpad(name, 48), WHY ? "" : "spec $(rpad(round(t.time; digits = 2), 5)) s  ", "figure ", rpad(round(f.time; digits = 2), 5), " s")
    WHY && why(tinf)
end
