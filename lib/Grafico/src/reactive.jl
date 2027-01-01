# Observable inputs remain ordinary Observables. Compilation is scoped to a
# panel; display attributes are passed to Makie without recompiling analyses.

# Whether `x` holds an Observable. For tuples and named tuples, Julia knows the answer from their types, so
# `mapping` and `data` return either a `Layer` or an `Observable`, which it can infer.
_hasobs(x) = false
_hasobs(::Makie.Observable) = true
_hasobs(x::Tuple) = any(_hasobs, x)
_hasobs(x::NamedTuple) = any(_hasobs, values(x))
_hasobs(x::Pair) = _hasobs(first(x)) || _hasobs(last(x))
_hasobs(x::InputLine) = _hasobs(x.layer)
_hasobs(x::Graphic) = !isempty(_sources(x))

# The value that `x` holds now, inside tuples, named tuples and pairs too. One method takes a value of any
# type, such as a setting read from a `Dict{Symbol,Any}`, so Julia calls it directly.
function _unobserve(@nospecialize(x))
    x isa Makie.Observable && return _unobserve(x[])
    x isa Union{Tuple,NamedTuple} && return map(_unobserve, x)
    x isa Pair && return _unobserve(first(x)) => _unobserve(last(x))
    return x
end

# The Observables that `x` holds, each once, in the order the walk meets them. The walk compiles once
# for the values of any type that a plot holds.
function _sources!(out::Vector{Makie.Observable}, @nospecialize(x))
    if x isa Makie.Observable
        any(y -> y === x, out) || push!(out, x)
    elseif x isa Union{Tuple,NamedTuple}
        for value in x
            _sources!(out, value)
        end
    elseif x isa Pair
        _sources!(out, first(x))
        _sources!(out, last(x))
    elseif x isa InputLine
        _sources!(out, x.layer)
    elseif x isa Graphic
        for cell in x.cells
            _sources!(out, last(cell))
        end
        for line in x.lines
            _sources!(out, line.layers)
        end
        for step in x.axes
            haskey(step, :points) && _sources!(out, step.points)
        end
    end
    return out
end
_sources(@nospecialize(x)) = _sources!(Makie.Observable[], x)

# Keep the operation and its operands, rather than closing over Observable
# containers and reading them again in the callback. Besides avoiding hidden
# reads, this lets exporters stage the existing grammar without a second AST.
struct _ReactiveReference
    index::Int
end

_reactive_template(x, sources) = x
_reactive_template(x::Makie.Observable, sources) =
    _ReactiveReference(only(findall(source -> source === x, sources)))
_reactive_template(x::Union{Tuple,NamedTuple}, sources) =
    map(value -> _reactive_template(value, sources), x)
_reactive_template(x::Pair, sources) =
    _reactive_template(first(x), sources) => _reactive_template(last(x), sources)

_reactive_value(x, values) = x
_reactive_value(x::_ReactiveReference, values) = values[x.index]
_reactive_value(x::Union{Tuple,NamedTuple}, values) =
    map(value -> _reactive_value(value, values), x)
_reactive_value(x::Pair, values) =
    _reactive_value(first(x), values) => _reactive_value(last(x), values)

struct _ReactiveCall{F,A,K}
    operation::F
    positional::A
    named::K
end

function (call::_ReactiveCall)(values...)
    call.operation(_reactive_value(call.positional, values)...;
                   _reactive_value(call.named, values)...)
end

function _lift_call(f, args...; kwargs...)
    named = (; kwargs...)
    sources = _sources((args, named))
    isempty(sources) && return f(args...; kwargs...)
    call = _ReactiveCall(f, _reactive_template(args, sources),
                        _reactive_template(named, sources))
    Makie.lift(call, sources...)
end

data(x::Makie.Observable) = Makie.lift(data,x)

const ObservablePlot = Makie.Observable{<:ComposablePlot}
const ReactiveOperand = Union{PlotSpecObject,PlotModifier,Apply}
(header::ObservablePlot)(items...) = _lift_call((value,lines...) -> value(lines...),header,items...)

for op in (:+, :*)
    @eval begin
        Base.$op(a::ObservablePlot,b::ObservablePlot) = Makie.lift(Base.$op,a,b)
        Base.$op(a::ObservablePlot,b::ReactiveOperand) = _lift_call(Base.$op,a,b)
        Base.$op(a::ReactiveOperand,b::ObservablePlot) = _lift_call(Base.$op,a,b)
    end
end

resolve(x::ObservablePlot,items,axes,points=nothing) =
    _lift_call(resolve,x,items,axes,points)
inherit(a::ObservablePlot,b::ObservablePlot) = Makie.lift(inherit,a,b)
inherit(a::ObservablePlot,b) = _lift_call(inherit,a,b)
inherit(a::Layer,b::ObservablePlot) = _lift_call(inherit,a,b)

_snapshot(x) = x
_snapshot(x::Makie.Observable) = _snapshot(x[])
_snapshot(x::InputLine) = InputLine(_snapshot(x.layer), x.result)
_snapshot(x::Graphic) = Accessors.setproperties(map_layers(_snapshot, x), axes =
    NamedTuple[(; (key => (key === :points ? _unobserve(value) : value) for (key,value) in pairs(step))...) for step in x.axes])

spec(x::Makie.Observable,args...;kwargs...) = spec(_snapshot(x),args...;kwargs...)
spec(x::Makie.GridLayoutSpec,args...;kwargs...) = x

_semantic_visual(kwargs) = any(key -> haskey(kwargs,key) && _hasobs(kwargs[key]),(:direction,:orientation))
function _reactive_visual(f,kwargs)
    named=(;kwargs...)
    sources=_sources((get(named,:direction,nothing),get(named,:orientation,nothing)))
    Makie.lift(sources...) do _...
        f(; (key => (key in (:direction,:orientation) ? _unobserve(value) : value) for (key,value) in pairs(named))...)
    end
end
visual(type::Makie.Observable;kwargs...) = Makie.lift(t -> visual(t;kwargs...),type)

# SpecApi's diff updater accepts values, not new Observable inputs. A private
# Makie recipe keeps those connections on the native child across data updates.
Makie.@recipe_internal LiveEntry (entry,) begin
    inspector_label = Makie.automatic
    inspectable = true
    visible = true
end

Makie.convert_arguments(::Type{<:LiveEntry},entry::Entry) = (entry,)

function _same_entry_inputs(a::Entry,b::Entry)
    a.plottype === b.plottype || return false
    length(a.positional) == length(b.positional) || return false
    all(typeof(x) === typeof(y) for (x,y) in zip(a.positional,b.positional)) || return false
    Set(keys(a.named)) == Set(keys(b.named)) || return false
    all(keys(a.named)) do key
        x,y=a.named[key],b.named[key]
        (x isa Makie.Observable || y isa Makie.Observable) ? x === y : typeof(x) === typeof(y)
    end
end

function Makie.plot!(wrapper::LiveEntry)
    child=Ref{Any}(nothing)
    previous=Ref{Union{Nothing,Entry}}(nothing)
    source=Makie.ComputePipeline.get_observable!(wrapper.entry;use_deepcopy=false)
    Makie.on(wrapper,source;update=true) do entry
        if previous[] !== nothing && _same_entry_inputs(previous[],entry)
            attributes=(key=>value for (key,value) in pairs(entry.named) if !(value isa Makie.Observable))
            Makie.update!(child[],entry.positional...;attributes...)
        else
            if child[] !== nothing
                Makie.delete!(Makie.parent_scene(wrapper),child[])
                filter!(p -> p !== child[],wrapper.plots)
            end
            native=entry.plottype(Tuple(entry.positional),Dict{Symbol,Any}(pairs(entry.named)))
            c = Makie.plot!(wrapper,native)
            lbl = wrapper.inspector_label[]
            lbl === Makie.automatic || (c.inspector_label = lbl)
            c.inspectable = wrapper.inspectable[]
            c.visible = wrapper.visible[]
            child[] = c
        end
        previous[]=entry
    end
    insp_obs = Makie.ComputePipeline.get_observable!(wrapper.inspector_label; use_deepcopy=false)
    Makie.on(wrapper, insp_obs) do fn
        fn === Makie.automatic && return
        c = child[]
        c === nothing || (c.inspector_label = fn)
    end
    vis_obs = Makie.ComputePipeline.get_observable!(wrapper.inspectable; use_deepcopy=false)
    Makie.on(wrapper, vis_obs) do flag
        c = child[]
        c === nothing || (c.inspectable = flag)
    end
    vis_show_obs = Makie.ComputePipeline.get_observable!(wrapper.visible; use_deepcopy=false)
    Makie.on(wrapper, vis_show_obs) do flag
        c = child[]
        c === nothing || (c.visible = flag)
    end
    wrapper
end

_entry_argument(value) = value

function _entry_spec(entry)::Makie.PlotSpec
    entry = Entry(entry.plottype, map(_entry_argument, entry.positional),
                  Dict{Symbol,Any}(k => _entry_argument(v) for (k, v) in pairs(entry.named)))
    if any(value -> value isa Makie.Observable,values(entry.named))
        Makie.PlotSpec(LiveEntry,entry)
    else
        Makie.PlotSpec(entry.plottype,entry.positional...;pairs(entry.named)...)
    end
end

# Keep the source of each axis connection inspectable. SpecApi owns observer
# replacement and cleanup; exporters can identify axis effects explicitly.
struct _AxisBinding{O} <: Function
    key::Symbol
    source::O
end
function (binding::_AxisBinding)(axis)
    Makie.on(binding.source; update = true) do value
        setproperty!(axis, binding.key, value)
    end
end

function _axis_obs(value)
    value isa Makie.Observable && return value
    sources = _sources(value)
    template = _reactive_template(value, sources)
    out = Makie.Observable{Any}(_unobserve(value))
    Makie.onany(sources...) do vals...
        out[] = _reactive_value(template, vals)
    end
    return out
end

# Coordinate display settings may contain Observables inside a tuple of limits.
# The attributes that the settings of a plot give each drawn axis, which a theme leaves as they are.
const AXIS_ATTRIBUTES = WeakKeyDict{Any,Set{Symbol}}()

# The hook that keeps them when the axis is drawn.
struct GivenAttributes <: Function
    names::Set{Symbol}
end
(given::GivenAttributes)(axis) = (AXIS_ATTRIBUTES[axis] = given.names; nothing)

function keep_attributes!(block::Makie.BlockSpec)
    filter!(hook -> !(hook isa GivenAttributes), block.then_funcs)
    block.then(GivenAttributes(Set(keys(block.kwargs))))
    return block
end

function _axis_spec(axis,plots)
    kw = Dict{Symbol, Any}()
    for (key, value) in pairs(axis.attributes)
        kw[key] = _unobserve(value)
    end
    plot_vec = plots isa Vector{Makie.PlotSpec} ? plots : Makie.PlotSpec[p for p in plots]
    block = Makie.BlockSpec(nameof(axis.type), kw, plot_vec)
    for (key, value) in pairs(axis.attributes)
        _hasobs(value) || continue
        block.then(_AxisBinding(key, _axis_obs(value)))
    end
    return keep_attributes!(block)
end

# Makie keeps disconnected blocks for reuse, but removes them from Figure.content.
# Register reused blocks again so the returned Figure describes its visible panels.
function _restore_block!(block)
    block.parent isa Figure && Makie.register_in_figure!(block.parent,block)
    nothing
end
function _restore_blocks!(grid::Makie.GridLayoutSpec)
    for (_,child) in grid.content
        child isa Makie.BlockSpec ? child.then(_restore_block!) : _restore_blocks!(child)
    end
    grid
end

mutable struct _CompiledPlot
    specification::Makie.Observable{Makie.GridLayoutSpec}
    observers::Vector{Makie.ObserverFunction}
    children::Vector{_CompiledPlot}
    forwarding::Vector{Makie.ObserverFunction}
    declaration::Any
    axes::Vector{WeakRef}
    blocks::Vector{WeakRef}
    figure::WeakRef
    state::Any
end

function _CompiledPlot(specification; declaration = nothing, state = nothing)
    node = _CompiledPlot(Makie.Observable{Makie.GridLayoutSpec}(specification),
        Makie.ObserverFunction[], _CompiledPlot[], Makie.ObserverFunction[],
        declaration, WeakRef[], WeakRef[], WeakRef(nothing), state)
    finalizer(_finalize_compilation!,node)
    node
end

_dispose_state!(::Nothing) = nothing

# Scene mutation belongs to explicit replacement while the figure is alive.
# Native Makie scenes release their own resources. In particular, a finalizer
# must not relayout text after FreeType has finalized its fonts at process exit.
function _finalize_compilation!(node::_CompiledPlot)
    foreach(Makie.off,node.observers)
    foreach(Makie.off,node.forwarding)
    empty!(node.observers); empty!(node.forwarding)
    nothing
end

function _dispose!(node::_CompiledPlot)
    _dispose_state!(node.state)
    node.state = nothing
    foreach(Makie.off,node.observers)
    foreach(Makie.off,node.forwarding)
    foreach(_dispose!,node.children)
    empty!(node.observers); empty!(node.forwarding); empty!(node.children)
    nothing
end

_inherit_compiled_state!(replacement, current) = nothing

_compile_plot(plot,args...;kwargs...) = _compile_plain_plot(plot,args...;kwargs...)

function _compile_plain_plot(plot,args...;kwargs...)
    node = _CompiledPlot(_restore_blocks!(spec(_snapshot(plot),_unobserve(args)...;kwargs...)); declaration = plot)
    _remember_axes!(node, node.specification[])
    weak = WeakRef(node)
    for source in _sources(takes_input(plot) ? (plot,args) : plot)
        push!(node.observers,Makie.on(source) do _
            current=weak.value
            current === nothing && return
            current.specification[] = _remember_axes!(current,
                _restore_blocks!(spec(_snapshot(plot),_unobserve(args)...;kwargs...)))
        end)
    end
    node
end

# Whether a new value of a figure's plot sets the figure's theme. A plot between two others in a
# morph keeps the theme of the figure, so that its axes stay as they were.
_restyles_figure(value) = true

function _compile_plot(source::Makie.Observable,args...;kwargs...)
    child = _compile_plot(source[],args...;kwargs...)
    node = _CompiledPlot(child.specification[]; declaration = source)
    weak = WeakRef(node)
    push!(node.children,child)
    forward(child) = Makie.on(child.specification) do value
        current=weak.value
        current === nothing || (current.specification[]=value)
    end
    push!(node.forwarding,forward(child))
    push!(node.observers,Makie.on(source) do value
        current=weak.value
        current === nothing && return
        if length(current.children) == 1 && _update_compiled_state!(only(current.children), value)
            return
        end
        replacement = _compile_plot(value,args...;kwargs...)
        _inherit_compiled_state!(replacement, current)
        foreach(Makie.off,current.forwarding)
        foreach(_dispose!,current.children)
        _set_figure!(replacement, current.figure.value)
        current.children = [replacement]
        current.forwarding = [forward(replacement)]
        current.specification[] = replacement.specification[]
        _render_compilation!(replacement)
        fig = current.figure.value
        if fig !== nothing && _restyles_figure(value)
            th = value isa Graphic ? value.theme : nothing
            if th !== nothing || (haskey(fig.attributes, :_grafico_themed) && fig.attributes[:_grafico_themed][])
                leg = _theme_legend_settings(th)
                _apply_figure_theme!(fig, th; legend_overrides = leg)
            end
        end
    end)
    node
end

_compile_plot(plot::Graphic,args...;kwargs...) =
    is_grid(plot) ? _compile_grid(plot,args...;kwargs...) : _compile_plain_plot(plot,args...;kwargs...)

function _compile_grid(plot::Graphic,args...;layout=(;),kwargs...)
    settings = grid_settings(plot, layout)
    build_children() = [_compile_plot(child,args...;kwargs...) for (_,child) in plot.cells]
    children = plot.theme === nothing ? build_children() : Makie.with_theme(build_children, makie_theme(plot.theme))
    function assemble(nodes, changed = nothing)
        # Reserve unchanged native panels before SpecAPI matches a changing
        # child's new panels. Otherwise an identical new plot can take a sibling's
        # axis from the shared reuse cache.
        order = changed === nothing ? collect(eachindex(nodes)) :
            [filter(i -> i != changed,collect(eachindex(nodes))); changed]
        make_grid() = grid_spec(plot, [first(plot.cells[i]) => nodes[i].specification[] for i in order], settings)
        plot.theme === nothing ? make_grid() : Makie.with_theme(make_grid, makie_theme(plot.theme))
    end
    node = _CompiledPlot(assemble(children); declaration = plot)
    node.children=children
    weak=WeakRef(node)
    for source in _sources(settings)
        push!(node.observers, Makie.on(source) do _
            current = weak.value
            current === nothing || (current.specification[] = assemble(current.children))
        end)
    end
    for (index,child) in enumerate(children)
        push!(node.forwarding,Makie.on(child.specification) do _
            current=weak.value
            current === nothing || (current.specification[]=assemble(current.children,index))
        end)
    end
    node
end

# SpecAPI retains unused grids for reuse. Detach those owned grids before it
# shrinks their parent; stale column spans otherwise break reverse layout seeks.
function _update_native_layout!(layout, specification, reusable, current)
    _with_chart_layouts(reusable) do
        for (_, (child, _)) in reusable
            child isa Makie.GridLayout || continue
            content = child.layoutobservables.gridcontent[]
            (content === nothing || content.parent === nothing) && continue
            content.parent.block_updates = true
            Makie.GridLayoutBase.remove_from_gridlayout!(content)
        end
        # A legend that shows the same entries as a drawn one takes the entries of its spec, which
        # the drawn legend holds, so that Makie draws the legend again only when they change.
        drawn = [(hook.content, old_spec.kwargs[:entrygroups]) for ((_, _, old_spec), (block, _)) in current
            if block isa Makie.Legend && old_spec isa Makie.BlockSpec for hook in old_spec.then_funcs if hook isa _LegendBindHook]
        _foreach_legend_spec(specification) do child_spec, hook
            same = [entries for (content, entries) in drawn if isequal(content, hook.content)]
            length(same) == 1 && (child_spec.kwargs[:entrygroups] = only(same))
        end
        drawn_before = Any[first(drawn_block) for (_, drawn_block) in reusable]
        parent = Makie.GridLayoutBase.top_parent(layout)
        blocks_before = copy(_blocks(parent))
        try
            Makie.update_gridlayout!(layout, specification, reusable, current)
        catch
            ## Makie forgets the block or the grid that it was making or changing when the error came, which would
            ## then stay in the figure on top of what the next drawing adds. A broken axis there would also make
            ## each later drawing fail. The blocks that Makie had finished can be reused.
            append!(reusable, current)
            is_known(part) = any(((_, (other, _)),) -> other === part, reusable)
            for part in [drawn_before; setdiff(_blocks(parent), blocks_before)]
                part isa Makie.Block && !is_known(part) && delete!(part)
            end
            foreach(Makie.GridLayoutBase.remove_from_gridlayout!, filter(content -> content.content isa Makie.GridLayout && !is_known(content.content), layout.content))
            rethrow()
        end
        for ((_, _, child_spec), (block, plots)) in current
            child_spec isa Makie.BlockSpec || continue
            (block isa Axis || block isa Axis3) || continue
            ## Makie has just drawn the plots of a new axis, and `_AxisPlots` draws each change of them.
            if !any(((_, f),) -> f isa _AxisPlots, plots.listeners)
                empty!(plots.listeners)
                Makie.on(_AxisPlots(block.scene, [spec => plot for (spec, plot) in zip(plots[], block.scene.plots)]), block.scene, plots)
            end
            # Makie sets the limits before it swaps the plots, and does not fit the axis to the new
            # plots: without this, the end of a morph keeps the limits of the plots before it.
            # TODO: this also undoes a zoom by the reader whenever the figure changes.
            Makie.reset_limits!(block)
            for fn in child_spec.then_funcs
                fn isa _InspectorHook && fn(block)
            end
        end
        for ((_, _, child_spec), (block, _)) in current
            child_spec isa Makie.BlockSpec || continue
            block isa Makie.Legend || continue
            for fn in child_spec.then_funcs
                fn isa _LegendBindHook && fn(block)
            end
        end
    end
end

# The blocks of the parent of a layout. A layout can also stand in a `Scene`, which has no list of its blocks.
_blocks(figure::Figure) = figure.content
_blocks(::Any) = Any[]

# Draws the plot specs of an axis, in place of the code of Makie that does so. `drawn` holds each spec
# that the axis shows next to its plot in `scene`. A drawn plot takes a new spec if both have the same
# attributes and arguments, with values of the same types, and any other spec gets a new plot: Makie
# fixes the types when it draws a plot, so a line with one color fails to take one color for each point
# (Makie 0.24). The plots of `scene` stay in the order of the specs, which the hooks of the axis need.
struct _AxisPlots <: Function
    scene::Makie.Scene
    drawn::Vector{Pair{Makie.PlotSpec,Makie.Plot}}
end
function ((; scene, drawn)::_AxisPlots)(specs)
    left = copy(drawn)
    empty!(drawn)
    for spec in specs
        ## Makie counts at least 1 for each attribute or argument that only one of the two specs has, 100
        ## for a value of another type, and less than 1 for all other changes together.
        scores = [old.type === spec.type ? Makie.distance_score(old, spec, nothing; maxscore = 1) : Inf for (old, _) in left]
        if any(<(1), scores)
            old, plot = popat!(left, argmin(scores))
            Makie.update_plot!(plot, old, spec)
        else
            plot = Makie.to_plot_object(spec)
            Makie.connect_plot!(scene, plot)
            push!(scene.plots, plot)
            Makie.push_without_add!(scene, plot)
        end
        push!(drawn, spec => plot)
    end
    foreach(((_, plot),) -> delete!(scene, plot), left)
    plots = map(last, drawn)
    scene.plots[:] = [plots; filter(∉(plots), scene.plots)]
    return nothing
end

# Calls `f(spec, hook)` for each legend of `grid` and of the grids inside it.
function _foreach_legend_spec(f, grid::Makie.GridLayoutSpec)
    for (_, child) in grid.content
        child isa Makie.GridLayoutSpec && _foreach_legend_spec(f, child)
        child isa Makie.BlockSpec && child.type === :Legend || continue
        for hook in child.then_funcs
            hook isa _LegendBindHook && f(child, hook)
        end
    end
end

function _connect_native_layout!(figure, specification)
    entries = Pair{Makie.LayoutableKey,Tuple{Makie.Layoutable,Makie.Observable{Vector{Makie.PlotSpec}}}}[]
    current = copy(entries)
    layout = Makie.get_layout!(figure[1, 1])
    Makie.on(figure.scene, specification; update = true) do value
        _update_native_layout!(layout, _resolve_cycled!(value, figure.scene), entries, current)
    end
    nothing
end

# `spec` with each palette index of its plots, such as `color = Cycled(4)`, replaced by the value of
# the palette of `scene`. Makie reads a palette index only in a plot that it creates with its cycle
# on, and Grafico turns the cycle off where no index is given; a plot that the figure updates keeps
# the cycle it was created with, so an index given later, as at the end of a morph, is resolved here.
_resolve_cycled!(spec, scene) = spec
function _resolve_cycled!(grid::Makie.GridLayoutSpec, scene)
    foreach(((_, child),) -> _resolve_cycled!(child, scene), grid.content)
    return grid
end
function _resolve_cycled!(block::Makie.BlockSpec, scene)
    foreach(plot -> _resolve_cycled!(plot, scene), block.plots)
    return block
end
function _resolve_cycled!(plot::Makie.PlotSpec, scene)
    given = [key for (key, value) in plot.kwargs if value isa Makie.Cycled]
    ## An index that can change, in an Observable, needs Makie's cycle, which then stays on.
    live = any(value -> value isa Makie.Observable && Makie.Cycled <: eltype(value), values(plot.kwargs))
    (isempty(given) || live || haskey(plot.kwargs, :cycle)) && return plot
    cycle = Makie.convert_attribute(Makie.to_value(Makie.lookup_default(Makie.plottype(plot), nothing, :cycle)),
        Makie.key"cycle"())
    cycle === nothing && return plot
    for key in given
        plot.kwargs[key] = Makie.get_cycle_attribute(scene.theme[:palette], key, plot.kwargs[key].i, cycle)
    end
    plot.kwargs[:cycle] = nothing
    return plot
end

"""
    Figure(plot, [input]; settings...) -> Makie.Figure

Draw a Grafico plot in a new Makie figure:

```julia
fig = Figure(plot; size = (700, 450))
```

A plot displays without this call. Make the figure yourself to keep hold of it, for example to animate it
with `to(fig => next_plot)`, to edit it, or to add a block of Makie. When an `Observable` in the plot
changes, the figure changes too.

`plot` can be an `Observable` that holds a plot. The figure then shows each plot that you set in it, and
the edits of the plot editor set it too. To animate the figure, make an Observable that can hold any plot,
because an animation also sets the states between two plots:

```julia
shown = Observable{Grafico.ComposablePlot}(plot)
fig = Figure(shown)
shown[] = other_plot
```

A grid needs `Graphic`, as in `Figure(Graphic([a b]))`.

A plot that `@plot` writes without `data(...)` reads the paths, such as `:data.V`, from `input`. The settings
`axis`, `legend`, `colorbar`, `facet` and `layout` replace those of the plot. The others, such as `size`, are
settings of Makie's `Figure`.
"""
function Makie.Figure(plot::Union{ComposablePlot,ObservablePlot}, input...; settings...)
    plot isa Result && return Figure(drawable(plot), input...; settings...)
    drawn = Makie.to_value(plot)
    of_plot = (; (key => value for (key, value) in pairs(settings) if key in PLOT_SETTINGS)...)
    of_figure = (; (key => value for (key, value) in pairs(settings) if !(key in PLOT_SETTINGS))...)
    draw() = _reactive_figure(plot, input, of_figure, of_plot)
    ## The theme builds the figure, so that settings read only when Makie builds a figure or block, such
    ## as `size` or the camera of an `Axis3`, take effect.
    theme = drawn isa Graphic ? drawn.theme : nothing
    return theme === nothing ? draw() : Makie.with_theme(draw, makie_theme(theme))
end
const PLOT_SETTINGS = (:axis, :legend, :colorbar, :facet, :layout)

# The figure of `plot`, drawn over `args`, the input of the plot if it takes one.
function _reactive_figure(plot, args, figure_settings, plot_settings)
    ## An Observable that can hold any plot is the plot of the figure itself, so that edits set it. One of
    ## layers, such as `data(observable) * mapping(:x, :y)`, follows its parts, and edits must not set it.
    contents = plot isa Makie.Observable && Graphic <: eltype(plot) ? plot : Makie.Observable{Any}(plot)
    compiled = _compile_plot(contents, args...; plot_settings...)
    fig = Figure(; figure_settings...)
    fig.attributes[:_grafico_compilation] = compiled
    ## The input of `Figure(plot, input)`, such as the items of a workspace, for `graphic_input`.
    isempty(args) || (fig.attributes[:_grafico_input] = first(args))
    _set_figure!(compiled, fig)
    FIGURES[fig.scene] = WeakRef(compiled)
    _connect_native_layout!(fig, compiled.specification)
    _render_compilation!(compiled)
    # Keep the compilation with its output; input observers hold only WeakRefs.
    # Dropping the figure then allows the entire graph and its observers to die.
    Makie.on(compiled.specification) do _
        GC.@preserve compiled nothing
    end
    if plot isa Makie.Observable && plot[] isa Graphic && plot[].theme !== nothing
        _apply_figure_theme!(fig, plot[].theme; legend_overrides = _theme_legend_settings(plot[].theme))
    end
    ## A window finds the editor in the attributes of the figure.
    editor(fig)
    fig
end

child_spec(::Nothing,args...;kwargs...) = S.GridLayout(Pair{Tuple{Int,Int},Any}[];tellwidth=false,tellheight=false)
child_spec(x::Makie.Observable,args...;kwargs...) = child_spec(x[],args...;kwargs...)
spec(::Nothing,args...;kwargs...) = child_spec(nothing)
# A matrix or vector of plots is a grid.
spec(plots::AbstractVecOrMat,args...;kwargs...) = spec(Graphic(plots),args...;kwargs...)
_compile_plot(plots::AbstractVecOrMat,args...;kwargs...) = _compile_plot(Graphic(plots),args...;kwargs...)
