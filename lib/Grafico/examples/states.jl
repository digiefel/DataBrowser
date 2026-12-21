using Grafico, CairoMakie

# Readings, a smooth trend line through them, and the readings colored by parity:
# three states of one figure saved into a single SVG file.
rows = [(x = Float64(i), y = 0.8i + 0.6sin(i), parity = isodd(i) ? "odd" : "even") for i in 1:16]

points = @plot data(rows) * mapping(:x => "Time (s)", :y => "Reading (V)") begin
    visual(Scatter)
end
trend = @plot data(rows) * mapping(:x => "Time (s)", :y => "Reading (V)") begin
    visual(Scatter)
    visual(Smooth)
end
colored = Grafico.set_mapping(trend, 1, :color, binned(:parity))

save("readings.svg", :points => points, :trend => trend, :colored => colored)
