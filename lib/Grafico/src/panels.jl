# Panels and their axes. A panel has the axes that its layers name in `mapping`, such as `x`, `y` and
# `y2`. An axis of Makie has one x and one y axis, so the panel draws several of them over each other,
# one for each run of layers with the same x and y axis:
#
#     mapping(y2 = :rain) * visual(BarPlot)     (:x, :y2)    second Makie axis, drawn over the first
#     mapping(y = :air) * visual(Lines)         (:x, :y)     third
#     mapping(y = :feels) * visual(Lines)       (:x, :y)     the same one
#
# The first Makie axis holds the lowest numbers, here `(:x, :y)`, so that the grid lines of `x` and `y`
# are behind all plots, and shows the panel's background and spines. The others are transparent.
#
# The first axis of a side stands at the edge of the panel. A Makie axis without width, or without height,
# draws each further one in a column or row of its own:
#
#     column    1     2         3     4
#             ┌─────┬─────────┬─────┬────────┐
#             │ y3  │ y panel │     │ legend │     y and y3 on the left, y2 and y4 on the right
#             │     │      y2 │ y4  │        │
#             └─────┴─────────┴─────┴────────┘

side(name::Symbol, settings) = get(settings(name), :position, axis_letter(name) === :x ? :bottom : :left)
offset(name::Symbol, settings) = get(settings(name), :offset, nothing)

# The names of `axes`, a list of pairs such as `(:x, :y2)`, for the letter `:x` or `:y`, by number.
axis_names(axes, letter::Symbol)::Vector{Symbol} = sort(unique(pair[letter === :x ? 1 : 2] for pair in axes); by=axis_number)

# The pair of axes of each Makie axis of a panel, and the number of the Makie axis that draws each layer,
# given the pair of each layer in drawing order. The axes `followers`, which share the places of another
# one, have no layers. Each needs a Makie axis too.
function axis_runs(pairs::Vector{Tuple{Symbol,Symbol}}, followers::Vector{Symbol}=Symbol[])
    isempty(pairs) && return [(:x, :y)], Int[]
    runs = [(first(axis_names(pairs, :x)), first(axis_names(pairs, :y)))]
    numbers = map(pairs) do pair
        last(runs) == pair || push!(runs, pair)
        length(runs)
    end
    for name in followers
        any(pair -> name in pair, runs) || push!(runs, axis_letter(name) === :x ? (name, first(runs)[2]) : (first(runs)[1], name))
    end
    return runs, numbers
end

# The Makie attributes that the settings of one axis give, such as `:ylabelsize => 12`.
function axis_attributes(name::Symbol, settings::NamedTuple)::Dict{Symbol,Any}
    letter = axis_letter(name)
    found = Dict{Symbol,Any}()
    if haskey(settings, :color)
        foreach(part -> found[Symbol(letter, part)] = settings.color, (:labelcolor, :ticklabelcolor, :tickcolor, :minortickcolor))
    end
    for (key, value) in pairs(settings)
        key in (:color, :limits, :categories, :unit, :offset, :label, :ticks, :tickformat, :spinecolor, :spinevisible, :places) && continue
        found[Symbol(letter, key === :position ? :axisposition : key)] = value
    end
    return found
end

# The name of the first axis in the group that `link` gives `name`, such as `:y` for `:y2` after
# `link = (:y, :y2)`. Without a group, it is the axis itself.
function linked_to(name::Symbol, link)::Symbol
    group = findfirst(group -> name in group, collect(_link_groups(link)))
    return group === nothing ? name : first(collect(_link_groups(link))[group])
end

# The limits of an axis: its own, or those that another axis of its group in `link` sets.
function limits_of(name::Symbol, names, settings, link)
    group = filter(other -> linked_to(other, link) === linked_to(name, link), names)
    return foldl((found, other) -> agree("the linked axes $(join(group, " and "))", :limits, found, get(settings(other), :limits, nothing)), group; init=nothing)
end

# The step from a cell to the one beyond each of its sides, in rows and columns.
const _BEYOND = (; left=(0, -1), right=(0, 1), top=(-1, 0), bottom=(1, 0))

# The settings of an axis, without its letter, that show its ticks and their numbers.
const _TICKS = (:ticklabelsvisible, :ticksvisible, :minorticksvisible)

# The distance in pixels between an axis and the numbers and label of the one before it.
const _AXIS_GAP = 14

"""
Place the panels of `grid`, whose element `[i, j, k]` is the `k`-th Makie axis of the panel in row `i` and
column `j`, with the further axes, the labels of the facets, and the axis labels that several panels share.
`runs` are the pairs of axes of the Makie axes, and `build` makes the `BlockSpec` of an element.
Returns the cells, the links, which panels are `present`, the cell of a panel and the functions `row` and
`col` that turn the row or column of a panel into that of the cells, also for one beyond the panels. `gaps`
are the gaps between the cells that belong to one panel, such as `(2, 3) => Fixed(14)` after column 3.
"""
function place_panels(grid::Array{AxisSpecEntries,3}, runs, settings, link, build; facet)
    nrows, ncols, _ = size(grid)
    panels = CartesianIndices((nrows, ncols))
    names = [axis_names(runs, :x); axis_names(runs, :y)]
    categorical = first(grid).categoricalscales
    wraps, rows, cols = (extract_single(channel, categorical) for channel in (WrapChannel, RowChannel, ColChannel))
    facets = any(!isnothing, (wraps, rows, cols))
    attributes(panel, k) = grid[panel, k].axis.attributes
    is2d = isaxis2d(first(grid))

    ## Which axes each panel draws in. A wrapped grid leaves out the panels without data.
    draws(name, panel) = any(k -> name in runs[k] && !isempty(grid[panel, k].entries), eachindex(runs))
    uses(name, panel) = draws(name, panel) || draws(main_axis(name, settings), panel)
    present = [wraps === nothing || any(k -> !isempty(grid[panel, k].entries), eachindex(runs)) for panel in panels]
    first_run(name, panel) = something(findfirst(k -> name in runs[k] && !isempty(grid[panel, k].entries), eachindex(runs)),
        findfirst(k -> name in runs[k], eachindex(runs)))

    ## How the panels link each axis, and share its ticks and its label.
    option(prefix, name, suffix) = get(facet, Symbol(prefix, axis_letter(name), suffix), automatic)
    look(name, panel, key) = to_value(get(attributes(panel, first_run(name, panel)), Symbol(axis_letter(name), key), nothing))
    function same_in(name, area, keys...)
        found = [Tuple(look(name, panel, key) for key in keys) for panel in area if present[panel] && uses(name, panel)]
        return allequal(found)
    end
    function mode_of(name)
        lines = axis_letter(name) === :x ? eachcol(panels) : eachrow(panels)
        keys = is2d ? (:label, :scale) : (:label,)
        return normalize_link(option(:link, name, :axes), axis_letter(name), same_in(name, panels, keys...), all(line -> same_in(name, line, keys...), lines))
    end
    modes = Dict(name => facets ? mode_of(linked_to(name, link) in names ? linked_to(name, link) : name) : :all for name in names)
    shares_ticks = Dict(name => facets && normalize_share_ticks(option(:share, name, :ticks), modes[name], axis_letter(name)) for name in names)
    same_label = Dict(name => same_in(name, panels, :label) for name in names)
    shares_label = Dict(name => facets ? normalize_share_label(option(:share, name, :label), axis_letter(name), same_label[name], shares_ticks[name]) : :none for name in names)
    for name in names
        shares_label[name] === :all && !same_label[name] &&
            different_labels(name, unique(look(name, panel, :label) for panel in panels if present[panel] && uses(name, panel)))
    end

    ## An axis stands beside a row or column of panels only if one of them draws in it.
    function used(name, panel)
        area = modes[name] === :none ? [panel] : axis_letter(name) === :x ? panels[:, panel[2]] : panels[panel[1], :]
        any(p -> uses(name, p), area) && return true
        return name in first(runs) && !any(p -> any(other -> axis_letter(other) === axis_letter(name) && uses(other, p), names), area)
    end
    stands(name, panel) = present[panel] && used(name, panel)
    ## The next panel on the side of an axis, or `nothing` if the panel is an outer one.
    function next_panel(name, panel)
        beyond = Tuple(panel) .+ _BEYOND[side(name, settings)]
        return checkbounds(Bool, present, beyond...) && present[beyond...] ? CartesianIndex(beyond) : nothing
    end
    has_ticks(name, panel) = stands(name, panel) && (!shares_ticks[name] || next_panel(name, panel) === nothing)
    ## An inner panel keeps a label that differs from that of the next panel.
    function has_label(name, panel)
        stands(name, panel) || return false
        next = next_panel(name, panel)
        return shares_label[name] === :none || next === nothing || look(name, panel, :label) != look(name, next, :label)
    end
    shown(name, panel) = has_ticks(name, panel) || has_label(name, panel)
    ## The axes of a side of a panel: those at its edge, and those away from it, from the nearest.
    function standing(panel, at)
        there = filter(name -> side(name, settings) === at && used(name, panel), names)
        nearest = findfirst(name -> offset(name, settings) === nothing, there)
        at_edge(name) = offset(name, settings) == 0 || nearest !== nothing && there[nearest] === name
        return filter(at_edge, there), sort(filter(!at_edge, there); by=name -> something(offset(name, settings), Inf))
    end
    away(panel, at) = filter(((_, name),) -> shown(name, panel), collect(enumerate(last(standing(panel, at)))))

    ## The columns and rows of the cells: those of the panels, with room for the further axes on both sides.
    most(at, area) = maximum(panel -> maximum(first, away(panel, at); init=0), area)
    before, after = [most(:left, col) for col in eachcol(panels)], [most(:right, col) for col in eachcol(panels)]
    above, below = [most(:top, row) for row in eachrow(panels)], [most(:bottom, row) for row in eachrow(panels)]
    place(before, after) = cumsum([0; (before .+ after .+ 1)[1:end-1]]) .+ before .+ 1
    panel_rows, panel_cols = place(above, below), place(before, after)
    cell(panel, step=(0, 0)) = (panel_rows[panel[1]], panel_cols[panel[2]]) .+ step

    ## What each Makie axis shows. The first one that has an axis shows it, if it stands at the edge.
    kept = [present[panel] && (k == 1 || !isempty(grid[panel, k].entries) ||
        any(name -> used(name, panel) && !draws(name, panel) && first_run(name, panel) == k, runs[k])) for panel in panels, k in eachindex(runs)]
    grid_axis(letter, panel) = names[findfirst(name -> axis_letter(name) === letter && used(name, panel), names)]
    owner(name, panel) = findfirst(k -> kept[panel, k] && name in runs[k], eachindex(runs))
    further = Dict{Tuple{Symbol,CartesianIndex{2}},Tuple{AxisSpec,Tuple{Int,Int}}}()
    exact = Dict{Tuple{Int,Int},Dict{Symbol,Any}}()
    gaps = Dict{Tuple{Int,Int},Fixed}()
    for panel in panels
        present[panel] && is2d || continue
        for k in eachindex(runs), name in runs[k]
            kept[panel, k] || continue
            letter, own = axis_letter(name), owner(name, panel) == k
            here = own && name in first(standing(panel, side(name, settings)))
            here && has_label(name, panel) || set!(attributes(panel, k), Symbol(letter, :labelvisible), false)
            here && has_ticks(name, panel) || foreach(part -> set!(attributes(panel, k), Symbol(letter, part), false), _TICKS)
            ## The grid lines are those of the first axis in the panel, and of those that ask for them.
            for part in (:gridvisible, :minorgridvisible)
                own && (name === grid_axis(letter, panel) || haskey(settings(name), part)) || set!(attributes(panel, k), Symbol(letter, part), false)
            end
        end
        for k in 2:length(runs)
            merge!(attributes(panel, k), NamedArguments((; titlevisible=false, subtitlevisible=false, backgroundcolor=:transparent,
                (Symbol(at, :spinevisible) => false for at in keys(_BEYOND))...)))
        end
        for at in keys(_BEYOND)
            at_edge = filter(name -> shown(name, panel), first(standing(panel, at)))
            isempty(at_edge) || foreach(((key, value),) -> set!(attributes(panel, 1), key, value), spine_attributes(first(at_edge), at, settings))
            ## The numbers of an axis next to an empty cell reach into that cell.
            beyond = Tuple(panel) .+ _BEYOND[at]
            any(name -> shares_ticks[name], at_edge) && checkbounds(Bool, present, beyond...) && !present[beyond...] &&
                (get!(Dict{Symbol,Any}, exact, cell(panel))[at] = Protrusion(0))
            for (step, name) in away(panel, at)
                position = cell(panel, step .* _BEYOND[at])
                spec = further_axis(name, at, settings, attributes(panel, owner(name, panel)), position)
                has_label(name, panel) || set!(spec.attributes, Symbol(axis_letter(name), :labelvisible), false)
                has_ticks(name, panel) || foreach(part -> set!(spec.attributes, Symbol(axis_letter(name), part), false), _TICKS)
                further[(name, panel)] = (spec, position)
                inner = cell(panel, (step - 1) .* _BEYOND[at])
                gap = axis_letter(name) === :x ? (1, min(position[1], inner[1])) : (2, min(position[2], inner[2]))
                gaps[gap] = Fixed(offset(name, settings) === nothing ? _AXIS_GAP : 0)
                offset(name, settings) === nothing && continue
                ## The cell before this axis takes exactly the room up to the offset.
                previous = step == 1 ? 0 : something(offset(last(standing(panel, at))[step-1], settings), 0)
                get!(Dict{Symbol,Any}, exact, inner)[at] = Protrusion(offset(name, settings) - previous)
            end
        end
    end

    ## The titles stand above the outermost axis on top. The label of a facet there is that title too.
    function title_attributes(panel)
        on_top = away(panel, :top)
        isempty(on_top) || return first(further[(last(last(on_top)), panel)]).attributes
        at_edge = filter(name -> shown(name, panel), first(standing(panel, :top)))
        return attributes(panel, isempty(at_edge) ? 1 : owner(first(at_edge), panel))
    end
    for panel in panels
        target = present[panel] && is2d ? title_attributes(panel) : attributes(panel, 1)
        target === attributes(panel, 1) && continue
        for (key, value) in collect(pairs(attributes(panel, 1)))
            occursin(r"^(sub)?title", String(key)) && set!(target, key, value)
        end
        foreach(key -> set!(target, key, get(attributes(panel, 1), key, true)), (:titlevisible, :subtitlevisible))
        foreach(key -> set!(attributes(panel, 1), key, false), (:titlevisible, :subtitlevisible))
    end

    ## With an axis on the right, the labels of the rows take a column of their own.
    beside = rows !== nothing && rows.props.legend && any(name -> side(name, settings) === :right, names)
    total = (last(panel_rows) + last(below), last(panel_cols) + last(after) + beside)
    beside && (gaps[(2, total[2] - 1)] = Fixed(0))
    cells = Pair{Any,Any}[]
    if facets
        top_axis = any(name -> side(name, settings) === :top, names)
        labels(scale) = scale === nothing || !scale.props.legend ? [] : zip(plotvalues(scale), datalabels(scale))
        above_panel(panel, text) = if !top_axis
            push!(cells, (cell(panel)..., Top()) => facet_label(attributes(panel, 1), text, :top))
        else
            foreach(((key, value),) -> set!(title_attributes(panel), key, value), (:title => text, :titlevisible => true))
        end
        foreach(((index, text),) -> above_panel(CartesianIndex(index), text), labels(wraps))
        foreach(((index, text),) -> above_panel(CartesianIndex(1, index), text), labels(cols))
        for (index, text) in labels(rows)
            position = beside ? (panel_rows[index], total[2]) : (cell(CartesianIndex(index, ncols))..., Right())
            push!(cells, position => facet_label(attributes(CartesianIndex(index, ncols), 1), text, :right; tellheight=!beside))
        end
    end

    ## One label for an axis that several rows or columns of panels show.
    spans = Any[]
    for name in names
        is2d && shares_label[name] === :all && any(panel -> has_label(name, panel), panels) || continue
        letter, at = axis_letter(name), side(name, settings)
        outer = letter === :x ? panels[at === :top ? 1 : nrows, :] : panels[:, at === :left ? 1 : ncols]
        edges = filter(panel -> has_label(name, panel), outer)
        (isempty(edges) || length(outer) == 1) && continue
        spec_of(panel) = haskey(further, (name, panel)) ? first(further[(name, panel)]).attributes : attributes(panel, owner(name, panel))
        ## The axis can stand at the edge in one row and away from it in another.
        allequal(panel -> haskey(further, (name, panel)), edges) || continue
        reference = spec_of(first(edges))
        text = to_value(get(reference, Symbol(letter, :label), ""))
        (text === nothing || text == "" || to_value(get(reference, Symbol(letter, :labelvisible), true)) === false) && continue
        foreach(panel -> has_label(name, panel) && set!(spec_of(panel), Symbol(letter, :labelvisible), false), panels)
        push!(spans, (; name, at, edges, reference))
    end

    ## The blocks, their links, and the columns that hold only an axis.
    blocks = Dict{Any,Makie.BlockSpec}()
    linked = Dict{Any,Vector{Makie.BlockSpec}}()
    function link!(name, panel, block)
        group = modes[name] === :all ? 0 : modes[name] === :none ? Tuple(panel) : panel[axis_letter(name) === :x ? 2 : 1]
        push!(get!(linked, (axis_letter(name), linked_to(name, link), group), Makie.BlockSpec[]), block)
    end
    function exactly!(attributes, position)
        haskey(exact, position) && set!(attributes, :alignmode, Mixed(; exact[position]...))
        return attributes
    end
    for k in eachindex(runs), panel in panels
        kept[panel, k] || continue
        is2d && exactly!(attributes(panel, k), cell(panel))
        block = blocks[(panel, k)] = build(CartesianIndex(panel, k))
        push!(cells, cell(panel) => block)
        is2d || continue
        block.then(AxisNames(runs[k]))
        foreach(name -> link!(name, panel, block), runs[k])
    end
    for ((name, panel), (spec, position)) in sort!(collect(further); by=((key, _),) -> (Tuple(key[2]), key[1]))
        exactly!(spec.attributes, position)
        block = blocks[(name, panel)] = _axis_spec(spec, Makie.PlotSpec[])
        block.then(AxisNames(axis_letter(name) === :x ? (name, nothing) : (nothing, name)))
        push!(cells, position => block)
        link!(name, panel, block)
    end
    for panel in panels
        together = [blocks[(panel, k)] for k in eachindex(runs) if kept[panel, k]]
        hook = ZoomTogether(length(together))
        length(together) > 1 && foreach(block -> block.then(hook), together)
    end
    for (; name, at, edges, reference) in spans
        found = [get(() -> blocks[(panel, owner(name, panel))], blocks, (name, panel)) for panel in edges]
        position = haskey(further, (name, first(edges))) ? last(further[(name, first(edges))]) : cell(first(edges))
        drawn = filter(panel -> uses(name, panel), panels)
        along = axis_letter(name) === :x ? extrema(panel -> panel_cols[panel[2]], drawn) : extrema(panel -> panel_rows[panel[1]], drawn)
        area = axis_letter(name) === :x ? (position[1], range(along...)) : (range(along...), position[2])
        push!(cells, (area..., (; left=Left(), right=Right(), top=Top(), bottom=Bottom())[at]) => span_label(found, reference, name, at))
    end
    links(letter) = Vector{Makie.BlockSpec}[group for ((of, _, _), group) in linked if of === letter && length(group) > 1]

    row(i) = i < 1 ? i : i > nrows ? total[1] + i - nrows : panel_rows[i]
    col(j) = j < 1 ? j : j > ncols ? total[2] + j - ncols : panel_cols[j]
    return (; cells, xaxislinks=links(:x), yaxislinks=links(:y), present, cell, row, col, size=total, gaps)
end

# `grid` with the sizes and gaps in `settings`, those of a `Layout`, which count the panels and the cells
# beyond them, such as that of the legend. `shift` is the number of rows and columns before the panels.
function sized_layout(grid::Makie.GridLayoutSpec, placed, shift, settings)
    found = Dict{Symbol,Any}(key => _unobserve(value) for (key, value) in pairs(settings) if !(key in _PANEL_LAYOUT_KEYS))
    isempty(found) && isempty(placed.gaps) && return grid
    for (dim, sizes, gaps) in ((1, :rowsizes, :rowgaps), (2, :colsizes, :colgaps))
        inside = Dict(index + shift[dim] => gap for ((d, index), gap) in placed.gaps if d == dim)
        count = length(getproperty(grid, sizes))
        ## The gaps between two panels, or a panel and a legend, and the first cell of each of them.
        between = [index for index in 1:count-1 if !haskey(inside, index)]
        gap = pop!(found, gaps, nothing)
        given = gap isa AbstractVector ? Dict(zip(between, gap)) : gap === nothing ? Dict() : Dict(index => gap for index in between)
        fixed(value) = value isa Real ? Fixed(value) : value
        isempty(given) && isempty(inside) || (found[gaps] = Makie.GridLayoutBase.GapSize[
            haskey(inside, index) ? inside[index] : fixed(get(given, index, getproperty(grid, gaps)[index])) for index in 1:count-1])
        haskey(found, sizes) || continue
        value = found[sizes]
        isempty(inside) && !(value isa AbstractVector) && continue
        at = dim == 1 ? placed.row : placed.col
        places = filter(<=(count), [collect(1:shift[dim]); [at(i) + shift[dim] for i in 1:count]])
        given = Dict(zip(places, value isa AbstractVector ? value : fill(value, length(places))))
        found[sizes] = Makie.GridLayoutBase.ContentSize[fixed(get(given, index, Makie.Auto())) for index in 1:count]
    end
    return S.GridLayout(grid.content; grid.colsizes, grid.rowsizes, grid.colgaps, grid.rowgaps, grid.alignmode, grid.tellheight, grid.tellwidth,
        grid.halign, grid.valign, grid.xaxislinks, grid.yaxislinks, found...)
end

# The spine that an axis at the edge of a panel stands on, as attributes of that side.
function spine_attributes(name::Symbol, at::Symbol, settings)
    given = settings(name)
    found = Pair{Symbol,Any}[]
    haskey(given, :spinecolor) ? push!(found, Symbol(at, :spinecolor) => given.spinecolor) :
        haskey(given, :color) && push!(found, Symbol(at, :spinecolor) => given.color)
    haskey(given, :spinevisible) && push!(found, Symbol(at, :spinevisible) => given.spinevisible)
    return found
end

# The Makie axis that draws only the axis `name`, away from its panel. `panel` holds the attributes of the
# Makie axis of the panel with the same scale.
# TODO: with an `aspect`, the panel fills only part of its cell, but this axis has the size of the cell.
function further_axis(name::Symbol, at::Symbol, settings, panel::NamedArguments, position)
    letter, other, thickness, len = axis_letter(name) === :x ? (:x, :y, :height, :width) : (:y, :x, :width, :height)
    found = NamedArguments()
    ## The Makie axis of the panel hides the label, numbers and ticks that this one shows.
    drawn_here = (:labelvisible, _TICKS...)
    for (key, value) in pairs(panel)
        startswith(String(key), String(letter)) && !(key in Symbol.(letter, drawn_here)) && set!(found, key, value)
    end
    for part in drawn_here
        haskey(settings(name), part) && set!(found, Symbol(letter, part), settings(name)[part])
        set!(found, Symbol(other, part), false)
    end
    foreach(part -> (set!(found, Symbol(:x, part), false); set!(found, Symbol(:y, part), false)), (:gridvisible, :minorgridvisible))
    foreach(spine -> set!(found, Symbol(spine, :spinevisible), spine === at), keys(_BEYOND))
    foreach(((key, value),) -> set!(found, key, value), spine_attributes(name, at, settings))
    limits = to_value(get(panel, :limits, (nothing, nothing)))
    merge!(found, NamedArguments((; limits=letter === :x ? (limits[1], nothing) : (nothing, limits[2]), backgroundcolor=:transparent, thickness => 0)))
    haskey(panel, len) && set!(found, len, panel[len])
    return AxisSpec(Axis, position, found)
end

# The label of a facet, above its panel or on the right of its row, in the style of the titles.
function facet_label(attributes::NamedArguments, text, at::Symbol; tellheight=true)
    defaults = Makie.block_defaults(Axis, Dict(), nothing)
    style = (; (key => to_value(get(attributes, Symbol(:title, key), defaults[Symbol(:title, key)])) for key in (:color, :font, :size, :visible))...)
    padding = ntuple(i -> i == (at === :right ? 1 : 3) ? defaults[:titlegap] : 0.0f0, 4)
    return S.Label(; text, rotation=at === :right ? -π / 2 : 0.0, padding, style.color, style.font, fontsize=style.size, style.visible, tellheight)
end

# The hook that keeps the label of several panels as far away as the widest numbers of their axes need.
struct _SpanLabelState
    axes::Vector{Makie.Axis}
    label::Base.RefValue{Union{Nothing, Makie.Label}}
    connected::Base.RefValue{Bool}
end
_SpanLabelState() = _SpanLabelState(Makie.Axis[], Ref{Union{Nothing, Makie.Label}}(nothing), Ref(false))

const _SPAN_LABEL_OBSERVERS = WeakKeyDict{Any, Vector{Any}}()

struct _SpanLabelHook <: Function
    states::WeakKeyDict{Any, _SpanLabelState}
    expected::Int
    name::Symbol
    at::Symbol
end

function _connect_span_label!(state::_SpanLabelState, expected::Int, var::Symbol, at::Symbol)
    state.connected[] && return nothing
    lbl = state.label[]
    (lbl === nothing || length(state.axes) < expected) && return nothing
    state.connected[] = true
    ## The padding of a label is (left, right, bottom, top). It leaves room towards the panels.
    index = (; right=1, left=2, top=3, bottom=4)[at]
    ref_ax = first(state.axes)
    old = get(_SPAN_LABEL_OBSERVERS, lbl.padding, nothing)
    old === nothing || foreach(Makie.Observables.off, old)
    pad_obs = getproperty(ref_ax, Symbol(var, :labelpadding))
    prots = [protrusionsobservable(ax) for ax in state.axes]
    update_padding(p, xs...) = begin
        protrusion = maximum(x -> getproperty(x, at), xs)
        lbl.padding[] = ntuple(i -> i == index ? Float32(protrusion + p) : 0.0f0, 4)
    end
    obs_fns = Any[Makie.onany(update_padding, pad_obs, prots...)]
    _SPAN_LABEL_OBSERVERS[lbl.padding] = obs_fns
    update_padding(pad_obs[], (p[] for p in prots)...)
    return nothing
end

function (hook::_SpanLabelHook)(ax::Makie.Axis)
    state = get!(_SpanLabelState, hook.states, get_layout(ax))
    any(a -> a === ax, state.axes) || push!(state.axes, ax)
    _connect_span_label!(state, hook.expected, axis_letter(hook.name), hook.at)
    return nothing
end

function (hook::_SpanLabelHook)(lbl::Makie.Label)
    state = get!(_SpanLabelState, hook.states, get_layout(lbl))
    state.label[] = lbl
    _connect_span_label!(state, hook.expected, axis_letter(hook.name), hook.at)
    return nothing
end

# The label of the axis `name` beside or below all the panels of `edges`, whose axes show its numbers.
function span_label(edges::Vector{Makie.BlockSpec}, attributes, name::Symbol, at::Symbol)
    letter = axis_letter(name)
    defaults = Makie.block_defaults(Axis, Dict(), nothing)
    style = (; (key => to_value(get(attributes, Symbol(letter, :label, key), defaults[Symbol(letter, :label, key)])) for key in (:color, :font, :size))...)
    label = S.Label(; text=to_value(attributes[Symbol(letter, :label)]), rotation=letter === :x ? 0.0 : at === :left ? π / 2 : -π / 2,
        style.color, style.font, fontsize=style.size, (letter === :x ? :tellwidth : :tellheight) => false)
    hook = _SpanLabelHook(WeakKeyDict{Any,_SpanLabelState}(), length(edges), name, at)
    foreach(edge -> edge.then(hook), edges)
    label.then(hook)
    return label
end

# Marks the spec of a Makie axis with the names of the axes it draws, such as `(:x, :y2)`, so that a
# `Layout` of several figures links the axes with the same name.
struct AxisNames <: Function
    names::Tuple{Union{Nothing,Symbol},Union{Nothing,Symbol}}
end
(::AxisNames)(_) = nothing

function axis_name(block::Makie.BlockSpec, letter::Symbol)
    for hook in block.then_funcs
        hook isa AxisNames && return hook.names[letter === :x ? 1 : 2]
    end
    return letter
end
