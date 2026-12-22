using Test, CairoMakie, Grafico
import GeoInterface

axes_of(fig) = filter(x -> x isa Axis,fig.content)
function plots_of(fig,T)
    found=Any[]
    function visit(p)
        p isa T && push!(found,p)
        foreach(visit,p.plots)
    end
    for axis in axes_of(fig), p in axis.scene.plots
        visit(p)
    end
    found
end

@testset "A plot that follows an Observable takes its theme when the figure is built" begin
    rows = Observable((x = [1., 2.], y = [1., 2.], z = [1., 2.]))
    plot = @plot data(rows) begin
        mapping(:x, :y, :z) * visual(Lines)
        Theme(size = (321, 234), Axis3 = (; azimuth = 0.3))
    end
    @test plot isa Observable
    fig = figure(plot)
    @test size(fig.scene) == (321, 234)
    @test only(filter(block -> block isa Axis3, fig.content)).azimuth[] == 0.3
end

@testset "Observable data and mappings" begin
    rows=Observable((x=[1.,2.,3.],y=[2.,4.,6.],z=[3.,6.,9.]))
    selected=Observable(:y)
    colour=Observable(:red)
    declaration=data(rows)*mapping(:x,selected)*visual(Lines;color=colour)
    @test declaration isa Observable
    @test spec(declaration) isa Makie.GridLayoutSpec
    fig=figure(declaration)
    axis=only(axes_of(fig))
    line=only(plots_of(fig,Lines))
    @test last.(line[1][]) ≈ [2,4,6]
    colour[]=:blue
    @test line.color[] == RGBAf(0,0,1,1)
    rows[]=(x=[1.,2.,3.],y=[4.,8.,12.],z=[5.,10.,15.])
    @test only(axes_of(fig)) === axis
    @test only(plots_of(fig,Lines)) === line
    @test last.(line[1][]) ≈ [4,8,12]
    selected[]=:z
    @test last.(only(plots_of(fig,Lines))[1][]) ≈ [5,10,15]
    colour[]=:green
    @test only(plots_of(fig,Lines)).color[] == Makie.to_color(:green)

    column=Observable([1.,3.,2.])
    fig=figure(data((x=[1.,2.,3.],y=column))*mapping(:x,:y)*visual(Scatter))
    points=only(plots_of(fig,Scatter))
    column[]=[2.,6.,4.]
    @test last.(points[1][]) ≈ [2,6,4]

    transform=Observable{Function}(identity)
    fig=figure(data((x=[1.,2.],y=[2.,3.]))*mapping(:x,:y=>transform)*visual(Lines))
    transform[]=x->x^2
    @test last.(only(plots_of(fig,Lines))[1][]) ≈ [4,9]
end

@testset "@plot keeps Observable sources" begin
    rows=Observable((x=[1.,2.],y=[2.,3.]))
    declaration=@plot data(rows)*mapping(:x,:y) begin
        visual(Lines)
        visual(Scatter)
    end
    fig=figure(declaration)
    rows[]=(x=[1.,2.],y=[5.,8.])
    @test last.(only(plots_of(fig,Lines))[1][]) ≈ [5,8]
    @test last.(only(plots_of(fig,Scatter))[1][]) ≈ [5,8]
end

@testset "Appearance and coordinate changes preserve scientific work" begin
    calls=Ref(0)
    counted=transformation(p->(calls[]+=1;p))
    colour=Observable(:red)
    window=Observable((0.,4.))
    graph=data((x=[1.,2.,3.],y=[2.,3.,4.]))*mapping(:x,:y)*counted*visual(Lines;color=colour)
    graph=graph*Axes(x=(;limits=window))
    fig=figure(graph|graph)
    before=calls[]
    original=plots_of(fig,Lines)
    window[]=(.5,2.5)
    colour[]=:blue
    @test calls[] == before
    @test plots_of(fig,Lines) == original
    @test all(p->p.color[]==RGBAf(0,0,1,1),original)
    @test all(ax->ax.limits[][1]==(.5,2.5),axes_of(fig))
    @test size(colorbuffer(fig),1)>0
end

@testset "Reactive children and empty grid cells" begin
    rows=(x=[1.,2.],y=[2.,3.])
    base=data(rows)*mapping(:x,:y)*visual(Lines)
    calls=Ref(0)
    sibling=data(rows)*mapping(:x,:y)*transformation(p->(calls[]+=1;p))*visual(Scatter)
    child=Observable{Any}(base)
    fig=figure([base child; nothing sibling])
    @test length(axes_of(fig)) == 3
    initial=calls[]
    child[]=data((x=[1.,2.],y=[7.,9.]))*mapping(:x,:y)*visual(Lines)
    @test any(p->last.(p[1][])≈[7,9],plots_of(fig,Lines))
    @test calls[] == initial
    child[]=nothing
    @test length(axes_of(fig)) == 2
    @test calls[] == initial
    child[]=base
    @test length(axes_of(fig)) == 3
    @test calls[] == initial
    dynamic=Observable(rows)
    child[]=data(dynamic)*mapping(:x,:y)*visual(Lines)
    GC.gc()
    dynamic[]=(x=[1.,2.],y=[11.,13.])
    @test any(p->last.(p[1][])≈[11,13],plots_of(fig,Lines))
    child[]=base
    dynamic[]=(x=[1.,2.],y=[21.,23.])
    @test !any(p->last.(p[1][])≈[21,23],plots_of(fig,Lines))
    @test calls[] == initial

    live=Observable(base)
    @test length(axes_of(figure(live|base))) == 2
    @test length(axes_of(figure(live/base))) == 2
    @test length(axes_of(figure([base live; live base]))) == 4
    @test length(axes_of(figure(nothing|base))) == 1
    @test length(axes_of(figure(base/nothing))) == 1
    @test_throws ArgumentError figure([1 2;3 4])
    @test hcat(Observable(1),Observable(2)) isa Matrix
    @test vcat(Observable(1),Observable(2)) isa Vector
end

@testset "Existing author syntax with reactive data" begin
    rows=Observable((x=[1.,1.,2.,2.],y=[1.,3.,2.,4.]))
    declaration=@plot data(rows)*mapping(:x,:y;group=:x) begin
        result=apply(:y=>sum)
        result*visual(Scatter)
    end
    fig=figure(declaration)
    @test only(plots_of(fig,Scatter))[1][] ≈ Point2d[(1.,4.),(2.,6.)]
    rows[]=(x=[1.,1.,2.,2.],y=[2.,6.,4.,8.])
    @test only(plots_of(fig,Scatter))[1][] ≈ Point2d[(1.,8.),(2.,12.)]

    ## The straight line through the points by least squares, at the first and the last x.
    function line_fit(x,y)
        mx,my=sum(x)/length(x),sum(y)/length(y)
        a=sum((x.-mx).*(y.-my))/sum(abs2,x.-mx)
        ends=[first(x),last(x)]
        (; x=ends, y=a.*(ends.-mx).+my)
    end
    measurements=Observable((x=[1.,2.,3.,4.],y=[3.,5.,7.,9.]))
    fitted=@plot data(measurements)*mapping(:x,:y) begin
        result=apply([:x,:y]=>line_fit)
        mapping(result.x,result.y)*visual(Lines)
    end
    fig=figure(fitted)
    @test first(only(plots_of(fig,Lines))[1][]) ≈ Point2d(1,3)
    measurements[]=(x=[1.,2.,3.,4.],y=[4.,7.,10.,13.])
    @test last(only(plots_of(fig,Lines))[1][]) ≈ Point2d(4,13)

    fig=figure(data(rows)*mapping(:x,:y)*(visual(Lines)+visual(Scatter)))
    rows[]=(x=[1.,1.,2.,2.],y=[3.,9.,6.,12.])
    @test last.(only(plots_of(fig,Lines))[1][]) ≈ [3,9,6,12]
    @test last.(only(plots_of(fig,Scatter))[1][]) ≈ [3,9,6,12]
end

@testset "Live coordinates survive other panel changes" begin
    rows=(x=[1.,2.,3.],y=[2.,3.,4.])
    window=Observable((0.,4.))
    sibling=data(rows)*mapping(:x,:y)*visual(Lines)*Axes(x=(limits=window,))
    child=Observable{Any}(data(rows)*mapping(:x,:y)*visual(Scatter))
    fig=figure(child|sibling)
    axis=axes_of(fig)[2]
    line=only(plots_of(fig,Lines))
    window[]=(.5,2.5)
    child[]=nothing
    child[]=data(rows)*mapping(:x,:y)*visual(Scatter)
    @test axis in axes_of(fig)
    @test axis.limits[][1] == (.5,2.5)
    @test only(plots_of(fig,Lines)) === line
    @test length(axes_of(figure(sibling|Observable{Any}(nothing)))) == 1
    @test length(axes_of(figure(Observable{Any}(nothing)/sibling))) == 1

    empty=figure([nothing sibling];figure_kw=(size=(800,400),))
    colorbuffer(empty)
    viewport=only(axes_of(empty)).scene.viewport[]
    @test viewport.origin[1] > 400
end

@testset "Native palette indices survive compilation" begin
    rows = Observable((x = [1., 2., 3.], y = [2., 3., 4.]))
    opacity = Observable(1.0)
    graph = data(rows) * mapping(:x, :y) * visual(Lines; color = Cycled(2), alpha = opacity)
    palette = [Makie.to_color(:red), Makie.to_color(:green), Makie.to_color(:blue)]
    fig = Makie.with_theme(palette = (color = palette,)) do
        figure(graph)
    end
    line = only(plots_of(fig, Lines))
    @test line.color[] == palette[2]
    @test size(colorbuffer(fig), 1) > 0
    rows[] = (x = [1., 2., 3.], y = [4., 5., 6.])
    @test only(plots_of(fig, Lines)) === line
    @test line.color[] == palette[2]
    opacity[] = 0.5
    @test line.alpha[] == 0.5

    index = Observable(Cycled(1))
    live = figure(data(rows) * mapping(:x, :y) * visual(Lines; color = index))
    native_palette = Makie.to_value(Makie.current_default_theme().palette.color)
    native_line = only(plots_of(live, Lines))
    @test native_line.color[] == native_palette[1]
    index[] = Cycled(3)
    @test native_line.color[] == native_palette[3]
    @test size(colorbuffer(live), 1) > 0

    flexible_color = Observable{Any}(:red)
    flexible = figure(data(rows) * mapping(:x, :y) * visual(Lines; color = flexible_color))
    flexible_color[] = Cycled(2)
    @test only(plots_of(flexible, Lines)).color[] == native_palette[2]

    styled = figure(data((x = [1., 2.], y = [2., 3.])) * mapping(:x, :y) *
        visual(Lines; cycle = [:color, :linestyle], color = Cycled(2)))
    @test only(plots_of(styled, Lines)).cycle[] !== nothing
end

@testset "Bars coloured by their own categories have a legend" begin
    rows = [(chip = c, I = v) for c in ("A", "B") for v in (1.0, 2.0)]
    fig = figure(data(rows) * mapping(binned(:chip), :I; color = binned(:chip)) * apply(:I => sum) * visual(BarPlot))
    legend = only(filter(block -> block isa Legend, fig.content))
    @test length(only(legend.entrygroups[])[2]) == 2
end

@testset "A second y with a function and a title" begin
    rows = (x = [1.0, 2.0], I = [1.0, 2.0])
    two = @plot data(rows) * mapping(; x = :x, y = :I => "I", y2 = (:I => v -> 10v) => "10 I", color = ydims()) begin
        visual(Lines)
    end
    @test sort([maximum(last.(line[1][])) for line in plots_of(figure(two), Lines)]) ≈ [2.0, 20.0]
    scaled = @plot data(rows) * mapping(; x = :x, y = :I, y2 = :I => v -> 10v) begin
        visual(Lines)
        Axes(y2 = (; scale = log10))
    end
    @test sort([axis.yaxisposition[] for axis in axes_of(figure(scaled))]) == [:left, :right]
end

@testset "Marks with units drawn per row have a legend" begin
    rows = (x = [1.0, 2.0], y = [1.0, 2.0], group = ["a", "b"])
    fig = figure(data(rows) * mapping(:x, :y; color = binned(:group)) * visual(CircleMark; r = Grafico.pixels(10)))
    legend = only(filter(block -> block isa Legend, fig.content))
    @test length(only(legend.entrygroups[])[2]) == 2
end

@testset "Marks drawn per row take colours from a continuous scale" begin
    rows = (x = [1.0, 2.0], y = [1.0, 2.0], v = [0.0, 1.0])
    fig = figure(data(rows) * mapping(:x, :y; color = :v) * visual(CircleMark; r = Grafico.pixels(10)))
    ## One plot draws both disks, with a colour for each.
    disks = only(only(plots_of(fig, Grafico.PlacedMark)).plots)
    @test length(disks.color[]) == 2 && disks.color[][1] != disks.color[][2]
    @test count(block -> block isa Colorbar, fig.content) == 1
end

@testset "A morph ends on a palette index" begin
    x = collect(0.0:0.5:3.0)
    palette = [:navy, :teal, :plum, :tomato]
    fig = figure(data((; x, y = x)) * mapping(:x, :y) * visual(Lines); figure_kw = (palette = (color = palette,),))
    target = data((; x, y = 2x)) * mapping(:x, :y) * visual(Lines; color = Cycled(4))
    Grafico.seek!(Grafico.plan(to(fig => target; duration = 1)), 1)
    @test only(plots_of(fig, Lines)).color[] == Makie.to_color(:tomato)
    @test size(colorbuffer(fig), 1) > 0
end

@testset "Axes chooses the axis type and accepts axis attributes" begin
    rows = (angle = [0.0, 1.0, 2.0], radius = [1.0, 2.0, 3.0])
    graph = data(rows) * mapping(:angle, :radius) * visual(Lines)
    polar = only(filter(block -> block isa PolarAxis, figure(graph * Axes(PolarAxis; rlimits = (0, 4), direction = -1)).content))
    @test polar.rlimits[] == (0, 4) && polar.direction[] == -1
    macro_form = @plot data(rows) * mapping(:angle, :radius) begin
        visual(Lines)
        Axes(PolarAxis; theta_0 = π / 2)
    end
    @test only(filter(block -> block isa PolarAxis, figure(macro_form).content)).theta_0[] ≈ π / 2
    @test occursin("Axes(PolarAxis; theta_0", sprint(show, macro_form))
    turned = data((x = [1., 2.], y = [1., 2.], z = [1., 2.])) * mapping(:x, :y, :z) * visual(Scatter) * Axes(Axis3; azimuth = 1.0)
    @test only(filter(block -> block isa Axis3, figure(turned).content)).azimuth[] == 1.0
    ## Valid PolarAxis attributes such as rgridcolor are accepted; wrong-axis attributes fail.
    @test Makie.to_color(only(filter(block -> block isa PolarAxis, figure(graph * Axes(PolarAxis; rgridcolor = :grey)).content)).rgridcolor[]) == Makie.to_color(:grey)
    @test_throws ArgumentError Axes(Axis; azimuth = 1.0)
    @test_throws ArgumentError figure(graph * Axes(PolarAxis) * Axes(Axis3))
    ## `Axes(Axis)` is the default axis, with its limits, title, and labels.
    flat = only(filter(block -> block isa Axis, figure(graph * Axes(Axis; title = "Signal", x = (; label = "Time", limits = (-1, 5)))).content))
    @test flat.limits[][1] == (-1, 5)
    @test flat.title[] == "Signal"
    @test flat.xlabel[] == "Time"
    @test_throws ArgumentError Axes(x = (; bogus = 1))
end

@testset "Scales, Theme, Layout, and composed legend merging" begin
    rows = [(month = m, temp = base + m, rain = 10.0 * m, city = c)
            for (c, base) in (("Oslo", 5.0), ("Rome", 15.0), ("Lima", 18.0)) for m in 1:3]
    ## Scales rejects axis and facet roles.
    @test_throws ArgumentError Scales(x = (; label = "X"))
    @test_throws ArgumentError Scales(y2 = (; label = "Y2"))
    @test_throws ArgumentError Scales(wrap = (; cols = 2))

    ## Unified Scales shorthand for discrete colors, continuous colormaps, and size ranges.
    p_cat = data(rows) * mapping(:month, :temp; color = binned(:city)) * visual(Scatter) *
        Scales(color = [:seagreen, :darkorange, :purple]) *
        Theme(Legend = (; position = :bottom))
    fig_cat = figure(p_cat)
    @test length(filter(b -> b isa Legend, fig_cat.content)) == 1

    ## Continuous colormap symbol sampled cleanly for binned categorical color.
    p_vir = data(rows) * mapping(:month, :temp; color = binned(:city)) * visual(Scatter) *
        Scales(color = :viridis)
    pts_vir = plots_of(figure(p_vir), Scatter)
    @test length(unique(Makie.to_color(p.color[]) for p in pts_vir)) == 3

    ## Continuous color with `palette` and `range` and `title`, plus `size` range shorthand.
    p_cont = data(rows) * mapping(:month, :temp; color = :rain, markersize = :rain) * visual(Scatter) *
        Scales(color = (; palette = :batlow, range = (0, 50), title = "Rain"), size = (8, 24))
    fig_cont = figure(p_cont)
    cb = only(filter(b -> b isa Colorbar, fig_cont.content))
    @test cb.label[] == "Rain"
    @test Tuple(cb.limits[]) == (0, 50)

    ## Scale entry label template inside @plot round-trips cleanly through repr.
    templated = @plot data(rows) * mapping(:month, :temp; color = binned(:city)) begin
        visual(Scatter)
        Scales(color = (; title = "City", labels = "City: $(:city)"))
    end
    leg_t = only(filter(b -> b isa Legend, figure(templated).content))
    @test only(leg_t.entrygroups[])[1] == "City"
    @test all(e -> startswith(e.label[], "City: "), only(leg_t.entrygroups[])[2])
    @test occursin("Scales(color = (; title = \"City\", labels = ", repr(templated))

    ## Theme(Axis = (; yscale = log10)) informs apply, and Axes overrides Theme.
    log_plot = @plot data((x = [1, 1], y = [10.0, 1000.0])) * mapping(:x, :y) begin
        g = apply(scaled(:y) => (v -> sum(v) / length(v)))
        Theme(Axis = (; yscale = log10))
    end
    @test results(log_plot).g.y[1] ≈ 100.0
    overridden = log_plot * Axes(y = (; scale = identity))
    @test results(overridden).g.y[1] ≈ 505.0

    ## Layout handles facet wrap options cleanly.
    faceted = data(rows) * mapping(:month, :temp; wrap = :city) * visual(Lines) * Layout(cols = 3)
    @test length(axes_of(figure(faceted))) == 3

    ## ComposedFigure merges repeated legends when opted in via Theme(Legend = (; merge = true)).
    p1 = data(rows) * mapping(:month, :temp; color = binned(:city)) * visual(Lines)
    p2 = data(rows) * mapping(:month, :rain; color = binned(:city)) * visual(Lines)
    p3 = data(rows) * mapping(binned(:city), :rain; color = binned(:city)) * apply(:rain => sum) * visual(BarPlot)
    unmerged = figure((p1 | p2) / p3)
    @test count(b -> b isa Legend, unmerged.content) == 3
    merged = figure(((p1 | p2) / p3) * Theme(Legend = (; merge = true, position = :bottom)))
    @test count(b -> b isa Legend, merged.content) == 1
    leg_m = only(filter(b -> b isa Legend, merged.content))
    @test length(only(leg_m.entrygroups[])[2]) == 3

    ## Multiple Themes deep-merge rather than overwriting each other.
    th_merged = figure(p1 * Theme(Legend = (; position = :bottom)) * Theme(Legend = (; framevisible = false)))
    @test only(filter(b -> b isa Legend, th_merged.content)).framevisible[] == false
end

@testset "Native Date ticks, tickformat, and colliding axis labels" begin
    using Dates: Dates, Date, Day, Month
    dates = Date(2025, 1, 1):Day(14):Date(2025, 12, 31)
    ts = [(date = d, demand = float(i)) for (i, d) in enumerate(dates)]
    q_ticks = Date(2025, 1, 1):Month(3):Date(2025, 10, 1)

    function tick_labels(plt)
        ax = only(axes_of(figure(plt)))
        lims = ax.finallimits[]
        _, lbls = Makie.get_ticks(ax.xticks[], ax.xscale[], ax.xtickformat[], lims.origin[1], lims.origin[1] + lims.widths[1])
        return lbls
    end

    base = data(ts) * mapping(:date => "Date", :demand => "Load") * visual(Lines)
    ## Custom Date range + format string.
    @test tick_labels(base * Axes(x = (; ticks = q_ticks, tickformat = "u yyyy"))) == ["Jan 2025", "Apr 2025", "Jul 2025", "Oct 2025"]
    ## Custom Date range + scalar formatter callback.
    @test tick_labels(base * Axes(x = (; ticks = q_ticks, tickformat = d -> Dates.format(d, "u")))) == ["Jan", "Apr", "Jul", "Oct"]
    ## Automatic ticks + custom format string.
    @test all(l -> occursin("202", l), tick_labels(base * Axes(x = (; tickformat = "u yyyy"))))
    ## Date limits work directly in Axes.
    ax_lim = only(axes_of(figure(base * Axes(x = (; limits = (Date(2025, 1, 1), Date(2025, 6, 30)))))))
    @test ax_lim.limits[][1][1] == Grafico.datetime2float(Date(2025, 1, 1))

    ## Colliding labels across layers produce an empty axis label unless overridden by Axes.
    ribbon = [(x = x, y = x, lo = x - 1.0, hi = x + 1.0) for x in 1.0:4.0]
    p_collide = @plot data(ribbon) * mapping(:x => "Time") begin
        mapping(lower = :lo, upper = :hi) * visual(Band)
        mapping(y = :y) * visual(Lines)
    end
    @test only(axes_of(figure(p_collide))).ylabel[] == ""
    @test only(axes_of(figure(p_collide * Axes(y = (; label = "Response"))))).ylabel[] == "Response"

    ## A @plot header's labels are authoritative over sub-line column names, and Axes overrides them.
    trows = [(diameter = Float64(d), height = 2.0d, species = s) for s in ("oak", "pine") for d in (5, 15, 25)]
    spread(h) = (; height = sum(h) / length(h), sd = 1.0)
    p_hdr = @plot data(trows) * mapping(
        :diameter => "Diameter (cm)",
        :height => "Height (m)";
        color = binned(:species) => "Species",
    ) begin
        visual(Scatter; alpha = 0.3)
        s = mapping(binned(:diameter, 0:10:30), :height) * apply(:height => spread)
        s * visual(Scatter)
        mapping(s.diameter, s.height, s.sd) * visual(Errorbars)
    end
    fig_hdr = figure(p_hdr)
    ax_hdr = only(axes_of(fig_hdr))
    @test ax_hdr.xlabel[] == "Diameter (cm)"
    @test ax_hdr.ylabel[] == "Height (m)"
    @test only(only(filter(b -> b isa Legend, fig_hdr.content)).entrygroups[])[1] == "Species"
    @test only(axes_of(figure(p_hdr * Axes(x = (; label = "Custom X"))))).xlabel[] == "Custom X"
end

@testset "The weights role reaches visual(Hist)" begin
    rows = (current = [0., 1., 2., 3.], weight = [1., 2., 4., 8.])
    edges = [0., 1., 2., 3.5]
    plain = data(rows) * mapping(:current) * visual(Hist; bins = edges)
    @test last.(only(plots_of(figure(plain), Hist)).points[])[1:3] == [1, 1, 2]
    weighted = data(rows) * mapping(:current; weights = :weight) * visual(Hist; bins = edges)
    @test last.(only(plots_of(figure(weighted), Hist)).points[])[1:3] == [1, 2, 12]
end

include("test_motion.jl")
include("test_derive.jl")
include("test_morph.jl")

@testset "Y-series selectors survive reactive macro inputs" begin
    rows = Observable((x = [0., 1., 2.], a = [1., 2., 3.], b = [4., 5., 6.]))
    graph = @plot data(rows) * mapping(; x = :x, y = :a, y2 = :b, color = ydims()) begin
        visual(Lines)
    end
    fig = figure(graph)
    lines = plots_of(fig, Lines)
    @test length(lines) == 2
    @test [last.(line[1][]) for line in lines] == [[1., 2., 3.], [4., 5., 6.]]
    rows[] = (x = [0., 1., 2.], a = [3., 6., 9.], b = [2., 4., 8.])
    @test plots_of(fig, Lines) == lines
    @test [last.(line[1][]) for line in lines] == [[3., 6., 9.], [2., 4., 8.]]
end

include("test_plotmarks.jl")


include("test_annotations.jl")
include("test_apply.jl")
include("test_arguments.jl")
include("test_bins.jl")
include("test_shapes.jl")
include("test_editing.jl")

@testset "A plot takes its items from data(items) and displays as its figure" begin
    items = (plant = ["basil", "mint"], data = (day = [[0, 7], [0, 7]], height = [[2.0, 5.5], [3.0, 7.0]]))
    growth = @plot mapping(:data.day, :data.height; color = binned(:plant)) begin
        visual(Scatter)
        visual(Lines)
    end
    png = MIME"image/png"()
    @test !showable(png, growth)
    @test !showable(png, visual(Lines))
    bound = data(items) * growth
    @test showable(png, bound)
    @test length(plots_of(figure(bound), Lines)) == 2
    @test !isempty(sprint(show, png, bound))
    @test showable(png, data((x = [1, 2], y = [3, 4])) * mapping(:x, :y) * visual(Lines))
end

@testset "Settings multiply a plot in any order" begin
    graph = data((x = [1., 2.], y = [2., 3.])) * mapping(:x, :y) * visual(Lines)
    limits(plot) = only(axes_of(figure(plot))).finallimits[]
    a = graph * Axes(x = (limits = (0., 4.),)) * Theme(Legend = (; position = :bottom))
    b = Theme(Legend = (; position = :bottom)) * (Axes(x = (limits = (0., 4.),)) * graph)
    @test limits(a) == limits(b)
    @test first(limits(a).origin) == 0
end

# A name of `Main` used by plot code, such as a function of the project.
grafico_code_scale(v) = 10v
const grafico_code_x = 1

@testset "evaluate_code takes from Main only the names that the code does not give a value" begin
    @test Grafico.evaluate_code("grafico_code_scale(2)") == 20
    # Names that the code defines stay its own, and leave those of `Main` as they are.
    @test Grafico.evaluate_code("grafico_code_x(v) = 2v\ngrafico_code_x(3)") == 6
    @test Grafico.evaluate_code("grafico_code_scale(v, w) = v + w\ngrafico_code_scale(1, 2)") == 3
    @test length(methods(grafico_code_scale)) == 1
    @test Grafico.evaluate_code("[grafico_code_x for grafico_code_x in 1:3]") == [1, 2, 3]
    @test Grafico.evaluate_code("let grafico_code_x = 5; grafico_code_x end") == 5
end

@testset "a plot without lines gives itself again through its code, also with settings" begin
    for code in ("@plot mapping(:a, :b) begin end", "@plot mapping(:a, :b) begin\n    nothing\n    Theme(fontsize = 20)\nend")
        plot = Grafico.evaluate_code(code)
        @test isempty(plot.lines)
        @test repr(Grafico.evaluate_code(repr(plot))) == repr(plot)
    end
    # A block of settings alone draws the header.
    @test length(Grafico.evaluate_code("@plot mapping(:a, :b) begin\n    Theme(fontsize = 20)\nend").lines) == 1
end

@testset "Facet spanning labels, legend placement, and wrap empty cells" begin
    rows = [
        (x = Float64(i), y = Float64(i + (s == "pine" ? 5 : 0)), species = s, site = site)
        for site in ("north", "south") for s in ("birch", "oak", "pine") for i in 1:4
    ]

    ## Column facets with bottom legend and singlexlabel:
    ## - Legend spans both columns (1:2) in row 2
    ## - Spanning xlabel Label is added and per-axis xlabels are hidden
    ## - Axes above the bottom legend do NOT get Protrusion(0) (which would collide with the legend)
    p_col = data(rows) *
        mapping(:x => "Diameter (cm)", :y => "Height (m)"; color = binned(:species) => "Species", col = :site) *
        visual(Scatter) *
        Layout(linkxaxes = :all, linkyaxes = :all, singlexlabel = true) *
        Theme(Legend = (; position = :bottom))
    sp_col = spec(p_col)
    leg_pos = only([pos for (pos, child) in sp_col.content if child isa Makie.BlockSpec && child.type === :Legend])
    @test leg_pos[1] == 2:2 && leg_pos[2] == 1:2
    ax_specs = [child for (_, child) in sp_col.content if child isa Makie.BlockSpec && child.type === :Axis]
    @test length(ax_specs) == 2
    @test all(ax -> get(ax.kwargs, :xlabelvisible, true) === false, ax_specs)
    @test all(ax -> !haskey(ax.kwargs, :alignmode), ax_specs)
    fig_col = figure(p_col)
    xlabels = [b for b in fig_col.content if b isa Label && b.text[] == "Diameter (cm)"]
    @test length(xlabels) == 1
    @test xlabels[1].padding[][4] > 0

    ## Top and left legend positions shift cells cleanly (including spanning labels).
    sp_top = spec(p_col * Theme(Legend = (; position = :top)))
    @test only([pos for (pos, c) in sp_top.content if c isa Makie.BlockSpec && c.type === :Legend])[1:2] == (1:1, 1:2)
    @test length(axes_of(figure(p_col * Theme(Legend = (; position = :top))))) == 2
    @test length(axes_of(figure(p_col * Theme(Legend = (; position = :left))))) == 2

    ## Row facets with singleylabel and left legend:
    p_row = data(rows) *
        mapping(:x => "Diameter (cm)", :y => "Height (m)"; color = binned(:species) => "Species", row = :site) *
        visual(Scatter) *
        Layout(linkxaxes = :all, linkyaxes = :all, singleylabel = true) *
        Theme(Legend = (; position = :left))
    sp_row = spec(p_row)
    @test only([pos for (pos, c) in sp_row.content if c isa Makie.BlockSpec && c.type === :Legend])[1:2] == (1:2, 1:1)
    fig_row = figure(p_row)
    ylabels = [b for b in fig_row.content if b isa Label && b.text[] == "Height (m)"]
    @test length(ylabels) == 1
    @test ylabels[1].padding[][2] > 0

    ## Wrapped facets omit empty trailing cells and keep Protrusion(0) only next to an empty panel cell.
    p_wrap = data(rows) *
        mapping(:x => "Diameter (cm)", :y => "Height (m)"; color = binned(:site) => "Site", wrap = :species) *
        visual(Scatter) *
        Layout(cols = 2, singlexlabel = true, singleylabel = true) *
        Theme(Legend = (; position = :bottom))
    fig_wrap = figure(p_wrap)
    @test length(axes_of(fig_wrap)) == 3
    @test any(b -> b isa Label && b.text[] == "Diameter (cm)", fig_wrap.content)
    @test any(b -> b isa Label && b.text[] == "Height (m)", fig_wrap.content)

    ## Grid-cell Legend position = (2, 2) in empty wrap hole: centered, tellwidth/tellheight false, clears Protrusion(0) above.
    p_hole = data(rows) *
        mapping(:x => "Diameter (cm)", :y => "Height (m)"; color = binned(:site) => "Site", wrap = :species) *
        visual(Scatter) *
        Layout(cols = 2, singlexlabel = true, singleylabel = true) *
        Theme(Legend = (; position = (2, 2)))
    sp_hole = spec(p_hole)
    leg_hole_pos, leg_hole = only([(pos, c) for (pos, c) in sp_hole.content if c isa Makie.BlockSpec && c.type === :Legend])
    @test leg_hole_pos[1:2] == (2:2, 2:2)
    @test leg_hole.kwargs[:halign] == :center && leg_hole.kwargs[:valign] == :center
    @test leg_hole.kwargs[:tellwidth] === false && leg_hole.kwargs[:tellheight] === false
    oak_ax = only([c for (pos, c) in sp_hole.content if c isa Makie.BlockSpec && c.type === :Axis && pos[1:2] == (1:1, 2:2)])
    @test !haskey(oak_ax.kwargs, :alignmode)
    @test length(axes_of(figure(p_hole))) == 3

    ## Grid-cell Legend position = (1, 2) on a filled facet panel: overlays inside that panel.
    p_panel_inside = data(rows) *
        mapping(:x => "Diameter (cm)", :y => "Height (m)"; color = binned(:species) => "Species", col = :site) *
        visual(Scatter) *
        Theme(Legend = (; position = (1, 2)))
    sp_pi = spec(p_panel_inside)
    leg_pi_pos, leg_pi = only([(pos, c) for (pos, c) in sp_pi.content if c isa Makie.BlockSpec && c.type === :Legend])
    @test leg_pi_pos[1:2] == (1:1, 2:2)
    @test leg_pi.kwargs[:halign] == 0.95 && leg_pi.kwargs[:valign] == 0.95
    @test leg_pi.kwargs[:backgroundcolor] == (:white, 0.92)
    @test length(axes_of(figure(p_panel_inside))) == 2

    ## `scale` is no longer exported.
    @test !isdefined(Grafico, :scale)
end

@testset "A choropleth takes polygons and the shapes of packages for maps" begin
    square(x) = [(x, 0.0), (x + 1, 0.0), (x + 1, 1.0), (x, 1.0), (x, 0.0)]
    polygons = [Makie.Polygon(Point2f.(square(x))) for x in (0.0, 2.0)]
    shapes = [GeoInterface.Polygon([square(x)]) for x in (0.0, 2.0)]
    drawn(geometry) = only(plots_of(figure(data((; geometry, value = [1.0, 2.0])) *
        mapping(:geometry; color = :value) * visual(Grafico.Choropleth)), Makie.Poly))[1][]
    @test drawn(polygons) == drawn(shapes) == polygons
end

@testset "Two presorted values with the same content are the same value" begin
    first, second = Grafico.Presorted("a", 0x0001), Grafico.Presorted("a", 0x0002)
    @test isequal((first,), (second,))
    @test hash((first,)) == hash((second,))
end
