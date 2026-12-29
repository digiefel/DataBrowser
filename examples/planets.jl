# Find planets around made-up stars, in the desktop application DataBrowserLive:
#
#     julia --project=examples --threads=auto examples/planets.jl
#
# A planet that passes in front of its star hides a part of its light, once in each orbit. The
# script makes up the brightness of 12 stars over 60 days, each with one planet. From these, the
# workspace finds how long each planet takes for one orbit, its period, and how large it is.
#
# The window shows the stars in a tree at the left, and three plots. Two of them show the stars
# selected in the tree: their brightness over time, and over one orbit of the planet. The third one
# shows the planets of all the stars.
#
# The script ends when the window closes. With `julia -i`, the REPL stays open on `workspace`.
using DataBrowser
# The functions that a client of the workspace calls, beside those of a project script.
using DataBrowser: wait_workspace_idle!, item_address, GraficoView, TreeView
using CSV
using DataFrames: DataFrame
using Grafico, Makie
using Random: Xoshiro
using Statistics: median

# The brightness of a star every 30 minutes, 1 on average: slow changes of the star, random noise,
# and a planet that hides a part of the star for `duration` days in each orbit. The edge of a star
# is darker than its middle, so the planet hides less light there.
function brightness(time, rng; period, radius, duration, start)
    spots = 0.004 .* sin.(2π .* time ./ (8 + 10rand(rng)) .+ 2π * rand(rng))
    ## Where the planet is: -1 and 1 are the two edges of the star.
    place = (mod.(time .- start .+ period / 2, period) .- period / 2) ./ (duration / 2)
    hidden = radius^2 .* max.(1 .- place .^ 2, 0) .^ 0.25
    return 1 .+ spots .- hidden .+ 0.0007 .* randn(rng, length(time))
end

# The radius of a planet is a share of the radius of its star, so it hides `radius^2` of the light.
stars = mkpath(joinpath(mktempdir(), "stars"))
rng = Xoshiro(7)
time = 0:1/48:60
for n in 1:12
    period = 1.5 + 8rand(rng)
    planet = (; period, radius=0.05 + 0.08rand(rng), duration=0.12 + 0.015period, start=period * rand(rng))
    CSV.write(joinpath(stars, "Star $(lpad(n, 2, '0')).csv"), (; time, brightness=brightness(time, rng; planet...)))
end

# The brightness without the slow changes: each value divided by the median of the day around it.
flatten(values) = [v / median(@view values[max(1, n - 24):min(end, n + 24)]) for (n, v) in enumerate(values)]

# The part of an orbit at each time, from 0 to 1.
phases(time, period) = mod.(time ./ period, 1)

# How clearly the planet shows for `period`. An orbit has parts of about 0.15 days, the time for
# which a planet hides its star. With the right period, the planet always hides the star in the same
# part, which is then dark in many points. With twice that period, only half as many points are dark.
function clarity(time, flat, period)
    parts = round(Int, period / 0.15)
    sums, counts = zeros(parts), zeros(Int, parts)
    for (t, value) in zip(time, flat)
        part = min(floor(Int, parts * mod(t / period, 1)) + 1, parts)
        sums[part] += 1 - value
        counts[part] += 1
    end
    return maximum(sums ./ sqrt.(max.(counts, 1)))
end
find_period(time, flat) = argmax(period -> clarity(time, flat, period), 1.2:0.002:10)

# The project saves nothing, so each run starts in the same way.
project = define_project("Planets"; sources=[stars], config=ProjectConfig(save=false))
register_item!(project, :star; eager=true,
    detect=file -> endswith(file.filename, ".csv"),
    read=file -> (data=DataFrame(CSV.File(file.filepath)), metadata=(; star=first(splitext(file.filename)))),
    process=function (data, metadata)
        data = DataFrame(; data.time, data.brightness, flat=flatten(data.brightness))
        phase = phases(data.time, find_period(data.time, data.flat))
        ## The planet passes in front of its star in the middle of the orbit, at 0.5. The phase is
        ## an angle, so its mean over the dark points does not depend on where the orbit starts.
        darkness = max.(1 .- data.flat .- 0.0015, 0)
        middle = angle(sum(darkness .* cis.(2π .* phase))) / 2π
        data.phase = mod.(phase .- middle .+ 0.5, 1)
        return data
    end,
    analyze=function (data, metadata)
        hidden = 1 - median(data.flat[abs.(data.phase .- 0.5).<0.005])
        return (; period=find_period(data.time, data.flat), radius=sqrt(max(hidden, 0)))
    end,
    label=(data, metadata) -> metadata[:star],
)

workspace = open_workspace(project)
wait_workspace_idle!(workspace)
all_stars = sort(filter(x -> endswith(x, ".csv"), keys(workspace.items)))

over_time = @plot mapping(:data.time => "Time (days)", :data.brightness => "Brightness"; color = binned(:star) => "Star") begin
    visual(Scatter; markersize = 4)
end
one_orbit = @plot mapping(:data.phase => "Part of the orbit", :data.flat => "Brightness"; color = binned(:star) => "Star") begin
    visual(Scatter; markersize = 5, alpha = 0.5)
end
planets = @plot mapping(:period => "Period (days)", :radius => "Radius of the planet / radius of the star") begin
    visual(Scatter; markersize = 14)
end
workspace.views["tree"] = TreeView(; expanded=[stars])
workspace["views/tree/state/selection"] = all_stars[1:2]
workspace.views["time"] = GraficoView(over_time)
workspace["views/time/input/items"] = "views/tree/output/selection"
workspace.views["orbit"] = GraficoView(one_orbit)
workspace["views/orbit/input/items"] = "views/tree/output/selection"
workspace.views["planets"] = GraficoView(planets)
workspace["views/planets/input/items"] = item_address.(all_stars)

# The names that the windows show.
workspace["views/tree/state/label"] = "Stars"
workspace["views/time/state/label"] = "Brightness over time"
workspace["views/orbit/state/label"] = "One orbit"
workspace["views/planets/state/label"] = "All planets"

# How the windows of DataBrowserLive, the desktop client, divide the screen. Each window has an id
# of its own, and `ratio` is the share of the first part of a split.
window(view) = (; id="w-$view", view)
split(direction, ratio, first, second) = (; split=direction, ratio, first, second)
workspace["clients/DataBrowserLive/layout"] = split("right", 0.16, window("tree"),
    split("down", 0.5, window("time"), split("right", 0.5, window("orbit"), window("planets"))))

browser = open_browser(workspace)
while !isinteractive() && isopen(browser)
    sleep(1)
end
