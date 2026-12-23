# Arguments of plot types by name, mapped or fixed in `visual`.

@testset "An argument fixed in visual joins those mapped" begin
    rows = (h = [1.0, 2.0, 4.0],)
    fig = Figure(data(rows) * mapping(y = :h) * visual(Makie.Text; x = 102, text = "mean"))
    text = only(plots_of(fig, Makie.Text))
    @test first.(text[1][]) == [102, 102, 102]
    @test last.(text[1][]) == [1, 2, 4]
end

@testset "A visual with every argument fixed draws on its own, also in a plot with a header" begin
    fig = Figure(visual(Lines, [0, 1, 2], [0, 1, 4]; color = :red))
    @test last.(only(plots_of(fig, Lines))[1][]) == [0, 1, 4]
    rows = (a = [1.0, 2.0], b = [3.0, 4.0])
    fig = Figure(@plot data(rows) * mapping(:a, :b) begin
        visual(Scatter)
        visual(Lines, [0, 3], [0, 6])
    end)
    @test last.(only(plots_of(fig, Lines))[1][]) == [0, 6]
    @test last.(only(plots_of(fig, Scatter))[1][]) == [3, 4]
end

@testset "A line's own arguments replace those of the header" begin
    rows = (a = [1.0, 2.0], b = [3.0, 4.0], c = [5.0, 6.0])
    fig = Figure(@plot data(rows) * mapping(:a, :b) begin
        mapping(y = :c) * visual(Scatter)
        visual(Makie.Text; x = 0, text = "b")
    end)
    @test last.(only(plots_of(fig, Scatter))[1][]) == [5, 6]
    @test first.(only(plots_of(fig, Makie.Text))[1][]) == [0, 0]
end

@testset "Values of y alone make a histogram against the vertical axis" begin
    rows = (v = [1.0, 2.0, 2.5, 4.0],)
    hist = only(plots_of(Figure(data(rows) * mapping(y = :v) * visual(Hist)), Hist))
    @test hist.direction[] == :x
end

@testset "show_channels lists the arguments of each form by name" begin
    text = sprint(show_channels, Band)
    @test occursin("With the arguments x, lower, upper", text)
    @test occursin("lower →", text)
    @test occursin("by place", sprint(show_channels, Makie.Pie))
end
