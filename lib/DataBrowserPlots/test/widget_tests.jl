@testitem "the colors and symbols of a plot have widgets in a code view" begin
    using DataBrowserAPI, DataBrowserCore, DataBrowserPlots, Makie
    using DataBrowserAPI: widget, choices
    # Every way to write a color gives the same kind of value: red, green, blue and the opacity.
    @test widget("#f80") == widget("#ff8800") == widget(Makie.Colors.var"@colorant_str", "#ff8800") == (:color => "#ff8800ff")
    @test widget(RGBf, 1, 0, 0) == widget(RGBAf, 1, 0, 0, 1) == (:color => "#ff0000ff")
    @test widget(tuple, :red, 0.5) == widget(tuple, "#ff0000", 0.5) == (:color => "#ff000080")
    @test widget(:red) == (:color => "#ff0000")
    @test widget("a text") === widget(tuple, :column, 0.5) === widget(:column) === nothing
    # `:gold` is a color and a colormap.
    @test first(widget(:gold)) === :color && any(==(:gold) ∘ first, choices(Val(:colormap)))
    @test widget(:dash) == (:choice => (; list=:linestyle, sample="3 3"))
    @test last(widget(:viridis)).list === :colormap && last(widget(:star5)).list === :marker
    @test widget(Makie.:(..), 0.5, 3) === :interval
    # Makie takes every symbol of the lists.
    @test all(((name, _),) -> Makie.to_colormap(name) isa Vector, choices(Val(:colormap)))
end
