# TODO: move this file to DataBrowserRecipes, the package of the registration dialect, beside
# `register_item!`. The plot window would then read `registered_plots` from there.
using DataBrowserAPI: AbstractProject

"""
One plot that [`register_plot!`](@ref) added: the item `kind` it applies to, its `label`, and its
`setup` and `draw` functions.
"""
struct RegisteredPlot
    kind::Symbol
    label::String
    setup::Function
    draw::Function
end

# The plots of each project, by kind and label. The dictionary holds the projects themselves: a
# project defined as a type is an immutable singleton, which a `WeakKeyDict` cannot hold. A project
# of DataBrowserRecipes is mutable and so keys by identity: two such projects keep separate plots.
const PROJECT_PLOTS = Dict{AbstractProject,Dict{Symbol,Dict{String,RegisteredPlot}}}()

"""
    register_plot!(project, kind; label, setup, draw)

Add a plot definition for items of `kind`, shown in the browser as `label`.

`setup(data, metadata)` creates the figure, and `draw(data, metadata, figure)` draws into it. As in
the callbacks of `register_collection!`, `data` and `metadata` are vectors with one entry for each
item to plot, in the order of the selection. `metadata[i]` is the metadata of the item as a
`Dict{Symbol,Any}`. `data` reads the data of an item only when code uses `data[i]`, or goes
through the vector, so a plot that only reads metadata loads no data.

This example draws one line per item, using the `x` and `y` columns of its data and the metadata
`device` of each item:

```julia
register_plot!(project, :series; label="X–Y",
    setup = (data, metadata) -> Figure(),
    draw = function (data, metadata, figure)
        axis = Axis(figure[1, 1])
        for (d, m) in zip(data, metadata)
            lines!(axis, d.x, d.y; label=m[:device])
        end
    end)
```

A plot that shows the label of an item calls the project's own label function, such as the `label`
callback given to `register_item!`, with the data and the metadata of the item.

Registering the same `kind` and `label` again replaces the existing plot definition. A window that
shows the plot draws it again when the code of `setup` or `draw` changes, or the code of the project
functions they call, for example when Revise updates a file.
"""
function register_plot!(
    project::AbstractProject,
    kind::Symbol;
    label::AbstractString,
    setup::Function,
    draw::Function,
)::AbstractProject
    by_kind = get!(Dict{Symbol,Dict{String,RegisteredPlot}}, PROJECT_PLOTS, project)
    by_label = get!(Dict{String,RegisteredPlot}, by_kind, kind)
    by_label[String(label)] = RegisteredPlot(kind, String(label), setup, draw)
    return project
end

"""
    registered_plots(project, kind) -> Vector{RegisteredPlot}

The plots that [`register_plot!`](@ref) added for items of `kind`, sorted by label. `figure` draws
one of them without the browser, after `using Grafico`:

```julia
plot = only(registered_plots(project, :series))
Grafico.figure(plot, workspace, ["a.csv", "b.csv"])
```
"""
function registered_plots(project::AbstractProject, kind::Symbol)::Vector{RegisteredPlot}
    by_kind = get(PROJECT_PLOTS, project, nothing)
    by_kind === nothing && return RegisteredPlot[]
    by_label = get(by_kind, kind, Dict{String,RegisteredPlot}())
    return sort!(collect(values(by_label)); by=plot -> plot.label)
end

"""
    figure(plot::RegisteredPlot, workspace, ids) -> Makie.Figure

The figure of a plot that [`register_plot!`](@ref) added, for the items `ids` of `workspace`: the
figure that `setup` creates, after `draw` drew into it. Both get the data and the metadata of the
items. As `workspace[ids]` does, `figure` waits for the items that are not computed yet,
and throws the error of an item that failed.
"""
function Grafico.figure(plot::RegisteredPlot, workspace::Workspace.Workspace, ids::AbstractVector{<:AbstractString})
    data = DataBrowserAPI.data.(workspace[ids])
    metadata = [DataBrowserAPI.metadata(workspace, x) for x in ids]
    figure = plot.setup(data, metadata)
    plot.draw(data, metadata, figure)
    return figure
end

"""
    figure(plot::Graphic, workspace, ids) -> Makie.Figure

The figure of a plot made by `@plot`, for the items `ids` of `workspace`, with the same waits and
errors as `workspace[ids]`. A plot with data of its own, such as `data(table)`, draws that
data in place of the items. A plot that reads nothing yet, such as `@plot mapping() begin end`,
still takes the items, so that an edit in the plot editor, such as a mapping of `:data.V`, draws
them in the same figure.
"""
Grafico.figure(plot::Graphic, workspace::Workspace.Workspace, ids::AbstractVector{<:AbstractString}) =
    reads_items(plot) ? with(() -> Grafico.figure(plot, workspace[ids]), DRAWN_IN => workspace) : Grafico.figure(plot)

# Whether a plot made by `@plot` draws the items of a view: when it reads their paths, such as
# `:data.V`, or has no data of its own.
reads_items(plot::Graphic) = Grafico.takes_input(plot) || !Grafico.has_data(plot)
