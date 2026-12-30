# The settings of a plot below its layers. A section has the name of the line of the plot that sets
# them: `Axes`, `Scales`, `Layout`, `Theme` or `Inspector`. It shows what the plot sets, and offers the rest:
#
#     Axes              x  y  all
#     scale             linear  log10  log2  ln        a `Property` for each setting of the plot
#     + label  + limits  + reversed                    `Actions` for the others

"A setting that a section offers: its name, its control and the code of the value that it starts from."
struct Offer
    key::String
    control::Control
    first::String
end

## Of an axis, or of a color.
const SCALE_FUNCTIONS = Segments(["linear" => "identity", "log10" => "log10", "log2" => "log2", "ln" => "log"])
const SIDES = Segments(["left" => ":left", "right" => ":right", "top" => ":top", "bottom" => ":bottom"])

# The settings of one axis. `limits` is the code of its present limits.
axis_offers(limits) = [
    Offer("label", TextField(), "\"\""), Offer("scale", SCALE_FUNCTIONS, "log10"), Offer("limits", CodeField(), limits),
    Offer("reversed", YES_NO, "true"), Offer("gridvisible", YES_NO, "false"), Offer("minorgridvisible", YES_NO, "true"),
    Offer("ticksvisible", YES_NO, "false"), Offer("minorticksvisible", YES_NO, "true"), Offer("ticklabelrotation", Range(0, 1.6, 0.1), "0.8"),
]
const PANEL_OFFERS = [
    Offer("title", TextField(), "\"\""),
    Offer("aspect", Segments(["free" => "nothing", "square" => "AxisAspect(1)", "data" => "DataAspect()"]), "AxisAspect(1)"),
    Offer("topspinevisible", YES_NO, "false"), Offer("rightspinevisible", YES_NO, "false"),
    Offer("bottomspinevisible", YES_NO, "false"), Offer("leftspinevisible", YES_NO, "false"),
]
const SCALE_OFFERS = [
    Offer("label", TextField(), "\"\""), Offer("scale", SCALE_FUNCTIONS, "log10"), Offer("colormap", ColormapChoice(), ":plasma"), Offer("colorrange", CodeField(), "(0, 1)"),
    Offer("palette", CodeField(), "[:seagreen, :orange]"), Offer("categories", CodeField(), "sorter([])"), Offer("legend", YES_NO, "false"),
]
const THEME_OFFERS = [
    Offer("theme", ThemeChoice(), "dark"), Offer("fontsize", Range(6, 36, 1), "18"), Offer("backgroundcolor", Swatch(), ":gray95"), Offer("textcolor", Swatch(), ":gray30"),
    Offer("colgap", Range(0, 64, 1), "32"), Offer("rowgap", Range(0, 64, 1), "32"),
]
const SHARE = Segments(["all" => ":all", "none" => ":none"])
const LAYOUT_OFFERS = [
    Offer("linkxaxes", Segments(["all" => ":all", "column" => ":colwise", "none" => ":none"]), ":none"),
    Offer("linkyaxes", Segments(["all" => ":all", "row" => ":rowwise", "none" => ":none"]), ":none"),
    Offer("sharexlabel", SHARE, ":none"), Offer("shareylabel", SHARE, ":none"),
]
const LEGEND_OFFERS = [
    Offer("show", YES_NO, "false"), Offer("position", Segments([SIDES.options; "in" => ":inside"]), ":bottom"),
    Offer("orientation", Segments(["vertical" => ":vertical", "horizontal" => ":horizontal"]), ":horizontal"), Offer("title", TextField(), "\"\""),
    Offer("framevisible", YES_NO, "false"), Offer("framecolor", Swatch(), ":gray50"), Offer("backgroundcolor", Swatch(), ":gray95"),
    Offer("nbanks", Range(1, 6, 1), "2"), Offer("labelsize", Range(8, 28, 1), "12"), Offer("merge", YES_NO, "true"),
]
const COLORBAR_OFFERS = [
    Offer("show", YES_NO, "false"), Offer("position", SIDES, ":bottom"), Offer("label", TextField(), "\"\""), Offer("size", Range(6, 36, 1), "20"),
]
const INSPECTOR_OFFERS = [
    Offer("show", YES_NO, "false"), Offer("title", TextField(), "\"Point\""), Offer("fields", TextField(), "\"\""),
    Offer("show_coords", YES_NO, "false"), Offer("digits", Range(1, 8, 1), "3"),
]

"One part of a section: what it offers, the settings that the plot has, as pairs of a key and its code, and the `Setting` of a key."
struct Part
    name::String
    offers::Vector{Offer}
    given::Vector{Pair{String, String}}
    setting::Any
end

codes(entries) = Pair{String, String}[key => entry["expr"] for (key, entry) in entries]

function section_lines(panel, key, parts)
    text = key isa Tuple ? first(key) : key
    open = panel.open_item == key
    described = join(filter(!isempty, [(part.name in ("", "all") || isempty(part.given) ? "" : part.name * " ") * summary(part.given) for part in parts]), ", ")
    shown = Any[SectionTitle(key, text, open ? "" : described, open, nothing)]
    open || return shown
    part = parts[something(findfirst(part -> part.name == get(panel.parts, key, ""), parts), 1)]
    length(parts) > 1 && push!(shown, Parts(key, [part.name for part in parts], part.name))
    append!(shown, part_lines(panel, key, part))
    return with_edge(shown, panel.palette.edge)
end

function part_lines(panel, key, part)
    shown = Any[]
    for (name, code) in part.given
        i = findfirst(offer -> offer.key == name, part.offers)
        push!(shown, property_line(panel, Titled(part.setting(name), name), i === nothing ? CodeField() : part.offers[i].control, code))
    end
    offered = filter(offer -> !any(pair -> first(pair) == offer.key, part.given), part.offers)
    function add(offer)
        setting = part.setting(offer.key)
        return function (panel)
            offer.control isa Union{TextField, CodeField} && (panel.focus = name(setting))
            send!(panel, typed_change(setting, offer.first))
        end
    end
    isempty(offered) || push!(shown, Actions((key, part.name), ["+ $(offer.key)" => add(offer) for offer in offered]))
    return shown
end

# The code of the present limits of an axis along `dim`, with as few digits as they need.
function limits_code(axis, dim)
    axis isa Makie.Axis || return "(0, 1)"
    box = axis.finallimits[]
    return setting_code(round.((minimum(box)[dim], maximum(box)[dim]); sigdigits = 4))
end

function axes_lines(panel)
    given = codes(panel.state["axes"])
    names = ["x", "y"]
    ## A plot can have more axes, such as `y2` or `z`.
    found(key) = match(r"^([xy](?:[2-9]|[1-9]\d+)?|z)(?=\D)", key)
    append!(names, [found(key)[1] for (key, _) in given if found(key) !== nothing])
    append!(names, [entry["key"] for entry in all_arguments(panel) if entry["key"] isa String && occursin(r"^([xy]\d+|z)$", entry["key"])])
    axes = axes_of(panel)
    parts = map(unique(names)) do name
        own = [key[(length(name) + 1):end] => code for (key, code) in given if found(key) !== nothing && found(key)[1] == name]
        limits = isempty(axes) || !(name in ("x", "y")) ? "(0, 1)" : limits_code(first(axes), name == "x" ? 1 : 2)
        Part(name, axis_offers(limits), own, key -> AxesSetting(name * key))
    end
    push!(parts, Part("all", PANEL_OFFERS, [key => code for (key, code) in given if found(key) === nothing], AxesSetting))
    return section_lines(panel, "Axes", parts)
end
all_arguments(panel) = [panel.state["header_mapping"]; reduce(vcat, (layer["mapping"] for layer in panel.state["layers"]); init = Any[])]

function scales_lines(panel)
    given = Dict(role => codes(entries) for (role, entries) in panel.state["scales"])
    mapped = [entry["key"] for entry in all_arguments(panel)]
    roles = [role for role in ATTRIBUTE_ROLES if role in mapped || haskey(given, role)]
    isempty(roles) && return first_scale_lines(panel)
    of_color = ("scale", "colormap", "colorrange")
    return section_lines(panel, "Scales", [Part(role, role == "color" ? SCALE_OFFERS : filter(offer -> !(offer.key in of_color), SCALE_OFFERS),
        get(given, role, Pair{String, String}[]), key -> ScaleSetting(role, key)) for role in roles])
end

# Before any argument has a scale, the section offers to map one, as `+ color` above the layers does.
function first_scale_lines(panel)
    layers = drawn_layers(panel)
    layer = has_one_mapping(layers, panel.state) ? only(layers)["id"] : nothing
    shown = section_lines(panel, "Scales", [Part("", Offer[], Pair{String, String}[], nothing)])
    panel.open_item == "Scales" || return shown
    ## The line of the new argument stands in its layer, so that layer opens.
    ask(role) = panel -> (layer === nothing || (panel.open_item = LayerItem(layer)); ask!(panel, layer, role))
    return push!(shown, Inside(Actions(:scales, ["+ $role" => ask(role) for role in ATTRIBUTE_ROLES]), panel.palette.edge))
end

# Which panels share their axes and labels, for a plot that has several.
function layout_lines(panel)
    given = codes(panel.state["layout_settings"])
    isempty(given) && !any(entry -> entry["key"] in PANEL_ROLES, all_arguments(panel)) && return Any[]
    return section_lines(panel, "Layout", [Part("", LAYOUT_OFFERS, given, LayoutSetting)])
end

function theme_lines(panel)
    (; state) = panel
    theme = something(state["theme"], Dict{String, Any}("base" => nothing, "settings" => []))
    base = theme["base"]
    general = Part("all", THEME_OFFERS, [base === nothing ? [] : ["theme" => base]; filter(pair -> !(first(pair) in ("Legend", "Colorbar")), codes(theme["settings"]))],
        key -> key == "theme" ? ThemeBase() : ThemeSetting(base, key))
    return section_lines(panel, "Theme", [general, Part("Legend", LEGEND_OFFERS, codes(state["legend"]), LegendSetting),
        Part("Colorbar", COLORBAR_OFFERS, codes(state["colorbar"]), ColorbarSetting)])
end

# What the figure shows about the point under the pointer.
function inspector_lines(panel)
    spec = something(panel.state["inspector"], Dict{String, Any}("show" => true, "title" => nothing, "fields" => String[],
        "show_coords" => true, "digits" => 4, "has_callback" => false))
    if spec["has_callback"]
        open = panel.open_item == "Inspector"
        title = SectionTitle("Inspector", "Inspector", open ? "" : "a function", open, nothing)
        return open ? Any[title, Note("A function of the plot, `Inspector(f)`, writes the text at the pointer.")] : Any[title]
    end
    code = Dict("show" => string(spec["show"]), "title" => repr(something(spec["title"], "")), "fields" => repr(join(spec["fields"], ", ")),
        "show_coords" => string(spec["show_coords"]), "digits" => string(Int(spec["digits"])))
    given = [offer.key => code[offer.key] for offer in INSPECTOR_OFFERS if code[offer.key] != INSPECTOR_DEFAULTS[offer.key]]
    return section_lines(panel, "Inspector", [Part("", INSPECTOR_OFFERS, given, key -> InspectorSetting(spec, key))])
end

# The gaps between the axes of a figure that Makie alone drew.
function gap_lines(panel)
    grid = _active_gridlayout(panel.editor.figure)
    return Any[property_line(panel, LayoutSetting(key), Range(0, 64, 1), setting_code(first(gaps).x); removable = false)
        for (key, gaps) in (("colgaps", grid.addedcolgaps), ("rowgaps", grid.addedrowgaps)) if !isempty(gaps) && first(gaps) isa Fixed]
end

# The settings of an axis that Makie alone drew. They always have a value, so the section shows all of them.
function makie_axis_lines(panel, axis)
    has(key) = hasproperty(axis, Symbol(key))
    function part(name, offers, setting)
        given = Pair{String, String}[]
        for offer in offers
            key = name == "all" ? offer.key : name * offer.key
            dim = findfirst(==(name), ("x", "y"))
            if offer.key == "limits"
                axis isa Makie.Axis && push!(given, offer.key => limits_code(axis, dim))
            elseif has(key)
                push!(given, offer.key => setting_code(getproperty(axis, Symbol(key))[]))
            end
        end
        return Part(name, filter(offer -> any(pair -> first(pair) == offer.key, given), offers), given, setting)
    end
    function setting(name, dim)
        return function (key)
            key == "limits" || return AxisSetting(objectid(axis), name * key)
            return LimitsSetting(objectid(axis), dim, setting_code(Makie.convert_limit_attribute(axis.limits[])[3 - dim]))
        end
    end
    parts = [part("all", PANEL_OFFERS, key -> AxisSetting(objectid(axis), key)); [part(name, axis_offers(""), setting(name, dim)) for (dim, name) in enumerate(("x", "y"))]]
    has("zlabel") && push!(parts, part("z", axis_offers("")[1:1], setting("z", 3)))
    shown = section_lines(panel, ("Axis", objectid(axis)), parts)
    ## The closed section says nothing: Makie doesn't tell which values the user has set.
    title = shown[1]
    shown[1] = SectionTitle(title.key, title.text, "", title.open, nothing)
    return shown
end

## The colors of the background, the grid and the line in the picture of a theme.
theme_colors(theme) =
    theme == "dark" ? (rgb(38, 42, 50), rgb(72, 78, 92), rgb(90, 175, 240)) :
    theme == "black" ? (rgb(12, 13, 16), rgb(48, 52, 62), rgb(245, 170, 50)) :
    theme == "ggplot2" ? (rgb(229, 229, 233), rgb(255, 255, 255), rgb(240, 118, 108)) :
    theme == "minimal" ? (rgb(255, 255, 255), rgb(236, 236, 236), rgb(75, 135, 200)) :
    theme == "latexfonts" ? (rgb(252, 250, 245), rgb(226, 222, 214), rgb(45, 95, 165)) :
    (rgb(250, 251, 253), rgb(224, 228, 234), rgb(40, 118, 210))

# The picture of a theme: a line with its highest point in the middle, over a grid.
function theme_drawing(theme, palette)
    background, grid, line = theme_colors(theme)
    parts = [
        box(-19, -11, 38, 22) => palette.edge,
        box(-18, -10, 36, 20) => background,
        strokes((-16, 0), (16, 0); width = 0.8) => grid,
        strokes((0, -9), (0, 9); width = 0.8) => grid,
        strokes((-15, -6), (0, 5), (15, -3); width = 1.6) => line,
        circle(0, 5, 2) => line,
    ]
    return [polygon => color for (drawing, color) in parts for polygon in drawing]
end
