# Rendering, Interactivity, Export & Editing

## Rendering & Reactive Figures

```@docs
figure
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
Grafico.set_analysis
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
