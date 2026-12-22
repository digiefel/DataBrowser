using GridLayoutBase: Protrusion, protrusionsobservable
using Makie: Makie, Axis, Axis3, Bottom, Label, Left, Mixed, Right, Top, automatic, lift, resize_to_layout!, to_value
import Makie: hidedecorations!, hidexdecorations!, hideydecorations!, linkaxes!, linkxaxes!, linkyaxes!

## Options preprocessing

function normalize_link(link, var, consistent, directionally_consistent)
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

function clean_facet_attributes(
        channel;
        linkxaxes = automatic, linkyaxes = automatic,
        sharexlabel = automatic, shareylabel = automatic,
        sharexticks = automatic, shareyticks = automatic
    )
    linkxaxes = normalize_link(linkxaxes, :x, consistent_xaxis(channel), colwise_consistent_xaxis(channel))
    linkyaxes = normalize_link(linkyaxes, :y, consistent_yaxis(channel), rowwise_consistent_yaxis(channel))
    sharexticks = normalize_share_ticks(sharexticks, linkxaxes, :x)
    shareyticks = normalize_share_ticks(shareyticks, linkyaxes, :y)
    sharexlabel = normalize_share_label(sharexlabel, :x, consistent_xlabels(channel), sharexticks)
    shareylabel = normalize_share_label(shareylabel, :y, consistent_ylabels(channel), shareyticks)
    return (; linkxaxes, linkyaxes, sharexlabel, shareylabel, sharexticks, shareyticks)
end

## Label computation and layout

# facet labels
function facet_labels!(fig, channel, scale, dir)
    # reference axis to extract attributes
    ax = first(nonemptyaxes(channel))
    color = ax.titlecolor
    font = ax.titlefont
    fontsize = ax.titlesize
    visible = ax.titlevisible

    padding_index = dir == :row ? 1 : 3
    padding = lift(ax.titlegap) do gap
        return ntuple(i -> i == padding_index ? gap : 0.0f0, 4)
    end

    return map(plotvalues(scale), datalabels(scale)) do index, label
        rotation = dir == :row ? -π / 2 : 0.0
        figpos = dir == :col ? fig[1, index, Top()] :
            dir == :row ? fig[index, size(channel, 2), Right()] : fig[index..., Top()]
        return Label(figpos, label; rotation, padding, color, font, fontsize, visible)
    end
end

col_labels!(fig, channel, scale) = facet_labels!(fig, channel, scale, :col)
row_labels!(fig, channel, scale) = facet_labels!(fig, channel, scale, :row)
panel_labels!(fig, channel, scale) = facet_labels!(fig, channel, scale, :wrap)

# Consistent axis labels

function consistent_attribute(channel, attr)
    axes = nonemptyaxes(channel)
    ax = first(axes)
    return all(axis -> Makie.to_value(getproperty(axis, attr)) == Makie.to_value(getproperty(ax, attr)), axes)
end

consistent_xlabels(channel) = consistent_attribute(channel, :xlabel)
consistent_ylabels(channel) = consistent_attribute(channel, :ylabel)
consistent_xaxis(channel) = consistent_xlabels(channel) && (any(!isaxis2d, nonemptyaxes(channel)) || consistent_attribute(channel, :xscale)) # TODO: remove special case once Axis3 supports scales
consistent_yaxis(channel) = consistent_ylabels(channel) && (any(!isaxis2d, nonemptyaxes(channel)) || consistent_attribute(channel, :yscale)) # TODO: remove special case once Axis3 supports scales

colwise_consistent_xaxis(channel) = all(consistent_xaxis, eachcol(channel))
rowwise_consistent_yaxis(channel) = all(consistent_yaxis, eachrow(channel))

# spanned axis labels
function span_label!(fig, channel, var)
    getattr = GetAttr(var)
    for ae in channel
        getattr(ae.axis, :labelvisible)[] = false
    end

    ax = first(nonemptyaxes(channel))

    pos = var == :x ? (size(channel, 1), :) : (:, 1)
    index, side, Side = var == :x ? (4, :bottom, Bottom) : (2, :left, Left)

    protrusions = (protrusionsobservable(ae.axis) for ae in channel[pos...])
    padding = lift(getattr(ax, :labelpadding), protrusions...) do p, xs...
        protrusion = maximum(x -> getproperty(x, side), xs)
        return ntuple(i -> i == index ? protrusion + p : 0.0f0, 4)
    end

    label = to_value(getattr(ax, :label))
    label == "" && return

    rotation = var == :x ? 0.0 : π / 2
    color = getattr(ax, :labelcolor)
    font = getattr(ax, :labelfont)
    fontsize = getattr(ax, :labelsize)
    return Label(fig[pos..., Side()], label; rotation, padding, color, font, fontsize)
end

span_xlabel!(fig, channel) = span_label!(fig, channel, :x)
span_ylabel!(fig, channel) = span_label!(fig, channel, :y)

## Apply default faceting look to a grid of `AxisEntries`

function facet_wrap!(fig, channel::AbstractMatrix{AxisEntries}; facet)

    scale = extract_single(WrapChannel, channel[1].categoricalscales)
    isnothing(scale) && return

    # Link axes, and share their labels and ticks
    attrs = clean_facet_attributes(channel; pairs(facet)...)
    link_axes!(channel; attrs.linkxaxes, attrs.linkyaxes)
    hideinnerdecorations!(channel; attrs.sharexlabel, attrs.shareylabel, attrs.sharexticks, attrs.shareyticks, wrap = true)

    # delete empty axes
    deleteemptyaxes!(channel)

    # add facet labels
    scale.props.legend && panel_labels!(fig, channel, scale)

    # span axis labels if appropriate
    is2d = all(isaxis2d, nonemptyaxes(channel))

    if is2d && attrs.shareylabel === :all
        span_ylabel!(fig, channel)
    end
    if is2d && attrs.sharexlabel === :all
        span_xlabel!(fig, channel)
    end

    return
end

function facet_grid!(fig, channel::AbstractMatrix{AxisEntries}; facet)
    row_scale = extract_single(RowChannel, channel[1].categoricalscales)
    col_scale = extract_single(ColChannel, channel[1].categoricalscales)
    all(isnothing, (row_scale, col_scale)) && return

    # link axes, and share their labels and ticks
    attrs = clean_facet_attributes(channel; pairs(facet)...)
    link_axes!(channel; attrs.linkxaxes, attrs.linkyaxes)
    hideinnerdecorations!(channel; attrs.sharexlabel, attrs.shareylabel, attrs.sharexticks, attrs.shareyticks, wrap = false)

    # span axis labels if appropriate
    is2d = all(isaxis2d, nonemptyaxes(channel))

    is2d && attrs.shareylabel === :all && span_ylabel!(fig, channel)
    is2d && attrs.sharexlabel === :all && span_xlabel!(fig, channel)

    if !isnothing(row_scale)
        row_scale.props.legend && row_labels!(fig, channel, row_scale)
    end
    if !isnothing(col_scale)
        col_scale.props.legend && col_labels!(fig, channel, col_scale)
    end
    return
end

"""
    facet!(fig, grid::AbstractMatrix{AxisEntries}; facet)
    facet!(fg::FigureGrid; facet)

Apply facet wrapping, grid row/column labels, axis linking, and inner decoration hiding to an
existing figure grid produced by [`draw`](@ref) or `draw!`. For standard plots, configure faceting
declaratively with [`Layout`](@ref) instead.
"""
function facet!(fig, channel::AbstractMatrix{AxisEntries}; facet)
    update(fig) do f
        facet_wrap!(f, channel; facet)
        facet_grid!(f, channel; facet)
    end
    return
end

function facet!(fg::FigureGrid; facet)
    facet!(fg.figure, fg.grid; facet)
    return fg
end

## Layout helpers

isaxis2d(::Axis) = true
isaxis2d(::Axis3) = false
isaxis2d(ax::AxisSpec) = ax.type <: Axis
isaxis2d(ae::AxisEntries) = isaxis2d(ae.axis)
isaxis2d(ae::AxisSpecEntries) = isaxis2d(ae.axis)

for sym in [:hidexdecorations!, :hideydecorations!, :hidedecorations!]
    @eval function $sym(ae::AxisEntries; kwargs...)
        axis = ae.axis
        return isaxis2d(axis) && $sym(axis; kwargs...)
    end
end

for sym in [:linkxaxes!, :linkyaxes!, :linkaxes!]
    @eval function $sym(ae::AxisEntries, channel::AxisEntries...)
        axs = filter(isaxis2d, map(ae -> ae.axis, (ae, channel...)))
        return isempty(axs) || $sym(axs...)
    end
end

# Handy non-splatting versions

link_xaxes!(channel::AbstractArray{AxisEntries}) = (linkxaxes!(channel...); channel)
link_yaxes!(channel::AbstractArray{AxisEntries}) = (linkyaxes!(channel...); channel)

function link_axes!(channel::AbstractArray{AxisEntries}; linkxaxes, linkyaxes)
    linkxaxes == :all && link_xaxes!(channel)
    linkxaxes == :colwise && foreach(link_xaxes!, eachcol(channel))

    linkyaxes == :all && link_yaxes!(channel)
    linkyaxes == :rowwise && foreach(link_yaxes!, eachrow(channel))

    return channel
end

# Handy grid-preserving versions

# Hide the parts of an inner axis that the panels share, but not its grid.
hide_shared_x!(ax; label, ticks) = hidexdecorations!(ax; label, ticks, ticklabels = ticks, minorticks = ticks, grid = false, minorgrid = false)
hide_shared_y!(ax; label, ticks) = hideydecorations!(ax; label, ticks, ticklabels = ticks, minorticks = ticks, grid = false, minorgrid = false)

# An empty facet with ambiguous scales has its decorations hidden by compute_axes_grid.
# Neighboring axes must keep their decorations visible since the hidden axis can't show them.
# The check is direction-specific: hiding x decorations depends on whether the neighbor
# can show x ticks, and likewise for y.
_has_hidden_decorations(ae::AxisEntries, var::Symbol) =
    isaxis2d(ae) && isempty(ae.entries) && !to_value(getproperty(ae.axis, Symbol(var, :ticksvisible)))

"""
    hideinnerdecorations!(grid::AbstractArray{AxisEntries}; sharexlabel, shareylabel, sharexticks, shareyticks, wrap)

Hide what the panels of a facet `grid` share on the inner ones: the ticks with their numbers if `shareyticks` is
`true`, and the label unless `shareylabel` is `:none`, and the same for x. The grid lines stay. Panels next to
an empty cell keep both, and draw them into that cell.
"""
function hideinnerdecorations!(
        channel::AbstractArray{AxisEntries};
        sharexlabel, shareylabel, sharexticks, shareyticks, wrap
    )
    I, J = size(channel)

    # Snapshot which cells were hidden by compute_axes_grid (ambiguous scales) BEFORE
    # any hide_*decorations! calls mutate axis attributes. Without this, hiding y
    # decorations on an empty cell (e.g., j=2) would make it look "hidden" to the
    # next column (j=3), incorrectly preserving that column's y decorations.
    x_hidden = [_has_hidden_decorations(channel[i, j], :x) for i in 1:I, j in 1:J]
    y_hidden = [_has_hidden_decorations(channel[i, j], :y) for i in 1:I, j in 1:J]

    for i in 1:I, j in 2:J
        y_hidden[i, j - 1] && continue
        hide_shared_y!(channel[i, j]; label = shareylabel !== :none, ticks = shareyticks)
    end

    for i in 1:(I - 1), j in 1:J
        below_empty = wrap && isempty(channel[i + 1, j].entries)
        if !below_empty && !x_hidden[i + 1, j]
            hide_shared_x!(channel[i, j]; label = sharexlabel !== :none, ticks = sharexticks)
        end
    end

    # When an axis neighbors a hidden-empty or deleted-empty axis, its tick labels
    # would otherwise create a gap. Setting Protrusion(0) lets them extend into the
    # empty space instead.
    for i in 1:I, j in 1:J
        overrides = NamedTuple()
        if sharexticks && i < I
            if (wrap && isempty(channel[i + 1, j].entries)) || x_hidden[i + 1, j]
                overrides = (; overrides..., bottom = Protrusion(0))
            end
        end
        if shareyticks && j > 1 && y_hidden[i, j - 1]
            overrides = (; overrides..., left = Protrusion(0))
        end
        if !isempty(overrides)
            channel[i, j].axis.alignmode = Mixed(; overrides...)
        end
    end

    return
end

# Miscellaneous utilities

struct GetAttr
    var::Symbol
end

(g::GetAttr)(collection, args...) = getproperty(collection, Symbol(g.var, args...))

nonemptyaxes(channel) = (ae.axis for ae in channel if !isempty(ae.entries))

"""
    deleteemptyaxes!(grid::AbstractArray{AxisEntries})

Delete any axes in `grid` that contain no plotted entries (for example, trailing unused cells in a
wrapped facet layout).
"""
function deleteemptyaxes!(channel::AbstractArray{AxisEntries})
    for ae in channel
        if isempty(ae.entries)
            delete!(ae.axis)
        end
    end
    return
end

Makie.resize_to_layout!(fg::FigureGrid) = resize_to_layout!(fg.figure)

@deprecate resizetocontent!(fig) (resize_to_layout!(fig); fig)
