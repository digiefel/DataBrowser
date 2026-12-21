using Makie: Makie, lines!, @recipe, mixin_generic_plot_attributes
import Loess

# Loess loses precision when x lives far from 0 or spans a large magnitude (e.g.
# `datetime2float(Date)` is ~1e11 and a multi-day range is ~1e9): the degree-2 normal equations
# then mix terms differing by ~1e18 and the local fit is ill-conditioned, collapsing the prediction.
# Standardize x (center on the mean, scale by the standard deviation) before fitting. For continuous
# x this leaves predictions unchanged to machine precision; with few distinct x values Loess's
# kd-tree becomes mildly scale-sensitive, shifting predictions by a fraction of a percent.
function _standardize(xn)
    offset = sum(xn) / length(xn)
    centered = xn .- offset
    scale = sqrt(sum(abs2, centered) / length(centered))
    scale = iszero(scale) ? one(scale) : scale
    return centered ./ scale, offset, scale
end

"""
    smooth(x, y; span = 0.75, degree = 2, npoints = 200)

A Makie plot type that draws a smooth curve through the points `x`, `y`: a local regression
(loess) of y on x, where `span` is the share of the points that each local fit takes and `degree`
the degree of its polynomial. The curve has `npoints` points, from the smallest x to the largest.
In Grafico, `visual(Smooth)` draws one curve for each group of rows.
"""
@recipe Smooth (x, y) begin
    "The share of the points that each local fit takes, from 0 to 1."
    span = 0.75
    "The degree of the polynomial of each local fit."
    degree = 2
    "The number of points of the curve."
    npoints = 200
    color = @inherit linecolor
    linewidth = @inherit linewidth
    linestyle = nothing
    alpha = 1.0
    colormap = @inherit colormap
    colorrange = Makie.automatic
    mixin_generic_plot_attributes()...
end

Makie.convert_arguments(::Type{<:Smooth}, x::AbstractVector, y::AbstractVector) = (x, y)

function Makie.plot!(p::Smooth)
    map!(p, [:x, :y, :span, :degree, :npoints], :curve) do x, y, span, degree, npoints
        kept = [i for i in eachindex(x, y) if x[i] isa Real && y[i] isa Real && isfinite(x[i]) && isfinite(y[i])]
        xs, ys = Float64.(x[kept]), Float64.(y[kept])
        standardized, offset, scale = _standardize(xs)
        model = Loess.loess(standardized, ys; span, degree)
        curve_x = collect(range(extrema(xs)...; length = npoints))
        curve_y = Loess.predict(model, (curve_x .- offset) ./ scale)
        return Makie.Point2d.(curve_x, curve_y)
    end
    return lines!(p, p.curve; color = p.color, linewidth = p.linewidth, linestyle = p.linestyle, alpha = p.alpha,
        colormap = p.colormap, colorrange = p.colorrange)
end

legend_elements(::Type{Smooth}, attributes, scale_args::MixedArguments) = legend_elements(Lines, attributes, scale_args)

signatures(::Type{<:Smooth}) = ((:x, :y),)
positional_channels(::Type{<:Smooth}, args::Normal...) = pointlike_positionals(length(args))
