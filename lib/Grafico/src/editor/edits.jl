# The messages of a plot editor's window, such as `{"cmd": "set_visual", "layer_id": 2, "key": "color",
# "expr": ":red"}`. Each edit calls the function of Grafico or Makie that makes it, which code calls
# directly, such as `set_visual(plot, 2, :color, :red)`.

# Run a command. An edit changes the figure, and then `editor.state`. The other commands are:
#
# - `seek` moves along the timeline `to` a time in seconds, or to `"previous_step"` or `"next_step"`,
#   which are undo and redo
# - `request_code` returns the code, and sets whether it has `using` and the drawing of the figure
# - `read_state` returns the state
# - `select` and `select_brush` set the selection. `select` returns the layer that drew the plot
# - `preview_layout` returns the boxes of the blocks after each of the given changes of the layout
# - `layout_handles` returns what the user can move in the figure
# - `edited_setting` returns what the given command changes, equal for two edits of the same setting
(editor::FigureEditor)(command::AbstractDict) = editor(Dict{String, Any}(string(k) => v for (k, v) in pairs(command)))
function (editor::FigureEditor)(command::Dict{String, Any})
    kind = string(command["cmd"])
    if kind == "read_state"
        return read_state(editor)
    elseif kind == "layout_handles"
        return _layout_handles(editor)
    elseif kind == "preview_layout"
        return [_preview_boxes(editor, change) for change in command["changes"]]
    elseif kind == "edited_setting"
        return edited_setting(command["command"])
    elseif kind == "request_code"
        editor.include_imports = Bool(get(command, "include_imports", false))
        editor.include_figure = Bool(get(command, "include_figure", false))
        editor.state[] = read_state(editor)
        return editor.state[]["code"]
    elseif kind == "select"
        plot = command["plot_id"] === nothing ? nothing : find_plot(editor, command["plot_id"])
        editor.selection[] = plot === nothing ? nothing : (plot, command["index"])
        return plot === nothing ? nothing : layer_of(editor, plot)
    elseif kind == "select_brush"
        select_brush!(editor, command)
        return nothing
    end
    edit!(editor, kind, command)
    return nothing
end

# Select what lies in the rectangle `rect` of an axis, as `(x0, y0, x1, y1)`, or nothing.
function select_brush!(editor::FigureEditor, command)
    rect = command["rect"]
    if rect === nothing
        editor.brush_selection[] = nothing
        return
    end
    x0, y0, x1, y1 = Float64.(rect)
    found = [find_plot(editor, id) => Int.(indices) for (id, indices) in command["plots"]]
    editor.brush_selection[] = (;
        axis = find_axis(editor, command["axis_id"]),
        rect = Rect2d(x0, y0, x1 - x0, y1 - y0),
        plots = filter(pair -> first(pair) !== nothing, found),
    )
    return
end

# The parts of a command that name the setting that it changes. A command that is not here, such as
# `add_layer`, changes no single setting.
const SETTING_OF_COMMAND = Dict(
    "set_visual" => ("layer_id", "key"),
    "set_plot_attr" => ("plot_id", "key"),
    "set_axis_attr" => ("axis_id", "key"),
    "set_theme" => ("key",),
    "set_legend" => ("key",),
    "set_axes" => ("key",),
    "set_scale" => ("role", "key"),
    "set_mark" => ("id",),
    "move_mark" => ("id", "handle"),
    "set_inspector" => (),
)

function edited_setting(command::AbstractDict)
    parts = get(SETTING_OF_COMMAND, command["cmd"], nothing)
    return parts === nothing ? nothing : (command["cmd"], (get(command, part, nothing) for part in parts)...)
end

# Add an edit to those that wait. It replaces the one of the same setting, unless an edit between them,
# such as one that removes a layer, changes no single setting.
function add_waiting!(editor::FigureEditor, command::Dict{String, Any})
    setting = edited_setting(command)
    for i in reverse(eachindex(editor.waiting))
        setting === nothing && break
        other = edited_setting(editor.waiting[i])
        other == setting && deleteat!(editor.waiting, i)
        (other === nothing || other == setting) && break
    end
    push!(editor.waiting, command)
    return
end

function run_waiting!(editor::FigureEditor)
    while !isempty(editor.waiting)
        editor(popfirst!(editor.waiting))
    end
    return
end

# Run the edit, and save it as a step of the timeline, also if the figure can't draw the plot with it. The
# panel adds two entries to a command that sets a value: `setting`, which stands for what it sets, and `typed`,
# its code. If the edit gives no value, the editor keeps both in `unfinished`, and the plot stays as it was.
function edit!(editor::FigureEditor, kind::String, command::Dict{String, Any})
    (; timeline) = editor
    editor.is_editing = true
    ## The present plot can still have the error of an edit before this one.
    editor.error = editor.failure === nothing ? nothing : editor.failure.text
    setting = get(command, "setting", nothing)
    try
        if kind == "seek"
            is_undo = command["to"] == "previous_step"
            is_undo && !isempty(editor.unfinished) && return forget_texts!(editor)
            forget_texts!(editor)
            empty!(editor.set_aside)
            follow_code!(editor)
            place = command["to"]
            seconds = is_undo ? Grafico.previous_step(timeline) :
                place == "next_step" ? Grafico.next_step(timeline) : Float64(place)
            seconds === nothing || seek_or_return!(editor, seconds)
            return
        elseif kind == "forget_text"
            delete!(editor.unfinished, setting)
            return
        elseif kind == "keep_text"
            error(command["error"])
        end
        settle!(timeline)
        ## What code changed in between stays a change of its own.
        joins = !follow_code!(editor)
        source = Grafico.graphic(editor.figure)
        before = source === nothing ? nothing : source[]
        if source === nothing || kind in ("set_axis_attr", "set_plot_attr")
            plain = plain_setting!(editor, kind, command)
            plain === nothing && return
            ## The timeline starts from the value before the edit.
            Grafico._follow!(timeline, plain.observable)
            edit_plain!(editor, kind, command)
            plain.observable.val = plain.present()
            save_edit!(editor, plain.observable, edited_setting(command); joins)
        else
            after = _edited_graphic(editor, before, kind, command)
            draw!(editor, source, after, setting)
            if editor.failure !== nothing
                try
                    read_state(editor)
                catch
                    ## Such a plot has no lines to show, for example one whose plot type is no plot type.
                    text = editor.failure.text
                    draw!(editor, source, before, nothing)
                    error(text)
                end
            end
            save_edit!(editor, source, edited_setting(command); joins)
        end
        delete!(editor.unfinished, setting)
        renumber!(editor, kind, command, before, source === nothing ? nothing : source[])
    catch err
        editor.error = error_text(err)
        setting === nothing || (editor.unfinished[setting] = (; code = string(get(command, "typed", "")), error = editor.error))
    finally
        editor.is_editing = false
        update_state!(editor)
    end
    return
end

# A setting contains the number of its layer, and that of an argument without a role. After an edit from the plot `before` to
# `after`, give the texts, the settings that wait for their plot type and the error the new numbers, and forget those of a
# layer or an argument that the edit removed.
#
#     lines before          the edit removes line 1        lines after
#     1  visual(Lines)                                     1  visual(Scatter)
#     2  visual(Scatter)    markersize of layer 2: `3 *`      markersize of layer 1: `3 *`
function renumber!(editor::FigureEditor, kind, command, before, after)
    layer(id) = layer_after(kind, command, before, after, id)
    argument(id, key) = argument_after(kind, command, before, after, id, key)
    unfinished = [renumbered(setting, layer, argument) => text for (setting, text) in editor.unfinished]
    empty!(editor.unfinished)
    merge!(editor.unfinished, Dict(filter(entry -> first(entry) !== nothing, unfinished)))
    set_aside = [layer(id) => settings for (id, settings) in editor.set_aside]
    empty!(editor.set_aside)
    merge!(editor.set_aside, Dict(filter(entry -> first(entry) !== nothing, set_aside)))
    (; failure) = editor
    failure === nothing || (editor.failure = (; setting = renumbered(failure.setting, layer, argument), failure.text))
    return
end

"""
    renumbered(setting, layer, argument)

The name of a setting after an edit, or `nothing` if the edit removed its layer or its argument. `layer(id)` is the new number
of the layer `id`, and `argument(id, key)` the new position or role of its argument `key`. The sender of a command chooses
the names, so it adds a method for each kind of name that contains such a number.
"""
renumbered(setting, layer, argument) = setting

# The number of the layer `id` after the edit. The named lines, such as `f = fit(...)`, count after the other lines.
function layer_after(kind, command, before, after, id)
    if kind == "remove_layer"
        removed = command["layer_id"]
        id == removed && return nothing
        ## The annotations of a figure of Makie alone keep their numbers.
        return before !== nothing && id > removed ? id - 1 : id
    elseif kind == "move_layer"
        order = collect(eachindex(before.lines))
        id in order || return id
        moved = Int(command["layer_id"])
        insert!(order, clamp(moved + Int(command["delta"]), 1, length(order)), popat!(order, moved))
        return findfirst(==(id), order)
    elseif kind in ("add_layer", "add_mark") && before !== nothing
        return id > length(before.lines) ? id + 1 : id
    end
    return id
end

# The layer and the key of the argument `key` of the layer `id` after the edit, or `nothing`. The layer `nothing` is the header.
function argument_after(kind, command, before, after, id, key)
    ## The first line that joins a plot of one line moves the mapping of that line to the header.
    kind in ("add_layer", "add_mark") && id == 1 && before.header === nothing && after.header !== nothing && return (nothing, key)
    if !(kind in ("arrange_mapping", "set_mapping", "remove_mapping")) || something(command["layer_id"], 0) != something(id, 0)
        new = id === nothing ? nothing : layer_after(kind, command, before, after, id)
        return id !== nothing && new === nothing ? nothing : (new, key)
    end
    if kind == "arrange_mapping"
        i = findfirst(entry -> entry[1] == key, command["order"])
        i === nothing && return (id, key)
        role = command["order"][i][2]
        return (id, role === nothing ? count(entry -> entry[2] === nothing, command["order"][1:i]) : role)
    end
    role = command["role"]
    kind == "remove_mapping" && key == role && return nothing
    kind == "remove_mapping" && role isa Integer && return (id, key isa Integer && key > role ? key - 1 : key)
    ## An argument set by its role gives the others their role instead of their position, or the reverse.
    old, new = argument_places(before, id), argument_places(after, id)
    name = key isa Integer ? get(old, key, nothing) : Symbol(key)
    name === nothing && return (id, key)
    return (id, something(findfirst(==(name), new), string(name)))
end

# What the arguments without a role of the layer `id` stand for, such as `[:x, :y]`.
function argument_places(plot, id)
    line = id === nothing || id <= length(plot.lines) ? id : first(plot.steps[id - length(plot.lines)])
    layer = Grafico._own(plot, line)
    layer isa Grafico.Layer || return Symbol[]
    return Grafico.place_names(Grafico.argument_forms(line === nothing ? plot : layer), length(layer.positional))
end

function forget_texts!(editor::FigureEditor)
    empty!(editor.unfinished)
    return
end

# Give the figure `plot`. If it can't draw it, the figure shows again the last plot that it could draw, while
# `source` holds `plot`, for the next edit to change.
function draw!(editor::FigureEditor, source, plot, setting)
    try
        source[] = plot
        compute_plots(editor.figure.scene)
        editor.drawn, editor.failure, editor.error = plot, nothing, nothing
    catch err
        keep_failing!(editor, source, plot, err, setting)
    end
    return
end

# Compute the attributes of the plots in `scene`, such as the color of each point. Makie does it only once the window draws the
# figure, so without this an attribute that it can't use, such as `linewidth = "a"`, would fail there.
function compute_plots(scene::Makie.Scene)
    foreach(compute_plots, scene.plots)
    foreach(compute_plots, scene.children)
end
compute_plots(plot::Makie.AbstractPlot) = foreach(compute_plots, plot.plots)
compute_plots(plot::Makie.PrimitivePlotTypes) = foreach(getindex, values(plot.attributes.outputs))

function keep_failing!(editor::FigureEditor, source, plot, err, setting)
    text = error_text(err)
    source[] = editor.drawn
    ## `val` sets the plot without drawing it.
    source.val = plot
    ## An error that stays belongs to the edit that brought it.
    (; failure) = editor
    editor.failure = failure !== nothing && failure.text == text ? failure : (; setting, text)
    editor.error = text
    return
end

"""
    Grafico.editable_figure(plot::Graphic, input...) -> Figure

The figure of `Figure(plot, input...)`, for a window with a plot editor. If the figure can't draw `plot`, it is empty, and its
[`editor`](@ref) holds the plot and the error, so that the user can repair the plot there.
"""
function editable_figure(plot::Grafico.Graphic, input...)
    try
        figure = Figure(plot, input...)
        compute_plots(figure.scene)
        return figure
    catch err
        figure = Figure(Grafico.Graphic(Grafico.PlotLine[]; header = Grafico.mapping()), input...)
        editor, source = Grafico.editor(figure), Grafico.graphic(figure)
        ## The timeline starts from `plot`, which `val` sets without drawing it.
        source.val = plot
        empty!(editor.timeline.channels)
        Grafico._follow!(editor.timeline, source)
        editor.error = error_text(err)
        editor.failure = (; setting = nothing, text = editor.error)
        update_state!(editor)
        return figure
    end
end

# The text of an error, for the panel. After the first line, Julia lists other methods below a `MethodError`, and Makie all
# attributes of the plot type, for which the panel has no room.
error_text(err) = sprint(showerror, err)
error_text(err::Union{MethodError, Makie.InvalidAttributeError}) = String(first(eachsplit(sprint(showerror, err), '\n')))
error_text(err::ErrorException) = err.msg
error_text(err::Makie.ComputePipeline.ResolveException) = error_text(err.error)
# Julia draws a mark below the place of the fault in the code, and writes the fault after it.
error_text(err::Meta.ParseError) = String(last(split(err.msg, "── ")))

# Move to `seconds`. If the figure fails to draw the plot there, it keeps the last plot that it could draw. A figure that
# Makie alone drew stays at its time.
function seek_or_return!(editor::FigureEditor, seconds)
    (; timeline) = editor
    source = Grafico.graphic(editor.figure)
    before, plot = timeline.time[], source === nothing ? nothing : source[]
    try
        Grafico.seek!(timeline, seconds)
        source === nothing || compute_plots(editor.figure.scene)
        source === nothing || source[] === plot || ((editor.drawn, editor.failure, editor.error) = (source[], nothing, nothing))
    catch err
        source === nothing || return keep_failing!(editor, source, source[], err, nothing)
        Grafico.seek!(timeline, before)
        rethrow()
    end
    return
end

# ── Edits of a figure that `Figure(plot)` did not draw ──

# The value of the code that the user typed for an attribute of Makie, with the names of Makie, also
# those that it does not export, and those of Colors.
function evaluate_attribute(code::AbstractString)
    parsed = Meta.parse(code)
    if parsed isa Symbol
        parsed === :nothing && return nothing
        for m in (Makie, Colors, Base)
            isdefined(m, parsed) && return getglobal(m, parsed)
        end
    end
    return Base.invokelatest(Core.eval, Makie, parsed)
end

function edit_plain!(editor::FigureEditor, kind::String, cmd::Dict{String, Any})
    value() = evaluate_attribute(string(cmd["expr"]))
    if kind == "set_axis_attr"
        _set_axis_attr!(find_axis(editor, cmd["axis_id"]), Symbol(cmd["key"]), value())
    elseif kind == "set_plot_attr"
        setproperty!(find_plot(editor, cmd["plot_id"]), Symbol(cmd["key"]), value())
    elseif kind == "set_layout_attr"
        grid, key = _active_gridlayout(editor.figure), Symbol(cmd["key"])
        key === :colgaps && Makie.colgap!(grid, Float32(value()))
        key === :rowgaps && Makie.rowgap!(grid, Float32(value()))
    elseif kind == "change_layout"
        # TODO: a figure that combines several plots made by `@plot` has no code for its layout, so its
        # next update can undo this change.
        root = arrangement(editor.figure.layout)
        change_layout!(root, editor, cmd["change"])
        apply_layout!(root)
    else
        _edit_annotations!(editor, kind, cmd)
    end
    return
end

# Set an attribute of an axis. If Makie can't draw the axis with a new scale, such as `log10` with
# negative limits, the axis gets its old scale and limits back.
function _set_axis_attr!(axis, key::Symbol, value)
    (axis isa Makie.Axis && key in (:xscale, :yscale)) || return setproperty!(axis, key, value)
    scales = axis.xscale[], axis.yscale[]
    transformation = axis.scene.transformation.transform_func[]
    final, target = axis.finallimits[], axis.targetlimits[]
    try
        setproperty!(axis, key, value)
    catch
        ## `val` sets the value without the updates that would fail again.
        axis.xscale.val, axis.yscale.val = scales
        axis.scene.transformation.transform_func[] = transformation
        axis.targetlimits.val = target
        axis.finallimits[] = final
        rethrow()
    end
    return
end

# The setting that the command `cmd` changes in a figure that `Figure(plot)` did not draw, or `nothing`
# if the figure no longer has its axis or plot. This runs before the command.
function plain_setting!(editor::FigureEditor, kind::String, cmd::Dict{String, Any})
    (; figure, settings) = editor
    if kind == "set_axis_attr"
        axis, key = find_axis(editor, cmd["axis_id"]), Symbol(cmd["key"])
        axis === nothing && return nothing
        return get!(settings, (axis, key)) do
            follow_setting(value -> _set_axis_attr!(axis, key, value), () -> getproperty(axis, key)[], () -> axis in figure.content)
        end
    elseif kind == "set_plot_attr"
        plot, key = find_plot(editor, cmd["plot_id"]), Symbol(cmd["key"])
        plot === nothing && return nothing
        return get!(settings, (plot, key)) do
            follow_setting(value -> setproperty!(plot, key, value), () -> written_value(plot, key), () -> find_plot(editor, objectid(plot)) === plot)
        end
    elseif kind in ("change_layout", "set_layout_attr")
        return get!(settings, :layout) do
            blocks = Set(objectid(block) for block in _blocks(arrangement(figure.layout)))
            ## Once code adds or deletes a block, the layouts from before no longer fit the figure.
            follow_setting(show_layout!, () -> arrangement(figure.layout),
                () -> Set(objectid(block) for block in _blocks(arrangement(figure.layout))) == blocks)
        end
    end
    return get!(settings, :annotations) do
        follow_setting(saved -> _restore_annotations!(editor, saved),
            () -> [(line, line.code, line.plot !== nothing) for line in editor.annotations])
    end
end

# ── Edits of a figure that `Figure(plot)` drew ──

# The plot after a change of its layout, read from the arrangement that its preview shows.
function _change_grafico_layout(editor::FigureEditor, plot, change)
    root = arrangement(editor.figure.layout)
    change_layout!(root, editor, change)
    if change["kind"] == "resize_split"
        dim = Bool(change["is_vertical"]) ? COLS : ROWS
        sizes = _find_grid(root, _active_gridlayout(editor.figure)).sizes[dim]
        return Grafico.set_layout(plot, dim == COLS ? :colsizes : :rowsizes, sizes)
    end
    blk = find_block(editor, change["block_id"])
    _, cell = _find(root, blk)
    s = cell.settings
    if blk isa Makie.AbstractAxis
        ## The figure has an axis for each visible inset, in the order of the plot.
        shown = [b for b in editor.figure.content if b isa Makie.AbstractAxis && !isnothing(_find(root, b)[2].parent)]
        index = findall(ins -> ins.visible, plot.insets)[findfirst(==(blk), shown)]
        side(size, align) = (start = align * (1 - size); (start, start + size))
        bbox = round.((side(s[:width].x, s[:halign])..., side(s[:height].x, s[:valign])...); digits = 4)
        return Grafico.set_inset(plot, index, :bbox, bbox)
    elseif blk isa Makie.Colorbar
        return Grafico.set_theme(plot, :Colorbar, :position, _grafico_side(root, blk))
    end
    position = _grafico_side(root, blk)
    plot = Grafico.set_theme(plot, :Legend, :position, position)
    position === :inside || return plot
    return Grafico.set_theme(Grafico.set_theme(plot, :Legend, :halign, s[:halign]), :Legend, :valign, s[:valign])
end

# The plot with the setting `key` of its legend. A role such as `:color` sets the text of its entries.
_set_legend(plot, key::Symbol, value) =
    key in (:color, :marker, :linestyle, :markersize, :linewidth) ? Grafico.set_scale(plot, key, :labels, value) :
        Grafico.set_theme(plot, :Legend, key, value)

# The plot with the arguments of the mapping of `line` in the given order. Each entry of `order` is the key
# of an argument, its position or its role, and the role that it gets, or `nothing` to count by its position.
function _arrange_mapping(plot, line, order)
    return Grafico._with_own(plot, line) do layer
        value(key) = key isa Integer ? layer.positional[key] : layer.named[Symbol(key)]
        positional = Any[value(key) for (key, role) in order if role === nothing]
        named = Grafico.NamedArguments(Symbol(role) => value(key) for (key, role) in order if role !== nothing)
        Grafico.Layer(layer.steps, layer.data, positional, named)
    end
end

# The plot with `line` drawn as `plottype`. A setting that the plot type lacks, such as the `marker` of a line, leaves the plot, and
# returns once the user chooses a plot type that has it.
function _with_plottype(editor::FigureEditor, plot, line::Int, plottype)
    plot = Grafico.set_plottype(plot, line, plottype)
    layer = plot.lines[line].layers.layer
    layer isa Grafico.Layer || return plot
    i = findlast(step -> step isa Grafico.Visual, layer.steps)
    ## The attributes of the visual, and then the roles of the mapping.
    own = [(; key, value, is_mapped) for (settings, is_mapped) in ((layer.steps[i].attributes, false), (layer.named, true)) for (key, value) in pairs(settings)]
    aside = filter(setting -> !any(other -> other.key === setting.key, own), get(editor.set_aside, line, []))
    takes(setting) = Grafico.takes_setting(Grafico.drawn_plottype(layer), setting.key)
    editor.set_aside[line] = filter(!takes, [own; aside])
    kept(is_mapped) = Grafico.NamedArguments(setting.key => setting.value for setting in [own; aside] if setting.is_mapped == is_mapped && takes(setting))
    steps = copy(layer.steps)
    steps[i] = Grafico.Visual(steps[i]; attributes = kept(false))
    return Grafico._with_own(_ -> Grafico.Layer(steps, layer.data, layer.positional, kept(true)), plot, line)
end

# The plot after the editor command `cmd`, such as `{"cmd": "set_visual", "layer_id": 2, "key":
# "color", "expr": ":red"}`. A `layer_id` or an `id` is the place of a line among the lines of the
# plot, a `layer_id` after them is a named line, such as `f = fit(...)`, and a `layer_id` of `nothing`
# or 0 is the header.
function _edited_graphic(editor::FigureEditor, plot, kind::String, cmd::Dict{String, Any})
    value(key) = Grafico.evaluate_code(string(cmd[key]))
    function line()
        (cmd["layer_id"] === nothing || cmd["layer_id"] == 0) && return nothing
        id = Int(cmd["layer_id"])
        return id > length(plot.lines) ? first(plot.steps[id - length(plot.lines)]) : id
    end
    key() = Symbol(cmd["key"])
    floats(v) = v === nothing ? nothing : Tuple(round(Float64(x); sigdigits = 5) for x in v)
    if kind == "set_visual"
        return Grafico.set_visual(plot, line(), key(), value("expr"))
    elseif kind == "remove_visual"
        return Grafico.set_visual(plot, line(), key(), nothing)
    elseif kind == "set_layer_visible"
        return Grafico.set_visible(plot, line(), Bool(cmd["visible"]))
    elseif kind == "set_layer_plottype"
        return _with_plottype(editor, plot, line(), value("plottype_expr"))
    elseif kind == "add_layer"
        return Grafico.add_line(plot, Grafico.visual(value("plottype_expr")))
    elseif kind == "remove_layer"
        return Grafico.remove_line(plot, line())
    elseif kind == "move_layer"
        return Grafico.move_line(plot, line(), Int(cmd["delta"]))
    elseif kind in ("set_mapping", "remove_mapping")
        ## A mapping such as `:V => log10 => "V (log)"`: the value, its function and its label.
        parts = kind == "remove_mapping" ? String[] : String[string(cmd["value_expr"])]
        isempty(parts) || get(cmd, "transform_expr", nothing) === nothing || push!(parts, string(cmd["transform_expr"]))
        isempty(parts) || get(cmd, "label", nothing) === nothing || push!(parts, repr(string(cmd["label"])))
        mapped = isempty(parts) ? nothing : _eval_mapped(join(parts, " => "))
        key = cmd["role"]
        key isa Integer && return Grafico.set_mapping(plot, line(), Int(key), mapped)
        plot = Grafico.set_mapping(plot, line(), Symbol(key), mapped)
        ## A column takes the place of the fixed value that the layer had, such as `color = :red`.
        layer = line() isa Int ? plot.lines[line()].layers.layer : nothing
        has_value = layer isa Grafico.Layer && any(step -> step isa Grafico.Visual && haskey(step.attributes, Symbol(key)), layer.steps)
        return mapped !== nothing && has_value ? Grafico.set_visual(plot, line(), Symbol(key), nothing) : plot
    elseif kind == "arrange_mapping"
        return _arrange_mapping(plot, line(), cmd["order"])
    elseif kind == "set_computation"
        ## A value of `nothing` removes the step.
        i = Int(cmd["step"])
        new = cmd["expr"] === nothing ? nothing : value("expr")
        new = new === nothing ? Any[] : new isa Grafico.Layer ? new.steps : Any[new]
        return Grafico._with_own(layer -> Grafico._with_steps(steps -> [steps[1:(i - 1)]; new; steps[(i + 1):end]], layer), plot, line())
    elseif kind == "set_scale"
        return Grafico.set_scale(plot, Symbol(cmd["role"]), key(), value("expr"))
    elseif kind == "set_axes"
        return Grafico.set_axes(plot, key(), value("expr"))
    elseif kind == "set_legend"
        return _set_legend(plot, key(), value("expr"))
    elseif kind == "remove_legend"
        return _set_legend(plot, key(), nothing)
    elseif kind == "set_theme"
        base = cmd["base"] === nothing ? nothing : Symbol(cmd["base"])
        cmd["key"] === nothing && return Grafico.set_theme(plot; base)
        return Grafico.set_theme(plot; base, key = key(), value = cmd["expr"] === nothing ? nothing : value("expr"))
    elseif kind == "set_inspector"
        return Grafico.set_inspector(plot, Grafico.Inspector(Symbol.(cmd["fields"])...; show = Bool(cmd["show"]),
            title = cmd["title"], show_coords = Bool(cmd["show_coords"]), digits = Int(cmd["digits"])))
    elseif kind == "add_mark"
        return Grafico.add_line(plot, value("code"))
    elseif kind == "set_mark"
        return Grafico.set_line(plot, Int(cmd["id"]), value("code"))
    elseif kind == "move_mark"
        relative = get(cmd, "relative", nothing)
        unit = relative === nothing ? nothing : relative ? :relative : :data
        id = Int(cmd["id"])
        mark = plot.lines[id].layers.layer
        handle = only(h for h in Grafico.mark_handles(mark) if string(h.name) == cmd["handle"])
        axis = find_axis(editor, _primary_axis_id(editor.figure))
        x, y = map((:x, :y), (1, 2)) do name, dim
            value, old = cmd[string(name)], handle[name]
            value === nothing && return nothing
            is_part = relative === nothing ? old !== nothing && old[2] === :relative : relative
            return is_part ? round(Float64(value); digits = 4) : round_to_pixel(axis, dim, value)
        end
        moved = Grafico.move_mark(mark, handle.name, x, y; unit)
        return Grafico.set_line(plot, id, moved)
    elseif kind == "add_inset"
        settings = (; bbox = floats(cmd["bbox"]), xlimits = floats(get(cmd, "xlimits", nothing)), ylimits = floats(get(cmd, "ylimits", nothing)))
        return Grafico.add_inset(plot, Grafico.inset(; (k => v for (k, v) in pairs(settings) if v !== nothing)...))
    elseif kind == "set_inset_attr"
        return Grafico.set_inset(plot, Int(cmd["id"]), key(), value("expr"))
    elseif kind == "remove_inset"
        return Grafico.remove_inset(plot, Int(cmd["id"]))
    elseif kind == "set_layout_attr"
        return Grafico.set_layout(plot, key(), value("expr"))
    elseif kind == "set_colorbar_attr"
        return Grafico.set_theme(plot, :Colorbar, key(), value("expr"))
    elseif kind == "change_layout"
        return _change_grafico_layout(editor, plot, cmd["change"])
    end
    return plot
end
