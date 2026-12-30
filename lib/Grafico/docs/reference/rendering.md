# Rendering, Interactivity, Export & Editing

## Rendering & Reactive Figures

```@docs
Makie.Figure(::Union{Grafico.ComposablePlot, Grafico.ObservablePlot}, ::Any...)
spec
@manipulate
manipulate
```

## Exporting Named SVG States

```@docs
Makie.save
```

## Programmatic Plot Editing (`public` API)

These `public` functions are not exported; call them with the `Grafico.` prefix. Each editing
function returns a new `Graphic` without mutating the original.

```@docs
Grafico.graphic
Grafico.graphic_input
Grafico.evaluate_code
Grafico.sample_columns
Grafico.has_data
Grafico.set_line
Grafico.set_visual
Grafico.set_plottype
Grafico.set_visible
Grafico.add_line
Grafico.remove_line
Grafico.move_line
Grafico.set_mapping
Grafico.set_scale
Grafico.set_axes
Grafico.set_theme
Grafico.set_inspector
Grafico.add_inset
Grafico.set_inset
Grafico.remove_inset
Grafico.set_layout
Grafico.mark_handles
Grafico.move_mark
```

## The plot editor

The plot editor shows the settings of a figure and changes them. `Grafico.plot_editor` makes its panel.
Grafico runs the edits, and saves each one as a step of a timeline.

```@docs
Grafico.plot_editor
Grafico.PlotEditor
Grafico.editor
Grafico.editable_figure
Grafico.FigureEditor
Grafico.timeline
```
