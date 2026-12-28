<!-- Written from docs/README.jl: edit that file, not this one. -->

# Grafico.jl

Grafico is a Julia package for data visualization built on [Makie](https://docs.makie.org/) and
`Makie.SpecApi`, inspired by [AlgebraOfGraphics.jl](https://github.com/MakieOrg/AlgebraOfGraphics.jl)
and [Vizagrams.jl](https://github.com/davibarreira/Vizagrams.jl). Plots are assembled from
*layers* that combine data sources, column mappings, group-level computations, and Makie plot
types or custom geometric marks.

Complete plots render directly as `Makie.Figure` objects in the REPL, notebooks, and scripts. For
task-oriented recipes and full examples, browse the [gallery](examples/gallery/README.md); for
every option and keyword argument, see the API reference.

## Layers and Settings

A layer starts with `data(rows)`—where `rows` is any Tables.jl-compatible table or vector of named
tuples—and `mapping(x, y; ...)`, which maps columns to positions and visual attributes such as
`color`, `marker`, or `linestyle`. Multiplying by `visual(PlotType)` selects the Makie plot type
used to draw the layer, and adding layers with `+` overlays them on the same axes:

````julia
using Grafico, CairoMakie

weather = [
    (
        month = m,
        temperature = round(
            base + swing * sin(2π * (m - phase) / 12);
            digits = 1,
        ),
        rainfall = round(
            max(0, rain * (1.2 + cos(2π * (m - 1) / 12)) + 7 * sin(2m));
            digits = 1,
        ),
        city = city,
    ) for (city, base, swing, rain, phase) in (
        ("Oslo", 6.0, 9.0, 60.0, 4),
        ("Rome", 16.0, 8.0, 50.0, 4),
        ("Lima", 19.0, 3.0, 8.0, 10),
    ) for m = 1:12
]

month_ticks = (1:2:12, ["Jan", "Mar", "May", "Jul", "Sep", "Nov"])

plt =
    data(weather) *
    mapping(
        :month => "Month",
        :temperature => "Temperature (°C)";
        color = binned(:city),
    ) *
    (visual(Scatter; markersize = 8) + visual(Lines)) *
    Axes(x = (; ticks = month_ticks))

plt
````
![](docs/readme/README-2.png)

Plot-wide configuration is multiplied onto a plot in any order:

- `Scales(...)` configures visual channel scales such as `color`, `marker`, `linestyle`, `size`,
  and `linewidth`.
- `Axes(...)` configures axis limits, labels, ticks, transforms, and axis types (`Axis`, `Axis3`,
  `PolarAxis`).
- `Layout(...)` configures multi-panel sizing, gaps, axis linking, and faceting.
- Makie's `Theme(...)` controls appearance and Grafico's `Legend` / `Colorbar` placement options.

````julia
styled =
    plt *
    Scales(color = [:seagreen, :darkorange, :purple]) *
    Axes(y = (; limits = (-10, 30))) *
    Theme(Axis = (; xgridvisible = false), Legend = (; position = :bottom))
````
![](docs/readme/README-4.png)

### Arguments, Channels, and Binning

Every plot type has named positional arguments: `x` and `y` for `Scatter`, or `x`, `lower`, and
`upper` for `Band`. Positional arguments passed to `mapping(:a, :b)` match those names in order,
so `mapping(:a, :b)` is equivalent to `mapping(x = :a, y = :b)` for `Scatter`. Constants can be
fixed directly in `visual` instead: `visual(Lines, [0, 1], [0, 2])` draws a fixed line segment,
and `mapping(y = :height) * visual(Makie.Text; x = 102, text = "mean")` places labels at a fixed
`x`. Supplying the same argument in both `mapping` and `visual` throws an error.

By default, mapped numeric, date, and time columns are treated as continuous variables. Wrapping a
column in `binned(:column)` turns it into discrete categories (one per unique value), and
`binned(:column, edges)` groups numbers into half-open intervals such as `binned(:diameter, 0:5:50)`.
With a number, `binned(:diameter, 5)` divides the range of the column into five bins of equal width.
Binned variables split rows into groups and use categorical palettes. Non-numeric columns such as
strings cannot lie on a continuous scale and must be wrapped in `binned(...)` (for example,
`color = binned(:city)`). Numeric bins remain positioned at their midpoint values on continuous
axes, so binned summaries can share an axis with raw data. For bar plots, the binned argument sets
orientation: `mapping(x = binned(:city), y = :rain)` draws vertical bars, whereas swapping `x` and
`y` draws horizontal bars.

Mapped columns pass through the scale of a *channel* (such as `X`, `Y`, or `Color`). Call
`show_channels(PlotType)` to inspect the argument signatures and channels supported by any Makie
plot type:

````julia
show_channels(Band)
````

````
Channels of `Band` (attributes from `Makie.attribute_names(Band)`):

With the arguments x, lower, upper:
 - x → depends on direction: x → X, y → Y
 - lower → depends on direction: x → Y, y → X
 - upper → depends on direction: x → Y, y → X
 - color → Color
 - strokecolor → Color

````

## The `@plot` Macro and Reusable Templates

`@plot` defines a multi-layer plot block where each line inherits the header's data and mappings.
Attributes that a given plot type does not support are dropped automatically for that layer—for
example, `visual(Lines)` ignores a header's `markersize` mapping while `visual(Scatter)` uses it.
Prefixing a line with `@invisible` keeps it in the plot definition without rendering it:

````julia
climate = @plot data(weather) * mapping(
    :month,
    :temperature;
    color = binned(:city),
    markersize = :rainfall,
) begin
    visual(Scatter)
    visual(Lines)
    @invisible mapping(binned(:month), :rainfall) * visual(BarPlot)
    Axes(x = (; ticks = month_ticks))
    Scales(color = (; title = "City"), size = (; title = "Rainfall (mm)"))
end

climate
````
![](docs/readme/README-8.png)

Omitting `data(...)` turns `@plot` into a reusable *declaration* (template) that accepts data
later via `data(items) * template`. Inside `mapping`, dotted symbols such as `:data.day` read
nested fields from each item, while plain symbols like `:plant` broadcast per-item metadata across
the points of `:data.day`:

````julia
items = (
    plant = ["basil", "mint", "thyme"],
    data = (
        day = [[0, 7, 14, 21], [0, 7, 14, 21], [0, 7, 14, 21]],
        height = [
            [2.0, 5.5, 11.0, 16.5],
            [3.0, 7.0, 10.5, 12.0],
            [1.5, 2.5, 4.0, 5.5],
        ],
    ),
)

growth = @plot mapping(
    :data.day => "Day",
    :data.height => "Height (cm)";
    color = binned(:plant),
) begin
    visual(Scatter)
    visual(Lines)
end

data(items) * growth
````
![](docs/readme/README-10.png)

Summary expressions like `maximum(:data.height)` reduce each item to a single scalar:

````julia
tallest =
    @plot mapping(
        binned(:plant) => "Plant",
        maximum(:data.height) => "Final height (cm)",
    ) * visual(BarPlot)
data(items) * tallest
````
![](docs/readme/README-12.png)

### Several Columns and Axes

A list in `mapping` draws several columns on one axis. Map `ydims()` to a visual role such as `color`,
`linestyle`, or `row` to tell them apart:

````julia
oslo = filter(row -> row.city == "Oslo", weather)

feels = @plot data(oslo) * mapping(
    :month => "Month",
    [:temperature => "Air", :temperature .- 4 => "Wind chill"];
    color = ydims(),
) begin
    visual(Lines; linewidth = 2)
    Axes(x = (; ticks = month_ticks), y = (; label = "Temperature (°C)"))
end

feels
````
![](docs/readme/README-14.png)

`y2`, `y3`, ... and `x2`, `x3`, ... each draw on an axis of their own. `Axes` sets each axis by its name:

````julia
two_axes = @plot data(oslo) * mapping(:month => "Month") begin
    mapping(y2 = :rainfall) * visual(Lines; color = :steelblue, linewidth = 2)
    mapping(y = :temperature) * visual(Lines; color = :firebrick, linewidth = 2)
    Axes(
        x = (; ticks = month_ticks),
        y = (; label = "Temperature (°C)", color = :firebrick),
        y2 = (; label = "Rainfall (mm)", color = :steelblue, position = :right),
    )
end

two_axes
````
![](docs/readme/README-16.png)

Each axis has its own limits. Zooming moves all axes of a panel together, and `Axes(link = (:y, :y2))`
gives two axes the same limits. To show the same values in two units, such as °C and °F, use
`link = (scaled(:y), scaled(:y2))`, as in the [gallery](examples/gallery/README.md).

## Computing on Groups with `apply`

Calling `m = apply(:temperature => mean)` runs `mean` once per group on that group's entire
`temperature` vector and binds the resulting table (`Result`) to `m`. Groups are formed from
binned/categorical roles (such as `color = binned(:cup)`) and any explicit `group` mapping. Later
lines in the `@plot` block can reference columns of `m` directly, as in `m.temperature`, and
legend labels can interpolate them:

````julia
using Statistics: mean, std

cups = [
    (
        minute = t,
        temperature = round(
            20 + drop * exp(-rate * t) + 0.6 * sin(3t + drop);
            digits = 1,
        ),
        cup = cup,
    ) for (cup, drop, rate) in (("tea", 70.0, 0.08), ("coffee", 65.0, 0.05))
    for t = 0:2:40
]

cooled = @plot data(cups) * mapping(
    :minute => "Minute",
    :temperature => "Temperature (°C)";
    color = binned(:cup),
) begin
    visual(Scatter)
    m = apply(:temperature => mean)
    mapping(y = m.temperature) * visual(HLines; linestyle = :dash)
    Scales(
        color = (;
            title = "Drink",
            labels = "$(:cup): mean $(round(m.temperature; digits = 1)) °C",
        ),
    )
end

cooled
````
![](docs/readme/README-18.png)

The return value of the function passed to `apply` determines the shape of the result: returning
a scalar produces one row per group, while returning a `NamedTuple` creates one column per field.
Here `group = :month` subdivides each city by month so `spread` computes the mean and standard
deviation across four simulated years:

````julia
years = [
    (
        row...,
        year = y,
        temperature = row.temperature + 1.5 * sin(3y + row.month),
    ) for row in weather for y = 2021:2024
]

spread(t) = (; temperature = mean(t), sd = std(t))

summary_plot = @plot data(years) *
      mapping(
          :month => "Month",
          :temperature => "Temperature (°C)";
          color = binned(:city),
          group = :month,
      ) begin
    s = apply(:temperature => spread)
    s * visual(ScatterLines)
    mapping(s.month, s.temperature, s.sd) * visual(Errorbars)
    Axes(x = (; ticks = month_ticks))
end

summary_plot
````
![](docs/readme/README-20.png)

## Shapes, Layout Combinators, and Custom Marks

Any `visual` call with all of its arguments fixed—such as `visual(Lines, [0, 1], [0, 0])`—acts
as a geometric *shape* centered on the origin. Shapes follow the diagram algebra of Vizagrams.jl:
`T(dx, dy)` translates, `U(sx, sy)` scales, `R(θ)` rotates counter-clockwise (multiplied on the
left), and `+` layers shapes together. Three built-in marks simplify common geometry:
`CircleMark(x, y, r)`, `RectMark(x, y, w, h)`, and `SectorMark(x, y, r, from, to)`. Extra keyword
arguments such as `color` are forwarded to the underlying primitives:

````julia
reticle =
    T(1.5, 2.0) * (
        visual(
            CircleMark;
            r = 0.35,
            color = (:crimson, 0.2),
            strokecolor = :crimson,
            strokewidth = 2,
        ) +
        R(π / 4) *
        U(0.4) *
        visual(RectMark; w = 1.0, h = 0.3, color = :royalblue) +
        visual(
            Makie.Text,
            0.0,
            0.42;
            text = "target",
            fontsize = 14,
            align = (:center, :bottom),
        )
    )

@plot mapping() begin
    reticle
    Axes(aspect = DataAspect(), x = (; limits = (0.95, 2.05)), y = (; limits = (1.45, 2.55)))
end
````
![](docs/readme/README-22.png)

`anchor`, `above`, and `beside` position shapes relative to each other using `boundingbox`. This
is especially useful for physical scale bars on images or spatial maps without coordinate axes—for
example, adding a 50 µm scale bar to a 2D microscopy scan:

````julia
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

microscopy =
    data(scan) *
    mapping(:x, :y, :intensity => "Intensity (a.u.)") *
    visual(Heatmap; colormap = :magma) +
    T(210.0, 16.0) * scale_bar

microscopy *
    Axes(aspect = DataAspect()) * theme_blank()
````
![](docs/readme/README-24.png)

To define a custom mark, declare a Julia struct and implement `Grafico.visual(m::MyMark)`
returning shapes around the origin. Fields are either fixed in `visual` or mapped from columns. If
a mark has no `x` or `y` fields, Grafico positions each instance at the row's mapped coordinates.
Channel field types select the visual scale: `ColorChannel` passes through the color scale,
`SizeChannel` through the size scale, and `DeltaXChannel` represents a length along `x`, while
plain types like `Float64` pass raw column values through unchanged:

````julia
struct WindArrow
    angle::Float64
    color::ColorChannel
end
Grafico.visual(w::WindArrow) =
    R(w.angle) * visual(
        Arrows2D,
        pixels(-10),
        0,
        pixels(20),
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
mapping(:x => "x (km)", :y => "y (km)"; angle = :angle, color = :speed => "Speed (m/s)") *
visual(WindArrow) *
Scales(color = :viridis) *
Axes(aspect = DataAspect(), x = (; limits = (-2.6, 2.6)), y = (; limits = (-2.6, 2.6)))
````
![](docs/readme/README-26.png)

### Mixing Data, Pixel, and Panel Coordinates

Plain numbers in shapes use axis data units. Three helpers express other coordinate systems:

- `pixels(n)` measures screen pixels (the same unit as `fontsize` and `markersize`).
- `relative(f)` measures a fraction of the panel from its left or bottom edge (`0` to `1`).
- `scaled(v)` measures a position in transformed scale space (e.g. halfway between categories `2`
  and `3` at `scaled(2.5)`).

Units can be combined inside a single shape. For example, on a Gaussian signal peak, the FWHM
measurement line spans data coordinates while its end-caps and label offsets remain a fixed number
of pixels, and the annotation box stays pinned to the upper-left corner when you zoom:

````julia
t_sig = collect(0.0:0.05:6.0)
t0, σ, baseline, amp = 3.5, 0.65, 0.2, 1.6
peak_y = baseline + amp
y_hm = baseline + amp / 2
half_w = σ * sqrt(2log(2))
fwhm_label = "FWHM = $(round(2half_w; digits = 2)) s"

pulse_df = (;
    time = t_sig,
    signal = baseline .+ amp .* exp.(-((t_sig .- t0) ./ σ) .^ 2 ./ 2),
)

fwhm_bar =
    visual(Lines, [t0 - half_w, t0 + half_w], [y_hm, y_hm]; color = :crimson, linewidth = 2) +
    T(t0 - half_w, y_hm) * visual(Lines, [0, 0], [pixels(-5), pixels(5)]; color = :crimson, linewidth = 2) +
    T(t0 + half_w, y_hm) * visual(Lines, [0, 0], [pixels(-5), pixels(5)]; color = :crimson, linewidth = 2) +
    T(t0, y_hm) * T(0, pixels(6)) * visual(
        Makie.Text,
        0,
        0;
        text = fwhm_label,
        color = :crimson,
        fontsize = 11,
        align = (:center, :bottom),
    )

@plot data(pulse_df) * mapping(:time => "Time (s)", :signal => "Signal (V)") begin
    visual(VSpan, 2.5, 4.5; color = (:steelblue, 0.12))
    visual(Lines; linewidth = 2)
    visual(Scatter, [t0], [peak_y]; color = :black, markersize = 7)
    T(t0, peak_y) * T(0, pixels(8)) * visual(
        Makie.Text,
        0,
        0;
        text = "peak",
        fontsize = 12,
        align = (:center, :bottom),
    )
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
````
![](docs/readme/README-28.png)

Shapes containing `pixels`, `relative`, or `scaled` coordinates are recomputed automatically when
axis limits or figure size change, and non-data coordinates do not expand automatic axis limits.

## Composing Multi-Panel Figures

`Graphic([a b; c d])` draws plots or shapes in a grid, which is a plot too, so grids can hold grids. To
let a plot span several cells, give its rows and columns. `Layout(sharelegend = true)` draws one legend
for all plots, `legendposition` says where, and `Theme(Legend = ...)` sets its style:

````julia
left_panel =
    data(weather) *
    mapping(:month => "Month", :temperature => "Temperature (°C)"; color = binned(:city)) *
    visual(Lines; linewidth = 2) *
    Axes(x = (; ticks = month_ticks))

right_panel =
    data(weather) *
    mapping(:month => "Month", :rainfall => "Rainfall (mm)"; color = binned(:city)) *
    visual(Lines; linewidth = 2) *
    Axes(x = (; ticks = month_ticks))

bottom_bar =
    data(weather) *
    mapping(
        binned(:city) => "City",
        :rainfall => "Mean rainfall (mm)";
        color = binned(:city),
    ) *
    apply(:rainfall => mean) *
    visual(BarPlot)

Graphic([(1, 1) => left_panel, (1, 2) => right_panel, (2, 1:2) => bottom_bar]) *
    Layout(sharelegend = true, legendposition = :bottom)
````
![](docs/readme/README-30.png)

## Reactive Figures and `@manipulate`

Every plot compiles to a declarative `Makie.SpecApi.GridLayout` through `spec(plot)` (or
`spec(declaration, input)`). When inputs are wrapped in `Observable`, `figure` updates the
existing Makie axes and plots in place whenever an observable changes:

````julia
live_rows = Observable(weather[1:12])
live_plot =
    data(live_rows) *
    mapping(:month => "Month", :temperature => "Temperature (°C)"; color = binned(:city)) *
    visual(ScatterLines) *
    Axes(x = (; ticks = month_ticks))
fig = Figure(live_plot)

live_rows[] = weather
fig
````
![](docs/readme/README-32.png)

For interactive exploration, `@manipulate` builds a `Makie.Figure` with sliders for numeric
ranges, toggles for booleans, and dropdown menus for other collections:

````julia
@manipulate for power = 1.0:0.1:3.0,
    show_scatter in (true, false),
    palette in [:viridis, :plasma]

    curve_rows = [
        (x = x, y = c * x^power, group = c) for c in (1.0, 2.0, 3.0) for
        x = 0.0:0.2:3.0
    ]
    shown = show_scatter ? visual(Lines) + visual(Scatter) : visual(Lines)
    data(curve_rows) *
    mapping(:x, :y; color = binned(:group)) *
    shown *
    Scales(color = palette)
end
````
![](docs/readme/README-34.png)

## Editing Plots Programmatically and Printing Code

A plot is an immutable `Graphic` value, and `repr(plot)` prints valid `@plot` code that reproduces
it. Editing functions in the `public` API (`set_visual`, `set_mapping`, `add_line`, `set_theme`,
`set_axes`, and others) return a modified copy with one part changed. Lines are addressed either
by index or by variable name (e.g. `:f` for `f = apply(...)`):

````julia
base_plot = @plot data(weather) * mapping(:month, :temperature) begin
    visual(Scatter)
end
edited_plot = Grafico.set_visual(base_plot, 1, :color, :crimson)
edited_plot = Grafico.add_line(
    edited_plot,
    T(7, 25) * visual(Makie.Text, 0, 0; text = "summer", align = (:center, :bottom)),
)
edited_plot = Grafico.set_theme(edited_plot, :Legend, :position, :top)
print(repr(edited_plot))
````

````
@plot data(weather) * mapping(:month, :temperature) begin
    visual(Scatter; color = :crimson)
    T(7, 25) * visual(Makie.Text, 0, 0; text = "summer", align = (:center, :bottom))
    Theme(Legend = (; position = :top))
end
````

Inside `@plot`, data sources and anonymous functions record their original expressions (such as
`data(weather)` or `:temperature => (t -> 1.8t + 32)`). Objects built outside `@plot` fall back to
descriptive comments such as `data(#= table with columns month, temperature, city =#)`. Calling
`Grafico.graphic(fig)` returns the backing `Observable` for a figure so setting it redraws the
figure in place; `Grafico.mark_handles(shape)` and `Grafico.move_mark(shape, handle, x, y)` expose
draggable geometry handles for interactive editors.

The edits that a plot editor makes in a figure, and the plots that code sets in it, are the steps of
`Grafico.timeline(fig)`. An animation is such a timeline too, so `Grafico.seek!` goes back and forth
in both.

The plot editor is a panel made of Makie blocks. `display(Grafico.plot_editor(fig))` opens it in a
window of its own, with GLMakie or [WgpuMakie](https://github.com/digiefel/WgpuMakie). The panel also
edits the axes and the plots of a figure that Makie alone made.

## Placing Complete Charts and Insets

`T` and `U` also position complete charts (including their axes and guides) inside a parent
unit-square frame where `(0, 0)` is lower-left and `(1, 1)` is upper-right. Because `*` binds left
to right, wrap inline chart expressions in parentheses. When the placement transform is an
`Observable`, moving or resizing the inset updates the layout without rerunning analyses:

````julia
t = collect(0.0:0.02:10.0)
signal =
    data((; t, y = sin.(4t) .* exp.(-t ./ 4))) *
    mapping(:t => "Time (s)", :y => "Amplitude") *
    visual(Lines)

window = Observable((0.0, 10.0))
placement = Observable(T(0, 0) * U(1))
detail = signal * Axes(x = (; limits = window))
fig = Figure(signal + placement * detail)

story = Grafico.plan(
    sequence(
        to(window => (2.0, 3.0)),
        to(placement => T(0.55, 0.55) * U(0.4); duration = 1.4),
    ),
)
````

![The zoomed view shrinks smoothly into an inset panel](docs/readme/inset.gif)

Whole-chart placement currently supports translation and positive scaling for 2D layouts. Rotation,
reflection, and 3D chart placement throw an error. Shapes continue to support full affine
transforms including rotation.

## Reactive Inputs and Replaceable Panels

`data`, `mapping`, `visual`, and `Axes` all accept `Observable` inputs. Updating one child inside
a multi-panel layout leaves static sibling panels untouched. Wrapping a child plot in
`Observable{Any}` lets you swap it out completely—even for a different chart type—while `nothing`
reserves an empty cell:

````julia
readings = Observable((t = [0.0, 1.0, 2.0, 3.0, 4.0], y = [1.0, 2.4, 1.8, 3.1, 2.2]))
colour = Observable(:navy)
signal_panel = data(readings) * mapping(:t => "t", :y => "y") * visual(ScatterLines; color = colour)
side_panel = Observable{Any}(signal_panel * Axes(x = (; limits = (0.0, 2.5))))
fig = Figure(Graphic([signal_panel side_panel]))

readings[] = (t = [0.0, 1.0, 2.0, 3.0, 4.0], y = [1.5, 3.6, 2.1, 4.0, 2.9])
colour[] = :crimson
side_panel[] = data(readings) * mapping(:y => "y") * visual(Hist; bins = 4, color = :crimson)
fig
````
![](docs/readme/README-41.png)

Note that `spec(plot)` snapshots data and mapping observables at their current values while
keeping visual and axis observables live; `Figure(plot)` keeps every observable connected.

## Composed Motion

Grafico provides a small timeline algebra for animating ordinary `Observable`s:

- `to(obs => target; duration, ease)` smoothly interpolates numbers, colors, tuples, compatible
  arrays, and rectangles (switching non-interpolable values at the end of the clip).
- `along(obs, (start, u) -> value; duration)` evaluates a pure custom trajectory for `u ∈ [0, 1]`.
- `sequence`, `together`, `stagger`, `retime`, and `hold` combine clips into timelines.

````julia
angle = Observable(0.0)
stretch = Observable(1.0)

motion = sequence(
    together(to(angle => π / 2), to(stretch => 1.5)),
    along(angle, (start, u) -> start + 0.25sinpi(8u); duration = 4),
    to(angle => 0.0, stretch => 1.0),
)
playback = Grafico.plan(motion)
Grafico.seek!(playback, 2.13)
(angle[], stretch[])
````

````
(1.818825002123516, 1.5)
````

`Grafico.plan` captures start and end values once and rejects conflicting concurrent writes.
`Grafico.seek!(playback, seconds)` jumps directly to any timestamp (including backward seeks)
without accumulating state, installing all sampled values before firing notifications.

To play a timeline in the open window of its figure, display it: `display(playback)`, or `playback` as
an input of the REPL. It plays from its present time to its end, and a `Grafico.seek!` stops it.

## Morphing Complete Charts

A `Makie.Figure` created by `Figure(plot)` can itself be a motion target. `to(fig => next_plot)`
matches panels by plot kind, data, and attributes, interpolating compatible data, styles, and axis
limits in place. Unmatched panels or incompatible plot types crossfade smoothly, and `nothing`
fades a figure in or out:

````julia
x = range(0, 2π; length = 100)
first_plot = data((; x, y = sin.(x))) * mapping(:x, :y) * visual(Lines)
next_plot =
    data((; x, y = cos.(x))) *
    mapping(:x, :y) *
    visual(Lines; color = Cycled(4), linewidth = 5)
fig = Figure(first_plot)
playback = Grafico.plan(to(fig => next_plot; duration = 2))
````

![The sine curve morphs into a thick cosine curve](docs/readme/morph.gif)

Targeting an `Observable{Any}` child inside a composition morphs just that panel while keeping
neighboring panels intact:

````julia
child = Observable{Any}(first_plot)
fig = Figure(Graphic([child signal_panel]))
playback = Grafico.plan(to(child => next_plot))
````

![The left panel morphs while the right panel stays fixed](docs/readme/child.gif)

## Derived-Plot Animations with `from`

Passing `from = source_plot` to `to` animates individual observations flying from a displayed plot
into a derived plot that reuses the same columns (directly or via array views):

````julia
time = collect(0.0:0.25:10.0)
level = sin.(time) .+ 0.3 .* cos.(3 .* time)
tide = data((; time, level))
tide_signal = tide * mapping(:time => "Time", :level => "Level") * visual(Lines)
distribution = tide * mapping(:level => "Level") * visual(Hist; direction = :x)
view = Observable{Any}(nothing)
fig = Figure(Graphic([view tide_signal]))

playback = Grafico.plan(to(view => distribution; from = tide_signal))
````

![Readings fly from the time series into the histogram bins](docs/readme/histogram.gif)

Array views preserve observation identity automatically, so a lag plot links each point back to
the two consecutive readings that formed it:

````julia
pairs =
    data((now = @view(level[1:(end-1)]), later = @view(level[2:end]))) *
    mapping(:now => "Level(t)", :later => "Level(t + Δt)") *
    visual(Scatter)
lag_view = Observable{Any}(nothing)
fig = Figure(Graphic([tide_signal lag_view]))
playback = Grafico.plan(to(lag_view => pairs; from = tide_signal, duration = 16))
````

![Pairs of readings meet to form points in the lag plot](docs/readme/lag.gif)

Derived-plot animations currently support 2D row positions and 1D count or weighted histograms.
Source columns must be reused directly or through views (equal copies do not preserve identity).

## Saving Named States to SVG

`save` exports multiple plots as named states inside a single SVG file (requires `CairoMakie`).
Each state is wrapped in a `data-state` group, and each plotted layer and axis element carries a
consistent `data-name` across states so external tools can transition between them:

````julia
plain = @plot data(cups) * mapping(
    :minute => "Minute",
    :temperature => "Temperature (°C)";
    color = binned(:cup),
) begin
    visual(Scatter)
end
save("cooling.svg", :points => plain, :mean => cooled)
svg = read("cooling.svg", String)
for part in split(svg, "data-state=")[2:end]
    names = unique(m[1] for m in eachmatch(r"data-name=\"([^\"]*)\"", part))
    layer_names = filter(n -> !startswith(n, "axis/") && !startswith(n, "x axis/") &&
                              !startswith(n, "y axis/") && !startswith(n, "legend") &&
                              n != "background", names)
    println(match(r"\"([^\"]*)\"", part)[1], " layers: ", join(layer_names, ", "))
end
````

````
points layers: line 1, line 1 2
mean layers: line 1, line 1 2, m, m 2

````

See [examples/states.jl](examples/states.jl) for a standalone three-state example.

## Credits

Grafico began from [AlgebraOfGraphics.jl](https://github.com/MakieOrg/AlgebraOfGraphics.jl) by
Pietro Vertechi and Julius Krumbiegel, and includes a modified copy of AlgebraOfGraphics 0.13.2
(`src/algebra`, scales, guides and facets). AlgebraOfGraphics is released
under the MIT license; see [LICENSE.AlgebraOfGraphics](LICENSE.AlgebraOfGraphics).

Shapes, layout combinators, and marks follow the diagram algebra of
[Vizagrams.jl](https://github.com/davibarreira/Vizagrams.jl) by Davi Sales Barreira, including
left-multiplied transforms (`T`, `U`, `R`), `+` layering, `boundingbox`, `above`/`beside`,
struct-based marks, and whole-chart placement.

