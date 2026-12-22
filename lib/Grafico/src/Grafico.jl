"""
Declarative grammar of graphics built on `Makie` and `Makie.SpecApi`.
"""
module Grafico

using Makie: Lines, Scatter, boundingbox
using PrecompileTools: @compile_workload, @setup_workload

export Smooth
export @plot, @invisible, @manipulate, manipulate, figure, spec, ydims, apply, scaled, pixels, results
export Graphic, Axes, Scales, Layout, Inspector
export annotate, Callout, LabelBox, inset
public mark_handles
public graphic, evaluate_code, graphic_input, sample_columns, has_data, set_line, set_visual, set_plottype, set_visible, add_line, remove_line, move_line
public set_mapping, set_analysis, set_scale, set_axes, set_theme, set_inspector
public add_inset, set_inset, remove_inset, set_layout, move_mark
export AbstractMark, CircleMark, RectMark, SectorMark, T, U, R, relative
export XChannel, YChannel, ZChannel, DeltaXChannel, DeltaYChannel, ColorChannel, SizeChannel, LineStyleChannel, MarkerChannel
export boundingbox, anchor, beside, above, atop
export hideinnerdecorations!, deleteemptyaxes!, theme_blank
export Motion, MotionPlan, to, along, sequence, together, stagger, retime, hold
public plan, seek!, duration
export Layer, Layers, ProcessedLayer, ProcessedLayers, zerolayer
export Entry, AxisEntries, FigureGrid
export renamer, binned, verbatim, presorted, cols
export visual, subvisual, transformation, data, geodata, dims, mapping
export draw, facet!, colorbar!, legend!, paginate
export pregrouped, direct, from_continuous, wrapped, clipped, FacetSize, show_channels

include("dict.jl")
include("helpers.jl")
include("units.jl")
include("scales.jl")
include("algebra/layer.jl")
include("entries.jl")
include("facet.jl")
include("algebra/layers.jl")
include("algebra/select.jl")
include("algebra/processing.jl")
include("recipes/choropleth.jl")
include("recipes/smooth.jl")
include("channels.jl")
include("transformations/visual.jl")
include("transformations/_missingfilter.jl")
include("guides/guides.jl")
include("guides/legend.jl")
include("guides/colorbar.jl")
include("draw.jl")
include("paginate.jl")
include("apply.jl")
include("spaces.jl")
include("inspector.jl")
include("annotations.jl")
include("declaration.jl")
include("expansion.jl")
include("figure.jl")
include("compose.jl")
include("layout.jl")
include("sum.jl")
include("places.jl")
include("zoom.jl")
include("panels.jl")
include("marks.jl")
include("graphics/placed.jl")
include("graphics/markplot.jl")
include("graphics/annotations.jl")
include("manipulate.jl")
include("reactive.jl")
include("code.jl")
include("editing.jl")
include("graphics/plotmarks.jl")
include("graphics/frames.jl")
include("motion/values.jl")
include("motion/definitions.jl")
include("motion/plan.jl")
include("motion/derive/registry.jl")
include("motion/derive/origins.jl")
include("motion/derive/model.jl")
include("motion/derive/render.jl")
include("motion/derive/compile.jl")
include("motion/morph/model.jl")
include("motion/morph/normalize.jl")
include("motion/morph/fade.jl")
include("motion/morph/blend.jl")
include("motion/morph/layout.jl")
include("motion/morph/render.jl")
include("motion/morph/snapshot.jl")
include("save.jl")

@setup_workload begin
    rows = [(x=x, y=2x + offset, chip=chip)
        for (chip, offset) in (("A", 1.0), ("B", 3.0)) for x in (1.0, 2.0, 3.0)]
    @compile_workload begin
        ordinary = @plot data(rows) * mapping(:x, :y; color=binned(:chip)) begin
            visual(Scatter)
            visual(Lines)
            Scales(color = (; labels = "chip $(:chip)"))
        end
        figure(ordinary)
        edited = set_visual(ordinary, 1, :markersize, 10)
        edited = set_visible(set_visual(edited, 1, :color, :crimson), 2, false)
        edited = set_theme(set_theme(edited, :Legend, :position, :inside), :Legend, :halign, 0.9)
        edited = set_theme(edited; base = :dark, key = :fontsize, value = 16)
        edited = set_axes(set_mapping(edited, nothing, :x, binned(:chip)), :yscale, log10)
        edited = set_inspector(edited, Inspector(:chip; title = "T", digits = 3))
        figure(edited)
        repr(edited)
    end
end

end
