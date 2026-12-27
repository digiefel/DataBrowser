# The Annotations tab: texts, lines and areas that the user adds to the figure, and moves in its window.

struct AnnotationsTab <: Tab end
title(::AnnotationsTab) = "Annotations"
icon(::AnnotationsTab) = ANNOTATIONS_ICON

"The numbers that the code of an annotation gives, in order, and the attributes that the panel offers for it."
const ANNOTATIONS = [
    "Text" => (["x", "y"], ["text", "color", "fontsize"]),
    "HLines" => (["y"], ["color", "linewidth", "linestyle"]),
    "VLines" => (["x"], ["color", "linewidth", "linestyle"]),
    "HSpan" => (["low", "high"], ["color", "alpha"]),
    "VSpan" => (["low", "high"], ["color", "alpha"]),
    "ABLines" => (["intercept", "slope"], ["color", "linewidth", "linestyle"]),
    "Rectangle" => (["x", "y", "w", "h"], ["color", "alpha"]),
]

function lines(panel, ::AnnotationsTab)
    annotations = [panel.state["marks"]; filter(layer -> layer["is_annotation"], panel.state["layers"])]
    shown = brush_lines(panel)
    foreach(annotation -> append!(shown, annotation_lines(panel, annotation)), annotations)
    axes = filter(axis -> axis isa Makie.Axis, axes_of(panel))
    isempty(axes) && return push!(shown, Note("Annotations need an axis with two dimensions."))
    axis = first(axes)
    add(kind) = command("add_mark"; axis_id = objectid(axis), code = annotation_code(kind, axis.finallimits[], panel.state["has_grafico"]))
    return push!(shown, Actions(:annotations, ["+ $kind" => add(kind) for (kind, _) in ANNOTATIONS]))
end

# The points in the rectangle that the user drew with the brush, and the annotations that it can become.
function brush_lines(panel)
    panel.editor.brush_selection[] === nothing && return Any[]
    (; axis, rect, plots) = panel.editor.brush_selection[]
    count = sum(length ∘ last, plots; init = 0)
    span(dim) = "$(number_text(minimum(rect)[dim])) to $(number_text(maximum(rect)[dim]))"
    shown = Any[Title("Selected region"), Fact("points", string(count)), Fact("x", span(1)), Fact("y", span(2))]
    axis === nothing && return push!(shown, Rule())
    ## `annotation_code` leaves the fifths at each side of a box free.
    corner, size = Point2d(minimum(rect)), Vec2d(widths(rect))
    around = Rect2d(corner - size * 2, size * 5)
    add(kind) = command("add_mark"; axis_id = objectid(axis), code = annotation_code(kind, around, panel.state["has_grafico"]))
    return push!(shown, Actions(:brush, ["+ Rectangle" => add("Rectangle"), "+ VSpan" => add("VSpan"), "+ HSpan" => add("HSpan")]), Rule())
end

# The code of a new annotation in the middle of `box`, the limits of an axis: a line of a Grafico plot, or
# a Makie call for the axis `ax`.
function annotation_code(kind, box, grafico)
    number(value) = setting_code(round(value; sigdigits = 4))
    at(share, dim) = number(minimum(box)[dim] + share * widths(box)[dim])
    size(dim) = number(widths(box)[dim] / 5)
    shade = "color = (:gray50, 0.2)"
    kind == "Text" && return grafico ? "T($(at(0.5, 1)), $(at(0.5, 2))) * visual(Makie.Text, 0, 0; text = \"Text\")" :
        "text!(ax, $(at(0.5, 1)), $(at(0.5, 2)); text = \"Text\")"
    kind == "Rectangle" && return grafico ?
        "T($(at(0.5, 1)), $(at(0.5, 2))) * visual(RectMark; w = $(size(1)), h = $(size(2)), $shade)" :
        "poly!(ax, Rect2d($(at(0.4, 1)), $(at(0.4, 2)), $(size(1)), $(size(2))); $shade)"
    ## The line from the lower left corner of the box to the upper right one.
    slope = widths(box)[2] / widths(box)[1]
    numbers = kind == "ABLines" ? "$(number(minimum(box)[2] - slope * minimum(box)[1])), $(number(slope))" :
        kind == "HLines" ? at(0.5, 2) : kind == "VLines" ? at(0.5, 1) :
        (dim = kind == "HSpan" ? 2 : 1; "$(at(0.4, dim)), $(at(0.6, dim)); $shade")
    return grafico ? "visual($kind, $numbers)" : "$(lowercase(kind))!(ax, $numbers)"
end

function annotation_lines(panel, annotation)
    id, item, text = annotation["id"], AnnotationItem(annotation["id"]), annotation["code"]
    open = panel.open_item == item
    code = Meta.parse(text; raise = false)
    kind = annotation_kind(code)
    setting = LineCode(id)
    title = ItemTitle(item, something(kind, "Shape"), "", annotation["visible"], open, setting, text, item in panel.typed, true, nothing)
    kind === nothing && return Any[title]
    names, offered = last(ANNOTATIONS[findfirst(pair -> first(pair) == kind, ANNOTATIONS)])
    numbers = [setting_code(call.args[i]) for (call, i) in _numbers(code)]
    given = [name => string_code(value) for (name, value) in keywords(drawing_call(code))]
    places = min(length(names), length(numbers))
    ## The rectangle of a Grafico plot has its size in the keywords `w` and `h`.
    kind == "Rectangle" && !isempty(given) && first(first(given)) == "w" && (places = 2)
    shown = Any[ItemTitle(item, kind, open ? "" : summary([names[1:places] .=> numbers[1:places]; given]), annotation["visible"], open, setting, text, item in panel.typed, true, nothing)]
    open || return shown
    append!(shown, [property_line(panel, AnnotationSetting(id, text, i, names[i]), CodeField(), numbers[i]) for i in 1:places])
    append!(shown, [property_line(panel, AnnotationSetting(id, text, key, key), attribute_control(key), value) for (key, value) in given])
    first_value(key) = last(FIRST_VALUES[findfirst(pair -> first(pair) == key, FIRST_VALUES)])
    adds = ["+ $key" => change(AnnotationSetting(id, text, key, key), first_value(key)) for key in setdiff(offered, first.(given))]
    isempty(adds) || push!(shown, Actions((:annotation, id), adds))
    return with_edge(shown, LAYER_COLOR)
end

# ## The code of an annotation
#
# `T(4, 2) * visual(Makie.Text, 0, 0; text = "peak")` draws a text at 4, 2. The panel changes a number or a
# keyword in this code, so the annotations of a Grafico plot and of Makie alone need nothing else.

# The call that draws: `visual(…)` in a Grafico plot, or the whole code, such as `text!(ax, 1, 2; text = "peak")`.
drawing_call(code) = Meta.isexpr(code, :call) && code.args[1] === :* ? drawing_call(code.args[end]) : code

# The name of the kind of an annotation in the list above, or `nothing` for code that the panel can't take apart.
function annotation_kind(code)
    call = drawing_call(code)
    Meta.isexpr(call, :call) || return nothing
    arguments = filter(arg -> !Meta.isexpr(arg, :parameters), call.args)
    name = arguments[1] === :visual ? (length(arguments) > 1 ? arguments[2] : nothing) : arguments[1]
    name = lowercase(replace(string(name), "Makie." => "", "!" => ""))
    name = get(Dict("rectmark" => "rectangle", "poly" => "rectangle"), name, name)
    i = findfirst(pair -> lowercase(first(pair)) == name, ANNOTATIONS)
    return i === nothing || isempty(_numbers(code)) ? nothing : first(ANNOTATIONS[i])
end

string_code(value) = value isa QuoteNode ? repr(value.value) : value isa Union{Expr, Symbol} ? string(value) : setting_code(value)

# The keywords of a call, as pairs of a name and its value.
function keywords(call)
    found = Pair{String, Any}[]
    for arg in call.args
        entries = Meta.isexpr(arg, :parameters) ? arg.args : Meta.isexpr(arg, :kw) ? [arg] : []
        append!(found, [string(entry.args[1]) => entry.args[2] for entry in entries if Meta.isexpr(entry, :kw)])
    end
    return found
end

# The code with the number at the place `key` changed to `value`, or the keyword `key`, which `nothing` removes.
function with_value(text, key, value)
    code = Meta.parse(text)
    if key isa Int
        call, i = _numbers(code)[key]
        call.args[i] = value
        return string(code)
    end
    call = drawing_call(code)
    others = [Expr(:kw, Symbol(name), old) for (name, old) in keywords(call) if name != key || value !== nothing]
    i = findfirst(entry -> entry.args[1] === Symbol(key), others)
    i === nothing ? (value === nothing || push!(others, Expr(:kw, Symbol(key), value))) : (others[i].args[2] = value)
    arguments = filter(arg -> !Meta.isexpr(arg, (:parameters, :kw)), call.args)
    call.args = isempty(others) ? arguments : [arguments[1]; Expr(:parameters, others...); arguments[2:end]]
    return string(code)
end
