using Makie: Makie, Axis, Axis3, PolarAxis, BarPlot, BoxPlot, CrossBar, Heatmap, HLines, RGBAf, Violin, VLines, automatic, to_value
import Accessors

"""
    Layers(layers::Vector{Layer})

Algebraic object encoding a list of `Layer` objects.
`Layers` objects can be added or multiplied, yielding a novel `Layers` object.
"""
struct Layers <: AbstractAlgebraic
    layers::Vector{Layer}
end

Base.convert(::Type{Layers}, l::Layer) = Layers([l])

Base.getindex(layers::Layers, i::Int) = layers.layers[i]
Base.length(layers::Layers) = length(layers.layers)
Base.eltype(::Type{Layers}) = Layer
Base.iterate(layers::Layers, args...) = iterate(layers.layers, args...)

function Base.:+(a::AbstractAlgebraic, a′::AbstractAlgebraic)
    layers::Layers, layers′::Layers = a, a′
    return Layers(vcat(layers.layers, layers′.layers))
end

function Base.:*(a::AbstractAlgebraic, a′::AbstractAlgebraic)
    layers::Layers, layers′::Layers = a, a′
    return Layers([layer * layer′ for layer in layers for layer′ in layers′])
end

"""
    zerolayer()

Returns a `Layers` with an empty layer list which can act as a zero
in the layer algebra.

```julia
layer * zerolayer() ~ zerolayer()
layer + zerolayer() ~ layer
```
"""
zerolayer() = Layers(Layer[])

"""
    ProcessedLayers(layers::Vector{ProcessedLayer})

Object encoding a list of `ProcessedLayer` objects.
`ProcessedLayers` objects are the output of the processing pipeline and can be
drawn without further processing.
"""
struct ProcessedLayers <: AbstractDrawable
    layers::Vector{ProcessedLayer}
end

function ProcessedLayers(a::AbstractAlgebraic, axis_transforms = OrderedDict{Symbol, Base.Callable}())
    layers::Layers = a
    processedlayers_array = map(layer -> process(layer, axis_transforms), layers)
    return ProcessedLayers(reduce(vcat, [processedlayer.layers for processedlayer in processedlayers_array]))
end

"""
    ProcessedLayers(layer::Layer)

Output of processing a `layer`. Each `ProcessedLayer` encodes
- plot type,
- grouping arguments,
- positional and named arguments for the plot,
- labeling information,
- visual attributes.
"""
ProcessedLayers(layer::Layer) = process(layer)

ProcessedLayers(p::ProcessedLayer) = ProcessedLayers([p])
ProcessedLayers(p::ProcessedLayers) = p

ProcessedLayers(p::ProcessedLayer, ::Any) = ProcessedLayers([p])
ProcessedLayers(p::ProcessedLayers, ::Any) = p

function compute_processedlayers_grid(processedlayers, categoricalscales)
    gridpositions = compute_grid_positions(categoricalscales)
    rows, cols = 0, 0
    for (i, j) in gridpositions
        rows, cols = max(rows, i), max(cols, j)
    end
    pls_grid = Matrix{Vector{ProcessedLayer}}(undef, rows, cols)
    for index in eachindex(pls_grid)
        pls_grid[index] = ProcessedLayer[]
    end
    for processedlayer in processedlayers
        append_processedlayers!(pls_grid, processedlayer, categoricalscales)
    end
    return pls_grid
end

function compute_entries_continuousscales(pls_grid, categoricalscales, scale_props)
    # Here processed layers in `pls_grid` are "sliced",
    # the categorical scales have been applied, but not
    # the continuous scales

    rescaled_pls_grid = similar(pls_grid)
    continuousscales_grid = similar(pls_grid, ScaleDict{ContinuousScale})
    for idx in eachindex(pls_grid)
        rescaled_pls_grid[idx] = ProcessedLayer[]
        continuousscales_grid[idx] = ScaleDict{ContinuousScale}()
    end

    for idx in eachindex(pls_grid), pl in pls_grid[idx]
        check_scale_channels(pl)
        # Apply continuous transformations
        positional = Any[contextfree_rescale(value) for value in pl.positional]
        named = NamedArguments()
        for (k, v) in pairs(pl.named)
            store!(named, k, contextfree_rescale(v))
        end
        mapped_channels = channel_mapping(pl)

        continuousscales = Grafico.continuousscales(pl, scale_props)

        for (key, scale) in pairs(continuousscales)
            channel = mapped_channels[key]
            dict = continuousscales_grid[idx]
            scale_id = get(pl.scale_mapping, key, nothing)
            found = ScaleKey(channel, scale_id)
            if !haskey(dict, found)
                dict[found] = scale
            else
                err = try
                    dict[found] = mergescales(dict[found], scale)::ContinuousScale
                    nothing
                catch err
                    if err isa ExtendExtremaError
                        err
                    else
                        rethrow(err)
                    end
                end
                if err !== nothing
                    error("Merging the extrema of two subscales of the continuous scale $(scale_setting_name(scale_id, channel)) failed. This usually happens if two layers are combined which use data of different types for the same scale.\nThe incompatible extrema of the two scales were $(err.e1) and $(err.e2).\nThe error was: $(err.msg)")
                end
            end
        end

        # Compute `ProcessedLayer` with rescaled columns
        push!(rescaled_pls_grid[idx], ProcessedLayer(pl; positional, named))
    end

    # Compute merged continuous scales, as it may be needed to use global extrema
    merged_continuousscales = ScaleDict{ContinuousScale}()
    for dict in continuousscales_grid, (key, scale) in dict
        merged_continuousscales[key] = haskey(merged_continuousscales, key) ? mergescales(merged_continuousscales[key], scale)::ContinuousScale : scale
    end

    entries_grid = similar(rescaled_pls_grid, Vector{Entry})
    for idx in eachindex(rescaled_pls_grid)
        entries_grid[idx] = Entry[to_entry(processedlayer, categoricalscales, merged_continuousscales) for processedlayer in rescaled_pls_grid[idx]]
    end

    return entries_grid, continuousscales_grid, merged_continuousscales
end

# The function of each axis that is not `identity`, for the analyses that fit on the axis, given `scale_of`,
# which gives the function of an axis by its name, and the names of the x and y axis.
function axis_transforms(scale_of, (x, y)::Tuple{Symbol, Symbol} = (:x, :y))
    transforms = OrderedDict{Symbol, Base.Callable}()
    for (name, channel) in ((x, :x), (y, :y), (:z, :z))
        forward = scale_of(name)
        forward === identity && continue
        Makie.inverse_transform(forward) === nothing && error("Scale function `$forward` of the axis `$name` has no inverse registered with `Makie.inverse_transform`, so analyses cannot back-transform their fit into data space. Use a scale with a known inverse (e.g. `log10`, `log2`, `log`, `sqrt`).")
        transforms[channel] = forward
    end
    return transforms
end
axis_transforms(scales::Scales) = axis_transforms(name -> get(get(scales.dict, name, (;)), :scale, identity))

positional_transform(transforms, ::Nothing) = nothing
positional_transform(transforms, channel::DataType) = haskey(transforms, channel) ? (channel => transforms[channel]) : nothing

# The positional-index => channel mapping a layer resolves to, via the same `channel_mapping` the final
# scale resolution uses. Computed with continuous scitypes of the given arity, which is what determines the
# position channels; empty if the plot type has no mapping for that arity. This is the single source for
# both picking a scale space and checking that the resolved layer still agrees with it.
function position_channels(plottype, attributes, arity::Int)
    scitypes = ScientificType[Continuous() for _ in 1:arity]
    am = channel_mapping(plottype, merge(mandatory_attributes(plottype), attributes), scitypes)
    out = OrderedDict{Int, Symbol}()
    for (k, v) in pairs(am)
        k isa Int && v isa Symbol && (out[k] = v)
    end
    return out
end

# Whether the layer has a position on z, so that its axis is an `Axis3`.
is3d(pl::ProcessedLayer) = any(==(:z), values(position_channels(pl.plottype, pl.attributes, length(pl.positional))))

output_channel(plottype, attributes, arity::Int, idx::Int) =
    get(position_channels(plottype, attributes, arity), idx, nothing)

position_transform(transforms, plottype, attributes, arity::Int, idx::Int) =
    isempty(transforms) ? nothing : positional_transform(transforms, output_channel(plottype, attributes, arity, idx))

tag_scale_channels(pl::ProcessedLayer, fit::Bool) =
    fit ? ProcessedLayer(pl; scale_assumed_channel = position_channels(pl.plottype, pl.attributes, length(pl.positional))) : pl
tag_scale_channels(pls::ProcessedLayers, fit::Bool) =
    fit ? ProcessedLayers(map(pl -> tag_scale_channels(pl, true), pls.layers)) : pls

# A downstream transformation (a `visual` switching plot type or orientation) can resolve a positional to a
# different channel than the analysis assumed when it chose its scale space. Compare the assumed mapping to
# the resolved one and error if a positional moved on or off a scaled channel, since the fit and the display
# would then disagree. Changes that keep the roles of the positions (color, marker, a plot type with the same position mapping)
# don't trip it.
function check_scale_channels(pl::ProcessedLayer)
    isempty(pl.scale_assumed_channel) && return
    resolved = position_channels(pl.plottype, pl.attributes, length(pl.positional))
    scaled = keys(pl.axis_transforms)
    for (idx, assumed) in pairs(pl.scale_assumed_channel)
        actual = get(resolved, idx, nothing)
        if actual !== assumed && (assumed in scaled || (actual !== nothing && actual in scaled))
            error(
                "A downstream transformation (e.g. a `visual` changing plot type or orientation) altered the channel mapping of an analysis layer that was fit in a transformed scale space: positional $idx was fit assuming the role `$assumed` but the layer resolves it to `$(something(actual, "none"))`, so the fit no longer matches the display. Set the plot type and orientation on the analysis itself instead of via a downstream `visual`."
            )
        end
    end
    return
end

# The role that the settings `Scales` gives under the name `s` belong to, or `nothing` if `s` names a scale
# of a sum of plots, such as `Symbol("color 2")`.
function channel_for_symbol(s::Symbol)
    role = get(_USER_SCALE_ROLES, s, s)
    return role in ROLES ? role : nothing
end


function compute_scale_properties(processedlayers::Vector{ProcessedLayer}, scales::Scales, header_labels = Dict{Symbol, Any}())

    # allow specifying named scales just by symbol, we can find out what channel that maps
    # to by checking the processed layers
    named_scales = OrderedDict{Union{Symbol, Int}, Symbol}()
    unnamed_channel = Set{Symbol}()

    for processedlayer in processedlayers
        mapped_channels = channel_mapping(processedlayer)

        function p!((key, value))
            # verbatim doesn't need a channel because verbatim values are always
            # passed through and never rescaled
            if value isa AbstractArray{<:AbstractArray{<:Verbatim}}
                return
            end
            return if haskey(processedlayer.scale_mapping, key)
                symbol = processedlayer.scale_mapping[key]
                existing_channel = get(named_scales, symbol, nothing)
                channel = mapped_channels[key]
                if existing_channel !== nothing && existing_channel !== channel
                    error("Found two different channels for scale key $key, $channel and $existing_channel")
                end
                if existing_channel === nothing
                    named_scales[symbol] = channel
                end
            else
                channel = hardcoded_or_mapped_channel(processedlayer, key, mapped_channels)
                push!(unnamed_channel, channel)
            end
        end
        for arguments in (pairs(processedlayer.positional), pairs(processedlayer.primary), pairs(processedlayer.named)), pair in arguments
            p!(pair)
        end
    end

    dict = Dict{ScaleKey, Any}()

    for (sym, value) in pairs(scales.dict)
        channel = channel_for_symbol(sym)
        if channel === nothing
            if !haskey(named_scales, sym)
                error("Got scale $(repr(sym)) in scale properties but this key is neither the default name of a scale nor does it reference a named scale. The named scales are $(keys(named_scales))")
            end
            channel = named_scales[sym]
            scale_id = sym
        else
            if channel ∉ unnamed_channel
                error("Got scale properties for $(repr(sym)) but no scale of this kind is mapped.")
            end
            scale_id = nothing
        end

        found = ScaleKey(channel, scale_id)
        haskey(dict, found) && error("Found more than one scale for channel $channel and scale id $scale_id")
        dict[found] = value
    end

    for (channel, lbl) in header_labels
        channel in unnamed_channel || continue
        found = ScaleKey(channel, nothing)
        if haskey(dict, found)
            props = dict[found]
            if !haskey(props, :label) && !haskey(props, :title)
                props_copy = copy(props)
                props_copy[:label] = lbl
                dict[found] = props_copy
            end
        else
            dict[found] = OrderedDict{Symbol, Any}(:label => lbl)
        end
    end

    return dict
end

hardcoded_mapping(_::Int) = nothing
function hardcoded_mapping(key::Symbol)
    return key === :wrap ? :wrap :
        key === :row ? :row :
        key === :col ? :col :
        key === :group ? :group :
        key === :dodge_x ? :dodge_x :
        key === :dodge_y ? :dodge_y :
        nothing
end

function hardcoded_or_mapped_channel(processedlayer, key::Union{Int, Symbol}, mapped_channels::ChannelMapping)
    hardcoded = hardcoded_mapping(key)
    hardcoded !== nothing && return hardcoded
    if !haskey(mapped_channels, key)
        sym = Makie.plotsym(processedlayer.plottype)
        throw(ArgumentError("ProcessedLayer with plot type `$sym` contains mapped attribute `$key` which is not part of the channel mapping for `$sym`. Run `show_channels($sym)` to check which channel mappings it supports.\n\nNote: If a plot attribute is not part of the channel mapping for a given plot type, Grafico does not know how to handle this attribute in its scale system, therefore that attribute cannot be used in `mapping`, only in `visual`. The exception is if you bypass the scale system using the `=> verbatim` helper. `verbatim` allows you to use array-valued attributes in `mapping` which are also sliced according to each layer's grouping structure (unlike `visual` which passes attributes to each group unmodified)."))
    end
    return mapped_channels[key]
end

# Resolve any *deferred* (linear-index) Wrap scale positions into proper `(row, col)`
# tuples using the given `aspect`. Replaces the Wrap entry in `categoricalscales` with
# fresh `CategoricalScale`s whose `plot` field holds tuples.
function _resolve_lazy_layout!(categoricalscales::ScaleDict{CategoricalScale}, aspect::Real)
    for (key, scale) in categoricalscales
        key.role === :wrap || continue
        plot = scale.plot
        !isempty(plot) && all(value -> value isa Integer, plot) || continue  # already resolved
        new_plot = resolve_lazy_wrap(map(identity, plot), length(plot), aspect)
        categoricalscales[key] = CategoricalScale(scale.data, new_plot, scale.label, scale.settings, scale.channel)
    end
    return
end

# Apply `facet_size` to populate `axis_dict[:width]` / `axis_dict[:height]`.
# User-supplied `width`/`height` already in `axis_dict` take precedence.
function _apply_facet_size!(axis_dict, facet_size::FacetSize, n_rows::Int, n_cols::Int)
    user_w = get(axis_dict, :width, nothing)
    user_h = get(axis_dict, :height, nothing)
    aspect = facet_size.aspect
    if user_w isa Number && user_h isa Number
        return  # both supplied, nothing to do
    elseif user_w isa Number
        axis_dict[:height] = round(Int, user_w / aspect)
    elseif user_h isa Number
        axis_dict[:width] = round(Int, user_h * aspect)
    else
        h = facet_size.height(n_rows, n_cols)
        axis_dict[:height] = h
        axis_dict[:width] = round(Int, h * aspect)
    end
    return
end

# The categorical scales of the processed layers, each fitted to the values of all layers that share it.
function fitted_categorical_scales(processedlayers::Vector{ProcessedLayer}, scale_props)::ScaleDict{CategoricalScale}
    categoricalscales = ScaleDict{CategoricalScale}()
    for processedlayer in processedlayers
        mapped_channels = channel_mapping(processedlayer)
        for (key, scale) in pairs(Grafico.categoricalscales(processedlayer, scale_props, mapped_channels))
            scale_id = get(processedlayer.scale_mapping, key, nothing)
            channel = hardcoded_or_mapped_channel(processedlayer, key, mapped_channels)
            found = ScaleKey(channel, scale_id)
            categoricalscales[found] = haskey(categoricalscales, found) ? mergescales(categoricalscales[found], scale::CategoricalScale) : scale::CategoricalScale
        end
    end
    ## The plot values of a scale come from the data values of all layers.
    for (key, scale) in categoricalscales
        categoricalscales[key] = fitscale(scale)
    end
    return categoricalscales
end

# Set the label, the ticks and the scale of each axis of the Makie axis `ae`, whose pair of axes is `run`, unless
# its attributes already have them. The ticks of a continuous axis are those of `merged`, the scales of all panels.
function label_axes!(ae::AxisSpecEntries, run::Tuple{Symbol,Symbol}, merged_continuousscales::ScaleDict{ContinuousScale})
    names = (run..., :z)
    for dim in 1:(isaxis2d(ae) ? 2 : 3)
        channel = (:x, :y, :z)[dim]
        key = ScaleKey(channel, axis_scale(names[dim]))
        merged = get(merged_continuousscales, key, nothing)
        ## The scale of the panel, or of all panels in one without data, whose axis still shows it.
        if haskey(ae.categoricalscales, key)
            scale = ae.categoricalscales[key]
            label = getlabel(scale)
            ## Makie cuts off the categories of an axis where nothing is drawn, so invisible scatters keep them.
            isempty(ae.entries) || categorical_limits_pseudo_entry!(ae, channel, scale)
            tick_values = ticks(scale)
        else
            own = get(ae.continuousscales, key, merged)
            own === nothing && continue
            ## The label is that of the scale of the panel, and the ticks those of the scale of all panels.
            label = getlabel(own)
            scale = merged::ContinuousScale
            ## Axis3 has no settings for the scale of its axes.
            isaxis2d(ae) && get!(ae.axis.attributes, Symbol(channel, "scale"), scale.settings[:scale])
            scale.extrema isa NTuple{2, TimeType} || get!(ae.axis.attributes, Symbol(channel, "tickformat"), scale.settings[:tickformat])
            tick_values = ticks(scale)
        end
        get!(ae.axis.attributes, Symbol(channel, :label), label)
        get!(ae.axis.attributes, Symbol(channel, :ticks), tick_values)
    end
end

# The Makie axes of the panels of the processed layers `d`: element `[i, j, k]` is the `k`-th Makie axis of the
# panel in row `i` and column `j`, which draws on the pair of axes `runs[k]` and has the attributes `axes[k]`.
function compute_axes_grid(d::ProcessedLayers, scales::Scales, axes::Vector{Dict{Symbol,Any}}, runs::Vector{Tuple{Symbol,Symbol}},
        facet::AbstractDict, header_labels::Dict{Symbol,Any})::Array{AxisSpecEntries,3}
    ## The attributes of each Makie axis of a panel. All of them have the same size.
    axis_dict = first(axes)
    ## The size of each panel, if `facet` gives one. Sizes given in the attributes of the axis come first.
    facet_size = get(facet, :size, nothing)

    processedlayers = ProcessedLayers(d, axis_transforms(scales)).layers
    ## A layer with a position on z, such as three columns for `Scatter` or `Surface`, draws in 3D.
    if any(is3d, processedlayers) && !haskey(axis_dict, :type)
        axis_dict[:type] = Axis3
        ## Settings of a flat axis, such as those of a theme's `Axis` or the side of the y axis, do not
        ## apply to a 3D axis, which takes its theme from `Axis3`.
        known = keys(Makie.default_attribute_values(Axis3, nothing))
        for key in collect(keys(axis_dict))
            key === :type || key in known || delete!(axis_dict, key)
        end
    end

    scale_props = compute_scale_properties(processedlayers, scales, header_labels)
    categoricalscales = fitted_categorical_scales(processedlayers, scale_props)

    ## The places of wrapped facets follow the shape of the panels: that of the width and height of the axis,
    ## or of `facet_size`, or else a square.
    user_w, user_h = get(axis_dict, :width, nothing), get(axis_dict, :height, nothing)
    layout_aspect = user_w isa Number && user_h isa Number ? Float64(user_w / user_h) :
        facet_size isa FacetSize ? Float64(facet_size.aspect) : 1.0
    _resolve_lazy_layout!(categoricalscales, layout_aspect)

    set_dodge_width_default!(categoricalscales, processedlayers)
    compute_plot_dependent_attributes!(processedlayers)

    ## The layers of each Makie axis of each panel.
    panels_grid = compute_processedlayers_grid(processedlayers, categoricalscales)
    pls_grid = Array{Vector{ProcessedLayer},3}(undef, size(panels_grid, 1), size(panels_grid, 2), length(runs))
    for c in CartesianIndices(pls_grid)
        pls_grid[c] = ProcessedLayer[p for p in panels_grid[c[1], c[2]] if p.axes == c[3]]
    end
    entries_grid, continuousscales_grid, merged_continuousscales =
        compute_entries_continuousscales(pls_grid, categoricalscales, scale_props)

    if facet_size !== nothing
        n_rows, n_cols = size(pls_grid)
        for attributes in axes
            _apply_facet_size!(attributes, facet_size, n_rows, n_cols)
        end
    end

    axes_grid = Array{AxisSpecEntries,3}(undef, size(pls_grid))
    for c in CartesianIndices(pls_grid)
        ## The x, y and z scales are those of each panel. The others are those of all panels, so that for
        ## example the colorbars of all panels agree.
        mixed_continuousscales = copy(merged_continuousscales)
        own = continuousscales_grid[c]
        for channel in (:x, :y, :z)
            any(key -> key.role === channel, keys(own)) || continue
            for key in collect(keys(mixed_continuousscales))
                key.role === channel && delete!(mixed_continuousscales, key)
            end
            for (key, scale) in own
                key.role === channel && (mixed_continuousscales[key] = scale)
            end
        end
        axis = AxisSpec((c[1], c[2]), axes[c[3]])
        axes_grid[c] = AxisSpecEntries(axis, entries_grid[c], categoricalscales, mixed_continuousscales, pls_grid[c])
    end
    for c in CartesianIndices(axes_grid)
        label_axes!(axes_grid[c], runs[c[3]], merged_continuousscales)
        axis_attributes!(axes_grid[c].axis.type, axes_grid[c].axis.attributes)
    end
    return axes_grid
end

# The axis settings above name the positions x, y and z. A polar axis calls x the angle, theta, and
# y the distance from the centre, r, and has no axis labels or scales.
axis_attributes!(::Type, attributes) = attributes
function axis_attributes!(type::Type{PolarAxis}, attributes)
    known = keys(Makie.default_attribute_values(type, nothing))
    renamed = [Symbol(replace(string(key), r"^x" => "theta", r"^y" => "r")) => value for (key, value) in pairs(attributes)]
    empty!(attributes)
    for (key, value) in renamed
        key in known && value !== automatic && (attributes[key] = value)
    end
    return attributes
end

function categorical_limits_pseudo_entry!(ae::AxisSpecEntries, channel, scale::CategoricalScale)
    lims = extrema(plotvalues(scale)) .+ (-0.5, 0.5)
    # currently we don't have a VLines or HLines for z but giving NaN to the other dimensions in
    # let's say Scatter causes the dimensions we care about to be ignored as well by Makie, which
    # was my first implementation attempt
    channel === :z && return
    positional = Any[collect(lims)]
    named = Dict{Symbol,Any}(:color => :transparent)
    return push!(ae.entries, Entry(channel === :x ? VLines : HLines, positional, named))
end

function to_entry(p::ProcessedLayer, categoricalscales::AbstractDict, continuousscales::AbstractDict)
    entry = with_pixels(to_entry(p.plottype, p, categoricalscales, continuousscales))
    # Grafico supplies mapped channels itself. Explicit palette indices still
    # need Makie's native cycle conversion, including Observable attributes.
    requests_cycle = any(values(entry.named)) do value
        value isa Makie.Observable ? Makie.Cycled <: eltype(value) : value isa Makie.Cycled
    end
    if !haskey(entry.named, :cycle) && !requests_cycle
        entry.named[:cycle] = nothing
    end
    haskey(entry.named, :marker) && (entry.named[:marker] = _marker(entry.named[:marker]))
    for key in (:group, :wrap, :row, :col, :dodge_x, :dodge_y, :legend)
        if haskey(entry.named, key)
            delete!(entry.named, key)
        end
    end
    return entry
end

# A marker can be a shape given as its corners, `(x, y)` pairs, as for a polygon. Makie draws it as a
# path, in which one unit spans `markersize` pixels around the point of the marker, so that shapes
# given in the same units line up. Makie would fit a polygon to the size of the marker instead.
_marker(marker) = marker
_marker(corners::AbstractVector{<:Tuple{Real,Real}}) =
    Makie.BezierPath([Makie.MoveTo(Point2f(first(corners))); [Makie.LineTo(Point2f(c)) for c in corners[2:end]]; Makie.ClosePath()])

function to_entry(P, p::ProcessedLayer, categoricalscales::AbstractDict, continuousscales::AbstractDict)
    mapped_channels = channel_mapping(p)
    scale_mapping = p.scale_mapping

    positional = Any[full_rescale(p.positional[i], i, mapped_channels, scale_mapping, categoricalscales, continuousscales)
        for i in eachindex(p.positional)]
    named = Dict{Symbol,Any}(key => full_rescale(value, key, mapped_channels, scale_mapping, categoricalscales, continuousscales) for (key, value) in pairs(p.named))
    primary = Dict{Symbol,Any}()
    for (key, values) in pairs(p.primary)
        primary[key] = if key in (:group, :wrap, :col, :row, :dodge_x, :dodge_y)
            values
        # seems that there can be vectors here for concatenated layers, but for unconcatenated these should
        # be scalars
        elseif values isa AbstractVector
            full_rescale(values, key, mapped_channels, scale_mapping, categoricalscales, continuousscales)
        else
            rescaled = full_rescale([values], key, mapped_channels, scale_mapping, categoricalscales, continuousscales)
            rescaled[]
        end
    end

    for dodge in (:dodge_x, :dodge_y)
        dodge_channel = dodge === :dodge_x ? :dodge_x : :dodge_y
        axis_channel = dodge === :dodge_x ? :x : :y
        if haskey(primary, dodge)
            for i in eachindex(positional)
                mapped_channels[i] == axis_channel || continue
                positional[i] = compute_dodge(positional[i], dodge, primary[dodge], scale_mapping, categoricalscales, dodge_channel)
            end
            named = Dict{Symbol,Any}(key => mapped_channels[key] == axis_channel ? compute_dodge(values, dodge, primary[dodge], scale_mapping, categoricalscales, dodge_channel) : values
                for (key, values) in pairs(named))
        end
    end

    return Entry(P, positional, merge(p.attributes, named, primary))
end

# Makie draws the dodged or stacked groups of a histogram as one plot, which takes a color for each bar, while
# `mapping` gives one for each row. The bars come group by group, in the order in which the groups appear.
function to_entry(P::Type{<:Makie.Hist}, p::ProcessedLayer, categoricalscales::AbstractDict, continuousscales::AbstractDict)
    entry = invoke(to_entry, Tuple{Any, ProcessedLayer, AbstractDict, AbstractDict}, P, p, categoricalscales, continuousscales)
    color = get(entry.named, :color, nothing)
    group_roles = [entry.named[role] for role in (:stack, :dodge) if get(entry.named, role, nothing) isa AbstractVector]
    color isa AbstractVector && !isempty(group_roles) || return entry
    rows_of = OrderedDict{Any, Vector{Int}}()
    for (row, group) in enumerate(zip(group_roles...))
        push!(get!(() -> Int[], rows_of, group), row)
    end
    all(rows -> allequal(view(color, rows)), values(rows_of)) ||
        error("The bars of a histogram with `dodge` or `stack` have one color for each group: map `color` to the same column.")
    bins = get(entry.named, :bins, Makie.default_theme(nothing, P)[:bins][])
    bars = length(Makie.pick_hist_edges(only(entry.positional), bins)) - 1
    entry.named[:color] = [color[first(rows)] for rows in values(rows_of) for _ in 1:bars]
    return entry
end

function get_scale(key, channel, scale_mapping, categoricalscales, continuousscales)
    scale_id = get(scale_mapping, key, nothing)
    ## Without a scale, the data were passed `verbatim`.
    return @something get(categoricalscales, ScaleKey(channel, scale_id), nothing) get(continuousscales, ScaleKey(channel, scale_id), nothing) Some(nothing)
end

function full_rescale(data, key, mapped_channels, scale_mapping, categoricalscales, continuousscales)
    is_verbatim(data) && return data
    hc_channel = hardcoded_mapping(key)
    channel = hc_channel === nothing ? get(mapped_channels, key, nothing) : hc_channel
    if channel === nothing
        error("Found no channel for key $(repr(key)), only verbatim data may use a key that is not part of a plot type's channel mapping and that is handled above.")
    end
    scale = get_scale(key, channel, scale_mapping, categoricalscales, continuousscales)
    scale === nothing && return data
    return full_rescale(data, channel, scale)
end

function default_colormap()
    return Makie.current_default_theme().colormap[]
end

# The numbers of a role that only tells groups apart, such as a year for `dodge`, are categories, while a number
# on an axis of categories is a place between them.
full_rescale(data, role::Symbol, scale::CategoricalScale) =
    rescale(data, scale; allow_continuous = !(role in (:dodge_x, :dodge_y, :stack, :side)))

function nonsingular_colorrange(scale::ContinuousScale)
    cr = @something(scale.settings[:colorrange], scale.extrema)
    return nonsingular_limits(cr)
end

# expand singular limits to (0, v) or (v, 0) if singular value v is nonzero
# or to (0, 1) if it is, which should be easier to read than choosing a middle
# value like it's done in Makie with axis limits
function nonsingular_limits(r)
    if r[1] == r[2]
        if r[1] == 0
            return (r[1], oneunit(r[1]))
        else
            if r[1] < 0
                return (r[1], false * r[1])
            else
                return (false * r[1], r[1])
            end
        end
    else
        return r
    end
end

# The values that Makie draws for `data` through the continuous scale of `role`: colours for `color`, sizes for
# `markersize` and `linewidth`. Positions and the other roles reach the plot type as they are.
function full_rescale(data, role::Symbol, scale::ContinuousScale)
    if role === :color
        props = scale.settings
        colormap = Makie.to_colormap(@something(props[:colormap], default_colormap()))
        colorrange = Makie.Vec2(nonsingular_colorrange(scale))
        lowclip = Makie.to_color(@something(props[:lowclip], first(colormap)))
        highclip = Makie.to_color(@something(props[:highclip], last(colormap)))
        nan_color = Makie.to_color(@something(props[:nan_color], RGBAf(0, 0, 0, 0)))
        return Makie.numbers_to_colors(Makie.convert_single_argument(collect(data)), colormap, props[:scale], colorrange,
            lowclip, highclip, nan_color, true)
    elseif role === :markersize
        return values_to_markersizes(data, scale.settings[:sizerange]::Tuple{Float64,Float64}, nonsingular_limits(scale.extrema))
    elseif role === :linewidth
        return values_to_linewidth(data, scale.settings[:sizerange]::Tuple{Float64,Float64}, nonsingular_limits(scale.extrema))
    end
    return data
end

function values_to_linewidth(data, sizerange, extrema)
    # we scale the width linearly with the values
    widthmin, widthmax = sizerange
    widthspan = widthmax - widthmin
    scalemin, scalemax = extrema
    scalewidth = scalemax - scalemin
    widths = similar(data, Float64)
    for i in eachindex(data, widths)
        widths[i] = widthmin + (data[i] - scalemin) / scalewidth * widthspan
    end
    return widths
end

function values_to_markersizes(data, sizerange, extrema)
    # we scale the area linearly with the values
    areamin, areamax = sizerange .^ 2
    areawidth = areamax - areamin
    scalemin, scalemax = extrema
    scalewidth = scalemax - scalemin
    ## The area of a marker grows with the value.
    sizes = similar(data, Float64)
    for i in eachindex(data, sizes)
        sizes[i] = sqrt(areamin + (data[i] - scalemin) / scalewidth * areawidth)
    end
    return sizes
end

function numerical_rescale(values, key, mapped_channels, scale_mapping, categoricalscales, continuousscales)
    if is_verbatim(values)
        error("Cannot do numerical rescale on verbatim data for $(repr(key))")
    end
    channel = mapped_channels[key]
    scale = get_scale(key, channel, scale_mapping, categoricalscales, continuousscales)

    if scale isa ContinuousScale
        return values, scale
    elseif scale === nothing
        error("Cannot do numerical rescale on verbatim data for $(repr(key))")
    end
    indices = Int.(indexin(values, datavalues(scale)))
    return indices, scale
end

function to_entry(P::Type{Heatmap}, p::ProcessedLayer, categoricalscales::AbstractDict, continuousscales::AbstractDict)
    mapped_channels = channel_mapping(p)
    scale_mapping = p.scale_mapping

    z_indices, scale = numerical_rescale(p.positional[3], 3, mapped_channels, scale_mapping, categoricalscales, continuousscales)

    if scale isa CategoricalScale
        colormap = map(identity, plotvalues(scale))
        color_attributes = Dict{Symbol,Any}(
            [
                :colormap => colormap,
                :colorrange => (1, length(colormap)),
                :nan_color => :transparent,
            ]
        )
    else
        color_attributes = Dict{Symbol,Any}(
            [
                :colormap => @something(scale.settings[:colormap], default_colormap()),
                :colorrange => nonsingular_colorrange(scale),
                :colorscale => @something(scale.settings[:scale], identity),
                :nan_color => @something(scale.settings[:nan_color], :transparent),
                :lowclip => @something(scale.settings[:lowclip], Makie.automatic),
                :highclip => @something(scale.settings[:highclip], Makie.automatic),
            ]
        )
    end

    positional = Any[
        full_rescale(p.positional[1], 1, mapped_channels, scale_mapping, categoricalscales, continuousscales),
        full_rescale(p.positional[2], 2, mapped_channels, scale_mapping, categoricalscales, continuousscales),
        z_indices,
    ]

    return Entry(P, positional, merge(p.named, p.primary, p.attributes, color_attributes))
end


scale_setting_name(scale_id, channel::Symbol) = something(scale_id, channel)

# If the user wrote the generic `dodge_x` / `dodge_y` on a plot that also has its own
# `:dodge` attribute mapping to the same role, `:dodge_x` or `:dodge_y`, rename the key
# to `:dodge` so the plot's native dodge mechanism (e.g. BarPlot's width narrowing) is
# used. Layers where the plot has no matching `:dodge` (e.g. Scatter), or whose `:dodge`
# maps to the other axis, keep the generic key and use the manual-offset fallback path.
function reroute_generic_dodge(p::ProcessedLayer)
    (haskey(p.primary, :dodge_x) || haskey(p.primary, :dodge_y)) || return p

    channel_map = channel_mapping(p)
    haskey(channel_map, :dodge) || return p
    native_dodge_channel = channel_map[:dodge]::Symbol
    native_dodge_channel in (:dodge_x, :dodge_y) || return p

    has_native_dodge = haskey(p.primary, :dodge) || haskey(p.named, :dodge)

    primary = copy(p.primary)
    scale_mapping = copy(p.scale_mapping)
    labels = copy(p.labels)

    for (key, channel) in ((:dodge_x, :dodge_x), (:dodge_y, :dodge_y))
        haskey(primary, key) || continue
        channel === native_dodge_channel || continue

        if has_native_dodge
            error("Layer with plot type `$(Makie.plotsym(p.plottype))` received both `$key` and `dodge` mappings, which both target the $channel channel. Use only one.")
        end

        store!(primary, :dodge, primary[key])
        delete!(primary, key)
        if haskey(scale_mapping, key)
            scale_mapping[:dodge] = scale_mapping[key]
            delete!(scale_mapping, key)
        end
        if haskey(labels, key)
            store!(labels, :dodge, labels[key])
            delete!(labels, key)
        end
    end

    return ProcessedLayer(p; primary, scale_mapping, labels)
end

function compute_dodge(data, key::Symbol, dodgevalues, scale_mapping, categoricalscales, dodge_channel)
    scale_id = get(scale_mapping, key, nothing)
    scale = categoricalscales[ScaleKey(dodge_channel, scale_id)]

    indices = rescale(dodgevalues isa AbstractArray ? dodgevalues : [dodgevalues], scale; allow_continuous = false)

    n = length(datavalues(scale))
    n == 1 && return data
    width = if scale.settings[:width] !== nothing
        scale.settings[:width]::Float64
    else
        error("Tried to compute dodging offsets but the `width` attribute of the dodging scale was `nothing`. This happens if only plots participate in the dodge that do not have an inherent width. For example, a scatter plot has no width but a barplot does. You can pass a width manually like `Scales($(scale_setting_name(scale_id, dodge_channel)) = (; width = 0.6))`.")
    end
    # scale to 0-1, center around 0, shrink to width (like centers of bins that added together result in width)
    offsets = ((indices .- 1) ./ (n - 1) .- 0.5) .* width * (n - 1) / n
    return data .+ offsets
end

function set_dodge_width_default!(categoricalscales, processedlayers)
    for dodgetype in (:dodge_x, :dodge_y)
        for (key, scale) in categoricalscales
            key.role === dodgetype || continue
            scale_id = key.name
            scale.settings[:width] === nothing || continue
            n_dodge = length(datavalues(scale))
            width::Union{Float64, Nothing} = nothing
            for p in processedlayers
                _width = determine_dodge_width(p, dodgetype, n_dodge)
                if width === nothing
                    width = _width
                elseif _width !== nothing
                    width == _width || error("Determined at least two different auto-widths for the `$(scale_setting_name(scale_id, dodgetype))` scale, $width and $_width. Grafico tried to determine dodge with because you specified that a width-less plot type such as Scatter or Errorbars should be dodged. Some plot types like Barplot may have an inherent width for dodging which can often be auto-determined, so Grafico looked for such widths in all other plot types in this plot. Because multiple such widths were detected, Grafico gives up and you have to specify the dodge width for your width-less plots manually, like `Scales($(scale_setting_name(scale_id, dodgetype)) = (; width = 0.5))`")
                end
            end
            if width !== nothing
                categoricalscales[key] = update_width(scale, width)
            end
        end
    end
    return
end

function update_width(scale::CategoricalScale, width)
    settings = copy(scale.settings)
    settings[:width] = Float64(width)
    return CategoricalScale(scale.data, scale.plot, scale.label, settings, scale.channel)
end

function determine_dodge_width(p::ProcessedLayer, dodgetype, n_dodge)::Union{Float64, Nothing}
    mapped_channels = channel_mapping(p)
    for key in keys(p.primary)
        channel = hardcoded_or_mapped_channel(p, key, mapped_channels)
        # check that processedlayer participates in this dodge
        channel == dodgetype || continue
        return determine_dodge_width(p.plottype, p, mapped_channels, dodgetype, n_dodge)
    end
    return nothing
end

determine_dodge_width(anyplot, p::ProcessedLayer, mapped_channels, dodgetype, n_dodge) = nothing

attribute_or_plot_default(plottype, attributes, key) = get(attributes, key) do
    _unobserve(Makie.default_theme(nothing, plottype)[key])
end

function determine_dodge_width(T::Type{<:Union{BarPlot, BoxPlot, CrossBar, Violin}}, p::ProcessedLayer, mapped_channels, dodgetype, n_dodge)
    width = attribute_or_plot_default(T, p.attributes, :width)
    gap = attribute_or_plot_default(T, p.attributes, :gap)
    dodge_gap = attribute_or_plot_default(T, p.attributes, :dodge_gap)
    dodge_width = Makie.scale_width(dodge_gap, n_dodge)
    if width === Makie.automatic
        corresponding_channel(role::Symbol) = role === :dodge_x ? :x : :y
        if length(p.positional) == 1 # Makie goes 1:n automatically if only one arg is given
            w = 1
        end
        for key in eachindex(p.positional)
            if mapped_channels[key] === corresponding_channel(dodgetype)
                w = resolution(p.positional[key])
            end
        end
    elseif width isa Real
        w = width
    end
    w_with_gap = w * (1 - gap)
    return n_dodge * w_with_gap * (dodge_width + dodge_gap)
end

function resolution(vec_of_vecs)::Float64
    iscategoricalcontainer(vec_of_vecs) && return 1.0
    s = unique(sort(reduce(vcat, vec_of_vecs)))
    return minimum((b - a for (a, b) in @views zip((s[begin:(end - 1)]), s[(begin + 1):end])))
end

compute_plot_dependent_attributes!(::Type, ::ProcessedLayer) = nothing

function compute_plot_dependent_attributes!(::Type{T}, pl::ProcessedLayer) where {T <: Union{BarPlot, BoxPlot, CrossBar, Violin}}
    haskey(pl.attributes, :width) && return
    isempty(pl.positional) && return

    xdata = pl.positional[1]
    iscategoricalcontainer(xdata) && return

    flat = _concat_data(vec(xdata))
    isempty(flat) && return
    pl.attributes[:width] = _data_width(flat)
    return
end

function _data_width(values)
    rescaled = unwrap_verbatim(contextfree_rescale(values))
    positions = unique!(sort(rescaled))
    length(positions) <= 1 && return one(eltype(positions))
    minimum(positions[i + 1] - positions[i] for i in 1:(length(positions) - 1))
end

function compute_plot_dependent_attributes!(processedlayers::AbstractVector{ProcessedLayer})
    for pl in processedlayers
        compute_plot_dependent_attributes!(pl.plottype, pl)
    end
    return
end
