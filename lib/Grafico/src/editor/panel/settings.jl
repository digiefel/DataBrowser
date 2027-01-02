# What the user can set in the plot editor. A *setting* is one value of the figure with its own
# commands, such as the title of an axis. The value is Julia code, such as `"Rainfall"` or `:red`.

abstract type Setting end

command(cmd; settings...) = Dict{String, Any}("cmd" => cmd, (string(k) => v for (k, v) in settings)...)

"The command that gives the setting the value `code`."
function change end

"The command that removes the setting, or `nothing` if it always has a value."
removal(::Setting) = nothing

"""
The command `change(setting, code)` with what the editor needs to keep the code if it gives no value: `for_setting` is the
setting of the line where the user typed it. Code that doesn't parse can already fail in `change`.
"""
function typed_change(setting, code, for_setting = setting)
    made = try
        change(setting, code)
    catch err
        command("keep_text"; error = error_text(err))
    end
    return merge(made, Dict{String, Any}("setting" => name(for_setting), "typed" => code))
end

"What distinguishes the setting from the others of the figure, whatever its value."
name(setting::Setting) = setting

title(setting::Setting) = setting.key

# The names of the settings of a layer after an edit that changes the numbers of the layers.
function FigureEditing.renumbered(setting::S, layer, argument) where {S <: Setting}
    place = findfirst(in((:layer, :id)), fieldnames(S))
    place === nothing && return setting
    id = layer(getfield(setting, place))
    return id === nothing ? nothing : S((i == place ? id : getfield(setting, i) for i in 1:fieldcount(S))...)
end
function FigureEditing.renumbered(setting::Tuple, layer, argument)
    kind, id = setting
    if kind === :mapping
        new = argument(id, setting[3])
        return new === nothing ? nothing : (:mapping, new...)
    elseif kind === :annotation
        new = layer(id)
        return new === nothing ? nothing : (:annotation, new, setting[3])
    end
    return setting
end

## Settings of a Grafico plot. `layer` is the id of a layer, or `nothing` for the header.

"An argument of a mapping. `key` is its position, or its role."
struct Mapped <: Setting
    layer::Union{Nothing, UInt32}
    key::Union{Int, String}
    label::Union{Nothing, String}
    transform::Union{Nothing, String}
end
Mapped(layer, key) = Mapped(layer, key, nothing, nothing)
change(s::Mapped, code) = command("set_mapping"; layer_id = s.layer, role = s.key, value_expr = code, label = s.label, transform_expr = s.transform)
removal(s::Mapped) = command("remove_mapping"; layer_id = s.layer, role = s.key)
name(s::Mapped) = (:mapping, s.layer, s.key)
title(s::Mapped) = string(s.key)

struct Visual <: Setting
    layer::UInt32
    key::String
end
change(s::Visual, code) = command("set_visual"; layer_id = s.layer, key = s.key, expr = code)
removal(s::Visual) = command("remove_visual"; layer_id = s.layer, key = s.key)

struct PlotType <: Setting
    layer::UInt32
end
change(s::PlotType, code) = command("set_layer_plottype"; layer_id = s.layer, plottype_expr = code)
title(::PlotType) = "type"

"A step of a layer that computes, such as `apply(:y => mean)`. `step` is its place among the steps."
struct Computation <: Setting
    layer::UInt32
    step::Int
end
change(s::Computation, code) = command("set_computation"; layer_id = s.layer, step = s.step, expr = code)
removal(s::Computation) = command("set_computation"; layer_id = s.layer, step = s.step, expr = nothing)
title(::Computation) = "compute"

"A setting of `Axes`, such as `:xscale` or `:title`."
struct AxesSetting <: Setting
    key::String
end
change(s::AxesSetting, code) = command("set_axes"; key = s.key, expr = code)
removal(s::AxesSetting) = command("set_axes"; key = s.key, expr = "nothing")

"A setting of the scale of a role, such as the colormap of `color`."
struct ScaleSetting <: Setting
    role::String
    key::String
end
change(s::ScaleSetting, code) = command("set_scale"; role = s.role, key = s.key, expr = code)
removal(s::ScaleSetting) = command("set_scale"; role = s.role, key = s.key, expr = "nothing")

"A setting of the plot's `Theme`, which starts from the theme `base`, such as `:dark`."
struct ThemeSetting <: Setting
    base::Union{Nothing, String}
    key::String
end
change(s::ThemeSetting, code) = command("set_theme"; base = s.base, key = s.key, expr = code)
removal(s::ThemeSetting) = command("set_theme"; base = s.base, key = s.key, expr = nothing)
name(s::ThemeSetting) = (:theme, s.key)

"The theme that the plot starts from, such as `dark`."
struct ThemeBase <: Setting end
change(::ThemeBase, code) = command("set_theme"; base = code == "none" ? nothing : code, key = nothing, expr = nothing)
removal(s::ThemeBase) = change(s, "none")

struct LegendSetting <: Setting
    key::String
end
change(s::LegendSetting, code) = command("set_legend"; key = s.key, expr = code)
removal(s::LegendSetting) = command("remove_legend"; key = s.key)

struct ColorbarSetting <: Setting
    key::String
end
change(s::ColorbarSetting, code) = command("set_colorbar_attr"; key = s.key, expr = code)
removal(s::ColorbarSetting) = command("set_colorbar_attr"; key = s.key, expr = "nothing")

"A setting of what the figure shows about the point under the pointer. `spec` holds all of them."
struct InspectorSetting <: Setting
    spec::Dict{String, Any}
    key::String
end
function change(s::InspectorSetting, code)
    value = Meta.parse(code)
    s.key == "fields" && (value = filter(!isempty, [strip(part, [' ', ':']) for part in split(value, ',')]))
    s.key == "title" && isempty(value) && (value = nothing)
    (; show, title, fields, show_coords, digits) = (; (Symbol(k) => v for (k, v) in s.spec)..., Symbol(s.key) => value)
    return command("set_inspector"; show, title, fields, show_coords, digits)
end
removal(s::InspectorSetting) = change(s, INSPECTOR_DEFAULTS[s.key])
name(s::InspectorSetting) = (:inspector, s.key)
const INSPECTOR_DEFAULTS = Dict("show" => "true", "title" => "\"\"", "fields" => "\"\"", "show_coords" => "true", "digits" => "4")

"Whether the code of the plot starts with `using`, or ends with the call that draws the figure."
struct CodeSetting <: Setting
    imports::Bool
    figure::Bool
    key::Symbol
end
change(s::CodeSetting, code) = command("request_code"; include_imports = s.key === :imports ? code == "true" : s.imports,
    include_figure = s.key === :figure ? code == "true" : s.figure)
name(s::CodeSetting) = (:code, s.key)

## Settings of any figure.

"An attribute of the axis with the id `axis`."
struct AxisSetting <: Setting
    axis::UInt64
    key::String
end
change(s::AxisSetting, code) = command("set_axis_attr"; axis_id = s.axis, key = s.key, expr = code)

"The limits of an axis along x (1) or y (2). `other` is the code of the limits along the other one."
struct LimitsSetting <: Setting
    axis::UInt64
    dim::Int
    other::String
end
change(s::LimitsSetting, code) =
    command("set_axis_attr"; axis_id = s.axis, key = "limits", expr = s.dim == 1 ? "($code, $(s.other))" : "($(s.other), $code)")
name(s::LimitsSetting) = (:limits, s.axis, s.dim)

"An attribute of the plot with the id `plot`."
struct PlotSetting <: Setting
    plot::UInt64
    key::String
end
change(s::PlotSetting, code) = command("set_plot_attr"; plot_id = s.plot, key = s.key, expr = code)

"A setting of the plot's `Layout`, or a gap between the axes of any other figure."
struct LayoutSetting <: Setting
    key::String
end
change(s::LayoutSetting, code) = command("set_layout_attr"; key = s.key, expr = code)
removal(s::LayoutSetting) = command("set_layout_attr"; key = s.key, expr = "nothing")

"""
A value in the code of an annotation, such as the 4 in `visual(HLines, 4; color = :red)`. `key` is the place of
a number in the code, or the name of a keyword. `code` is the code of the annotation.
"""
struct AnnotationSetting <: Setting
    id::UInt32
    code::String
    key::Union{Int, String}
    title::String
end
change(s::AnnotationSetting, code) = command("set_mark"; id = s.id, code = with_value(s.code, s.key, Meta.parse(code)))
removal(s::AnnotationSetting) = s.key isa Int ? nothing : command("set_mark"; id = s.id, code = with_value(s.code, s.key, nothing))
name(s::AnnotationSetting) = (:annotation, s.id, s.key)
title(s::AnnotationSetting) = s.title

"The code of a whole layer or annotation, such as `visual(Scatter; markersize = 9)`."
struct LineCode <: Setting
    id::UInt32
end
change(s::LineCode, code) = command("set_mark"; id = s.id, code)

"The setting `setting` with another title in the panel, such as `X Label`."
struct Titled <: Setting
    setting::Setting
    title::String
end
change(s::Titled, code) = change(s.setting, code)
removal(s::Titled) = removal(s.setting)
name(s::Titled) = name(s.setting)
title(s::Titled) = s.title

## Items: what a title with a checkbox stands for.

"A layer of a Grafico plot."
struct LayerItem
    id::UInt32
end
visibility(item::LayerItem, visible) = command("set_layer_visible"; layer_id = item.id, visible)
removal(item::LayerItem) = command("remove_layer"; layer_id = item.id)

"A plot of a figure that Grafico did not draw."
struct PlotItem
    id::UInt64
end
visibility(item::PlotItem, visible) = change(PlotSetting(item.id, "visible"), string(visible))

"An annotation, such as a text."
struct AnnotationItem
    id::UInt32
end
visibility(item::AnnotationItem, visible) = visibility(LayerItem(item.id), visible)
removal(item::AnnotationItem) = removal(LayerItem(item.id))
removal(::PlotItem) = nothing

## The code of the values that Makie holds.

setting_code(value) = repr(value)
setting_code(value::AbstractString) = repr(String(value))
setting_code(value::AbstractFloat) = (v = round(Float64(value); sigdigits = 5); isinteger(v) && abs(v) < 1e15 ? string(Int(v)) : string(v))
setting_code(value::Function) = string(nameof(value))
setting_code(value::Colorant) = color_code(RGBAf(value))
setting_code(value::AbstractArray) = "$(length(value)) values"
setting_code(value::Tuple) = "(" * join(map(setting_code, value), ", ") * (length(value) == 1 ? ",)" : ")")

"The code of a color: `\"#1f77b4\"`, or `RGBAf(0.12, 0.47, 0.71, 0.5)` for a transparent one."
function color_code(color::RGBAf)
    color.alpha >= 1 && return repr("#" * lowercase(hex(RGB(color))))
    return "RGBAf(" * join((round(Float64(c); digits = 3) for c in (color.r, color.g, color.b, color.alpha)), ", ") * ")"
end
