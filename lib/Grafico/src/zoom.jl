# Zooming a panel with several Makie axes. Makie gives a scroll, a drag or a reset to one of the axes that
# lie over each other, so each interaction of these axes is wrapped in one that does the same to all of
# them: after a zoom into the upper half of the panel, each axis shows the upper half of its own limits.
# An axis keeps its limits if it locks them: `zoomlock` for a scroll, `rectzoom` for a drag, `panlock` for a pan.

# The hook that connects the Makie axes of one panel, once Makie has made all `count` of them.
struct ZoomTogether <: Function
    count::Int
    axes::WeakKeyDict{Any,Vector{Axis}}
end
ZoomTogether(count::Int) = ZoomTogether(count, WeakKeyDict{Any,Vector{Axis}}())

function (hook::ZoomTogether)(axis::Axis)
    axes = get!(() -> Axis[], hook.axes, get_layout(axis))
    axis in axes || push!(axes, axis)
    length(axes) == hook.count || return nothing
    for each in axes, (name, (active, action)) in collect(pairs(each.interactions))
        each.interactions[name] = (active, PanelInteraction(action isa PanelInteraction ? action.action : action, axes))
    end
    return nothing
end

struct PanelInteraction
    action::Any
    axes::Vector{Axis}
end

# The settings that lock the x and y axis for an interaction, and the value that locks.
axis_locks(::Makie.ScrollZoom) = (:xzoomlock, :yzoomlock), true
axis_locks(::Makie.DragPan) = (:xpanlock, :ypanlock), true
axis_locks(::Makie.RectangleZoom) = (:xrectzoom, :yrectzoom), false
axis_locks(_) = nothing, nothing

# The limits of `axis` where its scales place them, such as (0, 3) for (1, 1000) on a `log10` axis.
scaled_limits(axis::Axis) = Makie.apply_transform((axis.xscale[], axis.yscale[]), axis.targetlimits[])

function Makie.process_interaction(panel::PanelInteraction, event, axis::Axis)
    ## Makie keeps axes for reuse, so some may have left this panel since.
    place(other) = (content = other.layoutobservables.gridcontent[]; content === nothing ? nothing : (content.parent, content.span))
    axes = filter(other -> place(other) == place(axis), panel.axes)
    locks, locked = axis_locks(panel.action)
    if locks === nothing
        consumed = Makie.process_interaction(panel.action, event, axis)
        panel.action isa Makie.LimitReset && consumed.x && foreach(other -> other === axis || Makie.reset_limits!(other), axes)
        return consumed
    end
    before = [scaled_limits(other) for other in axes]
    is_locked(other) = [getproperty(other, lock)[] === locked for lock in locks]
    ## Unlock this axis for the zoom, so that the others can follow it.
    own = is_locked(axis)
    foreach((lock, was) -> was && (getproperty(axis, lock)[] = !locked), locks, own)
    consumed = try
        Makie.process_interaction(panel.action, event, axis)
    finally
        foreach((lock, was) -> was && (getproperty(axis, lock)[] = locked), locks, own)
    end
    from, to = before[findfirst(other -> other === axis, axes)], scaled_limits(axis)
    from == to && return consumed
    ## The part of the panel that shows now, from 0 to 1 in x and in y, with (0, 0) at the lower left.
    low = (to.origin .- from.origin) ./ from.widths
    high = low .+ to.widths ./ from.widths
    flip(other, low, high) = begin
        reversed = Makie.Vec(other.xreversed[], other.yreversed[])
        ifelse.(reversed, 1 .- high, low), ifelse.(reversed, 1 .- low, high)
    end
    low, high = flip(axis, low, high)
    for (other, limits) in zip(axes, before)
        a, b = flip(other, low, high)
        kept = Makie.Vec(is_locked(other)...)
        a, b = ifelse.(kept, 0.0, a), ifelse.(kept, 1.0, b)
        shown = Makie.Rect2d(limits.origin .+ a .* limits.widths, (b .- a) .* limits.widths)
        inverse = Makie.inverse_transform((other.xscale[], other.yscale[]))
        other.targetlimits[] = Makie.apply_transform(inverse, shown)
    end
    return consumed
end
# Makie has methods for a key press and any interaction, which would be as specific as the one above.
Makie.process_interaction(panel::PanelInteraction, event::Makie.KeysEvent, axis::Axis) =
    invoke(Makie.process_interaction, Tuple{PanelInteraction,Any,Axis}, panel, event, axis)
