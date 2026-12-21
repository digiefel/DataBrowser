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
```

## Column Selectors, Binning & Series

Inside [`@plot`](@ref), `mapping` also supports multiple vertical series (`y`, `y2`, `y3`, ...)
and the special `ydims()` selector (which lowers to `dims(1)`) to map series identity to `color`,
`marker`, or `linestyle`.

```@docs
binned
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
