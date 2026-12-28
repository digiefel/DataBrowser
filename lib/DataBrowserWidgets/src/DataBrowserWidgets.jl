"""
    DataBrowserWidgets

Widgets for the values that are written out in the code of a project: a slider for `width = 9`, a color picker for `color = :crimson`, a calendar for
`Date(2026, 12, 20)`. They open in a code view, below the line, and the plot follows while the user moves them.

The package stands on top of the code view and uses only what any mod can use: `DataBrowserCore.code_parts` puts a view into the code, `as_code` turns
the view into code again, and `web/widgets.js` draws the views as a mod does. Each group of widgets is a module that the user can switch off, as
`modules(workspace)` shows.

A project adds a widget for a type of its own with three methods, and a mod that draws it:

```julia
using DataBrowser: AbstractView, DataBrowserAPI, DataBrowserCore, DataBrowserWidgets

struct Pulse
    width::Float64
    height::Float64
end

struct PulseView <: AbstractView
    width::Float64
    height::Float64
end
DataBrowserWidgets.widget(::Type{Pulse}, width::Real, height::Real) = PulseView(width, height)
DataBrowserCore.as_code(view::PulseView) = :(Pulse(\$(view.width), \$(view.height)))
DataBrowserAPI.output(_, view::PulseView) = Pulse(view.width, view.height)
```
"""
module DataBrowserWidgets

import DataBrowserAPI
import DataBrowserCore
using DataBrowserAPI: AbstractView
using DataBrowserCore: CodePart, Workspace

public widget, choices, sample, click

include("widget.jl")
include("constants.jl")
include("Numbers.jl")
include("Switches.jl")
include("Calendar.jl")

function __init__()
    DataBrowserCore.CodeRevisions.leave_out!(widget, choices, choice)
    foreach(mod -> DataBrowserCore.add_module!(string(nameof(mod)), mod), (Numbers, Switches, Calendar))
    DataBrowserCore.add_renderers!("DataBrowserWidgets", joinpath(@__DIR__, "..", "web", "widgets.js"))
    return nothing
end

end
