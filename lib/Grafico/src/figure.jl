using Makie: Makie, Axis, Axis3, Figure, Legend, Lines, Scatter
import Makie.SpecApi as S
using Tables: Tables

# The package draws the legend itself, so that roles share a section when one determines the others
# (plans/graphics-grammar.md). `texts` are the texts of the entries in the section of a role.
# `groups` are the values of every group's roles, as `key => value`, also of the roles that its
# layer cannot show.
"""
    figure(plot, [input]; figure_kw=(;), options...) -> Makie.Figure

Display a Grafico plot and keep its Observable inputs connected. A plot that `@plot` writes without
`data(...)` takes `input` as the items its paths read. `figure_kw` forwards settings such as `size`
to Makie's Figure constructor; the other options customize plot compilation.

The returned Makie figure is also a motion target: `to(fig => next_plot)` describes
an animation of its contents. Use an Observable child inside a composition to
replace or animate that child independently.
"""
function figure(
    specification::Union{Layer, Layers, ProcessedLayer, ProcessedLayers},
    args...;
    legend=(;),
    texts::Vector{Pair{Symbol,Function}}=Pair{Symbol,Function}[],
    groups::Vector{Dict{Symbol,Any}}=Dict{Symbol,Any}[],
    options...,
)
    _reactive_figure(specification, args...; legend, texts, groups, options...)
end

function _inset_box_plotspecs(insets::AbstractVector{InsetSpec})::Vector{Makie.PlotSpec}
    specs = Makie.PlotSpec[]
    for ins in insets
        ins.visible || continue
        (ins.show_box && ins.xlimits !== nothing && ins.ylimits !== nothing) || continue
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
    for ins in insets
        ins.visible || continue
        b = ins.bbox
        w = clamp(b[2] - b[1], 0.08, 0.94)
        h = clamp(b[4] - b[3], 0.08, 0.94)
        hx = w < 0.999 ? clamp(b[1] / (1.0 - w), 0.0, 1.0) : 0.5
        hy = h < 0.999 ? clamp(b[3] / (1.0 - h), 0.0, 1.0) : 0.5
        extra = Pair{Symbol,Any}[]
        if ins.xlimits !== nothing && ins.ylimits !== nothing
            push!(extra, :limits => (ins.xlimits, ins.ylimits))
        elseif ins.xlimits !== nothing
            push!(extra, :limits => (ins.xlimits, nothing))
        elseif ins.ylimits !== nothing
            push!(extra, :limits => (nothing, ins.ylimits))
        end
        for k in (:title, :xlabel, :ylabel)
            haskey(ins.kwargs, k) && push!(extra, k => ins.kwargs[k])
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
        push!(cells, pos => inset_ax)
    end
    return cells
end

_grid_range(i::Int, ::Int) = i:i
_grid_range(r::AbstractUnitRange{Int}, ::Int) = first(r):last(r)
_grid_range(::Colon, n::Int) = 1:n

_grid_pos(i::Int, ::Int) = i
_grid_pos(r::AbstractUnitRange{Int}, ::Int) = first(r) == last(r) ? first(r) : (first(r):last(r))
_grid_pos(::Colon, n::Int) = n == 1 ? 1 : (1:n)

_ranges_overlap(a::AbstractUnitRange, b::AbstractUnitRange) = max(first(a), first(b)) <= min(last(a), last(b))

function _legend_block_spec(sections, legend::NamedTuple;
        mode::Union{Nothing,Symbol}=nothing, default_orient::Union{Nothing,Symbol}=nothing)
    position = get(legend, :position, :right)
    resolved_mode = mode !== nothing ? mode : (position === :inside ? :inside : :outside)
    shown = get(legend, :titlevisible, true)
    titles = [shown && !isempty(something(s.title, "")) ? s.title : nothing for s in sections]
    if resolved_mode === :inside
        kwargs = (k => v for (k, v) in pairs(legend)
            if k ∉ (:show, :position, :merge, :orientation, :halign, :valign, :backgroundcolor, :tellwidth, :tellheight))
        return S.Legend([s.samples for s in sections], [s.texts for s in sections], titles;
            orientation=get(legend, :orientation, something(default_orient, :vertical)),
            tellwidth=get(legend, :tellwidth, false),
            tellheight=get(legend, :tellheight, false),
            halign=get(legend, :halign, 0.95),
            valign=get(legend, :valign, 0.95),
            backgroundcolor=get(legend, :backgroundcolor, (:white, 0.92)),
            kwargs...)
    elseif resolved_mode === :empty_cell
        kwargs = (k => v for (k, v) in pairs(legend)
            if k ∉ (:show, :position, :merge, :orientation, :halign, :valign, :tellwidth, :tellheight))
        return S.Legend([s.samples for s in sections], [s.texts for s in sections], titles;
            orientation=get(legend, :orientation, something(default_orient, :vertical)),
            tellwidth=get(legend, :tellwidth, false),
            tellheight=get(legend, :tellheight, false),
            halign=get(legend, :halign, :center),
            valign=get(legend, :valign, :center),
            kwargs...)
    end
    orient = something(default_orient, position isa Symbol ? default_orientation(position) : :vertical)
    kwargs = (k => v for (k, v) in pairs(legend) if k ∉ (:show, :position, :merge, :orientation))
    return S.Legend([s.samples for s in sections], [s.texts for s in sections], titles;
        orientation=get(legend, :orientation, orient), kwargs...)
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
function _LegendBindHook(spec::Makie.BlockSpec, sections, plot_slots)
    values(attributes) = Dict(k => to_value(v) for (k, v) in attributes)
    entries = [(title, [([(typeof(e), values(e.attributes)) for e in entry.elements], values(entry.attributes)) for entry in group])
        for (title, group) in spec.kwargs[:entrygroups]]
    return _LegendBindHook(leg -> _bind_legend_plots!(leg, sections, plot_slots),
        (filter(p -> first(p) !== :entrygroups, spec.kwargs), entries), sections, plot_slots)
end

_resolve_slot(slots::AbstractVector, idx::Int) = 1 <= idx <= length(slots) ? slots[idx] : nothing
_resolve_slot(slot_groups::AbstractVector, (g, idx)::Tuple{Int,Int}) = _resolve_slot(slot_groups[g], idx)

function _bind_legend_plots!(leg::Makie.Legend, sections, plot_slots::AbstractVector)
    groups = leg.entrygroups[]
    length(groups) == length(sections) || return nothing
    bound = false
    for (sidx, (_, entries)) in enumerate(groups)
        sec = sections[sidx]
        hasproperty(sec, :indices) && length(entries) == length(sec.indices) || continue
        for (eidx, entry) in enumerate(entries)
            isempty(entry.elements) && continue
            matched = Makie.AbstractPlot[]
            for ref in sec.indices[eidx]
                pl = _resolve_slot(plot_slots, ref)
                pl !== nothing && !any(x -> x === pl, matched) && push!(matched, pl)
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
`figure(plot)` to connect future data and mapping updates.
"""
function spec(
    specification::Union{Layer, Layers, ProcessedLayer, ProcessedLayers},
    args...;
    legend=(;),
    texts::Vector{Pair{Symbol,Function}}=Pair{Symbol,Function}[],
    groups::Vector{Dict{Symbol,Any}}=Dict{Symbol,Any}[],
    axis=(;),
    facet=(;),
    colorbar=(;),
    header_labels=Dict{Type{<:VisualChannel},Any}(),
    inspector_spec::Union{Nothing,Inspector}=nothing,
    insets::AbstractVector{InsetSpec}=InsetSpec[],
    layout::Union{Nothing,Layout}=nothing,
    _trace=nothing,
    options...,
)
    settings = !isempty(args) && first(args) isa Scales ? first(args) : _internal_scales()
    ## A layer with an `apply`, such as `mapping(:x) * apply(:x => mean) * visual(VLines)`, draws its result.
    specification isa Union{Layer, Layers} && (specification = resolve(specification, nothing, (;)))
    ae = compute_axes_grid(drawable(specification), settings;
        axis=_kwdict(axis, :axis), facet=_kwdict(facet, :facet), header_labels)
    total_slots = sum(length(ase.processedlayers) for ase in ae; init=0)
    plot_slots = Vector{Union{Nothing,Makie.Plot}}(nothing, total_slots)
    slot_offset = 0
    cells = Pair{Any,Any}[]
    first_pos = nothing
    first_base_plots = Makie.PlotSpec[]
    is_wrapped = !isempty(ae) && !isnothing(extract_single(WrapChannel, first(ae).categoricalscales))
    for (idx, ase) in enumerate(ae)
        _trace === nothing || push!(_trace, ase)
        is_wrapped && isempty(ase.entries) && continue
        base_plots = Makie.PlotSpec[_entry_spec(_resolve_entry_measures(entry, ase)) for entry in ase.entries]
        plots = if first_pos === nothing && !isempty(insets)
            vcat(base_plots, _inset_box_plotspecs(insets))
        else
            base_plots
        end
        n_pl = length(ase.processedlayers)
        my_offset = slot_offset
        slot_offset += n_pl
        ax_spec = _axis_spec(ase.axis, plots)
        ax_spec.then(_InspectorHook(axis -> begin
            for (k, pl) in enumerate(axis.scene.plots)
                k <= n_pl || continue
                plot_slots[my_offset + k] = pl
                DRAWN_LINES[pl] = ase.processedlayers[k].line
            end
            label_inspector!([AxisEntries(axis, ase.entries,
                ase.categoricalscales, ase.continuousscales, ase.processedlayers)]; inspector_spec)
        end))
        push!(cells, ase.axis.position => ax_spec)
        if first_pos === nothing
            first_pos = ase.axis.position
            first_base_plots = base_plots
        end
    end
    if first_pos !== nothing && !isempty(insets)
        _append_inset_axes!(cells, first_pos, first_base_plots, insets)
    end
    xaxislinks, yaxislinks = Vector{Makie.BlockSpec}[], Vector{Makie.BlockSpec}[]
    ## The label of each column, row or panel of facets, as `col = :site` gives them.
    if !isempty(ae)
        axisspecs = Matrix{Union{Nothing,Pair{Tuple{Int,Int},Makie.BlockSpec}}}(nothing, size(ae))
        for (position, cell) in cells
            position isa Tuple{Int,Int} && cell isa Makie.BlockSpec && cell.type === :Axis && (axisspecs[position...] = position => cell)
        end
        labels = Pair[]
        grid_settings = facet_grid!(labels, axisspecs, first(ae).categoricalscales; facet)
        wrap_settings = facet_wrap!(labels, axisspecs, first(ae).categoricalscales; facet)
        append!(cells, labels)
        for settings in (grid_settings, wrap_settings)
            settings === nothing || link_axes!(xaxislinks, yaxislinks, axisspecs; settings.linkxaxes, settings.linkyaxes)
        end
    end
    if get(legend, :show, true)
        sections = legend_sections(ae, texts, get(legend, :merge, nothing), groups)
        if !isempty(sections)
            position = get(legend, :position, :right)
            rows, cols = size(ae)
            if position isa Tuple{Any,Any}
                rr, cc = _grid_range(position[1], rows), _grid_range(position[2], cols)
                overlaps_axis = any(cells) do (p, s)
                    s isa Makie.BlockSpec && s.type in (:Axis, :Axis3, :PolarAxis) && p isa Tuple{Int,Int} &&
                        (p[1] in rr && p[2] in cc)
                end
                in_grid = first(rr) >= 1 && last(rr) <= rows && first(cc) >= 1 && last(cc) <= cols
                mode = overlaps_axis ? :inside : in_grid ? :empty_cell : :outside
                default_orient = if mode === :inside
                    :vertical
                elseif mode === :empty_cell
                    length(cc) > length(rr) ? :horizontal : :vertical
                else
                    (last(rr) > rows || first(rr) < 1) ? :horizontal : :vertical
                end
                if mode === :empty_cell
                    # Don't let an axis above the legend protrude into this now-occupied cell.
                    for (p, s) in cells
                        if s isa Makie.BlockSpec && s.type === :Axis && p isa Tuple{Int,Int} &&
                                p[1] == first(rr) - 1 && p[2] in cc &&
                                get(s.kwargs, :alignmode, nothing) == Makie.Mixed(bottom = Makie.GridLayoutBase.Protrusion(0))
                            delete!(s.kwargs, :alignmode)
                        end
                    end
                end
                leg_spec = _legend_block_spec(sections, legend; mode, default_orient)
                leg_spec.then(_LegendBindHook(leg_spec, sections, plot_slots))
                push!(cells, (_grid_pos(position[1], rows), _grid_pos(position[2], cols)) => leg_spec)
            else
                leg_spec = _legend_block_spec(sections, legend)
                leg_spec.then(_LegendBindHook(leg_spec, sections, plot_slots))
                row_span = rows == 1 ? 1 : (1:rows)
                col_span = cols == 1 ? 1 : (1:cols)
                shift(i::Int) = i + 1
                shift(r::AbstractUnitRange{Int}) = (first(r) + 1):(last(r) + 1)
                shift(c::Colon) = c
                if position === :inside
                    push!(cells, (1, 1) => leg_spec)
                elseif position === :top
                    cells = [(shift(p[1]), Base.tail(p)...) => s for (p, s) in cells]
                    push!(cells, (1, col_span) => leg_spec)
                elseif position === :left
                    cells = [(p[1], shift(p[2]), p[3:end]...) => s for (p, s) in cells]
                    push!(cells, (row_span, 1) => leg_spec)
                elseif position === :bottom
                    push!(cells, (rows + 1, col_span) => leg_spec)
                else
                    push!(cells, (row_span, cols + 1) => leg_spec)
                end
            end
        end
    end
    grid = S.GridLayout(cells; xaxislinks, yaxislinks)
    if get(colorbar,:show,true)
        guides = compute_colorbars(ae)
        if !isempty(guides)
            position = get(colorbar,:position,:right)
            vertical = get(colorbar,:vertical,default_isvertical(position))
            options = (;(key=>value for (key,value) in pairs(colorbar)
                          if key ∉ (:show,:position,:vertical))...)
            bars = S.GridLayout([(vertical ? (1,i) : (i,1)) =>
                S.Colorbar(;guide...,vertical,options...) for (i,guide) in enumerate(guides)])
            grid = position === :left ? S.GridLayout([(1,1)=>bars,(1,2)=>grid]) :
                   position === :top ? S.GridLayout([(1,1)=>bars,(2,1)=>grid]) :
                   position === :bottom ? S.GridLayout([(1,1)=>grid,(2,1)=>bars]) :
                   S.GridLayout([(1,1)=>grid,(1,2)=>bars])
        end
    end
    return layout === nothing ? grid : _layout_spec(grid, layout.settings)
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
        scale = get(get(categoricalscales, get(mapping, key, nothing), Dict()), nothing, nothing)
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

# The text the inspector shows for a point: its coordinates under the labels of the axes, then
# the configured fields or categorical group values under each scale's title.
function label_inspector!(grid; inspector_spec::Union{Nothing,Inspector}=nothing)
    for entries in grid
        axis = entries.axis
        (axis isa Axis || axis isa Axis3) || continue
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
function processed_lines(lines::Vector{PlotLine}, settings::Scales=_internal_scales())::Vector{Vector{Pair{ProcessedLayer,Any}}}
    transforms = axis_transforms_from_scales(settings)
    return map(enumerate(lines)) do (i, line)
        (line.layers === nothing || line.layers === false) && return Pair{ProcessedLayer,Any}[]
        # TODO: a line without a name is known by its place, which changes when a line is added above it.
        name = something(line.name, Symbol("line ", i))
        layers = mapped_layers(drawable(line.layers))
        isempty(layers.layers) && return Pair{ProcessedLayer,Any}[]
        map(ProcessedLayers(layers, transforms).layers) do p
            shown = channel_mapping(p)
            skipped = [key for key in line.shared if !haskey(shown, key) && hardcoded_mapping(key) === nothing]
            primary, named, labels = copy(p.primary), copy(p.named), copy(p.labels)
            for key in skipped, values in (primary, named, labels)
                haskey(values, key) && delete!(values, key)
            end
            ProcessedLayer(p; primary, named, labels, line = name) => p.primary
        end
    end
end

# The layers that have points: those that map a value, and those whose `visual` fixes all its
# arguments, such as `visual(Lines, [0, 1], [0, 1])`. A layer with neither, such as the line
# `visual(Scatter)` under a header without a mapping, draws nothing until the editor or the code
# gives it a mapping.
function mapped_layers(drawn::AbstractAlgebraic)::Layers
    layers::Layers = drawn
    return Layers(filter(layer -> any(!isnothing, layer.positional) || !isempty(layer.named) || fixes_all(layer), layers.layers))
end

# The grid of the drawn `lines`: one axis, or one for each y scale when a line has several.
function spec(lines::Vector{PlotLine}, args...; yscales=Dict{Symbol,Any}(), options...)
    any(line -> line.drawn && line.layers isa YScaleLayers, lines) &&
        return scaled_y_spec(lines, yscales, args...; options...)
    settings = !isempty(args) && first(args) isa Scales ? first(args) : _internal_scales()
    drawn = reduce(vcat, [layers for (line, layers) in zip(lines, processed_lines(lines, settings)) if line.drawn];
        init=Pair{ProcessedLayer,Any}[])
    groups = [Dict{Symbol,Any}(key => values[i] for (key, values) in pairs(primary))
        for (_, primary) in drawn if !isempty(primary) for i in eachindex(first(values(primary)))]
    return spec(ProcessedLayers(first.(drawn)), args...; options..., groups)
end

function scaled_y_spec(lines::Vector{PlotLine}, yscales, args...; legend=(;), texts=Pair{Symbol,Function}[], axis=(;), facet=(;),
        inspector_spec::Union{Nothing,Inspector}=nothing,
        insets::AbstractVector{InsetSpec}=InsetSpec[], layout::Union{Nothing,Layout}=nothing, options...)
    settings = !isempty(args) && first(args) isa Scales ? first(args) : _internal_scales()
    primarysettings = get(yscales, :y, (;))
    groups = Dict{Symbol,Vector{PlotLine}}(:y => PlotLine[])
    roles = Symbol[:y]
    for line in lines
        line.drawn || continue
        parts = line.layers isa YScaleLayers ? line.layers.layers : [:y => line.layers]
        for (role, layer) in parts
            role in roles || push!(roles, role)
            push!(get!(Vector{PlotLine}, groups, role), PlotLine(layer, line.shared, true, line.name))
        end
    end
    config(role) = get(yscales, role, primarysettings)
    scale_settings(role, shared=settings.dict) = _internal_scales(;
        (key => value for (key, value) in pairs(shared) if key !== :Y)...,
        Y=Base.structdiff(config(role), NamedTuple{(:limits, :reversed, :position)}))
    processed = Dict(role => processed_lines(groups[role], scale_settings(role)) for role in roles)
    shared = Dict{Symbol,Any}(pairs(settings.dict))
    for role in LEGEND_ROLES
        categories = Any[value for ps in values(processed) for pieces in ps for (p, _) in pieces
            if haskey(p.primary, role) for value in p.primary[role]]
        isempty(categories) && continue
        key = _USER_SCALE_ROLES[role]
        scale_options = get(shared, key, (;))
        haskey(scale_options, :categories) && continue
        shared[key] = (; pairs(scale_options)..., categories=category_order(categories))
    end
    pieces(role) = ProcessedLayers([p for ps in processed[role] for (p, _) in ps])
    left = pieces(:y)
    secondaryonly = isempty(left.layers)
    if secondaryonly
        left = ProcessedLayers(data((x=Float64[], y=Float64[])) * mapping(:x, :y) * visual(Lines))
    end
    ae_primary = compute_axes_grid(left, scale_settings(:y, shared);
        axis=_kwdict(axis, :axis), facet=_kwdict(facet, :facet))
    size(ae_primary) == (1, 1) || error("Independent y scales currently require one panel")
    ase_primary = only(ae_primary)
    primary_plots = Makie.PlotSpec[_entry_spec(_resolve_entry_measures(e, ase_primary)) for e in ase_primary.entries]
    full_primary_plots = !isempty(insets) ?
        vcat(primary_plots, _inset_box_plotspecs(insets)) :
        primary_plots
    primary_spec = S.Axis(; plots=full_primary_plots, pairs(ase_primary.axis.attributes)...)
    sec_ases = Any[]
    sec_specs = Makie.BlockSpec[]
    for role in roles[2:end]
        scale = config(role)
        ## A second y axis stands on the right, unless its scale sets `position`.
        position = get(scale, :position, :right)
        secondaryaxis = (; yaxisposition=position, backgroundcolor=:transparent,
            xgridvisible=false, ygridvisible=false, xlabelvisible=false, xticklabelsvisible=false,
            xticksvisible=false, leftspinevisible=position === :left,
            rightspinevisible=position === :right,
            bottomspinevisible=false, topspinevisible=false,
            yreversed=get(scale, :reversed, false),
            (haskey(scale, :limits) ? (; limits=(nothing, scale.limits)) : (;))...)
        ae_sec = compute_axes_grid(pieces(role), scale_settings(role, shared);
            axis=_kwdict(secondaryaxis, :axis), facet=_kwdict(facet, :facet))
        ase_sec = only(ae_sec)
        sec_plots = Makie.PlotSpec[_entry_spec(_resolve_entry_measures(e, ase_sec)) for e in ase_sec.entries]
        sec_spec = S.Axis(; plots=sec_plots, pairs(ase_sec.axis.attributes)...)
        push!(sec_ases, ae_sec)
        push!(sec_specs, sec_spec)
    end
    total_slots = length(ase_primary.processedlayers) + sum(length(only(a).processedlayers) for a in sec_ases; init=0)
    plot_slots = Vector{Union{Nothing,Makie.Plot}}(nothing, total_slots)
    n_prim = length(ase_primary.processedlayers)
    primary_spec.then(_InspectorHook(axis -> begin
        for (k, pl) in enumerate(axis.scene.plots)
            k <= n_prim || continue
            plot_slots[k] = pl
            DRAWN_LINES[pl] = ase_primary.processedlayers[k].line
        end
        label_inspector!([AxisEntries(axis, ase_primary.entries,
            ase_primary.categoricalscales, ase_primary.continuousscales, ase_primary.processedlayers)]; inspector_spec)
    end))
    cells = Pair{Tuple{Int,Int},Any}[(1, 1) => primary_spec]
    axes_to_link = [primary_spec]
    channel = [vec(ae_primary)]
    slot_offset = n_prim
    for (ae_sec, sec_spec) in zip(sec_ases, sec_specs)
        ase_sec = only(ae_sec)
        n_sec = length(ase_sec.processedlayers)
        my_offset = slot_offset
        slot_offset += n_sec
        sec_spec.then(_InspectorHook(axis -> begin
            for (k, pl) in enumerate(axis.scene.plots)
                k <= n_sec || continue
                plot_slots[my_offset + k] = pl
                DRAWN_LINES[pl] = ase_sec.processedlayers[k].line
            end
            label_inspector!([AxisEntries(axis, ase_sec.entries,
                ase_sec.categoricalscales, ase_sec.continuousscales, ase_sec.processedlayers)]; inspector_spec)
        end))
        push!(cells, (1, 1) => sec_spec)
        push!(axes_to_link, sec_spec)
        push!(channel, vec(ae_sec))
    end
    if !isempty(insets)
        _append_inset_axes!(cells, (1, 1), primary_plots, insets)
    end
    if get(legend, :show, true)
        all_groups = Dict{Symbol,Any}[Dict{Symbol,Any}(key => entries[i] for (key, entries) in pairs(primary))
            for ps in values(processed) for pieces in ps for (_, primary) in pieces
            if !isempty(primary) for i in eachindex(first(values(primary)))]
        sections = legend_sections(reduce(vcat, channel), texts, get(legend, :merge, nothing), all_groups)
        if !isempty(sections)
            leg_spec = _legend_block_spec(sections, legend)
            leg_spec.then(_LegendBindHook(leg_spec, sections, plot_slots))
            pos = get(legend, :position, :right)
            if pos === :inside
                push!(cells, (1, 1) => leg_spec)
            elseif pos === :top
                cells = [(first(p) + 1, last(p)) => s for (p, s) in cells]
                push!(cells, (1, 1) => leg_spec)
            elseif pos === :left
                cells = [(first(p), last(p) + 1) => s for (p, s) in cells]
                push!(cells, (1, 1) => leg_spec)
            elseif pos === :bottom
                push!(cells, (2, 1) => leg_spec)
            else
                push!(cells, (1, 2) => leg_spec)
            end
        end
    end
    grid = S.GridLayout(cells; xaxislinks=[axes_to_link])
    return layout === nothing ? grid : _layout_spec(grid, layout.settings)
end

# The named roles each line can show: those of its plot types, and those that split it into subplots.
function mappings(plot::Graphic)::Vector{Vector{Symbol}}
    facets = [:wrap, :row, :col, :group]
    return map(processed_lines(drawn_or_kept(plot).lines)) do layers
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
    types = Pair{Symbol,Any}[]
    for line in plot.lines
        line.layers isa InputLine && line.layers.result === nothing || continue
        layer = inherited(plot, line.layers).layer
        for l in (layer isa Layers ? layer.layers : layer isa Layer ? [layer] : Layer[])
            l.data === nothing || continue
            append!(types, [role => value_type(value, input) for (role, value) in pairs(l.named)])
        end
    end
    return scale_kinds(types)
end

# A plot of data that it holds: the types of the columns of each line's data.
function scale_kinds(plot::Graphic)::Dict{Symbol,Symbol}
    types = Pair{Symbol,Any}[]
    for line in drawn_or_kept(plot).lines, layer in (line.layers isa Layers ? line.layers.layers : [line.layers])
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
    for layers in processed_lines(drawn_or_kept(plot).lines), (p, _) in layers, (key, values) in pairs(p.primary)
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

# The role of a channel, as `mapping` names it: `:linestyle` for `LineStyleChannel`.
role(channel) = Symbol(lowercase(string(scale_key(channel))))
role(::Type{SizeChannel}) = :markersize

# The pieces of a plot, such as its scatter and its lines: the processed layers of one plot type and
# one set of attributes.
piece(p::ProcessedLayer) = (p.plottype, p.attributes)

# The legend's sections, each as `(; samples, texts, title)`: the categorical scales' sections, then
# one for each continuous scale, then one for the pieces with their own label. A section without
# entries is left out. `all_groups` are the values of every group's roles, as `figure` takes them.
function legend_sections(grid, texts::Vector{Pair{Symbol,Function}}, merge, all_groups::Vector{Dict{Symbol,Any}})
    scales(kind) = unique(first, [channel => scale for entry in grid
        for (channel, d) in pairs(legendable_scales(Val(kind),
            kind === :categorical ? entry.categoricalscales : entry.continuousscales))
        for (id, scale) in pairs(d) if id === nothing])
    categorical, continuous = Dict(scales(:categorical)), scales(:continuous)
    order = first.(scales(:categorical))
    processed = mapreduce(entry -> entry.processedlayers, vcat, grid)
    groups = map(processed) do p
        mapping = channel_mapping(p)
        values = Dict(mapping[key] => value for (key, value) in pairs(p.primary)
            if haskey(categorical, get(mapping, key, nothing)) && !haskey(p.scale_mapping, key))
        same = filter(g -> all(((key, value),) -> isequal(get(g, key, nothing), value), pairs(p.primary)), all_groups)
        for channel in order
            (haskey(values, channel) || haskey(mapping, role(channel))) && continue
            found = unique(g[role(channel)] for g in same if haskey(g, role(channel)))
            length(found) == 1 && (values[channel] = only(found))
        end
        piece(p) => values
    end
    for (r, _) in texts
        r in role.(order) || error("The legend text is given for $r, which no categorical role of the plot maps")
    end
    names = Dict(role(channel) => Dict{Any,String}(zip(datavalues(scale), string.(datalabels(scale))))
        for (channel, scale) in categorical)
    sections = map(section_roles(order, groups, merge)) do section
        given = [text for (r, text) in texts if r in role.(section)]
        length(given) <= 1 || error("The legend texts of $(join(role.(section), " and ")) name one section; give one")
        categorical_section(section, categorical, groups, processed, names, isempty(given) ? nothing : only(given))
    end
    append!(sections, [continuous_section(channel, scale, processed) for (channel, scale) in continuous])
    labelled = unique(piece, filter(p -> haskey(p.attributes, :label), processed))
    labels = unique(p.attributes[:label] for p in labelled)
    if !isempty(labels)
        label_indices = [[i for (i, p) in enumerate(processed) if get(p.attributes, :label, nothing) == label] for label in labels]
        push!(sections, (; samples=[reduce(vcat, [_legend_elements(p, MixedArguments())
            for p in labelled if p.attributes[:label] == label]) for label in labels], texts=labels, title=nothing, indices=label_indices))
    end
    return filter(s -> !isempty(s.texts), sections)
end

# The values of each drawn group in `section`, a vector of channels: one tuple for each distinct
# combination, from the groups that map all of them.
combinations(section, groups) = unique(reduce(vcat, [group_combinations(section, values)
    for (_, values) in groups if all(channel -> haskey(values, channel), section)]; init=Tuple[]))

# The combinations of the values of `section` in one drawn group. A plot that draws all its groups at
# once, such as the bars of `BarPlot`, holds a vector of values, one for each
# element it draws; the combinations then pair the elements' values in order.
function group_combinations(section, values)
    any(channel -> values[channel] isa AbstractVector, section) || return [Tuple(values[channel] for channel in section)]
    n = only(unique(length(values[channel]) for channel in section if values[channel] isa AbstractVector))
    return [Tuple(values[channel] isa AbstractVector ? values[channel][i] : values[channel] for channel in section) for i in 1:n]
end

# Whether a drawn group's value of a channel is `value`, or holds it, for a plot that draws all its
# groups at once.
drew_value(drawn, value) = drawn isa AbstractVector ? any(isequal(value), drawn) : isequal(drawn, value)

# The channels of each legend section. With `merge = false`, each has its own. Otherwise those
# that `merge` names share one; then sections join while one of their channels determines the
# others: while there are as many combinations of their values as one of them has values.
function section_roles(order, groups, merge)
    merge === false && return [[channel] for channel in order]
    merged = merge === true ? role.(order) : merge === nothing ? Symbol[] : collect(merge)
    for r in merged
        r in role.(order) || error("The legend merges $r, which no categorical role of the plot maps")
    end
    sections = [[channel] for channel in order if !(length(merged) > 1 && role(channel) in merged)]
    length(merged) > 1 && pushfirst!(sections, [channel for channel in order if role(channel) in merged])
    function determined(section)
        found = combinations(section, groups)
        return !isempty(found) && length(found) == maximum(k -> length(unique(getindex.(found, k))), eachindex(section))
    end
    i = 1
    while i <= length(sections)
        j = findfirst(j -> j > i && determined([sections[i]; sections[j]]), eachindex(sections))
        j === nothing ? (i += 1) : (append!(sections[i], sections[j]); deleteat!(sections, j))
    end
    return sections
end

# The section of categorical channels: one entry for each combination of their values that is
# drawn, in the order of the scales. Its text is `text(entry)`, or the values' names, each name once.
# Its title joins the titles of the scales, each once, without the empty ones.
function categorical_section(section, scales, groups, processed, names, text)
    looks = [Dict(zip(datavalues(scales[channel]), plotvalues(scales[channel]))) for channel in section]
    position(k, value) = something(findfirst(==(value), datavalues(scales[section[k]])), typemax(Int))
    found = sort(combinations(section, groups); by=c -> [position(k, v) for (k, v) in enumerate(c)])
    samples = map(found) do combination
        entry_samples(Dict(channel => looks[k][combination[k]] for (k, channel) in enumerate(section)),
            Dict(zip(section, combination)), processed, groups)
    end
    texts = map(found) do combination
        entry = LegendEntry(Dict(role(channel) => v for (channel, v) in zip(section, combination)), names)
        text === nothing ? join(unique(names[role(channel)][v] for (channel, v) in zip(section, combination)), ", ") :
            Base.invokelatest(text, entry)
    end
    indices = map(found) do combination
        target = Dict(zip(section, combination))
        [i for (i, (_, vals)) in enumerate(groups)
            if all(channel -> haskey(vals, channel) && drew_value(vals[channel], target[channel]), keys(target))]
    end
    title = join(filter(!isempty, unique(string(getlabel(scales[channel])) for channel in section)), ", ")
    return (; samples, texts, title, indices)
end

# The samples of one entry: one from each piece that drew a group with the entry's `values`, drawn
# with the entry's `looks`, as `channel => look`.
function entry_samples(looks, values, processed, groups)
    samples = LegendElement[]
    for p in unique(piece, processed)
        mapping = channel_mapping(p)
        attributes = MixedArguments()
        for key in [collect(keys(p.primary)); collect(keys(p.named))]
            channel = get(mapping, key, nothing)
            haskey(looks, channel) && !haskey(p.scale_mapping, key) && insert!(attributes, key, looks[channel])
        end
        drew = any(groups) do (drawn_by, group)
            drawn_by == piece(p) && all(channel -> !haskey(group, channel) || drew_value(group[channel], values[channel]), keys(values))
        end
        isempty(attributes) || !drew || append!(samples, _legend_elements(p, attributes))
    end
    return samples
end

# The section of a continuous scale, such as marker sizes: an entry for each of its ticks.
function continuous_section(channel, scale, processed)
    _, looks, labels = datavalues_plotvalues_datalabels(channel, scale)
    samples = map(looks) do look
        reduce(vcat, map(unique(piece, processed)) do p
            mapping = channel_mapping(p)
            attributes = MixedArguments()
            for key in keys(p.named)
                get(mapping, key, nothing) === channel && insert!(attributes, key, look)
            end
            isempty(attributes) ? LegendElement[] : _legend_elements(p, attributes)
        end)
    end
    return (; samples, texts=string.(labels), title=string(getlabel(scale)), indices=[Int[] for _ in labels])
end

# Grafico-specific keys inside `Theme(Legend = ...)` and `Theme(Colorbar = ...)`, stripped before
# building a Makie `Theme`.
const _GRAFICO_THEME_DROPS = Dict(:Legend => (:show, :position, :merge), :Colorbar => (:show, :position, :vertical))

_theme_block(::Nothing, ::Symbol) = (;)
_theme_block(theme::PlotTheme, block::Symbol) = (val = get(theme.settings, block, nothing); val isa NamedTuple ? val : (;))
_theme_legend_settings(theme) = _theme_block(theme, :Legend)
_theme_colorbar_settings(theme) = _theme_block(theme, :Colorbar)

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

_legend_elem_sig(e) = (typeof(e), Dict(k => to_value(v) for (k, v) in e.attributes))

function _strip_composed_blocks(grid::Makie.GridLayoutSpec, target::Symbol, collected::Vector{Makie.BlockSpec}, copies)
    cells, removed = Pair{Any,Any}[], false
    for (pos, child) in grid.content
        if child isa Makie.BlockSpec && child.type === target
            push!(collected, child)
            removed = true
        elseif child isa Makie.GridLayoutSpec
            push!(cells, pos => _strip_composed_blocks(child, target, collected, copies))
        else
            push!(cells, pos => _copy_layout(child, copies))
        end
    end
    if removed && !isempty(cells)
        dr = minimum(first(pos[1]) for (pos, _) in cells) - 1
        dc = minimum(first(pos[2]) for (pos, _) in cells) - 1
        (dr > 0 || dc > 0) && (cells = [((pos[1] .- dr), (pos[2] .- dc), pos[3]) => child for (pos, child) in cells])
    end
    links(groups) = Vector{Makie.BlockSpec}[Makie.BlockSpec[copies[ax] for ax in group if haskey(copies, ax)] for group in groups]
    sizing = removed ? (;) : (; grid.colsizes, grid.rowsizes, grid.colgaps, grid.rowgaps)
    return S.GridLayout(cells; sizing...,
        grid.alignmode, grid.tellheight, grid.tellwidth, grid.halign, grid.valign,
        xaxislinks = links(grid.xaxislinks), yaxislinks = links(grid.yaxislinks))
end

function _merge_legend_specs(legends::Vector{Makie.BlockSpec}, leg_settings::NamedTuple;
        mode::Union{Nothing,Symbol}=nothing, default_orient::Union{Nothing,Symbol}=nothing)
    slot_groups, section_order = Any[], Any[]
    section_entries = Dict{Any, Tuple{Vector{String}, Dict{String, Any}}}()
    for block in legends, hook in block.then_funcs
        hook isa _LegendBindHook || continue
        push!(slot_groups, hook.plot_slots)
        gidx = length(slot_groups)
        for sec in hook.sections
            order, entries = get!(section_entries, sec.title) do
                push!(section_order, sec.title)
                (String[], Dict{String, Any}())
            end
            for (i, txt) in enumerate(sec.texts)
                samples = sec.samples[i]
                refs = hasproperty(sec, :indices) ? Tuple{Int,Int}[(gidx, pidx) for pidx in sec.indices[i]] : Tuple{Int,Int}[]
                if !haskey(entries, txt)
                    push!(order, txt)
                    entries[txt] = (; samples = collect(LegendElement, samples), sigs = Set(_legend_elem_sig.(samples)), refs)
                else
                    existing = entries[txt]
                    for e in samples
                        sig = _legend_elem_sig(e)
                        sig in existing.sigs || (push!(existing.sigs, sig); push!(existing.samples, e))
                    end
                    append!(existing.refs, refs)
                end
            end
        end
    end
    isempty(section_order) && return nothing
    merged_sections = map(section_order) do t
        order, entries = section_entries[t]
        (; samples = [entries[txt].samples for txt in order], texts = order, title = t,
           indices = [entries[txt].refs for txt in order])
    end
    leg_spec = _legend_block_spec(merged_sections, leg_settings; mode, default_orient)
    leg_spec.then(_LegendBindHook(leg_spec, merged_sections, slot_groups))
    return leg_spec
end

function _apply_composed_guides(grid::Makie.GridLayoutSpec, theme::Union{Nothing,PlotTheme})
    theme === nothing && return grid
    leg, cb = _theme_legend_settings(theme), _theme_colorbar_settings(theme)
    get(cb, :show, true) === false && (grid = _strip_composed_blocks(grid, :Colorbar, Makie.BlockSpec[], IdDict{Any,Any}()))
    get(leg, :show, true) === false && return _strip_composed_blocks(grid, :Legend, Makie.BlockSpec[], IdDict{Any,Any}())
    get(leg, :merge, false) === true || return grid

    collected = Makie.BlockSpec[]
    stripped = _strip_composed_blocks(grid, :Legend, collected, IdDict{Any,Any}())
    isempty(collected) && return stripped
    cells = copy(stripped.content)
    max_r = isempty(cells) ? 1 : maximum(last(pos[1]) for (pos, _) in cells)
    max_c = isempty(cells) ? 1 : maximum(last(pos[2]) for (pos, _) in cells)
    inner = Makie.GridLayoutBase.Inner()
    pos = get(leg, :position, :right)
    if pos isa Tuple{Any,Any}
        rr, cc = _grid_range(pos[1], max_r), _grid_range(pos[2], max_c)
        overlaps_block = any(cells) do (p, _)
            p[3] isa Makie.GridLayoutBase.Inner && _ranges_overlap(p[1], rr) && _ranges_overlap(p[2], cc)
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
        leg_spec === nothing && return stripped
        push!(cells, (rr, cc, inner) => leg_spec)
    else
        leg_spec = _merge_legend_specs(collected, leg)
        leg_spec === nothing && return stripped
        if pos === :inside
            push!(cells, (1:1, 1:1, inner) => leg_spec)
        elseif pos === :top
            cells = [((p[1] .+ 1), p[2], p[3]) => s for (p, s) in cells]
            push!(cells, (1:1, 1:max_c, inner) => leg_spec)
        elseif pos === :left
            cells = [(p[1], (p[2] .+ 1), p[3]) => s for (p, s) in cells]
            push!(cells, (1:max_r, 1:1, inner) => leg_spec)
        elseif pos === :bottom
            push!(cells, ((max_r + 1):(max_r + 1), 1:max_c, inner) => leg_spec)
        else
            push!(cells, (1:max_r, (max_c + 1):(max_c + 1), inner) => leg_spec)
        end
    end
    return S.GridLayout(cells;
        stripped.alignmode, stripped.tellheight, stripped.tellwidth, stripped.halign, stripped.valign,
        stripped.xaxislinks, stripped.yaxislinks)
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

# The layers with `change` applied to their transformation, such as `t -> step ∘ t` after analyses.
retransformed(::Union{Nothing,Bool}, _) = nothing
retransformed(layer::Layer, change) = Layer(; transformation=change(layer.transformation), layer.data, layer.positional, layer.named)
retransformed(layers::Layers, change) = Layers([retransformed(layer, change) for layer in layers.layers])
retransformed(layers::YScaleLayers, change) = YScaleLayers([role => retransformed(drawable(layer), change) for (role, layer) in layers.layers])
axis_layers(layer::YScaleLayers) = layer
axis_layers(layer) = drawable(layer)
retransformed(lines::Vector{PlotLine}, change) =
    [PlotLine(retransformed(axis_layers(line.layers), change), line.shared, line.drawn, line.name) for line in lines]

const _FACET_LAYOUT_KEYS = (:linkxaxes, :linkyaxes, :hidexdecorations, :hideydecorations, :singlexlabel, :singleylabel, :size)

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
        push!(facet_scales, :Wrap => (; wrap_dict...))
    end
    for (k, ch) in ((:col, :Col), (:row, :Row))
        haskey(s, k) && s[k] isa NamedTuple && push!(facet_scales, ch => s[k])
    end
    facet_opts = (; (k => s[k] for k in _FACET_LAYOUT_KEYS if haskey(s, k))...)
    return facet_scales, facet_opts
end

_axis_limit_val(v::TimeType) = datetime2float(v)
_axis_limit_val(v) = v
_axis_limit(lim::Tuple) = map(_axis_limit_val, lim)
_axis_limit(lim) = lim

function prepare_scaled(plot::Graphic; options...)
    axis = Pair{Symbol,Any}[]
    zoom = Any[nothing, nothing]
    functions, scaled, axis_type = Any[], false, Any[]
    axis_scale_dicts = Dict{Symbol, Dict{Symbol, Any}}()
    yscales = Dict{Symbol, Any}(:y => (;))

    # Pull Theme(Axis = ...) scale defaults first so Axes(...) always overrides them.
    if plot.theme !== nothing
        ax_theme = _theme_block(plot.theme, :Axis)
        for (ax_key, dim_sym) in ((:xscale, :X), (:yscale, :Y), (:zscale, :Z))
            if haskey(ax_theme, ax_key) && ax_theme[ax_key] !== identity
                d = get!(Dict{Symbol,Any}, axis_scale_dicts, dim_sym)
                d[:scale] = ax_theme[ax_key]
            end
        end
    end

    foreach(_validate_axes, plot.axes)
    for step in plot.axes, (key, value) in pairs(step)
        if key === :points
            scaled && error("An Axes line with a function of the points comes before those that set a scale or reversed")
            push!(functions, value)
        elseif key === :axis
            get(axis_type, 1, value) === value || throw(ArgumentError(
                "Two Axes settings choose the axis types $(only(axis_type)) and $value; a plot has one."))
            isempty(axis_type) && push!(axis_type, value)
        elseif _is_axis_dim_key(key)
            if is_y_scale(key)
                yscales[key] = merge(get(yscales, key, (;)), value)
            end
            if key in (:x, :y, :z)
                scaled |= haskey(value, :scale) || haskey(value, :reversed)
                haskey(value, :scale) && push!(axis, Symbol(key, :scale) => value.scale)
                haskey(value, :reversed) && push!(axis, Symbol(key, :reversed) => value.reversed)
                haskey(value, :position) && push!(axis, Symbol(key, :axisposition) => value.position)
                if key in (:x, :y) && haskey(value, :limits)
                    zoom[key === :x ? 1 : 2] = _axis_limit(value.limits)
                end
                dim_sym = key === :x ? :X : key === :y ? :Y : :Z
                scale_part = Base.structdiff(value, NamedTuple{(:limits, :reversed, :position)})
                if !isempty(scale_part)
                    d = get!(Dict{Symbol,Any}, axis_scale_dicts, dim_sym)
                    for (sk, sv) in pairs(scale_part)
                        d[sk] = sv
                    end
                end
            end
        else
            push!(axis, key => value)
            if key === :xscale
                get!(Dict{Symbol,Any}, axis_scale_dicts, :X)[:scale] = value
            elseif key === :yscale
                get!(Dict{Symbol,Any}, axis_scale_dicts, :Y)[:scale] = value
            elseif key === :zscale
                get!(Dict{Symbol,Any}, axis_scale_dicts, :Z)[:scale] = value
            end
        end
    end

    primary = get(yscales, :y, (;))
    for role in collect(keys(yscales))
        role === :y && continue
        yscales[role] = merge(primary, yscales[role])
    end

    ## Settings of an Axis, such as the limits of x and y, apply only when the plot draws in one;
    ## `Axes(Axis)` chooses the default.
    flat = isempty(axis_type) || only(axis_type) === Makie.Axis
    if !flat
        type = only(axis_type)
        allowed = _allowed_axis_attrs(type)
        filter!(((key, _),) -> key in allowed, axis)
        push!(axis, :type => type)
    end
    any(!isnothing, zoom) && flat && push!(axis, :limits => Tuple(zoom))

    # Build combined internal Scales from visual Scales, Axes per-dim scales, and Layout facet scales.
    combined_scales = Dict{Symbol, Dict{Symbol, Any}}()
    for (dim_sym, d) in axis_scale_dicts
        combined_scales[dim_sym] = copy(d)
    end
    for (r, value) in plot.scales
        target = get(_USER_SCALE_ROLES, r, r)
        d = get!(Dict{Symbol, Any}, combined_scales, target)
        for (sk, sv) in pairs(_normalize_scale_value(r, value))
            d[sk] = sv
        end
    end
    facet_scales, layout_facet_opts = _layout_facet_scales_and_options(plot.layout)
    for (ch, nt) in facet_scales
        d = get!(Dict{Symbol, Any}, combined_scales, ch)
        for (sk, sv) in pairs(nt)
            d[sk] = sv
        end
    end
    settings = _internal_scales(; (k => (; pairs(v)...) for (k, v) in combined_scales)...)

    lines = plot.lines
    isempty(functions) || (lines = retransformed(lines, t -> MovedPoints(functions) ∘ t))

    theme_leg = _theme_legend_settings(plot.theme)
    legend = merge(theme_leg, (; get(options, :legend, (;))...))
    theme_cb = _theme_colorbar_settings(plot.theme)
    colorbar = merge(theme_cb, (; get(options, :colorbar, (;))...))
    facet_kw = merge(layout_facet_opts, (; get(options, :facet, (;))...))

    axis_kw = Dictionary{Symbol, Any}()
    if plot.theme !== nothing
        ## The theme's part for the axis type, such as `Axis` or `PolarAxis`.
        ax_t = get(makie_theme(plot.theme), isempty(axis_type) ? :Axis : nameof(only(axis_type)), Makie.Attributes())
        for (k, v) in pairs(ax_t)
            set!(axis_kw, k, v)
        end
    end
    for (k, v) in axis
        set!(axis_kw, k, v)
    end
    opt_axis = get(options, :axis, (;))
    for (k, v) in pairs(opt_axis)
        set!(axis_kw, k, v)
    end
    return lines, settings, axis_kw, legend, colorbar, facet_kw, yscales
end

function figure(plot::Graphic, args...; options...)
    draw_fig() = _reactive_figure(plot, args...; options...)
    plot.theme === nothing ? draw_fig() : Makie.with_theme(draw_fig, makie_theme(plot.theme))
end

const _HEADER_NAMED_CHANNELS = Dict{Symbol, Type{<:VisualChannel}}(
    :x => XChannel, :y => YChannel, :z => ZChannel,
    :color => ColorChannel, :marker => MarkerChannel, :linestyle => LineStyleChannel,
    :size => SizeChannel, :markersize => SizeChannel, :linewidth => LineWidthChannel,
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
    labels = Dict{Type{<:VisualChannel}, Any}()
    header isa Layer || return labels
    for (ch, val) in zip((XChannel, YChannel, ZChannel), header.positional)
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

function spec(plot::Graphic, args...; options...)
    if takes_input(plot)
        isempty(args) && throw(ArgumentError("The plot reads paths of its input, such as `:data.V`; draw it with `figure(plot, input)`"))
        ## The latest world: code that the browser runs defines the plot after the caller started.
        return spec(Base.invokelatest(resolve, plot, first(args)), Base.tail(args)...; options...)
    end
    plot = resolve(plot, nothing)
    _hasobs(plot) && return spec(_snapshot(plot),args...;options...)
    lines, settings, axis_kw, legend, colorbar, facet_kw, yscales = prepare_scaled(plot; options...)
    hlabels = _header_labels(plot.header)
    build_spec() = spec(lines, settings, args...; options..., axis=axis_kw, facet=facet_kw, header_labels=hlabels,
        texts=Pair{Symbol,Function}[role => (text isa Function ? text : _ -> string(text)) for (role, text) in plot.texts], legend, colorbar, inspector_spec=plot.inspector,
        insets=plot.insets, layout=plot.layout, yscales)
    return plot.theme === nothing ? build_spec() : Makie.with_theme(build_spec, makie_theme(plot.theme))
end

# The theme of the plot that the Observable holds first builds the figure, as for a plot itself, so
# that settings read only when Makie builds a figure or block, such as `size` or the camera of an
# `Axis3`, take effect.
function figure(plot::Makie.Observable, args...; options...)
    draw_fig() = _reactive_figure(plot, args...; options...)
    theme = plot[] isa Graphic ? plot[].theme : plot[] isa ComposedFigure ? plot[].theme : nothing
    theme === nothing ? draw_fig() : Makie.with_theme(draw_fig, makie_theme(theme))
end

# A theme from elsewhere, such as Makie's own, can also change what the plot shows, such as the bins
# of `Hist`. Grafico-only keys inside `Legend` and `Colorbar` are stripped before building the Makie Theme.
function makie_theme(theme::PlotTheme)::Makie.Theme
    base = theme.base === nothing ? Makie.current_default_theme() :
        theme.base === :default ? Makie.Theme() : getproperty(Makie, Symbol(:theme_, theme.base))()
    cleaned = _strip_grafico_theme_keys(theme.settings)
    return merge(Makie.Theme(; pairs(cleaned)...), base)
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
        if blk isa Makie.Axis
            is_inset = blk.tellwidth[] === false && blk.tellheight[] === false
            blk.backgroundcolor = is_inset ? bg : ax_bg
            for k in (:titlecolor, :xlabelcolor, :ylabelcolor, :xticklabelcolor, :yticklabelcolor)
                setproperty!(blk, k, _tget(ax_t, k, tc))
            end
            for k in (:titlesize, :xlabelsize, :ylabelsize, :xticklabelsize, :yticklabelsize)
                setproperty!(blk, k, Float32(_tget(ax_t, k, fs)))
            end
            for k in (:xgridcolor, :ygridcolor)
                setproperty!(blk, k, _tget(ax_t, k, Makie.RGBAf(0, 0, 0, 0.12)))
            end
            for k in (:xgridvisible, :ygridvisible, :leftspinevisible, :rightspinevisible,
                      :topspinevisible, :bottomspinevisible, :xticksvisible, :yticksvisible)
                setproperty!(blk, k, _tget(ax_t, k, true))
            end
            for k in (:xminorgridvisible, :yminorgridvisible, :xminorticksvisible, :yminorticksvisible)
                setproperty!(blk, k, _tget(ax_t, k, false))
            end
            for k in (:leftspinecolor, :rightspinecolor, :topspinecolor, :bottomspinecolor,
                      :xtickcolor, :ytickcolor)
                setproperty!(blk, k, _tget(ax_t, k, tc))
            end
            blk.spinewidth = Float32(_tget(ax_t, :spinewidth, 1.0f0))
        elseif blk isa Makie.Axis3
            for k in (:titlecolor, :xlabelcolor, :ylabelcolor, :zlabelcolor,
                      :xticklabelcolor, :yticklabelcolor, :zticklabelcolor)
                hasproperty(blk, k) && setproperty!(blk, k, tc)
            end
            for k in (:titlesize, :xlabelsize, :ylabelsize, :zlabelsize,
                      :xticklabelsize, :yticklabelsize, :zticklabelsize)
                hasproperty(blk, k) && setproperty!(blk, k, fs)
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
# roles add to the header's or replace them, and a role set to `nothing` is removed. An argument that
# the line fixes in `visual` replaces the header's. A line with its own data, such as a fit's result,
# keeps its own mapping, and so does a line whose `visual` fixes every argument, such as
# `visual(Lines, [0, 1], [0, 1])`.
inherit(::Layer, ::Union{Nothing,Bool}) = nothing
function inherit(header::Layer, line::Layer)
    line.data === nothing || return line
    fixes_all(line) && return line
    own = isempty(line.positional)
    dropped_pos = Set(k for (k, v) in pairs(line.named) if v === nothing && k in (:x, :y, :z))
    base_pos, base_named = own ? _promote_dropped_positions(header.positional, header.named, dropped_pos) : (line.positional, header.named)
    positional = base_pos
    fixed = Set(k for step in steps(line.transformation) if step isa Visual for k in keys(step.fixed))
    named = filter(!isnothing, merge(filterkeys(!in(fixed), base_named), line.named))
    return Layer(header.transformation ⨟ line.transformation, header.data, positional, named, own && !isempty(positional))
end

# Whether the visuals of `layer` fix all the arguments of a form of its plot type, so that it draws a
# shape of its own.
function fixes_all(layer::Layer)
    isempty(layer.positional) && isempty(layer.named) || return false
    return _fixes_all(layer.transformation, layer)
end
function _fixes_all(_, layer::Layer)
    plottype = drawn_plottype(layer)
    plottype === nothing && return false
    visuals = filter(step -> step isa Visual, steps(layer.transformation))
    places = sum(v -> length(v.arguments), visuals; init = 0)
    names = Set(k for v in visuals for k in keys(v.fixed))
    places + length(names) > 0 || return false
    forms = signatures(plottype)
    forms === nothing && return true
    return any(form -> length(form) == places + length(names) && issubset(names, form[places+1:end]), forms)
end
inherit(header::Layer, line::Layers) = Layers([inherit(header, layer) for layer in line.layers])
inherit(header::Layer, line::Apply) = inherit(header, Layer(; transformation = line))
inherit(::Layer, line::Result) = drawable(line)

# The steps of a layer's transformation, in the order they apply.
steps(transformation::ComposedFunction) = [steps(transformation.inner); steps(transformation.outer)]
steps(transformation) = transformation === identity ? Any[] : Any[transformation]

# Default evaluation hook for an `Analysis`. Downstream packages may specialize this on item
# selections to evaluate analyses as cached workspace computations.
evaluate_analysis(analysis, columns, _) = analysis(columns)

# A layer whose first step is an `apply`: its result over the layer's rows, drawn by the steps after
# it. `items` are the items whose ids the rows' table holds. The result takes the rows inside the
# limits of the x and y scales in `axes`, and their settings, such as the function `log10` of a
# logarithmic axis. A layer with several values of y draws them as one y. Other layers stay as they
# are.
resolve(::Union{Nothing,Bool}, _, _, _=nothing) = nothing
resolve(layer::Layer, items, axes, points=nothing) = _resolve(drawable(layer), items, axes, points)
# The layers of a shape with units have nothing to compute.
_resolve(layers::Layers, _, _, _) = layers
function _resolve(layer::Layer, items, axes, points)
    split = split_y_scales(layer, items, axes, points)
    split === nothing || return split
    named = Pair{Symbol,Any}[role => value for (role, value) in pairs(layer.named)]
    found = steps(layer.transformation)
    computes(step) = step isa Apply
    if !any(computes, found)
        layer.data isa Columns || return layer
        table, positional, named = one_y(layer.data.columns, layer.positional, named)
        stacked = mapping(positional...; named...)
        return Layer(layer.transformation, Columns(table), stacked.positional, stacked.named)
    end
    computes(first(found)) ||
        error("An apply takes the rows of its line before any visual, as in `apply(:x => mean) * visual(VLines)`")
    layer.data isa Columns || error("An apply needs rows: data and a mapping, such as data(rows) * mapping(:x, :y)")
    analysis = Analysis(first(found), layer.positional, named, axes, points, layer.data.form)
    result = points === nothing ? analysis(layer.data.columns) :
        evaluate_analysis(analysis, layer.data.columns, items)
    after = found[2:end]
    isempty(after) && return result
    ## A later apply, as in `apply(:answer => length => :count) * apply(:count => share)`, computes on
    ## the result of the earlier one.
    rest = result * Layer(; transformation=foldl(⨟, after))
    return computes(first(after)) ? resolve(rest, items, axes) : rest
end

function split_y_scales(layer::Layer, items, axes, points)
    roles = get(axes, :yroles, ())
    isempty(roles) && return nothing
    length(layer.positional) >= 2 || return nothing
    ys = layer.positional[2] isa AbstractVector ? layer.positional[2] : [layer.positional[2]]
    length(roles) == length(ys) || return nothing
    primary = get(axes, :y, (;))
    effective(role) = merge(primary, get(axes, role, (;)))
    assigned = [effective(role) == primary ? :y : role for role in roles]
    all(==(:y), assigned) && return nothing
    parts = Pair{Symbol,Any}[]
    for role in unique(assigned)
        take = findall(==(role), assigned)
        positional = copy(layer.positional)
        positional[2] = length(ys) > 1 ? ys[take] : only(ys)
        piece = Layer(; layer.transformation, layer.data, positional, layer.named)
        settings = (; x=get(axes, :x, (;)), y=effective(role))
        push!(parts, role => resolve(piece, items, settings, points))
    end
    return YScaleLayers(parts)
end

Base.:+(a::YScaleLayers, b::YScaleLayers) = YScaleLayers([a.layers; b.layers])
Base.:+(a::YScaleLayers, b::Union{AbstractAlgebraic,Result}) = YScaleLayers([a.layers; :y => b])
Base.:+(a::Union{AbstractAlgebraic,Result}, b::YScaleLayers) = YScaleLayers([:y => a; b.layers])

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
    table, positional, named = one_y(columns, analysis.positional, analysis.named)
    return Tables.columntable(table), positional, named
end

# The result of the analysis over the points of `columns`.
function (analysis::Analysis)(columns)::Result
    table, positional, named = taken(analysis, columns)
    return Result(analysis.step, Tables.columntable(table), positional, named; axes=analysis.axes, form=analysis.form)
end

# The title of a value of `mapping`: the title after `=>`, as in `:I => "V > 0"` and
# `:I => abs => "V < 0"`, or the column's name.
title(value::Binned) = title(value.selector)
title(value) = !(value isa Pair) ? string(column(value)) : last(value) isa AbstractString ? last(value) :
    last(value) isa Pair && last(last(value)) isa AbstractString ? last(last(value)) : string(column(value))

# The points of a layer with several values of y, as `y` and `y2` give, as points of one y: a row
# for each point and each value, with the value in the column `y` and its title in the column
# `ydims`, which the roles that `ydims()` maps take, in the order of the values and without a title
# in the legend. A layer with one y stays as it is.
function one_y(table, positional::Vector, named::Vector)
    length(positional) == 2 && positional[2] isa AbstractVector || return table, positional, named
    columns = Tables.columntable(table)
    ys = positional[2]
    repeated = [name => reduce(vcat, [columns[name] for _ in ys]) for name in keys(columns)]
    count = length(first(columns))
    stacked = (; repeated..., y=reduce(vcat, [category.(Ref(v), columns[column(v)]) for v in ys]),
        ydims=reduce(vcat, [fill(title(v), count) for v in ys]))
    order = unique(title.(ys))
    named = [role => (column(value) isa DimsSelector ? binned(:ydims; by = order) => "" : value) for (role, value) in named]
    return stacked, [positional[1], :y => ""], named
end
resolve(layers::Layers, items, axes, points=nothing) = foldl(+, (resolve(layer, items, axes, points) for layer in layers.layers))

# A line that reads the columns of a result: `table` holds the columns the line's mapping reads, one
# row for each row of the result, and the line takes the roles of the result's columns, such as
# `color`, so that it shares their legend entries. A line without arguments by place takes those of
# the result, which its own arguments replace, as with the header of a plot.
function over_result(result::Result, table, layer)
    places = getfield(result, :positional)
    with_places(l) = isempty(l.positional) && !fixes_all(l) ? Layer(l.transformation, l.data, places, l.named, !isempty(places)) : l
    layer = layer isa Layers ? Layers(map(with_places, layer.layers)) : with_places(layer)
    return data(merge(getfield(result, :table), table)) * mapping(; getfield(result, :named)...) * layer
end

# A result without a visual draws its rows as points.
drawable(result::Result) = result * visual(Scatter)
drawable(layer::Layer) = _drawable(layer, fixed_shape(layer))
drawable(layers::Layers) = Layers(reduce(vcat, (_layers(drawable(layer)) for layer in layers.layers); init = Layer[]))
# A layer that fixes all its arguments draws its shape, which `PlacedMark` places when a coordinate
# is in pixels, relative to the panel or scaled.
_drawable(layer::Layer, ::Nothing) = place_arguments(layer)
_drawable(layer::Layer, shape) = any(_placed, primitives(shape)) ? mark_layers(shape) : place_arguments(layer)
_layers(layer::Layer) = Layer[layer]
_layers(layers::Layers) = layers.layers
drawable(layers::YScaleLayers) = reduce(+, [drawable(layer) for (_, layer) in layers.layers])
drawable(layers) = layers

Base.:+(a::Result, b::Union{Result,AbstractAlgebraic}) = drawable(a) + drawable(b)
Base.:+(a::AbstractAlgebraic, b::Result) = a + drawable(b)

figure(result::Result, args...; options...) = figure(drawable(result), args...; options...)
spec(result::Result, args...; options...) = spec(drawable(result), args...; options...)
