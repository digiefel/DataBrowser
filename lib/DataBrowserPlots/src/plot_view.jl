using DataBrowserAPI: AbstractGroup, AbstractView, Address, Run, Start, Stop, ViewInput, label
using DataBrowserCore: FAILED, CURRENT, RUN_IN, readiness, start_run!, stop_run!, write_mode!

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
    MakieView(; choice="")

A view of kind `:makie`: the Makie figure that its code makes from its input `items`. A [`GraficoView`](@ref) makes its
figure from a plot made by `@plot` and shows it the same way.

- Its code is a list of functions, each of which takes the items and gives a `Figure`. The user picks one in the menu of the window. The state `choice` has the label of the picked one for each type of item, under its [`kind`](@ref DataBrowserAPI.kind), so that the plot of
  one type stays when the user looks at another. A type without a label has the first function. For items of several types, a pick counts for each of them. Unless something else was assigned to `views/<view id>/code`, they are the plots that [`item_plots`](@ref) gives for the type of the items, sorted by label.
- As for every view, code of your own takes the place of this list. It can combine the plots of the project with other functions, as in the example. If it gives items in place of a figure, the first plot that fits draws them.
- What the user picks is a rectangle: the state `selection` holds it, as the limits of the axis that has it, `[xmin, ymin, xmax, ymax]`. Its key is the place of the axis in the grid of the figure: `"1,2"`
  for `fig[1, 2]`, and `"1,1/2,1"` for the place `[2, 1]` of a layout at `fig[1, 1]`.
- The output `selection` holds the data in the rectangle: a part `view(item, indices...)` of each item that the figure draws there, such as rows of a table. A figure can
  also draw numbers that are in no item, such as an average that its code computes. If the axis draws nothing else, the selection holds a table of the points, a [`PlottedPoints`](@ref).
  When the items change, the view selects again what is in the rectangle.

```julia
workspace.views["<view id>"] = MakieView()
workspace["views/<view id>/input/items"] = "views/<id of the view to follow>/output/selection"    # draws what is selected in another view
workspace["views/<view id>/state/choice"] = Dict("<type of the items>" => "<label of a plot>")
first_item(items) = items[1:1]
workspace["views/<view id>/code"] = [plot ∘ first_item for plot in code(workspace.views["<view id>"])]    # the same plots, each of the first item alone
workspace["views/<view id>/state/selection"] = Dict("1,1" => [0.1, 0.0, 0.3, 5.0])    # select x from 0.1 to 0.3 and y from 0 to 5
workspace.views["<id of another view>"] = SmartView()    # shows the selected data
workspace["views/<id of another view>/input/items"] = "views/<view id>/output/selection"
```

The renderer adds three states that `output` does not get (see `describe_view!` of DataBrowserCore):

- `limits` holds the limits of each axis that the user zoomed or panned, in the form of the selection. An axis
  without a key has its automatic limits, and a reset of its zoom removes its key. A new figure,
  such as after a change of the items, keeps them.
  TODO: when a plot has an axis for each group, a change of the items can move a zoom to the
  axis of another group.
- `size` holds the width and the height of the figure, in logical pixels. All windows of the view
  show one figure, for example on a phone and on a computer, and the window that the user works in
  writes its size here.
- `plot_transition_s` holds the seconds that the figure takes to turn into the next one, such as that of other items. While it is `nothing`, as at first,
  the setting `plot_transition_s` of the project gives this time (see [`ProjectConfig`](@ref DataBrowserAPI.ProjectConfig)).
"""
Base.@kwdef struct MakieView <: AbstractPlotView
    choice::Dict{String,String} = Dict{String,String}()
end
DataBrowserAPI.kind(::Type{MakieView}) = :makie
DataBrowserAPI.label(::MakieView)::String = "Plot"
# A view in a workspace has the label of its picked plot, once the types of its items are known.
function DataBrowserAPI.label(x::DataBrowserCore.PlacedView{MakieView})::String
    RUN_IN[] === nothing && return DataBrowserAPI.label(x.view)
    plots = DataBrowserCore.choices(RUN_IN[], x)
    return isempty(plots) ? DataBrowserAPI.label(x.view) : DataBrowserCore.choice_label(DataBrowserCore.picked_choice(RUN_IN[], x, plots))
end

# What the code of a `GraficoView` can be; see below.
const PlotCode = Union{Nothing,Address,Graphic,Vector{Union{Address,Graphic}}}

"""
    GraficoView(; code=nothing, choice="")
    GraficoView(code)

A view of kind `:grafico`: a plot made by `@plot` of Grafico, drawn with its input `items`.
`Figure(plot)` turns the plot into a Makie figure, and the view shows that figure as a
[`MakieView`](@ref) shows its own. The user can also open the plot editor of Grafico beside it.

The code of the view, at `views/<view id>/code`, is the plot itself, and an assignment replaces it:

- The address of a Julia file of the project whose code makes the plot, such as `Address("files/plots/grafico1.jl")`. The view draws again when the file changes, and the
  plot editor writes the code of each edited plot there.
- A plot that a script made with `@plot`. The first edit in the plot editor writes its code to a new file, which the view then follows.
  The workspace saves no such plot in `databrowser.toml`, since it can hold functions and data, so a script that adds
  the view adds it again at each start.
- A list of these. A button below the title bar of the window shows the picked one, and lists them after a click. The state `choice` holds its label, which for a file is the name of the file. The plot editor changes the picked one.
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
    code::PlotCode = nothing
    choice::String = ""
    GraficoView(code, choice="") = new(taken_plots(code), choice)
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
# A list without one of its plots would be another list, so it is left out whole.
DataBrowserCore.stored(plots::Vector{Union{Address,Graphic}}) = all(plot -> plot isa Address, plots) ? Any[DataBrowserCore.stored(plot) for plot in plots] : nothing
# A client and `databrowser.toml` give the files as addresses.
DataBrowserCore.StructUtils.make(::DataBrowserCore.ViewStyle, ::Type{PlotCode}, code) = taken_plots(DataBrowserCore.rebuilt(code)), DataBrowserCore.StructUtils.defaultstate(DataBrowserCore.ViewStyle())
taken_plots(code::Union{Nothing,Address,Graphic}) = code
taken_plots(code::AbstractVector) = Union{Address,Graphic}[DataBrowserCore.as_given(plot) for plot in code]
taken_plots(code) = throw(ArgumentError("The code of a `GraficoView` is a plot made by `@plot`, the `Address` of its file, or a list of these, not a $(typeof(code))"))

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

`editing` says whether the window shows the plot
editor, and `working` whether a later status is on its way.
"""
struct Status
    state::String
    message::String
    editing::Bool
    working::Bool
end

"""
    output(items, view::MakieView) -> NamedTuple
    output(items, view::GraficoView) -> NamedTuple

What `view` shows: `figure`, the Makie figure of its items, or `nothing` without items or when no plot draws them, which `message` then says. For a `GraficoView`, `output` also gives `plot`, the
plot made by `@plot` that makes the figure.

The picked code of a `MakieView` gives the figure. A `GraficoView` draws the picked plot of its code, or an empty plot for the plot editor. A plot made by `@plot` with data of its own draws no items.

As for every view, the items that failed are left out, and a view that the workspace holds has its output at the address `views/<view id>/output`, which gets a new revision when the items, the
states or the code of the view change. The figure has the size that its code gives it, and shows all of its data: the windows add the zoom and the size that the user chose. Each call of `output` runs the code of
the plot and returns a new `Figure`, so a script can change the one that it gets. The windows of the view show one figure together, which they get from one call.
TODO: a plot with data of its own does not follow the items in that data.
TODO: a plot made by `@plot` can hold functions, such as one in its mapping. An edit of such a function gives no new revision.

```julia
output(workspace.views["<view id>"]).figure
```
"""
DataBrowserAPI.output(figure::Makie.Figure, ::MakieView) = (; figure, message="")
function DataBrowserAPI.output(items, view::MakieView)
    types = unique(typeof.(items))
    plots = common_plots(RUN_IN[].project, types)
    isempty(plots) || return DataBrowserAPI.output(DataBrowserCore.picked_choice(plots, label_for(view, kinds_of(types), [plot.label for plot in plots]))(items), view)
    return (; figure=nothing, message=isempty(items) ? "" : missing_plot(types))
end
function DataBrowserAPI.output(items, view::GraficoView)
    plot = plot_of(RUN_IN[], picked_plot(view))
    figure = !reads_items(plot) ? Makie.Figure(plot) : isempty(items) && !draws_without_items(plot) ? nothing : Makie.Figure(plot, identity.(items))
    return (; figure, message="", plot)
end

# The plots and the files in the code of a `GraficoView`, and the picked one.
plots_in(::Nothing) = Any[EMPTY_PLOT]
plots_in(plot::Union{Address,Graphic}) = Any[plot]
plots_in(plots::Vector) = isempty(plots) ? plots_in(nothing) : Any[plots...]
picked_plot(view::GraficoView) = DataBrowserCore.picked_choice(plots_in(view.code), view.choice)
# The plot of a choice, and the paths of its files, from the folder of `databrowser.toml`.
plot_of(_, plot::Graphic) = plot
plot_of(workspace::Workspace, file::Address) = read_plot_file(workspace, only(files_of(file)))
files_of(::Graphic) = String[]
files_of(file::Address) = startswith(file.text, "files/") ? [String(chopprefix(file.text, "files/"))] : error("'$(file.text)' is not the address of a file")

# Julia can't copy a figure.
DataBrowserCore.shares_output(::AbstractPlotView) = false

# The file of the plot alone stands for its code: an edit in the plot editor defines methods, and a walk of all the code that Grafico runs would delay each one.
DataBrowserCore.made_from(workspace::Workspace, ::GraficoView, placed) = DataBrowserCore.file_versions(workspace, placed)

# The code of a `MakieView` alone stands for it, since a walk of the code of Makie would take long. The project can also give another plot under the same label, or one more plot for the same items.
function DataBrowserCore.made_from(workspace::Workspace, ::MakieView, placed)
    (; hash, objects) = code_revision(reduce(vcat, parts_of.(DataBrowserCore.code_functions(workspace, placed)); init=Any[]))
    return hash, objects, DataBrowserCore.choice_labels(DataBrowserCore.choices(workspace, placed)), DataBrowserCore.file_versions(workspace, placed)
end
parts_of(f) = Any[f]
parts_of(plot::ItemPlot) = Any[plot.setup, plot.draw]

# The plots that draw the items of a `MakieView`. No plot draws a selection without items, or items whose types are not known yet.
DataBrowserAPI.code(x::DataBrowserCore.PlacedView{MakieView}) = plots_of(RUN_IN[], DataBrowserCore.input_ids(RUN_IN[], x))
DataBrowserAPI.code(view::GraficoView) = plots_in(view.code)
# The label that `view` has for items of these kinds: the first one that is among `labels`.
label_for(view::MakieView, kinds, labels)::String = something(iterate(view.choice[kind] for kind in kinds if get(view.choice, kind, nothing) in labels), ("",))[1]
kinds_of(types)::Vector{String} = sort!(unique!(String[string(DataBrowserAPI.kind(T)) for T in types]))
kinds_of(workspace::Workspace, x) = kinds_of(types_of(workspace, DataBrowserCore.input_ids(workspace, x)))
DataBrowserCore.picked_label(workspace::Workspace, x::DataBrowserCore.PlacedView{MakieView}, labels) = label_for(x.view, kinds_of(workspace, x), labels)
DataBrowserCore.choice_with(workspace::Workspace, x::DataBrowserCore.PlacedView{MakieView}, label) =
    (kinds = kinds_of(workspace, x); isempty(kinds) ? nothing : merge(x.view.choice, Dict(kind => label for kind in kinds)))
# The types of the items, and so their plots, are known once the items are loaded. Without items there is nothing to draw.
function DataBrowserCore.with_code!(given::Vector{Any}, workspace::Workspace, x::DataBrowserCore.PlacedView{MakieView})
    isempty(given[1]) || (given[1] = DataBrowserCore.after_code(workspace, x, given[1]))
    return nothing
end
DataBrowserCore.type_code(::AbstractPlotView) = Method[]
# A plot of the project has no name of its own, so `databrowser.toml` can't hold it. Without code of its own, a view asks the project for its plots each time.
DataBrowserCore.stored_code(::ItemPlot) = nothing
DataBrowserCore.choice_label(plot::ItemPlot) = plot.label
DataBrowserCore.choice_label(::Graphic) = "plot"
DataBrowserCore.places_of(plot::ItemPlot) = [(; at=plot.made_at, text=repr(plot.label)); collect(methods(plot.setup)); collect(methods(plot.draw))]
DataBrowserCore.places_of(plot::Graphic) = [(; text=repr(plot))]

# The data in the rectangle that the user drew. While a window shows the plot, the window finds it in its own figure.
DataBrowserAPI.selected(items, view::AbstractPlotView, rectangle::Dict{String,Vector{Float64}}) = selected_in(DataBrowserAPI.output(items, view).figure, items, rectangle)
# The code of the view makes the figure, and the data in it belongs to the items of the input.
function DataBrowserCore.items_picked(workspace::Workspace, x::String, view::DataBrowserCore.PlacedView{MakieView}, value)
    figure = with(() -> DataBrowserCore.shown_output(workspace, view), DataBrowserCore.READ_VIEW => x).figure
    return selected_in(figure, drawn_input(workspace, view), DataBrowserCore.taken_state(DataBrowserCore.pick_type(view), value))
end
drawn_input(workspace::Workspace, view) = first(DataBrowserCore.given_arguments(DataBrowserAPI.output, workspace, view))
selected_in(::Nothing, items, rectangle) = String[]
function selected_in(figure::Makie.Figure, items, rectangle)
    axis = axis_at(figure, rectangle)
    return axis === nothing ? String[] : selected_data(axis, area(rectangle[place(axis)]), identity.(items))
end
# The axis of `figure` with an entry in `limits`, or `nothing`.
function axis_at(figure::Makie.Figure, limits)::Union{Nothing,Makie.Axis}
    at = findfirst(block -> block isa Makie.Axis && haskey(limits, place(block)), figure.content)
    return at === nothing ? nothing : figure.content[at]
end
area((x0, y0, x1, y1)) = Makie.Rect2d(x0, y0, x1 - x0, y1 - y0)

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

# Why no plot draws items of the types `types`.
function missing_plot(types)::String
    kinds = join(sort!(unique!(["`$(DataBrowserAPI.kind(T))`" for T in types])), ", ")
    return length(types) == 1 ? "The project has no plot for items of the kind $kinds" :
        "The project has no plot that draws all these items, of the kinds $kinds"
end

# Whether a plot made by `@plot` draws when its view has no items: it reads no items, or reads none yet, so that the user can start it in the plot editor.
draws_without_items(plot::Graphic) = !reads_items(plot) || !Grafico.takes_input(plot)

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
    drawn_items(workspace, view) -> NamedTuple

The ids of the items that `view` draws, by how far they are: `working` holds the computed ones, `failed` those that failed, and `waiting` the others. The
workspace gives the `readiness` of each item from the tables that it published last,
in memory: this computes no item, loads no data and runs no query, so it takes a few
nanoseconds for each item, and a view that waits for many items reads again at each revision
without cost. A plot made by `@plot` with data of its own draws none.
"""
function drawn_items(workspace::Workspace, view::DataBrowserCore.PlacedView)
    ids = draws_items(workspace, view.view) ? DataBrowserCore.input_ids(workspace, view) : String[]
    found = (; working=String[], failed=String[], waiting=String[])
    for x in ids
        at = readiness(workspace, x)
        push!(at == CURRENT ? found.working : at == FAILED ? found.failed : found.waiting, x)
    end
    return found
end
draws_items(::Workspace, ::MakieView) = true
# Code that fails gives no plot, and so draws none. `output` then throws the error.
draws_items(workspace::Workspace, view::GraficoView) = try
    reads_items(plot_of(workspace, picked_plot(view)))
catch error
    error isa InterruptException && rethrow()
    false
end

# The plots that fit the computed items among `ids`, from their types alone. The type of another item is not known yet, since a `process` method can change it.
plots_of(workspace::Workspace, ids) = common_plots(workspace.project, types_of(workspace, ids))
types_of(workspace::Workspace, ids) = unique(DataBrowserCore.valuetype(workspace, x) for x in ids if readiness(workspace, x) == CURRENT)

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
