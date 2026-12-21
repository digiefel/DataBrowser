using Dictionaries: Dictionary
import Accessors

# Dispatcher type for `draw` usage.
struct Pagination
    each::Vector{Matrix{AxisSpecEntries}}
    wrap::Union{Nothing, Int}
    row::Union{Nothing, Int}
    col::Union{Nothing, Int}
end

Base.length(p::Pagination) = length(p.each)

function Base.show(io::IO, p::Pagination)
    _info = filter(
        !isnothing ∘ last,
        [key => getfield(p, key) for key in (:wrap, :row, :col)]
    )
    _info_str = isempty(_info) ? "no limits set" :
        join(("$key = $value" for (key, value) in _info), ", ")
    n = length(p)
    entry_str = n == 1 ? "1 entry" : "$n entries"
    return print(io, "Pagination with $entry_str ($_info_str)")
end

"""
    draw(p::Pagination; kws...)

Draw each element of `Pagination` `p` and return a `Vector{FigureGrid}`.
Keywords `kws` are passed to the underlying `draw` calls.
"""
function draw(p::Pagination; axis = (;), figure = (;), facet = (;), legend = (;), colorbar = (;))
    axis = _kwdict(axis, :axis)
    figure = _kwdict(figure, :figure)
    facet = _kwdict(facet, :facet)
    legend = _kwdict(legend, :legend)
    colorbar = _kwdict(colorbar, :colorbar)
    # Use max grid size across all pages so a `facet = (; size = ...)` policy gives every page
    # (including the trailing one) the same axis size.
    facet_size_grid = _max_grid_size(p)
    return _draw.(p.each; axis, figure, facet, legend, colorbar, facet_size_grid)
end

"""
    draw(p::Pagination, i::Int; kws...)

Draw the ith element of `Pagination` `p` and return a `FigureGrid`.
Keywords `kws` are passed to the underlying `draw` call.

You can retrieve the number of elements using `length(p)`.
"""
function draw(p::Pagination, i::Int; axis = (;), figure = (;), facet = (;), legend = (;), colorbar = (;))
    if i ∉ 1:length(p)
        throw(ArgumentError("Invalid index $i for Pagination with $(length(p)) entries."))
    end
    axis = _kwdict(axis, :axis)
    figure = _kwdict(figure, :figure)
    facet = _kwdict(facet, :facet)
    legend = _kwdict(legend, :legend)
    colorbar = _kwdict(colorbar, :colorbar)
    facet_size_grid = _max_grid_size(p)
    return _draw(p.each[i]; axis, figure, facet, legend, colorbar, facet_size_grid)
end

# Max grid size across all pages, used for cross-page-consistent facet sizing.
function _max_grid_size(p::Pagination)
    rows = maximum(page -> size(page, 1), p.each)
    cols = maximum(page -> size(page, 2), p.each)
    return (rows, cols)
end

function draw(p::Pagination, ::Scales, args...; kws...)
    throw(ArgumentError("Calling `draw` with a `Pagination` object and `scales` is invalid. The `scales` must be passed to `paginate` already and are baked into the `Pagination` output."))
end

"""
    paginate(l, sc = _internal_scales(); wrap=nothing, row=nothing, col=nothing)

Split a faceted `Layer` or `Layers` object into a `Pagination` containing multiple pages of
subplots while fitting all scales once across the full dataset so palettes and colorbars remain
consistent across pages. Pass the returned `Pagination` to [`draw`](@ref) to render a
`Vector{FigureGrid}`.

- `wrap`: Maximum number of subplots per page in a wrapped grid layout.
- `row`: Maximum number of rows per page in a 2D facet grid.
- `col`: Maximum number of columns per page in a 2D facet grid.

## Example

```julia
d = data((
    x = rand(1000),
    y = rand(1000),
    group1 = rand(string.('a':'i'), 1000),
    group2 = rand(string.('j':'r'), 1000),
))

layer_1 = d * mapping(:x, :y, wrap = :group1) * visual(Scatter)
paginated_1 = paginate(layer_1, wrap = 4)
figuregrids = draw(paginated_1)

layer_2 = d * mapping(:x, :y, row = :group1, col = :group2) * visual(Scatter)
paginated_2 = paginate(layer_2, row = 4, col = 3)
figuregrid = draw(paginated_2, 1) # draw only the first grid
```
"""
function paginate(
        l::Union{Layer, Layers},
        sc = _internal_scales();
        wrap::Union{Int, Nothing} = nothing,
        row::Union{Int, Nothing} = nothing,
        col::Union{Int, Nothing} = nothing,
    )
    axgrid = compute_axes_grid(l, sc)
    pag_axgrids = paginate_axes_grid(axgrid; wrap, row, col)
    return Pagination(pag_axgrids, wrap, row, col)
end

# The idea of pagination is to take the matrix of AxisSpecEntries and split it up into multiple smaller ones
# which are then presented to the rest of the pipeline as usual.
# The scales will be fit using all available data, though, which means that colors etc. across facets stay
# correct and are not computed anew with each page.
# One slight complication is that the Wrap, Row and Col scales must be sliced into shorter ones for each
# facet that uses them, so that the facet decoration logic doesn't attempt to label 12 columns where only 3 per facet exist.
function paginate_axes_grid(agrid::Matrix{AxisSpecEntries}; wrap = nothing, row = nothing, col = nothing)
    representative = agrid[1, 1]
    catscales = representative.categoricalscales
    if wrap !== nothing
        scale = extract_single(WrapChannel, catscales)
        scale === nothing && error("Pagination by `wrap` failed because no corresponding scale is present in the spec.")

        paginated = Matrix{AxisSpecEntries}[]
        dvalues = datavalues(scale)
        pvalues = plotvalues(scale)
        dlabels = datalabels(scale)

        for groupindices in Iterators.partition(eachindex(dvalues, pvalues), wrap)
            palette = something(scale.props.palette, wrapped())
            raw_positions = apply_palette(palette, 1:length(groupindices))
            # The default `Wrap{Automatic}` palette returns linear indices that need to be
            # resolved to (row, col). Other palettes (custom Wrap, vectors) already return tuples.
            wrapped_positions = if eltype(raw_positions) <: Integer
                resolve_lazy_wrap(raw_positions, length(groupindices), 1.0)
            else
                raw_positions
            end

            props = scale.props
            sliced_scale = CategoricalScale(
                dvalues[groupindices],
                wrapped_positions,
                scale.label,
                (Accessors.@set props.categories = dvalues[groupindices] .=> dlabels[groupindices]),
                scale.channel,
            )
            new_catscales = merge_in_scale(catscales, WrapChannel, sliced_scale)

            mat_dimensions = (maximum(first.(wrapped_positions)), maximum(last.(wrapped_positions)))
            mat = [
                AxisSpecEntries(
                        AxisSpec(representative.axis.type, Tuple(idx), NamedArguments()),
                        Entry[],
                        new_catscales,
                        representative.continuousscales,
                        ProcessedLayer[]
                    )
                    for idx in CartesianIndices(mat_dimensions)
            ]

            for (paginated_position, original_position) in zip(wrapped_positions, pvalues[groupindices])
                original = agrid[original_position...]
                mat[paginated_position...] = AxisSpecEntries(
                    AxisSpec(original.axis.type, paginated_position, original.axis.attributes),
                    original.entries,
                    new_catscales,
                    original.continuousscales,
                    original.processedlayers,
                )
            end
            push!(paginated, mat)
        end
    elseif row !== nothing || col !== nothing
        rowscale = extract_single(RowChannel, catscales)
        rowscale === nothing && row !== nothing  && error("Pagination by `row` failed because no corresponding scale is present in the spec.")
        colscale = extract_single(ColChannel, catscales)
        colscale === nothing && col !== nothing && error("Pagination by `col` failed because no corresponding scale is present in the spec.")

        paginated = Matrix{AxisSpecEntries}[]
        row_dvalues = rowscale === nothing ? nothing : datalabels(rowscale)
        row_pvalues = rowscale === nothing ? nothing : plotvalues(rowscale)
        col_dvalues = colscale === nothing ? nothing : datalabels(colscale)
        col_pvalues = colscale === nothing ? nothing : plotvalues(colscale)

        for row_groupindices in Iterators.partition(1:size(agrid, 1), something(row, size(agrid, 1)))
            for col_groupindices in Iterators.partition(1:size(agrid, 2), something(col, size(agrid, 2)))
                new_catscales = catscales
                if row !== nothing
                    props = rowscale.props
                    sliced_rowscale = CategoricalScale(
                        row_dvalues[invperm(row_pvalues)][row_groupindices],
                        1:length(row_dvalues),
                        rowscale.label,
                        (Accessors.@set props.categories = nothing), # categories are already baked in and should not be reapplied later
                        rowscale.channel,
                    )
                    new_catscales = merge_in_scale(new_catscales, RowChannel, sliced_rowscale)
                end
                if col !== nothing
                    props = colscale.props
                    sliced_colscale = CategoricalScale(
                        col_dvalues[invperm(col_pvalues)][col_groupindices],
                        1:length(col_dvalues),
                        colscale.label,
                        (Accessors.@set props.categories = nothing), # categories are already baked in and should not be reapplied later
                        colscale.channel,
                    )
                    new_catscales = merge_in_scale(new_catscales, ColChannel, sliced_colscale)
                end
                agrid_slice = agrid[row_groupindices, col_groupindices]
                pag_agrid = map(CartesianIndices(agrid_slice)) do paginated_idx
                    original = agrid_slice[paginated_idx]
                    AxisSpecEntries(
                        AxisSpec(original.axis.type, Tuple(paginated_idx), original.axis.attributes),
                        original.entries,
                        new_catscales,
                        original.continuousscales,
                        original.processedlayers,
                    )
                end
                push!(paginated, pag_agrid)
            end
        end
    else
        return [agrid]
    end
    return paginated
end

function merge_in_scale(m::MultiChannelScaleDict, key::Type{<:VisualChannel}, scale)
    new_m = typeof(m)()
    @assert haskey(m, key)
    for channel in keys(m)
        if channel === key
            insert!(new_m, key, Dictionary{Union{Nothing, Symbol}, CategoricalScale}([only(keys(m[key]))], [scale]))
        else
            insert!(new_m, channel, m[channel])
        end
    end
    return new_m
end

