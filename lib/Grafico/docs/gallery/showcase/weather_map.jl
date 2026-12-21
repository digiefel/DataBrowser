# # Synoptic Weather Map
#
# Renders a meteorological station chart using a custom composite mark (`StationModel`) that packs
# cloud cover (`SectorMark`), rotated wind barbs, temperature, and pressure into a single symbol per
# station, layered over `Contour` isobars and weather fronts constructed from rotated shapes.
#
#-
using Grafico, CairoMakie

noise(i) = sin(12.9898i) * 43758.5453 % 1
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

low = (x = -1.0, y = 0.5)
pressure(x, y) = 1013 - 30exp(-((x - low.x)^2 + (y - low.y)^2) / 30) + 0.6y

function wind(x, y)
    h = 1e-3
    gx = (pressure(x + h, y) - pressure(x - h, y)) / 2h
    gy = (pressure(x, y + h) - pressure(x, y - h)) / 2h
    return -gy - 0.35gx, gx - 0.35gy
end

stations = [
    begin
        x, y = x0 + 0.6noise(3i), y0 + 0.6noise(5i)
        u, v = wind(x, y)
        (
            x = x,
            y = y,
            station = i,
            knots = round(Int, 7 * hypot(u, v) + 3 + 4abs(noise(7i))),
            from = atan(-v, -u),
            cover = clamp(
                round(Int, 8 - hypot(x - low.x, y - low.y) / 1.2 + 2noise(11i)),
                0,
                8,
            ),
            temperature = round(Int, 12 + 1.2x - 0.8y + 2noise(13i)),
            pressure = pressure(x, y),
        )
    end for (i, (x0, y0)) in enumerate(
        (x, y) for x = -9.5:2:9.5 for
        y = -6.5:2:6.5 if hypot(x - low.x, y - low.y) > 1.3
    )
]

ink = colorant"#1f2933"
paper = colorant"#f7f4ec"

function feathers(knots, colour)
    knots = 5round(Int, knots / 5)
    pennants, rest = divrem(knots, 50)
    longs, rest = divrem(rest, 10)
    shapes, s = [], 1.0
    for _ = 1:pennants
        push!(
            shapes,
            visual(Poly, [(s, 0), (s - 0.16, 0), (s + 0.02, 0.32)]; color = colour),
        )
        s -= 0.2
    end
    for _ = 1:longs
        push!(shapes, visual(Lines, [s, s + 0.1], [0, 0.32]; color = colour))
        s -= 0.13
    end
    rest == 5 &&
        push!(shapes, visual(Lines, [s, s + 0.05], [0, 0.16]; color = colour))
    return shapes
end

function cloud(cover)
    ring = visual(CircleMark; r = 0.17, color = :white, strokecolor = ink, strokewidth = 1)
    cover == 0 && return ring
    cover == 8 && return ring + visual(CircleMark; r = 0.17, color = ink)
    return ring + visual(
        SectorMark;
        r = 0.17,
        from = π / 2 - 2π * cover / 8,
        to = π / 2,
        color = ink,
    )
end

struct StationModel
    knots::Float64
    from::Float64
    cover::Int
    temperature::Int
    pressure::Float64
    color::ColorChannel
end

function Grafico.visual(s::StationModel)
    barb =
        R(s.from) * sum(
            feathers(s.knots, s.color);
            init = visual(Lines, [0.17, 1.0], [0, 0]; color = s.color),
        )
    temp = visual(
        Makie.Text,
        -0.2,
        0.15;
        text = string(s.temperature),
        color = ink,
        fontsize = 9,
        align = (:right, :bottom),
    )
    pres = visual(
        Makie.Text,
        0.2,
        0.15;
        text = lpad(round(Int, 10s.pressure) % 1000, 3, '0'),
        color = colorant"#6b7280",
        fontsize = 9,
        align = (:left, :bottom),
    )
    return barb + cloud(s.cover) + temp + pres
end

cold(colour) = visual(Poly, [(-0.2, 0), (0.2, 0), (0, 0.34)]; color = colour)
warm(colour) = visual(SectorMark; r = 0.2, from = 0, to = π, color = colour)
function front(path, symbol, colour; gap = 1.1)
    line = visual(Lines, first.(path), last.(path); color = colour, linewidth = 3)
    lengths = cumsum([0; [hypot((path[i+1] .- path[i])...) for i = 1:(length(path)-1)]])
    marks = map(range(gap / 2, lengths[end] - gap / 2; step = gap)) do at
        i = searchsortedlast(lengths, at)
        (x1, y1), (x2, y2) = path[i], path[i+1]
        t = (at - lengths[i]) / (lengths[i+1] - lengths[i])
        T(x1 + t * (x2 - x1), y1 + t * (y2 - y1)) *
        R(atan(y2 - y1, x2 - x1)) *
        symbol(colour)
    end
    return line + sum(marks)
end

curve(f, ts) = [f(t) for t in ts]
coldfront = curve(t -> (low.x - 1.5t - 1.2t^2, low.y - 6.5t), range(0, 1; length = 60))
warmfront = curve(t -> (low.x + 7t, low.y - 1.5t - 1.5t^2), range(0, 1; length = 60))

grid = [
    (x = x, y = y, pressure = pressure(x, y)) for
    x in range(-11, 11; length = 160) for y in range(-8, 8; length = 120)
]

weather_map = @plot mapping() begin
    data(grid) *
    mapping(:x, :y, :pressure) *
    visual(Contour; levels = 984:4:1020, color = (:steelblue, 0.35), linewidth = 1, labels = true)
    front(coldfront, cold, colorant"#2563eb")
    front(warmfront, warm, colorant"#dc2626")
    visual(
        Makie.Text,
        low.x - 0.6,
        low.y + 0.6;
        text = "L",
        color = colorant"#dc2626",
        fontsize = 40,
        font = :bold,
        align = (:center, :center),
    )
    data(stations) *
    mapping(
        :x,
        :y;
        knots = :knots,
        from = :from,
        cover = :cover,
        temperature = :temperature,
        pressure = :pressure,
        color = :knots => "Wind (knots)",
    ) *
    visual(StationModel)
    Scales(
        color = cgrad([
            colorant"#3b82f6",
            colorant"#0d9488",
            colorant"#d97706",
            colorant"#b91c1c",
        ]),
    )
    Axes(aspect = DataAspect())
end

weather_map * Theme(
    size = (1000, 760),
    backgroundcolor = paper,
    Axis = (; blank..., backgroundcolor = paper),
)
#-
