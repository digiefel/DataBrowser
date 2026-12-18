using DataBrowserAPI: AbstractGroup, AbstractView, FixedItems, ViewInput, label

"""
    PlotView(plot; items=FixedItems([]))
    PlotView(; items=FixedItems([]), plot="", file="")

A view of kind `:plot`: a plot of the items of its input `items`. `plot` is a plot made by `@plot`
of Grafico, or the label of a plot that [`register_plot!`](@ref) added for the type of those items.

- The state `plot` holds the plot, or the label. While it is empty, the view shows the first plot,
  by label, registered for the items. The file `databrowser.toml` keeps a label only, so a script
  that adds a view with a plot made by `@plot` adds it again at each start.
- The state `file` holds the path of a Julia file, from the folder of `databrowser.toml`, whose
  code makes the plot of the view, such as `plots/plot.jl`. While it is not empty, the view shows
  the plot of that file in place of the state `plot`, and draws again when the file changes. The
  plot editor of a plot window writes the code of each edited plot there (see [`plot_windows`](@ref)),
  so `databrowser.toml` keeps the path, and the file the plot.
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
    file::String
end
PlotView(; items=FixedItems(String[]), plot::Union{AbstractString,Graphic}="", limits=Dict{String,Vector{Float64}}(), file::AbstractString="") =
    PlotView(items, plot, String[], limits, file)
PlotView(plot::Graphic; items=FixedItems(String[])) = PlotView(; items, plot)
DataBrowserAPI.kind(::Type{PlotView}) = :plot
# The name of the registered plot that the view draws, or `Plot` for a plot made by `@plot`.
# TODO: the title of the figure of a plot made by `@plot`.
function DataBrowserAPI.label(view::PlotView)::String
    view.plot isa String && !isempty(view.plot) && isempty(view.file) && return view.plot
    view.plot == "" && isempty(view.file) && !isempty(view.plots) && return first(view.plots)
    return "Plot"
end

# `databrowser.toml` keeps no plot made by `@plot`, which can hold functions and data: the state
# `file` keeps the path of the code of a plot instead.
# TODO: splitting a window and undoing a close also go through this saved form, so a plot that a
# script made and the plot editor never changed is lost there, and after a reopen without the
# script (docs/plans/saving-windows.md).
Workspace.stored(::Graphic) = ""

"""
    read_plot_file(workspace, file::AbstractString) -> Graphic

The plot that the code of `file` makes, as the state `file` of a [`PlotView`](@ref) names it: a
path from the folder of `databrowser.toml`, such as `plots/plot.jl`. The code runs as
`Grafico.evaluate_code` runs it, so it can call the functions of the project.
"""
read_plot_file(workspace, file::AbstractString)::Graphic = plot_of_code(read(workspace, "file/$file").text, file)

# The plot that `code`, the text of the file `file`, makes.
function plot_of_code(code::AbstractString, file::AbstractString)::Graphic
    plot = Grafico.evaluate_code(code)
    plot isa Graphic || error("The code of '$file' gives a $(typeof(plot)), and no plot made by `@plot`")
    return plot
end

"""
    write_plot_file(workspace, file::AbstractString, plot::Graphic)

Write the code of `plot` to `file`, a path from the folder of `databrowser.toml`, such as
`plots/plot.jl`. The file holds `repr(plot)`, after a comment that says what writes it, so that
[`read_plot_file`](@ref) gives the plot again.

TODO: the file belongs to the user. Change only the part of the code that an edit changes, and
keep their formatting, comments and variables, as docs/plot-editor.md describes.
"""
write_plot_file(workspace, file::AbstractString, plot::Graphic) = Workspace.write!(workspace, "file/$file", plot_code(plot))

# The text of the file of `plot`.
plot_code(plot::Graphic)::String = "# The plot editor of DataBrowser writes this file after each edit.\n$(repr(plot))\n"

# The text of the file of `plot`, or `nothing` when that code gives another plot. `repr` prints a
# table or a function without a name, made outside the block, as a comment, such as
# `data(#= table with columns x, y =#)`, and a local variable of a script by a name that `Main` lacks.
function faithful_code(plot::Graphic)::Union{Nothing,String}
    code = plot_code(plot)
    again = try
        Grafico.evaluate_code(code)
    catch
        return nothing
    end
    return again isa Graphic && repr(again) == repr(plot) ? code : nothing
end

# A path for the code of a new plot of the view `view`, such as `plots/plot.jl`, which no file has yet.
function unused_plot_file(workspace, view::AbstractString)::String
    file, n = "plots/$view.jl", 1
    while ispath(joinpath(workspace.folder, file))
        n += 1
        file = "plots/$view-$n.jl"
    end
    return file
end

"""
    plot_windows(workspace) -> windows

The plot windows of the clients of `workspace`. Each window that shows a [`PlotView`](@ref) has a
figure of its own, drawn by the plot of the view, and the client draws it with the viewer of
WgpuMakie. `plot_windows` has a method only after `using WgpuMakie`. `serve` of DataBrowser calls
it, and `close` on the result closes every window.

A window draws a new figure when the items, the state `plot` or the state `file` of its view change,
when the file changes, and when the code of the plot changes: an edit that Revise loads, a method defined in the REPL, or another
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
goes through its `waiting` alone, by the id keys of these items in the table `items`, which the
answer holds in `idkeys`. So a view that waits for many items takes, at each new revision, a few
nanoseconds for each item that it still waits for, as `select` does while it waits.

TODO(scale): take the time of the items that changed, as `tell!` does.

TODO: a group whose `process` gives it another kind finds its plot only once another view or a
script asked for the group.
"""
function fitting(workspace, ids::AbstractVector{<:AbstractString}, chosen::Union{AbstractString,Graphic}, before=nothing)
    version = Workspace.published(workspace)
    columns = version.columns
    again = before !== nothing && !isempty(before.waiting) && before.chosen == chosen && before.ids == ids
    drawn, failed = again ? (before.drawn, before.failed) : (String[], String[])
    kinds = again ? Set{Symbol}(label(Workspace.cell(version, x, :type, Any)) for x in first(drawn, 1)) : Set{Symbol}()
    ## `idkeys` holds the id key of each item of `waiting` in the table `items`, so that the next
    ## call finds its cells without looking up its id. The key of an item that left the workspace
    ## gives no version.
    waiting, idkeys, asking, last = String[], Workspace.IdKey[], String[], nothing
    for (at, x) in enumerate(again ? before.waiting : ids)
        n = again ? before.idkeys[at] : Workspace.idkey(version, x)
        T = Workspace.isnone(n) ? Any : columns.type[n]
        readiness = Workspace.readiness(version.catalog, columns.version[n])
        if readiness == Workspace.FAILED
            push!(failed, x)
        elseif readiness == Workspace.CURRENT
            ## The items of one type follow each other, mostly.
            T === last || (push!(kinds, label(T)); last = T)
            push!(drawn, x)
        else
            T <: AbstractGroup && T !== last && (push!(kinds, label(T)); last = T)
            push!(waiting, x)
            push!(idkeys, n)
        end
        readiness in (Workspace.UNPROCESSED, Workspace.OUTDATED) && push!(asking, x)
        ## Items of two kinds have no registered plot, whatever the other items are.
        length(kinds) > 1 && chosen isa AbstractString && return (; ids, chosen, plot=nothing, labels=String[], drawn, failed, waiting=String[], idkeys=Workspace.IdKey[], asking=String[])
    end
    chosen isa Graphic && return (; ids, chosen, plot=chosen, labels=String[], drawn, failed, waiting, idkeys, asking)
    plots = isempty(kinds) ? RegisteredPlot[] : registered_plots(workspace.project, only(kinds))
    at = findfirst(plot -> isempty(chosen) || plot.label == chosen, plots)
    ## Items of a kind without a plot are not asked for.
    isempty(kinds) || at !== nothing || (empty!(waiting); empty!(idkeys); empty!(asking))
    return (; ids, chosen, plot=at === nothing ? nothing : plots[at], labels=String[plot.label for plot in plots], drawn, failed, waiting, idkeys, asking)
end
