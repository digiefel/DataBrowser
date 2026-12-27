# The Layers tab: the mappings and the layers of a Grafico plot, or the plots in each axis of any
# other figure.

struct LayersTab <: Tab end
title(::LayersTab) = "Layers"
icon(::LayersTab) = LAYERS_ICON
is_live(panel, ::LayersTab) = !panel.state["has_grafico"]

const PLOTTYPES = ["Scatter", "Lines", "BarPlot", "LineSegments", "Heatmap", "Surface", "Image", "Mesh",
    "MeshScatter", "Hist", "Density", "Violin", "BoxPlot", "Band", "Stairs", "Stem", "Errorbars", "Rangebars",
    ## `Text` alone means Base's `Text` wherever Makie is loaded, so the code needs the module.
    "Contour", "Makie.Text"]
const NAMED_ROLES = ["y2", "color", "marker", "markersize", "linestyle", "linewidth", "row", "col", "wrap", "group"]

cards(panel, ::LayersTab) = panel.state["has_grafico"] ? layer_cards(panel) : plot_cards(panel)

"The layer or the plot that is open when the panel starts: the first one."
function first_item(panel)
    if panel.state["has_grafico"]
        drawn = [layer["id"] for layer in panel.state["layers"] if !layer["is_statement_only"]]
        return isempty(drawn) ? nothing : LayerItem(first(drawn))
    end
    plots = [plot for axis in axes_of(panel) for plot in plots_of(axis)]
    return isempty(plots) ? nothing : PlotItem(objectid(first(plots)))
end

## The layers of a Grafico plot.

"""
The row for a mapping that the layer doesn't have yet: of the argument `role` that its plot type needs, or of
a role that the user chooses among `roles`. Once the user has chosen its column, the layer has the mapping.
"""
struct NewMapping
    layer::Union{Nothing, UInt32}
    role::Union{Nothing, String}
    roles::Vector{String}
    columns::Choice
end
same_blocks(a::NewMapping, b::NewMapping) =
    (a.role === nothing, isempty(a.columns.options)) == (b.role === nothing, isempty(b.columns.options))
subject(line::NewMapping) = (line.layer, line.role)

"The row that adds a setting to the visual of a layer."
struct NewVisual
    layer::UInt32
end
same_blocks(::NewVisual, ::NewVisual) = true
subject(line::NewVisual) = line.layer

function layer_cards(panel)
    (; state) = panel
    columns = Choice([":" * column["name"] for column in state["columns"]], [join(column["samples"], ", ") for column in state["columns"]])
    header = Any[heading(panel, :header, "Header Mappings", INDIGO)]
    header[1].open && append!(header, mapping_lines(panel, nothing, state["header_mapping"],
        state["header_arguments"], state["header_missing_arguments"], columns))
    layers = heading(panel, :layers, "Layers", TEAL)
    shown = [CardLines(:header, header)]
    layers.open || return [shown; CardLines(:layers, [layers])]
    removable = count(layer -> !layer["is_statement_only"], state["layers"]) > 1
    push!(shown, CardLines(:layers, [layers]))
    for layer in state["layers"]
        push!(shown, CardLines(LayerItem(layer["id"]), layer_lines(panel, layer, columns, removable); color = LAYER_COLOR, outer = :layers))
    end
    return push!(shown, CardLines(:add, [Buttons(["+ Add Layer" => command("add_layer"; plottype_expr = "Scatter")])]; color = nothing, outer = :layers))
end

function layer_lines(panel, layer, columns, removable)
    id = layer["id"]
    drawn = !layer["is_statement_only"]
    plottype = layer["plottype_expr"]
    open = panel.open_item == LayerItem(id)
    text = something(layer["name"], isempty(plottype) ? "Layer" : plottype)
    lines = Any[ItemTitle(LayerItem(id), text, layer["visible"], open, drawn, drawn && removable, drawn)]
    open || return lines
    drawn && push!(lines, property_line(panel, PlotType(id), Choice(PLOTTYPES), plottype))
    push!(lines, Rule("mapping"))
    append!(lines, mapping_lines(panel, id, layer["mapping"], layer["arguments"], layer["missing_arguments"], columns))
    drawn || return lines
    push!(lines, Rule("visual"))
    append!(lines, [property_line(panel, Visual(id, key), attribute_control(key), entry["expr"]) for (key, entry) in layer["visual_kwargs"]])
    push!(lines, NewVisual(id))
    return lines
end

# The arguments of the plot type come first, such as x and y: those that have a column, and those that
# still need one. The last row adds any other role.
function mapping_lines(panel, layer, entries, arguments, missing_arguments, columns)
    lines = Any[]
    roles = [entry["role"] for entry in entries]
    line(entry) = property_line(panel, Mapped(layer, entry["role"], entry["label"], entry["transform_expr"]),
        isempty(columns.options) ? CodeField() : columns, entry["value_expr"])
    for argument in arguments
        append!(lines, [line(entry) for entry in entries if entry["role"] == argument])
        argument in missing_arguments && push!(lines, NewMapping(layer, argument, String[], columns))
    end
    append!(lines, [line(entry) for entry in entries if !(entry["role"] in arguments)])
    push!(lines, NewMapping(layer, nothing, setdiff([arguments; NAMED_ROLES], roles, missing_arguments), columns))
    return lines
end

function draw!(place::LinePlace, line::NewMapping)
    (; panel, grid) = place
    align_columns!(grid)
    role, column = Ref{Union{Nothing, String}}(line.role), Ref("")
    function add_mapping()
        (role[] === nothing || isempty(column[])) && return
        send!(panel, change(Mapped(place.row.line.layer, role[], nothing, nothing), column[]))
    end
    ## A list shows `hint` in a dim color until the user chooses an option.
    function chooser!(chosen, columns, options, hint)
        list = dropdown!(place, columns, options, hint; labelcolor = HINT_TEXT) do picked
            chosen[] = picked
            list.label[] = picked
            list.labelcolor[] = VALUE_TEXT
            add_mapping()
        end
        return function (options)
            show_options!(list, options)
            set!(list.label, hint)
            set!(list.labelcolor, HINT_TEXT)
        end
    end
    show_role! = if line.role === nothing
        show_roles! = chooser!(role, 1, Choice(line.roles), "role")
        line -> show_roles!(Choice(line.roles))
    else
        label = name!(place, line.role)
        line -> set!(label.text, fit_name(line.role))
    end
    show_columns! = if isempty(line.columns.options)
        _, show_code! = field!(place, 2:4, ""; hint = ":column") do code
            column[] = code
            add_mapping()
        end
        _ -> show_code!("")
    else
        chooser!(column, 2:4, line.columns, "choose a column")
    end
    return function (line)
        role[], column[] = line.role, ""
        show_role!(line)
        show_columns!(line.columns)
    end
end

function draw!(place::LinePlace, line::NewVisual)
    (; panel, grid) = place
    align_columns!(grid)
    key, show_key! = field!(identity, place, 1, ""; hint = "attribute", font = TEXT_FONT)
    value, show_code! = field!(identity, place, 2:3, ""; hint = "value")
    on_click(plus!(place, 4)) do
        name, code = strip(key.text[]), strip(value.text[])
        (isempty(name) || isempty(code)) && return
        send!(panel, change(Visual(place.row.line.layer, name), String(code)))
    end
    return function (_)
        show_key!("")
        show_code!("")
    end
end

## The plots of any other figure.

axes_of(panel) = [block for block in panel.editor.figure.content if block isa Makie.AbstractAxis]

# The user's plots in an axis. An `LScene` also draws its 3D axis as a plot.
plots_of(axis) = [plot for plot in axis.scene.plots if !(plot isa Makie.OldAxis)]

# "Axis 2: Temperature", or "Axis 2" without a title.
function axis_name(i, axis)
    text = hasproperty(axis, :title) ? string(axis.title[]) : ""
    return isempty(text) ? "Axis $i" : "Axis $i: $text"
end

const PLOT_KEYS = ["text", "color", "colormap", "alpha", "marker", "markersize", "linewidth", "linestyle", "strokecolor", "strokewidth", "fontsize"]

function plot_cards(panel)
    shown = CardLines[]
    for (i, axis) in enumerate(axes_of(panel))
        key = (:plots, objectid(axis))
        title = heading(panel, key, axis_name(i, axis), TEAL)
        plots = plots_of(axis)
        push!(shown, CardLines(key, isempty(plots) ? [title, Note("This axis has no plots.")] : [title]))
        title.open || continue
        append!(shown, [CardLines(PlotItem(objectid(plot)), plot_lines(panel, plot); color = LAYER_COLOR, outer = key) for plot in plots])
    end
    isempty(shown) && push!(shown, CardLines(:none, [Note("This figure has no axes.")]))
    return shown
end

"The type of a plot as a word, such as `Scatter`."
plot_name(plot) = titlecase(string(Makie.plotkey(plot)))

function plot_lines(panel, plot)
    item = PlotItem(objectid(plot))
    kind = plot_name(plot)
    label = haskey(plot, :label) ? plot.label[] : nothing
    open = panel.open_item == item
    lines = Any[ItemTitle(item, label isa AbstractString && !isempty(label) ? "$kind: $label" : kind, plot.visible[], open, true, false, false)]
    open || return lines
    for key in PLOT_KEYS
        haskey(plot, Symbol(key)) || continue
        value = written_value(plot, Symbol(key))
        ## A plot such as a contour has no color of its own, and takes those of its colormap.
        (value === nothing && key in ("color", "strokecolor")) && continue
        key == "colormap" && !uses_colormap(plot) && continue
        ## To Makie, a line without a style is a solid one.
        key == "linestyle" && value === nothing && (value = :solid)
        many = value isa AbstractArray || value isa Makie.AbstractPattern
        push!(lines, property_line(panel, PlotSetting(item.id, key), many ? ReadOnly() : attribute_control(key), setting_code(value)))
    end
    return lines
end

uses_colormap(plot) = !haskey(plot, :color) || (color = written_value(plot, :color); color === nothing || color isa Union{Number, AbstractArray{<:Union{Missing, Number}}})
