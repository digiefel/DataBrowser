# # Seasonal Climate Sparklines
#
# Embeds a miniature monthly temperature curve at each city's `(latitude, mean temperature)`
# position using a group-level custom mark (`Year`). Because the first field of `Year` is a vector,
# Grafico passes all twelve months of each city at once.
#
#-
using Grafico, CairoMakie

cities = [
    ("Yakutsk", 62.0, -8.8, 30.0),
    ("Reykjavik", 64.1, 5.0, 5.5),
    ("Moscow", 55.8, 5.8, 13.0),
    ("London", 51.5, 11.3, 6.5),
    ("Ulaanbaatar", 47.9, -0.4, 21.0),
    ("Rome", 41.9, 15.7, 8.5),
    ("Delhi", 28.6, 25.0, 9.0),
    ("Singapore", 1.3, 27.5, 0.8),
    ("Nairobi", -1.3, 19.0, 1.5),
    ("Lima", -12.0, 19.5, 3.0),
    ("Johannesburg", -26.2, 16.0, 5.0),
    ("Sydney", -33.9, 18.0, 4.5),
    ("Ushuaia", -54.8, 6.0, 4.5),
]

climate = [
    (;
        city,
        latitude,
        mean,
        month = m,
        temperature = mean - sign(latitude) * swing * cos(2π * (m - 1) / 12),
        hemisphere = latitude > 0 ? "North" : "South",
    ) for (city, latitude, mean, swing) in cities for m = 1:12
]

struct Year
    x::Vector{XChannel}
    y::Vector{YChannel}
    month::Vector{Int}
    temperature::Vector{Float64}
    city::Vector{String}
    color::ColorChannel
end

function Grafico.visual(year::Year)
    x0, y0 = first(year.x), first(year.y)
    curve = visual(
        Lines,
        x0 .+ 0.7 .* (year.month .- 6.5),
        y0 .+ 0.2 .* (year.temperature .- y0);
        color = year.color,
        linewidth = 2,
    )
    place = visual(CircleMark; x = x0, y = y0, r = pixels(2.5), color = year.color)
    bottom = y0 + 0.2(minimum(year.temperature) - y0)
    name = visual(
        Makie.Text,
        x0,
        bottom - 0.5;
        text = first(year.city),
        align = (:center, :top),
        fontsize = 10,
        color = :gray35,
    )
    return curve + place + name
end

@plot data(climate) begin
    mapping(
        :latitude => "Latitude (°)",
        :mean => "Annual mean temperature (°C)";
        month = :month,
        temperature = :temperature,
        city = :city,
        color = binned(:hemisphere) => "Hemisphere",
        group = :city,
    ) * visual(Year)
    Scales(color = ["#c2410c", "#0369a1"])
    Theme(size = (720, 520))
end
#-
