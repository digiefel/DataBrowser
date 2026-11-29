# Recording and printing sample the same plan without changing the author's
# current state, including when rendering or saving fails.
function _with_motion_state(f, planned::MotionPlan)
    originals = [_motion_copy(channel.observable[]) for channel in planned.channels]
    old_time = planned.time[]
    try
        f()
    finally
        for (channel, value) in zip(planned.channels, originals)
            Makie.Observables.setexcludinghandlers!(channel.observable, value)
        end
        Makie.Observables.setexcludinghandlers!(planned.time, old_time)
        foreach(channel -> notify(channel.observable), planned.channels)
        notify(planned.time)
    end
end

"""
    record(figure, path, playback::MotionPlan; framerate = 30)

Record a planned motion of `figure` as a self-contained HTML page that moves from the start of the
motion, the state `start`, to its end, the state `end`. The page is the one [`save`](@ref) writes for
a figure that steps through states, drawn by the web backend that is loaded, and it holds a vector
picture of both states for printed output. The figure and source Observables return to their
previous state afterwards.
"""
function Makie.record(figure::Makie.Figure, path::AbstractString, planned::MotionPlan; framerate = 30)
    lowercase(splitext(path)[2]) == ".html" || throw(ArgumentError(
        "Grafico records a motion as an HTML page: give a path that ends in .html."))
    size = Tuple(round.(Int, Makie.widths(figure.scene.viewport[])))
    _with_motion_state(planned) do
        seek!(planned, 0)
        _write_page(path, figure, :start, [:end => () -> planned]; size, framerate)
    end
end
