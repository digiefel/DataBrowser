using DataBrowserAPI: AbstractView, LiveSelection, ViewInput

"""
    PlotView(; items=LiveSelection(), plot="")

A view of kind `:plot`: a plot of the items of its input `items`, drawn by a plot that
[`register_plot!`](@ref) added for the type of those items.

- The state `plot` holds the label of that plot. While it is empty, the view shows the first plot,
  by label, registered for the items.
- The state `plots` holds the labels of the plots registered for the items, for a client to offer
  as the values of `plot`. [`serve_plots`](@ref) fills it; until then it is empty.
- The state `url` holds the address of the page that draws the view, which a client shows.
  [`serve_plots`](@ref) fills it; until then it is empty.

```julia
visualize!(workspace, PlotView(); id="plot")
write!(workspace, "view/plot/state/plot", "X–Y")
```
"""
struct PlotView <: AbstractView
    items::ViewInput
    plot::String
    plots::Vector{String}
    url::String
end
PlotView(; items::ViewInput=LiveSelection(), plot::AbstractString="") = PlotView(items, plot, String[], "")
DataBrowserAPI.kind(::Type{PlotView}) = :plot

"""
    serve_plots(workspace; host="127.0.0.1", port=0) -> Bonito.Server

Draw each [`PlotView`](@ref) of `workspace` with WGLMakie, in a web page of its own, and return the
server of those pages at once. `serve_plots` has a method only after `using WGLMakie, Bonito`, and
`serve` of DataBrowser then calls it. Port 0 takes any free port.

A view added later with `visualize!` gets its page too, and a view that the workspace no longer has
as a plot view loses its page. The address of each page goes to the state `url` of its view. Each
window that shows the page gets a figure of its own.

The page shows the figure of the registered plot for the items of the view, and replaces the
figure when the items or the state `plot` change, and when the code of the plot changes: an edit
that Revise loads, a method defined in the REPL, or another `register_plot!`. The labels of the
plots registered for the items go to the state `plots`. The figure has the colours of a light or a
dark window, as the system of the client asks, and its series have the same colours in both. While
the items are still processing, the page shows "Loading"; when no registered plot fits the items,
"No plot"; and when the plot fails, the message of the error.

A key pressed in the page with Alt goes to the window around the page as a message
`{keydown: {code, key, altKey, ctrlKey, shiftKey, metaKey}}`, so that a client runs its key
bindings. `close` on the returned server ends the pages.

TODO: draw with a renderer that gets the figure through the runtime interface, in place of pages
on a second server.
"""
function serve_plots end
