# The editor: one Makie scene with an orthographic camera of our own for the drawing, and one scene
# in pixels on top for the handles, labels and the few buttons. Both read the `Sketch` and the
# `Session`, and `refresh!` draws them again after each event.
import DataBrowser
const WgpuMakie = DataBrowser.WgpuMakie
const Makie = WgpuMakie.Makie
using .Makie: Point2f, Point3f, RGBAf, Mat4f, Rect2f

const INK = RGBAf(0.11, 0.11, 0.13, 1)
const SOFT = RGBAf(0.45, 0.46, 0.5, 1)
const ACCENT = RGBAf(0.27, 0.36, 0.93, 1)
const FILL = RGBAf(0.55, 0.62, 0.95, 0.16)
const SOLID = (0.78f0, 0.81f0, 0.92f0)
const PANEL = RGBAf(0.965, 0.966, 0.975, 0.96)
const TOOLS = ("v" => "Select", "r" => "Square", "o" => "Ellipse", "l" => "Line", "a" => "Arrow", "t" => "Text")

# What a person is doing with the drawing: kept beside it, so that a new figure looks the same.
Base.@kwdef mutable struct Session
    azimuth::Float64 = -90.0
    elevation::Float64 = 90.0
    scale::Float64 = 6.0               # pixels per unit
    target::P3 = (0.0, 0.0, 0.0)
    plane::String = "xy"
    offset::Float64 = 0.0              # where the work plane is along its normal
    tool::String = "v"
    selection::Vector{String} = String[]
    drag::Any = nothing
    points::Vector{P2} = P2[]          # of a line that is drawn click by click
    entry::Any = nothing               # (label, text, apply) while the user types
    mode::Any = nothing                # (kind, id, start) while extruding or revolving
    clipboard::Vector{Shape} = Shape[]
    message::String = ""
    swallow::Bool = false              # the next typed character is the key that opened a field
end
const SESSIONS = Dict{String,Session}()
session(d::Sketch) = get!(() -> Session(), SESSIONS, d.path)

# ---------------------------------------------------------------- camera

function directions(q::Session)
    a, e = q.azimuth, q.elevation
    out = (cosd(e) * cosd(a), cosd(e) * sind(a), sind(e))
    right = (-sind(a), cosd(a), 0.0)
    up = (out[2] * right[3] - out[3] * right[2], out[3] * right[1] - out[1] * right[3], out[1] * right[2] - out[2] * right[1])
    return right, up, out
end
inner(a, b) = a[1] * b[1] + a[2] * b[2] + a[3] * b[3]
function screen(q::Session, size, p::P3)
    right, up, _ = directions(q)
    v = p .- q.target
    return Point2f(size[1] / 2 + q.scale * inner(v, right), size[2] / 2 + q.scale * inner(v, up))
end
# The point of the work plane under the pixel `m`, or `nothing` when the plane is seen edge on.
function onplane(q::Session, size, m, plane=q.plane, offset=q.offset)
    right, up, out = directions(q)
    origin = q.target .+ right .* ((m[1] - size[1] / 2) / q.scale) .+ up .* ((m[2] - size[2] / 2) / q.scale)
    u, v, n = basis(plane)
    facing = inner(out, n)
    abs(facing) < 0.02 && return nothing
    p = origin .+ out .* ((offset - inner(origin, n)) / facing)
    return (inner(p, u), inner(p, v))
end
function gridstep(q::Session)
    want = 24 / q.scale
    ten = exp10(floor(log10(want)))
    return ten * (want <= 2ten ? 2 : want <= 5ten ? 5 : 10)
end

# The point that a click at `m` means: a corner of a shape that is close, or else the grid.
function snap(d, q, size, m; skip=String[])
    c = Scope(d)
    u, v, _ = basis(q.plane)
    for s in d.shapes
        (s.kind in ("dim", "ellipse", "text") || s.id in skip) && continue
        for p in solid(c, s).points
            norm(screen(q, size, p) .- m) < 9 && return (inner(p, u), inner(p, v))
        end
    end
    at = onplane(q, size, m)
    at === nothing && return nothing
    step = gridstep(q) / 5
    step = step < 0.5 ? step : max(1.0, round(step))
    return (round(at[1] / step) * step, round(at[2] / step) * step)
end

function view!(q::Session, axis)
    q.azimuth, q.elevation = axis == "z" ? (-90.0, 90.0) : axis == "y" ? (-90.0, 0.0) : (0.0, 0.0)
    q.plane = axis == "z" ? "xy" : axis == "y" ? "xz" : "yz"
end
tilt!(q::Session) = q.elevation in (0.0, 90.0) && ((q.azimuth, q.elevation) = (-55.0, 32.0))
flat(q::Session) = (q.elevation == 90.0 && q.azimuth == -90.0) || (q.elevation == 0.0 && q.azimuth in (-90.0, 0.0))

function fit!(d, q, size)
    c = Scope(d)
    pts = [p for s in d.shapes if s.kind != "dim" for p in solid(c, s).points]
    isempty(pts) && return (q.target = (0.0, 0.0, 0.0); q.scale = 6.0)
    q.target = ntuple(i -> (minimum(getindex.(pts, i)) + maximum(getindex.(pts, i))) / 2, 3)
    right, up, _ = directions(q)
    w = maximum(p -> abs(inner(p .- q.target, right)), pts)
    h = maximum(p -> abs(inner(p .- q.target, up)), pts)
    q.scale = clamp(min(size[1] * 0.3 / max(w, 1e-3), size[2] * 0.32 / max(h, 1e-3)), 0.05, 400.0)
end

# ---------------------------------------------------------------- picking

function segment_distance(p, a, b)
    ab = b .- a
    t = clamp(sum((p .- a) .* ab) / max(sum(ab .^ 2), 1e-9), 0, 1)
    return norm(p .- (a .+ t .* ab))
end
function inpolygon(p, poly)
    inside = false
    for i in eachindex(poly)
        a, b = poly[i], poly[mod1(i + 1, end)]
        (a[2] > p[2]) != (b[2] > p[2]) && p[1] < a[1] + (p[2] - a[2]) / (b[2] - a[2]) * (b[1] - a[1]) && (inside = !inside)
    end
    return inside
end

# The shape under the pixel `m`: an edge or a label first, then the face nearest to the eye.
function pick(d, q, size, m)
    c = Scope(d)
    _, _, out = directions(q)
    face, nearest = nothing, -Inf
    for s in Iterators.reverse(d.shapes)
        if s.kind == "dim"
            a, b = screen(q, size, center(c, need(d, s.a))), screen(q, size, center(c, need(d, s.b)))
            segment_distance(m, a, b) < 8 && return s.id
            continue
        end
        body = solid(c, s)
        at = [screen(q, size, p) for p in body.points]
        if s.kind == "text"
            0 <= m[1] - at[1][1] <= 9 * max(3, length(s.text)) && abs(m[2] - at[1][2]) < 12 && return s.id
        end
        any(e -> segment_distance(m, at[e[1]], at[e[2]]) < 7, body.edges) && return s.id
        for f in body.faces
            inpolygon(m, at[f]) || continue
            depth = sum(i -> inner(body.points[i], out), f) / length(f)
            depth > nearest + 1e-6 && ((face, nearest) = (s.id, depth))
        end
    end
    return face
end
# A click on a shape of a group selects the group.
function members(d, id)
    s = shape(d, id)
    return s === nothing || isempty(s.group) ? [id] : [x.id for x in d.shapes if x.group == s.group]
end

# The points of one selected shape that can be dragged: (kind, position in space).
function handles(d, q)
    length(q.selection) == 1 || return []
    s = shape(d, q.selection[1])
    (s === nothing || s.kind in ("dim", "text")) && return []
    c = Scope(d)
    pts, offset = profile(c, s), field(c, s, "offset")
    out = if s.kind == "rect"
        [("corner$i", lift(s.plane, pts[i], offset)) for i in 1:4]
    elseif s.kind == "ellipse"
        [("rx", lift(s.plane, pts[1], offset)), ("ry", lift(s.plane, pts[13], offset))]
    else
        [("point$i", lift(s.plane, p, offset)) for (i, p) in enumerate(pts)]
    end
    if s.op == "extrude"
        way = s.axis == "n" ? basis(s.plane)[3] : axisvector(s.axis)
        top = lift(s.plane, mid(pts), offset) .+ way .* field(c, s, "height")
        push!(out, ("height", top))
    end
    return out
end

# ---------------------------------------------------------------- actions

say!(q, text) = (q.message = text)

# Change the drawing while the mouse drags: saved and remembered at the release.
function attempt!(change, d, q)
    before = totext(d)
    try
        change()
        check(d)
    catch error
        fromtext!(d, before)
        say!(q, sprint(showerror, error))
    end
end

function run!(change, d, q)
    try
        edit!(change, d)
    catch error
        say!(q, sprint(showerror, error))
    end
    filter!(id -> shape(d, id) !== nothing, q.selection)
end

stem(s::Shape) = s.kind == "path" ? (s.closed ? "poly" : s.arrow ? "arrow" : "line") : s.kind

function add!(d, q, s::Shape)
    s.id = freshid(d, stem(s))
    s.plane = q.plane
    s.f["offset"] = tidy(q.offset)
    run!(() -> push!(d.shapes, s), d, q)
    q.selection = [s.id]
    q.tool = "v"
end
pathshape(points; arrow=false, closed=false) = Shape(; id="", kind="path", arrow, closed,
    f=Dict{String,String}(k => tidy(v) for (i, p) in enumerate(points) for (k, v) in (("x$i", p[1]), ("y$i", p[2]))))

function finish_line!(d, q; closed=false)
    pts = q.points
    q.points = P2[]
    length(pts) >= 2 && add!(d, q, pathshape(pts; closed=closed && length(pts) > 2, arrow=q.tool == "a"))
end

function delete_selection!(d, q)
    isempty(q.selection) || run!(() -> remove!(d, q.selection), d, q)
    q.selection = String[]
end

function copy!(d, q)
    # A distance comes along when both of its shapes do.
    q.clipboard = [copy(s) for s in d.shapes if s.id in q.selection || s.kind == "dim" && s.a in q.selection && s.b in q.selection]
    say!(q, "Copied $(length(q.clipboard))")
end
# Paste on the work plane, keeping the formulas, with new names that refer to each other.
function paste!(d, q)
    isempty(q.clipboard) && return
    made = String[]
    run!(d, q) do
        names, groups = Dict{String,String}(), Dict{String,String}()
        by = gridstep(q)
        for old in q.clipboard
            s = copy(old)
            names[old.id] = s.id = freshid(d, stem(s))
            isempty(s.group) || (s.group = get!(() -> freegroup(d), groups, s.group))
            if s.kind == "dim"
                s.a, s.b = get(names, s.a, s.a), get(names, s.b, s.b)
            else
                s.plane = q.plane
                foreach(k -> nudge!(s, k, by), coordinate_keys(s)[1])
                foreach(k -> nudge!(s, k, -by), coordinate_keys(s)[2])
            end
            s.axis = get(names, s.axis, s.axis)
            push!(d.shapes, s)
            push!(made, s.id)
        end
    end
    q.selection = made
    q.clipboard = [copy(shape(d, id)) for id in made if shape(d, id) !== nothing]
end
function freegroup(d)
    n = 1
    while any(s -> s.group == "group$n", d.shapes)
        n += 1
    end
    return "group$n"
end
function group!(d, q, on)
    run!(d, q) do
        name = on ? freegroup(d) : ""
        foreach(id -> (s = shape(d, id); s === nothing || (s.group = name)), q.selection)
    end
end
function measure!(d, q)
    length(q.selection) == 2 || return say!(q, "Select two shapes to measure")
    a, b = q.selection
    id = freshid(d, "d")
    run!(() -> push!(d.shapes, Shape(; id, kind="dim", a, b)), d, q)
    q.selection = [id]
end

function ask!(q, label, text, apply)
    q.entry = (; label, text=Ref(text), apply)
    return
end

function start_extrude!(d, q)
    ids = filter(id -> !(shape(d, id).kind in ("dim", "text")), q.selection)
    isempty(ids) && return say!(q, "Select a shape to extrude")
    remember = totext(d)
    foreach(ids) do id
        s = shape(d, id)
        s.op == "extrude" || (s.op = "extrude"; s.axis = "n"; s.f["height"] = "0")
    end
    tilt!(q)
    q.mode = (; kind="extrude", ids, before=remember, start=Ref{Any}(nothing), typed=Ref(""))
end
function start_revolve!(d, q)
    shapes = [shape(d, id) for id in q.selection]
    # With a shape and a line selected, the line is the axis.
    line = findfirst(s -> s.kind == "path" && !s.closed && s.op == "", shapes)
    targets = [s for (i, s) in enumerate(shapes) if !(s.kind in ("dim", "text")) && !(length(shapes) > 1 && i == line)]
    isempty(targets) && return say!(q, "Select a shape to revolve")
    before = totext(d)
    axis = length(shapes) > 1 && line !== nothing ? shapes[line].id : "v"
    for s in targets
        s.op = "revolve"
        s.axis = axis
        s.f["angle"] = "360"
    end
    tilt!(q)
    q.mode = (; kind="revolve", ids=[s.id for s in targets], before, start=Ref{Any}(nothing), typed=Ref(""))
end
function end_mode!(d, q; keep=true)
    mode = q.mode
    q.mode = nothing
    mode === nothing && return
    after = totext(d)
    fromtext!(d, mode.before)
    keep && run!(() -> fromtext!(d, after), d, q)
end

function export!(d, q)
    name = splitext(basename(d.path))[1]
    folder = joinpath(dirname(dirname(d.path)), "exports")
    foreach(ext -> export_sketch(d, joinpath(folder, name * ext)), (".obj", ".toml"))
    say!(q, "Exported exports/$name.obj and .toml")
end

function new_parameter!(d, q)
    ask!(q, "Parameter (name = formula)", "", text -> begin
        parts = split(text, '='; limit=2)
        length(parts) == 2 || return say!(q, "Write name = formula")
        try
            set_value!(d, strip(parts[1]), strip(parts[2]))
        catch error
            say!(q, sprint(showerror, error))
        end
    end)
end

# ---------------------------------------------------------------- input

pressed(events, keys...) = any(k -> k in events.keyboardstate, keys)
shift(events) = pressed(events, Makie.Keyboard.left_shift, Makie.Keyboard.right_shift)
control(events) = pressed(events, Makie.Keyboard.left_control, Makie.Keyboard.right_control, Makie.Keyboard.left_super)

function key!(d, q, events, size, key)
    K = Makie.Keyboard
    say!(q, "")
    if q.entry !== nothing
        entry = q.entry
        if key == K.enter
            q.entry = nothing
            entry.apply(entry.text[])
        elseif key == K.escape
            q.entry = nothing
        elseif key == K.backspace && !isempty(entry.text[])
            entry.text[] = entry.text[][1:prevind(entry.text[], end)]
        end
        return
    end
    name = 32 <= Int(key) < 127 ? lowercase(string(Char(Int(key)))) : ""
    if q.mode !== nothing
        mode = q.mode
        if key == K.enter
            end_mode!(d, q)
        elseif key == K.escape
            end_mode!(d, q; keep=false)
        elseif name in ("x", "y", "z")
            for id in mode.ids
                s = shape(d, id)
                s.axis = mode.kind == "extrude" ? name :
                    # Revolve around the axis of the plane that runs along this direction.
                    (name == s.plane[1:1] ? "u" : name == s.plane[2:2] ? "v" : s.axis)
            end
        elseif key == K.backspace && !isempty(mode.typed[])
            mode.typed[] = mode.typed[][1:end-1]
        end
        return
    end
    if control(events)
        name == "c" && copy!(d, q)
        name == "x" && (copy!(d, q); delete_selection!(d, q))
        name == "v" && paste!(d, q)
        name == "a" && (q.selection = [s.id for s in d.shapes])
        name == "g" && group!(d, q, !shift(events))
        if name == "z" && !shift(events)
            step!(d, d.undo, d.redo); save!(d)
        elseif name == "y" || name == "z"
            step!(d, d.redo, d.undo); save!(d)
        end
        filter!(id -> shape(d, id) !== nothing, q.selection)
        return
    end
    if key == K.escape
        isempty(q.points) || return finish_line!(d, q)
        q.tool, q.selection = "v", String[]
    elseif key == K.enter
        finish_line!(d, q)
    elseif key in (K.delete, K.backspace)
        delete_selection!(d, q)
    elseif any(t -> first(t) == name, TOOLS)
        q.points = P2[]
        q.tool = name
    elseif name in ("x", "y", "z")
        view!(q, name)
        # A selected block puts the work plane on its far side, to draw on top of it.
        q.offset = 0.0
        if !isempty(q.selection)
            c = Scope(d)
            pts = [p for id in q.selection if shape(d, id).kind != "dim" for p in solid(c, shape(d, id)).points]
            isempty(pts) || (q.offset = maximum(p -> inner(p, basis(q.plane)[3]), pts))
        end
    elseif name == "e"
        start_extrude!(d, q)
    elseif name == "s"
        start_revolve!(d, q)
    elseif name == "m"
        measure!(d, q)
    elseif name == "p"
        new_parameter!(d, q)
    elseif name == "f"
        fit!(d, q, size)
    elseif key in (K.left, K.right, K.up, K.down) && !isempty(q.selection)
        right, up, _ = directions(q)
        way = key == K.left ? right .* -1 : key == K.right ? right : key == K.up ? up : up .* -1
        by = gridstep(q) / (shift(events) ? 1 : 5)
        run!(() -> shift!(d, q.selection, way .* by) || say!(q, "Locked or formula coordinates stayed"), d, q)
    end
end

function typed!(q, char)
    if q.entry !== nothing
        q.entry.text[] *= char
    elseif q.mode !== nothing && (isdigit(char) || char in ".-+*/() " || (isletter(char) && !(lowercase(char) in "xyz")))
        q.mode.typed[] *= char
        return true
    end
    return false
end

# While extruding or revolving, the mouse or the typed formula gives the value.
function follow_mode!(d, q, size, m)
    mode = q.mode
    mode.start[] === nothing && (mode.start[] = m)
    key = mode.kind == "extrude" ? "height" : "angle"
    for id in mode.ids
        s = shape(d, id)
        value = if !isempty(mode.typed[])
            mode.typed[]
        elseif mode.kind == "extrude"
            way = s.axis == "n" ? basis(s.plane)[3] : axisvector(s.axis)
            right, up, _ = directions(q)
            along = (q.scale * inner(way, right), q.scale * inner(way, up))
            length2 = sum(along .^ 2)
            amount = length2 > 1e-6 ? sum((m .- mode.start[]) .* along) / length2 : (m[2] - mode.start[][2]) / q.scale
            step = gridstep(q) / 5
            step = step < 0.5 ? step : max(1.0, round(step))
            tidy(round(amount / step) * step)
        else
            tidy(clamp(round((360 + (m[1] - mode.start[][1])) / 15) * 15, 15, 360))
        end
        try
            evaluate(d, value)
            s.f[key] = value
        catch
        end
    end
end

# ---------------------------------------------------------------- mouse

function press!(d, q, events, size, m)
    say!(q, "")
    if q.entry !== nothing
        entry = q.entry
        q.entry = nothing
        isempty(entry.text[]) || entry.apply(entry.text[])
    end
    q.mode === nothing || return end_mode!(d, q)
    if q.tool == "v"
        for (kind, p) in handles(d, q)
            norm(screen(q, size, p) .- m) < 9 && return (q.drag = (; type="handle", kind, id=q.selection[1], before=totext(d), from=m, value=Ref(0.0)); nothing)
        end
        id = pick(d, q, size, m)
        if id === nothing
            shift(events) || (q.selection = String[])
            q.drag = (; type="box", from=m, to=Ref(m))
            return
        end
        found = members(d, id)
        if shift(events)
            id in q.selection ? setdiff!(q.selection, found) : union!(q.selection, found)
        elseif !(id in q.selection)
            q.selection = found
        end
        q.drag = (; type="move", from=m, before=totext(d))
    elseif q.tool == "t"
        at = snap(d, q, size, m)
        at === nothing && return say!(q, "Turn the view: the plane is edge on")
        ask!(q, "Text ({formula} shows its value)", "", text -> isempty(text) ||
            add!(d, q, Shape(; id="", kind="text", text, f=Dict("x" => tidy(at[1]), "y" => tidy(at[2])))))
    else
        at = snap(d, q, size, m)
        at === nothing && return say!(q, "Turn the view: the plane is edge on")
        q.drag = (; type="draw", from=m, a=at, b=Ref(at))
    end
end

function constrained(q, a, b)
    du, dv = b .- a
    if q.tool in ("r", "o")
        side = max(abs(du), abs(dv))
        return (a[1] + copysign(side, du), a[2] + copysign(side, dv))
    end
    angle, long = round(atand(dv, du) / 45) * 45, hypot(du, dv)
    return (a[1] + long * cosd(angle), a[2] + long * sind(angle))
end

function drag!(d::Sketch, q::Session, events, size, m, last)
    q.mode === nothing || return follow_mode!(d, q, size, m)
    drag = q.drag
    drag === nothing && return
    if drag.type == "orbit"
        q.azimuth -= (m[1] - last[1]) * 0.4
        q.elevation = clamp(q.elevation - (m[2] - last[2]) * 0.4, -89.0, 89.9)
    elseif drag.type == "pan"
        right, up, _ = directions(q)
        q.target = q.target .- right .* ((m[1] - last[1]) / q.scale) .- up .* ((m[2] - last[2]) / q.scale)
    elseif drag.type == "box"
        drag.to[] = m
    elseif drag.type == "draw"
        at = snap(d, q, size, m)
        at === nothing || (drag.b[] = shift(events) ? constrained(q, drag.a, at) : at)
    elseif drag.type == "move"
        norm(m .- drag.from) < 4 && return
        a, b = onplane(q, size, drag.from), onplane(q, size, m)
        (a === nothing || b === nothing) && return say!(q, "Turn the view: the plane is edge on")
        step = gridstep(q) / 5
        step = step < 0.5 ? step : max(1.0, round(step))
        delta = round.((b .- a) ./ step) .* step
        u, v, _ = basis(q.plane)
        fromtext!(d, drag.before)
        attempt!(d, q) do
            shift!(d, q.selection, u .* delta[1] .+ v .* delta[2]) || say!(q, "Locked or formula coordinates stay")
        end
    elseif drag.type == "handle"
        fromtext!(d, drag.before)
        attempt!(() -> drag_handle!(d, q, size, drag, m), d, q)
    end
end

function drag_handle!(d, q, size, drag, m)
    s = shape(d, drag.id)
    c = Scope(d)
    offset = field(c, s, "offset")
    write!(key, value) = key in s.locked || tryparse(Float64, get(s.f, key, "0")) === nothing ?
        say!(q, "'$key' is $(key in s.locked ? "locked" : "a formula")") : (s.f[key] = tidy(value))
    if drag.kind == "height"
        way = s.axis == "n" ? basis(s.plane)[3] : axisvector(s.axis)
        right, up, _ = directions(q)
        along = (q.scale * inner(way, right), q.scale * inner(way, up))
        sum(along .^ 2) < 1 && return say!(q, "Turn the view to drag the height")
        step = gridstep(q) / 5
        step = step < 0.5 ? step : max(1.0, round(step))
        by = sum((m .- drag.from) .* along) / sum(along .^ 2)
        return write!("height", field(c, s, "height") + round(by / step) * step)
    end
    saved_plane, saved_offset = q.plane, q.offset
    q.plane, q.offset = s.plane, offset
    at = snap(d, q, size, m; skip=[s.id])
    q.plane, q.offset = saved_plane, saved_offset
    at === nothing && return say!(q, "Turn the view: the shape is edge on")
    if startswith(drag.kind, "corner")
        i = parse(Int, drag.kind[end])
        x, y, w, h = (field(c, s, k) for k in ("x", "y", "w", "h"))
        fixed = ((x + w, y + h), (x, y + h), (x, y), (x + w, y))[i]
        for (pos, len, a, b) in (("x", "w", fixed[1], at[1]), ("y", "h", fixed[2], at[2]))
            if len in s.locked || tryparse(Float64, s.f[len]) === nothing
                say!(q, "'$len' is fixed")
            else
                write!(pos, min(a, b))
                write!(len, abs(b - a))
            end
        end
    elseif drag.kind in ("rx", "ry")
        write!(drag.kind, abs(drag.kind == "rx" ? at[1] - field(c, s, "cx") : at[2] - field(c, s, "cy")))
    else
        i = drag.kind[6:end]
        write!("x$i", at[1])
        write!("y$i", at[2])
    end
end

function release!(d, q, size, m)
    drag = q.drag
    q.drag = nothing
    drag === nothing && return
    if drag.type == "box"
        lo, hi = min.(drag.from, m), max.(drag.from, m)
        norm(hi .- lo) < 4 && return
        c = Scope(d)
        for s in d.shapes
            s.kind == "dim" && continue
            all(p -> all(lo .<= screen(q, size, p) .<= hi), solid(c, s).points) && union!(q.selection, members(d, s.id))
        end
    elseif drag.type in ("move", "handle")
        after = totext(d)
        fromtext!(d, drag.before)
        run!(() -> fromtext!(d, after), d, q)
    elseif drag.type == "draw"
        a, b = drag.a, drag.b[]
        clicked = norm(m .- drag.from) < 5
        if q.tool in ("l", "a")
            if clicked      # click by click: a line with corners, closed at its first point
                if length(q.points) > 2 && norm(screen(q, size, lift(q.plane, q.points[1], q.offset)) .- m) < 10
                    finish_line!(d, q; closed=true)
                elseif !isempty(q.points) && q.points[end] == a
                    finish_line!(d, q)
                else
                    push!(q.points, a)
                    q.tool == "a" && length(q.points) == 2 && finish_line!(d, q)
                end
            else
                add!(d, q, pathshape([a, b]; arrow=q.tool == "a"))
            end
            return
        end
        # A click without a drag makes a shape of a standard size.
        clicked && (b = a .+ (4gridstep(q), 4gridstep(q)))
        (a[1] == b[1] || a[2] == b[2]) && return
        lo, hi = min.(a, b), max.(a, b)
        f = q.tool == "r" ? Dict("x" => tidy(lo[1]), "y" => tidy(lo[2]), "w" => tidy(hi[1] - lo[1]), "h" => tidy(hi[2] - lo[2])) :
            Dict("cx" => tidy((lo[1] + hi[1]) / 2), "cy" => tidy((lo[2] + hi[2]) / 2), "rx" => tidy((hi[1] - lo[1]) / 2), "ry" => tidy((hi[2] - lo[2]) / 2))
        add!(d, q, Shape(; id="", kind=q.tool == "r" ? "rect" : "ellipse", f))
    end
end

# ---------------------------------------------------------------- drawing

# The buttons and texts of one frame, in pixels, with what a click on each does.
struct Overlay
    quads::Vector{Point2f}
    quadcolors::Vector{RGBAf}
    lines::Vector{Point2f}
    linecolors::Vector{RGBAf}
    dots::Vector{Point2f}
    dotcolors::Vector{RGBAf}
    texts::Vector{String}
    places::Vector{Point2f}
    textcolors::Vector{RGBAf}
    buttons::Vector{Tuple{Rect2f,Any}}
end
Overlay() = Overlay([], [], [], [], [], [], [], [], [], [])
textwidth_px(t) = 7.4f0 * length(t)
function box!(o, x, y, w, h, color)
    a, b, c, e = Point2f(x, y), Point2f(x + w, y), Point2f(x + w, y + h), Point2f(x, y + h)
    append!(o.quads, (a, b, c, a, c, e))
    append!(o.quadcolors, fill(color, 6))
end
function label!(o, x, y, text, color=INK)
    push!(o.texts, text)
    push!(o.places, Point2f(x, y))
    push!(o.textcolors, color)
end
segment!(o, a, b, color) = (append!(o.lines, (Point2f(a), Point2f(b))); append!(o.linecolors, (color, color)))
function button!(o, x, y, text, action; active=false, w=textwidth_px(text) + 18, color=INK)
    box!(o, x, y, w, 24, active ? ACCENT : PANEL)
    label!(o, x + 9, y + 12, text, active ? RGBAf(1, 1, 1, 1) : color)
    push!(o.buttons, (Rect2f(x, y, w, 24), action))
    return x + w + 4
end

shown(d, c, formula) = (value = tidy(calc(c, Meta.parse(formula))); value == formula ? formula : "$formula = $value")
filled(d, text) = replace(text, r"\{[^}]*\}" => m -> try tidy(evaluate(d, m[2:end-1])) catch; m end)

function fields(s::Shape)
    own = s.kind == "rect" ? ["x", "y", "w", "h"] : s.kind == "ellipse" ? ["cx", "cy", "rx", "ry"] :
        s.kind == "text" ? ["x", "y"] : [k for i in 1:npoints(s) for k in ("x$i", "y$i")]
    s.op == "extrude" && push!(own, "height")
    s.op == "revolve" && push!(own, "angle")
    push!(own, "offset")
    return own
end

function interface(d, q, size)
    o = Overlay()
    c = Scope(d)
    W, H = size
    # Labels and distances of the drawing.
    for s in d.shapes
        chosen = s.id in q.selection
        if s.kind == "text"
            p = screen(q, size, solid(c, s).points[1])
            label!(o, p[1], p[2], filled(d, s.text), chosen ? ACCENT : INK)
        elseif s.kind == "dim"
            a, b = screen(q, size, center(c, shape(d, s.a))), screen(q, size, center(c, shape(d, s.b)))
            color = chosen ? ACCENT : SOFT
            segment!(o, a, b, color)
            way = norm(b .- a) < 1 ? Point2f(0, 4) : (n = (b .- a) ./ norm(b .- a); Point2f(-n[2], n[1]) * 5)
            segment!(o, a - way, a + way, color)
            segment!(o, b - way, b + way, color)
            text = "$(s.id) = $(tidy(distance(c, s)))" * (haskey(s.f, "value") ? " (locked)" : "")
            label!(o, (a[1] + b[1]) / 2 + 6, (a[2] + b[2]) / 2 + 9, text, color)
        end
    end
    # The line that is being drawn, the shape under a drag and the box of a selection.
    at(p) = screen(q, size, lift(q.plane, p, q.offset))
    if !isempty(q.points)
        foreach(i -> segment!(o, at(q.points[i]), at(q.points[i+1]), ACCENT), 1:length(q.points)-1)
        append!(o.dots, at.(q.points)); append!(o.dotcolors, fill(ACCENT, length(q.points)))
    end
    if q.drag !== nothing && q.drag.type == "draw"
        a, b = q.drag.a, q.drag.b[]
        outline = q.tool == "r" ? [a, (b[1], a[2]), b, (a[1], b[2]), a] :
            q.tool == "o" ? [((a[1] + b[1]) / 2 + abs(b[1] - a[1]) / 2 * cosd(t), (a[2] + b[2]) / 2 + abs(b[2] - a[2]) / 2 * sind(t)) for t in 0:10:360] : [a, b]
        foreach(i -> segment!(o, at(outline[i]), at(outline[i+1]), ACCENT), 1:length(outline)-1)
        text = q.tool in ("r", "o") ? "$(tidy(abs(b[1] - a[1]))) × $(tidy(abs(b[2] - a[2])))" : "$(tidy(hypot((b .- a)...)))"
        label!(o, at(b)[1] + 12, at(b)[2] - 12, text, ACCENT)
    elseif q.drag !== nothing && q.drag.type == "box"
        a, b = q.drag.from, q.drag.to[]
        corners = Point2f[a, (b[1], a[2]), b, (a[1], b[2])]
        foreach(i -> segment!(o, corners[i], corners[mod1(i + 1, 4)], ACCENT), 1:4)
    end
    if q.tool == "v" && q.mode === nothing
        for (_, p) in handles(d, q)
            push!(o.dots, screen(q, size, p)); push!(o.dotcolors, ACCENT)
        end
    end
    # Tools.
    x = W / 2 - sum(t -> textwidth_px("$(uppercase(first(t)))  $(last(t))") + 22, TOOLS) / 2
    for (key, name) in TOOLS
        x = button!(o, x, H - 32, "$(uppercase(key))  $name", () -> (q.tool = key; q.points = P2[]); active=q.tool == key)
    end
    # The orientation gizmo: the three axes as the camera sees them.
    right, up, _ = directions(q)
    g = Point2f(W - 52, H - 52)
    for (axis, color) in (("x", RGBAf(0.86, 0.25, 0.3, 1)), ("y", RGBAf(0.2, 0.62, 0.3, 1)), ("z", RGBAf(0.2, 0.45, 0.9, 1)))
        v = axisvector(axis)
        tip = g + Point2f(inner(v, right), inner(v, up)) * 30
        segment!(o, g, tip, color)
        box!(o, tip[1] - 9, tip[2] - 9, 18, 18, color)
        label!(o, tip[1] - 4, tip[2], uppercase(axis), RGBAf(1, 1, 1, 1))
        push!(o.buttons, (Rect2f(tip[1] - 10, tip[2] - 10, 20, 20), () -> (view!(q, axis); q.offset = 0.0)))
    end
    button!(o, W - 74, H - 124, flat(q) ? "3D" : "2D", () -> flat(q) ? tilt!(q) : (view!(q, "z"); q.offset = 0.0); w=44)
    flat(q) && q.plane == "xy" && q.offset == 0 || label!(o, W - 120, H - 140,
        "plane $(uppercase(q.plane))" * (q.offset == 0 ? "" : " at $(tidy(q.offset))"), SOFT)
    # Parameters, at the left, once there are any.
    y = H - 70
    if !isempty(d.params)
        label!(o, 12, y + 12, "Parameters ($(d.unit))", SOFT)
        for (name, formula) in d.params
            y -= 26
            button!(o, 8, y, "$name = $(shown(d, c, formula))", () -> ask!(q, name, formula, text -> run!(d, q) do
                i = paramindex(d, name)
                isempty(text) ? deleteat!(d.params, i) : (d.params[i] = name => text)
            end))
        end
        y -= 26
        button!(o, 8, y, "+ parameter", () -> new_parameter!(d, q); color=SOFT)
    end
    # The formulas of one selected shape, each with its lock.
    if length(q.selection) == 1 && (s = shape(d, q.selection[1])) !== nothing
        x, y = W - 250, H - 172
        title = s.kind == "dim" ? "$(s.id): $(s.a) to $(s.b)" : s.id * (s.op == "" ? "" : " · $(s.op) along $(s.axis == "n" ? "normal" : s.axis)") * " ($(d.unit))"
        label!(o, x + 4, y + 12, title, SOFT)
        rows = s.kind == "dim" ? ["value"] : fields(s)
        for key in rows
            y -= 26
            y < 60 && break
            formula = get(s.f, key, s.kind == "dim" ? tidy(distance(c, s)) : "0")
            locked = key in s.locked || s.kind == "dim" && haskey(s.f, key)
            button!(o, x, y, "$key = $(shown(d, c, formula))", () -> ask!(q, "$(s.id).$key", formula, text -> run!(d, q) do
                isempty(text) ? (s.kind == "dim" && delete!(shape(d, s.id).f, key)) : (shape(d, s.id).f[key] = text)
            end); w=182)
            button!(o, x + 186, y, locked ? "locked" : "lock", () -> run!(d, q) do
                t = shape(d, s.id)
                if s.kind == "dim"
                    haskey(t.f, "value") ? delete!(t.f, "value") : (t.f["value"] = formula)
                else
                    key in t.locked ? filter!(!=(key), t.locked) : push!(t.locked, key)
                end
            end; active=locked, w=52)
        end
        if s.kind == "text"
            button!(o, x, y - 26, "edit text", () -> ask!(q, "Text", s.text, text -> run!(() -> (shape(d, s.id).text = text), d, q)))
        end
    end
    # Actions of the selection.
    if q.mode !== nothing
        value = isempty(q.mode.typed[]) ? "" : ": $(q.mode.typed[])"
        label!(o, W / 2 - 220, 48, q.mode.kind == "extrude" ? "Extrude$value — move or type, X Y Z direction, click or Enter" :
            "Revolve$value — move or type the angle, X Y Z axis, click or Enter", ACCENT)
    elseif !isempty(q.selection)
        actions = Any[]
        kinds = [shape(d, id).kind for id in q.selection if shape(d, id) !== nothing]
        all(!in(("dim", "text")), kinds) && push!(actions, "E  Extrude" => () -> start_extrude!(d, q), "S  Revolve" => () -> start_revolve!(d, q))
        length(q.selection) == 2 && !("dim" in kinds) && push!(actions, "M  Measure" => () -> measure!(d, q))
        length(q.selection) > 1 && push!(actions, "Group" => () -> group!(d, q, true))
        any(id -> (s = shape(d, id); s !== nothing && s.group != ""), q.selection) && push!(actions, "Ungroup" => () -> group!(d, q, false))
        any(id -> (s = shape(d, id); s !== nothing && s.op != ""), q.selection) && push!(actions, "Flatten" => () -> run!(() -> foreach(id -> (shape(d, id).op = ""), q.selection), d, q))
        push!(actions, "Delete" => () -> delete_selection!(d, q))
        x = W / 2 - sum(a -> textwidth_px(first(a)) + 22, actions) / 2
        for (name, action) in actions
            x = button!(o, x, 12, name, action)
        end
    end
    # Groups, at the bottom left, and export at the bottom right.
    y = 12
    for name in unique(s.group for s in d.shapes if s.group != "")
        ids = [s.id for s in d.shapes if s.group == name]
        button!(o, 8, y, "$name ($(length(ids)))", () -> (q.selection = ids; q.tool = "v"); active=issetequal(ids, q.selection))
        y += 26
    end
    isempty(d.shapes) || button!(o, W - 74, 12, "Export", () -> export!(d, q); color=SOFT)
    isempty(d.shapes) && q.entry === nothing && label!(o, W / 2 - 250, H / 2 + 30,
        "Draw with R O L A T · E extrudes · X Y Z look along an axis · right drag turns", SOFT)
    isempty(q.message) || label!(o, W / 2 - textwidth_px(q.message) / 2, H - 48, q.message, RGBAf(0.75, 0.2, 0.2, 1))
    if q.entry !== nothing
        text = "$(q.entry.label):  $(q.entry.text[])▏"
        w = max(340f0, textwidth_px(text) + 24)
        box!(o, W / 2 - w / 2, 46, w, 30, RGBAf(1, 1, 1, 1))
        for (a, b) in (((0, 0), (1, 0)), ((1, 0), (1, 1)), ((1, 1), (0, 1)), ((0, 1), (0, 0)))
            segment!(o, (W / 2 - w / 2 + a[1] * w, 46 + a[2] * 30), (W / 2 - w / 2 + b[1] * w, 46 + b[2] * 30), ACCENT)
        end
        label!(o, W / 2 - w / 2 + 10, 61, text)
    end
    return o
end

# The faces, edges and grid of the drawing in space.
function geometry(d, q, size)
    c = Scope(d)
    _, _, out = directions(q)
    vertices, triangle, colors = Point3f[], Makie.GLTriangleFace[], RGBAf[]
    edges, edgecolors = Point3f[], RGBAf[]
    chosenlines = Point3f[]
    for (number, s) in enumerate(d.shapes)
        s.kind in ("dim", "text") && continue
        body = solid(c, s)
        chosen = s.id in q.selection
        # Flat shapes in one plane lie a hair apart, so that the later one is on top.
        lifted = out .* (number * 0.02 / q.scale)
        points = [Point3f(p .+ lifted) for p in body.points]
        for face in body.faces
            color = if s.op == ""
                chosen ? RGBAf(0.27, 0.36, 0.93, 0.22) : FILL
            else
                a, b, e = body.points[face[1]], body.points[face[2]], body.points[face[end]]
                u, v = b .- a, e .- a
                n = (u[2] * v[3] - u[3] * v[2], u[3] * v[1] - u[1] * v[3], u[1] * v[2] - u[2] * v[1])
                len = sqrt(inner(n, n))
                light = len > 1e-12 ? abs(inner(n ./ len, (0.35, -0.5, 0.79))) : 0.7
                k = Float32(0.62 + 0.38light)
                chosen ? RGBAf(0.62k, 0.68k, 1.0k, 1) : RGBAf(SOLID[1] * k, SOLID[2] * k, SOLID[3] * k, 1)
            end
            for t in triangles(body.points, face)
                n = length(vertices)
                append!(vertices, points[collect(t)])
                append!(colors, fill(color, 3))
                push!(triangle, Makie.GLTriangleFace(n + 1, n + 2, n + 3))
            end
        end
        near = [Point3f(p .+ lifted .+ out .* (0.6 / q.scale)) for p in body.points]
        for (a, b) in body.edges
            append!(edges, (near[a], near[b]))
            append!(edgecolors, fill(chosen ? ACCENT : INK, 2))
            chosen && append!(chosenlines, (near[a], near[b]))
        end
        if s.arrow && length(body.points) > 1
            a, b = body.points[end-1], body.points[end]
            back = (a .- b) ./ max(norm(a .- b), 1e-9)
            side = (out[2] * back[3] - out[3] * back[2], out[3] * back[1] - out[1] * back[3], out[1] * back[2] - out[2] * back[1])
            for turn in (1, -1)
                append!(edges, (near[end], Point3f(b .+ back .* (13 / q.scale) .+ side .* (turn * 6 / q.scale) .+ lifted)))
                append!(edgecolors, fill(chosen ? ACCENT : INK, 2))
            end
        end
    end
    # The grid of the work plane, below everything else.
    step = gridstep(q)
    u, v, n = basis(q.plane)
    middle = (inner(q.target, u), inner(q.target, v))
    half = max(size...) / q.scale * (flat(q) ? 0.75 : 0.6)
    grid, gridcolors = Point3f[], RGBAf[]
    under = n .* q.offset .- out .* (2 / q.scale)
    for (along, across, m1, m2) in ((u, v, middle[1], middle[2]), (v, u, middle[2], middle[1]))
        for k in ceil(Int, (m1 - half) / step):floor(Int, (m1 + half) / step)
            a, b = along .* (k * step) .+ across .* (m2 - half) .+ under, along .* (k * step) .+ across .* (m2 + half) .+ under
            append!(grid, (Point3f(a), Point3f(b)))
            shade = k == 0 ? RGBAf(0.55, 0.57, 0.65, 0.8) : k % 5 == 0 ? RGBAf(0.6, 0.62, 0.7, 0.3) : RGBAf(0.6, 0.62, 0.7, 0.14)
            append!(gridcolors, (shade, shade))
        end
    end
    return (; vertices, triangle, colors, edges, edgecolors, chosenlines, grid, gridcolors)
end

# Makie fails on empty plots, so each list gets one invisible element.
const NOWHERE3 = Point3f(NaN, NaN, NaN)
const NOWHERE2 = Point2f(-1000, -1000)
const CLEAR = RGBAf(0, 0, 0, 0)
some(list, filler, n) = isempty(list) ? fill(filler, n) : list

"""
    sketch_figure(d::Sketch) -> Figure

The editor of the drawing `d` as a Makie figure.
"""
function sketch_figure(d::Sketch; size=(1000, 700))
    fig = Makie.Figure(; size, figure_padding=0, backgroundcolor=:white)
    draw_editor!(d, fig)
    return fig
end

function draw_editor!(d::Sketch, fig)
    q = session(d)
    root = fig.scene
    world = Makie.Scene(root; viewport=root.viewport, clear=false)
    top = Makie.Scene(root; viewport=root.viewport, camera=Makie.campixel!, clear=false)
    solidmesh = Makie.mesh!(world, fill(NOWHERE3, 3), [Makie.GLTriangleFace(1, 2, 3)]; color=fill(CLEAR, 3), shading=Makie.NoShading, transparency=false)
    gridplot = Makie.linesegments!(world, fill(NOWHERE3, 2); color=fill(CLEAR, 2), linewidth=1)
    edgeplot = Makie.linesegments!(world, fill(NOWHERE3, 2); color=fill(CLEAR, 2), linewidth=1.6)
    chosenplot = Makie.linesegments!(world, fill(NOWHERE3, 2); color=ACCENT, linewidth=3)
    quads = Makie.mesh!(top, fill(NOWHERE2, 3), [Makie.GLTriangleFace(1, 2, 3)]; color=fill(CLEAR, 3), shading=Makie.NoShading, overdraw=true)
    lines = Makie.linesegments!(top, fill(NOWHERE2, 2); color=fill(CLEAR, 2), linewidth=1.5, overdraw=true)
    dots = Makie.scatter!(top, [NOWHERE2]; color=[CLEAR], markersize=10, strokecolor=:white, strokewidth=1.5, overdraw=true)
    words = Makie.text!(top, [NOWHERE2]; text=[" "], color=[CLEAR], fontsize=14, align=(:left, :center), overdraw=true)
    buttons = Ref(Tuple{Rect2f,Any}[])
    dims() = Float64.(Tuple(Makie.widths(root.viewport[])))
    function refresh!()
        lock(d.lock) do
            size = dims()
            filter!(id -> shape(d, id) !== nothing, q.selection)
            right, up, out = directions(q)
            v = Mat4f(right[1], up[1], out[1], 0, right[2], up[2], out[2], 0, right[3], up[3], out[3], 0,
                -inner(right, q.target), -inner(up, q.target), -inner(out, q.target), 1)
            depth = 20 * max(size...) / q.scale + 1000
            p = Mat4f(2q.scale / size[1], 0, 0, 0, 0, 2q.scale / size[2], 0, 0, 0, 0, -1 / depth, 0, 0, 0, 0, 1)
            Makie.set_proj_view!(world.camera, p, v)
            g = geometry(d, q, size)
            tri = isempty(g.triangle) ? [Makie.GLTriangleFace(1, 2, 3)] : g.triangle
            Makie.update!(solidmesh; arg1=some(g.vertices, NOWHERE3, 3), arg2=tri, color=some(g.colors, CLEAR, 3))
            Makie.update!(gridplot; arg1=some(g.grid, NOWHERE3, 2), color=some(g.gridcolors, CLEAR, 2))
            Makie.update!(edgeplot; arg1=some(g.edges, NOWHERE3, 2), color=some(g.edgecolors, CLEAR, 2))
            Makie.update!(chosenplot; arg1=some(g.chosenlines, NOWHERE3, 2))
            o = interface(d, q, size)
            buttons[] = o.buttons
            n = length(o.quads) ÷ 3
            faces = [Makie.GLTriangleFace(3i - 2, 3i - 1, 3i) for i in 1:max(n, 1)]
            Makie.update!(quads; arg1=some(o.quads, NOWHERE2, 3), arg2=faces, color=some(o.quadcolors, CLEAR, 3))
            Makie.update!(lines; arg1=some(o.lines, NOWHERE2, 2), color=some(o.linecolors, CLEAR, 2))
            Makie.update!(dots; arg1=some(o.dots, NOWHERE2, 1), color=some(o.dotcolors, CLEAR, 1))
            Makie.update!(words; arg1=some(o.places, NOWHERE2, 1), text=some(o.texts, " ", 1), color=some(o.textcolors, CLEAR, 1))
        end
    end
    events = root.events
    mouse() = Point2f(events.mouseposition[])
    last = Ref(Point2f(0, 0))
    # An error in an action shows in the window, and the editor stays usable.
    guard(f) = try
        f()
        refresh!()
    catch error
        q.drag = q.mode = nothing
        say!(q, sprint(showerror, error))
        @error "Sketch" exception = (error, catch_backtrace())
    end
    Makie.on(events.mousebutton) do event
        guard() do
            m = mouse()
            last[] = m
            if event.action == Makie.Mouse.press
                if event.button == Makie.Mouse.right
                    q.drag = (; type="orbit")
                elseif event.button == Makie.Mouse.middle || pressed(events, Makie.Keyboard.space)
                    q.drag = (; type="pan")
                else
                    hit = findlast(b -> m in first(b), buttons[])
                    if hit === nothing
                        press!(d, q, events, dims(), m)
                    else
                        q.mode === nothing || end_mode!(d, q)
                        q.entry = nothing
                        buttons[][hit][2]()
                    end
                end
            else
                release!(d, q, dims(), m)
            end
        end
    end
    Makie.on(events.mouseposition) do position
        q.drag === nothing && q.mode === nothing && return
        guard() do
            drag!(d, q, events, dims(), Point2f(position), last[])
            last[] = Point2f(position)
        end
    end
    Makie.on(events.scroll) do (dx, dy)
        guard() do
            size, m = dims(), mouse()
            right, up, _ = directions(q)
            before = right .* ((m[1] - size[1] / 2) / q.scale) .+ up .* ((m[2] - size[2] / 2) / q.scale)
            old = q.scale
            q.scale = clamp(q.scale * 1.12^clamp(dy, -4, 4), 0.02, 2000.0)
            q.target = q.target .+ before .* (1 - old / q.scale)
        end
    end
    Makie.on(events.keyboardbutton) do event
        event.action == Makie.Keyboard.release && return
        idle = q.entry === nothing && q.mode === nothing
        guard(() -> key!(d, q, events, dims(), event.key))
        # A client sends a key and then the character it types, such as the P that opens a field.
        q.swallow = idle && (q.entry !== nothing || q.mode !== nothing) && 32 <= Int(event.key) < 127
    end
    Makie.on(events.unicode_input) do char
        q.swallow && return (q.swallow = false; nothing)
        q.entry === nothing && q.mode === nothing && return
        guard() do
            typed!(q, char) && follow_mode!(d, q, dims(), mouse())
        end
    end
    Makie.on(_ -> refresh!(), root.viewport)
    # Changes from outside, such as `set_value!`, show in every window. A closed window has no screen
    # any more, and a new figure has none yet, so an old figure without one is dropped.
    born = time()
    listener = function ()
        isempty(root.current_screens) && time() - born > 60 && return filter!(!==(listener), listeners(d))
        lock(() -> refresh!(), WgpuMakie.FIGURE_LOCK)
    end
    push!(listeners(d), listener)
    refresh!()
    return (; refresh!, world, top)
end
