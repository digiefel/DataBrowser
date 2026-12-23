# Layers, Mappings & `@plot`

Plots in Grafico are built from *layers* combining a data source, column mappings, optional data
transforms, and a Makie plot type or custom mark.

## Core Builders

```@docs
data
mapping
visual
subvisual
@plot
@invisible
Graphic
Layer
Layers
zerolayer
```

## Column Selectors, Binning & Series

A list in `mapping`, such as `[:air, :feels]`, draws several columns on one axis, and `y2`, `y3`, ... or
`x2`, `x3`, ... draw a column on an axis of its own. `ydims()` tells the columns apart.

```@docs
binned
ydims
dims
renamer
presorted
verbatim
direct
pregrouped
```

## Utilities & Built-in Recipes

```@docs
show_channels
Smooth
smooth
Choropleth
choropleth
```
