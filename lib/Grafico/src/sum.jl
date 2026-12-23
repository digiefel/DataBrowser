# Adding plots. `*` gives settings to the layers it multiplies, and `+` draws plots in one panel, each
# with the settings it already has:
#
#     (t + r) * s          one scale, which both share
#     t * s + r * s        the same plot, because the settings are equal
#     t * warm + r * rain  two scales, each with its own colorbar or legend
#
# Plots that map `y` share the y axis, and a plot that maps `y2` draws on that axis, so the settings that
# they give one axis have to agree.
#
# A sum is a `Graphic` whose lines are its *terms*, the plots that were added. Each term computes its
# `apply` steps with its own settings. Then the lines of all terms are drawn together, and those with
# equal settings for a role, such as `color`, share its scale.

# The plot that a line draws with settings of its own, or `nothing`. Until the plot is drawn over its
# input, an `InputLine` holds it.
term(line::PlotLine) = term(line.layers)
term(line::InputLine) = term(line.layer)
term(plot::Graphic) = plot
term(_) = nothing

is_sum(plot::Graphic) = plot.header === nothing && any(line -> term(line) !== nothing, plot.lines)

# Whether a setting of `Axes` belongs to an axis, such as `y2`, or computes the points of its layers. The
# others, such as `title`, belong to the panel.
of_scale(key::Symbol) = key === :points || is_axis_name(key)
scale_part(step::NamedTuple) = (; (key => value for (key, value) in pairs(step) if of_scale(key))...)
panel_part(step::NamedTuple) = (; (key => value for (key, value) in pairs(step) if !of_scale(key))...)
steps_of(part, steps) = filter(!isempty, NamedTuple[part(step) for step in steps])

same(a, b) = isequal(a, b)
same(a::Inspector, b::Inspector) = all(name -> isequal(getfield(a, name), getfield(b, name)), fieldnames(Inspector))

# The value of the setting `name` of `owner`, such as the title of the panel, that two added plots give.
function agree(owner::String, name, a, b)
    a === nothing && return b
    (b === nothing || same(a, b)) && return a
    shown(value) = first(repr(value; context=:limit => true), 60)
    throw(ArgumentError("Conflicting settings for $owner: `$name` is both $(shown(a)) and $(shown(b))."))
end
agree(owner::String, name, a::NamedTuple, b::NamedTuple) =
    merge(a, (; (key => agree(owner, key, get(a, key, nothing), value) for (key, value) in pairs(b))...))
agree(owner::String, name, a::PlotTheme, b::PlotTheme) =
    PlotTheme(agree(owner, "base", a.base, b.base), agree(owner, "", a.settings, b.settings))
agree(owner::String, name, a::Layout, b::Layout) = Layout(agree(owner, "", a.settings, b.settings))

# The terms of `plot` in a sum: those of a sum, or else the plot itself, without the panel's settings.
function terms(plot::Graphic)::Vector{PlotLine}
    is_grid(plot) && throw(ArgumentError("`+` draws plots in one panel, and a grid of plots has several. Add to a plot in the grid."))
    is_sum(plot) && return plot.lines
    alone = Accessors.setproperties(plot; theme=nothing, inspector=nothing, layout=nothing, axes=steps_of(scale_part, plot.axes))
    return [PlotLine(InputLine(alone, nothing), Symbol[], true)]
end

function Base.:+(a::Graphic, b::Graphic)
    panel(plot) = reduce(merge, steps_of(panel_part, plot.axes); init=(;))
    axes = agree("the panel", "", panel(a), panel(b))
    insets(plot) = is_sum(plot) ? plot.insets : InsetSpec[]
    plot = Graphic([terms(a); terms(b)]; axes=isempty(axes) ? NamedTuple[] : [axes],
        theme=agree("the theme", "", a.theme, b.theme), inspector=agree("the panel", "Inspector", a.inspector, b.inspector),
        layout=agree("the layout", "", a.layout, b.layout), insets=[insets(a); insets(b)])
    panel_settings(plot)
    return plot
end
Base.:+(a::Graphic, b::Union{AbstractAlgebraic,Result}) = a + Graphic(b)
Base.:+(a::Union{AbstractAlgebraic,Result}, b::Graphic) = Graphic(a) + b

# The plot with `setting` on each of its terms, since `(a + b) * setting` is `a * setting + b * setting`.
function on_terms(plot::Graphic, setting)::Graphic
    give(line) = term(line) === nothing ? line :
        PlotLine(InputLine(apply_modifier(term(line), setting), line.layers.result), line.shared, line.drawn, line.name)
    return Accessors.@set plot.lines = map(give, plot.lines)
end

# The settings that the `Axes` of `plot` and of the plots in its lines give the panel and each of its axes,
# such as `(; title = "Oslo", y2 = (; label = "Rain"))`. All these plots have to agree.
function panel_settings(plot::Graphic)::NamedTuple
    without_points(step) = (; (key => value for (key, value) in pairs(step) if key !== :points)...)
    types = unique(step.axis for step in plot.axes if haskey(step, :axis))
    length(types) <= 1 || throw(ArgumentError(
        "Two Axes settings choose the axis types $(join(types, " and ")); a plot has one."))
    found = foldl((settings, step) -> _merge_theme_settings(settings, without_points(step)), plot.axes; init=(;))
    for line in plot.lines
        term(line) === nothing && continue
        for (key, value) in pairs(panel_settings(term(line)))
            owner = is_axis_name(key) ? "the $key axis" : "the panel"
            found = merge(found, (; key => agree(owner, key, get(found, key, nothing), value)))
        end
    end
    return found
end

# The function that gives the settings of an axis by its name, such as `:y2`: those of `given` and, if they
# have no `scale` or `position`, those of the theme, as in `Theme(Axis = (; yscale = log10))`.
function axis_settings(given::NamedTuple, theme::Union{Nothing,PlotTheme})
    defaults = _theme_block(theme, :Axis)
    function own(name::Symbol)
        letter = axis_letter(name)
        from_theme = (; (key => defaults[Symbol(letter, part)] for (key, part) in (:scale => :scale, :position => :axisposition)
            if haskey(defaults, Symbol(letter, part)))...)
        return merge(from_theme, get(given, name, (;)))
    end
    groups = get(given, :places, SamePlaces[])
    isempty(groups) && return own
    return function (name::Symbol)
        group = findfirst(places -> name in places.names, groups)
        return group === nothing ? own(name) : placed_settings(name, groups[group], own)
    end
end
axis_settings(plot::Graphic) = axis_settings(panel_settings(plot), plot.theme)

# The function that gives the settings of a role by its name: those of an axis, from `axes`, or those of
# `Scales`, such as `(; scale = log10)` for `:color`.
function role_settings(plot::Graphic, axes)
    target(role) = get(_USER_SCALE_ROLES, role, role)
    return role -> is_axis_name(role) ? axes(role) :
        foldl(merge, [(; pairs(_normalize_scale_value(name, value))...) for (name, value) in plot.scales if target(name) === target(role)]; init=(;))
end

# The settings of a block, `plot`, for its line `own`. A line that describes a scale of its own, such as
# `color`, takes nothing from the block for that scale.
function under(plot::Graphic, own::Graphic)::Graphic
    target(role) = get(_USER_SCALE_ROLES, role, role)
    given = Set(target.(first.([own.scales; own.texts])))
    points(step) = haskey(step, :points) ? (; step.points) : (;)
    kept(pairs) = filter(pair -> !(target(first(pair)) in given), pairs)
    return Accessors.setproperties(own; scales=[kept(plot.scales); own.scales], texts=[kept(plot.texts); own.texts],
        axes=[steps_of(points, plot.axes); own.axes], theme=plot.theme, layout=plot.layout)
end

# The plots that hold the lines of the drawn `plot`, in order, each with the settings of its lines.
# A shape added to a sum has no scale of its own: it takes those of the first term.
function plots_of(plot::Graphic)::Vector{Graphic}
    any(line -> term(line) !== nothing, plot.lines) || return [plot]
    bare = Accessors.setproperties(plot; insets=InsetSpec[])
    owner = is_sum(plot) ? first(plots_of(term(plot.lines[findfirst(line -> term(line) !== nothing, plot.lines)]))) : bare
    return reduce(vcat, [term(line) === nothing ? [Accessors.@set owner.lines = [line]] : line.drawn ? plots_of(term(line)) : Graphic[]
        for line in plot.lines])
end

# The lines that `line` draws: itself, or those of its own plot. For a plot, the lines of all its terms.
own_lines(line::PlotLine)::Vector{PlotLine} = term(line) === nothing ? [line] : own_lines(term(line))
own_lines(plot::Graphic)::Vector{PlotLine} = reduce(vcat, map(own_lines, plot.lines); init=PlotLine[])

# The insets that a plot gives the panel: its own, and those of its terms.
gathered(plot::Graphic)::Vector{InsetSpec} =
    reduce(vcat, [gathered(term(line)) for line in plot.lines if term(line) !== nothing]; init=plot.insets)

# The values that `p` maps and the channel that shows each, such as `:color => ColorChannel`.
function shown_channels(p::ProcessedLayer)
    channels = channel_mapping(p)
    return [key => channels[key] for key in Any[eachindex(p.positional); collect(keys(p.primary)); collect(keys(p.named))]
        if hardcoded_mapping(key) === nothing && haskey(channels, key)]
end

# The name of the `index`-th scale of a role. The first has none, as in a plot with one scale.
scale_name(role, index::Int) = index == 1 ? nothing : Symbol(role, " ", index)

const _X_CHANNELS = (XChannel, DeltaXChannel)
const _Y_CHANNELS = (YChannel, DeltaYChannel, ABInterceptChannel)

# The settings of an axis that belong to its scale. The others are attributes of the Makie axis.
const _SCALE_SETTINGS = (:label, :scale, :ticks, :tickformat, :categories, :unit)
# The name of the scale of an axis among those of its channel: none for `x`, `y` and `z`.
axis_scale(name::Symbol) = axis_number(name) == 1 ? nothing : name

"""
Everything that draws the `plots` in one panel, given the settings of its facets, those of the panel and
of each axis, the theme, and the attributes `axis` that override them all:

- `layers`: the processed layers of all lines, each with the values of its groups.
- `runs`: the pair of axes of each Makie axis of the panel, such as `(:x, :y2)`.
- `axes`: the attributes of each of these Makie axes.
- `scales`: the settings of each scale.
- `texts`: the text of each legend entry, by role or name of scale.
"""
function combined(plots::Vector{Graphic}, facet_scales, panel::NamedTuple, settings, theme, axis)
    prepared = map(plots) do plot
        ## The functions of the points in the `Axes` of the plot apply after the analyses.
        functions = Any[step.points for step in plot.axes if haskey(step, :points)]
        lines = isempty(functions) ? plot.lines : retransformed(plot.lines, t -> MovedPoints(functions) ∘ t)
        scales = Dict{Symbol,Dict{Symbol,Any}}()
        for (role, value) in plot.scales
            merge!(get!(Dict{Symbol,Any}, scales, get(_USER_SCALE_ROLES, role, role)), Dict{Symbol,Any}(pairs(_normalize_scale_value(role, value))))
        end
        (; lines, scales)
    end
    ## A line without a name is known by its place among the lines of all plots.
    first_lines = cumsum([0; [length(plot.lines) for plot in prepared]])
    lines_of = map(prepared, first_lines[1:end-1]) do plot, start
        lines = [PlotLine(line.layers, line.shared, line.drawn, something(line.name, Symbol("line ", start + i))) for (i, line) in enumerate(plot.lines)]
        collect(zip(lines, processed_lines(lines, settings)))
    end
    processed = [reduce(vcat, [ps for (line, ps) in lines if line.drawn]; init=Pair{ProcessedLayer,Any}[]) for lines in lines_of]
    drawn_on = Tuple{Symbol,Symbol}[p.axis_names for ps in processed for (p, _) in ps]
    ## The axes that share the places of one that a layer draws on.
    followers = Symbol[name for places in get(panel, :places, ()) for name in keys(places.followers) if any(pair -> main_name(places) in pair, drawn_on)]
    runs, numbers = axis_runs(drawn_on, followers)
    names = unique(Iterators.flatten(runs))
    ## A line that is not drawn still keeps the settings of its axes.
    if all(line -> line.drawn, Iterators.flatten(plot.lines for plot in plots))
        for name in [collect(keys(panel)); collect(Iterators.flatten(linked_names(get(panel, :link, ()))))]
            is_axis_name(name) && axis_number(name) > 1 && !(name in names) && throw(ArgumentError(
                "`Axes` sets the axis `$name`, which no `mapping` of the plot names."))
        end
    end

    ## Plots with equal settings for a channel share its scale, among those that map it.
    text(plot, key) = (i = findlast(((role, _),) -> get(_USER_SCALE_ROLES, role, role) === key, plot.texts); i === nothing ? nothing : last(plot.texts[i]))
    look(i, key) = (get(prepared[i].scales, key, Dict{Symbol,Any}()), text(plots[i], key))
    maps(i, key) = any(((p, _),) -> any(((_, channel),) -> scale_key(channel) === key, shown_channels(p)), processed[i])
    scales = Dict{Symbol,Any}(facet_scales)
    texts = Pair{Symbol,Function}[]
    found = Dict{Symbol,Vector{Any}}()
    for key in unique(values(_USER_SCALE_ROLES))
        found[key] = unique(look(i, key) for i in eachindex(plots) if maps(i, key))
        for i in eachindex(plots)
            unused = look(i, key)
            all(line -> line.drawn, plots[i].lines) || continue
            isequal(unused, (Dict{Symbol,Any}(), nothing)) || any(isequal(unused), found[key]) || throw(ArgumentError(
                "`Scales($(lowercase(string(key))) = ...)` multiplies a plot that maps no $(lowercase(string(key)))."))
        end
        for (index, (given, label)) in enumerate(found[key])
            name = scale_name(lowercase(string(key)), index)
            isempty(given) || (scales[something(name, key)] = (; given...))
            label === nothing || push!(texts, something(name, role(channel_for_symbol(key))) => (label isa Function ? label : _ -> string(label)))
        end
    end

    ## Each layer with the names of its scales and the number of the Makie axis that draws it.
    layers = Pair{ProcessedLayer,Any}[]
    mapped = Set{Symbol}()
    for i in eachindex(plots), (p, primary) in processed[i]
        axis_of(channel) = channel in _X_CHANNELS ? p.axis_names[1] : channel in _Y_CHANNELS ? p.axis_names[2] : channel === ZChannel ? :z : nothing
        name(channel) = axis_of(channel) !== nothing ? axis_scale(axis_of(channel)) :
            haskey(found, scale_key(channel)) ? scale_name(lowercase(string(scale_key(channel))), findfirst(isequal(look(i, scale_key(channel))), found[scale_key(channel)])) : nothing
        scale_names = Dictionary{KeyType,Symbol}()
        for (key, channel) in shown_channels(p)
            name(channel) === nothing || insert!(scale_names, key, name(channel))
            channel in (XChannel, YChannel, ZChannel) && push!(mapped, axis_of(channel))
        end
        push!(layers, ProcessedLayer(p; scale_mapping=scale_names, axes=numbers[length(layers)+1]) => primary)
    end
    for name in mapped
        given = (; (key => value for (key, value) in pairs(settings(name)) if key in _SCALE_SETTINGS)...)
        isempty(given) || (scales[something(axis_scale(name), Symbol(uppercase(string(name))))] = given)
    end

    ## A layer with a position on z draws in 3D.
    type = get(panel, :axis, :z in mapped ? Makie.Axis3 : Makie.Axis)
    type === Makie.Axis || length(runs) == 1 || throw(ArgumentError(
        "Only an `Axis` draws several x or y axes; $(nameof(type)) has one of each."))
    link = linked_names(get(panel, :link, ()))
    allowed = _axis_attributes(type)
    attributes = map(runs) do pair
        found = NamedArguments()
        give!(settings) = foreach(((key, value),) -> set!(found, key, value), pairs(settings))
        theme === nothing || give!(get(makie_theme(theme), nameof(type), Makie.Attributes()))
        give!((; (key => value for (key, value) in pairs(panel) if !(key in (:axis, :link, :places) || is_axis_name(key)))...))
        letters = type === Makie.Axis3 ? (pair..., :z) : pair
        for name in letters
            give!(axis_attributes(name, settings(name)))
            ## An axis whose values no layer maps, such as the y axis of `VLines`, has no scale to take these.
            name in mapped || foreach(key -> haskey(settings(name), key) && set!(found, Symbol(axis_letter(name), key), settings(name)[key]), (:label, :ticks, :tickformat))
        end
        limits = Any[_axis_limit(limits_of(name, [names; :z], settings, link)) for name in letters]
        if type === Makie.PolarAxis
            foreach((key, value) -> value === nothing || set!(found, key, value), (:thetalimits, :rlimits), limits)
        elseif !all(isnothing, limits)
            set!(found, :limits, Tuple(limits))
        end
        if type !== Makie.Axis
            found = filterkeys(key -> key in allowed || type === Makie.PolarAxis && _is_axis_setting(Makie.Axis, Symbol(String(key)[2:end])), found)
            insert!(found, :type, type)
        end
        give!(axis)
        return found
    end
    return (; layers, runs, axes=attributes, scales=_internal_scales(; scales...), texts)
end
