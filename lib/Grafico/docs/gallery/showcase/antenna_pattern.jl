# # Antenna Array Beam Pattern
#
# Uses `Axes(PolarAxis; rlimits = (-40, 0), radius_at_origin = -40)` to plot normalized radiation
# patterns in decibels on a polar grid, styled with a dark `PolarAxis` theme.
#
#-
using Grafico, CairoMakie

night = colorant"#0b0f19"
dark(; settings...) = merge(
    Theme(; settings...),
    Theme(
        backgroundcolor = night,
        textcolor = colorant"#cbd5e1",
        Legend = (; backgroundcolor = night, framevisible = false),
    ),
)

function gain(θ, n)
    ψ = π * cos(θ)
    share = abs(sin(n * ψ / 2) / (n * sin(ψ / 2)))
    return max(20log10(share), -40)
end

pattern = [
    (angle = θ, gain = gain(θ, n), antennas = n) for n in (2, 4, 8) for
    θ in range(0, 2π; length = 721)
]

beams = @plot data(pattern) *
      mapping(:angle, :gain; color = binned(:antennas) => "Antennas") begin
    visual(Lines; linewidth = 1.6)
    Axes(PolarAxis; rlimits = (-40, 0), radius_at_origin = -40)
    Scales(color = ["#63e6be", "#4dabf7", "#f783ac"])
end

beams * dark(
    size = (640, 560),
    PolarAxis = (;
        backgroundcolor = night,
        spinecolor = (:white, 0.25),
        rgridcolor = (:white, 0.1),
        thetagridcolor = (:white, 0.1),
    ),
)
#-
