using Test, CairoMakie, Grafico
using Statistics: mean

const _trees = [(species = s, diameter = d, height = h) for (s, d, h) in
    (("oak", 10.0, 10.0), ("oak", 20.0, 12.0), ("oak", 40.0, 15.0), ("pine", 10.0, 20.0), ("pine", 30.0, 25.0))]

_axes(fig) = filter(x -> x isa Axis, fig.content)
function _plots(fig, T)
    found = Any[]
    visit(p) = (p isa T && push!(found, p); foreach(visit, p.plots))
    foreach(axis -> foreach(visit, axis.scene.plots), _axes(fig))
    return found
end

@testset "apply gives a new table, shaped by what its function returns" begin
    plot = @plot data(_trees) * mapping(:diameter, :height; color = binned(:species)) begin
        m = apply(:height => mean)
        r = apply(:height => (h -> h .- mean(h)) => :offset)
        t = apply(:height => (h -> (; low = minimum(h), heights = h)))
    end
    found = results(plot)
    ## A single value gives one row for each group, named after its source.
    @test found.m.species == ["oak", "pine"]
    @test found.m.height ≈ [37 / 3, 22.5]
    ## A vector gives a value for each row, and keeps the other columns of the rows.
    @test found.r.diameter == [10, 20, 40, 10, 30]
    @test found.r.offset ≈ [10, 12, 15, 20, 25] .- [37 / 3, 37 / 3, 37 / 3, 22.5, 22.5]
    ## A named tuple gives its own columns, and a single value repeats on each row.
    @test found.t.low == [10, 10, 10, 20, 20]
    ## A result keeps the roles of the columns it has.
    @test getfield(found.m, :named) == [:color => binned(:species)]
    @test getfield(found.m, :positional) == []
    @test getfield(found.r, :positional) == [:diameter, :height]
    @test_throws Exception results(@plot data(_trees) * mapping(:diameter, :height; color = binned(:species)) begin
        bad = apply(:height => (h -> [1.0]))
    end)
end

@testset "Without categories, apply sees all rows, and group adds a column to the groups" begin
    plot = @plot data(_trees) * mapping(:diameter, :height) begin
        all_rows = apply(:height => length => :n)
    end
    @test results(plot).all_rows.n == [5]
    plot = @plot data(_trees) * mapping(:diameter, :height; group = :diameter) begin
        by_diameter = apply(:height => length => :n)
        by_diameter * visual(Scatter)
    end
    @test results(plot).by_diameter.n == [2, 1, 1, 1]
    @test !any(((role, _),) -> role === :group, getfield(results(plot).by_diameter, :named))
end

@testset "scaled(:y) computes on the axis, and the result goes back to the data" begin
    plot = @plot data(_trees) * mapping(binned(:species), :height; color = binned(:species)) begin
        g = apply(scaled(:y) => mean)
        Axes(y = (; scale = log10))
    end
    @test results(plot).g.height ≈ [cbrt(10 * 12 * 15), sqrt(20 * 25)]
end

@testset "scaled reads any axis and the colour, with the scale of each" begin
    rows = (x = [1.0, 2.0], a = [1.0, 3.0], b = [10.0, 1000.0])
    of(plot) = only(results(plot).r.b)
    @test of(@plot data(rows) * mapping(:x, y = :a, y2 = :b) begin
        r = apply(scaled(:y2) => mean)
        Axes(y2 = (; scale = log10))
    end) ≈ 100
    @test of(@plot data(rows) * mapping(:x, y = :a, y2 = :b) begin
        r = apply(:b => mean)
        Axes(y2 = (; scale = log10))
    end) ≈ 505
    @test of(@plot data(rows) * mapping(:x, :a; color = :b) begin
        r = apply(scaled(:color) => mean)
        Scales(color = (; scale = log10))
    end) ≈ 100
end

@testset "A line reads the value of each row's group in a result" begin
    plot = @plot data(_trees) * mapping(:diameter, :height; marker = binned(:species)) begin
        m = apply(:height => mean)
        mapping(color = m.height => "mean") * visual(Scatter)
    end
    ## Each species is one Scatter plot: its trees share the colour of their species' mean.
    colors = [unique(points.color[] isa AbstractVector ? points.color[] : [points.color[]]) for points in _plots(Figure(plot), Scatter)]
    @test length.(colors) == [1, 1]
    @test colors[1] != colors[2]
end

@testset "A role in scaled reads the elements of the plot type" begin
    rows = (v = [1.0, 1.5, 2.5, 2.6, 2.7],)
    fig = Figure(data(rows) * mapping(:v; color = scaled(:y)) * visual(Hist; bins = [1.0, 2.0, 3.0]))
    bars = only(_plots(fig, BarPlot))
    @test last.(bars[1][]) == [2, 3]
    @test any(b -> b isa Colorbar, fig.content)
end

@testset "A role in pixels reads another role as it is drawn" begin
    darker(c) = RGBAf(0.5c.r, 0.5c.g, 0.5c.b, c.alpha)
    fig = Figure(data(_trees) * mapping(:diameter, :height; color = binned(:species),
        strokecolor = pixels(:color => darker)) * visual(Scatter))
    for points in _plots(fig, Scatter)
        fill = Makie.to_color(points.color[])
        @test Makie.to_color(points.strokecolor[]) ≈ darker(fill)
    end
end

@testset "A name after a function is the title of its value" begin
    plot = data(_trees) * mapping(:diameter, [:height, :diameter] => ((h, d) -> h / d) => :slenderness) * visual(Scatter)
    @test only(_axes(Figure(plot))).ylabel[] == "slenderness"
end

@testset "Smooth draws a curve for each group" begin
    fig = Figure(data(_trees) * mapping(:diameter, :height; color = binned(:species)) * visual(Smooth; span = 1.0, degree = 1))
    @test length(_plots(fig, Smooth)) == 2
end

@testset "Facets have a label for each column, and a Theme sets the appearance" begin
    rows = [(row..., site = site) for row in _trees for site in ("north", "south")]
    fig = Figure(data(rows) * mapping(:diameter, :height; col = :site) * visual(Scatter) * Theme(fontsize = 21))
    labels = [block.text[] for block in fig.content if block isa Label]
    @test "north" in labels && "south" in labels
    @test all(axis -> axis.xlabelsize[] == 21, _axes(fig))
end

@testset "In @plot, dotted operators on columns compute a value for each row" begin
    rows = (count = [2, 3], total = [4, 12], answer = ["yes", "no"])
    plot = @plot data(rows) * mapping(binned(:answer), :count ./ :total) begin
        visual(BarPlot)
    end
    fig = Figure(plot)
    @test last.(only(_plots(fig, BarPlot))[1][]) == [0.5, 0.25]
    @test only(_axes(fig)).ylabel[] == "count / total"
end

@testset "In a mapping of @plot, a dotted call computes for each row, and a call without the dot for each group" begin
    rows = (x = [1.0, 2.0, 3.0, 4.0], y = [1.0, 3.0, 10.0, 20.0], g = ["a", "a", "b", "b"])
    average(v) = sum(v) / length(v)
    double(v) = 2v
    plot = @plot data(rows) * mapping(:x; color = binned(:g)) begin
        mapping(y = double.(:y)) * visual(Scatter)
        mapping(y = average(:y)) * visual(Lines)
    end
    fig = Figure(plot)
    @test sort(reduce(vcat, [last.(p[1][]) for p in _plots(fig, Scatter)])) == [2, 6, 20, 40]
    ## The mean of each group repeats on each of its rows, so each line is flat at its group's mean.
    @test sort(reduce(vcat, [last.(p[1][]) for p in _plots(fig, Lines)])) == [2, 2, 15, 15]
end

@testset "Three positions draw in a 3D axis" begin
    rows = (x = [0.0, 1.0, 2.0], y = [1.0, 0.0, 1.0], z = [0.0, 1.0, 4.0])
    fig = Figure(data(rows) * mapping(:x, :y, :z) * visual(Scatter))
    @test count(block -> block isa Axis3, fig.content) == 1
    @test isempty(_axes(fig))
    ## The settings of a flat axis in a theme leave the 3D axis alone.
    themed = Figure(data(rows) * mapping(:x, :y, :z) * visual(Scatter) * Theme(Axis = (; topspinevisible = false)))
    @test count(block -> block isa Axis3, themed.content) == 1
    ## The third position of a filled contour is its value, so it draws in a flat axis.
    grid = [(x = x, y = y, v = x * y) for x in 0.0:1.0:3.0 for y in 0.0:1.0:3.0]
    @test length(_axes(Figure(data(grid) * mapping(:x, :y, :v) * visual(Contourf)))) == 1
end

@testset "A value of a result that is not an array repeats on each row" begin
    rows = [(g = "a", v = 1.0), (g = "a", v = 2.0), (g = "b", v = 3.0)]
    shape(v) = (; piece = [Makie.Polygon(Point2f[(0, 0), (1, 0), (1, sum(v))])])
    plot = @plot data(rows) * mapping(color = binned(:g)) begin
        r = apply(:v => shape)
        mapping(r.piece) * visual(Poly)
    end
    pieces = results(plot).r.piece
    @test length(pieces) == 2 && all(piece -> piece isa Makie.Polygon, pieces)
end

@testset "apply(f) passes the group as the kind of table given to data" begin
    tallest(rows) = argmax(row -> row.height, rows)
    result = results(@plot data(_trees) * mapping(:diameter, :height; color = binned(:species)) begin
        t = apply(tallest)
        t * visual(Scatter)
    end)[:t]
    @test length(result.height) == 2
    kinds = unique(row.species for row in _trees)
    share(rows) = [(species = s, share = count(r -> r.species == s, rows) / length(rows)) for s in kinds]
    shares = results(@plot data(_trees) begin
        s = apply(share)
        s * mapping(binned(:species), :share) * visual(BarPlot)
    end)[:s]
    @test sum(shares.share) ≈ 1
end

@testset "Arguments by place fill the names of a form of the plot type, and a title after a formula replaces its own" begin
    placed(layer) = Grafico.place_arguments(layer).positional
    @test placed(mapping(:a) * mapping(:b) * visual(Scatter)) == [:a, :b]
    @test placed(mapping(:a) * mapping(y = :b) * visual(Scatter)) == [:a, :b]
    @test placed(mapping(:a) * visual(Scatter)) == [:a]
    @test placed(mapping(:t; lower = :lo, upper = :hi) * visual(Band)) == [:t, :lo, :hi]
    @test placed(mapping(:lo, :hi) * visual(HSpan)) == [:lo, :hi]
    ## The same argument by place and by name, or mapped and fixed, is an error.
    @test_throws ErrorException placed(mapping(:a, :b) * mapping(y = :c) * visual(Scatter))
    @test_throws ErrorException placed(mapping(:a, :b) * visual(Makie.Text; x = 1))
    @test_throws ErrorException placed(mapping(x = :a) * visual(Scatter))
    rows = (answer = ["yes", "maybe"],)
    plot = @plot data(rows) * mapping(binned(:answer), length.(:answer) => :size) begin
        visual(Scatter)
    end
    fig = Figure(plot)
    @test only(_axes(fig)).ylabel[] == "size"
    @test last.(only(_plots(fig, Scatter))[1][]) == [3, 5]
end

@testset "A drawn line with apply computes, as a named one does" begin
    fig = Figure(@plot data(_trees) * mapping(:diameter; color = binned(:species)) begin
        apply(:diameter => mean) * visual(VLines)
    end)
    @test sum(p -> length(p[1][]), _plots(fig, VLines)) == 2
end

@testset "Without @plot, apply steps chain and a result draws in the columns it names" begin
    ## A binned position splits the rows of an apply, so the bars map a column that the apply makes.
    counted = data(_trees) * mapping(group = :species) *
        apply(:species => (s -> (; kind = first(s), count = length(s)))) * apply([:kind, :count] => ((k, n) -> (; name = k, share = n ./ sum(n)))) *
        mapping(binned(:name), :share) * visual(BarPlot)
    @test sum(last.(only(_plots(Figure(counted), BarPlot))[1][])) ≈ 1
    fitted = data(_trees) * mapping(:diameter, :height; color = binned(:species)) *
        apply([:diameter, :height] => ((d, h) -> (; diameter = d, height = sum(h) / sum(d) .* d))) * visual(Lines)
    @test length(_plots(Figure(fitted), Lines)) == 2
    removed = data(_trees) * mapping(:diameter, :height; color = binned(:species)) * mapping(color = nothing) * visual(Scatter)
    @test length(_plots(Figure(removed), Scatter)) == 1
    ## `mapping(x = nothing)` drops a positional x from the header or an earlier mapping, ungrouping apply.
    ungrouped = @plot data(_trees) * mapping(binned(:species), :height) begin
        visual(BoxPlot)
        top = mapping(x = nothing) * apply(:height => maximum => :max_h)
        mapping(y = top.max_h) * visual(HLines)
    end
    @test results(ungrouped).top.max_h == [25.0]
    @test length(_plots(Figure(ungrouped), HLines)) == 1
    chained = data(_trees) * mapping(binned(:species), :height) * mapping(x = nothing) * apply(:height => maximum => :max_h)
    @test Grafico.resolve(chained, nothing, _ -> Dict{Symbol,Any}()).max_h == [25.0]
end

@testset "apply groups rows in the order of their first rows, and missing is a group of its own" begin
    rows = (; site = ["b", missing, "a", "b", missing], v = [1.0, 2.0, 3.0, 4.0, 5.0])
    columns = Grafico.table_of((; site = rows.site, v = rows.v))
    result = Grafico.Result(apply(:v => sum => :total), columns, Any[], Pair{Symbol,Any}[:group => :site])
    @test isequal(result.site, ["b", missing, "a"])
    @test result.total == [5.0, 7.0, 3.0]
    @test Grafico.group_rows([3, 1, 3, 2, 1]) == [[1, 3], [2, 5], [4]]
end

@testset "The limits of Axes change the viewport, never the rows that apply computes on" begin
    rows = (x = [1, 1, 2, 2], y = [0.0, 10.0, 5.0, 20.0])
    plot = @plot data(rows) * mapping(:x, :y; group = :x) begin
        m = apply(:y => mean)
    end
    @test results(plot).m.y == [5.0, 12.5]
    @test results(plot * Axes(y = (; limits = (1, 15)))).m.y == [5.0, 12.5]
    drawn = data(rows) * mapping(:x, :y; group = :x) * apply(:y => mean) * visual(Scatter) * Axes(y = (; limits = (1, 15)))
    fig = Figure(drawn)
    @test last.(only(_plots(fig, Scatter))[1][]) == [5.0, 12.5]
    @test only(_axes(fig)).limits[][2] == (1, 15)
end

@testset "A formula reads a column of the input that nothing else maps" begin
    items = (x = [1.0, 1.0, 2.0], y = [1.0, 2.0, 3.0], width = [2.0, 4.0, 7.0])
    plot = @plot mapping(:x, :y) begin
        visual(Scatter)
        mapping(x = binned(:x), y = mean(:width)) * visual(Lines)
    end
    @test only(plots_of(Figure(plot, items), Lines))[1][] == [Point2(1, 3), Point2(2, 7)]
end
