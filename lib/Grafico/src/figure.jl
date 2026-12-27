using Makie: Makie, Axis, Axis3, Figure, Legend, Lines, Scatter
import Makie.SpecApi as S
using Tables: Tables

function _inset_box_plotspecs(insets::AbstractVector{InsetSpec})::Vector{Makie.PlotSpec}
    specs = Makie.PlotSpec[]
    for ins in insets
        ins.visible || continue
        ins.show_box && ins.xlimits !== nothing && ins.ylimits !== nothing || continue
        any(isnothing, (ins.xlimits..., ins.ylimits...)) && continue
        x0, x1 = Float32(ins.xlimits[1]), Float32(ins.xlimits[2])
        y0, y1 = Float32(ins.ylimits[1]), Float32(ins.ylimits[2])
        rect = Rect2f(min(x0, x1), min(y0, y1), max(abs(x1 - x0), 1.0f-6), max(abs(y1 - y0), 1.0f-6))
        bcol = get(ins.kwargs, :bordercolor, :gray40)
        bw = Float32(get(ins.kwargs, :borderwidth, 1.5))
        push!(specs, Makie.PlotSpec(Makie.Poly, rect;
            color=(:transparent, 0.0), strokecolor=bcol, strokewidth=bw, inspectable=false))
    end
    return specs
end

function _append_inset_axes!(cells::Vector, pos::Tuple{Int,Int},
        base_plots::Vector{Makie.PlotSpec}, insets::AbstractVector{InsetSpec})
    for (number, ins) in enumerate(insets)
        ins.visible || continue
        b = ins.bbox
        w = clamp(b[2] - b[1], 0.08, 0.94)
        h = clamp(b[4] - b[3], 0.08, 0.94)
        hx = w < 0.999 ? clamp(b[1] / (1.0 - w), 0.0, 1.0) : 0.5
        hy = h < 0.999 ? clamp(b[3] / (1.0 - h), 0.0, 1.0) : 0.5
        extra = Pair{Symbol,Any}[]
        ins.xlimits === nothing && ins.ylimits === nothing || push!(extra, Pair{Symbol,Any}(:limits, (ins.xlimits, ins.ylimits)))
        for k in (:title, :xlabel, :ylabel)
            haskey(ins.kwargs, k) && push!(extra, Pair{Symbol,Any}(k, ins.kwargs[k]))
        end
        bg = get(ins.kwargs, :backgroundcolor, :white)
        inset_ax = S.Axis(;
            plots=copy(base_plots),
            width=Makie.Relative(w),
            height=Makie.Relative(h),
            halign=hx,
            valign=hy,
            tellwidth=false,
            tellheight=false,
            backgroundcolor=bg,
            extra...,
        )
        push!(cells, pos => named!(inset_ax, "inset $number"))
    end
    return cells
end

_grid_range(i::Int, ::Int) = i:i
_grid_range(r::AbstractUnitRange{Int}, ::Int) = first(r):last(r)
_grid_range(::Colon, n::Int) = 1:n

_ranges_overlap(a::AbstractUnitRange, b::AbstractUnitRange) = max(first(a), first(b)) <= min(last(a), last(b))

function _legend_block_spec(sections, legend;
        mode::Symbol=:none, default_orient::Symbol=:none)
    position = get(legend, :position, :right)
    resolved_mode = mode !== :none ? mode : (position === :inside ? :inside : :outside)
    shown = get(legend, :titlevisible, true)
    titles = Any[shown && !isempty(something(s.title, "")) ? s.title : nothing for s in sections]
    ## The settings of the legend's place, which those of `legend` replace.
    settings = Dict{Symbol,Any}()
    if resolved_mode === :inside
        settings[:orientation] = (default_orient === :none ? :vertical : default_orient)
        settings[:tellwidth], settings[:tellheight] = false, false
        settings[:halign], settings[:valign] = 0.95, 0.95
        settings[:backgroundcolor] = (:white, 0.92)
    elseif resolved_mode === :empty_cell
        settings[:orientation] = (default_orient === :none ? :vertical : default_orient)
        settings[:tellwidth], settings[:tellheight] = false, false
        settings[:halign], settings[:valign] = :center, :center
    else
        settings[:orientation] = (default_orient !== :none ? default_orient : position isa Symbol ? default_orientation(position) : :vertical)
    end
    for (key, value) in pairs(legend)
        key in (:show, :position, :merge) || (settings[key] = value)
    end
    return named!(S.Legend(Vector{Vector{LegendElement}}[s.samples for s in sections], Vector{Any}[s.texts for s in sections], titles; settings...), "legend")
end

# The line of the plot that drew each Makie plot of a figure, such as `:f` or `Symbol("line 1")`, as a
# written figure names its parts.
const DRAWN_LINES = WeakKeyDict{Makie.AbstractPlot,Union{Nothing,Symbol}}()

# The hook that links the entries of the legend `spec` to the plots they toggle. `content` is what
# the legend shows, with the colors and sizes of the theme: two legends with equal content show the
# same entries, which a drawn legend then keeps.
struct _LegendBindHook{F} <: Function
    apply::F
    content::Any
    sections::Any
    plot_slots::Any
end
(h::_LegendBindHook)(leg) = h.apply(leg)
function _LegendBindHook(spec::Makie.BlockSpec, sections::AbstractVector, plot_slots)
    function values(attributes::Makie.Attributes)
        found = Dict{Symbol,Any}()
        for (k, v) in attributes
            found[k] = _unobserve(v)
        end
        return found
    end
    ## The entries come from the sections, whose types Grafico knows, rather than from the spec, in which
    ## Makie keeps them as values of any type.
    entries = Any[]
    for section in sections
        of_section = Any[]
        for (samples, text) in zip(section.samples, section.texts)
            push!(of_section, (Any[(typeof(e), values(getfield(e, :attributes)::Makie.Attributes)) for e in samples], text))
        end
        push!(entries, (section.title, of_section))
    end
    kwargs = copy(spec.kwargs)
    delete!(kwargs, :entrygroups)
    return _LegendBindHook(leg -> _bind_legend_plots!(leg, sections, plot_slots), (kwargs, entries), sections, plot_slots)
end

_resolve_slot(slots::AbstractVector, idx::Int) = 1 <= idx <= length(slots) ? slots[idx] : nothing
_resolve_slot(slot_groups::AbstractVector, (g, idx)::Tuple{Int,Int}) = _resolve_slot(slot_groups[g], idx)

# The plots that a click on an entry of the legend hides and shows: `pl`, or the plots inside it when its
# plot type, such as `RainClouds`, has no `visible` of its own.
_toggled(pl::Makie.AbstractPlot) = haskey(pl.attributes, :visible) ? Makie.AbstractPlot[pl] :
    reduce(vcat, map(_toggled, pl.plots); init = Makie.AbstractPlot[])

function _bind_legend_plots!(leg::Makie.Legend, sections, plot_slots::AbstractVector)
    groups = leg.entrygroups[]
    length(groups) == length(sections) || return nothing
    bound = false
    for (sidx, (_, entries)) in enumerate(groups)
        sec = sections[sidx]
        length(entries) == length(sec.indices) || continue
        for (eidx, entry) in enumerate(entries)
            isempty(entry.elements) && continue
            matched = Makie.AbstractPlot[]
            for ref in sec.indices[eidx]
                pl = _resolve_slot(plot_slots, ref)
                pl === nothing && continue
                for part in _toggled(pl)
                    any(x -> x === part, matched) || push!(matched, part)
                end
            end
            # Put matched plots only on the first element so Makie's toggle flips each plot once.
            all(i -> i == 1 ? entry.elements[1].plots == matched : isempty(entry.elements[i].plots), eachindex(entry.elements)) && continue
            foreach(el -> empty!(el.plots), entry.elements)
            append!(entry.elements[1].plots, matched)
            bound = true
        end
    end
    bound && Makie.notify(leg.entrygroups)
    return nothing
end

"""
    spec(plot, [input]; options...) -> Makie.GridLayoutSpec

Compile `plot`, over `input` when it takes one, into a declarative
`Makie.SpecApi.GridLayout` without creating a `Figure` or `Scene`. Observable data and mappings
are read at their current values; visual and axis settings keep their live connections. Use
`Figure(plot)` to connect future data and mapping updates.
"""
spec(plot::Union{Layer,Layers}, args...; options...) = spec(Graphic(plot), args...; options...)

function spec(plot::Graphic, args...; options...)
    is_grid(plot) && return spec_of_grid(plot, args...; options...)
    if takes_input(plot)
        isempty(args) && throw(ArgumentError("The plot reads paths of its input, such as `:data.V`; draw it with `Figure(plot, input)`"))
        ## The latest world: code that the browser runs defines the plot after the caller started.
        return spec(Base.invokelatest(resolve, plot, first(args)), Base.tail(args)...; options...)
    end
    plot = resolve(plot, nothing)
    _hasobs(plot) && return spec(_snapshot(plot),args...;options...)
    draw() = panels_spec(plot; options...)
    return plot.theme === nothing ? draw() : Makie.with_theme(draw, makie_theme(plot.theme))
end

function spec_of_grid(plot::Graphic, args...; layout=(;), options...)
    draw() = grid_spec(plot, [position => child_spec(inner, args...; options...) for (position, inner) in plot.cells], grid_settings(plot, layout))
    return plot.theme === nothing ? draw() : Makie.with_theme(draw, makie_theme(plot.theme))
end

# The grid of the panels of the resolved `plot`, with its legend and colorbars.
function panels_spec(plot::Graphic; axis=(;), legend=(;), colorbar=(;), facet=(;), _trace=nothing)
    ## The settings are kept in dictionaries, whose type is the same for any settings, so that the functions
    ## that take them compile once.
    settings_of(blocks...) = merge(OrderedDict{Symbol,Any}(), (OrderedDict{Symbol,Any}(pairs(block)) for block in blocks)...)
    legend = settings_of(legend_settings(plot.theme, plot.layout === nothing ? NamedArguments() : plot.layout.settings), legend)
    colorbar = settings_of(_theme_colorbar_settings(plot.theme), colorbar)
    facet_scales, facet_options = _layout_facet_scales_and_options(plot.layout)
    facet = settings_of(facet_options, facet)
    plot.layout === nothing || get(plot.layout.settings, :sharelegend, true) || throw(ArgumentError(
        "The panels of one plot share its legend. `sharelegend = false` is only for a grid, as in `Graphic([a b])`."))
    panel = settings_of(panel_settings(plot))
    settings = axis_settings(panel, plot.theme)
    plots = plots_of(plot)
    (; layers, runs, axes, scales, texts) = combined(plots, facet_scales, panel, settings,
        plot.theme === nothing ? Makie.Attributes() : makie_theme(plot.theme), axis)
    ae = compute_axes_grid(ProcessedLayer[first(pair) for pair in layers], scales, axes, runs,
        _kwdict(facet, :facet), _header_labels(plot.header))

    ## The plots of each Makie axis, and the place of the first one among those of all axes, which the
    ## legend uses to find the plots that an entry shows.
    counts = Int[length(ase.processedlayers) for ase in ae]
    offsets = similar(counts)
    total = 0
    for i in eachindex(counts)
        offsets[i] = total
        total += counts[i]
    end
    plot_slots = Vector{Union{Nothing,Makie.Plot}}(nothing, sum(counts))
    insets = gathered(plot)
    ## An inset shows the plots on the first x and y axis of the first panel with data. If there are none,
    ## it shows the first plots of the panel.
    first_drawn = something(findfirst(ase -> !isempty(ase.entries), ae), first(CartesianIndices(ae)))
    on_first_axes = CartesianIndex{3}[]
    for k in eachindex(runs)
        index = CartesianIndex(first_drawn[1], first_drawn[2], k)
        runs[k] == first(runs) && !isempty(ae[index].entries) && push!(on_first_axes, index)
    end
    inset_axes = isempty(insets) ? CartesianIndex{3}[] : isempty(on_first_axes) ? [first_drawn] : on_first_axes
    drawn_plots(index) = Makie.PlotSpec[_entry_spec(_resolve_entry_measures(entry, ae[index])) for entry in ae[index].entries]
    function build(index)
        ase, count, offset = ae[index], counts[index], offsets[index]
        _trace === nothing || push!(_trace, ase)
        specs = drawn_plots(index)
        !isempty(inset_axes) && index == last(inset_axes) && append!(specs, _inset_box_plotspecs(insets))
        block = _axis_spec(ase.axis, specs)
        block.then(_InspectorHook(axis -> begin
            for (k, pl) in enumerate(axis.scene.plots)
                k <= count || continue
                plot_slots[offset + k] = pl
                DRAWN_LINES[pl] = ase.processedlayers[k].line
                PART_NAMES[pl] = layer_name(ase.processedlayers[k])
            end
            label_inspector!(axis, ase; inspector_spec=plot.inspector)
        end))
        return block
    end
    placed = place_panels(ae, runs, settings, linked_names(get(panel, :link, LinkGroups())::LinkGroups), build; facet)
    cells = placed.cells
    if !isempty(inset_axes)
        inset_plots = Makie.PlotSpec[]
        for index in inset_axes
            append!(inset_plots, drawn_plots(index))
        end
        _append_inset_axes!(cells, placed.cell(first(inset_axes)), inset_plots, insets)
    end

    shift = (0, 0)
    if get(legend, :show, true)
        sections = legend_sections(ae, texts, get(legend, :merge, nothing), drawn_groups(layers))
        isempty(sections) || (shift = place_legend!(cells, sections, legend, placed, size(ae, 1), size(ae, 2), plot_slots))
    end
    rows_down, cols_right = shift
    any(!=(0), shift) && (cells = [(moved(p[1], rows_down), moved(p[2], cols_right), p[3:end]...) => s for (p, s) in cells])
    grid = S.GridLayout(cells; placed.xaxislinks, placed.yaxislinks)::Makie.GridLayoutSpec
    grid = sized_layout(grid, placed, shift, Dict{Symbol,Any}(pairs(grid_settings(plot, (;)))))
    return with_colorbars(grid, ae, colorbar)
end

# A row or column of a grid, or a range of them, moved by `by`.
moved(at::Integer, by::Int) = at + by
moved(at::AbstractUnitRange, by::Int) = (first(at) + by):(last(at) + by)

# Add the legend of `sections` to `cells`, where the setting `position` of `legend` says: a tuple of the rows and
# columns of panels that it takes, `:inside` the first panel, or `:top`, `:bottom`, `:left` or `:right` of the
# panels. Its rows and columns count panels, so they skip the rows and columns that hold only an axis. Returns
# how many rows and columns the cells move down and right to make room for the legend.
function place_legend!(cells::Vector{Pair{Any,Any}}, sections, legend::AbstractDict, placed, rows::Int, cols::Int, plot_slots)::Tuple{Int,Int}
    shift = (0, 0)
    position = get(legend, :position, :right)
    if position isa Tuple{Any,Any}
        rr, cc = _grid_range(position[1], rows)::UnitRange{Int}, _grid_range(position[2], cols)::UnitRange{Int}
        in_grid = first(rr) >= 1 && last(rr) <= rows && first(cc) >= 1 && last(cc) <= cols
        mode = any(panel -> panel[1] in rr && panel[2] in cc && placed.present[panel], CartesianIndices((rows, cols))) ? :inside :
            in_grid ? :empty_cell : :outside
        default_orient = if mode === :inside
            :vertical
        elseif mode === :empty_cell
            length(cc) > length(rr) ? :horizontal : :vertical
        else
            (last(rr) > rows || first(rr) < 1) ? :horizontal : :vertical
        end
        span(range, at) = length(range) == 1 ? at(only(range)) : (at(first(range)):at(last(range)))
        area = (span(rr, placed.row), span(cc, placed.col))
        if mode === :empty_cell
            ## An axis above the legend stops reaching into the cell that the legend takes.
            for (p, s) in cells
                if s isa Makie.BlockSpec && s.type === :Axis && p isa Tuple{Int,Int} &&
                        p[1] == placed.row(first(rr)) - 1 && p[2] in placed.col(first(cc)):placed.col(last(cc)) &&
                        get(s.kwargs, :alignmode, nothing) == Makie.Mixed(bottom = Makie.GridLayoutBase.Protrusion(0))
                    delete!(s.kwargs, :alignmode)
                end
            end
        end
    else
        mode, default_orient = :none, :none
        whole(at, count) = count == 1 ? at(1) : (at(1):at(count))
        all_rows, all_cols = whole(placed.row, rows), whole(placed.col, cols)
        position === :top && (shift = (1, 0))
        position === :left && (shift = (0, 1))
        area = position === :inside ? placed.cell(CartesianIndex(1, 1)) : position === :top ? (0, all_cols) : position === :left ? (all_rows, 0) :
            position === :bottom ? (placed.size[1] + 1, all_cols) : (all_rows, placed.size[2] + 1)
    end
    leg_spec = _legend_block_spec(sections, legend; mode, default_orient)
    leg_spec.then(_LegendBindHook(leg_spec, sections, plot_slots))
    push!(cells, Pair{Any,Any}(area, leg_spec))
    return shift
end

# `grid` with the colorbars of the panels `ae` beside it, where the setting `position` of `colorbar` says.
function with_colorbars(grid::Makie.GridLayoutSpec, ae::Array{AxisSpecEntries,3}, colorbar::AbstractDict)::Makie.GridLayoutSpec
    get(colorbar, :show, true) || return grid
    guides = compute_colorbars(ae[:, :, 1])
    isempty(guides) && return grid
    position = get(colorbar, :position, :right)
    vertical = get(colorbar, :vertical, default_isvertical(position))::Bool
    options = (; (key => value for (key, value) in pairs(colorbar) if key ∉ (:show, :position, :vertical))...)
    cells = Pair{Any,Any}[]
    for (i, guide) in enumerate(guides)
        push!(cells, Pair{Any,Any}(vertical ? (1, i) : (i, 1), named!(S.Colorbar(; guide..., vertical, options...), i == 1 ? "colorbar" : "colorbar $i")))
    end
    bars = S.GridLayout(cells)::Makie.GridLayoutSpec
    both = position === :left ? [(1, 1) => bars, (1, 2) => grid] :
           position === :top ? [(1, 1) => bars, (2, 1) => grid] :
           position === :bottom ? [(1, 1) => grid, (2, 1) => bars] :
           [(1, 1) => grid, (1, 2) => bars]
    ## Makie links axes only as the outermost grid says.
    return S.GridLayout(both; grid.xaxislinks, grid.yaxislinks)::Makie.GridLayoutSpec
end

function _format_inspector_values(value, names::Union{Nothing,Dict}, digits::Int)::Vector{String}
    format_one(v) = begin
        if names !== nothing && haskey(names, v)
            return string(names[v])
        elseif v isa Real && !(v isa Bool)
            return inspected(v; digits)
        else
            return string(v)
        end
    end
    if value isa AbstractVector
        return String[format_one(v) for v in value]
    else
        return String[format_one(value)]
    end
end

function _collect_inspector_fields(p, categoricalscales, inspector_spec::Union{Nothing,Inspector})
    mapping = channel_mapping(p)
    categorical_by_key = Dict{Symbol,Tuple{String,Dict,Any}}()
    for (key, value) in pairs(p.primary)
        scale = get(categoricalscales, ScaleKey(get(mapping, key, nothing), get(p.scale_mapping, key, nothing)), nothing)
        scale === nothing && continue
        names = Dict(zip(datavalues(scale), datalabels(scale)))
        categorical_by_key[key] = (string(getlabel(scale)), names, value)
    end
    digits = inspector_spec === nothing ? 4 : inspector_spec.digits
    fields = Pair{String,Vector{String}}[]
    if inspector_spec === nothing || isempty(inspector_spec.fields)
        for (key, _) in pairs(p.primary)
            haskey(categorical_by_key, key) || continue
            title, names, value = categorical_by_key[key]
            push!(fields, title => _format_inspector_values(value, names, digits))
        end
    else
        for field in inspector_spec.fields
            fname = string(field)
            if haskey(categorical_by_key, field)
                title, names, value = categorical_by_key[field]
                push!(fields, title => _format_inspector_values(value, names, digits))
            elseif haskey(p.primary, field)
                label = string(get(p.labels, field, field))
                push!(fields, label => _format_inspector_values(p.primary[field], nothing, digits))
            elseif haskey(p.named, field)
                label = string(get(p.labels, field, field))
                push!(fields, label => _format_inspector_values(p.named[field], nothing, digits))
            else
                matched = false
                for (_, (title, names, value)) in categorical_by_key
                    if title == fname
                        push!(fields, title => _format_inspector_values(value, names, digits))
                        matched = true
                        break
                    end
                end
                matched && continue
                for (key, value) in pairs(p.primary)
                    lbl = string(get(p.labels, key, ""))
                    if lbl == fname
                        push!(fields, lbl => _format_inspector_values(value, nothing, digits))
                        matched = true
                        break
                    end
                end
                matched && continue
                for (key, value) in pairs(p.named)
                    lbl = string(get(p.labels, key, ""))
                    if lbl == fname
                        push!(fields, lbl => _format_inspector_values(value, nothing, digits))
                        break
                    end
                end
            end
        end
    end
    return fields
end

function _build_entry_inspector_attrs(p, categoricalscales, xlabel::String, ylabel::String, zlabel::String, is3d::Bool, plot_label::String, inspector_spec::Union{Nothing,Inspector})
    if inspector_spec !== nothing && !inspector_spec.show
        return (:inspectable => false,)
    end
    if inspector_spec !== nothing && inspector_spec.callback !== nothing
        return (:inspector_label => inspector_spec.callback,)
    end
    digits = inspector_spec === nothing ? 4 : inspector_spec.digits
    show_coords = inspector_spec === nothing ? true : inspector_spec.show_coords
    fields = _collect_inspector_fields(p, categoricalscales, inspector_spec)
    label = inspector_spec !== nothing && inspector_spec.title !== nothing ? inspector_spec.title :
        (inspector_spec !== nothing && !isempty(plot_label) ? plot_label : "")
    return (:inspector_label => DeclarativeInspector(label, xlabel, ylabel, zlabel, is3d, show_coords, digits, fields),)
end

struct _InspectorHook{F} <: Function
    apply::F
end
(h::_InspectorHook)(axis) = h.apply(axis)

# The text the inspector shows for a point of a plot on `axis`: its coordinates under the labels of
# the axes, then the configured fields or categorical group values under each scale's title.
function label_inspector!(axis, entries::AxisSpecEntries; inspector_spec::Union{Nothing,Inspector}=nothing)
    (axis isa Axis || axis isa Axis3) || return nothing
    is3d = axis isa Axis3
    xlabel = string(axis.xlabel[])
    ylabel = string(axis.ylabel[])
    zlabel = is3d && hasproperty(axis, :zlabel) ? string(axis.zlabel[]) : "z"
    for (plot, p) in zip(axis.scene.plots, entries.processedlayers)
        plot_label = haskey(plot, :label) ? string(something(plot.label[], "")) : ""
        extra = _build_entry_inspector_attrs(p, entries.categoricalscales, xlabel, ylabel, zlabel, is3d, plot_label, inspector_spec)
        for (k, v) in extra
            if k === :inspectable
                plot.inspectable = v
            else
                plot.inspector_label = v
            end
        end
    end
    return nothing
end

# A number as the inspector shows it: configurable significant digits, and a power of ten for a
# very large or very small one, such as 1.234×10⁻⁵.
function inspected(value; digits::Int=4)::String
    value isa Real && isfinite(value) || return string(value)
    value == 0 && return "0"
    power = floor(Int, log10(abs(value)))
    fmt(x) = replace(string(round(x; sigdigits=digits)), r"\.0$" => "")
    -3 <= power < digits && return fmt(value)
    superscript = map(c -> c == '-' ? '⁻' : "⁰¹²³⁴⁵⁶⁷⁸⁹"[nextind("⁰¹²³⁴⁵⁶⁷⁸⁹", 0, c - '0' + 1)], string(power))
    return "$(fmt(value / 10.0^power))×10$superscript"
end

# The processed layers of each line, drawn or not, each with the values of its groups' roles. A
# role the line takes from the header is left out of the layers whose plot type cannot show it, such
# as `markersize` of `Lines`. Its values still divide the line's points into groups, as other roles'
# values do, and stay among the values of the groups for the legend.
function processed_lines(lines::Vector{PlotLine})::Vector{Vector{Pair{ProcessedLayer,NamedArguments}}}
    drawn = Layers[line.layers === nothing || line.layers === false ? Layers(Layer[]) : mapped_layers(drawable(line.layers)) for line in lines]
    ## A shape, such as an annotation, is on the axes of the plot's other layers, if these are all on the same ones.
    pairs_of_axes = Tuple{Symbol,Symbol}[]
    for layers in drawn, layer in layers.layers
        fixes_all(layer) || axes_of(layer) in pairs_of_axes || push!(pairs_of_axes, axes_of(layer))
    end
    names = length(pairs_of_axes) == 1 ? only(pairs_of_axes) : nothing
    found = Vector{Pair{ProcessedLayer,NamedArguments}}[]
    for (i, line) in enumerate(lines)
        # TODO: a line without a name is known by its place, which changes when a line is added above it.
        name = something(line.name, Symbol("line ", i))
        of_line = Pair{ProcessedLayer,NamedArguments}[]
        for layer in drawn[i].layers
            layer = names !== nothing && fixes_all(layer) ? on_axes(names, layer) : layer
            for p in process(layer).layers
                shown = channel_mapping(p)
                primary, named, labels = copy(p.primary), copy(p.named), copy(p.labels)
                ## The roles of the header that the plot type cannot show.
                for key in line.shared
                    !haskey(shown, key) && hardcoded_mapping(key) === nothing || continue
                    for values in (primary, named, labels)
                        haskey(values, key) && delete!(values, key)
                    end
                end
                push!(of_line, Pair{ProcessedLayer,NamedArguments}(ProcessedLayer(p; primary, named, labels, line = name, axis_names=axes_of(layer)), p.primary))
            end
        end
        push!(found, of_line)
    end
    return found
end

# The layers that have points: those that map a value, and those whose `visual` fixes all its
# arguments, such as `visual(Lines, [0, 1], [0, 1])`. A layer with neither, such as the line
# `visual(Scatter)` under a header without a mapping, draws nothing until the editor or the code
# gives it a mapping.
function mapped_layers(drawn::AbstractAlgebraic)::Layers
    layers::Layers = drawn
    return Layers(filter(layer -> any(!isnothing, layer.positional) || !isempty(layer.named) || fixes_all(layer), layers.layers))
end

# The values of each group that the layers in `drawn` draw, such as `:color => "oak"`.
function drawn_groups(drawn)::Vector{Dict{Symbol,Any}}
    found = Dict{Symbol,Any}[]
    for (_, primary) in drawn
        isempty(primary) && continue
        for i in eachindex(first(values(primary)))
            group = Dict{Symbol,Any}()
            for (key, column) in pairs(primary)
                group[key] = column[i]
            end
            push!(found, group)
        end
    end
    return found
end

# The named roles each line can show: those of its plot types, and those that split it into subplots.
function mappings(plot::Graphic)::Vector{Vector{Symbol}}
    facets = [:wrap, :row, :col, :group]
    return map(drawn_or_kept(plot).lines) do line
        layers = reduce(vcat, processed_lines(own_lines(line)); init=Pair{ProcessedLayer,NamedArguments}[])
        union((Symbol[key for key in keys(channel_mapping(p)) if key isa Symbol] for (p, _) in layers)..., facets)
    end
end

# The kind of each role from the types of its values in each line, `role => type`, as
# Grafico judges a column of values of that type. A type of `Any` is not known.
function scale_kinds(types::Vector{Pair{Symbol,Any}})::Dict{Symbol,Symbol}
    found = Dict{Symbol,Set{Union{Nothing,Symbol}}}()
    for (role, type) in types
        judged = type === Any ? nothing : scientific_type(type)
        push!(get!(Set{Union{Nothing,Symbol}}, found, role),
            judged === continuous ? :continuous : judged === categorical ? :categorical : nothing)
    end
    return Dict(role => only(kinds) for (role, kinds) in found if length(kinds) == 1 && only(kinds) !== nothing)
end
# A plot that takes its input: the types of the values that each line's named roles read from the
# items of `input`, inferred without drawing. A line with data of its own, or that reads a named
# result, is left out.
function scale_kinds(plot::Graphic, input)::Dict{Symbol,Symbol}
    takes_input(plot) || return scale_kinds(plot)
    return scale_kinds(input_types(plot, input))
end
function input_types(plot::Graphic, input)::Vector{Pair{Symbol,Any}}
    types = Pair{Symbol,Any}[]
    for line in plot.lines
        line.layers isa InputLine && line.layers.result === nothing || continue
        term(line) === nothing || (append!(types, input_types(own_plot(plot, line.layers), input)); continue)
        layer = inherited(plot, line.layers).layer
        for l in (layer isa Layers ? layer.layers : layer isa Layer ? [layer] : Layer[])
            l.data === nothing || continue
            append!(types, [role => value_type(value, input) for (role, value) in pairs(l.named)])
        end
    end
    return types
end

# A plot of data that it holds: the types of the columns of each line's data.
function scale_kinds(plot::Graphic)::Dict{Symbol,Symbol}
    types = Pair{Symbol,Any}[]
    for line in own_lines(drawn_or_kept(plot)), layer in (line.layers isa Layers ? line.layers.layers : [line.layers])
        layer isa Layer && layer.data isa Columns || continue
        columns = Tables.columns(layer.data.columns)
        type(name::Union{Symbol,AbstractString}) = eltype(Tables.getcolumn(columns, Symbol(name)))
        type(value::Pair) = last(value) isa AbstractString ? type(first(value)) :
            Base.infer_return_type(last(value) isa Pair ? first(last(value)) : last(value), Tuple{type(first(value))})
        type(_) = Any
        append!(types, [role => type(value) for (role, value) in pairs(layer.named)])
    end
    return scale_kinds(types)
end

function scale_categories(plot::Graphic)::Dict{Symbol,Vector{Any}}
    found = Dict{Symbol,Vector{Any}}()
    for layers in processed_lines(own_lines(drawn_or_kept(plot))), (p, _) in layers, (key, values) in pairs(p.primary)
        key isa Symbol && append!(get!(Vector{Any}, found, key), values)
    end
    return Dict(key => category_order(values) for (key, values) in found)
end

# The values of a scale of categories, each once, in order. Values that do not sort together, such
# as numbers and text, keep the order they come in.
function category_order(values::Vector)::Vector
    values = unique(values)
    try
        return sort(values)
    catch err
        err isa MethodError || rethrow()
        return values
    end
end


# What a legend text names: the role, or the name of the scale.
label_key(key::ScaleKey) = something(key.name, role(key))
# The scale that shows the value `key` of `p`, whose channels are `mapping`.
scale_of(p::ProcessedLayer, mapping, key) = ScaleKey(get(mapping, key, nothing), get(p.scale_mapping, key, nothing))

# The pieces of a plot, such as its scatter and its lines: the processed layers of one plot type and
# one set of attributes.
piece(p::ProcessedLayer) = (p.plottype, p.attributes)

# A section of the legend: the samples and the text of each entry, and the title. `indices` holds, for
# each entry, the plots that the entry toggles: their places among the drawn groups, or for a legend that
# merges the legends of several plots, the plot and the place in it.
struct LegendSection{I}
    samples::Vector{Vector{LegendElement}}
    texts::Vector{Any}
    title::Union{Nothing,String}
    indices::Vector{Vector{I}}
end

# The groups that the pieces of a legend drew: the piece, and the value of each categorical scale that it
# shows, by the scale.
const DrawnGroups = Vector{Pair{Tuple{Type,Dict{Symbol,Any}},Dict{ScaleKey,Any}}}

# The groups that the processed layers drew, each with the value of each categorical scale in `order` that it
# shows. A layer that does not map a scale still shows its value if all groups of `all_groups` with the values of
# its group agree on one.
function legend_groups(processed::Vector{ProcessedLayer}, categorical::OrderedDict{ScaleKey,Any}, order::Vector{ScaleKey},
        all_groups::Vector{Dict{Symbol,Any}})::DrawnGroups
    groups = DrawnGroups()
    for p in processed
        mapping = channel_mapping(p)
        values = Dict{ScaleKey,Any}()
        for (key, value) in pairs(p.primary)
            scale = scale_of(p, mapping, key)
            haskey(categorical, scale) && (values[scale] = value)
        end
        ## The groups of `all_groups` with the values of this piece's group.
        same = Dict{Symbol,Any}[]
        for g in all_groups
            agrees = true
            for (key, value) in pairs(p.primary)
                agrees &= isequal(get(g, key, nothing), value)
            end
            agrees && push!(same, g)
        end
        for channel in order
            (haskey(values, channel) || haskey(mapping, role(channel))) && continue
            found = Any[]
            for g in same
                haskey(g, role(channel)) && !(g[role(channel)] in found) && push!(found, g[role(channel)])
            end
            length(found) == 1 && (values[channel] = only(found))
        end
        push!(groups, eltype(DrawnGroups)(piece(p), values))
    end
    return groups
end

# The legend's sections: the categorical scales' sections, then one for each continuous scale, then one
# for the pieces with their own label. A section without entries is left out. `all_groups` are the
# values of every group's roles, as `figure` takes them.
function legend_sections(grid::Array{AxisSpecEntries,3}, texts::Vector{Pair{Symbol,Function}}, merge, all_groups::Vector{Dict{Symbol,Any}})
    ## The scales that the legend shows, each once, in the order of the panels.
    categorical, continuous = OrderedDict{ScaleKey,Any}(), OrderedDict{ScaleKey,Any}()
    for entry in grid
        for (key, scale) in legendable_scales(Val(:categorical), entry.categoricalscales)
            get!(categorical, key, scale)
        end
        for (key, scale) in legendable_scales(Val(:continuous), entry.continuousscales)
            get!(continuous, key, scale)
        end
    end
    order = collect(keys(categorical))
    processed = ProcessedLayer[]
    for entry in grid
        append!(processed, entry.processedlayers)
    end
    groups = legend_groups(processed, categorical, order, all_groups)
    keys_of_order = Symbol[label_key(channel) for channel in order]
    for (r, _) in texts
        r in keys_of_order || error("The legend text is given for $r, which no categorical role of the plot maps")
    end
    names = Dict{ScaleKey,Dict{Any,String}}()
    for (channel, scale) in categorical
        of_scale = Dict{Any,String}()
        for (value, label) in zip(datavalues(scale), datalabels(scale))
            of_scale[value] = string(label)
        end
        names[channel] = of_scale
    end
    sections = LegendSection{Int}[]
    for section in section_roles(order, groups, merge)
        keys_of_section = Symbol[label_key(channel) for channel in section]
        given = Function[]
        for (r, text) in texts
            r in keys_of_section && push!(given, text)
        end
        length(given) <= 1 || error("The legend texts of $(join(keys_of_section, " and ")) name one section; give one")
        push!(sections, categorical_section(section, categorical, groups, processed, names, given))
    end
    for (channel, scale) in continuous
        push!(sections, continuous_section(channel, scale, processed))
    end
    push!(sections, labeled_section(processed))
    return filter(section -> !isempty(section.texts), sections)
end

# The section of the legend for the processed layers with their own label: one entry for each label, with the
# samples of the layers that have it.
function labeled_section(processed::Vector{ProcessedLayer})::LegendSection{Int}
    labels = Any[]
    for p in processed
        haskey(p.attributes, :label) && !(p.attributes[:label] in labels) && push!(labels, p.attributes[:label])
    end
    samples, indices = Vector{LegendElement}[], Vector{Int}[]
    for label in labels
        found, drawn = LegendElement[], Int[]
        for (i, p) in enumerate(processed)
            get(p.attributes, :label, nothing) == label || continue
            push!(drawn, i)
            any(other -> piece(other) == piece(p), view(processed, 1:i-1)) || append!(found, _legend_elements(p, MixedArguments()))
        end
        push!(samples, found)
        push!(indices, drawn)
    end
    return LegendSection(samples, labels, nothing, indices)
end

# The values of each drawn group in `section`, a vector of channels: one tuple for each distinct
# combination, from the groups that map all of them.
function combinations(section::Vector{ScaleKey}, groups::DrawnGroups)::Vector{Vector{Any}}
    found = Vector{Any}[]
    for (_, values) in groups
        issubset(section, keys(values)) && append!(found, group_combinations(section, values))
    end
    return unique(found)
end

# The combinations of the values of `section` in one drawn group. A plot that draws all its groups at
# once, such as the bars of `BarPlot`, holds a vector of values, one for each
# element it draws; the combinations then pair the elements' values in order.
function group_combinations(section::Vector{ScaleKey}, values::Dict{ScaleKey,Any})::Vector{Vector{Any}}
    n = nothing
    for channel in section
        value = values[channel]
        value isa AbstractVector || continue
        n === nothing || n == length(value) || error("The values of a drawn group for $section have different lengths")
        n = length(value)
    end
    n === nothing && return [Any[values[channel] for channel in section]]
    found = Vector{Any}[]
    for i in 1:n
        combination = Any[]
        for channel in section
            value = values[channel]
            push!(combination, value isa AbstractVector ? value[i] : value)
        end
        push!(found, combination)
    end
    return found
end

# Whether a drawn group's value of a channel is `value`, or holds it, for a plot that draws all its
# groups at once.
drew_value(drawn, value) = drawn isa AbstractVector ? any(isequal(value), drawn) : isequal(drawn, value)

# The scales of each legend section. With `merge = false`, each has its own. Otherwise those
# that `merge` names share one; then sections join while one of their channels determines the
# others: while there are as many combinations of their values as one of them has values.
function section_roles(order::Vector{ScaleKey}, groups::DrawnGroups, merge)::Vector{Vector{ScaleKey}}
    roles = Symbol[role(channel) for channel in order]
    sections = Vector{ScaleKey}[]
    if merge === false
        for channel in order
            push!(sections, [channel])
        end
        return sections
    end
    merged = merge === true ? roles : merge === nothing ? Symbol[] : Symbol[r for r in merge]
    for r in merged
        r in roles || error("The legend merges $r, which no categorical role of the plot maps")
    end
    together = ScaleKey[]
    for channel in order
        length(merged) > 1 && role(channel) in merged ? push!(together, channel) : push!(sections, [channel])
    end
    isempty(together) || pushfirst!(sections, together)
    i = 1
    while i <= length(sections)
        j = i + 1
        while j <= length(sections) && !determined([sections[i]; sections[j]], groups)
            j += 1
        end
        j > length(sections) ? (i += 1) : (append!(sections[i], sections[j]); deleteat!(sections, j))
    end
    return sections
end

# Whether one channel of `section` determines the others: whether the drawn groups have as many
# combinations of their values as one channel has values.
function determined(section::Vector{ScaleKey}, groups::DrawnGroups)::Bool
    found = combinations(section, groups)
    isempty(found) && return false
    most = 0
    for k in eachindex(section)
        values = Any[]
        for combination in found
            combination[k] in values || push!(values, combination[k])
        end
        most = max(most, length(values))
    end
    return length(found) == most
end

# The section of categorical channels: one entry for each combination of their values that is
# drawn, in the order of the scales. Its text is that of the function in `given`, if there is one, or
# the values' names, each name once.
# Its title joins the titles of the scales, each once, without the empty ones.
function categorical_section(section::Vector{ScaleKey}, scales::OrderedDict{ScaleKey,Any}, groups::DrawnGroups,
        processed::Vector{ProcessedLayer}, names::Dict{ScaleKey,Dict{Any,String}}, given::Vector{Function})::LegendSection{Int}
    ## The legend shows the categorical scales of the section, whose palettes are known.
    of_section = CategoricalScale[scales[channel] for channel in section]
    ## The entries follow the order of the values in their scales: by the place of their first value,
    ## then of their second, and so on.
    found = combinations(section, groups)
    places = Vector{Int}[]
    for combination in found
        place = Int[]
        for (k, value) in enumerate(combination)
            push!(place, something(findfirst(isequal(value), datavalues(of_section[k])), typemax(Int)))
        end
        push!(places, place)
    end
    ## Sorting by the last place first, then by each earlier one, keeps the order of equal places.
    order = collect(1:length(found))
    for k in length(section):-1:1
        order = order[sortperm(Int[places[i][k] for i in order])]
    end
    found = found[order]
    samples, texts, indices = Vector{LegendElement}[], Any[], Vector{Int}[]
    for combination in found
        values, entry_looks = Dict{ScaleKey,Any}(), Dict{ScaleKey,Any}()
        for (k, channel) in enumerate(section)
            values[channel] = combination[k]
            scale = of_section[k]
            entry_looks[channel] = plotvalues(scale)[findfirst(isequal(combination[k]), datavalues(scale))]
        end
        push!(samples, entry_samples(entry_looks, values, processed, groups))
        if isempty(given)
            shown = String[]
            for (channel, value) in zip(section, combination)
                name = names[channel][value]
                name in shown || push!(shown, name)
            end
            push!(texts, join(shown, ", "))
        else
            entry_values, entry_names = Dict{Symbol,Any}(), Dict{Symbol,Dict{Any,String}}()
            for (channel, of_channel) in names
                entry_names[role(channel)] = of_channel
            end
            for (channel, value) in zip(section, combination)
                entry_values[role(channel)] = value
                entry_names[role(channel)] = names[channel]
            end
            push!(texts, Base.invokelatest(only(given), LegendEntry(entry_values, entry_names)))
        end
        drawn_here = Int[]
        for (i, (_, drawn)) in enumerate(groups)
            shows = true
            for channel in section
                shows &= haskey(drawn, channel) && drew_value(drawn[channel], values[channel])
            end
            shows && push!(drawn_here, i)
        end
        push!(indices, drawn_here)
    end
    titles = String[]
    for scale in of_section
        title = string(getlabel(scale))
        isempty(title) || title in titles || push!(titles, title)
    end
    return LegendSection(samples, texts, join(titles, ", "), indices)
end

# The samples of one entry: one from each piece that drew a group with the entry's `values`, drawn
# with the entry's `looks`, as `channel => look`.
function entry_samples(looks::Dict{ScaleKey,Any}, values::Dict{ScaleKey,Any}, processed::Vector{ProcessedLayer}, groups::DrawnGroups)
    samples = LegendElement[]
    for (i, p) in enumerate(processed)
        ## Each piece once.
        any(other -> piece(other) == piece(p), view(processed, 1:i-1)) && continue
        mapping = channel_mapping(p)
        attributes = MixedArguments()
        for key in Iterators.flatten((keys(p.primary), keys(p.named)))
            channel = scale_of(p, mapping, key)
            haskey(looks, channel) && store!(attributes, key, looks[channel])
        end
        isempty(attributes) && continue
        drew = false
        for (drawn_by, group) in groups
            drawn_by == piece(p) || continue
            shows = true
            for (channel, value) in values
                shows &= !haskey(group, channel) || drew_value(group[channel], value)
            end
            drew |= shows
        end
        drew && append!(samples, _legend_elements(p, attributes))
    end
    return samples
end

# The section of a continuous scale, such as marker sizes: an entry for each of its ticks.
function continuous_section(channel::ScaleKey, scale, processed::Vector{ProcessedLayer})::LegendSection{Int}
    _, looks, labels = datavalues_plotvalues_datalabels(channel.role, scale)
    samples = Vector{LegendElement}[]
    for look in looks
        found = LegendElement[]
        for (i, p) in enumerate(processed)
            any(other -> piece(other) == piece(p), view(processed, 1:i-1)) && continue
            mapping = channel_mapping(p)
            attributes = MixedArguments()
            for key in keys(p.named)
                scale_of(p, mapping, key) == channel && (attributes[key] = look)
            end
            isempty(attributes) || append!(found, _legend_elements(p, attributes))
        end
        push!(samples, found)
    end
    texts, indices = Any[], Vector{Int}[]
    for label in labels
        push!(texts, string(label))
        push!(indices, Int[])
    end
    return LegendSection(samples, texts, string(getlabel(scale)), indices)
end

# Grafico-specific keys inside `Theme(Legend = ...)` and `Theme(Colorbar = ...)`, stripped before
# building a Makie `Theme`.
const _GRAFICO_THEME_DROPS = Dict(:Legend => (:show, :position, :merge), :Colorbar => (:show, :position, :vertical))

_theme_block(::Nothing, ::Symbol) = (;)
_theme_block(theme::PlotTheme, block::Symbol) = (val = get(theme.settings, block, nothing); val isa NamedTuple ? val : (;))
_theme_legend_settings(theme) = _theme_block(theme, :Legend)
# `theme_black` of Makie 0.24 sets `spinecolor`, which `Colorbar` does not have.
_theme_colorbar_settings(theme) = Base.structdiff(_theme_block(theme, :Colorbar), (; spinecolor = nothing))

function _strip_grafico_theme_keys(settings::NamedTuple)
    out = Pair{Symbol,Any}[]
    for (k, v) in pairs(settings)
        if haskey(_GRAFICO_THEME_DROPS, k) && v isa NamedTuple
            drop = _GRAFICO_THEME_DROPS[k]
            cleaned = (; (sk => sv for (sk, sv) in pairs(v) if !(sk in drop))...)
            isempty(cleaned) || push!(out, k => cleaned)
        else
            push!(out, k => v)
        end
    end
    return (; out...)
end

_legend_elem_sig(e::LegendElement)::Tuple{DataType,Dict{Symbol,Any}} = (typeof(e), Dict{Symbol,Any}(k => _unobserve(v) for (k, v) in getfield(e, :attributes)::Makie.Attributes))

# An entry of a legend that several plots share: its samples, the look of each, so that a look shows once, and
# the plot of each plot that it toggles, by the place of the plot's legend and of the plot in it.
struct MergedEntry
    samples::Vector{LegendElement}
    looks::Set{Tuple{DataType,Dict{Symbol,Any}}}
    refs::Vector{Tuple{Int,Int}}
end

function _strip_grid_blocks(grid::Makie.GridLayoutSpec, target::Symbol, collected::Vector{Makie.BlockSpec}, copies)::Makie.GridLayoutSpec
    cells, removed = GridCell[], false
    for (pos, child) in grid.content
        if child isa Makie.BlockSpec && child.type === target
            push!(collected, child)
            removed = true
        elseif child isa Makie.GridLayoutSpec
            push!(cells, GridCell(pos, _strip_grid_blocks(child, target, collected, copies)))
        else
            push!(cells, GridCell(pos, _copy_layout(child, copies)))
        end
    end
    ## The links of the axes that are left, by their copies.
    xaxislinks, yaxislinks = Vector{Makie.BlockSpec}[], Vector{Makie.BlockSpec}[]
    for (links, found) in ((grid.xaxislinks, xaxislinks), (grid.yaxislinks, yaxislinks)), group in links
        kept = Makie.BlockSpec[]
        for axis in group
            haskey(copies, axis) && push!(kept, copies[axis])
        end
        push!(found, kept)
    end
    isempty(cells) && return S.GridLayout(cells; grid.alignmode, grid.tellheight, grid.tellwidth, grid.halign, grid.valign, xaxislinks, yaxislinks)
    ## The rows and columns that are left keep their sizes and the gaps between them.
    top, bottom, left, right = typemax(Int), typemin(Int), typemax(Int), typemin(Int)
    for (pos, _) in cells
        top, bottom = min(top, first(pos[1])), max(bottom, last(pos[1]))
        left, right = min(left, first(pos[2])), max(right, last(pos[2]))
    end
    rows, cols = (top:bottom) .- grid.offsets[1], (left:right) .- grid.offsets[2]
    ## Without the blocks, the cells start at the first row and column.
    if removed
        dr, dc = first(rows) - 1 + grid.offsets[1], first(cols) - 1 + grid.offsets[2]
        (dr > 0 || dc > 0) && (cells = GridCell[GridCell((pos[1] .- dr, pos[2] .- dc, pos[3]), child) for (pos, child) in cells])
    end
    return S.GridLayout(cells; colsizes=grid.colsizes[cols], rowsizes=grid.rowsizes[rows], colgaps=grid.colgaps[cols[1:end-1]],
        rowgaps=grid.rowgaps[rows[1:end-1]], grid.alignmode, grid.tellheight, grid.tellwidth, grid.halign, grid.valign, xaxislinks, yaxislinks)
end

function _merge_legend_specs(legends::Vector{Makie.BlockSpec}, leg_settings::NamedArguments;
        mode::Symbol=:none, default_orient::Symbol=:none)
    slot_groups, section_order = Any[], Any[]
    section_entries = Dict{Any, Tuple{Vector{Any}, Dict{Any, MergedEntry}}}()
    for block in legends, hook in block.then_funcs
        hook isa _LegendBindHook || continue
        push!(slot_groups, hook.plot_slots)
        gidx = length(slot_groups)
        ## The sections of a plot's legend, or of a grid's legend that was merged already.
        for sec in hook.sections::Union{Vector{LegendSection{Int}},Vector{LegendSection{Tuple{Int,Int}}}}
            order, entries = get!(section_entries, sec.title) do
                push!(section_order, sec.title)
                (Any[], Dict{Any, MergedEntry}())
            end
            for (i, txt) in enumerate(sec.texts)
                samples = sec.samples[i]
                refs = Tuple{Int,Int}[(gidx, pidx) for pidx in sec.indices[i]]
                if !haskey(entries, txt)
                    push!(order, txt)
                    entries[txt] = MergedEntry(copy(samples), Set{Tuple{DataType,Dict{Symbol,Any}}}(_legend_elem_sig(e) for e in samples), refs)
                else
                    existing = entries[txt]
                    for e in samples
                        sig = _legend_elem_sig(e)
                        sig in existing.looks || (push!(existing.looks, sig); push!(existing.samples, e))
                    end
                    append!(existing.refs, refs)
                end
            end
        end
    end
    isempty(section_order) && return nothing
    merged_sections = map(section_order) do t
        order, entries = section_entries[t]
        LegendSection(Vector{LegendElement}[entries[txt].samples for txt in order], copy(order), t,
            Vector{Tuple{Int,Int}}[entries[txt].refs for txt in order])
    end
    leg_spec = _legend_block_spec(merged_sections, leg_settings; mode, default_orient)
    leg_spec.then(_LegendBindHook(leg_spec, merged_sections, slot_groups))
    return leg_spec
end

# The grid of several plots with one legend for all of them if `shared`, which the settings `leg` style and place.
# A legend in a cell, or inside the first plot, is part of the grid. A legend on a side of the grid is given apart, so
# that it can stand beside the grid: the sizes of the columns and rows of a grid are those of its plots.
function _apply_grid_guides(grid::Makie.GridLayoutSpec, theme::Union{Nothing,PlotTheme}, leg::NamedArguments, shared::Bool)
    cb = _theme_colorbar_settings(theme)
    get(cb, :show, true) === false && (grid = _strip_grid_blocks(grid, :Colorbar, Makie.BlockSpec[], IdDict{Any,Any}()))
    get(leg, :show, true) === false && return _strip_grid_blocks(grid, :Legend, Makie.BlockSpec[], IdDict{Any,Any}()), nothing
    haskey(leg, :merge) && throw(ArgumentError(
        "`merge` joins the roles of one plot in its legend. For one legend of several plots, use `Layout(sharelegend = true)`."))
    shared || return grid, nothing

    collected = Makie.BlockSpec[]
    stripped = _strip_grid_blocks(grid, :Legend, collected, IdDict{Any,Any}())
    isempty(collected) && return stripped, nothing
    cells = copy(stripped.content)
    max_r, max_c = 1, 1
    for (pos, _) in cells
        max_r, max_c = max(max_r, last(pos[1])), max(max_c, last(pos[2]))
    end
    inner = Makie.GridLayoutBase.Inner()
    pos = get(leg, :position, :right)
    if pos isa Tuple{Any,Any}
        rr, cc = _grid_range(pos[1], max_r)::UnitRange{Int}, _grid_range(pos[2], max_c)::UnitRange{Int}
        overlaps_block = false
        for (p, _) in cells
            overlaps_block |= p[3] isa Makie.GridLayoutBase.Inner && _ranges_overlap(p[1], rr) && _ranges_overlap(p[2], cc)
        end
        in_grid = first(rr) >= 1 && last(rr) <= max_r && first(cc) >= 1 && last(cc) <= max_c
        mode = overlaps_block ? :inside : in_grid ? :empty_cell : :outside
        default_orient = if mode === :inside
            :vertical
        elseif mode === :empty_cell
            length(cc) > length(rr) ? :horizontal : :vertical
        else
            (last(rr) > max_r || first(rr) < 1) ? :horizontal : :vertical
        end
        leg_spec = _merge_legend_specs(collected, leg; mode, default_orient)
        leg_spec === nothing && return stripped, nothing
        push!(cells, (rr, cc, inner) => leg_spec)
    else
        leg_spec = _merge_legend_specs(collected, leg)
        (leg_spec === nothing || pos !== :inside) && return stripped, leg_spec
        push!(cells, (1:1, 1:1, inner) => leg_spec)
    end
    return S.GridLayout(cells;
        stripped.alignmode, stripped.tellheight, stripped.tellwidth, stripped.halign, stripped.valign,
        stripped.xaxislinks, stripped.yaxislinks), nothing
end

# The settings of the legend: those of `Theme(Legend = ...)`, and its place from `Layout(legendposition = ...)`.
function legend_settings(theme, layout::NamedArguments)::NamedArguments
    found = NamedArguments(pairs(_theme_legend_settings(theme)))
    haskey(layout, :legendposition) && (found[:position] = _unobserve(layout[:legendposition]))
    return found
end

# `grid` with `legend` on its side `position`, such as `:bottom`.
function beside_grid(grid::Makie.GridLayoutSpec, legend::Makie.BlockSpec, position)
    cells = position === :left ? [(1, 1) => legend, (1, 2) => grid] : position === :top ? [(1, 1) => legend, (2, 1) => grid] :
        position === :bottom ? [(1, 1) => grid, (2, 1) => legend] : [(1, 1) => grid, (1, 2) => legend]
    ## Makie links axes only as the outermost grid says.
    return S.GridLayout(cells; grid.xaxislinks, grid.yaxislinks)
end

# A step of `Axes` that runs after the analyses of a layer and moves its points: `functions` take
# the x and y of a point and give where it is drawn, in order.
struct MovedPoints
    functions::Vector{Any}
end

function (step::MovedPoints)(p::ProcessedLayer)
    length(p.positional) >= 2 || error("Axes moves points by their x and y; this layer has one position")
    x, y = copy(p.positional[1]), copy(p.positional[2])
    for group in eachindex(x)
        moved = map(x[group], y[group]) do a, b
            foldl((point, f) -> f(point...), step.functions; init=(a, b))
        end
        x[group], y[group] = first.(moved), last.(moved)
    end
    return ProcessedLayer(p; positional=[x, y, p.positional[3:end]...])
end

# The layers with `change` applied to their steps, such as `steps -> Any[steps; step]` after analyses.
retransformed(::Union{Nothing,Bool}, _) = nothing
retransformed(layer::Layer, change) = Layer(; steps=change(layer.steps), layer.data, layer.positional, layer.named)
retransformed(layers::Layers, change) = Layers([retransformed(layer, change) for layer in layers.layers])
retransformed(lines::Vector{PlotLine}, change) =
    [PlotLine(retransformed(drawable(line.layers), change), line.shared, line.drawn, line.name) for line in lines]

const _FACET_LAYOUT_KEYS = (:linkxaxes, :linkyaxes, :sharexlabel, :shareylabel, :sharexticks, :shareyticks, :size)

function _layout_facet_scales_and_options(lay::Union{Nothing,Layout})
    lay === nothing && return Pair{Symbol,Any}[], (;)
    s = lay.settings
    facet_scales = Pair{Symbol,Any}[]
    wrap_dict = Dict{Symbol,Any}()
    if haskey(s, :wrap) && s[:wrap] isa NamedTuple
        for (k, v) in pairs(s[:wrap])
            wrap_dict[k] = v
        end
    end
    for k in (:cols, :rows, :by_col)
        haskey(s, k) && (wrap_dict[k] = s[k])
    end
    if !isempty(wrap_dict)
        wcols = pop!(wrap_dict, :cols, Makie.automatic)
        wrows = pop!(wrap_dict, :rows, Makie.automatic)
        wbycol = pop!(wrap_dict, :by_col, false)
        if wcols !== Makie.automatic || wrows !== Makie.automatic || wbycol
            wrap_dict[:palette] = wrapped(; cols = wcols, rows = wrows, by_col = wbycol)
        end
        push!(facet_scales, :wrap => wrap_dict)
    end
    for k in (:col, :row)
        haskey(s, k) && s[k] isa NamedTuple && push!(facet_scales, Pair{Symbol,Any}(k, s[k]))
    end
    facet_opts = (; (k => s[k] for k in _FACET_LAYOUT_KEYS if haskey(s, k))...)
    return facet_scales, facet_opts
end

_axis_limit_val(v::TimeType) = datetime2float(v)
_axis_limit_val(v) = v
_axis_limit(lim::Tuple) = map(_axis_limit_val, lim)
_axis_limit(lim) = lim

const _HEADER_NAMED_CHANNELS = Dict{Symbol, Symbol}(
    :x => :x, :y => :y, :z => :z,
    :color => :color, :marker => :marker, :linestyle => :linestyle,
    :size => :markersize, :markersize => :markersize, :linewidth => :linewidth,
)

function _mapping_label(value)
    value isa AbstractVector && return nothing
    value isa Binned && return _mapping_label(value.selector)
    if value isa Pair
        r = last(value)
        r isa Union{AbstractString, Makie.RichText} && return r
        r isa Symbol && return string(r)
        if r isa Pair
            rr = last(r)
            rr isa Union{AbstractString, Makie.RichText} && return rr
            rr isa Symbol && return string(rr)
        end
        return _mapping_label(first(value))
    end
    value isa Path && return string(last(value.names))
    value isa Symbol && return string(value)
    value isa AbstractString && return value
    return nothing
end

function _header_labels(header)
    labels = Dict{Symbol, Any}()
    header isa Layer || return labels
    for (ch, val) in zip((:x, :y, :z), header.positional)
        lbl = _mapping_label(val)
        lbl === nothing || (labels[ch] = lbl)
    end
    for (role, val) in pairs(header.named)
        haskey(_HEADER_NAMED_CHANNELS, role) || continue
        lbl = _mapping_label(val)
        lbl === nothing || (labels[_HEADER_NAMED_CHANNELS[role]] = lbl)
    end
    return labels
end

# A theme from elsewhere, such as Makie's own, can also change what the plot shows, such as the bins
# of `Hist`. Grafico-only keys inside `Legend` and `Colorbar` are stripped before building the Makie Theme.
function makie_theme(theme::PlotTheme)::Makie.Theme
    base = theme.base === nothing ? Makie.current_default_theme() :
        theme.base === :default ? Makie.Theme() : getproperty(Makie, Symbol(:theme_, theme.base))()
    cleaned = _strip_grafico_theme_keys(theme.settings)
    merged = merge(Makie.Theme(; pairs(cleaned)...), base)
    ## The SpecApi of Makie fails if a theme has a setting that `Colorbar` lacks.
    haskey(merged, :Colorbar) && delete!(merged[:Colorbar], :spinecolor)
    return merged
end

_tget(attrs, key, default) = haskey(attrs, key) ? attrs[key][] : default

function _apply_fonts_to_plot!(p::Makie.AbstractPlot, fonts)
    if haskey(p.attributes, :fonts)
        try
            p.fonts[] = fonts
        catch
        end
    end
    for c in p.plots
        _apply_fonts_to_plot!(c, fonts)
    end
    return nothing
end

function _apply_fonts_to_scene!(sc::Makie.Scene, fonts)
    for p in sc.plots
        _apply_fonts_to_plot!(p, fonts)
    end
    for ch in sc.children
        _apply_fonts_to_scene!(ch, fonts)
    end
    return nothing
end

function _apply_figure_theme!(
    fig::Makie.Figure,
    plot_theme::Union{Nothing,PlotTheme};
    legend_overrides::NamedTuple=(;),
)
    d = Makie.current_default_theme()
    t = plot_theme === nothing ? d : makie_theme(plot_theme)
    bg = Makie.to_color(haskey(t, :backgroundcolor) ? t[:backgroundcolor][] : d[:backgroundcolor][])
    tc = haskey(t, :textcolor) ? t[:textcolor][] : d[:textcolor][]
    fs = Float32(haskey(t, :fontsize) ? t[:fontsize][] : d[:fontsize][])
    new_fonts = haskey(t, :fonts) ? merge(copy(t[:fonts]), copy(d[:fonts])) : d[:fonts]
    ax_t = haskey(t, :Axis) ? t[:Axis] : Makie.Attributes()
    leg_t = haskey(t, :Legend) ? t[:Legend] : Makie.Attributes()
    cb_t = haskey(t, :Colorbar) ? t[:Colorbar] : Makie.Attributes()

    fig.scene.backgroundcolor[] = bg
    fig.scene.theme[:fonts] = new_fonts
    fig.attributes[:_grafico_themed] = (plot_theme !== nothing)

    ax_bg = haskey(ax_t, :backgroundcolor) ? ax_t[:backgroundcolor][] :
        (plot_theme !== nothing && haskey(plot_theme.settings, :backgroundcolor) ? bg : :white)

    for blk in fig.content
        ## The settings of the axis itself come before the theme.
        given = get(AXIS_ATTRIBUTES, blk, ())
        set_unless_given!(key, value) = key in given || setproperty!(blk, key, value)
        if blk isa Makie.Axis
            is_inset = blk.tellwidth[] === false && blk.tellheight[] === false
            set_unless_given!(:backgroundcolor, is_inset ? bg : ax_bg)
            for k in (:titlecolor, :xlabelcolor, :ylabelcolor, :xticklabelcolor, :yticklabelcolor)
                set_unless_given!(k, _tget(ax_t, k, tc))
            end
            for k in (:titlesize, :xlabelsize, :ylabelsize, :xticklabelsize, :yticklabelsize)
                set_unless_given!(k, Float32(_tget(ax_t, k, fs)))
            end
            for k in (:xgridcolor, :ygridcolor)
                set_unless_given!(k, _tget(ax_t, k, Makie.RGBAf(0, 0, 0, 0.12)))
            end
            for k in (:xgridvisible, :ygridvisible, :leftspinevisible, :rightspinevisible,
                      :topspinevisible, :bottomspinevisible, :xticksvisible, :yticksvisible)
                set_unless_given!(k, _tget(ax_t, k, true))
            end
            for k in (:xminorgridvisible, :yminorgridvisible, :xminorticksvisible, :yminorticksvisible)
                set_unless_given!(k, _tget(ax_t, k, false))
            end
            for k in (:leftspinecolor, :rightspinecolor, :topspinecolor, :bottomspinecolor,
                      :xtickcolor, :ytickcolor)
                set_unless_given!(k, _tget(ax_t, k, tc))
            end
            set_unless_given!(:spinewidth, Float32(_tget(ax_t, :spinewidth, 1.0f0)))
        elseif blk isa Makie.Axis3
            for k in (:titlecolor, :xlabelcolor, :ylabelcolor, :zlabelcolor,
                      :xticklabelcolor, :yticklabelcolor, :zticklabelcolor)
                hasproperty(blk, k) && set_unless_given!(k, tc)
            end
            for k in (:titlesize, :xlabelsize, :ylabelsize, :zlabelsize,
                      :xticklabelsize, :yticklabelsize, :zticklabelsize)
                hasproperty(blk, k) && set_unless_given!(k, fs)
            end
        elseif blk isa Makie.Legend
            is_inside = blk.tellwidth[] === false && blk.tellheight[] === false
            blk.backgroundcolor = haskey(legend_overrides, :backgroundcolor) ? legend_overrides[:backgroundcolor] :
                (haskey(leg_t, :backgroundcolor) ? leg_t[:backgroundcolor][] : (is_inside ? (bg, 0.92f0) : bg))
            blk.framevisible = haskey(legend_overrides, :framevisible) ? legend_overrides[:framevisible] :
                _tget(leg_t, :framevisible, true)
            blk.framecolor = haskey(legend_overrides, :framecolor) ? legend_overrides[:framecolor] :
                _tget(leg_t, :framecolor, tc)
            blk.labelcolor = haskey(legend_overrides, :labelcolor) ? legend_overrides[:labelcolor] :
                _tget(leg_t, :labelcolor, tc)
            blk.titlecolor = haskey(legend_overrides, :titlecolor) ? legend_overrides[:titlecolor] :
                _tget(leg_t, :titlecolor, tc)
            blk.labelsize = Float32(haskey(legend_overrides, :labelsize) ? legend_overrides[:labelsize] :
                _tget(leg_t, :labelsize, fs))
            blk.titlesize = Float32(haskey(legend_overrides, :titlesize) ? legend_overrides[:titlesize] :
                _tget(leg_t, :titlesize, fs))
            blk.patchcolor = haskey(legend_overrides, :patchcolor) ? legend_overrides[:patchcolor] :
                _tget(leg_t, :patchcolor, :transparent)
            blk.padding = haskey(legend_overrides, :padding) ? legend_overrides[:padding] :
                _tget(leg_t, :padding, (6.0f0, 6.0f0, 6.0f0, 6.0f0))
        elseif blk isa Makie.Colorbar
            for k in (:labelcolor, :ticklabelcolor, :tickcolor,
                      :topspinecolor, :bottomspinecolor, :leftspinecolor, :rightspinecolor)
                hasproperty(blk, k) && setproperty!(blk, k, _tget(cb_t, k, tc))
            end
            for k in (:labelsize, :ticklabelsize)
                hasproperty(blk, k) && setproperty!(blk, k, Float32(_tget(cb_t, k, fs)))
            end
            blk.ticksvisible = _tget(cb_t, :ticksvisible, true)
            blk.spinewidth = Float32(_tget(cb_t, :spinewidth, 1.0f0))
        end
    end
    _apply_fonts_to_scene!(fig.scene, new_fonts)
    return fig
end

# A line of a plot as a layer of the header: its arguments by place replace the header's, its named
# roles add to the header's or replace them, and a role set to `nothing` is removed. A line that maps
# `y` or `y2` takes no y from the header, whichever axis it is on, and the same holds for x. An argument
# that the line fixes in `visual` replaces the header's. A line with its own data, such as a fit's result,
# keeps its own mapping, and so does a line whose `visual` fixes every argument, such as
# `visual(Lines, [0, 1], [0, 1])`.
inherit(::Layer, ::Union{Nothing,Bool}) = nothing
function inherit(header::Layer, line::Layer)
    line.data === nothing || return line
    fixes_all(line) && return line
    line = scaled_from_header(header, line)
    own = isempty(line.positional)
    dropped_pos = Set{Symbol}()
    set_named = NamedArguments()
    for (k, v) in pairs(line.named)
        v === nothing && k in (:x, :y, :z) && push!(dropped_pos, k)
        v === nothing || store!(set_named, k, v)
    end
    positional, base_named = own ? _promote_dropped_positions(header.positional, header.named, dropped_pos) : (line.positional, header.named)
    given = Dict{Symbol,Bool}()
    for (place, letter) in enumerate((:x, :y))
        given[letter] = length(line.positional) >= place || any(key -> _gives(key, letter), keys(set_named))
    end
    ## A place that a numbered argument of the line replaces stays empty.
    if own && any(key -> numbered(key) !== nothing, keys(line.named))
        positional = Any[get(given, place == 1 ? :x : place == 2 ? :y : :z, false) ? nothing : value for (place, value) in enumerate(positional)]
    end
    fixed = Set{Symbol}()
    for step in line.steps
        step isa Visual && union!(fixed, keys(step.fixed))
    end
    kept(key) = !(key in fixed) && !any(letter -> given[letter] && _gives(key, letter), (:x, :y))
    ## The line's own values replace those of the header, and a value `nothing` removes the role.
    merged = NamedArguments()
    for (k, v) in pairs(base_named)
        kept(k) && store!(merged, k, v)
    end
    for (k, v) in pairs(line.named)
        store!(merged, k, v)
    end
    named = NamedArguments()
    for (k, v) in merged
        v === nothing || store!(named, k, v)
    end
    return Layer(Any[header.steps; line.steps], header.data, positional, named, own && !isempty(positional))
end

# Whether the visuals of `layer` fix all the arguments of a form of its plot type, so that it draws a
# shape of its own.
function fixes_all(layer::Layer)::Bool
    isempty(layer.positional) && isempty(layer.named) || return false
    return _fixes_all(only_step(layer), layer)
end
function _fixes_all(_, layer::Layer)
    plottype = drawn_plottype(layer)
    plottype === nothing && return false
    visuals = Visual[step for step in layer.steps if step isa Visual]
    places = sum(v -> length(v.arguments), visuals; init = 0)
    names = Set{Symbol}(k for v in visuals for k in keys(v.fixed))
    places + length(names) > 0 || return false
    forms = signatures(plottype)::Forms
    forms === nothing && return true
    return any(form -> length(form) == places + length(names) && issubset(names, form[places+1:end]), forms)
end
inherit(header::Layer, line::Layers) = Layers([inherit(header, layer) for layer in line.layers])
inherit(header::Layer, line::Apply) = inherit(header, Layer(; steps = Any[line]))
inherit(::Layer, line::Result) = drawable(line)

# The step of a layer that has exactly one, such as the visual of `visual(Lines; ...)`, or `nothing`.
only_step(layer::Layer) = length(layer.steps) == 1 ? only(layer.steps) : nothing

# Default evaluation hook for an `Analysis`. Downstream packages may specialize this on item
# selections to evaluate analyses as cached workspace computations.
evaluate_analysis(analysis, columns, _) = analysis(columns)

# A layer whose first step is an `apply`: its result over the layer's rows, drawn by the steps after
# it. `items` are the items whose ids the rows' table holds. The result takes the rows inside the
# limits of the x and y scales, and their settings, which `axes` gives by the name of the axis, such as
# the function `log10` of a logarithmic axis. A layer with several values of y on one axis draws them
# as one y. An `apply` computes once for all axes of a layer, unless one of them has several values of y.
# Other layers stay as they are.
resolve(::Union{Nothing,Bool}, _, _, _=nothing) = nothing
function resolve(layer::Layer, items, axes, points=nothing)::Union{Layer,Layers,Result}
    given, layer = layer, with_scaled(layer, axes)
    ## Code that computes the points again would not have the columns of `scaled`.
    layer === given || (points = nothing)
    layer, items, points = formulas_first(layer, items, axes, points)
    shown = lined_up(layer, axes)
    analyses = filter(step -> step isa Apply, layer.steps)
    parts = told_apart(per_axis(isempty(analyses) ? shown : layer))
    if length(parts) > 1 && !isempty(analyses)
        if any(is_list, y_value(part) for (_, part) in parts)
            ## `scaled(:y2)` computes on that axis only.
            read = filter(is_axis_name, scaled_roles(first(analyses)))
            all(name -> any(part -> name in first(part), parts), read) || not_mapped(first(read))
            filter!(part -> issubset(read, first(part)), parts)
        else
            names, part = first(parts)
            others = [role => value for (role, value) in pairs(layer.named) if numbered(role) !== nothing && !(first(numbered(role)) in names)]
            return _resolve(names, part, items, axes, points, others)
        end
    end
    resolved = [_resolve(names, part, items, axes, points) for (names, part) in parts]
    return length(resolved) == 1 ? only(resolved) : foldl(+, resolved)
end
# The part of a layer on the axes `names`, after its first `apply`. The result also has `others`, what the layer
# maps to its other axes, such as `:y2 => :rain`.
function _resolve(names, layer::Layer, items, axes, points, others=Pair{Symbol,Any}[])::Union{Layer,Layers,Result}
    named = collect(layer.named)
    found = layer.steps
    computes(step) = step isa Apply
    if !any(computes, found)
        is_list(y_value(layer)) && layer.data isa Columns || return on_axes(names, drawable(layer))
        table, y, named = one_y(layer.data.columns, y_value(layer), named)
        stacked = Layer(layer.steps, Columns(table), layer.positional, NamedArguments(named), layer.inherited)
        return on_axes(names, drawable(with_y(stacked, y)))
    end
    layer = drawable(layer)
    ## The layers of a shape with units have nothing to compute.
    layer isa Layers && return on_axes(names, layer)
    computes(first(found)) ||
        error("Write `apply` before `visual`, as in `apply(:x => mean) * visual(VLines)`.")
    layer.data isa Columns || error("An `apply` needs a table: `data(table) * mapping(:x, :y)`.")
    named = Pair{Symbol,Any}[collect(layer.named); others]
    step = on_axes(names, first(found))
    settings = (; x=computing_settings(names[1], axes), y=computing_settings(names[2], axes), z=axes(:z),
        (role => computing_settings(role, axes) for role in scaled_roles(step) if !(role in (:x, :y, :z)))...)
    analysis = Analysis(step, layer.positional, named, settings, points, layer.data.form)
    result = points === nothing ? analysis(table_of(layer.data.columns)) :
        evaluate_analysis(analysis, layer.data.columns, items)
    result = on_axes(names, result)
    after = found[2:end]
    isempty(after) && return result
    ## A later apply, as in `apply(:answer => length => :count) * apply(:count => share)`, computes on
    ## the result of the earlier one.
    rest = result * Layer(; steps=after)
    return computes(first(after)) ? resolve(rest, items, axes) : lined_up(rest, axes)
end

on_axes(names, layers::Layers) = Layers([on_axes(names, layer) for layer in layers.layers])

# The result with its positions on the axes `names`: on `(:x, :y2)`, its y is the named role `y2`.
function on_axes(names::Tuple{Symbol,Symbol}, result::Result)::Result
    names == (:x, :y) && return result
    positional = getfield(result, :positional)
    moved = Pair{Symbol,Any}[Pair{Symbol,Any}(name, value) for (name, value) in zip(names, positional)]
    return axis_number(names[1]) == 1 ?
        Result(getfield(result, :table), positional[1:min(end, 1)], [moved[2:end]; getfield(result, :named)], getfield(result, :keys)) :
        Result(getfield(result, :table), Any[], [moved; getfield(result, :named)], getfield(result, :keys))
end

# The x and the y of a layer before its arguments are placed, and the layer with another y.
x_value(layer::Layer) = get(() -> isempty(layer.positional) ? nothing : first(layer.positional), layer.named, :x)
y_value(layer::Layer) = get(() -> length(layer.positional) >= 2 ? layer.positional[2] : nothing, layer.named, :y)
function with_y(layer::Layer, value)::Layer
    haskey(layer.named, :y) && return Accessors.@set layer.named = setindex!(copy(layer.named), value, :y)
    return Accessors.@set layer.positional = Any[layer.positional[1], value, layer.positional[3:end]...]
end
is_list(value) = value isa AbstractVector
is_ydims(value) = column(value) isa DimsSelector && column(value).dims == (1,)

# The parts of a layer, one for each axis, with each role that `ydims()` maps, such as `color`, given the
# title of the y that a point shows. The titles of all parts are in the order of the mapping, so that the
# color of a column is the same on each axis.
function told_apart(parts)
    first_part = last(first(parts))
    ys = [y_value(part) for (_, part) in parts]
    x = x_value(first_part)
    (length(parts) > 1 || any(is_list, ys)) && any(is_ydims, values(first_part.named)) || return parts
    legend_title(value) = value isa Pair && last(value) isa Union{AbstractString,Makie.RichText} ? last(value) : ""
    if !(first_part.data isa Columns)
        ## Values without a table have no titles: each axis goes by its name.
        length(parts) > 1 || return parts
        return [names => (Accessors.@set part.named = NamedArguments(k => is_ydims(value) ? Bin(string(names[2])) => legend_title(value) : value for (k, value) in pairs(part.named))) for (names, part) in parts]
    end
    x isa AbstractArray && return parts
    order = unique(title(value) for y in ys if y !== nothing for value in (is_list(y) ? y : [y]))
    return map(parts) do (names, part)
        y = y_value(part)
        y === nothing && return names => part
        named = NamedArguments(k => is_ydims(value) ? binned(:ydims; by=order) => legend_title(value) : value for (k, value) in pairs(part.named))
        part = Accessors.@set part.named = named
        names => with_y(part, is_list(y) ? y : [y])
    end
end

# The layer after the formulas of a mapping with several x or y, such as `[:air, :air - :feels]` or
# `y = :air, y2 = :rain / 10`, have computed their columns, which the axes then take like those of the table.
function formulas_first(layer::Layer, items, axes, points)
    found = layer.steps
    !isempty(found) && first(found) isa Apply && first(found).rows && layer.data isa Columns || return layer, items, points
    ## The values on all axes with the letter `:x` or `:y`.
    function given(letter)
        names = [letter; filter(key -> key isa Symbol && is_axis_name(key) && axis_letter(key) === letter && axis_number(key) > 1, collect(keys(layer.named)))]
        return [value for name in names for value in (is_list(axis_value(layer, name)) ? axis_value(layer, name) : [axis_value(layer, name)]) if value !== nothing]
    end
    known = Tables.columnnames(layer.data.columns)
    computed(values) = length(values) > 1 && any(value -> column(value) isa Symbol && !(column(value) in known), values)
    xs, ys = given(:x), given(:y)
    computed(xs) || computed(ys) || return layer, items, points
    roles = Pair{Symbol,Any}[Pair{Symbol,Any}(role, value) for (role, value) in pairs(layer.named) if !(role in (:x, :y)) && numbered(role) === nothing]
    others = computed(ys) ? xs : ys
    analysis = Analysis(first(found), Any[value for value in others[1:min(end, 1)]], roles, (x=axes(:x), y=axes(:y), z=axes(:z)), points, layer.data.form)
    result = points === nothing ? analysis(table_of(layer.data.columns)) : evaluate_analysis(analysis, layer.data.columns, items)
    return Layer(found[2:end], Columns(getfield(result, :table)), layer.positional, layer.named, layer.inherited), nothing, nothing
end

# An `apply` over a layer's rows, with what it needs to compute again: the values the layer maps,
# the settings of its axes, and the code of its points.
struct Analysis{S<:Apply,P<:Union{Points,Nothing}}
    step::S
    positional::Vector{Any}
    named::Vector{Pair{Symbol,Any}}
    axes::Any
    points::P
    form::Any
end

setting(analysis::Analysis, r, key, default) = get(get(analysis.axes, r, (;)), key, default)

# The points of `columns` that the analysis takes, with their mapping: several values of y as one y.
# Axis limits never filter data before analyses.
function taken(analysis::Analysis, columns)
    positional, named = analysis.positional, analysis.named
    length(positional) >= 2 && is_list(positional[2]) || return table_of(columns), positional, named
    table, y, named = one_y(columns, positional[2], named)
    return table, Any[positional[1], y, positional[3:end]...], named
end

# The result of the analysis over the points of `columns`.
(analysis::Analysis)(columns) = analysis(table_of(columns))
function (analysis::Analysis)(columns::Table)::Result
    table, positional, named = taken(analysis, columns)
    return Result(analysis.step, table, positional, named; axes=analysis.axes, form=analysis.form)
end

# The title of a value of `mapping`: the title after `=>`, as in `:I => "V > 0"` and
# `:I => abs => "V < 0"`, or the column's name.
title(value::Binned) = title(value.selector)
title(value) = !(value isa Pair) ? string(column(value)) : last(value) isa AbstractString ? last(value) :
    last(value) isa Pair && last(last(value)) isa AbstractString ? last(last(value)) : string(column(value))

# The points of a layer with the list `ys` of values of y, such as `[:air, :feels]`, as points of one y: a
# row for each point and each value, with the value in the column `y`, or `ydims.y` if the table has a column
# `y`, and its title in the column `ydims`, which the roles that `ydims()` maps take. If no role takes it, each value of the list is a group
# of its own. Returns the table, its y and its roles.
function one_y(table, ys::AbstractVector, named::Vector)
    columns = table_of(table)
    count = length(first(values(columns)))
    y = haskey(columns, :y) ? Symbol("ydims.y") : :y
    stacked = Table(name => reduce(vcat, [values for _ in ys]) for (name, values) in columns)
    stacked[y] = reduce(vcat, [row_values(v, columns) for v in ys])
    stacked[:ydims] = reduce(vcat, [fill(title(v), count) for v in ys])
    if !any(((_, value),) -> column(value) === :ydims, named)
        index = findfirst(((role, _),) -> role === :group, named)
        groups = index === nothing ? stacked[:ydims] : collect(zip(category.(Ref(last(named[index])), stacked[column(last(named[index]))]), stacked[:ydims]))
        stacked[:ydims_group] = groups
        named = [filter(((role, _),) -> role !== :group, named); :group => :ydims_group]
    end
    return stacked, y => (length(ys) == 1 ? title(only(ys)) : ""), named
end
resolve(layers::Layers, items, axes, points=nothing) = foldl(+, (resolve(layer, items, axes, points) for layer in layers.layers))

# A line that reads the columns of a result: `table` holds the columns the line's mapping reads, one
# row for each row of the result, and the line takes the roles of the result's columns, such as
# `color`, so that it shares their legend entries. A line without arguments by place takes those of
# the result, which its own arguments replace, as with the header of a plot.
function over_result(result::Result, table, layer)
    places = getfield(result, :positional)
    with_places(l) = isempty(l.positional) && !fixes_all(l) ? Layer(l.steps, l.data, places, l.named, !isempty(places)) : l
    layer = layer isa Layers ? Layers(map(with_places, layer.layers)) : with_places(layer)
    ## A line with its own positions takes none of those that the result has on other axes, such as `y2`.
    roles(l) = filter(((role, _),) -> isempty(l.positional) || l.inherited || numbered(role) === nothing, getfield(result, :named))
    over(l) = data(merge(getfield(result, :table), table_of(table))) * mapping(; roles(l)...) * l
    return layer isa Layers ? Layers(map(over, layer.layers)) : over(layer)
end

# A result without a visual draws its rows as points.
drawable(result::Result) = result * visual(Scatter)
function drawable(layer::Layer)::Union{Layer,Layers}
    drawn = [on_axes(names, _drawable(part, fixed_shape(part))) for (names, part) in per_axis(layer)]
    return length(drawn) == 1 ? only(drawn) : Layers(reduce(vcat, map(_layers, drawn)))
end
drawable(layers::Layers) = Layers(reduce(vcat, (_layers(drawable(layer)) for layer in layers.layers); init = Layer[]))
# A layer that fixes all its arguments draws its shape, which `PlacedMark` places when a coordinate
# is in pixels, relative to the panel or scaled.
_drawable(layer::Layer, ::Nothing) = place_arguments(layer)
_drawable(layer::Layer, shape) = any(_placed, primitives(shape)) ? mark_layers(shape) : place_arguments(layer)
_layers(layer::Layer) = Layer[layer]
_layers(layers::Layers) = layers.layers
drawable(layers) = layers

Base.:+(a::Result, b::Union{Result,AbstractAlgebraic}) = drawable(a) + drawable(b)
Base.:+(a::AbstractAlgebraic, b::Result) = a + drawable(b)

spec(result::Result, args...; options...) = spec(drawable(result), args...; options...)
