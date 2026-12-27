"""
Plots of selected items, as views of a workspace. As for every view, `output(workspace, view)` gives
what the view shows, here the Makie figure that `Figure(plot, workspace, ids)` makes from the plot of the view:

```text
MakieView    items ──▶ a plot that item_plots gives ──▶ Figure ──▶ Makie figure
GraficoView  items ──▶ a plot made by @plot ──────────▶ Figure ──▶ Makie figure
```

A project gives plots for a type of item with [`item_plots`](@ref). A plot declaration of
[`Grafico`](@ref), which `@plot` writes and `Figure` draws, takes the selected items of a workspace
as its data.
"""
module DataBrowserPlots

import DataBrowserAPI
import DataBrowserAPI: @timed_dbg
import DataBrowserCore
import DataBrowserCore.Workspace
using DataBrowserCore: Computation
using DataBrowserAPI: AbstractDataItem
using Base.ScopedValues: ScopedValue, with
import Grafico
import Makie
using Grafico: Analysis, ITEM, Path, Result, Graphic, category, column, grouping, parts, setting, taken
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

# The workspace whose items a plot draws, while `Figure(plot, workspace, ids)` draws it.
const DRAWN_IN = ScopedValue{Union{Nothing,Workspace.Workspace}}(nothing)

# The result of the analysis in the workspace that draws the plot: one computation for each group of
# the points, such as each chip, which the workspace computes again when an item of the group
# changes. The workspace keeps its result under the code that gives it (`function_name` below), so a
# change of the plot's visuals, palette or legend computes nothing again. Without a workspace, as for
# `Figure(plot, items)`, the analysis runs on the points at once.
function Grafico.evaluate_analysis(analysis::Analysis, columns, items::AbstractVector{<:AbstractDataItem})::Result
    workspace = DRAWN_IN[]
    workspace === nothing && return analysis(columns)
    table, positional, named = taken(analysis, columns)
    keys = group_keys(table, positional, named)
    isempty(keys) && return analysis(columns)
    values = map(unique(keys)) do key
        places = sort(unique(table[ITEM][[row for row in eachindex(keys) if isequal(keys[row], key)]]))
        return Computation(GroupAnalysis(analysis), items[places]; group=key)
    end
    return joined(@timed_dbg "plot_results" asyncmap(value -> DataBrowserCore.evaluate(workspace, value), values))
end

# The group of each row of `table`, as `apply` forms its groups: the values of the roles of
# categories, such as `color = binned(:Chip)`, each read as its role reads it.
function group_keys(table, positional, named)::Vector{NamedTuple}
    roles = grouping(named, table, positional)
    by = unique(Symbol[column(v) for (_, v) in roles])
    readers = [roles[findfirst(((_, v),) -> column(v) === k, roles)][2] for k in by]
    return [NamedTuple{Tuple(by)}(Tuple(category(v, table[k][row]) for (k, v) in zip(by, readers))) for row in eachindex(table[ITEM])]
end

# The results of the groups of an analysis, as one result. Each group gives the same columns.
function joined(results::Vector{Result})::Result
    tables = Tables.columns.(results)
    table = (; (name => identity.(reduce(vcat, [t[name] for t in tables]; init=Any[])) for name in Base.keys(first(tables)))...)
    return Result(table, getfield(first(results), :positional), getfield(first(results), :named), getfield(first(results), :keys))
end

"""
    GroupAnalysis(analysis)

The analysis of a plot as the workspace computes it, for one group of points. `F` holds the types
of the functions that its `apply` calls, such as a fit, so that the code revision of the computation
follows their code: an edit of a fit computes its results again.
"""
struct GroupAnalysis{F<:Tuple,A<:Analysis}
    analysis::A
end
GroupAnalysis(analysis::Analysis) =
    GroupAnalysis{Tuple{(typeof(parts(c)[2]) for c in analysis.step.computations)...},typeof(analysis)}(analysis)

# The result over the points of `items` in `group`.
function (group_analysis::GroupAnalysis)(items::AbstractVector{<:AbstractDataItem}; group::NamedTuple)::Result
    analysis = group_analysis.analysis
    table, positional, named = taken(analysis, Tables.columntable(analysis.points(items)))
    keys = group_keys(table, positional, named)
    rows = [row for row in eachindex(keys) if isequal(keys[row], group)]
    of_group = Analysis(analysis.step, positional, named, analysis.axes, nothing, analysis.form)
    return of_group((; (name => values[rows] for (name, values) in pairs(table))...))
end

# The code that gives the result of an analysis, such as `apply(:I => maximum) of :V, :I by :Chip;
# y scale log10`: the step, the values mapped to x and y, the values that form the groups, the
# limits and the y scale. Titles, transformations and visuals are left out. The code of the
# functions the step calls is in the type of the analysis instead. The workspace names the result of
# a group by this code, the items it is of and the group.
function Workspace.function_name(group_analysis::GroupAnalysis)
    analysis = group_analysis.analysis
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
Base.isequal(a::Computation{<:GroupAnalysis}, b::Computation{<:GroupAnalysis}) = Workspace.id(a) == Workspace.id(b)
Base.hash(value::Computation{<:GroupAnalysis}, h::UInt) = hash(Workspace.id(value), h)
# The code of an `apply` is the function of its first computation.
function Base.which(value::Computation{<:GroupAnalysis})
    found = methods(parts(first(value.f.analysis.step.computations))[2])
    return length(found) == 1 ? only(found) : nothing
end

# ## The widgets for the code of plots
#
# A code view gives Makie's symbols a widget that chooses another one, and each way to write a color the color picker.

DataBrowserAPI.choices(::Val{:color}) = COLORS()
DataBrowserAPI.choices(::Val{:colormap}) = COLORMAPS()
DataBrowserAPI.choices(::Val{:marker}) = MARKERS
## The length of each dash and of each gap, in widths of the line.
DataBrowserAPI.choices(::Val{:linestyle}) = [:solid => "", :dash => "3 3", :dot => "1 2", :dashdot => "3 3 1 3", :dashdotdot => "3 3 1 3 1 3"]
const COLORS = OncePerProcess{Vector{Pair{Symbol,String}}}() do
    return [Symbol(name) => hex(Makie.Colors.RGB(rgb ./ 255...)) for (name, rgb) in sort!(collect(Makie.Colors.color_names))]
end
const COLORMAPS = OncePerProcess{Vector{Pair{Symbol,String}}}() do
    names = sort!(filter!(!is_shorter_colormap, Symbol.(collect(Makie.all_gradient_names))); by=name -> (!(name in COMMON_COLORMAPS), lowercase(String(name))))
    return [name => colormap_sample(Makie.to_colormap(name)) for name in names]
end

DataBrowserAPI.widget(::typeof(Makie.:(..)), low::Real, high::Real) = :interval
DataBrowserAPI.widget(text::AbstractString) = occursin(r"^#([0-9a-fA-F]{3,4}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$", text) ? color_widget(parse(Makie.RGBAf, text)) : nothing
DataBrowserAPI.widget(::typeof(Makie.Colors.var"@colorant_str"), text::AbstractString) = color_widget(parse(Makie.RGBAf, text))
DataBrowserAPI.widget(T::Union{Type{<:Makie.Colors.AbstractRGB},Type{<:Makie.Colors.TransparentRGB}}, parts::Real...) = color_widget(T(parts...))
## `(:gray, 0.5)` is a color with an opacity.
function DataBrowserAPI.widget(::typeof(tuple), color::Union{Symbol,AbstractString}, opacity::Real)
    found = DataBrowserAPI.widget(color)
    return found isa Pair && first(found) === :color ? color_widget(Makie.RGBAf(parse(Makie.RGBf, last(found)[1:7]), opacity)) : nothing
end
color_widget(color) = :color => hex(Makie.RGBAf(color), :rrggbbaa)
hex(color, digits...) = "#" * lowercase(Makie.Colors.hex(color, digits...))
colormap_sample(colors) = join((hex(Makie.Colors.RGB(color)) for color in colors[round.(Int, range(1, length(colors), min(12, length(colors))))]), ' ')
# Makie lists some colormaps again with fewer colors, such as `:acton10` and `:Accent_3`. They are left out, as they would fill the list.
is_shorter_colormap(name) = (whole = match(r"^(.*?)_?\d+$", String(name)); whole !== nothing && String(whole[1]) in Makie.all_gradient_names)
const COMMON_COLORMAPS = (:viridis, :magma, :inferno, :plasma, :cividis, :turbo, :batlow, :balance, :grays)
const MARKERS = [:circle => "●", :rect => "■", :diamond => "◆", :utriangle => "▲", :dtriangle => "▼", :ltriangle => "◀", :rtriangle => "▶", :cross => "✚", :xcross => "✖",
    :pentagon => "⬟", :hexagon => "⬢", :star4 => "✦", :star5 => "★", :star6 => "✶", :star8 => "✸", :vline => "|", :hline => "―"]

export ItemPlot, MakieView, GraficoView
public item_plots, figure
public read_plot_file, write_plot_file

end
