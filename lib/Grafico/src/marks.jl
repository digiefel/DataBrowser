using Dictionaries: dictionary
using GeometryBasics: Point2f, Polygon
using Makie: Makie, Arrows2D, DataAspect, Figure, Lines, LineSegments, Poly, Scatter, ScatterLines
import Makie: boundingbox
import Makie.SpecApi as S

# Shapes: visuals with all their arguments fixed, such as `visual(Lines, [0, 1], [0, 1])`, placed
# around the origin and composed with `T`, `U`, `R` and `+`, an algebra inspired by Vizagrams.

_contains_plot(::AbstractMark) = false

## Transformations

# 2D affine transformation [a b tx; c d ty; 0 0 1]. The matrix has no unit; the translation is a
# `Measure`.
struct MarkTransform
    a::Float64
    b::Float64
    tx::Measure
    c::Float64
    d::Float64
    ty::Measure
end

MarkTransform(; a=1.0, b=0.0, tx=_NONE, c=0.0, d=1.0, ty=_NONE) =
    MarkTransform(Float64(a), Float64(b), _measure(tx), Float64(c), Float64(d), _measure(ty))

const _Coord = Union{Real,Measure,Scaled}

"""
    T(dx, dy)

Translate a shape by `(dx, dy)` when multiplied on the left: `T(1, 2) * visual(CircleMark; r = 1)`.
`dx` and `dy` can be in [`pixels`](@ref), [`relative`](@ref) to the panel or [`scaled`](@ref):
`T(relative(0.85), relative(0.06)) * scalebar` puts a scale bar in the corner of the panel.
"""
T(dx::_Coord, dy::_Coord) = MarkTransform(; tx=_measure(dx), ty=_measure(dy))

"""
    U(sx, [sy=sx])

Scale a shape by `(sx, sy)` when multiplied on the left: `U(2) * visual(CircleMark; r = 1)`.
"""
U(sx::Real, sy::Real=sx) = MarkTransform(; a=sx, d=sy)

"""
    R(θ)

Rotate a shape counter-clockwise by `θ` radians when multiplied on the left:
`R(π / 4) * visual(RectMark; w = 2, h = 1)`.
"""
function R(θ::Real)
    s, c = sincos(Float64(θ))
    return MarkTransform(; a=c, b=-s, c=s, d=c)
end

# The outer translation decides where a coordinate is measured from: in
# `T(relative(0.85), 0) * visual(Lines, [0, 1], [0, 0])`, the bar starts from the edge of the panel
# and is 1 long on the axis.
_translate(outer::Measure, inner::Measure) =
    Measure(outer.data + inner.data, outer.pixel + inner.pixel, outer.relative + inner.relative,
            outer.origin === :none ? inner.origin : outer.origin, _combine_refs(outer.refs, inner.refs))

function Base.:*(t1::MarkTransform, t2::MarkTransform)
    return MarkTransform(
        t1.a * t2.a + t1.b * t2.c,
        t1.a * t2.b + t1.b * t2.d,
        _translate(t1.tx, t1.a * t2.tx + t1.b * t2.ty),
        t1.c * t2.a + t1.d * t2.c,
        t1.c * t2.b + t1.d * t2.d,
        _translate(t1.ty, t1.c * t2.tx + t1.d * t2.ty),
    )
end

# Where `t` takes the point `(x, y)`, with units.
place_point(t::MarkTransform, x::_Coord, y::_Coord) =
    (_translate(t.tx, t.a * _measure(x) + t.b * _measure(y)), _translate(t.ty, t.c * _measure(x) + t.d * _measure(y)))

# Where `t` takes the point `(x, y)`, on the axes: for shapes in data units alone.
apply_point(t::MarkTransform, x::_Coord, y::_Coord) = Point2f(map(_plain, place_point(t, x, y))...)

# The angle by which `t` turns a shape, for text, whose letters turn with it.
_angle(t::MarkTransform) = atan(t.c, t.a)

## Shapes

# A shape: a plot type with all its arguments fixed, kept as the points of its coordinates, and the
# transformation that places it.
struct PrimitiveMark <: AbstractMark
    plottype::Type
    points::Vector{NTuple{2,Measure}}
    attributes::NamedTuple
    transform::MarkTransform
end

# The plot types whose arguments are points, which `T`, `U` and `R` can move: `x` and `y` give a
# point each, and `Poly` also takes them as one list of points, its `shape`.
const PointShape = Union{Scatter, Lines, ScatterLines, LineSegments, Makie.Text, Poly}

_points(xs::AbstractVector, ys::AbstractVector) = [(_measure(x), _measure(y)) for (x, y) in zip(xs, ys)]
_points(x::_Coord, y::_Coord) = [(_measure(x), _measure(y))]
_points(shape::AbstractVector) = [(_measure(p[1]), _measure(p[2])) for p in shape]

"""
    shape(plottype, arguments, attributes) -> Union{PrimitiveMark,Nothing}

The shape that `plottype` draws with all its `arguments` fixed, in Makie's order, or `nothing` for a
plot type whose arguments are not points, such as `Heatmap`.
"""
shape(P::Type{<:PointShape}, arguments, attributes) =
    PrimitiveMark(P, _points(arguments...), attributes, MarkTransform())
# An arrow is the point of its tail and the point of its tip.
function shape(P::Type{<:Arrows2D}, arguments, attributes)
    x, y, u, v = map(a -> a isa AbstractVector ? a : [a], arguments)
    points = reduce(vcat, ([(_measure(x[i]), _measure(y[i])), (x[i] + _measure(u[i]), y[i] + _measure(v[i]))] for i in eachindex(x)))
    return PrimitiveMark(P, points, attributes, MarkTransform())
end
shape(::Type, arguments, attributes) = nothing

# The arguments of the plot type of a shape, drawn at the points `pts` on the axes.
_draw_arguments(::Type{<:PointShape}, pts) = (pts,)
_draw_arguments(::Type{<:Makie.Text}, pts) = (length(pts) == 1 ? only(pts) : pts,)
_draw_arguments(::Type{<:Poly}, pts) = (Polygon(pts),)
_draw_arguments(::Type{<:Arrows2D}, pts) = (pts[1:2:end], pts[2:2:end] .- pts[1:2:end])

# The attributes of a shape as drawn: text turns with its shape.
_drawn_attributes(::Type, p::PrimitiveMark) = p.attributes
_drawn_attributes(::Type{<:Makie.Text}, p::PrimitiveMark) =
    merge(p.attributes, (; rotation = get(p.attributes, :rotation, 0.0) + _angle(p.transform)))

struct CompositeMark <: AbstractMark
    marks::Vector{AbstractMark}
end

primitives(m::PrimitiveMark) = PrimitiveMark[m]
function primitives(m::CompositeMark)
    result = PrimitiveMark[]
    pending = reverse(copy(m.marks))
    while !isempty(pending)
        child = pop!(pending)
        if child isa CompositeMark
            append!(pending, Iterators.reverse(child.marks))
        else
            append!(result, primitives(child))
        end
    end
    result
end
_contains_plot(m::CompositeMark) = any(_contains_plot, m.marks)

Base.:*(t::MarkTransform, m::PrimitiveMark) = PrimitiveMark(m.plottype, m.points, m.attributes, t * m.transform)
Base.:*(t::MarkTransform, m::CompositeMark) = CompositeMark([t * p for p in m.marks])

Base.:+(a::AbstractMark, b::AbstractMark) = CompositeMark(AbstractMark[a, b])

# The shape with `attributes` for the settings it leaves unset, as the attributes of a mark reach
# the shapes that draw it.
with_defaults(m::PrimitiveMark, attributes::NamedTuple) = PrimitiveMark(m.plottype, m.points, merge(attributes, m.attributes), m.transform)
with_defaults(m::CompositeMark, attributes::NamedTuple) = CompositeMark(AbstractMark[with_defaults(child, attributes) for child in m.marks])

## Shapes from visuals

"""
    fixed_shape(layer::Layer) -> Union{AbstractMark,Nothing}

The shape that `layer` draws on its own, when its visual fixes all the arguments of a plot type
whose arguments are points, or all the fields of a mark; otherwise `nothing`. Such a layer draws
no data, so its data does not count.
"""
fixed_shape(layer::Layer) = fixes_all(layer) ? _fixed_shape(layer.transformation, Layer(layer.transformation, nothing, layer.positional, layer.named, false)) : nothing
_fixed_shape(::Visual, layer::Layer) = _visual_shape(place_arguments(layer))
_fixed_shape(_, ::Layer) = nothing
function _visual_shape(placed::Layer)
    v = placed.transformation
    v isa Visual || return nothing
    return shape(v.plottype, placed.positional, (; pairs(v.attributes)...))
end

# A whole plot placed by `T`, `U` and `R`, or a shape moved by them: a layer that fixes all its
# arguments is a shape.
Base.:*(t::MarkTransform, layer::Layer) = _transform(t, layer, fixed_shape(layer))
function Base.:*(t::MarkTransform, layers::Layers)
    shapes = map(fixed_shape, layers.layers)
    return _transform(t, layers, any(isnothing, shapes) ? nothing : CompositeMark(AbstractMark[shapes...]))
end
_transform(t::MarkTransform, plot, ::Nothing) = _PlotMark(plot, t)
_transform(t::MarkTransform, _, m::AbstractMark) = t * m

## Drawing

# Makie spends time on each plot of an axis, which grows faster than their number: a mark drawn for
# each of a thousand rows takes seconds as a thousand plots. So one plot draws each run of shapes
# that follow each other, have the same plot type and the same settings except for a colour.
# Shapes keep their order: a mark made of a disk and a label, drawn for each row, still alternates
# the two plot types.

# The plot types that draw the shapes of several marks as one plot, with one argument: `Poly` a
# vector of polygons, `Scatter` and `Lines` a vector of points.
const JOINED_PLOTS = (:Poly, :Lines, :Scatter, :PlacedMark)

"""
    joins(kind::Symbol, a, b) -> Bool

Whether one plot draws two shapes of the plot type `kind` whose settings are `a` and `b`: the
plot type joins shapes, and the settings are equal, except for a colour of one value each.
"""
function joins(kind::Symbol, a, b)
    kind in JOINED_PLOTS || return false
    issetequal(keys(a), keys(b)) || return false
    return all(k -> k === :color ? _one_colour(a[k]) && _one_colour(b[k]) : isequal(a[k], b[k]), keys(a))
end
_one_colour(color) = !(color isa AbstractArray)

# The runs of shapes that one plot draws, given the plot type and the settings of each shape: the
# indices of each run, in order.
function runs(kinds::Vector{Symbol}, settings::AbstractVector)::Vector{UnitRange{Int}}
    found = UnitRange{Int}[]
    for i in eachindex(kinds)
        if !isempty(found) && kinds[i] === kinds[i-1] && joins(kinds[i], settings[i-1], settings[i])
            found[end] = first(found[end]):i
        else
            push!(found, i:i)
        end
    end
    return found
end

"""
    joined(Val(kind), parts) -> (argument, counts)

The argument of one plot of type `kind` that draws the arguments `parts` of several shapes, and the
number of elements of each part that take its colour: one for each polygon of `Poly`, and one for
each point of `Scatter` and of `Lines`, whose parts a point `NaN` separates.
"""
joined(::Val{:Poly}, parts) = reduce(vcat, (p isa AbstractVector ? p : [p] for p in parts)), [p isa AbstractVector ? length(p) : 1 for p in parts]
joined(::Val{:Scatter}, parts) = reduce(vcat, parts), length.(parts)
function joined(::Val{:Lines}, parts)
    gap = Point2f(NaN, NaN)
    points = reduce(vcat, ([Point2f.(p); [gap]] for p in parts))
    return points[1:end-1], [length(p) + (i < length(parts)) for (i, p) in enumerate(parts)]
end

# The settings of the plot that draws shapes with the settings `each`: those of the first, with a
# colour for each element when the colours of the shapes differ.
function joined_colour(settings, each::AbstractVector, counts::Vector{Int})
    haskey(settings, :color) || return settings
    colours = [s[:color] for s in each]
    all(isequal(first(colours)), colours) && return settings
    return _set(settings, :color, reduce(vcat, (fill(c, n) for (c, n) in zip(colours, counts))))
end
_set(settings::AbstractDict, key, value) = (settings[key] = value; settings)
_set(settings::NamedTuple, key, value) = merge(settings, NamedTuple{(key,)}((value,)))


# A shape is drawn by the recipe `PlacedMark` when a coordinate is not on the axes alone.
function mark_plotspecs(m::AbstractMark)::Vector{Makie.PlotSpec}
    return map(primitives(m)) do p
        _placed(p) && return Makie.PlotSpec(PlacedMark, PrimitiveMark[p])
        pts = [apply_point(p.transform, x, y) for (x, y) in p.points]
        Makie.PlotSpec(p.plottype, _draw_arguments(p.plottype, pts)...; pairs(_drawn_attributes(p.plottype, p))...)
    end
end

# The layers that draw a shape: visuals that fix all their arguments.
function mark_layers(m::AbstractMark)::Layers
    return Layers(map(primitives(m)) do p
        _placed(p) && return visual(PlacedMark, [verbatim(p)])
        pts = [apply_point(p.transform, x, y) for (x, y) in p.points]
        _visual(p.plottype, pts, _drawn_attributes(p.plottype, p))
    end)
end
_visual(P::Type{<:PointShape}, pts, attributes) = visual(P, first.(pts), last.(pts); pairs(attributes)...)
_visual(P::Type{<:Poly}, pts, attributes) = visual(P, pts; pairs(attributes)...)
_visual(P::Type{<:Arrows2D}, pts, attributes) =
    visual(P, first.(pts[1:2:end]), last.(pts[1:2:end]), first.(pts[2:2:end] .- pts[1:2:end]), last.(pts[2:2:end] .- pts[1:2:end]); pairs(attributes)...)

# A shape on its own line of a plot is drawn once, where its `T` places it: it takes neither the
# data nor the mapping of the header. The line keeps the shape, which becomes layers when drawn.
inherit(::Layer, line::AbstractMark) = line
resolve(m::AbstractMark, _, _, _=nothing) = m
drawable(m::AbstractMark) = mark_layers(m)

Base.:+(plot::AbstractAlgebraic, m::AbstractMark) =
    _contains_plot(m) ? _PlotOverlay(plot, m) : plot + mark_layers(m)
Base.:+(m::AbstractMark, plot::AbstractAlgebraic) =
    _contains_plot(m) ? m + MarkTransform() * plot : mark_layers(m) + plot
function Base.:+(plot::Graphic, m::AbstractMark)
    (is_grid(plot) || _contains_plot(m)) && return _PlotOverlay(plot, m)
    return Accessors.@set plot.lines = [plot.lines; PlotLine(InputLine(m, nothing), Symbol[], true)]
end

function spec(m::AbstractMark, args...; axis=nothing, options...)
    _contains_plot(m) && return _spatial_spec(m, args...; axis=something(axis, (;)), options...)
    isempty(args) || throw(ArgumentError("A shape draws no data. Map columns to a mark to draw one for each row: `mapping(:x, :y) * visual(CircleMark; r = 1)`."))
    settings = something(axis, (; aspect = DataAspect()))
    return S.GridLayout([(1, 1) => S.Axis(; plots=mark_plotspecs(m), pairs(settings)...)])
end

function figure(m::AbstractMark, args...; figure_kw=(;), options...)
    _reactive_figure(m, args...; figure_kw, options...)
end

"""
    boundingbox(mark::AbstractMark)

The axis-aligned bounding box `(xmin, xmax, ymin, ymax)` of a shape, with its transformation.
"""
boundingbox(plot::Union{Layer,Layers}) = boundingbox(_as_shape(plot))
function boundingbox(p::PrimitiveMark)
    pts = [apply_point(p.transform, x, y) for (x, y) in p.points]
    isempty(pts) && return (xmin=0.0, xmax=0.0, ymin=0.0, ymax=0.0)
    xs = (pt[1] for pt in pts)
    ys = (pt[2] for pt in pts)
    return (xmin=minimum(xs), xmax=maximum(xs), ymin=minimum(ys), ymax=maximum(ys))
end


function boundingbox(m::CompositeMark)
    ps = m.marks
    isempty(ps) && return (xmin=0.0, xmax=0.0, ymin=0.0, ymax=0.0)
    bbs = [boundingbox(p) for p in ps]
    return (
        xmin=minimum(bb.xmin for bb in bbs),
        xmax=maximum(bb.xmax for bb in bbs),
        ymin=minimum(bb.ymin for bb in bbs),
        ymax=maximum(bb.ymax for bb in bbs),
    )
end

"""
    anchor(mark, position=:center)

Translate `mark` so that the specified anchor `position` lies at `(0, 0)`.
Supported positions:
- `:center` (default)
- `:bottom`, `:top`, `:left`, `:right`
- `:bottom_left`, `:bottom_right`, `:top_left`, `:top_right`
"""
anchor(plot::Union{Layer,Layers}, pos::Symbol=:center) = anchor(_as_shape(plot), pos)
function anchor(m::AbstractMark, pos::Symbol=:center)
    bb = boundingbox(m)
    ax = if pos in (:left, :bottom_left, :top_left)
        bb.xmin
    elseif pos in (:right, :bottom_right, :top_right)
        bb.xmax
    else
        (bb.xmin + bb.xmax) / 2.0
    end

    ay = if pos in (:bottom, :bottom_left, :bottom_right)
        bb.ymin
    elseif pos in (:top, :top_left, :top_right)
        bb.ymax
    else
        (bb.ymin + bb.ymax) / 2.0
    end

    return T(-ax, -ay) * m
end

"""
    beside(a, b; spacing=0.0)

Place `b` immediately to the right of `a`, with optional horizontal `spacing`. Each is a mark or a
whole plot.
"""
function beside(a::Union{ComposablePlot,Makie.Observable}, b::Union{ComposablePlot,Makie.Observable}; spacing::Real=0.0)
    a, b = MarkTransform() * a, MarkTransform() * b
    bba = boundingbox(a)
    bbb = boundingbox(b)
    dx = bba.xmax - bbb.xmin + Float64(spacing)
    return a + T(dx, 0.0) * b
end

"""
    above(a, b; spacing=0.0)

Place `a` immediately above `b`, with optional vertical `spacing`. Each is a mark or a whole plot.
"""
function above(a::Union{ComposablePlot,Makie.Observable}, b::Union{ComposablePlot,Makie.Observable}; spacing::Real=0.0)
    a, b = MarkTransform() * a, MarkTransform() * b
    bba = boundingbox(a)
    bbb = boundingbox(b)
    dy = bbb.ymax - bba.ymin + Float64(spacing)
    return T(0.0, dy) * a + b
end

"""
    atop(a, b)

Superimpose mark `a` on top of mark `b` (`b + a`).
"""
atop(a, b) = b + a

