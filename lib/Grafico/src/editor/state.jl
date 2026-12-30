# What the editor shows of a figure: the state, a `Dict` of values that a panel or a window draws.

# The place, among the lines of the Grafico plot, of the line that drew a Makie plot or its parent,
# and `nothing` for other plots.
function layer_of(editor::FigureEditor, plot)
    source = Grafico.graphic(editor.figure)
    isnothing(source) && return nothing
    while plot isa AbstractPlot && !haskey(Grafico.DRAWN_LINES, plot)
        plot = plot.parent
    end
    plot isa AbstractPlot || return nothing
    lines = source[].lines
    ## TODO: Grafico knows a line such as `f * visual(Lines)` by `f`, so the first line that draws `f` is found.
    return findfirst(i -> something(lines[i].layers.result, Symbol("line ", i)) === Grafico.DRAWN_LINES[plot], eachindex(lines))
end

# The layer that maps the argument typed in the GUI, such as `:data.V => log10 => "V (log)"` or `mean(:height)`.
_eval_mapped(text::AbstractString) = only(Grafico.evaluate_code("@plot mapping($text)").lines).layers.layer

# The code of a value and whether it is a literal, such as a number or a symbol.
function _entry(value)
    literal = value isa Union{Number, Symbol, AbstractString, Bool, Nothing} ||
        value isa Tuple && all(v -> v isa Union{Number, Symbol, AbstractString, Bool}, value)
    return Dict{String, Any}("expr" => Grafico.code(value), "is_literal" => literal)
end
_entries(settings) = Any[Any[string(k), _entry(v)] for (k, v) in pairs(settings)]

# The arguments of a layer's mapping, in order: those that count by their position, then those with a
# role. `key` is what the commands call an argument: its position, or its role. `argument` is what a
# position means to a plot type that takes arguments of the given `forms`, or `nothing` if it means nothing.
# A value has its label and its function after `=>`.
function _mapping_entries(layer, forms)
    layer isa Grafico.Layer || return Any[]
    layer = Grafico.with_formulas(layer)
    places = Grafico.place_names(forms, length(layer.positional))
    arguments = Any[(i, get(places, i, nothing), value) for (i, value) in enumerate(layer.positional) if value !== nothing]
    append!(arguments, [(string(role), string(role), value) for (role, value) in pairs(layer.named)])
    return map(arguments) do (key, argument, value)
        label, transform = nothing, nothing
        if value isa Pair
            value, rest = first(value), last(value)
            rest isa Pair ? ((transform, label) = (first(rest), last(rest))) :
                rest isa AbstractString ? (label = rest) : (transform = rest)
        end
        Dict{String, Any}("key" => key, "argument" => argument === nothing ? nothing : string(argument), "value_expr" => Grafico.code(value),
            "label" => label === nothing ? nothing : string(label),
            "transform_expr" => transform === nothing ? nothing : Grafico.code(transform))
    end
end

# A line of the plot as the editor's layers list shows it. `id` is its place among the lines, and
# after them come the named lines, such as `f = fit(...)`.
function _layer_entry(id::Int, name, line, visible::Bool, header, missing_arguments)
    layer = line.layer
    forms = Grafico.argument_forms(layer)
    found = layer isa Grafico.Layer ? layer.steps : Any[]
    ## The mapping shows the formulas, so the step that computes them is not one of the computations.
    hidden = layer isa Grafico.Layer && length(Grafico.with_formulas(layer).steps) < length(found) ? 1 : 0
    visual = findlast(step -> step isa Grafico.Visual, found)
    data = layer isa Grafico.Layer && layer.data !== nothing && (header === nothing || layer.data !== header.data) ?
        Grafico.code(Grafico.Layer(; data = layer.data)) : nothing
    return Dict{String, Any}(
        "id" => UInt32(id),
        "name" => name === nothing ? nothing : string(name),
        "visible" => visible,
        "data_expr" => data,
        "mapping" => _mapping_entries(layer, forms),
        "arguments" => string.(Grafico._names(reverse(forms))),
        "missing_arguments" => string.(missing_arguments),
        "plottype_expr" => visual === nothing || found[visual].plottype === Makie.Plot{Makie.plot} ? "" : Grafico.code(found[visual].plottype),
        ## An annotation, such as `visual(HLines, 4)`, takes its numbers from `visual` instead of a mapping.
        "is_annotation" => visual !== nothing && !isempty(found[visual].arguments),
        ## The code of the steps that compute, such as `apply(:y => mean)`, by their place among the steps.
        "computations" => Any[Any[i, Grafico.code(step)] for (i, step) in enumerate(found) if i > hidden && !(step isa Grafico.Visual)],
        "visual_kwargs" => visual === nothing ? Any[] : _entries(found[visual].attributes),
        "is_statement_only" => name !== nothing,
        "code" => Grafico.code(line),
    )
end

# Each mark line of the plot, such as `T(4.2, 1.6) * TextMark("peak")`, with the handles that the
# editor drags. A handle coordinate is `(value, relative)`, or `nothing` on an axis it does not move.
function _serialize_marks(plot, axis_id)
    out = Any[]
    for (id, line) in enumerate(plot.lines)
        mark = line.layers.layer
        mark isa Grafico.AbstractMark || continue
        coord(c) = c === nothing ? nothing : Any[c[1], c[2] === :relative]
        push!(out, Dict{String, Any}(
            "id" => UInt32(id),
            "code" => Grafico.code(mark),
            "visible" => line.drawn,
            "axis_id" => axis_id,
            "handles" => Any[Dict{String, Any}("name" => string(h.name), "x" => coord(h.x), "y" => coord(h.y))
                for h in Grafico.mark_handles(mark)],
        ))
    end
    return out
end

function _serialize_insets(plot)
    floats(v) = v === nothing ? nothing : Float64[Float64(x) for x in v]
    return Any[Dict{String, Any}(
        "id" => UInt32(i),
        "visible" => ins.visible,
        "bbox" => floats(ins.bbox),
        "xlimits" => floats(ins.xlimits),
        "ylimits" => floats(ins.ylimits),
        "kwargs" => _entries(ins.kwargs),
    ) for (i, ins) in enumerate(plot.insets)]
end

# The table of the plot's data: that of the header, or else of its first line with data, or else the
# first values of each path of the input that the figure draws, such as `data.V` of the items of a
# workspace.
function _plot_table(plot, fig)
    for layer in (plot.header, (line.layers.layer for line in plot.lines)...)
        layer isa Grafico.Layer && layer.data isa Grafico.Columns && return layer.data.columns
    end
    input = Grafico.graphic_input(fig)
    return input === nothing ? nothing : Grafico.sample_columns(input)
end

# The columns of the plot's table for the editor's menus of columns. An edit rarely changes the table, so
# the editor reads each one once.
function _editor_columns(editor::FigureEditor, table)
    editor.columns.table === table || (editor.columns = (; table, columns = _describe_columns(table)))
    return editor.columns.columns
end

# Each column of `table` with its kind and its first few distinct values. Reads at most 200 rows of each column.
function _describe_columns(table)
    out = Any[]
    table === nothing && return out
    cols = Grafico.Tables.columns(table)
    for name in sort!(String[string(name) for name in Grafico.Tables.columnnames(cols)])
        col = Grafico.Tables.getcolumn(cols, Symbol(name))
        T = nonmissingtype(eltype(col))
        kind = T <: Number ? "number" :
            T <: Union{AbstractString, Symbol, AbstractChar} ? "text" :
            nameof(parentmodule(T)) === :Dates ? "time" : "other"
        samples = String[]
        for v in Iterators.take(col, 200)
            ## `:limit` prints the first and the last numbers of a long list, such as a spectrum.
            s = first(sprint(print, v isa AbstractFloat ? round(v; sigdigits = 3) : v; context = :limit => true), 24)
            s in samples || push!(samples, s)
            length(samples) == 3 && break
        end
        push!(out, Dict{String, Any}("name" => name, "kind" => kind, "samples" => samples))
    end
    return out
end

# The code of the plot, with `using` and the drawing of the figure when the editor asks for them.
function _editor_code(editor::FigureEditor, plot)
    code = repr(plot)
    editor.include_figure && (code = "plot = $code\nfig = Figure(plot)")
    editor.include_imports && (code = "using Makie, Grafico$(needs_statistics(code) ? ", Statistics" : "")\n\n$code")
    return code
end

# Whether `code` uses a function of Statistics, such as `mean`.
needs_statistics(code) = !isdisjoint(Grafico.used_names!(Set{Symbol}(), Meta.parseall(code)), names(Grafico.Statistics))

# The settings of the block `block`, `:Legend` or `:Colorbar`, in the theme of a plot.
_theme_settings(plot, block::Symbol) = plot.theme === nothing ? (;) : get(plot.theme.settings, block, (;))

# The axis whose coordinates the marks of a plot take: the first one.
function _primary_axis_id(figure::Figure)
    i = findfirst(block -> block isa Makie.Axis, figure.content)
    return i === nothing ? nothing : UInt64(objectid(figure.content[i]))
end

"What the editor shows of its figure at present, which `editor.state` holds after each edit."
function read_state(editor::FigureEditor)
    (; figure, error) = editor
    ## Where undo and redo go, or `nothing` when their buttons do nothing.
    previous_step, next_step = Grafico.previous_step(editor.timeline), Grafico.next_step(editor.timeline)
    ## Undo first takes back the texts that give no value, which are not on the timeline.
    isempty(editor.unfinished) || (previous_step = editor.timeline.time[])
    faults = Dict{String, Any}("error" => error, "failure" => editor.failure, "unfinished" => copy(editor.unfinished))
    source = Grafico.graphic(figure)
    if source !== nothing
        plot = source[]
        n = length(plot.lines)
        ids = findall(line -> !(line.layers.layer isa Grafico.AbstractMark), plot.lines)
        ## The header asks for the arguments that all the layers need, and each layer for its others.
        needed = [Grafico.missing_arguments(plot, line.layers) for line in plot.lines[ids]]
        shared = isempty(ids) ? Grafico.missing_arguments(plot, Grafico.InputLine(Grafico.Layer(), nothing)) : intersect(needed...)
        forms = Grafico.argument_forms(plot)
        layers = Any[_layer_entry(id, nothing, plot.lines[id].layers, plot.lines[id].drawn, plot.header, setdiff(own, shared)) for (id, own) in zip(ids, needed)]
        append!(layers, [_layer_entry(n + k, name, line, true, plot.header, Symbol[]) for (k, (name, line)) in enumerate(plot.steps)])
        scales = Any[Any[string(role), _entries(settings)] for (role, settings) in plot.scales]
        ## The settings of all the axes, by the names that `Axes` also takes, such as `xscale`.
        axes = Any[]
        for step in plot.axes, (key, value) in pairs(step)
            append!(axes, value isa NamedTuple ? [Any[string(key, name), entry] for (name, entry) in _entries(value)] : [Any[string(key), _entry(value)]])
        end
        theme = plot.theme === nothing ? nothing : Dict{String, Any}(
            "base" => plot.theme.base === nothing ? nothing : string(plot.theme.base),
            "settings" => _entries(plot.theme.settings))
        ins = plot.inspector
        inspector = ins === nothing ? nothing : Dict{String, Any}(
            "show" => ins.show, "title" => ins.title, "fields" => String[string(f) for f in ins.fields],
            "show_coords" => ins.show_coords, "digits" => UInt32(ins.digits), "has_callback" => ins.callback !== nothing)
        table = _plot_table(plot, figure)
        columns = _editor_columns(editor, table)
        return Dict{String, Any}(
            ## The revision changes with each new plot.
            "revision" => UInt64(objectid(plot)),
            "has_grafico" => true,
            "available_columns" => String[c["name"] for c in columns],
            "columns" => columns,
            "header_data_expr" => plot.header isa Grafico.Layer && plot.header.data !== nothing ? Grafico.code(Grafico.Layer(; data = plot.header.data)) : nothing,
            "header_mapping" => _mapping_entries(plot.header, forms),
            "header_arguments" => string.(Grafico._names(reverse(forms))),
            "header_missing_arguments" => string.(shared),
            "layers" => layers,
            "scales" => scales,
            "axes" => axes,
            "legend" => [_entries(_theme_settings(plot, :Legend)); _entries(plot.texts)],
            "theme" => theme,
            "inspector" => inspector,
            "marks" => _serialize_marks(plot, _primary_axis_id(figure)),
            "insets" => _serialize_insets(plot),
            "layout_settings" => plot.layout === nothing ? Any[] : _entries(plot.layout.settings),
            "colorbar" => _entries(_theme_settings(plot, :Colorbar)),
            "code" => _editor_code(editor, plot),
            faults...,
            "previous_step" => previous_step, "next_step" => next_step,
        )
    end

    ## A Grafico figure that the editor cannot change, such as a plot that takes its input, shows its code.
    readonly_code = ""
    if haskey(figure.attributes, :_grafico_compilation)
        plot = figure.attributes[:_grafico_compilation][].declaration
        plot = plot isa Makie.Observable ? plot[] : plot
        readonly_code = try
            _editor_code(editor, plot)
        catch
            ""
        end
    end

    return Dict{String, Any}(
        "revision" => UInt64(0),
        "has_grafico" => false,
        "available_columns" => String[],
        "header_data_expr" => nothing,
        "header_mapping" => Any[], "header_arguments" => String[], "header_missing_arguments" => String[],
        "layers" => Any[],
        "scales" => Any[],
        "axes" => Any[],
        "legend" => Any[],
        "theme" => nothing,
        "inspector" => nothing,
        "marks" => _serialize_annotations(editor),
        "insets" => Any[],
        "layout_settings" => Any[],
        "colorbar" => Any[],
        "code" => readonly_code,
        faults...,
        "previous_step" => previous_step,
        "next_step" => next_step,
    )
end

"Update `editor.state`, if anything shows it."
function update_state!(editor::FigureEditor)
    isempty(Makie.Observables.listeners(editor.state)) || (editor.state[] = read_state(editor))
    return
end
