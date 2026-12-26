# The sketch tool: a 2D whiteboard that extrudes and revolves its shapes into 3D blocks.
#
#     mods/sketch.html ──writes──▶ state `document` (shapes), state `parameters`
#     script ──set_parameter!, set!, move!──▶      │
#                                                  ▼
#                          output(view): formulas evaluated, geometry built
#                                                  │
#                    mods/sketch.html draws it ◀───┴───▶ sketch(), export_sketch("part.obj")

using JSON

const SketchAPI = DataBrowser.DataBrowserAPI

"""
A sketch. `document` is JSON text `{"unit":"mm","shapes":[...]}`; `parameters` maps a name to a formula.
Every numeric field of a shape is a number or a formula, such as `"width/2 + r1.w"`.
"""
struct SketchView <: SketchAPI.AbstractView
    document::String
    parameters::Dict{String,String}
end
SketchView(; document::AbstractString="{\"unit\":\"mm\",\"shapes\":[]}", parameters=Dict{String,String}()) =
    SketchView(document, parameters)
SketchAPI.kind(::Type{SketchView}) = :sketch
SketchAPI.label(::SketchView) = "Sketch"
SketchAPI.output(workspace, view::SketchView) =
    (; json=JSON.json(evaluate_sketch(view.document, view.parameters)), document=view.document)

# ── Formulas ────────────────────────────────────────────────────────────────

const MILLIMETRES = Dict("mm" => 1.0, "cm" => 10.0, "m" => 1000.0, "in" => 25.4, "ft" => 304.8)
# The functions that a formula may call. Angles are in degrees.
const FORMULA_FUNCTIONS = Dict{Symbol,Function}(
    :+ => +, :- => -, :* => *, :/ => /, :^ => ^, :min => min, :max => max, :abs => abs,
    :sqrt => sqrt, :round => round, :floor => floor, :ceil => ceil, :hypot => hypot,
    :sin => sind, :cos => cosd, :tan => tand, :atan => atand)

struct Evaluation
    shapes::Dict{String,Any}            # by id
    parameters::Dict{String,String}
    unit::String
    values::Dict{String,Float64}        # "width" or "r1.w" => value
    visiting::Set{String}
    errors::Dict{String,String}
end

# The value of `key` in a memo, with `compute` run once. A formula that needs itself is an error.
function cached(compute, e::Evaluation, key)
    haskey(e.values, key) && return e.values[key]
    key in e.visiting && error("$key depends on itself")
    push!(e.visiting, key)
    try
        e.values[key] = compute()
    finally
        delete!(e.visiting, key)
    end
end

function formula(e::Evaluation, text::AbstractString)
    # `2cm` is two centimetres in the base unit.
    text = replace(text, r"(?<![\w.])(\d+(?:\.\d+)?)\s*(mm|cm|in|ft|m)\b" => s"(\1*__\2)")
    compute(e, Meta.parse(text))
end

compute(e, x::Real) = Float64(x)
function compute(e, name::Symbol)
    text = String(name)
    haskey(e.parameters, text) && return parameter(e, text)
    startswith(text, "__") && return MILLIMETRES[text[3:end]] / MILLIMETRES[e.unit]
    name === :pi && return Float64(pi)
    error("unknown name $text")
end
function compute(e, x::Expr)
    if x.head === :. && x.args[1] isa Symbol
        return property(e, String(x.args[1]), String(x.args[2].value))
    elseif x.head === :call && x.args[1] === :dist
        a, b = center(e, String(x.args[2])), center(e, String(x.args[3]))
        return sqrt(sum(abs2, a .- b))
    elseif x.head === :call && haskey(FORMULA_FUNCTIONS, x.args[1])
        return Float64(FORMULA_FUNCTIONS[x.args[1]](map(a -> compute(e, a), x.args[2:end])...))
    end
    error("not allowed in a formula: $x")
end
compute(e, x) = error("not allowed in a formula: $x")

parameter(e, name) = cached(() -> formula(e, e.parameters[name]), e, name)

# A field of a shape that holds a number or a formula. A failed formula gives `default` and is listed.
function field(e, shape, key, value, default=0.0)
    name = "$(shape["id"]).$key"
    try
        cached(e, name) do
            value === nothing ? default : value isa Real ? Float64(value) : formula(e, value)
        end
    catch err
        e.errors[name] = sprint(showerror, err)
        default
    end
end
input(e, s, key, default=0.0) = field(e, s, key, get(s, key, nothing), default)

# The points of the flat profile of a shape, as (u, v) in its plane, and whether it is closed.
function profile(e, s)
    x, y = input(e, s, "x"), input(e, s, "y")
    type = s["type"]
    if type == "rect"
        w, h = input(e, s, "w"), input(e, s, "h")
        return [(x, y), (x + w, y), (x + w, y + h), (x, y + h)], true
    elseif type == "ellipse"
        w, h = input(e, s, "w"), input(e, s, "h")
        return [(x + w / 2 * (1 + cosd(a)), y + h / 2 * (1 + sind(a))) for a in 0:7.5:352.5], true
    elseif type in ("line", "arrow")
        points = [(x, y)]
        for (i, p) in enumerate(s["pts"])
            push!(points, (x + field(e, s, "u$i", p[1]), y + field(e, s, "v$i", p[2])))
        end
        return points, get(s, "closed", false)
    end
    [(x, y)], false
end

function polygon_area(p)
    n = length(p)
    abs(sum(p[i][1] * p[mod1(i + 1, n)][2] - p[mod1(i + 1, n)][1] * p[i][2] for i in 1:n)) / 2
end
# The centre of mass of the area inside a polygon.
function centroid(p)
    n = length(p)
    c = [p[i][1] * p[mod1(i + 1, n)][2] - p[mod1(i + 1, n)][1] * p[i][2] for i in 1:n]
    a = sum(c) / 2
    a == 0 && return (sum(first, p) / n, sum(last, p) / n)
    Tuple(sum((p[i][k] + p[mod1(i + 1, n)][k]) * c[i] for i in 1:n) / 6a for k in 1:2)
end
path_length(p, closed) =
    sum((hypot((p[i+1] .- p[i])...) for i in 1:length(p)-1); init=0.0) + (closed ? hypot((p[end] .- p[1])...) : 0.0)

# A property that a formula can name, such as `r1.w` or `r1.area`.
function property(e::Evaluation, id, key)
    name = "$id.$key"
    haskey(e.values, name) && return e.values[name]
    s = get(e.shapes, id, nothing)
    s === nothing && error("no shape $id")
    s["type"] == "dim" && key == "value" &&
        return cached(e, name) do
            a, b = ends(e, s)
            sqrt(sum(abs2, a .- b))
        end
    key in ("x", "y", "at") && return input(e, s, key)
    key in ("w", "h") && s["type"] in ("rect", "ellipse") && return input(e, s, key)
    key == "depth" && return input(e, s, "depth")
    key == "angle" && return input(e, s, "angle", 360.0)
    cached(e, name) do
        if key in ("cx", "cy")
            # Written with the offset from x or y, so that x may be a formula that uses the size.
            property(e, id, key == "cx" ? "x" : "y") + property(e, id, key == "cx" ? "ox" : "oy")
        elseif key in ("ox", "oy", "w", "h")
            i = key in ("ox", "w") ? 1 : 2
            if s["type"] in ("rect", "ellipse")
                property(e, id, i == 1 ? "w" : "h") / 2
            else
                offsets = [(0.0, 0.0); [(field(e, s, "u$k", p[1]), field(e, s, "v$k", p[2]))
                                        for (k, p) in enumerate(get(s, "pts", []))]]
                low, high = extrema(o[i] for o in offsets)
                startswith(key, "o") ? (low + high) / 2 : high - low
            end
        elseif key in ("dx", "dy") && s["type"] in ("line", "arrow")
            k = length(s["pts"])
            field(e, s, key == "dx" ? "u$k" : "v$k", s["pts"][k][key == "dx" ? 1 : 2])
        elseif key == "right"
            property(e, id, "cx") + property(e, id, "w") / 2
        elseif key == "top"
            property(e, id, "cy") + property(e, id, "h") / 2
        elseif key == "length"
            path_length(profile(e, s)...)
        elseif key == "area"
            p, closed = profile(e, s)
            s["type"] == "ellipse" ? pi * property(e, id, "w") * property(e, id, "h") / 4 :
            closed ? polygon_area(p) : 0.0
        elseif key == "volume"
            op = get(s, "op", "")
            if op == "extrude"
                property(e, id, "area") * abs(property(e, id, "depth"))
            elseif op == "revolve"
                a, d = axis(e, s)
                p, _ = profile(e, s)
                c = world(s["plane"], centroid(p)..., property(e, id, "at"))
                r = c .- a
                radius = sqrt(sum(abs2, r .- sum(r .* d) .* d))
                property(e, id, "area") * 2pi * radius * abs(property(e, id, "angle")) / 360
            else
                0.0
            end
        else
            error("$id has no property $key")
        end
    end
end

# ── Geometry ────────────────────────────────────────────────────────────────

# The point (u, v) of a plane at the offset n along its normal. The planes are xy, xz and yz.
world(plane, u, v, n) = plane == "xy" ? [u, v, n] : plane == "xz" ? [u, n, v] : [n, u, v]

# A point of the axis of a revolved shape, and its direction with length 1.
function axis(e, s)
    which = get(s, "axis", "v")
    plane, at = s["plane"], input(e, s, "at")
    if which in ("u", "v")
        pivot = input(e, s, "pivot")
        a = which == "u" ? world(plane, 0, pivot, at) : world(plane, pivot, 0, at)
        return a, world(plane, which == "u", which == "v", 0) .* 1.0
    end
    line = get(e.shapes, which, nothing)
    line === nothing && error("no line $which to revolve around")
    p, _ = profile(e, line)
    a, b = (world(line["plane"], q..., input(e, line, "at")) for q in (p[1], p[end]))
    d = b .- a
    a, d ./ sqrt(sum(abs2, d))
end

# Turn the point p by `angle` degrees around the axis through a with direction d.
function turn(p, a, d, angle)
    r = p .- a
    cross = [d[2] * r[3] - d[3] * r[2], d[3] * r[1] - d[1] * r[3], d[1] * r[2] - d[2] * r[1]]
    a .+ r .* cosd(angle) .+ cross .* sind(angle) .+ d .* sum(d .* r) .* (1 - cosd(angle))
end

# The faces and the edges of a shape, in x, y, z.
function geometry(e, s)
    faces, lines = Vector{Any}(), Vector{Any}()
    s["type"] == "text" && return faces, [world(s["plane"], input(e, s, "x"), input(e, s, "y"), input(e, s, "at"))], lines
    p, closed = profile(e, s)
    plane, at, op = s["plane"], input(e, s, "at"), get(s, "op", "")
    base = [world(plane, q..., at) for q in p]
    n = length(base)
    edges = closed ? n : n - 1
    points = copy(base)
    if op == "extrude"
        depth = input(e, s, "depth")
        lean = world(plane, input(e, s, "du"), input(e, s, "dv"), depth)
        far = [q .+ lean for q in base]
        append!(points, far)
        closed && push!(faces, base, far)
        for i in 1:edges
            j = mod1(i + 1, n)
            push!(faces, [base[i], base[j], far[j], far[i]])
        end
    elseif op == "revolve"
        a, d = axis(e, s)
        angle = clamp(input(e, s, "angle", 360.0), -360.0, 360.0)
        steps = max(1, ceil(Int, abs(angle) / 10))
        rings = [[turn(q, a, d, angle * k / steps) for q in base] for k in 0:steps]
        foreach(r -> append!(points, r), rings)
        for k in 1:steps, i in 1:edges
            j = mod1(i + 1, n)
            push!(faces, [rings[k][i], rings[k][j], rings[k+1][j], rings[k+1][i]])
        end
        closed && abs(angle) < 360 && push!(faces, rings[1], rings[end])
    else
        closed && push!(faces, base)
        push!(lines, closed ? [base; [base[1]]] : base)
    end
    faces, points, lines
end

# The middle of the box around a shape.
function center(e, id)
    s = get(e.shapes, id, nothing)
    s === nothing && error("no shape $id")
    cached(() -> 0.0, e, "$id#center")   # keeps the memo of a shape that depends on itself from looping
    _, points, _ = geometry(e, s)
    [sum(extrema(p[i] for p in points)) / 2 for i in 1:3]
end

# The two points that a dimension joins: the middles of its shapes. For shapes of one plane, the
# points lie in their profiles, so that the depth of a block does not count.
function ends(e, dim)
    a, b = (get(e.shapes, dim[k], nothing) for k in ("from", "to"))
    (a === nothing || b === nothing) && error("$(dim["id"]) joins a shape that is gone")
    a["plane"] == b["plane"] || return center(e, a["id"]), center(e, b["id"])
    Tuple(world(s["plane"], property(e, s["id"], "cx"), property(e, s["id"], "cy"), input(e, s, "at")) for s in (a, b))
end

# A number as a text shows it: at most two decimals, and none for a whole number.
shown(x) = (r = round(x; digits=2); isinteger(r) ? Int(r) : r)

"""Evaluate every formula of a sketch and build the geometry of its shapes."""
function evaluate_sketch(document::AbstractString, parameters)
    doc = JSON.parse(document)
    unit = String(get(doc, "unit", "mm"))
    list = [Dict{String,Any}(s) for s in doc["shapes"]]
    e = Evaluation(Dict(s["id"] => s for s in list), Dict{String,String}(parameters), unit,
        Dict(), Set(), Dict())
    values = Dict{String,Float64}()
    for name in keys(e.parameters)
        try
            values[name] = parameter(e, name)
        catch err
            e.errors[name] = sprint(showerror, err)
        end
    end
    shapes = map(list) do s
        id, type = s["id"], s["type"]
        out = Dict{String,Any}("id" => id, "type" => type, "group" => get(s, "group", ""),
            "faces" => [], "lines" => [], "props" => Dict{String,Float64}())
        try
            keys_ = type == "dim" ? ["value"] : ["x", "y", "at"]
            type in ("rect", "ellipse", "line", "arrow") && append!(keys_, ["cx", "cy", "ox", "oy", "w", "h"])
            type in ("rect", "ellipse") && push!(keys_, "area")
            type in ("line", "arrow") && append!(keys_, ["length", "area", "dx", "dy"])
            get(s, "op", "") == "extrude" && append!(keys_, ["depth", "volume"])
            get(s, "op", "") == "revolve" && append!(keys_, ["angle", "volume"])
            for key in keys_
                out["props"][key] = property(e, id, key)
                values["$id.$key"] = out["props"][key]
            end
            if type == "dim"
                out["lines"] = [collect(ends(e, s))]
                out["text"] = string(shown(out["props"]["value"]), " ", unit)
                out["anchor"] = sum(out["lines"][1]) ./ 2
            else
                faces, points, lines = geometry(e, s)
                out["faces"], out["lines"] = faces, lines
                out["center"] = [sum(extrema(p[i] for p in points)) / 2 for i in 1:3]
                if type == "text"
                    out["anchor"] = points[1]
                    # `{formula}` in a text shows the value of the formula.
                    out["text"] = replace(s["text"], r"\{[^{}]+\}" => m -> try
                        string(shown(formula(e, m[2:end-1])))
                    catch
                        m
                    end)
                end
            end
        catch err
            e.errors[id] = sprint(showerror, err)
        end
        out
    end
    Dict("unit" => unit, "parameters" => Dict(e.parameters), "values" => values,
        "shapes" => shapes, "errors" => e.errors)
end

# ── From outside ────────────────────────────────────────────────────────────

sketch_view(id) = DataBrowser.views(workspace)[id]
document_of(id) = JSON.parse(DataBrowser.DataBrowserCore.Workspace.read(workspace, "view/$id/state/document").text)
save_document(id, doc) = DataBrowser.DataBrowserCore.Workspace.write!(workspace, "view/$id/state/document", JSON.json(doc))

"""
    sketch(; view="sketch") -> Dict

The evaluated sketch: `"parameters"`, `"values"` (parameters and derived values such as `"r1.volume"`),
`"shapes"` (with `"faces"` and `"lines"` in x, y, z) and `"errors"`.
"""
sketch(; view="sketch") = JSON.parse(DataBrowser.output(sketch_view(view)).json)

"""
    set_parameter!(name, formula; view="sketch")

Set a parameter to a number or a formula. `nothing` removes it.
"""
function set_parameter!(name, value; view="sketch")
    parameters = Dict{String,String}(sketch(; view)["parameters"])
    value === nothing ? delete!(parameters, String(name)) : (parameters[String(name)] = string(value))
    DataBrowser.DataBrowserCore.Workspace.write!(workspace, "view/$view/state/parameters", parameters)
    nothing
end

"""
    set!(shape; view="sketch", fields...)

Set fields of a shape, such as `set!("r1"; w="width", depth=20, op="extrude")`.
"""
function set!(shape; view="sketch", fields...)
    doc = document_of(view)
    i = findfirst(s -> s["id"] == shape, doc["shapes"])
    i === nothing && error("no shape $shape")
    s = Dict{String,Any}(doc["shapes"][i])
    for (key, value) in fields
        s[String(key)] = value
    end
    doc = Dict{String,Any}(doc)
    doc["shapes"] = Any[k == i ? s : t for (k, t) in enumerate(doc["shapes"])]
    save_document(view, doc)
    nothing
end

"""
    move!(shape, dx, dy, dz=0; view="sketch")

Move a shape in x, y, z. A coordinate that follows a formula cannot be moved.
"""
function move!(shape, dx, dy, dz=0; view="sketch")
    s = only(t for t in document_of(view)["shapes"] if t["id"] == shape)
    d = [dx, dy, dz]
    u, v, n = s["plane"] == "xy" ? d : s["plane"] == "xz" ? d[[1, 3, 2]] : d[[2, 3, 1]]
    changes = Pair{Symbol,Any}[]
    for (key, step) in (("x", u), ("y", v), ("at", n))
        step == 0 && continue
        old = get(s, key, 0)
        old isa Real || error("$shape.$key follows the formula $old")
        push!(changes, Symbol(key) => old + step)
    end
    set!(shape; view, changes...)
end

"""
    export_sketch(path; view="sketch") -> path

Write the sketch to a file: `.obj` (blocks and lines in 3D), `.svg` (top view) or `.json`
(parameters, values and geometry).
"""
function export_sketch(path; view="sketch")
    scene = sketch(; view)
    open(path, "w") do io
        if endswith(path, ".json")
            JSON.print(io, scene, 2)
        elseif endswith(path, ".obj")
            count = 0
            for s in scene["shapes"]
                println(io, "o ", s["id"])
                for (kind, group) in (("f", s["faces"]), ("l", s["lines"])), points in group
                    foreach(p -> println(io, "v ", join(p, ' ')), points)
                    println(io, kind, ' ', join(count+1:count+length(points), ' '))
                    count += length(points)
                end
            end
        elseif endswith(path, ".svg")
            paths = [p for s in scene["shapes"] for g in (s["faces"], s["lines"]) for p in g]
            all = [q for p in paths for q in p]
            x = isempty(all) ? (0, 1) : extrema(q[1] for q in all)
            y = isempty(all) ? (0, 1) : extrema(-q[2] for q in all)
            println(io, "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"$(x[1]-5) $(y[1]-5) $(x[2]-x[1]+10) $(y[2]-y[1]+10)\">")
            for p in paths
                println(io, "<polyline fill=\"none\" stroke=\"black\" stroke-width=\"0.5\" points=\"", join(("$(q[1]),$(-q[2])" for q in p), ' '), "\"/>")
            end
            println(io, "</svg>")
        else
            error("export_sketch writes .obj, .svg or .json")
        end
    end
    path
end
