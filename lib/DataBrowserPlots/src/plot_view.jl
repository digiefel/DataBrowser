using DataBrowserAPI: AbstractGroup, AbstractView, Address, Run, Start, Stop, ViewInput, label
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
    MakieView(; plot="")

A view of kind `:makie`: a Makie figure of its input `items`, which a plot that
[`item_plots`](@ref) gives for the type of those items makes. A [`GraficoView`](@ref) makes its
figure from a plot made by `@plot` and shows it the same way.

- The state `plot` holds the label of the plot. While it is empty, the view shows the first plot,
  by label, that `item_plots` gives for the items.
- What the user picks is a rectangle: the state `selection` holds it, as the limits of the axis that has it, `[xmin, ymin, xmax, ymax]`. Its key is the place of the axis in the grid of the figure: `"1,2"`
  for `fig[1, 2]`, and `"1,1/2,1"` for the place `[2, 1]` of a layout at `fig[1, 1]`.
- The output `selection` holds the data in the rectangle: a part `view(item, indices...)` of each item that the figure draws there, such as rows of a table. A figure can
  also draw numbers that are in no item, such as an average that its code computes. If the axis draws nothing else, the selection holds a table of the points, a [`PlottedPoints`](@ref).
  When the items change, the view selects again what is in the rectangle.

```julia
workspace.views["<view id>"] = MakieView(; plot="<label of a plot>")
workspace["views/<view id>/input/items"] = "views/<id of the view to follow>/output/selection"    # draws what is selected in another view
workspace["views/<view id>/state/selection"] = Dict("1,1" => [0.1, 0.0, 0.3, 5.0])    # select x from 0.1 to 0.3 and y from 0 to 5
workspace.views["<id of another view>"] = SmartView()    # shows the selected data
workspace["views/<id of another view>/input/items"] = "views/<view id>/output/selection"
```

The renderer adds four states that `output` does not get (see `describe_view!` of DataBrowserCore):

- `limits` holds the limits of each axis that the user zoomed or panned, in the form of the selection. An axis
  without a key has its automatic limits, and a reset of its zoom removes its key. A new figure,
  such as after a change of the items, keeps them.
  TODO: when a plot has an axis for each group, a change of the items can move a zoom to the
  axis of another group.
- `size` holds the width and the height of the figure, in logical pixels. All windows of the view
  show one figure, for example on a phone and on a computer, and the window that the user works in
  writes its size here.
- `plots` holds the labels of the plots that `item_plots` gives for the items, for a
  client to offer as the values of `plot`. It is empty until a window shows the view.
- `plot_transition_s` holds the seconds that the figure takes to turn into the next one, such as that of other items. While it is `nothing`, as at first,
  the setting `plot_transition_s` of the project gives this time (see [`ProjectConfig`](@ref DataBrowserAPI.ProjectConfig)).
"""
Base.@kwdef struct MakieView <: AbstractPlotView
    plot::String = ""
end
DataBrowserAPI.kind(::Type{MakieView}) = :makie
# The label of the plot that the view draws, which is the first of the state `plots` until the user chooses one.
function DataBrowserAPI.label(x::DataBrowserCore.PlacedView{MakieView})::String
    plots = [value for (name, value) in x.drawing if name === :plots]
    return !isempty(x.view.plot) ? x.view.plot : isempty(plots) || isempty(only(plots)) ? "Plot" : first(only(plots))
end

"""
    GraficoView(; code=nothing)
    GraficoView(plot::Graphic)

A view of kind `:grafico`: a plot made by `@plot` of Grafico, drawn with its input `items`.
`Figure(plot)` turns the plot into a Makie figure, and the view shows that figure as a
[`MakieView`](@ref) shows its own. The user can also open the plot editor of Grafico beside it.

The code of the view, at `views/<view id>/code`, is the plot itself, and an assignment replaces it:

- The address of a Julia file of the project whose code makes the plot, such as `Address("files/plots/grafico1.jl")`. The view draws again when the file changes, and the
  plot editor writes the code of each edited plot there.
- A plot that a script made with `@plot`. The first edit in the plot editor writes its code to a new file, which the view then follows.
  The workspace saves no such plot in `databrowser.toml`, since it can hold functions and data, so a script that adds
  the view adds it again at each start.
- With `nothing`, the view draws an empty plot, for the user to build in the plot editor.

The states `limits`, `size` and `plot_transition_s` of its renderer, and the selection, hold the limits of each axis, the size of the figure, the time that it takes to turn into the next one, and what the user selected, as those of a `MakieView` do.

The plot below shows two columns of the data of each item, with a color
for each value of a metadata key. A plot with data of its own, such as `data(table)`, draws
that data in place of the items:

```julia
plot = @plot mapping(:data.<x column>, :data.<y column>; color = binned(:<metadata key>)) begin
    visual(Scatter; markersize = 4)
end
workspace.views["<view id>"] = GraficoView(plot)
workspace["views/<view id>/input/items"] = "views/<id of the view to follow>/output/selection"
```
"""
Base.@kwdef struct GraficoView <: AbstractPlotView
    code::Union{Nothing,Address,Graphic} = nothing
end
DataBrowserAPI.kind(::Type{GraficoView}) = :grafico
# TODO: the title of the figure.
DataBrowserAPI.label(::GraficoView)::String = "Plot"

# The workspace saves no plot made by `@plot` in `databrowser.toml`, since it can hold functions and data. The address of
# the file with its code is there instead.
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
    output(workspace, items, view::MakieView) -> NamedTuple
    output(workspace, items, view::GraficoView) -> NamedTuple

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
A `GraficoView` draws the plot of its code, or an empty plot for the plot editor. A plot made by `@plot` with data of its own draws no items.

As for every view, a view that the workspace holds has its output at the address `views/<view id>/output`, which gets a new revision when the items, the
states or the code of the view change. The figure has the size that its code gives it, and shows all of its data: the windows add the zoom and the size that the user chose. Each call of `output` runs the code of
the plot and returns a new `Figure`, so a script can change the one that it gets. The windows of the view show one figure together, which they get from one call.
TODO: a plot with data of its own does not follow the items in that data.
TODO: a plot made by `@plot` can hold functions, such as one in its mapping. An edit of such a function gives no new revision.

```julia
output(workspace.views["<view id>"]).figure
```
"""
DataBrowserAPI.output(workspace::Workspace, items::ViewInput, view::MakieView) =
    shown(workspace, view, fitting(workspace, DataBrowserCore.items(workspace, items), view.plot), String[])
function DataBrowserAPI.output(workspace::Workspace, items::ViewInput, view::GraficoView)
    plot = plot_of(workspace, view.code)
    ids = reads_items(plot) ? DataBrowserCore.items(workspace, items) : String[]
    return shown(workspace, view, fitting(workspace, ids, plot), files_of(view.code))
end

# The plot that the code of a `GraficoView` gives, and the paths of its files, from the folder of `databrowser.toml`.
plot_of(::Workspace, ::Nothing) = EMPTY_PLOT
plot_of(::Workspace, plot::Graphic) = plot
plot_of(workspace::Workspace, file::Address) = read_plot_file(workspace, only(files_of(file)))
files_of(::Union{Nothing,Graphic}) = String[]
files_of(file::Address) = startswith(file.text, "files/") ? [String(chopprefix(file.text, "files/"))] : error("'$(file.text)' is not the address of a file")

# Julia can't copy a figure.
DataBrowserCore.shares_output(::AbstractPlotView) = false

# The file of the plot alone stands for its code: an edit in the plot editor defines methods, and a walk of all the code that Grafico runs would delay each one.
DataBrowserCore.made_from(workspace::Workspace, ::GraficoView, placed) = DataBrowserCore.file_versions(workspace, placed)

# The project can also give another plot under the same label, or one more plot for the same items.
function DataBrowserCore.made_from(workspace::Workspace, view::MakieView, placed)
    (; plot, labels) = fitting(workspace, DataBrowserCore.items(workspace, DataBrowserCore.input(placed, :items)), view.plot)
    plot === nothing && return labels
    (; hash, objects) = code_revision(Any[plot.setup, plot.draw])
    return hash, objects, labels
end

# The choices for the code of a `MakieView` are the plots that draw its items. No plot draws a selection without items, or items whose types are not known yet. A `GraficoView` has one choice:
# its file, or its plot, which shows printed as code.
function DataBrowserAPI.code(workspace::Workspace, items::ViewInput, view::MakieView)
    (; types) = fitting(workspace, DataBrowserCore.items(workspace, items), view.plot)
    return common_plots(workspace.project, types)
end
DataBrowserAPI.code(view::GraficoView) = [something(view.code, EMPTY_PLOT)]
DataBrowserCore.picked_label(view::MakieView) = view.plot
DataBrowserCore.type_code(::AbstractPlotView) = Method[]
DataBrowserCore.choice_label(plot::ItemPlot) = plot.label
DataBrowserCore.choice_label(::Graphic) = "plot"
DataBrowserCore.places_of(plot::ItemPlot) = [(; at=plot.made_at, text=repr(plot.label)); collect(methods(plot.setup)); collect(methods(plot.draw))]
DataBrowserCore.places_of(plot::Graphic) = [(; text=repr(plot))]

# The data in the rectangle that the user drew. While a window shows the plot, the window finds it in its own figure.
function DataBrowserAPI.selected(workspace::Workspace, items::ViewInput, view::AbstractPlotView, rectangle::Dict{String,Vector{Float64}})
    (; figure, drawn) = DataBrowserAPI.output(workspace, items, view)
    axis = figure === nothing ? nothing : axis_at(figure, rectangle)
    axis === nothing && return String[]
    return selected_data(axis, area(rectangle[place(axis)]), workspace.items[drawn])
end
# The axis of `figure` with an entry in `limits`, or `nothing`.
function axis_at(figure::Makie.Figure, limits)::Union{Nothing,Makie.Axis}
    at = findfirst(block -> block isa Makie.Axis && haskey(limits, place(block)), figure.content)
    return at === nothing ? nothing : figure.content[at]
end
area((x0, y0, x1, y1)) = Makie.Rect2d(x0, y0, x1 - x0, y1 - y0)

# What `view` shows for `found`, the answer of `fitting`, and the files of its plot. A plot made
# by `@plot` that reads nothing yet draws even without items, so that the user can start it in the
# plot editor.
function shown(workspace, view, found, files::Vector{String})
    isempty(found.waiting) || DataBrowserCore.processed(workspace, found.waiting)
    ready = isempty(found.waiting) && found.plot !== nothing && (!isempty(found.drawn) || draws_without_items(found.chosen))
    made = ready ? Makie.Figure(found.plot, workspace, found.drawn) : nothing
    message = made === nothing && isempty(found.waiting) ? missing_figure(workspace, found) : ""
    return (; figure=made, message, found.plot, found.drawn, found.waiting, found.failed, found.labels, files)
end

# The place of `axis` in the grid of its figure, the key of the states `limits` and `selection` of a view:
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
        return "$(count == 1 ? "The item" : "All $count items") failed. $(workspace[item_address(x) * "/label"]): $(item_error(workspace, x))"
    end
    isempty(found.labels) || return "These items have no plot '$(found.chosen)'. Their plots: $(join(found.labels, ", "))"
    kinds = join(sort!(unique!(["`$(DataBrowserAPI.kind(T))`" for T in found.types])), ", ")
    return length(found.types) == 1 ? "The project has no plot for items of the kind $kinds" :
        "The project has no plot that draws all these items, of the kinds $kinds"
end

# Why the item `x` failed, in one line. The first line of its error says which call failed, such as
# `Failed to process a.csv`, the second one why, and the others are the stack trace.
function item_error(workspace, x)::String
    lines = split(workspace[item_address(x) * "/failure"], '\n')
    return lines[min(2, end)]
end

# Whether `chosen`, the plot of a view, draws when the view has no items: a plot made by `@plot`
# that reads no items, or reads none yet, does; a plot of `item_plots` does not.
draws_without_items(chosen::Graphic) = !reads_items(chosen) || !Grafico.takes_input(chosen)
draws_without_items(::AbstractString) = false


"""
    read_plot_file(workspace, file::AbstractString) -> Graphic

The plot that the code of `file` makes, as the code of a [`GraficoView`](@ref) names it: a
path from the folder of `databrowser.toml`, such as `plots/grafico1.jl`. The code runs as
`Grafico.evaluate_code` runs it, so it can call the functions of the project. While the user tries a value in
the code, the plot has that value and the file does not.
"""
function read_plot_file(workspace, file::AbstractString)::Graphic
    code = DataBrowserCore.tried_text(workspace, "files/$file")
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
write_plot_file(workspace, file::AbstractString, plot::Graphic) = (workspace.files[file] = plot_code(plot); nothing)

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
    while ispath(joinpath(DataBrowserAPI.project_folder(workspace.project), file))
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
        readiness = workspace[item_address(x) * "/readiness"]
        if readiness == DataBrowserCore.CURRENT
            push!(drawn, x)
            push!(types, workspace[item_address(x) * "/type"])
        else
            push!(readiness == DataBrowserCore.FAILED ? failed : waiting, x)
        end
    end
    return (; ids, chosen, drawn, types, failed, waiting, chosen_plot(workspace.project, chosen, types, waiting)...)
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
    isempty(plots) && return plots
    method = Base.invokelatest(which, item_plots, Tuple{typeof(project),Type{first(types)}})
    return ItemPlot[plot.made_at === nothing ? ItemPlot(plot.label, plot.setup, plot.draw, LineNumberNode(Int(method.line), method.file)) : plot for plot in plots]
end
