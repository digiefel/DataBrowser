using Dictionaries: Dictionary, dictionary, set!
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

function ProcessedLayers(a::AbstractAlgebraic, axis_transforms = Dictionary{Type{<:VisualChannel}, Base.Callable}())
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
    indices = CartesianIndices((maximum(first, gridpositions), maximum(last, gridpositions)))
    pls_grid = map(_ -> ProcessedLayer[], indices)
    for processedlayer in processedlayers
        append_processedlayers!(pls_grid, processedlayer, categoricalscales)
    end
    return pls_grid
end

function compute_entries_continuousscales(pls_grid, categoricalscales, scale_props)
    # Here processed layers in `pls_grid` are "sliced",
    # the categorical scales have been applied, but not
    # the continuous scales

    rescaled_pls_grid = map(_ -> ProcessedLayer[], pls_grid)
    continuousscales_grid = map(_ -> MultiChannelScaleDict{ContinuousScale}(), pls_grid)

    for idx in eachindex(pls_grid), pl in pls_grid[idx]
        check_scale_channels(pl)
        # Apply continuous transformations
        positional = map(contextfree_rescale, pl.positional)
        named = map(contextfree_rescale, pl.named)
        mapped_channels = channel_mapping(pl)

        continuousscales = Grafico.continuousscales(pl, scale_props)

        for (key, scale) in pairs(continuousscales)
            channel = mapped_channels[key]
            scaledict = continuousscales_grid[idx]
            if !haskey(scaledict, channel)
                insert!(scaledict, channel, eltype(scaledict)())
            end
            dict = scaledict[channel]
            scale_id = get(pl.scale_mapping, key, nothing)
            if !haskey(dict, scale_id)
                insert!(dict, scale_id, scale)
            else
                err = try
                    dict[scale_id] = mergescales(dict[scale_id], scale)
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

    # there are some scales that must match in unit or the plot will be incorrect,
    # in all of these pairings there is one scale that is the "lead" and one which is the "follow"
    # scale. For example, XChannel is lead and DeltaXChannel is follow. If those two appear together in a facet,
    # we force DeltaXChannel to take the unit of XChannel.
    for i in eachindex(continuousscales_grid)
        scales = continuousscales_grid[i]
        for (channel_lead, channel_follow) in [(XChannel, DeltaXChannel), (YChannel, DeltaYChannel), (ZChannel, DeltaZChannel), (YChannel, ABInterceptChannel)]
            lead = extract_single(channel_lead, scales)
            follow = extract_single(channel_follow, scales)
            if lead !== nothing && follow !== nothing
                local err
                follow_aligned = try
                    align_scale_unit(lead, follow)
                catch e
                    if e isa DimensionMismatch
                        err = e
                        nothing
                    else
                        rethrow(e)
                    end
                end
                if follow_aligned === nothing
                    error("While aligning the units of continuous scales, found units with incompatible dimensions for $(nameof(channel_lead)) and $(nameof(channel_follow)) scales. $(nameof(channel_lead)) had unit \"$(err.x1)\" and $(nameof(channel_follow)) had unit \"$(err.x2)\". Such an alignment error could happen if, for example, an errorbar layer had incompatible units for the errorbar position (YChannel) and error size (DeltaYChannel).")
                end
                dict = scales[channel_follow]
                key = only(keys(dict))
                dict[key] = follow_aligned
            end
        end

        # an ABLines slope is a ratio of the y and x channels, so its unit must equal
        # unit(YChannel) / unit(XChannel). align it to that derived unit when all three scales exist.
        yscale = extract_single(YChannel, scales)
        xscale = extract_single(XChannel, scales)
        slopescale = extract_single(ABSlopeChannel, scales)
        if yscale !== nothing && xscale !== nothing && slopescale !== nothing
            local err
            slope_aligned = try
                align_ratio_unit(yscale, xscale, slopescale)
            catch e
                if e isa DimensionMismatch
                    err = e
                    nothing
                else
                    rethrow(e)
                end
            end
            if slope_aligned === nothing
                error("While aligning the units of continuous scales, found an ABLines slope whose unit is not dimensionally compatible with unit(YChannel) / unit(XChannel). The expected slope unit was \"$(err.x1)\" but the slope had unit \"$(err.x2)\".")
            end
            dict = scales[ABSlopeChannel]
            key = only(keys(dict))
            dict[key] = slope_aligned
        end
    end


    # Compute merged continuous scales, as it may be needed to use global extrema
    merged_continuousscales = MultiChannelScaleDict{ContinuousScale}()
    for multichannelscaledict in continuousscales_grid
        for (channel, scaledict) in pairs(multichannelscaledict)
            existing = if !haskey(merged_continuousscales, channel)
                d = Dictionary{Union{Nothing, Symbol}, ContinuousScale}()
                insert!(merged_continuousscales, channel, d)
                d
            else
                merged_continuousscales[channel]
            end
            for (scale_id, scale) in pairs(scaledict)
                if !haskey(existing, scale_id)
                    insert!(existing, scale_id, scale)
                else
                    existing[scale_id] = mergescales(existing[scale_id], scale)
                end
            end
        end
    end

    entries_grid = map(rescaled_pls_grid, CartesianIndices(rescaled_pls_grid)) do processedlayers, idx
        map(processedlayers) do processedlayer
            to_entry(processedlayer, categoricalscales, merged_continuousscales)
        end
    end

    return entries_grid, continuousscales_grid, merged_continuousscales
end

function axis_transforms_from_scales(scales::Scales)
    transforms = Dictionary{Type{<:VisualChannel}, Base.Callable}()
    for (sym, channel) in ((:X, XChannel), (:Y, YChannel), (:Z, ZChannel))
        haskey(scales.dict, sym) || continue
        sub = scales.dict[sym]
        haskey(sub, :scale) || continue
        forward = sub[:scale]
        forward === identity && continue
        Makie.inverse_transform(forward) === nothing && error("Scale function `$forward` set for channel `$sym` has no inverse registered with `Makie.inverse_transform`, so analyses cannot back-transform their fit into data space. Use a scale with a known inverse (e.g. `log10`, `log2`, `log`, `sqrt`).")
        insert!(transforms, channel, forward)
    end
    return transforms
end

positional_transform(transforms, ::Nothing) = nothing
positional_transform(transforms, channel::DataType) = haskey(transforms, channel) ? (channel => transforms[channel]) : nothing

# The positional-index => channel mapping a layer resolves to, via the same `channel_mapping` the final
# scale resolution uses. Computed with continuous scitypes of the given arity, which is what determines the
# position channels; empty if the plot type has no mapping for that arity. This is the single source for
# both picking a scale space and checking that the resolved layer still agrees with it.
function position_channels(plottype, attributes, arity::Int)
    scitypes = ScientificType[Continuous() for _ in 1:arity]
    am = channel_mapping(plottype, merge(mandatory_attributes(plottype), attributes), scitypes)
    out = Dictionary{Int, Type{<:VisualChannel}}()
    for (k, v) in pairs(am)
        k isa Int && v isa Type{<:VisualChannel} && insert!(out, k, v)
    end
    return out
end

# Whether the layer has a position on z, so that its axis is an `Axis3`.
is3d(pl::ProcessedLayer) = any(==(ZChannel), position_channels(pl.plottype, pl.attributes, length(pl.positional)))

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
# would then disagree. VisualChannel-preserving changes (color, marker, a plot type with the same position mapping)
# don't trip it.
function check_scale_channels(pl::ProcessedLayer)
    isempty(pl.scale_assumed_channel) && return
    resolved = position_channels(pl.plottype, pl.attributes, length(pl.positional))
    scaled = keys(pl.axis_transforms)
    for (idx, assumed) in pairs(pl.scale_assumed_channel)
        actual = get(resolved, idx, nothing)
        if actual !== assumed && (assumed in scaled || (actual !== nothing && actual in scaled))
            error(
                "A downstream transformation (e.g. a `visual` changing plot type or orientation) altered the channel mapping of an analysis layer that was fit in a transformed scale space: positional $idx was fit assuming channel `$(nameof(assumed))` but the layer resolves it to `$(actual === nothing ? "none" : nameof(actual))`, so the fit no longer matches the display. Set the plot type and orientation on the analysis itself instead of via a downstream `visual`."
            )
        end
    end
    return
end

function channel_for_symbol(s::Symbol)
    canonical = get(_USER_SCALE_ROLES, s, s)
    channelsym = Symbol(canonical, "Channel")
    t = isdefined(Grafico, channelsym) ? getproperty(Grafico, channelsym) : nothing
    if !(t isa Type{<:VisualChannel})
        return nothing
    else
        t
    end
end


function compute_scale_properties(processedlayers::Vector{ProcessedLayer}, scales::Scales, header_labels = Dict{Type{<:VisualChannel}, Any}())

    # allow specifying named scales just by symbol, we can find out what channel that maps
    # to by checking the processed layers
    named_scales = Dictionary{Union{Symbol, Int}, Type{<:VisualChannel}}()
    unnamed_channel = Set{Type{<:VisualChannel}}()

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
                    insert!(named_scales, symbol, channel)
                end
            else
                channel = hardcoded_or_mapped_channel(processedlayer, key, mapped_channels)
                push!(unnamed_channel, channel)
            end
        end
        foreach(p!, pairs(processedlayer.positional))
        foreach(p!, pairs(processedlayer.primary))
        foreach(p!, pairs(processedlayer.named))
    end

    dict = MultiChannelScaleDict{Any}()

    fn(value::Pair{<:Type, <:Any}) = nothing, value[1], value[2]
    fn(value::Pair{<:Tuple{<:Type, Symbol}, <:Any}) = value[1][2], value[1][1], value[2]
    fn(value::Pair{Symbol, <:Any}) = value[1], named_scales[value[1]], value[2]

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

        if !haskey(dict, channel)
            insert!(dict, channel, Dictionary{Union{Nothing, Symbol}, Any}())
        end
        subdict = dict[channel]
        if haskey(subdict, scale_id)
            error("Found more than one scale for channel $channel and scale id $scale_id")
        end
        insert!(subdict, scale_id, value)
    end

    for (channel, lbl) in header_labels
        channel in unnamed_channel || continue
        subdict = haskey(dict, channel) ? dict[channel] : (insert!(dict, channel, Dictionary{Union{Nothing, Symbol}, Any}()); dict[channel])
        if haskey(subdict, nothing)
            props = subdict[nothing]
            if !haskey(props, :label) && !haskey(props, :title)
                props_copy = copy(props)
                insert!(props_copy, :label, lbl)
                subdict[nothing] = props_copy
            end
        else
            insert!(subdict, nothing, Dictionary{Symbol, Any}([:label], Any[lbl]))
        end
    end

    # layout = Dictionary((layout=wrap,))
    # theme_palettes = map(to_value, Dictionary(Makie.current_default_theme()[:palette]))
    # user_palettes = Dictionary(palettes)
    # return foldl(merge!, (layout, theme_palettes, user_palettes), init=NamedArguments())

    return dict
end

function compute_axes_grid(
        fig, d::AbstractDrawable, scales::Scales = _internal_scales();
        axis = NamedTuple(), facet = NamedTuple()
    )

    axes_grid = compute_axes_grid(d, scales; axis, facet)
    sz = size(axes_grid)
    if sz != (1, 1) && fig isa Axis
        msg = "You can only pass an `Axis` to `draw!` if the calculated layout only contains one element. Elements: $(sz)"
        throw(ArgumentError(msg))
    end

    return map(ae -> AxisEntries(ae, fig), axes_grid)
end

hardcoded_mapping(_::Int) = nothing
function hardcoded_mapping(key::Symbol)
    return key === :wrap ? WrapChannel :
        key === :row ? RowChannel :
        key === :col ? ColChannel :
        key === :group ? GroupChannel :
        key === :dodge_x ? DodgeXChannel :
        key === :dodge_y ? DodgeYChannel :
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
function _resolve_lazy_layout!(categoricalscales::MultiChannelScaleDict{CategoricalScale}, aspect::Real)
    haskey(categoricalscales, WrapChannel) || return
    scaledict = categoricalscales[WrapChannel]
    for (key, scale) in pairs(scaledict)
        plot = scale.plot
        eltype(plot) <: Integer || continue  # already resolved
        new_plot = resolve_lazy_wrap(plot, length(plot), aspect)
        scaledict[key] = CategoricalScale(scale.data, new_plot, scale.label, scale.props, scale.channel)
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
        insert!(axis_dict, :height, round(Int, user_w / aspect))
    elseif user_h isa Number
        insert!(axis_dict, :width, round(Int, user_h * aspect))
    else
        h = facet_size.height(n_rows, n_cols)
        insert!(axis_dict, :height, h)
        insert!(axis_dict, :width, round(Int, h * aspect))
    end
    return
end

function compute_axes_grid(d::AbstractDrawable, scales::Scales = _internal_scales(); axis = NamedTuple(), facet = NamedTuple(), header_labels = Dict{Type{<:VisualChannel}, Any}())

    # Extract optional `facet_size::FacetSize`. User-supplied `width`/`height` in `axis` take precedence.
    axis_dict::NamedArguments = axis isa NamedArguments ? copy(axis) : dictionary(pairs(axis))
    facet_size = get(facet, :size, nothing)

    processedlayers = ProcessedLayers(d, axis_transforms_from_scales(scales)).layers
    ## A layer with a position on z, such as three columns for `Scatter` or `Surface`, draws in 3D.
    if any(is3d, processedlayers) && !haskey(axis_dict, :type)
        insert!(axis_dict, :type, Axis3)
        ## Settings of a flat axis, such as those of a theme's `Axis` or the side of the y axis, do not
        ## apply to a 3D axis, which takes its theme from `Axis3`.
        known = keys(Makie.default_attribute_values(Axis3, nothing))
        for key in collect(keys(axis_dict))
            key === :type || key in known || delete!(axis_dict, key)
        end
    end

    scale_props = compute_scale_properties(processedlayers, scales, header_labels)

    categoricalscales = MultiChannelScaleDict{CategoricalScale}()

    for processedlayer in processedlayers
        mapped_channels = channel_mapping(processedlayer)
        catscales = Grafico.categoricalscales(processedlayer, scale_props, mapped_channels)

        for (key, scale) in pairs(catscales)
            scale_id = get(processedlayer.scale_mapping, key, nothing)
            channel = hardcoded_or_mapped_channel(processedlayer, key, mapped_channels)
            if !haskey(categoricalscales, channel)
                insert!(categoricalscales, channel, eltype(categoricalscales)())
            end
            scaledict = categoricalscales[channel]
            if !haskey(scaledict, scale_id)
                insert!(scaledict, scale_id, scale)
            else
                scaledict[scale_id] = mergescales(scaledict[scale_id], scale)
            end
        end
    end
    # fit categorical scales (compute plot values using all data values)
    for scaledict in values(categoricalscales)
        map!(fitscale, scaledict, scaledict)
    end

    # Resolve any deferred (linear-index) Wrap positions to (row, col) using the effective aspect:
    #   1. User-supplied `width` and `height` in `axis` (both required)
    #   2. `FacetSize.aspect` if `facet_size` is a `FacetSize`
    #   3. `1.0` (matches the prior squareish wrap)
    layout_aspect = let
        user_w = get(axis_dict, :width, nothing)
        user_h = get(axis_dict, :height, nothing)
        if user_w isa Number && user_h isa Number
            user_w / user_h
        elseif facet_size isa FacetSize
            facet_size.aspect
        else
            1.0
        end
    end
    _resolve_lazy_layout!(categoricalscales, layout_aspect)

    set_dodge_width_default!(categoricalscales, processedlayers)
    compute_plot_dependent_attributes!(processedlayers)

    pls_grid = compute_processedlayers_grid(processedlayers, categoricalscales)
    entries_grid, continuousscales_grid, merged_continuousscales =
        compute_entries_continuousscales(pls_grid, categoricalscales, scale_props)

    # Apply `facet_size` now that we know the grid dimensions
    if facet_size !== nothing
        n_rows, n_cols = size(pls_grid)
        _apply_facet_size!(axis_dict, facet_size, n_rows, n_cols)
    end
    final_axis = axis_dict

    indices = CartesianIndices(pls_grid)
    axes_grid = map(indices) do c

        # for the subsequent logic, the x,y,z scales are kept per-facet, while
        # for all other scales the merged versions are picked (for example to keep
        # colorbars synchronized in pagination)
        mixed_continuousscales = copy(merged_continuousscales)
        for channel in (XChannel, YChannel, ZChannel)
            if haskey(continuousscales_grid[c], channel)
                mixed_continuousscales[channel] = continuousscales_grid[c][channel]
            end
        end

        return AxisSpecEntries(
            AxisSpec(c, final_axis),
            entries_grid[c],
            categoricalscales,
            mixed_continuousscales,
            pls_grid[c],
        )
    end

    # Axis labels and ticks
    for ae in axes_grid
        ndims = isaxis2d(ae) ? 2 : 3
        channels = [XChannel, YChannel, ZChannel]
        hide_empty_axis = false
        for (channel, var) in zip(channels[1:ndims], (:x, :y, :z)[1:ndims])
            # Determine which scales of type XChannel, YChannel, ZChannel have actually been
            # used by the processed layers in the current AxisSpecEntries.
            # We can allow the usage of multiple of these scales in a facetted figure
            # as long as each facet only uses one kind. That makes it possible to
            # create facet plots in which adjacent facets don't share X and Y scales at all,
            # like completely disjoint categories or categorical next to continuous data.
            used_scale_ids = get_used_scale_ids(ae, channel)

            if isempty(used_scale_ids)
                # Empty facets still need ticks from merged scales so that linked
                # datetime axes don't fall back to raw float labels (#471).
                cont_scales = values(get(merged_continuousscales, channel, Dictionary()))
                cat_scales = values(get(categoricalscales, channel, Dictionary()))
                all_scales = merge(cont_scales, cat_scales)

                if length(all_scales) == 1
                    only_scale = only(all_scales)
                    _ticks = ticks(only_scale)
                    if _ticks !== automatic
                        get!(ae.axis.attributes, Symbol(var, "ticks"), _ticks)
                        if only_scale isa ContinuousScale && !(only_scale.extrema isa NTuple{2, TimeType})
                            get!(ae.axis.attributes, Symbol(var, "tickformat"), only_scale.props.channelprops.tickformat)
                        end
                    end
                elseif length(all_scales) > 1
                    # Multiple candidate scales exist but we can't determine which
                    # one's ticks to display. Mark the axis for hiding so the empty
                    # facet appears as a blank cell. This is especially important when
                    # the empty axis sits at the bottom row (for x) or the leftmost
                    # column (for y), where its ticks would remain visible after
                    # hideinnerdecorations! and could be misleading for neighboring axes.
                    hide_empty_axis = true
                end
                continue
            end
            if length(used_scale_ids) > 1
                error("Found more than two scales of type $channel used in one AxesSpecGrid, this is currently not supported. Scales were: $used_scale_ids")
            end
            used_scale_id = only(used_scale_ids)
            if haskey(ae.categoricalscales, channel) && haskey(ae.categoricalscales[channel], used_scale_id)
                catscales = ae.categoricalscales[channel]
                scale = catscales[used_scale_id]
            elseif haskey(ae.continuousscales, channel)
                conscales = ae.continuousscales[channel]
                scale = conscales[used_scale_id]
            else
                continue
            end
            if scale isa CategoricalScale
                label = getlabel(scale)
                # Makie might cut off parts of a categorical scale if no data is plotted there, so we plot
                # that data ourselves in the form of invisible scatters
                categorical_limits_pseudo_entry!(ae, channel, scale)
            else
                # the units are equalized in the merged scales, but the labels are in each separate scale
                # so we have to assemble the label out of each component separately
                label = getlabel_with_merged_unit(scale, merged_continuousscales[channel][used_scale_id])
            end
            # Use global scales for ticks for now
            # TODO: requires a nicer mechanism that takes into account axis linking
            (scale isa ContinuousScale) && (scale = merged_continuousscales[channel][used_scale_id])
            if scale isa ContinuousScale
                # Only set attribute if it was not present beforehand
                ndims == 2 && get!(ae.axis.attributes, Symbol(var, "scale"), scale.props.channelprops.scale) # TODO: remove ndims == 2 when Axis3 supports scales
                if !(scale.extrema isa NTuple{2, TimeType})
                    get!(ae.axis.attributes, Symbol(var, "tickformat"), scale.props.channelprops.tickformat)
                end
            end
            for (k, v) in pairs((label = label, ticks = ticks(scale)))
                keyword = Symbol(var, k)
                # Only set attribute if it was not present beforehand
                get!(ae.axis.attributes, keyword, v)
            end
        end

        if hide_empty_axis
            # When an empty facet has multiple candidate scales for at least one axis
            # dimension (e.g., different X scales in different columns of a row/col layout),
            # it's not possible to determine which scale's ticks to display. Hide all axis
            # decorations so the cell appears blank, similar to unfilled cells in wrapped layouts.
            for var in (:x, :y, :z)[1:ndims]
                for attr in (:ticksvisible, :ticklabelsvisible, :labelvisible, :gridvisible, :minorgridvisible)
                    set!(ae.axis.attributes, Symbol(var, attr), false)
                end
            end
            if isaxis2d(ae)
                for attr in (:topspinevisible, :bottomspinevisible, :leftspinevisible, :rightspinevisible)
                    set!(ae.axis.attributes, attr, false)
                end
            end
        end
    end

    foreach(ae -> axis_attributes!(ae.axis.type, ae.axis.attributes), axes_grid)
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
        key in known && value !== automatic && set!(attributes, key, value)
    end
    return attributes
end

function categorical_limits_pseudo_entry!(ae::AxisSpecEntries, channel, scale::CategoricalScale)
    lims = extrema(plotvalues(scale)) .+ (-0.5, 0.5)
    # currently we don't have a VLines or HLines for z but giving NaN to the other dimensions in
    # let's say Scatter causes the dimensions we care about to be ignored as well by Makie, which
    # was my first implementation attempt
    channel === ZChannel && return
    positional = Any[collect(lims)]
    named = NamedArguments((; color = :transparent))
    ptype(::Type{XChannel}) = VLines
    ptype(::Type{YChannel}) = HLines
    return push!(ae.entries, Entry(ptype(channel), positional, named))
end

function get_used_scale_ids(ae::AxisSpecEntries, channeltype)
    scale_ids = Set{Union{Nothing, Symbol}}()
    for p in ae.processedlayers
        channel_map = channel_mapping(p)
        for (key, value) in pairs(channel_map)
            if value === channeltype
                scale_id = get(p.scale_mapping, key, nothing)
                push!(scale_ids, scale_id)
            end
        end
    end
    return scale_ids
end

function to_entry(p::ProcessedLayer, categoricalscales::Dictionary, continuousscales::Dictionary)
    entry = with_pixels(to_entry(p.plottype, p, categoricalscales, continuousscales))
    # Grafico supplies mapped channels itself. Explicit palette indices still
    # need Makie's native cycle conversion, including Observable attributes.
    requests_cycle = any(values(entry.named)) do value
        value isa Makie.Observable ? Makie.Cycled <: eltype(value) : value isa Makie.Cycled
    end
    if !haskey(entry.named, :cycle) && !requests_cycle
        insert!(entry.named, :cycle, nothing)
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

function to_entry(P, p::ProcessedLayer, categoricalscales::Dictionary, continuousscales::Dictionary)
    mapped_channels = channel_mapping(p)
    scale_mapping = p.scale_mapping

    positional = map(eachindex(p.positional)) do i
        full_rescale(p.positional[i], i, mapped_channels, scale_mapping, categoricalscales, continuousscales)
    end
    named = map(pairs(p.named)) do (key, value)
        full_rescale(value, key, mapped_channels, scale_mapping, categoricalscales, continuousscales)
    end
    primary = map(pairs(p.primary)) do (key, values)
        if key in (:group, :wrap, :col, :row, :dodge_x, :dodge_y)
            return values
        end
        # seems that there can be vectors here for concatenated layers, but for unconcatenated these should
        # be scalars
        if values isa AbstractVector
            full_rescale(values, key, mapped_channels, scale_mapping, categoricalscales, continuousscales)
        else
            values = [values]
            rescaled = full_rescale(values, key, mapped_channels, scale_mapping, categoricalscales, continuousscales)
            rescaled[]
        end
    end

    for dodge in (:dodge_x, :dodge_y)
        dodge_channel = dodge === :dodge_x ? DodgeXChannel : DodgeYChannel
        axis_channel = dodge === :dodge_x ? XChannel : YChannel
        if haskey(primary, dodge)
            positional = map(eachindex(positional)) do i
                mapped_channels[i] == axis_channel || return positional[i]
                return compute_dodge(positional[i], dodge, primary[dodge], scale_mapping, categoricalscales, dodge_channel)
            end
            named = map(pairs(named)) do (key, values)
                mapped_channels[key] == axis_channel || return values
                return compute_dodge(values, dodge, primary[dodge], scale_mapping, categoricalscales, dodge_channel)
            end
        end
    end

    return Entry(P, positional, merge(p.attributes, named, primary))
end

function get_scale(key, channel, scale_mapping, categoricalscales, continuousscales)
    scale_id = get(scale_mapping, key, nothing)
    scale = if haskey(categoricalscales, channel) && haskey(categoricalscales[channel], scale_id)
        categoricalscales[channel][scale_id]
    elseif haskey(continuousscales, channel) && haskey(continuousscales[channel], scale_id)
        continuousscales[channel][scale_id]
    else
        # this should mean that the data were passed `verbatim` so there is no scale
        nothing
    end
    return scale
end

strip_units(scale, data) = scale, data

function full_rescale(data, key, mapped_channels, scale_mapping, categoricalscales, continuousscales)
    is_verbatim(data) && return data
    hc_channel = hardcoded_mapping(key)
    channel = hc_channel === nothing ? get(mapped_channels, key, nothing) : hc_channel
    if channel === nothing
        error("Found no channel for key $(repr(key)), only verbatim data may use a key that is not part of a plot type's channel mapping and that is handled above.")
    end
    scale = get_scale(key, channel, scale_mapping, categoricalscales, continuousscales)
    scale === nothing && return data
    if scale isa ContinuousScale
        scale, data = strip_units(scale, data)
    end
    return full_rescale(data, channel, scale)
end

function default_colormap()
    return Makie.current_default_theme().colormap[]
end

full_rescale(data, channel, scale::CategoricalScale) = rescale(data, scale)

function nonsingular_colorrange(scale::ContinuousScale)
    props = scale.props.channelprops::ColorContinuousProps
    cr = @something(props.colorrange, scale.extrema)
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

# An argument without a channel reaches the plot type as it is.
full_rescale(data, ::Type{PlaceholderChannel}, ::ContinuousScale) = data

function full_rescale(data, channel::Type{ColorChannel}, scale::ContinuousScale)
    props = scale.props.channelprops::ColorContinuousProps
    colormap = Makie.to_colormap(@something(props.colormap, default_colormap()))
    colorrange = Makie.Vec2(nonsingular_colorrange(scale))
    colorscale = props.scale
    lowclip = Makie.to_color(@something(props.lowclip, first(colormap)))
    highclip = Makie.to_color(@something(props.highclip, last(colormap)))
    nan_color = Makie.to_color(@something(props.nan_color, RGBAf(0, 0, 0, 0)))
    interpolate = true
    return Makie.numbers_to_colors(
        Makie.convert_single_argument(collect(data)),
        colormap,
        colorscale,
        colorrange,
        lowclip,
        highclip,
        nan_color,
        interpolate,
    )
end

function full_rescale(data, ::Type{SizeChannel}, scale::ContinuousScale)
    props = scale.props.channelprops::SizeContinuousProps
    return values_to_markersizes(data, props.sizerange, nonsingular_limits(scale.extrema))
end

function full_rescale(data, ::Type{LineWidthChannel}, scale::ContinuousScale)
    props = scale.props.channelprops::LineWidthContinuousProps
    return values_to_linewidth(data, props.sizerange, nonsingular_limits(scale.extrema))
end

function values_to_linewidth(data, sizerange, extrema)
    # we scale the width linearly with the values
    widthmin, widthmax = sizerange
    widthspan = widthmax - widthmin
    scalemin, scalemax = extrema
    scalewidth = scalemax - scalemin
    return map(data) do value
        fraction = ((value - scalemin) / scalewidth)
        linewidth = widthmin + fraction * widthspan
        return linewidth
    end
end

full_rescale(data, channel::Type{<:Union{ContourColorChannel, ABInterceptChannel, ABSlopeChannel}}, scale::ContinuousScale) = data # passthrough, this channel is a mock one anyway
full_rescale(data, ::Type{RotationChannel}, ::ContinuousScale) = data

function values_to_markersizes(data, sizerange, extrema)
    # we scale the area linearly with the values
    areamin, areamax = sizerange .^ 2
    areawidth = areamax - areamin
    scalemin, scalemax = extrema
    scalewidth = scalemax - scalemin
    return map(data) do value
        fraction = ((value - scalemin) / scalewidth)
        markerarea = areamin + fraction * areawidth
        markersize = sqrt(markerarea)
        return markersize
    end
end

function full_rescale(data, channel::Type{<:Union{XChannel, YChannel, ZChannel, DeltaXChannel, DeltaYChannel, DeltaZChannel, AnnotationOffsetXChannel, AnnotationOffsetYChannel}}, scale::ContinuousScale)
    return data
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

function to_entry(P::Type{Heatmap}, p::ProcessedLayer, categoricalscales::Dictionary, continuousscales::Dictionary)
    mapped_channels = channel_mapping(p)
    scale_mapping = p.scale_mapping

    z_indices, scale = numerical_rescale(p.positional[3], 3, mapped_channels, scale_mapping, categoricalscales, continuousscales)

    if scale isa CategoricalScale
        colormap = plotvalues(scale)
        color_attributes = dictionary(
            [
                :colormap => colormap,
                :colorrange => (1, length(colormap)),
                :nan_color => :transparent,
            ]
        )
    else
        color_attributes = dictionary(
            [
                :colormap => @something(scale.props.channelprops.colormap, default_colormap()),
                :colorrange => nonsingular_colorrange(scale),
                :colorscale => @something(scale.props.channelprops.scale, identity),
                :nan_color => @something(scale.props.channelprops.nan_color, :transparent),
                :lowclip => @something(scale.props.channelprops.lowclip, Makie.automatic),
                :highclip => @something(scale.props.channelprops.highclip, Makie.automatic),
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


scale_setting_name(scale_id, channel::Type{<:VisualChannel}) = scale_id !== nothing ? scale_id : string(scale_key(channel))

# If the user wrote the generic `dodge_x` / `dodge_y` on a plot that also has its own
# `:dodge` attribute mapping to the matching `DodgeXChannel` / `DodgeYChannel`, rename the key
# to `:dodge` so the plot's native dodge mechanism (e.g. BarPlot's width narrowing) is
# used. Layers where the plot has no matching `:dodge` (e.g. Scatter), or whose `:dodge`
# maps to the other axis, keep the generic key and use the manual-offset fallback path.
function reroute_generic_dodge(p::ProcessedLayer)
    (haskey(p.primary, :dodge_x) || haskey(p.primary, :dodge_y)) || return p

    channel_map = channel_mapping(p)
    haskey(channel_map, :dodge) || return p
    native_dodge_channel = channel_map[:dodge]::Type{<:VisualChannel}
    native_dodge_channel in (DodgeXChannel, DodgeYChannel) || return p

    has_native_dodge = haskey(p.primary, :dodge) || haskey(p.named, :dodge)

    primary = copy(p.primary)
    scale_mapping = copy(p.scale_mapping)
    labels = copy(p.labels)

    for (key, channel) in ((:dodge_x, DodgeXChannel), (:dodge_y, DodgeYChannel))
        haskey(primary, key) || continue
        channel === native_dodge_channel || continue

        if has_native_dodge
            error("Layer with plot type `$(Makie.plotsym(p.plottype))` received both `$key` and `dodge` mappings, which both target the $(channelname(channel)) channel. Use only one.")
        end

        insert!(primary, :dodge, primary[key])
        delete!(primary, key)
        if haskey(scale_mapping, key)
            insert!(scale_mapping, :dodge, scale_mapping[key])
            delete!(scale_mapping, key)
        end
        if haskey(labels, key)
            insert!(labels, :dodge, labels[key])
            delete!(labels, key)
        end
    end

    return ProcessedLayer(p; primary, scale_mapping, labels)
end

function compute_dodge(data, key::Symbol, dodgevalues, scale_mapping, categoricalscales, dodge_channel)
    scale_id = get(scale_mapping, key, nothing)
    scale = categoricalscales[dodge_channel][scale_id]

    indices = rescale(dodgevalues isa AbstractArray ? dodgevalues : [dodgevalues], scale)

    props = scale.props.channelprops
    n = length(datavalues(scale))
    n == 1 && return data
    width = if props.width !== nothing
        props.width
    else
        error("Tried to compute dodging offsets but the `width` attribute of the dodging scale was `nothing`. This happens if only plots participate in the dodge that do not have an inherent width. For example, a scatter plot has no width but a barplot does. You can pass a width manually like `draw(..., scales($(scale_setting_name(scale_id, dodge_channel)) = (; width = 0.6))`.")
    end
    # scale to 0-1, center around 0, shrink to width (like centers of bins that added together result in width)
    offsets = ((indices .- 1) ./ (n - 1) .- 0.5) .* width * (n - 1) / n
    return data .+ offsets
end

function set_dodge_width_default!(categoricalscales, processedlayers)
    for dodgetype in (DodgeXChannel, DodgeYChannel)
        haskey(categoricalscales, dodgetype) || continue
        scales = categoricalscales[dodgetype]
        for (scale_id, scale) in pairs(scales)
            props = scale.props.channelprops
            props.width === nothing || continue
            n_dodge = length(datavalues(scale))
            width::Union{Float64, Nothing} = nothing
            for p in processedlayers
                _width = determine_dodge_width(p, dodgetype, n_dodge)
                if width === nothing
                    width = _width
                elseif _width !== nothing
                    width == _width || error("Determined at least two different auto-widths for the `$(scale_setting_name(scale_id, dodgetype))` scale, $width and $_width. Grafico tried to determine dodge with because you specified that a width-less plot type such as Scatter or Errorbars should be dodged. Some plot types like Barplot may have an inherent width for dodging which can often be auto-determined, so Grafico looked for such widths in all other plot types in this plot. Because multiple such widths were detected, Grafico gives up and you have to specify the dodge width for your width-less plots manually, like `draw(..., scales($(scale_setting_name(scale_id, dodgetype)) = (; width = 0.5))`")
                end
            end
            if width !== nothing
                scales[scale_id] = update_width(scale, width)
            end
        end
    end
    return
end

function update_width(scale::CategoricalScale, width)
    return Accessors.@set scale.props.channelprops.width = width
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
    to_value(Makie.default_theme(nothing, plottype)[key])
end

function determine_dodge_width(T::Type{<:Union{BarPlot, BoxPlot, CrossBar, Violin}}, p::ProcessedLayer, mapped_channels, dodgetype, n_dodge)
    width = attribute_or_plot_default(T, p.attributes, :width)
    gap = attribute_or_plot_default(T, p.attributes, :gap)
    dodge_gap = attribute_or_plot_default(T, p.attributes, :dodge_gap)
    dodge_width = Makie.scale_width(dodge_gap, n_dodge)
    if width === Makie.automatic
        corresponding_channel(::Type{DodgeXChannel}) = XChannel
        corresponding_channel(::Type{DodgeYChannel}) = YChannel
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
    return insert!(pl.attributes, :width, _data_width(flat))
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
