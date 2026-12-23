# Composition settings operate on Makie's own layout and axis specifications.
# Copy the specifications, not their data, so cached child plots stay reusable.
function _copy_layout(block::Makie.BlockSpec, copies)
    get!(copies, block) do
        copy = Makie.BlockSpec(block.type, Base.copy(block.kwargs), block.plots)
        union!(copy.then_funcs, block.then_funcs)
        copy
    end
end

function _copy_layout(grid::Makie.GridLayoutSpec, copies)
    cells = [position => _copy_layout(child, copies) for (position, child) in grid.content]
    links(groups) = Vector{Makie.BlockSpec}[Makie.BlockSpec[copies[axis] for axis in group] for group in groups]
    S.GridLayout(cells;
        grid.colsizes, grid.rowsizes, grid.colgaps, grid.rowgaps,
        grid.alignmode, grid.tellheight, grid.tellwidth, grid.halign, grid.valign,
        xaxislinks = links(grid.xaxislinks), yaxislinks = links(grid.yaxislinks))
end

# The axes of one ordinary panel belong directly in the parent grid. This lets Makie align
# its plotting area with its neighbours, including their different decorations.
function _panel_content(grid::Makie.GridLayoutSpec)
    alone = !isempty(grid.content) && grid.colsizes == [Makie.Auto()] &&
        grid.rowsizes == [Makie.Auto()] && grid.alignmode == Makie.Inside() &&
        grid.tellheight && grid.tellwidth
    in_panel((position, child)) = position == (1:1, 1:1, Makie.GridLayoutBase.Inner()) &&
        child isa Makie.BlockSpec && child.type in (:Axis, :Axis3)
    return alone && all(in_panel, grid.content) ? last.(grid.content) : [grid]
end
_panel_content(block) = [block]

function _layout_axes(block::Makie.BlockSpec)
    block.type === :Axis ? [block] : Makie.BlockSpec[]
end
_layout_axes(grid::Makie.GridLayoutSpec) =
    reduce(vcat, (_layout_axes(child) for (_, child) in grid.content); init = Makie.BlockSpec[])

function _layout_links(grid::Makie.GridLayoutSpec, dimension)
    groups = copy(getproperty(grid, Symbol(dimension, :axislinks)))
    for (_, child) in grid.content
        child isa Makie.GridLayoutSpec || continue
        append!(groups, _layout_links(child, dimension))
    end
    groups
end

function _layout_groups(records, dimension, mode)
    mode === :none && return Vector{typeof(records)}()
    mode === :all && return [records]
    groups = Dict{Int,typeof(records)}()
    for record in records
        indices = dimension === :x ? record.cols : record.rows
        for index in indices
            push!(get!(() -> empty(records), groups, index), record)
        end
    end
    collect(values(groups))
end

function _consistent_layout_axis(records, dimension)
    isempty(records) && return true
    signature(record) = (
        _unobserve(get(record.axis.kwargs, Symbol(dimension, :label), "")),
        _unobserve(get(record.axis.kwargs, Symbol(dimension, :scale), identity)),
    )
    reference = signature(first(records))
    all(record -> isequal(signature(record), reference), records)
end

_overlaps(a, b) = max(first(a), first(b)) <= min(last(a), last(b))

function _outside_neighbour(record, other, dimension, side)
    record.axis === other.axis && return false
    if dimension === :x
        _overlaps(record.cols, other.cols) || return false
        return side === :bottom ? first(other.rows) > last(record.rows) :
                                  last(other.rows) < first(record.rows)
    end
    _overlaps(record.rows, other.rows) || return false
    side === :left ? last(other.cols) < first(record.cols) :
                     first(other.cols) > last(record.cols)
end

# Whether a panel of `group` is next to `record` on the side of its axis, so that this panel shows what they share.
_has_outside_neighbour(record, group, dimension) =
    any(other -> _outside_neighbour(record, other, dimension, record.side), group)

function _share_layout_ticks!(groups, dimension)
    for group in groups, record in group
        _has_outside_neighbour(record, group, dimension) || continue
        ## An explicit per-panel choice takes precedence.
        foreach(part -> get!(record.axis.kwargs, Symbol(dimension, part), false), _TICKS)
        ## An axis away from its panel is only a spine by now.
        any(isnothing, axis_name.(Ref(record.axis), (:x, :y))) && (record.axis.kwargs[Symbol(record.side, :spinevisible)] = false)
    end
end

# The labels of the axes in `cells`: those of single panels, and those that a plot with facets draws for
# several of its panels, whose `axis` is the block of the label.
function _layout_labels(cells, dimension)
    found = NamedTuple[]
    function add!(child::Makie.BlockSpec, rows, cols)
        given(key, default) = _unobserve(get(child.kwargs, key, default))
        span = findfirst(hook -> hook isa _SpanLabelHook, collect(child.then_funcs))
        if child.type === :Label && span !== nothing
            hook = collect(child.then_funcs)[span]
            axis_letter(hook.name) === dimension &&
                push!(found, (; rows, cols, axis = child, name = hook.name, side = hook.at, text = given(:text, "")))
        elseif child.type === :Axis && axis_name(child, dimension) !== nothing && given(Symbol(dimension, :labelvisible), true)
            text = something(given(Symbol(dimension, :label), ""), "")
            text == "" || push!(found, (; rows, cols, axis = child, name = axis_name(child, dimension), side = _axis_side(child, dimension), text))
        end
    end
    add!(child::Makie.GridLayoutSpec, rows, cols) = foreach(((_, inner),) -> add!(inner, rows, cols), child.content)
    foreach(((position, child),) -> add!(child, position[1], position[2]), cells)
    return found
end

function _remove_block!(grid::Makie.GridLayoutSpec, block)
    filter!(((_, child),) -> child !== block, grid.content)
    foreach(((_, child),) -> _remove_block!(child, block), grid.content)
end
_remove_block!(_, _) = nothing

function _hide_layout_label!(cells, label, dimension; explicit = false)
    label.axis.type === :Label && return foreach(((_, child),) -> _remove_block!(child, label.axis), cells)
    key = Symbol(dimension, :labelvisible)
    explicit ? (label.axis.kwargs[key] = false) : get!(label.axis.kwargs, key, false)
end

# Draw the labels of `name` as `mode` says: one for all panels, or one for each row or column of them. `alone`
# tells that no other axis has labels on the same side. `records` are the axes with that name.
function _share_layout_labels!(cells, labels, records, dimension, name, mode; alone::Bool)
    (mode === :none || length(labels) < 2) && return
    if mode === :all
        allequal(label.text for label in labels) || different_labels(name, unique(label.text for label in labels))
        side = first(labels).side
        if alone && allequal(label.side for label in labels)
            across, along = dimension === :x ? (:rows, :cols) : (:cols, :rows)
            outer = side in (:left, :top) ? first : last
            edge = (side in (:left, :top) ? minimum : maximum)(outer(label[across]) for label in labels)
            reference = first(filter(label -> outer(label[across]) == edge, labels)).axis
            ## The label stands beside the numbers of all axes at the edge.
            axes = [record.axis for record in records if record.side === side && outer(record[across]) == edge]
            text = span_label(axes, _label_attributes(reference, dimension), name, side)
            foreach(label -> _hide_layout_label!(cells, label, dimension; explicit = true), labels)
            range = minimum(first(label[along]) for label in labels):maximum(last(label[along]) for label in labels)
            position = (; left = Left(), right = Right(), top = Top(), bottom = Bottom())[side]
            push!(cells, ((dimension === :x ? (edge:edge, range) : (range, edge:edge))..., position) => text)
            return
        end
    end
    ## An inner panel keeps a label that differs from that of the next one.
    for group in _layout_groups(labels, dimension, dimension === :x ? :colwise : :rowwise)
        same(label) = filter(other -> other.text == label.text, group)
        foreach(label -> _hide_layout_label!(cells, label, dimension), filter(label -> _has_outside_neighbour(label, same(label), dimension), group))
    end
end

# The text and style of a label as attributes of a Makie axis, such as `ylabelcolor`.
function _label_attributes(block::Makie.BlockSpec, dimension)
    block.type === :Label || return NamedArguments((; (key => _unobserve(value) for (key, value) in block.kwargs)...))
    return NamedArguments((; (Symbol(dimension, :label, part) => block.kwargs[key]
        for (part, key) in (Symbol("") => :text, :color => :color, :font => :font, :size => :fontsize))...))
end

_axis_side(axis::Makie.BlockSpec, dimension)::Symbol =
    _unobserve(get(axis.kwargs, Symbol(dimension, :axisposition), dimension === :x ? :bottom : :left))

# Labels next to an empty cell can occupy that cell. They must not add a gutter
# to every panel in their row or column. Makie's Mixed alignment does this.
function _labels_in_empty_cells!(records, cells, grid)
    firstrow, firstcol = grid.offsets .+ 1
    lastrow, lastcol = grid.offsets .+ grid.size
    occupied = [(; rows = pos[1], cols = pos[2])
                for (pos, _) in cells if pos[3] isa Makie.GridLayoutBase.Inner]
    for record in records
        haskey(record.axis.kwargs, :alignmode) && continue
        any(isnothing, axis_name.(Ref(record.axis), (:x, :y))) && continue
        sides = Pair{Symbol,Any}[]
        for dimension in (:x, :y)
            side = _axis_side(record.axis, dimension)
            boundary = side === :bottom ? last(record.rows) == lastrow :
                       side === :top ? first(record.rows) == firstrow :
                       side === :left ? first(record.cols) == firstcol :
                                        last(record.cols) == lastcol
            boundary && continue
            any(other -> _outside_neighbour(record, other, dimension, side), records) && continue
            adj_idx = side === :bottom ? last(record.rows) + 1 :
                      side === :top ? first(record.rows) - 1 :
                      side === :left ? first(record.cols) - 1 :
                                       last(record.cols) + 1
            # Only protrude into an adjacent empty cell when that row/column actually holds
            # another panel and the adjacent cell itself is unoccupied (e.g., not a Legend).
            has_panel_in_adj = dimension === :x ?
                any(other -> adj_idx in other.rows, records) :
                any(other -> adj_idx in other.cols, records)
            has_panel_in_adj || continue
            adj_occupied = dimension === :x ?
                any(c -> adj_idx in c.rows && _overlaps(record.cols, c.cols), occupied) :
                any(c -> adj_idx in c.cols && _overlaps(record.rows, c.rows), occupied)
            adj_occupied && continue
            push!(sides, side => Makie.GridLayoutBase.Protrusion(0))
        end
        isempty(sides) || (record.axis.kwargs[:alignmode] = Makie.Mixed(; sides...))
    end
end

function _merge_layout_links(groups)
    merged = Vector{Makie.BlockSpec}[]
    for group in groups
        current = unique(group)
        length(current) < 2 && continue
        for index in reverse(eachindex(merged))
            if any(axis -> axis in merged[index], current)
                append!(current, popat!(merged, index))
            end
        end
        push!(merged, unique(current))
    end
    merged
end

# The settings of a `Layout` that place panels and axes. The others are those of Makie's grid.
const _PANEL_LAYOUT_KEYS = (:linkxaxes, :linkyaxes, :sharexlabel, :shareylabel, :sharexticks, :shareyticks, :sharelegend,
    :legendposition, _FACETING_KEYS...)

function _layout_spec(original::Makie.GridLayoutSpec, settings)
    isempty(settings) && isempty(_layout_links(original, :x)) && isempty(_layout_links(original, :y)) && return original
    ## Makie links axes only as the outermost grid says, so the links of the grids inside move to it.
    settings = _unobserve((; settings...))
    copies = IdDict{Any,Any}()
    grid = _copy_layout(original, copies)
    cells = Pair{Any,Any}[position => content for (position, child) in grid.content for content in _panel_content(child)]
    records = [(; rows = position[1], cols = position[2], axis)
               for (position, child) in cells for axis in _layout_axes(child)]
    xlinks, ylinks = _layout_links(grid, :x), _layout_links(grid, :y)
    for (dimension, links) in ((:x, xlinks), (:y, ylinks))
        directional = dimension === :x ? :colwise : :rowwise
        labels = _layout_labels(cells, dimension)
        placed = [(; record..., side = _axis_side(record.axis, dimension)) for record in records]
        ## The axes with the same name link, such as the `y2` of two plots.
        for name in filter(!isnothing, unique(axis_name(record.axis, dimension) for record in records))
            named = filter(record -> axis_name(record.axis, dimension) === name, placed)
            directional_groups = _layout_groups(named, dimension, directional)
            mode = normalize_link(get(settings, Symbol(:link, dimension, :axes), :none),
                dimension, _consistent_layout_axis(named, dimension),
                all(group -> _consistent_layout_axis(group, dimension), directional_groups))
            groups = _layout_groups(named, dimension, mode)
            append!(links, [[record.axis for record in group] for group in groups])
            shares_ticks = normalize_share_ticks(get(settings, Symbol(:share, dimension, :ticks), Makie.automatic), mode, dimension)
            shares_ticks && _share_layout_ticks!(mode === :none ? directional_groups : groups, dimension)
            own = filter(label -> label.name === name, labels)
            alone = !any(label -> label.name !== name && any(other -> other.side === label.side, own), labels)
            shares_label = normalize_share_label(get(settings, Symbol(:share, dimension, :label), Makie.automatic), dimension, false, shares_ticks)
            _share_layout_labels!(cells, own, named, dimension, name, shares_label; alone)
        end
    end
    foreach(record -> keep_attributes!(record.axis), records)
    _labels_in_empty_cells!(records, cells, grid)
    native_value(key, value) = if key in (:rowgaps, :colgaps) && value isa Real
        Makie.Fixed(value)
    elseif key in (:rowsizes, :colsizes) && value isa AbstractVector
        Makie.GridLayoutBase.ContentSize[v isa Real ? Makie.Fixed(v) : v for v in value]
    else
        value
    end
    native = (; (key => native_value(key, value)
                 for (key, value) in pairs(settings) if key ∉ _PANEL_LAYOUT_KEYS)...)
    isempty(native) && isempty(xlinks) && isempty(ylinks) && !any(in(_PANEL_LAYOUT_KEYS), keys(settings)) && return original
    S.GridLayout(cells;
        grid.colsizes, grid.rowsizes, grid.colgaps, grid.rowgaps,
        grid.alignmode, grid.tellheight, grid.tellwidth, grid.halign, grid.valign,
        xaxislinks = _merge_layout_links(xlinks), yaxislinks = _merge_layout_links(ylinks),
        native...)
end
