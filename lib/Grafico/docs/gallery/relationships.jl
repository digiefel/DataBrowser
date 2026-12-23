# # Relationships & Trends
#
# Recipes for scatter plots, trend smoothing, uncertainty ribbons, dual axes, 2D scalar fields, and
# date-indexed time series.
#
# ## Shared Example Data
#
#-
using Grafico, CairoMakie, Dates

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
    )) for j = 1:25
]
trees
#-
month_ticks = (1:2:12, ["Jan", "Mar", "May", "Jul", "Sep", "Nov"])
weather = [
    (
        city = city,
        month = m,
        temperature = round(
            base + swing * sin(2π * (m - phase) / 12);
            digits = 1,
        ),
        rainfall = round(
            max(0, rain * (1.2 + cos(2π * (m - 1) / 12)) + 7sin(2m));
            digits = 1,
        ),
    ) for (city, base, swing, rain, phase) in (
        ("Oslo", 6.0, 9.0, 60.0, 4),
        ("Rome", 16.0, 8.0, 50.0, 4),
        ("Lima", 19.0, 3.0, 8.0, 10),
    ) for m = 1:12
]
weather
#-
#
# ## Grouped Scatter Plot
#
#-
data(trees) *
mapping(
    :diameter => "Diameter (cm)",
    :height => "Height (m)";
    color = binned(:species) => "Species",
) *
visual(Scatter; markersize = 8)
#-
#
# ## Derived Columns Inline
#
# Passing a vector of columns `[:height, :diameter] => f => "Label"` computes a new value per row
# without modifying the source table.
#
#-
data(trees) *
mapping(
    :diameter => "Diameter (cm)",
    [:height, :diameter] => ((h, d) -> 100h / d) => "Slenderness ratio (cm/cm)";
    color = binned(:species) => "Species",
) *
visual(Scatter; markersize = 8)
#-
#
# ## Smooth Curves per Group and Overall
#
# `visual(Smooth)` fits a Loess curve for each group. Clearing `color = nothing` in a second layer
# fits an additional dashed curve across all observations combined.
#
#-
@plot data(trees) * mapping(
    :diameter => "Diameter (cm)",
    :height => "Height (m)";
    color = binned(:species) => "Species",
) begin
    visual(Scatter; alpha = 0.5)
    visual(Smooth; linewidth = 2)
    mapping(color = nothing) * visual(Smooth; color = :black, linestyle = :dash, linewidth = 2)
end
#-
#
# ## Uncertainty Ribbons with `Band`
#
# Map `x`, `lower`, and `upper` (or pass them positionally) to `visual(Band)` beneath a line layer.
#
#-
x_grid = range(0, 6; length = 80)
ribbon = [
    (; x, y = sin(x) + 0.15x, lo = sin(x) + 0.15x - 0.35, hi = sin(x) + 0.15x + 0.35) for
    x in x_grid
]

@plot data(ribbon) * mapping(:x => "Time (s)") begin
    mapping(lower = :lo, upper = :hi) * visual(Band; color = (:steelblue, 0.25))
    mapping(y = :y) * visual(Lines; color = :steelblue, linewidth = 2)
    Axes(y = (; label = "Response"))
end
#-
#
# ## Dual Vertical Axes
#
# `y2` draws on a second y axis. `position` puts that axis on the right side of the panel, and `color`
# colors its label, numbers, ticks and line.
#
#-
oslo = filter(row -> row.city == "Oslo", weather)

@plot data(oslo) * mapping(:month => "Month") begin
    mapping(y = :temperature) * visual(Lines; color = :firebrick, linewidth = 2.2)
    mapping(y2 = :rainfall) * visual(Lines; color = :steelblue, linewidth = 2.2)
    Axes(
        x = (; ticks = month_ticks),
        y = (; label = "Temperature (°C)", color = :firebrick),
        y2 = (; label = "Rainfall (mm)", color = :steelblue, position = :right),
    )
end
#-
#
# ## Four Vertical Axes
#
# An axis leaves room for the one before it, unless `offset` gives its distance from the panel in pixels.
# With `offset = 0`, the rainfall axis lies on top of the temperature axis, and `ticklabelspace` moves the label
# beyond the longer numbers.
#
#-
bergen = (;
    month = 1:12,
    temperature = [2, 2, 4, 7, 11, 14, 16, 15, 12, 9, 5, 3],
    rainfall = [255, 210, 200, 140, 105, 130, 155, 195, 280, 270, 265, 290],
    wind = [5.1, 4.8, 4.6, 3.9, 3.6, 3.4, 3.2, 3.2, 3.8, 4.3, 4.6, 5.0],
    sunshine = [20, 55, 95, 150, 190, 190, 175, 155, 95, 60, 25, 12],
)

@plot data(bergen) * mapping(:month => "Month") begin
    mapping(y = :temperature) * visual(Lines; color = :firebrick, linewidth = 2.2)
    mapping(y2 = :rainfall) * visual(Lines; color = :steelblue, linewidth = 2.2)
    mapping(y3 = :wind) * visual(Lines; color = :darkgreen, linewidth = 2.2)
    mapping(y4 = :sunshine) * visual(Lines; color = :darkorange, linewidth = 2.2)
    Axes(
        x = (; ticks = month_ticks),
        y = (; label = "Temperature (°C), rainfall (mm)", color = :firebrick, labelcolor = :black, ticklabelspace = 32.0),
        y2 = (; color = :steelblue, offset = 0, labelvisible = false),
        y3 = (; label = "Wind (m/s)", color = :darkgreen, position = :right),
        y4 = (; label = "Sunshine (h)", color = :darkorange, position = :right, offset = 80),
    )
end
#-
#
# ## Heatmaps and Filled Contours
#
# Both `Heatmap` and `Contourf` consume tabular `(x, y, z)` grids directly.
#
#-
field = [
    (x = x, y = y, z = exp(-(x^2 + y^2) / 3) * cos(2x) * cos(1.5y)) for
    x in range(-3, 3; length = 60) for y in range(-3, 3; length = 60)
]

hm =
    data(field) *
    mapping(:x, :y, :z => "Amplitude") *
    visual(Heatmap) *
    Scales(color = :RdBu) *
    Axes(title = "Heatmap", aspect = DataAspect())

cf =
    data(field) *
    mapping(:x, :y, :z => "Amplitude") *
    visual(Contourf; levels = 12, colormap = :RdBu) *
    Axes(title = "Filled Contours", aspect = DataAspect())

Graphic([hm cf])
#-
#
# ## Date Axes
#
# `Date` and `DateTime` columns map naturally onto continuous axes with automatic date ticks.
# Pass `Date` ranges directly to `ticks` and a format string (such as `"u yyyy"`) or function
# to `tickformat` inside `Axes` to customize them.
#
#-
dates = Date(2025, 1, 1):Day(14):Date(2025, 12, 31)
ts = [
    (date = d, demand = round(100 + 28sin(2π * dayofyear(d) / 365) + 6noise(i); digits = 1)) for
    (i, d) in enumerate(dates)
]
q_ticks = Date(2025, 1, 1):Month(3):Date(2025, 10, 1)

data(ts) *
mapping(:date => "Date", :demand => "Load (MW)") *
visual(ScatterLines; color = :teal, linewidth = 2) *
Axes(x = (; ticks = q_ticks, tickformat = "u yyyy"))
#-
