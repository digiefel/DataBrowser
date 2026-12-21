using Dictionaries: Dictionaries
# Marks: a struct whose fields are fixed in `visual` or filled from the mapping, drawn by a method
# of `visual` that returns shapes.

# The mapped values of a mark, which `visual(::Mark)` turns into the layers that draw it.
Makie.@recipe_internal MarkPlot (rows,) begin
    "The type of the mark, a struct of the user."
    mark = Nothing
    "Fields of the mark that no scale changes, by name, given by `mapping` or by `visual`."
    fields = (;)
    visible = true
    inspectable = false
end

Makie.convert_arguments(::Type{<:MarkPlot}, positions::AbstractVector...) = (collect(zip(positions...)),)
Makie.convert_arguments(::Type{<:MarkPlot}, rows::AbstractVector{Tuple{}}) = (rows,)

_rows(fields::NamedTuple) = maximum((length(v) for v in values(fields) if v isa AbstractVector); init = 1)

struct MarkVisual
    mark::Type
    constants::NamedTuple
end

"""
    visual(Mark; fields...)

Draw a *mark*, a struct such as [`CircleMark`](@ref) or one of yours, as a plot type draws:
`mapping(:lon, :lat; r = :magnitude) * visual(CircleMark; color = :tomato)`. Each field of the
struct is fixed here or mapped from a column, as an argument of a plot type is. The positions of the
mapping fill the fields `x` and `y`; a mark without them is placed at the positions of its row. A
setting that is no field, such as `color`, goes to the shapes that draw the mark, where they leave
it unset. Roles named as Makie attributes (`color`, `markersize`, `linewidth`, `linestyle`,
`marker`) go through their scales first, so `color` holds a colour.

A method `Grafico.visual(mark::Mark)` returns the shapes that draw one mark around the origin, such
as `visual(Poly, points; color = :white) + visual(CircleMark; r = mark.size)`. With all its fields
fixed, `visual(Mark; fields...)` is itself such a shape, at `x = 0` and `y = 0` when it has those
fields, and `T`, `U` and `R` move it.

A first field declared as a vector, such as `points::Vector`, takes the values of all the rows of a
group, as `Lines` does; otherwise the mark is drawn once for each row, as `Scatter` draws a marker
for each.
"""
visual(mark::Type; fields...) = transformation(MarkVisual(mark, NamedTuple(fields)))

# A role that no scale changes reaches the mark as it is: a categorical one, which splits the rows
# into groups as any categorical role does, then gives its value to each row of its group.
function (m::MarkVisual)(input::ProcessedLayer)
    unscaled(key) = mark_channel(m.mark, key) === nothing && hardcoded_mapping(key) === nothing
    named = map(pairs(input.named)) do (key, groups)
        unscaled(key) ? map(group -> Verbatim[verbatim(v) for v in group], groups) : groups
    end
    primary = copy(input.primary)
    sizes = _group_sizes(input)
    for key in collect(keys(primary))
        unscaled(key) || continue
        insert!(named, key, [Verbatim[verbatim(value) for _ in 1:n] for (value, n) in zip(primary[key], sizes)])
        delete!(primary, key)
    end
    return ProcessedLayer(input; plottype = MarkPlot, named, primary,
        attributes = merge(input.attributes, dictionary([:mark => m.mark, :fields => m.constants])))
end

# The number of rows of each group of a layer.
function _group_sizes(input::ProcessedLayer)
    columns = [input.positional..., values(input.named)...]
    isempty(columns) && return Int[]
    return map(length, first(columns))
end

# The settings of a mark that are no field and go through a scale, as the attributes of the same name
# do for a plot type.
plot_attribute_channels(::Type{<:MarkPlot}) =
    Pair{Any,Any}[:color => ColorChannel, :markersize => SizeChannel, :linewidth => LineWidthChannel,
                  :linestyle => LineStyleChannel, :marker => MarkerChannel]

"""
    mark_channel(Mark, name) -> Union{Type,Nothing}

The channel through whose scale the column mapped to `name` goes, for the mark type `Mark`: the
channel type of the field `name`, such as `ColorChannel` for `color::ColorChannel`, or `nothing`
for a field of any other type, whose column arrives as it is. A setting that is no field goes
through the scale of the Makie attribute of the same name, such as `color`.
"""
mark_channel(M::Type, name::Symbol) = name in fieldnames(M) ? _field_channel(fieldtype(M, name)) :
    get(Dict(plot_attribute_channels(MarkPlot)), name, nothing)
_field_channel(::Type) = nothing
_field_channel(C::Type{<:ValueChannel}) = C
_field_channel(::Type{<:AbstractVector{C}}) where {C<:ValueChannel} = C

# The channels of a mark come from the types of the fields of its struct.
function channel_mapping(P::Type{<:MarkPlot}, attributes, scitypes::Vector{ScientificType})::ChannelMapping
    M = attributes[:mark]
    mapping = channel_mapping(P, scitypes...)
    for name in fieldnames(M)
        channel = mark_channel(M, name)
        channel === nothing || name in (:x, :y, :z) || Dictionaries.set!(mapping, name, channel)
    end
    return mapping
end

# The fields of the mark join `fields`, the attribute of the recipe that holds them, so that the
# plots that draw the mark do not take them as their own attributes.
function to_entry(P::Type{MarkPlot}, p::ProcessedLayer, categoricalscales::Dictionary, continuousscales::Dictionary)
    entry = invoke(to_entry, Tuple{Any,ProcessedLayer,Dictionary,Dictionary}, P, p, categoricalscales, continuousscales)
    known = Makie.attribute_names(MarkPlot)
    named = NamedArguments()
    extra = Pair{Symbol,Any}[]
    for (key, value) in pairs(entry.named)
        key in known || key === :cycle ? insert!(named, key, value) : push!(extra, key => value)
    end
    fields = merge(get(named, :fields, (;)), NamedTuple(extra))
    named[:fields] = fields
    ## A mark placed by its fields alone, such as a line between two points, has one row for each
    ## value of its fields, and no positions.
    positional = isempty(entry.positional) ? Any[fill((), _rows(fields))] : entry.positional
    return Entry(P, positional, named)
end

# Each row's value of a field: the field of a group holds one value for all its rows.
_row_value(value::AbstractVector, row) = value[row]
_row_value(value, row) = value
_group_value(value::AbstractVector, rows) = value
_group_value(value, rows) = fill(value, rows)
# The value of a field that is not a vector, in a mark that holds a group: its first row's.
_single(value::AbstractVector) = first(value)
_single(value) = value

# The value of each field of `M` for one mark: from the positions `row` for the fields `x` and `y`,
# else from `fields`. A shape with all its fields fixed sits at the origin, `x = 0` and `y = 0`.
function _mark_values(M::Type, row::Tuple, fields::NamedTuple, value)
    positions = Dict(zip((:x, :y, :z), row))
    return map(fieldnames(M)) do name
        haskey(positions, name) && return positions[name]
        haskey(fields, name) && return value(fields[name])
        name in (:x, :y) && return 0.0
        throw(ArgumentError("The mark `$M` has a field `$name`, which neither the mapping nor `visual` gives."))
    end
end

# A mark whose struct has no field `x` and `y` is placed by the positions of its row.
_placed_by_row(M::Type, row::Tuple) = isempty(row) || :x in fieldnames(M) ? MarkTransform() : T(row[1], row[2])

# The settings of `fields` that are no field of `M`, such as a colour: the attributes of its shapes.
# A role that only splits the rows, such as `group`, draws nothing.
_mark_attributes(M::Type, fields::NamedTuple, value) =
    (; (k => value(v) for (k, v) in pairs(fields) if !(k in fieldnames(M)) && hardcoded_mapping(k) === nothing)...)

# The shape of the visual of a mark, which may be a shape, a layer or layers that fix all their
# arguments.
_as_shape(m::AbstractMark) = m
_as_shape(layer::Layer) = _as_shape(fixed_shape(layer))
_as_shape(::Nothing) = throw(ArgumentError("A mark draws visuals with all their arguments fixed, such as `visual(Lines, xs, ys)`."))
_as_shape(layers::Layers) = CompositeMark(AbstractMark[_as_shape(layer) for layer in layers.layers])

# The shapes of the marks of the rows `rows`: one for each row, or one for the group when the first
# field of the struct is a vector. In a mark of a group, a field declared as a vector holds the
# values of all the rows, and any other field the value of the first row, as a colour of the group
# does.
function _marks(M::Type, rows, fields::NamedTuple)
    names = fieldnames(M)
    n = length(rows)
    if !isempty(names) && fieldtype(M, first(names)) <: AbstractVector
        columns = isempty(rows) ? () : Tuple([r[i] for r in rows] for i in eachindex(first(rows)))
        values = _mark_values(M, columns, fields, v -> v)
        values = map((name, v) -> fieldtype(M, name) <: AbstractVector ? _group_value(v, n) : _single(v), names, values)
        return AbstractMark[with_defaults(_as_shape(visual(M(values...))), _mark_attributes(M, fields, _single))]
    end
    return AbstractMark[_mark_shape(M, rows[i], fields, v -> _row_value(v, i)) for i in 1:n]
end

# The shape of one mark, with `value` taking the value of a field for this mark out of `fields`.
_mark_shape(M::Type, row::Tuple, fields::NamedTuple, value) =
    _placed_by_row(M, row) * with_defaults(_as_shape(visual(M(_mark_values(M, row, fields, value)...))), _mark_attributes(M, fields, value))

function Makie.plot!(p::MarkPlot)
    specs = Makie.lift(p, p.rows, p.mark, p.fields) do rows, M, fields
        return batched(reduce(vcat, (mark_plotspecs(m) for m in _marks(M, rows, _named(fields))); init = Makie.PlotSpec[]))
    end
    Makie.plotlist!(p, specs)
    return p
end

"""
    batched(specs::Vector{PlotSpec}) -> Vector{PlotSpec}

The plots that draw `specs`, with one plot for each run of shapes that [`joins`](@ref) allows, such
as the disks of `visual(CircleMark)`, one for each row. Shapes with units, each a `PlacedMark`, join
into one `PlacedMark`, which joins them again by plot type.
"""
function batched(specs::Vector{Makie.PlotSpec})::Vector{Makie.PlotSpec}
    ## A plot spec of several arguments, such as `Arrows2D`, draws alone.
    kinds = [length(s.args) == 1 ? s.type : :several_arguments for s in specs]
    return map(runs(kinds, [s.kwargs for s in specs])) do run
        length(run) == 1 && return specs[only(run)]
        first_spec = specs[first(run)]
        first_spec.type === :PlacedMark &&
            return Makie.PlotSpec(PlacedMark, reduce(vcat, (only(specs[i].args) for i in run)); first_spec.kwargs...)
        argument, counts = joined(Val(first_spec.type), [only(specs[i].args) for i in run])
        kwargs = joined_colour(copy(first_spec.kwargs), [specs[i].kwargs for i in run], counts)
        return Makie.PlotSpec(first_spec.type, argument; kwargs...)
    end
end

# Makie keeps a named tuple attribute as `Attributes`.
_named(fields::NamedTuple) = fields
_named(fields::Makie.Attributes) = (; (Symbol(k) => Makie.to_value(v) for (k, v) in fields)...)

# A mark with all its fields fixed in `visual` is a shape, which `T`, `U` and `R` move.
_fixes_all(m::MarkVisual, ::Layer) = all(name -> name in (:x, :y) || haskey(m.constants, name), fieldnames(m.mark))
_at_origin(::MarkVisual, layer::Layer) =
    layer.data === nothing && fixes_all(layer) ? Layer(layer.transformation, nothing, Any[[0.0], [0.0]], layer.named, false) : nothing
_fixed_shape(m::MarkVisual, ::Layer) = _mark_shape(m.mark, (), m.constants, identity)

# A mark appears in a legend as a circle, with the colour and the size that the scales of its roles
# give it, such as those of its fields `color::ColorChannel` and `size::SizeChannel`.
function legend_elements(T::Type{MarkPlot}, attributes, scale_args::MixedArguments)
    M = attributes[:mark]
    function scaled_value(channel, fallback)
        for (key, value) in pairs(scale_args)
            key isa Symbol && mark_channel(M, key) === channel && return value
        end
        return fallback
    end
    return [MarkerElement(color = scaled_value(ColorChannel, :black), marker = :circle, markersize = scaled_value(SizeChannel, 12))]
end

## Marks of Grafico

"""
    CircleMark(x, y, r)

A disk of radius `r` around `(x, y)`: `visual(CircleMark; r = 1, color = :tomato)` is a shape,
and `mapping(:lon, :lat; r = :size) * visual(CircleMark)` draws one for each row. `r` is a length on
the x axis, or in [`pixels`](@ref).
"""
struct CircleMark
    x::XChannel
    y::YChannel
    r::DeltaXChannel
end
visual(c::CircleMark) = visual(Poly, _arc(c.x, c.y, c.r, 0, 2π)[1:end-1])

"""
    RectMark(x, y, w, h)

A rectangle `w` wide and `h` high, centred on `(x, y)`: `visual(RectMark; w = 2, h = 1)`.
"""
struct RectMark
    x::XChannel
    y::YChannel
    w::DeltaXChannel
    h::DeltaYChannel
end
visual(r::RectMark) = visual(Poly, [(r.x - r.w / 2, r.y - r.h / 2), (r.x + r.w / 2, r.y - r.h / 2),
                                    (r.x + r.w / 2, r.y + r.h / 2), (r.x - r.w / 2, r.y + r.h / 2)])

"""
    SectorMark(x, y, r, from, to)

A slice of a disk of radius `r` around `(x, y)`, from the angle `from` to the angle `to`, in
radians counter-clockwise from the x axis, as a slice of a pie chart or of a rose diagram:
`visual(SectorMark; r = 1, from = 0, to = π / 3)`.
"""
struct SectorMark
    x::XChannel
    y::YChannel
    r::DeltaXChannel
    from::Float64
    to::Float64
end
visual(s::SectorMark) = visual(Poly, [(s.x, s.y); _arc(s.x, s.y, s.r, s.from, s.to)])

# The points of the arc of radius `r` around `(x, y)` from the angle `from` to `to`, one for each
# 64th of a turn, at least two.
_arc(x, y, r, from, to) =
    [(x + r * cos(t), y + r * sin(t)) for t in range(from, to; length = max(2, ceil(Int, abs(to - from) / 2π * 64) + 1))]

# A mark sits at the positions of its row, on the axes, as a point of `Scatter` does.
positional_channels(::Type{<:MarkPlot}, args::Normal...) = pointlike_positionals(length(args))
# A mark placed by its fields alone, such as a line between two vertices, has no positions.
positional_channels(::Type{<:MarkPlot}) = Pair{Int,Any}[]
signatures(::Type{<:MarkPlot}) = POINT_SIGNATURES
