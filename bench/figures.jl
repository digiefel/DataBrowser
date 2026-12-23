# The figures that the scripts of this folder draw: six Grafico figures of the kinds a user meets first,
# and figures of the same kinds in plain Makie, for comparison. Load Grafico and CairoMakie before
# including this file.

using Statistics: mean

weather = [(month = m, city = city,
            temperature = round(base + swing * sin(2π * (m - phase) / 12); digits = 1),
            rainfall = round(max(0, rain * (1.2 + cos(2π * (m - 1) / 12)) + 7 * sin(2m)); digits = 1))
           for (city, base, swing, rain, phase) in (("Oslo", 6.0, 9.0, 60.0, 4),
                                                    ("Rome", 16.0, 8.0, 50.0, 4),
                                                    ("Lima", 19.0, 3.0, 8.0, 10)) for m = 1:12]

# The Grafico figures, in the order a user would meet them in the README.
grafico_figures() = [
    "scatter, color groups, legend" =>
        data(weather) * mapping(:month => "Month", :temperature => "Temperature (°C)"; color = binned(:city)) *
        visual(Scatter),
    "lines" =>
        data(weather) * mapping(:month, :rainfall; color = binned(:city)) * visual(Lines; linewidth = 2),
    "histogram" =>
        data(weather) * mapping(:temperature => "Temperature (°C)") * visual(Hist; bins = 8),
    "facets, col = :city" =>
        data(weather) * mapping(:month, :temperature; col = :city, color = binned(:city)) * visual(Lines),
    "@plot, two layers" =>
        @plot(data(weather) * mapping(:month, :temperature; color = binned(:city)), begin
            visual(Scatter)
            visual(Lines)
            Axes(x = (; ticks = (1:2:12, ["Jan", "Mar", "May", "Jul", "Sep", "Nov"])))
        end),
    "grid Graphic([a b])" => Graphic([
        data(weather) * mapping(:month, :temperature; color = binned(:city)) * visual(Lines);;
        data(weather) * mapping(binned(:city), :rainfall) * apply(:rainfall => mean) * visual(BarPlot)
    ]),
]

# Plain Makie figures of the same kind, for the comparison.
function makie_figures()
    cities = unique(r.city for r in weather)
    rows(c) = filter(r -> r.city == c, weather)
    function groups(f)
        fig = Figure()
        ax = Axis(fig[1, 1])
        foreach(c -> f(ax, rows(c), c), cities)
        Legend(fig[1, 2], ax)
        return fig
    end
    return [
        "scatter, color groups, legend" => () -> groups((ax, r, c) -> scatter!(ax, [x.month for x in r], [x.temperature for x in r]; label = c)),
        "lines" => () -> groups((ax, r, c) -> lines!(ax, [x.month for x in r], [x.rainfall for x in r]; label = c, linewidth = 2)),
        "histogram" => () -> (fig = Figure(); hist(fig[1, 1], [r.temperature for r in weather]; bins = 8); fig),
        "facets, col = :city" => () -> (fig = Figure();
            for (i, c) in enumerate(cities); lines(fig[1, i], [x.month for x in rows(c)], [x.temperature for x in rows(c)]); end; fig),
        "two layers" => () -> groups((ax, r, c) -> (scatter!(ax, [x.month for x in r], [x.temperature for x in r]; label = c);
                                                     lines!(ax, [x.month for x in r], [x.temperature for x in r]; label = c))),
        "grid of two" => () -> (fig = Figure(); lines(fig[1, 1], 1:12, 1:12);
            barplot(fig[1, 2], 1:3, [mean(x.rainfall for x in rows(c)) for c in cities]); fig),
    ]
end
