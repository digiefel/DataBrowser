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
