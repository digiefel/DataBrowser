# Builds the Grafico.jl documentation website with Documenter.jl and Literate.jl.
#
#     julia --project=docs docs/make.jl
#
# Generated files live in docs/src and docs/build (both git-ignored). On GitHub Actions,
# .github/workflows/docs.yml runs this script and deploys docs/build to the gh-pages branch.

include("literate.jl")
using Documenter, Grafico

const src = joinpath(@__DIR__, "src")
const prettyurls = get(ENV, "CI", nothing) == "true"

rm(src; force = true, recursive = true)
mkpath(joinpath(src, "assets"))
mkpath(joinpath(src, "reference"))
mkpath(joinpath(src, "gallery", "showcase"))

# Static assets
cp(joinpath(@__DIR__, "assets", "gallery.css"), joinpath(src, "assets", "gallery.css"); force = true)

# Reference pages
const reference_pages = [
    "Overview" => "reference/index.md",
    "Layers & @plot" => "reference/layers.md",
    "Grouping & Transforms" => "reference/transforms.md",
    "Axes, Scales, Layout & Theme" => "reference/settings.md",
    "Shapes, Marks & Units" => "reference/marks.md",
    "Rendering, Export & Editing" => "reference/rendering.md",
    "Motion & Morphing" => "reference/motion.md",
    "Low-Level API" => "reference/lowlevel.md",
]
for (_, rel) in reference_pages
    cp(joinpath(@__DIR__, rel), joinpath(src, rel); force = true)
end

# Home page (same source as README.md)
write_page(
    joinpath(@__DIR__, "README.jl"),
    joinpath(src, "index.md"),
    joinpath(src, "readme"),
    "readme";
    replacements = [
        "(docs/readme/" => "(readme/",
        "(examples/gallery/README.md)" => "(gallery/index.md)",
        "for every option and keyword argument, see the API reference." =>
            "for every option and keyword argument, see the [API reference](reference/index.md).",
        "(examples/states.jl)" => "(https://github.com/digiefel/Grafico/blob/main/examples/states.jl)",
        "(LICENSE.AlgebraOfGraphics)" => "(https://github.com/digiefel/Grafico/blob/main/LICENSE.AlgebraOfGraphics)",
    ],
)

# Gallery pages
const core_recipes = [
    (
        slug = "distributions",
        title = "Distributions & Comparisons",
        desc = "Histograms, densities, box plots, violins, difference annotations, and bar charts.",
        thumb = :first_png,
        dark = false,
    ),
    (
        slug = "relationships",
        title = "Relationships & Trends",
        desc = "Grouped scatters, Loess smoothing, Band ribbons, dual y-axes, heatmaps, and dates.",
        thumb = :pick_3,
        dark = false,
    ),
    (
        slug = "grouping",
        title = "Grouping & Data Transforms",
        desc = "apply summaries, error bars, proportions, geometric means, and rolling totals.",
        thumb = :first_png,
        dark = false,
    ),
    (
        slug = "scales_layout",
        title = "Scales, Axes, Annotations & Layout",
        desc = "Palettes, separate legends, faceting, dashboards, callouts, insets, and theming.",
        thumb = :pick_7,
        dark = false,
    ),
    (
        slug = "marks_shapes",
        title = "Shapes, Units & Custom Marks",
        desc = "Geometric marks, physical scale bars, mixed units, and row/group custom marks.",
        thumb = :pick_3,
        dark = false,
    ),
    (
        slug = "motion_interactivity",
        title = "Interactivity, Animation & Export",
        desc = "Observables, Inspector, @manipulate, motion plans, morphing, and SVG states.",
        thumb = :first_gif,
        dark = false,
    ),
]

const showcases = [
    (
        slug = "periodic_table",
        title = "Periodic Table to Ranked Bars",
        desc = "Whole-chart morphing between a periodic table layout and ranked melting points.",
        dark = true,
    ),
    (
        slug = "pulsar",
        title = "Stacked Pulse Profiles",
        desc = "Group-level custom mark drawing occluded ridgeline profiles.",
        dark = true,
    ),
    (
        slug = "electric_field",
        title = "Electric Field of Point Charges",
        desc = "Contourf potential, field lines, pixel arrowheads, and composite glyphs.",
        dark = true,
    ),
    (
        slug = "weather_map",
        title = "Synoptic Weather Map",
        desc = "Composite station model mark with wind barbs, cloud sectors, and contours.",
        dark = false,
    ),
    (
        slug = "focal_mechanisms",
        title = "Earthquake Focal Mechanisms",
        desc = "BeachBall mark with SizeChannel, ColorChannel, and pixel sizing.",
        dark = false,
    ),
    (
        slug = "feynman",
        title = "Feynman Diagram",
        desc = "Coordinate-free propagator mark dispatching by particle type.",
        dark = false,
    ),
    (
        slug = "climate_sparklines",
        title = "Seasonal Climate Sparklines",
        desc = "Embedded miniature annual curves positioned at latitude and mean temperature.",
        dark = false,
    ),
    (
        slug = "lorenz",
        title = "Lorenz Attractor in 3D",
        desc = "Animated Axis3 trajectory with reactive tail and plane projections.",
        dark = false,
    ),
    (
        slug = "antenna_pattern",
        title = "Antenna Array Beam Pattern",
        desc = "Polar radiation patterns using Axes(PolarAxis; ...) and a dark theme.",
        dark = true,
    ),
    (
        slug = "mondrian",
        title = "Generative Mondrian",
        desc = "Recursive Rect2f subdivision with literal verbatim colors.",
        dark = false,
    ),
    (
        slug = "clifford",
        title = "Clifford Attractor (2M Points)",
        desc = "High-density pixel binning rendered with Makie.DataShader.",
        dark = true,
    ),
]

function choose_thumb(result, rule::Symbol)
    if rule === :first_gif && !isempty(result.gifs)
        return first(result.gifs)
    elseif rule === :last_png && !isempty(result.pngs)
        return last(result.pngs)
    elseif rule === :pick_3 && length(result.pngs) >= 3
        return result.pngs[3]
    elseif rule === :pick_7 && length(result.pngs) >= 7
        return result.pngs[7]
    elseif !isempty(result.gifs)
        return first(result.gifs)
    elseif !isempty(result.pngs)
        return first(result.pngs)
    end
    return nothing
end

# Sort PNG filenames numerically by their trailing `-N.png` index so `:pick_3` selects the 3rd plot.
png_order(file) = (m = match(r"-(\d+)\.png$", file); m === nothing ? 0 : parse(Int, m[1]))

function card_html(href, img_src, title, desc; dark = false)
    cls = dark ? "gallery-thumb dark-thumb" : "gallery-thumb"
    return """
    <a class="gallery-card" href="$href">
      <div class="$cls"><img src="$img_src" alt="$title" loading="lazy"></div>
      <div class="gallery-meta">
        <div class="gallery-title">$title</div>
        <div class="gallery-desc">$desc</div>
      </div>
    </a>
    """
end

page_href(rel_no_ext) = prettyurls ? "../$rel_no_ext/" : "../$rel_no_ext.html"
index_href(rel_no_ext) = prettyurls ? "$rel_no_ext/" : "$rel_no_ext.html"

recipe_cards = String[]
for r in core_recipes
    source = joinpath(@__DIR__, "gallery", "$(r.slug).jl")
    page = joinpath(src, "gallery", "$(r.slug).md")
    img_dir = joinpath(src, "gallery", "images", r.slug)
    res = write_page(source, page, img_dir, "images/$(r.slug)")
    res_sorted = (; pngs = sort(res.pngs; by = png_order), gifs = res.gifs)
    thumb = choose_thumb(res_sorted, r.thumb)
    img_src = thumb === nothing ? "" : "images/$(r.slug)/$thumb"
    push!(recipe_cards, card_html(index_href(r.slug), img_src, r.title, r.desc; dark = r.dark))
end

showcase_cards = String[]
for s in showcases
    source = joinpath(@__DIR__, "gallery", "showcase", "$(s.slug).jl")
    page = joinpath(src, "gallery", "showcase", "$(s.slug).md")
    img_dir = joinpath(src, "gallery", "images", s.slug)
    res = write_page(source, page, img_dir, "../images/$(s.slug)")
    res_sorted = (; pngs = sort(res.pngs; by = png_order), gifs = res.gifs)
    thumb = choose_thumb(res_sorted, !isempty(res.gifs) ? :first_gif : :last_png)
    img_src = thumb === nothing ? "" : "images/$(s.slug)/$thumb"
    push!(showcase_cards, card_html(index_href("showcase/$(s.slug)"), img_src, s.title, s.desc; dark = s.dark))
end

write(
    joinpath(src, "gallery", "index.md"),
    """
    # Gallery

    Self-contained, runnable examples organized by task and technique. Core recipes focus on
    day-to-day workflows; showcase pages combine multiple features into complete visualizations.

    ## Core Recipes

    ```@raw html
    <div class="gallery-grid">
    $(join(recipe_cards, "\n"))
    </div>
    ```

    ## Showcase

    ```@raw html
    <div class="gallery-grid">
    $(join(showcase_cards, "\n"))
    </div>
    ```
    """,
)

DocMeta.setdocmeta!(Grafico, :DocTestSetup, :(using Grafico); recursive = true)

makedocs(;
    sitename = "Grafico.jl",
    modules = [Grafico],
    pages = [
        "Home" => "index.md",
        "Gallery" => [
            "Overview" => "gallery/index.md",
            "Core Recipes" => [r.title => "gallery/$(r.slug).md" for r in core_recipes],
            "Showcase" => [s.title => "gallery/showcase/$(s.slug).md" for s in showcases],
        ],
        "Reference" => reference_pages,
    ],
    format = Documenter.HTML(;
        prettyurls,
        assets = ["assets/gallery.css"],
        size_threshold = nothing,
    ),
    checkdocs = :exports,
    warnonly = [:doctest, :missing_docs, :cross_references],
)

deploydocs(; repo = "github.com/digiefel/Grafico.git", devbranch = "main", push_preview = false)
