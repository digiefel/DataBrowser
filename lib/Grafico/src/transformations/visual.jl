using Makie: Makie, Plot, plot

# A visual: the plot type that draws a layer, its attributes, and the arguments of the plot type
# fixed in `visual`, by place (`arguments`) and by name (`fixed`).
struct Visual
    plottype::PlotType
    attributes::NamedArguments
    target
    arguments::Vector{Any}
    fixed::NamedArguments
end

Visual(plottype::PlotType, attributes::NamedArguments, target) = Visual(plottype, attributes, target, Any[], NamedArguments())
Visual(plottype::PlotType = Plot{plot}; kwargs...) = Visual(plottype, NamedArguments(kwargs), nothing)

# The visual `v` with some of its fields replaced.
Visual(v::Visual; plottype = v.plottype, attributes = v.attributes, target = v.target, arguments = v.arguments, fixed = v.fixed) =
    Visual(plottype, attributes, target, arguments, fixed)

function (v::Visual)(input::ProcessedLayer)
    # If a target is specified on a single ProcessedLayer, it should match
    if !isnothing(v.target) && !target_matches(v.target, input)::Bool
        error("subvisual target did not match. Target was $(repr(v.target)), but layer has plottype $(input.plottype) and label $(repr(input.label))")
    end
    if target_matches(v.target, input)::Bool
        plottype = Makie.plottype(v.plottype, input.plottype)
        attributes = merge(input.attributes, v.attributes)
        return ProcessedLayer(input; plottype, attributes)
    else
        return input
    end
end

target_matches(::Nothing, input) = true
target_matches(t::Symbol, input) = input.label === t
target_matches(t::Type, input) = input.plottype <: t

function (v::Visual)(inputs::ProcessedLayers)
    # Check if target matches at least one layer when a target is specified
    if !isnothing(v.target)
        matches = map(pl -> target_matches(v.target, pl)::Bool, inputs.layers)
        if !any(matches)
            available_labels = [pl.label for pl in inputs.layers]
            available_plottypes = [pl.plottype for pl in inputs.layers]
            error("subvisual target $(repr(v.target)) did not match any layer in ProcessedLayers. Available labels are $(join([repr(a) for a in available_labels], ", ", " and ")), available plottypes are $(join([string(p) for p in available_plottypes], ", ", " and "))")
        end
    end
    return ProcessedLayers(
        map(inputs.layers) do pl
            if target_matches(v.target, pl)::Bool
                plottype = Makie.plottype(v.plottype, pl.plottype)
                attributes = merge(pl.attributes, v.attributes)
                return ProcessedLayer(pl; plottype, attributes)
            else
                return pl
            end
        end
    )
end

"""
    visual(plottype, arguments...; attributes...)

Create a [`Layer`](@ref) that will cause a plot spec multiplied with it to be visualized with
plot type `plottype`, together with optional `attributes`. `visual(Lines, xs, ys; color = :red)`
draws what `lines(xs, ys; color = :red)` draws.

Every argument of a plot type has a name, such as `x` and `y` for `Scatter`, or `x`, `lower` and
`upper` for `Band`; [`show_channels`](@ref) lists them. An argument is either fixed here or mapped
from a column with [`mapping`](@ref), and giving it in both is an error. Here, `arguments` fix them
by place, in the order of their names, and an attribute with the name of an argument fixes that
argument: `mapping(y = :height) * visual(Text; x = 102, text = "mean")` writes "mean" at x = 102,
at the height of each row. A fixed argument goes through no scale.

The available plotting functions are documented
[here](https://docs.makie.org/stable/reference/plots/overview). Refer to
plotting functions using upper CamelCase for `visual`'s first argument (e.g.
`visual(Scatter), visual(BarPlot)`). See the documentation of each plotting
function to discover the available attributes. These attributes can be passed
as additional keyword arguments to `visual`, or as part of the [`mapping`](@ref)
you define.

The `visual` function can in principle be used for any plotting function that is defined using
the `@recipe` macro from Makie. Grafico just needs method definitions for
`channel_mapping`, which define what arguments of the plotting function map to which visual
channels. And for legend support, `legend_elements` must be overloaded for custom recipes as well,
as Makie's default legend mechanism relies on instantiated plot objects, while Grafico
must go by the type and attributes alone.

To suppress a layer's legend contribution, pass `legend = (; visible = false)` as an attribute.
This is an Grafico-specific option that is intercepted before reaching Makie.
Other entries in the `legend` named tuple are forwarded to Makie's `LegendOverride` mechanism
as before.

```julia
data(...) * mapping(..., color = :group) * (visual(Scatter) + visual(Makie.Text, legend = (; visible = false)))
```

Depending on its `channel_mapping`, a plot type and its attributes may change certain semantics of a given `data(...) * mapping(...)` spec.
For example, `visual(BarPlot)` will show mapping 1 on the x axis and 2 on the y axis, while `visual(BarPlot, direction = :x)`
shows mapping 1 on y and 2 on x.
"""
function visual(plottype::PlotType = Plot{plot}, arguments...; kwargs...)
    _semantic_visual(kwargs) && return _reactive_visual((; kw...) -> visual(plottype, arguments...; kw...), kwargs)
    names = argument_names(plottype)
    ## The fields of a mark hold their values in channels, which Makie does not know.
    split(keep) = NamedArguments(Symbol[k for k in keys(kwargs) if keep(k)], Any[channel_value(v) for (k, v) in pairs(kwargs) if keep(k)])
    fixed, attributes = split(in(names)), split(!in(names))
    return transformation(Visual(plottype, attributes, nothing, Any[channel_value(a) for a in arguments], fixed))
end

"""
    subvisual(target, args...; kwargs...)

Create a layer that works like `visual(args...; kwargs...)` but only applies to `ProcessedLayer`s that
match the `target` argument. This is intended for usage with transformation layers
which create multiple layers themselves.

The types of `target` that can be used are:
- `Symbol`: Can be used to pick processed layers by label if they have one. Transformations which create multiple processed layers should label them to facilitate this. For example, the `linear` transformation creates a `:prediction` and a `:ci` layer.
- `Type`: e.g. `BarPlot` or `Scatter`. Only layers with plot type `<:T` are selected.

Example:

```julia
data(...) * mapping(...) * linear() * subvisual(:prediction, ...) * subvisual(:ci, ...)
```
"""
subvisual(target, plot = Plot{plot}; kwargs...) = transformation(Visual(plot, NamedArguments(kwargs), target))


# For backward compatibility, still allow `visual(Any)`.
@deprecate visual(::Type{Any}; kwargs...) visual(; kwargs...)
