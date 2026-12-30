using DataBrowserAPI: AbstractProject

"""
    ItemPlot(label, setup, draw; made_at=nothing)

A plot that a project gives for a type of item, shown in the browser as `label`. It is a function: `plot(items)` gives the Makie figure of the items. So the code of a [`MakieView`](@ref) can be such a
plot, alone or after another function, as in `plot ∘ first_item`.

`setup(data, metadata)` creates the figure, and `draw(data, metadata, figure)` draws into it.
`data` and `metadata` are vectors with one entry for each item to plot, in the order of the
selection. `metadata[i]` is the metadata of the item as a `Dict{Symbol,Any}`. A plot that shows the label
of an item calls the project's own label function with the data and the metadata of the item.

A window that shows the plot draws it again when the code of `setup` or `draw` changes, or the code
of the project functions they call, for example when Revise updates a file.

The code view of a plot shows where the plot was made, `setup` and `draw`. A function that makes plots for a project, such as `register_plot!`, gives the line of its call as `made_at`, a `LineNumberNode`.
Without it, the plot was made by the method of [`item_plots`](@ref).
"""
struct ItemPlot <: Function
    label::String
    setup::Function
    draw::Function
    made_at::Union{Nothing,LineNumberNode}
end
ItemPlot(label::AbstractString, setup::Function, draw::Function; made_at=nothing) = ItemPlot(String(label), setup, draw, made_at)
# Two plots that draw the same are the same choice, wherever they were made, so that items of two types can share one.
Base.:(==)(a::ItemPlot, b::ItemPlot) = (a.label, a.setup, a.draw) == (b.label, b.setup, b.draw)
Base.hash(plot::ItemPlot, h::UInt) = hash((plot.label, plot.setup, plot.draw), h)

(plot::ItemPlot)(items) = Makie.Figure(plot, items)
Base.show(io::IO, plot::ItemPlot) = print(io, "ItemPlot(", repr(plot.label), ")")
Base.show(io::IO, ::MIME"text/plain", plot::ItemPlot) = show(io, plot)

"""
    item_plots(project, T::Type) -> Vector{ItemPlot}

The plots that draw items of the type `T` in `project`. A project defines a method for each of its
item types that has plots, and a [`MakieView`](@ref) offers the plots that every type of its items has, by
label. The default has none. This example draws one line for each item, with the columns `x` and
`y` of its data and the metadata `device`:

```julia
DataBrowserPlots.item_plots(::MyProject, ::Type{<:Series}) = [ItemPlot("X–Y",
    (data, metadata) -> Figure(),
    function (data, metadata, figure)
        axis = Axis(figure[1, 1])
        for (d, m) in zip(data, metadata)
            lines!(axis, d.x, d.y; label=m[:device])
        end
    end)]
```

`register_plot!` of DataBrowserRecipes defines such a method for the items of a registration.
"""
item_plots(::AbstractProject, ::Type)::Vector{ItemPlot} = ItemPlot[]

"""
    Figure(plot::ItemPlot, items)
    Figure(plot::Graphic, workspace, ids)

The Makie figure of `plot` for `items`, or for the items `ids` of `workspace`. For a plot that
[`item_plots`](@ref) gives, the figure that `setup` creates, after `draw` drew into it. Both get the data and the metadata of the
items. With the ids, as `workspace.items[ids]` does, `Figure` waits for the items that are not computed yet,
and throws the error of an item that failed.
"""
function Makie.Figure(plot::ItemPlot, items::AbstractVector)
    data, metadata = DataBrowserAPI.data.(items), DataBrowserAPI.metadata.(items)
    made = plot.setup(data, metadata)
    plot.draw(data, metadata, made)
    return made
end

# The figure of a plot made by `@plot`, which `Figure(plot)` of Grafico makes, with the same waits and errors
# as `workspace.items[ids]`. A plot with data of its own, such as `data(table)`, draws that data in place
# of the items. A plot that reads nothing yet, such as `@plot mapping() begin visual(Lines) end`,
# still takes the items, so that an edit in the plot editor, such as a mapping of `:data.V`, draws
# them in the same figure.
Makie.Figure(plot::Graphic, workspace::Workspace, ids::AbstractVector{<:AbstractString}) =
    reads_items(plot) ? with(() -> Makie.Figure(plot, workspace.items[ids]), RUN_IN => workspace) : Makie.Figure(plot)

# Whether a plot made by `@plot` draws the items of a view: when it reads their paths, such as
# `:data.V`, or holds no values yet, as while the user builds it in the plot editor and its layers
# have no mapping. A plot of values of its own, such as `mapping(1:10, rand(10))`, reads no item.
reads_items(plot::Graphic) = Grafico.takes_input(plot) || !holds_values(plot)

# Whether a plot, its header or one of its lines has data or maps values. A line of a sum, such as
# `a + b`, and a cell of a grid, such as `Graphic([a b])`, hold a plot of their own.
holds_values(plot::Graphic) = any(holds_values,
    (plot.header, (line.layers for line in plot.lines)..., last.(plot.steps)..., last.(plot.cells)...))
holds_values(line::Grafico.InputLine) = holds_values(line.layer)
holds_values(layers::Grafico.Layers) = any(holds_values, layers.layers)
holds_values(layer::Grafico.Layer) = layer.data !== nothing || !isempty(layer.positional) || !isempty(layer.named)
holds_values(_) = false
