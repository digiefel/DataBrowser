using Tables: Tables

# How `@plot` turns its lines into a `Graphic`: each value that a `mapping` names with a path, such as
# `:data.V`, becomes a `Path` or a `Formula`, and each line becomes a layer of the header. When the
# plot is drawn over its input, each of those values becomes a column of a table of the input's
# items (`resolve`).

# Preserve the yN identities before positions_named packs their values into one position.
function y_roles(expression)
    call = find_call(expression, :mapping)
    call === nothing && return nothing
    positional, named = call_arguments(call)
    roles = Symbol[key === :y1 ? :y : key for (key, _) in named if is_y_scale(key)]
    length(positional) >= 2 && push!(roles, :y)
    isempty(roles) && return nothing
    sort!(roles; by=role -> role === :y ? 1 : parse(Int, String(role)[2:end]))
    return roles
end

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
        ## A list of values, as `y` and `y2` give, has each of them.
        mapped(value) = Meta.isexpr(value, :call) && value.args[1] === :(=>) ?
            Expr(:call, :(=>), mapped(value.args[2]), value.args[3:end]...) :
            Meta.isexpr(value, :vect) ? Expr(:vect, map(mapped, value.args)...) :
            chosen(value) ? f(value) : value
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

# The line `line` of a block as code of an `InputLine`: what it adds to the header, or a line that reads
# the result of the named line in `names` that it uses. A line reads a result in its mapping, such as
# `mapping(result.gap, result.count)`, or draws it, such as `f * visual(Lines)`.
function input_line(line, names::Vector{Symbol}, yroles)
    roles = QuoteNode(Tuple(yroles))
    found = filter(name -> uses(line, name), names)
    isempty(found) && return :($InputLine($(map_mapped(path_value, line)), nothing, $roles))
    length(found) == 1 || error("A line reads the values of one named result, not of $(join(found, " and "))")
    name = only(found)
    reads(e) = Meta.isexpr(e, :., 2) && e.args[1] === name && e.args[2] isa QuoteNode
    reads_any(e) = reads(e) || e isa Expr && any(reads_any, e.args)
    if reads_any(line)
        ## `result.count` is the path `:count` into each group of `result`.
        paths_of(e) = reads(e) ? e.args[2] : e isa Expr ? Expr(e.head, map(paths_of, e.args)...) : e
        return :($InputLine($(map_mapped(path_value, paths_of(line))), $(QuoteNode(name)), $roles))
    end
    line === name && return :($InputLine(nothing, $(QuoteNode(name)), $roles))
    if Meta.isexpr(line, :call) && line.args[1] === :* && line.args[2] === name && !any(a -> uses(a, name), line.args[3:end])
        rest = length(line.args) == 3 ? line.args[3] : Expr(:call, :*, line.args[3:end]...)
        return :($InputLine($rest, $(QuoteNode(name)), $roles))
    end
    error("A line of @plot reads the result `$name` in a mapping, such as `mapping($name.x)`, or draws it, " *
        "such as `$name * visual(Lines)`; `$line` does neither")
end

# The `scales(...)`, `legend(...)` and `theme(...)` lines as the keyword arguments of `Graphic`. A
# legend text becomes a `LegendText`, a function of a `LegendEntry`: a path reads the entry's value
# in the rows of the header, the value named `header_value`, and a name of the block reads that value
# for the entry's group in the result of its line.
function declare_settings(settings, header, header_value::Symbol, names::Vector{Symbol})
    isempty(settings) && return Expr[]
    scales, templates, legend, theme, coords = Expr[], Pair{Symbol,Any}[], Expr[], nothing, Expr[]
    inspector_expr = nothing
    ann_exprs, inset_exprs = Expr[], Expr[]
    layout_expr = nothing
    colorbar_exprs = Expr[]
    for line in filter(line -> line.args[1] in (:theme, :plot_theme), settings)
        base, named = call_arguments(line)
        theme = :($PlotTheme($(isempty(base) ? nothing : only(base)), $(Expr(:tuple, Expr(:parameters, (Expr(:kw, k, v) for (k, v) in named)...)))))
    end
    for line in filter(line -> line.args[1] === :coord, settings)
        positional, named = call_arguments(line)
        length(positional) <= 1 || error("coord takes one function of the points, such as `coord((x, y) -> (y, x))`")
        points = [Expr(:kw, :points, f) for f in positional]
        push!(coords, Expr(:tuple, Expr(:parameters, points..., (Expr(:kw, k, v) for (k, v) in named)...)))
    end
    for line in filter(line -> line.args[1] === :inspector, settings)
        inspector_expr = Expr(:call, GlobalRef(@__MODULE__, :inspector), line.args[2:end]...)
    end
    for line in filter(line -> line.args[1] === :annotate, settings)
        push!(ann_exprs, Expr(:call, GlobalRef(@__MODULE__, :annotate), line.args[2:end]...))
    end
    for line in filter(line -> line.args[1] === :inset, settings)
        push!(inset_exprs, Expr(:call, GlobalRef(@__MODULE__, :inset), line.args[2:end]...))
    end
    for line in filter(line -> line.args[1] === :layout, settings)
        layout_expr = Expr(:call, GlobalRef(@__MODULE__, :layout), line.args[2:end]...)
    end
    for line in filter(line -> line.args[1] === :colorbar, settings)
        for (key, value) in last(call_arguments(line))
            push!(colorbar_exprs, Expr(:kw, key, value))
        end
    end
    for line in filter(line -> !(line.args[1] in (:theme, :plot_theme, :coord, :inspector, :annotate, :inset, :layout, :colorbar)), settings), (key, value) in last(call_arguments(line))
        line.args[1] === :scales ? push!(scales, :($(QuoteNode(key)) => $value)) :
        key in LEGEND_ROLES ? push!(templates, key => value) : push!(legend, Expr(:kw, key, value))
    end
    ## The paths the texts read, in order, each a column of the rows of the header.
    reads = Any[]
    for (_, template) in templates
        replace_reads(template, names; onpath=p -> (any(r -> isequal(r, p), reads) || push!(reads, p)), onname=identity)
    end
    has_data(header) && any(p -> length(path(p)) > 1, reads) &&
        error("A legend text of a plot of data(...) reads its columns by name, such as :Wafer")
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
        Expr(:kw, :scales, :(Pair{Symbol,Any}[$(scales...)])),
        Expr(:kw, :texts, :(let $shared = $rows_of; Pair{Symbol,Any}[$(texts...)] end)),
        Expr(:kw, :legend, Expr(:tuple, Expr(:parameters, legend...))),
        Expr(:kw, :theme, theme),
        Expr(:kw, :coords, :(NamedTuple[$(coords...)])),
        Expr(:kw, :inspector, inspector_expr),
        Expr(:kw, :annotations, :(Any[$(ann_exprs...)])),
        Expr(:kw, :insets, :($InsetSpec[$(inset_exprs...)])),
        Expr(:kw, :layout, layout_expr),
        Expr(:kw, :colorbar, Expr(:tuple, Expr(:parameters, colorbar_exprs...)))]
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

# The first call of `name` in an expression, such as `mapping(...)`, or `nothing`.
function find_call(@nospecialize(expression), name::Symbol)
    Meta.isexpr(expression, :call) && expression.args[1] === name && return expression
    expression isa Expr || return nothing
    for argument in expression.args
        found = find_call(argument, name)
        found === nothing || return found
    end
    return nothing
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

# The expression with each `mapping` that names its positions, such as `mapping(; x=:gap, y=:R)`,
# written with positions, `mapping(:gap, :R)`. A `y` without `x` keeps `nothing` as its `x`: a line
# takes the header's `x` there, and drawing reads it as `y` alone. `y2`, `y3` and so on add values
# to `y`, which `y1` also names: the position is then their list, `[y, y2]`, and `ydims()` maps
# which of them a point comes from, as `dims(1)`.
function positions_named(@nospecialize(expression))
    expression isa Expr || return expression
    expression = Expr(expression.head, Any[positions_named(a) for a in expression.args]...)
    Meta.isexpr(expression, :call) && expression.args[1] === :mapping || return expression
    positional, named = call_arguments(expression)
    ## The position and the number of a named position, such as `(2, 3)` for `y3`, or `nothing`.
    function position(name::Symbol)
        found = match(r"^([xyz])(\d*)$", String(name))
        found === nothing && return nothing
        return findfirst(==(found[1]), ("x", "y", "z")), isempty(found[2]) ? 1 : parse(Int, found[2])
    end
    any(((name, _),) -> position(name) !== nothing, named) || return expression
    slots = Any[positional...]
    for index in 1:3
        values = sort([(position(name)[2], name, value) for (name, value) in named
            if position(name) !== nothing && position(name)[1] == index])
        isempty(values) && continue
        ## A position written by place is the first value, such as y in `mapping(:gap, :R; y2=:R2)`.
        index <= length(slots) && slots[index] !== nothing && pushfirst!(values, (1, :place, slots[index]))
        numbers = first.(values)
        allunique(numbers) || error("`mapping` has the same position twice, such as y and y1, or y by place and by name")
        index != 2 && length(values) > 1 && error("`mapping` takes several values of y, but not yet of $(("x", "y", "z")[index])")
        append!(slots, fill(nothing, max(0, index - length(slots))))
        slots[index] = length(values) == 1 ? values[1][3] : Expr(:vect, last.(values)...)
    end
    gap = findfirst(isnothing, slots[2:end])
    gap === nothing || error("`mapping` has z without y")
    rest = [Expr(:kw, name, dimension_selector(value)) for (name, value) in named if position(name) === nothing]
    return Expr(:call, :mapping, Expr(:parameters, rest...), slots...)
end

function uses(@nospecialize(expression), name::Symbol)
    expression === name && return true
    return expression isa Expr && any(e -> uses(e, name), expression.args)
end

# Resolve the grammar's y-series selector before lifting runtime inputs. The
# marker also occurs inside labels and transformed mappings.
function dimension_selector(@nospecialize(e))
    Meta.isexpr(e, :call) && e.args == [:ydims] && return :(dims(1))
    e isa Expr || return e
    return Expr(e.head, Any[dimension_selector(a) for a in e.args]...)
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
        e = dimension_selector(e)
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
# ordinary table. Packages such as DataBrowserPlots specialize this for `ItemTable`.
is_item_source(_) = false

"""
    sample_columns(input) -> Union{Nothing,NamedTuple}

The values that the paths of a plot can read from `input`, the items that `figure(plot, input)`
draws, for the plot editor to list: a column for each path, named as the path is written without
its colon, such as `chip` for `:chip` and `data.V` for `:data.V`, with the first values of that
path. `nothing` when `input` gives no columns. Packages such as DataBrowserPlots add methods for
their items.
"""
sample_columns(_) = nothing

# `layer` with each value of its mapping that reads paths, a `Path` or a `Formula`, replaced by
# `f(value)`. A title or a function after `=>` stays, and a list of values, as `y` and `y2` give, has
# each of them replaced.
function map_paths(f, layer::Layer)
    mapped(value::Pair) = mapped(first(value)) => last(value)
    mapped(value::AbstractVector) = any(v -> v isa Union{Pair,Path,Formula}, value) ? map(mapped, value) : value
    mapped(value::Union{Path,Formula}) = f(value)
    mapped(value) = value
    return Layer(layer.transformation, layer.data, Any[mapped(v) for v in layer.positional],
        NamedArguments(collect(keys(layer.named)), Any[mapped(v) for v in layer.named]))
end
map_paths(f, layers::Layers) = Layers([map_paths(f, layer) for layer in layers.layers])

# Whether the mapping of `layer` reads paths of the input: it has no data and reads a path.
function reads_input(layer::Union{Layer,Layers})
    layer isa Layers && return any(reads_input, layer.layers)
    found = false
    layer.data === nothing && map_paths(value -> (found = true; value), layer)
    return found
end
reads_input(_) = false

# The table of the values that the mapping of `layer` reads from `items`, one column for each, the
# layer with each value replaced by the name of its column and without data, and the columns, as
# `name => value`; or `nothing` if the mapping reads no paths.
function tabulate(layer::Union{Layer,Layers}, items)
    found, order = Dict{String,Any}(), String[]
    map_paths(layer) do value
        text = string(value)
        haskey(found, text) || (found[text] = value; push!(order, text))
        return value
    end
    isempty(order) && return nothing
    ## A path's column is named after its last part, unless another column has that name too.
    short(t) = found[t] isa Path ? String(last(found[t].names)) : t
    names = Dict(t => Symbol(count(==(short(t)), map(short, order)) == 1 ? short(t) : lstrip(t, ':')) for t in order)
    columns = Pair{Symbol,Any}[names[t] => found[t] for t in order]
    rewritten = map_paths(value -> names[string(value)], layer)
    without_data(l) = Layer(l.transformation, nothing, l.positional, l.named)
    rewritten = rewritten isa Layers ? Layers(map(without_data, rewritten.layers)) : without_data(rewritten)
    return Points(columns)(items), rewritten, columns
end

# The column of a table that a path names, such as `:Wafer`.
column_name(path::Path) = length(path.names) == 1 ? only(path.names) :
    error("A plot of data(...) reads its columns by name, such as :Wafer, not $path")
column_name(formula::Formula) = error("A plot of data(...) reads its columns by name, such as :Wafer, not $formula")

# The layers of the line over `input`, after their fits and aggregates. A layer without data reads
# its paths from the input's items, and a layer of `data(items)` from those items; a layer of a
# table names its columns. A line that reads a result in `results` takes its values from the result's
# groups. `axes` are the settings of the x and y scales, which the analyses take.
function resolve(line::InputLine, input, results::Dict{Symbol,Any}, axes::NamedTuple)
    axes = (; axes..., yroles=line.yroles)
    if line.result !== nothing
        result = results[line.result]
        tabulated = line.layer isa Union{Layer,Layers} ? tabulate(line.layer, result) : nothing
        tabulated === nothing || return over_result(result, tabulated[1], tabulated[2])
        return resolve(inherit(Layer(), line.layer === nothing ? result : result * line.layer), nothing, axes)
    end
    function of_items(layer::Layer)
        layer.data === nothing || is_item_source(layer.data) || return resolve(map_paths(column_name, layer), nothing, axes)
        items = layer.data === nothing ? input : layer.data
        tabulated = tabulate(layer, items)
        tabulated === nothing && return resolve(layer, nothing, axes)
        table, rewritten, columns = tabulated
        ## The workspace computes the analyses of the input's items again when they change.
        return resolve(data(table) * rewritten, items, axes, layer.data === nothing ? Points(columns) : nothing)
    end
    line.layer isa Layers && return foldl(+, map(of_items, line.layer.layers))
    line.layer isa Layer && return of_items(line.layer)
    return resolve(line.layer, nothing, axes)
end

# The text of each legend entry over `input`: the rows of the header with the paths the text reads,
# which `rows` keeps for each header, and the named results in `results`.
function resolve(text::LegendText, input, results::Dict{Symbol,Any}, rows::IdDict{Any,Any})
    text.header === nothing && return entry -> text.text(entry, nothing, results)
    found = get!(rows, text.header) do
        header = text.header
        table, rewritten = header.data === nothing || is_item_source(header.data) ?
            tabulate(header, header.data === nothing ? input : header.data) :
            (header.data.columns, map_paths(column_name, header))
        LegendRows(Tables.columntable(table), Pair{Symbol,Any}[role => value for (role, value) in pairs(rewritten.named)],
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
function resolve(plot::Graphic, input)
    axes = (; (role => value for (role, value) in plot.scales if role === :x || is_y_scale(role))...)
    results = Dict{Symbol,Any}()
    for (name, line) in plot.steps
        results[name] = resolve(inherited(plot, line), input, results, axes)
    end
    lines = [line.layers isa InputLine ?
        PlotLine(resolve(inherited(plot, line.layers), input, results, axes), shared_roles(plot, line.layers), line.drawn,
            line.layers.result) : line
        for line in plot.lines]
    rows = IdDict{Any,Any}()
    texts = Pair{Symbol,Any}[role => (text isa LegendText ? resolve(text, input, results, rows) : text) for (role, text) in plot.texts]
    annotations = Any[a isa AnnotationSpec && a.fit_result isa Named ?
        annotate(a.kind, results[a.fit_result.name]; a.id, a.visible, a.kwargs...) : a for a in plot.annotations]
    return Accessors.setproperties(plot; lines, steps=Pair{Symbol,InputLine}[], texts, annotations)
end

# The line `line` of `plot` as a layer of the header: its positions replace the header's, and its
# named roles add to the header's. A line that reads a named result takes nothing from the header.
inherited(plot::Graphic, line::InputLine) = line.result !== nothing || plot.header === nothing ? line :
    InputLine(inherit(plot.header, line.layer), nothing, line.yroles)

# The named roles of the header of `plot` that `line` takes: those its own mapping does not set.
function shared_roles(plot::Graphic, line::InputLine)::Vector{Symbol}
    roles(layer::Layer) = Symbol[role for role in keys(layer.named) if role isa Symbol]
    roles(layers::Layers) = union(Symbol[], map(roles, layers.layers)...)
    roles(_) = Symbol[]
    return setdiff(roles(plot.header), roles(line.layer))
end

# Whether `plot` reads paths of an input that `figure(plot, input)` gives, such as `:data.V`.
function takes_input(plot::Graphic)
    reads(line::InputLine) = line.result === nothing && reads_input(inherited(plot, line).layer)
    return any(line -> line.layers isa InputLine && reads(line.layers), plot.lines) ||
        any(reads ∘ last, plot.steps) ||
        any(((_, text),) -> text isa LegendText && reads_input(text.header), plot.texts)
end
takes_input(_) = false

# Whether `plot` draws a table of its own, such as `data(df)`, in its header or in a line. A plot
# without one, such as `@plot mapping() begin end`, draws the items of its input once a line reads them.
function has_data(plot::Graphic)
    own(layer::Layer) = layer.data !== nothing && !is_item_source(layer.data)
    own(layers::Layers) = any(own, layers.layers)
    own(_) = false
    return own(plot.header) || any(line -> line.layers isa InputLine && own(line.layers.layer), plot.lines)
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
