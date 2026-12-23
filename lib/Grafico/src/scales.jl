using Base: tail
using Dates: Dates, Date, DateTime, Millisecond, Period, Time, TimeType
using GeometryBasics: AbstractGeometry
using Makie: Makie, Automatic, Point, RGBAf, WilkinsonTicks, automatic, cgrad
using PlotUtils: AbstractColorList
import Accessors
import NaturalSort

## Channels

# A plot draws the values of each mapped column in a *role*, such as the x position or the colour.
# `ROLES` below lists them. Each role has its own scale, which turns data values into values Makie draws.
#
# A *channel* is a type of a field of a mark. It wraps a value, so that the type of the
# field says which scale its mapped column goes through: `r::DeltaXChannel` holds a length on the x
# axis. A wrapper of a number is a `Real` and a wrapper of a colour a `Colorant`, so the code that
# draws a mark computes with its fields as with plain values.

"""
    NumberChannel <: Real

A number of a channel, such as a position on the x axis (`XChannel`), a length along it
(`DeltaXChannel`) or a size (`SizeChannel`), as a field of a mark holds it. It computes as the
number it holds, which can also be a coordinate in [`pixels`](@ref), [`relative`](@ref) to the
panel or [`scaled`](@ref).
"""
abstract type NumberChannel <: Real end

for (name, desc) in (
    (:XChannel, "Position on the x axis, used as a field type in custom marks (e.g. `x::XChannel`)."),
    (:YChannel, "Position on the y axis, used as a field type in custom marks (e.g. `y::YChannel`)."),
    (:ZChannel, "Position on the z axis, used as a field type in custom marks (e.g. `z::ZChannel`)."),
    (:DeltaXChannel, "Length or width along the x axis (or in [`pixels`](@ref)), used as a field type in custom marks (e.g. `r::DeltaXChannel`)."),
    (:DeltaYChannel, "Length or height along the y axis (or in [`pixels`](@ref)), used as a field type in custom marks (e.g. `h::DeltaYChannel`)."),
    (:SizeChannel, "Size value passed through the size scale, used as a field type in custom marks (e.g. `size::SizeChannel`)."),
)
    @eval begin
        @doc """
            $($name) <: NumberChannel

        $($desc)
        """
        struct $name <: NumberChannel
            value::Union{Float64,Measure}
            $name(value::Real) = new(Float64(value))
            $name(value::Measure) = new(value)
            $name(value::NumberChannel) = new(value.value)
        end
        Base.convert(::Type{$name}, value::Union{Real,Measure}) = $name(value)
        Base.convert(::Type{$name}, value::$name) = value
    end
end

"""
    ColorChannel <: Colorant

A colour of the colour scale, as a field of a mark holds it: `color::ColorChannel`.
"""
struct ColorChannel <: Makie.Colorant{Float32,4}
    value::RGBAf
    ColorChannel(value) = new(Makie.to_color(value))
end
Base.convert(::Type{ColorChannel}, value::ColorChannel) = value
Base.convert(::Type{ColorChannel}, value) = ColorChannel(value)
Base.convert(::Type{ColorChannel}, value::Makie.Colorant) = ColorChannel(value)
Base.convert(::Type{RGBAf}, c::ColorChannel) = c.value

"""
    MarkerChannel

A marker from the marker palette, used as a field type in custom marks (e.g. `marker::MarkerChannel`).
"""
struct MarkerChannel
    value::Any
end

"""
    LineStyleChannel

A line style from the linestyle palette, used as a field type in custom marks (e.g. `linestyle::LineStyleChannel`).
"""
struct LineStyleChannel
    value::Any
end
Base.convert(::Type{C}, value) where {C<:Union{MarkerChannel,LineStyleChannel}} = C(value)
Base.convert(::Type{C}, value::C) where {C<:Union{MarkerChannel,LineStyleChannel}} = value

# The channels that hold a value.
const ValueChannel = Union{NumberChannel, ColorChannel, MarkerChannel, LineStyleChannel}

"""
    channel_value(value)

The value that a channel holds, such as the number of an `XChannel`, or `value` itself for any
other value. `visual` takes the values of channels that it is given.
"""
channel_value(value) = value
channel_value(c::ValueChannel) = c.value
channel_value(values::AbstractVector{<:ValueChannel}) = map(channel_value, values)
channel_value(values::Tuple) = map(channel_value, values)

## A number of a channel computes as the number it holds.
for op in (:+, :-, :*, :/)
    @eval begin
        Base.$op(a::NumberChannel, b::NumberChannel) = $op(a.value, b.value)
        Base.$op(a::NumberChannel, b::Real) = $op(a.value, b)
        Base.$op(a::Real, b::NumberChannel) = $op(a, b.value)
    end
end
Base.:-(a::NumberChannel) = -a.value
for op in (:<, :<=, :isless, :(==))
    @eval begin
        Base.$op(a::NumberChannel, b::NumberChannel) = $op(a.value, b.value)
        Base.$op(a::NumberChannel, b::Real) = $op(a.value, b)
        Base.$op(a::Real, b::NumberChannel) = $op(a, b.value)
    end
end
(::Type{T})(c::NumberChannel) where {T<:AbstractFloat} = T(c.value)
Base.float(c::NumberChannel) = float(c.value)
Base.promote_rule(::Type{<:NumberChannel}, ::Type{T}) where {T<:Real} = promote_type(Float64, T)
Base.show(io::IO, c::NumberChannel) = (print(io, nameof(typeof(c)), "("); show(io, c.value); print(io, ")"))
_measure(c::NumberChannel) = _measure(c.value)

# The roles of the values that a plot draws, as `mapping` names them. A role that is not an argument or an
# attribute of Makie only tells groups apart, as `col` does, or places a value for Grafico, as `dodge_x` does.
const ROLES = (:x, :y, :z, :deltax, :deltay, :deltaz, :wrap, :row, :col, :group, :color, :marker, :markersize,
    :dodge_x, :dodge_y, :stack, :linestyle, :linewidth, :rotation, :side, :contourcolor, :placeholder, :intercept,
    :slope, :offsetx, :offsety)

# The role of each channel type that a field of a mark can have: the field `x::XChannel` goes through the
# scale of `x`, and `size::SizeChannel` through that of `markersize`.
const _FIELD_ROLES = Dict{Type,Symbol}(XChannel => :x, YChannel => :y, ZChannel => :z, DeltaXChannel => :deltax,
    DeltaYChannel => :deltay, SizeChannel => :markersize, ColorChannel => :color, MarkerChannel => :marker,
    LineStyleChannel => :linestyle)
role(channel::Type) = _FIELD_ROLES[channel]

struct Scales
    dict::OrderedDict{Symbol, OrderedDict{Symbol, Any}}
end

# The roles that `Scales` sets, by the names it takes: `size` is another name for `markersize`.
const _USER_SCALE_ROLES = Dict(
    :color => :color,
    :marker => :marker,
    :linestyle => :linestyle,
    :markersize => :markersize,
    :size => :markersize,
    :linewidth => :linewidth,
)

const _DISALLOWED_SCALE_ROLES = Dict(
    :x => "Axes",
    :y => "Axes",
    :z => "Axes",
    :col => "Layout",
    :row => "Layout",
    :wrap => "Layout",
)

function _normalize_scale_value(kw::Symbol, value)::OrderedDict{Symbol, Any}
    if value isa NamedTuple || value isa AbstractDict
        return _kwdict(value, kw)
    elseif kw in (:size, :markersize, :linewidth)
        return OrderedDict{Symbol, Any}(:range => value)
    else
        return OrderedDict{Symbol, Any}(:palette => value)
    end
end

"""
    Scales(; kwargs...)

Configure non-spatial visual channel scales: `color`, `marker`, `linestyle`, `size` (alias
`markersize`) and `linewidth`.

`Scales` applies to the layers it multiplies. When you add plots, those with equal settings for a
role share its scale, and the others have one of their own, with its own legend or colorbar:

    (a + b) * Scales(color = :viridis)                          # one color scale
    a * Scales(color = :thermal) + b * Scales(color = :blues)   # two color scales

## Shorthand values

Passing a non-container value sets the channel's primary property directly:

- `Scales(color = [:seagreen, :darkorange, :purple])` or `Scales(color = :batlow)` sets `palette`.
- `Scales(size = (10, 30))` or `Scales(linewidth = (1, 5))` sets `range`.

## Named-tuple options

Pass a `NamedTuple` (or dictionary) to combine options for a role:

- `palette`: Categorical palette (vector of colors/markers/linestyles) or continuous colormap.
- `range`: Output range `(min, max)` for continuous `size`, `markersize`, or `linewidth` scales.
- `scale`: Transformation function for continuous scales (e.g. `log10`).
- `title`: Legend or colorbar title.
- `labels`: Custom legend entry labels. Inside [`@plot`](@ref), a string template can interpolate
  columns and named results, e.g. `Scales(color = (; labels = "\$(:cup): mean \$(round(m.temperature; digits = 1)) °C"))`.
- `categories`: Explicit category order or subset.
- `ticks`, `tickformat`: Custom ticks and tick formatting for continuous colorbars.
- `lowclip`, `highclip`, `nan_color`: Colors for out-of-range and `NaN` values.
- `legend`: Whether the legend shows the scale (default `true`).

Axis settings (`x`, `y`, `y2`, `z`, ...) belong in [`Axes`](@ref), and facet grid settings
(`col`, `row`, `wrap`) belong in [`Layout`](@ref).
"""
function Scales(; kwargs...)
    dict = OrderedDict{Symbol, OrderedDict{Symbol, Any}}()
    for (kw, value) in pairs(kwargs)
        if haskey(_DISALLOWED_SCALE_ROLES, kw)
            owner = _DISALLOWED_SCALE_ROLES[kw]
            throw(ArgumentError("Set `$kw` on $owner(...), not Scales(...)."))
        end
        haskey(_USER_SCALE_ROLES, kw) || throw(ArgumentError(
            "Scales does not recognize `$kw`; it takes $(join(sort(collect(keys(_USER_SCALE_ROLES))), ", ")). " *
            "To give a layer a scale of its own, multiply it by its own Scales and add it to the others."))
        dict[kw] = _normalize_scale_value(kw, value)
    end
    return Scales(dict)
end

# The settings of the scales of any roles, such as `:x` and `:wrap`, by role.
function _internal_scales(; kwargs...)
    dict = OrderedDict{Symbol, OrderedDict{Symbol, Any}}()
    for (kw, value) in pairs(kwargs)
        dict[kw] = _kwdict(value, kw)
    end
    return Scales(dict)
end

## The scales of a figure

# A scale of a figure: its role, and its name when a sum of plots has several scales for that role,
# such as `Symbol("color 2")` for the second color scale.
struct ScaleKey
    role::Union{Nothing, Symbol}
    name::Union{Nothing, Symbol}
end
role(key::ScaleKey) = key.role

# The scales of a figure by their key, in the order in which the plots give them.
const ScaleDict{T} = OrderedDict{ScaleKey, T}

# The one scale of `role` in `scales`, or `nothing` if there is none. Rows, columns and wraps of panels
# take one scale each.
function extract_single(role::Symbol, scales::ScaleDict)
    found = nothing
    for (key, scale) in scales
        key.role === role || continue
        found === nothing || error("Found more than one scale for channel $role for which only one scale is allowed")
        found = scale
    end
    return found
end

## Categorical Scales

mutable struct Cycler{K, V}
    keys::Vector{K}
    values::Vector{V}
    defaults::Vector{Any}
    idx::Int
end

function Cycler(p)::Cycler
    defaults = vec(collect(Any, p))
    pairs = splice!(defaults, findall(val -> val isa Pair, defaults))
    return Cycler(map(first, pairs), map(last, pairs), defaults, 0)
end

function (c::Cycler)(u)
    i = findfirst(k -> unwrap_isequal(k, u), c.keys)
    return if isnothing(i)
        l = length(c.defaults)
        l == 0 && throw(ArgumentError("Key $(repr(u)) not found and no default values are present"))
        c.defaults[mod1(c.idx += 1, l)]
    else
        c.values[i]
    end
end

# Use `Iterators.map` as `map` does not guarantee order
apply_palette(p::Union{AbstractArray, AbstractColorList}, uv) = collect(Iterators.map(Cycler(p), uv))
apply_palette(::Automatic, uv) = eachindex(uv)
apply_palette(f::Function, uv) = f(uv)
apply_palette(fc::FromContinuous, uv) = cgrad(Makie.to_colormap(fc.continuous), length(uv); categorical = true)
function apply_palette(fc::FromContinuous, uv::AbstractVector{<:Bin})
    all(isrange, uv) || return cgrad(Makie.to_colormap(fc.continuous), length(uv); categorical = true)
    @assert issorted(uv, by = x -> x.low)
    cmap = Makie.to_colormap(fc.continuous)
    if fc.relative
        # Bins may carry units (since `Bin` became parametric); strip before mixing into
        # `interpolated_getindex` which only accepts plain floats.
        lo = to_unitless_numerical(uv[1].high)
        hi = to_unitless_numerical(uv[end].low)
        width = hi - lo
        fractions = map(uv[2:(end - 1)]) do bin
            midpoint = (to_unitless_numerical(bin.low) + to_unitless_numerical(bin.high)) / 2
            return (midpoint - lo) / width
        end

        colors = Makie.interpolated_getindex.(Ref(cmap), [0.0; fractions; 1.0])
    else
        colors = Makie.interpolated_getindex.(Ref(cmap), range(0, 1, length = length(uv)))
    end
    return colors
end

struct Wrap{T <: Union{Makie.Automatic, @NamedTuple{n::Int64, cols::Bool}}}
    size_restriction::T
    by_col::Bool
end

"""
    wrapped(; cols = automatic, rows = automatic, by_col = false)

Create an object that can be passed to the `Wrap` scale `palette` which controls how many
rows or columns are allowed at maximum in the wrapped layout. Only one of `cols` or `rows` may
be set to an integer at the same time. If both are `automatic`, the wrap is *deferred*: positions
are produced as linear indices and resolved to `(row, col)` later when the axis aspect ratio is
known (from a `FacetSize`, defaulting to `1` which reproduces the prior squareish wrapping).
If `by_col` is `true`, the layout is filled top to bottom first and then column by column.
"""
function wrapped(;
        cols::Union{Integer, Makie.Automatic} = Makie.automatic,
        rows::Union{Integer, Makie.Automatic} = Makie.automatic,
        by_col::Bool = false
    )
    return if cols !== Makie.automatic && rows !== Makie.automatic
        throw(ArgumentError("`cols` and `rows` can't both be fixed in a wrapped layout."))
    elseif cols === Makie.automatic && rows === Makie.automatic
        Wrap(Makie.automatic, by_col)
    elseif cols === Makie.automatic
        Wrap((n = rows, cols = false), by_col)
    else
        Wrap((n = cols, cols = true), by_col)
    end
end

# Default Wrap is *deferred*: returns linear indices to be resolved later in `compute_axes_grid`
# once the axis aspect ratio (from `FacetSize`) is known.
function apply_palette(w::Wrap{Automatic}, uv)
    return collect(eachindex(uv))
end

function apply_palette(w::Wrap{@NamedTuple{n::Int64, cols::Bool}}, uv)
    n = w.size_restriction.cols != w.by_col ? w.size_restriction.n : ceil(Int, length(uv) / w.size_restriction.n)
    f(ij) = w.by_col ? reverse(ij) : ij
    return [f(fldmod1(idx, n)) for idx in eachindex(uv)]
end

# Resolve a deferred linear-index layout palette into `(row, col)` positions using the axis aspect.
# `total` is the total number of facets (used to compute the column count).
# Picks `ncols` so the bunched-together axis areas (cols * axis_w) / (rows * axis_h) are closest
# to a square shape. With `aspect = 1` this preserves the prior `ceil(sqrt(n))` behavior for
# common counts (9 → 3×3, 16 → 4×4). For non-square aspects the layout adapts: wide axes get
# fewer columns and tall axes get more.
function resolve_lazy_wrap(linear_idxs::AbstractVector{<:Integer}, total::Integer, aspect::Real, by_col::Bool = false)
    target_cols = sqrt(total / aspect)
    # Order candidates so that on a tie (equal log-distance) `argmin` picks the larger column count.
    # This matches the prior `ceil(sqrt(n))` behavior for square axes (e.g. n=2 → 1×2, not 2×1).
    candidates = (ceil(Int, target_cols), max(1, floor(Int, target_cols)))
    distance(c) = abs(log(c * aspect / ceil(Int, total / c)))
    ncols = candidates[argmin(distance.(candidates))]
    f(ij) = by_col ? reverse(ij) : ij
    return [f(fldmod1(idx, ncols)) for idx in linear_idxs]
end

"""
    FacetSize(aspect, height)

Encodes how to size the axes in a faceted plot:
- `aspect`: the axis width-to-height ratio (used upfront to choose wrap layout)
- `height`: a function `(n_rows, n_cols) -> Int` returning the axis height for the resulting grid

When `FacetSize` is passed as `facet = (; size = FacetSize(...))`:
- The `Wrap` scale's palette uses `aspect` for choosing rows/columns.
- If the user does not supply `width` or `height` in `axis`, both are computed
  from `aspect` and `height(n_rows, n_cols)`.
- If the user supplies only `width`, `height` is derived as `width / aspect`.
- If the user supplies only `height`, `width` is derived as `height * aspect`.
- If the user supplies both, neither `aspect` nor `height` is used.
"""
struct FacetSize
    aspect::Float64
    height::Function  # (n_rows, n_cols) -> Int
end

struct Clipped{C}
    palette::C
    high::Union{Nothing, RGBAf}
    low::Union{Nothing, RGBAf}
end

function apply_palette(c::Clipped, uv::AbstractVector{<:Bin})
    @assert issorted(uv, by = x -> x.low)

    lowclip = c.low !== nothing && !isfinite(uv[1].low)
    inner_start = lowclip ? 2 : 1
    highclip = c.high !== nothing && !isfinite(uv[end].high)
    inner_end = highclip ? length(uv) - 1 : length(uv)

    colors = apply_palette(c.palette, @view uv[inner_start:inner_end])
    lowclip && pushfirst!(colors, c.low)
    highclip && push!(colors, c.high)
    return colors
end

"""
    clipped(palette; high = nothing, low = nothing)

Wrap a color palette such that, when used with a categorical scale made of ordered
`Bin`s, the end bins get the clip colors if they extend to plus/minus infinity. The
inner bins then pick their colors from the wrapped palette.
"""
clipped(palette; high = nothing, low = nothing) = Clipped(palette, high === nothing ? nothing : Makie.to_color(high), low === nothing ? nothing : Makie.to_color(low))

## The settings of a scale

const _default_markersize_ticks = WilkinsonTicks(5; k_min = 4, k_max = 6)

# The settings that a categorical scale and a continuous scale take, with their defaults: first those
# of every role, then those of some roles only.
_categorical_defaults(role::Symbol) = Dict{Symbol,Any}(:legend => true, :hide_unused_legend => false, :label => nothing,
    :categories => nothing, :palette => nothing, :dim_labels => nothing,
    (role in (:dodge_x, :dodge_y) ? (:width => nothing,) : role === :color ? (:colorbar => Makie.automatic,) : ())...)
function _continuous_defaults(role::Symbol)
    settings = Dict{Symbol,Any}(:legend => true, :label => nothing)
    if role === :color
        for key in (:colormap, :colorrange, :scale, :lowclip, :highclip, :nan_color)
            settings[key] = nothing
        end
    elseif role in (:markersize, :linewidth)
        settings[:sizerange] = role === :markersize ? (5.0, 20.0) : (0.5, 5.0)
        settings[:ticks] = _default_markersize_ticks
        settings[:tickformat] = Makie.automatic
    elseif role in (:x, :y, :z)
        settings[:scale] = identity
        settings[:ticks] = nothing
        settings[:tickformat] = Makie.automatic
    end
    return settings
end

# The settings of a scale of `role` from those that the user gives, `given`: the defaults, with each given
# value in place of its default. `Scales(color = ...)` sets one role for both kinds of scale, so a name
# that only the other kind takes is left out; a name that neither kind takes is an error.
function scale_settings(categorical::Bool, role::Symbol, given::AbstractDict)::Dict{Symbol,Any}
    settings = categorical ? _categorical_defaults(role) : _continuous_defaults(role)
    other = categorical ? _continuous_defaults(role) : _categorical_defaults(role)
    rest = Dict{Symbol,Any}(given)
    ## Names that mean the same as another: `title` for `label`, and some that depend on the role.
    pop!(rest, :labels, nothing)
    haskey(rest, :title) && (rest[:label] = something(get(rest, :label, nothing), pop!(rest, :title)))
    if categorical
        if role in (:row, :col, :wrap) && haskey(rest, :show_labels)
            haskey(rest, :legend) && throw(ArgumentError("Found `show_labels` and `legend` keyword for the $role scale, these are aliases and may not be set at the same time. Use of `legend` is suggested for consistency with other scales."))
            rest[:legend] = pop!(rest, :show_labels)
        end
        role === :color && haskey(rest, :colormap) && (cmap = pop!(rest, :colormap); get(rest, :palette, nothing) === nothing && (rest[:palette] = cmap))
    else
        if role === :color
            haskey(rest, :palette) && (pal = pop!(rest, :palette); pal === nothing || haskey(rest, :colormap) || (rest[:colormap] = pal))
            haskey(rest, :range) && (rng = pop!(rest, :range); rng === nothing || haskey(rest, :colorrange) || (rest[:colorrange] = rng))
        elseif role in (:markersize, :linewidth)
            haskey(rest, :range) && (rng = pop!(rest, :range); rng === nothing || haskey(rest, :sizerange) || (rest[:sizerange] = rng))
        end
    end
    unknown = Symbol[]
    for (key, value) in rest
        if haskey(settings, key)
            settings[key] = value
        elseif !(haskey(other, key) || key in (:show_labels, :colormap, :range, :palette, :title, :labels))
            push!(unknown, key)
        end
    end
    isempty(unknown) || throw(ArgumentError("Unknown scale attribute$(length(unknown) == 1 ? "" : "s") " *
        "$(join(repr.(sort(unknown)), ", ", " and ")) for the $(categorical ? "categorical" : "continuous") scale of `$role`. " *
        "It takes $(join(repr.(sort(collect(keys(settings)))), ", ", " and "))."))
    ## Numbers that the code reads with a known type.
    haskey(settings, :sizerange) && (settings[:sizerange] = Tuple{Float64,Float64}(settings[:sizerange]))
    width = get(settings, :width, nothing)
    width === nothing || (settings[:width] = Float64(width))
    return settings
end

# Whether two scales have the same settings. The labels of `dims` are left out, because Makie cannot
# compare rich text.
same_settings(a::Dict{Symbol,Any}, b::Dict{Symbol,Any}) =
    keys(a) == keys(b) && all(key -> key === :dim_labels || isequal(a[key], b[key]), keys(a))

# A scale holds a few values, so it keeps them in a `Vector{Any}`, and the functions that take a scale
# compile once for any data and any palette. The code that gives the values of the palette to Makie
# narrows them first with `map(identity, values)`, so that Makie gets the type of its values, such as
# a vector of colors.
struct CategoricalScale
    data::Vector{Any}
    plot::Union{Nothing, Vector{Any}}
    label::Union{AbstractString, Nothing}
    settings::Dict{Symbol, Any}
    channel::Symbol
    CategoricalScale(data, plot, label, settings, channel) =
        new(collect(Any, data), plot === nothing ? nothing : collect(Any, plot), label, settings, channel)
end

function CategoricalScale(channeltype::Symbol, data, label::Union{AbstractString, Nothing}, given)
    return CategoricalScale(data, nothing, label, scale_settings(true, channeltype, given), channeltype)
end

category_value(v) = v
category_value(p::Pair) = p[1]
category_label(v) = string(v)
category_label(p::Pair) = to_datalabel(p[2])

# Final processing step of a categorical scale
function fitscale(c::CategoricalScale)
    possibly_transformed_data = datavalues(c)
    # this is a bit weird maybe, but we look up the palette for the possibly transformed
    # data and store the normal data again, probably storing the palette is actually not
    # necessary but that can be a later refactor
    palette = get_categorical_palette(c.channel, c.settings[:palette])
    plot = apply_palette(palette, possibly_transformed_data)
    return CategoricalScale(c.data, plot, c.label, c.settings, c.channel)
end

# The categories that the setting `categories` of `c` gives, a list or a function of the data, or `nothing`.
function given_categories(c::CategoricalScale)::Union{Nothing,Vector{Any}}
    categories = c.settings[:categories]
    categories === nothing && return nothing
    return collect(Any, categories isa Function ? categories(c.data) : categories)
end

function datavalues(c::CategoricalScale)::Vector{Any}
    given = given_categories(c)
    return if given === nothing
        c.data
    else
        catvalues = Any[category_value(v) for v in given]
        extraneous = filter(d -> !any(cv -> unwrap_isequal(cv, d), catvalues), c.data)
        if !isempty(extraneous)
            throw(ArgumentError("Custom categories were given but there were more categories in the data, which is not allowed. The additional categories were $extraneous"))
        end
        # Keep the actual (possibly wrapped) data value where a category matches it, so that the
        # per-row lookup via `indexin` in `numerical_rescale` still matches; fall back to the
        # given value for categories that don't appear in the data (reserved legend slots).
        map(catvalues) do cv
            i = findfirst(d -> unwrap_isequal(cv, d), c.data)
            i === nothing ? cv : c.data[i]
        end
    end
end
plotvalues(c::CategoricalScale) = c.plot

# The text of a label, such as a legend entry, a facet title or the title of a scale: a `String`, Makie's
# `RichText`, or a `LaTeXString`. With a union of three concrete types, Julia compiles a static call for
# each when a function takes a label.
const LabelText = Union{String, Makie.RichText, Makie.LaTeXString}

to_datalabel(x::Makie.LaTeXString)::LabelText = x
to_datalabel(x::AbstractString)::LabelText = String(x)
to_datalabel(x::Makie.RichText)::LabelText = x
to_datalabel(x)::LabelText = string(x)
to_datalabel(s::Sorted)::LabelText = to_datalabel(s.value)

# The label of each category of `c`: the label that `dims()` gives a column, the one that `categories`
# gives, or the category itself as text.
function datalabels(c::CategoricalScale)::Vector{LabelText}
    dim_labels = c.settings[:dim_labels]::Union{Nothing,Dict{DimsIndex,Any}}
    if dim_labels !== nothing
        return LabelText[v isa DimsIndex && haskey(dim_labels, v) ? to_datalabel(dim_labels[v]) : to_datalabel(v) for v in datavalues(c)]
    end
    given = given_categories(c)
    given === nothing && return LabelText[to_datalabel(v) for v in datavalues(c)]
    return LabelText[category_label(v) for v in given]
end

## Continuous Scales

# `T` is the type of the values of the scale: `Float64`, as `as_float` makes the numbers of a table, or a
# type of date or time. The code that reads `extrema` compiles once for each `T`.
struct ContinuousScale{T}
    extrema::Tuple{T, T}
    label # nothing or some kind of label object
    force::Bool
    settings::Dict{Symbol, Any}
end

ContinuousScale(channeltype::Symbol, extrema, label, given; force = false) =
    ContinuousScale(extrema, label, force, scale_settings(false, channeltype, given))

getlabel(c::Union{ContinuousScale, CategoricalScale})::LabelText = to_datalabel(something(c.settings[:label], c.label, ""))

# recentering hack to avoid Float32 conversion errors on recent dates
# TODO: remove once Makie supports dates
datetime2float(x::Union{DateTime, Date}) = datetime2float(DateTime(x) - DateTime(2020, 01, 01))
datetime2float(x::Time) = datetime2float(x - Time(0))
datetime2float(x::Period) = Millisecond(x) / Millisecond(1)

# Analyses like Loess need numeric inputs, so temporal
# types must be converted to floats before fitting. The results are then converted back
# to temporal types via `from_unitless_numerical`, because the continuous scale system determines
# axis tick formatting (e.g., date labels) from the element type of the output arrays.
# If we left the output as plain floats, that type information would be lost.
to_unitless_numerical(x::AbstractVector{<:TimeType}) = map(datetime2float, x)
to_unitless_numerical(x::AbstractVector) = x
to_unitless_numerical(x::TimeType) = datetime2float(x)
to_unitless_numerical(x) = x

function from_unitless_numerical(x̂::AbstractVector{<:Real}, ::AbstractVector{<:Union{DateTime, Date}})
    epoch = DateTime(2020, 01, 01)
    return [epoch + Millisecond(round(Int64, v)) for v in x̂]
end
function from_unitless_numerical(x̂::AbstractVector{<:Real}, ::AbstractVector{<:Time})
    return [Time(0) + Millisecond(round(Int64, v)) for v in x̂]
end
from_unitless_numerical(x̂, ::AbstractVector) = x̂

apply_scale_forward(::Nothing, xn) = xn
function apply_scale_forward(t::Pair, xn)
    forward = last(t)
    x̂n = try
        forward.(xn)
    catch e
        e isa DomainError ? _scale_domain_error(t, e.val) : rethrow()
    end
    bad = findfirst(i -> isfinite(xn[i]) && !isfinite(x̂n[i]), eachindex(xn))
    bad === nothing || _scale_domain_error(t, xn[bad])
    return x̂n
end
apply_scale_inverse(::Nothing, x̂n) = x̂n
apply_scale_inverse(t::Pair, x̂n) = Makie.inverse_transform(last(t)).(x̂n)

struct ScaleDomainError <: Exception
    forward::Any
    value::Any
    analysis::Union{Nothing, Symbol}
    channel::Union{Nothing, Symbol}
end
ScaleDomainError(forward, value) = ScaleDomainError(forward, value, nothing, nothing)

function Base.showerror(io::IO, e::ScaleDomainError)
    on_channel = e.channel === nothing ? "" : " set for channel `$(e.channel)`"
    fit_by = e.analysis === nothing ? "Analyses fit" : "`$(e.analysis)` fits"
    hint = e.channel === nothing ? "a display-only axis scale attribute (e.g. `axis = (; yscale = log10)`)" :
        "`axis = (; $(e.channel)scale = $(e.forward))`"
    return print(
        io,
        "The scale function `$(e.forward)`$on_channel is not finite at the data value `$(e.value)`. ",
        "$fit_by in transformed scale space, so every value mapped onto a scale-transformed channel must lie in the function's domain (e.g. strictly positive for `log`). ",
        "Filter the offending rows, or use $hint instead, which transforms only the display and leaves the analysis in data space.",
    )
end

_scale_domain_error(t::Pair, value) = throw(ScaleDomainError(last(t), value, nothing, first(t)))

to_transformed_numerical(v, t) = apply_scale_forward(t, to_unitless_numerical(v))
from_transformed_numerical(v̂, ref, t) = from_unitless_numerical(apply_scale_inverse(t, v̂), ref)

to_transformed_nested(::Nothing, v) = map(to_unitless_numerical, v)
to_transformed_nested(t::Pair, v) = map(g -> apply_scale_forward(t, to_unitless_numerical(g)), v)

# Rescaling methods that do not depend on context
elementwise_rescale(value::Union{TimeType, Period}) = datetime2float(value)
elementwise_rescale(value::Verbatim) = value[]
elementwise_rescale(::Missing) = missing

# TODO: these maps could, like the one in early processing, also turn subgroup vectors into Vector{Missing}
# if there were only missings, breaking some plotting scenarios due to downstream Makie failures to convert,
# this way we at least pass through data that doesn't look like it should be rescaled, also saving some memory,
# which keeps the annoying behavior for those types but can't really be avoided easily
contextfree_rescale(values::AbstractArray{<:Union{TimeType, Period, Missing}}) = map(elementwise_rescale, values)
contextfree_rescale(values::AbstractArray) = values

# `Verbatim` values stay wrapped through `contextfree_rescale` so that scale resolution can tell them apart
# from data of the same channel that does belong to a scale, they are unwrapped when entries are built
is_verbatim(values::AbstractArray) = eltype(values) !== Missing && nonmissingtype(eltype(values)) <: Verbatim
is_verbatim(_) = false

unwrap_verbatim(v::Verbatim) = v[]
unwrap_verbatim(values) = is_verbatim(values) ? map(elementwise_rescale, values) : values

rescale(values, ::Nothing; allow_continuous = true) = values

function rescale(values, c::CategoricalScale; allow_continuous = true)
    # Do not rescale continuous data with categorical scale
    if allow_continuous && scientific_eltype(values) !== categorical
        # this can be useful to allow plotting values in between categories, but should be used carefully, more like an escape hatch really
        return values
    end
    idxs = indexin(values, datavalues(c))
    for (i, idx) in zip(eachindex(values), idxs)
        if idx === nothing
            error("Value $(values[i]) was not found in categorical scale with datavalues $(datavalues(c))")
        end
    end
    return map(identity, plotvalues(c)[idxs])
end

_isempty(s::AbstractString) = isempty(s)
_isempty(r::Makie.RichText) = all(_isempty, r.children)

Base.length(c::CategoricalScale) = length(datavalues(c))

function mergelabels(label1, label2)
    return if isnothing(label1) || isnothing(label2)
        nothing
    elseif isequal(label1, label2)
        label1
    elseif _isempty(label1)
        label2
    elseif _isempty(label2)
        label1
    else
        nothing
    end
end

function mergescales(c1::CategoricalScale, c2::CategoricalScale)
    # "possibly" because presorted data should where c2 contains something c1 doesn't should just be appended, there's no meaningful
    # sort order between two disjoint sets of data which are supposed to be kept in their intrinsic order
    data = possibly_mergesorted(c1.data, c2.data)
    plot = assert_equal(c1.plot, c2.plot)
    label = mergelabels(c1.label, c2.label)
    same_settings(c1.settings, c2.settings) || error("Expected the settings of merging categorical scales to match, got $(c1.settings) and $(c2.settings)")
    if c1.channel != c2.channel
        error("Expected channel types of merging categorical scales to match, got $(c1.channel) and $(c2.channel)")
    end
    return CategoricalScale(data, plot, label, c1.settings, c1.channel)
end

struct ExtendExtremaError <: Exception
    e1
    e2
    msg::String
end

function mergescales(c1::ContinuousScale, c2::ContinuousScale)
    c1.force && c2.force && assert_equal(c1.extrema, c2.extrema)
    i = findfirst((c1.force, c2.force))
    force = !isnothing(i)
    extrema = if force
        (c1.extrema, c2.extrema)[i]
    else
        result = try
            extend_extrema(c1.extrema, c2.extrema)
        catch err
            throw(ExtendExtremaError(c1.extrema, c2.extrema, sprint(Base.showerror, err)))
        end
        result
    end
    label = mergelabels(c1.label, c2.label)
    same_settings(c1.settings, c2.settings) || error("Expected the settings of merging continuous scales to match, got $(c1.settings) and $(c2.settings)")
    return ContinuousScale(extrema, label, force, c1.settings)
end

# Logic to create ticks from a scale
# Should take current tick to incorporate information
function ticks(scale::CategoricalScale)
    labels = datalabels(scale)
    plotvals = plotvalues(scale)
    positions = if !isempty(plotvals) && all(value -> value isa Real, plotvals)
        map(identity, plotvals)
    else
        axes(labels, 1)
    end
    return (positions, labels)
end

function ticks(scale::ContinuousScale)
    _ticks = scale.settings[:ticks]
    _fmt = scale.settings[:tickformat]
    if scale.extrema isa NTuple{2, TimeType}
        T = typeof(first(scale.extrema))
        if _ticks isa Tuple{AbstractVector{<:TimeType}, AbstractVector}
            return (map(datetime2float, first(_ticks)), last(_ticks))
        elseif _ticks === nothing
            return DateTicksWrapper{T}(Makie.automatic, _fmt)
        elseif _ticks isa AbstractVector{<:TimeType}
            return DateTicksWrapper{T}(collect(_ticks), _fmt)
        else
            return DateTicksWrapper{T}(_ticks, _fmt)
        end
    end
    return _ticks === nothing ? ticks(scale.extrema) : _ticks
end

ticks((min, max)::NTuple{2, Any}) = automatic

struct DateTicksWrapper{T <: TimeType, Ticks, Format}
    ticks::Ticks
    format::Format
end

DateTicksWrapper{T}(ticks, format = Makie.automatic) where {T <: TimeType} =
    DateTicksWrapper{T, typeof(ticks), typeof(format)}(ticks, format)

const DATETIME_EPOCH = DateTime(2020, 01, 01)

function float_to_datetime(vmin, vmax)
    vmin_dt = DATETIME_EPOCH + Millisecond(round(Int64, vmin))
    vmax_dt = DATETIME_EPOCH + Millisecond(round(Int64, vmax))
    return vmin_dt, vmax_dt
end

function float_to_time(vmin, vmax)
    # `Time` arithmetic wraps modulo 24h, so a slightly-negative `vmin` (from axis
    # padding) would silently flip the range. There can be no Time before midnight or
    # after the end of the day; clamp so Makie's native Time tick finder is asked a
    # sensible question.
    day_ms = 24 * 3_600_000 - 1
    vmin_t = Time(0) + Millisecond(clamp(round(Int64, vmin), 0, day_ms))
    vmax_t = Time(0) + Millisecond(clamp(round(Int64, vmax), 0, day_ms))
    return vmin_t, vmax_t
end

_format_time_ticks(fmt::AbstractString, vals) = String[Dates.format(v, fmt) for v in vals]
_format_time_ticks(fmt::Dates.DateFormat, vals) = String[Dates.format(v, fmt) for v in vals]
function _format_time_ticks(fmt::Function, vals)
    try
        out = fmt(vals)
        out isa AbstractVector && length(out) == length(vals) && return String[string(x) for x in out]
    catch err
        err isa MethodError || rethrow()
    end
    return String[string(fmt(v)) for v in vals]
end

function _date_ticks_and_labels(::Type{T}, t::DateTicksWrapper{T}, scale, formatter, vmin_t, vmax_t) where {T <: TimeType}
    fmt = t.format !== Makie.automatic ? t.format : formatter
    if t.ticks isa AbstractVector{<:TimeType}
        vals = t.ticks
        labels = fmt === Makie.automatic ? string.(vals) : _format_time_ticks(fmt, vals)
        return vals, labels
    end
    vals, default_labels = Makie.get_ticks(t.ticks, scale, Makie.automatic, vmin_t, vmax_t)
    typed_vals = T === Date ? Date.(vals) : vals
    labels = fmt === Makie.automatic ? default_labels : _format_time_ticks(fmt, typed_vals)
    return vals, labels
end

function Makie.get_ticks(t::DateTicksWrapper{T}, scale, formatter, vmin, vmax) where {T <: Union{DateTime, Date}}
    vmin_dt, vmax_dt = float_to_datetime(vmin, vmax)
    vals, labels = _date_ticks_and_labels(T, t, scale, formatter, vmin_dt, vmax_dt)
    return map(datetime2float, vals), labels
end

function Makie.get_ticks(t::DateTicksWrapper{Time}, scale, formatter, vmin, vmax)
    vmin_t, vmax_t = float_to_time(vmin, vmax)
    vals, labels = _date_ticks_and_labels(Time, t, scale, formatter, vmin_t, vmax_t)
    return map(datetime2float, vals), labels
end

function ticks(::NTuple{2, T}) where {T <: TimeType}
    return DateTicksWrapper{T}(Makie.automatic)
end

abstract type ScientificType end
struct Categorical <: ScientificType end
struct Continuous <: ScientificType end
struct Geometrical <: ScientificType end
const categorical = Categorical()
const continuous = Continuous()
const geometrical = Geometrical()
const Normal = Union{Categorical, Continuous}

# Whether a package for maps reads shapes as values of this type. The extension for GeoInterface.jl
# answers this for each type.
is_map_shape(::Any) = false

"""
    scientific_type(T::Type)

Determine whether `T` represents a continuous, geometrical, or categorical variable.
"""
function scientific_type(::Type{T}) where {T}
    T === Missing && return categorical
    NT = nonmissingtype(T)
    NT <: Bool && return categorical
    NT <: Union{Number, TimeType} && return continuous
    NT <: Verbatim && return geometrical
    NT <: Union{Makie.StaticVector, Point, AbstractGeometry} && return geometrical
    NT <: AbstractArray && eltype(NT) <: Union{Point, AbstractGeometry} && return geometrical
    is_map_shape(NT) && return geometrical
    return categorical
end

"""
    scientific_eltype(v)

Determine whether `v` should be treated as a continuous, geometrical, or categorical array.
"""
scientific_eltype(v::AbstractArray) = scientific_type(eltype(v))

# TODO: Needed for pregrouped data, but ideally should be removed.
scientific_eltype(::Any) = categorical

iscategoricalcontainer(u) = any(el -> scientific_eltype(el) === categorical, u)
iscontinuous(u) = scientific_eltype(u) === continuous

extend_extrema((l1, u1), (l2, u2)) = promote(min(l1, l2), max(u1, u2))

# The smallest and largest finite value of `v`, leaving out `missing`.
function extrema_finite(v::AbstractArray)
    T = nonmissingtype(eltype(v))
    low, high = typemax(T), typemin(T)
    for value in v
        (value === missing || !isfinite(value)) && continue
        low, high = extend_extrema((low, high), (value, value))
    end
    return low, high
end

push_different!(v, val) = (!isempty(v) && isequal(last(v), val) || push!(v, val); v)

natural_lt(x, y) = isless(x, y)
natural_lt(x::AbstractString, y::AbstractString) = NaturalSort.natural(x, y)

# the below `natural_lt`s are copying Julia's `isless` implementation
natural_lt(::Tuple{}, ::Tuple{}) = false
natural_lt(::Tuple{}, ::Tuple) = true
natural_lt(::Tuple, ::Tuple{}) = false

# """
#     natural_lt(t1::Tuple, t2::Tuple)

# Return `true` when `t1` is less than `t2` in lexicographic order.
# """
function natural_lt(t1::Tuple, t2::Tuple)
    a, b = t1[1], t2[1]
    return natural_lt(a, b) || (isequal(a, b) && natural_lt(tail(t1), tail(t2)))
end

function mergesorted(v1, v2)
    issorted(v1; lt = natural_lt) && issorted(v2; lt = natural_lt) || throw(ArgumentError("Arguments must be sorted"))
    T = promote_type(eltype(v1), eltype(v2))
    v = sizehint!(T[], length(v1) + length(v2))
    i1, i2 = 1, 1
    while i2 ≤ length(v2)
        while i1 ≤ length(v1) && natural_lt(v1[i1], v2[i2])
            push_different!(v, v1[i1])
            i1 += 1
        end
        push_different!(v, v2[i2])
        i2 += 1
    end
    while i1 ≤ length(v1)
        push_different!(v, v1[i1])
        i1 += 1
    end
    return v
end

possibly_mergesorted(v1, v2) = mergesorted(v1, v2)

function possibly_mergesorted(v1::AbstractVector{<:Presorted{T}}, v2::AbstractVector{<:Presorted}) where {T}
    set = Set{T}()
    for el in v1
        push!(set, el.x)
    end
    v = copy(v1)
    for el in v2
        el.x in set || push!(v, el)
    end
    return v
end
