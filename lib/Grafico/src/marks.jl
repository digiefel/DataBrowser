using Dictionaries: dictionary
using GeometryBasics: Point2f, Polygon
using Makie: Makie, DataAspect, Figure, Lines, Poly
import Base: mark
import Makie: boundingbox
import Makie.SpecApi as S

# Graphic mark algebra inspired by Vizagrams: geometric primitives, 2D affine transforms
# (`T`, `U`, `R`), styling (`Style`), superposition (`+`), and data-driven marks (`mark`).

_contains_plot(::AbstractMark) = false

# 2D affine transformation matrix [a b tx; c d ty; 0 0 1] and style attributes. A *placed*
# transform, made by `T(…; space, units)`, also holds where the mark goes: `anchor` in `space`,
# with the matrix applied in `units`.
struct MarkTransform
    a::Float64
    b::Float64
    tx::Float64
    c::Float64
    d::Float64
    ty::Float64
    style::NamedTuple
    anchor::NTuple{2,Float64}
    space::NTuple{2,Symbol}
    units::NTuple{2,Symbol}
end

MarkTransform(; a=1.0, b=0.0, tx=0.0, c=0.0, d=1.0, ty=0.0, style=(;),
              anchor=(0.0, 0.0), space=(:data, :data), units=(:data, :data)) =
    MarkTransform(Float64(a), Float64(b), Float64(tx), Float64(c), Float64(d), Float64(ty), style,
                  (Float64(anchor[1]), Float64(anchor[2])), space, units)

_is_placed(t::MarkTransform) = t.space != (:data, :data) || t.units != (:data, :data)
_moves(t::MarkTransform) = (t.a, t.b, t.tx, t.c, t.d, t.ty) != (1.0, 0.0, 0.0, 0.0, 1.0, 0.0)

function _per_axis(setting, allowed, name)
    pair = setting isa Symbol ? (setting, setting) : (setting[1], setting[2])
    all(in(allowed), pair) || throw(ArgumentError(
        "`$name` takes $(join(repr.(allowed), ", ", " or ")), or a pair of them for x and y; got $(repr(setting))."))
    return pair
end

"""
    T(dx, dy; space = :data, units = :data)

Translate a mark by `(dx, dy)` when multiplied on the left: `T(1, 2) * CircleMark()`.

Inside a plot, `space` says what `dx` and `dy` are: values on the axes (`:data`), or fractions of
the panel from 0 to 1 (`:relative`). `units` says what the numbers of the mark on the right of `T`
are: values on the axes (`:data`), pixels (`:pixel`), or fractions of the panel (`:relative`). Each
takes one symbol, or a pair for x and y. A scale bar stays in the corner of the panel and 1 s long:

    T(0.85, 0.06; space = :relative) * (Segment((0, 0), (1, 0)) + T(0.5, 0.1) * TextMark("1 s"))

An arrow keeps its size on screen with `T(x, y; units = :pixel) * R(θ) * arrow`, and a band covers
the height of the panel with `T(xmin, 0; space = (:data, :relative), units = (:data, :relative))`.

Only the leftmost `T` of a mark takes `space` and `units`, so a mark has one place. A mark with
`:relative` space on an axis leaves that axis's limits alone.
"""
function T(dx::Real, dy::Real; space = :data, units = :data)
    sp = _per_axis(space, (:data, :relative), "space")
    un = _per_axis(units, (:data, :pixel, :relative), "units")
    sp == (:data, :data) && un == (:data, :data) && return MarkTransform(; tx=dx, ty=dy)
    return MarkTransform(; anchor=(dx, dy), space=sp, units=un)
end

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

function Base.:*(t1::MarkTransform, t2::MarkTransform)
    if _is_placed(t2)
        _is_placed(t1) && throw(ArgumentError("A mark has one place: only its leftmost `T` takes `space` and `units`."))
        _moves(t1) && throw(ArgumentError(
            "A placed mark moves only with the `T` that places it: write `T(…; space, units)` leftmost."))
    end
    placed = _is_placed(t1) ? t1 : t2
    return MarkTransform(
        t1.a * t2.a + t1.b * t2.c,
        t1.a * t2.b + t1.b * t2.d,
        t1.a * t2.tx + t1.b * t2.ty + t1.tx,
        t1.c * t2.a + t1.d * t2.c,
        t1.c * t2.b + t1.d * t2.d,
        t1.c * t2.tx + t1.d * t2.ty + t1.ty,
        merge(t2.style, t1.style),
        placed.anchor,
        placed.space,
        placed.units,
    )
end

apply_point(t::MarkTransform, x::Real, y::Real) =
    Point2f(t.a * x + t.b * y + t.tx, t.c * x + t.d * y + t.ty)

struct PrimitiveMark <: AbstractMark
    kind::Symbol
    points::Vector{Tuple{Float64,Float64}}
    text::String
    transform::MarkTransform
end

"""
    CircleMark(; r=1.0, x=0.0, y=0.0, n=64, style...)

A filled circle mark of radius `r` centered at `(x, y)`.
"""
function CircleMark(; r::Real=1.0, x::Real=0.0, y::Real=0.0, n::Int=64, style...)
    angles = range(0.0, 2π; length=n + 1)[1:n]
    pts = [(Float64(x) + Float64(r) * cos(θ), Float64(y) + Float64(r) * sin(θ)) for θ in angles]
    return PrimitiveMark(:poly, pts, "", Style(; style...))
end
const Circle = CircleMark

"""
    RectMark(; w=1.0, h=1.0, x=0.0, y=0.0, style...)

A filled rectangle mark of width `w` and height `h` centered at `(x, y)`.
"""
function RectMark(; w::Real=1.0, h::Real=1.0, x::Real=0.0, y::Real=0.0, style...)
    hw, hh = Float64(w) / 2, Float64(h) / 2
    cx, cy = Float64(x), Float64(y)
    pts = [(cx - hw, cy - hh), (cx + hw, cy - hh), (cx + hw, cy + hh), (cx - hw, cy + hh)]
    return PrimitiveMark(:poly, pts, "", Style(; style...))
end
const Rect = RectMark

"""
    PolygonMark(points; style...)

A filled polygon mark with vertices `points` (a vector of `(x, y)` tuples or points).
"""
function PolygonMark(points; style...)
    pts = [(Float64(p[1]), Float64(p[2])) for p in points]
    return PrimitiveMark(:poly, pts, "", Style(; style...))
end

"""
    LineMark(points; style...)

A polyline mark through `points` (a vector of `(x, y)` tuples or points).
"""
function LineMark(points; style...)
    pts = [(Float64(p[1]), Float64(p[2])) for p in points]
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
function SectorMark(r::Real, θ1::Real, θ2::Real; r_inner::Real=0.0, n::Int=32, style...)
    r_outer = Float64(r)
    r_in = Float64(r_inner)
    a1, a2 = Float64(θ1), Float64(θ2)
    angles_outer = range(a1, a2; length=max(2, n))
    outer_pts = [(r_outer * cos(a), r_outer * sin(a)) for a in angles_outer]
    if r_in > 0.0
        angles_inner = range(a2, a1; length=max(2, n))
        inner_pts = [(r_in * cos(a), r_in * sin(a)) for a in angles_inner]
        pts = [outer_pts; inner_pts]
    else
        pts = [(0.0, 0.0); outer_pts]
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
    return PrimitiveMark(:poly, poly_pts, "", Style(; style...))
end

"""
    TextMark(text; x=0.0, y=0.0, style...)

A text mark placed at `(x, y)`.
"""
TextMark(text::AbstractString; x::Real=0.0, y::Real=0.0, style...) =
    PrimitiveMark(:text, [(Float64(x), Float64(y))], String(text), Style(; style...))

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
# data nor the mapping of the header.
inherit(::Layer, line::AbstractMark) = mark_layers(line)

Base.:+(plot::AbstractAlgebraic, m::AbstractMark) =
    _contains_plot(m) ? _PlotOverlay(plot, m) : plot + mark_layers(m)
Base.:+(m::AbstractMark, plot::AbstractAlgebraic) =
    _contains_plot(m) ? m + mark(plot) : mark_layers(m) + plot
function Base.:+(plot::Union{PlotLines, Scaled}, m::AbstractMark)
    _contains_plot(m) && return _PlotOverlay(plot, m)
    plot isa PlotLines ? PlotLines([plot.lines; PlotLine(mark_layers(m), Symbol[], true)]) :
        Scaled(plot.layers + m, plot.scales, plot.texts, plot.legend, plot.theme, plot.coords)
end

function spec(m::AbstractMark, args...; axis=nothing, options...)
    _contains_plot(m) && return _spatial_spec(m, args...; axis=something(axis, (;)), options...)
    isempty(args) || throw(ArgumentError("Bind input data to a chart or use mark(f) for data-driven glyphs."))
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

Place mark `b` immediately to the right of mark `a`, with optional horizontal `spacing`.
"""
function beside(a::AbstractMark, b::AbstractMark; spacing::Real=0.0)
    bba = boundingbox(a)
    bbb = boundingbox(b)
    dx = bba.xmax - bbb.xmin + Float64(spacing)
    return a + T(dx, 0.0) * b
end

"""
    above(a, b; spacing=0.0)

Place mark `a` immediately above mark `b`, with optional vertical `spacing`.
"""
function above(a::AbstractMark, b::AbstractMark; spacing::Real=0.0)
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
            pts = [apply_point(p.transform, x, y) for (x, y) in p.points]
            if _placed(p)
                push!(out_layers, ProcessedLayer(
                    input;
                    plottype=PlacedMark,
                    positional=Any[[[verbatim(p)]]],
                    primary=primary_group,
                    named=dictionary(Pair{Symbol,Any}[]),
                    attributes=input.attributes,
                ))
            elseif p.kind === :poly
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
    mark(f)
    graphic_mark(f)

Map each row's positional arguments `(x, y, ...)` (and named mappings as keywords) through `f` to an
[`AbstractMark`](@ref), such as `mark((x, y) -> T(x, y) * CircleMark(r=0.2))`.
"""
mark(f::Function) = transformation(MarkTransformation(f))
const graphic_mark = mark
