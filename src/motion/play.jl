# ── Playing a timeline ──
#
# `display` moves a timeline forward as time passes. At each refresh of the screen, `step!` finds the present time of the timeline and does one of
# two things:
#
#     timeline       0 s ─────────── 1 s ─────────── 2 s ─────────── 3 s
#     changes        │ angle => π/2  │  fig => plot  │  angle => 0   │
#                    │               │               │               │
#     Observables    `seek!` at      `seek!` to 2 s  `seek!` at
#                    each refresh    at once         each refresh
#     picture        as Observables  the viewer      as Observables
#                                    plays the change
#
# A viewer that can turn a figure into its next version by itself, as WgpuMakie's viewer in Julia does, plays the change of a whole plot. It then
# runs smoothly also while Julia computes. All else goes through Julia: only the Observables know what a figure shows for `angle = 1.2`.

"""
    display(timeline::Timeline)

Play a timeline in the open window of its figure, from its present time to its end. The REPL does this with a timeline that is the value of an
input. Here, the timeline is that of an edit of a figure:

```julia-repl
julia> fig = Figure(@plot data((x = 1:10, y = sin.(1:10))) * mapping(:x, :y) * visual(Scatter; markersize = 10))

julia> source = Grafico.graphic(fig);

julia> source[] = Grafico.set_visual(source[], 1, :markersize, 40);

julia> timeline = Grafico.timeline(fig)     # at its end, so nothing is left to play
Timeline(1 change from 0.0 to 1.0 s, now at 1.0 s)

julia> Grafico.seek!(timeline, 0)           # the figure before the edit

julia> timeline                             # the markers grow for a second
```

Julia goes on meanwhile, and `timeline.time` follows the present time. A [`Grafico.seek!`](@ref) stops the timeline, and to display it again goes
on from there. If no figure of Grafico has an open window, for example with CairoMakie, `display` prints the timeline.

If the change is that of a whole plot, WgpuMakie's viewer in Julia plays it by itself, and the Observables have their last values from its start.
"""
function Base.display(timeline::Timeline)
    window = find_window(timeline)
    is_done = timeline.time[] >= timeline.stop
    is_done || window === nothing || return play!(timeline, window)
    return invoke(display, Tuple{Any}, timeline)
end

# The scenes of the figures that `Figure(plot)` has made and that still exist, each with what the figure knows of its plot.
const FIGURES = WeakKeyDict{Makie.Scene, WeakRef}()

# The scene of a figure with an open window, best one that shows a plot of the timeline.
function find_window(timeline::Timeline)
    scenes = filter(isopen, collect(keys(FIGURES)))
    is_shown(scene) = any(channel -> shows_plot(FIGURES[scene].value, channel.observable), timeline.channels)
    is_current(scene) = Makie.current_figure() !== nothing && Makie.current_figure().scene === scene
    for is_right in (is_shown, is_current, _ -> true)
        i = findfirst(is_right, scenes)
        i === nothing || return scenes[i]
    end
    return nothing
end

# Any window tells when the screen refreshes, so it need not be the one with the figure that changes.
function play!(timeline::Timeline, window::Makie.Scene)
    stop_playing!(timeline)
    playing = timeline.playing = Playing(timeline)
    playing.ticks = Makie.Observables.on(_ -> step!(playing), Makie.events(window).tick)
    ## If the user can't see the window, it doesn't tell.
    playing.timer = Timer(_ -> time() - playing.stepped < LONGEST_STEP || step!(playing), 0; interval = LONGEST_STEP)
    return
end

# The longest time between two steps, in seconds.
const LONGEST_STEP = 1 / 30

mutable struct Playing
    const timeline::Timeline
    # The time of the timeline at the first step, and when that was.
    const from::Float64
    began::Float64
    # When the last step was, and whether one is under way.
    stepped::Float64
    is_stepping::Bool
    # Until this time of the timeline, a viewer plays the change, and `finish` ends it: see `VIEWER`. If no viewer can play it, that is `nothing`.
    until::Float64
    finish::Any
    ticks::Any
    timer::Any
end
Playing(timeline::Timeline) = Playing(timeline, timeline.time[], NaN, 0.0, false, -Inf, nothing, nothing, nothing)

function stop_playing!(timeline::Timeline)
    playing = timeline.playing
    playing === nothing && return
    timeline.playing = nothing
    playing.ticks === nothing || Makie.Observables.off(playing.ticks)
    playing.timer === nothing || close(playing.timer)
    ## The viewer has the end of the change already, and the Observables too. Now both get what shows at the present time.
    now = timeline.time[]
    playing.finish === nothing || now >= playing.until || playing.finish(() -> publish!(timeline, now, now))
    return
end

function step!(playing::Playing)
    timeline = playing.timeline
    (timeline.playing !== playing || playing.is_stepping) && return
    playing.is_stepping = true
    try
        now = isnan(playing.began) ? playing.from : min(playing.from + time() - playing.began, timeline.stop)
        ## The first use of a kind of plot in a Julia can compile for seconds. The timeline stands still meanwhile, or nobody would see it play.
        step = @timed show!(playing, now)
        ## The first step builds what the others only change, so the time runs from its end.
        playing.began = isnan(playing.began) ? time() : playing.began + compiling(step)
        now < timeline.stop || stop_playing!(timeline)
    catch
        stop_playing!(timeline)
        rethrow()
    finally
        playing.stepped = time()
        playing.is_stepping = false
    end
    return
end

# How long Julia compiled in what `@timed` measured. It also counts what other tasks compile, which can be longer than the measured time.
compiling(measured) = min(measured.compile_time, measured.time)

# Show the timeline at the time `now`.
function show!(playing, now)
    now < playing.until || show_change!(playing, now)
    is_in_viewer = playing.finish !== nothing && now < playing.until
    return publish!(playing.timeline, is_in_viewer ? nothing : now, now)
end

# If the next change is that of a whole plot, let a viewer play it.
function show_change!(playing, now)
    timeline = playing.timeline
    playing.finish = nothing
    change = change_of_a_plot(timeline, now)
    change === nothing && return
    (; observable, segment) = change
    playing.until = segment.stop
    ## If the timeline goes on from between two plots, the viewer can't tell which parts of the figure belong together.
    timeline.time[] > segment.start && return
    publish!(timeline, segment.start, now)
    change! = () -> publish!(timeline, segment.stop, now)
    building = @timed VIEWER[](change!, observable, segment.stop - now, segment.curve.ease)
    playing.finish = building.value
    ## The viewer begins when Julia has changed the figure, so the time stands still until then. `step!` adds the time of compiling.
    playing.finish === nothing || (playing.began += building.time - compiling(building))
    return
end

# The change of a whole plot at a time, if nothing else changes until its end.
function change_of_a_plot(timeline::Timeline, now)
    found = nothing
    for channel in timeline.channels, segment in channel.segments
        segment.start <= now < segment.stop && segment.curve isa _ChartCurve || continue
        found = (; channel.observable, segment)
    end
    found === nothing && return nothing
    stop = found.segment.stop
    is_alone = all(timeline.channels) do channel
        all(s -> s === found.segment || s.stop <= now || s.start > stop || s.start == stop < s.stop, channel.segments)
    end
    return is_alone ? found : nothing
end

# What a viewer sets when it can play the change of a plot by itself: `(change!, plot, seconds, ease) -> finish`. If a window shows a figure of the
# Observable `plot`, the function calls `change!()`, lets the window turn into the changed figure within `seconds`, and returns a function that
# ends this early: `finish(change!)` calls `change!()`, and lets the window show the figure at once. If no window can play it, `finish` is `nothing`.
const VIEWER = Ref{Any}((change!, plot, seconds, ease) -> nothing)

# Whether a figure shows the plot of an Observable, whole or as a part.
shows_plot(figure::Makie.Figure, plot) = haskey(figure.attributes, :_grafico_compilation) && shows_plot(_figure_compilation(figure), plot)
shows_plot(compiled::_CompiledPlot, plot) = any(node -> node.declaration === plot, _compiled_nodes(compiled))
shows_plot(::Nothing, plot) = false
