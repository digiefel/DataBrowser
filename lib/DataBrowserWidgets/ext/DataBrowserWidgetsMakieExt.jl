# The widgets for the code of plots: Makie's colors, and the symbols that have a meaning in Makie, such as `:dash` and `:viridis`.
module DataBrowserWidgetsMakieExt

using DataBrowserCore: Workspace

"""
    Colors

The color picker, for each way to write a color: `:crimson`, `"#dc143c"`, `RGBf(1, 0, 0)`, `colorant"red"`, and `(:gray, 0.5)` with an opacity.
"""
module Colors

import DataBrowserAPI
import DataBrowserCore
import DataBrowserWidgets: choice, choices, listed, sample, widget
using DataBrowserAPI: AbstractView
using Makie: Makie, RGBAf, RGBf

# `text` is the color as the code has it, and `color` is its red, green, blue and opacity, such as `"#dc143cff"`. The output is the list of the colors with a name,
# and the selection is the chosen color, which can be another one.
struct ColorView <: AbstractView
    text::String
    color::String
end
DataBrowserCore.as_code(view::ColorView) = view.text
DataBrowserAPI.output(_, ::ColorView) = listed(:color)
DataBrowserAPI.selection(_, view::ColorView) = parse(RGBAf, view.color)
sample(view::ColorView) = view.color[1:7]

choices(::Val{:color}) = COLORS()
const COLORS = OncePerProcess{Vector{Pair{Symbol,String}}}() do
    return [Symbol(name) => hex(RGBf(rgb ./ 255...)) for (name, rgb) in sort!(collect(Makie.Colors.color_names))]
end
choice(::Val{:color}, color) = picker(parse(RGBAf, color))

widget(text::AbstractString) = occursin(r"^#([0-9a-fA-F]{3,4}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$", text) ? picker(parse(RGBAf, text)) : nothing
widget(::typeof(Makie.Colors.var"@colorant_str"), text::AbstractString) = picker(parse(RGBAf, text))
widget(T::Union{Type{<:Makie.Colors.AbstractRGB},Type{<:Makie.Colors.TransparentRGB}}, parts::Real...) = picker(T(parts...))
function widget(::typeof(tuple), color::Union{Symbol,AbstractString}, opacity::Real)
    found = widget(color)
    view = found isa Function ? found("", "") : nothing
    return view isa ColorView ? picker(RGBAf(parse(RGBf, view.color[1:7]), opacity)) : nothing
end
picker(color) = (text, _) -> ColorView(text, hex(RGBAf(color), :rrggbbaa))
hex(color, digits...) = "#" * lowercase(Makie.Colors.hex(color, digits...))

end

"""
    PlotSymbols

The widgets that choose a line style, a marker or a colormap, each with a sample, and the two sliders for an interval, such as `0.5 .. 3`.
"""
module PlotSymbols

import DataBrowserAPI
import DataBrowserCore
import DataBrowserWidgets: choices, widget
using DataBrowserAPI: AbstractView
using Makie: Makie, RGBf

struct IntervalView <: AbstractView
    low::String
    high::String
end
DataBrowserCore.as_code(view::IntervalView) = Expr(:call, :.., Meta.parse(view.low), Meta.parse(view.high))
DataBrowserAPI.output(_, view::IntervalView) = Makie.:(..)(Meta.parse(view.low), Meta.parse(view.high))
widget(::typeof(Makie.:(..)), low::Real, high::Real) = (text, _) -> IntervalView(strip.(split(text, ".."; limit=2))...)

choices(::Val{:marker}) = MARKERS
## The length of each dash and of each gap, in widths of the line.
choices(::Val{:linestyle}) = [:solid => "", :dash => "3 3", :dot => "1 2", :dashdot => "3 3 1 3", :dashdotdot => "3 3 1 3 1 3"]
choices(::Val{:colormap}) = COLORMAPS()
const COLORMAPS = OncePerProcess{Vector{Pair{Symbol,String}}}() do
    names = sort!(filter!(!is_shorter_colormap, Symbol.(collect(Makie.all_gradient_names))); by=name -> (!(name in COMMON_COLORMAPS), lowercase(String(name))))
    return [name => colormap_sample(Makie.to_colormap(name)) for name in names]
end
colormap_sample(colors) = join(("#" * lowercase(Makie.Colors.hex(RGBf(color))) for color in colors[round.(Int, range(1, length(colors), min(12, length(colors))))]), ' ')
# Makie lists some colormaps again with fewer colors, such as `:acton10` and `:Accent_3`. They are left out, as they would fill the list.
is_shorter_colormap(name) = (whole = match(r"^(.*?)_?\d+$", String(name)); whole !== nothing && String(whole[1]) in Makie.all_gradient_names)
const COMMON_COLORMAPS = (:viridis, :magma, :inferno, :plasma, :cividis, :turbo, :batlow, :balance, :grays)
const MARKERS = [:circle => "●", :rect => "■", :diamond => "◆", :utriangle => "▲", :dtriangle => "▼", :ltriangle => "◀", :rtriangle => "▶", :cross => "✚", :xcross => "✖",
    :pentagon => "⬟", :hexagon => "⬢", :star4 => "✦", :star5 => "★", :star6 => "✶", :star8 => "✸", :vline => "|", :hline => "―"]

end

function __init__()
    foreach(mod -> DataBrowserCore.add_module!(string(nameof(mod)), mod), (Colors, PlotSymbols))
    return nothing
end

end
