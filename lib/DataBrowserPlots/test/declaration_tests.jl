@testsetup module DeclarationTests

using Test, DataBrowserPlots, Grafico, Makie

plotted(drawn, type) = [p for p in only(filter(c -> c isa Axis, drawn.content)).scene.plots if p isa type]

export Axes, Axis, Figure, Graphic, Hist, LineSegments, Lines, Makie, Menu, Observable, Scales, Scatter, Slider, Theme, Toggle, @invisible, @manipulate, @plot, apply, binned, content, data, dims, figure, mapping, plot, plotted, scale, series, spec, visual, ydims

end

@testitem "a line's positions replace the header's, and nothing removes a role of the header" setup=[DeclarationTests] begin
    rows = [(V=v, I=c == "a" ? v : 2v, I2=-v, Chip=c) for c in ("a", "b") for v in (0.0, 1.0)]
    plot = @plot data(rows) * mapping(:V, :I; color=binned(:Chip)) begin
        visual(Lines)
        mapping(:V, :I2; color=nothing) * visual(Scatter)
    end
    drawn = Figure(plot)
    @test length(plotted(drawn, Lines)) == 2
    @test last.(only(plotted(drawn, Scatter))[1][]) == [0.0, -1.0, 0.0, -1.0]
end

@testitem "item paths draw each trace and one peak per item" setup=[DeclarationTests] begin
    items = (device=["D1", "D2"], data=(V=[[0.0, 1.0], [0.0, 2.0]], I=[[0.0, 1.0], [0.0, 3.0]]))
    curves = @plot mapping(:data.V, :data.I; color=binned(:device)) * visual(Lines)
    @test [Tuple.(p[1][]) for p in plotted(Figure(curves, items), Lines)] ==
        [[(0.0, 0.0), (1.0, 1.0)], [(0.0, 0.0), (2.0, 3.0)]]

    peaks = @plot mapping(binned(:device), maximum(:data.I)) * visual(Scatter)
    @test last.(only(plotted(Figure(peaks, items), Scatter))[1][]) == [1.0, 3.0]

    both = @plot mapping(:data.V, :data.I) * visual(Lines) + mapping(last(:data.V), maximum(:data.I)) * visual(Scatter)
    @test Tuple.(only(plotted(Figure(both, items), Scatter))[1][]) == [(1.0, 1.0), (2.0, 3.0)]

    series = @plot mapping(; x=binned(:device), y=[maximum(:data.I), -maximum(:data.I)], marker=ydims()) * visual(Scatter)
    @test sort(last.(reduce(vcat, [p[1][] for p in plotted(Figure(series, items), Scatter)]))) == [-3.0, -1.0, 1.0, 3.0]
end

@testitem "@invisible keeps a line without drawing it" setup=[DeclarationTests] begin
    rows = [(V=v, I=v) for v in (0.0, 1.0)]
    plot = @plot data(rows) * mapping(:V, :I) begin
        visual(Lines)
        @invisible visual(Scatter)
    end
    drawn = Figure(plot)
    @test length(plotted(drawn, Lines)) == 1
    @test isempty(plotted(drawn, Scatter))
end

@testitem "a line leaves out a role of the header that its plot type cannot show" setup=[DeclarationTests] begin
    rows = (V=Float64[1:4;], I=[1.0, 3, 2, 4], P=Float64[1:4;])
    plot = @plot data(rows) * mapping(:V, :I; markersize=:P) begin
        visual(Scatter)
        visual(Lines)
    end
    drawn = Figure(plot)
    @test length(plotted(drawn, Scatter)) == 1
    @test length(plotted(drawn, Lines)) == 1
    # A role of the line's own mapping is not left out.
    @test_throws ArgumentError Figure(@plot data(rows) * mapping(:V, :I) begin
        mapping(; markersize=:P) * visual(Lines)
    end)
end

@testitem "the limits and the scale of an axis change the display and not the analyses" setup=[DeclarationTests] begin
    rows = (x=[1.0, 1, 2, 2], y=[1.0, 10, 2, 20])
    drawn = Figure(@plot data(rows) * mapping(:x, :y) begin
        mapping(; group=:x) * apply(:y => (y -> sum(y) / length(y))) * visual(Lines)
        Axes(y = (; scale = log10, limits = (1, 15)))
    end)
    @test last.(only(plotted(drawn, Lines))[1][]) ≈ [5.5, 11.0]
    @test only(filter(c -> c isa Axis, drawn.content)).yscale[] === log10
    # A function of the points moves the drawn values, after the analyses.
    swapped = Figure(@plot data(rows) * mapping(:x, :y) begin
        mapping(; group=:x) * apply(:y => (y -> sum(y) / length(y))) * visual(Lines)
        Axes((x, y) -> (y, x); x = (; label = "mean"))
    end)
    @test Tuple.(only(plotted(swapped, Lines))[1][]) == [(5.5, 1.0), (11.0, 2.0)]
    @test only(filter(c -> c isa Axis, swapped.content)).xlabel[] == "mean"
    # A `y` without `x` turns a histogram.
    @test only(plotted(Figure(@plot data(rows) * mapping(; y=:y) * visual(Hist)), Hist)).direction[] == :x
    # A theme line sets the look.
    themed = Figure(@plot data(rows) * mapping(:x, :y) begin
        visual(Scatter)
        Theme(Axis = (; xgridvisible = false))
    end)
    @test !only(filter(c -> c isa Axis, themed.content)).xgridvisible[]
end

@testitem "spec and Observable inputs update the figure in place" setup=[DeclarationTests] begin
    items_obs = Observable((device=["D1"], data=(V=[[0.0, 1.0]], I=[[0.0, 2.0]])))
    curves = @plot mapping(:data.V, :data.I; color=binned(:device)) * visual(Lines)
    @test spec(curves, items_obs[]) isa Makie.GridLayoutSpec
    drawn = Figure(curves, items_obs)
    @test length(plotted(drawn, Lines)) == 1
    items_obs[] = (device=["D1", "D2"], data=(V=[[0.0, 1.0], [0.0, 2.0]], I=[[0.0, 2.0], [0.0, 4.0]]))
    @test length(plotted(drawn, Lines)) == 2
end

@testitem "non-macro syntax, figure composition, and @manipulate" setup=[DeclarationTests] begin
    rows = [(V=v, I=c == "a" ? v : 2v, Chip=c) for c in ("a", "b") for v in (1.0, 2.0)]

    # Non-macro algebraic composition with scales, axes and a theme
    alg = data(rows) * mapping(:V, :I; color=binned(:Chip)) * (visual(Scatter) + visual(Lines)) *
          Scales(color=(; palette=[:red, :blue])) *
          Axes(y=(; scale=log10)) *
          Theme(Legend=(; merge=true), Axis=(; xgridvisible=false))
    drawn_alg = Figure(alg)
    @test length(plotted(drawn_alg, Scatter)) == 2
    @test length(plotted(drawn_alg, Lines)) == 2
    @test only(filter(c -> c isa Axis, drawn_alg.content)).yscale[] === log10

    # A color for each chip on LineSegments
    seg_plot = data(rows) * mapping(:V, :I; color=binned(:Chip)) * visual(LineSegments)
    @test length(plotted(Figure(seg_plot), LineSegments)) == 2

    # A grid of plots, as Julia writes a matrix
    p1 = data(rows) * mapping(:V, :I) * visual(Scatter)
    p2 = data(rows) * mapping(:V, :I) * visual(Lines)
    composed = Graphic([Graphic([p1 p2]); p1])
    @test composed isa Graphic
    @test spec(composed) isa Makie.GridLayoutSpec
    fig_comp = Figure(composed)
    @test count(c -> c isa Axis, fig_comp.content) == 3

    # @manipulate reactive controls
    mfig = @manipulate for scale_factor in 1.0:1.0:3.0, show_pts in (true, false), kind in [:a, :b]
        pts = [(x=x, y=scale_factor * x) for x in (1.0, 2.0)]
        base = data(pts) * mapping(:x, :y) * visual(Lines)
        show_pts ? base + data(pts) * mapping(:x, :y) * visual(Scatter) : base
    end
    @test mfig isa Figure
    @test any(c -> c isa Slider, mfig.content)
    @test any(c -> c isa Toggle, mfig.content)
    @test any(c -> c isa Menu, mfig.content)
end
