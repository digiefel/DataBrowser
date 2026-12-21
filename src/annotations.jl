using GeometryBasics: Point2f, Rect2f, Vec2f
using Makie: Makie, Colorant, Colors, RGBAf, Observables

# The text of one value of a result: a number rounded to `digits` significant digits, any other value
# as it prints.
function _format_fit_value(val, digits::Int)::String
    val isa Union{Integer,Base.IEEEFloat} && isfinite(val) && return inspected(val; digits)
    return string(val)
end

function _format_fit_result(res; digits::Int=3, title=nothing)::String
    groups = group_values(res)
    group_cols = getfield(res, :keys)
    group_set = Set{Symbol}(group_cols)
    multi = length(groups) > 1
    lines = String[]
    title === nothing || push!(lines, string(title))
    for g in groups
        param_parts = String[]
        for k in keys(g)
            k in group_set && continue
            push!(param_parts, "$k = $(_format_fit_value(g[k], digits))")
        end
        body = multi ? join(param_parts, ", ") : join(param_parts, "\n")
        if multi
            gparts = ["$c = $(g[c])" for c in unique(group_cols) if haskey(g, c)]
            prefix = isempty(gparts) ? "" : "[" * join(gparts, ", ") * "] "
            push!(lines, prefix * body)
        else
            isempty(body) || push!(lines, body)
        end
    end
    return join(lines, "\n")
end

function _normalize_align(align)
    if align isa Tuple && length(align) == 2
        return (align[1], align[2])
    end
    return (:center, :center)
end

function _card_dims_and_offset(txt::String, fs::Float32, align)
    lines = split(txt, '\n')
    max_chars = isempty(lines) ? 0 : maximum(length, lines)
    n_lines = max(1, length(lines))
    box_w = max(24.0f0, Float32(max_chars) * fs * 0.51f0 + 14.0f0)
    box_h = max(18.0f0, Float32(n_lines) * fs * 1.28f0 + 10.0f0)
    ha, va = _normalize_align(align)
    ox = ha === :left ? box_w * 0.5f0 - 4.0f0 : ha === :right ? -box_w * 0.5f0 + 4.0f0 : 0.0f0
    oy = va === :bottom ? box_h * 0.5f0 - 3.0f0 : va === :top ? -box_h * 0.5f0 + 3.0f0 : 0.0f0
    return Vec2f(box_w, box_h), Vec2f(ox, oy)
end

"""
    InsetSpec

Specification for a zoom inset axis placed inside a panel, created by [`inset`](@ref).
"""
struct InsetSpec
    id::Int
    visible::Bool
    bbox::NTuple{4,Float64}
    xlimits::Union{Nothing,Tuple{Any,Any}}
    ylimits::Union{Nothing,Tuple{Any,Any}}
    show_box::Bool
    kwargs::NamedTuple
end

"""
    inset(; bbox=(0.56, 0.95, 0.56, 0.95), xlimits=nothing, ylimits=nothing, show_box=true, visible=true, kwargs...) -> InsetSpec

Add a zoomed inset axis inside a panel, either inside [`@plot`](@ref) or via `plot * inset(...)`.

## Keywords

- `bbox`: `(xmin, xmax, ymin, ymax)` as fractions of the host panel from `0` to `1`.
- `xlimits`, `ylimits`: Zoom limits `(lo, hi)` for the inset axis (default `nothing`, inheriting auto limits).
- `show_box`: Draw a bounding box on the host axis highlighting the zoomed region (default `true`).
- `bordercolor`, `borderwidth`: Styling for the host highlight box (defaults `:gray40`, `1.5`).
- `backgroundcolor`: Inset axis background color (default `:white`).
- `title`, `xlabel`, `ylabel`: Optional labels forwarded to the inset axis.
- `visible`: Toggle visibility of the inset (default `true`).
"""
function inset(;
    id::Int=0,
    visible::Bool=true,
    bbox=(0.56, 0.95, 0.56, 0.95),
    xlimits=nothing,
    ylimits=nothing,
    show_box::Bool=true,
    kwargs...,
)::InsetSpec
    b = (Float64(bbox[1]), Float64(bbox[2]), Float64(bbox[3]), Float64(bbox[4]))
    xl = xlimits === nothing ? nothing : (xlimits[1], xlimits[2])
    yl = ylimits === nothing ? nothing : (ylimits[1], ylimits[2])
    return InsetSpec(id, visible, b, xl, yl, show_box, NamedTuple(kwargs))
end

"""
    Layout(; kwargs...) -> Layout

Configure grid sizing, spacing, axis linking, and facet layout for a plot or
[`ComposedFigure`](@ref). Use inside [`@plot`](@ref) or multiply with a plot (`plot * Layout(...)`).

## Grid sizing and spacing

Forwarded to Makie's `GridLayout`:

- `colsizes`, `rowsizes`: Vector of `Auto`, `Relative`, `Fixed`, or numeric pixel sizes (e.g.
  `[Auto(2), Auto(1)]`).
- `colgaps`, `rowgaps`: Gap size(s); a plain number is interpreted as `Fixed` pixels.
- `alignmode`: Grid alignment mode (e.g. `Inside()`, `Outside()`).

## Axis linking and decoration hiding

- `linkxaxes`, `linkyaxes`: Axis linking mode (`:none`, `:all`, `:colwise`, `:rowwise`, or `true`/`false`).
- `hidexdecorations`, `hideydecorations`: Hide inner panel tick labels/ticks (`automatic`, `true`, or `false`).
- `singlexlabel`, `singleylabel`: Collapse repeated facet axis labels into one spanning label (`automatic`, `true`, or `false`).

## Faceting options

- `cols`, `rows`, `by_col`: Grid wrapping shape for `wrap` facets.
- `wrap`, `col`, `row`: Named tuples of per-facet scale settings (e.g. `title`, `categories`, `legend`).
- `size`: Panel sizing policy (see [`FacetSize`](@ref)).
"""
struct Layout
    settings::NamedTuple
end

Layout(; kwargs...) = Layout(NamedTuple(kwargs))
