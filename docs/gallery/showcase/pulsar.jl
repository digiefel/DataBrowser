# # Stacked Pulse Profiles
#
# A ridgeline-style plot inspired by the CP 1919 pulsar profiles. It uses a custom group-level mark
# (`Pulse`) whose vector fields (`Vector{XChannel}`, `Vector{YChannel}`) receive all samples of a
# single pulse at once, drawing an opaque background polygon beneath each line so foreground profiles
# cleanly occlude those behind them.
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

times = range(-4, 4; length = 300)

function smooth(v; k = 4)
    window(i) = max(1, i - k):min(length(v), i + k)
    return [sum(v[window(i)]) / length(window(i)) for i in eachindex(v)]
end

function pulse(n)
    window = exp.(-(times ./ 1.5) .^ 4)
    drift = 0.06n
    subpulses = sum(
        h * exp.(
            -(
                (times .- (mod(c - drift + 2, 4) - 2 + 0.15noise(n * c))) ./
                0.24
            ) .^ 2,
        ) for (c, h) in (
            (-1.4, 1 + 2abs(noise(5n))),
            (-0.5, 1.5 + 3abs(noise(7n))),
            (0.4, 1 + 3abs(noise(11n))),
            (1.2, 2abs(noise(13n))),
        )
    )
    texture = 0.25smooth(abs.(noise.(1000n .+ (1:300)))) .+ 0.75
    return window .* (subpulses .+ 1) .* texture .+
           0.03smooth(abs.(noise.(3000n .+ (1:300))))
end

samples = [
    (; pulse = n, time = t, height = h) for n = 1:80 for
    (t, h) in zip(times, pulse(n))
]

struct Pulse
    x::Vector{XChannel}
    y::Vector{YChannel}
    color::ColorChannel
end

function Grafico.visual(p::Pulse)
    below = minimum(p.y) - 1
    outline = [collect(zip(p.x, p.y)); (last(p.x), below); (first(p.x), below)]
    return visual(Poly, outline; color = night) +
           visual(Lines, p.x, p.y; color = p.color, linewidth = 1.3)
end

pulses = @plot data(samples) begin
    mapping(
        :time,
        [:height, :pulse] => ((h, n) -> 1.4h - n);
        color = :pulse,
        group = :pulse,
    ) * visual(Pulse)
    Scales(color = [colorant"#bcd6ff", colorant"#f4f1ea", colorant"#ffd9a8"])
    Theme(Colorbar = (; show = false))
end

pulses * dark(size = (600, 760), Axis = blank)
#-
