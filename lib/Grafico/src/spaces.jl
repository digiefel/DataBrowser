# The roles of a layer that read values in another space than the data: `scaled(...)` reads a value
# inside its scale, or an element that the plot type makes, such as a bar of `Hist`, and
# `pixels(...)` reads a value as it is drawn. A layer passes through `prepared` before Grafico
# processes it.

# The plot type of the last `visual` of a layer, or `nothing`.
function plottype_of(layer::Layer)
    found = nothing
    for step in layer.steps
        step isa Visual && step.plottype !== Plot{plot} && (found = step.plottype)
    end
    return found
end

# The layer that Grafico processes for `layer`: the `text` role gives each row its value as text,
# the `weights` role gives each row its value as it is, for plot types that weigh rows, such as `Hist`,
# a role that reads the elements of the plot type draws those elements, and a role in `pixels`
# waits for the other roles to be drawn.
function prepared(layer::Layer)::Layer
    named = layer.named
    if haskey(named, :text) && !(named[:text] isa Pixels)
        named = copy(named)
        store!(named, :text, as_text(named[:text]))
    end
    if haskey(named, :weights)
        named = copy(named)
        store!(named, :weights, as_given(named[:weights], identity))
    end
    layer = Layer(layer.steps, layer.data, layer.positional, named, layer.inherited)
    any(v -> v isa Scaled, values(named)) && return elements_layer(layer)
    kept, computations = NamedArguments(), PixelRole[]
    for (key, value) in pairs(named)
        value isa Pixels ? push!(computations, PixelRole(key, pixel_source(value.channel)...)) : store!(kept, key, value)
    end
    isempty(computations) && return layer
    return Layer(Any[layer.steps; Visual(; _grafico_pixels = computations)], layer.data, layer.positional, kept, layer.inherited)
end
prepared(layer) = layer

# The text of a value: each row's value as a string, drawn as it is, without a scale.
as_text(value) = as_given(value, string)

# A value that reaches the plot type as `g` of each row's value, without a scale.
as_given(value::Pair, g) = last(value) isa Union{AbstractString,Symbol} ? as_given(first(value), g) :
    last(value) isa Pair ? first(value) => (x -> verbatim(g(first(last(value))(x)))) :
    first(value) => (x -> verbatim(g(last(value)(x))))
as_given(value, g) = value => (x -> verbatim(g(x)))

# The channel that a `pixels` role reads and the function of its drawn value.
pixel_source(source::Pair) = (first(source)::Symbol, last(source))
pixel_source(source::Symbol) = (source, identity)

# A role of a layer in `pixels`: the role, the channel it reads, and the function of the drawn value.
struct PixelRole
    role::Symbol
    channel::Symbol
    f::Any
end

# The drawn values of the `pixels` roles of an entry, from the values of the channels they read.
function with_pixels(entry::Entry)
    haskey(entry.named, :_grafico_pixels) || return entry
    named = copy(entry.named)
    computations = named[:_grafico_pixels]::Vector{PixelRole}
    delete!(named, :_grafico_pixels)
    for (; role, channel, f) in computations
        haskey(named, channel) || error(channel isa Symbol && is_axis_name(channel) ?
            "pixels(:$channel) reads a position. It takes a role that is drawn, such as :color or :markersize." :
            "pixels(:$channel) reads the role $channel, which the `mapping` of the layer does not give")
        drawn = drawn_values(channel, named[channel], named)
        named[role] = drawn isa AbstractVector ? map(f, drawn) : f(drawn)
    end
    return Entry(entry.plottype, entry.positional, named)
end

# The values of a channel as Makie draws them: a colour as `RGBAf`, through the colour map for a
# number.
function drawn_values(channel::Symbol, value, named)
    channel in (:color, :strokecolor) || return value
    if value isa AbstractVector{<:Real}
        colormap = Makie.to_colormap(get(named, :colormap, default_colormap()))
        low, high = get(named, :colorrange, extrema(value))
        return [Makie.interpolated_getindex(colormap, Float64(v), (low, high)) for v in value]
    end
    value isa AbstractVector && return [Makie.to_color(v) for v in value]
    return Makie.to_color(value)
end

# Whether `scaled` in a role of `layer`, such as `color = scaled(:y)`, takes the count or the bin of each bar.
draws_bars(layer::Layer) = (P = plottype_of(layer); P !== nothing && P <: Makie.Hist)

# The elements that a plot type makes from its rows, as a table, and the plot type that draws them:
# for `Hist`, its bars, with `x` the bin of each bar, `y` its count and `width` its width.
function elements(::Type{<:Makie.Hist}, values::AbstractVector, attributes::Dict{Symbol,Any})
    p = Makie.plot!(Makie.Scene(), Makie.Hist((values,), attributes))
    points = p.points[]
    ## Each bin ends where the next one starts, also after rounding.
    centers, widths = Float64.(first.(points)), Float64.(p.widths[])
    starts = centers .- widths ./ 2
    ends = [starts[2:end]; centers[end:end] .+ widths[end:end] ./ 2]
    bins = Bin.(centers, starts, ends)
    return (; x = bins, y = last.(points), width = p.widths[]), Makie.BarPlot
end
elements(P, _, _) = no_bars("this layer draws `$(Makie.plotsym(P))`")
no_bars(found) = error("`scaled(...)` as the value of a role, such as `color = scaled(:y)`, takes the count or the bin of each bar of a `Hist`, but $found. " *
    "Write the name of a column, or make bins with `binned(scaled(:y), 5)`.")

# Settings of a plot type that only shape its elements, such as the bins of `Hist`.
element_settings(::Type{<:Makie.Hist}) = (:bins, :normalization, :weights, :scale_to)
element_settings(_) = ()

# A layer whose named roles read the elements of its plot type, such as `color = scaled(:y)` with
# `visual(Hist)`: the elements of each group of rows, drawn by the plot type of the elements, with
# each such role reading a column of the elements: the axis of the values has the bins, and the other one
# the counts.
function elements_layer(layer::Layer)::Layer
    P = plottype_of(layer)
    P === nothing && no_bars("this layer has no `visual`")
    layer.data isa Columns || no_bars("this layer has no table")
    visuals = [step for step in layer.steps if step isa Visual]
    attributes = Dict{Symbol,Any}(k => v for v in visuals for (k, v) in pairs(v.attributes))
    ## The bars of `mapping(y = :height)` lie along x.
    lying = get(attributes, :direction, :y) === :x
    delete!(attributes, :direction)
    ## The attributes that shape the elements, such as the bins of `Hist`, and those that draw them.
    shapes = collect(Symbol, element_settings(P))::Vector{Symbol}
    shaping, drawing = Dict{Symbol,Any}(), Dict{Symbol,Any}()
    for (k, v) in attributes
        k in shapes ? (shaping[k] = v) : (drawing[k] = v)
    end
    columns = Tables.columntable(layer.data.columns)
    length(layer.positional) == 1 || no_bars("this layer maps $(length(layer.positional)) columns, and a `Hist` takes one")
    value = only(layer.positional)
    named = Pair{Symbol,Any}[Pair{Symbol,Any}(role, v) for (role, v) in pairs(layer.named)]
    roles = grouping([r => v for (r, v) in named if !(v isa Scaled)], columns)
    keyed = unique(Symbol[column(v) for (_, v) in roles])
    count = length(first(columns))
    row_keys = [Tuple(columns[k][row] for k in keyed) for row in 1:count]
    names = lying ? reverse(axes_of(layer)) : axes_of(layer)
    function element(role)
        index = findfirst(==(role), names)
        index === nothing && role !== :width && no_bars("`scaled(:$role)` is neither: the bars have only $(listed(sort!(collect(names))))")
        return index === nothing ? role : (:x, :y)[index]
    end
    parts = map(group_rows(row_keys)) do rows
        key = row_keys[first(rows)]
        values = category.(Ref(value), columns[column(value)][rows])
        table, drawn_by = elements(P, values, shaping)
        n = length(first(table))
        with_keys = merge(table, (; (k => fill(v, n) for (k, v) in zip(keyed, key))...))
        mapped = [role => (v isa Scaled ? element(v.channel) => title_of_element(element(v.channel), value) : v) for (role, v) in named
                  if v isa Scaled || column(v) in keyed]
        places = lying ? (:y => "count", :x => title(value)) : (:x => title(value), :y => "count")
        data(with_keys) * mapping(places...; mapped...) *
            visual(drawn_by; gap = 0, width = table.width, drawing...)
    end
    return length(parts) == 1 ? only(parts) : reduce(+, parts)
end

title_of_element(channel, value) = channel === :x ? title(value) : "count"
