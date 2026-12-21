# Units of the coordinates of shapes: values on the axis, pixels, fractions of the panel and places in
# the space of a scale (including named categories such as `scaled("oak")`).

const _EMPTY_REFS = Pair{Any,Float64}[]

# A coordinate of a shape: a value on the axis, plus pixels, plus fractions of the panel, plus an
# optional linear combination of category references resolved against the axis scale at draw time,
# as in `(scaled("oak") + scaled("pine")) / 2 + pixels(4)`. `origin` says where the coordinate is
# measured from: the zero of the axis (`:data`), the place that the scale of the axis gives a value
# (`:scaled`), the left or bottom edge of the panel (`:edge`), or nothing yet (`:none`, a pure
# offset such as `pixels(14)`).
struct Measure
    data::Float64
    pixel::Float64
    relative::Float64
    origin::Symbol
    refs::Vector{Pair{Any,Float64}}
end
Measure(data::Float64, pixel::Float64, relative::Float64, origin::Symbol) =
    Measure(data, pixel, relative, origin, _EMPTY_REFS)

Base.:(==)(a::Measure, b::Measure) =
    a.data == b.data && a.pixel == b.pixel && a.relative == b.relative &&
    a.origin === b.origin && a.refs == b.refs
Base.hash(m::Measure, h::UInt) = hash((m.data, m.pixel, m.relative, m.origin, m.refs), h)

function _combine_refs(a::Vector{Pair{Any,Float64}}, b::Vector{Pair{Any,Float64}})
    isempty(a) && return b
    isempty(b) && return a
    out = copy(a)
    for (k, w) in b
        i = findfirst(p -> isequal(first(p), k), out)
        if i === nothing
            iszero(w) || push!(out, k => w)
        else
            nw = last(out[i]) + w
            iszero(nw) ? deleteat!(out, i) : (out[i] = k => nw)
        end
    end
    return out
end

function _scale_refs(k::Real, refs::Vector{Pair{Any,Float64}})
    (isempty(refs) || iszero(k)) && return _EMPTY_REFS
    kf = Float64(k)
    return Pair{Any,Float64}[r => kf * w for (r, w) in refs]
end

const _NONE = Measure(0.0, 0.0, 0.0, :none)
_measure(x::Real) = Measure(Float64(x), 0.0, 0.0, :data)
_measure(m::Measure) = m
const _Number = Union{Real,Measure}

_origin(a::Symbol, b::Symbol) = a === :none ? b : b === :none ? a : a === b ? a :
    :scaled in (a, b) && :data in (a, b) ? :scaled : :edge
Base.:+(a::Measure, b::Measure) =
    Measure(a.data + b.data, a.pixel + b.pixel, a.relative + b.relative, _origin(a.origin, b.origin), _combine_refs(a.refs, b.refs))
Base.:+(a::Measure, b::Real) = a + _measure(b)
Base.:+(a::Real, b::Measure) = _measure(a) + b
Base.:-(m::Measure) = Measure(-m.data, -m.pixel, -m.relative, m.origin, _scale_refs(-1.0, m.refs))
Base.:-(a::Union{Measure,Real}, b::Measure) = a + (-b)
Base.:-(a::Measure, b::Real) = a + (-b)
# A term multiplied by zero takes no part in the coordinate, so it does not set where it is measured from.
Base.:*(k::Real, m::Measure) = iszero(k) ? _NONE : Measure(k * m.data, k * m.pixel, k * m.relative, m.origin, _scale_refs(k, m.refs))
Base.:*(m::Measure, k::Real) = k * m
Base.:/(m::Measure, k::Real) = inv(k) * m
Base.iszero(m::Measure) = iszero(m.data) && iszero(m.pixel) && iszero(m.relative) && isempty(m.refs)
Base.zero(::Type{Measure}) = _NONE

# The value of `m` on the axis, for code that draws without a panel, such as the placement of a chart.
function _plain(m::Measure)
    iszero(m.pixel) && iszero(m.relative) && isempty(m.refs) && m.origin in (:data, :none) && return m.data
    throw(ArgumentError("`$m` is in pixels, relative to the panel or in the space of a scale, which only a shape inside a plot can use."))
end
_plain(x::Real) = Float64(x)

_number(x::Real) = isinteger(x) && abs(x) < 1e6 ? Int(x) : x

function Base.show(io::IO, m::Measure)
    terms = String[]
    for (ref, w) in m.refs
        w == 1 ? push!(terms, "scaled($(repr(ref)))") : push!(terms, "$(repr(_number(w))) * scaled($(repr(ref)))")
    end
    if !iszero(m.data)
        if isempty(m.refs) && m.origin === :scaled
            push!(terms, "scaled($(repr(_number(m.data))))")
        else
            push!(terms, repr(_number(m.data)))
        end
    end
    iszero(m.pixel) || push!(terms, "pixels($(repr(_number(m.pixel))))")
    iszero(m.relative) || push!(terms, "relative($(repr(_number(m.relative))))")
    print(io, isempty(terms) ? (m.origin === :edge ? "relative(0)" : m.origin === :scaled ? "scaled(0)" : "0") : join(terms, " + "))
end

"""
    pixels(n)

`n` pixels on screen, the unit of `fontsize` and `markersize`: `visual(Lines, [0, pixels(14)], [0, 0])`
is a line 14 pixels long whatever the limits of the axes. Added to a value on the axis, as in
`T(x, y) * T(0, pixels(4))`, it moves a shape by pixels from that value.
"""
pixels(n::Real) = Measure(0.0, Float64(n), 0.0, :none)

"""
    relative(f)

A fraction `f` of the panel, from its left or bottom edge (`relative(0)`) to its right or top edge
(`relative(1)`): `T(relative(0.85), relative(0.06)) * scalebar` stays in the corner of the panel when
you zoom. A number alone is a value on the axis, and both can appear in one shape.
"""
relative(f::Real) = Measure(0.0, 0.0, Float64(f), :edge)

"""
    scaled(v::Real)
    scaled(category)

The place `v` in the space of the scale of an axis:
- For a real number `v`, `scaled(2.5)` is halfway between the second and third category, or `10^2.5`
  on a `log10` axis.
- For a category value such as `scaled("oak")` (or a `Bool`, `Date`, `Symbol`, etc.), it resolves
  to that category's position on the axis scale at draw time, and supports arithmetic such as
  `scaled("oak") + 0.25` or `(scaled("oak") + scaled("pine")) / 2`.
"""
scaled(v::Real) = Measure(Float64(v), 0.0, 0.0, :scaled)
scaled(v::Bool) = Measure(0.0, 0.0, 0.0, :scaled, Pair{Any,Float64}[v => 1.0])
scaled(v) = Measure(0.0, 0.0, 0.0, :scaled, Pair{Any,Float64}[v => 1.0])
