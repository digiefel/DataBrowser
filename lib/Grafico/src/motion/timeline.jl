struct _MotionSegment
    start::Float64
    stop::Float64
    initial::Any
    target::Any
    curve::Any
    ease::Any
    path::Tuple
end

struct _MotionChannel
    observable::Makie.Observable
    initial::Any
    segments::Vector{_MotionSegment}
end

"""
    Timeline

The values of Observables over time: for each Observable its first value, and each change with its
start, its end and the value after it. An animation is a `Timeline`, which [`Grafico.plan`](@ref)
makes from a motion, and so are the edits of a figure, which [`Grafico.timeline`](@ref) returns.

`Grafico.seek!(timeline, seconds)` gives each Observable its value at that time, and
[`display(timeline)`](@ref Base.display(::Timeline)) does so as time passes. The Observable `timeline.time` holds the time.
`push!(timeline, motion)` adds a motion at the end.
[`Grafico.previous_step`](@ref) and [`Grafico.next_step`](@ref) give the times of the changes.
"""
mutable struct Timeline
    const channels::Vector{_MotionChannel}
    start::Float64
    stop::Float64
    const time::Makie.Observable{Float64}
    # What `display` keeps while the timeline plays, or `nothing`.
    playing::Any
end
Timeline(channels, start, stop, time) = Timeline(channels, start, stop, time, nothing)
Timeline() = Timeline(_MotionChannel[], 0.0, 0.0, Makie.Observable(0.0))

duration(timeline::Timeline) = timeline.stop - timeline.start

function Base.show(io::IO, timeline::Timeline)
    changes = sum(channel -> count(s -> s.stop > s.start, channel.segments), timeline.channels; init = 0)
    print(io, "Timeline(", changes, changes == 1 ? " change" : " changes", " from ", timeline.start, " to ",
          timeline.stop, " s, now at ", timeline.time[], timeline.playing === nothing ? " s)" : " s, playing)")
end

function _motion_flatten!(out, motion::_ToMotion, start, scale, path)
    for (i, (observable, target)) in enumerate(motion.changes)
        push!(out, (; observable, target, curve = nothing, ease = motion.ease,
                     start, stop = start + scale * motion.seconds,
                     path = (path..., (:parallel, i))))
    end
end

function _motion_flatten!(out, motion::_AlongMotion, start, scale, path)
    push!(out, (; observable = motion.observable, target = nothing,
                 curve = motion.path, ease = identity,
                 start, stop = start + scale * motion.seconds, path))
end

_motion_flatten!(out, ::_HoldMotion, start, scale, path) = nothing

function _motion_flatten!(out, motion::_SequenceMotion, start, scale, path)
    cursor = start
    for (i, child) in enumerate(motion.children)
        _motion_flatten!(out, child, cursor, scale, (path..., (:sequence, i)))
        cursor += scale * duration(child)
    end
end

function _motion_flatten!(out, motion::_TogetherMotion, start, scale, path)
    for (i, child) in enumerate(motion.children)
        _motion_flatten!(out, child, start, scale, (path..., (:parallel, i)))
    end
end

function _motion_flatten!(out, motion::_StaggerMotion, start, scale, path)
    for (i, child) in enumerate(motion.children)
        _motion_flatten!(out, child, start + scale * (i - 1) * motion.gap, scale,
                         (path..., (:parallel, i)))
    end
end

function _motion_flatten!(out, motion::_RetimedMotion, start, scale, path)
    _motion_flatten!(out, motion.child, start,
                     scale * motion.seconds / duration(motion.child), path)
end

# A serial ancestor establishes the order of coincident zero-duration writes.
function _motion_precedes(a::Tuple, b::Tuple)
    for (left, right) in zip(a, b)
        left == right && continue
        return first(left) === :sequence && first(right) === :sequence && last(left) < last(right)
    end
    false
end

_motion_typed_value(observable, value) = _motion_copy(convert(eltype(observable), value))

"""
    Grafico.plan(motion) -> Timeline

Capture starting values and compile a motion without changing its Observables.
Planning resolves consecutive endpoints and rejects conflicting writes before
playback. Keep the returned [`Timeline`](@ref) for playback or dragging;
`Grafico.seek!(timeline, seconds)` samples it directly at any time.
"""
plan(motion::Motion) = push!(Timeline(), motion)

"""
    push!(timeline::Timeline, motion)

Add a motion at the end of a timeline, without changing its Observables. An Observable that the
timeline already changes starts from its last value there.
"""
Base.push!(timeline::Timeline, motion::Motion) = _append!(timeline, motion)

# A figure's edits are appended with `live = true`. Each edit then keeps the plots before and after it
# without a copy of their data, and a plot whose Observable can't hold a morph changes at once.
function _append!(timeline::Timeline, motion::Motion; live = false)
    ## What follows works on a copy, so a motion that is rejected leaves the timeline as it was.
    longer = Timeline([_MotionChannel(c.observable, c.initial, copy(c.segments)) for c in timeline.channels],
                      timeline.start, timeline.stop + duration(motion), timeline.time)
    channels = longer.channels
    ## Each motion of a timeline comes after those added before it.
    place = 1 + maximum((last(first(s.path)) for c in channels for s in c.segments); init = 0)
    leaves = Any[]
    _motion_flatten!(leaves, motion, timeline.stop, 1.0, ((:sequence, place),))
    sort!(leaves; by = leaf -> leaf.start, alg = Base.Sort.MergeSort)
    added = _MotionSegment[]
    for leaf in leaves
        observable = leaf.observable
        channel = _follow!(longer, observable)
        previous = isempty(channel.segments) ? nothing : last(channel.segments)
        if previous !== nothing
            overlapping = leaf.start < previous.stop
            ambiguous = leaf.start == previous.start == previous.stop &&
                        !_motion_precedes(previous.path, leaf.path)
            (overlapping || ambiguous) &&
                throw(ArgumentError("Concurrent motions write the same Observable."))
        end
        start_value = previous === nothing ? channel.initial : previous.target
        curve, ease = leaf.curve, leaf.ease
        if curve === nothing
            target = _motion_typed_value(observable, leaf.target)
            if leaf.stop > leaf.start
                curve = _can_morph_charts(start_value, target) ?
                    (live && !(_MorphedPlot <: eltype(observable)) ? nothing : _chart_curve(observable, start_value, target, ease)) :
                    _motion_curve(start_value, target, ease)
                curve === nothing || (ease = identity)
            end
        else
            _motion_typed_value(observable, leaf.curve(start_value, 0.0))
            target = _motion_typed_value(observable, leaf.curve(start_value, 1.0))
        end
        push!(channel.segments, _MotionSegment(leaf.start, leaf.stop, start_value, target,
                                              curve, ease, leaf.path))
        push!(added, last(channel.segments))
    end
    live || _capture_derivations!(longer, added)
    copy!(timeline.channels, longer.channels)
    timeline.stop = longer.stop
    timeline
end

# A function `(start, u) -> value` for a change that needs more than the mix of two values, such as a
# move of blocks in a layout, or `nothing`.
_motion_curve(start, target, ease) = nothing

# The channel of an Observable, a new one if the timeline has none.
function _follow!(timeline::Timeline, observable::Makie.Observable)
    i = findfirst(channel -> channel.observable === observable, timeline.channels)
    i === nothing || return timeline.channels[i]
    push!(timeline.channels, _MotionChannel(observable, _motion_copy(observable[]), _MotionSegment[]))
    return last(timeline.channels)
end

# ── Steps ──

"""
    Grafico.previous_step(timeline) -> Union{Nothing,Float64}
    Grafico.next_step(timeline) -> Union{Nothing,Float64}

The time before the last change that has started, and the time after the next one that has not ended.
They are `nothing` when there is no such change. In the timeline of a figure's edits, this moves back
before the last edit:

```julia
history = Grafico.timeline(fig)
Grafico.seek!(history, Grafico.previous_step(history))
```
"""
function previous_step(timeline::Timeline)
    starts = [s.start for c in timeline.channels for s in c.segments if s.start < timeline.time[]]
    isempty(starts) ? nothing : maximum(starts)
end
@doc (@doc previous_step) function next_step(timeline::Timeline)
    stops = [s.stop for c in timeline.channels for s in c.segments if s.stop > timeline.time[]]
    isempty(stops) ? nothing : minimum(stops)
end

_is_between_steps(timeline::Timeline) =
    any(s -> s.start < timeline.time[] < s.stop, s for c in timeline.channels for s in c.segments)

# Remove the changes after `time`, which lies at the end of a step.
function _cut!(timeline::Timeline, time)
    foreach(channel -> filter!(s -> s.stop <= time, channel.segments), timeline.channels)
    timeline.stop = time
    timeline
end

# Remove the changes before `time`, so that the timeline starts there.
function _forget!(timeline::Timeline, time)
    map!(timeline.channels, timeline.channels) do channel
        _MotionChannel(channel.observable, _motion_value(channel, time), filter(s -> s.stop > time, channel.segments))
    end
    timeline.start = time
    timeline
end

function _motion_value(channel::_MotionChannel, time)
    current = channel.initial
    for segment in channel.segments
        time < segment.start && break
        if time < segment.stop
            progress = (time - segment.start) / (segment.stop - segment.start)
            current = segment.curve === nothing ?
                _motion_mix(segment.initial, segment.target, segment.ease(progress)) :
                segment.curve(segment.initial, progress)
            break
        end
        current = segment.target
    end
    _motion_typed_value(channel.observable, current)
end

# The timeline whose `seek!` changes an Observable now. The editor of a figure uses it to tell an
# animation from a plot that code sets.
const PLAYED = Base.ScopedValues.ScopedValue{Any}(nothing)

"""
    Grafico.seek!(timeline, seconds)

Evaluate a timeline directly and publish its values to the existing
Observables. Finite times are clamped to the timeline's interval. All channel values
are computed before publication, so evaluation does not read an earlier frame.
The sampled values and the timeline's `time` are installed before notifications,
so a listener sees a consistent set of source values. Notifications are then
delivered in channel order, followed by the clock. A timeline that plays stops.
"""
function seek!(timeline::Timeline, seconds::Real)
    isfinite(seconds) || throw(ArgumentError("Time must be finite."))
    stop_playing!(timeline)
    time = clamp(Float64(seconds), timeline.start, timeline.stop)
    publish!(timeline, time, time)
    return
end

# Give the Observables their values at a time, or leave them if it is `nothing`, and let `timeline.time` be `now`.
function publish!(timeline, time, now)
    channels = time === nothing ? _MotionChannel[] : timeline.channels
    values = [_motion_value(channel, time) for channel in channels]
    changed = Makie.Observable[]
    for (channel, value) in zip(channels, values)
        observable = channel.observable
        isequal(observable[], value) && continue
        Makie.Observables.setexcludinghandlers!(observable, value)
        push!(changed, observable)
    end
    if !isequal(timeline.time[], now)
        Makie.Observables.setexcludinghandlers!(timeline.time, now)
        push!(changed, timeline.time)
    end
    Base.ScopedValues.@with PLAYED => timeline foreach(notify, changed)
    return
end
