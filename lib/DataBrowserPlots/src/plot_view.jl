using DataBrowserAPI: AbstractGroup, AbstractView, ViewInput, label

"""
    MakieView(; items=String[], plot="")

A view of kind `:makie`: a Makie figure of the items of its input `items`, which a plot that
[`item_plots`](@ref) gives for the type of those items makes. A [`GraficoView`](@ref) makes its
figure from a plot made by `@plot` and shows it the same way.

- The state `plot` holds the label of the plot. While it is empty, the view shows the first plot,
  by label, that `item_plots` gives for the items.
- The state `plots` holds the labels of the plots that `item_plots` gives for the items, for a
  client to offer as the values of `plot`. It is empty until a plot window shows the view (see
  [`plot_windows`](@ref)).
- The state `limits` holds the limits of each axis that the user zoomed or panned, as
  `[xmin, ymin, xmax, ymax]`. Its key is the place of the axis in the grid of the figure: `"1,2"`
  for `fig[1, 2]`, and `"1,1/2,1"` for the place `[2, 1]` of a layout at `fig[1, 1]`. An axis
  without a key has its automatic limits, and a reset of its zoom removes its key. All windows that
  show the view follow the limits, for example on a phone and on a computer. A new figure,
  such as after a change of the items, keeps them.
  TODO: when a plot has an axis for each group, a change of the items can move a zoom to the
  axis of another group.

```julia
visualize!(workspace, MakieView(; items="view/tree/selection"); id="plot")
write!(workspace, "view/plot/state/plot", "X–Y")
```
"""
struct MakieView <: AbstractView
    items::ViewInput
    plot::String
    plots::Vector{String}
    limits::Dict{String,Vector{Float64}}
end
MakieView(; items=String[], plot::AbstractString="", limits=Dict{String,Vector{Float64}}()) =
    MakieView(items, plot, String[], limits)
DataBrowserAPI.kind(::Type{MakieView}) = :makie
DataBrowserAPI.client_states(::MakieView) = (:plots, :limits)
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
  plot editor writes the code of each edited plot there (see [`plot_windows`](@ref)). A view
  without a file gets a new one at the first edit.
- The state `plot` holds a plot that a script gives, which the view draws while it has no file.
  the workspace saves no such plot in `databrowser.toml`, since it can hold functions and data, so a script that adds
  the view adds it again at each start. A view with neither a file nor a plot draws an empty plot,
  for the user to build in the plot editor.
- The state `limits` holds the limits of each axis, as the state `limits` of a `MakieView` does.

The plot below shows the columns `time` and `brightness` of the data of each item, with a color
for each value of the metadata `star`. A plot with data of its own, such as `data(table)`, draws
that data in place of the items:

```julia
plot = @plot mapping(:data.time, :data.brightness; color = binned(:star)) begin
    visual(Scatter; markersize = 4)
end
visualize!(workspace, GraficoView(plot; items="view/tree/selection"); id="brightness")
```
"""
struct GraficoView <: AbstractView
    items::ViewInput
    plot::Union{Nothing,Graphic}
    file::String
    limits::Dict{String,Vector{Float64}}
end
GraficoView(; items=String[], plot::Union{Nothing,Graphic}=nothing, file::AbstractString="", limits=Dict{String,Vector{Float64}}()) =
    GraficoView(items, plot, file, limits)
GraficoView(plot::Graphic; items=String[]) = GraficoView(; items, plot)
DataBrowserAPI.kind(::Type{GraficoView}) = :grafico
DataBrowserAPI.client_states(::GraficoView) = (:limits,)
# TODO: the title of the figure.
DataBrowserAPI.label(::GraficoView)::String = "Plot"

# the workspace saves no plot made by `@plot` in `databrowser.toml`, since it can hold functions and data: the state
# `file` keeps the path of the code of a plot instead.
# TODO: splitting a window and undoing a close also go through this saved form, so a plot that a
# script made and the plot editor never changed is lost there, and after a reopen without the
# script (docs/plans/saving-windows.md).
Workspace.stored(::Graphic) = nothing

# The plot of a `GraficoView` that has none yet: it maps nothing and has no lines, and draws the
# items of its view once the user maps their paths in the plot editor, such as `:data.V`.
# `@plot mapping() begin end` would not do: with an empty block, `@plot` draws the header as a
# line, and `mapping()` alone fails to draw.
const EMPTY_PLOT = Graphic(Grafico.PlotLine[]; header=Grafico.mapping())

# A plot has the Run button, and one run of it is a call of `output`.
DataBrowserAPI.receive(workspace::Workspace.Workspace, ::Union{MakieView,GraficoView}, ::DataBrowserAPI.Start) = Workspace.run_output!(workspace)
DataBrowserAPI.receive(workspace::Workspace.Workspace, ::Union{MakieView,GraficoView}, ::DataBrowserAPI.Stop) = Workspace.stop_output!(workspace)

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

As for every view, the workspace keeps the output of a view that it holds, at the address
`view/<id>/output`. However, it computes that output again only when the items or the states of the
view change. TODO: follow the file of the plot and the code of `item_plots` as well; a plot window
follows them already, and makes its own figure.

```julia
output(workspace, MakieView(; items=["item/a.csv"])).figure
```
"""
DataBrowserAPI.output(workspace::Workspace.Workspace, view::MakieView) =
    shown(workspace, fitting(workspace, Workspace.items(workspace, view.items), view.plot), String[])
function DataBrowserAPI.output(workspace::Workspace.Workspace, view::GraficoView)
    plot = isempty(view.file) ? something(view.plot, EMPTY_PLOT) : read_plot_file(workspace, view.file)
    ids = reads_items(plot) ? Workspace.items(workspace, view.items) : String[]
    return shown(workspace, fitting(workspace, ids, plot), isempty(view.file) ? String[] : [view.file])
end

# The code of the plot: the functions that draw it, or for a plot made by `@plot`, its file or the
# plot printed as code. No plot draws a selection without items, or items whose types are not known yet.
function DataBrowserAPI.code(workspace::Workspace.Workspace, view::MakieView)
    (; plot) = fitting(workspace, Workspace.items(workspace, view.items), view.plot)
    return plot === nothing ? Method[] : [collect(methods(plot.setup)); collect(methods(plot.draw))]
end
# The same calls as in `Figure(plot, workspace, ids)`. No plot draws items that are still computing.
function DataBrowserAPI.calls(workspace::Workspace.Workspace, view::MakieView)
    (; plot, drawn, waiting) = fitting(workspace, Workspace.items(workspace, view.items), view.plot)
    (plot === nothing || isempty(drawn) || !isempty(waiting)) && return []
    data = DataBrowserAPI.data.(workspace[drawn])
    metadata = [DataBrowserAPI.metadata(workspace, x) for x in drawn]
    return [(plot.setup, data, metadata), (plot.draw, data, metadata, plot.setup(data, metadata))]
end
DataBrowserAPI.code(::Workspace.Workspace, view::GraficoView) =
    isempty(view.file) ? [(; text=repr(something(view.plot, EMPTY_PLOT)))] : [(; view.file)]

# What a plot view shows for `found`, the answer of `fitting`, and the files of its plot. A plot made
# by `@plot` that reads nothing yet draws even without items, so that the user can start it in the
# plot editor.
function shown(workspace, found, files::Vector{String})
    isempty(found.waiting) || Workspace.processed(workspace, found.waiting)
    ready = isempty(found.waiting) && found.plot !== nothing && (!isempty(found.drawn) || draws_without_items(found.chosen))
    made = ready ? Makie.Figure(found.plot, workspace, found.drawn) : nothing
    message = made === nothing && isempty(found.waiting) ? missing_figure(workspace, found) : ""
    return (; figure=made, message, found.plot, found.drawn, found.waiting, found.failed, found.labels, files)
end

# Why a view whose items are all computed has no figure, for `found`, the answer of `fitting`. A view
# without items, such as one that follows an empty selection, needs no explanation.
function missing_figure(workspace, found)::String
    isempty(found.ids) && return ""
    if isempty(found.drawn)
        x = first(found.failed)
        count = length(found.failed)
        return "$(count == 1 ? "The item" : "All $count items") failed. $(Workspace.label(workspace, x)): $(item_error(workspace, x))"
    end
    isempty(found.labels) || return "These items have no plot '$(found.chosen)'. Their plots: $(join(found.labels, ", "))"
    kinds = join(sort!(unique!(["`$(DataBrowserAPI.kind(T))`" for T in found.types])), ", ")
    return length(found.types) == 1 ? "The project has no plot for items of the kind $kinds" :
        "The project has no plot that draws all these items, of the kinds $kinds"
end

# Why the item `x` failed, in one line. The first line of its error says which call failed, such as
# `Failed to process a.csv`, the second one why, and the others are the stack trace.
function item_error(workspace, x)::String
    lines = split(read(workspace, Workspace.item_address(x) * "/data").message, '\n')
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
`Grafico.evaluate_code` runs it, so it can call the functions of the project.
"""
function read_plot_file(workspace, file::AbstractString)::Graphic
    code = read(workspace, "file/$file").text
    kept = @lock PLOT_FILES_LOCK get(get(PLOT_FILES, workspace, Dict()), file, nothing)
    kept !== nothing && first(kept) == code && return last(kept)
    plot = plot_of_code(code, file)
    @lock PLOT_FILES_LOCK get!(Dict{String,Pair{String,Graphic}}, PLOT_FILES, workspace)[String(file)] = code => plot
    return plot
end

# For each workspace, the code of each file of a plot that `read_plot_file` read, and the plot that
# the code made, so that the code runs again only when it changes. A workspace that no one uses any
# more leaves the dictionary with its plots.
const PLOT_FILES = WeakKeyDict{Workspace.Workspace,Dict{String,Pair{String,Graphic}}}()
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
    while ispath(joinpath(DataBrowserAPI.project_folder(Workspace.project(workspace)), file))
        n += 1
        file = "plots/$view-$n.jl"
    end
    return file
end

"""
    plot_windows(workspace) -> windows

The plot windows of the clients of `workspace`. Each window that shows a [`MakieView`](@ref) or a
[`GraficoView`](@ref) has a Makie figure of its own, made by the plot of the view, and the client
draws it with the viewer of WgpuMakie. A window of a `GraficoView` can also show the plot editor of Grafico, which is
a second figure. `plot_windows` has a method only after `using WgpuMakie`. `serve` of DataBrowser calls
it, and `close` on the result closes every window.

A window draws a new figure when the items or the plot of its view change, when the file of the
plot changes, and when the code of the plot changes: an edit that Revise loads, a method defined in the REPL, or another
`item_plots` method. TODO: a plot with data of its own does not follow the items in that data. The figure looks as the code of the plot and the Makie theme in use give it.

The window first finds the plot from the types of the items, which the workspace knows without
their data (see [`fitting`](@ref)), so a selection that no plot draws computes and loads nothing.

A client window reaches its figure through [`client_window`](@ref), at the address of the output of
the view, `view/<id>/output`, and its plot editor at `view/<id>/output/editor`.

```julia
windows = plot_windows(workspace)
window = client_window(windows, "w")
watch = DataBrowserCore.subscribe(reply -> nothing, window, "view/makie1/output"; width=800, height=600)
read(window, "view/makie1/output").messages
close(watch)
```
"""
function plot_windows end

"""
    client_window(windows, id::AbstractString)

The window `id` of a client, among the plot windows `windows` that [`plot_windows`](@ref) gives,
as the target of `subscribe`, `read` and `write!` of DataBrowserCore at the address of the output
of a [`MakieView`](@ref) or a [`GraficoView`](@ref), such as `view/plot/output`, or, for a `GraficoView`, at the address of its
plot editor, `view/plot/output/editor`. The client chooses the id. The guide to the runtime interface describes the messages:

- `subscribe(f, window, address; width, height)` opens the window with that size, in logical
  pixels, and a figure of its own. At each new revision of the window, `f` gets what `read` gives, with
  only the messages that `f` has not had yet. `close` on the
  result closes the window and deletes its figure. At the address of the plot editor, it opens and closes
  only the plot editor of an open window.
- `read(window, address; from=0)` gives the status of the window, and the messages that draw its
  figure, from the `from`th, counted from 0.
- `write!(window, address, value)` takes a map with `confirmed`, the number of messages that the
  client has drawn; `input`, the bytes of a message of the viewer, such as a turn of the mouse
  wheel; `width` and `height`, the size of the next figure; or `editing`, whether the client should
  show the plot editor of a `GraficoView`.

!!! warning "Deprecated"
    A plot window is the only view whose client reads its output through a protocol of its own,
    and not as a value of the workspace. Plot views will get an output as every other view has, and
    `client_window` then goes away. TODO: see the extension of WgpuMakie in DataBrowserPlots.
"""
function client_window end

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
        readiness = Workspace.readiness(workspace, x)
        if readiness == Workspace.CURRENT
            push!(drawn, x)
            push!(types, Workspace.valuetype(workspace, x))
        else
            push!(readiness == Workspace.FAILED ? failed : waiting, x)
        end
    end
    return (; ids, chosen, drawn, types, failed, waiting, chosen_plot(Workspace.project(workspace), chosen, types, waiting)...)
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
