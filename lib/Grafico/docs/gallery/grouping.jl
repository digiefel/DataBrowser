# # Grouping & Data Transforms
#
# `apply` runs a function once per group on whole columns (rather than row by row) and returns a
# `Result` table whose columns can be plotted directly or inspected via `results(plot)`.
#
# ## Shared Example Data
#
#-
using Grafico, CairoMakie
using Statistics: mean, median, std

noise(i) = sin(12.9898i) * 43758.5453 % 1

trees = [
    begin
        diameter = round(10 + 45abs(noise(7(100s + j))); digits = 1)
        (;
            species,
            diameter,
            height = round(a * diameter^b * (1 + 0.08noise(100s + j)); digits = 1),
        )
    end for (s, (species, a, b)) in enumerate((
        ("oak", 2.0, 0.55),
        ("pine", 1.2, 0.8),
        ("birch", 3.0, 0.4),
    )) for j = 1:20
]
trees
#-
month_ticks = (1:2:12, ["Jan", "Mar", "May", "Jul", "Sep", "Nov"])
weather = [
    (
        city = city,
        year = year,
        month = m,
        temperature = round(
            base + swing * sin(2π * (m - phase) / 12) + 1.5noise(m + 13year);
            digits = 1,
        ),
        rainfall = round(
            max(0, rain * (1.2 + cos(2π * (m - 1) / 12)) + 7noise(m + 7year));
            digits = 1,
        ),
    ) for (city, base, swing, rain, phase) in (
        ("Oslo", 6.0, 9.0, 60.0, 4),
        ("Rome", 16.0, 8.0, 50.0, 4),
        ("Lima", 19.0, 3.0, 8.0, 10),
    ) for year = 2021:2024 for m = 1:12
]
weather
#-
answers = ("yes", "no", "maybe")
survey = [
    (
        country = country,
        answer = answers[1+floor(Int, 3abs(noise(i+offset)))%3],
    ) for (country, offset) in (("Norway", 0), ("Peru", 500)) for i = 1:120
]
survey
#-
#
# ## Group Means and Error Bars
#
# Returning a `NamedTuple` from `apply` creates multiple columns in the result table. Here
# `group = :month` splits each city into monthly groups so `spread` computes the four-year mean and
# standard deviation.
#
#-
spread(t) = (; temperature = mean(t), sd = std(t))

@plot data(weather) * mapping(
    :month => "Month",
    :temperature => "Temperature (°C)";
    color = binned(:city) => "City",
    group = :month,
) begin
    s = apply(:temperature => spread)
    s * visual(ScatterLines)
    mapping(s.month, s.temperature, s.sd) * visual(Errorbars)
    Axes(x = (; ticks = month_ticks))
end
#-
#
# ## Within-Group Proportions
#
# Returning a table of vectors (one value per subgroup) lets `apply` normalize counts within each
# group. Call `results(plot)` to inspect the computed table directly.
#
#-
function proportions(vals)
    levels = unique(vals)
    return (; answer = levels, share = [count(==(v), vals) for v in levels] ./ length(vals))
end

shares = @plot data(survey) * mapping(
    color = binned(:country) => "Country",
    dodge = :country,
) begin
    s = apply(:answer => proportions)
    s * mapping(binned(:answer) => "Answer", :share => "Proportion") * visual(BarPlot)
end

results(shares).s
#-
#
#-
shares
#-
#
# ## Geometric Mean on a Logarithmic Axis
#
# `scaled(:y)` reads values after the axis transform is applied. Averaging `scaled(:y)` on a
# `log10` axis and mapping back yields the geometric mean.
#
#-
@plot data(trees) * mapping(
    binned(:species) => "Species",
    :height => "Height (m)";
    color = binned(:species) => "Species",
) begin
    visual(Scatter; alpha = 0.45)
    g = apply(scaled(:y) => mean)
    g * visual(Scatter; marker = :hline, markersize = 40)
    Axes(y = (; scale = log10))
    Theme(Legend = (; show = false))
end
#-
#
# ## Binned Summary Statistics over Raw Data
#
# `binned(:diameter, 0:10:60)` groups diameters into 10 cm bins positioned at their midpoints,
# letting binned means and error bars share the continuous axis with the underlying observations.
#
#-
height_spread(h) = (; height = mean(h), sd = std(h))

@plot data(trees) * mapping(
    :diameter => "Diameter (cm)",
    :height => "Height (m)";
    color = binned(:species) => "Species",
) begin
    visual(Scatter; alpha = 0.3)
    s = mapping(binned(:diameter, 0:10:60), :height) * apply(:height => height_spread)
    s * visual(Scatter; markersize = 11)
    mapping(s.diameter, s.height, s.sd) * visual(Errorbars)
end
#-
#
# ## Running Totals per Group
#
# When `apply` returns a vector of the same length as its input group, all other columns in the
# group are preserved.
#
#-
data_2024 = filter(row -> row.year == 2024, weather)

@plot data(data_2024) * mapping(
    :month => "Month",
    :rainfall => "Cumulative rainfall (mm)";
    color = binned(:city) => "City",
) begin
    r = apply(:rainfall => cumsum)
    r * visual(ScatterLines)
    Axes(x = (; ticks = month_ticks))
end
#-
#
# ## Highlighting Group Extrema
#
# Calling `apply(f)` without a source column passes each group's sub-table directly to `f`. Here
# `argmax` picks the warmest month for Oslo and Rome so a marker and text label highlight each peak.
#
#-
hottest(rows) = argmax(row -> row.temperature, rows)
oslo_rome = filter(row -> row.year == 2024 && row.city != "Lima", weather)

@plot data(oslo_rome) * mapping(
    :month => "Month",
    :temperature => "Temperature (°C)";
    color = binned(:city) => "City",
) begin
    visual(Lines; linewidth = 2)
    p = apply(hottest)
    p * visual(Scatter; markersize = 9)
    p * mapping(text = :city) * visual(Makie.Text; align = (:center, :bottom), offset = (0, 6))
    Axes(x = (; ticks = month_ticks), y = (; limits = (-6, 30)))
end
#-
#
# ## Coloring Observations by a Group Statistic
#
# Results bound in a `@plot` block can drive visual attributes of the raw rows—here each tree is
# colored by its species' median height while marker shape identifies the species.
#
#-
@plot data(trees) * mapping(
    :diameter => "Diameter (cm)",
    :height => "Height (m)";
    marker = binned(:species) => "Species",
) begin
    m = apply(:height => median)
    mapping(color = m.height => "Median height (m)") * visual(Scatter; markersize = 10)
end
#-
#
# ## Broadcasting a Group Mean Across Rows
#
# Inside `@plot`, an un-dotted call like `mean(:height)` broadcasts the group's scalar summary back
# onto every row in that group (`apply(...; rows = true)`), drawing horizontal mean lines spanning
# each group's `x` range.
#
#-
@plot data(trees) * mapping(
    :diameter => "Diameter (cm)",
    :height => "Height (m)";
    color = binned(:species) => "Species",
) begin
    visual(Scatter; alpha = 0.5)
    mapping(y = mean(:height)) * visual(Lines; linewidth = 2, linestyle = :dash)
end
#-
