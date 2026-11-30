# A completed chart is a leaf in the graphic algebra. Keep its placement apart
# from its scientific declaration so moving it does not repeat the analysis.
struct _PlotMark{P,T} <: AbstractMark
    plot::P
    placement::T
end

struct _MovingMark{T,M<:AbstractMark} <: AbstractMark
    placement::T
    child::M
end

struct _PlotOverlay{P,M<:AbstractMark} <: _SpatialPlot
    base::P
    graphic::M
end

_identity_placement(::Any) = false
_identity_placement(t::MarkTransform) =
    t.a == t.d == 1 && iszero(t.b) && iszero(t.c) &&
    iszero(t.tx) && iszero(t.ty) && isempty(t.style)
_compose_placement(a, b) = _identity_placement(a) ? b :
    _identity_placement(b) ? a : _lift_call(*, a, b)

_contains_plot(::_PlotMark) = true
_contains_plot(m::_MovingMark) = _contains_plot(m.child)

Base.:*(placement::MarkTransform, m::_PlotMark) =
    _PlotMark(m.plot, _compose_placement(placement, m.placement))
Base.:*(placement::MarkTransform, m::_MovingMark) =
    _MovingMark(_compose_placement(placement, m.placement), m.child)
Base.:*(placement::Makie.Observable{<:MarkTransform}, m::AbstractMark) =
    _MovingMark(placement, m)

"""
    T(x, y) * U(w, h) * plot

Place a whole plot, including its axes and guides, as a mark: its outer rectangle takes this place
in a unit-square frame. In `base + T(x, y) * U(w, h) * plot`, the frame encloses the axes and
decorations of `base`. In `T(0, 0) * a + T(x, y) * U(w, h) * b`, it is the frame of the figure. When
marks reach beyond the unit square, the frame first expands to enclose them, then stays fixed while
they move. `plot` can also be an `Observable` that holds a plot.

`*` goes from left to right, so a plot written in place needs parentheses:
`T(0.5, 0.5) * U(0.4) * (data(df) * mapping(:x, :y) * visual(Lines))`.

The placement can be an `Observable`, such as `Observable(T(0, 0) * U(1))`. Changing it moves and
resizes the plot without repeating its analyses. Makie lays out the plot again at its new size and
keeps its theme and text size.

A plot can be moved and resized by positive factors, and only when its axes are 2D: rotating or
reflecting a plot, and placing 3D axes, raise an error.
"""
Base.:*(placement::MarkTransform, plot::Union{WholePlot,Makie.Observable}) = _PlotMark(plot, placement)
Base.:*(placement::Makie.Observable{<:MarkTransform}, plot::Union{WholePlot,Makie.Observable}) =
    _MovingMark(placement, MarkTransform() * plot)

primitives(m::_MovingMark) = primitives(_unobserve(m.placement) * m.child)

function _transformed_bounds(placement, bounds)
    points = [apply_point(_unobserve(placement), x, y)
              for x in (bounds.xmin, bounds.xmax), y in (bounds.ymin, bounds.ymax)]
    (; xmin = minimum(first, points), xmax = maximum(first, points),
       ymin = minimum(last, points), ymax = maximum(last, points))
end

boundingbox(m::_PlotMark) = _transformed_bounds(m.placement, (; xmin=0., xmax=1., ymin=0., ymax=1.))
boundingbox(m::_MovingMark) = _transformed_bounds(m.placement, boundingbox(m.child))

_hasobs(m::_PlotMark) = _hasobs((m.plot, m.placement))
_hasobs(m::_MovingMark) = _hasobs((m.child, m.placement))
_hasobs(m::CompositeMark) = any(_hasobs, m.marks)
_sources!(out, m::_MovingMark) = (_sources!(out, m.placement); _sources!(out, m.child); out)
_sources!(out, m::CompositeMark) = (foreach(child -> _sources!(out, child), m.marks); out)
_snapshot(m::_MovingMark) = _unobserve(m.placement) * _snapshot(m.child)
_snapshot(m::CompositeMark) = CompositeMark(AbstractMark[_snapshot(child) for child in m.marks])

Base.:+(plot::Makie.Observable, m::AbstractMark) =
    _contains_plot(m) ? _PlotOverlay(plot, m) : _lift_call(+, plot, m)
function Base.:+(m::AbstractMark, plot::Graphic)
    _contains_plot(m) && return m + MarkTransform() * plot
    return Accessors.@set plot.lines = [PlotLine(InputLine(m, nothing, ()), Symbol[], true); plot.lines]
end
Base.:+(m::AbstractMark, plot::Makie.Observable) =
    _contains_plot(m) ? m + MarkTransform() * plot : _lift_call((value, annotation) -> annotation + value, plot, m)
Base.:+(plot::_PlotOverlay, m::AbstractMark) = _PlotOverlay(plot.base, plot.graphic + m)
Base.:+(m::AbstractMark, plot::_PlotOverlay) = m + MarkTransform() * plot
Base.:+(plot::Union{ComposedFigure,Makie.GridLayoutSpec}, m::AbstractMark) = _PlotOverlay(plot, m)

# Lower graphic leaves only after retaining the transform tree. The same chart
# declaration used twice gets two native instances, with independent layouts.
function _graphic_leaves!(leaves, m::CompositeMark, placement)
    foreach(child -> _graphic_leaves!(leaves, child, placement), m.marks)
    leaves
end
function _graphic_leaves!(leaves, m::_MovingMark, placement)
    _graphic_leaves!(leaves, m.child, _compose_placement(placement, m.placement))
end
function _graphic_leaves!(leaves, m::_PlotMark, placement)
    push!(leaves, (m.plot, _compose_placement(placement, m.placement), true))
    leaves
end
function _graphic_leaves!(leaves, m::PrimitiveMark, placement)
    # An annotation's coordinates belong to the same unit-square graphic frame.
    # Its native axis is transparent and has no guides.
    layer = _lift_call(placement) do value
        S.GridLayout([(1, 1) => S.Axis(; plots = mark_plotspecs(value * m),
            limits = (0, 1, 0, 1), backgroundcolor = :transparent,
            xgridvisible = false, ygridvisible = false,
            xticksvisible = false, yticksvisible = false,
            xticklabelsvisible = false, yticklabelsvisible = false,
            xlabelvisible = false, ylabelvisible = false,
            leftspinevisible = false, rightspinevisible = false,
            topspinevisible = false, bottomspinevisible = false)])
    end
    push!(leaves, (layer, MarkTransform(), false))
    leaves
end
function _graphic_leaves(m; fit = true)
    placement = MarkTransform()
    if fit
        bounds = boundingbox(m)
        left, right = min(0., bounds.xmin), max(1., bounds.xmax)
        bottom, top = min(0., bounds.ymin), max(1., bounds.ymax)
        placement = U(1 / (right - left), 1 / (top - bottom)) * T(-left, -bottom)
    end
    _graphic_leaves!(Tuple[], m, placement)
end

function _spatial_spec(m, args...; options...)
    frames = [_frame_spec(child_spec(plot, args...; options...), placement, i; backdrop)
              for (i, (plot, placement, backdrop)) in enumerate(_graphic_leaves(m))]
    S.GridLayout([(1, 1) => frame for frame in frames])
end

function _compile_graphic(m, args...; depth = 0, reference = nothing, fit = true, options...)
    children = _CompiledPlot[]
    frames = Makie.BlockSpec[]
    for (i, (plot, placement, backdrop)) in enumerate(_graphic_leaves(m; fit))
        child = _compile_plot(plot, args...; options...)
        push!(children, child)
        push!(frames, _frame_spec(child.specification, placement, depth + i;
                                 backdrop, reference, compilation = child))
    end
    node = _CompiledPlot(S.GridLayout([(1, 1) => frame for frame in frames]); declaration = m)
    node.children = children
    node
end

function _compile_plot(m::Union{_PlotMark,_MovingMark,CompositeMark}, args...; options...)
    _contains_plot(m) ? _compile_graphic(m, args...; options...) :
        _compile_plain_plot(m, args...; options...)
end

function _overlay_grid(base, graphic)
    S.GridLayout([base.content; graphic.content];
        base.colsizes, base.rowsizes, base.colgaps, base.rowgaps,
        base.alignmode, base.tellheight, base.tellwidth, base.halign, base.valign,
        base.xaxislinks, base.yaxislinks)
end

function _compile_plot(overlay::_PlotOverlay, args...; options...)
    base = _compile_plot(overlay.base, args...; options...)
    # Keep a native reference to the host's measured outer bounds. The frame
    # follows later layout changes, including guides hidden by a parent layout.
    reference = Makie.Observable{Any}(nothing)
    graphic = _compile_graphic(overlay.graphic, args...; reference, fit = false, options...)
    assemble() = _overlay_grid(_host_spec(base.specification[], reference), graphic.specification[])
    node = _CompiledPlot(assemble(); declaration = overlay)
    node.children = [base, graphic]
    weak = WeakRef(node)
    push!(node.forwarding, Makie.on(base.specification) do _
        current = weak.value
        current === nothing || (current.specification[] = assemble())
    end)
    node
end

spec(overlay::_PlotOverlay, args...; options...) = _compile_plot(overlay, args...; options...).specification[]
figure(overlay::_PlotOverlay, args...; figure_kw=(;), options...) =
    _reactive_figure(overlay, args...; figure_kw, options...)

function _motion_mix(a::MarkTransform, b::MarkTransform, u)
    MarkTransform(_motion_mix(a.a, b.a, u), _motion_mix(a.b, b.b, u),
        _motion_mix(a.tx, b.tx, u), _motion_mix(a.c, b.c, u),
        _motion_mix(a.d, b.d, u), _motion_mix(a.ty, b.ty, u),
        _motion_mix(a.style, b.style, u))
end

_motion_mix(a::Measure, b::Measure, u) =
    Measure(_motion_mix(a.data, b.data, u), _motion_mix(a.pixel, b.pixel, u),
            _motion_mix(a.relative, b.relative, u), u < 1 ? a.origin : b.origin)
