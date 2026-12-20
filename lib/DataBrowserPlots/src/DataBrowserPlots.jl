"""
Plots of selected items, as views of a workspace. As for every view, `output(workspace, view)` gives
what the view shows, here a Makie figure, which [`figure`](@ref) makes from the plot of the view:

```text
MakieView    items ──▶ a plot that item_plots gives ───────────────▶ figure ──▶ Makie figure
GraficoView  items ──▶ a plot made by @plot ──▶ Grafico.figure ──▶ figure ──▶ Makie figure
```

A project gives plots for a type of item with [`item_plots`](@ref). A plot declaration of
[`Grafico`](@ref), which `@plot` writes and `figure` draws, takes the selected items of a workspace
as its data.
"""
module DataBrowserPlots

import DataBrowserAPI
import DataBrowserAPI: @timed_dbg
import DataBrowserCore.Workspace
using DataBrowserAPI: AbstractDataItem
using Base.ScopedValues: ScopedValue, with
import Grafico
import Makie
using Grafico: Analysis, Fit, ITEM, Path, PlotTheme, Points, Result, Graphic,
    category, column, grouping, is_y_scale, mappings, scale_categories, scale_kinds, setting, taken
import Tables

include("plots.jl")
include("plot_view.jl")

# A plot reads items, such as those of `workspace[ids]`, by paths: `:data.V` is the column or field
# `V` of the data of each item, and `:Chip` its metadata `Chip`. A path that starts with `id`,
# `label` or `groups` reads these properties of the item. An item without the metadata key gives
# `missing`.
(path::Path)(items::AbstractVector{<:AbstractDataItem}) = identity.(Any[follow(x, path.names) for x in items])

# The part at the path `names` of `item`.
function follow(item::AbstractDataItem, names)
    first_name, rest = Iterators.peel(names)
    value = first_name === :data ? DataBrowserAPI.data(item) : first_name === :id ? DataBrowserAPI.id(item) :
        first_name === :label ? DataBrowserAPI.label(item) : first_name === :groups ? collect(String, DataBrowserAPI.groups(item)) :
        metadata_value(DataBrowserAPI.metadata(item), first_name)
    for (depth, name) in enumerate(rest)
        ## A column of a table, or a field of other data.
        if Tables.istable(value) && name in Tables.columnnames(Tables.columns(value))
            value = Tables.getcolumn(Tables.columns(value), name)
        elseif !Tables.istable(value) && hasproperty(value, name)
            value = getproperty(value, name)
        else
            error("The item '$(DataBrowserAPI.id(item))' has no `$(join(collect(names)[1:depth + 1], '.'))`")
        end
    end
    return value
end
metadata_value(metadata::AbstractDict, name::Symbol) = get(metadata, name, get(metadata, String(name), missing))

# The paths that a plot can read from the items, with their first values, for the column picker of
# the plot editor: the label and the metadata of the items, such as `chip`, and the columns or fields
# of the data of the first item, such as `data.Voltage_V`. Reads the data of the first item alone.
function Grafico.sample_columns(items::AbstractVector{<:AbstractDataItem})
    shown = first(items, 200)
    names = sort!(unique!(Symbol[Symbol(key) for x in shown for key in keys(DataBrowserAPI.metadata(x))]))
    columns = Pair{Symbol,Any}[:label => DataBrowserAPI.label.(shown);
        [name => Path([name])(shown) for name in names if !(name in (:id, :label, :groups, :data))]]
    isempty(items) && return (; columns...)
    ## The editor lists the paths of the data of the first item. When that item failed, it lists
    ## the metadata alone.
    first_data = try
        DataBrowserAPI.data(first(items))
    catch error
        error isa InterruptException && rethrow()
        return (; columns...)
    end
    append!(columns, data_columns(first_data))
    return (; columns...)
end

# The paths that `:data.<name>` reads in `data`, each with its first values: the columns of a
# table, or the fields of other data.
data_columns(data) = Tables.istable(data) ? table_columns(Tables.columns(data)) : field_columns(data)
table_columns(table) =
    [Symbol("data.", name) => first(Tables.getcolumn(table, name), 200) for name in Tables.columnnames(table)]
field_columns(data) = [Symbol("data.", name) => sample(getproperty(data, name)) for name in propertynames(data)]
# TODO: a path reads the fields of data, so `:data.<key>` reads no key of a dictionary; list its
# keys once paths read them.
field_columns(::AbstractDict) = Pair{Symbol,Any}[]
sample(value::AbstractVector) = first(value, 200)
sample(value) = [value]

Grafico.unnest_items(items::AbstractVector{<:AbstractDataItem}; columns...) =
    Grafico.unnest(; columns..., ITEM => collect(eachindex(items)))

# The workspace whose items a plot draws, while `figure(plot, workspace, ids)` draws it.
const DRAWN_IN = ScopedValue{Union{Nothing,Workspace.Workspace}}(nothing)

# The result of the analysis in the workspace that draws the plot: one computation for each group of
# the points, such as each chip, which the workspace computes again when an item of the group
# changes. The workspace keeps its result under the code that gives it (`function_name` below), so a
# change of the plot's visuals, palette or legend computes nothing again. Without a workspace, as for
# `figure(plot, items)`, the analysis runs on the points at once.
function Grafico.evaluate_analysis(analysis::Analysis, columns, items::AbstractVector{<:AbstractDataItem})::Result
    workspace = DRAWN_IN[]
    workspace === nothing && return analysis(columns)
    table, positional, named = taken(analysis, columns)
    roles = grouping(named, table)
    by = unique(Symbol[column(v) for (_, v) in roles])
    keys = [NamedTuple{Tuple(by)}(Tuple(table[k][row] for k in by)) for row in eachindex(table[ITEM])]
    values = map(unique(keys)) do key
        places = sort(unique(table[ITEM][[row for row in eachindex(keys) if isequal(keys[row], key)]]))
        return Workspace.Computation(analysis, items[places]; group=key)
    end
    groups = @timed_dbg "plot_results" reduce(vcat, asyncmap(value -> Workspace.evaluate(workspace, value), values); init=NamedTuple[])
    return Result(analysis.step, groups, positional, roles; scale=setting(analysis, :y, :scale, identity))
end

# The analysis of one group of points, as the workspace computes it: the groups of the result over
# the points of `items` in `group`. A fit gives one group, which holds its parameters.
function (analysis::Analysis)(items::AbstractVector{<:AbstractDataItem}; group::NamedTuple)
    table, positional, named = taken(analysis, Tables.columntable(analysis.points(items)))
    rows = [row for row in eachindex(table[ITEM]) if all(k -> isequal(table[k][row], group[k]), keys(group))]
    result = Result(analysis.step, map(values -> values[rows], table), positional, named;
        scale=setting(analysis, :y, :scale, identity))
    return analysis.step isa Fit ? only(result) : collect(result)
end

# The code that gives the result of an analysis, such as `fit(line, (a = 1,)) of :V, :I by :Chip;
# y scale log10`: the step, the values mapped to x and y, the values that form the groups, the
# limits and the y scale. Titles, transformations and visuals are left out. The code of the
# functions the step calls, such as the curve of a fit, is in the type of the analysis instead. The
# workspace names the result of a group by this code, the items it is of and the group.
function Workspace.function_name(analysis::Analysis)
    texts = Dict(name => string(value) for (name, value) in analysis.points.columns)
    text(v) = v isa AbstractVector ? "[" * join(text.(v), ", ") * "]" : get(texts, column(v), repr(column(v)))
    by = sort(unique([text(v) for (_, v) in analysis.named]))
    settings = ["$r limits $(repr(limits))" for r in (:x, :y) for limits in (setting(analysis, r, :limits, nothing),) if limits !== nothing]
    scale = setting(analysis, :y, :scale, identity)
    scale === identity || push!(settings, "y scale $scale")
    return string(analysis.step, " of ", join(text.(analysis.positional), ", "),
        isempty(by) ? "" : " by " * join(by, ", "), isempty(settings) ? "" : "; " * join(settings, ", "))
end

# The computations of two groups are the same when their ids are: the same code, of the same items,
# for the same group. A plot drawn again, as after a change of its palette, finds the computations it
# made before.
Base.isequal(a::Workspace.Computation{<:Analysis}, b::Workspace.Computation{<:Analysis}) = Workspace.id(a) == Workspace.id(b)
Base.hash(value::Workspace.Computation{<:Analysis}, h::UInt) = hash(Workspace.id(value), h)
# The code of a fit is its curve, and the code of an aggregate is its first function.
function Base.which(value::Workspace.Computation{<:Analysis})
    step = value.f.step
    found = methods(step isa Fit ? step.curve : first(step.functions))
    return length(found) == 1 ? only(found) : nothing
end

export ItemPlot, MakieView, GraficoView
public item_plots, figure
public read_plot_file, write_plot_file

end
