# Grafico.jl

`Grafico` builds plots on top of `Makie` and `Makie.SpecApi`. You describe what to draw with *layers*, pieces of a plot that pair data, column mappings, analyses, and Makie plot types, and `figure` turns your description into a `Makie.Figure`.

## Layers and non-macro syntax

A layer starts with `data(rows)`, where `rows` is any table or vector of named tuples, and `mapping(x, y; ...)`, which names the columns that drive positions and visual roles such as `color`, `marker`, or `linestyle`. Multiplying by `visual(PlotType)` chooses a Makie plot type:

```julia
using Grafico, GLMakie

rows = [
    (V = v, I = chip == "A" ? 0.5v^2 : 0.8v^2, Chip = chip, Site = site)
    for chip in ("A", "B") for site in ("S1", "S2") for v in 0.0:0.5:3.0
]

plt = data(rows) * mapping(:V => "Voltage (V)", :I => "Current (mA)"; color = :Chip) *
      (visual(Scatter; markersize = 8) + visual(Lines))

figure(plt)
```

Adding two layers with `+` draws both on the same axes. You can also add *settings*, plot-wide rules for scales, coordinates, the legend, and the theme, directly with `+` or `*`:

```julia
styled = plt +
    scales(color = (; palette = [:crimson, :royalblue])) +
    coord(y = (; scale = log10, limits = (0.1, 10.0))) +
    legend(merge = true, position = :bottom) +
    plot_theme(:light; Axis = (; xgridvisible = false))

figure(styled)
```

When several layers share a common `data` and `mapping` header, you can call the header as a function and pass each layer or setting as an argument:

```julia
header = data(rows) * mapping(:V, :I; color = :Chip)

figure(header(
    visual(Scatter; markersize = 8),
    mapping(; linestyle = :Site) * visual(Lines),
    scales(x = (; label = "Voltage (V)"), y = (; label = "Current (mA)")),
    legend(merge = true),
))
```

A layer that cannot show one of the header's roles leaves that role out automatically; for example, `visual(Lines)` ignores `markersize` when the header maps `markersize`.

### Automatic Makie aesthetics

`Grafico` inspects `Makie.attribute_names(PlotType)` to find which visual roles a Makie plot type accepts, such as `color`, `strokecolor`, `marker`, `markersize`, `linestyle`, `linewidth`, `dodge`, `stack`, and `side`. Call `show_aesthetics(PlotType)` in the REPL to see the positional and keyword mappings for any Makie plot type:

```julia
show_aesthetics(LineSegments)
show_aesthetics(Violin)
```

## The `@plot` macro and item paths

`@plot` writes a multi-layer plot block where each line inherits the header's data and mappings. Prefixing a line with `@invisible` keeps the line in the declaration without drawing it:

```julia
iv_plot = @plot data(rows) * mapping(:V, :I; color = :Chip) begin
    visual(Scatter; markersize = 8)
    mapping(; linestyle = :Site) * visual(Lines)
    @invisible mapping(:V, :V) * visual(Lines; color = :gray)
    legend(color = "Chip $(:Chip)", merge = true)
end

figure(iv_plot)
```

When you omit `data(...)`, `@plot` produces a *declaration*, a plot template that takes its input collection when you call `figure(declaration, items)`. Inside `mapping`, a dotted symbol such as `:data.V` reads the field `V` of `:data` from each item, while a plain symbol such as `:device` reads a per-item value and repeats it across the points of `:data.V`:

```julia
items = (
    device = ["D1", "D2"],
    data = (
        V = [[0.0, 1.0, 2.0], [0.0, 1.0, 2.0]],
        I = [[0.0, 1.1, 3.9], [0.0, 0.6, 2.5]],
    ),
)

curves = @plot mapping(:data.V => "V", :data.I => "I"; color = :device) begin
    visual(Scatter)
    visual(Lines)
end

figure(curves, items)
```

An expression such as `maximum(:data.I)` computes one summary number for each item:

```julia
peaks = @plot mapping(:device, maximum(:data.I) => "Peak current") * visual(BarPlot)
figure(peaks, items)
```

### Multiple vertical series and secondary axes

A mapping can place several series on the vertical axis with `y`, `y2`, `y3`, and so on. `ydims()` maps the series identity to a visual role such as `color`, `marker`, or `linestyle`:

```julia
dual = @plot data(rows) * mapping(; x = :V, y = :I => "Forward", y2 = (:I => x -> 0.5x) => "Reverse", color = ydims()) begin
    visual(Lines)
end

figure(dual)
```

Giving `y2` its own entry in `scales` or `coord` draws `y2` against a right-hand vertical axis with its own scale and label:

```julia
dual_axis = @plot data(rows) * mapping(; x = :V, y = :I, y2 = :I => x -> 100x) begin
    visual(Lines)
    scales(y = (; label = "I (mA)"), y2 = (; scale = log10, label = "100 × I (log)"))
end

figure(dual_axis)
```

## Curve fitting and aggregation

Inside `@plot`, `fit(model, start)` fits `model(x, params...)` to the points of each group by nonlinear least squares (`LevenbergMarquardt`) and draws the fitted curve. Assigning the fit line to a variable lets later lines read the fitted parameters, each of which is a `Measurement` with a value and standard uncertainty (`±`):

```julia
using Statistics: mean, std
using Measurements: value, uncertainty

quadratic(x, a, b) = a * x^2 + b

fitted = @plot data(rows) * mapping(:V, :I; color = :Chip) begin
    visual(Scatter)
    f = fit(quadratic, (a = 0.5, b = 0.0)) * visual(Lines)
    legend(color = "$(:Chip): a = $(round(value(f.a); digits = 2)) ± $(round(uncertainty(f.a); digits = 2))")
end

figure(fitted)
```

Similarly, `aggregate(mean, std)` groups points that share `x` and categorical roles, applies each function to the `y` values, and exposes the results by function name:

```julia
summary_plot = @plot data(rows) * mapping(:V, :I; color = :Chip) begin
    ag = aggregate(mean, std)
    ag * mapping(; y = :mean) * visual(ScatterLines)
    ag * mapping(; y = :mean, delta = :std) * visual(Errorbars)
end

figure(summary_plot)
```

The limits and scale in `scales(x = ..., y = ...)` filter points and transform `y` before `fit`, `aggregate`, `linear()`, `smooth()`, `density()`, `histogram()`, or `expectation()` run. By contrast, `coord(x = ..., y = ...)` changes only how the axes display the finished plot.

## Graphic marks

For custom diagrams, annotations, and data-driven glyphs, `Grafico` provides *graphic marks*, geometric primitives that combine with 2D transforms and styles using `*` and `+` (inspired by `Vizagrams.jl`):

- Primitives: `CircleMark(; r, x, y)`, `RectMark(; w, h, x, y)`, `PolygonMark(points)`, `LineMark(points)`, `Segment(p1, p2)`, `ArrowMark(p1, p2)` (its head stays 10 px long), `TextMark(text; x, y)`, `SectorMark(r, θ1, θ2; r_inner)` (or `Wedge`), and `RibbonMark(points, widths)`
- Spatial algebra: `boundingbox(mark)`, `anchor(mark, :bottom)` (positions: `:center`, `:bottom`, `:top`, `:left`, `:right`, `:bottom_left`, `:top_right`), `beside(a, b; spacing)`, `above(a, b; spacing)`, and `atop(a, b)`
- Transforms: `T(dx, dy)` (translation), `U(sx, sy)` or `U(s)` (scaling), and `R(θ)` (counterclockwise rotation in radians)
- Shapes over the whole panel: `VSpanMark(xmin, xmax)`, `HSpanMark(ymin, ymax)`, `VLineMark(x)` and `HLineMark(y)`
- Units inside a plot: `0.5rel` for fractions of the panel and `14px` for pixels ([Units inside a plot](#units-inside-a-plot))
- Styling: `Style(; color, strokecolor, strokewidth, linestyle, linewidth, alpha)`

Multiplying a transform or `Style` on the left applies it to every primitive in a mark tree, and `+` superimposes marks:

```julia
badge = T(1.5, 2.0) * (
    Style(color = (:crimson, 0.25), strokecolor = :crimson, strokewidth = 2) * CircleMark(r = 0.35) +
    R(π / 4) * U(0.4) * Style(color = :royalblue) * RectMark(w = 1.0, h = 0.3) +
    T(0.0, 0.55) * Style(color = :black) * TextMark("target"; fontsize = 14)
)

figure(badge)
```

Using `anchor`, `above`, and `beside`, you can construct custom composite diagrams with automatic relative positioning and rotate them to any angle:

```julia
bar = anchor(RectMark(w = 0.4, h = 2.0), :bottom)
labeled_bar = above(TextMark("25"; fontsize = 12), bar; spacing = 0.1)

# Rotate the anchored diagram by 37 degrees and translate onto a line
tilted_component = T(1.5, 2.0) * R(deg2rad(37.0)) * labeled_bar

scatter_layer = data(rows) * mapping(:V, :I) * visual(Scatter)
figure(scatter_layer + tilted_component)
```

You can also add a mark directly onto any plot with `plt + badge`, or map a function `(x, y, ...) -> mark` over the rows of a layer with `mark(f)`:

```julia
glyphs = data(rows) * mapping(:V, :I; color = :Chip) *
    mark((v, i) -> T(v, i) * (CircleMark(r = 0.08) + Segment((-0.12, 0.0), (0.12, 0.0))))

figure(glyphs)
```

### Units inside a plot

A mark can also be a line of `@plot`. It is then drawn once, in the panel, and takes neither the data nor the mapping of the header. A number of a mark is a value on the axis. Inside a plot, a number can also carry a unit, written right after it: `0.85rel` is 85 % of the panel, from its left or bottom edge, and `14px` is 14 pixels, the unit of `fontsize`. For a variable, write `w * rel` or `w * px`.

```julia
scalebar = Segment((0, 0), (1, 0); linewidth = 3) + T(0.5, 0) * T(0, 4px) * TextMark("1 s"; align = (:center, :bottom))

@plot data(df) * mapping(:time, :signal) begin
    visual(Lines)
    T(4.2, 1.6) * TextMark("peak")                       # at a point of the data
    T(0.85rel, 0.06rel) * scalebar                       # in the corner of the panel, 1 s long
    mapping(:time, :signal, :angle) *
        mark((x, y, θ) -> T(x, y) * R(θ) * Segment((0, 0), (14px, 0)))   # 14 px long, once per row
    VSpanMark(3, 5)                                      # from x = 3 to 5, over the whole height
    VSpanMark(0rel, 1)                                   # from the left edge of the panel to x = 1
end
```

Grafico computes the points of these marks again whenever the limits or the size of the panel change, so the scale bar stays in its corner when you zoom. Within it, the bar keeps its length of 1 on the axis, and the label stays 4 px above its middle: a `T` that comes later, on the right, moves from the place set by the `T` on its left. Besides `VSpanMark`, the shapes `HSpanMark`, `VLineMark` and `HLineMark` span the whole panel, as Makie's `vspan!`, `hspan!`, `vlines!` and `hlines!` do.

The limits of the axes include a coordinate of a mark only when it is a value on the axis. So the scale bar and the band from the left edge never widen the limits.

## Composing multi-panel figures

Any two plots (or graphic marks) combine side by side with `a | b` (`hcat`), top to bottom with `a / b` (`vcat`), or in a grid with `[a b; c d]`:

```julia
left_panel  = data(rows) * mapping(:V, :I; color = :Chip) * visual(Scatter)
right_panel = data(rows) * mapping(:V, :I; color = :Chip) * visual(Lines)
bottom_bar  = data(rows) * mapping(:Chip, :I; color = :Chip) * expectation() * visual(BarPlot)

dashboard = (left_panel | right_panel) / bottom_bar
figure(dashboard)
```

## Reactive figures with `Observable`s and `@manipulate`

Every plot in `Grafico` compiles to a declarative `Makie.SpecApi.GridLayout` through `spec(plot)` (or `spec(declaration, input)`). When you pass a `Makie.Observable` to `figure`, Makie diff-updates the existing axes and plots in place whenever the observable changes:

```julia
live_rows = Observable(rows[1:6])
live_plot = data(rows) * mapping(:V, :I; color = :Chip) * visual(ScatterLines)

# Or with a declaration:
decl = @plot mapping(:V, :I; color = :Chip) * visual(ScatterLines)
fig = figure(decl, live_rows)

# Updating the observable updates `fig` in place:
live_rows[] = rows
```

For quick interactive exploration, `@manipulate` builds a `Makie.Figure` with sliders for numeric ranges, toggles for booleans, and drop-down menus for other collections, and updates the plot in place as you move the controls:

```julia
@manipulate for power in 1.0:0.1:3.0, show_scatter in (true, false), palette in [:viridis, :plasma]
    curve_rows = [(x = x, y = c * x^power, group = c) for c in (1.0, 2.0, 3.0) for x in 0.0:0.2:3.0]
    base = data(curve_rows) * mapping(:x, :y; color = :group) * visual(Lines) +
           scales(color = (; colormap = palette))
    show_scatter ? base + data(curve_rows) * mapping(:x, :y; color = :group) * visual(Scatter) : base
end
```


## Editing a plot and printing its code

A plot is a value of type `Graphic`, and `repr(plot)` prints `@plot` code that makes it again. The
editing functions each give a new plot with one part changed: a line, given by its place among the
lines of the block or, for a named line such as `f = fit(...)`, by its name `:f`, a mapping, a
scale, the legend, the theme and the other settings.

```julia
plot = @plot data(rows) * mapping(:V, :I) begin
    visual(Scatter)
end
plot = Grafico.set_visual(plot, 1, :color, :red)
plot = Grafico.add_line(plot, T(0.5, 2) * TextMark("peak"))
plot = Grafico.set_legend(plot, :position, :top)
print(repr(plot))
```

```
@plot data(rows) * mapping(:V, :I) begin
    visual(Scatter; color = :red)
    T(0.5, 2) * TextMark("peak")
    legend(position = :top)
end
```

A table of data or a function prints as the code that gave it in the `@plot` block, such as
`data(rows)` or `:I => (v -> 1000v)`, even when `rows` is a variable inside a function. One made
outside a `@plot` block has no code, and prints as a comment that says what it is, such as
`data(#= table with columns V, I, Chip =#)`. Also, `Grafico.graphic(fig)` gives the `Observable` of the plot drawn by a figure:
setting it to an edited plot draws the new plot in the same figure, and the editor panel of the
WgpuMakie viewer works this way. For a mark, `Grafico.mark_handles(mark)` lists the points that an
editor drags and `Grafico.move_mark(mark, handle, x, y)` moves one of them.

## Complete charts in graphic compositions

`mark(plot)` makes a complete chart, including its axes and guides, available to
the graphic algebra. `a + b` still combines GoG layers in one chart;
`mark(a) + T(0.55, 0.55) * U(0.4) * mark(b)` places a smaller independent chart
over the first. Coordinates describe the chart's outer rectangle in its parent
frame: `(0, 0)` is the lower left and `(1, 1)` the upper right.

Placement can be an ordinary Observable:

```julia
window = Observable((0.0, 10.0))
placement = Observable(T(0, 0) * U(1))
detail = mark(signal + coord(x = (limits = window,)))
fig = figure(signal + placement * detail)

story = Grafico.plan(sequence(
    to(window => (2.0, 3.0)),
    to(placement => T(0.55, 0.55) * U(0.4); duration = 1.4),
))
```

The zoom remains in the detail as it shrinks into the inset. Moving and resizing
retain the native Makie axes and plots without repeating the scientific analyses.
Makie measures the decorations and lays out the chart at its new size, keeping its
theme and text size. An ordinary host remains part of its parent's axis linking
and guide hiding; the placed chart keeps its independent coordinates.

`beside(mark(a), mark(b))` and `above(mark(a), mark(b))` also compose complete
charts. A diagram expands its initial frame to enclose charts beyond the unit
square, then keeps that frame fixed during playback. An overlay uses its host's
measured outer bounds, including the native decorations.

The current chart placement backend supports positive rectangular translation and
resizing of 2D layouts. It reports an error for whole-chart rotation, reflection,
or 3D layout placement. Ordinary Makie 3D plots remain recordable, and primitive
marks retain their affine transforms.

The executable [composition example](examples/recording/composition.jl) exports
native offline HTML and a vector still with the same `record` call as other figures.

## Observable inputs and panel composition

`data` accepts an `Observable` table or a named tuple with Observable columns.
Mappings may contain Observable selectors or transformations. Plot attributes
such as `visual(Lines; color=colour)` keep their Observable connections through
SpecApi compilation. Coordinate settings such as
`coord(x=(limits=window,))` update the axes without rerunning analyses.

```julia
rows = Observable((t=[0.0,1.0,2.0], I=[1.0,2.0,1.5]))
colour = Observable(:navy)
window = Observable((0.0,2.0))
curve = data(rows) * mapping(:t,:I) * visual(Lines; color=colour)
curve = curve + coord(x=(limits=window,))
comparison = Observable{Any}(curve)
fig = figure([curve comparison; nothing curve])
rows[] = (t=[0.0,1.0,2.0], I=[2.0,4.0,3.0])
colour[] = :crimson
window[] = (0.5,1.5)
```

Each panel compiles its own data-dependent description. Updating one child
does not reevaluate the analyses of static sibling panels. `nothing` reserves
an empty cell and creates no axis. Observable children can be replaced by new
declarations, including declarations with their own Observable inputs. An
Observable that changes between different declaration types or `nothing` needs
an appropriate element type, such as `Observable{Any}`, as in ordinary Makie use.

`spec` still returns a `Makie.GridLayoutSpec`: it snapshots data and mappings at
their current values while preserving live visual and axis settings. `figure`
connects future data and mapping updates and still returns a `Makie.Figure`.

## Composed motion

Motion descriptions target the ordinary Observables already used by a plot.
`to` changes one or more values with a smooth default transition. `along` gives
an explicit trajectory as a pure function of the captured start and local
progress. `sequence`, `together` and `stagger` compose motions; `retime` changes
a composition's duration, and `hold` leaves an interval without changes.

```julia
angle = Observable(0.0)
stretch = Observable(1.0)

motion = sequence(
    together(to(angle => π / 2), to(stretch => 1.5)),
    along(angle, (start, u) -> start + 0.25sinpi(8u); duration = 4),
    to(angle => 0.0, stretch => 1.0),
)
playback = Grafico.plan(motion)
Grafico.seek!(playback, 2.13)
```

`plan` captures starts and destinations once, resolves consecutive endpoints,
and rejects conflicting writes. `seek!` samples any time directly, including
backward seeks. It updates the existing Observables, so existing Grafico and
Makie figures keep their identity. A clock and a mouse can call the same runner.
`playback.time` reports the last sampled time; call `seek!` to change playback.
Native animations can drive any existing Observable value. Numeric values,
colours, tuples, compatible numeric arrays and rectangles interpolate. Other
values switch at the end of a `to` clip. `along` can return any accepted value.
All sampled source values and the playback time are installed before notifications,
so coupled values remain consistent. Notifications then follow channel order.

## Morphing complete charts

The returned Makie figure is the target when replacing a complete chart:

```julia
first_plot = data((; x, y = sin.(x))) * mapping(:x, :y) * visual(Lines)
next_plot = data((; x, y = cos.(x))) * mapping(:x, :y) *
    visual(Lines; color = Cycled(4), linewidth = 5)
fig = figure(first_plot)
playback = Grafico.plan(to(fig => next_plot; duration = 2))
```

Grafico interpolates corresponding layers' compatible data and attributes,
along with the axis limits. Makie resolves palette indices and omitted style
defaults in the figure's own theme. A matched panel keeps its native axis and
temporary plot while its data and appearance change. At the endpoint the figure displays the ordinary target plot
with its reactive bindings.

When a composition changes, Grafico matches panels by their plot kinds, data and
attributes using Makie's SpecAPI comparison. Layout order breaks ties between
indistinguishable panels. Matched panels move and resize into their destination
rectangles. New panels grow into the space opened by their neighbours and fade
in; removed panels shrink and fade out. Makie lays out the text and ticks at each
size, keeping font sizes in points.

Layers within a matched panel follow their declared order. Different plot kinds
or incompatible data shapes crossfade within that panel. Panels with incompatible
axis settings crossfade individually when other panels can be matched. Charts
with no matching panels crossfade completely. `to(fig => nothing)` fades out;
a figure starting at `nothing` fades in. Intermediate geometry is discarded when
a transition ends, so backward seeking does not accumulate plots.

An Observable child identifies a separately replaceable part of a composition:

```julia
child = Observable{Any}(first_plot)
fig = figure(child | comparison)
playback = Grafico.plan(to(child => next_plot))
```

Here `child` holds a whole plot declaration, while Observables in `data`, `mapping`,
`visual` and coordinate settings keep controlling their ordinary values. `Any`
lets a child hold different declaration types and temporary transition states.
Whole-figure authoring uses `figure(first_plot)` directly; Grafico keeps that
replaceable value internally.

`duration` and `ease` customize these defaults. When a story needs a specific
data correspondence or path, animate its ordinary data or attribute Observables
with `to` or `along`. The executable [morph example](examples/recording/morph.jl)
changes a curve's data and appearance, then introduces a second panel using the
same authoring calls and offline recorder.

## Showing how one plot is derived from another

`from` lets a plot introduce another plot made from the same observations:

```julia
readings = data((; time, current))
signal = readings * mapping(:time, :current) * visual(Lines)
distribution = readings * mapping(:current) * Grafico.histogram(direction = :x)
view = Observable{Any}(nothing)
fig = figure([view signal])

playback = Grafico.plan(to(view => distribution; from = signal))
```

The plan captures the observations at the clip's logical start. Temporary copies
leave the displayed signal and disappear when they arrive.
The histogram includes each observation only after arrival. Its bin edges and
axis limits stay fixed during the explanation. Counts and weights use Grafico's
ordinary histogram calculation. For a large dataset, the default explains the
first four observations individually before accelerating the rest.

Ordinary array views retain which readings supply a new plot. For example:

```julia
pairs = data((now = @view(current[1:end-1]), later = @view(current[2:end]))) *
    mapping(:now, :later) * visual(Scatter)
lag_view = Observable{Any}(nothing)
fig = figure([signal lag_view])
playback = Grafico.plan(to(lag_view => pairs; from = signal, duration = 16))
```

Here, two readings supply each dot's coordinates. The default highlights both
readings, moves copies to the respective axes, and joins them at the intersection.
`duration` controls the pace; `path = (a, b, u) -> (1-u)*a + u*b` gives straight
routes. Route points use the full figure's unit-square frame. Changes to the
layout or source camera update their projected positions.

Both examples use the same `to`, `sequence`, `together`, `retime`, and seekable
plan as ordinary attribute animation. Observation derivation currently supports
2D row positions and 1D count or weighted histograms. Source columns must be
reused directly or through array views; equal copies of an array do not identify
the same observations. Other statistics need an observation-membership rule. The executable
[derivation example](examples/recording/derivation.jl) produces both explanations
from a separate synthetic dataset.

## A figure that a document steps through

A document such as a Typst presentation can hold a figure and move it from one state to the next as
the reader steps through the document. Each state is a plot, named, and `save` writes the figure as
one self-contained HTML file:

```julia
using Grafico, WgpuMakie, CairoMakie

save("steps.html", :points => points, :fitted => fitted, :colored => colored)
```

Between two states the figure morphs, as `to(fig => plot)` does. Opened in a browser, the file shows
the figure with buttons and arrow keys that step through the states, and it needs no Julia and no
network. A page holds the figure as a `<grafico-figure>` element, takes the figure and its code from
the two scripts of the file, and drives it from JavaScript:

```js
const fig = document.querySelector("grafico-figure");
await fig.ready;
fig.seek(1.5);        // halfway from the second state to the third
fig.go("colored");    // move to a state at the recorded speed
```

The figure can also take part from the rest of the page. After `fig.bring("fitted", term)`, on the
way into `fitted`, a copy of the element `term`, such as a term of an equation, flies into the plot
and turns into the lines and points that `fitted` adds.

The file also holds a vector picture of each state, in SVG, for a printed version of the document.
The [steps example](examples/recording/steps.jl) saves three states of one plot. The figure is drawn
by WgpuMakie's WebAssembly viewer, which `lib/WgpuMakie/web/build.sh` builds.

## Recording a motion for an offline document

Makie's `record` accepts a Grafico `MotionPlan`:

```julia
using Grafico, WGLMakie, CairoMakie

# fig and playback are the existing Makie figure and Grafico plan.
record(fig, "story.html", playback; still = "final.svg")
```

The HTML contains WGLMakie and the recorded renderer state. It provides playback
and seeking in a retained WebGL canvas without a Julia process or network
connection. Recording includes camera and tick changes, layout, native recipe
geometry, and panels that appear later. `framerate=60` controls temporal sampling.
The selected still defaults to the end; `still_at` chooses another time.
CairoMakie writes the still as vector artwork. Export restores the figure's
previous Observable values. Other filename extensions use Makie's movie recorder.

Recorded playback reproduces the authored timeline. Free mathematical controls
need their computation exported as well. [`examples/offline`](examples/offline/README.md)
separately demonstrates compiled Julia motion and numerical dependencies,
including typed Observable values, Lines and Scatter renderer bindings, changing
data sizes, and pointer dragging. Its experimental compiler does not yet export
every Makie recipe, camera computation or event callback. Chart morphs match
panels by their contents and layers by order; correspondence between unrelated observations
needs an authored rule. Grafico owns both export paths; Tanim embeds the prepared
HTML and vector still and contains no Julia code.
