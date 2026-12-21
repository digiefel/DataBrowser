# Axes, Scales, Layout, Theme & Annotations

Plot-wide modifiers can be placed inside a [`@plot`](@ref) block or multiplied onto any plot or
[`ComposedFigure`](@ref) in any order:

```julia
plt *
    Scales(color = [:seagreen, :darkorange, :purple]) *
    Axes(y = (; limits = (-10, 30))) *
    Theme(Axis = (; xgridvisible = false), Legend = (; position = :bottom))
```

## Axes & Coordinate Systems

```@docs
Axes
```

## Visual Channel Scales

```@docs
Scales
```

## Layout, Faceting & Multi-Panel Composition

```@docs
Layout
ComposedFigure
wrapped
clipped
FacetSize
from_continuous
hideinnerdecorations!
deleteemptyaxes!
```

## Theming & Guides (`Theme`)

Grafico uses Makie's standard `Theme(...)` directly for colors, fonts, grid lines, spines, and
block defaults (`Axis`, `Axis3`, `PolarAxis`, `Legend`, `Colorbar`). Multiplying multiple `Theme`s
merges them recursively.

In addition to all standard Makie `Legend` and `Colorbar` attributes, Grafico recognizes the
following guide-placement keys inside `Theme`:

| Block | Key | Values / Meaning |
| --- | --- | --- |
| `Legend` | `show` | `true` (default) or `false` to hide the legend. |
| `Legend` | `position` | `:right` (default), `:left`, `:top`, `:bottom`, `:inside`, or a grid cell `(row, col)` (supports ranges such as `(2, 2:3)`—centers in an empty facet cell, or overlays inside an occupied panel). |
| `Legend` | `merge` | `false`, `true` (merge legends across panels or roles), or a vector of role symbols. |
| `Legend` | `orientation` | `:vertical` or `:horizontal` (defaults to match `position`). |
| `Legend` | `halign`, `valign` | Alignment inside a panel or cell (`0.95` when inside a panel, `:center` in an empty grid cell). |
| `Legend` | `backgroundcolor` | Panel fill when overlaid inside a panel (default `(:white, 0.92)`). |
| `Legend` | `titlevisible` | `true` (default) or `false` to hide legend section titles. |
| `Colorbar` | `show` | `true` (default) or `false` to hide the colorbar. |
| `Colorbar` | `position` | `:right` (default), `:left`, `:top`, or `:bottom`. |
| `Colorbar` | `vertical` | `true` or `false` (defaults to match `position`). |

## Annotations, Insets & Hover Inspection

```@docs
annotate
Grafico.AnnotationMark
Callout
LabelBox
inset
Inspector
```
