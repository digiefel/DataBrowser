# Shapes: visuals with all their arguments fixed, moved by T, U and R, with units, and marks.

@testset "A visual that fixes all its arguments is a shape that T, U and R move" begin
    line = visual(Lines, [0, 1], [0, 0]; color = :tomato)
    moved = T(1, 2) * line
    @test moved isa AbstractMark
    @test boundingbox(moved) == (xmin = 1.0, xmax = 2.0, ymin = 2.0, ymax = 2.0)
    turned = R(π / 2) * line
    @test boundingbox(turned).ymax ≈ 1 && abs(boundingbox(turned).xmax) < 1e-6
    @test boundingbox(U(3) * line).xmax ≈ 3
    @test colorbuffer(figure(moved)) isa AbstractArray
    @test sprint(show, moved) == "T(1, 2) * visual(Lines, [0, 1], [0, 0]; color = :tomato)"
end

@testset "A visual that fixes all its arguments draws on its own" begin
    @test Grafico.draws_alone(visual(Lines, [0, 1], [0, 1]))
    @test colorbuffer(figure(visual(CircleMark; r = 1, color = :tomato))) isa AbstractArray
end

@testset "T, U and R place a whole plot that has data" begin
    graph = data((x = [0.0, 1.0], y = [0.0, 1.0])) * mapping(:x, :y) * visual(Lines)
    @test T(0.5, 0.5) * U(0.4) * graph isa Grafico._PlotMark
end

@testset "Marks of Grafico are shapes once all their fields are fixed" begin
    disk = T(2, 0) * visual(CircleMark; r = 1)
    @test boundingbox(disk).xmin ≈ 1 && boundingbox(disk).xmax ≈ 3
    rect = visual(RectMark; w = 2, h = 1)
    @test Grafico.fixed_shape(rect) isa AbstractMark
    @test boundingbox(Grafico.fixed_shape(rect)) == (xmin = -1.0, xmax = 1.0, ymin = -0.5, ymax = 0.5)
    slice = Grafico.fixed_shape(visual(SectorMark; r = 1, from = 0, to = π / 2))
    @test boundingbox(slice).xmin ≈ 0 && boundingbox(slice).ymax ≈ 1
end

@testset "Coordinates in pixels and relative to the panel are placed when drawn" begin
    tick = T(relative(0.5), relative(0.5)) * visual(Lines, [0, Grafico.pixels(20)], [0, 0])
    fig = figure(data((x = [0.0, 10.0], y = [0.0, 10.0])) * mapping(:x, :y) * visual(Scatter) + tick)
    placed = only(plots_of(fig, Grafico.PlacedMark))
    points = only(placed.plots)[1][]
    @test points[1] ≈ Point2(5.0, 5.0) atol = 0.5
    @test points[2][1] > points[1][1]
    @test sprint(show, relative(0.5) + Grafico.pixels(3)) == "pixels(3) + relative(0.5)"
end

@testset "scaled places a shape between categories" begin
    rows = [(; city = c, t = t) for (c, t) in zip(["a", "b", "c"], [1, 3, 2])]
    label = T(scaled(2.5), 2) * visual(Makie.Text, 0, 0; text = "between")
    fig = figure(data(rows) * mapping(binned(:city), :t) * visual(BarPlot) + label)
    text = only(only(plots_of(fig, Grafico.PlacedMark)).plots)
    @test first(text[1][])[1] ≈ 2.5

    ## Category names resolve through the axis scale, including arithmetic and reordered categories.
    mid = T((scaled("b") + scaled("c")) / 2, 2) * visual(Makie.Text, 0, 0; text = "bc")
    fig2 = figure(data(rows) * mapping(binned(:city; by = ["c", "a", "b"]), :t) * visual(BarPlot) + mid)
    text2 = only(only(plots_of(fig2, Grafico.PlacedMark)).plots)
    ## Under order ["c", "a", "b"], "c" is at 1 and "b" is at 3, so their midpoint is 2.0.
    @test first(text2[1][])[1] ≈ 2.0

    ## Offset from a named category, plus renamed label lookup.
    shifted = visual(Lines, [scaled("Oak") + 0.25, scaled("Pine") - 0.25], [1, 2])
    trees_small = [(species = s, h = h) for (s, h) in (("birch", 1.0), ("oak", 2.0), ("pine", 3.0))]
    ren = renamer("birch" => "Birch", "oak" => "Oak", "pine" => "Pine")
    fig3 = figure(data(trees_small) * mapping(binned(:species => ren), :h) * visual(BarPlot) + shifted)
    pts3 = only(only(plots_of(fig3, Grafico.PlacedMark)).plots)[1][]
    @test first.(pts3) ≈ [2.25, 2.75]

    ## Symbol and Bool categories work as well.
    sym_rows = [(k = k, v = v) for (k, v) in ((:alpha, 1.0), (:beta, 2.0))]
    fig4 = figure(data(sym_rows) * mapping(binned(:k), :v) * visual(BarPlot) + T(scaled(:beta), 1.5) * visual(Makie.Text, 0, 0; text = "b"))
    @test first(only(only(plots_of(fig4, Grafico.PlacedMark)).plots)[1][])[1] ≈ 2.0

    bool_rows = [(flag = f, v = v) for (f, v) in ((false, 1.0), (true, 2.0))]
    fig5 = figure(data(bool_rows) * mapping(binned(:flag), :v) * visual(BarPlot) + T(scaled(true), 1.5) * visual(Makie.Text, 0, 0; text = "t"))
    @test first(only(only(plots_of(fig5, Grafico.PlacedMark)).plots)[1][])[1] ≈ 2.0

    ## Unknown category (or symbol against string categories) produces a clear error.
    @test_throws ArgumentError figure(data(rows) * mapping(binned(:city), :t) * visual(BarPlot) + T(scaled("missing"), 1) * visual(Makie.Text, 0, 0; text = "x"))
    @test_throws ArgumentError figure(data(rows) * mapping(binned(:city), :t) * visual(BarPlot) + T(scaled(:a), 1) * visual(Makie.Text, 0, 0; text = "x"))
    @test sprint(show, (scaled("oak") + scaled("pine")) / 2) == "0.5 * scaled(\"oak\") + 0.5 * scaled(\"pine\")"
end

@testset "Shapes inside @plot read fields of named apply results" begin
    rows = [(species = s, height = h, site = site) for (s, h, site) in (
        ("birch", 10.0, "north"), ("birch", 12.0, "south"),
        ("oak", 14.0, "north"), ("oak", 16.0, "south"),
        ("pine", 20.0, "north"), ("pine", 26.0, "south"),
    )]

    ## 1-row panel summary feeding shapes (LineSegments, ScatterLines, Text) with scaled("oak") + pixels.
    annotated = @plot data(rows) * mapping(binned(:species), :height) begin
        visual(BoxPlot; width = 0.45)
        m = mapping(x = nothing) * apply(rs -> begin
            oak = sum(r.height for r in rs if r.species == "oak") / count(r -> r.species == "oak", rs)
            pine = sum(r.height for r in rs if r.species == "pine") / count(r -> r.species == "pine", rs)
            (; oak, pine, mid = (oak + pine) / 2, diff = round(pine - oak; digits = 1))
        end)
        visual(LineSegments,
            [scaled("oak") + 0.22, (scaled("oak") + scaled("pine")) / 2,
             (scaled("oak") + scaled("pine")) / 2, scaled("pine") - 0.22],
            [m.oak, m.oak, m.pine, m.pine];
            color = :gray35, linestyle = :dash)
        visual(ScatterLines,
            [(scaled("oak") + scaled("pine")) / 2, (scaled("oak") + scaled("pine")) / 2],
            [m.oak, m.pine];
            color = :crimson)
        T((scaled("oak") + scaled("pine")) / 2, m.mid) * T(pixels(8), 0) * visual(
            Makie.Text, 0, 0; text = "+$(m.diff) m", color = :crimson)
    end
    fig = figure(annotated)
    @test length(plots_of(fig, Grafico.PlacedMark)) == 3
    @test occursin("m.mid", repr(annotated))

    ## Multi-row apply result: draws one shape per group row.
    per_group = @plot data(rows) * mapping(binned(:species), :height) begin
        visual(BoxPlot)
        med = apply(:height => (v -> sum(v) / length(v)))
        T(scaled(med.species), med.height) * T(0, pixels(6)) *
            visual(Makie.Text, 0, 0; text = "$(round(med.height; digits = 1)) m")
    end
    fig_g = figure(per_group)
    @test length(plots_of(fig_g, Grafico.PlacedMark)) == 3

    ## Faceted plot: each facet draws its own shape from its facet's row of `m`.
    faceted = @plot data(rows) * mapping(binned(:species), :height; col = :site) begin
        visual(Scatter)
        top = mapping(x = nothing) * apply(:height => maximum => :max_h)
        T(scaled("pine"), top.max_h) * T(0, pixels(6)) * visual(Makie.Text, 0, 0; text = "max $(top.max_h)")
    end
    fig_f = figure(faceted)
    @test length(axes_of(fig_f)) == 2
    @test all(ax -> count(p -> p isa Grafico.PlacedMark, ax.scene.plots) == 1, axes_of(fig_f))

    ## Reactive Observable data updates result-driven shapes automatically.
    obs_rows = Observable(rows)
    live = @plot data(obs_rows) * mapping(binned(:species), :height) begin
        visual(Scatter)
        top = mapping(x = nothing) * apply(:height => maximum => :max_h)
        T(scaled("pine"), top.max_h) * visual(Makie.Text, 0, 0; text = "$(top.max_h)")
    end
    fig_live = figure(live)
    @test first(only(only(plots_of(fig_live, Grafico.PlacedMark)).plots)[1][])[2] ≈ 26.0
    obs_rows[] = [(species = s, height = 2h, site = site) for (s, h, site) in (
        ("birch", 10.0, "north"), ("oak", 14.0, "north"), ("pine", 30.0, "north"),
    )]
    @test first(only(only(plots_of(fig_live, Grafico.PlacedMark)).plots)[1][])[2] ≈ 60.0
end

struct Dumbbell
    x::Float64
    y::Float64
    len::Float64
end
Grafico.visual(d::Dumbbell) =
    visual(Lines, [d.x - d.len, d.x + d.len], [d.y, d.y]) +
    visual(CircleMark; x = d.x - d.len, y = d.y, r = 0.1) + visual(CircleMark; x = d.x + d.len, y = d.y, r = 0.1)

struct Cross
    size::Float64
end
Grafico.visual(c::Cross) = visual(Lines, [-c.size, c.size], [0, 0]) + visual(Lines, [0, 0], [-c.size, c.size])

@testset "A mark of your own draws one shape for each row" begin
    rows = (x = [1.0, 2.0], y = [1.0, 2.0], len = [0.2, 0.4], kind = ["a", "b"])
    fig = figure(data(rows) * mapping(:x, :y; len = :len, color = binned(:kind)) * visual(Dumbbell))
    ## The two disks of a row follow each other, so one `Poly` draws both; the line of the next row
    ## comes between the rows.
    @test length(plots_of(fig, Poly)) == 2
    ## A polygon draws its outline with lines of its own.
    lines = filter(p -> !(p.parent isa Poly), plots_of(fig, Lines))
    @test length(lines) == 2
    colours = unique(p.color[] for p in lines)
    @test length(colours) == 2
    ## A mark without the fields x and y sits at the positions of its row. All the lines of the
    ## crosses follow each other, so one `Lines` draws them, with a point `NaN` between two lines.
    fig = figure(data(rows) * mapping(:x, :y) * visual(Cross; size = 0.1))
    points = only(p for p in plots_of(fig, Lines) if !(p.parent isa Poly))[1][]
    @test count(p -> isnan(p[1]), points) == 3
    @test sort(unique(round.(first.(filter(p -> !isnan(p[1]), points)); digits = 6))) ≈ [0.9, 1.0, 1.1, 1.9, 2.0, 2.1]
end

@testset "One plot draws the shapes of a mark drawn for each row, with a colour for each" begin
    rows = (x = [1.0, 2.0, 3.0], y = [1.0, 2.0, 3.0], v = [0.0, 0.5, 1.0])
    fig = figure(data(rows) * mapping(:x, :y; color = :v) * visual(CircleMark; r = 0.1))
    disks = only(plots_of(fig, Poly))
    @test length(disks[1][]) == 3
    @test length(unique(disks.color[])) == 3
end

@testset "An editor moves the place of a label" begin
    label = T(0.2, 0.3) * visual(Makie.Text, 0, 0; text = "peak")
    @test Grafico.mark_handles(label) == [(; name = :place, x = (0.2, :data), y = (0.3, :data))]
    moved = Grafico.move_mark(label, :place, 0.9, 0.9; unit = :relative)
    @test moved.attributes.align == (:right, :top)
end

@testset "A number of a channel computes as the number it holds" begin
    @test Grafico.XChannel(1) + 2 == 3.0
    @test 2 * Grafico.DeltaXChannel(1.5) == 3.0
    @test cos(Grafico.XChannel(0)) == 1.0
    @test Grafico.XChannel(1) + Grafico.pixels(3) == Grafico._measure(1) + Grafico.pixels(3)
    @test Grafico.channel_value(Grafico.ColorChannel(:red)) == Makie.RGBAf(1, 0, 0, 1)
end

struct Badge
    size::Grafico.SizeChannel
    tint::Grafico.ColorChannel
    label::String
end
Grafico.visual(b::Badge) = visual(CircleMark; r = Grafico.pixels(b.size), color = b.tint) + visual(Makie.Text, 0, 0; text = b.label)

@testset "The type of a field of a mark says which scale its column goes through" begin
    @test Grafico.mark_channel(Badge, :size) === Grafico.SizeChannel
    @test Grafico.mark_channel(Badge, :tint) === Grafico.ColorChannel
    @test Grafico.mark_channel(Badge, :label) === nothing
    @test Grafico.mark_channel(Badge, :color) === Grafico.ColorChannel
    rows = (x = [1.0, 2.0], y = [1.0, 2.0], v = [1.0, 10.0], c = ["a", "b"], name = ["p", "q"])
    fig = figure(data(rows) * mapping(:x, :y; size = :v, tint = binned(:c), label = :name) * visual(Badge))
    @test sort([only(t.text[]) isa AbstractString ? only(t.text[]) : t.text[] for t in plots_of(fig, Makie.Text)]) == ["p", "q"]
    polys = [only(p.plots) for p in plots_of(fig, Grafico.PlacedMark) if only(p.plots) isa Poly]
    @test length(unique(p.color[] for p in polys)) == 2
    widths = [Makie.widths(Makie.data_limits(p))[1] for p in polys]
    @test widths[1] < widths[2]
end

@testset "A line of a plot with scaled coordinates sits between categories" begin
    rows = [(; city = c, t = t) for (c, t) in zip(["a", "b", "c"], [1, 3, 2])]
    bracket = visual(Lines, scaled.([2, 2, 3, 3]), [3.2, 3.5, 3.5, 3.2])
    plot = @plot data(rows) * mapping(binned(:city), :t) begin
        visual(BarPlot)
        bracket
    end
    line = only(only(plots_of(figure(plot), Grafico.PlacedMark)).plots)
    @test first.(line[1][]) ≈ [2, 2, 3, 3]
end

@testset "A mapped rotation reaches the markers unchanged" begin
    rows = [(; x = i, y = i, angle = a) for (i, a) in enumerate([0.0, 1.0, 2.5])]
    plot = data(rows) * mapping(:x, :y; rotation = :angle) * visual(Scatter)
    scatter = only(plots_of(figure(plot), Scatter))
    @test Makie.to_value(scatter.rotation) == Makie.to_rotation([0.0, 1.0, 2.5])
end
