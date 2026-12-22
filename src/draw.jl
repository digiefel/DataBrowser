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
- `sharexlabel`: `automatic`, `:all`, `:colwise`, `:none`, `true`, or `false`.
- `shareylabel`: `automatic`, `:all`, `:rowwise`, `:none`, `true`, or `false`.
- `sharexticks`, `shareyticks`: `automatic`, `true`, or `false`.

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
axis. For reactive plots and grids of plots, prefer [`figure`](@ref).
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
