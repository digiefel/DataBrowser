using Test, CairoMakie, Grafico

_ann_linear_model(x; a = 1.0, b = 0.0) = a .* x .+ b

@testset "Annotation kinds, fit_label, insets, and inside legend" begin
    df = (x = [0.0, 1.0, 2.0, 3.0, 4.0], y = [1.1, 2.9, 5.2, 6.8, 9.1], z = [0.2, 0.4, 0.6, 0.8, 1.0])
    p = @plot data(df) * mapping(:x, :y) begin
        f = fit(_ann_linear_model, (a = 1.5, b = 0.5))
        visual(Scatter; color = :navy, markersize = 10)
        f * visual(Lines; color = :crimson, linewidth = 2)
        annotate(:fit_label, f; x = 0.05, y = 0.94, space = :relative, title = "Linear Fit")
        annotate(:text, "Note"; x = 2.0, y = 4.0)
        annotate(:arrow, "slope"; x = 0.5, y = 2.0, x2 = 1.5, y2 = 4.2, color = :darkgreen)
        annotate(:callout, "Peak"; x = 4.0, y = 9.1, tx = 2.8, ty = 8.4, color = :purple)
        annotate(:vspan, "Window"; xmin = 1.0, xmax = 2.5, color = (:gold, 0.25))
        annotate(:hspan; ymin = 2.0, ymax = 4.0, color = (:teal, 0.18))
        annotate(:rect, "ROI"; xmin = 2.6, xmax = 3.4, ymin = 6.0, ymax = 7.6)
        annotate(:hline, "Target"; y = 5.0, color = :gray40, linestyle = :dash)
        annotate(:vline; x = 3.0, color = :gray40, linestyle = :dot)
        inset(bbox = (0.58, 0.96, 0.12, 0.46), xlimits = (2.5, 4.2), ylimits = (6.0, 9.5))
        legend(position = :inside, halign = 0.1, valign = 0.2)
        layout(colgaps = 12)
    end

    @test p isa Grafico.Graphic
    @test length(p.annotations) == 9
    @test length(p.insets) == 1
    ## The plot computes the fit when it is drawn.
    drawn = Grafico.resolve(p, nothing)
    @test occursin("±", drawn.annotations[1].text)
    @test occursin("Linear Fit", drawn.annotations[1].text)

    s = spec(p)
    @test s isa Makie.GridLayoutSpec
    fig = figure(p)
    img = CairoMakie.colorbuffer(fig)
    @test size(img, 1) > 0 && size(img, 2) > 0
    # Main axis + zoom inset axis are both materialized in fig.content
    @test count(b -> b isa Axis, fig.content) == 2

    # Continuous color + colorbar modifier
    p_cb = data(df) * mapping(:x, :y; color = :z) * visual(Scatter) +
        colorbar(position = :bottom, label = "Metric")
    fig_cb = figure(p_cb)
    @test any(b -> b isa Colorbar && b.label[] == "Metric", fig_cb.content)
end

@testset "A fit label follows the input, and the code of the plot makes it again" begin
    xs = collect(range(0.0, 4.0; length = 21))
    d1 = (x = xs, y = 2.0 .* xs .+ 1.0)
    d2 = (x = xs, y = 5.0 .* xs .+ 3.0)

    decl = @plot mapping(:x, :y) begin
        f = fit(_ann_linear_model, (a = 1.0, b = 0.0))
        visual(Scatter; color = :royalblue)
        f * visual(Lines; color = :crimson)
        annotate(:fit_label, f; x = 0.06, y = 0.92, space = :relative, digits = 3)
        annotate(:callout, "Focus"; x = 2.0, y = 5.0, tx = 1.2, ty = 7.0)
    end
    label(input) = Grafico.resolve(decl, input).annotations[1].text
    @test label(d1) != label(d2)
    @test occursin("5", label(d2))

    input = Makie.Observable{Any}(d1)
    fig = figure(decl, input)
    img1 = copy(CairoMakie.colorbuffer(fig))
    input[] = d2
    @test copy(CairoMakie.colorbuffer(fig)) != img1

    edited = Grafico.add_inset(decl, inset(bbox = (0.55, 0.95, 0.15, 0.5), xlimits = (1.0, 2.5)))
    edited = Grafico.set_layout(edited, :colgaps, 16)
    code = repr(edited)
    @test occursin("annotate(:fit_label, f;", code)
    @test occursin("inset(", code)
    @test occursin("layout(colgaps = 16)", code)
    @test repr(eval(Meta.parse(code))) == code
end
