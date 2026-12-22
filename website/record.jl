# Record the live figure of the page: one WgpuMakie figure, with a scene for each view.
#
#     figs/planets.bin     the messages that WgpuMakie sends to its viewer to draw the figure, in a gzip file
#     figs/planets.json    the ids of the scenes and plots, by which planets.js changes them, and the stars
#     figs/stars.bin       the brightness of the 12 stars over time, as Float32 numbers in a gzip file
#
# The page computes most points and all colours itself, so here they only need to exist. Run it in a Julia project that
# has WgpuMakie, in the version of viewer.sh, because a viewer only reads the messages of its own version:
#
#     julia --project website/record.jl
using Random: Xoshiro
using WgpuMakie
using WgpuMakie.Makie

figs = joinpath(@__DIR__, "figs")
write_gzip(name, bytes) = open(io -> write(io, bytes), pipeline(`gzip -9 -n`; stdout = joinpath(figs, name)), "w")

# ---------- The stars ----------
# Each of the 12 stars has one planet. The brightness comes from the same geometry that the page draws: the planet goes
# around the star on a circle of `orbit` star radii, seen from slightly above, and hides the part of the star that it covers.
const DAYS = 27 # as long as the space telescope TESS looks at one part of the sky
const PER_DAY = 48

"The area that a disc of radius 1 shares with a disc of radius `r` whose centre is at the distance `z`."
function shared_area(r, z)
    z >= 1 + r && return 0.0
    z <= 1 - r && return π * r^2
    a = acos(clamp((z^2 + r^2 - 1) / (2z * r), -1, 1))
    b = acos(clamp((z^2 + 1 - r^2) / 2z, -1, 1))
    return r^2 * a + b - sqrt(max(0, (-z + r + 1) * (z + r - 1) * (z - r + 1) * (z + r + 1))) / 2
end

"The part of the light of `star` that its planet hides at the time `t`."
function hidden_light(star, t)
    θ = 2π * (t - star.start) / star.period
    cos(θ) > 0 || return 0.0 # the planet is behind the star
    z = hypot(star.orbit * sin(θ), star.height * cos(θ))
    # The edge of a star is darker than its middle, so the planet hides less light there.
    return shared_area(star.radius, z) / π * (1 - 0.6 * (1 - sqrt(1 - min(z, 1)^2)))
end

"How much brighter or darker `star` is at the time `t` because of its spots, which turn with it."
spot_light(star, t) = star.spots * sin(2π * t / star.turn + star.offset)

const PERIODS = [2.17, 1.62, 2.71, 1.93, 3.08, 1.41, 2.44, 2.93, 1.77, 2.31, 1.52, 2.58] # in days
const RADII = [0.108, 0.083, 0.094, 0.128, 0.061, 0.115, 0.072, 0.101, 0.057, 0.120, 0.090, 0.066] # in radii of the star

rng = Xoshiro(42)
stars = map(PERIODS, RADII) do period, radius
    (; period, radius, orbit = 1.75 + 0.27period, height = 0.18 + 0.22rand(rng), start = period * (0.35 + 0.6rand(rng)),
        spots = 0.0014 + 0.0022rand(rng), turn = 7 + 7rand(rng), offset = 2π * rand(rng))
end
times = range(0; step = 1 / PER_DAY, length = DAYS * PER_DAY)
light = [[1 + spot_light(star, t) - hidden_light(star, t) + 0.0006randn(rng) for t in times] for star in stars]
write_gzip("stars.bin", reinterpret(UInt8, Float32.(reduce(vcat, light))))

# ---------- The figure ----------
const SIZE = (1440, 540)
figure = Figure(; size = SIZE, figure_padding = 0, backgroundcolor = :black)

id(x) = string(UInt64(objectid(x)); base = 16)
ids = Dict("root" => id(figure.scene))
plots = Pair{String,Any}[]
named(name, plot) = (push!(plots, name => plot); plot)

"A scene at the rectangle `rect` of the figure, which shows the data from `x0` to `x1` and from `y0` to `y1`."
function view_scene(name, rect, (x0, x1, y0, y1))
    scene = Scene(figure.scene; viewport = Observable(Rect2i(rect...)), clear = true, backgroundcolor = :black)
    cam2d!(scene)
    update_cam!(scene, Rect2f(x0, y0, x1 - x0, y1 - y0))
    ids["scene:$name"] = id(scene)
    return scene
end
segments!(scene, name, n = 2; linewidth = 1) =
    named(name, linesegments!(scene, fill(Point2f(0), n); linewidth, color = :gray))
dots!(scene, name, n = 1; marker = :rect, markersize = 8) =
    named(name, scatter!(scene, fill(Point2f(0), n); marker, markersize, color = :gray))
area!(scene, name; color = :gray) =
    named(name, mesh!(scene, Point2f[(0, 0), (1, 0), (0, 1)], [1 2 3]; color, shading = false))
grid!(scene, name, xs, ys, (x0, x1, y0, y1)) = named(name, linesegments!(scene,
    [Point2f[(x, y) for x in xs for y in (y0, y1)]; Point2f[(x, y) for y in ys for x in (x0, x1)]]; linewidth = 1, color = :gray))
ticks!(scene, name, points, labels) = named("$name/ticks", text!(scene, Point2f.(points);
    text = labels, fontsize = 11, color = :gray, align = (:left, :bottom), offset = (4, 3)))

# The star and its planet, in the order in which they are drawn: the star hides what comes before it.
scene = view_scene("disc", (0, 300, 800, 240), (-3, 3, -2, 2))
segments!(scene, "disc/paper")
dots!(scene, "disc/wind"; markersize = 2)
segments!(scene, "disc/squares")
segments!(scene, "disc/orbit-back")
area!(scene, "disc/planet-back")
area!(scene, "disc/planet-back-shade")
segments!(scene, "disc/planet-back-edge"; linewidth = 1.4)
area!(scene, "disc/ground")
area!(scene, "disc/fill"; color = [RGBAf(1, 0, 0, 1), RGBAf(0, 1, 0, 1), RGBAf(0, 0, 1, 1)])
segments!(scene, "disc/orbit")
area!(scene, "disc/planet")
area!(scene, "disc/planet-shade")
segments!(scene, "disc/planet-edge"; linewidth = 1.4)

# The brightness over time.
scene = view_scene("time", (0, 0, 800, 300), (0, 6, 0.98, 1.006))
segments!(scene, "time/paper")
segments!(scene, "time/grid")
dots!(scene, "time/points", DAYS * PER_DAY; marker = :circle, markersize = 3)
segments!(scene, "time/now")
dots!(scene, "time/handle"; markersize = 9)
ticks!(scene, "time", [(t, 0.976) for t in 1:(DAYS - 1)], ["$t d" for t in 1:(DAYS - 1)])

# Each orbit as a line, with the first one at the top.
limits = (0, 1, 0, 1)
scene = view_scene("orbit", (801, 300, 639, 240), limits)
grid!(scene, "orbit/grid", 0.25:0.25:0.75, [], limits)
segments!(scene, "orbit/lines", 2600)
segments!(scene, "orbit/dips"; linewidth = 1.8)
segments!(scene, "orbit/row"; linewidth = 1.8)
dots!(scene, "orbit/handle"; markersize = 9)
ticks!(scene, "orbit", [(t, 0) for t in 0.25:0.25:0.75], ["¼ orbit", "½", "¾"])

# How well each period explains the brightness, on a logarithmic axis from 1.2 to 5 days.
scene = view_scene("find", (801, 210, 639, 90), (0, 1, 0, 1.15))
named("find/curve", lines!(scene, Point2f.(range(0, 1; length = 701), 0.1); linewidth = 1.2, color = :gray))
segments!(scene, "find/line"; linewidth = 1.5)
dots!(scene, "find/handle"; markersize = 9)
ticks!(scene, "find", [(log(period / 1.2) / log(5 / 1.2), 0) for period in (1.5, 2, 3, 4)], ["1.5 d", "2 d", "3 d", "4 d"])

# All planets: the radius of each one by its period.
limits = (1, 3.5, 0.04, 0.145)
scene = view_scene("all", (801, 0, 639, 210), limits)
grid!(scene, "all/grid", 1.5:0.5:3, 0.06:0.02:0.14, limits)
segments!(scene, "all/cross", 4)
named("all/points", scatter!(scene, [Point2f(star.period, star.radius) for star in stars];
    marker = :circle, markersize = [230star.radius for star in stars], color = :gray))
dots!(scene, "all/chosen"; marker = :circle, markersize = 20)
ticks!(scene, "all", [(t, limits[3]) for t in 1.5:0.5:3], ["1.5 d", "2 d", "2.5 d", "3 d"])

# ---------- The recording ----------
screen = WgpuMakie.offline_screen(figure; size = SIZE)
messages = WgpuMakie.drawn_messages(screen)
recording = IOBuffer()
WgpuMakie.write_frame(recording, WgpuMakie.hello_message(screen))
WgpuMakie.write_frame(recording, Dict{String,Any}("op" => "batch", "messages" => messages))
write_gzip("planets.bin", take!(recording))

# Some plots, such as text, consist of several plots for the viewer. The second one of "time/ticks" is "time/ticks2".
sent = Set(message["plot"]["id"] for message in messages if message["op"] == "upsert_plot")
for (name, plot) in plots, (i, part) in enumerate(Makie.collect_atomic_plots(plot))
    UInt64(objectid(part)) in sent || continue
    ids[haskey(ids, name) ? "$name$i" : name] = id(part)
end
object(pairs) = "{" * join(("\"$key\":$value" for (key, value) in pairs), ",") * "}"
write(joinpath(figs, "planets.json"), object([
    "ids" => object(key => repr(value) for (key, value) in sort(collect(ids))),
    "planets" => "[" * join((object(key => round(value; digits = 5) for (key, value) in pairs(star)) for star in stars), ",") * "]",
]))
