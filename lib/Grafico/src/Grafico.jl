"""
Declarative grammar of graphics built on `Makie` and `Makie.SpecApi`.
"""
module Grafico

## For a call whose argument types Julia learns only when it runs, inference compiles no candidate methods ahead.
Base.Experimental.@max_methods 1

using Makie: Makie, Lines, Scatter, boundingbox
using OrderedCollections: OrderedDict
using PrecompileTools: @compile_workload, @setup_workload

export Smooth
export @plot, @invisible, @manipulate, manipulate, spec, ydims, apply, scaled, pixels, results
export Graphic, Axes, Scales, Layout, Inspector
export annotate, Callout, LabelBox, inset
public mark_handles, ComposablePlot
public graphic, evaluate_code, graphic_input, sample_columns, has_data, set_line, set_visual, set_plottype, set_visible, add_line, remove_line, move_line
public set_mapping, set_analysis, set_scale, set_axes, set_theme, set_inspector
public editor, timeline, FigureEditor, plot_editor, PlotEditor
public add_inset, set_inset, remove_inset, set_layout, move_mark
export AbstractMark, CircleMark, RectMark, SectorMark, T, U, R, relative
export XChannel, YChannel, ZChannel, DeltaXChannel, DeltaYChannel, ColorChannel, SizeChannel, LineStyleChannel, MarkerChannel
export boundingbox, anchor, beside, above, atop
export theme_blank
export Motion, Timeline, to, along, sequence, together, stagger, retime, hold
public plan, seek!, duration, previous_step, next_step
export Layer, Layers, zerolayer
export renamer, binned, verbatim, presorted, cols
export visual, subvisual, transformation, data, dims, mapping
export pregrouped, direct, from_continuous, wrapped, clipped, FacetSize, show_channels

include("dict.jl")
include("helpers.jl")
include("units.jl")
include("scales.jl")
include("algebra/layer.jl")
include("entries.jl")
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
include("apply.jl")
include("spaces.jl")
include("inspector.jl")
include("annotations.jl")
include("declaration.jl")
include("expansion.jl")
include("names.jl")
include("figure.jl")
include("compose.jl")
include("layout.jl")
include("places.jl")
include("sum.jl")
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
include("motion/values.jl")
include("motion/definitions.jl")
include("motion/timeline.jl")
include("editor/FigureEditing.jl")
using .FigureEditing: FigureEditor, editor, timeline
include("editor/panel/EditorPanel.jl")
using .EditorPanel: PlotEditor, plot_editor
include("graphics/plotmarks.jl")
include("graphics/frames.jl")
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
include("motion/play.jl")
include("save.jl")

@setup_workload begin
    rows = [(x=x, y=2x + offset, chip=chip)
        for (chip, offset) in (("A", 1.0), ("B", 3.0)) for x in (1.0, 2.0, 3.0)]
    @compile_workload begin
        ## The kinds of plot that a user meets first, each as a figure.
        groups = data(rows) * mapping(:x => "X", :y; color = binned(:chip))
        scatter = groups * visual(Scatter)
        Figure(scatter)
        Figure(groups * visual(Lines))
        Figure(data(rows) * mapping(:y) * visual(Makie.Hist; bins = 4))
        Figure(data(rows) * mapping(:x, :y; col = :chip) * visual(Lines))
        Figure(Graphic([scatter data(rows) * mapping(binned(:chip), :y) * apply(:y => sum) * visual(Makie.BarPlot)]))
        ## The plots of a distribution, a grid of values and a continuous color.
        Figure(data(rows) * mapping(binned(:chip), :y) * visual(Makie.BoxPlot))
        Figure(data(rows) * mapping(binned(:chip), :y) * visual(Makie.Violin))
        Figure(data(rows) * mapping(:y; color = binned(:chip)) * visual(Makie.Density))
        Figure(data(rows) * mapping(:x, binned(:chip), :y) * visual(Makie.Heatmap))
        Figure(data(rows) * mapping(:x, :y; color = :y) * visual(Scatter))
        ## A plot of a block, then edited as the GUI edits it.
        ordinary = @plot data(rows) * mapping(:x, :y; color=binned(:chip)) begin
            visual(Scatter)
            visual(Lines)
            Scales(color = (; labels = "chip $(:chip)"))
        end
        Figure(ordinary)
        edited = set_visual(ordinary, 1, :markersize, 10)
        edited = set_visible(set_visual(edited, 1, :color, :crimson), 2, false)
        edited = set_theme(set_theme(edited, :Legend, :position, :inside), :Legend, :halign, 0.9)
        edited = set_theme(edited; base = :dark, key = :fontsize, value = 16)
        edited = set_axes(set_mapping(edited, nothing, :x, binned(:chip)), :yscale, log10)
        edited = set_inspector(edited, Inspector(:chip; title = "T", digits = 3))
        Figure(edited)
        repr(edited)
        ## The edits of a plot editor, in this plot and then in a figure of Makie alone.
        fig = Figure(ordinary)
        FigureEditing.read_state(editor(fig))
        editor(fig)(Dict("cmd" => "set_visual", "layer_id" => 1, "key" => "markersize", "expr" => "12"))
        editor(fig)(Dict("cmd" => "layout_handles"))
        editor(fig)(Dict("cmd" => "seek", "to" => 0))
        ## A timeline that plays, and a time between two plots. The edit comes from code, because Julia evaluates no text of a command here.
        graphic(fig)[] = set_visual(ordinary, 1, :markersize, 12)
        seek!(timeline(fig), 0)
        playing = timeline(fig).playing = Playing(timeline(fig))
        foreach(_ -> step!(playing), 1:2)
        seek!(timeline(fig), 0.5)
        seek!(timeline(fig), 1)
        EditorPanel.click_through!(plot_editor(fig))
        fig = Makie.Figure()
        axis = Makie.Axis(fig[1, 1])
        editor(fig)(Dict("cmd" => "set_axis_attr", "axis_id" => objectid(axis), "key" => "title", "expr" => "\"Title\""))
        editor(fig)(Dict("cmd" => "add_mark", "axis_id" => objectid(axis), "code" => "hlines!(ax, 2)"))
        FigureEditing.read_state(editor(fig))
        editor(fig)(Dict("cmd" => "seek", "to" => 0))
    end
    ## Julia saves what these hold with the compiled code, and that would be every figure above.
    foreach(empty!, (AXIS_ATTRIBUTES, DRAWN_LINES, PART_NAMES, FIGURES))
end

end
