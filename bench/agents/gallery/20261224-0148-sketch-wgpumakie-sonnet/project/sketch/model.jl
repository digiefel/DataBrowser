# The drawing as data: parameters and shapes, each shape stored as the way it is made. A rectangle
# keeps its corner, width and height as formulas, and a block is a profile with a height (extrude) or
# an angle (revolve). The geometry is computed from these formulas each time they change.
using TOML
using FileWatching: watch_file
using LinearAlgebra: norm

const P2 = NTuple{2,Float64}
const P3 = NTuple{3,Float64}

"""
    Shape

One thing in a drawing. `kind` is `"rect"`, `"ellipse"`, `"path"` (line, arrow or polygon), `"text"`
or `"dim"` (the distance between two shapes). `f` holds the formulas, such as `"w" => "2*gap"`, and
`locked` the names of the formulas that dragging must not change. `op` turns the profile into a
block: `""`, `"extrude"` (formula `height`, direction `axis`: `n`, `x`, `y` or `z`) or `"revolve"`
(formula `angle`, around `axis`: `u`, `v` or the id of a line).
"""
Base.@kwdef mutable struct Shape
    id::String
    kind::String
    plane::String = "xy"
    f::Dict{String,String} = Dict{String,String}()
    locked::Vector{String} = String[]
    closed::Bool = false
    arrow::Bool = false
    text::String = ""
    op::String = ""
    axis::String = "n"
    group::String = ""
    a::String = ""   # for a dim: the two shapes
    b::String = ""
end
Base.copy(s::Shape) = Shape((deepcopy(getfield(s, n)) for n in fieldnames(Shape))...)

"""
    Sketch

A drawing: its base unit, parameters and shapes, saved to the file `path`. Get one with
`data(workspace["sketches/drawing.sketch"])`: the file
`drawings/drawing.toml` holds it. Change it with [`set_value!`](@ref), [`move_shapes!`](@ref) and
`delete!`, and read it with [`outputs`](@ref). Every change shows at once in the windows.
"""
Base.@kwdef mutable struct Sketch
    path::String
    unit::String = "mm"
    params::Vector{Pair{String,String}} = Pair{String,String}[]
    shapes::Vector{Shape} = Shape[]
    saved::String = ""
    undo::Vector{String} = String[]
    redo::Vector{String} = String[]
    lock::ReentrantLock = ReentrantLock()
end
Base.show(io::IO, d::Sketch) = print(io, "Sketch($(basename(d.path)): $(length(d.shapes)) shapes, parameters $(join(first.(d.params), ", ")))")

shape(d::Sketch, id) = (i = findfirst(s -> s.id == id, d.shapes); i === nothing ? nothing : d.shapes[i])
paramindex(d::Sketch, name) = findfirst(p -> first(p) == name, d.params)

# ---------------------------------------------------------------- formulas

const UNITS = Dict("mm" => 1.0, "cm" => 10.0, "m" => 1000.0, "inch" => 25.4, "ft" => 304.8)
const FUNCTIONS = Dict{Symbol,Function}(:+ => +, :- => -, :* => *, :/ => /, :^ => ^, :min => min, :max => max,
    :sqrt => sqrt, :abs => abs, :round => round, :floor => floor, :ceil => ceil, :sin => sind, :cos => cosd,
    :tan => tand, :atan => atand, :hypot => hypot)

struct Scope
    d::Sketch
    busy::Set{String}   # the names under evaluation, to stop circular formulas
end
Scope(d::Sketch) = Scope(d, Set{String}())

"""The number that the formula `text` gives in the drawing `d`, such as `"w/2 + 1cm"`."""
evaluate(d::Sketch, text::AbstractString) = calc(Scope(d), Meta.parse(text))

calc(::Scope, x::Real) = Float64(x)
function calc(c::Scope, x::Symbol)
    name = String(x)
    i = paramindex(c.d, name)
    i === nothing || return guarded(() -> calc(c, Meta.parse(last(c.d.params[i]))), c, name)
    s = shape(c.d, name)
    s !== nothing && s.kind == "dim" && return distance(c, s)
    haskey(UNITS, name) && return UNITS[name] / get(UNITS, c.d.unit, 1.0)
    x === :pi && return Float64(pi)
    error("Unknown name '$name'")
end
function calc(c::Scope, x::Expr)
    if x.head === :call && x.args[1] === :dist && length(x.args) == 3
        a, b = center(c, need(c.d, x.args[2])), center(c, need(c.d, x.args[3]))
        return norm(a .- b)
    end
    x.head === :. && return property(c, need(c.d, x.args[1]), String(x.args[2].value))
    x.head === :call && haskey(FUNCTIONS, x.args[1]) || error("Not allowed in a formula: $x")
    return Float64(FUNCTIONS[x.args[1]]((calc(c, a) for a in x.args[2:end])...))
end
calc(::Scope, x) = error("Not allowed in a formula: $x")
need(d::Sketch, id) = (s = shape(d, String(id)); s === nothing ? error("No shape '$id'") : s)

function guarded(f, c::Scope, name)
    name in c.busy && error("Circular formula at '$name'")
    push!(c.busy, name)
    try
        return f()
    finally
        delete!(c.busy, name)
    end
end

field(c::Scope, s::Shape, key, default="0") = guarded(() -> calc(c, Meta.parse(get(s.f, key, default))), c, "$(s.id).$key")

"""A measured or written value of the shape `s`, such as `w`, `cx`, `area` or `height`."""
function property(c::Scope, s::Shape, key::String)
    if key in ("x", "y", "w", "h", "cx", "cy", "length", "area", "volume")
        return guarded(c, "$(s.id)~$key") do
            pts = profile(c, s)
            u, v = first.(pts), last.(pts)
            key == "x" ? minimum(u) : key == "y" ? minimum(v) :
            key == "w" ? maximum(u) - minimum(u) : key == "h" ? maximum(v) - minimum(v) :
            key == "cx" ? (maximum(u) + minimum(u)) / 2 : key == "cy" ? (maximum(v) + minimum(v)) / 2 :
            key == "length" ? sum(norm(pts[mod1(i + 1, end)] .- pts[i]) for i in 1:(isclosed(s) ? length(pts) : length(pts) - 1); init=0.0) :
            key == "area" ? (isclosed(s) ? abs(signedarea(pts)) : 0.0) : volume(solid(c, s))
        end
    end
    haskey(s.f, key) || error("The shape '$(s.id)' has no '$key'")
    return field(c, s, key)
end

# ---------------------------------------------------------------- profiles and solids

isclosed(s::Shape) = s.kind in ("rect", "ellipse") || s.closed
npoints(s::Shape) = count(startswith("x"), keys(s.f))
signedarea(p) = sum(p[i][1] * p[mod1(i + 1, end)][2] - p[mod1(i + 1, end)][1] * p[i][2] for i in eachindex(p); init=0.0) / 2

# The points of the profile in its plane, from the formulas alone.
function rawprofile(c::Scope, s::Shape)::Vector{P2}
    if s.kind == "rect"
        x, y, w, h = field(c, s, "x"), field(c, s, "y"), field(c, s, "w"), field(c, s, "h")
        return [(x, y), (x + w, y), (x + w, y + h), (x, y + h)]
    elseif s.kind == "ellipse"
        cx, cy, rx, ry = field(c, s, "cx"), field(c, s, "cy"), field(c, s, "rx"), field(c, s, "ry")
        return [(cx + rx * cosd(t), cy + ry * sind(t)) for t in 0:7.5:352.5]
    elseif s.kind == "path"
        return [(field(c, s, "x$i"), field(c, s, "y$i")) for i in 1:npoints(s)]
    elseif s.kind == "text"
        return [(field(c, s, "x"), field(c, s, "y"))]
    end
    error("The shape '$(s.id)' has no profile")
end

# The profile after the locked distances that place this shape.
function profile(c::Scope, s::Shape)::Vector{P2}
    pts = rawprofile(c, s)
    for dim in c.d.shapes
        dim.kind == "dim" && dim.b == s.id && haskey(dim.f, "value") || continue
        other = shape(c.d, dim.a)
        other === nothing && continue
        want = guarded(() -> calc(c, Meta.parse(dim.f["value"])), c, "$(dim.id).value")
        from = guarded(() -> mid(profile(c, other)), c, "$(dim.id).from")
        here = mid(pts)
        way = here .- from
        way = norm(way) < 1e-9 ? (1.0, 0.0) : way ./ norm(way)
        shift = from .+ way .* want .- here
        pts = [p .+ shift for p in pts]
    end
    return pts
end
mid(p) = ((minimum(first, p) + maximum(first, p)) / 2, (minimum(last, p) + maximum(last, p)) / 2)

axisvector(a) = a == "x" ? (1.0, 0.0, 0.0) : a == "y" ? (0.0, 1.0, 0.0) : (0.0, 0.0, 1.0)
# The two directions of a plane, and its normal, the positive axis.
basis(plane) = plane == "xy" ? (axisvector("x"), axisvector("y"), axisvector("z")) :
    plane == "xz" ? (axisvector("x"), axisvector("z"), axisvector("y")) : (axisvector("y"), axisvector("z"), axisvector("x"))
lift(plane, p::P2, offset) = (b = basis(plane); b[1] .* p[1] .+ b[2] .* p[2] .+ b[3] .* offset)

center(c::Scope, s::Shape) = (pts = solid(c, s).points; (minimum.(((getindex.(pts, i) for i in 1:3)...,)) .+ maximum.(((getindex.(pts, i) for i in 1:3)...,))) ./ 2)
distance(c::Scope, dim::Shape) = guarded(() -> norm(center(c, need(c.d, dim.a)) .- center(c, need(c.d, dim.b))), c, dim.id)

function rotate(p::P3, origin::P3, axis::P3, degrees)
    v = p .- origin
    k = axis ./ norm(axis)
    kv = (k[2] * v[3] - k[3] * v[2], k[3] * v[1] - k[1] * v[3], k[1] * v[2] - k[2] * v[1])
    return origin .+ v .* cosd(degrees) .+ kv .* sind(degrees) .+ k .* (sum(k .* v) * (1 - cosd(degrees)))
end

"""The points, edges and faces of a shape in space."""
struct Solid
    points::Vector{P3}
    edges::Vector{NTuple{2,Int}}
    faces::Vector{Vector{Int}}
end

function solid(c::Scope, s::Shape)::Solid
    flat = profile(c, s)
    offset = field(c, s, "offset")
    base = P3[lift(s.plane, p, offset) for p in flat]
    n, closed = length(base), isclosed(s)
    pairs = closed && n > 2 ? n : n - 1
    ring(k) = [(k + i, k + mod1(i + 1, n)) for i in 1:pairs]
    if s.op == "extrude"
        height = field(c, s, "height")
        way = s.axis == "n" ? basis(s.plane)[3] : axisvector(s.axis)
        points = [base; [p .+ way .* height for p in base]]
        edges = [ring(0); ring(n)]
        s.kind == "ellipse" ? append!(edges, [(i, n + i) for i in 1:12:n]) : append!(edges, [(i, n + i) for i in 1:n])
        faces = [[i, mod1(i + 1, n), n + mod1(i + 1, n), n + i] for i in 1:pairs]
        closed && n > 2 && append!(faces, [collect(1:n), collect(n+1:2n)])
        return Solid(points, edges, faces)
    elseif s.op == "revolve"
        angle = clamp(field(c, s, "angle", "360"), -360.0, 360.0)
        origin, way = revolveaxis(c, s)
        steps = max(2, ceil(Int, abs(angle) / 7.5))
        full = abs(angle) >= 360
        rings = full ? steps : steps + 1
        points = P3[rotate(p, origin, way, angle * k / steps) for k in 0:rings-1 for p in base]
        at(k, i) = mod(k, rings) * n + i
        faces = [[at(k, i), at(k, mod1(i + 1, n)), at(k + 1, mod1(i + 1, n)), at(k + 1, i)] for k in 0:steps-1 for i in 1:pairs]
        corners = s.kind == "ellipse" ? (1:12:n) : (1:n)
        edges = [(at(k, i), at(k + 1, i)) for k in 0:steps-1 for i in corners]
        for k in (full ? (0:steps÷4:steps-1) : (0, steps))
            append!(edges, ring(at(k, 0)))
        end
        !full && closed && append!(faces, [[at(0, i) for i in 1:n], [at(steps, i) for i in 1:n]])
        return Solid(points, edges, faces)
    end
    return Solid(base, n > 1 ? ring(0) : NTuple{2,Int}[], closed && n > 2 ? [collect(1:n)] : Vector{Int}[])
end

function revolveaxis(c::Scope, s::Shape)
    s.axis in ("u", "v") && return (lift(s.plane, (0.0, 0.0), field(c, s, "offset")), basis(s.plane)[s.axis == "u" ? 1 : 2])
    line = need(c.d, s.axis)
    pts = guarded(() -> profile(c, line), c, "$(s.id).axis")
    offset = field(c, line, "offset")
    a, b = lift(line.plane, pts[1], offset), lift(line.plane, pts[2], offset)
    return (a, b .- a)
end

# Cut a polygon in a plane of space into triangles of its own points.
function triangles(points::Vector{P3}, face::Vector{Int})
    length(face) < 3 && return NTuple{3,Int}[]
    q = points[face]
    n = reduce((a, b) -> a .+ b, ((q[i][2] - q[mod1(i + 1, end)][2]) * (q[i][3] + q[mod1(i + 1, end)][3]),
        (q[i][3] - q[mod1(i + 1, end)][3]) * (q[i][1] + q[mod1(i + 1, end)][1]),
        (q[i][1] - q[mod1(i + 1, end)][1]) * (q[i][2] + q[mod1(i + 1, end)][2])) for i in eachindex(q))
    drop = argmax(abs.(collect(n)))
    keep = filter(!=(drop), 1:3)
    flat = P2[(p[keep[1]], p[keep[2]]) for p in q]
    turn = sign(signedarea(flat))
    z(a, b, c) = (b[1] - a[1]) * (c[2] - a[2]) - (b[2] - a[2]) * (c[1] - a[1])
    left, out = collect(eachindex(flat)), NTuple{3,Int}[]
    while length(left) > 3
        ear = findfirst(eachindex(left)) do k
            a, b, c = left[mod1(k - 1, end)], left[k], left[mod1(k + 1, end)]
            z(flat[a], flat[b], flat[c]) * turn > 0 && !any(left) do m
                m in (a, b, c) && return false
                p = flat[m]
                all(e -> z(flat[e[1]], flat[e[2]], p) * turn >= 0, ((a, b), (b, c), (c, a)))
            end
        end
        k = something(ear, 1)
        push!(out, (face[left[mod1(k - 1, end)]], face[left[k]], face[left[mod1(k + 1, end)]]))
        deleteat!(left, k)
    end
    length(left) == 3 && push!(out, (face[left[1]], face[left[2]], face[left[3]]))
    return out
end

# The volume inside the faces of a closed solid. Each face is turned to agree with its neighbour.
function volume(s::Solid)
    isempty(s.faces) && return 0.0
    faces = copy.(s.faces)
    # A point of a full turn on the axis, or of a caps, can repeat: match edges by position.
    key(i) = round.(s.points[i]; digits=6)
    owners = Dict{Any,Vector{Int}}()
    for (f, face) in enumerate(faces), k in eachindex(face)
        a, b = key(face[k]), key(face[mod1(k + 1, end)])
        a == b || push!(get!(owners, a < b ? (a, b) : (b, a), Int[]), f)
    end
    any(v -> length(v) == 1, values(owners)) && return 0.0
    runs(f, a, b) = any(k -> key(faces[f][k]) == a && key(faces[f][mod1(k + 1, end)]) == b, eachindex(faces[f]))
    done, todo = falses(length(faces)), [1]
    done[1] = true
    total = 0.0
    while !isempty(todo)
        f = pop!(todo)
        for k in eachindex(faces[f])
            a, b = key(faces[f][k]), key(faces[f][mod1(k + 1, end)])
            for g in get(owners, a < b ? (a, b) : (b, a), Int[])
                done[g] && continue
                runs(g, a, b) && reverse!(faces[g])
                done[g] = true
                push!(todo, g)
            end
        end
    end
    for face in faces, (i, j, k) in triangles(s.points, face)
        a, b, c = s.points[i], s.points[j], s.points[k]
        total += (a[1] * (b[2] * c[3] - b[3] * c[2]) - a[2] * (b[1] * c[3] - b[3] * c[1]) + a[3] * (b[1] * c[2] - b[2] * c[1])) / 6
    end
    return abs(total)
end

# ---------------------------------------------------------------- file, history, changes

function totext(d::Sketch)
    dicts = map(d.shapes) do s
        out = Dict{String,Any}("id" => s.id, "kind" => s.kind, "plane" => s.plane, "f" => s.f)
        for (name, empty) in ((:locked, String[]), (:closed, false), (:arrow, false), (:text, ""), (:op, ""), (:axis, "n"), (:group, ""), (:a, ""), (:b, ""))
            getfield(s, name) == empty || (out[String(name)] = getfield(s, name))
        end
        out
    end
    return sprint(io -> TOML.print(io, Dict("unit" => d.unit, "params" => [[k, v] for (k, v) in d.params], "shapes" => dicts); sorted=true))
end

function fromtext!(d::Sketch, text)
    t = TOML.parse(text)
    d.unit = get(t, "unit", "mm")
    d.params = [String(k) => String(v) for (k, v) in get(t, "params", [])]
    d.shapes = map(get(t, "shapes", [])) do s
        Shape(; (Symbol(k) => k == "f" ? Dict{String,String}(a => string(b) for (a, b) in v) : k == "locked" ? String.(v) : v for (k, v) in s)...)
    end
    return d
end

const OPEN = Dict{String,Sketch}()

"""
The drawing kept in the file `path`, a TOML file that is made if it is missing. There is one `Sketch`
for each file. A change of the file by another program shows within a few seconds.
"""
function open_sketch(path::AbstractString)
    path = String(path)
    d = get(OPEN, path, nothing)
    d === nothing || return reload!(d)
    mkpath(dirname(path))
    isfile(path) || write(path, "unit = \"mm\"\n")
    d = OPEN[path] = reload!(Sketch(; path))
    errormonitor(@async while get(OPEN, path, nothing) === d && isfile(path)
        watch_file(path, 2)
        try
            reload!(d)
        catch error   # a file that is half written, or has a mistake: keep the drawing
            @warn "Cannot read $path" error maxlog=3
        end
    end)
    return d
end

# Read the file again if another program changed it.
function reload!(d::Sketch)
    text = read(d.path, String)
    text == d.saved && return d
    lock(d.lock) do
        before = totext(d)
        try
            fromtext!(d, text)
            check(d)
        catch
            fromtext!(d, before)
            rethrow()
        end
        d.saved = text
    end
    notify_windows!(d)
    return d
end

# What the windows keep for each file. It stays out of `Sketch`, the data of the item: DataBrowser may
# walk or copy the data, and a window holds a whole figure.
const LISTENERS = Dict{String,Vector{Any}}()
listeners(d::Sketch) = get!(() -> Any[], LISTENERS, d.path)
notify_windows!(d::Sketch) = foreach(f -> Base.invokelatest(f), copy(listeners(d)))

# The drawing that the windows show, also when `d` is a copy of it.
live(d::Sketch) = get(OPEN, d.path, d)

function save!(d::Sketch)
    text = totext(d)
    text == d.saved && return
    d.saved = text
    write(d.path, text)
    return
end

# Remember the drawing before a change, for undo.
function remember!(d::Sketch)
    text = totext(d)
    isempty(d.undo) || d.undo[end] != text || return
    push!(d.undo, text)
    length(d.undo) > 200 && popfirst!(d.undo)
    empty!(d.redo)
    return
end
function step!(d::Sketch, from, to)
    isempty(from) && return
    push!(to, totext(d))
    fromtext!(d, pop!(from))
    return
end

# Apply `change` to the drawing, and take it back if a formula then fails.
function edit!(change, d::Sketch)
    lock(d.lock) do
        before = totext(d)
        try
            change()
            check(d)
        catch
            fromtext!(d, before)
            rethrow()
        end
        if totext(d) != before
            push!(d.undo, before)
            empty!(d.redo)
            save!(d)
        end
    end
    notify_windows!(d)
    return d
end
function check(d::Sketch)
    allunique([first.(d.params); [s.id for s in d.shapes]]) || error("Two things have the same name")
    c = Scope(d)
    foreach(p -> calc(c, Symbol(first(p))), d.params)
    foreach(s -> s.kind == "dim" ? distance(c, s) : solid(c, s), d.shapes)
    return
end

"""
    set_value!(d::Sketch, name, value)

Set a parameter, or a formula of a shape: `set_value!(d, "w", 40)`, `set_value!(d, "rect1.w", "2w")`,
`set_value!(d, "rect1.height", 10)`. A new name makes a new parameter. A locked formula is set too: the
lock only stops dragging.
"""
function set_value!(d::Sketch, name::AbstractString, value)
    d = live(d)
    edit!(d) do
        text = string(value)
        if occursin('.', name)
            id, key = split(name, '.'; limit=2)
            s = need(d, id)
            key == "height" && s.op == "" && (s.op = "extrude"; s.axis = "n")
            key == "angle" && s.op == "" && (s.op = "revolve"; s.axis = "v")
            s.f[String(key)] = text
        else
            Base.isidentifier(name) || error("'$name' is not a name")
            i = paramindex(d, name)
            i === nothing ? push!(d.params, String(name) => text) : (d.params[i] = String(name) => text)
        end
    end
end

coordinate_keys(s::Shape) = s.kind == "ellipse" ? (["cx"], ["cy"]) : s.kind == "path" ?
    (["x$i" for i in 1:npoints(s)], ["y$i" for i in 1:npoints(s)]) : s.kind == "dim" ? (String[], String[]) : (["x"], ["y"])

# Add `by` to the formula `key`, if it is a plain number and not locked. A formula is a constraint.
function nudge!(s::Shape, key, by)
    key in s.locked && return false
    number = tryparse(Float64, get(s.f, key, "0"))
    number === nothing && return false
    s.f[key] = tidy(number + by)
    return true
end
tidy(x) = (r = round(x; digits=3); isinteger(r) ? string(Int(r)) : string(r))

# Move shapes by the vector `by` in space. Gives whether every coordinate could move.
function shift!(d::Sketch, ids, by::P3)
    free = true
    for id in ids
        s = shape(d, id)
        (s === nothing || s.kind == "dim") && continue
        u, v, n = basis(s.plane)
        us, vs = coordinate_keys(s)
        du, dv, dn = sum(by .* u), sum(by .* v), sum(by .* n)
        abs(du) > 1e-9 && foreach(k -> free &= nudge!(s, k, du), us)
        abs(dv) > 1e-9 && foreach(k -> free &= nudge!(s, k, dv), vs)
        abs(dn) > 1e-9 && (free &= nudge!(s, "offset", dn))
    end
    return free
end

"""Move shapes by `(x, y, z)`: `move_shapes!(d, ["rect1"], (10, 0, 0))`."""
move_shapes!(d::Sketch, ids, by) = (d = live(d); edit!(() -> shift!(d, ids, Float64.(Tuple(by))), d))

function remove!(d::Sketch, ids)
    gone = Set(ids)
    filter!(s -> !(s.id in gone || s.a in gone || s.b in gone || s.axis in gone), d.shapes)
    return
end
"""Delete shapes, and the distances and revolved blocks that use them."""
Base.delete!(d::Sketch, ids::Vector{String}) = (d = live(d); edit!(() -> remove!(d, ids), d))

function freshid(d::Sketch, stem)
    n = 1
    while shape(d, "$stem$n") !== nothing || paramindex(d, "$stem$n") !== nothing
        n += 1
    end
    return "$stem$n"
end

# ---------------------------------------------------------------- outputs

"""
    outputs(d::Sketch) -> NamedTuple

The whole result of the drawing:

- `unit`, the base unit;
- `parameters`, each name with its number;
- `values`, for each shape its measured values (`x`, `w`, `area`, `volume`, …) and its formulas as
  numbers, and for each distance its `value`;
- `geometry`, for each shape its `points` in space, its `edges` and `faces` (positions in
  `points`), its `group`, and its `text`.
"""
function outputs(d::Sketch)
    d = live(d)
    c = Scope(d)
    values, geometry = Dict{String,Dict{String,Float64}}(), Dict{String,NamedTuple}()
    for s in d.shapes
        if s.kind == "dim"
            values[s.id] = Dict("value" => distance(c, s))
            continue
        end
        v = Dict{String,Float64}(k => field(c, s, k) for k in keys(s.f))
        for k in ("x", "y", "w", "h", "cx", "cy", "length", "area", "volume")
            v[k] = property(c, s, k)
        end
        values[s.id] = v
        body = solid(c, s)
        geometry[s.id] = (; body.points, body.edges, body.faces, s.group, s.text)
    end
    return (; d.unit, parameters=Dict(k => calc(c, Symbol(k)) for (k, _) in d.params), values, geometry)
end

"""
    export_sketch(d::Sketch, file) -> file

Write the drawing to `file`: `.obj` for the geometry (one object per shape), `.toml` for the
parameters, values and geometry of [`outputs`](@ref).
"""
function export_sketch(d::Sketch, file::AbstractString)
    d = live(d)
    out = outputs(d)
    mkpath(dirname(abspath(file)))
    open(file, "w") do io
        if endswith(file, ".obj")
            println(io, "# unit: ", out.unit)
            n = 0
            for s in d.shapes
                haskey(out.geometry, s.id) || continue
                g = out.geometry[s.id]
                println(io, "o ", s.id)
                foreach(p -> println(io, "v ", join(p, ' ')), g.points)
                foreach(f -> println(io, "f ", join(f .+ n, ' ')), g.faces)
                isempty(g.faces) && foreach(e -> println(io, "l ", e[1] + n, ' ', e[2] + n), g.edges)
                n += length(g.points)
            end
        else
            TOML.print(io, Dict("unit" => out.unit, "parameters" => out.parameters, "values" => out.values,
                "geometry" => Dict(k => Dict("group" => g.group, "text" => g.text, "points" => [collect(p) for p in g.points],
                    "edges" => [collect(e) for e in g.edges], "faces" => g.faces) for (k, g) in out.geometry)); sorted=true)
        end
    end
    return file
end
