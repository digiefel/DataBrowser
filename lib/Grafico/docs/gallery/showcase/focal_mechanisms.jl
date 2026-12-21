# # Earthquake Focal Mechanisms
#
# Plots synthetic subduction-zone earthquakes as custom `BeachBall` marks. Typing `size::SizeChannel`
# and `color::ColorChannel` routes magnitude and depth through Grafico's scales automatically, while
# `pixels(...)` keeps every glyph a consistent screen size when zooming the map.
#
#-
using Grafico, CairoMakie
using LinearAlgebra: cross, dot, normalize

noise(i) = sin(12.9898i) * 43758.5453 % 1

trench(lat) = 143.6 + 0.35(lat - 38)
kilometres(lat) = 111cos(deg2rad(lat))

function quake(i)
    lat = 35 + 7abs(noise(3i))
    magnitude = round(5 + 2.4abs(noise(17i))^2; digits = 1)
    kind = (:thrust, :thrust, :thrust, :outer, :slab)[mod1(i, 5)]
    depth, dip, rake =
        kind === :thrust ?
        (10 + 45abs(noise(5i)), 15 + 10abs(noise(7i)), 90 + 15noise(13i)) :
        kind === :outer ?
        (5 + 20abs(noise(5i)), 50 + 10noise(7i), -90 + 15noise(13i)) :
        (60 + 120abs(noise(5i)), 60 + 15noise(7i), -90 + 40noise(13i))
    lon =
        kind === :outer ? trench(lat) + 0.3 + 0.8abs(noise(19i)) :
        trench(lat) - depth / tand(kind === :thrust ? 18 : 30) / kilometres(lat)
    return (; lon, lat, depth, magnitude, strike = 195 + 10noise(11i), dip, rake)
end

quakes = [quake(i) for i = 1:70]

function onto_disk(r)
    ρ = sin(acos(clamp(r[3], -1, 1)) / 2) / sin(π / 4) / 2
    a = atan(r[2], r[1])
    return (ρ * sin(a), ρ * cos(a))
end

function quadrants(strike, dip, rake; n = 40)
    s = [cosd(strike), sind(strike), 0]
    v = [-sind(strike) * cosd(dip), cosd(strike) * cosd(dip), sind(dip)]
    normal = -cross(s, v)
    slip = cosd(rake) * s - sind(rake) * v
    null = cross(normal, slip)
    null[3] < 0 && (null = -null)
    planes = map((normal, slip)) do m
        h = normalize(cross(m, [0, 0, 1]))
        w = normalize(cross(m, h))
        return w[3] < 0 ? (h, -w) : (h, w)
    end
    on(k, t) = cos(t) * planes[k][1] + sin(t) * planes[k][2]
    meet = [mod(atan(dot(null, w), dot(null, h)), π) for (h, w) in planes]
    rim = sort([
        (mod(atan(e[2], e[1]), 2π), k, t) for
        (k, (h, _)) in enumerate(planes) for (t, e) in ((0.0, h), (π, -h))
    ])
    shaded = Vector{Vector{NTuple{2,Float64}}}()
    for i = 1:4
        (a1, k1, t1), (a2, k2, t2) = rim[i], rim[mod1(i + 1, 4)]
        a2 < a1 && (a2 += 2π)
        middle = [cos((a1 + a2) / 2), sin((a1 + a2) / 2), 0.05]
        dot(normal, middle) * dot(slip, middle) > 0 || continue
        push!(
            shaded,
            [
                [onto_disk(on(k1, t)) for t in range(meet[k1], t1; length = n)];
                [(sin(a) / 2, cos(a) / 2) for a in range(a1, a2; length = n)];
                [onto_disk(on(k2, t)) for t in range(t2, meet[k2]; length = n)]
            ],
        )
    end
    return shaded
end

struct BeachBall
    strike::Float64
    dip::Float64
    rake::Float64
    size::SizeChannel
    color::ColorChannel
end

function Grafico.visual(b::BeachBall)
    disc = visual(
        CircleMark;
        r = pixels(b.size / 2),
        color = :white,
        strokecolor = (:black, 0.6),
        strokewidth = 0.8,
    )
    parts = [
        visual(
            Poly,
            [(pixels(b.size * u), pixels(b.size * v)) for (u, v) in part];
            color = b.color,
        ) for part in quadrants(b.strike, b.dip, b.rake)
    ]
    return disc + sum(parts)
end

@plot data(quakes) begin
    mapping(
        :lon => "Longitude (°E)",
        :lat => "Latitude (°N)";
        strike = :strike,
        dip = :dip,
        rake = :rake,
        size = :magnitude => "Magnitude",
        color = :depth => "Depth (km)",
    ) * visual(BeachBall)
    visual(Lines, trench.(34:43), 34:43; color = :gray50, linestyle = :dash)
    Scales(size = (10, 30), color = :batlow)
    Theme(size = (640, 700))
end
#-
