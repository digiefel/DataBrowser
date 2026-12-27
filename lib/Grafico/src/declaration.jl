# A value that a mapping reads from each item of the input, such as `:data.V`, the column `V` of each
# item's data. Called on a collection of items, it gives the value of each item.
struct Path
    names::Vector{Symbol}
end
(path::Path)(items) = foldl(getproperty, path.names; init=items)
Base.show(io::IO, path::Path) = length(path.names) == 1 ? show(io, only(path.names)) : print(io, ":", join(path.names, "."))

# A value computed from paths, such as `resistance(:data.V, :data.I)`: `f` takes the value of each
# path, in order, and runs once for each item. `code` is the expression in the `@plot` block.
struct Formula
    f::Function
    paths::Vector{Path}
    code::Any
end
(formula::Formula)(items) = map(formula.f, (path(items) for path in formula.paths)...)

# The result of a named line of a `@plot` block, such as `f` after `f = apply(...)`, which an
# annotation such as `annotate(LabelBox, f)` takes before the plot is drawn.
struct Named
    name::Symbol
end

# A line of a plot that reads its values when the plot is drawn: `layer` reads paths of the input,
# such as `:data.V`, or of the named result `result`, such as `mapping(f.a)`. With `result` and no
# paths, the line draws that result, as `f * visual(Lines)` does.
struct InputLine
    layer::Any
    result::Union{Nothing,Symbol}
end

# A result-reading overlay or shape expression inside `@plot`, evaluated against a named `apply`
# result at draw time: either once per row (`per_row = true`) or on the whole (per-facet) `Result`.
struct ResultShape
    fn::Function
    code::Any
    per_row::Bool
end
ResultShape(fn::Function, code) = ResultShape(fn, code, true)

# A legend text that reads values of the input or of named results: `text(entry, rows, results)` is
# the text of `entry`. `rows` are the `LegendRows` of `header`, the header's mapping with the paths
# that the text reads, and `results` are the named results of the block. `code` is the expression in
# the `@plot` block, such as `"chip $(:chip)"`.
struct LegendText
    text::Function
    ## The header with the paths that the text reads, or nothing if it reads none.
    header::Union{Nothing,Layer}
    code::Any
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
# `false` layer turns off, and, once the plot is drawn, the named roles that it takes from the header
# and the name of the result it draws, such as `f` for `f * visual(Lines)`.
struct PlotLine
    layers::Any
    shared::Vector{Symbol}
    drawn::Bool
    name::Union{Nothing,Symbol}
    PlotLine(layers, shared::Vector{Symbol}, drawn::Bool, name = nothing) =
        new(layers, shared, drawn && layers !== nothing && layers !== false, name)
end

# A line that gives a Makie theme, such as `Theme(fontsize = 18)` or `theme_blank()`.
is_theme_call(line)::Bool = Meta.isexpr(line, :call) && (line.args[1] === :Theme || startswith(string(line.args[1]), "theme_"))

# The `theme(...)` line of a plot: one of Makie's themes by name, such as `:dark` for `theme_dark` or
# `:default`, or `nothing` for the theme in use, and the settings that change it.
struct PlotTheme
    base::Union{Nothing,Symbol}
    settings::NamedTuple
end

"""
    Graphic(layers) -> Graphic
    Graphic([a b; c d]) -> Graphic
    Graphic([(1, 1) => a, (1, 2) => b, (2, 1:2) => c]) -> Graphic

A Grafico plot. It is either one plot, with its layers, named computations (e.g. `f = apply(...)`) and
settings ([`Axes`](@ref), [`Scales`](@ref), [`Layout`](@ref), [`Inspector`](@ref), insets, and Makie
`Theme`), or a grid of plots.

A `Graphic` created with data renders directly as a `Makie.Figure`; call `Figure(plot)` to obtain
the figure explicitly, or `repr(plot)` to print equivalent [`@plot`](@ref) code. When created
without `data(...)`, a `Graphic` acts as a reusable template that accepts data via
`data(items) * plot`.

Multiply a `Graphic` by [`Axes`](@ref), [`Scales`](@ref), [`Layout`](@ref), [`Inspector`](@ref),
[`annotate`](@ref), [`inset`](@ref), or a Makie `Theme` to customize the whole plot.

Add plots to draw them in one panel, as in `a * Scales(color = :thermal) + b * Scales(color = :blues)`.
Plots with equal `Scales` share a scale, and the others have a legend or colorbar of their own. Plots share
the axes that they both name: two plots with `y` draw on one axis, while `y2` is another one. It is an
error if they give conflicting settings to one axis or to the panel, such as two titles.

## Grids of plots

`Graphic` takes the same contents as Makie's `S.GridLayout`, which places them:

- `Graphic([a b; c d])`: a matrix, with one plot in each cell. `nothing` leaves a cell empty.
- `Graphic([a, b])`: a vector, as a column.
- `Graphic([(1, 1) => a, (1, 2) => b, (2, 1:2) => c])`: the row and column of each plot. Here `c` spans both columns.

A grid holds plots, shapes, Makie's `S.GridLayout`, `Observable`s of these, and other grids:

```julia
left = Graphic([a; b]) * Layout(rowsizes = [Auto(2), Auto(1)])
Graphic([left c]) * Layout(sharelegend = true)
```

[`Layout`](@ref) sets the sizes and gaps, links the axes, and draws a label or the legend once for all plots. A
`Theme` holds for all plots, and `data(items) * Graphic([a b])` gives the data to each of them. Other settings, such
as `Axes`, belong to a plot in the grid.

Makie's `S.GridLayout([a b])` takes plots too, which it draws at once: they
need their data, and later changes of an `Observable` in their data or mapping have no effect.
"""
struct Graphic
    ## The layer that each line takes its data and mapping from, such as `data(df) * mapping(:x, :y)`
    ## in `@plot data(df) * mapping(:x, :y) begin ... end`; `nothing` for a plot without a block.
    header::Union{Nothing,Layer}
    ## The lines of the plot, drawn in order. Each holds what it adds to the header, until the plot
    ## is drawn: then it holds its layers over the data, after their computations.
    lines::Vector{PlotLine}
    ## The named lines of the block, such as `:f => apply(...)`, in order, which run when the plot is
    ## drawn over its input. Lines, legend texts and annotations read their results by name.
    steps::Vector{Pair{Symbol,InputLine}}
    ## Each role's scale settings, such as `:color => OrderedDict(:palette => [:red, :blue])`.
    scales::Vector{Pair{Symbol,NamedArguments}}
    ## The text of each entry in the section that holds a role: `:color => entry -> text`, or a
    ## `LegendText` until the plot is drawn over its input, set via `Scales(color = (; labels = ...))`.
    texts::Vector{Pair{Symbol,Any}}
    ## Makie theme defaults plus Grafico Legend/Colorbar settings (`position`, `show`, `merge`).
    theme::Union{Nothing,PlotTheme}
    ## The settings of each `Axes(...)` line, in order, such as `(; y = (; scale = log10))`; the
    ## function of the points that a line takes by place is under `points`, and the axis type under `axis`.
    axes::Vector{NamedTuple}
    ## Optional hover inspector configuration set by `Inspector(...)`.
    inspector::Union{Nothing,Inspector}
    ## Zoom inset axis specifications.
    insets::Vector{InsetSpec}
    ## Grid sizes, gaps, linking, and facet layout set by `Layout(...)`.
    layout::Union{Nothing,Layout}
    ## In a grid of plots, the plot at each position, such as `(2, 1:2) => plot`. Such a plot has no lines.
    cells::Vector{Pair{Any,Any}}

    function Graphic(header, lines, steps, scales, texts, theme, axes, inspector, insets, layout, cells)
        if !isempty(cells)
            header === nothing && inspector === nothing && all(isempty, (lines, steps, scales, texts, axes, insets)) || throw(ArgumentError(
                "A grid of plots takes `Layout`, `Theme` and data. Give other settings and layers to a plot in the grid."))
            faceting = layout === nothing ? Symbol[] : filter(in(_FACETING_KEYS), collect(keys(layout.settings)))
            isempty(faceting) || throw(ArgumentError(
                "`$(first(faceting))` arranges the facets of one plot. In a grid, the position of a plot says where it is."))
        end
        return new(header, lines, steps, scales, texts, theme, axes, inspector, insets, layout, cells)
    end
end

Graphic(lines::Vector{PlotLine}; header=nothing, steps=Pair{Symbol,InputLine}[], scales=Pair{Symbol,NamedArguments}[], texts=Pair{Symbol,Any}[],
        theme=nothing, axes=NamedTuple[], inspector=nothing, insets=InsetSpec[],
        layout=nothing, cells=Pair{Any,Any}[]) =
    Graphic(header, lines, steps, scales, texts, theme, axes, inspector, insets, layout, cells)

is_grid(plot::Graphic) = !isempty(plot.cells)

# The plot with `f` applied to the layers of each line, or in a grid, to each plot.
map_layers(f, plot::Graphic) = is_grid(plot) ?
    (Accessors.@set plot.cells = Pair{Any,Any}[position => f(inner) for (position, inner) in plot.cells]) :
    Accessors.@set plot.lines = [PlotLine(f(line.layers), line.shared, line.drawn, line.name) for line in plot.lines]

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
    roles = [role => with_edges(value, table[column(value)]) for (role, value) in rows.roles]
    shown = [role => value for (role, value) in roles if column(value) === name]
    value_in(row) = isempty(shown) ? table[name][row] : category(last(first(shown)), table[name][row])
    entry_rows = filter(eachindex(table[name])) do row
        all(((role, value),) -> !haskey(entry.values, role) || unwrap_isequal(category(value, table[column(value)][row]), entry.values[role]),
            roles)
    end
    found = unique(value_in.(entry_rows))
    length(found) == 1 || error("The legend entry $(describe(entry)) has $(length(found)) values of $name; " *
        "its text can read only a value that the entry determines")
    value = only(found)
    names = isempty(shown) ? Dict{Any,String}() : get(entry.names, first(first(shown)), Dict{Any,String}())
    return get(names, value, string(value))
end

# The values of `result` that the legend entry determines: of the rows whose roles have the entry's
# values, each column that holds one value on all of them, such as a fitted parameter.
function entry_values(result::Result, entry::LegendEntry)::NamedTuple
    table = getfield(result, :table)
    rows = filter(1:length(result)) do row
        all(getfield(result, :named)) do (role, value)
            !haskey(entry.values, role) || unwrap_isequal(category(with_edges(value, table[column(value)]), table[column(value)][row]), entry.values[role])
        end
    end
    isempty(rows) && error("The legend entry $(describe(entry)) matches no row of a result")
    return (; (name => table[name][first(rows)] for name in keys(table)
        if all(row -> isequal(table[name][row], table[name][first(rows)]), rows))...)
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

A list draws several columns on one axis, and `y2`, `y3`, ... or `x2`, `x3`, ... draw a column on an axis of its
own, which [`Axes`](@ref) sets. [`ydims()`](@ref ydims) tells the columns apart, and a title after `=>` names one
of them in the legend:

    mapping(:gap, [:Rp => "V > 0", :Rm => "V < 0"]; y2=:current, color=ydims())

A mapping can also compute with columns, as Julia does with vectors: `:air / 2`, `:air - :feels`,
`:air ./ maximum(:air)`. If each call has a dot, as in `log.(:air)`, it computes for each row. Any other
formula gets the columns of each group, as [`apply`](@ref) does.

With a header and a block, each line of the block is a layer of the header, and the layers are
drawn in order. A line that evaluates to `nothing` or `false` is left out. A block of settings
alone, such as `Theme(fontsize = 20)`, draws the header; a line `nothing` before the settings makes a
plot without lines.

    @plot mapping(:gap, :R; color=:Chip) begin
        visual(Scatter; markersize=6)
        mapping(; marker=:Site) * visual(Scatter)
        mapping(:gap, :R2; color=nothing) * visual(Lines)
    end
"""
macro plot(header, block)
    Meta.isexpr(block, :block) || error("@plot takes a header and a `begin ... end` block of layers")
    ## A line `nothing` draws nothing, and keeps a block of settings from drawing the header.
    nothing_line = :nothing in block.args
    block = Expr(:block, filter(!=(:nothing), block.args)...)
    assigned=Symbol[first(line.args) for line in block.args if Meta.isexpr(line,:(=))]
    header, block = keep_function_code(header, assigned), keep_function_code(block, assigned)
    header, block = column_formulas(header), column_formulas(block)
    (header,block),wrap_data=bind_plot_inputs((header,block),assigned)
    lines = filter(line -> !(line isa LineNumberNode), block.args)
    invisible = [Meta.isexpr(line, :macrocall) && line.args[1] === Symbol("@invisible") for line in lines]
    lines = [hidden ? last(line.args) : line for (line, hidden) in zip(lines, invisible)]
    setting_names = (:Scales, :Axes, :Theme, :Layout, :Inspector, :inset)
    is_setting(line) = Meta.isexpr(line, :call) && (line.args[1] in setting_names || is_theme_call(line))
    statements = filter(line -> Meta.isexpr(line, :(=)), lines)
    names = Symbol[first(statement.args) for statement in statements]
    settings = filter(is_setting, lines)
    header_value = gensym("header")
    ## Each line, named or drawn, adds to the header, or reads the result of a named line.
    steps = [:($(QuoteNode(name)) => $(input_line(value, names))) for (name, value) in (statement.args for statement in statements)]
    drawn = map(filter(((line, _),) -> !Meta.isexpr(line, :(=)) && !(line in settings), collect(zip(lines, invisible)))) do (line, hidden)
        :($PlotLine($(input_line(line, names)), Symbol[], $(!hidden)))
    end
    ## A block of settings alone draws the header. An empty block draws nothing, as a new plot of the
    ## plot editor has no lines until the user adds one.
    isempty(drawn) && !isempty(lines) && !nothing_line && push!(drawn, :($PlotLine($InputLine($Layer(), nothing), Symbol[], true)))
    ## A setting may reference a named line result.
    plot = quote
        $(uses(block, :apply) ? :(apply = $apply) : nothing)
        $header_value = $(map_mapped(path_value, header))
        $((:($name = $Named($(QuoteNode(name)))) for name in names)...)
        $Graphic($PlotLine[$(drawn...)]; header=$header_value, steps=Pair{Symbol,$InputLine}[$(steps...)],
            $(declare_settings(settings, header, header_value, names)...))
    end
    return esc(wrap_data(:(let; $plot end)))
end

# The columns that a mapped value computes with, such as `[:count, :total]` for `:count ./ :total`. A path,
# such as `:data.V`, is no column.
function columns_in(@nospecialize(value))::Vector{Symbol}
    value isa QuoteNode && value.value isa Symbol && return [value.value]
    value isa Expr && value.head !== :-> && !(value.head === :. && !Meta.isexpr(value.args[2], :tuple)) || return Symbol[]
    return unique(Symbol[column for part in value.args for column in columns_in(part)])
end

# A mapped value that computes with columns, as in Julia: `:air / 2`, `mean(:air)` or `log.(:air ./ :feels)`.
# Grafico's own functions, such as `binned(:x)` and `scaled(:y)`, and a `=>` are no computation.
function is_formula(@nospecialize(value))::Bool
    own(e) = Meta.isexpr(e, :call) && (e.args[1] in (:(=>), :apply, :data) || e.args[1] in names(@__MODULE__)) ||
        e isa Expr && any(own, e.args)
    return (Meta.isexpr(value, :call) || Meta.isexpr(value, :., 2) && Meta.isexpr(value.args[2], :tuple)) &&
        !isempty(columns_in(value)) && all(path -> length(path) == 1, paths(value)) && !own(value)
end

# The formula of one row, such as `:count / :total` for `:count ./ :total`, or `nothing` if a call on columns
# has no dot.
function undotted(value)
    value isa Expr && !isempty(columns_in(value)) || return value
    f, arguments = Meta.isexpr(value, :., 2) ? (value.args[1], value.args[2].args) :
        Meta.isexpr(value, :call) && startswith(string(value.args[1]), ".") ? (Symbol(string(value.args[1])[2:end]), value.args[2:end]) : return nothing
    plain = map(undotted, arguments)
    return any(isnothing, plain) ? nothing : Expr(:call, f, plain...)
end

# The title of a formula: `mean(air)` for `mean(:air)`.
formula_title(value) = replace(string(value), r":(?=[[:alpha:]_])" => "")

# A formula as a source, a function of its columns and its title: `:count / :total` is `[:count, :total]`,
# `(count, total) -> count / total` and `"count / total"`. A function stays itself, as `mean` does in `mean(:air)`.
function formula_parts(value)
    found = columns_in(value)
    source = length(found) == 1 ? QuoteNode(only(found)) : Expr(:vect, QuoteNode.(found)...)
    title = formula_title(value)
    Meta.isexpr(value, :call) && all(a -> a isa QuoteNode, value.args[2:end]) && allunique(value.args[2:end]) && return source, value.args[1], title
    ## A variable of the user with the name of a column stays that variable.
    is_used(name, e) = e === name || e isa Expr && any(a -> is_used(name, a), e.args)
    arguments = [is_used(name, value) ? gensym(name) : name for name in found]
    replaced(e) = e isa QuoteNode && e.value in found ? arguments[findfirst(==(e.value), found)] : e isa Expr ? Expr(e.head, map(replaced, e.args)...) : e
    f = Expr(:->, length(arguments) == 1 ? only(arguments) : Expr(:tuple, arguments...), replaced(value))
    return source, :($_coded($f, $(QuoteNode(f)))), title
end

# The mapped values of each `mapping(...)` in `expression`, where a formula works as in Julia. If each of
# its calls on columns has a dot, as in `:count ./ :total`, it computes a value for each row, and
# is the pair `[:count, :total] => f => "count / total"`. Any other formula, such as `:air / 2` or
# `mean(:air)`, gets the whole columns of each group, as `apply` does.
function column_formulas(expression)
    expression isa Expr || return expression
    if Meta.isexpr(expression, :call) && expression.args[1] === :mapping
        computations = Expr[]
        ## `title` is what follows a formula: a title, or the name of its column.
        function formula(value, title)
            per_row = undotted(value)
            source, f, own_title = formula_parts(something(per_row, value))
            per_row === nothing || return :($source => $f => $(something(title, own_title)))
            name = title isa QuoteNode ? title : QuoteNode(Symbol(own_title))
            push!(computations, :($source => $f => $name))
            return title === nothing || title isa QuoteNode ? name : :($name => $title)
        end
        function mapped(value)
            is_formula(value) && return formula(value, nothing)
            Meta.isexpr(value, :vect) && return Expr(:vect, map(mapped, value.args)...)
            Meta.isexpr(value, :call, 3) && value.args[1] === :(=>) || return value
            is_formula(value.args[2]) && return formula(value.args[2], value.args[3])
            return Expr(:call, :(=>), mapped(value.args[2]), value.args[3])
        end
        argument(a) = Meta.isexpr(a, :kw) ? Expr(:kw, a.args[1], mapped(a.args[2])) :
            Meta.isexpr(a, :parameters) ? Expr(:parameters, map(argument, a.args)...) : mapped(a)
        rewritten = Expr(:call, :mapping, map(argument, expression.args[2:end])...)
        isempty(computations) && return rewritten
        return :($rewritten * $(GlobalRef(@__MODULE__, :apply))($(computations...); rows = true))
    end
    return Expr(expression.head, map(column_formulas, expression.args)...)
end

# The plot with its lines over their own data, after their computations, as it is drawn; a plot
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
    (declaration,),wrap_data=bind_plot_inputs((column_formulas(keep_function_code(declaration)),))
    line = :($PlotLine($InputLine($(map_mapped(path_value, declaration)), nothing), Symbol[], true))
    return esc(wrap_data(:($Graphic($PlotLine[$line]))))
end

# The points of a layer with an `apply`, so that a workspace can compute the step again
# when the items change: the value of each column, such as `:data.V` for `:V`. Called on a
# collection of items, it gives their points, with the item of each point in the column `ITEM`.
struct Points
    columns::Vector{Pair{Symbol,Any}}
end
(points::Points)(items) = unnest_items(items; (name => value(items) for (name, value) in points.columns)...)
