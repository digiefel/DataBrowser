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
    fig = Figure(plot)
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
    fig=Figure(declaration)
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
    fig=Figure(data((x=[1.,2.,3.],y=column))*mapping(:x,:y)*visual(Scatter))
    points=only(plots_of(fig,Scatter))
    column[]=[2.,6.,4.]
    @test last.(points[1][]) ≈ [2,6,4]

    transform=Observable{Function}(identity)
    fig=Figure(data((x=[1.,2.],y=[2.,3.]))*mapping(:x,:y=>transform)*visual(Lines))
    transform[]=x->x^2
    @test last.(only(plots_of(fig,Lines))[1][]) ≈ [4,9]
end

@testset "@plot keeps Observable sources" begin
    rows=Observable((x=[1.,2.],y=[2.,3.]))
    declaration=@plot data(rows)*mapping(:x,:y) begin
        visual(Lines)
        visual(Scatter)
    end
    fig=Figure(declaration)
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
    fig=Figure(Graphic([graph graph]))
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
    fig=Figure(Graphic([base child; nothing sibling]))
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
    @test length(axes_of(Figure(Graphic([live base])))) == 2
    @test length(axes_of(Figure(Graphic([live; base])))) == 2
    @test length(axes_of(Figure(Graphic([base live; live base])))) == 4
    @test length(axes_of(Figure(Graphic([nothing base])))) == 1
    @test length(axes_of(Figure(Graphic([base; nothing])))) == 1
    @test_throws ArgumentError Figure(Graphic([1 2;3 4]))
    @test hcat(Observable(1),Observable(2)) isa Matrix
    @test vcat(Observable(1),Observable(2)) isa Vector
end

@testset "Existing author syntax with reactive data" begin
    rows=Observable((x=[1.,1.,2.,2.],y=[1.,3.,2.,4.]))
    declaration=@plot data(rows)*mapping(:x,:y;group=:x) begin
        result=apply(:y=>sum)
        result*visual(Scatter)
    end
    fig=Figure(declaration)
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
    fig=Figure(fitted)
    @test first(only(plots_of(fig,Lines))[1][]) ≈ Point2d(1,3)
    measurements[]=(x=[1.,2.,3.,4.],y=[4.,7.,10.,13.])
    @test last(only(plots_of(fig,Lines))[1][]) ≈ Point2d(4,13)

    fig=Figure(data(rows)*mapping(:x,:y)*(visual(Lines)+visual(Scatter)))
    rows[]=(x=[1.,1.,2.,2.],y=[3.,9.,6.,12.])
    @test last.(only(plots_of(fig,Lines))[1][]) ≈ [3,9,6,12]
    @test last.(only(plots_of(fig,Scatter))[1][]) ≈ [3,9,6,12]
end

@testset "Live coordinates survive other panel changes" begin
    rows=(x=[1.,2.,3.],y=[2.,3.,4.])
    window=Observable((0.,4.))
    sibling=data(rows)*mapping(:x,:y)*visual(Lines)*Axes(x=(limits=window,))
    child=Observable{Any}(data(rows)*mapping(:x,:y)*visual(Scatter))
    fig=Figure(Graphic([child sibling]))
    axis=axes_of(fig)[2]
    line=only(plots_of(fig,Lines))
    window[]=(.5,2.5)
    child[]=nothing
    child[]=data(rows)*mapping(:x,:y)*visual(Scatter)
    @test axis in axes_of(fig)
    @test axis.limits[][1] == (.5,2.5)
    @test only(plots_of(fig,Lines)) === line
    @test length(axes_of(Figure(Graphic([sibling Observable{Any}(nothing)])))) == 1
    @test length(axes_of(Figure(Graphic([Observable{Any}(nothing); sibling])))) == 1

    empty=Figure(Graphic([nothing sibling]);size=(800,400))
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
        Figure(graph)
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
    live = Figure(data(rows) * mapping(:x, :y) * visual(Lines; color = index))
    native_palette = Makie.to_value(Makie.current_default_theme().palette.color)
    native_line = only(plots_of(live, Lines))
    @test native_line.color[] == native_palette[1]
    index[] = Cycled(3)
    @test native_line.color[] == native_palette[3]
    @test size(colorbuffer(live), 1) > 0

    flexible_color = Observable{Any}(:red)
    flexible = Figure(data(rows) * mapping(:x, :y) * visual(Lines; color = flexible_color))
    flexible_color[] = Cycled(2)
    @test only(plots_of(flexible, Lines)).color[] == native_palette[2]

    styled = Figure(data((x = [1., 2.], y = [2., 3.])) * mapping(:x, :y) *
        visual(Lines; cycle = [:color, :linestyle], color = Cycled(2)))
    @test only(plots_of(styled, Lines)).cycle[] !== nothing
end

@testset "Bars coloured by their own categories have a legend" begin
    rows = [(chip = c, I = v) for c in ("A", "B") for v in (1.0, 2.0)]
    fig = Figure(data(rows) * mapping(binned(:chip), :I; color = binned(:chip)) * apply(:I => sum) * visual(BarPlot))
    legend = only(filter(block -> block isa Legend, fig.content))
    @test length(only(legend.entrygroups[])[2]) == 2
end

@testset "A second y with a function and a title" begin
    rows = (x = [1.0, 2.0], I = [1.0, 2.0])
    two = @plot data(rows) * mapping(; x = :x, y = :I => "I", y2 = (:I => v -> 10v) => "10 I", color = ydims()) begin
        visual(Lines)
    end
    @test sort([maximum(last.(line[1][])) for line in plots_of(Figure(two), Lines)]) ≈ [2.0, 20.0]
    scaled = @plot data(rows) * mapping(:x, :I) begin
        visual(Lines)
        mapping(:x; y2 = :I => v -> 10v) * visual(Lines) * Axes(y2 = (; scale = log10, position = :right))
    end
    @test sort([axis.yaxisposition[] for axis in axes_of(Figure(scaled))]) == [:left, :right]
end

@testset "Two axes linked by their places show one curve in two units" begin
    spectrum = (; nm = 400.0:50:700, intensity = [1, 3, 6, 7, 5, 2, 1])
    curve(x2; table = spectrum, settings...) = Figure(data(table) * mapping(:nm => "nm", :intensity; x2) * visual(Lines) *
        Axes(link = (scaled(:x), scaled(:x2)), x2 = (; label = "eV", position = :top)) * Axes(; settings...))
    eV = :nm => (λ -> 1240 / λ)
    axis_with(fig, label) = only(axis for axis in axes_of(fig) if axis.xlabel[] == label)
    x_limits(axis) = extrema(axis.finallimits[])[1][1], extrema(axis.finallimits[])[2][1]
    ## Each number on x2 stands where x shows the wavelength of that energy.
    in_place(axis) = !isempty(axis.xaxis.tickvalues[]) &&
        all(((place, number),) -> isapprox(place, 1240 / parse(Float64, number); rtol = 1e-6), zip(axis.xaxis.tickvalues[], axis.xaxis.ticklabels[]))

    fig = curve(eV)
    @test length(plots_of(fig, Lines)) == 1
    @test in_place(axis_with(fig, "eV"))

    ## Limits on either axis hold for both.
    for settings in ((; x = (; limits = (496, 620))), (; x2 = (; limits = (2, 2.5))))
        fig = curve(eV; settings...)
        @test all(axis -> all(isapprox.(x_limits(axis), (496, 620))), axes_of(fig))
        @test in_place(axis_with(fig, "eV"))
    end

    ## A scale places a column of its own, with or without its inverse.
    columns = merge(spectrum, (; eV = 1240 ./ spectrum.nm))
    for scale in (E -> 1240 / E, Makie.ReversibleScale(E -> 1240 / E, λ -> 1240 / λ))
        @test in_place(axis_with(curve(:eV; table = columns, x2 = (; scale)), "eV"))
    end

    ## Values on x2 alone are at the places of their energies, and a computation on them is in eV.
    lamps(eV) = data((; eV, height = fill(1.0, length(eV)))) * mapping(; x2 = :eV, y = :height)
    linked = data(spectrum) * mapping(:nm, :intensity; x2 = eV) * visual(Lines) * Axes(link = (scaled(:x), scaled(:x2)))
    drawn(added) = first.(only(plots_of(Figure(added + linked), Scatter))[1][])
    average(v) = sum(v) / length(v)
    @test drawn(lamps([2.0, 2.5]) * visual(Scatter)) ≈ [620, 496]
    @test drawn(lamps([2.0, 3.0]) * apply([:eV, :height] => ((e, h) -> (; eV = average(e), height = average(h)))) * visual(Scatter)) ≈ [496]
    @test_throws ArgumentError Figure(linked + lamps([0.0, 2.0]) * visual(Scatter))
    @test_throws ArgumentError Figure(linked + lamps([2.0, 2.5]) * visual(Hist))

    ## Values that cannot be lined up are an error, instead of an axis with wrong numbers.
    @test_throws ArgumentError curve(:nm => (λ -> abs(λ - 550)))
    @test_throws ArgumentError curve(:intensity)
    @test_throws ArgumentError curve(eV; x2 = (; scale = E -> 1000 / E))
end

@testset "Marks with units drawn per row have a legend" begin
    rows = (x = [1.0, 2.0], y = [1.0, 2.0], group = ["a", "b"])
    fig = Figure(data(rows) * mapping(:x, :y; color = binned(:group)) * visual(CircleMark; r = Grafico.pixels(10)))
    legend = only(filter(block -> block isa Legend, fig.content))
    @test length(only(legend.entrygroups[])[2]) == 2
end

@testset "Marks drawn per row take colours from a continuous scale" begin
    rows = (x = [1.0, 2.0], y = [1.0, 2.0], v = [0.0, 1.0])
    fig = Figure(data(rows) * mapping(:x, :y; color = :v) * visual(CircleMark; r = Grafico.pixels(10)))
    ## One plot draws both disks, with a colour for each.
    disks = only(only(plots_of(fig, Grafico.PlacedMark)).plots)
    @test length(disks.color[]) == 2 && disks.color[][1] != disks.color[][2]
    @test count(block -> block isa Colorbar, fig.content) == 1
end

@testset "A morph ends on a palette index" begin
    x = collect(0.0:0.5:3.0)
    palette = [:navy, :teal, :plum, :tomato]
    fig = Figure(data((; x, y = x)) * mapping(:x, :y) * visual(Lines); palette = (color = palette,))
    target = data((; x, y = 2x)) * mapping(:x, :y) * visual(Lines; color = Cycled(4))
    Grafico.seek!(Grafico.plan(to(fig => target; duration = 1)), 1)
    @test only(plots_of(fig, Lines)).color[] == Makie.to_color(:tomato)
    @test size(colorbuffer(fig), 1) > 0
end

@testset "Axes chooses the axis type and accepts axis attributes" begin
    rows = (angle = [0.0, 1.0, 2.0], radius = [1.0, 2.0, 3.0])
    graph = data(rows) * mapping(:angle, :radius) * visual(Lines)
    polar = only(filter(block -> block isa PolarAxis, Figure(graph * Axes(PolarAxis; rlimits = (0, 4), direction = -1)).content))
    @test polar.rlimits[] == (0, 4) && polar.direction[] == -1
    macro_form = @plot data(rows) * mapping(:angle, :radius) begin
        visual(Lines)
        Axes(PolarAxis; theta_0 = π / 2)
    end
    @test only(filter(block -> block isa PolarAxis, Figure(macro_form).content)).theta_0[] ≈ π / 2
    @test occursin("Axes(PolarAxis; theta_0", sprint(show, macro_form))
    turned = data((x = [1., 2.], y = [1., 2.], z = [1., 2.])) * mapping(:x, :y, :z) * visual(Scatter) * Axes(Axis3; azimuth = 1.0)
    @test only(filter(block -> block isa Axis3, Figure(turned).content)).azimuth[] == 1.0
    ## Valid PolarAxis attributes such as rgridcolor are accepted; wrong-axis attributes fail.
    @test Makie.to_color(only(filter(block -> block isa PolarAxis, Figure(graph * Axes(PolarAxis; rgridcolor = :grey)).content)).rgridcolor[]) == Makie.to_color(:grey)
    @test_throws ArgumentError Axes(Axis; azimuth = 1.0)
    @test_throws ArgumentError Figure(graph * Axes(PolarAxis) * Axes(Axis3))
    ## `Axes(Axis)` is the default axis, with its limits, title, and labels.
    flat = only(filter(block -> block isa Axis, Figure(graph * Axes(Axis; title = "Signal", x = (; label = "Time", limits = (-1, 5)))).content))
    @test flat.limits[][1] == (-1, 5)
    @test flat.title[] == "Signal"
    @test flat.xlabel[] == "Time"
    @test_throws ArgumentError Axes(x = (; bogus = 1))
end

@testset "Scales, Theme, Layout, and shared legends of a grid" begin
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
    fig_cat = Figure(p_cat)
    @test length(filter(b -> b isa Legend, fig_cat.content)) == 1

    ## Continuous colormap symbol sampled cleanly for binned categorical color.
    p_vir = data(rows) * mapping(:month, :temp; color = binned(:city)) * visual(Scatter) *
        Scales(color = :viridis)
    pts_vir = plots_of(Figure(p_vir), Scatter)
    @test length(unique(Makie.to_color(p.color[]) for p in pts_vir)) == 3

    ## Continuous color with `palette` and `range` and `title`, plus `size` range shorthand.
    p_cont = data(rows) * mapping(:month, :temp; color = :rain, markersize = :rain) * visual(Scatter) *
        Scales(color = (; palette = :batlow, range = (0, 50), title = "Rain"), size = (8, 24))
    fig_cont = Figure(p_cont)
    cb = only(filter(b -> b isa Colorbar, fig_cont.content))
    @test cb.label[] == "Rain"
    @test Tuple(cb.limits[]) == (0, 50)

    ## Scale entry label template inside @plot round-trips cleanly through repr.
    templated = @plot data(rows) * mapping(:month, :temp; color = binned(:city)) begin
        visual(Scatter)
        Scales(color = (; title = "City", labels = "City: $(:city)"))
    end
    leg_t = only(filter(b -> b isa Legend, Figure(templated).content))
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

    ## Makie can draw an axis only with a function whose inverse it knows.
    @test_throws ArgumentError Figure(data((x = [1, 2], y = [1, 2])) * mapping(:x, :y) * visual(Scatter) * Axes(y = (; scale = y -> y^3)))

    ## Layout handles facet wrap options cleanly.
    faceted = data(rows) * mapping(:month, :temp; wrap = :city) * visual(Lines) * Layout(cols = 3)
    @test length(axes_of(Figure(faceted))) == 3

    ## Several plots draw one legend with Layout(sharelegend = true).
    p1 = data(rows) * mapping(:month, :temp; color = binned(:city)) * visual(Lines)
    p2 = data(rows) * mapping(:month, :rain; color = binned(:city)) * visual(Lines)
    p3 = data(rows) * mapping(binned(:city), :rain; color = binned(:city)) * apply(:rain => sum) * visual(BarPlot)
    unmerged = Figure(Graphic([Graphic([p1 p2]); p3]))
    @test count(b -> b isa Legend, unmerged.content) == 3
    merged = Figure(Graphic([Graphic([p1 p2]); p3]) * Layout(sharelegend = true) * Theme(Legend = (; position = :bottom)))
    ## The shared legend stands beside the plots, which alone have sizes, and `Layout` places it over `Theme`.
    beside = Figure(Graphic([p1 p2]) * Layout(sharelegend = true, colsizes = [200, Auto()], legendposition = :top) * Theme(Legend = (; position = :bottom)))
    Makie.update_state_before_display!(beside)
    box(block) = block.layoutobservables.computedbbox[]
    first_axis, legend_box = box(first(filter(b -> b isa Axis, beside.content))), box(only(filter(b -> b isa Legend, beside.content)))
    @test first_axis.widths[1] ≈ 200
    @test legend_box.origin[2] > first_axis.origin[2] + first_axis.widths[2]
    @test count(b -> b isa Legend, merged.content) == 1
    leg_m = only(filter(b -> b isa Legend, merged.content))
    @test length(only(leg_m.entrygroups[])[2]) == 3

    ## Multiple Themes deep-merge rather than overwriting each other.
    th_merged = Figure(p1 * Theme(Legend = (; position = :bottom)) * Theme(Legend = (; framevisible = false)))
    @test only(filter(b -> b isa Legend, th_merged.content)).framevisible[] == false
end

@testset "Panels share the label and the ticks of an axis" begin
    rows = [(; x, y = x * k, col, row) for x in 1:3 for (k, col) in ((1, "a"), (2, "b")) for row in ("c", "d")]
    panel = data(rows) * mapping(:x => "X", :y => "Y") * visual(Scatter)
    facets = data(rows) * mapping(:x => "X", :y => "Y"; col = :col, row = :row) * visual(Scatter)
    grid = Graphic([panel panel; panel panel]) * Layout(linkyaxes = :all)
    ## The number of panels with a y label and with numbers on y, and of labels that several panels share.
    function drawn(plot; settings...)
        fig = Figure(plot * Layout(; settings...))
        axes = axes_of(fig)
        return count(a -> a.ylabelvisible[], axes), count(a -> a.yticklabelsvisible[], axes), count(b -> b isa Label && b.text[] == "Y", fig.content)
    end
    @test drawn(facets) == (0, 2, 1)
    @test drawn(grid) == (2, 2, 0)
    for plot in (facets, grid)
        @test drawn(plot; shareylabel = true) == (0, 2, 1)
        @test drawn(plot; shareylabel = :rowwise) == (2, 2, 0)
        @test drawn(plot; shareylabel = false) == (4, 2, 0)
        @test drawn(plot; shareylabel = false, shareyticks = false) == (4, 4, 0)
    end
    ## Combined plots with facets have one label too, and different labels cannot be shared.
    @test drawn(Graphic([facets; facets]); shareylabel = true)[[1, 3]] == (0, 1)
    other = data(rows) * mapping(:x => "X", :y => "Z") * visual(Scatter)
    @test drawn(Graphic([panel other]); linkyaxes = :all) == (2, 1, 0)
    @test_throws ArgumentError Figure(Graphic([panel; other]) * Layout(shareylabel = true))
    @test_throws ArgumentError Layout(shareylabels = true)
end

@testset "Native Date ticks, tickformat, and colliding axis labels" begin
    using Dates: Dates, Date, Day, Month
    dates = Date(2025, 1, 1):Day(14):Date(2025, 12, 31)
    ts = [(date = d, demand = float(i)) for (i, d) in enumerate(dates)]
    q_ticks = Date(2025, 1, 1):Month(3):Date(2025, 10, 1)

    function tick_labels(plt)
        ax = only(axes_of(Figure(plt)))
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
    ax_lim = only(axes_of(Figure(base * Axes(x = (; limits = (Date(2025, 1, 1), Date(2025, 6, 30)))))))
    @test ax_lim.limits[][1][1] == Grafico.datetime2float(Date(2025, 1, 1))

    ## Colliding labels across layers produce an empty axis label unless overridden by Axes.
    ribbon = [(x = x, y = x, lo = x - 1.0, hi = x + 1.0) for x in 1.0:4.0]
    p_collide = @plot data(ribbon) * mapping(:x => "Time") begin
        mapping(lower = :lo, upper = :hi) * visual(Band)
        mapping(y = :y) * visual(Lines)
    end
    @test only(axes_of(Figure(p_collide))).ylabel[] == ""
    @test only(axes_of(Figure(p_collide * Axes(y = (; label = "Response"))))).ylabel[] == "Response"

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
    fig_hdr = Figure(p_hdr)
    ax_hdr = only(axes_of(fig_hdr))
    @test ax_hdr.xlabel[] == "Diameter (cm)"
    @test ax_hdr.ylabel[] == "Height (m)"
    @test only(only(filter(b -> b isa Legend, fig_hdr.content)).entrygroups[])[1] == "Species"
    @test only(axes_of(Figure(p_hdr * Axes(x = (; label = "Custom X"))))).xlabel[] == "Custom X"
end

@testset "The weights role reaches visual(Hist)" begin
    rows = (current = [0., 1., 2., 3.], weight = [1., 2., 4., 8.])
    edges = [0., 1., 2., 3.5]
    plain = data(rows) * mapping(:current) * visual(Hist; bins = edges)
    @test last.(only(plots_of(Figure(plain), Hist)).points[])[1:3] == [1, 1, 2]
    weighted = data(rows) * mapping(:current; weights = :weight) * visual(Hist; bins = edges)
    @test last.(only(plots_of(Figure(weighted), Hist)).points[])[1:3] == [1, 2, 12]
end

include("test_motion.jl")
include("test_derive.jl")
include("test_morph.jl")

@testset "Y-series selectors survive reactive macro inputs" begin
    rows = Observable((x = [0., 1., 2.], a = [1., 2., 3.], b = [4., 5., 6.]))
    graph = @plot data(rows) * mapping(; x = :x, y = :a, y2 = :b, color = ydims()) begin
        visual(Lines)
    end
    fig = Figure(graph)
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
include("test_editor.jl")
include("test_editor_panel.jl")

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
    @test length(plots_of(Figure(bound), Lines)) == 2
    @test !isempty(sprint(show, png, bound))
    @test showable(png, data((x = [1, 2], y = [3, 4])) * mapping(:x, :y) * visual(Lines))
end

@testset "Settings multiply a plot in any order" begin
    graph = data((x = [1., 2.], y = [2., 3.])) * mapping(:x, :y) * visual(Lines)
    limits(plot) = only(axes_of(Figure(plot))).finallimits[]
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

    ## Column facets with bottom legend and sharexlabel:
    ## - Legend spans both columns (1:2) in row 2
    ## - Spanning xlabel Label is added and per-axis xlabels are hidden
    ## - Axes above the bottom legend do NOT get Protrusion(0) (which would collide with the legend)
    p_col = data(rows) *
        mapping(:x => "Diameter (cm)", :y => "Height (m)"; color = binned(:species) => "Species", col = :site) *
        visual(Scatter) *
        Layout(linkxaxes = :all, linkyaxes = :all, sharexlabel = true) *
        Theme(Legend = (; position = :bottom))
    sp_col = spec(p_col)
    leg_pos = only([pos for (pos, child) in sp_col.content if child isa Makie.BlockSpec && child.type === :Legend])
    @test leg_pos[1] == 2:2 && leg_pos[2] == 1:2
    ax_specs = [child for (_, child) in sp_col.content if child isa Makie.BlockSpec && child.type === :Axis]
    @test length(ax_specs) == 2
    @test all(ax -> get(ax.kwargs, :xlabelvisible, true) === false, ax_specs)
    @test all(ax -> !haskey(ax.kwargs, :alignmode), ax_specs)
    fig_col = Figure(p_col)
    xlabels = [b for b in fig_col.content if b isa Label && b.text[] == "Diameter (cm)"]
    @test length(xlabels) == 1
    @test xlabels[1].padding[][4] > 0

    ## Top and left legend positions shift cells cleanly (including spanning labels).
    sp_top = spec(p_col * Theme(Legend = (; position = :top)))
    @test only([pos for (pos, c) in sp_top.content if c isa Makie.BlockSpec && c.type === :Legend])[1:2] == (1:1, 1:2)
    @test length(axes_of(Figure(p_col * Theme(Legend = (; position = :top))))) == 2
    @test length(axes_of(Figure(p_col * Theme(Legend = (; position = :left))))) == 2

    ## Row facets with shareylabel and left legend:
    p_row = data(rows) *
        mapping(:x => "Diameter (cm)", :y => "Height (m)"; color = binned(:species) => "Species", row = :site) *
        visual(Scatter) *
        Layout(linkxaxes = :all, linkyaxes = :all, shareylabel = true) *
        Theme(Legend = (; position = :left))
    sp_row = spec(p_row)
    @test only([pos for (pos, c) in sp_row.content if c isa Makie.BlockSpec && c.type === :Legend])[1:2] == (1:2, 1:1)
    fig_row = Figure(p_row)
    ylabels = [b for b in fig_row.content if b isa Label && b.text[] == "Height (m)"]
    @test length(ylabels) == 1
    @test ylabels[1].padding[][2] > 0

    ## Wrapped facets omit empty trailing cells and keep Protrusion(0) only next to an empty panel cell.
    p_wrap = data(rows) *
        mapping(:x => "Diameter (cm)", :y => "Height (m)"; color = binned(:site) => "Site", wrap = :species) *
        visual(Scatter) *
        Layout(cols = 2, sharexlabel = true, shareylabel = true) *
        Theme(Legend = (; position = :bottom))
    fig_wrap = Figure(p_wrap)
    @test length(axes_of(fig_wrap)) == 3
    @test any(b -> b isa Label && b.text[] == "Diameter (cm)", fig_wrap.content)
    @test any(b -> b isa Label && b.text[] == "Height (m)", fig_wrap.content)

    ## Grid-cell Legend position = (2, 2) in empty wrap hole: centered, tellwidth/tellheight false, clears Protrusion(0) above.
    p_hole = data(rows) *
        mapping(:x => "Diameter (cm)", :y => "Height (m)"; color = binned(:site) => "Site", wrap = :species) *
        visual(Scatter) *
        Layout(cols = 2, sharexlabel = true, shareylabel = true) *
        Theme(Legend = (; position = (2, 2)))
    sp_hole = spec(p_hole)
    leg_hole_pos, leg_hole = only([(pos, c) for (pos, c) in sp_hole.content if c isa Makie.BlockSpec && c.type === :Legend])
    @test leg_hole_pos[1:2] == (2:2, 2:2)
    @test leg_hole.kwargs[:halign] == :center && leg_hole.kwargs[:valign] == :center
    @test leg_hole.kwargs[:tellwidth] === false && leg_hole.kwargs[:tellheight] === false
    oak_ax = only([c for (pos, c) in sp_hole.content if c isa Makie.BlockSpec && c.type === :Axis && pos[1:2] == (1:1, 2:2)])
    @test !haskey(oak_ax.kwargs, :alignmode)
    @test length(axes_of(Figure(p_hole))) == 3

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
    @test length(axes_of(Figure(p_panel_inside))) == 2

    ## `scale` is no longer exported.
    @test !isdefined(Grafico, :scale)
end

@testset "Every role that a plot type maps is one that Grafico scales" begin
    plottypes = [Scatter, Lines, ScatterLines, Stairs, Stem, Makie.Text, LineSegments, MeshScatter, Violin, BoxPlot,
        RainClouds, Hexbin, BarPlot, Hist, Density, ECDFPlot, Band, Errorbars, Rangebars, CrossBar, Arrows2D, Heatmap,
        Contour, Contourf, Surface, Wireframe, HSpan, VSpan, HLines, VLines, ABLines, Poly]
    for plottype in plottypes, form in Grafico.signatures(plottype)
        ## A role that depends on a setting, such as `direction`, is a pair of the setting and the role for each value.
        roles(role::Symbol) = [role]
        roles((_, by_value)::Pair) = collect(values(by_value))
        mapped = Grafico.channel_mapping(plottype, fill(Grafico.Continuous(), length(form))...)
        @test issubset(reduce(vcat, map(roles, values(mapped))), Grafico.ROLES)
    end
    offsets = Grafico.channel_mapping(Annotation, fill(Grafico.Continuous(), 4)...)
    @test issubset(union(values(offsets[1][2]), values(offsets[2][2])), Grafico.ROLES)
end

@testset "Dodged and halved plots stand side by side" begin
    rows = (site = ["north", "north", "south", "south"], count = [1.0, 2.0, 3.0, 4.0], species = ["oak", "birch", "oak", "birch"])
    for species in (:species, binned(:species))
        for (positions, direction) in ((mapping(binned(:site), :count), 1), (mapping(:count, binned(:site)), 2))
            fig = Figure(data(rows) * positions * mapping(dodge = species, color = binned(:species)) * visual(BarPlot))
            bars = plots_of(fig, BarPlot)
            rects = reduce(vcat, [bar.plots[1][1][] for bar in bars])
            starts = [minimum(rect)[direction] for rect in rects]
            @test length(unique(starts)) == 4
        end
        distribution = (site = fill("north", 40), count = repeat(1.0:20.0, 2), species = repeat(["oak", "birch"], inner = 20))
        fig = Figure(data(distribution) * mapping(binned(:site), :count; side = species, color = binned(:species)) * visual(Violin))
        @test Set(reduce(vcat, [violin.side[] for violin in plots_of(fig, Violin)])) == Set([:left, :right])
        fig = Figure(data(distribution) * mapping(binned(:site), :count; dodge = species) * visual(BoxPlot))
        @test Set(reduce(vcat, [box.dodge[] for box in plots_of(fig, BoxPlot)])) == Set([1, 2])
    end
end

@testset "Dodge, stack and side take categories, bins and numbers" begin
    rows = (site = repeat(["north", "south"], inner = 20), count = repeat(1.0:20.0, 2), year = repeat([2001, 2002], 20),
        low = repeat(0.0:19.0, 2), high = repeat(2.0:21.0, 2))
    upright, lying = mapping(binned(:site), :count), mapping(:count, binned(:site))
    for year in (:year, binned(:year), :year => string)
        for plottype in (BarPlot, BoxPlot, Violin, RainClouds), positions in (upright, lying)
            fig = Figure(data(rows) * positions * mapping(dodge = year) * visual(plottype))
            @test Set(reduce(vcat, [plot.dodge[] for plot in plots_of(fig, plottype)])) == Set([1, 2])
        end
        fig = Figure(data(rows) * mapping(binned(:site), :count, :low, :high; dodge = year) * visual(CrossBar))
        @test Set(reduce(vcat, [plot.dodge[] for plot in plots_of(fig, CrossBar)])) == Set([1, 2])
        for positions in (upright, lying)
            fig = Figure(data(rows) * positions * mapping(stack = year) * visual(BarPlot))
            @test Set(reduce(vcat, [plot.stack[] for plot in plots_of(fig, BarPlot)])) == Set([1, 2])
            fig = Figure(data(rows) * positions * mapping(side = year) * visual(Violin))
            @test Set(reduce(vcat, [plot.side[] for plot in plots_of(fig, Violin)])) == Set([:left, :right])
        end
    end
end

@testset "Dodged and stacked histograms count the rows of each group" begin
    rows = (height = [1.0, 1.0, 2.0, 1.0, 2.0, 2.0], year = [2001, 2001, 2001, 2002, 2002, 2002])
    for year in (:year, binned(:year), :year => string), role in (:dodge, :stack)
        groups = mapping(; role => year, :color => binned(:year))
        fig = Figure(data(rows) * mapping(:height) * groups * visual(Hist; bins = [0.5, 1.5, 2.5]))
        bars = only(plots_of(fig, BarPlot))
        @test last.(bars[1][]) == [2, 1, 1, 2]
        @test getproperty(bars, role)[] == [1, 1, 2, 2]
        @test bars.color[][1] == bars.color[][2] != bars.color[][3] == bars.color[][4]
    end
end

@testset "Dodged distributions share the width of their place equally" begin
    rows = (site = fill("north", 40), count = repeat(1.0:20.0, 2), species = repeat(["oak", "birch"], inner = 20))
    dodged = mapping(binned(:site), :count; dodge = :species, color = binned(:species))
    for plottype in (BoxPlot, RainClouds)
        boxes = plots_of(Figure(data(rows) * dodged * visual(plottype)), CrossBar)
        spans = reduce(vcat, [[(minimum(rect)[1], widths(rect)[1]) for rect in only(filter(part -> part isa Poly, box.plots))[1][]] for box in boxes])
        @test allequal(round.(last.(spans); digits = 3))
        @test length(unique(round.(first.(spans); digits = 3))) == 2
    end
end

@testset "Points and error bars stand on the dodged bars" begin
    rows = (site = ["north", "north", "south", "south"], count = [1.0, 2.0, 3.0, 4.0], error = [0.1, 0.2, 0.1, 0.2],
        year = [2001, 2002, 2001, 2002])
    bars = data(rows) * mapping(binned(:site), :count; dodge = :year) * visual(BarPlot)
    on_bars = data(rows) * mapping(binned(:site), :count; dodge_x = :year) * visual(Scatter) +
        data(rows) * mapping(binned(:site), :count, :error; dodge_x = :year) * visual(Errorbars)
    fig = Figure(bars + on_bars)
    centers = sort([minimum(rect)[1] + widths(rect)[1] / 2 for bar in plots_of(fig, BarPlot) for rect in bar.plots[1][1][]])
    for plottype in (Scatter, Errorbars)
        drawn = filter(plot -> plot isa plottype, only(axes_of(fig)).scene.plots)
        @test sort([point[1] for plot in drawn for point in plot[1][]]) ≈ centers
    end
end

@testset "Rain clouds and meshes have a legend" begin
    rows = (site = repeat(["north", "south"], 10), count = 1.0:20.0, height = 20.0:-1:1, species = repeat(["oak", "birch"], inner = 10))
    colors = mapping(color = binned(:species))
    clouds = Figure(data(rows) * mapping(binned(:species), :count) * colors * visual(RainClouds))
    meshes = Figure(data(rows) * mapping(:count, :height, :count) * colors * visual(MeshScatter))
    for fig in (clouds, meshes)
        legend = only(filter(block -> block isa Legend, fig.content))
        @test [entry.label[] for entry in only(legend.entrygroups[])[2]] == ["birch", "oak"]
    end
    ## A click on an entry hides the parts of a cloud, which has no `visible` of its own.
    legend = only(filter(block -> block isa Legend, clouds.content))
    entry = first(only(legend.entrygroups[])[2])
    @test !isempty(first(entry.elements).plots)
end

@testset "An inset zooms on dates" begin
    rows = (day = Date(2024, 1, 1):Day(1):Date(2024, 1, 20), count = 1.0:20.0)
    limits = (Date(2024, 1, 2), Date(2024, 1, 6))
    fig = Figure(data(rows) * mapping(:day, :count) * visual(Lines) * inset(xlimits = limits, ylimits = (0, 8)))
    panel, zoomed = filter(block -> block isa Axis, fig.content)
    @test widths(zoomed.finallimits[])[1] < widths(panel.finallimits[])[1] / 3
    @test widths(zoomed.finallimits[])[2] ≈ 8
end

@testset "A choropleth takes polygons and the shapes of packages for maps" begin
    square(x) = [(x, 0.0), (x + 1, 0.0), (x + 1, 1.0), (x, 1.0), (x, 0.0)]
    polygons = [Makie.Polygon(Point2f.(square(x))) for x in (0.0, 2.0)]
    shapes = [GeoInterface.Polygon([square(x)]) for x in (0.0, 2.0)]
    drawn(geometry) = only(plots_of(Figure(data((; geometry, value = [1.0, 2.0])) *
        mapping(:geometry; color = :value) * visual(Grafico.Choropleth)), Makie.Poly))[1][]
    @test drawn(polygons) == drawn(shapes) == polygons
    ## A region of several parts, such as a country with islands, and one with a hole.
    parts = [Makie.GeometryBasics.MultiPolygon(polygons), Makie.GeometryBasics.MultiPolygon(polygons[1:1])]
    @test drawn(parts) == drawn([GeoInterface.MultiPolygon([[square(0.0)], [square(2.0)]]), GeoInterface.MultiPolygon([[square(0.0)]])]) == parts
    hole = [(0.2, 0.2), (0.8, 0.2), (0.8, 0.8), (0.2, 0.2)]
    with_hole = [Makie.Polygon(Point2f.(square(x)), [[Point2f(x + a, b) for (a, b) in hole]]) for x in (0.0, 2.0)]
    @test drawn(with_hole) == with_hole
end

@testset "An inset takes one limit of an axis and leaves the other to its plots" begin
    rows = (x = 1.0:20.0, y = 1.0:20.0)
    fig = Figure(data(rows) * mapping(:x, :y) * visual(Lines) * inset(xlimits = (5, nothing)))
    _, zoomed = filter(block -> block isa Axis, fig.content)
    @test minimum(zoomed.finallimits[])[1] == 5
    @test maximum(zoomed.finallimits[])[1] >= 20
end

@testset "Added plots join their settings of the layout" begin
    rows = (x = [1.0, 2.0], y = [1.0, 2.0], site = ["north", "south"])
    points = data(rows) * mapping(:x, :y; col = :site) * visual(Scatter)
    plot = points * Layout(colgaps = 10) + points * Layout(col = (; show_labels = false))
    @test plot.layout.settings[:colgaps] == 10
    @test isempty(filter(block -> block isa Label && block.text[] in ("north", "south"), Figure(plot).content))
    @test_throws "`colgaps` is both 10 and 5" points * Layout(colgaps = 10) + points * Layout(colgaps = 5)
end

@testset "A layer without rows keeps the axes and the scales of the others" begin
    rows = (x = [1.0, 2.0], y = [1.0, 2.0], site = ["north", "south"])
    none = (x = Float64[], y = Float64[], site = String[])
    layer(table) = data(table) * mapping(:x, :y; color = binned(:site)) * visual(Scatter)
    fig = Figure(layer(none) + layer(rows))
    @test length(plots_of(fig, Scatter)) == 2
    @test only(axes_of(fig)).xlabel[] == "x"
    @test isempty(plots_of(Figure(layer(none)), Scatter))
end

@testset "The facets of a grid of columns have the names of the columns" begin
    rows = (a = [1.0, 2.0], b = [2.0, 1.0], c = [1.0, 3.0], d = [3.0, 1.0])
    fig = Figure(data(rows) * mapping([:a, :b], [:c :d]; row = dims(1), col = dims(2)) * visual(Scatter))
    texts = [label.text[] for label in fig.content if label isa Label]
    @test all(in(texts), ["a", "b", "c", "d"])
end

@testset "The parts of a figure keep their names when the plot changes around them" begin
    rows = (x = [1.0, 2.0, 1.0, 2.0], y = [1.0, 2.0, 3.0, 4.0], site = ["north", "north", "south", "south"], parity = ["odd", "even", "odd", "even"])
    blocks(fig) = Set(filter(!isnothing, Grafico.part_name.(fig.content)))
    drawn(fig) = [Grafico.part_name.(axis.scene.plots) for axis in axes_of(fig)]
    line(x, y) = (; x = [0.0, 2.0], y = [0.0, 3.0])
    points = @plot data(rows) * mapping(:x, :y) begin
        visual(Scatter)
    end
    fitted = @plot data(rows) * mapping(:x, :y) begin
        visual(Scatter)
        f = apply([:x, :y] => line)
        mapping(f.x, f.y) * visual(Lines)
    end
    @test blocks(Figure(points)) == blocks(Figure(fitted)) == Set(["axis"])
    @test only(drawn(Figure(points))) == ["line 1"]
    @test only(drawn(Figure(fitted)))[[1, end]] == ["line 1", "f"]

    colored = Figure(data(rows) * mapping(:x, :y; color = binned(:parity), col = :site) * visual(Scatter))
    @test blocks(colored) ⊇ Set(["axis north", "axis south", "label of north", "label of south", "legend"])
    @test all(names -> sort(names) == ["line 1/even", "line 1/odd"], drawn(colored))

    ## The same panel has the same name in a figure with fewer of them.
    south = (; (key => values[3:4] for (key, values) in pairs(rows))...)
    @test "axis south" in blocks(Figure(data(south) * mapping(:x, :y; col = :site) * visual(Scatter)))
    changing = Observable{Any}(points)
    pair = Figure(Graphic([points changing]))
    changing[] = fitted
    @test blocks(pair) == Set(["plot 1 1/axis", "plot 1 2/axis"])
end

@testset "Two equal columns share their name in the legend" begin
    rows = (a = [1.0, 2.0], b = [2.0, 1.0], c = [1.0, 3.0])
    fig = Figure(data(rows) * mapping([:a, :a], [:b, :c]; color = dims(1)) * visual(Lines))
    legend = only(block for block in fig.content if block isa Legend)
    @test [entry.label[] for (_, entries) in legend.entrygroups[] for entry in entries] == ["a", "a"]
end

@testset "Two presorted values with the same content are the same value" begin
    first, second = Grafico.Presorted("a", 0x0001), Grafico.Presorted("a", 0x0002)
    @test isequal((first,), (second,))
    @test hash((first,)) == hash((second,))
end
