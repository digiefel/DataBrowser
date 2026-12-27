# Columns put into bins with `binned`.

@testset "binned puts values into bins, by value or by range" begin
    @test Grafico.Binning(nothing)("oak") == Grafico.Bin("oak")
    @test Grafico.Binning([0, 5, 10])(7).value == 7.5
    @test Grafico.Binning([0, 5, 10])(10).value == 7.5
    @test ismissing(Grafico.Binning([0, 5, 10])(11))
    @test string(Grafico.Binning([0, 5, 10])(2)) == "0.0–5.0"
end

@testset "Strings in a role with a scale have to be binned" begin
    rows = (name = ["a", "b"], v = [1.0, 2.0])
    @test_throws "binned" Figure(data(rows) * mapping(:name, :v) * visual(Scatter))
    @test_throws "binned" Figure(data(rows) * mapping(:v, :v; color = :name) * visual(Scatter))
    fig = Figure(data(rows) * mapping(binned(:name), :v; color = binned(:name)) * visual(Scatter))
    @test length(plots_of(fig, Scatter)) == 2
    ## Roles without a scale take any column.
    @test Figure(data(rows) * mapping(:v, :v; group = :name) * visual(Lines)) isa Figure
end

@testset "Equal values share a bin, wherever they lie in memory" begin
    rows = (name = split("oak,oak,pine,pine", ","), x = [1.0, 2.0, 1.0, 2.0], y = [1.0, 2.0, 3.0, 4.0])
    lines = plots_of(Figure(data(rows) * mapping(:x, :y; color = binned(:name)) * visual(Lines)), Lines)
    @test [length(line[1][]) for line in lines] == [2, 2]
    @test hash(Grafico.Bin(rows.name[1])) == hash(Grafico.Bin(rows.name[2]))
end

@testset "A number of bins divides the range of the column" begin
    rows = (length = [10.0, 0.0, 4.0, 1.0, 2.0], height = [5.0, 1.0, 4.0, 3.0, 2.0])
    plot = @plot data(rows) * mapping(binned(:length, 5), mean(:height)) * visual(Lines)
    line = only(plots_of(Figure(plot), Lines))
    @test line[1][] == [Point2(1.0, 2.0), Point2(3.0, 2.0), Point2(5.0, 4.0), Point2(9.0, 5.0)]
    ## Points without a mean lie in the same bins.
    scatter = only(plots_of(Figure(data(rows) * mapping(binned(:length, 5), :height) * visual(Scatter)), Scatter))
    @test first.(scatter[1][]) == [9.0, 1.0, 5.0, 1.0, 3.0]
    @test repr(binned(:length, 5)) == "binned(:length, 5)"
end

@testset "Bins of a scale are equally wide on the axis" begin
    rows = (length = [1.0, 10000.0, 20.0, 2.0, 500.0], height = [1.0, 5.0, 3.0, 3.0, 4.0])
    edges, own = Figure(@plot data(rows) * mapping(:length, :height) begin
        mapping(x = binned(scaled(:x), 0:2:4)) * visual(Scatter)
        mapping(x = binned(scaled(:x))) * visual(Scatter)
        Axes(x = (; scale = log10))
    end) |> fig -> [first.(p[1][]) for p in plots_of(fig, Scatter)]
    @test edges ≈ [10, 1000, 10, 10, 1000]
    @test own == rows.length
    ## In a line of the block, `scaled(:x)` is the x of the header.
    fig = Figure(@plot data(rows) * mapping(:length, :height) begin
        mapping(x = binned(scaled(:x), 4), y = maximum(:height)) * visual(Lines)
        Axes(x = (; scale = log10))
    end)
    @test only(plots_of(fig, Lines))[1][] ≈ [Point2(sqrt(10), 3), Point2(10^1.5, 3), Point2(10^2.5, 4), Point2(10^3.5, 5)]
    ## Another role reads the x that is drawn.
    colored = Figure(@plot data(rows) * mapping(:length, :height; color = binned(scaled(:x), 2)) begin
        visual(Scatter)
        Axes(x = (; scale = log10))
    end)
    @test sort([length(p[1][]) for p in plots_of(colored, Scatter)]) == [2, 3]
    ## Without bins, it is the logarithm itself.
    colors(color) = only(plots_of(Figure(data((; rows..., logarithm = log10.(rows.length))) * mapping(:length, :height; color) *
        visual(Scatter) * Axes(x = (; scale = log10))), Scatter)).color[]
    @test colors(scaled(:x)) == colors(:logarithm)
    @test_throws "the plot has no other x" Figure(@plot data(rows) * mapping(binned(scaled(:x), 5), :height) * visual(Scatter))
end

@testset "Bars stand on the binned argument" begin
    rows = (name = ["a", "b"], v = [1.0, 2.0])
    upright = only(plots_of(Figure(data(rows) * mapping(binned(:name), :v) * visual(BarPlot)), BarPlot))
    @test upright.direction[] == :y
    lying = only(plots_of(Figure(data(rows) * mapping(x = :v, y = binned(:name)) * visual(BarPlot)), BarPlot))
    @test lying.direction[] == :x
    @test last.(lying[1][]) == [1.0, 2.0]
    @test_throws "binned" Figure(data(rows) * mapping(:v, :v) * visual(BarPlot))
end

@testset "Binned columns print as the code that makes them" begin
    @test repr(binned(:species)) == "binned(:species)"
    @test repr(binned(:diameter, 0:10:20)) == "binned(:diameter, [0, 10, 20])"
    @test repr(binned(:species; by = :count, rev = true)) == "binned(:species; by = :count, rev = true)"
end

@testset "binned sorts categories by column stat, count, data order, function, or list" begin
    rows = [
        (species = "oak", height = 14.0),
        (species = "oak", height = 16.0),
        (species = "birch", height = 22.0),
        (species = "pine", height = 8.0),
        (species = "pine", height = 10.0),
        (species = "pine", height = 12.0),
    ]
    xticks_labels(plt) = only(axes_of(Figure(plt))).xticks[][2]

    ## By aggregation of another column (mean height: pine=10, oak=15, birch=22).
    avg(v) = sum(v) / length(v)
    @test xticks_labels(data(rows) * mapping(binned(:species; by = :height => avg), :height) * visual(Scatter)) == ["pine", "oak", "birch"]
    @test xticks_labels(data(rows) * mapping(binned(:species; by = :height => avg, rev = true), :height) * visual(Scatter)) == ["birch", "oak", "pine"]

    ## By frequency (:count: birch=1, oak=2, pine=3).
    @test xticks_labels(data(rows) * mapping(binned(:species; by = :count, rev = true), :height) * visual(Scatter)) == ["pine", "oak", "birch"]

    ## By data appearance order (:data: oak, birch, pine).
    @test xticks_labels(data(rows) * mapping(binned(:species; by = :data), :height) * visual(Scatter)) == ["oak", "birch", "pine"]

    ## By function of category name (string length: oak=3, pine=4, birch=5).
    @test xticks_labels(data(rows) * mapping(binned(:species; by = length), :height) * visual(Scatter)) == ["oak", "pine", "birch"]

    ## By explicit list, and works inside @plot.
    p = @plot data(rows) * mapping(binned(:species; by = :height => avg, rev = true), :height) begin
        visual(BoxPlot)
    end
    @test xticks_labels(p) == ["birch", "oak", "pine"]
end

@testset "Bins of numbers sit at their values, beside the rows they come from" begin
    rows = (d = [1.0, 2.0, 6.0, 7.0], h = [1.0, 3.0, 5.0, 7.0])
    spread(h) = (; h = sum(h) / length(h), e = (maximum(h) - minimum(h)) / 2)
    fig = Figure(@plot data(rows) begin
        mapping(:d, :h) * visual(Scatter)
        m = apply(:h => spread) * mapping(x = binned(:d, 0:5:10))
        m * mapping(y = :h, error = :e) * visual(Errorbars)
    end)
    bars = only(plots_of(fig, Errorbars))
    @test sort(first.(bars[1][])) == [2.5, 7.5]
    @test length(axes_of(fig)) == 1
end

@testset "An error of a mapping names what is wrong with it" begin
    rows = (length = [1.0, 2.0], height = [3.0, 4.0])
    draw(mapped) = Figure(data(rows) * mapped * visual(Scatter))
    @test_throws "no column `lenght`. Its columns are `length` and `height`" draw(mapping(:lenght, :height))
    @test_throws "Write a colon before a name, such as `:length`" draw(mapping(length, :height))
    @test_throws "no role `colour`" draw(mapping(:length, :height; colour = :height))
end
