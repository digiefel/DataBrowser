# The Plot tab: the mapping, the layers and the settings of a Grafico plot, or the plots and the
# settings of each axis of any other figure.

struct PlotTab <: Tab end
title(::PlotTab) = "Plot"
icon(::PlotTab) = PLOT_ICON
is_live(panel, ::PlotTab) = !panel.state["has_grafico"]

lines(panel, ::PlotTab) = Any[point_lines(panel); panel.state["has_grafico"] ? plot_lines(panel) : figure_lines(panel)]

"The layer that is open when the panel starts: the first one."
function first_item(panel)
    layers = drawn_layers(panel)
    return isempty(layers) ? nothing : LayerItem(first(layers)["id"])
end
drawn_layers(panel) = [layer for layer in panel.state["layers"] if !layer["is_annotation"]]

# ## A Grafico plot

const ATTRIBUTE_ROLES = ["color", "marker", "markersize", "linestyle", "linewidth"]
const PANEL_ROLES = ["row", "col", "wrap"]

function plot_lines(panel)
    layers = drawn_layers(panel)
    order = in_new_order(panel, layers, [LayerItem(layer["id"]) for layer in layers])
    shown = has_one_mapping(layers, panel.state) ? Any[] : mapping_lines(panel)
    for (at, layer) in enumerate(layers[order])
        append!(shown, layer_lines(panel, layer, at, layers))
    end
    push!(shown, Actions(:layers, ["+ visual" => add_layer]), Rule())
    append!(shown, axes_lines(panel))
    append!(shown, scales_lines(panel))
    append!(shown, layout_lines(panel))
    append!(shown, theme_lines(panel))
    append!(shown, inspector_lines(panel))
    return shown
end

# Whether the only layer has the mapping of the plot, as in `data(table) * mapping(:x, :y) * visual(Lines)`.
has_one_mapping(layers, state) = length(layers) == 1 && !isempty(only(layers)["mapping"]) && isempty(state["header_mapping"])

function add_layer(panel)
    ## The new layer opens, because its id is the next place among the lines of the plot.
    count = maximum(layer -> layer["id"], [layer for layer in [panel.state["layers"]; panel.state["marks"]] if !get(layer, "is_statement_only", false)]; init = 0)
    panel.open_item = LayerItem(count + 1)
    send!(panel, command("add_layer"; plottype_expr = "Scatter"))
end

columns_of(panel) = Choice([column["name"] for column in get(panel.state, "columns", [])],
    [join(column["samples"], ", ") for column in get(panel.state, "columns", [])])

# The mapping of the plot: its arguments, those that all layers still need, and the roles that it can add.
function mapping_lines(panel)
    (; state) = panel
    roles = [state["header_arguments"]; "y2"; ATTRIBUTE_ROLES; PANEL_ROLES; "group"]
    shown = argument_lines(panel, nothing, state["header_mapping"], state["header_missing_arguments"], roles)
    given = [state["header_missing_arguments"]; [line.name for line in shown]]
    return push!(shown, Actions(:mapping, ask_items(panel, nothing, setdiff(roles, given, state["header_arguments"]))))
end

# The words that add a mapping: a click shows a line with the list of the columns.
ask_items(panel, layer, roles) = Pair{String, Any}["+ $role" => (panel -> ask!(panel, layer, role)) for role in roles]
function ask!(panel, layer, role)
    panel.asked = (layer, role)
    panel.focus = (:mapping, layer, role)
end

# The arguments of `layer`, or of the plot if it is `nothing`, and then those without a column.
function argument_lines(panel, layer, entries, missing_arguments, roles)
    columns = columns_of(panel)
    subjects = [(:mapping, layer, entry["key"]) for entry in entries]
    order = in_new_order(panel, entries, subjects)
    count_by_place = count(entry -> entry["key"] isa Int, entries)
    ## The arguments that count by their position come before those with a role, as in Julia.
    places(entry) = entry["key"] isa Int ? (1:count_by_place) : ((count_by_place + 1):length(entries))
    keys_in(order) = Any[(entries[i]["key"], entries[i]["key"] isa Int ? nothing : entries[i]["key"]) for i in order]
    arrange(order) = command("arrange_mapping"; layer_id = layer, order)
    shown = Any[]
    for (at, i) in enumerate(order)
        entry = entries[i]
        (; key, value_expr, label, transform_expr) = (; (Symbol(k) => v for (k, v) in entry)...)
        has_role = key isa String
        setting = Mapped(layer, key, label, transform_expr)
        text = unfinished_text(panel, setting)
        typed = text !== nothing || name(setting) in panel.typed || isempty(columns.options)
        code = text !== nothing ? text : !typed ? value_expr : join(filter(!isnothing, [value_expr, transform_expr, label === nothing ? nothing : repr(label)]), " => ")
        ## A position keeps its meaning while the user drags another argument there.
        meaning = has_role ? key : something(entries[at]["argument"], "unused")
        function take_role(role)
            new = keys_in(eachindex(entries))
            new[i] = (key, role)
            return arrange([filter(entry -> entry[2] === nothing, new); filter(entry -> entry[2] !== nothing, new)])
        end
        seat = Seat(at, places(entry), (from, to) -> (order = keys_in(eachindex(entries)); insert!(order, to, popat!(order, from)); arrange(order)))
        ## `x` loses its role again once the plot also has a `y`, so it looks the same until then.
        looks_named = has_role && !(layer === nothing && !isempty(missing_arguments) && key in panel.state["header_arguments"])
        push!(shown, Argument(typed ? Mapped(layer, key) : setting, meaning, looks_named, code, typed, columns, setdiff(roles, [entry["key"] for entry in entries]), take_role, seat))
    end
    ## The line stays while the figure doesn't take the value, so that the user can correct it.
    panel.asked !== nothing && any(entry -> panel.asked == (layer, something(entry["argument"], entry["key"])), entries) && (panel.asked = nothing)
    asked = panel.asked !== nothing && panel.asked[1] == layer && panel.asked[2] != "other" ? [panel.asked[2]] : String[]
    ## So do the lines of the texts that give no value.
    given = [entry["key"] for entry in entries]
    append!(asked, [key[3] for key in keys(panel.state["unfinished"]) if key isa Tuple && key[1] === :mapping && key[2] == layer && key[3] isa String && !(key[3] in given)])
    for role in [missing_arguments; setdiff(asked, missing_arguments)]
        setting = Mapped(layer, role)
        text = unfinished_text(panel, setting)
        typed = text !== nothing || name(setting) in panel.typed || isempty(columns.options)
        push!(shown, Argument(setting, role, !(role in missing_arguments), text, typed, columns, String[], nothing, Seat(1, 1:1, nothing)))
    end
    return shown
end

"The attributes that each plot type offers first, with the code of the value that they start from."
const FIRST_VALUES = ["color" => ":steelblue", "colormap" => ":plasma", "markersize" => "12", "marker" => ":rect", "linewidth" => "2", "linestyle" => ":dash",
    "alpha" => "0.6", "strokewidth" => "1", "strokecolor" => ":black", "bins" => "20", "text" => "\"Text\"", "fontsize" => "14",
    "span" => "1", "degree" => "1"]
const ATTRIBUTES = Dict(
    "Scatter" => ["color", "markersize", "marker", "alpha", "strokewidth"],
    "Lines" => ["color", "linewidth", "linestyle", "alpha"],
    "ScatterLines" => ["color", "markersize", "marker", "linewidth", "linestyle", "alpha"],
    "Smooth" => ["color", "span", "degree", "linewidth", "linestyle", "alpha"],
    "Stairs" => ["color", "linewidth", "linestyle", "alpha"],
    "Stem" => ["color", "markersize", "marker"],
    "LineSegments" => ["color", "linewidth", "linestyle", "alpha"],
    "BarPlot" => ["color", "alpha", "strokewidth"],
    "Hist" => ["color", "bins", "alpha", "strokewidth"],
    "Density" => ["color", "alpha", "strokewidth", "strokecolor"],
    "Errorbars" => ["color", "linewidth"],
    "Rangebars" => ["color", "linewidth"],
    "Heatmap" => ["colormap", "alpha"],
    "Contour" => ["color", "colormap", "linewidth"],
    "Surface" => ["colormap", "alpha"],
    "Image" => ["colormap", "alpha"],
    "MeshScatter" => ["color", "markersize", "alpha"],
    "Makie.Text" => ["text", "color", "fontsize"],
)

short_code(code) = replace(code, r"^:(?=\w+$)" => "")
summary(pairs) = join(("$key $(short_code(code))" for (key, code) in pairs), ", ")

function layer_lines(panel, layer, at, layers)
    id, item = layer["id"], LayerItem(layer["id"])
    is_drawn = !layer["is_statement_only"]
    ids = [other["id"] for other in layers if !other["is_statement_only"]]
    plottype = layer["plottype_expr"]
    ## While the user drags a layer, all of them are closed.
    open = panel.open_item == item && !(panel.moving !== nothing && panel.moving.subject isa LayerItem)
    settings = [key => entry["expr"] for (key, entry) in layer["visual_kwargs"]]
    ## An attribute whose first text gives no value has a line too.
    append!(settings, [setting.key => kept.code for (setting, kept) in panel.state["unfinished"] if setting isa Visual && setting.layer == id && !any(pair -> first(pair) == setting.key, settings)])
    ## A named line of the plot, such as `f = fit(...)`, is not drawn, and keeps its place.
    text = something(layer["name"], isempty(plottype) ? "Layer" : plottype)
    seat = Seat(at, 1:length(ids), (from, to) -> command("move_layer"; layer_id = id, delta = Int(ids[to]) - Int(ids[from])))
    own = [something(entry["argument"], string(entry["key"])) => entry["value_expr"] for entry in layer["mapping"]]
    title = ItemTitle(panel, item, text, open ? "" : summary([own; settings]), layer["visible"], open, is_drawn ? LineCode(id) : nothing, layer["code"], is_drawn && length(ids) > 1, is_drawn ? seat : nothing)
    open || return Any[title]
    columns = columns_of(panel)
    roles = [layer["arguments"]; ATTRIBUTE_ROLES; has_one_mapping(layers, panel.state) ? PANEL_ROLES : []; "group"]
    type = is_drawn ? [property_line(panel, PlotType(id), PlotTypeChoice(), plottype)] : []
    shown = Any[title; type; argument_lines(panel, id, layer["mapping"], layer["missing_arguments"], roles)]
    append!(shown, [property_line(panel, Computation(id, step), CodeField(), code) for (step, code) in layer["computations"]])
    is_drawn || return with_edge(shown, LAYER_COLOR)
    append!(shown, [property_line(panel, Visual(id, key), attribute_control(key), code; columns = key in ATTRIBUTE_ROLES ? columns : NO_COLUMNS) for (key, code) in settings])
    panel.asked == (id, "other") && push!(shown, NewAttribute(id))
    given = [first.(settings); [entry["key"] for entry in layer["mapping"]]]
    offered = setdiff(get(ATTRIBUTES, plottype, ["color", "alpha"]), given)
    first_value(key) = last(FIRST_VALUES[findfirst(pair -> first(pair) == key, FIRST_VALUES)])
    items = Pair{String, Any}["+ $key" => typed_change(Visual(id, key), first_value(key)) for key in offered]
    ## An argument of the layer replaces that of the plot. Few plots have a `z`.
    has_z = any(entry -> entry["argument"] == "z", panel.state["header_mapping"])
    more = setdiff(layer["arguments"], given, layer["missing_arguments"], has_z ? [] : ["z"])
    has_one_mapping(layers, panel.state) && append!(more, setdiff([PANEL_ROLES; "group"], given))
    append!(items, ask_items(panel, id, more))
    push!(shown, Actions(id, push!(items, "+ other" => (panel -> (panel.asked = (id, "other"); panel.focus = (:new, id))))))
    return with_edge(shown, LAYER_COLOR)
end

# ## Any other figure

axes_of(panel) = [block for block in panel.editor.figure.content if block isa Makie.AbstractAxis]

# The user's plots in an axis. An `LScene` also draws its 3D axis as a plot.
plots_of(axis) = [plot for plot in axis.scene.plots if !(plot isa Makie.OldAxis)]

# "Axis 2: Temperature", or "Axis 2" without a title.
function axis_name(i, axis)
    text = hasproperty(axis, :title) ? string(axis.title[]) : ""
    return isempty(text) ? "Axis $i" : "Axis $i: $text"
end

const PLOT_KEYS = ["text", "color", "colormap", "alpha", "marker", "markersize", "linewidth", "linestyle", "strokecolor", "strokewidth", "fontsize"]

function figure_lines(panel)
    shown = Any[]
    for (i, axis) in enumerate(axes_of(panel))
        push!(shown, Title(axis_name(i, axis)))
        plots = plots_of(axis)
        isempty(plots) && push!(shown, Note("This axis has no plots."))
        foreach(plot -> append!(shown, makie_plot_lines(panel, plot)), plots)
        append!(shown, makie_axis_lines(panel, axis))
    end
    isempty(shown) && return Any[Note("This figure has no axes.")]
    gaps = gap_lines(panel)
    return isempty(gaps) ? shown : [shown; Rule(); gaps]
end

"The type of a plot as a word, such as `Scatter`."
plot_name(plot) = titlecase(string(Makie.plotkey(plot)))

function makie_plot_lines(panel, plot)
    item = PlotItem(objectid(plot))
    label = haskey(plot, :label) ? plot.label[] : nothing
    open = panel.open_item == item
    shown = Any[ItemTitle(panel, item, plot_name(plot), label isa AbstractString ? label : "", plot.visible[], open, nothing, "", false, nothing)]
    open || return shown
    for key in PLOT_KEYS
        haskey(plot, Symbol(key)) || continue
        value = written_value(plot, Symbol(key))
        ## A plot such as a contour has no color of its own, and takes those of its colormap.
        (value === nothing && key in ("color", "strokecolor")) && continue
        key == "colormap" && !uses_colormap(plot) && continue
        ## To Makie, a line without a style is a solid one.
        key == "linestyle" && value === nothing && (value = :solid)
        many = value isa AbstractArray || value isa Makie.AbstractPattern
        push!(shown, property_line(panel, PlotSetting(item.id, key), many ? ReadOnly() : attribute_control(key), setting_code(value)))
    end
    return with_edge(shown, LAYER_COLOR)
end

uses_colormap(plot) = !haskey(plot, :color) || (color = written_value(plot, :color); color === nothing || color isa Union{Number, AbstractArray{<:Union{Missing, Number}}})
