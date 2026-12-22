# # Scales, Axes, Annotations & Layout
#
# Controlling palettes, independent legends, facets, dashboards, annotations, insets, and Makie
# themes.
#
# ## Shared Example Data
#
#-
using Grafico, CairoMakie
using Statistics: mean

noise(i) = sin(12.9898i) * 43758.5453 % 1

trees = [
    begin
        diameter = round(10 + 45abs(noise(7(100s + 10k + j))); digits = 1)
        (;
            species,
            site,
            diameter,
            height = round(a * diameter^b * (1 + 0.08noise(100s + 10k + j)); digits = 1),
        )
    end for (s, (species, a, b)) in enumerate((
        ("oak", 2.0, 0.55),
        ("pine", 1.2, 0.8),
        ("birch", 3.0, 0.4),
    )) for (k, site) in enumerate(("north", "south")) for j = 1:15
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
# ## Custom Palettes and Size Ranges
#
# `Scales` accepts shorthand palettes or ranges, or a `NamedTuple` to combine `palette`, `title`,
# `ticks`, `lowclip`, `highclip`, and more.
#
#-
data(trees) *
mapping(
    :diameter => "Diameter (cm)",
    :height => "Height (m)";
    color = binned(:species),
    markersize = :height,
) *
visual(Scatter; alpha = 0.85) *
Scales(
    color = (; palette = ["#2a9d8f", "#e76f51", "#264653"], title = "Species"),
    size = (; range = (6, 20), title = "Height (m)"),
)
#-
#
# ## Separate Scales and Legends
#
# `Scales` applies to the layers it multiplies. When you add plots, those with equal settings share a
# scale. A plot with other settings has a scale of its own, with its own legend or colorbar. Here the
# trees of each site have a palette and a legend:
#
#-
of_site(site) =
    data(filter(row -> row.site == site, trees)) *
    mapping(:diameter => "Diameter (cm)", :height => "Height (m)"; color = binned(:species))

north =
    of_site("north") *
    visual(Scatter; marker = :circle, markersize = 9) *
    Scales(color = (; palette = ["#1d4ed8", "#3b82f6", "#93c5fd"], title = "North site"))
south =
    of_site("south") *
    visual(Scatter; marker = :utriangle, markersize = 10) *
    Scales(color = (; palette = ["#b91c1c", "#ef4444", "#fca5a5"], title = "South site"))

north + south
#-
#
# ## Deriving Stroke Color from Mapped Fill Color
#
# `pixels(:color => f)` transforms each point's resolved fill color after the color scale runs.
#
#-
darker(c) = RGBAf(0.6c.r, 0.6c.g, 0.6c.b, c.alpha)

data(trees) *
mapping(
    :diameter => "Diameter (cm)",
    :height => "Height (m)";
    color = binned(:species) => "Species",
    strokecolor = pixels(:color => darker),
) *
visual(Scatter; markersize = 11, strokewidth = 2)
#-
#
# ## Faceting with `Layout`
#
# Map `col`, `row`, or `wrap` to split data across subplots. `linkyaxes` of `Layout` gives the panels the
# same limits. The panels then share the label and the numbers of the axis, unless `shareylabel` or
# `shareyticks` is `false`.
#
#-
data(trees) *
mapping(
    :diameter => "Diameter (cm)",
    :height => "Height (m)";
    color = binned(:species) => "Species",
    col = :site,
) *
visual(Scatter) *
Layout(linkxaxes = :all, linkyaxes = :all, shareyticks = false) *
Theme(Legend = (; position = :bottom))
#-
#
# ## Two Vertical Axes in Each Panel
#
# `linkyaxes = :all` gives all panels the same temperature axis and the same rainfall axis, so each is
# drawn once. With `linkyaxes = :none`, each panel has its own two axes.
#
#-
data(weather) *
mapping(
    :month => "Month";
    y = :temperature => "Temperature (°C)",
    y2 = :rainfall => "Rainfall (mm)",
    col = :city,
    color = ydims(),
) *
visual(Lines; linewidth = 2) *
Axes(x = (; ticks = ([1, 5, 9], ["Jan", "May", "Sep"])), y2 = (; position = :right)) *
Layout(linkyaxes = :all) *
Theme(Legend = (; position = :bottom))
#-
#
# ## One Axis in Two Units
#
# `link = (scaled(:x), scaled(:x2))` puts each wavelength and its energy at the same place, so the curve
# is drawn once and `x2` follows `x` in a zoom.
#
#-
spectrum = (; wavelength = 400:5:700, intensity = [exp(-((λ - 540) / 60)^2) for λ in 400:5:700])

@plot data(spectrum) * mapping(
    x = :wavelength => "Wavelength (nm)",
    x2 = 1240 ./ :wavelength => "Photon energy (eV)",
    y = :intensity => "Intensity",
) begin
    visual(Lines; linewidth = 2)
    Axes(link = (scaled(:x), scaled(:x2)), x2 = (; position = :top))
end
#-
#
# ## Multi-Panel Dashboards with Custom Column Ratios
#
# `Graphic([a b; c d])` draws plots in a grid. Multiply it by `Layout(...)` for relative widths, and for one
# legend with `sharelegend = true`.
#
#-
temp_panel =
    data(weather) *
    mapping(:month => "Month", :temperature => "Temperature (°C)"; color = binned(:city) => "City") *
    visual(Lines; linewidth = 2) *
    Axes(x = (; ticks = month_ticks), title = "Monthly Temperature")

rain_panel =
    data(weather) *
    mapping(binned(:city) => "City", :rainfall => "Mean rainfall (mm)"; color = binned(:city) => "City") *
    apply(:rainfall => mean) *
    visual(BarPlot) *
    Axes(title = "Annual Mean Rainfall")

Graphic([temp_panel rain_panel]) *
    Layout(colsizes = [Auto(1.6), Auto(1.0)], colgaps = 20, sharelegend = true)
#-
#
# ## Annotations
#
# `annotate(PlotType, ...)` places non-data overlays (`VSpan`, `HLines`, `Makie.Text`,
# `Callout`, `LabelBox`, and more) with mixed data/pixel/relative/scaled coordinates. Unlike
# `visual`, annotations never inherit header mappings or grouping, stay out of legends, and leave
# axis autolimits unchanged by default. They can also read named `apply` results directly.
#
#-
t = range(0, 10; length = 200)
damped = (; t = collect(t), y = exp.(-0.35 .* t) .* sin.(3 .* t))

@plot data(damped) * mapping(:t => "Time (s)", :y => "Amplitude") begin
    annotate(VSpan, 0.0, 2.5; color = (:gold, 0.16))
    annotate(Makie.Text, 0.12, relative(0.04); text = "Transient", align = (:left, :bottom))
    annotate(HLines, 0.0; linestyle = :dash, color = :gray45)
    annotate(Makie.Text, 9.9, 0.0 + pixels(5); text = "Zero", color = :gray45, align = (:right, :bottom))
    visual(Lines; color = :navy, linewidth = 2)

    peak = apply([:t, :y] => (t, y) -> (; t = t[argmax(y)], y = maximum(y)))
    annotate(
        Callout,
        peak.t,
        peak.y;
        text = "Peak: $(round(peak.y; digits = 2))",
        offset = (pixels(65), pixels(-18)),
        color = :crimson,
    )
end
#-
#
# ## Zoom Insets
#
# `inset` embeds a zoomed copy of the panel inside a fractional bounding box `(xmin, xmax, ymin, ymax)`
# and highlights the zoomed region on the host axes.
#
#-
@plot data(damped) * mapping(:t => "Time (s)", :y => "Amplitude") begin
    visual(Lines; color = :teal, linewidth = 2)
    inset(
        bbox = (0.56, 0.96, 0.60, 0.95),
        xlimits = (4.0, 8.0),
        ylimits = (-0.25, 0.25),
        bordercolor = :crimson,
        title = "Late decay",
    )
    Axes(y = (; limits = (-0.7, 0.95)))
end
#-
#
# ## Customizing Themes and Inside Legends
#
# Any Makie `Theme` multiplies onto a plot. Grafico extends the `Legend` block with `position`,
# `show`, `merge`, `halign`, and `valign`.
#
#-
data(weather) *
mapping(:month => "Month", :temperature => "Temperature (°C)"; color = binned(:city) => "City") *
visual(ScatterLines; linewidth = 2) *
Axes(x = (; ticks = month_ticks), y = (; limits = (-10, 27))) *
Theme(
    fontsize = 14,
    Axis = (; xgridvisible = false, topspinevisible = false, rightspinevisible = false),
    Legend = (; position = :inside, halign = 0.96, valign = 0.05, titlevisible = false),
)
#-
