# Low-Level & AlgebraOfGraphics API

These symbols are inherited from AlgebraOfGraphics.jl for compatibility or custom rendering
pipelines. For day-to-day plotting, use the declarative [`@plot`](@ref), [`figure`](@ref),
[`Axes`](@ref), [`Scales`](@ref), and [`Layout`](@ref) interface.

## Rendering & Layout Functions

```@docs
draw
paginate
facet!
legend!
colorbar!
```

## Pipeline Types

```@docs
Layer
Layers
ProcessedLayer
ProcessedLayers
zerolayer
Entry
AxisEntries
FigureGrid
```

## Deprecated

```@docs
geodata
```
