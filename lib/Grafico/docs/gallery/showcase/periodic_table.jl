# # Periodic Table to Ranked Bars
#
# Morphs a full periodic table layout into three ranked columns of melting points using
# `to(fig => bars)`. Both layouts share identical layer structure (`Poly` cells plus two `Text`
# layers) and explicit `rotation = 0` attributes so Grafico interpolates every element in place.
# Data comes from [PeriodicTable.jl](https://github.com/JuliaPhysics/PeriodicTable.jl).
#
#-
using Grafico, CairoMakie, PeriodicTable

images = get(ENV, "GRAFICO_README_IMAGES", pwd()) #hide
function animation(fig, playback, file; fps = 20) #hide
    seconds = Grafico.duration(playback) #hide
    times = range(0, seconds; length = max(2, round(Int, fps * seconds))) #hide
    seek = t -> Grafico.seek!(playback, t) #hide
    record(seek, fig, joinpath(images, file), times; framerate = fps) #hide
    nothing #hide
end #hide

blank = (;
    xgridvisible = false,
    ygridvisible = false,
    xticksvisible = false,
    yticksvisible = false,
    xticklabelsvisible = false,
    yticklabelsvisible = false,
    xlabelvisible = false,
    ylabelvisible = false,
    leftspinevisible = false,
    rightspinevisible = false,
    topspinevisible = false,
    bottomspinevisible = false,
)
night = colorant"#0b0f19"
dark(; settings...) = merge(
    Theme(; settings...),
    Theme(
        backgroundcolor = night,
        textcolor = colorant"#cbd5e1",
        Axis = (; blank..., backgroundcolor = night),
        Legend = (; backgroundcolor = night, framevisible = false),
    ),
)

family(category) = replace(
    category,
    r"^unknown, (but )?(probably|predicted to be) (an? )?" => "",
)
families = [
    "alkali metal",
    "alkaline earth metal",
    "transition metal",
    "post-transition metal",
    "lanthanide",
    "actinide",
    "metalloid",
    "polyatomic nonmetal",
    "diatomic nonmetal",
    "noble gas",
]
palette = [
    "#ff6b6b",
    "#ffa94d",
    "#4dabf7",
    "#63e6be",
    "#f783ac",
    "#b197fc",
    "#a9e34b",
    "#ffd43b",
    "#ffec99",
    "#e599f7",
]

elements118 = [elements[n] for n = 1:118]
known(e) = !isnan(e.melt.val)
melt(e) = known(e) ? round(Int, e.melt.val) : 0
kelvin(e) = known(e) ? "$(melt(e)) K" : "unknown"
rank = Dict(
    e.number => i for
    (i, e) in enumerate(sort(elements118; by = melt, rev = true))
)
longest = maximum(melt, elements118)

cells = map(elements118) do e
    (
        symbol = e.symbol,
        kelvin = kelvin(e),
        family = family(e.category),
        piece = Rect2f(e.xpos - 0.46, -e.ypos - 0.46, 0.92, 0.92),
        x = e.xpos,
        y = -e.ypos + 0.1,
        vx = e.xpos,
        vy = -e.ypos - 0.28,
    )
end

ranked = map(elements118) do e
    column, row = divrem(rank[e.number] - 1, 40)
    left, len = 1.2 + 6column, 3.9 * melt(e) / longest
    (
        symbol = e.symbol,
        kelvin = kelvin(e),
        family = family(e.category),
        piece = Rect2f(left, -row - 0.36, len, 0.72),
        x = left - 0.15,
        y = -row,
        vx = left + len + 0.12,
        vy = -row,
    )
end

chart(rows; symbol, value) =
    data(rows) *
    mapping(color = binned(:family; by = families) => "") *
    (
        mapping(:piece) * visual(Poly) +
        mapping(:x, :y; text = :symbol, color = nothing) *
        visual(Makie.Text; font = :bold, rotation = 0, symbol...) +
        mapping(:vx, :vy; text = :kelvin, color = nothing) *
        visual(Makie.Text; fontsize = 7, rotation = 0, value...)
    ) *
    Scales(color = palette) *
    dark(
        size = (1000, 640),
        Legend = (; position = :bottom, nbanks = 2, patchsize = (14, 14)),
    )

table = chart(
    cells;
    symbol = (align = (:center, :center), color = night, fontsize = 18),
    value = (align = (:center, :center), color = RGBAf(0.04, 0.06, 0.1, 0.75)),
)

bars = chart(
    ranked;
    symbol = (align = (:right, :center), color = colorant"#e2e8f0", fontsize = 9),
    value = (align = (:left, :center), color = RGBAf(0.58, 0.64, 0.72, 1)),
)

fig = figure(table)
playback = Grafico.plan(
    sequence(
        hold(2),
        to(fig => bars; duration = 3),
        hold(3.5),
        to(fig => table; duration = 3),
        hold(0.5),
    ),
)
animation(fig, playback, "periodic.gif") #hide
# ![Periodic table cells morphing into ranked bars of melting points](periodic.gif)
#-
