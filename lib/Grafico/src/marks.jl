using Dictionaries: dictionary
using GeometryBasics: Point2f, Polygon
using Makie: Makie, DataAspect, Figure, Lines, Poly
import Makie: boundingbox
import Makie.SpecApi as S

# Graphic mark algebra inspired by Vizagrams: geometric primitives, 2D affine transforms
# (`T`, `U`, `R`), styling (`Style`), superposition (`+`), and a mark for each row (`visual(f)`).

_contains_plot(::AbstractMark) = false

# A coordinate of a mark: a value on the axis, plus pixels, plus fractions of the panel, as in
# `4.2 + 14px`. `origin` says where the coordinate is measured from: the zero of the axis (`:data`),
# the left or bottom edge of the panel (`:edge`), or nothing yet (`:none`, a pure offset such as
# `14px`).
struct Measure
    data::Float64
    pixel::Float64
    relative::Float64
    origin::Symbol
end

const _NONE = Measure(0.0, 0.0, 0.0, :none)
_measure(x::Real) = Measure(Float64(x), 0.0, 0.0, :data)
_measure(m::Measure) = m
const _Number = Union{Real,Measure}

_origin(a::Symbol, b::Symbol) = a === :none ? b : b === :none ? a : a === b ? a : :edge
Base.:+(a::Measure, b::Measure) =
    Measure(a.data + b.data, a.pixel + b.pixel, a.relative + b.relative, _origin(a.origin, b.origin))
Base.:+(a::Measure, b::Real) = a + _measure(b)
Base.:+(a::Real, b::Measure) = _measure(a) + b
Base.:-(m::Measure) = Measure(-m.data, -m.pixel, -m.relative, m.origin)
Base.:-(a::Union{Measure,Real}, b::Measure) = a + (-b)
Base.:-(a::Measure, b::Real) = a + (-b)
# A term multiplied by zero takes no part in the coordinate, so it does not set where it is measured from.
Base.:*(k::Real, m::Measure) = iszero(k) ? _NONE : Measure(k * m.data, k * m.pixel, k * m.relative, m.origin)
Base.:*(m::Measure, k::Real) = k * m
Base.:/(m::Measure, k::Real) = inv(k) * m
Base.iszero(m::Measure) = iszero(m.data) && iszero(m.pixel) && iszero(m.relative)
Base.zero(::Type{Measure}) = _NONE

# The value of `m` on the axis, for code that draws without a panel, such as the placement of a chart.
function _plain(m::Measure)
    iszero(m.pixel) && iszero(m.relative) && m.origin !== :edge && return m.data
    throw(ArgumentError("`$m` uses `rel` or `px`, which only a mark inside a plot can use."))
end
_plain(x::Real) = Float64(x)

_number(x::Real) = isinteger(x) && abs(x) < 1e6 ? Int(x) : x

function Base.show(io::IO, m::Measure)
    terms = String[]
    iszero(m.data) || push!(terms, repr(_number(m.data)))
    iszero(m.pixel) || push!(terms, string(_number(m.pixel), "px"))
    iszero(m.relative) || push!(terms, string(_number(m.relative), "rel"))
    print(io, isempty(terms) ? (m.origin === :edge ? "0rel" : "0") : join(terms, " + "))
end

"""
Unit of a number of a mark, written after the number: `0.85rel` or `14px`. See [`rel`](@ref) and
[`px`](@ref).
"""
struct MarkUnit
    unit::Symbol
end
Base.:*(x::Real, u::MarkUnit) =
    u.unit === :relative ? Measure(0.0, 0.0, Float64(x), :edge) : Measure(0.0, Float64(x), 0.0, :none)

"""
    rel

Fractions of the panel, from its left or bottom edge (`0rel`) to its right or top edge (`1rel`):
`T(0.85rel, 0.06rel) * scalebar` stays in the corner of the panel when you zoom. A number without a
unit is a value on the axis, and both can appear in one mark: `VSpanMark(0rel, 5)`. Write `w * rel`
for a variable `w`.
"""
const rel = MarkUnit(:relative)

"""
    px

Pixels, the unit of `fontsize` and `markersize`: `Segment((0, 0), (14px, 0))` is 14 px long on
screen whatever the limits. Added to a value on the axis, as in `T(x, y) * T(0, 4px)`, it moves a
mark by pixels from that value. Write `w * px` for a variable `w`.
"""
const px = MarkUnit(:pixel)

# 2D affine transformation [a b tx; c d ty; 0 0 1] and style attributes. The matrix has no unit;
# the translation is a `Measure`.
struct MarkTransform
    a::Float64
    b::Float64
    tx::Measure
    c::Float64
    d::Float64
    ty::Measure
    style::NamedTuple
end

MarkTransform(; a=1.0, b=0.0, tx=_NONE, c=0.0, d=1.0, ty=_NONE, style=(;)) =
    MarkTransform(Float64(a), Float64(b), _measure(tx), Float64(c), Float64(d), _measure(ty), style)

"""
    T(dx, dy)

Translate a mark by `(dx, dy)` when multiplied on the left: `T(1, 2) * CircleMark()`. Inside a plot,
`dx` and `dy` can carry a unit, [`rel`](@ref) or [`px`](@ref): `T(0.85rel, 0.06rel) * scalebar`
puts a scale bar in the corner of the panel.
"""
T(dx::_Number, dy::_Number) = MarkTransform(; tx=_measure(dx), ty=_measure(dy))

"""
    U(sx, [sy=sx])

Scale a mark by `(sx, sy)` when multiplied on the left: `U(2) * Circle()`.
"""
U(sx::Real, sy::Real=sx) = MarkTransform(; a=sx, d=sy)

"""
    R(θ)

Rotate a mark counter-clockwise by `θ` radians when multiplied on the left: `R(π / 4) * Rect()`.
"""
function R(θ::Real)
    s, c = sincos(Float64(θ))
    return MarkTransform(; a=c, b=-s, c=s, d=c)
end

"""
    Style(; attributes...)

Apply Makie visual attributes (such as `color`, `strokecolor`, `strokewidth`, `linewidth`,
`linestyle`, `fontsize`) to a mark when multiplied on the left: `Style(color=:tomato) * Circle()`.
"""
Style(; kwargs...) = MarkTransform(; style=NamedTuple(kwargs))

# The outer translation decides where a coordinate is measured from: in `T(0.85rel, 0) *
# Segment((0, 0), (1, 0))`, the bar starts from the edge of the panel and is 1 long on the axis.
_translate(outer::Measure, inner::Measure) =
    Measure(outer.data + inner.data, outer.pixel + inner.pixel, outer.relative + inner.relative,
            outer.origin === :none ? inner.origin : outer.origin)

function Base.:*(t1::MarkTransform, t2::MarkTransform)
    return MarkTransform(
        t1.a * t2.a + t1.b * t2.c,
        t1.a * t2.b + t1.b * t2.d,
        _translate(t1.tx, t1.a * t2.tx + t1.b * t2.ty),
        t1.c * t2.a + t1.d * t2.c,
        t1.c * t2.b + t1.d * t2.d,
        _translate(t1.ty, t1.c * t2.tx + t1.d * t2.ty),
        merge(t2.style, t1.style),
    )
end

# Where `t` takes the point `(x, y)`, with units.
place_point(t::MarkTransform, x::_Number, y::_Number) =
    (_translate(t.tx, t.a * _measure(x) + t.b * _measure(y)), _translate(t.ty, t.c * _measure(x) + t.d * _measure(y)))

# Where `t` takes the point `(x, y)`, on the axes: for marks without `rel` or `px`.
apply_point(t::MarkTransform, x::_Number, y::_Number) = Point2f(map(_plain, place_point(t, x, y))...)

struct PrimitiveMark <: AbstractMark
    kind::Symbol
    points::Vector{NTuple{2,Measure}}
    text::String
    transform::MarkTransform
end

"""
    CircleMark(; r=1.0, x=0.0, y=0.0, n=64, style...)

A filled circle mark of radius `r` centered at `(x, y)`.
"""
function CircleMark(; r::_Number=1.0, x::_Number=0.0, y::_Number=0.0, n::Int=64, style...)
    angles = range(0.0, 2π; length=n + 1)[1:n]
    pts = [(_measure(x + r * cos(θ)), _measure(y + r * sin(θ))) for θ in angles]
    return PrimitiveMark(:poly, pts, "", Style(; style...))
end
const Circle = CircleMark

"""
    RectMark(; w=1.0, h=1.0, x=0.0, y=0.0, style...)

A filled rectangle mark of width `w` and height `h` centered at `(x, y)`.
"""
function RectMark(; w::_Number=1.0, h::_Number=1.0, x::_Number=0.0, y::_Number=0.0, style...)
    hw, hh = w / 2, h / 2
    pts = [(_measure(x - hw), _measure(y - hh)), (_measure(x + hw), _measure(y - hh)),
           (_measure(x + hw), _measure(y + hh)), (_measure(x - hw), _measure(y + hh))]
    return PrimitiveMark(:poly, pts, "", Style(; style...))
end
const Rect = RectMark

"""
    PolygonMark(points; style...)

A filled polygon mark with vertices `points` (a vector of `(x, y)` tuples or points).
"""
function PolygonMark(points; style...)
    pts = [(_measure(p[1]), _measure(p[2])) for p in points]
    return PrimitiveMark(:poly, pts, "", Style(; style...))
end

"""
    LineMark(points; style...)

A polyline mark through `points` (a vector of `(x, y)` tuples or points).
"""
function LineMark(points; style...)
    pts = [(_measure(p[1]), _measure(p[2])) for p in points]
    return PrimitiveMark(:lines, pts, "", Style(; style...))
end

"""
    Segment(p1, p2; style...)

A line segment mark between `p1` and `p2`.
"""
Segment(p1, p2; style...) = LineMark([p1, p2]; style...)

"""
    SectorMark(r, θ1, θ2; r_inner=0.0, n=32, style...)
    Wedge(...)

A circular sector (wedge) mark extending from radius `r_inner` to `r` between angles `θ1` and `θ2` (in radians).
Useful for polar rose diagrams, coxcomb diagrams, Nightingale diagrams, and pie slices.
"""
function SectorMark(r::_Number, θ1::Real, θ2::Real; r_inner::_Number=0.0, n::Int=32, style...)
    a1, a2 = Float64(θ1), Float64(θ2)
    angles_outer = range(a1, a2; length=max(2, n))
    outer_pts = [(_measure(r * cos(a)), _measure(r * sin(a))) for a in angles_outer]
    if !iszero(r_inner)
        angles_inner = range(a2, a1; length=max(2, n))
        inner_pts = [(_measure(r_inner * cos(a)), _measure(r_inner * sin(a))) for a in angles_inner]
        pts = [outer_pts; inner_pts]
    else
        pts = [(_measure(0.0), _measure(0.0)); outer_pts]
    end
    return PrimitiveMark(:poly, pts, "", Style(; style...))
end
const Wedge = SectorMark

"""
    RibbonMark(points, widths; style...)

A ribbon polygon following a centerline path through `points` with varying `widths` at each point.
At each point, the width extends perpendicularly to the path segment, constructing a polygonal strip.
"""
function RibbonMark(points, widths; style...)
    pts = [(Float64(p[1]), Float64(p[2])) for p in points]
    w = Float64.(widths)
    n = length(pts)
    n >= 2 || error("RibbonMark requires at least 2 points")
    length(w) == n || error("widths must match the number of points")

    left_pts = Tuple{Float64,Float64}[]
    right_pts = Tuple{Float64,Float64}[]

    for i in 1:n
        dx, dy = if i == 1
            pts[2][1] - pts[1][1], pts[2][2] - pts[1][2]
        elseif i == n
            pts[n][1] - pts[n-1][1], pts[n][2] - pts[n-1][2]
        else
            pts[i+1][1] - pts[i-1][1], pts[i+1][2] - pts[i-1][2]
        end
        len = hypot(dx, dy)
        nx, ny = len > 0 ? (-dy / len, dx / len) : (0.0, 1.0)
        half_w = w[i] / 2.0
        px, py = pts[i]
        push!(left_pts, (px + nx * half_w, py + ny * half_w))
        push!(right_pts, (px - nx * half_w, py - ny * half_w))
    end

    poly_pts = [left_pts; reverse(right_pts)]
    return PrimitiveMark(:poly, [(_measure(a), _measure(b)) for (a, b) in poly_pts], "", Style(; style...))
end

"""
    TextMark(text; x=0.0, y=0.0, style...)

A text mark placed at `(x, y)`.
"""
TextMark(text::AbstractString; x::_Number=0.0, y::_Number=0.0, style...) =
    PrimitiveMark(:text, [(_measure(x), _measure(y))], String(text), Style(; style...))

"""
    ArrowMark(p1, p2; arrowsize=10, style...)

An arrow from `p1` to `p2`, with a head of `arrowsize` pixels at `p2`, whatever the limits.
"""
ArrowMark(p1, p2; style...) = PrimitiveMark(:arrow, [(_measure(p1[1]), _measure(p1[2])), (_measure(p2[1]), _measure(p2[2]))], "", Style(; style...))

"""
    VSpanMark(xmin, xmax; style...)

A band from `xmin` to `xmax` over the whole height of the panel, as `Makie.vspan!` draws:
`VSpanMark(3, 5)`, `VSpanMark(0.1rel, 0.5rel)` or `VSpanMark(0rel, 5)`.
"""
VSpanMark(xmin::_Number, xmax::_Number; style...) =
    PolygonMark([(xmin, 0rel), (xmax, 0rel), (xmax, 1rel), (xmin, 1rel)]; merge((; color=(:gray50, 0.2)), NamedTuple(style))...)

"""
    HSpanMark(ymin, ymax; style...)

A band from `ymin` to `ymax` over the whole width of the panel, as `Makie.hspan!` draws.
"""
HSpanMark(ymin::_Number, ymax::_Number; style...) =
    PolygonMark([(0rel, ymin), (1rel, ymin), (1rel, ymax), (0rel, ymax)]; merge((; color=(:gray50, 0.2)), NamedTuple(style))...)

"""
    VLineMark(x; style...)

A vertical line at `x` over the whole height of the panel, as `Makie.vlines!` draws.
"""
VLineMark(x::_Number; style...) = Segment((x, 0rel), (x, 1rel); style...)

"""
    HLineMark(y; style...)

A horizontal line at `y` over the whole width of the panel, as `Makie.hlines!` draws.
"""
HLineMark(y::_Number; style...) = Segment((0rel, y), (1rel, y); style...)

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

function Base.:*(t::MarkTransform, m::PrimitiveMark)
    return PrimitiveMark(m.kind, m.points, m.text, t * m.transform)
end

function Base.:*(t::MarkTransform, m::CompositeMark)
    return CompositeMark([t * p for p in m.marks])
end

Base.:+(a::AbstractMark, b::AbstractMark) = CompositeMark(AbstractMark[a, b])

function mark_plotspecs(m::AbstractMark)::Vector{Makie.PlotSpec}
    specs = Makie.PlotSpec[]
    for p in primitives(m)
        _placed(p) && (push!(specs, Makie.PlotSpec(PlacedMark, PrimitiveMark[p])); continue)
        pts = [apply_point(p.transform, x, y) for (x, y) in p.points]
        if p.kind === :poly
            push!(specs, Makie.PlotSpec(Poly, Polygon(pts); pairs(p.transform.style)...))
        elseif p.kind === :lines
            push!(specs, Makie.PlotSpec(Lines, pts; pairs(p.transform.style)...))
        elseif p.kind === :text
            θ = atan(p.transform.c, p.transform.a)
            push!(specs, Makie.PlotSpec(Makie.Text, only(pts); text=p.text, rotation=θ, pairs(p.transform.style)...))
        end
    end
    return specs
end

function mark_layers(m::AbstractMark)::Layers
    layers_vec = Layer[]
    for p in primitives(m)
        if _placed(p)
            push!(layers_vec, data((; mark=[verbatim(p)])) * mapping(:mark) * visual(PlacedMark))
            continue
        end
        pts = [apply_point(p.transform, x, y) for (x, y) in p.points]
        xs = Float64[pt[1] for pt in pts]
        ys = Float64[pt[2] for pt in pts]
        if p.kind === :poly
            push!(layers_vec, data((; geometry=[Polygon(pts)])) * mapping(:geometry) * visual(Poly; pairs(p.transform.style)...))
        elseif p.kind === :lines
            push!(layers_vec, data((; x=xs, y=ys)) * mapping(:x, :y) * visual(Lines; pairs(p.transform.style)...))
        elseif p.kind === :text
            θ = atan(p.transform.c, p.transform.a)
            push!(layers_vec, data((; x=xs, y=ys)) * mapping(:x, :y) * visual(Makie.Text; text=p.text, rotation=θ, pairs(p.transform.style)...))
        end
    end
    return Layers(layers_vec)
end

# A mark on its own line of a plot is drawn once, where its `T` places it: it takes neither the
# data nor the mapping of the header. The line keeps the mark, which becomes layers when drawn.
inherit(::Layer, line::AbstractMark) = line
resolve(m::AbstractMark, _, _, _=nothing) = m
drawable(m::AbstractMark) = mark_layers(m)

Base.:+(plot::AbstractAlgebraic, m::AbstractMark) =
    _contains_plot(m) ? _PlotOverlay(plot, m) : plot + mark_layers(m)
Base.:+(m::AbstractMark, plot::AbstractAlgebraic) =
    _contains_plot(m) ? m + MarkTransform() * plot : mark_layers(m) + plot
function Base.:+(plot::Graphic, m::AbstractMark)
    _contains_plot(m) && return _PlotOverlay(plot, m)
    return Accessors.@set plot.lines = [plot.lines; PlotLine(InputLine(m, nothing, ()), Symbol[], true)]
end

function spec(m::AbstractMark, args...; axis=nothing, options...)
    _contains_plot(m) && return _spatial_spec(m, args...; axis=something(axis, (;)), options...)
    isempty(args) || throw(ArgumentError("Bind input data to a chart or use visual(f) to draw a mark for each row."))
    settings = something(axis, (; aspect = DataAspect()))
    return S.GridLayout([(1, 1) => S.Axis(; plots=mark_plotspecs(m), pairs(settings)...)])
end

function figure(m::AbstractMark, args...; figure_kw=(;), options...)
    _reactive_figure(m, args...; figure_kw, options...)
end

"""
    boundingbox(mark::AbstractMark)

Calculate the axis-aligned bounding box `(xmin, xmax, ymin, ymax)` of a mark in its current transformed coordinate space.
"""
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
atop(a::AbstractMark, b::AbstractMark) = b + a

struct MarkTransformation
    f::Function
end

function (mt::MarkTransformation)(input::ProcessedLayer)
    out_layers = ProcessedLayer[]
    for idx in eachindex(first(input.positional))
        pos_group = [p[idx] for p in input.positional]
        named_group = NamedTuple(k => v[idx] for (k, v) in pairs(input.named))
        primary_group = copy(input.primary)
        for (k, v) in pairs(primary_group)
            primary_group[k] = v[idx:idx]
        end
        npoints = length(first(pos_group))
        combined = CompositeMark(PrimitiveMark[])
        for row in 1:npoints
            args = [col[row] for col in pos_group]
            kwargs = NamedTuple(k => (col isa AbstractVector ? col[row] : col) for (k, col) in pairs(named_group))
            m = isempty(kwargs) ? mt.f(args...) : mt.f(args...; kwargs...)
            m isa AbstractMark && push!(combined.marks, m)
        end
        for p in primitives(combined)
            if _placed(p)
                push!(out_layers, ProcessedLayer(
                    input;
                    plottype=PlacedMark,
                    positional=Any[[[verbatim(p)]]],
                    primary=primary_group,
                    named=dictionary(Pair{Symbol,Any}[]),
                    attributes=input.attributes,
                ))
                continue
            end
            pts = [apply_point(p.transform, x, y) for (x, y) in p.points]
            if p.kind === :poly
                push!(out_layers, ProcessedLayer(
                    input;
                    plottype=Poly,
                    positional=Any[[[Polygon(pts)]]],
                    primary=primary_group,
                    named=dictionary(Pair{Symbol,Any}[]),
                    attributes=merge(input.attributes, dictionary(pairs(p.transform.style))),
                ))
            elseif p.kind === :lines
                push!(out_layers, ProcessedLayer(
                    input;
                    plottype=Lines,
                    positional=Any[[Float64[pt[1] for pt in pts]], [Float64[pt[2] for pt in pts]]],
                    primary=primary_group,
                    named=dictionary(Pair{Symbol,Any}[]),
                    attributes=merge(input.attributes, dictionary(pairs(p.transform.style))),
                ))
            elseif p.kind === :text
                θ = atan(p.transform.c, p.transform.a)
                push!(out_layers, ProcessedLayer(
                    input;
                    plottype=Makie.Text,
                    positional=Any[[Float64[pts[1][1]]], [Float64[pts[1][2]]]],
                    primary=primary_group,
                    named=dictionary(Pair{Symbol,Any}[]),
                    attributes=merge(input.attributes, dictionary([:text => p.text, :rotation => θ, pairs(p.transform.style)...])),
                ))
            end
        end
    end
    return ProcessedLayers(out_layers)
end

"""
    visual(f)

Draw each row as the mark that `f` returns, such as
`visual((x, y) -> T(x, y) * CircleMark(r=0.2))`. `f` takes the positional mappings of the row, and
its named mappings as keywords.
"""
visual(f::Function) = transformation(MarkTransformation(f))
