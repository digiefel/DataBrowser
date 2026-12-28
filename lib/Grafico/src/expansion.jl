using Tables: Tables

# How `@plot` turns its lines into a `Graphic`: each value that a `mapping` names with a path, such as
# `:data.V`, becomes a `Path` or a `Formula`, and each line becomes a layer of the header. When the
# plot is drawn over its input, each of those values becomes a column of a table of the input's
# items (`resolve`).

# The path a value names, such as `[:data, :V]` for `:data.V`, or `nothing`.
function path(expression)::Union{Nothing,Vector{Symbol}}
    expression isa QuoteNode && expression.value isa Symbol && return [expression.value]
    if Meta.isexpr(expression, :., 2) && expression.args[2] isa QuoteNode
        inner = path(expression.args[1])
        inner === nothing || return [inner; expression.args[2].value]
    end
    return nothing
end

# The paths in an expression, outermost first. The field of `x.name` is a name, not a path.
function paths(@nospecialize(expression))::Vector{Vector{Symbol}}
    p = path(expression)
    p !== nothing && return [p]
    if Meta.isexpr(expression, :., 2) && expression.args[2] isa QuoteNode
        return paths(expression.args[1])
    elseif expression isa Expr
        return unique(reduce(vcat, map(paths, expression.args); init=Vector{Symbol}[]))
    end
    return Vector{Symbol}[]
end

has_data(@nospecialize(expression)) = Meta.isexpr(expression, :call) && expression.args[1] === :data ||
    expression isa Expr && any(has_data, expression.args)

# Replace each value a `mapping` names that holds a path, or that `chosen` accepts, with
# `f(value)`. A label or a transformation after `=>` stays.
function map_mapped(f, expression; chosen=value -> !isempty(paths(value)))
    expression isa Expr || return expression
    if Meta.isexpr(expression, :call) && expression.args[1] === :mapping
        ## A list of values, such as `[:air, :feels]`, has each of them.
        function mapped(value)
            if Meta.isexpr(value, :call) && value.args[1] === :(=>)
                return Expr(:call, :(=>), mapped(value.args[2]), value.args[3:end]...)
            elseif Meta.isexpr(value, :vect)
                return Expr(:vect, map(mapped, value.args)...)
            elseif Meta.isexpr(value, :call) && value.args[1] === :binned
                kw_by(p) = Meta.isexpr(p, :kw, 2) && p.args[1] === :by && Meta.isexpr(p.args[2], :call) && p.args[2].args[1] === :(=>) ?
                    Expr(:kw, :by, mapped(p.args[2])) : p
                arg_b(a) = Meta.isexpr(a, :parameters) ? Expr(:parameters, map(kw_by, a.args)...) :
                    Meta.isexpr(a, :kw) ? kw_by(a) : mapped(a)
                return Expr(:call, :binned, map(arg_b, value.args[2:end])...)
            elseif Meta.isexpr(value, :call) && value.args[1] in (:scaled, :pixels)
                ## These take the name of a role, such as `:x`, which is no column.
                return value
            else
                return chosen(value) ? f(value) : value
            end
        end
        argument(a) = Meta.isexpr(a, :kw) ? Expr(:kw, a.args[1], mapped(a.args[2])) :
            Meta.isexpr(a, :parameters) ? Expr(:parameters, map(argument, a.args)...) : mapped(a)
        return Expr(:call, :mapping, map(argument, expression.args[2:end])...)
    end
    return Expr(expression.head, map(e -> map_mapped(f, e; chosen), expression.args)...)
end

# The value that a mapped value with paths is, as code: `:data.V` is `Path([:data, :V])`, and
# `resistance(:data.V, :data.I)` is a `Formula` of the values of its two paths.
function path_value(value)
    found = paths(value)
    path(value) === nothing || return :($Path($(QuoteNode(only(found)))))
    arguments = [gensym(join(names, '_')) for names in found]
    replaced(e) = path(e) in found ? arguments[findfirst(==(path(e)), found)] :
        e isa Expr ? Expr(e.head, map(replaced, e.args)...) : e
    return :($Formula(($(arguments...),) -> $(replaced(value)), $Path[$((:($Path($(QuoteNode(names)))) for names in found)...)],
        $(QuoteNode(value))))
end

# Whether every occurrence of `reads(e)` inside `expr` lives inside a `mapping(...)` call.
function _only_reads_in_mapping(expr, reads, in_mapping::Bool = false)
    reads(expr) && return in_mapping
    expr isa Expr || return true
    next_in = in_mapping || (Meta.isexpr(expr, :call) && expr.args[1] === :mapping)
    return all(a -> _only_reads_in_mapping(a, reads, next_in), expr.args)
end

function _replace_result_reads(expr, reads, row::Symbol)
    reads(expr) && return Expr(:., row, expr.args[2])
    expr isa Expr || return expr
    return Expr(expr.head, map(a -> _replace_result_reads(a, reads, row), expr.args)...)
end

# The line `line` of a block as code of an `InputLine`: what it adds to the header, or a line that reads
# the result of the named line in `names` that it uses. A line reads a result in its mapping, such as
# `mapping(result.gap, result.count)`, in a shape expression, such as `T(scaled(r.species), r.y) * visual(...)`,
# or draws it directly, such as `f * visual(Lines)`.
function input_line(line, names::Vector{Symbol})
    found = filter(name -> uses(line, name), names)
    isempty(found) && return :($InputLine($(map_mapped(path_value, line)), nothing))
    length(found) == 1 || error("A line reads the values of one named result, not of $(join(found, " and "))")
    name = only(found)
    reads(e) = Meta.isexpr(e, :., 2) && e.args[1] === name && e.args[2] isa QuoteNode
    reads_any(e) = reads(e) || e isa Expr && any(reads_any, e.args)
    if reads_any(line)
        if _only_reads_in_mapping(line, reads)
            ## `result.count` is the path `:count` into each group of `result`.
            paths_of(e) = reads(e) ? e.args[2] : e isa Expr ? Expr(e.head, map(paths_of, e.args)...) : e
            return :($InputLine($(map_mapped(path_value, paths_of(line))), $(QuoteNode(name))))
        end
        row = gensym("row")
        body = _replace_result_reads(line, reads, row)
        return :($InputLine($ResultShape($row -> $body, $(QuoteNode(line))), $(QuoteNode(name))))
    end
    line === name && return :($InputLine(nothing, $(QuoteNode(name))))
    if Meta.isexpr(line, :call) && line.args[1] === :* && line.args[2] === name && !any(a -> uses(a, name), line.args[3:end])
        rest = length(line.args) == 3 ? line.args[3] : Expr(:call, :*, line.args[3:end]...)
        return :($InputLine($rest, $(QuoteNode(name))))
    end
    res_var = gensym("res")
    replace_whole(e) = e === name ? res_var : e isa Expr ? Expr(e.head, map(replace_whole, e.args)...) : e
    body = replace_whole(line)
    return :($InputLine($ResultShape($res_var -> $body, $(QuoteNode(line)), false), $(QuoteNode(name))))
end

# Split `:labels => template` out of a NamedTuple literal expression inside `Scales(role = (; ...))`.
function _split_scale_labels_expr(expr)
    Meta.isexpr(expr, :tuple) || return nothing, expr
    label_expr = nothing
    kept = Any[]
    for arg in expr.args
        if Meta.isexpr(arg, :parameters)
            kept_params = Any[]
            for p in arg.args
                if Meta.isexpr(p, :kw, 2) && p.args[1] === :labels
                    label_expr = p.args[2]
                else
                    push!(kept_params, p)
                end
            end
            isempty(kept_params) || push!(kept, Expr(:parameters, kept_params...))
        elseif Meta.isexpr(arg, :(=), 2) && arg.args[1] === :labels
            label_expr = arg.args[2]
        else
            push!(kept, arg)
        end
    end
    label_expr === nothing && return nothing, expr
    return label_expr, isempty(kept) ? nothing : Expr(:tuple, kept...)
end

function _declare_scale_entry(key::Symbol, value)
    if haskey(_DISALLOWED_SCALE_ROLES, key) || occursin(r"^y[1-9]\d*$", String(key))
        throw(ArgumentError("`$key` is not a setting of Scales"))
    end
    return key => _normalize_scale_value(key, value)
end

# The `Scales(...)`, `Axes(...)`, `Theme(...)` or `theme_blank()`, `Layout(...)`, and `Inspector(...)` lines as the
# keyword arguments of `Graphic`. A scale entry label template (`Scales(color = (; labels = "..."))`)
# becomes a `LegendText`, a function of a `LegendEntry`: a path reads the entry's value in the rows
# of the header, and a name of the block reads that value for the entry's group in the result of its
# line.
function declare_settings(settings, header, header_value::Symbol, names::Vector{Symbol})
    isempty(settings) && return Expr[]
    scales_exprs, templates, axes_exprs = Expr[], Pair{Symbol,Any}[], Expr[]
    theme_expr = nothing
    inspector_expr = nothing
    inset_exprs = Expr[]
    layout_expr = nothing
    for line in filter(is_theme_call, settings)
        next_theme = :($PlotTheme($line))
        theme_expr = theme_expr === nothing ? next_theme : :($_merge_theme($theme_expr, $next_theme))
    end
    for line in filter(line -> line.args[1] === :Axes, settings)
        positional, named = call_arguments(line)
        length(positional) <= 1 || error("Axes got $(length(positional)) arguments, not one")
        call = Expr(:call, GlobalRef(@__MODULE__, :_axes_step), Expr(:parameters, (Expr(:kw, k, v) for (k, v) in named)...), positional...)
        push!(axes_exprs, call)
    end
    for line in filter(line -> line.args[1] === :Inspector, settings)
        inspector_expr = Expr(:call, GlobalRef(@__MODULE__, :Inspector), line.args[2:end]...)
    end
    for line in filter(line -> line.args[1] === :inset, settings)
        push!(inset_exprs, Expr(:call, GlobalRef(@__MODULE__, :inset), line.args[2:end]...))
    end
    for line in filter(line -> line.args[1] === :Layout, settings)
        next_lay = Expr(:call, GlobalRef(@__MODULE__, :Layout), line.args[2:end]...)
        layout_expr = layout_expr === nothing ? next_lay : :($Layout(merge($layout_expr.settings, $next_lay.settings)))
    end
    for line in filter(line -> line.args[1] === :Scales, settings), (key, value) in last(call_arguments(line))
        template, rest = _split_scale_labels_expr(value)
        if template !== nothing
            push!(templates, key => template)
        end
        if rest !== nothing
            push!(scales_exprs, :($_declare_scale_entry($(QuoteNode(key)), $rest)))
        end
    end
    ## The paths the texts read, in order, each a column of the rows of the header.
    reads = Any[]
    for (_, template) in templates
        replace_reads(template, names; onpath=p -> (any(r -> isequal(r, p), reads) || push!(reads, p)), onname=identity)
    end
    has_data(header) && any(p -> length(path(p)) > 1, reads) &&
        error("`$(first(p for p in reads if length(path(p)) > 1))` of a legend label not found in the data")
    ## The texts share the header with the paths they read, which the plot reads once when drawn.
    rows_of = isempty(reads) ? nothing : :($inherit($header_value, mapping($(map(path_value, reads)...))))
    shared = gensym("rows")
    entry, rows, results = gensym("entry"), gensym("rows"), gensym("results")
    texts = map(templates) do (role, template)
        text = replace_reads(template, names; onpath=p -> :($entry_text($entry, $rows, $(findfirst(r -> isequal(r, p), reads)))),
            onname=name -> :($entry_values($results[$(QuoteNode(name))], $entry)))
        :($(QuoteNode(role)) => $LegendText(($entry, $rows, $results) -> string($text), $shared, $(QuoteNode(template))))
    end
    return [
        Expr(:kw, :scales, :(Pair{Symbol,$NamedArguments}[$(scales_exprs...)])),
        Expr(:kw, :texts, :(let $shared = $rows_of; Pair{Symbol,Any}[$(texts...)] end)),
        Expr(:kw, :theme, theme_expr),
        Expr(:kw, :axes, :(NamedTuple[$(axes_exprs...)])),
        Expr(:kw, :inspector, inspector_expr),
        Expr(:kw, :insets, :($InsetSpec[$(inset_exprs...)])),
        Expr(:kw, :layout, layout_expr)]
end

# A legend text with each path `p` replaced by `onpath(p)` and each name of the block by
# `onname(name)`. The field of `contacts.Rc` is a name, not a path.
function replace_reads(template, names::Vector{Symbol}; onpath, onname)
    replaced(e) = path(e) !== nothing ? onpath(e) :
        e isa Symbol && e in names ? onname(e) :
        Meta.isexpr(e, :., 2) && e.args[2] isa QuoteNode ? Expr(:., replaced(e.args[1]), e.args[2]) :
        e isa Expr ? Expr(e.head, map(replaced, e.args)...) : e
    return replaced(template)
end

# The positional arguments and the keyword arguments of a call, such as a mapping's values and its
# named roles: `([x, y], [role => value])`.
function call_arguments(call)
    positional, named = Any[], Pair{Symbol,Any}[]
    for a in call.args[2:end]
        if Meta.isexpr(a, :parameters)
            append!(named, [b.args[1] => b.args[2] for b in a.args])
        elseif Meta.isexpr(a, :kw)
            push!(named, a.args[1] => a.args[2])
        else
            push!(positional, a)
        end
    end
    return positional, named
end

function uses(@nospecialize(expression), name::Symbol)
    expression === name && return true
    return expression isa Expr && any(e -> uses(e, name), expression.args)
end

# Evaluate the structural inputs of a complete @plot block together. Named
# analysis results remain ordinary Results inside each reactive evaluation.
function bind_plot_inputs(expressions,names=Symbol[])
    sources=Any[]
    arguments=Symbol[]
    function bind(@nospecialize(source))
        index=findfirst(x -> isequal(x,source),sources)
        if index === nothing
            push!(sources,source)
            push!(arguments,gensym("input"))
            index=length(sources)
        end
        arguments[index]
    end
    reads_result(@nospecialize(e))=any(name -> uses(e,name),names)
    function selector(@nospecialize(e))
        reads_result(e) && return e
        Meta.isexpr(e, :parameters) && return Expr(:parameters, Any[selector(a) for a in e.args]...)
        Meta.isexpr(e, :kw) && return Expr(:kw, e.args[1], selector(e.args[2]))
        if (e isa Symbol || e isa Expr) && isempty(paths(e))
            return bind(e)
        elseif Meta.isexpr(e,:call)
            return Expr(:call,e.args[1],Any[selector(a) for a in e.args[2:end]]...)
        end
        e
    end
    function rewrite(@nospecialize(e))
        e isa Expr || return e
        e.head in (:quote,:function,:->) && return e
        if Meta.isexpr(e,:call,2) && e.args[1] === :data && !reads_result(e.args[2])
            code = QuoteNode(Base.remove_linenums!(deepcopy(e.args[2])))
            return Expr(:call,:data,Expr(:parameters,Expr(:kw,:code,code)),bind(e.args[2]))
        elseif any(has_data,expressions) && Meta.isexpr(e,:call) && e.args[1] === :mapping
            argument(@nospecialize(a))=Meta.isexpr(a,:kw) ? Expr(:kw,a.args[1],selector(a.args[2])) :
                Meta.isexpr(a,:parameters) ? Expr(:parameters,Any[argument(x) for x in a.args]...) : selector(a)
            return Expr(:call,:mapping,Any[argument(a) for a in e.args[2:end]]...)
        end
        Expr(e.head,Any[rewrite(a) for a in e.args]...)
    end
    rewritten=Any[rewrite(expr) for expr in expressions]
    wrap(@nospecialize(body))=isempty(sources) ? body :
        Expr(:call,_lift_call,Expr(:->,Expr(:tuple,arguments...),body),sources...)
    rewritten,wrap
end

# Drawing a plot over its input: each value that a mapping reads, a `Path` or a `Formula`, becomes a
# column of a table of the items.

# Whether `data(value)` is a collection of items whose paths can be unnested, rather than an
# ordinary table: any value that is not a table, such as a named tuple whose `data` holds a named
# tuple of columns. Downstream packages may specialize this for custom item collections.
is_item_source(value) = !Tables.istable(value)
is_item_source(::Union{Nothing,Columns,Pregrouped,Items}) = false

"""
    sample_columns(input) -> Union{Nothing,NamedTuple}

The values that the paths of a plot can read from `input`, the items that `Figure(plot, input)`
draws, for a plot editor to list: a column for each path, named as the path is written without
its colon, such as `chip` for `:chip` and `data.V` for `:data.V`, with the first values of that
path. `nothing` when `input` gives no columns. Downstream packages may add methods for custom inputs.
"""
sample_columns(_) = nothing

# `layer` with each value of its mapping that reads paths, a `Path` or a `Formula`, replaced by
# `f(value)`. A title or a function after `=>` stays, and a list of values, such as
# `[:air, :feels]`, has each of them replaced.
function map_paths(f, layer::Layer)
    return Layer(layer.steps, layer.data, Any[path_mapped(f, v) for v in layer.positional],
        NamedArguments(k => path_mapped(f, v) for (k, v) in pairs(layer.named)), layer.inherited)
end

# A value of a mapping with each path it reads, a `Path` or a `Formula`, replaced by `f(path)`.
path_mapped(f, value::Pair) = path_mapped(f, first(value)) => last(value)
path_mapped(f, value::AbstractVector) =
    any(v -> v isa Union{Pair,Path,Formula}, value) ? map(v -> path_mapped(f, v), value) : value
path_mapped(f, value::Union{Path,Formula}) = f(value)
path_mapped(f, value::Binned) = Binned(
    path_mapped(f, value.selector),
    value.edges,
    value.by isa Pair ? path_mapped(f, first(value.by)) => last(value.by) : value.by,
    value.rev,
)
path_mapped(f, value) = value
map_paths(f, layers::Layers) = Layers([map_paths(f, layer) for layer in layers.layers])

# Whether the mapping of `layer` reads paths of the input: it has no data and reads a path.
function reads_input(layer::Union{Layer,Layers})::Bool
    layer isa Layers && return any(reads_input, layer.layers)
    found = Ref(false)
    layer.data === nothing && map_paths(value -> (found[] = true; value), layer)
    return found[]
end
reads_input(_) = false

# The table of the values that the mapping of `layer` reads from `items`, one column for each, the
# layer with each value replaced by the name of its column and without data, and the columns, as
# `name => value`; or `nothing` if the mapping reads no paths.
function tabulate(layer::Union{Layer,Layers}, items)
    found, order = Dict{String,Any}(), String[]
    ## The formulas of the mapping, such as `mean(:air)`: their results are no paths, but the columns that they read are.
    formulas = [parts(computation) for l in (layer isa Layers ? layer.layers : [layer]) for step in l.steps
        if step isa Apply && step.rows for computation in step.computations]
    computed = Set(name for (_, _, name) in formulas)
    is_computed(value) = value isa Path && length(value.names) == 1 && only(value.names) in computed
    map_paths(layer) do value
        is_computed(value) && return value
        text = string(value)
        haskey(found, text) || (found[text] = value; push!(order, text))
        return value
    end
    for (source, _, _) in formulas, name in (source isa AbstractVector ? source : (source,))
        any(value -> value isa Path && last(value.names) === name, values(found)) && continue
        found[string(Path([name]))] = Path([name])
        push!(order, string(Path([name])))
    end
    isempty(order) && return nothing
    ## A path's column is named after its last part, unless another column has that name too.
    short(t) = found[t] isa Path ? String(last(found[t].names)) : t
    names = Dict(t => Symbol(count(==(short(t)), map(short, order)) == 1 ? short(t) : lstrip(t, ':')) for t in order)
    columns = Pair{Symbol,Any}[Pair{Symbol,Any}(names[t], found[t]) for t in order]
    rewritten = map_paths(value -> is_computed(value) ? only(value.names) : names[string(value)], layer)
    without_data(l) = Layer(l.steps, nothing, l.positional, l.named, l.inherited)
    rewritten = rewritten isa Layers ? Layers(map(without_data, rewritten.layers)) : without_data(rewritten)
    return Points(columns)(items), rewritten, columns
end

# The column of a table that a path names, such as `:Wafer`.
column_name(path::Path) = length(path.names) == 1 ? only(path.names) :
    error("`$path` not found in the data")
column_name(formula::Formula) = error("`$formula` is not a column")

function _push_faceted_mark!(out::Vector{Layer}, val, ftable::NamedTuple, facet_named::Vector{Pair{Symbol,Any}})
    shape_obj = val isa AbstractMark ? val : (val isa Layer ? fixed_shape(val) : nothing)
    if shape_obj !== nothing
        pm_kw = val isa AnnotationMark ? (; autolimits = val.autolimits, inspectable = val.inspectable) : (;)
        for p in primitives(shape_obj)
            push!(out, data(merge(ftable, (; _mark = [verbatim(p)]))) * mapping(:_mark; facet_named...) * visual(PlacedMark; pm_kw...))
        end
    else
        append!(out, _layers(drawable(val)))
    end
end

function _slice_result(result::Result, indices::Vector{Int})::Result
    table = getfield(result, :table)
    sub_table = Table(k => table[k][indices] for k in keys(table))
    return Result(sub_table, getfield(result, :positional), getfield(result, :named), getfield(result, :keys))
end

function _resolve_result_shape(rs::ResultShape, result::Result)
    table = getfield(result, :table)
    n = length(result)
    n == 0 && return Layers(Layer[])
    facet_named = Pair{Symbol,Any}[p for p in getfield(result, :named) if first(p) in (:col, :row, :wrap)]
    out = Layer[]
    if !rs.per_row
        if isempty(facet_named)
            val = Base.invokelatest(rs.fn, result)
            (val === nothing || val === false) && return Layers(Layer[])
            append!(out, _layers(drawable(val)))
        else
            facet_cols = [column(v) for (_, v) in facet_named]
            row_keys = [Tuple(table[c][i] for c in facet_cols) for i in 1:n]
            for idxs in group_rows(row_keys)
                sub = _slice_result(result, idxs)
                val = Base.invokelatest(rs.fn, sub)
                (val === nothing || val === false) && continue
                ftable = (; (c => [table[c][first(idxs)]] for c in facet_cols)...)
                _push_faceted_mark!(out, val, ftable, facet_named)
            end
        end
        return Layers(out)
    end
    for i in 1:n
        row = (; (k => table[k][i] for k in keys(table))...)
        val = Base.invokelatest(rs.fn, row)
        (val === nothing || val === false) && continue
        if isempty(facet_named)
            append!(out, _layers(drawable(val)))
        else
            ftable = (; (column(v) => [table[column(v)][i]] for (_, v) in facet_named)...)
            _push_faceted_mark!(out, val, ftable, facet_named)
        end
    end
    return Layers(out)
end

# The layers of the line over `input`, after their computations. A layer without data reads
# its paths from the input's items, and a layer of `data(items)` from those items; a layer of a
# table names its columns. A line that reads a result in `results` takes its values from the result's
# groups. `axes` gives the settings of an axis by its name, which the analyses take.
function resolve(line::InputLine, input, results::Dict{Symbol,Any}, axes; header=nothing)
    if line.result !== nothing
        result = results[line.result]
        line.layer isa ResultShape && return _resolve_result_shape(line.layer, result)
        header isa Layer && line.layer isa Layer && isempty(line.layer.positional) && reads_input(line.layer) &&
            return resolve(joined(header, line.layer, result, input), nothing, axes)
        tabulated = line.layer isa Union{Layer,Layers} ? tabulate(line.layer, result) : nothing
        tabulated === nothing || return lined_up(over_result(result, tabulated[1], tabulated[2]), axes)
        return resolve(inherit(Layer(), line.layer === nothing ? result : result * line.layer), nothing, axes)
    end
    of_items(layer::Layer) = ((table, items, points) = with_rows(layer, input); resolve(table, items, axes, points))
    line.layer isa Layers && return foldl(+, map(of_items, line.layer.layers))
    line.layer isa Layer && return of_items(line.layer)
    return resolve(line.layer, nothing, axes)
end

# The layer over a table: its own, or that of the values its paths read from the items of `input` or of
# `data(items)`. Also gives these items and, for those of `input`, the code of the points, with which the
# workspace computes the analyses again when the items change.
function with_rows(layer::Layer, input)
    layer.data === nothing || layer.data isa Items || return map_paths(column_name, layer), nothing, nothing
    items = layer.data === nothing ? input : layer.data.source
    tabulated = tabulate(layer, items)
    tabulated === nothing && return layer, nothing, nothing
    table, rewritten, columns = tabulated
    return data(table) * rewritten, items, layer.data === nothing ? Points(columns) : nothing
end

# A line that sets no positions and reads columns of a result, such as `mapping(color = f.b)`, over
# the rows of `header`: each row takes the value of its group in the result, the one value of the
# result's rows whose group columns, such as `species`, equal the row's.
function joined(header::Layer, line::Layer, result::Result, input)::Layer
    if header.data === nothing || header.data isa Items
        tabulated = tabulate(header, header.data === nothing ? input : header.data.source)
        tabulated === nothing && error("A line that reads a result takes the rows of the header, which reads no columns")
        base, header = Tables.columntable(tabulated[1]), tabulated[2]
    else
        base, header = Tables.columntable((header.data::Columns).columns), map_paths(column_name, header)
        header = Layer(header.steps, nothing, header.positional, header.named, header.inherited)
    end
    table = getfield(result, :table)
    keyed = [k for k in getfield(result, :keys) if haskey(base, k)]
    reads = Symbol[]
    map_paths(value -> (value isa Path && push!(reads, column_name(value)); value), line)
    count = isempty(base) ? 0 : length(first(base))
    added = map(unique(reads)) do name
        haskey(table, name) || no_column(name)
        values = map(1:count) do row
            found = unique([table[name][r] for r in 1:length(result) if all(k -> isequal(table[k][r], base[k][row]), keyed)])
            length(found) == 1 || error("A row of the header takes one value of $name from the result, the value of its " *
                "group; its group has $(length(found))")
            only(found)
        end
        name => identity.(values)
    end
    renamed = Dict(name => (haskey(base, name) ? Symbol("result.", name) : name) for name in unique(reads))
    rows = merge(base, (; (renamed[name] => values for (name, values) in added)...))
    line = map_paths(value -> renamed[column_name(value)], line)
    return data(rows) * inherit(header, line)
end

# The text of each legend entry over `input`: the rows of the header with the paths the text reads,
# which `rows` keeps for each header, and the named results in `results`.
function resolve(text::LegendText, input, results::Dict{Symbol,Any}, rows::IdDict{Layer,LegendRows})
    header = text.header
    header === nothing && return entry -> text.text(entry, nothing, results)
    found = get!(rows, header) do
        table, rewritten = header.data === nothing || header.data isa Items ?
            tabulate(header, header.data === nothing ? input : header.data.source) :
            ((header.data::Columns).columns, map_paths(column_name, header))
        LegendRows(Tables.columntable(table), collect(rewritten.named),
            Symbol[column(value) for value in rewritten.positional])
    end
    return entry -> text.text(entry, found, results)
end

"""
    resolve(plot::Graphic, input) -> Graphic

The plot drawn over `input`: its named lines run in order, then its lines read the values of
`input`, or of the results of the named lines, and its legend texts and annotations take those
results. A plot with data of its own, such as `data(df)`, has nothing to read and stays as it is.
"""
function resolve(given::Graphic, input, results=Dict{Symbol,Any}(); axes=nothing)
    ## The block that settles the places of the axes takes them from its lines; its terms take them from it.
    plot = axes === nothing ? with_places(given)::Graphic : given
    settings = axes === nothing ? axis_settings(plot) : axes
    axes === nothing && learn_places(plot, get(panel_settings(plot), :places, SamePlaces[]), input, settings)
    roles = role_settings(plot, settings)
    results = copy(results)
    for (name, line) in plot.steps
        results[name] = resolve(inherited(plot, line), input, results, roles)
    end
    rows = IdDict{Layer,LegendRows}()
    texts = Pair{Symbol,Any}[Pair{Symbol,Any}(role, text isa LegendText ? resolve(text, input, results, rows) : text) for (role, text) in plot.texts]
    ## A line with settings of its own computes with them, and takes the others from the block. The
    ## settings of an axis are those of all lines, which share it.
    block = Accessors.@set plot.texts = texts
    lines = PlotLine[term(line) !== nothing && line.layers isa InputLine ?
        PlotLine(resolve(under(block, own_plot(plot, line.layers)), input, results; axes=roles), Symbol[], line.drawn) : line.layers isa InputLine ?
        PlotLine(resolve(complete(inherited(plot, line.layers)), input, results, roles; header=plot.header), shared_roles(plot, line.layers), line.drawn,
            line.layers.result) : line
        for line in plot.lines]
    check_shapes(Any[inherited(plot, line.layers).layer for line in plot.lines if line.layers isa InputLine && term(line) === nothing], roles)
    return Accessors.setproperties(plot; lines, steps=Pair{Symbol,InputLine}[], texts)::Graphic
end

"""
    results(plot) -> NamedTuple

The tables that the named lines of `plot` compute, such as `f` in `f = apply(...)`, by name. A
plot that reads paths of its items takes them as `results(plot, items)`.
"""
function results(plot::Graphic, input=nothing)
    plot = with_places(plot)
    axes = role_settings(plot, axis_settings(plot))
    learn_places(plot, get(panel_settings(plot), :places, SamePlaces[]), input, axes)
    found = Dict{Symbol,Any}()
    for (name, line) in plot.steps
        found[name] = resolve(inherited(plot, line), input, found, axes)
    end
    return (; (name => found[name] for (name, _) in plot.steps)...)
end

# The line `line` of `plot` as a layer of the header: its positions replace the header's, and its
# named roles add to the header's. A line that reads a named result takes nothing from the header.
inherited(plot::Graphic, line::InputLine) = line.result !== nothing || plot.header === nothing ? line :
    InputLine(inherit(plot.header, line.layer), nothing)

# The plot that `line`, which has settings of its own, draws in the block `plot`, with the header of the
# block or the named result that it reads.
function own_plot(plot::Graphic, line::InputLine)::Graphic
    own = line.layer::Graphic
    (own.theme === nothing && own.inspector === nothing && own.layout === nothing) || plot.header === nothing || throw(ArgumentError(
        "`Theme`, `Inspector` and `Layout` set the whole panel. In a block, write them on a line of their own."))
    line.result === nothing || return Accessors.setproperties(own; header=plot.header,
        lines=[PlotLine(InputLine(inner.layers.layer, line.result), inner.shared, inner.drawn, inner.name) for inner in own.lines])
    plot.header === nothing && return own
    return Accessors.@set own.header = own.header === nothing ? plot.header : inherit(plot.header, own.header)
end

# The line with an empty layer in place of each layer that lacks arguments, so that it draws nothing.
# In the plot editor, the user maps the arguments one by one: `visual(Lines)` under `mapping(x = :a)`
# waits for y, and under `mapping(color = :a)` for y or for x and y.
complete(line::InputLine) = line.result === nothing ? InputLine(complete(line.layer), nothing) : line
complete(layer::Layer) = lacks_arguments(layer) ? Layer() : layer
complete(layers::Layers) = Layers(map(complete, layers.layers))
complete(layer) = layer

# Whether a layer gives its arguments by name, and on one of its axes, such as `y2`, none of the forms
# of its plot type is complete yet.
function lacks_arguments(layer::Layer)::Bool
    visuals = layer.steps
    all(step -> step isa Visual, visuals) || return false
    isempty(layer.positional) && all(v -> isempty(v.arguments), visuals) || return false
    plottype = drawn_plottype(layer)
    forms = plottype === nothing ? POINT_SIGNATURES : signatures(plottype)::Forms
    forms === nothing && return false
    names = _names(forms)
    fixed = Symbol[name for v in visuals for name in keys(v.fixed)]
    return any(per_axis(layer)) do (_, on_axis)
        given = Symbol[name for name in union(keys(on_axis.named), fixed) if name in names]
        !any(form -> issetequal(form, given), forms) && any(form -> issubset(given, form), forms)
    end
end

# The named roles of the header of `plot` that `line` takes: those its own mapping does not set.
function shared_roles(plot::Graphic, line::InputLine)::Vector{Symbol}
    return setdiff(named_roles(plot.header), named_roles(line.layer))
end

# The roles that the mapping of a layer, or of the layers of a sum, names.
named_roles(layer::Layer)::Vector{Symbol} = Symbol[role for role in keys(layer.named) if role isa Symbol]
named_roles(layers::Layers)::Vector{Symbol} = union(Symbol[], map(named_roles, layers.layers)...)
named_roles(_)::Vector{Symbol} = Symbol[]

# Whether `plot` reads paths of an input that `Figure(plot, input)` gives, such as `:data.V`.
function takes_input(plot::Graphic)
    any(takes_input ∘ last, plot.cells) && return true
    reads(line::InputLine) = line.result === nothing && (term(line) === nothing ? reads_input(inherited(plot, line).layer) : takes_input(own_plot(plot, line)))
    return any(line -> line.layers isa InputLine && reads(line.layers), plot.lines) ||
        any(reads ∘ last, plot.steps) ||
        any(((_, text),) -> text isa LegendText && reads_input(text.header), plot.texts)
end
takes_input(_) = false

"""
    has_data(plot::Graphic) -> Bool

Return `true` if `plot` carries its own data table (for example via `data(df)` in its header or in
a layer), or `false` if it is a data-less template awaiting `data(items) * plot`.
"""
function has_data(plot::Graphic)
    own(layer::Layer) = layer.data isa Union{Columns,Pregrouped}
    own(layers::Layers) = any(own, layers.layers)
    own(term::Graphic) = has_data(term)
    own(_) = false
    return own(plot.header) || any(line -> line.layers isa InputLine && own(line.layers.layer), plot.lines) || any(own ∘ last, plot.cells)
end

# The type of the values that a mapped value gives the points of the items of `input`, as Julia
# infers it from the types of the values its paths read, without running it; `Any` when it is not
# known. An item's vector gives one value to each of its points. A title after `=>` stays out, and
# a function after it applies to each value.
function value_type(value::Pair, input)
    inner, after = value_type(first(value), input), last(value)
    f = after isa Pair ? first(after) : after
    return f isa Function ? Base.infer_return_type(f, Tuple{inner}) : inner
end
value_type(path::Path, input) = point_type(eltype(path(input)))
value_type(formula::Formula, input) =
    point_type(Base.infer_return_type(formula.f, Tuple{(eltype(path(input)) for path in formula.paths)...}))
value_type(_, _) = Any
point_type(T::Type) = T <: AbstractVector ? eltype(T) : T
