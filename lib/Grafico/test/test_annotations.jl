using Test, CairoMakie, Grafico

# Straight line through `(x, y)` by least squares, returning endpoints plus slope/intercept.
function _ann_line_fit(x, y)
    mx, my = sum(x) / length(x), sum(y) / length(y)
    a = sum((x .- mx) .* (y .- my)) / sum(abs2, x .- mx)
    b = my - a * mx
    ends = [minimum(x), maximum(x)]
    return (; x = ends, y = a .* ends .+ b, a, b)
end

_axes_of(fig) = [b for b in fig.content if b isa Axis]
_placed_of(ax) = [p for p in ax.scene.plots if p isa Grafico.PlacedMark]

@testset "annotate() kinds, Callout, LabelBox, insets, and inside legend" begin
    df = (x = [0.0, 1.0, 2.0, 3.0, 4.0], y = [1.1, 2.9, 5.2, 6.8, 9.1], z = [0.2, 0.4, 0.6, 0.8, 1.0])
    p = @plot data(df) * mapping(:x, :y) begin
        f = apply([:x, :y] => _ann_line_fit)
        annotate(VSpan, 1.0, 2.5; color = (:gold, 0.25))
        annotate(HSpan, 2.0, 4.0; color = (:teal, 0.18))
        annotate(HLines, 5.0; color = :gray40, linestyle = :dash)
        annotate(VLines, 3.0; color = :gray40, linestyle = :dot)
        annotate(ABLines, 0.5, 1.5; color = :gray60, linestyle = :dashdot)
        visual(Scatter; color = :navy, markersize = 10)
        f * visual(Lines; color = :crimson, linewidth = 2)
        annotate(LabelBox, f; x = relative(0.05), y = relative(0.94), title = "Linear Fit")
        annotate(Makie.Text, 2.0, 4.0; text = "Note")
        annotate(Arrows2D, 0.5, 2.0, 1.0, 2.2; color = :darkgreen)
        annotate(Callout, 4.0, 9.1; text = "Peak", tx = 2.8, ty = 8.4, color = :purple)
        annotate(Poly, [(2.6, 6.0), (3.4, 6.0), (3.4, 7.6), (2.6, 7.6)]; color = (:steelblue, 0.15))
        annotate(Lines, [0.0, 1.0], [1.0, 3.0]; color = :black)
        annotate(Scatter, [1.0, 2.0], [3.0, 5.0]; color = :orange)
        annotate(CircleMark; x = 2.0, y = 5.0, r = 0.25, color = (:crimson, 0.2))
        annotate(RectMark; x = 3.0, y = 7.0, w = 0.5, h = 0.5, color = (:teal, 0.2))
        inset(bbox = (0.58, 0.96, 0.12, 0.46), xlimits = (2.5, 4.2), ylimits = (6.0, 9.5))
        Theme(Legend = (; position = :inside, halign = 0.1, valign = 0.2))
        Layout(colgaps = 12)
    end

    @test p isa Grafico.Graphic
    @test length(p.insets) == 1

    s = spec(p)
    @test s isa Makie.GridLayoutSpec
    fig = figure(p)
    img = CairoMakie.colorbuffer(fig)
    @test size(img, 1) > 0 && size(img, 2) > 0
    @test length(_axes_of(fig)) == 2

    # Continuous color + Theme(Colorbar = ...) modifier
    p_cb = data(df) * mapping(:x, :y; color = :z) * visual(Scatter) *
        Theme(Colorbar = (; position = :bottom, label = "Metric"))
    fig_cb = figure(p_cb)
    @test any(b -> b isa Colorbar && b.label[] == "Metric", fig_cb.content)
end

@testset "annotate() defaults: no autolimits, no legend, no header inheritance, inspectable = false" begin
    df = (x = [1.0, 2.0, 3.0, 4.0, 5.0], y = [101.0, 102.0, 103.0, 104.0, 105.0], grp = ["a", "a", "b", "b", "b"])
    p_plain = data(df) * mapping(:x, :y; color = binned(:grp)) * visual(Scatter)
    p_ann = @plot data(df) * mapping(:x, :y; color = binned(:grp)) begin
        visual(Scatter)
        annotate(HLines, 0.0; color = :gray40, linestyle = :dash)
        annotate(VSpan, 10.0, 12.0; color = (:gold, 0.2))
        annotate(Makie.Text, 50.0, 200.0; text = "Far away")
    end

    fig_plain = figure(p_plain)
    fig_ann = figure(p_ann)
    ax_plain = only(_axes_of(fig_plain))
    ax_ann = only(_axes_of(fig_ann))

    # Data limits unchanged when autolimits = false (default)
    @test ax_ann.finallimits[] == ax_plain.finallimits[]

    # Annotations are excluded from legends and tooltips by default
    leg = only(b for b in fig_ann.content if b isa Legend)
    @test length(only(leg.entrygroups[])[2]) == 2
    pms = _placed_of(ax_ann)
    @test length(pms) == 3
    @test all(pm -> !pm.inspectable[], pms)
    @test all(pm -> !pm.autolimits[], pms)

    # Opt-in autolimits = true expands limits
    p_auto = p_plain + annotate(HLines, 0.0; autolimits = true)
    fig_auto = figure(p_auto)
    ax_auto = only(_axes_of(fig_auto))
    @test ax_auto.finallimits[].origin[2] < 10.0

    # plot * annotate(...) and @invisible annotate(...) work
    p_mul = p_plain * annotate(VLines, 3.0; linestyle = :dot)
    @test length(_placed_of(only(_axes_of(figure(p_mul))))) == 1

    p_inv = @plot data(df) * mapping(:x, :y) begin
        visual(Scatter)
        @invisible annotate(HLines, 103.0)
    end
    @test isempty(_placed_of(only(_axes_of(figure(p_inv)))))
end

@testset "Mixed units, result-driven Callout/LabelBox, facets, reactivity, and repr" begin
    trees = [
        (species = s, height = h, site = site) for (s, h, site) in (
            ("birch", 10.0, "north"), ("birch", 12.0, "south"),
            ("oak", 14.0, "north"), ("oak", 16.0, "south"),
            ("pine", 20.0, "north"), ("pine", 26.0, "south"),
        )
    ]
    cat_ann = @plot data(trees) * mapping(binned(:species), :height) begin
        visual(BoxPlot)
        annotate(VLines, scaled("oak"); linestyle = :dash)
        annotate(VSpan, scaled("oak") + 0.1, scaled("pine") - 0.1; color = (:gold, 0.15))
    end
    @test length(_placed_of(only(_axes_of(figure(cat_ann))))) == 2

    # Result-driven Callout + LabelBox + Observable reactivity + faceting
    xs = collect(range(0.0, 4.0; length = 21))
    d1 = (x = xs, y = 2.0 .* xs .+ 1.0)
    d2 = (x = xs, y = 5.0 .* xs .+ 3.0)

    decl = @plot mapping(:x, :y) begin
        f = apply([:x, :y] => _ann_line_fit)
        visual(Scatter; color = :royalblue)
        f * visual(Lines; color = :crimson)
        annotate(LabelBox, f; x = relative(0.06), y = relative(0.92), digits = 3)
        peak = apply([:x, :y] => (x, y) -> (; x = x[argmax(y)], y = maximum(y)))
        annotate(Callout, peak.x, peak.y; text = "Peak: $(round(peak.y; digits = 1))", offset = (pixels(-50), pixels(-10)))
        annotate(Makie.Text, peak.x, peak.y + pixels(8); text = "max")
    end

    input = Makie.Observable{Any}(d1)
    fig = figure(decl, input)
    img1 = copy(CairoMakie.colorbuffer(fig))
    input[] = d2
    @test copy(CairoMakie.colorbuffer(fig)) != img1

    # Faceted LabelBox renders one summary box per facet
    facet_df = [
        (x = x, y = s == "A" ? 2x + 1 : -x + 5, grp = s) for s in ("A", "B") for x in 0.0:1.0:4.0
    ]
    p_facet = @plot data(facet_df) * mapping(:x, :y; col = :grp) begin
        visual(Scatter)
        f = apply([:x, :y] => _ann_line_fit)
        f * visual(Lines)
        annotate(LabelBox, f; x = relative(0.05), y = relative(0.92))
    end
    fig_f = figure(p_facet)
    @test length(_axes_of(fig_f)) == 2
    @test all(ax -> length(_placed_of(ax)) >= 1, _axes_of(fig_f))

    # Code round-trip with annotate, inset, and Layout
    edited = Grafico.add_inset(decl, inset(bbox = (0.55, 0.95, 0.15, 0.5), xlimits = (1.0, 2.5)))
    edited = Grafico.set_layout(edited, :colgaps, 16)
    code = repr(edited)
    @test occursin("annotate(LabelBox, f;", code)
    @test occursin("annotate(Callout, peak.x, peak.y;", code)
    @test occursin("inset(", code)
    @test occursin("Layout(colgaps = 16)", code)
    @test repr(eval(Meta.parse(code))) == code
end
