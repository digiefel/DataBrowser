# # Distributions & Comparisons
#
# Common ways to inspect distributions and compare categorical groups using `Hist`, `Density`,
# `BoxPlot`, `Violin`, and `BarPlot`.
#
# ## Shared Example Data
#
#-
using Grafico, CairoMakie
using Statistics: mean, median

noise(i) = sin(12.9898i) * 43758.5453 % 1

function make_tree(i, species, a, b, site)
    diameter = round(10 + 45abs(noise(7i)); digits = 1)
    return (;
        species,
        site,
        diameter,
        height = round(a * diameter^b * (1 + 0.08noise(i)); digits = 1),
    )
end

trees = [
    make_tree(100s + 10k + j, species, a, b, site) for
    (s, (species, a, b)) in enumerate((
        ("oak", 2.0, 0.55),
        ("pine", 1.2, 0.8),
        ("birch", 3.0, 0.4),
    )) for (k, site) in enumerate(("north", "south")) for j = 1:10
]
trees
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
# ## Normalized Histograms by Group
#
# Standard Makie keyword arguments pass straight through `visual`. Setting `normalization = :pdf`
# normalizes each group's histogram to unit area so groups remain comparable.
#
#-
data(trees) *
mapping(:height => "Height (m)"; color = binned(:species) => "Species") *
visual(Hist; bins = 12, normalization = :pdf, alpha = 0.6)
#-
#
# ## Coloring Histogram Bars by Count
#
# `scaled(:y)` reads the post-binning bar height computed by `Hist`, letting you encode bin count
# directly in the color scale.
#
#-
data(trees) *
mapping(:height => "Height (m)"; color = scaled(:y)) *
visual(Hist; bins = 12) *
Scales(color = (; title = "Count"))
#-
#
# ## Overlaying Group Means on Density Curves
#
# Because `color = binned(:species)` groups the data by species, `apply(:diameter => mean)` computes
# one mean per species and inherits the matching color when passed to `visual(VLines)`.
#
#-
@plot data(trees) * mapping(:diameter => "Diameter (cm)"; color = binned(:species) => "Species") begin
    visual(Density; alpha = 0.35)
    apply(:diameter => mean) * visual(VLines; linestyle = :dash, linewidth = 2)
end
#-
#
# ## Box Plots with Raw Observations
#
# Layering `Scatter` over `BoxPlot` reveals sample size, spread, and clustering alongside the
# quartiles.
#
#-
@plot data(trees) * mapping(binned(:species) => "Species", :height => "Height (m)") begin
    visual(BoxPlot; show_outliers = false)
    visual(Scatter; alpha = 0.55, markersize = 7)
end
#-
#
# ## Violin Plots Ordered by Median
#
# Use `binned(:species; by = :height => median)` to order categories by a summary statistic instead
# of alphabetically, and `renamer` to format display labels.
#
#-
species_labels = renamer("birch" => "Birch", "oak" => "Oak", "pine" => "Pine")

data(trees) *
mapping(
    binned(:species; by = :height => median) => "Species",
    :height => "Height (m)";
    color = binned(:species => species_labels) => "Species",
) *
visual(Violin; show_median = true) *
Theme(Legend = (; show = false))
#-
#
# ## Annotating a Difference Between Groups
#
# On categorical axes, `scaled("oak")` and `scaled("pine")` resolve directly to each category's
# position at draw time and support arithmetic. Dropping `x` with `mapping(x = nothing)` runs
# `apply` across all rows in the panel, and shape lines read its fields (`m.oak`, `m.pine`, `m.mid`,
# `m.diff`) directly—keeping the annotation reactive and facet-safe with no external precomputation.
#
#-
x_bar = scaled("oak") + 0.38

@plot data(trees) * mapping(binned(:species) => "Species", :height => "Height (m)") begin
    visual(BoxPlot; width = 0.36, color = (:steelblue, 0.45), medianlinewidth = 2)
    m = mapping(x = nothing) * apply(rows -> begin
        oak = median(r.height for r in rows if r.species == "oak")
        pine = median(r.height for r in rows if r.species == "pine")
        (; oak, pine, mid = (oak + pine) / 2, diff = round(pine - oak; digits = 1))
    end)
    visual(
        LineSegments,
        [scaled("oak") + 0.18, x_bar, x_bar, scaled("pine") - 0.18],
        [m.oak, m.oak, m.pine, m.pine];
        color = :gray35,
        linestyle = :dash,
    )
    visual(ScatterLines, [x_bar, x_bar], [m.oak, m.pine]; color = :crimson, linewidth = 2, markersize = 7)
    T(x_bar, m.mid) * T(pixels(6), 0) * visual(
        Makie.Text,
        0,
        0;
        text = "Δ median\n+$(m.diff) m",
        color = :crimson,
        fontsize = 10,
        align = (:left, :center),
    )
    Axes(y = (; limits = (5, 34)))
end
#-
#
# ## Bar Charts with Count Labels
#
# An un-dotted aggregation call inside `mapping`, such as `length(:answer) => :count`, summarizes
# each group once. The `Text` layer reuses the resulting `:count` column to label each bar.
#
#-
@plot data(survey) * mapping(
    binned(:answer) => "Answer",
    length(:answer) => :count;
    color = binned(:answer) => "Answer",
    col = :country,
) begin
    visual(BarPlot)
    mapping(text = :count) * visual(Makie.Text; align = (:center, :bottom), offset = (0, 3))
    Axes(y = (; label = "Responses", limits = (0, 56)))
    Theme(Legend = (; show = false))
end
#-
#
# ## Dodged vs. Stacked Bar Charts
#
# Use `dodge` to place subgroups side by side or `stack` to stack them on top of each other.
#
#-
dodged = @plot data(survey) * mapping(
    binned(:answer) => "Answer",
    length(:answer) => :count;
    color = binned(:country) => "Country",
    dodge = :country,
) begin
    visual(BarPlot)
    Axes(title = "Dodged", y = (; label = "Responses"))
end

stacked = @plot data(survey) * mapping(
    binned(:answer) => "Answer",
    length(:answer) => :count;
    color = binned(:country) => "Country",
    stack = :country,
) begin
    visual(BarPlot)
    Axes(title = "Stacked", y = (; label = "Responses"))
end

(dodged | stacked) * Theme(Legend = (; merge = true, position = :bottom))
#-
