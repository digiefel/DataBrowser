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

side(name::Symbol, settings)::Symbol = get(settings(name), :position, axis_letter(name) === :x ? :bottom : :left)
offset(name::Symbol, settings)::Union{Nothing,Float64} = (given = get(settings(name), :offset, nothing); given === nothing ? nothing : Float64(given))

# The names of `axes`, a list of pairs such as `(:x, :y2)`, for the letter `:x` or `:y`, by number.
function axis_names(axes, letter::Symbol)::Vector{Symbol}
    found = Symbol[]
    for pair in axes
        name = pair[letter === :x ? 1 : 2]
        name in found || push!(found, name)
    end
    return found[sortperm(Int[axis_number(name) for name in found])]
end

# The pair of axes of each Makie axis of a panel, and the number of the Makie axis that draws each layer,
# given the pair of each layer in drawing order. The axes `followers`, which share the places of another
# one, have no layers. Each needs a Makie axis too.
function axis_runs(pairs::Vector{Tuple{Symbol,Symbol}}, followers::Vector{Symbol}=Symbol[])::Tuple{Vector{Tuple{Symbol,Symbol}},Vector{Int}}
    isempty(pairs) && return [(:x, :y)], Int[]
    runs = Tuple{Symbol,Symbol}[(first(axis_names(pairs, :x)), first(axis_names(pairs, :y)))]
    numbers = Int[]
    for pair in pairs
        last(runs) == pair || push!(runs, pair)
        push!(numbers, length(runs))
    end
    for name in followers
        any(pair -> name in pair, runs) || push!(runs, axis_letter(name) === :x ? (name, first(runs)[2]) : (first(runs)[1], name))
    end
    return runs, numbers
end

# The Makie attributes that the settings of one axis give, such as `:ylabelsize => 12`.
function axis_attributes(name::Symbol, settings::AbstractDict)::Dict{Symbol,Any}
    letter = axis_letter(name)
    found = Dict{Symbol,Any}()
    if haskey(settings, :color)
        for part in (:labelcolor, :ticklabelcolor, :tickcolor, :minortickcolor)
            found[Symbol(letter, part)] = settings[:color]
        end
    end
    for (key, value) in pairs(settings)
        key in (:color, :limits, :categories, :unit, :offset, :label, :ticks, :tickformat, :spinecolor, :spinevisible, :places) && continue
        found[Symbol(letter, key === :position ? :axisposition : key)] = value
    end
    return found
end

# The name of the first axis in the group that `link` gives `name`, such as `:y` for `:y2` after
# `link = (:y, :y2)`. Without a group, it is the axis itself.
function linked_to(name::Symbol, link::Vector{Vector{Symbol}})::Symbol
    for group in link
        name in group && return first(group)
    end
    return name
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

# The panels of a plot and what each of their axes shows. Element `[i, j, k]` of `grid` is the `k`-th Makie axis
# of the panel in row `i` and column `j`, and `runs[k]` are the names of its two axes, such as `(:x, :y2)`.
# `present` are the panels that stand in the grid: a wrapped grid leaves out those without data. For each axis
# name, `modes` tells how the panels link it, `shares_ticks` whether only the outer panels show its numbers,
# and `shares_label` whether they share its label. `kept` are the Makie axes that each panel draws.
#
# The fields below them say where everything goes. `panel_rows[i]` and `panel_cols[j]` are the row and column of
# the cells that hold the panel `(i, j)`; the cells between them hold the further axes. `further` are the further
# axes by their name and panel, with their cells; `exact` is the room that a cell takes on each side, where it
# must be exact; and `gaps` are the gaps between the cells of one panel, such as `(2, 3) => Fixed(14)` after
# column 3.
struct Panels
    grid::Array{AxisSpecEntries,3}
    runs::Vector{Tuple{Symbol,Symbol}}
    settings::AxisSettings
    names::Vector{Symbol}
    is2d::Bool
    present::Matrix{Bool}
    modes::Dict{Symbol,Symbol}
    shares_ticks::Dict{Symbol,Bool}
    shares_label::Dict{Symbol,Symbol}
    kept::BitArray{3}
    panel_rows::Vector{Int}
    panel_cols::Vector{Int}
    further::Dict{Tuple{Symbol,CartesianIndex{2}},Tuple{AxisSpec,Tuple{Int,Int}}}
    exact::Dict{Tuple{Int,Int},Dict{Symbol,Any}}
    gaps::Dict{Tuple{Int,Int},Fixed}
end

function Panels(grid::Array{AxisSpecEntries,3}, runs::Vector{Tuple{Symbol,Symbol}}, settings::AxisSettings,
        link::Vector{Vector{Symbol}}, facet::AbstractDict; wrapped::Bool, facets::Bool)
    nrows, ncols, _ = size(grid)
    present = fill(true, nrows, ncols)
    if wrapped
        for panel in CartesianIndices(present)
            present[panel] = any(k -> !isempty(grid[panel, k].entries), eachindex(runs))
        end
    end
    p = Panels(grid, runs, settings, [axis_names(runs, :x); axis_names(runs, :y)], isaxis2d(first(grid)), present,
        Dict{Symbol,Symbol}(), Dict{Symbol,Bool}(), Dict{Symbol,Symbol}(), falses(size(grid)), Int[], Int[],
        Dict{Tuple{Symbol,CartesianIndex{2}},Tuple{AxisSpec,Tuple{Int,Int}}}(), Dict{Tuple{Int,Int},Dict{Symbol,Any}}(),
        Dict{Tuple{Int,Int},Fixed}())
    learn_sharing!(p, link, facet, facets)
    ## What each Makie axis shows. The first one that has an axis shows it, if it stands at the edge.
    for panel in CartesianIndices(present), k in eachindex(runs)
        present[panel] || continue
        keep = k == 1 || !isempty(grid[panel, k].entries)
        for name in runs[k]
            keep || (keep = used(p, name, panel) && !draws(p, name, panel) && first_run(p, name, panel) == k)
        end
        p.kept[panel, k] = keep
    end
    return p
end

panel_attributes(p::Panels, panel::CartesianIndex{2}, k::Int)::Dict{Symbol,Any} = p.grid[panel, k].axis.attributes

# The row and column of the cells of a panel, given as `(i, j)` or as `(i, j, k)`.
cell(p::Panels, panel::CartesianIndex)::Tuple{Int,Int} = (p.panel_rows[panel[1]], p.panel_cols[panel[2]])

# The panels of the column of `panel` for an x axis, and of its row for a y axis.
function line_of(p::Panels, name::Symbol, panel::CartesianIndex{2})::Vector{CartesianIndex{2}}
    nrows, ncols, _ = size(p.grid)
    return axis_letter(name) === :x ? CartesianIndex{2}[CartesianIndex(i, panel[2]) for i in 1:nrows] :
        CartesianIndex{2}[CartesianIndex(panel[1], j) for j in 1:ncols]
end

# Whether a Makie axis of `panel` with the axis `name` draws something.
function draws(p::Panels, name::Symbol, panel::CartesianIndex{2})::Bool
    for k in eachindex(p.runs)
        name in p.runs[k] && !isempty(p.grid[panel, k].entries) && return true
    end
    return false
end

# Whether `panel` draws in the axis `name`, or in the axis whose places `name` shares.
in_use(p::Panels, name::Symbol, panel::CartesianIndex{2})::Bool =
    draws(p, name, panel) || draws(p, main_axis(name, p.settings), panel)

# The first Makie axis of `panel` that draws in `name`, or else the first that has it.
function first_run(p::Panels, name::Symbol, panel::CartesianIndex{2})::Union{Nothing,Int}
    found = nothing
    for k in eachindex(p.runs)
        name in p.runs[k] || continue
        isempty(p.grid[panel, k].entries) || return k
        found === nothing && (found = k)
    end
    return found
end

# The setting `key` of the axis `name` in `panel`, such as its `:label`.
look(p::Panels, name::Symbol, panel::CartesianIndex{2}, key::Symbol) =
    _unobserve(get(panel_attributes(p, panel, first_run(p, name, panel)::Int), Symbol(axis_letter(name), key), nothing))

# Whether the panels of `area` that draw in `name` give it the same settings `keys`.
function same_in(p::Panels, name::Symbol, area, keys::Vector{Symbol})::Bool
    first_found = nothing
    for panel in area
        p.present[panel] && in_use(p, name, panel) || continue
        found = Any[look(p, name, panel, key) for key in keys]
        first_found === nothing ? (first_found = found) : (isequal(found, first_found) || return false)
    end
    return true
end

# Learn how the panels link each axis and share its numbers and its label: from the settings in `facet`, such as
# `linkyaxes`, and from whether the panels give the axis the same label and scale.
function learn_sharing!(p::Panels, link::Vector{Vector{Symbol}}, facet::AbstractDict, facets::Bool)
    nrows, ncols, _ = size(p.grid)
    panels = CartesianIndices(p.present)
    option(prefix, name, suffix) = get(facet, Symbol(prefix, axis_letter(name), suffix), automatic)
    function mode_of(name)
        keys = p.is2d ? [:label, :scale] : [:label]
        every_line = true
        for i in 1:(axis_letter(name) === :x ? ncols : nrows)
            every_line &= same_in(p, name, line_of(p, name, axis_letter(name) === :x ? CartesianIndex(1, i) : CartesianIndex(i, 1)), keys)
        end
        return normalize_link(option(:link, name, :axes), axis_letter(name), same_in(p, name, panels, keys), every_line)
    end
    for name in p.names
        p.modes[name] = facets ? mode_of(linked_to(name, link) in p.names ? linked_to(name, link) : name) : :all
        p.shares_ticks[name] = facets && normalize_share_ticks(option(:share, name, :ticks), p.modes[name], axis_letter(name))
        same_label = same_in(p, name, panels, [:label])
        p.shares_label[name] = facets ?
            normalize_share_label(option(:share, name, :label), axis_letter(name), same_label, p.shares_ticks[name]) : :none
        if p.shares_label[name] === :all && !same_label
            texts = Any[]
            for panel in panels
                p.present[panel] && in_use(p, name, panel) && !(look(p, name, panel, :label) in texts) &&
                    push!(texts, look(p, name, panel, :label))
            end
            different_labels(name, texts)
        end
    end
end

# Whether an axis stands beside the row or column of `panel`: only if one of the panels there draws in it.
function used(p::Panels, name::Symbol, panel::CartesianIndex{2})::Bool
    area = p.modes[name] === :none ? [panel] : line_of(p, name, panel)
    for other_panel in area
        in_use(p, name, other_panel) && return true
    end
    name in first(p.runs) || return false
    for other_panel in area, other in p.names
        axis_letter(other) === axis_letter(name) && in_use(p, other, other_panel) && return false
    end
    return true
end
stands(p::Panels, name::Symbol, panel::CartesianIndex{2})::Bool = p.present[panel] && used(p, name, panel)

# The next panel on the side of an axis, or `nothing` if the panel is an outer one.
function next_panel(p::Panels, name::Symbol, panel::CartesianIndex{2})::Union{Nothing,CartesianIndex{2}}
    beyond = Tuple(panel) .+ _BEYOND[side(name, p.settings)]
    return checkbounds(Bool, p.present, beyond...) && p.present[beyond...] ? CartesianIndex(beyond) : nothing
end
has_ticks(p::Panels, name::Symbol, panel::CartesianIndex{2})::Bool =
    stands(p, name, panel) && (!p.shares_ticks[name] || next_panel(p, name, panel) === nothing)

# Whether the axis `name` of `panel` shows its label. An inner panel keeps a label that differs from that of the
# next panel.
function has_label(p::Panels, name::Symbol, panel::CartesianIndex{2})::Bool
    stands(p, name, panel) || return false
    next = next_panel(p, name, panel)
    return p.shares_label[name] === :none || next === nothing || look(p, name, panel, :label) != look(p, name, next, :label)
end
shown(p::Panels, name::Symbol, panel::CartesianIndex{2})::Bool = has_ticks(p, name, panel) || has_label(p, name, panel)

# The axes of a side of a panel: those at its edge, and those away from it, from the nearest. At the edge stand
# the axes with offset 0, and the first one without an offset.
function standing(p::Panels, panel::CartesianIndex{2}, at::Symbol)::Tuple{Vector{Symbol},Vector{Symbol}}
    edge, away_from, nearest = Symbol[], Symbol[], true
    for name in p.names
        side(name, p.settings) === at && used(p, name, panel) || continue
        distance = offset(name, p.settings)
        if distance === nothing && nearest
            push!(edge, name)
            nearest = false
        else
            distance == 0 ? push!(edge, name) : push!(away_from, name)
        end
    end
    return edge, away_from[sortperm(Float64[something(offset(name, p.settings), Inf) for name in away_from])]
end

# The shown axes away from a side, with their place from the edge: 1 for the nearest.
function away(p::Panels, panel::CartesianIndex{2}, at::Symbol)::Vector{Tuple{Int,Symbol}}
    found = Tuple{Int,Symbol}[]
    for (step, name) in enumerate(last(standing(p, panel, at)))
        shown(p, name, panel) && push!(found, (step, name))
    end
    return found
end
at_edge(p::Panels, panel::CartesianIndex{2}, at::Symbol)::Vector{Symbol} =
    Symbol[name for name in first(standing(p, panel, at)) if shown(p, name, panel)]

# The Makie axis of `panel` that shows the axis `name`.
function owner(p::Panels, name::Symbol, panel::CartesianIndex{2})::Union{Nothing,Int}
    for k in eachindex(p.runs)
        p.kept[panel, k] && name in p.runs[k] && return k
    end
    return nothing
end

# The first axis of the letter `letter` that stands in `panel`, whose grid lines the panel shows.
function grid_axis(p::Panels, letter::Symbol, panel::CartesianIndex{2})::Symbol
    for name in p.names
        axis_letter(name) === letter && used(p, name, panel) && return name
    end
    error("No axis $letter in panel $panel")
end

# The attributes that hold the title of `panel`: those of the outermost axis on top. The label of a facet there
# is that title too.
function title_attributes(p::Panels, panel::CartesianIndex{2})::Dict{Symbol,Any}
    on_top = away(p, panel, :top)
    isempty(on_top) || return first(p.further[(last(last(on_top)), panel)]).attributes
    edge = at_edge(p, panel, :top)
    return panel_attributes(p, panel, isempty(edge) ? 1 : owner(p, first(edge), panel)::Int)
end

# Place the rows and columns of the cells: those of the panels, with room for the further axes on both sides.
# Returns the number of rows and columns of the cells.
function place_cells!(p::Panels)::Tuple{Int,Int}
    nrows, ncols, _ = size(p.grid)
    depth(panel, at) = (found = away(p, panel, at); isempty(found) ? 0 : first(last(found)))
    before, after, above, below = zeros(Int, ncols), zeros(Int, ncols), zeros(Int, nrows), zeros(Int, nrows)
    for panel in CartesianIndices(p.present)
        i, j = Tuple(panel)
        before[j], after[j] = max(before[j], depth(panel, :left)), max(after[j], depth(panel, :right))
        above[i], below[i] = max(above[i], depth(panel, :top)), max(below[i], depth(panel, :bottom))
    end
    place(before, after) = cumsum([0; (before .+ after .+ 1)[1:end-1]]) .+ before .+ 1
    append!(p.panel_rows, place(above, below))
    append!(p.panel_cols, place(before, after))
    return (last(p.panel_rows) + last(below), last(p.panel_cols) + last(after))
end

# Hide the numbers, labels and grid lines that the axes of each panel don't show, and place the further axes
# beside their panel.
function place_further_axes!(p::Panels)
    (; runs, settings) = p
    for panel in CartesianIndices(p.present)
        p.present[panel] && p.is2d || continue
        for k in eachindex(runs), name in runs[k]
            p.kept[panel, k] || continue
            attributes = panel_attributes(p, panel, k)
            letter, own = axis_letter(name), owner(p, name, panel) == k
            here = own && name in first(standing(p, panel, side(name, settings)))
            here && has_label(p, name, panel) || (attributes[Symbol(letter, :labelvisible)] = false)
            if !(here && has_ticks(p, name, panel))
                for part in _TICKS
                    attributes[Symbol(letter, part)] = false
                end
            end
            ## The grid lines are those of the first axis in the panel, and of those that ask for them.
            for part in (:gridvisible, :minorgridvisible)
                own && (name === grid_axis(p, letter, panel) || haskey(settings(name), part)) || (attributes[Symbol(letter, part)] = false)
            end
        end
        for k in 2:length(runs)
            attributes = panel_attributes(p, panel, k)
            for key in (:titlevisible, :subtitlevisible, :leftspinevisible, :rightspinevisible, :topspinevisible, :bottomspinevisible)
                attributes[key] = false
            end
            attributes[:backgroundcolor] = :transparent
        end
        for at in keys(_BEYOND)
            edge = at_edge(p, panel, at)
            if !isempty(edge)
                for (key, value) in spine_attributes(first(edge), at, settings)
                    panel_attributes(p, panel, 1)[key] = value
                end
            end
            ## The numbers of an axis next to an empty cell reach into that cell.
            beyond = Tuple(panel) .+ _BEYOND[at]
            shares = false
            for name in edge
                shares |= p.shares_ticks[name]
            end
            shares && checkbounds(Bool, p.present, beyond...) && !p.present[beyond...] &&
                (get!(Dict{Symbol,Any}, p.exact, cell(p, panel))[at] = Protrusion(0))
            for (step, name) in away(p, panel, at)
                position = cell(p, panel) .+ step .* _BEYOND[at]
                spec = further_axis(name, at, settings, panel_attributes(p, panel, owner(p, name, panel)::Int), position)
                has_label(p, name, panel) || (spec.attributes[Symbol(axis_letter(name), :labelvisible)] = false)
                if !has_ticks(p, name, panel)
                    for part in _TICKS
                        spec.attributes[Symbol(axis_letter(name), part)] = false
                    end
                end
                p.further[(name, panel)] = (spec, position)
                inner = cell(p, panel) .+ (step - 1) .* _BEYOND[at]
                gap = axis_letter(name) === :x ? (1, min(position[1], inner[1])) : (2, min(position[2], inner[2]))
                p.gaps[gap] = Fixed(offset(name, settings) === nothing ? _AXIS_GAP : 0)
                offset(name, settings) === nothing && continue
                ## The cell before this axis takes exactly the room up to the offset.
                previous = step == 1 ? 0.0 : something(offset(last(standing(p, panel, at))[step-1], settings), 0.0)
                get!(Dict{Symbol,Any}, p.exact, inner)[at] = Protrusion(offset(name, settings)::Float64 - previous)
            end
        end
    end
end

# Move the title of each panel to the outermost axis on top.
function move_titles!(p::Panels)
    for panel in CartesianIndices(p.present)
        first_axis = panel_attributes(p, panel, 1)
        target = p.present[panel] && p.is2d ? title_attributes(p, panel) : first_axis
        target === first_axis && continue
        for (key, value) in collect(pairs(first_axis))
            occursin(r"^(sub)?title", String(key)) && (target[key] = value)
        end
        for key in (:titlevisible, :subtitlevisible)
            target[key] = get(first_axis, key, true)
            first_axis[key] = false
        end
    end
end

# The label of an axis that several rows or columns of panels share: its name and side, the outer panels that
# show it, and the attributes of the axis in the first of them.
const SharedLabel = @NamedTuple{name::Symbol, at::Symbol, edges::Vector{CartesianIndex{2}}, reference::Dict{Symbol,Any}}

# The labels that several rows or columns of panels share. Each axis that shows such a label hides its own.
function shared_labels!(p::Panels)::Vector{SharedLabel}
    nrows, ncols, _ = size(p.grid)
    spans = SharedLabel[]
    for name in p.names
        p.is2d && p.shares_label[name] === :all || continue
        letter, at = axis_letter(name), side(name, p.settings)
        outer = letter === :x ? CartesianIndex{2}[CartesianIndex(at === :top ? 1 : nrows, j) for j in 1:ncols] :
            CartesianIndex{2}[CartesianIndex(i, at === :left ? 1 : ncols) for i in 1:nrows]
        edges = CartesianIndex{2}[panel for panel in outer if has_label(p, name, panel)]
        (isempty(edges) || length(outer) == 1) && continue
        spec_of(panel) = haskey(p.further, (name, panel)) ? first(p.further[(name, panel)]).attributes :
            panel_attributes(p, panel, owner(p, name, panel)::Int)
        ## The axis can stand at the edge in one row and away from it in another.
        away_count = 0
        for panel in edges
            away_count += haskey(p.further, (name, panel))
        end
        away_count == 0 || away_count == length(edges) || continue
        reference = spec_of(first(edges))
        text = _unobserve(get(reference, Symbol(letter, :label), ""))
        (text === nothing || text == "" || _unobserve(get(reference, Symbol(letter, :labelvisible), true)) === false) && continue
        for panel in CartesianIndices(p.present)
            has_label(p, name, panel) && (spec_of(panel)[Symbol(letter, :labelvisible)] = false)
        end
        push!(spans, (; name, at, edges, reference))
    end
    return spans
end

# Add the labels of the facets to `cells`: above the panels for `wraps` and `cols`, and beside them for `rows`.
# With an axis on top, the label of a facet above a panel is its title. With `beside`, the labels of the rows take
# the last column of the `total` cells.
function add_facet_labels!(cells::Vector{Pair{Any,Any}}, p::Panels, wraps, cols, rows, total::Tuple{Int,Int}, beside::Bool)
    _, ncols, _ = size(p.grid)
    top_axis = any(name -> side(name, p.settings) === :top, p.names)
    function above_panel(panel, text)
        if top_axis
            title = title_attributes(p, panel)
            title[:title] = text
            title[:titlevisible] = true
        else
            push!(cells, (cell(p, panel)..., Top()) => named!(facet_label(panel_attributes(p, panel, 1), text, :top), "label of $text"))
        end
    end
    if wraps !== nothing && wraps.settings[:legend]
        for (index, text) in zip(plotvalues(wraps)::Vector{Any}, datalabels(wraps))
            above_panel(CartesianIndex(index::Tuple{Int,Int}), text)
        end
    end
    if cols !== nothing && cols.settings[:legend]
        for (index, text) in zip(plotvalues(cols)::Vector{Any}, datalabels(cols))
            above_panel(CartesianIndex(1, index::Int), text)
        end
    end
    if rows !== nothing && rows.settings[:legend]
        for (index, text) in zip(plotvalues(rows)::Vector{Any}, datalabels(rows))
            last_panel = CartesianIndex(index::Int, ncols)
            position = beside ? (p.panel_rows[index::Int], total[2]) : (cell(p, last_panel)..., Right())
            push!(cells, position => named!(facet_label(panel_attributes(p, last_panel, 1), text, :right; tellheight=!beside), "label of $text"))
        end
    end
end

# Add the blocks of the axes to `cells`, with the labels in `spans` that several of them share. Returns the
# groups of x axes and of y axes that `link` and the modes of the panels link. `name_of` gives the names of the
# facets of a panel.
function add_axis_blocks!(cells::Vector{Pair{Any,Any}}, p::Panels, spans::Vector{SharedLabel}, link::Vector{Vector{Symbol}}, build, name_of)
    nrows, ncols, _ = size(p.grid)
    panels = CartesianIndices(p.present)
    blocks = Dict{Any,Makie.BlockSpec}()
    linked = Dict{Any,Vector{Makie.BlockSpec}}()
    function link!(name, panel, block)
        group = p.modes[name] === :all ? 0 : p.modes[name] === :none ? Tuple(panel) : panel[axis_letter(name) === :x ? 2 : 1]
        push!(get!(linked, (axis_letter(name), linked_to(name, link), group), Makie.BlockSpec[]), block)
    end
    function exactly!(attributes, position)
        haskey(p.exact, position) && (attributes[:alignmode] = Mixed(; p.exact[position]...))
        return attributes
    end
    for k in eachindex(p.runs), panel in panels
        p.kept[panel, k] || continue
        p.is2d && exactly!(panel_attributes(p, panel, k), cell(p, panel))
        block = blocks[(panel, k)] = build(CartesianIndex(panel, k))
        named!(block, panel_part("axis", name_of(panel), k == 1 ? "" : join(p.runs[k], " ")))
        push!(cells, cell(p, panel) => block)
        p.is2d || continue
        block.then(AxisNames(p.runs[k]))
        for name in p.runs[k]
            link!(name, panel, block)
        end
    end
    ## The further axes, by their panel, then by their name.
    for i in 1:nrows, j in 1:ncols, name in sort(p.names)
        panel = CartesianIndex(i, j)
        haskey(p.further, (name, panel)) || continue
        spec, position = p.further[(name, panel)]
        exactly!(spec.attributes, position)
        block = blocks[(name, panel)] = _axis_spec(spec, Makie.PlotSpec[])
        named!(block, panel_part("axis", name_of(panel), string(name)))
        block.then(AxisNames(axis_letter(name) === :x ? (name, nothing) : (nothing, name)))
        push!(cells, position => block)
        link!(name, panel, block)
    end
    for panel in panels
        together = Makie.BlockSpec[]
        for k in eachindex(p.runs)
            p.kept[panel, k] && push!(together, blocks[(panel, k)])
        end
        length(together) > 1 || continue
        hook = ZoomTogether(length(together))
        for block in together
            block.then(hook)
        end
    end
    for (; name, at, edges, reference) in spans
        found = Makie.BlockSpec[]
        for panel in edges
            push!(found, haskey(blocks, (name, panel)) ? blocks[(name, panel)] : blocks[(panel, owner(p, name, panel))])
        end
        position = haskey(p.further, (name, first(edges))) ? last(p.further[(name, first(edges))]) : cell(p, first(edges))
        ## The rows or columns of the cells of the panels that draw in the axis.
        low, high = typemax(Int), typemin(Int)
        for panel in panels
            in_use(p, name, panel) || continue
            at_cell = axis_letter(name) === :x ? p.panel_cols[panel[2]] : p.panel_rows[panel[1]]
            low, high = min(low, at_cell), max(high, at_cell)
        end
        area = axis_letter(name) === :x ? (position[1], low:high) : (low:high, position[2])
        side_of_cell = at === :left ? Left() : at === :right ? Right() : at === :top ? Top() : Bottom()
        push!(cells, (area..., side_of_cell) => span_label(found, reference, name, at))
    end
    links(letter) = Vector{Makie.BlockSpec}[group for ((of, _, _), group) in linked if of === letter && length(group) > 1]
    return links(:x), links(:y)
end

"""
Place the panels of `grid`, whose element `[i, j, k]` is the `k`-th Makie axis of the panel in row `i` and
column `j`, with the further axes, the labels of the facets, and the axis labels that several panels share.
`runs` are the pairs of axes of the Makie axes, and `build` makes the `BlockSpec` of an element.
Returns the cells, the links, which panels are `present`, the cell of a panel and the functions `row` and
`col` that turn the row or column of a panel into that of the cells, also for one beyond the panels. `gaps`
are the gaps between the cells that belong to one panel, such as `(2, 3) => Fixed(14)` after column 3.
"""
function place_panels(grid::Array{AxisSpecEntries,3}, runs::Vector{Tuple{Symbol,Symbol}}, settings::AxisSettings, link::Vector{Vector{Symbol}}, build; facet::AbstractDict)
    nrows, ncols, _ = size(grid)
    categorical = first(grid).categoricalscales
    wraps, rows, cols = extract_single(:wrap, categorical), extract_single(:row, categorical), extract_single(:col, categorical)
    facets = wraps !== nothing || rows !== nothing || cols !== nothing
    p = Panels(grid, runs, settings, link, facet; wrapped = wraps !== nothing, facets)
    size_of_panels = place_cells!(p)
    place_further_axes!(p)
    move_titles!(p)

    ## With an axis on the right, the labels of the rows take a column of their own.
    beside = rows !== nothing && rows.settings[:legend] && any(name -> side(name, settings) === :right, p.names)
    total = (size_of_panels[1], size_of_panels[2] + beside)
    beside && (p.gaps[(2, total[2] - 1)] = Fixed(0))
    cells = Pair{Any,Any}[]
    name_of(panel) = facet_name(wraps, rows, cols, panel)
    facets && add_facet_labels!(cells, p, wraps, cols, rows, total, beside)
    xaxislinks, yaxislinks = add_axis_blocks!(cells, p, shared_labels!(p), link, build, name_of)

    row(i) = i < 1 ? i : i > nrows ? total[1] + i - nrows : p.panel_rows[i]
    col(j) = j < 1 ? j : j > ncols ? total[2] + j - ncols : p.panel_cols[j]
    return (; cells, xaxislinks, yaxislinks, p.present, cell = panel -> cell(p, panel), row, col, size=total, p.gaps)
end

# `grid` with the sizes and gaps in `settings`, those of a `Layout`, which count the panels and the cells
# beyond them, such as that of the legend. `shift` is the number of rows and columns before the panels.
function sized_layout(grid::Makie.GridLayoutSpec, placed, shift, settings)::Makie.GridLayoutSpec
    found = Dict{Symbol,Any}()
    for (key, value) in pairs(settings)
        key in _PANEL_LAYOUT_KEYS || (found[key] = _unobserve(value))
    end
    isempty(found) && isempty(placed.gaps) && return grid
    fixed(value) = value isa Real ? Fixed(value) : value
    ## The value of each index in `indices`: the one at the same place in `value`, if it is a list, or else `value`.
    function by_index(indices::Vector{Int}, value)
        given = Dict{Int,Any}()
        for (i, index) in enumerate(indices)
            if value isa AbstractVector
                i <= length(value) && (given[index] = value[i])
            else
                given[index] = value
            end
        end
        return given
    end
    for (dim, sizes, gaps) in ((1, :rowsizes, :rowgaps), (2, :colsizes, :colgaps))
        inside = Dict{Int,Any}()
        for ((d, index), gap) in placed.gaps
            d == dim && (inside[index + shift[dim]] = gap)
        end
        count = length(getproperty(grid, sizes))
        ## The gaps between two panels, or a panel and a legend, and the first cell of each of them.
        between = Int[]
        for index in 1:count-1
            haskey(inside, index) || push!(between, index)
        end
        gap = pop!(found, gaps, nothing)
        given = gap === nothing ? Dict{Int,Any}() : by_index(between, gap)
        if !(isempty(given) && isempty(inside))
            current = getproperty(grid, gaps)
            found[gaps] = Makie.GridLayoutBase.GapSize[
                haskey(inside, index) ? inside[index] : fixed(get(given, index, current[index])) for index in 1:count-1]
        end
        haskey(found, sizes) || continue
        value = found[sizes]
        isempty(inside) && !(value isa AbstractVector) && continue
        at = dim == 1 ? placed.row : placed.col
        places = Int[]
        for i in 1:shift[dim]
            i <= count && push!(places, i)
        end
        for i in 1:count
            at(i) + shift[dim] <= count && push!(places, at(i) + shift[dim])
        end
        given = by_index(places, value)
        found[sizes] = Makie.GridLayoutBase.ContentSize[fixed(get(given, index, Makie.Auto())) for index in 1:count]
    end
    return S.GridLayout(grid.content; grid.colsizes, grid.rowsizes, grid.colgaps, grid.rowgaps, grid.alignmode, grid.tellheight, grid.tellwidth,
        grid.halign, grid.valign, grid.xaxislinks, grid.yaxislinks, found...)
end

# The spine that an axis at the edge of a panel stands on, as attributes of that side.
function spine_attributes(name::Symbol, at::Symbol, settings)
    given = settings(name)
    found = Pair{Symbol,Any}[]
    haskey(given, :spinecolor) ? push!(found, Pair{Symbol,Any}(Symbol(at, :spinecolor), given[:spinecolor])) :
        haskey(given, :color) && push!(found, Pair{Symbol,Any}(Symbol(at, :spinecolor), given[:color]))
    haskey(given, :spinevisible) && push!(found, Pair{Symbol,Any}(Symbol(at, :spinevisible), given[:spinevisible]))
    return found
end

# The Makie axis that draws only the axis `name`, away from its panel. `panel` holds the attributes of the
# Makie axis of the panel with the same scale.
# TODO: with an `aspect`, the panel fills only part of its cell, but this axis has the size of the cell.
function further_axis(name::Symbol, at::Symbol, settings, panel::Dict{Symbol,Any}, position)
    letter, other, thickness, len = axis_letter(name) === :x ? (:x, :y, :height, :width) : (:y, :x, :width, :height)
    found = Dict{Symbol,Any}()
    ## The Makie axis of the panel hides the label, numbers and ticks that this one shows.
    drawn_here = (:labelvisible, _TICKS...)
    for (key, value) in pairs(panel)
        startswith(String(key), String(letter)) && !(key in Symbol.(letter, drawn_here)) && (found[key] = value)
    end
    for part in drawn_here
        haskey(settings(name), part) && (found[Symbol(letter, part)] = settings(name)[part])
        found[Symbol(other, part)] = false
    end
    foreach(part -> ((found[Symbol(:x, part)] = false); (found[Symbol(:y, part)] = false)), (:gridvisible, :minorgridvisible))
    foreach(spine -> (found[Symbol(spine, :spinevisible)] = spine === at), keys(_BEYOND))
    foreach(((key, value),) -> (found[key] = value), spine_attributes(name, at, settings))
    limits = _unobserve(get(panel, :limits, (nothing, nothing)))
    merge!(found, Dict{Symbol,Any}(pairs((; limits=letter === :x ? (limits[1], nothing) : (nothing, limits[2]), backgroundcolor=:transparent, thickness => 0))))
    haskey(panel, len) && (found[len] = panel[len])
    return AxisSpec(Axis, position, found)
end

# The label of a facet, above its panel or on the right of its row, in the style of the titles.
function facet_label(attributes::Dict{Symbol,Any}, text, at::Symbol; tellheight=true)
    defaults = Makie.block_defaults(Axis, Dict(), nothing)
    style = (; (key => _unobserve(get(attributes, Symbol(:title, key), defaults[Symbol(:title, key)])) for key in (:color, :font, :size, :visible))...)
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
    style = (; (key => _unobserve(get(attributes, Symbol(letter, :label, key), defaults[Symbol(letter, :label, key)])) for key in (:color, :font, :size))...)
    label = S.Label(; text=_unobserve(attributes[Symbol(letter, :label)]), rotation=letter === :x ? 0.0 : at === :left ? π / 2 : -π / 2,
        style.color, style.font, fontsize=style.size, (letter === :x ? :tellwidth : :tellheight) => false)
    hook = _SpanLabelHook(WeakKeyDict{Any,_SpanLabelState}(), length(edges), name, at)
    foreach(edge -> edge.then(hook), edges)
    label.then(hook)
    return named!(label, "label of $name")
end

# Marks the spec of a Makie axis with the names of the axes it draws, such as `(:x, :y2)`, so that a
# `Layout` of several figures links the axes with the same name.
struct AxisNames <: Function
    names::Tuple{Union{Nothing,Symbol},Union{Nothing,Symbol}}
end
(::AxisNames)(_) = nothing

function axis_name(block::Makie.BlockSpec, letter::Symbol)::Union{Nothing,Symbol}
    for hook in block.then_funcs
        hook isa AxisNames && return hook.names[letter === :x ? 1 : 2]
    end
    return letter
end

## The settings of the panels of a facet

function normalize_link(link, var, consistent, directionally_consistent)::Symbol
    directionwise = var == :x ? :colwise : :rowwise
    default = consistent ? :all : directionally_consistent ? directionwise : :none
    link === automatic && return default
    link == :minimal && return directionally_consistent ? directionwise : :none
    link == true && return :all
    link == false && return :none
    link in (:all, directionwise, :none) && return link
    attribute = Symbol(:link, var, :axes)
    @warn "Replaced invalid keyword $attribute = $(repr(link)) by automatic. " *
        "Valid values are :all, $(repr(directionwise)), :minimal, :none, true, false, or automatic."
    return default
end

# Whether only the outer panels show the ticks and numbers. By default, if the panels are linked.
function normalize_share_ticks(share, link, var)::Bool
    share === automatic && return link !== :none
    share isa Bool && return share
    throw(ArgumentError("`share$(var)ticks` is true, false or automatic, not $(repr(share))."))
end

# Which panels share a label: `:all`, those of a `:rowwise` or `:colwise` line, or `:none`. By default, all if
# their labels are the same, which `same` tells, otherwise those that share their ticks.
function normalize_share_label(share, var, same::Bool, shares_ticks::Bool)::Symbol
    directionwise = var == :x ? :colwise : :rowwise
    share === automatic && return same ? :all : shares_ticks ? directionwise : :none
    share === true && return :all
    share === false && return :none
    share in (:all, directionwise, :none) && return share
    throw(ArgumentError("`share$(var)label` is :all, $(repr(directionwise)), :none, true, false or automatic, not $(repr(share))."))
end

different_labels(name::Symbol, texts) = throw(ArgumentError(
    "`share$(axis_letter(name))label` draws one label for all panels, but the labels of `$name` differ: $(join(repr.(string.(texts)), ", ", " and "))."))
