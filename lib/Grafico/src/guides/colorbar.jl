using Makie: Makie, Colorbar, RGBAf, cgrad

function should_use_colorbar(colorscale::CategoricalScale)::Bool
    colorbar = colorscale.settings[:colorbar]::Union{Makie.Automatic, Bool}
    return colorbar === Makie.automatic ? !isempty(colorscale.data) && is_binned(colorscale) : colorbar
end

function compute_colorbars(grid::Matrix{AxisSpecEntries})::Vector{Any}
    colorbars = Any[]
    for (key, catscale) in first(grid).categoricalscales
        key.role === :color && should_use_colorbar(catscale) && push!(colorbars, categorical_colorbar(catscale))
    end
    ## The continuous color scales of all axes, merged by name.
    merged = ScaleDict{ContinuousScale}()
    for ae in grid, (key, scale) in ae.continuousscales
        key.role === :color || continue
        merged[key] = haskey(merged, key) ? mergescales(merged[key], scale) : scale
    end
    for colorscale in values(merged)
        push!(colorbars, continuous_colorbar(colorscale))
    end
    return colorbars
end

function continuous_colorbar(colorscale::ContinuousScale)
    label = getlabel(colorscale)
    limits = nonsingular_colorrange(colorscale)
    is_highclipped = limits[2] < colorscale.extrema[2]
    is_lowclipped = limits[1] > colorscale.extrema[1]

    limits = collect(limits)

    colormap = @something colorscale.settings[:colormap] default_colormap()
    colormap_colors = Makie.to_colormap(colormap)

    lowclip = is_lowclipped ? @something(colorscale.settings[:lowclip], colormap_colors[1]) : Makie.automatic
    highclip = is_highclipped ? @something(colorscale.settings[:highclip], colormap_colors[end]) : Makie.automatic

    scale = something(colorscale.settings[:scale], identity)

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
    pv = map(identity, plotvalues(scale))
    label = getlabel(scale)
    is_binned(scale) && return binned_colorbar(sort(datavalues(scale); by = x -> x.high), pv, label)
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

# The colorbar of the bins `bins`, sorted by their upper ends, whose colors are `pv`. The bins and the colors
# come untyped from the scale; this function compiles for their actual types.
function binned_colorbar(bins::AbstractVector, pv::AbstractVector, label)
    colors = RGBAf[]
    values = typeof(first(bins).low)[]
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

    ## The limits and stops of the colorbar are numbers, also for bins of dates.
    values_n = to_unitless_numerical(values)
    limits = extrema(values_n)
    cgrad_stops = (values_n .- limits[1]) ./ (limits[2] - limits[1])
    colormap = cgrad(colors, cgrad_stops; categorical = true)
    return (;
        limits,
        colormap,
        label,
        lowclip,
        highclip,
    )
end
