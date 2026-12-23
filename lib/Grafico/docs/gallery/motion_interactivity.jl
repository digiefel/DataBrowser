# # Interactivity, Animation & Export
#
# Building reactive figures, hover tooltips, widget controls, seekable animations, chart morphs,
# derived-plot transitions, and multi-state SVG exports.
#
# ## Reactive Figures and Hover Tooltips (`Inspector`)
#
# Wrapping data in `Observable` updates the figure in place. Adding `Inspector(:column, ...)`
# configures structured hover tooltips.
#
#-
using Grafico, CairoMakie
using Statistics: mean

images = get(ENV, "GRAFICO_README_IMAGES", pwd()) #hide
function animation(fig, playback, file; fps = 15) #hide
    seconds = Grafico.duration(playback) #hide
    times = range(0, seconds; length = max(2, round(Int, fps * seconds))) #hide
    seek = t -> Grafico.seek!(playback, t) #hide
    record(seek, fig, joinpath(images, file), times; framerate = fps) #hide
    nothing #hide
end #hide

cups = [
    (
        minute = t,
        temperature = round(20 + drop * exp(-rate * t) + 0.6sin(3t + drop); digits = 1),
        cup = cup,
    ) for (cup, drop, rate) in (("tea", 70.0, 0.08), ("coffee", 65.0, 0.05)) for t = 0:2:40
]

live_rows = Observable(cups[1:21])
live =
    data(live_rows) *
    mapping(:minute => "Minute", :temperature => "Temperature (°C)"; color = binned(:cup) => "Drink") *
    visual(ScatterLines) *
    Inspector(:cup, :minute, :temperature; title = "Cooling curve", digits = 3)

fig = Figure(live)
live_rows[] = cups
fig
#-
#
# ## Interactive Controls with `@manipulate`
#
# `@manipulate` turns numeric ranges into sliders, booleans into toggles, and collections into
# menus.
#
#-
@manipulate for freq = 1.0:0.5:4.0,
    damped in (true, false),
    color in [:teal, :crimson, :royalblue]

    x = range(0, 2π; length = 150)
    y = damped ? exp.(-0.35 .* x) .* sin.(freq .* x) : sin.(freq .* x)
    data((; x, y)) * mapping(:x => "x", :y => "y") * visual(Lines; color, linewidth = 2.2)
end
#-
#
# ## Composed Motion on Observables
#
# Combine `to`, `along`, `sequence`, `together`, `stagger`, and `hold` into a timeline, compile it
# once with `Grafico.plan`, and render or scrub with `Grafico.seek!`.
#
#-
phase = Observable(0.0)
amp = Observable(1.0)
x_wave = range(0, 2π; length = 160)
y_wave = @lift $amp .* sin.(2 .* x_wave .+ $phase)

wave_plot =
    data((; x = x_wave, y = y_wave)) *
    mapping(:x => "Phase (rad)", :y => "Amplitude") *
    visual(Lines; color = :steelblue, linewidth = 2.5) *
    Axes(y = (; limits = (-1.8, 1.8)))

fig = Figure(wave_plot)
playback = Grafico.plan(
    sequence(
        together(to(phase => 2π; duration = 1.6), to(amp => 1.5; duration = 0.8)),
        to(amp => 1.0; duration = 0.8),
    ),
)
animation(fig, playback, "wave_motion.gif") #hide
# ![Animated wave phase and amplitude](wave_motion.gif)
#-
#
# ## Morphing Between Complete Charts
#
# `to(fig => target_plot)` interpolates compatible data, attributes, and axis limits across matched
# panels and layers.
#
#-
x = range(0, 2π; length = 100)
sine_plot = data((; x, y = sin.(x))) * mapping(:x => "x", :y => "y") * visual(Lines)
cosine_plot =
    data((; x, y = cos.(x))) *
    mapping(:x => "x", :y => "y") *
    visual(Lines; color = Cycled(4), linewidth = 4)

fig = Figure(sine_plot)
playback = Grafico.plan(
    sequence(
        to(fig => cosine_plot; duration = 1.5),
        hold(0.4),
        to(fig => sine_plot; duration = 1.5),
    ),
)
animation(fig, playback, "chart_morph.gif") #hide
# ![Sine curve morphing smoothly into cosine and back](chart_morph.gif)
#-
#
# ## Derived-Plot Animation with `from`
#
# Passing `from = source_plot` animates individual observations moving from a displayed series into
# a histogram built from the exact same column.
#
#-
time = collect(0.0:0.25:10.0)
level = sin.(time) .+ 0.3 .* cos.(3 .* time)
tide = data((; time, level))
source = tide * mapping(:time => "Time", :level => "Level") * visual(Lines)
hist = tide * mapping(:level => "Level") * visual(Hist; direction = :x)
view = Observable{Any}(nothing)
fig = Figure(Graphic([view source]))

playback = Grafico.plan(to(view => hist; from = source, duration = 4.0))
animation(fig, playback, "derived_hist.gif") #hide
# ![Observations moving from a time series into histogram bins](derived_hist.gif)
#-
#
# ## Multi-State SVG Export
#
# `save("file.svg", :state1 => plot1, :state2 => plot2)` writes named states sharing stable
# `data-name` group attributes into a single SVG file (no Julia runtime needed to view it).
#
#-
plain = @plot data(cups) * mapping(
    :minute => "Minute",
    :temperature => "Temperature (°C)";
    color = binned(:cup) => "Drink",
) begin
    visual(Scatter)
end

with_means = @plot data(cups) * mapping(
    :minute => "Minute",
    :temperature => "Temperature (°C)";
    color = binned(:cup) => "Drink",
) begin
    visual(Scatter)
    m = apply(:temperature => mean)
    mapping(y = m.temperature) * visual(HLines; linestyle = :dash)
end

save("cooling_states.svg", :points => plain, :means => with_means)
svg = read("cooling_states.svg", String)
states = [match(r"\"([^\"]*)\"", part)[1] for part in split(svg, "data-state=")[2:end]]
println("Saved states: ", join(states, ", "))
rm("cooling_states.svg"; force = true) #hide
#-
