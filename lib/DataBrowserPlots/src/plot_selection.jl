# # What a rectangle selects in a plot
#
# The user drags a rectangle over an axis of a plot. The view then selects the data in it, for other views to show. The code of the plot doesn't
# say which data it draws, so `selected_data` compares the arrays that Makie keeps for each plot with the columns of the items that the figure draws:
#
# ```text
#     item "a", its data                 lines!(axis, a.V, a.I)          rectangle: V from 0.1 to 0.3, I from 0 to 5
#     ┌──────┬─────┐                     Makie keeps
#     │ V    │ I   │                       [0.0, 0.1, 0.2, 0.3]  = column V of "a"
#     │ 0.0  │ 1.0 │                       [1.0, 2.0, 4.0, 8.0]  = column I of "a"
#     │ 0.1  │ 2.0 │ ◀── selected          └── points 2 and 3 are in the rectangle, so
#     │ 0.2  │ 4.0 │ ◀── selected
#     │ 0.3  │ 8.0 │                     view(item, [2, 3], :) is selected
#     └──────┴─────┘
# ```
#
# A plot can also draw numbers that its code computed, such as an average of several items, which are in no item. If the axis draws nothing else, the
# view selects a `PlottedPoints`, a table of the numbers in the rectangle.
#
# TODO: 3D plots.
# TODO: a plot that filters the data or changes its unit before it draws it has other arrays, so it gives `PlottedPoints`.

"""
    PlottedPoints

An item with the points that the user selected in a plot, for points that are in the data of no item, such as an average that the code of the plot computed.
Its data is a table with the columns `x` and `y`, and for a heatmap or a contour also `value`. A histogram has only the column of its values.
"""
struct PlottedPoints{T<:NamedTuple} <: AbstractDataItem
    id::String
    data::T
end
DataBrowserAPI.id(points::PlottedPoints) = points.id
DataBrowserAPI.data(points::PlottedPoints) = points.data
DataBrowserAPI.label(::PlottedPoints) = "Points of a plot"
DataBrowserAPI.reconstruct(::Type{<:PlottedPoints}, id::AbstractString, data, metadata::Dict) = PlottedPoints(String(id), data)

"""
    selected_data(axis, area, items) -> Vector{<:AbstractDataItem}

What lies in the rectangle `area` of `axis`, in units of the axis: one part `view(item, indices...)` of each item of `items` that the plots of the axis draw there,
or one [`PlottedPoints`](@ref) if they draw no data of an item. The vector is empty if the rectangle has no points.
"""
function selected_data(axis::Makie.Axis, area::Makie.Rect2, items::AbstractVector{<:AbstractDataItem})::Vector{<:AbstractDataItem}
    drawn = filter!(!isnothing, Any[places(plot) for plot in all_plots(axis.scene)])
    columns = [columns_of(DataBrowserAPI.data(item)) for item in items]
    blocks, rows, is_known = Dict{Int,Any}(), Dict{Int,BitSet}(), false
    for shown in drawn
        found = sources(shown, items, columns)
        found === nothing && continue
        is_known = true
        select!(blocks, rows, shown, area, found)
    end
    is_known || return plotted_points(drawn, area)
    ## A block of a matrix says more than its rows.
    parts = Pair{Int,Any}[blocks...; [i => rows_of(DataBrowserAPI.data(items[i]), collect(Int, found)) for (i, found) in rows if !haskey(blocks, i) && !isempty(found)]]
    return SubItem[view(items[i], indices...) for (i, indices) in sort!(parts; by=first)]
end

# ## Where the data of a plot is
#
# Makie sorts its plot types by the arguments that they take, their conversion trait. So one method serves every plot type with the same arguments, also of other packages:
# points for `lines` or `barplot`, samples for `boxplot`, a matrix for `heatmap` or `contour`.

"Points that a plot draws: `x[i]` and `y[i]` is the place of number `i`, and each array of `arrays` holds one of its values at `i`. A histogram has no `y`, or no `x`."
struct Points
    x::Union{Nothing,AbstractVector}
    y::Union{Nothing,AbstractVector}
    arrays::Vector{AbstractVector}
end
"A matrix that a plot draws: `values[i, j]` is at `x[i]` and `y[j]`."
struct Matrix2D
    x::AbstractVector
    y::AbstractVector
    values::AbstractMatrix
end

# The points or the matrix that `plot` draws, or `nothing` for a plot without data at places of its own.
places(plot::Makie.AbstractPlot) = places(plot, Makie.conversion_trait(typeof(plot)))
places(plot, trait) = nothing
function places(plot, ::Makie.PointBased)
    points = first(plot.converted[])
    points isa AbstractVector{<:Makie.Point2} || return nothing
    return Points(first.(points), last.(points), arrays_of(plot, length(points)))
end
function places(plot, ::Makie.SampleBased)
    x, y = plot.converted[]
    return Points(x, y, arrays_of(plot, length(x)))
end
function places(plot::Union{Makie.Hist,Makie.StepHist,Makie.Density,Makie.ECDFPlot}, ::Makie.NoConversion)
    values = first(plot.converted[])
    ## A histogram is upright with the direction `:y`, and a density with `:x`.
    upright = plot isa Makie.Hist ? plot.direction[] !== :x : !(plot isa Makie.Density) || plot.direction[] !== :y
    return Points(upright ? values : nothing, upright ? nothing : values, arrays_of(plot, length(values)))
end
function places(plot, ::Makie.GridBased)
    values = last(plot.args[])
    values isa AbstractMatrix || return nothing
    x, y = plot.converted[]
    return Matrix2D(centers(x, size(values, 1)), centers(y, size(values, 2)), values)
end
places(plot::Makie.Image, ::Makie.ImageLike) = places(plot, Makie.CellGrid())

# The arrays with `n` elements among the arguments that the code of the plot gave.
arrays_of(plot, n::Int) = AbstractVector[x for x in plot.args[] if x isa AbstractVector && length(x) == n]

# The places of `n` rows or columns of a matrix. For a heatmap, Makie has the edges of the cells, or the first and the last edge.
centers(x::AbstractVector, n::Int) = length(x) == n ? x : (x[1:end-1] .+ x[2:end]) ./ 2
centers((from, to)::Makie.EndPoints, n::Int) = centers(range(from, to, n + 1), n)

# The visible plots of a scene. A plot that has no data itself, such as the recipe of a package, can draw plots that have.
function all_plots(scene::Makie.Scene)
    found = Makie.AbstractPlot[]
    foreach(plot -> add_plots!(found, plot), scene.plots)
    return found
end
function add_plots!(found, plot::Makie.AbstractPlot)
    plot.visible[] === false && return
    (isempty(plot.plots) || places(plot) !== nothing) && return push!(found, plot)
    foreach(part -> add_plots!(found, part), plot.plots)
end
# These draw lines at places that are no points of the data.
add_plots!(found, ::Union{Makie.Errorbars,Makie.Rangebars,Makie.Band,Makie.HLines,Makie.VLines,Makie.HSpan,Makie.VSpan,Makie.ABLines}) = nothing

# ## Which items hold these data

# The columns of the data of an item, for data that a view can select rows of.
columns_of(data) = Tables.istable(data) && applicable(view, data, [1], :) ? columns_of_table(data) : AbstractVector[]
columns_of(data::AbstractVector) = Tables.istable(data) ? columns_of_table(data) : AbstractVector[data]
columns_of(data::AbstractMatrix) = collect(AbstractVector, eachcol(data))
columns_of_table(data) = (columns = Tables.columns(data); AbstractVector[Tables.getcolumn(columns, name) for name in Tables.columnnames(columns)])
rows_of(data, rows) = (rows, :)
rows_of(data::AbstractVector, rows) = (rows,)

# The items whose data `shown` draws, or `nothing` if it draws other numbers. For a matrix, they are the numbers of the items in `items`. For points, they are pairs of a range of
# points and the items that hold them, since a plot made by `@plot` draws the columns of several items one after the other.
function sources(shown::Matrix2D, items, columns)
    found = findall(item -> (data = DataBrowserAPI.data(item); data isa AbstractMatrix && isequal(data, shown.values)), items)
    return isempty(found) ? nothing : found
end
function sources(shown::Points, items, columns)
    isempty(shown.arrays) && return nothing
    ## The items by the first value of each of their columns, so that only the items that can match are compared.
    starts = Dict{Any,Vector{Int}}()
    for (i, of_item) in enumerate(columns), column in of_item
        isempty(column) || push!(get!(Vector{Int}, starts, first(column)), i)
    end
    found, at, n = Pair{UnitRange{Int},Vector{Pair{Int,Any}}}[], 1, length(first(shown.arrays))
    while at <= n
        held = holders(shown.arrays, at, columns, starts)
        if held !== nothing
            push!(found, at:at+length(last(first(held)))-1 => held)
            at = last(first(last(found))) + 1
        elseif any(array -> is_gap(array[at]), shown.arrays)
            ## A gap between two lines.
            at += 1
        else
            return nothing
        end
    end
    return isempty(found) ? nothing : found
end
is_gap(x) = x === missing || x isa Number && isnan(x)

# The items with columns that `arrays` hold from the point `at` on, each with its number and its rows, or `nothing` without any.
# Items can have a column in common, such as the same voltages, so the item with the most of the arrays counts. If several items have
# as many, they must have all arrays, or else the plot can be about any of them.
function holders(arrays, at::Int, columns, starts)
    possible = Dict{Int,Int}()
    for array in arrays, i in unique(get(starts, start(array, at), Int[]))
        possible[i] = get(possible, i, 0) + 1
    end
    best, held = 0, Pair{Int,Any}[]
    for (i, most) in sort!(collect(possible); by=((i, most),) -> (-most, i))
        most < best && break
        (matching, rows) = rows_drawn(arrays, at, columns[i])
        (matching == 0 || matching < best) && continue
        matching > best && empty!(held)
        best = matching
        push!(held, i => rows)
    end
    (isempty(held) || length(held) > 1 && best < length(arrays)) && return nothing
    ## Several items with the same arrays have the same rows there.
    return held
end
# The first value of the column that `array` can hold from `at` on. The code of a plot can draw some rows of a column, as `view(column, rows)`.
const SomeRows = SubArray{<:Any,1,<:AbstractVector}
start(array, at::Int) = array[at]
start(array::SomeRows, at::Int) = at == 1 && !isempty(parent(array)) ? first(parent(array)) : array[at]

# How many of `arrays` hold columns of an item from the point `at` on, and the rows that they hold.
function rows_drawn(arrays, at::Int, columns)
    some = findfirst(array -> at == 1 && array isa SomeRows && any(column -> isequal(column, parent(array)), columns), arrays)
    if some !== nothing
        rows = only(parentindices(arrays[some]))
        return count(array -> any(column -> isequal(array, view(column, rows)), columns), arrays), rows
    end
    n = length(first(columns))
    at + n - 1 <= length(first(arrays)) || return 0, 1:0
    return count(array -> any(column -> holds(array, at, column), columns), arrays), 1:n
end
holds(array, at::Int, column)::Bool = all(i -> isequal(array[at + i - 1], column[i]), eachindex(column))

# ## What is in the rectangle

is_within(x, (from, to)) = from <= x <= to
is_within(::Nothing, limits) = true
sides(area) = (extrema(area)[1][1], extrema(area)[2][1]), (extrema(area)[1][2], extrema(area)[2][2])

function chosen(shown::Points, area)::Vector{Int}
    along_x, along_y = sides(area)
    at(values, i) = values === nothing ? nothing : values[i]
    return filter(i -> is_within(at(shown.x, i), along_x) && is_within(at(shown.y, i), along_y), eachindex(@something shown.x shown.y))
end
chosen(shown::Matrix2D, area) = map((places, limits) -> stretch(findall(x -> is_within(x, limits), places)), (shown.x, shown.y), sides(area))
stretch(rows::Vector{Int}) = isempty(rows) ? (1:0) : first(rows):last(rows)

function select!(blocks, rows, shown::Matrix2D, area, found)
    block = chosen(shown, area)
    any(isempty, block) || foreach(i -> blocks[i] = block, found)
end
function select!(blocks, rows, shown::Points, area, found)
    points = chosen(shown, area)
    for (range, held) in found
        within = points[searchsortedfirst(points, first(range)):searchsortedlast(points, last(range))] .- (first(range) - 1)
        for (i, numbers) in held
            union!(get!(BitSet, rows, i), numbers[within])
        end
    end
end

# The points of `drawn` in `area`, for plots of numbers that no item has.
function plotted_points(drawn, area)::Vector{PlottedPoints}
    matrices = filter(shown -> shown isa Matrix2D, drawn)
    if !isempty(matrices)
        shown = first(matrices)
        (i, j) = chosen(shown, area)
        (isempty(i) || isempty(j)) && return PlottedPoints[]
        return [PlottedPoints("points", (x=repeat(shown.x[i], length(j)), y=repeat(shown.y[j]; inner=length(i)), value=vec(shown.values[i, j])))]
    end
    ## Histograms have values along one axis only.
    points = [(shown, chosen(shown, area)) for shown in drawn]
    filter!(!isempty ∘ last, points)
    isempty(points) && return PlottedPoints[]
    x = all(shown -> shown.x !== nothing, first.(points)) ? (; x=reduce(vcat, [shown.x[i] for (shown, i) in points])) : (;)
    y = all(shown -> shown.y !== nothing, first.(points)) ? (; y=reduce(vcat, [shown.y[i] for (shown, i) in points])) : (;)
    return isempty(merge(x, y)) ? PlottedPoints[] : [PlottedPoints("points", merge(x, y))]
end
