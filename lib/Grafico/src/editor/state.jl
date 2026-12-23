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

# The value of a line typed in the GUI, such as `linear() * visual(Lines)` or `fit(curve, (a = 1,))`:
# what the line adds to the header of a `@plot` block, with its paths, such as `:data.V`, as values.
_eval_line(text::AbstractString) =
    only(Grafico.evaluate_code("@plot mapping() begin\n$text\nend").lines).layers.layer

# The value of a mapping typed in the GUI, such as `:data.V => log10 => "V (log)"`.
_eval_mapped(text::AbstractString) = only(Grafico.evaluate_code("@plot mapping($text)").lines).layers.layer.positional[1]

# The code of a value and whether it is a literal, such as a number or a symbol.
function _entry(value)
    literal = value isa Union{Number, Symbol, AbstractString, Bool, Nothing} ||
        value isa Tuple && all(v -> v isa Union{Number, Symbol, AbstractString, Bool}, value)
    return Dict{String, Any}("expr" => Grafico.code(value), "is_literal" => literal)
end
_entries(settings) = Any[Any[string(k), _entry(v)] for (k, v) in pairs(settings)]

# The roles of a layer's mapping, each with its value, its label and its function after `=>`.
function _mapping_entries(layer)
    layer isa Grafico.Layer || return Any[]
    ## One position alone is y, as in `lines(ys)` and as `set_mapping` names it.
    # TODO: name the positions as `signatures` of the plot type does: `Hist` takes x alone.
    places = length(layer.positional) == 1 ? (:y,) : Grafico.POSITIONAL_ROLES
    roles = Tuple{Symbol, Any}[(role, v) for (role, v) in zip(places, layer.positional) if v !== nothing]
    append!(roles, [(k, v) for (k, v) in pairs(layer.named)])
    entries = Any[]
    for (role, value) in roles
        label, transform = nothing, nothing
        if value isa Pair
            value, rest = first(value), last(value)
            rest isa Pair ? ((transform, label) = (first(rest), last(rest))) :
                rest isa AbstractString ? (label = rest) : (transform = rest)
        end
        push!(entries, Dict{String, Any}("role" => string(role), "value_expr" => Grafico.code(value),
            "label" => label === nothing ? nothing : string(label),
            "transform_expr" => transform === nothing ? nothing : Grafico.code(transform)))
    end
    return entries
end

# A line of the plot as the editor's layers list shows it. `id` is its place among the lines, and
# after them come the named lines, such as `f = fit(...)`.
function _layer_entry(id::Int, name, line, visible::Bool, header)
    layer = line.layer
    found = layer isa Grafico.Layer ? layer.steps : Any[]
    visual = findlast(step -> step isa Grafico.Visual, found)
    analyses = layer isa Grafico.Layer ? filter(step -> !(step isa Grafico.Visual), found) : Any[layer]
    ## A line that draws a named result, such as `f * visual(Lines)`, starts with its name.
    analysis = String[Grafico.code(step) for step in analyses]
    line.result === nothing || pushfirst!(analysis, string(line.result))
    data = layer isa Grafico.Layer && layer.data !== nothing && (header === nothing || layer.data !== header.data) ?
        Grafico.code(Grafico.Layer(; data = layer.data)) : nothing
    return Dict{String, Any}(
        "id" => UInt32(id),
        "name" => name === nothing ? nothing : string(name),
        "visible" => visible,
        "data_expr" => data,
        "mapping" => _mapping_entries(layer),
        "analysis_expr" => isempty(analysis) ? nothing : join(analysis, " * "),
        "plottype_expr" => visual === nothing || found[visual].plottype === Makie.Plot{Makie.plot} ? "" : Grafico.code(found[visual].plottype),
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
    editor.include_imports && (code = "using Makie, Grafico\n\n$code")
    return code
end

# The settings of the block `block`, `:Legend` or `:Colorbar`, in the theme of a plot.
_theme_settings(plot, block::Symbol) = plot.theme === nothing ? (;) : get(plot.theme.settings, block, (;))

# The plot with the setting `key` of the scale of `role`: `Axes` holds those of the axes, and `Scales`
# those of the other roles.
# TODO: change the settings of a second y axis, such as `y2`, too.
_set_scale(plot, role::Symbol, key::Symbol, value) =
    role in (:x, :y, :z) ? Grafico.set_axes(plot, Symbol(role, key), value) : Grafico.set_scale(plot, role, key, value)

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
    source = Grafico.graphic(figure)
    if source !== nothing
        plot = source[]
        n = length(plot.lines)
        layers = Any[_layer_entry(id, nothing, line.layers, line.drawn, plot.header)
            for (id, line) in enumerate(plot.lines) if !(line.layers.layer isa Grafico.AbstractMark)]
        append!(layers, [_layer_entry(n + k, name, line, true, plot.header) for (k, (name, line)) in enumerate(plot.steps)])
        ## The panel shows the scale, the direction and the limits of an axis with the coordinates, and its
        ## other settings, such as the label, with the scales of the other roles.
        coords = Any[]
        scales = Any[Any[string(role), _entries(settings)] for (role, settings) in plot.scales]
        for step in plot.axes, (k, v) in pairs(step)
            if v isa NamedTuple
                shown = [sk => sv for (sk, sv) in pairs(v) if k in (:x, :y) && sk in (:scale, :reversed, :limits)]
                append!(coords, [Any[string(k, sk), _entry(sv)] for (sk, sv) in shown])
                others = Base.structdiff(v, (; shown...))
                isempty(others) || push!(scales, Any[string(k), _entries(others)])
            else
                push!(coords, Any[string(k), _entry(v)])
            end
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
            "header_mapping" => _mapping_entries(plot.header),
            "layers" => layers,
            "scales" => scales,
            "coords" => coords,
            "legend" => [_entries(_theme_settings(plot, :Legend)); _entries(plot.texts)],
            "theme" => theme,
            "inspector" => inspector,
            "marks" => _serialize_marks(plot, _primary_axis_id(figure)),
            "insets" => _serialize_insets(plot),
            "layout_settings" => plot.layout === nothing ? Any[] : _entries(plot.layout.settings),
            "colorbar" => _entries(_theme_settings(plot, :Colorbar)),
            "code" => _editor_code(editor, plot),
            "error" => error,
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
        "header_mapping" => Any[],
        "layers" => Any[],
        "scales" => Any[],
        "coords" => Any[],
        "legend" => Any[],
        "theme" => nothing,
        "inspector" => nothing,
        "marks" => _serialize_annotations(editor),
        "insets" => Any[],
        "layout_settings" => Any[],
        "colorbar" => Any[],
        "code" => readonly_code,
        "error" => error,
        "previous_step" => previous_step,
        "next_step" => next_step,
    )
end

"Update `editor.state`, if anything shows it."
function update_state!(editor::FigureEditor)
    isempty(Makie.Observables.listeners(editor.state)) || (editor.state[] = read_state(editor))
    return
end
