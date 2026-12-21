# # Shapes, Units & Custom Marks
#
# Grafico includes a Vizagrams-inspired diagram algebra for shapes, mixed-unit positioning, and
# custom data-driven marks.
#
# ## Geometric Marks and Affine Transforms
#
# Built-in marks (`CircleMark`, `RectMark`, `SectorMark`) combine with `+` and transform from the
# left with `T` (translate), `U` (scale), and `R` (rotate counter-clockwise).
#
#-
using Grafico, CairoMakie

badge =
    visual(CircleMark; r = 1.0, color = (:steelblue, 0.18), strokecolor = :steelblue, strokewidth = 2) +
    visual(SectorMark; r = 0.9, from = 0, to = π / 3, color = (:crimson, 0.7)) +
    R(π / 4) * visual(RectMark; w = 0.9, h = 0.2, color = :gray20) +
    visual(Makie.Text, 0, -1.18; text = "sector + reticle", fontsize = 12, align = (:center, :top))

@plot mapping() begin
    badge
    Axes(aspect = DataAspect(), x = (; limits = (-1.4, 1.4)), y = (; limits = (-1.55, 1.3)))
end
#-
#
# ## Layout Combinators and Physical Scale Bars
#
# `anchor`, `above`, and `beside` align shapes by their `boundingbox`. Physical scale bars work
# cleanly on axis-less spatial maps or images.
#
#-
scan = [
    (
        x = x,
        y = y,
        intensity = exp(-((x - 110)^2 + (y - 95)^2) / 900) +
                    0.7exp(-((x - 190)^2 + (y - 130)^2) / 600),
    ) for x in range(0, 250; length = 120) for y in range(0, 200; length = 100)
]

bar = anchor(visual(RectMark; w = 50.0, h = 4.0, color = :white), :bottom)
scale_bar = above(
    visual(Makie.Text, 0, 0; text = "50 µm", fontsize = 13, color = :white, align = (:center, :bottom)),
    bar;
    spacing = 4.0,
)

(
    data(scan) * mapping(:x, :y, :intensity => "Intensity (a.u.)") * visual(Heatmap; colormap = :magma) +
    T(210.0, 16.0) * scale_bar
) * Axes(
    aspect = DataAspect(),
    xgridvisible = false,
    ygridvisible = false,
    xticksvisible = false,
    yticksvisible = false,
    xticklabelsvisible = false,
    yticklabelsvisible = false,
    xlabelvisible = false,
    ylabelvisible = false,
)
#-
#
# ## Mixing Data, Pixel, and Panel Coordinates
#
# `pixels(n)` keeps offsets and ticks a fixed screen size when zooming; `relative(f)` pins labels
# to a fraction of the panel. Here the FWHM bar spans data units while its end-caps and label
# offset stay in pixels.
#
#-
t_sig = collect(0.0:0.05:6.0)
t0, σ, baseline, amp = 3.5, 0.65, 0.2, 1.6
peak_y = baseline + amp
y_hm = baseline + amp / 2
half_w = σ * sqrt(2log(2))

pulse_df = (; time = t_sig, signal = baseline .+ amp .* exp.(-((t_sig .- t0) ./ σ) .^ 2 ./ 2))

fwhm_bar =
    visual(Lines, [t0 - half_w, t0 + half_w], [y_hm, y_hm]; color = :crimson, linewidth = 2) +
    T(t0 - half_w, y_hm) * visual(Lines, [0, 0], [pixels(-5), pixels(5)]; color = :crimson, linewidth = 2) +
    T(t0 + half_w, y_hm) * visual(Lines, [0, 0], [pixels(-5), pixels(5)]; color = :crimson, linewidth = 2) +
    T(t0, y_hm) * T(0, pixels(6)) * visual(
        Makie.Text,
        0,
        0;
        text = "FWHM = $(round(2half_w; digits = 2)) s",
        color = :crimson,
        fontsize = 11,
        align = (:center, :bottom),
    )

@plot data(pulse_df) * mapping(:time => "Time (s)", :signal => "Signal (V)") begin
    visual(VSpan, 2.5, 4.5; color = (:steelblue, 0.12))
    visual(Lines; linewidth = 2)
    visual(Scatter, [t0], [peak_y]; color = :black, markersize = 7)
    T(t0, peak_y) * T(0, pixels(8)) * visual(Makie.Text, 0, 0; text = "peak", align = (:center, :bottom))
    fwhm_bar
    T(relative(0.04), relative(0.94)) * visual(
        Makie.Text,
        0,
        0;
        text = "Pulse A\nSNR = 42 dB",
        fontsize = 11,
        color = :gray30,
        align = (:left, :top),
    )
    Axes(y = (; limits = (0.0, 2.15)))
end
#-
#
# ## Custom Row-Level Mark with Typed Channels
#
# Declaring field types like `ColorChannel` and `SizeChannel` opts a field into Grafico's scale
# system. Plain numeric fields receive raw column values unchanged.
#
#-
struct WindArrow
    angle::Float64
    color::ColorChannel
    size::SizeChannel
end
Grafico.visual(w::WindArrow) =
    R(w.angle) * visual(
        Arrows2D,
        pixels(-w.size / 2),
        0,
        pixels(w.size),
        0;
        color = w.color,
        shaftwidth = 1.6,
        tipwidth = 7,
        tiplength = 7,
    )

wind_grid = [
    begin
        r = hypot(x, y)
        speed = r * exp(-r^2 / 3.5)
        (x = x, y = y, angle = atan(x, -y), speed = speed)
    end for x in range(-2.0, 2.0; length = 9) for y in range(-2.0, 2.0; length = 9)
    if hypot(x, y) > 0.35
]

data(wind_grid) *
mapping(
    :x => "x (km)",
    :y => "y (km)";
    angle = :angle,
    color = :speed => "Speed (m/s)",
    size = :speed => "Speed (m/s)",
) *
visual(WindArrow) *
Scales(color = :viridis, size = (12, 26)) *
Axes(aspect = DataAspect(), x = (; limits = (-2.6, 2.6)), y = (; limits = (-2.6, 2.6)))
#-
#
# ## Custom Group-Level Mark
#
# When a mark's first field is declared as a vector (such as `Vector{XChannel}`), `visual` receives
# all rows of each group at once instead of one row at a time.
#
#-
struct ShadedCurve
    x::Vector{XChannel}
    y::Vector{YChannel}
    color::ColorChannel
end

function Grafico.visual(c::ShadedCurve)
    baseline = 0.0
    poly_pts = [collect(zip(c.x, c.y)); (last(c.x), baseline); (first(c.x), baseline)]
    return visual(Poly, poly_pts; color = (c.color, 0.2)) +
           visual(Lines, c.x, c.y; color = c.color, linewidth = 2.2)
end

xs = range(0, 6; length = 80)
curves = [
    (x = x, y = amp * exp(-((x - center) / 0.8)^2), series = label) for
    (label, center, amp) in (("A", 2.0, 1.4), ("B", 3.6, 1.1), ("C", 4.6, 0.8)) for x in xs
]

data(curves) *
mapping(:x => "Time (s)", :y => "Response"; color = binned(:series) => "Series", group = :series) *
visual(ShadedCurve) *
Axes(y = (; limits = (0.0, 1.6)))
#-
