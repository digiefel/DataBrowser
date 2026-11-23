using DataBrowserAPI: AbstractGroup, AbstractView, LiveSelection, ViewInput, label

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
plots registered for the items go to the state `plots`. The figure looks as the code of the plot
and the Makie theme in use give it.

The page first finds the plot from the types of the items, which the workspace knows without
their data (see [`fitting`](@ref)), so a selection that no plot draws computes and loads nothing.
The page then shows one of these, while the host keeps answering its clients:

| The page shows | When |
|:---|:---|
| "No plot" | no registered plot draws the items |
| "Loading" | items that the plot draws are not computed yet |
| the figure | the plot drew the items that did not fail |
| "2 failed", which opens the list of these items with their errors | items failed; the figure shows the others |
| "Plot failed", with the first line of the error | the code of the plot threw; the Julia log has the whole error |

The page keeps the figure and no item: the data that a figure holds is what the code of its plot
gave to Makie.

A key pressed in the page with Alt goes to the window around the page as a message
`{keydown: {code, key, altKey, ctrlKey, shiftKey, metaKey}}`, so that a client runs its key
bindings. `close` on the returned server ends the pages.

TODO: draw with a renderer that gets the figure through the runtime interface, in place of pages
on a second server.
"""
function serve_plots end

"""
    fitting(workspace, ids, chosen, before=nothing) -> NamedTuple

What a plot view draws for the items `ids` when its state `plot` holds `chosen`. The answer comes
from the table `items` of the workspace alone, which holds the type and the readiness of each
item: `fitting` computes no item and loads no data. It holds `ids` and `chosen`, and:

- `plot`, the registered plot that draws the items, or `nothing` when none does. One plot draws
  items of one kind, and the kind of an item is the `label` of its type, so items of two kinds
  have no plot. With `chosen` empty, the plot is the first one by label.
- `labels`, the labels of the plots registered for the kind of the items.
- `drawn`, the ids of the items that the plot draws: those whose latest version has its result.
- `failed`, the ids of the items whose latest version failed. The plot leaves them out.
- `waiting`, the ids of the items that are not computed yet. It is empty when no plot draws the
  items.
- `asking`, the ids among `waiting` that nothing asks the workspace for yet: the view asks for
  them with `processed`.

An item that is not computed yet has the type of its latest version that has a result, which a
`process` method can change, so its kind is not known: it is in `waiting`, and the view finds
its plot once it is computed. A group is the exception: it counts with the kind that it has now,
because the `process` of a group takes the data of every member, and a plot view asks for that
only when a plot draws the group.

`before` is an earlier answer. When it has the same `ids` and `chosen` and still waits, `fitting`
goes through its `waiting` alone, by the numbers of these items in the table `items`, which the
answer holds in `numbers`. So a view that waits for many items takes, at each new revision, a few
nanoseconds for each item that it still waits for, as `select` does while it waits.

TODO(scale): take the time of the items that changed, as `tell!` does.

TODO: a group whose `process` gives it another kind finds its plot only once another view or a
script asked for the group.
"""
function fitting(workspace, ids::AbstractVector{<:AbstractString}, chosen::AbstractString, before=nothing)
    version = @atomic workspace.items.version
    columns, readiness_of = version.columns, version.computations.readiness
    again = before !== nothing && !isempty(before.waiting) && before.chosen == chosen && before.ids == ids
    drawn, failed = again ? (before.drawn, before.failed) : (String[], String[])
    kinds = again ? Set{Symbol}(label(Workspace.cell(version, x, :type, Any)) for x in first(drawn, 1)) : Set{Symbol}()
    ## `numbers` holds the number of each item of `waiting` in the table `items`, so that the next
    ## call finds its cells without looking up its id. A number can pass to another item when an
    ## item leaves the workspace, so the id is checked.
    waiting, numbers, asking, last = String[], Int32[], String[], nothing
    for (at, x) in enumerate(again ? before.waiting : ids)
        n = again ? before.numbers[at] : Int32(0)
        n != 0 && n <= length(columns.id) && columns.id[n] == x || (n = Workspace.number(version, x))
        T = n == 0 ? Any : columns.type[n]
        readiness = readiness_of[n == 0 ? Workspace.Catalogs.NOWHERE : columns.version[n]]
        if readiness == Workspace.FAILED
            push!(failed, x)
        elseif readiness == Workspace.CURRENT
            ## The items of one type follow each other, mostly.
            T === last || (push!(kinds, label(T)); last = T)
            push!(drawn, x)
        else
            T <: AbstractGroup && T !== last && (push!(kinds, label(T)); last = T)
            push!(waiting, x)
            push!(numbers, n)
        end
        readiness == Workspace.UNPROCESSED && push!(asking, x)
        ## Items of two kinds have no plot, whatever the other items are.
        length(kinds) > 1 && return (; ids, chosen, plot=nothing, labels=String[], drawn, failed, waiting=String[], numbers=Int32[], asking=String[])
    end
    plots = isempty(kinds) ? RegisteredPlot[] : registered_plots(workspace.project, only(kinds))
    at = findfirst(plot -> isempty(chosen) || plot.label == chosen, plots)
    ## Items of a kind without a plot are not asked for.
    isempty(kinds) || at !== nothing || (empty!(waiting); empty!(numbers); empty!(asking))
    return (; ids, chosen, plot=at === nothing ? nothing : plots[at], labels=String[plot.label for plot in plots], drawn, failed, waiting, numbers, asking)
end
