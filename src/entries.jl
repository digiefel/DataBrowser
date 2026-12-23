using Makie: Makie, Axis, Axis3, PolarAxis, Figure, plot!
import FileIO

"""
    Entry(plottype::PlotType, positional::Arguments, named::Dict{Symbol,Any})

Define plottype as well as positional and named arguments for a single plot.
"""
struct Entry
    plottype::PlotType
    positional::Arguments
    named::Dict{Symbol,Any}

    # an `Entry` holds plot-ready data, so the `Verbatim` wrappers that mark data
    # which no scale applies to during scale resolution are stripped here
    function Entry(plottype::PlotType, positional, named)
        unwrapped = Dict{Symbol,Any}()
        for (k, v) in pairs(named)
            unwrapped[k] = unwrap_verbatim(v)
        end
        return new(plottype, Any[unwrap_verbatim(value) for value in positional], unwrapped)
    end
end

# Use technique from https://github.com/MakieOrg/Grafico.jl/pull/289
# to encode all axis information without creating the axis.
struct AxisSpec
    type::Union{Type{Axis}, Type{Axis3}, Type{PolarAxis}}
    position::Tuple{Int, Int}
    attributes::Dict{Symbol,Any}
end

# Makie's spec API finds the scene of each axis it creates, and knows it for Axis and Axis3 only.
# TODO: move into Makie, next to `get_scene(::Axis3)` in makielayout/helpers.jl.
Makie.get_scene(axis::PolarAxis) = axis.scene

extract_type(; type = Axis, options...) = type, Dict{Symbol,Any}(options)

function AxisSpec(position, options)::AxisSpec
    type, attributes = extract_type(; pairs(options)...)
    return AxisSpec(type, Tuple(position), attributes)
end

# A role can have several scales, such as two color scales in a sum of plots. The roles `row`, `col`
# and `wrap` have one at most.

struct AxisSpecEntries
    axis::AxisSpec
    entries::Vector{Entry}
    categoricalscales::ScaleDict{CategoricalScale}
    continuousscales::ScaleDict{ContinuousScale}
    processedlayers::Vector{ProcessedLayer} # the layers that were used to create the entries, for legend purposes
end

isaxis2d(ax::AxisSpec) = ax.type <: Axis
isaxis2d(ae::AxisSpecEntries) = isaxis2d(ae.axis)
