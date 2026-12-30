using DataBrowserAPI: AbstractGroup, AbstractView, Run, Selection, Start, Stop, ViewInput, label
using DataBrowserCore: start_run!, stop_run!, write_mode!

"""
    AbstractPlotView

A view that shows a plot: a [`MakieView`](@ref) or a [`GraficoView`](@ref). The code of a plot can take long, and the user may be in the middle of an edit, so these views take the messages
`Run`, `Start` and `Stop`.
"""
abstract type AbstractPlotView <: AbstractView end
DataBrowserAPI.receive(workspace, ::AbstractPlotView, window, ::Run) = start_run!(workspace, window.view_id)
DataBrowserAPI.receive(workspace, ::AbstractPlotView, window, ::Start) = write_mode!(workspace, window.view_id, "continuous")
DataBrowserAPI.receive(workspace, ::AbstractPlotView, window, ::Stop) = stop_run!(workspace, window.view_id)

"""
    MakieView(; items=String[], plot="")

A view of kind `:makie`: a Makie figure of the items of its input `items`, which a plot that
[`item_plots`](@ref) gives for the type of those items makes. A [`GraficoView`](@ref) makes its
figure from a plot made by `@plot` and shows it the same way.

- The state `plot` holds the label of the plot. While it is empty, the view shows the first plot,
  by label, that `item_plots` gives for the items.
- The state `plots` holds the labels of the plots that `item_plots` gives for the items, for a
  client to offer as the values of `plot`. It is empty until a window shows the view.
- The state `limits` holds the limits of each axis that the user zoomed or panned, as
  `[xmin, ymin, xmax, ymax]`. Its key is the place of the axis in the grid of the figure: `"1,2"`
  for `fig[1, 2]`, and `"1,1/2,1"` for the place `[2, 1]` of a layout at `fig[1, 1]`. An axis
  without a key has its automatic limits, and a reset of its zoom removes its key. A new figure,
  such as after a change of the items, keeps them.
  TODO: when a plot has an axis for each group, a change of the items can move a zoom to the
  axis of another group.
- The state `size` holds the width and the height of the figure, in logical pixels. All windows of the view
  show one figure, for example on a phone and on a computer, and the window that the user works in
  writes its size here. While it is empty, the figure has the size that its code gives it.
- The state `rectangle` holds the rectangle that the user drew to select data, as the limits of the axis that has it, in the form of the state `limits`. It is empty
  while there is none.
- The output `selection` holds the data in the rectangle: a part `view(item, indices...)` of each item that the figure draws there, such as rows of a table. A figure can
  also draw numbers that are in no item, such as an average that its code computes. If the axis draws nothing else, the selection holds a table of the points, a [`PlottedPoints`](@ref).
  When the items change, the view selects again what is in the rectangle.

```julia
visualize!(workspace, MakieView(; items="view/<id of the view to follow>/output/selection"); id="<view id>")    # draws what is selected in another view
write!(workspace, "view/<view id>/state/plot", "<label of a plot>")
write!(workspace, "view/<view id>/state/rectangle", Dict("1,1" => [0.1, 0.0, 0.3, 5.0]))    # select x from 0.1 to 0.3 and y from 0 to 5
visualize!(workspace, SmartView(); items="view/<view id>/output/selection", id="<id of another view>")    # shows the selected data
```
"""
struct MakieView <: AbstractPlotView
    items::ViewInput
    plot::String
    plots::Vector{String}
    limits::Dict{String,Vector{Float64}}
    size::Vector{Int}
    rectangle::Dict{String,Vector{Float64}}
    selection::Selection{SubItem}
end
MakieView(; items=String[], plot::AbstractString="", limits=Dict{String,Vector{Float64}}(), size=Int[],
    rectangle=Dict{String,Vector{Float64}}(), selection=Selection{SubItem}()) = MakieView(items, plot, String[], limits, size, rectangle, selection)
DataBrowserAPI.kind(::Type{MakieView}) = :makie
DataBrowserAPI.client_states(::MakieView) = (:plots, :limits, :size, :rectangle)
# The label of the plot that the view draws.
DataBrowserAPI.label(view::MakieView)::String =
    !isempty(view.plot) ? view.plot : !isempty(view.plots) ? first(view.plots) : "Plot"

"""
    GraficoView(; items=String[], file="")
    GraficoView(plot::Graphic; items=String[])

A view of kind `:grafico`: a plot made by `@plot` of Grafico, drawn with the items of its input
`items`. `Figure(plot)` turns the plot into a Makie figure, and the view shows that figure as a
[`MakieView`](@ref) shows its own. The user can also open the plot editor of Grafico beside it.

- The state `file` holds the path of a Julia file, from the folder of `databrowser.toml`, whose
  code makes the plot, such as `plots/grafico1.jl`. The view draws again when the file changes. The
  plot editor writes the code of each edited plot there. A view
  without a file gets a new one at the first edit.
- The state `plot` holds a plot that a script gives, which the view draws while it has no file.
  the workspace saves no such plot in `databrowser.toml`, since it can hold functions and data, so a script that adds
  the view adds it again at each start. A view with neither a file nor a plot draws an empty plot,
  for the user to build in the plot editor.
- The states `limits`, `size` and `rectangle` and the output `selection` hold the limits of each axis, the size of the figure and what the user selected, as those of a `MakieView` do.

The plot below shows two columns of the data of each item, with a color
for each value of a metadata key. A plot with data of its own, such as `data(table)`, draws
that data in place of the items:

```julia
plot = @plot mapping(:data.<x column>, :data.<y column>; color = binned(:<metadata key>)) begin
    visual(Scatter; markersize = 4)
end
visualize!(workspace, GraficoView(plot; items="view/<id of the view to follow>/output/selection"); id="<view id>")
```
"""
struct GraficoView <: AbstractPlotView
    items::ViewInput
    plot::Union{Nothing,Graphic}
    file::String
    limits::Dict{String,Vector{Float64}}
    size::Vector{Int}
    rectangle::Dict{String,Vector{Float64}}
    selection::Selection{SubItem}
end
GraficoView(; items=String[], plot::Union{Nothing,Graphic}=nothing, file::AbstractString="", limits=Dict{String,Vector{Float64}}(), size=Int[],
    rectangle=Dict{String,Vector{Float64}}(), selection=Selection{SubItem}()) = GraficoView(items, plot, file, limits, size, rectangle, selection)
GraficoView(plot::Graphic; items=String[]) = GraficoView(; items, plot)
DataBrowserAPI.kind(::Type{GraficoView}) = :grafico
DataBrowserAPI.client_states(::GraficoView) = (:limits, :size, :rectangle)
# TODO: the title of the figure.
DataBrowserAPI.label(::GraficoView)::String = "Plot"

# the workspace saves no plot made by `@plot` in `databrowser.toml`, since it can hold functions and data: the state
# `file` keeps the path of the code of a plot instead.
# TODO: splitting a window and undoing a close also go through this saved form, so a plot that a
# script made and the plot editor never changed is lost there, and after a reopen without the
# script (docs/plans/saving-windows.md).
DataBrowserCore.stored(::Graphic) = nothing

# The plot of a `GraficoView` that has none yet: it maps nothing and has no lines, and draws the
# items of its view once the user maps their paths in the plot editor, such as `:data.V`.
# `@plot mapping() begin end` would not do: with an empty block, `@plot` draws the header as a
# line, and `mapping()` alone fails to draw.
const EMPTY_PLOT = Graphic(Grafico.PlotLine[]; header=Grafico.mapping())

# The messages between a window that shows a plot and its figure in Julia. The methods of `receive` are in the extension for WgpuMakie, which draws the figures.

"From the window, as its first message: show the figure of the view there. The figure has the size of the state `size` of the view."
struct Open end
"From the window: its part with the plot editor has this size, in logical pixels. The first of these messages makes the plot editor."
struct ResizeEditor
    width::Int
    height::Int
end
"From the window: what the user did with the mouse, the keyboard or the fingers on the drawing numbered `figure`, in the `bytes` that the viewer of WgpuMakie gives."
struct Input
    figure::Int
    bytes::Vector{UInt8}
end
"From the window: it has drawn the first `count` messages `Draw` of the drawing numbered `figure`. While it lags behind, WgpuMakie combines the changes of the figure into one message."
struct Drawn
    figure::Int
    count::Int
end
"From the window: show the plot editor of a `GraficoView` there, or hide it."
struct ShowEditor
    shown::Bool
end

"To the window: the next `bytes` for the viewer of WgpuMakie. The messages with the same number `figure` build on each other, also when the view gets another figure. One with another number starts a new drawing, which takes the place of the one before. With `editor`, it is that of the plot editor."
struct Draw
    figure::Int
    editor::Bool
    bytes::Vector{UInt8}
end
"""
To the window: how far its figure is. `state` is

- `"loading"` while the host waits for the items, or draws the figure;
- `"no plot"` if the window has no items, every item failed, or no plot draws them, and `message` says why;
- `"failed"` if the plot threw an error, and `message` is its first line;
- `"drawn"` if the window has a figure.

`failed` holds the label and the error of the items that failed, 100 at most, and `failures` counts them all. `editing` says whether the window shows the plot
editor, and `working` whether a later status is on its way.
"""
struct Status
    state::String
    message::String
    failed::Vector{Tuple{String,String}}
    failures::Int
    editing::Bool
    working::Bool
end

"""
    output(workspace, view::MakieView) -> NamedTuple
    output(workspace, view::GraficoView) -> NamedTuple

What `view` shows: `figure`, the Makie figure of its plot and its items, or `nothing` while items
are still computing or when no plot draws them. `output` returns at once: it asks the workspace for
the items that are not computed yet, and gives them in `waiting`. If there is no figure although no
item is still computing, `message` says why: every item failed, or no plot draws them. Otherwise
`message` is empty, as it is for a view without items. Besides, `output` gives `plot`, the
plot that makes the figure, an [`ItemPlot`](@ref) or a plot made by `@plot`; `drawn`, the
items that the figure draws; `failed`, the items that failed, which it leaves out; `labels`, the
labels of the plots that fit the items, empty for a `GraficoView`; and `files`, the files of
the project whose code makes the plot.

A `MakieView` draws the plot of `item_plots` with the label of its state `plot`, or the first one.
A `GraficoView` draws the plot of its file, or else the plot that a script gave it, or else an
empty plot for the plot editor. A plot made by `@plot` with data of its own draws no items.

As for every view, a view that the workspace holds has its output at the address `view/<view id>/output`, which gets a new revision when the items, the
states or the code of the view change. The figure has the size and the zoom of the windows of the view, from the states `size` and `limits`. Each call of `output` runs the code of
the plot and returns a new `Figure`, so a script can change the one that it gets. The windows of the view show one figure together, which they get from one call.
TODO: a plot with data of its own does not follow the items in that data.
TODO: a plot made by `@plot` can hold functions, such as one in its mapping. An edit of such a function gives no new revision.

```julia
output(workspace, MakieView(; items="item/<item id>")).figure
```
"""
DataBrowserAPI.output(workspace::Workspace, view::MakieView) =
    shown(workspace, view, fitting(workspace, DataBrowserCore.items(workspace, view.items), view.plot), String[])
DataBrowserAPI.output(workspace::Workspace, view::GraficoView) = output_with(Makie.Figure, workspace, view)
# The output of `view`, with the figure that `make(plot, workspace, ids)` gives.
function output_with(make, workspace, view::GraficoView)
    plot = isempty(view.file) ? something(view.plot, EMPTY_PLOT) : read_plot_file(workspace, view.file)
    ids = reads_items(plot) ? DataBrowserCore.items(workspace, view.items) : String[]
    return shown(workspace, view, fitting(workspace, ids, plot), isempty(view.file) ? String[] : [view.file]; make)
end

# The output of `view` for a window, once `output` failed. The figure is empty, and the user repairs the plot in its plot editor, for
# example a logarithmic scale after the view got items with negative values. The answer is `nothing` if there is no plot to
# repair: a `MakieView` has no plot editor, and the code of the file can fail to run.
editable_output(workspace, view::AbstractPlotView) = nothing
function editable_output(workspace, view::GraficoView)
    try
        return output_with((plot, workspace, ids) -> figure_of(Grafico.editable_figure, plot, workspace, ids), workspace, view)
    catch error
        error isa InterruptException && rethrow()
        return nothing
    end
end

# Julia can't copy a figure.
DataBrowserCore.shares_output(::AbstractPlotView) = false

# The file of the plot alone stands for its code: an edit in the plot editor defines methods, and a walk of all the code that Grafico runs would delay each one.
DataBrowserCore.made_from(workspace::Workspace, view::GraficoView) = DataBrowserCore.file_versions(workspace, view)

# The project can also give another plot under the same label, or one more plot for the same items.
function DataBrowserCore.made_from(workspace::Workspace, view::MakieView)
    (; plot, labels) = fitting(workspace, DataBrowserCore.items(workspace, view.items), view.plot)
    plot === nothing && return labels
    (; hash, objects) = code_revision(Any[plot.setup, plot.draw])
    return hash, objects, labels
end

# The code of the plot: the functions that draw it, or for a plot made by `@plot`, its file or the
# plot printed as code. No plot draws a selection without items, or items whose types are not known yet.
function DataBrowserAPI.code(workspace::Workspace, view::MakieView)
    (; plot) = fitting(workspace, DataBrowserCore.items(workspace, view.items), view.plot)
    return plot === nothing ? Method[] : [collect(methods(plot.setup)); collect(methods(plot.draw))]
end
DataBrowserAPI.code(::Workspace, view::GraficoView) =
    isempty(view.file) ? [(; text=repr(something(view.plot, EMPTY_PLOT)))] : [(; view.file)]

# What `view` shows for `found`, the answer of `fitting`, and the files of its plot. A plot made
# by `@plot` that reads nothing yet draws even without items, so that the user can start it in the
# plot editor.
function shown(workspace, view, found, files::Vector{String}; make=Makie.Figure)
    isempty(found.waiting) || DataBrowserCore.processed(workspace, found.waiting)
    ready = isempty(found.waiting) && found.plot !== nothing && (!isempty(found.drawn) || draws_without_items(found.chosen))
    made = ready ? make(found.plot, workspace, found.drawn) : nothing
    made === nothing || lay_out!(made, view)
    message = made === nothing && isempty(found.waiting) ? missing_figure(workspace, found) : ""
    return (; figure=made, message, found.plot, found.drawn, found.waiting, found.failed, found.labels, files)
end

# Give `figure` the size and the zoom that the states of `view` hold.
function lay_out!(figure::Makie.Figure, view::AbstractPlotView)::Nothing
    isempty(view.size) || Makie.resize!(figure.scene, view.size...)
    for axis in figure.content
        axis isa Makie.Axis && haskey(view.limits, place(axis)) || continue
        x0, y0, x1, y1 = view.limits[place(axis)]
        ## Makie computes the limits of an axis again when it saves the figure, except for these.
        axis.limits[] = ((x0, x1), (y0, y1))
    end
    return nothing
end

# The place of `axis` in the grid of its figure, the key of the state `limits` of a view:
# `"1,2"` for `fig[1, 2]`, and `"1,1/2,1"` for the place `[2, 1]` of a layout at `fig[1, 1]`.
function place(axis::Makie.Axis)::String
    places = String[]
    content = Makie.GridLayoutBase.gridcontent(axis)
    while content !== nothing
        pushfirst!(places, "$(first(content.span.rows)),$(first(content.span.cols))")
        content = content.parent === nothing ? nothing : Makie.GridLayoutBase.gridcontent(content.parent)
    end
    return join(places, "/")
end

# Why a view whose items are all computed has no figure, for `found`, the answer of `fitting`. A view
# without items, such as one that follows an empty selection, needs no explanation.
function missing_figure(workspace, found)::String
    isempty(found.ids) && return ""
    if isempty(found.drawn)
        x = first(found.failed)
        count = length(found.failed)
        return "$(count == 1 ? "The item" : "All $count items") failed. $(DataBrowserCore.label(workspace, x)): $(item_error(workspace, x))"
    end
    isempty(found.labels) || return "These items have no plot '$(found.chosen)'. Their plots: $(join(found.labels, ", "))"
    kinds = join(sort!(unique!(["`$(DataBrowserAPI.kind(T))`" for T in found.types])), ", ")
    return length(found.types) == 1 ? "The project has no plot for items of the kind $kinds" :
        "The project has no plot that draws all these items, of the kinds $kinds"
end

# Why the item `x` failed, in one line. The first line of its error says which call failed, such as
# `Failed to process a.csv`, the second one why, and the others are the stack trace.
function item_error(workspace, x)::String
    lines = split(read(workspace, DataBrowserCore.item_address(x) * "/data").message, '\n')
    return lines[min(2, end)]
end

# Whether `chosen`, the plot of a view, draws when the view has no items: a plot made by `@plot`
# that reads no items, or reads none yet, does; a plot of `item_plots` does not.
draws_without_items(chosen::Graphic) = !reads_items(chosen) || !Grafico.takes_input(chosen)
draws_without_items(::AbstractString) = false


"""
    read_plot_file(workspace, file::AbstractString) -> Graphic

The plot that the code of `file` makes, as the state `file` of a [`GraficoView`](@ref) names it: a
path from the folder of `databrowser.toml`, such as `plots/grafico1.jl`. The code runs as
`Grafico.evaluate_code` runs it, so it can call the functions of the project. While the user tries a value in
the code, the plot has that value and the file does not.
"""
function read_plot_file(workspace, file::AbstractString)::Graphic
    code = DataBrowserCore.tried_text(workspace, "file/$file")
    kept = @lock PLOT_FILES_LOCK get(get(PLOT_FILES, workspace, Dict()), file, nothing)
    kept !== nothing && first(kept) == code && return last(kept)
    plot = plot_of_code(code, file)
    @lock PLOT_FILES_LOCK get!(Dict{String,Pair{String,Graphic}}, PLOT_FILES, workspace)[String(file)] = code => plot
    return plot
end

# For each workspace, the code of each file of a plot that `read_plot_file` read, and the plot that
# the code made, so that the code runs again only when it changes. A workspace that no one uses any
# more leaves the dictionary with its plots.
const PLOT_FILES = WeakKeyDict{Workspace,Dict{String,Pair{String,Graphic}}}()
const PLOT_FILES_LOCK = ReentrantLock()

# The plot that `code`, the text of the file `file`, makes.
function plot_of_code(code::AbstractString, file::AbstractString)::Graphic
    plot = Grafico.evaluate_code(code)
    plot isa Graphic || error("The code of '$file' gives a $(typeof(plot)), and no plot made by `@plot`")
    return plot
end

"""
    write_plot_file(workspace, file::AbstractString, plot::Graphic)

Write the code of `plot` to `file`, a path from the folder of `databrowser.toml`, such as
`plots/grafico1.jl`. The file holds `repr(plot)`, after a comment that says what writes it, so that
[`read_plot_file`](@ref) gives the plot again.

TODO: the file belongs to the user. Change only the part of the code that an edit changes, and
keep their formatting, comments and variables, as docs/plot-editor.md describes.
"""
write_plot_file(workspace, file::AbstractString, plot::Graphic) = DataBrowserCore.write!(workspace, "file/$file", plot_code(plot))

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

# A path for the code of a new plot of the view `view`, such as `plots/grafico1.jl`, which no file has yet.
function unused_plot_file(workspace, view::AbstractString)::String
    file, n = "plots/$view.jl", 1
    while ispath(joinpath(DataBrowserAPI.project_folder(DataBrowserCore.project(workspace)), file))
        n += 1
        file = "plots/$view-$n.jl"
    end
    return file
end

"""
    fitting(workspace, ids, chosen) -> NamedTuple

What a [`MakieView`](@ref) or a [`GraficoView`](@ref) draws for the items `ids` with the plot
`chosen`: the label of a plot that [`item_plots`](@ref) gives, or a plot made by `@plot`. The
workspace gives the `readiness` and the type of each item from the tables that it published last,
in memory: `fitting` computes no item, loads no data and runs no query, so it takes a few
nanoseconds for each item, and a view that waits for many items reads again at each revision
without cost. It holds `ids` and `chosen`, and:

- `plot`, the plot that draws the items, or `nothing` when none does. When `chosen` is a plot made
  by `@plot`, it draws the items of every type. Otherwise `plot` is an [`ItemPlot`](@ref) that
  [`item_plots`](@ref) gives, by its label, for every type of the computed items: the same
  `ItemPlot`, so that its functions draw the items of each type. With `chosen`
  empty, the plot is the first one by label.
- `labels`, the labels of the plots that every type of the items has in common, or none when
  `chosen` is a plot made by `@plot`.
- `drawn`, the ids of the computed items, which the plot draws, in the order of `ids`.
- `types`, the types of these items.
- `failed`, the ids of the items whose latest version failed. The plot leaves them out.
- `waiting`, the ids of the other items, which are not computed yet. It is empty when the computed
  items have types and no plot draws them.

An item that is not computed yet has the type of its latest version that has a result, which a
`process` method can change, so its type is not known: it is in `waiting`, and the view finds
its plot once it is computed.

TODO: a selection of groups alone is computed even when no plot draws groups.
"""
function fitting(workspace, ids::AbstractVector{<:AbstractString}, chosen::Union{AbstractString,Graphic})
    drawn, failed, waiting, types = String[], String[], String[], Set{Type}()
    for x in ids
        readiness = DataBrowserCore.readiness(workspace, x)
        if readiness == DataBrowserCore.CURRENT
            push!(drawn, x)
            push!(types, DataBrowserCore.valuetype(workspace, x))
        else
            push!(readiness == DataBrowserCore.FAILED ? failed : waiting, x)
        end
    end
    return (; ids, chosen, drawn, types, failed, waiting, chosen_plot(DataBrowserCore.project(workspace), chosen, types, waiting)...)
end

# The plot that draws items of the types `types`, and the labels of the plots that fit them. A plot
# made by `@plot` draws items of every type. A label chooses among the plots that `item_plots` gives,
# and the view stops waiting for the items when no plot draws them.
chosen_plot(project, chosen::Graphic, types, waiting) = (; plot=chosen, labels=String[])
function chosen_plot(project, chosen::AbstractString, types, waiting)
    plots = common_plots(project, types)
    at = findfirst(plot -> isempty(chosen) || plot.label == chosen, plots)
    isempty(types) || at !== nothing || empty!(waiting)
    return (; plot=at === nothing ? nothing : plots[at], labels=String[plot.label for plot in plots])
end

# The plots that `item_plots` gives for every type of `types` in `project`, sorted by label. Two
# types can give plots with one label and different functions, so a plot counts for both types only
# when it is the same plot. A method may come from a script that ran after this task started.
function common_plots(project, types)::Vector{ItemPlot}
    plots = ItemPlot[]
    for (i, T) in enumerate(types)
        found = Base.invokelatest(item_plots, project, T)
        plots = i == 1 ? sort(found; by=plot -> plot.label) : filter(in(found), plots)
    end
    return plots
end
