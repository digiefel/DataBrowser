# The edits of a plot editor: each one gives a new plot, which the figure draws in place of the
# plot before it.

# Two items, each with the points of its data, as `data(items)` takes them.
editing_items = (; data=(; x=[[1.0, 2.0, 3.0], [1.0, 2.0]], y=[[2.0, 4.0, 6.0], [3.0, 5.0]]))
# A value of a mapping, as the editor gives it, such as `:data.x`.
mapped(code) = only(Grafico.evaluate_code("@plot mapping($code)").lines).layers.layer.positional[1]

@testset "A line without a mapping draws nothing until it has one" begin
    plot = Grafico.add_line(Graphic(Grafico.PlotLine[]; header=mapping()), visual(Scatter))
    fig = figure(plot, editing_items)
    @test isempty(plots_of(fig, Scatter))
    source = Grafico.graphic(fig)
    source[] = Grafico.set_mapping(Grafico.set_mapping(plot, nothing, :x, mapped(":data.x")), nothing, :y, mapped(":data.y"))
    @test last.(only(plots_of(fig, Scatter))[1][]) ≈ [2, 4, 6, 3, 5]
end

@testset "A drawn line takes a second position" begin
    plot = Grafico.add_line(Graphic(Grafico.PlotLine[]; header=mapping(mapped(":data.x"))), visual(Scatter))
    fig = figure(plot, editing_items)
    source = Grafico.graphic(fig)
    source[] = Grafico.set_mapping(plot, 1, :y, mapped(":data.y"))
    points = only(plots_of(fig, Scatter))[1][]
    @test first.(points) ≈ [1, 2, 3, 1, 2]
    @test last.(points) ≈ [2, 4, 6, 3, 5]
end

@testset "Removing a position keeps the other positions" begin
    plot = Graphic(Grafico.PlotLine[]; header=mapping(mapped(":data.x"), mapped(":data.y")))
    only_y = Grafico.set_mapping(plot, nothing, :x, nothing).header
    @test isempty(only_y.positional)
    @test collect(keys(only_y.named)) == [:y]
    @test string(only_y.named[:y]) == ":data.y"
    only_x = Grafico.set_mapping(plot, nothing, :y, nothing).header
    @test collect(keys(only_x.named)) == [:x]
    @test isempty(Grafico.set_mapping(Grafico.set_mapping(plot, nothing, :y, nothing), nothing, :x, nothing).header.named)
end

@testset "A line waits until its mapping has all its arguments" begin
    plot = Grafico.add_line(Graphic(Grafico.PlotLine[]; header=mapping()), visual(Lines))
    with_x = Grafico.set_mapping(plot, nothing, :x, mapped(":data.x"))
    fig = figure(with_x, editing_items)
    source = Grafico.graphic(fig)
    @test isempty(plots_of(fig, Lines))
    source[] = Grafico.set_mapping(with_x, nothing, :y, mapped(":data.y"))
    @test length(plots_of(fig, Lines)) == 1
    ## A second axis needs a value for each argument of the plot type too.
    band = @plot mapping(x = :data.x) begin
        mapping(y = :data.y) * visual(Lines)
        mapping(lower2 = :data.y) * visual(Band)
    end
    fig = figure(band, editing_items)
    @test length(plots_of(fig, Lines)) == 1 && isempty(plots_of(fig, Band))
end

@testset "An edit draws a new plot when a value changes its type, and keeps the order of the lines" begin
    lines(; settings...) = @plot mapping(1:3, [2.0, 4.0, 6.0]) begin
        visual(Lines; settings...)
        visual(Scatter)
    end
    fig = figure(lines())
    source = Grafico.graphic(fig)
    axis, line, points = only(axes_of(fig)), only(plots_of(fig, Lines)), only(plots_of(fig, Scatter))
    drawn() = [plot for plot in axis.scene.plots if plot isa Union{Lines, Scatter}]
    ## Makie drew the line with one color, so it cannot take a color for each point.
    source[] = lines(color = [1.0, 2.0, 3.0])
    @test only(axes_of(fig)) === axis
    colored = only(plots_of(fig, Lines))
    @test colored !== line && colored.color[] == [1.0, 2.0, 3.0]
    ## The points, which the edit leaves alone, stay the same plot, above the new line.
    @test drawn() == [colored, points]
    source[] = lines()
    @test only(plots_of(fig, Lines)) !== colored
    @test drawn() == [only(plots_of(fig, Lines)), points]
end

@testset "The code of a plot gives its roles in the same order" begin
    plot = Grafico.evaluate_code("@plot mapping(x = :a, y = :b, color = :c) * visual(Scatter)")
    again = Grafico.evaluate_code(repr(plot))
    @test repr(again) == repr(plot)
end
