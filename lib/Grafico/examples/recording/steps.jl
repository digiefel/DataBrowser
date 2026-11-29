using Grafico, WgpuMakie, CairoMakie

# Readings, a fit of a line through them, and the readings colored by their parity: three states
# of one figure that a page steps through.
rows = [(x = Float64(i), y = 0.8i + 0.6sin(i), parity = isodd(i) ? "odd" : "even") for i in 1:16]
line(x; a = 1.0, b = 0.0) = a .* x .+ b

points = @plot data(rows) * mapping(:x => "Time (s)", :y => "Reading (V)") begin
    visual(Scatter)
end
fitted = @plot data(rows) * mapping(:x => "Time (s)", :y => "Reading (V)") begin
    visual(Scatter)
    f = fit(line, (a = 1.0, b = 0.0))
    f * visual(Lines)
end
colored = Grafico.set_mapping(fitted, 1, :color, :parity)

output = joinpath(@__DIR__, "output")
mkpath(output)
save(joinpath(output, "steps.html"), :points => points, :fitted => fitted, :colored => colored)
