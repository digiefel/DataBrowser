"""
Declarative grammar of graphics built on `Makie` and `Makie.SpecApi`.
"""
module Grafico

using Makie: Lines, Scatter, boundingbox
using PrecompileTools: @compile_workload, @setup_workload

export @plot, @invisible, @manipulate, manipulate, figure, spec, ydims, fit, aggregate
export coord, legend, plot_theme, ComposedFigure
export annotate, inset, layout, colorbar
export inspector, editable, to_code
public document, editable_plot, ensure_editable!, parse_plot_document, parse_plot_code, compile_document
public set_visual!, remove_visual!, set_layer_visible!, set_layer_plottype!, add_layer!, remove_layer!, move_layer!
public set_mapping!, remove_mapping!, set_analysis!, set_scale!, remove_scale!
public set_coord!, set_legend!, remove_legend!, set_theme!, set_inspector!
public set_visual_expr!, set_coord_expr!, set_scale_expr!, set_legend_expr!, set_legend_position!, set_theme_expr!, available_columns
public add_annotation!, set_annotation_expr!, move_annotation!, set_annotation_visible!, remove_annotation!
public add_inset!, set_inset_expr!, move_inset!, remove_inset!, set_layout_expr!, set_colorbar_expr!
public is_mark, mark_handles, add_mark!, set_mark!, move_mark!
public graphic, set_line, set_visual, set_plottype, set_visible, add_line, remove_line, move_line
public set_mapping, set_analysis, set_scale, set_coord, set_legend, set_theme, set_inspector
public add_inset, set_inset, remove_inset, set_layout, set_colorbar, move_mark
export AbstractMark, CircleMark, RectMark, PolygonMark, LineMark, Segment, TextMark, T, U, R, Style, mark, graphic_mark
export VSpanMark, HSpanMark, VLineMark, HLineMark, ArrowMark, rel, px
export SectorMark, Wedge, RibbonMark
export boundingbox, anchor, beside, above, atop
export hideinnerdecorations!, deleteemptyaxes!
export Motion, MotionPlan, to, along, sequence, together, stagger, retime, hold
public plan, seek!, duration
export Layer, Layers, ProcessedLayer, ProcessedLayers, zerolayer
export Entry, AxisEntries, FigureGrid
export renamer, sorter, nonnumeric, verbatim, presorted, cols
export density, histogram, linear, smooth, expectation, frequency, contours, filled_contours, groupreduce
export visual, subvisual, transformation, data, geodata, dims, mapping
export datetimeticks
export draw, facet!, colorbar!, legend!, paginate
export scale, scales
export pregrouped, direct, from_continuous, wrapped, clipped, FacetSize, show_aesthetics

include("dict.jl")
include("helpers.jl")
include("scales.jl")
include("algebra/layer.jl")
include("entries.jl")
include("facet.jl")
include("algebra/layers.jl")
include("algebra/select.jl")
include("algebra/processing.jl")
include("recipes/choropleth.jl")
include("recipes/poly.jl")
include("aesthetics.jl")
include("transformations/visual.jl")
include("transformations/_missingfilter.jl")
include("transformations/linear.jl")
include("transformations/smooth.jl")
include("transformations/density.jl")
include("transformations/histogram.jl")
include("transformations/groupreduce.jl")
include("transformations/frequency.jl")
include("transformations/expectation.jl")
include("transformations/contours.jl")
include("transformations/filled_contours.jl")
include("guides/guides.jl")
include("guides/legend.jl")
include("guides/colorbar.jl")
include("draw.jl")
include("paginate.jl")
include("fitting.jl")
include("aggregate.jl")
include("inspector.jl")
include("annotations.jl")
include("declaration.jl")
include("expansion.jl")
include("figure.jl")
include("compose.jl")
include("layout.jl")
include("marks.jl")
include("graphics/placed.jl")
include("manipulate.jl")
include("reactive.jl")
include("code.jl")
include("editing.jl")
include("document.jl")
include("codegen.jl")
include("marklines.jl")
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
include("motion/record.jl")
include("portable/observables.jl")
include("portable/retained.jl")
include("portable/compute.jl")

@setup_workload begin
    rows = [(x=x, y=2x + offset, chip=chip)
        for (chip, offset) in (("A", 1.0), ("B", 3.0)) for x in (1.0, 2.0, 3.0)]
    @compile_workload begin
        ordinary = @plot data(rows) * mapping(:x, :y; color=:chip) begin
            visual(Scatter)
            visual(Lines)
            legend(color = "chip $(:chip)")
        end
        figure(ordinary)
        ep = editable(ordinary)
        figure(ep)
        set_visual_expr!(ep, 1, :markersize, "10")
        set_visual_expr!(ep, 1, :alpha, "0.6")
        set_visual_expr!(ep, 1, :color, ":crimson")
        set_layer_visible!(ep, 1, false)
        set_layer_visible!(ep, 1, true)
        set_legend_expr!(ep, :show, "false")
        set_legend_position!(ep, :inside; halign = 0.9, valign = 0.9)
        set_legend_position!(ep, :right)
        set_legend_expr!(ep, :show, "true")
        set_theme_expr!(ep; base = :dark, key = :fontsize, expr_text = "16")
        set_theme_expr!(ep; base = :latexfonts)
        set_theme_expr!(ep; base = :black)
        set_theme_expr!(ep; base = nothing)
        set_coord_expr!(ep, :xscale, "log10")
        set_coord_expr!(ep, :xscale, "identity")
        set_coord_expr!(ep, :yscale, "log10")
        set_coord_expr!(ep, :yscale, "identity")
        set_inspector!(ep, inspector(:chip; title = "T", digits = 3))
        available_columns(ep)
        to_code(ep; include_imports = true, include_figure = true)

        ep_map = editable(@plot data(rows) * mapping(:x => "X", :y => "Y"; color = :chip) begin
            visual(Scatter)
            visual(Lines)
            legend(position = :right)
        end)
        figure(ep_map)
        set_mapping!(ep_map, nothing, :x, ":chip")
        set_mapping!(ep_map, nothing, :x, ":x")
    end
end

end
