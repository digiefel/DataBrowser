# Regenerates README.md (and docs/readme/*) from docs/README.jl, and updates
# examples/gallery/README.md to index the split gallery scripts.
#
#     julia --project=docs docs/make_readme.jl

include("literate.jl")

write_page(
    joinpath(@__DIR__, "README.jl"),
    joinpath(root, "README.md"),
    joinpath(@__DIR__, "readme"),
    "docs/readme",
)

# Clean up legacy monolithic gallery images so the repo does not carry duplicates.
rm(joinpath(root, "examples", "gallery", "images"); force = true, recursive = true)

write(
    joinpath(root, "examples", "gallery", "README.md"),
    """
    # Grafico Gallery

    The gallery is split into self-contained [Literate.jl](https://github.com/fredrikekre/Literate.jl)
    pages under [`docs/gallery/`](../../docs/gallery/) and rendered with thumbnails on the
    [Grafico.jl documentation site](https://digiefel.github.io/Grafico/dev/gallery/).

    ## Core Recipes

    - [`distributions.jl`](../../docs/gallery/distributions.jl) — Histograms, densities, box plots, violins, difference annotations, and bar charts
    - [`relationships.jl`](../../docs/gallery/relationships.jl) — Grouped scatters, Loess smoothing, `Band` ribbons, dual y-axes, heatmaps, and dates
    - [`grouping.jl`](../../docs/gallery/grouping.jl) — `apply` summaries, error bars, proportions, geometric means, and rolling totals
    - [`scales_layout.jl`](../../docs/gallery/scales_layout.jl) — Palettes, separate legends, faceting, dashboards, callouts, insets, and theming
    - [`marks_shapes.jl`](../../docs/gallery/marks_shapes.jl) — Geometric marks, physical scale bars, mixed units, and row/group custom marks
    - [`motion_interactivity.jl`](../../docs/gallery/motion_interactivity.jl) — Observables, `Inspector`, `@manipulate`, motion plans, morphing, and SVG states

    ## Showcase

    - [`periodic_table.jl`](../../docs/gallery/showcase/periodic_table.jl) — Periodic Table to Ranked Bars
    - [`pulsar.jl`](../../docs/gallery/showcase/pulsar.jl) — Stacked Pulse Profiles
    - [`electric_field.jl`](../../docs/gallery/showcase/electric_field.jl) — Electric Field of Point Charges
    - [`weather_map.jl`](../../docs/gallery/showcase/weather_map.jl) — Synoptic Weather Map
    - [`focal_mechanisms.jl`](../../docs/gallery/showcase/focal_mechanisms.jl) — Earthquake Focal Mechanisms
    - [`feynman.jl`](../../docs/gallery/showcase/feynman.jl) — Feynman Diagram
    - [`climate_sparklines.jl`](../../docs/gallery/showcase/climate_sparklines.jl) — Seasonal Climate Sparklines
    - [`lorenz.jl`](../../docs/gallery/showcase/lorenz.jl) — Lorenz Attractor in 3D
    - [`antenna_pattern.jl`](../../docs/gallery/showcase/antenna_pattern.jl) — Antenna Array Beam Pattern
    - [`mondrian.jl`](../../docs/gallery/showcase/mondrian.jl) — Generative Mondrian
    - [`clifford.jl`](../../docs/gallery/showcase/clifford.jl) — Clifford Attractor (2M Points)
    """,
)
