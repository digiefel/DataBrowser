# A sketching tool. Each empty file `sketches/<name>.sketch` is a drawing, kept in
# `drawings/<name>.toml`, and its plot "Sketch" is the editor. The drawing has a file of its own, so
# that saving it does not make DataBrowser read the item again and draw a new figure.
# The code is in `sketch/Sketching.jl`.
using DataBrowser
include(joinpath(@__DIR__, "sketch", "Sketching.jl"))
using .Sketching

project = define_project("Empty"; sources=["sketches"])
register_item!(project, :sketch;
    detect=file -> endswith(file.filename, ".sketch"),
    read=file -> Sketching.open_sketch(joinpath(@__DIR__, "drawings", splitext(file.filename)[1] * ".toml")),
    label=(data, metadata) -> splitext(metadata[:filename])[1])
register_plot!(project, :sketch; label="Sketch",
    setup=(data, metadata) -> Sketching.Makie.Figure(; figure_padding=0),
    draw=(data, metadata, figure) -> Sketching.draw_editor!(first(data), figure))
