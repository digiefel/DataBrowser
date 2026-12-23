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
    ## A limit that is `nothing` follows the plots of the inset.
    xlimits::Union{Nothing,NTuple{2,Union{Nothing,Float64}}}
    ylimits::Union{Nothing,NTuple{2,Union{Nothing,Float64}}}
    show_box::Bool
    kwargs::NamedArguments
end

"""
    inset(; bbox=(0.56, 0.95, 0.56, 0.95), xlimits=nothing, ylimits=nothing, show_box=true, visible=true, kwargs...) -> InsetSpec

Add a zoomed inset axis inside a panel, either inside [`@plot`](@ref) or via `plot * inset(...)`.

## Keywords

- `bbox`: `(xmin, xmax, ymin, ymax)` as fractions of the host panel from `0` to `1`.
- `xlimits`, `ylimits`: Zoom limits `(lo, hi)` for the inset axis, as numbers or dates (default `nothing`,
  inheriting auto limits).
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
    number(limit) = limit === nothing ? nothing : Float64(_axis_limit_val(limit))
    xl = xlimits === nothing ? nothing : (number(xlimits[1]), number(xlimits[2]))
    yl = ylimits === nothing ? nothing : (number(ylimits[1]), number(ylimits[2]))
    return InsetSpec(id, visible, b, xl, yl, show_box, NamedArguments(kwargs))
end

"""
    Layout(; kwargs...) -> Layout

Configure grid sizing, spacing, axis linking, and facet layout for a plot, or for a grid of plots such as
`Graphic([a b])` (see [`Graphic`](@ref)). Use inside [`@plot`](@ref) or multiply with a plot (`plot * Layout(...)`).

## Grid sizing and spacing

Forwarded to Makie's `GridLayout`:

- `colsizes`, `rowsizes`: Vector of `Auto`, `Relative`, `Fixed`, or numeric pixel sizes (e.g.
  `[Auto(2), Auto(1)]`).
- `colgaps`, `rowgaps`: Gap size(s); a plain number is interpreted as `Fixed` pixels.
- `alignmode`: Grid alignment mode (e.g. `Inside()`, `Outside()`).

## Sharing axes, labels and legends between panels

- `linkxaxes`, `linkyaxes`: Which panels of a plot with facets have the same limits, also after a zoom. An
  axis links to the one with the same name in the other panels: `y` to `y`, `y2` to `y2`. To link `y` to `y2`
  in one panel, see `link` of [`Axes`](@ref).
  - `:all` or `true`: all panels.
  - `:rowwise` for `linkyaxes`, `:colwise` for `linkxaxes`: the panels of a row, or of a column.
  - `:minimal`: the panels of a row or column if their axes show the same variable, and none otherwise.
  - `:none` or `false`: no panels, so each one has its own numbers.
  - `automatic`, the default: all panels if they show the same variable, otherwise as `:minimal`.

"Link" is about limits, and "share" about what is drawn only once:

- `sharexlabel`, `shareylabel`: Which panels share the label of an axis.
  - `:all` or `true`: one label for all panels, which need the same one.
  - `:rowwise` for `shareylabel`, `:colwise` for `sharexlabel`: one for each row, or column.
  - `:none` or `false`: a label at each panel.
  - `automatic`, the default: in a plot with facets, all panels if they have the same label. Otherwise the
    panels that share their ticks.
- `sharexticks`, `shareyticks`: `true` draws the ticks and their numbers only on the outer panels, and `false` on
  each panel. By default, linked panels share them.
- `sharelegend`: `true` draws one legend for several plots, as in `Graphic([a b]) * Layout(sharelegend = true)`. The
  sections with the same title become one. By default, each plot has its own. The panels of a plot with facets
  always share a legend.
- `legendposition`: where the legend of a plot, or the shared legend of a grid, stands. `:right`, the default,
  `:left`, `:top` and `:bottom` put it beside the panels, and `:inside` over the first one. A cell such as `(2, 2)`
  or `(2, 1:2)` puts it in that cell of the grid: over a panel, or in an empty cell. It takes the place of the
  `position` of `Theme(Legend = ...)`, which gives the default. Beside the panels, the legend takes no part of
  `colsizes` and `rowsizes`.

These settings hold for the panels of a plot with facets, and for the plots of a grid. If
several axes of the plots in a grid have labels on the same side, such as `y2` and `y3` on the right, `:all` draws
one label for each row.

## Faceting options

- `cols`, `rows`, `by_col`: Grid wrapping shape for `wrap` facets.
- `wrap`, `col`, `row`: Named tuples of per-facet scale settings (e.g. `title`, `categories`, `legend`).
- `size`: Panel sizing policy (see [`FacetSize`](@ref)).
"""
struct Layout
    settings::NamedArguments
end

# The settings of a `Layout` that arrange the facets of one plot.
const _FACETING_KEYS = (:cols, :rows, :by_col, :wrap, :col, :row, :size)

# The settings of Makie's `GridLayout`.
const _GRID_LAYOUT_KEYS = (:colsizes, :rowsizes, :colgaps, :rowgaps, :alignmode, :tellheight, :tellwidth, :halign, :valign)

function Layout(; kwargs...)
    for key in keys(kwargs)
        key in _PANEL_LAYOUT_KEYS || key in _GRID_LAYOUT_KEYS || throw(ArgumentError(
            "`Layout` has no setting `$key`. It has $(join(string.("`", (_PANEL_LAYOUT_KEYS..., _GRID_LAYOUT_KEYS...), "`"), ", ", " and "))."))
    end
    return Layout(NamedArguments(kwargs))
end
