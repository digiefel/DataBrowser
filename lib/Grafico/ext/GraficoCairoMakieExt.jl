"""
Draws the file of named states that `save("figure.svg", :name => plot, …)` writes, with CairoMakie's
own drawing code.
"""
module GraficoCairoMakieExt

using Grafico, CairoMakie
import Makie
using CairoMakie: Cairo
using PrecompileTools: @compile_workload

function Grafico._write_states(path, states; size)
    w, h = size
    io = IOBuffer()
    println(io, """<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" width="$w" height="$h" viewBox="0 0 $w $h">""")
    for (i, (state, plot)) in enumerate(states)
        fig = Makie.Figure(plot)
        Makie.resize!(fig.scene, w, h)
        Makie.update_state_before_display!(fig)
        # A browser that opens the file shows the first state.
        println(io, """<g data-state="$state"$(i == 1 ? "" : " display=\"none\"")>""")
        write_parts(io, fig, "s$i")
        println(io, "</g>")
    end
    println(io, "</svg>")
    write(path, take!(io))
    path
end

# Each part of `fig` as a group named after it, drawn as CairoMakie draws the whole figure: the
# backgrounds, then each plot that is shown, in the order of its z value, clipped to its scene.
function write_parts(io, fig, prefix)
    name_of = Grafico._part_names(fig)
    base = CairoMakie.Screen(fig.scene)
    taken = Dict{String,Int}()
    count = 0
    part(name, draw) = begin
        count += 1
        svg = fragment(draw, base, "$prefix-$count-")
        # A plot that draws nothing, such as an empty title, is left out.
        isempty(svg) && return
        # Two plots of one part, such as the points of two colors, take the names `line 1` and `line 1 2`.
        n = taken[name] = get(taken, name, 0) + 1
        println(io, """<g data-name="$(escape(n == 1 ? name : "$name $n"))">""", svg, "</g>")
    end
    part("background", screen -> CairoMakie.draw_background(screen, fig.scene))
    plots = Makie.collect_atomic_plots(fig.scene; is_atomic_plot = CairoMakie.is_cairomakie_atomic_plot_or_rasterized)
    for p in sort!(plots; by = Makie.zvalue2d)
        CairoMakie.check_parent_plots(q -> Makie.to_value(get(q, :visible, true)), p) || continue
        scene = Makie.parent_scene(p)
        scene.visible[] || continue
        part(name_of(p), screen -> begin
            CairoMakie.prepare_for_scene(screen, scene)
            CairoMakie.draw_plot(scene, screen, p)
        end)
    end
end

# What `draw(screen)` draws, as SVG elements without their document. Cairo numbers the ids of each
# document from 1, so `prefix` keeps the ids of the parts apart.
function fragment(draw, base, prefix)
    buffer = IOBuffer()
    screen = CairoMakie.Screen(base, buffer, CairoMakie.SVG)
    draw(screen)
    Cairo.finish(screen.surface)
    svg = String(take!(buffer))
    body = svg[findfirst(r"<svg[^>]*>", svg).stop+1:findlast("</svg>", svg).start-1]
    body = replace(body, r"id=\"([^\"]+)\"" => s"id=\"PREFIX\1\"", r"#([A-Za-z][\w\-]*)" => s"#PREFIX\1")
    strip(replace(body, "PREFIX" => prefix))
end

escape(s) = replace(s, "&" => "&amp;", "\"" => "&quot;", "<" => "&lt;")

## Draw the kinds of plot that a user meets first, so that CairoMakie's code for them is compiled.
@compile_workload begin
    rows = [(x = x, y = 2x + offset, chip = chip) for (chip, offset) in (("A", 1.0), ("B", 3.0)) for x in (1.0, 2.0, 3.0)]
    groups = data(rows) * mapping(:x => "X", :y; color = binned(:chip))
    colorbuffer(Figure(groups * visual(Scatter)))
    colorbuffer(Figure(groups * visual(Lines)))
    colorbuffer(Figure(data(rows) * mapping(:y) * visual(Hist; bins = 4)))
    colorbuffer(Figure(data(rows) * mapping(:x, :y; col = :chip) * visual(Lines)))
    colorbuffer(Figure(Graphic([groups * visual(Scatter) data(rows) * mapping(binned(:chip), :y) * apply(:y => sum) * visual(BarPlot)])))
    colorbuffer(Figure(data(rows) * mapping(binned(:chip), :y) * visual(BoxPlot)))
    colorbuffer(Figure(data(rows) * mapping(binned(:chip), :y) * visual(Violin)))
    colorbuffer(Figure(data(rows) * mapping(:y; color = binned(:chip)) * visual(Density)))
    colorbuffer(Figure(data(rows) * mapping(:x, binned(:chip), :y) * visual(Heatmap)))
    colorbuffer(Figure(data(rows) * mapping(:x, :y; color = :y) * visual(Scatter)))
end

end
