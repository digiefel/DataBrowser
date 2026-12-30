# Automatic channel mapping from Makie plot types and their attributes.

using Makie: Makie, ABLines, Annotation, Arrows2D, Band, BarPlot, BoxPlot, Contour, Contourf, CrossBar, Density, ECDFPlot, Errorbars, Heatmap, Hexbin, Hist, HLines, HSpan, Lines, LineSegments, MeshScatter, Plot, Poly, RainClouds, Rangebars, Scatter, ScatterLines, Stairs, Stem, Surface, Violin, VLines, VSpan, Wireframe

## Names of arguments

"""
    signatures(plottype)

The arguments that `plottype` takes, by name, in the order Makie takes them: one vector of names for
each form of the plot type. `Scatter` takes `y`, `x` and `y`, or `x`, `y` and `z`, as `scatter(ys)`,
`scatter(xs, ys)` and `scatter(xs, ys, zs)` do. A plot type without names, `nothing`, takes its
arguments by place only.
"""
signatures(::Type{<:Plot}) = nothing
# Julia can not tell which method of `signatures` a plot type reaches, so the code that calls it asserts this type.
const Forms = Union{Nothing, Vector{Vector{Symbol}}}
const POINT_SIGNATURES = [[:y], [:x, :y], [:x, :y, :z]]
const PointPlot = Union{Scatter, Lines, ScatterLines, Stairs, Stem, Makie.Text, LineSegments, MeshScatter}
signatures(::Type{<:PointPlot}) = POINT_SIGNATURES
signatures(::Type{<:Union{Violin, BoxPlot, RainClouds, Hexbin}}) = [[:x, :y]]
signatures(::Type{<:BarPlot}) = [[:x, :y]]
signatures(::Type{<:Union{Hist, Density}}) = [[:x], [:y]]
signatures(::Type{<:ECDFPlot}) = [[:x]]
signatures(::Type{<:Band}) = [[:x, :lower, :upper]]
signatures(::Type{<:Errorbars}) = [[:x, :y, :error], [:x, :y, :low, :high]]
signatures(::Type{<:Rangebars}) = [[:x, :low, :high]]
signatures(::Type{<:CrossBar}) = [[:x, :y, :low, :high]]
signatures(::Type{<:Arrows2D}) = [[:x, :y, :u, :v]]
signatures(::Type{<:Union{Heatmap, Contour, Contourf}}) = [[:x, :y, :values]]
signatures(::Type{<:Union{Surface, Wireframe}}) = [[:x, :y, :z]]
signatures(::Type{<:Union{HSpan, VSpan}}) = [[:low, :high]]
signatures(::Type{<:HLines}) = [[:y]]
signatures(::Type{<:VLines}) = [[:x]]
signatures(::Type{<:ABLines}) = [[:intercept, :slope]]
signatures(::Type{<:Poly}) = [[:shape], [:x, :y]]

"""
    argument_names(plottype)

The names of all the arguments of `plottype`, in any of its forms; empty for a plot type that takes
its arguments by place only.
"""
argument_names(plottype::Type{<:Plot}) = _names(signatures(plottype)::Forms)
_names(::Nothing) = Symbol[]
_names(forms::Vector{Vector{Symbol}}) = unique(Iterators.flatten(forms))

# Attributes that a form implies: values of y alone draw a histogram against the vertical axis.
form_attributes(::Type{<:Plot}, form) = (;)
form_attributes(::Type{<:Hist}, form) = form == [:y] ? (; direction = :x) : (;)
form_attributes(::Type{<:Density}, form) = form == [:y] ? (; direction = :y) : (;)

function mandatory_attributes(T::Type{<:Plot})
    attrs = Makie.attribute_names(T)
    pairs = Pair{Symbol,Any}[]
    if T <: Union{BarPlot, Rangebars, Errorbars, Hist}
        push!(pairs, :direction => :y)
    elseif T <: Union{Density, Band}
        push!(pairs, :direction => :x)
    elseif T <: Union{Violin, RainClouds, BoxPlot, CrossBar}
        push!(pairs, :orientation => :vertical)
    elseif T === Contour
        push!(pairs, :colormap => [Makie.current_default_theme()[:linecolor][]])
    elseif T === Annotation
        push!(pairs, :labelspace => :relative_pixel)
    end
    return Dict{Symbol,Any}(pairs)
end

# Whether a plot of the type `T` has the attribute, or takes the argument or the role, `key`. Makie knows no attributes of some plot types,
# which then take any.
function takes_setting(T::Type{<:Plot}, key::Symbol)::Bool
    names = Makie.attribute_names(T)
    (names === nothing || key in names || key in Makie.attribute_name_allowlist()) && return true
    ## `y2` is the `y` of a second axis.
    return hardcoded_mapping(key) !== nothing || something(numbered(key), (nothing, key))[2] in argument_names(T)
end
takes_setting(::Nothing, key::Symbol) = true

function channel_mapping end

function positional_scientific_types(p::ProcessedLayer)::Vector{ScientificType}
    return ScientificType[pos isa AbstractArray{<:AbstractArray} ? scientific_type(eltype(eltype(pos))) : scientific_eltype(pos)
        for pos in p.positional]
end

channel_mapping(p::ProcessedLayer) = channel_mapping(p.plottype, p.attributes, positional_scientific_types(p))::ChannelMapping

function channel_mapping(plottype, attributes, scitypes::Vector{ScientificType})::ChannelMapping
    mapping = channel_mapping(plottype, scitypes...)
    for (key, value) in pairs(mapping)
        if value isa Pair
            attrkey, dict = value
            if !haskey(attributes, attrkey)
                error("Channel mapping lookup for $plottype failed with key $(repr(key)), could not find $(repr(attrkey)) in plot attributes.")
            end
            attrvalue = attributes[attrkey]
            if !haskey(dict, attrvalue)
                error("Channel mapping lookup for $plottype failed with key $(repr(key)), no entry for attribute $(repr(attrkey)) with value $(repr(attrvalue)). Existing variants are $(dict)")
            end
            channel = dict[attrvalue]
            mapping[key] = channel
        end
    end
    return mapping
end

function pointlike_positionals(N::Int)
    1 <= N <= 3 || error("Point-like plot types take 1 to 3 positional arguments, got $N")
    return N == 1 ? [1 => :y] : N == 2 ? [1 => :x, 2 => :y] : [1 => :x, 2 => :y, 3 => :z]
end

# Named Makie attributes that map to Grafico channels across plot types.
const ATTRIBUTE_AESTHETICS = Pair{Symbol,Any}[
    :color => :color,
    :strokecolor => :color,
    :textcolor => :color,
    :background_color => :color,
    :text_color => :color,
    :whiskercolor => :color,
    :mediancolor => :color,
    :stemcolor => :color,
    :trunkcolor => :color,
    :marker => :marker,
    :markersize => :markersize,
    :linestyle => :linestyle,
    :stemlinestyle => :linestyle,
    :trunklinestyle => :linestyle,
    :linewidth => :linewidth,
    :whiskerwidth => :linewidth,
    :medianlinewidth => :linewidth,
    :trunkwidth => :linewidth,
    :rotation => :rotation,
    :stack => :stack,
    :side => :side,
]

function plot_attribute_channels(T::Type{<:Plot})
    T === Surface && return Pair{Any,Any}[]
    attrs = Makie.attribute_names(T)
    pairs = Pair{Any,Any}[attr => channel for (attr, channel) in ATTRIBUTE_AESTHETICS if attr in attrs]
    if T === BarPlot
        push!(pairs,
            :width => (:direction => Dict{Symbol, Symbol}([:y => :deltax, :x => :deltay])),
            :dodge => (:direction => Dict{Symbol, Symbol}([:y => :dodge_x, :x => :dodge_y])),
            :fillto => (:direction => Dict{Symbol, Symbol}([:y => :y, :x => :x])),
        )
    elseif :dodge in attrs
        if :orientation in attrs
            push!(pairs, :dodge => (:orientation => Dict{Symbol, Symbol}([:horizontal => :dodge_y, :vertical => :dodge_x])))
        elseif :direction in attrs
            push!(pairs, :dodge => (:direction => Dict{Symbol, Symbol}([:y => :dodge_x, :x => :dodge_y])))
        else
            push!(pairs, :dodge => :dodge_x)
        end
    end
    return pairs
end

# The channel of each argument. A plot type that takes its arguments by place only, or a geometry,
# such as the shape of `Poly`, has no scale for them.
positional_channels(::Type{<:Plot}, args::ScientificType...) = [i => :placeholder for i in eachindex(args)]
positional_channels(::Type{<:Union{PointPlot, Poly, Hexbin, Surface, Wireframe}}, args::Normal...) = pointlike_positionals(length(args))

positional_channels(::Type{BarPlot}, ::Normal) =
    [1 => (:direction => Dict{Symbol, Symbol}([:y => :y, :x => :x]))]
positional_channels(::Type{BarPlot}, ::Normal, ::Normal) = [
    1 => (:direction => Dict{Symbol, Symbol}([:y => :x, :x => :y])),
    2 => (:direction => Dict{Symbol, Symbol}([:y => :y, :x => :x])),
]

positional_channels(::Type{<:Union{Violin, RainClouds, BoxPlot}}, ::Normal, ::Normal) = [
    1 => (:orientation => Dict{Symbol, Symbol}([:horizontal => :y, :vertical => :x])),
    2 => (:orientation => Dict{Symbol, Symbol}([:horizontal => :x, :vertical => :y])),
]

positional_channels(::Type{CrossBar}, ::Normal, ::Normal, ::Normal, ::Normal) = [
    1 => (:orientation => Dict{Symbol, Symbol}([:horizontal => :y, :vertical => :x])),
    2 => (:orientation => Dict{Symbol, Symbol}([:horizontal => :x, :vertical => :y])),
    3 => (:orientation => Dict{Symbol, Symbol}([:horizontal => :x, :vertical => :y])),
    4 => (:orientation => Dict{Symbol, Symbol}([:horizontal => :x, :vertical => :y])),
]

positional_channels(::Type{HLines}, ::Normal) = [1 => :y]
positional_channels(::Type{VLines}, ::Normal) = [1 => :x]
positional_channels(::Type{HSpan}, ::Normal, ::Normal) = [1 => :y, 2 => :y]
positional_channels(::Type{VSpan}, ::Normal, ::Normal) = [1 => :x, 2 => :x]
positional_channels(::Type{Heatmap}, ::Normal, ::Normal, ::Normal) = [1 => :x, 2 => :y, 3 => :color]

positional_channels(::Type{Rangebars}, ::Normal, ::Normal, ::Normal) = [
    1 => (:direction => Dict{Symbol, Symbol}([:x => :y, :y => :x])),
    2 => (:direction => Dict{Symbol, Symbol}([:x => :x, :y => :y])),
    3 => (:direction => Dict{Symbol, Symbol}([:x => :x, :y => :y])),
]

positional_channels(::Type{Errorbars}, ::Normal, ::Normal, ::Normal) = [
    1 => :x,
    2 => :y,
    3 => (:direction => Dict{Symbol, Symbol}([:x => :deltax, :y => :deltay])),
]
positional_channels(::Type{Errorbars}, ::Normal, ::Normal, ::Normal, ::Normal) = [
    1 => :x,
    2 => :y,
    3 => (:direction => Dict{Symbol, Symbol}([:x => :deltax, :y => :deltay])),
    4 => (:direction => Dict{Symbol, Symbol}([:x => :deltax, :y => :deltay])),
]

positional_channels(::Type{<:Union{Contour, Contourf}}, ::Normal, ::Normal, ::Normal) = [1 => :x, 2 => :y, 3 => :contourcolor]
positional_channels(::Type{Arrows2D}, ::Normal, ::Normal, ::Normal, ::Normal) = [1 => :x, 2 => :y, 3 => :deltax, 4 => :deltay]
positional_channels(::Type{Band}, ::Normal, ::Normal, ::Normal) = [
    1 => (:direction => Dict{Symbol, Symbol}([:x => :x, :y => :y])),
    2 => (:direction => Dict{Symbol, Symbol}([:x => :y, :y => :x])),
    3 => (:direction => Dict{Symbol, Symbol}([:x => :y, :y => :x])),
]

positional_channels(::Type{ABLines}, ::Normal, ::Normal) = [1 => :intercept, 2 => :slope]
positional_channels(::Type{Density}, ::Normal) = [1 => (:direction => Dict{Symbol, Symbol}([:x => :x, :y => :y]))]
positional_channels(::Type{ECDFPlot}, ::Normal) = [1 => :x]
positional_channels(::Type{Hist}, ::Normal) = [1 => (:direction => Dict{Symbol, Symbol}([:y => :x, :x => :y]))]

positional_channels(::Type{Annotation}, ::Normal, ::Normal) = [1 => :x, 2 => :y]
positional_channels(::Type{Annotation}, ::Normal, ::Normal, ::Normal, ::Normal) = [
    1 => (:labelspace => Dict{Symbol, Symbol}([:data => :x, :relative_pixel => :offsetx])),
    2 => (:labelspace => Dict{Symbol, Symbol}([:data => :y, :relative_pixel => :offsety])),
    3 => :x,
    4 => :y,
]

function channel_mapping(T::Type{<:Plot}, scitypes::ScientificType...)::OrderedDict{Union{Int, Symbol}, Any}
    return OrderedDict{Union{Int, Symbol}, Any}([positional_channels(T, scitypes...)..., plot_attribute_channels(T)...])
end


"""
    show_channels(T::Type{<:Makie.Plot})

Print the positional and named channel mappings inferred for Makie plot type `T`.
"""
show_channels(T::Type{<:Makie.Plot}) = show_channels(stdout, T)

function show_channels(io::IO, T::Type{<:Makie.Plot})
    println(io, "Channels of `$(Makie.plotsym(T))` (attributes from `Makie.attribute_names($T)`):")
    describe(value::Pair) = string("depends on ", value[1], ": ", join(("$k → $v" for (k, v) in pairs(value[2])), ", "))
    describe(value) = string(value)
    forms = something(signatures(T)::Forms, Vector{Symbol}[])
    isempty(forms) && println(io, "\nTakes its arguments by place, through no scale.")
    for form in forms
        dict = channel_mapping(T, ntuple(_ -> Continuous(), length(form))...)
        println(io)
        printstyled(io, "With the arguments ", join(form, ", "), ":\n"; bold=true)
        for (key, value) in pairs(dict)
            println(io, " - ", key isa Integer ? form[key] : key, " → ", describe(value))
        end
    end
    return nothing
end
