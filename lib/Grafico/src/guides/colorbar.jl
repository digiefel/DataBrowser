using Dictionaries: Dictionary
using Makie: Makie, Colorbar, RGBAf, cgrad

function colorbar!(
        fg::FigureGrid; position = :right,
        vertical = default_isvertical(position), kwargs...
    )

    guide_pos = guides_position(fg.figure, position)
    return colorbar!(guide_pos, fg; vertical, kwargs...)
end

"""
    colorbar!(figpos, grid; kwargs...)::Vector{Colorbar}

Compute zero or more colorbars for `grid` (which should be the output of `Grafico.draw!`) and draw them in a
nested `GridLayout` in position `figpos`. One colorbar will be drawn for each applicable scale.
Attributes allowed in `kwargs` are the same as `MakieLayout.Colorbar`.

!!! note
    Before Grafico v0.10, this function returned `Union{Nothing,Colorbar}`
    because multiple colorbars in a single figure were not supported. The name of the
    function was kept singular **colorbar** to be less breaking.
"""
function colorbar!(figpos, grid; vertical = true, kwargs...)
    colorbars = compute_colorbars(grid)
    return [Colorbar(figpos[(vertical ? (1, i) : (i, 1))...]; colorbar..., vertical, kwargs...) for (i, colorbar) in enumerate(colorbars)]
end

compute_colorbars(fg::FigureGrid) = compute_colorbars(fg.grid)

function should_use_colorbar(colorscale::CategoricalScale)::Bool
    channelprops::CategoricalChannelProps = colorscale.props.channelprops
    return channelprops.colorbar === Makie.automatic ? is_binned(colorscale) : channelprops.colorbar
end

function compute_colorbars(grid::Matrix{<:Union{AxisEntries, AxisSpecEntries}})
    colorbars = []
    catscales = get(first(grid).categoricalscales, ColorChannel, nothing)
    if catscales !== nothing
        for catscale in catscales
            if should_use_colorbar(catscale)
                push!(colorbars, categorical_colorbar(catscale))
            end
        end
    end

    colorscales = filter(!isnothing, [get(ae.continuousscales, ColorChannel, nothing) for ae in grid])

    colorscale_dict = reduce(colorscales, init = Dictionary{Union{Nothing, Symbol}, ContinuousScale}()) do c1, c2
        mergewith!(mergescales, c1, c2)
    end

    for colorscale in values(colorscale_dict)
        push!(colorbars, continuous_colorbar(colorscale))
    end

    return colorbars
end

function continuous_colorbar(colorscale::ContinuousScale)
    label = getlabel(colorscale)
    limits = nonsingular_colorrange(colorscale)
    is_highclipped = limits[2] < colorscale.extrema[2]
    is_lowclipped = limits[1] > colorscale.extrema[1]

    _, limits = strip_units(colorscale, collect(limits))

    colormap = @something colorscale.props.channelprops.colormap default_colormap()
    colormap_colors = Makie.to_colormap(colormap)

    lowclip = is_lowclipped ? @something(colorscale.props.channelprops.lowclip, colormap_colors[1]) : Makie.automatic
    highclip = is_highclipped ? @something(colorscale.props.channelprops.highclip, colormap_colors[end]) : Makie.automatic

    scale = something(colorscale.props.channelprops.scale, identity)

    return (;
        label,
        limits,
        colormap,
        lowclip,
        highclip,
        scale,
    )
end

function is_binned(scale::CategoricalScale)
    return all(x -> x isa Bin && isrange(x), datavalues(scale))
end

function categorical_colorbar(scale::CategoricalScale)
    pv = plotvalues(scale)
    dv = datavalues(scale)
    label = getlabel(scale)

    if is_binned(scale)
        bins = sort(dv, by = x -> x.high)
        colors = RGBAf[]
        values = typeof(bins[1].low)[]
        for i in eachindex(bins)
            bin = bins[i]
            if i == 1
                push!(values, bin.low, bin.high)
                push!(colors, pv[i])
            else
                prev_bin = bins[i - 1]
                # if bins don't touch, we have to insert transparent gaps in between
                if prev_bin.high > bin.low
                    error("Overlapping bins in categorical colorscale: $(prev_bin) and $(bin).")
                elseif prev_bin.high < bin.low
                    push!(values, bin.low)
                    push!(colors, RGBAf(0, 0, 0, 0))
                end
                push!(values, bin.high)
                push!(colors, pv[i])
            end
        end

        if !isfinite(values[1])
            lowclip = popfirst!(colors)
            popfirst!(values)
        else
            lowclip = nothing
        end

        if !isfinite(values[end])
            highclip = pop!(colors)
            pop!(values)
        else
            highclip = nothing
        end

        # Colorbar limits/stops need to be unitless; the unit, if any, is appended to the
        # axis label to match the suffix-on-label convention used by continuous scales.
        values_n = to_unitless_numerical(values)
        limits = extrema(values_n)
        cgrad_stops = (values_n .- limits[1]) ./ (limits[2] - limits[1])
        colormap = cgrad(colors, cgrad_stops; categorical = true)
        unit = getunit(values)
        if unit !== nothing
            label = append_unit_string(label, unit_string(unit))
        end
        return (;
            limits,
            colormap,
            label,
            lowclip,
            highclip,
        )
    else
        limits = (0.5, length(pv) + 0.5)
        # reverse so values read top-to-bottom
        ticks = (1:length(pv), reverse(datalabels(scale)))
        colormap = cgrad(reverse(pv), range(0, 1, length = length(pv) + 1); categorical = true)
        return (;
            limits,
            colormap,
            ticks,
            label,
        )
    end

end
