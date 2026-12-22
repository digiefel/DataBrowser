using Base: tail
using Dates: Dates, Date, DateTime, Millisecond, Period, Time, TimeType
using Dictionaries: Dictionary
using GeometryBasics: AbstractGeometry
using GeoInterface: isgeometry
using Makie: Makie, Automatic, Point, RGBAf, WilkinsonTicks, automatic, cgrad
using PlotUtils: AbstractColorList
import Accessors
import NaturalSort

## Channels

# A *channel* is a kind of visual quantity that a mapped column can drive, such as the x position or
# the colour. Each channel has its own scale, which turns data values into values Makie draws.
# Every channel type ends in `Channel`; the name without that suffix is the key of its scale in
# `scales(...)`, for example `Color` for `ColorChannel`.
#
# The channels that a field of a mark can take are also wrappers of a value, so that the type of a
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
Makie.to_color(c::ColorChannel) = c.value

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

struct DeltaZChannel end
struct WrapChannel end
struct RowChannel end
struct ColChannel end
struct GroupChannel end
struct DodgeXChannel end
struct DodgeYChannel end
struct StackChannel end
struct LineWidthChannel end
# The rotation of each marker or text, in radians. Its default scale passes numbers unchanged.
struct RotationChannel end

# all these plot specific ones seem kind of unnecessary, but not sure what to do with them yet,
# maybe channels that completely avoid scales
struct ViolinSideChannel end
struct ContourColorChannel end # this is just so the third contour argument doesn't conflict with other things for now, it's complex to handle in its interplay with `color` and `levels`
struct PlaceholderChannel end # choropleth for example takes as first arg only geometries which avoid scales, but for now we still have to give a channel to 1, so this can serve for that purpose
struct ABInterceptChannel end
struct ABSlopeChannel end
struct AnnotationOffsetXChannel end
struct AnnotationOffsetYChannel end

const VisualChannel = Union{
    XChannel, YChannel, ZChannel, DeltaXChannel, DeltaYChannel, DeltaZChannel, WrapChannel, RowChannel,
    ColChannel, GroupChannel, ColorChannel, MarkerChannel, SizeChannel, DodgeXChannel, DodgeYChannel,
    StackChannel, LineStyleChannel, LineWidthChannel, RotationChannel, ViolinSideChannel, ContourColorChannel,
    PlaceholderChannel, ABInterceptChannel, ABSlopeChannel, AnnotationOffsetXChannel, AnnotationOffsetYChannel}

"""
    scale_key(channel::Type)

Return the internal scale key for `channel` (its type name without the `Channel` suffix, e.g.
`:Color` for `ColorChannel`). User-facing scale configuration uses lowercase role names in
[`Scales`](@ref).
"""
scale_key(channel::Type{<:VisualChannel}) = Symbol(chopsuffix(string(nameof(channel)), "Channel"))

struct Scales
    dict::Dictionary{Symbol, Dictionary{Symbol, Any}}
end

const _USER_SCALE_ROLES = Dict(
    :color => :Color,
    :marker => :Marker,
    :linestyle => :LineStyle,
    :markersize => :Size,
    :size => :Size,
    :linewidth => :LineWidth,
)

const _DISALLOWED_SCALE_ROLES = Dict(
    :x => "Axes",
    :y => "Axes",
    :z => "Axes",
    :col => "Layout",
    :row => "Layout",
    :wrap => "Layout",
)

function _normalize_scale_value(kw::Symbol, value)
    if value isa NamedTuple || value isa AbstractDict || value isa Dictionary
        return _kwdict(value, kw)
    elseif kw in (:size, :markersize, :linewidth)
        return Dictionary{Symbol, Any}([:range], Any[value])
    else
        return Dictionary{Symbol, Any}([:palette], Any[value])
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
- `legend`: Legend-specific overrides for this role (e.g. `(; titlevisible = false)`).

Axis settings (`x`, `y`, `y2`, `z`, ...) belong in [`Axes`](@ref), and facet grid settings
(`col`, `row`, `wrap`) belong in [`Layout`](@ref).
"""
function Scales(; kwargs...)
    dict = Dictionary{Symbol, Dictionary{Symbol, Any}}()
    for (kw, value) in pairs(kwargs)
        if haskey(_DISALLOWED_SCALE_ROLES, kw)
            owner = _DISALLOWED_SCALE_ROLES[kw]
            throw(ArgumentError("Set `$kw` on $owner(...), not Scales(...)."))
        end
        haskey(_USER_SCALE_ROLES, kw) || throw(ArgumentError(
            "Scales does not recognize `$kw`; it takes $(join(sort(collect(keys(_USER_SCALE_ROLES))), ", ")). " *
            "To give a layer a scale of its own, multiply it by its own Scales and add it to the others."))
        insert!(dict, kw, _normalize_scale_value(kw, value))
    end
    return Scales(dict)
end

# Internal constructor accepting raw channel keys (`:X`, `:Y`, `:Color`, `:Wrap`, ...).
function _internal_scales(; kwargs...)
    dict = Dictionary{Symbol, Dictionary{Symbol, Any}}()
    for (kw, value) in pairs(kwargs)
        insert!(dict, kw, _kwdict(value, kw))
    end
    return Scales(dict)
end

## Categorical Scales

mutable struct Cycler{K, V}
    keys::Vector{K}
    values::Vector{V}
    defaults::Vector{Any}
    idx::Int
end

function Cycler(p)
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

abstract type CategoricalChannelProps end
struct CategoricalScaleProps
    channelprops::CategoricalChannelProps
    label # nothing or any type workable as a label
    legend::Bool
    hide_unused_legend::Bool
    categories::Union{Nothing, Function, Vector}
    palette # nothing or any type workable as a palette
    dim_labels::Union{Nothing, Dict{DimsIndex, Any}} # labels for dims selectors, indexed by DimsIndex
end

function Base.:(==)(a::CategoricalScaleProps, b::CategoricalScaleProps)
    return a.channelprops == b.channelprops &&
        a.label == b.label &&
        a.legend == b.legend &&
        a.hide_unused_legend == b.hide_unused_legend &&
        a.categories == b.categories &&
        a.palette == b.palette # &&
    # TODO: currently this fails with rich text, need to wait for equality implementation in Makie before adding this back, it's just a guard rail anyway so disabling this field for now
    # a.dim_labels == b.dim_labels
end

struct EmptyCategoricalProps <: CategoricalChannelProps end

categorical_channel_props_type(::Type{<:VisualChannel}) = EmptyCategoricalProps

categorical_channel_props(type::Type{<:VisualChannel}, props_dict::Dictionary{Symbol, Any}) = channel_props(Val(:categorical), type, props_dict)

const _CATEGORICAL_COMMON_SCALE_KEYS = (:legend, :show_labels, :hide_unused_legend, :label, :title, :labels, :categories, :palette, :colormap, :dim_labels)
const _CONTINUOUS_COMMON_SCALE_KEYS = (:legend, :label, :title, :labels, :unit, :palette, :range)

function _inactive_kind_scale_keys(::Val{:categorical}, type::Type{<:VisualChannel})
    return (_CONTINUOUS_COMMON_SCALE_KEYS..., fieldnames(continuous_channel_props_type(type))...)
end
function _inactive_kind_scale_keys(::Val{:continuous}, type::Type{<:VisualChannel})
    return (_CATEGORICAL_COMMON_SCALE_KEYS..., fieldnames(categorical_channel_props_type(type))...)
end

function channel_props(kind::Val, type::Type{<:VisualChannel}, props_dict::Dictionary{Symbol, Any})
    f_T(::Val{:categorical}) = categorical_channel_props_type
    f_T(::Val{:continuous}) = continuous_channel_props_type
    T = f_T(kind)(type)
    valid_fields = fieldnames(T)
    inactive_keys = _inactive_kind_scale_keys(kind, type)
    filtered_pairs = Pair{Symbol, Any}[
        k => v for (k, v) in pairs(props_dict) if (k in valid_fields) || !(k in inactive_keys)
    ]
    local invalid_keys
    try
        return T(; filtered_pairs...)
    catch e
        is_kw_error = @static if isdefined(Core, :kwcall)
            e isa MethodError && e.f === Core.kwcall
        else
            e isa MethodError && endswith(string(e.f), "#kw")
        end
        if is_kw_error
            invalid_keys = setdiff(keys(e.args[1]), fieldnames(T))
        else
            rethrow(e)
        end
    end
    sym(::Val{<:S}) where {S} = S
    throw(ArgumentError("Unknown scale$(length(invalid_keys) == 1 ? "" : "s") attribute $(join((repr(key) for key in invalid_keys), ", ", " and ")) for $(sym(kind)) scale with channel $type. $(isempty(fieldnames(T)) ? "$T does not accept any attributes." : "Available attributes for $T are $(join((repr(key) for key in fieldnames(T)), ", ", " and ")).")"))
end

struct CategoricalScale{S, T}
    data::S
    plot::T
    label::Union{AbstractString, Nothing}
    props::CategoricalScaleProps
    channel::Type{<:VisualChannel}
end

function _pop!(d::Dictionary, key, default)
    return if haskey(d, key)
        val = d[key]
        delete!(d, key)
        val
    else
        default
    end
end

# delete! on a `copy`ed dict modifies original
_dictcopy(dict::T) where {T <: Dictionary} = T(copy(keys(dict)), copy(values(dict)))

function CategoricalScaleProps(channeltype::Type{<:VisualChannel}, props::Dictionary)
    props_copy = _dictcopy(props)
    if channeltype <: Union{RowChannel, ColChannel, WrapChannel}
        if haskey(props_copy, :show_labels) && haskey(props_copy, :legend)
            error("Found `show_labels` and `legend` keyword for the $channeltype scale, these are aliases and may not be set at the same time. Use of `legend` is suggested for consistency with other scales.")
        elseif haskey(props_copy, :show_labels)
            legend = props_copy[:show_labels]
            delete!(props_copy, :show_labels)
        else
            legend = _pop!(props_copy, :legend, true)
        end
    else
        legend = _pop!(props_copy, :legend, true)
    end
    hide_unused_legend = _pop!(props_copy, :hide_unused_legend, false)
    _pop!(props_copy, :labels, nothing)
    title = _pop!(props_copy, :title, nothing)
    label = _pop!(props_copy, :label, title)
    categories = _pop!(props_copy, :categories, nothing)
    palette = _pop!(props_copy, :palette, nothing)
    if channeltype === ColorChannel
        cmap = _pop!(props_copy, :colormap, nothing)
        palette === nothing && (palette = cmap)
    end
    dim_labels = _pop!(props_copy, :dim_labels, nothing)
    channel_props = categorical_channel_props(channeltype, props_copy)
    return CategoricalScaleProps(
        channel_props,
        label,
        legend,
        hide_unused_legend,
        categories,
        palette,
        dim_labels,
    )
end

Base.@kwdef struct DodgeXCategoricalProps <: CategoricalChannelProps
    width::Union{Nothing, Float64} = nothing
end
Base.@kwdef struct DodgeYCategoricalProps <: CategoricalChannelProps
    width::Union{Nothing, Float64} = nothing
end
Base.@kwdef struct ColorCategoricalProps <: CategoricalChannelProps
    colorbar::Union{Makie.Automatic, Bool} = Makie.automatic
end

categorical_channel_props_type(::Type{DodgeXChannel}) = DodgeXCategoricalProps
categorical_channel_props_type(::Type{DodgeYChannel}) = DodgeYCategoricalProps
categorical_channel_props_type(::Type{ColorChannel}) = ColorCategoricalProps


function CategoricalScale(channeltype::Type{<:VisualChannel}, data, label::Union{AbstractString, Nothing}, props)
    props_typed = CategoricalScaleProps(channeltype, props)
    return CategoricalScale(data, nothing, label, props_typed, channeltype)
end

category_value(v) = v
category_value(p::Pair) = p[1]
category_label(v) = string(v)
category_label(p::Pair) = p[2]

# Final processing step of a categorical scale
function fitscale(c::CategoricalScale)
    possibly_transformed_data = datavalues(c)
    # this is a bit weird maybe, but we look up the palette for the possibly transformed
    # data and store the normal data again, probably storing the palette is actually not
    # necessary but that can be a later refactor
    palette = get_categorical_palette(c.channel, c.props.palette)
    plot = apply_palette(palette, possibly_transformed_data)
    return CategoricalScale(c.data, plot, c.label, c.props, c.channel)
end

function datavalues(c::CategoricalScale)
    return if c.props.categories === nothing
        c.data
    else
        if c.props.categories isa Function
            catvalues = map(category_value, c.props.categories(c.data))
        else
            catvalues = map(category_value, c.props.categories)
        end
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

to_datalabel(x::AbstractString) = x
to_datalabel(x::Makie.RichText) = x
to_datalabel(x) = string(x)
to_datalabel(s::Sorted) = to_datalabel(s.value)

function datalabels(c::CategoricalScale)
    # If we have dimensional labels for DimsIndex values, use them
    if c.props.dim_labels !== nothing
        dv = datavalues(c)
        return map(dv) do v
            if v isa DimsIndex && haskey(c.props.dim_labels, v)
                # Look up the label for this DimsIndex in the dim_labels dict
                label = c.props.dim_labels[v]
                return to_datalabel(label)
            else
                # Fallback to default string representation
                return to_datalabel(v)
            end
        end
    end

    return if c.props.categories === nothing
        to_datalabel.(datavalues(c))
    elseif c.props.categories isa Function
        map(category_label, c.props.categories(c.data))
    else
        map(category_label, c.props.categories)
    end
end

## Continuous Scales

abstract type ContinuousChannelProps end
struct ContinuousScaleProps
    channelprops::ContinuousChannelProps
    label # nothing or any type workable as a label
    legend::Bool
    unit # nothing or any type workable as a unit
end

is_unit(::Nothing) = true
is_unit(_) = false

function ContinuousScaleProps(channeltype::Type{<:VisualChannel}, props::Dictionary)
    props_copy = _dictcopy(props)
    legend = _pop!(props_copy, :legend, true)
    _pop!(props_copy, :labels, nothing)
    title = _pop!(props_copy, :title, nothing)
    label = _pop!(props_copy, :label, title)
    unit = _pop!(props_copy, :unit, nothing)
    if channeltype === ColorChannel
        pal = _pop!(props_copy, :palette, nothing)
        pal !== nothing && !haskey(props_copy, :colormap) && insert!(props_copy, :colormap, pal)
        rng = _pop!(props_copy, :range, nothing)
        rng !== nothing && !haskey(props_copy, :colorrange) && insert!(props_copy, :colorrange, rng)
    elseif channeltype <: Union{SizeChannel, LineWidthChannel}
        rng = _pop!(props_copy, :range, nothing)
        rng !== nothing && !haskey(props_copy, :sizerange) && insert!(props_copy, :sizerange, rng)
    end
    is_unit(unit) || error("`is_unit` returned false for unit = $unit passed to $channeltype scale.")
    channel_props = continuous_channel_props(channeltype, props_copy)
    return ContinuousScaleProps(
        channel_props,
        label,
        legend,
        unit,
    )
end

struct EmptyContinuousProps <: ContinuousChannelProps end
Base.@kwdef struct ColorContinuousProps <: ContinuousChannelProps
    colormap = nothing
    colorrange = nothing
    scale = nothing
    lowclip = nothing
    highclip = nothing
    nan_color = nothing
end

const _default_markersize_ticks = WilkinsonTicks(5; k_min = 4, k_max = 6)

Base.@kwdef struct SizeContinuousProps <: ContinuousChannelProps
    sizerange::Tuple{Float64, Float64} = (5.0, 20.0)
    ticks = _default_markersize_ticks # if we construct the ticks here, we get mismatching props errors later because WilkinsonTicks(5) != WilkinsonTicks(5)
    tickformat = Makie.automatic
end

Base.@kwdef struct LineWidthContinuousProps <: ContinuousChannelProps
    sizerange::Tuple{Float64, Float64} = (0.5, 5.0)
    ticks = _default_markersize_ticks # if we construct the ticks here, we get mismatching props errors later because WilkinsonTicks(5) != WilkinsonTicks(5)
    tickformat = Makie.automatic
end

Base.@kwdef struct XYZContinuousProps <: ContinuousChannelProps
    scale = identity
    ticks = nothing
    tickformat = Makie.automatic
end

continuous_channel_props_type(::Type{<:VisualChannel}) = EmptyContinuousProps
continuous_channel_props_type(::Type{ColorChannel}) = ColorContinuousProps
continuous_channel_props_type(::Type{SizeChannel}) = SizeContinuousProps
continuous_channel_props_type(::Type{LineWidthChannel}) = LineWidthContinuousProps
continuous_channel_props_type(::Type{<:Union{XChannel, YChannel, ZChannel}}) = XYZContinuousProps

continuous_channel_props(type::Type{<:VisualChannel}, props_dict::Dictionary{Symbol, Any}) = channel_props(Val(:continuous), type, props_dict)

struct ContinuousScale{T}
    extrema::NTuple{2, T}
    label # nothing or some kind of label object
    force::Bool
    props::ContinuousScaleProps
end

ContinuousScale(extrema, label, props; force = false) = ContinuousScale(extrema, label, force, props)

function ContinuousScale(channeltype::Type{<:VisualChannel}, extrema, label, props; force = false)
    props_typed = ContinuousScaleProps(channeltype, props)
    return ContinuousScale(extrema, label, force, props_typed)
end

function append_unit_string(s::String, u::String)
    return s * " [$u]"
end

getunit(c::ContinuousScale) = nothing
# Allow callers that hold a unit-bearing array (rather than a scale) to query its unit
# the same way. Overridden in the Unitful / DynamicQuantities extensions.
getunit(::AbstractVector) = nothing

function unit_string end

dimensionally_compatible(::Nothing, ::Nothing) = true
dimensionally_compatible(_, _) = false

# unit of a ratio channel (e.g. an ABLines slope is unit(YChannel) / unit(XChannel)).
# `/` and `^-1` work for both Unitful's `FreeUnits` and DynamicQuantities' `Quantity`,
# so no extension methods are needed.
divide_units(::Nothing, ::Nothing) = nothing
divide_units(u1, ::Nothing) = u1
divide_units(::Nothing, u2) = u2^-1
divide_units(u1, u2) = u1 / u2

struct DimensionMismatch{X1, X2} <: Exception
    x1::X1
    x2::X2
end

function align_scale_unit(lead::ContinuousScale, follow::ContinuousScale)
    ulead = getunit(lead)
    ufollow = getunit(follow)
    if dimensionally_compatible(ulead, ufollow)
        return Accessors.@set follow.props.unit = ulead
    else
        throw(DimensionMismatch(ulead, ufollow))
    end
end

# align `follow` to the unit of `numerator / denominator`, used for ratio channels
# like an ABLines slope whose unit must equal unit(YChannel) / unit(XChannel).
function align_ratio_unit(numerator::ContinuousScale, denominator::ContinuousScale, follow::ContinuousScale)
    target = divide_units(getunit(numerator), getunit(denominator))
    ufollow = getunit(follow)
    if dimensionally_compatible(target, ufollow)
        return Accessors.@set follow.props.unit = target
    else
        throw(DimensionMismatch(target, ufollow))
    end
end

function getlabel(c::ContinuousScale)
    l = c.props.label === nothing ? something(c.label, "") : c.props.label
    unit = getunit(c)
    unit === nothing && return l
    suffix = unit_string(unit)
    return append_unit_string(l, suffix)
end


function getlabel_with_merged_unit(c::ContinuousScale, unit_from::ContinuousScale)
    l = c.props.label === nothing ? something(c.label, "") : c.props.label
    unit = getunit(unit_from)
    unit === nothing && return l
    suffix = unit_string(unit)
    return append_unit_string(l, suffix)
end

getlabel(c::CategoricalScale) = c.props.label === nothing ? something(c.label, "") : c.props.label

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
    channel::Union{Nothing, Type}
end
ScaleDomainError(forward, value) = ScaleDomainError(forward, value, nothing, nothing)

function Base.showerror(io::IO, e::ScaleDomainError)
    on_channel = e.channel === nothing ? "" : " set for channel `$(channelname(e.channel))`"
    fit_by = e.analysis === nothing ? "Analyses fit" : "`$(e.analysis)` fits"
    hint = e.channel === nothing ? "a display-only axis scale attribute (e.g. `axis = (; yscale = log10)`)" :
        "`axis = (; $(lowercase(channelname(e.channel)))scale = $(e.forward))`"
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
    return plotvalues(c)[idxs]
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
    if c1.props != c2.props
        error("Expected props of merging categorical scales to match, got $(c1.props) and $(c2.props)")
    end
    if c1.channel != c2.channel
        error("Expected channel types of merging categorical scales to match, got $(c1.channel) and $(c2.channel)")
    end
    return CategoricalScale(data, plot, label, c1.props, c1.channel)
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
    if c1.props != c2.props
        error("Expected props of merging continuous scales to match, got $(c1.props) and $(c2.props)")
    end
    return ContinuousScale(extrema, label, force, c1.props)
end

# Logic to create ticks from a scale
# Should take current tick to incorporate information
function ticks(scale::CategoricalScale)
    labels = datalabels(scale)
    plotvals = plotvalues(scale)
    positions = if plotvals isa AbstractVector{<:Real}
        plotvals
    else
        axes(labels, 1)
    end
    return (positions, labels)
end

function ticks(scale::ContinuousScale)
    _ticks = scale.props.channelprops.ticks
    _fmt = scale.props.channelprops.tickformat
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
    isgeometry(NT) && return geometrical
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

function extrema_finite(v::AbstractArray)
    iter = Iterators.filter(isfinite, skipmissing(v))
    init = typemax(eltype(iter)), typemin(eltype(iter))
    return mapreduce(t -> (t, t), extend_extrema, iter; init)
end

push_different!(v, val) = !isempty(v) && isequal(last(v), val) || push!(v, val)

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
