using DataBrowserAPI: AbstractView, LiveSelection, ViewInput

"""
    PlotView(; items=LiveSelection(), plot="")

A view of kind `:plot`: a plot of the items of its input `items`, drawn by a plot that
[`register_plot!`](@ref) added for the type of those items.

- The state `plot` holds the label of that plot. While it is empty, the view shows the first plot,
  by label, registered for the items.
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
    url::String
end
PlotView(; items::ViewInput=LiveSelection(), plot::AbstractString="") = PlotView(items, plot, "")
DataBrowserAPI.kind(::Type{PlotView}) = :plot

"""
    serve_plots(workspace; host="127.0.0.1", port=0) -> Bonito.Server

Draw each [`PlotView`](@ref) of `workspace` with WGLMakie, in a web page of its own, and return the
server of those pages at once. `serve_plots` has a method only after `using WGLMakie, Bonito`, and
`serve` of DataBrowser then calls it. Port 0 takes any free port.

A view added later with `visualize!` gets its page too. The address of each page goes to the state
`url` of its view. The page shows the figure of the registered plot for the items of the view, and
replaces the figure when the items or the state `plot` change. While the items are still
processing, the page shows "Loading"; when no registered plot fits the items, "No plot"; and when
the plot fails, the message of the error. `close` on the returned server ends the pages.

TODO: draw with a renderer that gets the figure through the runtime interface, in place of pages
on a second server.
"""
function serve_plots end
