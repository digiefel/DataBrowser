# Axes that share their places. After `link = (scaled(:x), scaled(:x2))`, the two values of a row are at
# one place of the panel, such as 500 nm on `x` and 2.48 eV on `x2`:
#
#     x2 = 1240 ./ :wavelength      3.1         2.48          2.07
#                                  ──┴────────────┴─────────────┴──
#                                    │            │             │
#                                  ──┬────────────┬─────────────┬──
#     x = :wavelength               400          500           600
#
# The axis with the lowest number, here `x`, is the *main* one: it draws the layers and has the limits and
# the scale. Each other axis is a copy of it with other ticks: Makie gives it the same limits and scale, and
# `PlacedTicks` chooses round values of `x2`, such as 2.5, and places each one on `x`, at 496. So `x2`
# follows `x` in a zoom, in facets and in links between panels. If a layer has values on `x2` alone, such as
# 2.4 eV, `x` draws them at their places, at 517 nm.

# An axis that follows the main one: the value it shows as a function of that on the main axis, such as
# `λ -> 1240 / λ`, and the other way round.
struct Follower
    value::Any
    place::Any
    title::Any
    ## The functions of the column that the main axis and this one show, such as `identity` and `λ -> 1240 / λ`,
    ## or `nothing` if they do not show the same column.
    functions::Any
end

"""
A group of axes that share their places. While the plot is resolved, its layers give the values of the
axes in each row. From these, `line_up!` finds out how the other axes follow the main one, the first of `names`.
"""
mutable struct SamePlaces
    const names::Vector{Symbol}
    ## The scales given to these axes, by name.
    const scales::Dict{Symbol,Any}
    ## The smallest and largest value on the main axis.
    range::Tuple{Float64,Float64}
    ## How each other axis follows the main one.
    const followers::Dict{Symbol,Follower}
end
SamePlaces(names, scales) = SamePlaces(names, scales, (Inf, -Inf), Dict{Symbol,Follower}())
main_name(places::SamePlaces)::Symbol = first(places.names)
Base.show(io::IO, places::SamePlaces) = print(io, "(", join(scaled.(places.names), ", "), ")")

# The plot with a `SamePlaces` for each group of `scaled` axes in `link`.
function with_places(plot::Graphic)::Graphic
    given = panel_settings(plot)
    haskey(given, :places) && return plot
    groups = filter(group -> any(name -> name isa Scaled, group), get(given, :link, LinkGroups())::LinkGroups)
    isempty(groups) && return plot
    settings = axis_settings(given, plot.theme)
    places = map(groups) do group
        names = sort(Symbol[(name::Scaled).channel for name in group]; by=axis_number)
        ## The scale of a theme applies to the main axis, and the others take it from there.
        has_scale(name) = haskey(name === first(names) ? settings(name) : get(given, name, (;)), :scale)
        SamePlaces(names, Dict{Symbol,Any}(name => _unobserve(settings(name)[:scale]) for name in names if has_scale(name)))
    end
    return Accessors.@set plot.axes = [plot.axes; (; places)]
end

# The names of the axes that Makie links in each group of `link`.
linked_names(link::LinkGroups)::Vector{Vector{Symbol}} = Vector{Symbol}[Symbol[name isa Scaled ? name.channel::Symbol : name for name in group] for group in link]

## The values of a layer

# The place of the arguments that hold positions, in `mapping(:x, :y)` and `mapping(:x, :lower, :upper)`.
const _PLACES = (x=1, y=2, lower=2, upper=3)
by_place(layer::Layer, key::Symbol)::Bool = haskey(_PLACES, key) && length(layer.positional) >= _PLACES[key]

# What `mapping` gives the argument `key`, such as `:wavelength => f => "1240 / wavelength"` for `:x2`, or `nothing`.
axis_value(layer::Layer, key::Symbol) = by_place(layer, key) ? layer.positional[_PLACES[key]] : get(layer.named, key, nothing)

# The layer with another value for the argument `key`, or without it for `nothing`.
function with_axis_value(layer::Layer, key::Symbol, value)::Layer
    if by_place(layer, key)
        positional = Any[i == _PLACES[key] ? value : given for (i, given) in enumerate(layer.positional)]
        return Layer(layer.steps, layer.data, positional, layer.named, true)
    end
    value === nothing && return Accessors.@set layer.named = filterkeys(!=(key), layer.named)
    return Accessors.@set layer.named = setindex!(copy(layer.named), value, key)
end

# The axes with a number, such as `y2`, on which `layer` has values.
function numbered_axes(layer::Layer)::Vector{Symbol}
    found = Symbol[]
    for (key, value) in pairs(layer.named)
        on = numbered(key)
        on === nothing || value === nothing || first(on) in found || push!(found, first(on))
    end
    return found
end

# The name of an argument on the axis `name`: `:lower` on `y2` is `:lower2`.
on_axis(argument::Symbol, name::Symbol)::Symbol = axis_number(name) == 1 ? argument : Symbol(argument, axis_number(name))

# The arguments of `layer` on the axis `name`, as `:lower2 => :lower` for `y2`.
function arguments_on(layer::Layer, name::Symbol)::Vector{Pair{Symbol,Symbol}}
    found = Pair{Symbol,Symbol}[]
    for (key, value) in pairs(layer.named)
        on = numbered(key)
        on === nothing || value === nothing || first(on) !== name || push!(found, key => last(on))
    end
    return found
end

# The function of a value such as `:wavelength => f => "title"`, or `identity`.
function value_function(value)
    after = value isa Pair ? last(value) : nothing
    return after isa Pair ? first(after) : after isa Function ? after : identity
end

# The numbers that `value` gives the rows of `layer`, with `NaN` for a missing one.
function numbers_of(layer::Layer, name::Symbol, value)::Vector{Float64}
    source = column(value)
    found = layer.data isa Columns && !(source isa AbstractVector && !(eltype(source) <: Symbol)) ? row_values(value, layer.data.columns) : source
    found isa AbstractVector && all(v -> v isa Union{Real,Missing}, found) || throw(ArgumentError(
        "The axis `$name` can share its places with another one only if its values are numbers."))
    return Float64[ismissing(v) ? NaN : v for v in found]
end

# The layer with the main axis only, for each group of axes that share their places, after adding its
# values to the group. Values that the layer gives on another axis alone, such as energies on `x2`, move to
# their places on the main one. `axes` gives the settings of an axis by its name.
function lined_up(layer::Layer, axes)::Layer
    for places in unique(objectid, SamePlaces[axes(name)[:places] for name in numbered_axes(layer) if haskey(axes(name), :places)])
        main = main_name(places)
        for name in places.names[2:end], (key, argument) in arguments_on(layer, name)
            on_main = on_axis(argument, main)
            own, shown = axis_value(layer, key), axis_value(layer, on_main)
            layer = with_axis_value(layer, key, nothing)
            shown === nothing || (follow!(places, name, layer, shown, own); continue)
            layer = with_axis_value(layer, on_main, on_main_axis(places, name, layer, own))
        end
    end
    return layer
end
lined_up(layers::Layers, axes) = Layers(map(layer -> lined_up(layer, axes), layers.layers))
lined_up(other, _) = other

# The columns of a value of `mapping`, which can be a list.
columns_of(value) = is_list(value) && !(eltype(value) <: Union{Real,Missing}) ? collect(Any, value) : Any[value]

# Add to `places` how the axis `name` follows the main one, given what `layer` maps to both, `shown` on the main
# axis and `own` on the other.
function follow!(places::SamePlaces, name::Symbol, layer::Layer, shown, own)
    main = main_name(places)
    shown, own = columns_of(shown), columns_of(own)
    for (i, value) in enumerate(own)
        ## The value on the main axis with the same column, or else the one at the same place in its list.
        same = findfirst(other -> isequal(column(other), column(value)), shown)
        same === nothing && length(shown) != length(own) && throw(ArgumentError(
            "`$name` has $(length(own)) columns and `$main` has $(length(shown)), so they cannot share their places."))
        partner = shown[something(same, i)]
        main_rows = numbers_of(layer, main, partner)
        places.range = extrema(filter(isfinite, [main_rows; places.range...]); init=places.range)
        functions = same === nothing ? nothing : (value_function(partner), value_function(value))
        found = get(places.followers, name, nothing)
        if found === nothing
            label = length(own) > 1 || value isa AbstractArray ? "" : title(value)
            found = places.followers[name] = functions === nothing || haskey(places.scales, name) ?
                follower(places, name, label, (main_rows, numbers_of(layer, name, value))) :
                follower(places, name, label, functions, finite_range(numbers_of(layer, name, column(value))))
        end
        ## Two functions of one column give the values of each row, so there is nothing to check.
        found.functions !== nothing && found.functions === functions || check_rows(places, name, found, (main_rows, numbers_of(layer, name, value)))
    end
    return nothing
end

# The plot types that draw each row at its point, so that the point can move to another axis. The others
# compute in the numbers of their axis, such as the bins of `Hist`, or draw from 0, as `BarPlot` does.
const _DRAWS_POINTS = Union{Scatter, Lines, ScatterLines, Stairs, LineSegments, Makie.Text, HLines, VLines, Band, Rangebars}

# The `value` that `layer` maps to the axis `name`, such as energies on `x2`, as a value of the main axis:
# the wavelength of each energy.
function on_main_axis(places::SamePlaces, name::Symbol, layer::Layer, value)
    main = main_name(places)
    is_list(value) && !(eltype(value) <: Union{Real,Missing}) && return Any[on_main_axis(places, name, layer, one) for one in value]
    plottype = drawn_plottype(layer)
    plottype === nothing || plottype <: _DRAWS_POINTS || throw(ArgumentError(
        "`$plottype` computes in the numbers of its axis, so it cannot draw values of `$name` alone on `$main`. Map `$main` too."))
    numbers = numbers_of(layer, name, value)
    if !haskey(places.followers, name)
        haskey(places.scales, name) || throw(ArgumentError(
            "No `mapping` tells how `$name` follows `$main`. Give both in one `mapping`, such as `x = :wavelength, x2 = 1240 ./ :wavelength`, or give `$name` a `scale`."))
        place = unscaled(get(places.scales, main, identity)) ∘ places.scales[name]
        main_rows = value_at.(Ref(place), numbers)
        places.range = extrema(filter(isfinite, main_rows); init=places.range)
        places.followers[name] = follower(places, name, title(value), (main_rows, numbers))
    end
    found = places.followers[name]
    ## Between the data and each value, the places only rise or only fall. So 0 eV and -1 eV have none.
    ends = value_at.(Ref(found.value), finite_range(places.range))
    for v in unique(extrema(filter(isfinite, numbers); init=(Inf, -Inf)))
        isfinite(v) || continue
        ## Not `==`, since close to the start the steps of `reach` are too small to tell the places apart.
        isfinite(value_at(found.place, v)) && isapprox(reach(found.place, sum(ends) / 2, v, ends[1] > ends[2]), v; atol=1e-9abs(ends[2] - ends[1])) ||
            throw(ArgumentError("The value $v on `$name` has no place on `$main`."))
    end
    to_place(v) = ismissing(v) ? missing : value_at(found.place, v)
    source = column(value)
    source isa AbstractVector && !(eltype(source) <: Symbol) && return map(to_place, source)
    ## Without a title, so that the main axis keeps the one of its own values.
    return source => (to_place ∘ value_function(value)) => ""
end

# The settings that `scaled(name)` computes with: for an axis that follows another one, the function that
# gives the place of a value, and the way back.
function computing_settings(name::Symbol, axes)::Dict{Symbol,Any}
    settings = axes(name)::Dict{Symbol,Any}
    haskey(settings, :places) && haskey((settings[:places]::SamePlaces).followers, name) || return settings
    found, scale = (settings[:places]::SamePlaces).followers[name], get(settings, :scale, identity)
    settings = copy(settings)
    settings[:scale] = scale ∘ found.place
    settings[:inverse] = found.value ∘ unscaled(scale)
    return settings
end

# Throw an error if `lines` draw a shape, such as `annotate(HLines, 80)`, next to layers whose values all move
# from another axis to the main one: the shape is on the axis of these layers, and does not move.
function check_shapes(lines::Vector, axes)
    layers = Layer[]
    for line in lines
        line isa Union{Layer,Layers} && append!(layers, _layers(line))
    end
    others = filter(!fixes_all, layers)
    length(others) < length(layers) || any(line -> line isa AbstractMark, lines) || return
    function moves(layer, name)
        main = haskey(axes(name), :places) ? main_name(axes(name)[:places]) : name
        return name !== main && all(((_, argument),) -> axis_value(layer, on_axis(argument, main)) === nothing, arguments_on(layer, name))
    end
    moving = [filter(name -> moves(layer, name), numbered_axes(layer)) for layer in others]
    isempty(moving) || any(isempty, moving) || throw(ArgumentError(
        "The plot of this shape has values on `$(first(first(moving)))` alone, which shares its places with another axis. Add the shape to a plot of the other axis, with the values of that one."))
    return
end

# Find out how the axes in `groups` follow their main one, from the lines of `plot` that map both, before any
# line is computed. A line can then give values on `x2` alone, also above the one that maps both.
function learn_places(plot::Graphic, groups::Vector{SamePlaces}, input, axes)
    lines = InputLine[last(step) for step in plot.steps]
    for line in plot.lines
        line.layers isa InputLine && push!(lines, line.layers)
    end
    for line in lines
        unknown = filter(places -> any(name -> !haskey(places.followers, name), places.names[2:end]), groups)
        isempty(unknown) && return
        if term(line) !== nothing
            learn_places(own_plot(plot, line), groups, input, axes)
        elseif line.result === nothing
            found = inherited(plot, line).layer
            for layer in (found isa Union{Layer,Layers} ? _layers(found) : Layer[])
                any(places -> axis_value(layer, main_name(places)) !== nothing && any(name -> axis_value(layer, name) !== nothing, places.names[2:end]), unknown) || continue
                tabled, _, _ = with_rows(layer, input)
                lined_up(first(formulas_first(tabled, nothing, axes, nothing)), axes)
            end
        end
    end
end

# The range of finite `values`, a little wider if they are all equal.
function finite_range(values)::Tuple{Float64,Float64}
    low, high = extrema(filter(isfinite, values); init=(Inf, -Inf))
    low <= high || return (0.0, 1.0)
    return low < high ? (low, high) : (low - 1e-3max(abs(low), 1), high + 1e-3max(abs(high), 1))
end

# How the axis `name` follows the main one, when the two show the `functions` of one column, whose values are
# in `range`.
function follower(places::SamePlaces, name::Symbol, label, functions::Tuple, range::Tuple{Float64,Float64})::Follower
    for (axis, f) in zip((main_name(places), name), functions)
        values = [value_at(f, v) for v in LinRange(range..., 200)]
        all(isfinite, values) && (all(>(0), diff(values)) || all(<(0), diff(values))) ||
            cannot_follow(places, name, "the values of `$axis` have to only rise or only fall from $(range[1]) to $(range[2])")
    end
    source_of(f) = f === identity ? identity : value -> place_of(f, value, range)
    main, own = functions
    return Follower(value -> value_at(own, source_of(main)(value)), value -> value_at(main, source_of(own)(value)), label, functions)
end

# How the axis `name` follows the main one, given the values of both in each of the `rows`: by the scale that
# the user gave it, or else by the line through the rows, such as `count -> count / 200` for `:count ./ sum(:count)`.
function follower(places::SamePlaces, name::Symbol, label, rows::Tuple{Vector{Float64},Vector{Float64}})::Follower
    if haskey(places.scales, name)
        main_scale, scale = get(places.scales, main_name(places), identity), places.scales[name]
        ## Makie knows the inverse of `log10` or of a `ReversibleScale`. Others are inverted near the data.
        own_range = finite_range(rows[2])
        back = something(Makie.inverse_transform(scale), place -> place_of(scale, place, own_range))
        return Follower(back ∘ main_scale, unscaled(main_scale) ∘ scale, label, nothing)
    end
    ## The rows with the smallest and the largest finite value of the main axis.
    a, b = 0, 0
    for i in eachindex(rows...)
        isfinite(rows[1][i]) && isfinite(rows[2][i]) || continue
        (a == 0 || rows[1][i] < rows[1][a]) && (a = i)
        (b == 0 || rows[1][i] > rows[1][b]) && (b = i)
    end
    a == 0 && return Follower(identity, identity, label, nothing)
    slope = a == b ? 1.0 : (rows[2][b] - rows[2][a]) / (rows[1][b] - rows[1][a])
    slope == 0 && cannot_follow(places, name, "its values do not change")
    return Follower(v -> rows[2][a] + slope * (v - rows[1][a]), w -> rows[1][a] + (w - rows[2][a]) / slope, label, nothing)
end

cannot_follow(places::SamePlaces, name::Symbol, reason::String) =
    throw(ArgumentError("`$name` cannot share its places with `$(main_name(places))`: $reason."))

# Throw an error unless the axis `name` has the two values of each row at one place.
function check_rows(places::SamePlaces, name::Symbol, found::Follower, (shown, own))
    scaled = haskey(places.scales, name)
    allowed = 1e-6 * maximum(abs, filter(isfinite, scaled ? shown : own); init=0.0)
    for (v, w) in zip(shown, own)
        isfinite(v) && isfinite(w) || continue
        if scaled
            place = value_at(found.place, w)
            abs(place - v) <= allowed || cannot_follow(places, name, "its scale puts $w at $place, and the data at $v")
        elseif !(abs(value_at(found.value, v) - w) <= allowed)
            cannot_follow(places, name, "it needs a formula of the same column, such as `x2 = 1240 ./ :wavelength` for `x = :wavelength`, or a `scale`")
        end
    end
    return nothing
end

## Values and their places

# The number that `f` gives at `v`, or `NaN` where it has none, such as `log10` of a negative number. The code
# of a formula can be newer than that of the task that draws the axis.
function value_at(f, v)::Float64
    found = Base.invokelatest(scale_value, f, v)
    return found isa Real ? Float64(found) : NaN
end

# The largest part of the way from `from` to `to` on which `f` keeps rising or keeps falling, as in the range
# of the data, such as down to just above 0 for `λ -> 1240 / λ`.
function reach(f, from::Float64, to::Float64, falls::Bool)::Float64
    from == to && return to
    last_good, last_value = from, value_at(f, from)
    for v in LinRange(from, to, 101)[2:end]
        value = value_at(f, v)
        isfinite(value) && (value < last_value) == ((to < from) != falls) && value != last_value || return last_good
        last_good, last_value = v, value
    end
    return last_good
end

# The place of `value` on the main axis, where `f` gives it: halve an interval around it, which first grows
# from `range` as far as needed. A step that leaves the part where `f` keeps its direction is halved too.
function place_of(f, value::Real, range::Tuple{Float64,Float64})::Float64
    low, high = range
    falls = value_at(f, high) < value_at(f, low)
    g(v) = falls ? -value_at(f, v) : value_at(f, v)
    target = falls ? -value : value
    function grown(from, direction)
        step = high - low
        for _ in 1:200
            direction * (target - g(from)) <= 0 && return from
            next = from + direction * step
            good = isfinite(next) && isfinite(g(next)) && direction * (g(next) - g(from)) > 0
            good ? (from = next; step *= 2) : (step /= 2)
        end
        return NaN
    end
    a, b = grown(low, -1), grown(high, 1)
    (isnan(a) || isnan(b)) && return NaN
    for _ in 1:100
        middle = (a + b) / 2
        a < middle < b || break
        g(middle) < target ? (a = middle) : (b = middle)
    end
    return (a + b) / 2
end

# The ticks of the axis `name`, which Makie draws as a copy of the main one: `ticks` are those of its values.
struct PlacedTicks
    places::SamePlaces
    name::Symbol
    ticks::Any
end
follower(placed::PlacedTicks)::Follower = placed.places.followers[placed.name]
place_of(placed::PlacedTicks, value)::Float64 = value_at(follower(placed).place, value)

# The values of the axis at the ends of the main one, in order, given the limits of the main one.
function shown_values(placed::PlacedTicks, low, high)
    f, range = follower(placed).value, finite_range(placed.places.range)
    falls = value_at(f, range[2]) < value_at(f, range[1])
    middle = (range[1] + range[2]) / 2
    return minmax(value_at(f, reach(f, middle, Float64(low), falls)), value_at(f, reach(f, middle, Float64(high), falls)))
end

function Makie.get_ticks(placed::PlacedTicks, scale, format, low, high)
    first_value, last_value = shown_values(placed, low, high)
    ## Ticks for a logarithmic axis suit these values too, unless one is negative.
    own_scale = all(in(Makie.defined_interval(scale)), (first_value, last_value)) ? scale : identity
    ticks = _unobserve(placed.ticks)
    values, labels = Makie.get_ticks(ticks, own_scale, format, first_value, last_value)
    at = Float64[place_of(placed, value) for value in values]
    ticks === Makie.automatic || return at, labels
    ## Values at equal distances can crowd at one end, such as 100, 200 and 300 eV close to 0 nm. Then take
    ## the values at equal distances in the panel, rounded to as few digits as tell them apart.
    along = filter(isfinite, scale_value.(Ref(scale), at))
    ends = scale(low), scale(high)
    length(along) > 2 && minimum(diff(sort(along))) >= 0.05 * abs(ends[2] - ends[1]) && return at, labels
    spread = [value_at(follower(placed).value, unscaled(scale)(v)) for v in LinRange(ends..., 13)[2:2:12]]
    filter!(v -> first_value <= v <= last_value, spread)
    isempty(spread) && return at, labels
    digits = something(findfirst(sigdigits -> allunique(round.(spread; sigdigits)), 1:4), 4)
    values = unique(round.(spread; sigdigits=digits))
    return Float64[place_of(placed, value) for value in values], Makie.get_ticklabels(format, values)
end

function Makie.get_minor_tickvalues(placed::PlacedTicks, scale, ticks, low, high)
    f = follower(placed).value
    values = Makie.get_minor_tickvalues(_unobserve(placed.ticks), identity, sort([value_at(f, v) for v in ticks]), shown_values(placed, low, high)...)
    return [place_of(placed, value) for value in values]
end

# The settings of the axis `name` of `places`, given those that the user and the theme set, `own` of an axis
# by its name.
function placed_settings(name::Symbol, places::SamePlaces, own)::Dict{Symbol,Any}
    settings = own(name)::Dict{Symbol,Any}
    settings[:places] = places
    main = main_name(places)
    reversed = nothing
    for other in places.names
        reversed = agree("the axes $(join(places.names, " and "))", :reversed, reversed, get(own(other)::Dict{Symbol,Any}, :reversed, nothing))
    end
    reversed === nothing || (settings[:reversed] = reversed)
    (name === main || !haskey(places.followers, name)) && return settings
    follower = places.followers[name]
    haskey(settings, :label) || (settings[:label] = follower.title)
    settings[:ticks] = PlacedTicks(places, name, get(settings, :ticks, Makie.automatic))
    settings[:minorticks] = PlacedTicks(places, name, get(settings, :minorticks, Makie.IntervalsBetween(2)))
    limits = _unobserve(get(settings, :limits, nothing))
    if limits !== nothing
        on_main = map(limit -> limit === nothing ? nothing : value_at(follower.place, limit), limits)
        f, range = follower.value, finite_range(places.range)
        settings[:limits] = value_at(f, range[2]) < value_at(f, range[1]) ? reverse(on_main) : on_main
    end
    ## The values of the axis take the scale of the main axis.
    delete!(settings, :scale)
    main_settings = own(main)::Dict{Symbol,Any}
    haskey(main_settings, :scale) && (settings[:scale] = main_settings[:scale])
    return settings
end

# The axis that draws the layers of the axis `name`: `name` itself, unless it shares the places of another one.
main_axis(name::Symbol, settings)::Symbol =
    (places = get(settings(name), :places, nothing); places === nothing ? name : main_name(places))
