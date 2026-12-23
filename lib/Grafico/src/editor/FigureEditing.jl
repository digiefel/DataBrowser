"""
The editor of a figure: what a plot editor shows, what each of its edits does, and the timeline of the
edits. A panel made of Makie blocks and the editor in WgpuMakie's window use the same
[`FigureEditor`](@ref):

```text
┌────────────────┐  the user types :red as the color of layer 1  ┌──────────────────────────┐
│ a panel or a   ├──────────────────────────────────────────────▶│ FigureEditor             │
│ window         │                                               │ edits the figure and     │
│                │◀──────────────────────────────────────────────┤ adds a step to its       │
└────────────────┘  state: the layers, the code, the last error  │ timeline                 │
                                                                 └──────────────────────────┘
```

For a figure that `Figure(plot)` made, an edit makes a new plot and draws it, so the code of the plot
always matches the figure. For any other Makie figure, an edit sets attributes of its axes and plots.
"""
module FigureEditing

using ..Grafico: Grafico
using Colors: Colors
using GeometryBasics: Rect2d, Rect2f, widths
using GridLayoutBase: GridLayoutBase
using Makie: Makie, AbstractPlot, Figure, Observable, on

include("annotations.jl")
include("layout.jl")
include("editor.jl")
include("timeline.jl")
include("state.jl")
include("edits.jl")

end
