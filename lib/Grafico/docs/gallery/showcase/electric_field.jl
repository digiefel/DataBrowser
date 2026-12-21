# # Electric Field of Point Charges
#
# Combines filled potential contours (`Contourf`), traced field lines (`Lines` grouped by `:line`),
# pixel-sized directional `Arrowhead` marks positioned at line midpoints, and composite charge
# glyphs built from `CircleMark` and `Lines`.
#
#-
using Grafico, CairoMakie

blank = (;
    xgridvisible = false,
    ygridvisible = false,
    xticksvisible = false,
    yticksvisible = false,
    xticklabelsvisible = false,
    yticklabelsvisible = false,
    xlabelvisible = false,
    ylabelvisible = false,
    leftspinevisible = false,
    rightspinevisible = false,
    topspinevisible = false,
    bottomspinevisible = false,
)
night = colorant"#0b0f19"
dark(; settings...) = merge(
    Theme(; settings...),
    Theme(
        backgroundcolor = night,
        textcolor = colorant"#cbd5e1",
        Axis = (; blank..., backgroundcolor = night),
        Legend = (; backgroundcolor = night, framevisible = false),
    ),
)

charges = [
    (x = -1.2, y = 0.0, q = 2.0),
    (x = 1.0, y = 0.9, q = -1.0),
    (x = 1.0, y = -0.9, q = -1.0),
]

function field(x, y)
    ex, ey = 0.0, 0.0
    for c in charges
        dx, dy = x - c.x, y - c.y
        r³ = (dx^2 + dy^2)^1.5
        ex, ey = ex + c.q * dx / r³, ey + c.q * dy / r³
    end
    return ex, ey
end

potential(x, y) = sum(c -> c.q / hypot(x - c.x, y - c.y), charges)
squash(v) = clamp(sign(v) * log1p(abs(v)), -2.5, 2.5)
grid = [
    (x = x, y = y, potential = squash(potential(x, y))) for
    x in range(-3.2, 3.2; length = 260) for
    y in range(-2.2, 2.2; length = 180)
]

function fieldline(start; step = 0.01)
    points = [start]
    direction(p) = field(p...) ./ hypot(field(p...)...)
    for _ = 1:3000
        p = points[end]
        push!(points, p .+ step .* direction(p .+ step / 2 .* direction(p)))
        x, y = points[end]
        (
            abs(x) > 3.2 ||
            abs(y) > 2.2 ||
            any(c -> c.q < 0 && hypot(x - c.x, y - c.y) < 0.12, charges)
        ) && break
    end
    return points
end

starts = [
    (-1.2 + 0.12cos(θ), 0.12sin(θ)) for
    θ in range(π / 24, 2π + π / 24; length = 25)[1:24]
]
paths = fieldline.(starts)
fieldlines = [
    (x = x, y = y, line = i) for (i, path) in enumerate(paths) for
    (x, y) in path
]
middles = map(paths) do path
    (x1, y1), (x2, y2) = path[end÷2], path[end÷2+1]
    (x = x1, y = y1, angle = atan(y2 - y1, x2 - x1))
end

glow(colour) = sum(
    visual(CircleMark; r, color = (colour, 0.10)) for r in (0.5, 0.38, 0.29)
)
bar(xs, ys) = visual(Lines, xs, ys; color = :white, linewidth = 3)
sign_of(q) =
    q > 0 ? bar([-0.09, 0.09], [0, 0]) + bar([0, 0], [-0.09, 0.09]) :
    bar([-0.09, 0.09], [0, 0])
charge(colour, q) =
    glow(colour) +
    visual(
        CircleMark;
        r = 0.2,
        color = colour,
        strokecolor = :white,
        strokewidth = 1.5,
    ) +
    sign_of(q)

struct Arrowhead
    angle::Float64
end
Grafico.visual(a::Arrowhead) =
    R(a.angle) * visual(
        Arrows2D,
        pixels(-6),
        0,
        pixels(12),
        0;
        color = :white,
        tiplength = 8,
        tipwidth = 8,
        shaftwidth = 1.5,
    )

colours = cgrad([
    colorant"#2563eb",
    colorant"#1e3a8a",
    night,
    colorant"#7f1d1d",
    colorant"#ef4444",
])

electric = @plot mapping() begin
    data(grid) *
    mapping(:x, :y, :potential) *
    visual(Contourf; levels = 24, colormap = colours)
    data(fieldlines) *
    mapping(:x, :y; group = :line) *
    visual(Lines; color = (:white, 0.55), linewidth = 1)
    data(middles) * mapping(:x, :y; angle = :angle) * visual(Arrowhead)
    T(-1.2, 0) * charge(colorant"#ef4444", +1)
    T(1.0, 0.9) * charge(colorant"#3b82f6", -1)
    T(1.0, -0.9) * charge(colorant"#3b82f6", -1)
    Axes(
        aspect = DataAspect(),
        x = (; limits = (-3.2, 3.2)),
        y = (; limits = (-2.2, 2.2)),
    )
end

electric * dark(size = (900, 640))
#-
