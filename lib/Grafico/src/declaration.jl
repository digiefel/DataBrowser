# A value that a mapping reads from each item of the input, such as `:data.V`, the column `V` of each
# item's data. Called on a collection of items, it gives the value of each item.
struct Path
    names::Vector{Symbol}
end
(path::Path)(items) = foldl(getproperty, path.names; init=items)
Base.show(io::IO, path::Path) = print(io, ":", join(path.names, "."))

# A value computed from paths, such as `resistance(:data.V, :data.I)`: `f` takes the value of each
# path, in order, and runs once for each item. `text` is the code as written.
struct Formula
    f::Function
    paths::Vector{Path}
    text::String
end
(formula::Formula)(items) = map(formula.f, (path(items) for path in formula.paths)...)
Base.show(io::IO, formula::Formula) = print(io, formula.text)

# The result of a named line of a `@plot` block, such as `f` after `f = fit(...)`, which a setting
# such as `annotate(:fit_label, f)` takes before the plot is drawn.
struct Named
    name::Symbol
end

# A line of a plot that reads its values when the plot is drawn: `layer` reads paths of the input,
# such as `:data.V`, or of the named result `result`, such as `mapping(f.a)`. With `result` and no
# paths, the line draws that result, as `f * visual(Lines)` does. `yroles` are the roles of y that
# the line draws.
struct InputLine
    layer::Any
    result::Union{Nothing,Symbol}
    yroles::Tuple
end

# A legend text that reads values of the input or of named results: `text(entry, rows, results)` is
# the text of `entry`. `rows` are the `LegendRows` of `header`, the header's mapping with the paths
# that the text reads, and `results` are the named results of the block. `code` is the text as
# written, such as `"chip $(:chip)"`.
struct LegendText
    text::Function
    header::Any
    code::String
end

function inherit end
function resolve end
function over_result end

"""
    mappings(plot) -> Vector{Vector{Symbol}}

For each line of `plot`, drawn or not, the named mappings that its plot types can show, such as
`:color` and `:markersize` for `Scatter`, and those that split it into subplots, such as `:row`. A
plot without a block has one line.
"""
mappings(_) = Vector{Symbol}[]

"""
    scale_kinds(plot) -> Dict{Symbol,Symbol}
    scale_kinds(declaration, input) -> Dict{Symbol,Symbol}

For each named mapping of the lines of `plot`, such as `:color`, whether its scale holds
categories, `:categorical`, or numbers, `:continuous`. The types of a declaration's values are
inferred from the types of `input`, without drawing it. A mapping whose type is not known, or that
holds values of both kinds in different lines, is left out.
"""
scale_kinds(_...) = Dict{Symbol,Symbol}()

"""
    scale_categories(plot) -> Dict{Symbol,Vector{Any}}

For each named mapping of the lines of `plot` that divides the points into groups, such as
`:color`, the values it takes in the points, sorted.
"""
scale_categories(_) = Dict{Symbol,Vector{Any}}()

# A line of a `@plot` block: its layers, whether it is drawn, which `@invisible` or a `nothing` or
# `false` layer turns off, and, once the plot is drawn, the named roles that it takes from the header.
struct PlotLine
    layers::Any
    shared::Vector{Symbol}
    drawn::Bool
    PlotLine(layers, shared::Vector{Symbol}, drawn::Bool) =
        new(layers, shared, drawn && layers !== nothing && layers !== false)
end

# Layers grouped by the y mapping whose scale they use, such as :y or :y3.
struct YScaleLayers
    layers::Vector{Pair{Symbol,Any}}
end

# The `theme(...)` line of a plot: one of Makie's themes by name, such as `:dark` for `theme_dark` or
# `:default`, or `nothing` for the theme in use, and the settings that change it.
struct PlotTheme
    base::Union{Nothing,Symbol}
    settings::NamedTuple
end

"""
A plot: its header, its lines, each with layers of its own, and its settings, as the lines of
[`@plot`](@ref) give them. Each line takes the data and the mapping of the header, unless it sets
its own. A role that a line takes from the header is left out of the layers that cannot show it,
such as `markersize` of a `Lines` layer. Draw it with `figure(plot)`, and print its code with
`repr(plot)`.

A plot without `data(...)` takes its input when it is drawn, with `figure(plot, input)`: the
values of its lines, its named lines such as `f = fit(...)`, and the legend texts that read them
come from that input.
"""
struct Graphic
    ## The layer that each line takes its data and mapping from, such as `data(df) * mapping(:x, :y)`
    ## in `@plot data(df) * mapping(:x, :y) begin ... end`; `nothing` for a plot without a block.
    header::Any
    ## The lines of the plot, drawn in order. Each holds what it adds to the header, until the plot
    ## is drawn: then it holds its layers over the data, after their fits and aggregates.
    lines::Vector{PlotLine}
    ## The named lines of the block, such as `:f => fit(...)`, in order, which run when the plot is
    ## drawn over its input. Lines, legend texts and annotations read their results by name.
    steps::Vector{Pair{Symbol,InputLine}}
    ## Each role's scale settings, such as `:color => (; categories=["72b", "719a"])`.
    scales::Vector{Pair{Symbol,Any}}
    ## The text of each entry in the section that holds a role: `:color => entry -> text`, or a
    ## `LegendText` until the plot is drawn over its input.
    texts::Vector{Pair{Symbol,Any}}
    ## The legend's settings, such as `merge` and `position`.
    legend::NamedTuple
    theme::Union{Nothing,PlotTheme}
    ## The settings of each `coord(...)` line, in order, such as `(; y = (; scale = log10))`; the
    ## function of the points that a line takes by place is under `points`.
    coords::Vector{NamedTuple}
    ## Optional hover inspector configuration set by `inspector(...)`.
    inspector::Union{Nothing,InspectorSpec}
    ## Declarative annotation specs or live Observables attached to the primary axis.
    annotations::Vector{Any}
    ## Zoom inset axis specifications.
    insets::Vector{InsetSpec}
    ## The sizes and gaps of the grid of subplots, set by `layout(...)`.
    layout::Union{Nothing,LayoutSpec}
    ## Colorbar guide settings set by `colorbar(...)`.
    colorbar::NamedTuple
    ## Parsed editable document metadata attached by `@plot`.
    document::Any
end

Graphic(lines::Vector{PlotLine}; header=nothing, steps=Pair{Symbol,InputLine}[], scales=Pair{Symbol,Any}[], texts=Pair{Symbol,Any}[],
        legend=(;), theme=nothing, coords=NamedTuple[], inspector=nothing, annotations=Any[], insets=InsetSpec[],
        layout=nothing, colorbar=(;), document=nothing) =
    Graphic(header, lines, steps, scales, texts, legend, theme, coords, inspector, annotations, insets, layout, colorbar, document)

# The plot with `f` applied to the layers of each line.
map_layers(f, plot::Graphic) =
    Accessors.@set plot.lines = [PlotLine(f(line.layers), line.shared, line.drawn) for line in plot.lines]

# The roles whose values a legend explains, and whose section a legend text names.
const LEGEND_ROLES = (:color, :marker, :linestyle, :markersize, :linewidth)

_build_plot_document(_header, _block, _eval_module, _existing_inspector=nothing) = nothing
const _SKIP_DOCUMENT_ATTACH = Ref(false)
function _copy_ast(@nospecialize(e))
    e isa Expr || return e
    return Expr(e.head, Any[_copy_ast(a) for a in e.args]...)
end

function _attach_plot_document(obj::Graphic, header_expr, block_expr, eval_module::Module)
    _SKIP_DOCUMENT_ATTACH[] && return obj
    return Accessors.@set obj.document = _build_plot_document(header_expr, block_expr, eval_module, obj.inspector)
end

"""
One entry of a legend: the values of the roles in its section, as `role => value`, and the name of
each value of each role in its scale, as `role => (value => name)`.
"""
struct LegendEntry
    values::Dict{Symbol,Any}
    names::Dict{Symbol,Dict{Any,String}}
end

describe(entry::LegendEntry) = join(("$role = $value" for (role, value) in entry.values), ", ")

"""
The values of the header that legend texts read: a table with a column for each of the header's
roles and for each path a text reads, the roles, as `role => value` of the header's mapping with
each value naming its column, and the column of each path a text reads, in order.
"""
struct LegendRows
    table::NamedTuple
    roles::Vector{Pair{Symbol,Any}}
    reads::Vector{Symbol}
end

# The value of the `index`-th path that a legend text reads, that the entry determines: the one value
# of the rows whose roles have the entry's values. A value of a role shows as its scale names it.
function entry_text(entry::LegendEntry, rows::LegendRows, index::Int)::String
    table, name = rows.table, rows.reads[index]
    shown = [role => value for (role, value) in rows.roles if column(value) === name]
    value_in(row) = isempty(shown) ? table[name][row] : category(last(first(shown)), table[name][row])
    entry_rows = filter(eachindex(table[name])) do row
        all(((role, value),) -> !haskey(entry.values, role) || category(value, table[column(value)][row]) == entry.values[role],
            rows.roles)
    end
    found = unique(value_in.(entry_rows))
    length(found) == 1 || error("The legend entry $(describe(entry)) has $(length(found)) values of $name; " *
        "its text can read only a value that the entry determines")
    value = only(found)
    names = isempty(shown) ? Dict{Any,String}() : get(entry.names, first(first(shown)), Dict{Any,String}())
    return get(names, value, string(value))
end

# The one group of `result` that the legend entry determines: the group whose values in the entry's
# roles are the entry's values.
function entry_values(result::Result, entry::LegendEntry)::NamedTuple
    matches(group) = all(getfield(result, :named)) do (role, value)
        !haskey(entry.values, role) || category(value, group[column(value)]) == entry.values[role]
    end
    found = filter(matches, getfield(result, :groups))
    length(found) == 1 || error("The legend entry $(describe(entry)) matches $(length(found)) groups of a " *
        "result; its text can read only a value that the entry determines")
    return only(found)
end

"""
    @plot declaration
    @plot header begin
        layer
        ...
    end

A plot declaration of one panel. Without `data(...)`, the names in `mapping` are paths into the
items the plot is drawn for: `:Device` is a metadata value of each item, and `:data.V` is the
column `V` of each item's data.

    @plot mapping(:data.V, :data.I; color=:Device) * visual(Lines)

The positions can also be named: `mapping(; x=:data.V, y=:data.I, color=:Device)` is the same
mapping. A `y` without `x` draws its values against the vertical axis: `mapping(; y=:gap) *
visual(Hist)` is a histogram whose bars grow to the right, unless the `visual` sets `direction`. A
line with only `y` takes the header's `x`.

A mapping can draw several values on the vertical axis: `y2`, `y3` and so on are drawn as well as
`y`, which can also be named `y1`. `ydims()` maps which of them a point shows, and each title after
`=>` names one of them in the legend:

    mapping(; x=:gap, y=:Rp => "V > 0", y2=:Rm => "V < 0", marker=ydims(), linestyle=ydims())

With a header and a block, each line of the block is a layer of the header, and the layers are
drawn in order. A line that evaluates to `nothing` or `false` is left out.

    @plot mapping(:gap, :R; color=:Chip) begin
        visual(Scatter; markersize=6)
        mapping(; marker=:Site) * visual(Scatter)
        mapping(:gap, :R2; color=nothing) * visual(Lines)
    end
"""
macro plot(header, block)
    Meta.isexpr(block, :block) || error("@plot takes a header and a `begin ... end` block of layers")
    raw_header = _copy_ast(header)
    raw_block = _copy_ast(block)
    assigned=Symbol[first(line.args) for line in block.args if Meta.isexpr(line,:(=))]
    (header,block),wrap_data=bind_plot_inputs((header,block),assigned)
    header_roles_y = y_roles(header)
    raw_lines = filter(line -> !(line isa LineNumberNode), block.args)
    roles_y = [something(y_roles(line), header_roles_y, [:y]) for line in raw_lines]
    header, block = positions_named(header), positions_named(block)
    lines = filter(line -> !(line isa LineNumberNode), block.args)
    invisible = [Meta.isexpr(line, :macrocall) && line.args[1] === Symbol("@invisible") for line in lines]
    lines = [hidden ? last(line.args) : line for (line, hidden) in zip(lines, invisible)]
    statements = filter(line -> Meta.isexpr(line, :(=)), lines)
    names = Symbol[first(statement.args) for statement in statements]
    settings = filter(line -> Meta.isexpr(line, :call) && line.args[1] in (:scales, :legend, :theme, :plot_theme, :coord, :inspector, :annotate, :inset, :layout, :colorbar), lines)
    header_value = gensym("header")
    ## Each line, named or drawn, adds to the header, or reads the result of a named line.
    steps = [:($(QuoteNode(name)) => $(input_line(value, names, ()))) for (name, value) in (statement.args for statement in statements)]
    drawn = map(filter(((line, _, _),) -> !Meta.isexpr(line, :(=)) && !(line in settings), collect(zip(lines, invisible, roles_y)))) do (line, hidden, roles)
        :($PlotLine($(input_line(line, names, roles)), Symbol[], $(!hidden)))
    end
    isempty(drawn) && push!(drawn, :($PlotLine($InputLine($Layer(), nothing, ()), Symbol[], true)))
    ## A setting reads the result of a named line by its name, such as `annotate(:fit_label, f)`.
    plot = quote
        $(uses(block, :fit) ? :(fit = $Fit) : nothing)
        $(uses(block, :aggregate) ? :(aggregate = $Aggregate) : nothing)
        $header_value = $(map_mapped(path_value, header))
        $((:($name = $Named($(QuoteNode(name)))) for name in names)...)
        $Graphic($PlotLine[$(drawn...)]; header=$header_value, steps=Pair{Symbol,$InputLine}[$(steps...)],
            $(declare_settings(settings, header, header_value, names)...))
    end
    attached = :($_attach_plot_document(let; $plot end, $(QuoteNode(raw_header)), $(QuoteNode(raw_block)), @__MODULE__))
    return esc(wrap_data(attached))
end

# The plot with its lines over their own data, after their fits and aggregates, as it is drawn; a plot
# that reads paths of an input stays as it is until it takes that input.
drawn_or_kept(plot::Graphic) = takes_input(plot) ? plot : resolve(plot, nothing)

"""
    @invisible line

Keeps a line of a [`@plot`](@ref) block in the plot without drawing it. Remove `@invisible` to draw
the line again.
"""
macro invisible(line)
    error("@invisible marks a line of a @plot block, such as `@invisible visual(Scatter)`")
end

macro plot(declaration)
    raw_declaration = _copy_ast(declaration)
    (declaration,),wrap_data=bind_plot_inputs((declaration,))
    line = :($PlotLine($InputLine($(map_mapped(path_value, positions_named(declaration))), nothing, ()), Symbol[], true))
    attached = :($_attach_plot_document($Graphic($PlotLine[$line]), $(QuoteNode(raw_declaration)), nothing, @__MODULE__))
    return esc(wrap_data(attached))
end

is_y_scale(name::Symbol) = name === :y || occursin(r"^y[1-9]\d*$", String(name))

# The points of a layer with a fit or an aggregate, so that a workspace can compute the step again
# when the items change: the value of each column, such as `:data.V` for `:V`. Called on a
# collection of items, it gives their points, with the item of each point in the column `ITEM`.
struct Points
    columns::Vector{Pair{Symbol,Any}}
end
(points::Points)(items) = unnest_items(items; (name => value(items) for (name, value) in points.columns)...)
