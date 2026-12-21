using Dictionaries: Dictionary, dictionary
using GridLayoutBase: Protrusion, update!
using Makie: Makie, Axis, Axis3, Block, Figure, Fixed, GridLayout, GridPosition, GridSubposition, Label, Mixed, Right, Top, plot!, resize_to_layout!
import Accessors

get_layout(gl::GridLayout) = gl
get_layout(f::Union{Figure, GridPosition}) = f.layout
get_layout(l::Union{Block, GridSubposition}) = get_layout(l.parent)

# Wrap layout updates in an update block to avoid triggering multiple updates
function update(f, fig)
    layout = get_layout(fig)
    block_updates = layout.block_updates
    layout.block_updates = true
    output = f(fig)
    layout.block_updates = block_updates
    block_updates || update!(layout)
    return output
end

function Makie.plot!(fig, d::AbstractDrawable, scales::Scales = _internal_scales(); axis = NamedTuple(), facet = NamedTuple())
    if isa(fig, Union{Axis, Axis3}) && !isempty(axis)
        @warn("Axis got passed, but also axis attributes. Ignoring axis attributes $axis.")
    end
    grid = update(f -> compute_axes_grid(f, d, scales; axis, facet), fig)
    foreach(plot!, grid)
    return grid
end

function Makie.plot(
        d::AbstractDrawable, scales::Scales = _internal_scales();
        axis = NamedTuple(), figure = NamedTuple()
    )
    fig = Figure(; figure...)
    grid = plot!(fig, d, scales; axis)
    return FigureGrid(fig, grid)
end

_kwdict(d::Dictionary{Symbol, Any}, ::Symbol)::Dictionary{Symbol, Any} = copy(d)

function _kwdict(prs, keyword::Symbol)::Dictionary{Symbol, Any}
    err = nothing
    dict = try
        _dict::Dictionary{Symbol, Any} = dictionary(pairs(prs))
    catch _err
        err = _err
    end
    if err !== nothing
        io = IOBuffer()
        Base.showerror(io, err)
        errmsg = String(take!(io))
        throw(ArgumentError("Can't convert value passed via the keyword `$keyword` to a `Dictionary{Symbol,Any}`. If you intended to pass a single-element `NamedTuple`, check that you didn't write `$keyword = (key = value)` as this expression resolves to just `value`. Use either `$keyword = (; key = value)` or `$keyword = (key = value,)`. The invalid value that was passed was:\n\n$(repr(prs))\n\nThe underlying error message was:\n\n$errmsg"))
    end
    return dict
end

"""
    draw(d, scales::Scales = _internal_scales(); [axis, figure, facet, legend, colorbar])

Low-level rendering entry point from AlgebraOfGraphics.jl for drawing an `AbstractDrawable`
(`Layer` or `Layers`) directly to a [`FigureGrid`](@ref). For standard Grafico workflows, use
[`figure`](@ref) or display a [`Graphic`](@ref) directly.

## Figure options

Grafico accepts the following special keywords under the `figure` keyword; remaining attributes are
forwarded to Makie's `Figure` constructor:

- `title`, `subtitle`, `titlesize`, `subtitlesize`, `titlealign`, `titlecolor`, `subtitlecolor`,
  `titlefont`, `subtitlefont`, `titlelineheight`, `subtitlelineheight`
- `footnotes`, `footnotesize`, `footnotefont`, `footnotecolor`, `footnotealign`, `footnotelineheight`

## Facet options

- `linkxaxes`: `automatic`, `:all`, `:colwise`, `:minimal`, `:none`, `true`, or `false`.
- `linkyaxes`: `automatic`, `:all`, `:rowwise`, `:minimal`, `:none`, `true`, or `false`.
- `hidexdecorations`, `hideydecorations`: `automatic`, `true`, or `false`.
- `singlexlabel`, `singleylabel`: `automatic`, `true`, or `false`.

For finer control, use `Grafico.draw!`, [`legend!`](@ref), and [`colorbar!`](@ref).
"""
function draw(
        d::AbstractDrawable, scales::Scales = _internal_scales();
        axis = NamedTuple(), figure = NamedTuple(),
        facet = NamedTuple(), legend = NamedTuple(), colorbar = NamedTuple(), palette = nothing
    )
    check_palette_kw(palette)
    axis = _kwdict(axis, :axis)
    figure = _kwdict(figure, :figure)
    facet = _kwdict(facet, :facet)
    legend = _kwdict(legend, :legend)
    colorbar = _kwdict(colorbar, :colorbar)

    return _draw(d, scales; axis, figure, facet, legend, colorbar)
end

_remove_show_kw(pairs) = filter(((key, value),) -> key !== :show, pairs)

struct FigureSettings
    title
    subtitle
    titlesize::Union{Nothing, Float64}
    subtitlesize::Union{Nothing, Float64}
    titlealign::Union{Nothing, Symbol}
    titlecolor
    subtitlecolor
    titlefont
    subtitlefont
    titlelineheight
    subtitlelineheight
    footnotes::Union{Nothing, Vector{Any}}
    footnotesize::Union{Nothing, Float64}
    footnotefont
    footnotecolor
    footnotealign
    footnotelineheight
end

function figure_settings(;
        title = nothing,
        subtitle = nothing,
        titlefont = nothing,
        subtitlefont = nothing,
        titlecolor = nothing,
        subtitlecolor = nothing,
        titlesize = nothing,
        subtitlesize = nothing,
        titlealign = nothing,
        titlelineheight = nothing,
        subtitlelineheight = nothing,
        footnotes = nothing,
        footnotesize = nothing,
        footnotefont = nothing,
        footnotecolor = nothing,
        footnotealign = nothing,
        footnotelineheight = nothing,
        kwargs...,
    )

    f = FigureSettings(
        title,
        subtitle,
        titlesize,
        subtitlesize,
        titlealign,
        titlecolor,
        subtitlecolor,
        titlefont,
        subtitlefont,
        titlelineheight,
        subtitlelineheight,
        footnotes,
        footnotesize,
        footnotefont,
        footnotecolor,
        footnotealign,
        footnotelineheight,
    )

    return f, kwargs
end

function _draw(
        d::AbstractDrawable, scales::Scales;
        axis, figure, facet, legend, colorbar
    )

    ae = compute_axes_grid(d, scales; axis, facet)
    # `facet_size` was applied inside `compute_axes_grid`; strip it so `_draw(ae)` doesn't reapply.
    if haskey(facet, :size)
        facet = copy(facet)
        delete!(facet, :size)
    end
    return _draw(ae; figure, facet, legend, colorbar)
end

function _draw(ae::Matrix{AxisSpecEntries}; axis = Dictionary{Symbol, Any}(), figure = Dictionary{Symbol, Any}(), facet = Dictionary{Symbol, Any}(), legend = Dictionary{Symbol, Any}(), colorbar = Dictionary{Symbol, Any}(), facet_size_grid::Union{Nothing, NTuple{2, Int}} = nothing)

    facet_size = get(facet, :size, nothing)
    if facet_size !== nothing
        facet = copy(facet)
        delete!(facet, :size)
    end

    # Apply `axis` overrides and/or `facet_size` to the AxisSpecs. This runs for paginated draws
    # (where axis kwargs and facet_size were not yet consumed by `compute_axes_grid`) and for
    # non-paginated with explicit user axis overrides. For non-paginated without overrides, `axis`
    # is empty and `facet_size` is nothing here (already applied in `compute_axes_grid`).
    if !isempty(axis) || facet_size !== nothing
        axis = copy(axis)
        if facet_size !== nothing
            # When called from a `Pagination`, `facet_size_grid` is the max grid size across all
            # pages so trailing pages get the same axis size as full pages.
            n_rows, n_cols = facet_size_grid === nothing ? size(ae) : facet_size_grid
            _apply_facet_size!(axis, facet_size, n_rows, n_cols)
        end

        # merge in axis attributes here because pagination runs `compute_axes_grid`
        # which in the normal `draw` pipeline consumes `axis`
        ae = map(ae) do ase
            Accessors.@set ase.axis.attributes = merge(ase.axis.attributes, axis)
        end
    end

    fs, remaining_figure_kw = figure_settings(; pairs(figure)...)

    _filter_nothings(; kwargs...) = (key => value for (key, value) in kwargs if value !== nothing)

    return update(Figure(; pairs(remaining_figure_kw)...)) do f
        grid = map(x -> AxisEntries(x, f), ae)
        foreach(plot!, grid)

        fg = FigureGrid(f, grid)
        facet!(fg; facet)
        if get(colorbar, :show, true)
            colorbar!(fg; _remove_show_kw(pairs(colorbar))...)
        end
        if get(legend, :show, true)
            legend!(fg; _remove_show_kw(pairs(legend))...)
        end

        base_fontsize = Makie.theme(fg.figure.scene)[:fontsize][]

        halign = fs.titlealign === nothing ? :left : fs.titlealign
        justification = halign

        if fs.subtitle !== nothing
            Label(fg.figure[begin - 1, :], fs.subtitle; tellwidth = false, halign, justification, _filter_nothings(; font = fs.subtitlefont, color = fs.subtitlecolor, fontsize = fs.subtitlesize, lineheight = fs.subtitlelineheight)...)
        end
        if fs.title !== nothing
            Label(fg.figure[begin - 1, :], fs.title; tellwidth = false, fontsize = base_fontsize * 1.15, font = :bold, halign, justification, _filter_nothings(; font = fs.titlefont, color = fs.titlecolor, fontsize = fs.titlesize, lineheight = fs.titlelineheight)...)
        end
        if fs.subtitle !== nothing
            fg.figure.layout.addedrowgaps[1] = Fixed(0)
        end
        if fs.footnotes !== nothing
            fgl = GridLayout(fg.figure[end + 1, :]; halign = :left, _filter_nothings(; halign = fs.footnotealign)...)
            for (i, note) in enumerate(fs.footnotes)
                Label(fgl[i, 1], note; tellwidth = false, halign = :left, justification = :left, fontsize = base_fontsize / 1.15, _filter_nothings(; halign = fs.footnotealign, justification = fs.footnotealign, font = fs.footnotefont, color = fs.footnotecolor, fontsize = fs.footnotesize, lineheight = fs.footnotelineheight)...)
            end
            fgl.addedrowgaps .= Ref(Fixed(0))
        end
        resize_to_layout!(fg)
        return fg
    end
end

# this can be used as a trailing argument to |>
function draw(scales::Scales = _internal_scales(); kwargs...)
    return drawable -> draw(drawable, scales; kwargs...)
end

"""
    draw!(fig, d::AbstractDrawable, scales::Scales = _internal_scales(); [axis, facet])

Draw an `AbstractDrawable` (`Layer` or `Layers`) onto an existing Makie `fig`, grid position, or
axis. For reactive or composed plots, prefer [`figure`](@ref).
"""
function draw!(
        fig, d::AbstractDrawable, scales::Scales = _internal_scales();
        axis = NamedTuple(), facet = NamedTuple(), palette = nothing
    )
    check_palette_kw(palette)
    axis = _kwdict(axis, :axis)
    facet = _kwdict(facet, :facet)
    return _draw!(fig, d, scales; axis, facet)
end

function _draw!(fig, d, scales; axis, facet)
    return update(fig) do f
        ag = plot!(f, d, scales; axis, facet)
        # `facet_size` was consumed by `compute_axes_grid`; strip it so `facet!` doesn't see it.
        if haskey(facet, :size)
            facet = copy(facet)
            delete!(facet, :size)
        end
        facet!(f, ag; facet)
        return ag
    end
end

struct PaletteError <: Exception
    palette
end

check_palette_kw(_::Nothing) = return
check_palette_kw(palette) = throw(PaletteError(palette))

function Base.showerror(io::IO, pe::PaletteError)
    msg = """
    The `palette` keyword for `draw` and `draw!` has been removed in Grafico v0.7. Categorical palettes should now be passed as a scale setting using the `scales` function, and they don't apply per plot keyword, but per scale. Different keywords from different plot objects can share the same scale.

    For example, where before you did `draw(spec; palette = (; color = [:red, :green, :blue])` you would now do `draw(spec, scales(Color = (; palette = [:red, :green, :blue]))`. In many cases, the scale name will be a camel-case variant of the keyword, for example `color => Color` or `markersize => Size` but this depends. To check which channels a plot type, for example `Scatter`, supports, call `Grafico.channel_mapping(Scatter)`. The key passed to `scales` is the channel type without the `Channel` suffix, so `ColorChannel` has the key `Color`.

    The palette passed was `$(pe.palette)`
    """
    return print(io, msg)
end

"""
    draw_to_spec(d, scales = _internal_scales(); [axis, facet])

!!! warning
    Experimental low-level function. Prefer [`spec`](@ref) for compiling Grafico plots to
    `Makie.SpecApi.GridLayout`.

Compile an `AbstractDrawable` into a `Makie.SpecApi.GridLayout` without creating a figure.
See also [`draw`](@ref) and `Grafico.draw!`.
"""
function draw_to_spec(spec, scales = _internal_scales(); facet = (;), axis = (;))
    agrid = compute_axes_grid(spec, scales; axis)

    S = Makie.SpecApi

    axisspecs = map(agrid) do ase
        ax = ase.axis
        axtype = getproperty(S, nameof(ax.type))

        isempty(ase.entries) && return nothing

        plots::Vector{Makie.PlotSpec} = map(ase.entries) do entry
            Makie.PlotSpec(entry.plottype, entry.positional...; pairs(entry.named)...)
        end

        ax.position => axtype(; plots, pairs(ax.attributes)...)
    end

    axisspecs_vec = [x for x in vec(axisspecs) if x !== nothing]

    specs = Pair[]

    append!(specs, axisspecs_vec)

    gridattrs = facet_grid!(specs, axisspecs, first(agrid).categoricalscales; facet)
    wrapattrs = facet_wrap!(specs, axisspecs, first(agrid).categoricalscales; facet)

    gridsize = size(agrid)

    legend = compute_legend(agrid; order = nothing)
    if legend !== nothing
        legendpos = (:, gridsize[2] + 1)
        legendspec = S.Legend(legend...)
        push!(specs, legendpos => legendspec)
    end

    colorbars = compute_colorbars(agrid)
    if !isempty(colorbars)
        push!(
            specs, (:, gridsize[2] + 1 + (legend !== nothing)) => S.GridLayout(
                [
                    S.Colorbar(; colorbar...) for colorbar in colorbars
                ]
            )
        )
    end

    xaxislinks = Vector{Makie.BlockSpec}[]
    yaxislinks = Vector{Makie.BlockSpec}[]

    gridattrs !== nothing && link_axes!(xaxislinks, yaxislinks, axisspecs; gridattrs.linkxaxes, gridattrs.linkyaxes)
    wrapattrs !== nothing && link_axes!(xaxislinks, yaxislinks, axisspecs; wrapattrs.linkxaxes, wrapattrs.linkyaxes)

    return S.GridLayout(
        specs;
        xaxislinks,
        yaxislinks,
    )
end

function link_axes!(xaxislinks::Vector{Vector{Makie.BlockSpec}}, yaxislinks::Vector{Vector{Makie.BlockSpec}}, axisspecs::Matrix; linkxaxes, linkyaxes)
    _link!(v, axes) = push!(v, [a[2] for a in axes if a !== nothing])

    linkxaxes == :all && _link!(xaxislinks, axisspecs)
    linkxaxes == :colwise && foreach(col -> _link!(xaxislinks, col), eachcol(axisspecs))

    linkyaxes == :all && _link!(yaxislinks, axisspecs)
    linkyaxes == :rowwise && foreach(row -> _link!(yaxislinks, row), eachrow(axisspecs))

    return
end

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
    var::Symbol
end

function _connect_span_label!(state::_SpanLabelState, expected::Int, var::Symbol)
    state.connected[] && return nothing
    lbl = state.label[]
    (lbl === nothing || length(state.axes) < expected) && return nothing
    state.connected[] = true
    index, side = var === :x ? (4, :bottom) : (2, :left)
    ref_ax = first(state.axes)
    old = get(_SPAN_LABEL_OBSERVERS, lbl.padding, nothing)
    old === nothing || foreach(Makie.Observables.off, old)
    pad_obs = getproperty(ref_ax, Symbol(var, :labelpadding))
    prots = [protrusionsobservable(ax) for ax in state.axes]
    update_padding(p, xs...) = begin
        protrusion = maximum(x -> getproperty(x, side), xs)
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
    _connect_span_label!(state, hook.expected, hook.var)
    return nothing
end

function (hook::_SpanLabelHook)(lbl::Makie.Label)
    state = get!(_SpanLabelState, hook.states, get_layout(lbl))
    state.label[] = lbl
    _connect_span_label!(state, hook.expected, hook.var)
    return nothing
end

function span_label!(specs::Vector{<:Pair}, channel::AbstractMatrix{<:Union{Nothing, <:Pair}}, var::Symbol)
    axes = collect(nonemptyaxes(channel))
    isempty(axes) && return nothing
    ref_ax = first(axes)
    label_val = Makie.to_value(get(ref_ax.kwargs, Symbol(var, :label), ""))
    (label_val === nothing || label_val == "") && return nothing

    vis_key = Symbol(var, :labelvisible)
    for ax in axes
        ax.kwargs[vis_key] = false
    end

    rows, cols = size(channel)
    edge_specs = var === :x ?
        [channel[rows, j][2] for j in 1:cols if channel[rows, j] !== nothing] :
        [channel[i, 1][2] for i in 1:rows if channel[i, 1] !== nothing]
    isempty(edge_specs) && return nothing

    axdefaults = Makie.block_defaults(Axis, Dict(), nothing)
    color = get(() -> axdefaults[Symbol(var, :labelcolor)], ref_ax.kwargs, Symbol(var, :labelcolor))
    font = get(() -> axdefaults[Symbol(var, :labelfont)], ref_ax.kwargs, Symbol(var, :labelfont))
    fontsize = get(() -> axdefaults[Symbol(var, :labelsize)], ref_ax.kwargs, Symbol(var, :labelsize))
    rotation = var === :x ? 0.0 : π / 2

    lbl_spec = if var === :x
        Makie.SpecApi.Label(; text = label_val, rotation, color, font, fontsize, tellwidth = false)
    else
        Makie.SpecApi.Label(; text = label_val, rotation, color, font, fontsize, tellheight = false)
    end

    hook = _SpanLabelHook(WeakKeyDict{Any, _SpanLabelState}(), length(edge_specs), var)
    for ax in edge_specs
        ax.then(hook)
    end
    lbl_spec.then(hook)

    figpos = var === :x ? (rows, 1:cols, Bottom()) : (1:rows, 1, Left())
    push!(specs, figpos => lbl_spec)
    return lbl_spec
end

span_xlabel!(specs::Vector{<:Pair}, channel::AbstractMatrix{<:Union{Nothing, <:Pair}}) = span_label!(specs, channel, :x)
span_ylabel!(specs::Vector{<:Pair}, channel::AbstractMatrix{<:Union{Nothing, <:Pair}}) = span_label!(specs, channel, :y)

function facet_wrap!(specs::Vector{<:Pair}, channel::AbstractMatrix, categoricalscales; facet)

    scale = extract_single(WrapChannel, categoricalscales)
    isnothing(scale) && return

    # Link axes and hide decorations if appropriate
    facet_opts = (k => v for (k, v) in pairs(facet) if k !== :size)
    attrs = clean_facet_attributes(channel; facet_opts...)
    hideinnerdecorations!(channel; attrs.hidexdecorations, attrs.hideydecorations, wrap = true)

    # add facet labels
    scale.props.legend && panel_labels!(specs, channel, scale)

    # span axis labels if appropriate
    is2d = all(isaxis2d, nonemptyaxes(channel))
    if is2d && attrs.singleylabel && (size(channel, 1) > 1 || !attrs.hideydecorations)
        span_ylabel!(specs, channel)
    end
    if is2d && attrs.singlexlabel && (size(channel, 2) > 1 || !attrs.hidexdecorations)
        span_xlabel!(specs, channel)
    end

    return attrs
end

function facet_grid!(specs::Vector{<:Pair}, channel::AbstractMatrix, categoricalscales; facet)
    row_scale = extract_single(RowChannel, categoricalscales)
    col_scale = extract_single(ColChannel, categoricalscales)
    all(isnothing, (row_scale, col_scale)) && return

    # link axes and hide decorations if appropriate
    facet_opts = (k => v for (k, v) in pairs(facet) if k !== :size)
    attrs = clean_facet_attributes(channel; facet_opts...)
    hideinnerdecorations!(channel; attrs.hidexdecorations, attrs.hideydecorations, wrap = false)

    # span axis labels if appropriate
    is2d = all(isaxis2d, nonemptyaxes(channel))
    if is2d && attrs.singleylabel && (size(channel, 1) > 1 || !attrs.hideydecorations)
        span_ylabel!(specs, channel)
    end
    if is2d && attrs.singlexlabel && (size(channel, 2) > 1 || !attrs.hidexdecorations)
        span_xlabel!(specs, channel)
    end

    if !isnothing(row_scale)
        row_scale.props.legend && row_labels!(specs, channel, row_scale)
    end
    if !isnothing(col_scale)
        col_scale.props.legend && col_labels!(specs, channel, col_scale)
    end
    return attrs
end

function facet_labels!(specs::Vector{<:Pair}, channel, scale, dir)
    # reference axis to extract attributes
    ax = first(nonemptyaxes(channel))

    axdefaults = Makie.block_defaults(Axis, Dict(), nothing)

    color = get(() -> axdefaults[:titlecolor], ax.kwargs, :titlecolor)
    font = get(() -> axdefaults[:titlefont], ax.kwargs, :titlefont)
    fontsize = get(() -> axdefaults[:titlesize], ax.kwargs, :titlesize)
    visible = get(() -> axdefaults[:titlevisible], ax.kwargs, :titlevisible)

    padding_index = dir == :row ? 1 : 3
    padding = ntuple(i -> i == padding_index ? axdefaults[:titlegap] : 0.0f0, 4)

    return append!(
        specs, map(plotvalues(scale), datalabels(scale)) do index, label
            rotation = dir == :row ? -π / 2 : 0.0
            figpos = dir == :col ? (1, index, Top()) :
                dir == :row ? (index, size(channel, 2), Right()) : (index..., Top())
            return figpos => Makie.SpecApi.Label(; text = label, rotation, padding, color, font, fontsize, visible)
        end
    )
end

function hideinnerdecorations!(
        channel::AbstractMatrix{<:Union{Nothing, <:Pair}};
        hidexdecorations, hideydecorations, wrap
    )
    I, J = size(channel)

    if hideydecorations
        for i in 1:I, j in 2:J
            channel[i, j] !== nothing && hide_ydecorations!(channel[i, j][2])
        end
    end

    return if hidexdecorations
        for i in 1:(I - 1), j in 1:J
            if wrap && channel[i + 1, j] === nothing
                # In facet_wrap, don't hide x decorations if axis below is empty,
                # but instead improve alignment.
                if channel[i, j] !== nothing
                    channel[i, j][2].alignmode = Mixed(bottom = Protrusion(0))
                end
            else
                channel[i, j] !== nothing && hide_xdecorations!(channel[i, j][2])
            end
        end
    end
end

function hide_xdecorations!(ax::Makie.BlockSpec)
    ax.xlabelvisible = false
    ax.xticklabelsvisible = false
    return ax.xticksvisible = false
end
function hide_ydecorations!(ax::Makie.BlockSpec)
    ax.ylabelvisible = false
    ax.yticklabelsvisible = false
    return ax.yticksvisible = false
end
