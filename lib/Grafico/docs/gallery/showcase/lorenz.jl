# # Lorenz Attractor in 3D
#
# Mapping three positional columns automatically creates a 3D axis (`Axis3`). Here two reactive
# `@lift` views drive a trailing path and marker along the trajectory while two projected layers
# draw shadows on the `z = 0` and `y = 32` planes.
#
#-
using Grafico, CairoMakie

images = get(ENV, "GRAFICO_README_IMAGES", pwd()) #hide

function lorenz(n; step = 0.003)
    x, y, z = 1.0, 1.0, 1.0
    return map(1:n) do _
        dx, dy, dz = 10(y - x), x * (28 - z) - y, x * y - 8 / 3 * z
        x, y, z = x + step * dx, y + step * dy, z + step * dz
        (; x, y, z, speed = sqrt(dx^2 + dy^2 + dz^2))
    end
end

states = lorenz(30_000)
speedcolours = cgrad(:plasma)[range(0, 0.85; length = 64)]
shadow = (; color = (:black, 0.08), linewidth = 0.5)

moment = Observable(301)
tail = @lift states[($moment-299):($moment)]
now = @lift states[($moment):($moment)]

attractor = @plot data(states) begin
    mapping(:x, :y, :z; color = :speed => "Speed") *
    visual(Lines; linewidth = 0.6, alpha = 0.35)
    mapping(:x, :y, :z => (z -> 0.0)) * visual(Lines; shadow...)
    mapping(:x, :y => (y -> 32.0), :z) * visual(Lines; shadow...)
    data(tail) *
    mapping(:x, :y, :z; color = :speed => "Speed") *
    visual(Lines; linewidth = 4)
    data(now) *
    mapping(:x, :y, :z; color = :speed => "Speed") *
    visual(Scatter; markersize = 18, strokecolor = :white, strokewidth = 2)
    Scales(color = speedcolours)
    Axes(Axis3; azimuth = 1.62π, elevation = 0.08π)
    Theme(size = (640, 520))
end

fig = Figure(attractor)
record(fig, joinpath(images, "lorenz.gif"), 1:240; framerate = 20) do frame
    moment[] = 301 + (frame - 1) * 30
end
nothing #hide
# ![Animated Lorenz trajectory with shadow projections](lorenz.gif)
#-
