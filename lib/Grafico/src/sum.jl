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
term(line::PlotLine)::Union{Nothing,Graphic} = term(line.layers)
term(line::InputLine)::Union{Nothing,Graphic} = term(line.layer)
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
agree(owner::String, name, a::NamedArguments, b::NamedArguments) =
    merge(a, NamedArguments(key => agree(owner, key, get(a, key, nothing), value) for (key, value) in b))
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
function panel_settings(plot::Graphic)::Dict{Symbol,Any}
    types = unique(step.axis for step in plot.axes if haskey(step, :axis))
    length(types) <= 1 || throw(ArgumentError(
        "Two Axes settings choose the axis types $(join(types, " and ")); a plot has one."))
    ## A later `Axes` replaces a setting, and merges the settings of an axis, such as `y = (; label = "Rain")`.
    found = Dict{Symbol,Any}()
    for step in plot.axes, (key, value) in pairs(step)
        key === :points && continue
        key === :link && (value = link_groups(value))
        old = get(found, key, nothing)
        found[key] = old isa NamedTuple && value isa NamedTuple ? _merge_theme_settings(old, value) : value
    end
    for line in plot.lines
        term(line) === nothing && continue
        for (key, value) in panel_settings(term(line))
            owner = is_axis_name(key) ? "the $key axis" : "the panel"
            found[key] = agree(owner, key, get(found, key, nothing), value)
        end
    end
    return found
end

# The settings of each axis by its name: `settings(:y2)` gives those of `given` and, if they have no `scale`
# or `position`, those of the theme, as in `Theme(Axis = (; yscale = log10))`. An axis that shares the places
# of another one, in `places`, takes some settings from that one.
struct AxisSettings <: Function
    given::Dict{Symbol,Any}
    defaults::Dict{Symbol,Any}
    places::Vector{SamePlaces}
end
function axis_settings(given, theme::Union{Nothing,PlotTheme})
    given = Dict{Symbol,Any}(pairs(given))
    return AxisSettings(given, Dict{Symbol,Any}(pairs(_theme_block(theme, :Axis))), SamePlaces[get(given, :places, ())...])
end
function (settings::AxisSettings)(name::Symbol)::Dict{Symbol,Any}
    (; given, defaults, places) = settings
    function own(name::Symbol)
        letter = axis_letter(name)
        found = Dict{Symbol,Any}()
        for (key, part) in (:scale => :scale, :position => :axisposition)
            haskey(defaults, Symbol(letter, part)) && (found[key] = defaults[Symbol(letter, part)])
        end
        for (key, value) in pairs(get(given, name, (;)))
            found[key] = value
        end
        return found
    end
    group = findfirst(group -> name in group.names, places)
    return group === nothing ? own(name) : placed_settings(name, places[group], own)
end
axis_settings(plot::Graphic) = axis_settings(panel_settings(plot), plot.theme)

# The function that gives the settings of a role by its name: those of an axis, from `axes`, or those of
# `Scales`, such as `(; scale = log10)` for `:color`. A plot inside a block takes the settings of the axes
# from the block; the type stays the same at any depth, so the functions that take it compile once.
struct RoleSettings <: Function
    plot::Graphic
    axes::Function
end
role_settings(plot::Graphic, axes::Function) = RoleSettings(plot, axes)
function (settings::RoleSettings)(role::Symbol)::Dict{Symbol,Any}
    is_axis_name(role) && return settings.axes(role)::Dict{Symbol,Any}
    target(role) = get(_USER_SCALE_ROLES, role, role)
    found = Dict{Symbol,Any}()
    for (name, value) in settings.plot.scales
        target(name) === target(role) || continue
        for (key, setting) in value
            found[key] = setting
        end
    end
    return found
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
    found = Graphic[]
    for line in plot.lines
        if term(line) === nothing
            push!(found, Accessors.@set owner.lines = [line])
        elseif line.drawn
            append!(found, plots_of(term(line)))
        end
    end
    return found
end

# The lines that `line` draws: itself, or those of its own plot. For a plot, the lines of all its terms.
own_lines(line::PlotLine)::Vector{PlotLine} = term(line) === nothing ? [line] : own_lines(term(line))
function own_lines(plot::Graphic)::Vector{PlotLine}
    found = PlotLine[]
    for line in plot.lines
        append!(found, own_lines(line))
    end
    return found
end

# The insets that a plot gives the panel: its own, and those of its terms.
function gathered(plot::Graphic)::Vector{InsetSpec}
    found = copy(plot.insets)
    for line in plot.lines
        term(line) === nothing || append!(found, gathered(term(line)))
    end
    return found
end

# The values that `p` maps and the role of each, such as `:strokecolor => :color`.
function shown_channels(p::ProcessedLayer)::Vector{Pair{KeyType,Any}}
    channels = channel_mapping(p)
    found = Pair{KeyType,Any}[]
    for keys_of in (eachindex(p.positional), keys(p.primary), keys(p.named)), key in keys_of
        hardcoded_mapping(key) === nothing && haskey(channels, key) && push!(found, key => channels[key])
    end
    return found
end

# The name of the `index`-th scale of a role. The first has none, as in a plot with one scale.
scale_name(role, index::Int) = index == 1 ? nothing : Symbol(role, " ", index)

const _X_CHANNELS = (:x, :deltax)
const _Y_CHANNELS = (:y, :deltay, :intercept)

# The settings of an axis that belong to its scale. The others are attributes of the Makie axis.
const _SCALE_SETTINGS = (:label, :scale, :ticks, :tickformat, :categories, :unit)
# The name of the scale of an axis among those of its channel: none for `x`, `y` and `z`.
axis_scale(name::Symbol) = axis_number(name) == 1 ? nothing : name

# The drawn layers of each plot, each with the values of its groups, and the settings that each plot gives its
# scales, by role. A line without a name is known by its place among the lines of all plots.
function processed_plots(plots::Vector{Graphic})::Tuple{Vector{Vector{Pair{ProcessedLayer,NamedArguments}}},Vector{Dict{Symbol,Dict{Symbol,Any}}}}
    processed = Vector{Pair{ProcessedLayer,NamedArguments}}[]
    scales_of = Dict{Symbol,Dict{Symbol,Any}}[]
    numbered = 0
    for plot in plots
        ## The functions of the points in the `Axes` of the plot apply after the analyses.
        functions = Any[]
        for step in plot.axes
            haskey(step, :points) && push!(functions, step.points)
        end
        given = isempty(functions) ? plot.lines : retransformed(plot.lines, steps -> Any[steps; MovedPoints(functions)])
        lines = PlotLine[]
        for line in given
            numbered += 1
            push!(lines, PlotLine(line.layers, line.shared, line.drawn, something(line.name, Symbol("line ", numbered))))
        end
        of_plot = Pair{ProcessedLayer,NamedArguments}[]
        for (line, ps) in zip(lines, processed_lines(lines))
            line.drawn && append!(of_plot, ps)
        end
        push!(processed, of_plot)
        plot_scales = Dict{Symbol,Dict{Symbol,Any}}()
        for (role, value) in plot.scales
            of_role = get!(Dict{Symbol,Any}, plot_scales, get(_USER_SCALE_ROLES, role, role))
            for (key, setting) in value
                of_role[key] = setting
            end
        end
        push!(scales_of, plot_scales)
    end
    return processed, scales_of
end

# What `plot` gives the scale of the role `key`: the settings in `scales`, those of the plot by role, and the
# text of the legend entries.
function scale_given(plot::Graphic, scales::Dict{Symbol,Dict{Symbol,Any}}, key::Symbol)::Tuple{Dict{Symbol,Any},Any}
    text = nothing
    for (role, given) in plot.texts
        get(_USER_SCALE_ROLES, role, role) === key && (text = given)
    end
    return get(scales, key, Dict{Symbol,Any}()), text
end

all_drawn(plot::Graphic)::Bool = all(line -> line.drawn, plot.lines)

# The scales of each role that the plots share: plots with equal settings for a role share its scale, among
# those that map the role. Returns the settings and text of each scale, by role and in order: the first scale of
# `color` is `:color`, the second `Symbol("color 2")`. Adds the settings of each scale to `scales`, and the text
# of its entries to `texts`.
function shared_scales!(scales::Dict{Symbol,NamedArguments}, texts::Vector{Pair{Symbol,Function}}, plots::Vector{Graphic},
        processed::Vector{Vector{Pair{ProcessedLayer,NamedArguments}}}, scales_of::Vector{Dict{Symbol,Dict{Symbol,Any}}})
    function maps(i, key)
        for (p, _) in processed[i], (_, channel) in shown_channels(p)
            channel === key && return true
        end
        return false
    end
    found = Dict{Symbol,Vector{Tuple{Dict{Symbol,Any},Any}}}()
    for key in unique(values(_USER_SCALE_ROLES))
        of_role = found[key] = Tuple{Dict{Symbol,Any},Any}[]
        for i in eachindex(plots)
            given = scale_given(plots[i], scales_of[i], key)
            maps(i, key) && !any(isequal(given), of_role) && push!(of_role, given)
        end
        for i in eachindex(plots)
            unused = scale_given(plots[i], scales_of[i], key)
            all_drawn(plots[i]) || continue
            isequal(unused, (Dict{Symbol,Any}(), nothing)) || any(isequal(unused), of_role) || throw(ArgumentError(
                "`Scales($key = ...)` multiplies a plot that maps no $key."))
        end
        for (index, (given, label)) in enumerate(of_role)
            name = something(scale_name(key, index), key)
            isempty(given) || (scales[name] = _kwdict(given, key))
            label === nothing || push!(texts, name => (label isa Function ? label : _ -> string(label)))
        end
    end
    return found
end

# The attributes of the Makie axis of each pair of axes in `runs`: those of the theme, of the panel, of each axis
# and its limits, then those of `axis`, which override them all. `names` are the axes that the layers draw on,
# and `mapped` those whose values a layer maps.
function run_attributes(runs::Vector{Tuple{Symbol,Symbol}}, names::Vector{Symbol}, mapped::Set{Symbol}, panel::AbstractDict,
        settings, theme::Makie.Attributes, axis)::Vector{Dict{Symbol,Any}}
    ## A layer with a position on z draws in 3D.
    type = get(panel, :axis, :z in mapped ? Makie.Axis3 : Makie.Axis)::AxisType
    type === Makie.Axis || length(runs) == 1 || throw(ArgumentError(
        "Only an `Axis` draws several x or y axes; $(nameof(type)) has one of each."))
    link = linked_names(get(panel, :link, LinkGroups())::LinkGroups)
    allowed = _axis_attributes(type)
    attributes = Dict{Symbol,Any}[]
    for pair in runs
        chosen = Dict{Symbol,Any}()
        for (key, value) in pairs(get(theme, nameof(type), Makie.Attributes())::Makie.Attributes)
            chosen[key] = value
        end
        for (key, value) in panel
            key in (:axis, :link, :places) || is_axis_name(key) || (chosen[key] = value)
        end
        letters = type === Makie.Axis3 ? Symbol[pair..., :z] : Symbol[pair...]
        for name in letters
            merge!(chosen, axis_attributes(name, settings(name)))
            ## An axis whose values no layer maps, such as the y axis of `VLines`, has no scale to take these.
            name in mapped && continue
            for key in (:label, :ticks, :tickformat)
                haskey(settings(name), key) && (chosen[Symbol(axis_letter(name), key)] = settings(name)[key])
            end
        end
        limits = Any[_axis_limit(limits_of(name, [names; :z], settings, link)) for name in letters]
        if type === Makie.PolarAxis
            limits[1] === nothing || (chosen[:thetalimits] = limits[1])
            limits[2] === nothing || (chosen[:rlimits] = limits[2])
        elseif !all(isnothing, limits)
            chosen[:limits] = Tuple(limits)
        end
        if type !== Makie.Axis
            for key in collect(keys(chosen))
                key in allowed || type === Makie.PolarAxis && _is_axis_setting(Makie.Axis, Symbol(String(key)[2:end])) || delete!(chosen, key)
            end
            chosen[:type] = type
        end
        for (key, value) in pairs(axis)
            chosen[key] = value
        end
        push!(attributes, chosen)
    end
    return attributes
end

# Throw an error if Makie cannot draw the axis `name` with the function `scale`, because it knows no inverse.
function check_scale(name::Symbol, scale)
    Makie.inverse_transform(scale) === nothing && throw(ArgumentError(
        "The scale `$scale` of the axis `$name` has no inverse that Makie knows. Take one that has, such as `log10`, `log2`, `log` or `sqrt`, or give both functions with `Makie.ReversibleScale`."))
    return nothing
end

"""
Everything that draws the `plots` in one panel, given the settings of its facets, those of the panel and
of each axis, the Makie theme of the plot, and the attributes `axis` that override them all:

- `layers`: the processed layers of all lines, each with the values of its groups.
- `runs`: the pair of axes of each Makie axis of the panel, such as `(:x, :y2)`.
- `axes`: the attributes of each of these Makie axes.
- `scales`: the settings of each scale.
- `texts`: the text of each legend entry, by role or name of scale.
"""
function combined(plots::Vector{Graphic}, facet_scales, panel::AbstractDict, settings, theme::Makie.Attributes, axis)::@NamedTuple{
        layers::Vector{Pair{ProcessedLayer,NamedArguments}}, runs::Vector{Tuple{Symbol,Symbol}}, axes::Vector{Dict{Symbol,Any}}, scales::Scales,
        texts::Vector{Pair{Symbol,Function}}}
    processed, scales_of = processed_plots(plots)
    ## The pair of axes that each layer draws on, and the axes that share the places of one of them.
    drawn_on = Tuple{Symbol,Symbol}[p.axis_names for of_plot in processed for (p, _) in of_plot]
    followers = Symbol[]
    for places in get(panel, :places, SamePlaces[])::Vector{SamePlaces}
        any(pair -> main_name(places) in pair, drawn_on) && append!(followers, keys(places.followers))
    end
    runs, numbers = axis_runs(drawn_on, followers)
    names = unique(Symbol[name for run in runs for name in run])
    ## A line that is not drawn still keeps the settings of its axes.
    if all(all_drawn, plots)
        set = Symbol[collect(keys(panel)); reduce(vcat, linked_names(get(panel, :link, LinkGroups())::LinkGroups); init = Symbol[])]
        for name in set
            is_axis_name(name) && axis_number(name) > 1 && !(name in names) && throw(ArgumentError(
                "`Axes` sets the axis `$name`, which no `mapping` of the plot names."))
        end
    end

    scales = Dict{Symbol,NamedArguments}(key => _kwdict(value, key) for (key, value) in facet_scales)
    texts = Pair{Symbol,Function}[]
    found = shared_scales!(scales, texts, plots, processed, scales_of)

    ## Each layer with the names of its scales and the number of the Makie axis that draws it.
    layers = Pair{ProcessedLayer,NamedArguments}[]
    mapped = Set{Symbol}()
    for i in eachindex(plots), (p, primary) in processed[i]
        axis_of(channel) = channel in _X_CHANNELS ? p.axis_names[1] : channel in _Y_CHANNELS ? p.axis_names[2] : channel === :z ? :z : nothing
        name(channel) = axis_of(channel) !== nothing ? axis_scale(axis_of(channel)) :
            haskey(found, channel) ? scale_name(channel, findfirst(isequal(scale_given(plots[i], scales_of[i], channel)), found[channel])) : nothing
        scale_names = OrderedDict{KeyType,Symbol}()
        for (key, channel) in shown_channels(p)
            name(channel) === nothing || (scale_names[key] = name(channel))
            channel in (:x, :y, :z) && push!(mapped, axis_of(channel))
        end
        push!(layers, Pair{ProcessedLayer,NamedArguments}(ProcessedLayer(p; scale_mapping=scale_names, axes=numbers[length(layers)+1]), primary))
    end
    ## The settings of an axis that belong to its scale.
    for name in mapped
        given = Dict{Symbol,Any}(key => value for (key, value) in pairs(settings(name)) if key in _SCALE_SETTINGS)
        haskey(given, :scale) && check_scale(name, given[:scale])
        isempty(given) || (scales[something(axis_scale(name), name)] = _kwdict(given, name))
    end
    axes = run_attributes(runs, names, mapped, panel, settings, theme, axis)
    return (; layers, runs, axes, scales=Scales(OrderedDict{Symbol, NamedArguments}(scales)), texts)
end
