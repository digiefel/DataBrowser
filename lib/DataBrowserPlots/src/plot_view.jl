using DataBrowserAPI: AbstractGroup, AbstractView, FixedItems, ViewInput, label

"""
    PlotView(plot; items=FixedItems([]))
    PlotView(; items=FixedItems([]), plot="")

A view of kind `:plot`: a plot of the items of its input `items`. `plot` is a plot made by `@plot`
of Grafico, or the label of a plot that [`register_plot!`](@ref) added for the type of those items.

- The state `plot` holds the plot, or the label. While it is empty, the view shows the first plot,
  by label, registered for the items. The file `databrowser.toml` keeps a label only, so a script
  that adds a view with a plot made by `@plot` adds it again at each start.
- The state `plots` holds the labels of the plots registered for the items, for a client to offer
  as the values of `plot`. It is empty until a plot window shows the view (see
  [`plot_windows`](@ref)).
- The state `limits` holds the limits of each axis that the user zoomed or panned, as
  `[xmin, ymin, xmax, ymax]`. Its key is the place of the axis in the grid of the figure: `"1,2"`
  for `fig[1, 2]`, and `"1,1/2,1"` for the place `[2, 1]` of a layout at `fig[1, 1]`. An axis
  without a key has its automatic limits, and a reset of its zoom removes its key. A new figure,
  such as after a change of the items, keeps the limits.
  TODO: when a plot has an axis for each group, a change of the items can move a zoom to the
  axis of another group.

```julia
visualize!(workspace, PlotView(; items=selection(tree)); id="plot")
write!(workspace, "view/plot/state/plot", "X–Y")
```

With a plot made by `@plot`, the view draws the items of every type. The plot below shows the
columns `time` and `brightness` of the data of each item, with a color for each value of the
metadata `star`. A plot with data of its own, such as `data(table)`, draws that data in place of
the items:

```julia
plot = @plot mapping(:data.time, :data.brightness; color = :star) begin
    visual(Scatter; markersize = 4)
end
visualize!(workspace, PlotView(plot; items=selection(tree)); id="brightness")
```
"""
struct PlotView <: AbstractView
    items::ViewInput
    plot::Union{String,Graphic}
    plots::Vector{String}
    limits::Dict{String,Vector{Float64}}
end
PlotView(; items=FixedItems(String[]), plot::Union{AbstractString,Graphic}="", limits=Dict{String,Vector{Float64}}()) =
    PlotView(items, plot, String[], limits)
PlotView(plot::Graphic; items=FixedItems(String[])) = PlotView(; items, plot)
DataBrowserAPI.kind(::Type{PlotView}) = :plot

# `databrowser.toml` keeps no plot made by `@plot`, which can hold functions and data.
# TODO: save the edits of a plot in the code that made it.
Workspace.stored(::Graphic) = ""

"""
    plot_windows(workspace) -> windows

The plot windows of the clients of `workspace`. Each window that shows a [`PlotView`](@ref) has a
figure of its own, drawn by the plot of the view, and the client draws it with the viewer of
WgpuMakie. `plot_windows` has a method only after `using WgpuMakie`. `serve` of DataBrowser calls
it, and `close` on the result closes every window.

A window draws a new figure when the items or the state `plot` of its view change, and when the
code of the plot changes: an edit that Revise loads, a method defined in the REPL, or another
`register_plot!`. TODO: a plot with data of its own does not follow the items in that data. The figure looks as the code of the plot and the Makie theme in use give it.

The window first finds the plot from the types of the items, which the workspace knows without
their data (see [`fitting`](@ref)), so a selection that no plot draws computes and loads nothing.

`subscribe`, `read`, `write!` and `request` take the result in place of a workspace, with the
addresses of a window, such as `plot/x/output` for the window `x`. The guide to the runtime
interface describes them.

```julia
windows = plot_windows(workspace)
DataBrowserCore.request(windows, "plot/x", "plot.open", Dict("view" => "plot", "width" => 800, "height" => 600))
read(windows, "plot/x/output").messages
```
"""
function plot_windows end

"""
    fitting(workspace, ids, chosen, before=nothing) -> NamedTuple

What a plot view draws for the items `ids` when its state `plot` holds `chosen`. The answer comes
from the table `items` of the workspace alone, which holds the type and the readiness of each
item: `fitting` computes no item and loads no data. It holds `ids` and `chosen`, and:

- `plot`, the plot that draws the items, or `nothing` when none does. When `chosen` is a plot made
  by `@plot`, it draws the items of every kind. Otherwise `plot` is a registered plot, which draws
  items of one kind. The kind of an item is the `label` of its type, so items of two kinds have no
  registered plot. With `chosen` empty, the plot is the first one by label.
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
function fitting(workspace, ids::AbstractVector{<:AbstractString}, chosen::Union{AbstractString,Graphic}, before=nothing)
    version = @atomic workspace.items.version
    columns = version.columns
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
        readiness = Workspace.readiness(version.catalog, n == 0 ? 0 : columns.version[n])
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
        readiness in (Workspace.UNPROCESSED, Workspace.OUTDATED) && push!(asking, x)
        ## Items of two kinds have no registered plot, whatever the other items are.
        length(kinds) > 1 && chosen isa AbstractString && return (; ids, chosen, plot=nothing, labels=String[], drawn, failed, waiting=String[], numbers=Int32[], asking=String[])
    end
    chosen isa Graphic && return (; ids, chosen, plot=chosen, labels=String[], drawn, failed, waiting, numbers, asking)
    plots = isempty(kinds) ? RegisteredPlot[] : registered_plots(workspace.project, only(kinds))
    at = findfirst(plot -> isempty(chosen) || plot.label == chosen, plots)
    ## Items of a kind without a plot are not asked for.
    isempty(kinds) || at !== nothing || (empty!(waiting); empty!(numbers); empty!(asking))
    return (; ids, chosen, plot=at === nothing ? nothing : plots[at], labels=String[plot.label for plot in plots], drawn, failed, waiting, numbers, asking)
end
