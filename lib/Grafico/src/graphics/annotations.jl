# First-class overlay annotations: `annotate(PlotType, args...; kwargs...)`, `Callout`, and
# `LabelBox`. Unlike `visual(...)`, an `AnnotationMark` never inherits `@plot` header mappings or
# grouping, stays out of legends, defaults to `inspectable = false` and `autolimits = false`, and
# accepts mixed data/pixel/relative/scaled coordinates directly.

"""
    AnnotationMark

An overlay graphic created by [`annotate`](@ref). Unlike [`visual`](@ref) data layers, an
`AnnotationMark` never inherits header mappings or grouping, does not contribute to legends, and
defaults to `autolimits = false` and `inspectable = false`.
"""
struct AnnotationMark <: AbstractMark
    mark::Union{AbstractMark,Layer}
    autolimits::Bool
    inspectable::Bool
    code::Any
end

"""
    Callout

Built-in annotation mark for a leader arrow and optional framed text label, used via
`annotate(Callout, x, y; text, ...)`.

## Keywords

- `text`: Label string (default `""`).
- `offset`: `(dx, dy)` offset from `(x, y)` to the label anchor (default `(pixels(55), pixels(-20))`).
- `tx`, `ty`: Explicit label anchor coordinates overriding `offset`.
- `color`: Arrow color and default text color (default `:black`).
- `textcolor`: Text color override (defaults to `color`).
- `bgcolor`: Card background fill (default `(:white, 0.92)`; `nothing` or `false` disables the box).
- `bordercolor`, `borderwidth`: Card border styling (defaults `:gray55`, `1.0`).
- `fontsize`, `linewidth`, `linestyle`, `arrowsize`, `rotation`: Typography and arrow styling.
- `align`: Text alignment tuple; when `nothing` (default), chosen automatically from the offset direction.
"""
struct Callout end

"""
    LabelBox

Built-in annotation mark for a framed text card or formatted [`apply`](@ref) summary box, used via:

- `annotate(LabelBox, x, y; text, ...)`
- `annotate(LabelBox, x, y, res::Result; title = nothing, digits = 3, ...)`
- `annotate(LabelBox, res::Result; x = relative(0.04), y = relative(0.94), title = nothing, digits = 3, ...)`

## Keywords

- `text`: Label string (when no `Result` is supplied).
- `title`, `digits`: Optional header and significant digits (default `3`) when formatting a `Result`.
- `bgcolor`: Card background fill (default `(:white, 0.92)`; `nothing` or `false` disables the box).
- `bordercolor`, `borderwidth`: Card border styling (defaults `:gray55`, `1.0`).
- `color`: Text color (default `:black`).
- `fontsize`, `align`, `rotation`: Typography styling (default `fontsize = 12`, `align = (:left, :top)`).
"""
struct LabelBox end

# Build `[card_bg, text]` primitive marks for a framed (or unframed) text label at `(lx, ly)`.
function _text_card_marks(
    lx,
    ly,
    txt::String;
    color=:black,
    bgcolor=(:white, 0.92),
    bordercolor=:gray55,
    borderwidth::Real=1.0,
    fontsize::Real=12,
    align=(:left, :top),
    rotation::Real=0.0,
)
    fs = Float32(fontsize)
    resolved_align = _normalize_align(align)
    marks = AbstractMark[]
    if !isempty(txt) && bgcolor !== nothing && bgcolor !== false
        bsize, boff = _card_dims_and_offset(txt, fs, resolved_align)
        push!(
            marks,
            PrimitiveMark(
                Scatter,
                [(_measure(lx), _measure(ly))],
                (;
                    marker=Makie.Rect,
                    markersize=bsize,
                    markerspace=:pixel,
                    marker_offset=boff,
                    color=bgcolor,
                    strokecolor=bordercolor,
                    strokewidth=Float32(borderwidth),
                ),
                MarkTransform(),
            ),
        )
    end
    if !isempty(txt)
        push!(
            marks,
            PrimitiveMark(
                Makie.Text,
                [(_measure(lx), _measure(ly))],
                (; text=txt, fontsize=fs, color=color, align=resolved_align, rotation=Float32(rotation)),
                MarkTransform(),
            ),
        )
    end
    return marks
end

function _auto_callout_align(dx::Measure, dy::Measure)
    hx = dx.data + dx.pixel + dx.relative
    hy = dy.data + dy.pixel + dy.relative
    if abs(hx) >= abs(hy)
        return hx >= 0 ? (:left, :center) : (:right, :center)
    else
        return hy >= 0 ? (:center, :bottom) : (:center, :top)
    end
end

function _build_callout_mark(
    x,
    y;
    text::AbstractString="",
    offset=(pixels(55), pixels(-20)),
    tx=nothing,
    ty=nothing,
    color=:black,
    textcolor=nothing,
    bgcolor=(:white, 0.92),
    bordercolor=:gray55,
    borderwidth::Real=1.0,
    fontsize::Real=12,
    linewidth::Real=1.6,
    linestyle=:solid,
    arrowsize::Real=9,
    rotation::Real=0.0,
    align=nothing,
)
    px, py = _measure(x), _measure(y)
    dx = _measure(offset[1])
    dy = _measure(offset[2])
    lx = tx === nothing ? px + dx : _measure(tx)
    ly = ty === nothing ? py + dy : _measure(ty)
    resolved_align = if align !== nothing
        _normalize_align(align)
    elseif tx !== nothing || ty !== nothing
        _auto_callout_align(lx - px, ly - py)
    else
        _auto_callout_align(dx, dy)
    end
    arrow = PrimitiveMark(
        Arrows2D,
        [(lx, ly), (px, py)],
        (;
            color=color,
            shaftwidth=Float32(linewidth),
            tipwidth=Float32(arrowsize),
            tiplength=Float32(arrowsize),
            linestyle=linestyle,
        ),
        MarkTransform(),
    )
    cards = _text_card_marks(
        lx,
        ly,
        String(text);
        color=something(textcolor, color),
        bgcolor,
        bordercolor,
        borderwidth,
        fontsize,
        align=resolved_align,
        rotation,
    )
    return CompositeMark(AbstractMark[arrow; cards])
end

function _build_labelbox_mark(
    x,
    y,
    content=nothing;
    text=nothing,
    title=nothing,
    digits::Integer=3,
    color=:black,
    bgcolor=(:white, 0.92),
    bordercolor=:gray55,
    borderwidth::Real=1.0,
    fontsize::Real=12,
    align=(:left, :top),
    rotation::Real=0.0,
)
    txt = if content isa Result
        _format_fit_result(content; digits=Int(digits), title)
    elseif text !== nothing
        String(text)
    elseif content !== nothing
        string(content)
    else
        ""
    end
    marks = _text_card_marks(
        x,
        y,
        txt;
        color,
        bgcolor,
        bordercolor,
        borderwidth,
        fontsize,
        align,
        rotation,
    )
    return CompositeMark(marks)
end

_as_vec(v::AbstractVector) = v
_as_vec(v) = [v]

function _span_mark(P::Type, args, kw::NamedTuple)
    length(args) == 2 || throw(ArgumentError("annotate($P, ...) expects two endpoints (lo, hi)."))
    lo_v, hi_v = _as_vec(args[1]), _as_vec(args[2])
    length(lo_v) == length(hi_v) || throw(ArgumentError("annotate($P, ...) endpoints must have equal length."))
    parts = AbstractMark[]
    for (a, b) in zip(lo_v, hi_v)
        pts = P <: Makie.VSpan ?
            [(_measure(a), relative(0)), (_measure(b), relative(0)), (_measure(b), relative(1)), (_measure(a), relative(1))] :
            [(relative(0), _measure(a)), (relative(1), _measure(a)), (relative(1), _measure(b)), (relative(0), _measure(b))]
        push!(parts, PrimitiveMark(Poly, pts, kw, MarkTransform()))
    end
    return length(parts) == 1 ? only(parts) : CompositeMark(parts)
end

function _refline_mark(P::Type, args, kw::NamedTuple)
    length(args) == 1 || throw(ArgumentError("annotate($P, ...) expects a single value or vector of values."))
    vals = _as_vec(only(args))
    parts = AbstractMark[]
    for v in vals
        pts = P <: Makie.HLines ?
            [(relative(0), _measure(v)), (relative(1), _measure(v))] :
            [(_measure(v), relative(0)), (_measure(v), relative(1))]
        push!(parts, PrimitiveMark(Lines, pts, kw, MarkTransform()))
    end
    return length(parts) == 1 ? only(parts) : CompositeMark(parts)
end

"""
    annotate(PlotType, args...; autolimits=false, inspectable=false, kwargs...) -> AnnotationMark
    annotate(mark::AbstractMark; autolimits=false, inspectable=false) -> AnnotationMark

Create a non-data overlay layer for a [`@plot`](@ref) block or via `plot + annotate(...)` /
`plot * annotate(...)`.

Unlike [`visual`](@ref), `annotate` never inherits the plot header's `data`, `mapping`,
grouping, or scales, stays out of legends, and defaults to `autolimits = false` and
`inspectable = false`.

Positional coordinates accept plain numbers, [`apply`](@ref) result fields (`peak.t`, `peak.y`),
[`pixels`](@ref), [`relative`](@ref), [`scaled`](@ref) (including named categories such as
`scaled("oak")`), and mixed arithmetic such as `peak.y + pixels(8)`.

Supported targets include:
- Reference spans and lines: `VSpan`, `HSpan`, `HLines`, `VLines`, `ABLines`.
- Standard Makie primitives: `Makie.Text`, `Lines`, `Scatter`, `ScatterLines`, `LineSegments`,
  `Poly`, `Arrows2D`.
- Built-in annotation marks: [`Callout`](@ref) and [`LabelBox`](@ref).
- Geometric marks: `CircleMark`, `RectMark`, `SectorMark`, or any custom mark struct.
"""
function annotate(
    P::Type,
    args...;
    autolimits::Bool=false,
    inspectable::Bool=false,
    kwargs...,
)::AnnotationMark
    kw = NamedTuple(kwargs)
    code_info = (P, args, kw)
    mark = if P === Callout
        if isempty(args)
            x = get(kw, :x, 0.0)
            y = get(kw, :y, 0.0)
            rest = Base.structdiff(kw, NamedTuple{(:x, :y)})
            _build_callout_mark(x, y; rest...)
        elseif length(args) == 2
            _build_callout_mark(args[1], args[2]; kw...)
        else
            throw(ArgumentError("annotate(Callout, x, y; text = ...) expects two coordinates `(x, y)`."))
        end
    elseif P === LabelBox
        if isempty(args)
            x = get(kw, :x, relative(0.04))
            y = get(kw, :y, relative(0.94))
            rest = Base.structdiff(kw, NamedTuple{(:x, :y)})
            _build_labelbox_mark(x, y; rest...)
        elseif length(args) == 1 && args[1] isa Result
            x = get(kw, :x, relative(0.04))
            y = get(kw, :y, relative(0.94))
            rest = Base.structdiff(kw, NamedTuple{(:x, :y)})
            _build_labelbox_mark(x, y, args[1]; rest...)
        elseif length(args) == 2
            _build_labelbox_mark(args[1], args[2]; kw...)
        elseif length(args) == 3
            _build_labelbox_mark(args[1], args[2], args[3]; kw...)
        else
            throw(ArgumentError("annotate(LabelBox, ...) expects `(res)`, `(x, y)`, or `(x, y, content)`."))
        end
    elseif P <: Makie.VSpan || P <: Makie.HSpan
        _span_mark(P, args, kw)
    elseif P <: Makie.HLines || P <: Makie.VLines
        _refline_mark(P, args, kw)
    elseif P <: Makie.ABLines
        length(args) == 2 || throw(ArgumentError("annotate(ABLines, intercept, slope; ...) expects two arguments."))
        visual(P, args...; inspectable, legend=(; visible=false), kw...)
    elseif P <: PointShape || P <: Arrows2D
        built = shape(P, args, kw)
        built === nothing && throw(ArgumentError("annotate($P, ...) could not construct a shape from the given arguments."))
        built
    elseif !(P <: Makie.Plot)
        built = fixed_shape(visual(P, args...; kw...))
        built === nothing && throw(ArgumentError("annotate($P, ...) requires all fields of `$P` to be fixed."))
        built
    else
        throw(ArgumentError("annotate does not support Makie plot type `$P`."))
    end
    return AnnotationMark(mark, autolimits, inspectable, code_info)
end

function annotate(m::AbstractMark; autolimits::Bool=false, inspectable::Bool=false)::AnnotationMark
    inner = m isa AnnotationMark ? m.mark : m
    return AnnotationMark(inner, autolimits, inspectable, nothing)
end

primitives(a::AnnotationMark) = a.mark isa AbstractMark ? primitives(a.mark) : PrimitiveMark[]
_contains_plot(a::AnnotationMark) = a.mark isa AbstractMark && _contains_plot(a.mark)
Base.:*(t::MarkTransform, a::AnnotationMark) =
    a.mark isa AbstractMark ? AnnotationMark(t * a.mark, a.autolimits, a.inspectable, nothing) :
    throw(ArgumentError("Cannot apply a geometric transform to an ABLines annotation."))

function mark_layers(a::AnnotationMark)::Layers
    a.mark isa Layer && return Layers([a.mark])
    return Layers([
        visual(PlacedMark, [verbatim(p)]; autolimits=a.autolimits, inspectable=a.inspectable) for
        p in primitives(a.mark)
    ])
end

function mark_plotspecs(a::AnnotationMark)::Vector{Makie.PlotSpec}
    a.mark isa AbstractMark || return Makie.PlotSpec[]
    return [
        Makie.PlotSpec(PlacedMark, PrimitiveMark[p]; autolimits=a.autolimits, inspectable=a.inspectable) for
        p in primitives(a.mark)
    ]
end

boundingbox(a::AnnotationMark) = boundingbox(a.mark)

# Each plot of a sum takes the annotation, on its own axes.
apply_modifier(plot::Graphic, ann::AnnotationMark) = is_sum(plot) ? on_terms(plot, ann) :
    Accessors.@set plot.lines = [plot.lines; PlotLine(InputLine(ann, nothing), Symbol[], true)]
Base.:*(plot::PlotSpecObject, ann::AnnotationMark) = apply_modifier(Graphic(plot), ann)
Base.:*(ann::AnnotationMark, plot::PlotSpecObject) = apply_modifier(Graphic(plot), ann)
