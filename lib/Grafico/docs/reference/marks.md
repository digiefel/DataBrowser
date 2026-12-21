# Shapes, Marks, Units & Channels

A `visual` call with all of its arguments fixed (such as `visual(CircleMark; r = 0.5)` or
`visual(Lines, [0, 1], [0, 0])`) produces a geometric shape that can be transformed with `T`, `U`,
and `R`, combined with `+`, or positioned with layout combinators. Custom marks are ordinary Julia
structs with a `Grafico.visual(m::MyMark)` method returning shapes.

## Built-in Marks

```@docs
AbstractMark
CircleMark
RectMark
SectorMark
```

## Transforms & Spatial Layout

```@docs
T
U
R
boundingbox
anchor
beside
above
atop
```

## Coordinate Units

Use these helpers inside shapes and marks to mix data coordinates with screen pixels, panel
fractions, and transformed scale-space positions—including named category references such as
`scaled("oak")` and arithmetic like `(scaled("oak") + scaled("pine")) / 2`.

```@docs
pixels(::Real)
relative
scaled(::Real)
```

## Typed Mark Channels

Field types on a custom mark struct declare which visual scale a mapped column passes through.
Fields with any other type receive raw column values unchanged.

```@docs
XChannel
YChannel
ZChannel
DeltaXChannel
DeltaYChannel
ColorChannel
SizeChannel
LineStyleChannel
MarkerChannel
```
