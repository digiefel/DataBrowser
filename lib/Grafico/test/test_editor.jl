# The editor of a figure: each test edits a figure as a plot editor does, with commands, and looks at
# the figure and at the state that the plot editor shows.

run_edit(fig, cmd; settings...) =
    (editor = Grafico.editor(fig); editor(Dict("cmd" => cmd, (string(k) => v for (k, v) in settings)...)); editor.error)
shown_state(fig) = Grafico.editor(fig)(Dict("cmd" => "read_state"))
id(x) = UInt64(objectid(x))
# What the undo and redo buttons do: `false` if there is nowhere to go.
function step_to!(fig, step)
    shown_state(fig)[step] === nothing && return false
    run_edit(fig, "seek"; to = step)
    return true
end
undo!(fig) = step_to!(fig, "previous_step")
redo!(fig) = step_to!(fig, "next_step")

@testset "An edit changes the plot and its code, and one whose code does not parse leaves both" begin
    rows = [(x = Float64(i), y = Float64(i)^1.5, grp = iseven(i) ? "even" : "odd") for i in 1:8]
    fig = Figure(@plot data(rows) * mapping(:x, :y; color = binned(:grp)) begin
        visual(Scatter; markersize = 8, color = :steelblue)
    end)
    source = Grafico.graphic(fig)
    state = shown_state(fig)
    @test state["has_grafico"]
    @test state["available_columns"] == ["grp", "x", "y"]
    @test startswith(state["code"], "@plot data(")

    # The code holds the value of the expression that the user typed.
    @test run_edit(fig, "set_visual"; layer_id = 1, key = "markersize", expr = "6 * 4") === nothing
    @test occursin("markersize = 24", shown_state(fig)["code"])
    run_edit(fig, "add_layer"; plottype_expr = "Lines")
    run_edit(fig, "move_layer"; layer_id = 2, delta = -1)
    @test occursin(r"visual\(Lines\)\n.*visual\(Scatter", repr(source[]))
    run_edit(fig, "set_axes"; key = "xscale", expr = "log10")
    @test only(axes_of(fig)).xscale[] === log10

    before = source[]
    @test run_edit(fig, "set_visual"; layer_id = 2, key = "markersize", expr = "1 + * )") isa String
    @test source[] === before
    @test shown_state(fig)["error"] isa String
    @test run_edit(fig, "set_visual"; layer_id = 2, key = "markersize", expr = "12") === nothing
    @test shown_state(fig)["error"] === nothing

    code = Grafico.editor(fig)(Dict("cmd" => "request_code", "include_imports" => true, "include_figure" => true))
    @test startswith(code, "using Makie, Grafico")
    @test occursin("fig = Figure(plot)", code)
end

@testset "The state follows the edits and the code" begin
    fig = Figure(@plot data((; x = 1:3, y = 1:3)) * mapping(:x, :y) * visual(Scatter; markersize = 9))
    states = Any[]
    Makie.on(state -> push!(states, state), Grafico.editor(fig).state)
    run_edit(fig, "set_visual"; layer_id = 1, key = "markersize", expr = "20")
    @test occursin("markersize = 20", only(states)["code"])
    source = Grafico.graphic(fig)
    source[] = Grafico.set_visual(source[], 1, :markersize, 30)
    @test occursin("markersize = 30", last(states)["code"])
end

@testset "Undo and redo edits of a figure of Makie alone" begin
    fig = Figure(size = (300, 200))
    ax = Axis(fig[1, 1]; title = "Wind")
    dots = scatter!(ax, 1:3; color = :red)
    @test !undo!(fig)
    run_edit(fig, "set_axis_attr"; axis_id = id(ax), key = "title", expr = "\"Rain\"")
    # A drag sends many edits of one setting, and they are undone together.
    for color in (":blue", ":green")
        run_edit(fig, "set_plot_attr"; plot_id = id(dots), key = "color", expr = color)
    end
    run_edit(fig, "add_mark"; axis_id = id(ax), code = "hlines!(ax, 2)")
    run_edit(fig, "set_layout_attr"; key = "colgaps", expr = "3")
    # An edit that fails is not on the timeline.
    run_edit(fig, "set_plot_attr"; plot_id = id(dots), key = "color", expr = "no_such_name")
    shown() = (ax.title[], dots.color[] == Makie.to_color(:red), length(ax.scene.plots))
    @test shown() == ("Rain", false, 2)
    foreach(_ -> @test(undo!(fig)), 1:2)
    @test shown() == ("Rain", false, 1)
    @test undo!(fig)
    @test shown() == ("Rain", true, 1)
    @test undo!(fig)
    @test shown() == ("Wind", true, 1)
    @test !undo!(fig)
    foreach(_ -> redo!(fig), 1:4)
    @test shown() == ("Rain", false, 2)
    undo!(fig)
    # After a new edit, there is nothing to redo.
    run_edit(fig, "set_axis_attr"; axis_id = id(ax), key = "title", expr = "\"Sun\"")
    @test !redo!(fig)
end

@testset "An axis keeps its scale and limits when it can't take a new scale" begin
    fig = Figure()
    ax = Axis(fig[1, 1])
    lines!(ax, -1:1, -1:1)
    run_edit(fig, "set_axis_attr"; axis_id = id(ax), key = "limits", expr = "((-1, 1), nothing)")
    @test run_edit(fig, "set_axis_attr"; axis_id = id(ax), key = "xscale", expr = "log10") isa String
    @test ax.xscale[] === identity
    @test minimum(ax.finallimits[])[1] ≈ -1
end

@testset "Undo and redo edits of a plot" begin
    fig = Figure(@plot data((; x = 1:3, y = 1:3)) * mapping(:x, :y) * visual(Scatter; markersize = 9))
    source = Grafico.graphic(fig)
    first_plot = source[]
    run_edit(fig, "set_visual"; layer_id = 1, key = "markersize", expr = "20")
    run_edit(fig, "add_layer"; plottype_expr = "Lines")
    second_plot = source[]
    undo!(fig); undo!(fig)
    @test source[] === first_plot
    redo!(fig); redo!(fig)
    @test source[] === second_plot
    # A change from code is a step too, and replaces those that follow.
    undo!(fig)
    source[] = Grafico.set_visual(source[], 1, :color, :red)
    @test !redo!(fig)
    undo!(fig); undo!(fig)
    @test source[] === first_plot
end

@testset "A plot of other data is a step, which morphs from the plot before" begin
    plot_of(y) = @plot data((; x = 1:3, y)) * mapping(:x, :y) * visual(Scatter)
    fig = Figure(plot_of([1, 2, 3]))
    source = Grafico.graphic(fig)
    points() = only(p for p in Makie.collect_atomic_plots(only(axes_of(fig)).scene) if p isa Scatter && p.visible[])[1][]
    run_edit(fig, "set_visual"; layer_id = 1, key = "markersize", expr = "20")
    edited = source[]
    source[] = plot_of([3, 4, 5])
    history = Grafico.timeline(fig)
    Grafico.seek!(history, history.stop - 0.5)
    @test points() ≈ Point2f.(1:3, 2:4)
    Grafico.seek!(history, history.stop)
    @test points() ≈ Point2f.(1:3, 3:5)
    undo!(fig)
    @test source[] === edited

    # A separate animation keeps the edits, and becomes one step when an undo follows.
    animation = Grafico.plan(to(source => plot_of([3, 4, 5]); duration = 1))
    foreach(time -> Grafico.seek!(animation, time), (0.5, 1, 0.5, 0, 1))
    undo!(fig)
    @test source[] === edited
    undo!(fig)
    @test !undo!(fig)
end

# A cell that counts how often it is printed.
struct CountedCell end
const PRINTED_CELLS = Ref(0)
Base.show(io::IO, ::CountedCell) = (PRINTED_CELLS[] += 1; print(io, "cell"))

@testset "The editor reads the columns of a table once" begin
    table = (; x = 1:3, y = 1:3, other = fill(CountedCell(), 3))
    fig = Figure(@plot data(table) * mapping(:x, :y) * visual(Scatter))
    columns() = [c["name"] => c["samples"] for c in shown_state(fig)["columns"]]
    @test columns() == ["other" => ["cell"], "x" => ["1", "2", "3"], "y" => ["1", "2", "3"]]
    printed = PRINTED_CELLS[]
    run_edit(fig, "set_visual"; layer_id = 1, key = "markersize", expr = "20")
    columns()
    @test PRINTED_CELLS[] == printed
    Grafico.graphic(fig)[] = @plot data((; x = 4:6, y = 1:3)) * mapping(:x, :y) * visual(Scatter)
    @test columns() == ["x" => ["4", "5", "6"], "y" => ["1", "2", "3"]]
end

@testset "The timeline forgets the plots whose data takes too much memory" begin
    ## Each table has a column of 100 MB that the plot doesn't draw.
    plot_of(y) = @plot data((; x = 1:10, y = fill(y, 10), spectrum = [zeros(UInt8, 10^7) for _ in 1:10])) * mapping(:x, :y) * visual(Scatter)
    plots = map(plot_of, 1:5)
    fig = Figure(plots[1])
    source = Grafico.graphic(fig)
    for plot in plots[2:end]
        source[] = plot
        ## Without this, the changes would join, because they follow each other within a second.
        Grafico.editor(fig).last_edit = (; setting = nothing, time = 0.0, stop = 0.0)
    end
    undo!(fig); undo!(fig)
    @test source[] === plots[3]
    @test !undo!(fig)
end

@testset "A mark of a plot moves, hides and goes" begin
    fig = Figure(@plot data((; x = 1:5, y = 1:5)) * mapping(:x, :y) * visual(Scatter))
    source = Grafico.graphic(fig)
    run_edit(fig, "add_mark"; code = "T(2, 5) * visual(RectMark; w = 2, h = 6)")
    mark = only(shown_state(fig)["marks"])
    @test only(mark["handles"])["x"] == [2, false]
    run_edit(fig, "move_mark"; id = mark["id"], handle = "place", x = 2.5, y = nothing)
    @test occursin("T(2.5, 5) * visual(", repr(source[]))
    run_edit(fig, "set_layer_visible"; layer_id = mark["id"], visible = false)
    @test !only(shown_state(fig)["marks"])["visible"]
    run_edit(fig, "remove_layer"; layer_id = mark["id"])
    @test isempty(shown_state(fig)["marks"])
end

@testset "A shape moves to its place on an axis with large numbers, and its code has few digits elsewhere" begin
    for (offset, scale, value, expected) in ((0, identity, 2.123456789, 2.123), (1.0e7, identity, 1.0e7 + 2.123456789, 1.0e7 + 2.123), (0, log10, 2.123456789, 2.123))
        of_plot = Figure(@plot data((; x = offset .+ (1:5), y = 1:5)) * mapping(:x, :y) begin
            visual(Lines)
            Axes(x = (; scale))
        end)
        plain = Figure()
        lines!(Axis(plain[1, 1]; xscale = scale), offset .+ (1:5), 1:5)
        for (fig, code) in (of_plot => "T($(offset + 1), 2) * visual(RectMark; w = 1, h = 1)", plain => "text!(ax, $(offset + 1), 2; text = \"a\")")
            Makie.update_state_before_display!(fig)
            run_edit(fig, "add_mark"; code, axis_id = id(only(axes_of(fig))))
            run_edit(fig, "move_mark"; id = only(shown_state(fig)["marks"])["id"], handle = "place", x = value, y = nothing)
            mark = only(shown_state(fig)["marks"])
            @test only(mark["handles"])["x"][1] ≈ expected atol = 0.002 rtol = 0
            @test occursin(offset == 0 ? r"2\.12\d{0,3}[,)]" : r"1\.00000021\d{0,3}e7|10000002\.1\d{0,3}", mark["code"])
        end
    end
end

@testset "The user selects a point and a rectangle" begin
    fig = Figure(@plot data((; x = 1:3, y = 1:3)) * mapping(:x, :y) begin
        visual(Lines)
        visual(Scatter)
    end)
    editor, ax, dots = Grafico.editor(fig), only(axes_of(fig)), only(plots_of(fig, Scatter))
    @test editor(Dict("cmd" => "select", "plot_id" => id(dots), "index" => 2)) == 2
    @test editor.selection[] == (dots, 2)
    editor(Dict("cmd" => "select_brush", "axis_id" => id(ax), "rect" => [0, 1, 2, 3], "plots" => [(id(dots), [1, 2])]))
    @test editor.brush_selection[].axis === ax
    @test only(editor.brush_selection[].plots) == (dots => [1, 2])
end

@testset "A block lands where its preview shows it, and undo moves it back" begin
    fig = Figure(size = (900, 600))
    left = Axis(fig[1, 1])
    lines!(left, 1:5, 1:5; label = "a")
    right = Axis(fig[1, 2])
    legend = Legend(fig[1, 3], left)
    colorbar = Colorbar(fig[2, 1:2]; vertical = false, limits = (0, 1))
    box(block) = (b = block.layoutobservables.computedbbox[]; Float32[minimum(b)..., widths(b)...])
    boxes() = box.(fig.content)
    start = boxes()

    split = only(Grafico.editor(fig)(Dict("cmd" => "layout_handles"))["splits"])
    change = Dict("kind" => "resize_split", "grid_id" => split["grid_id"], "is_vertical" => true, "index" => 1, "share" => 0.72)
    @test run_edit(fig, "change_layout"; change) === nothing
    @test box(left)[3] > 1.5 * box(right)[3]
    undo!(fig)

    places = [
        (legend, Dict("at" => "edge", "side" => "right")),
        (colorbar, Dict("at" => "edge", "side" => "bottom")),
        (legend, Dict("at" => "inside", "target_id" => id(right), "bbox_px" => Float32[600, 400, 60, 40])),
        (legend, Dict("at" => "beside", "side" => "top", "target_id" => id(left))),
        (left, Dict("at" => "swap", "target_id" => id(right))),
        (left, Dict("at" => "beside", "side" => "bottom", "target_id" => id(right))),
        (colorbar, Dict("at" => "beside_all", "side" => "right")),
    ]
    for (block, place) in places
        change = Dict("kind" => "move_block", "block_id" => id(block), "place" => place)
        preview = Dict(only(Grafico.editor(fig)(Dict("cmd" => "preview_layout", "changes" => [change]))))
        @test run_edit(fig, "change_layout"; change) === nothing
        @test all(b -> maximum(abs.(preview[id(b)] .- box(b))) < 2, fig.content)
        # Every row and column of the figure holds a block.
        spans = [c.span for c in fig.layout.content]
        @test all(row -> any(s -> row in s.rows, spans), 1:size(fig.layout)[1])
        @test all(col -> any(s -> col in s.cols, spans), 1:size(fig.layout)[2])
    end
    moved = boxes()
    foreach(_ -> undo!(fig), places)
    @test boxes() ≈ start
    foreach(_ -> redo!(fig), places)
    @test boxes() ≈ moved
end

@testset "A legend moved inside a plot and back has no alignment left" begin
    rows = [(x = x, y = x + k, series = s) for (k, s) in enumerate(["alpha", "beta"]) for x in 1.0:4.0]
    fig = Figure(@plot data(rows) * mapping(:x, :y; color = binned(:series)) begin
        visual(Scatter)
        Theme(Legend = (; position = :right))
    end)
    legend() = only(filter(b -> b isa Legend, fig.content))
    settings() = Grafico.graphic(fig)[].theme.settings.Legend
    function move(place)
        change = Dict("kind" => "move_block", "block_id" => id(legend()), "place" => place)
        @test run_edit(fig, "change_layout"; change) === nothing
    end
    move(Dict("at" => "inside", "target_id" => id(only(axes_of(fig))), "bbox_px" => Float32[300, 300, 60, 40]))
    @test haskey(settings(), :halign)
    move(Dict("at" => "beside_all", "side" => "right"))
    @test !haskey(settings(), :halign) && !haskey(settings(), :valign)
end

@testset "Each scale, theme and mapping of the plot editor draws" begin
    rows = [(x = x, y = sin(x) + 2, series = s) for s in ("alpha", "beta") for x in 0.1:0.5:6]
    fig = Figure(@plot data(rows) * mapping(:x, :y; color = binned(:series)) begin
        visual(Scatter)
        visual(Lines)
        Scales(color = (; categories = ["alpha", "beta"]))
    end)
    for value in (":y", "binned(:series)")
        @test run_edit(fig, "set_mapping"; layer_id = nothing, role = "color", value_expr = value) === nothing
    end
    for (value, label) in (":y" => "y", "binned(:series)" => "series", ":x" => "x")
        @test run_edit(fig, "set_mapping"; layer_id = nothing, role = "x", value_expr = value) === nothing
        @test last(axes_of(fig)).xlabel[] == label
    end
    legends() = filter(b -> b isa Legend, fig.content)
    run_edit(fig, "set_legend"; key = "show", expr = "false")
    @test isempty(legends())
    run_edit(fig, "set_legend"; key = "show", expr = "true")
    @test length(legends()) == 1
    @test run_edit(fig, "set_theme"; base = "dark", key = "fontsize", expr = "20") === nothing
    @test only(legends()).labelsize[] == 20
    @test Makie.to_color(fig.scene.backgroundcolor[]).r < 0.25
    @test run_edit(fig, "set_theme"; base = nothing, key = "fontsize", expr = nothing) === nothing
    @test Makie.to_color(fig.scene.backgroundcolor[]).r > 0.9
end

@testset "The timeline of the edits plays them as an animation" begin
    rows = (; x = 1:3, y = 1:3)
    fig = Figure(@plot data(rows) * mapping(:x, :y) * visual(Scatter; markersize = 10))
    source, history = Grafico.graphic(fig), Grafico.timeline(fig)
    first_plot = source[]
    source[] = Grafico.set_visual(first_plot, 1, :markersize, 30)
    # During an animation, plots that wait for their turn are in the axis too, but hidden.
    size() = first(only(filter(p -> p.visible[], plots_of(fig, Scatter))).markersize[])
    @test Grafico.duration(history) == 1
    Grafico.seek!(history, 0.5)
    @test 10 < size() < 30
    # An edit between two steps starts from the closest one.
    Grafico.seek!(history, 0.1)
    run_edit(fig, "set_visual"; layer_id = 1, key = "color", expr = ":red")
    @test size() == 10
    @test Grafico.duration(history) == 1
    Grafico.seek!(history, 0)
    @test source[] === first_plot
    # After a move back, the same setting gets a step of its own.
    foreach(size -> run_edit(fig, "set_visual"; layer_id = 1, key = "markersize", expr = size), ("12", "14"))
    @test Grafico.duration(history) == 1
    run_edit(fig, "set_visual"; layer_id = 1, key = "alpha", expr = "0.5")
    Grafico.seek!(history, 1)
    run_edit(fig, "set_visual"; layer_id = 1, key = "alpha", expr = "0.7")
    @test Grafico.duration(history) == 2
    Grafico.seek!(history, 0)
    @test source[] === first_plot
    # A plot from code between two steps keeps the steps before it.
    Grafico.seek!(history, 1.5)
    source[] = Grafico.set_visual(first_plot, 1, :color, :blue)
    Grafico.seek!(history, 0)
    @test source[] === first_plot
    # An animation of the figure is one step.
    playback = Grafico.plan(to(fig => Grafico.set_visual(first_plot, 1, :markersize, 20); duration = 1))
    foreach(t -> Grafico.seek!(playback, t), 0:0.25:1)
    @test Grafico.duration(Grafico.timeline(fig)) == 1
    @test source[] !== first_plot
    Grafico.seek!(history, 0)
    @test source[] === first_plot
end

@testset "The blocks of a figure of Makie move along the timeline, and code can change them too" begin
    fig = Figure(size = (900, 600))
    left, right = Axis(fig[1, 1]; title = "Wind"), Axis(fig[1, 2])
    dots = scatter!(left, 1:3; markersize = 10)
    corner(block) = minimum(block.layoutobservables.computedbbox[])[1]
    start = corner(left)
    history = Grafico.timeline(fig)
    run_edit(fig, "change_layout"; change = Dict("kind" => "move_block", "block_id" => id(left),
        "place" => Dict("at" => "swap", "target_id" => id(right))))
    run_edit(fig, "set_plot_attr"; plot_id = id(dots), key = "markersize", expr = "20")
    moved = corner(left)
    Grafico.seek!(history, 0.5)
    @test corner(left) ≈ (start + moved) / 2 rtol = 0.05
    Grafico.seek!(history, 1.5)
    @test first(dots.markersize[]) ≈ 15
    @test corner(left) ≈ moved
    Grafico.seek!(history, 2)

    # Undo of a later edit keeps what code has set in between.
    dots.markersize = 40
    run_edit(fig, "set_axis_attr"; axis_id = id(left), key = "title", expr = "\"Rain\"")
    undo!(fig)
    @test (left.title[], first(dots.markersize[])) == ("Wind", 40)
    undo!(fig)
    @test first(dots.markersize[]) == 10

    # The timeline forgets the edits of what code has deleted.
    delete!(left, dots)
    run_edit(fig, "seek"; to = 0)
    @test corner(left) ≈ start
    Axis(fig[2, 1])
    @test Grafico.next_step(Grafico.timeline(fig)) == 3
end

@testset "A motion joins the end of a timeline, or leaves it as it was" begin
    x, y = Observable(0.0), Observable(5.0)
    timeline = Grafico.plan(to(x => 1.0; ease = identity, duration = 1))
    push!(timeline, to(x => 3.0, y => 7.0; ease = identity, duration = 2))
    @test Grafico.duration(timeline) == 3
    Grafico.seek!(timeline, 2)
    @test (x[], y[]) == (2.0, 6.0)
    @test (Grafico.previous_step(timeline), Grafico.next_step(timeline)) == (1, 3)
    @test_throws ArgumentError push!(timeline, together(to(x => 1.0), to(x => 2.0)))
    @test Grafico.duration(timeline) == 3
    Grafico.seek!(timeline, 0)
    @test (x[], y[]) == (0.0, 5.0)
    @test Grafico.previous_step(timeline) === nothing
end

@testset "The Observable that holds the plot of a figure holds each edit of it" begin
    plot = @plot data((; x = 1:3, y = 1:3)) * mapping(:x, :y) * visual(Scatter; markersize = 9)
    sizes(fig) = [p.markersize[][1] for p in plots_of(fig, Scatter)]
    @testset for shown in (Observable(plot), Observable{Grafico.ComposablePlot}(plot))
        fig = Figure(shown)
        @test run_edit(fig, "set_visual"; layer_id = 1, key = "markersize", expr = "20") === nothing
        @test sizes(fig) == [20]
        @test occursin("markersize = 20", repr(shown[]))
        @test undo!(fig)
        @test sizes(fig) == [9]
        shown[] = Grafico.set_visual(plot, 1, :markersize, 30)
        @test sizes(fig) == [30]
        @test undo!(fig)
        @test occursin("markersize = 9", repr(shown[]))
    end
end

@testset "The figure shows the last plot that it could draw, while the edits go on" begin
    fig = Figure(@plot data((; x = [1.0, 10, 100], y = [-1, 2, 3], c = ["a", "b", "a"])) * mapping(:x, :y; col = :c) begin
        visual(Scatter)
        Axes(x = (; scale = log10))
    end)
    source = Grafico.graphic(fig)
    has(text) = occursin(text, repr(source[]))
    @test length(axes_of(fig)) == 2
    ## Makie draws `ABLines` only on linear axes, and a logarithm needs positive values.
    @test run_edit(fig, "add_layer"; plottype_expr = "ABLines") isa String
    @test run_edit(fig, "set_axes"; key = "yscale", expr = "log10") isa String
    @test run_edit(fig, "add_layer"; plottype_expr = "Lines") isa String
    @test has("ABLines") && has("y = (; scale = log10)") && has("visual(Lines)")
    @test length(axes_of(fig)) == 2 && isempty(plots_of(fig, Lines))

    @test run_edit(fig, "remove_layer"; layer_id = 2) isa String
    @test run_edit(fig, "set_axes"; key = "yscale", expr = "nothing") === nothing
    @test length(axes_of(fig)) == 2 && length(plots_of(fig, Lines)) == 2

    ## Undo goes through the plots that the figure can't draw.
    @test undo!(fig) && has("y = (; scale = log10)") && shown_state(fig)["error"] isa String
    @test undo!(fig) && undo!(fig) && undo!(fig) && undo!(fig)
    @test !has("ABLines") && shown_state(fig)["error"] === nothing
    @test length(axes_of(fig)) == 2
end

@testset "The user repairs a plot that fails to draw from the start" begin
    rows = (; x = 1.0:3, y = [-1.0, 2, 3])
    fig = Grafico.editable_figure(@plot data(rows) * mapping(:x, :y) begin
        visual(Scatter)
        Axes(y = (; scale = log10))
    end)
    @test isempty(plots_of(fig, Scatter)) && shown_state(fig)["error"] isa String
    @test run_edit(fig, "set_axes"; key = "yscale", expr = "nothing") === nothing
    @test length(plots_of(fig, Scatter)) == 1
    @test undo!(fig) && !undo!(fig) && occursin("log10", repr(Grafico.graphic(fig)[]))
end

@testset "The user repairs an attribute that fails only while Makie draws it" begin
    fig = Grafico.editable_figure(@plot data((; x = 1.0:3, y = 1.0:3)) * mapping(:x, :y) * visual(Lines; linewidth = "a"))
    @test shown_state(fig)["error"] isa String
    @test run_edit(fig, "set_visual"; layer_id = 1, key = "linewidth", expr = "3") === nothing
    @test only(plots_of(fig, Lines)).linewidth[] == 3
end

@testset "A layer that changes its plot type and back has all its settings again" begin
    fig = Figure(@plot data((; x = 1.0:9, y = 1.0:9, size = 1.0:9)) * mapping(:x, :y) begin
        mapping(markersize = :size) * visual(Scatter; color = :red, marker = :rect)
    end)
    source = Grafico.graphic(fig)
    before = repr(source[])
    change_type(plottype) = run_edit(fig, "set_layer_plottype"; layer_id = 1, plottype_expr = plottype)
    @test change_type("Lines") === nothing
    @test occursin("visual(Lines; color = :red)", repr(source[])) && !occursin("marker", repr(source[]))
    ## `Hist` takes one argument, so the figure can't draw this layer until the user removes the other one.
    change_type("Hist")
    @test occursin("visual(Hist; color = :red)", repr(source[]))
    @test change_type("Scatter") === nothing
    @test repr(source[]) == before
end

@testset "The settings that a layer lacks for now follow the layer" begin
    fig = Figure(@plot data((; x = 1.0:9, y = 1.0:9)) * mapping(:x, :y) * visual(Scatter; marker = :rect))
    run_edit(fig, "set_layer_plottype"; layer_id = 1, plottype_expr = "Lines")
    run_edit(fig, "add_layer"; plottype_expr = "Scatter")
    run_edit(fig, "move_layer"; layer_id = 2, delta = -1)
    run_edit(fig, "add_layer"; plottype_expr = "Scatter")
    run_edit(fig, "remove_layer"; layer_id = 1)
    @test run_edit(fig, "set_layer_plottype"; layer_id = 1, plottype_expr = "Scatter") === nothing
    @test occursin(r"marker = :rect\)\n.*visual\(Scatter\)", repr(Grafico.graphic(fig)[]))
end

@testset "The theme sets the gaps between the panels" begin
    box(axis) = axis.layoutobservables.computedbbox[]
    function gap(theme)
        plot = data((; x = 1:3, y = 1:3, c = ["a", "b", "a"])) * mapping(:x, :y; col = :c) * visual(Scatter)
        left, right = axes_of(Figure(plot * theme))
        return minimum(box(right))[1] - maximum(box(left))[1]
    end
    @test gap(Theme(colgap = 60)) ≈ gap(Theme(colgap = 20)) + 40 atol = 1
end

@testset "A formula typed for an argument draws, prints and gives way" begin
    rows = (length = [8.0, 0.5, 20.0, 0.2, 0.3], threshold = [5.0, 1.0, 7.0, 2.0, 3.0])
    fig = Figure(@plot data(rows) * mapping(:length, :threshold) begin
        visual(Scatter)
        visual(Lines)
    end)
    line() = only(p for p in only(axes_of(fig)).scene.plots if p isa Lines)
    set(role, value_expr) = run_edit(fig, "set_mapping"; layer_id = 2, role, value_expr)
    @test set("x", "binned(:length, [0, 1, 10, 30])") === nothing
    @test set("y", "mean(:threshold)") === nothing
    @test line()[1][] == [Point2(0.5, 2.0), Point2(5.5, 5.0), Point2(20.0, 7.0)]
    code = repr(Grafico.graphic(fig)[])
    shown = shown_state(fig)["layers"][2]
    @test [entry["value_expr"] for entry in shown["mapping"]] == ["binned(:length, [0, 1, 10, 30])", "mean(:threshold)"]
    @test isempty(shown["computations"]) && isempty(shown["missing_arguments"])
    @test occursin("y = mean(:threshold)", code) && !occursin("apply", code)
    again = Figure(Grafico.evaluate_code(replace(code, "data(rows)" => "data($rows)")))
    @test only(p for p in only(axes_of(again)).scene.plots if p isa Lines)[1][] == line()[1][]
    @test set("y", "maximum(:threshold)") === nothing
    @test last.(line()[1][]) == [3.0, 5.0, 7.0]
    @test set("y", ":threshold") === nothing
    @test !occursin("apply", repr(Grafico.graphic(fig)[]))
end

@testset "A layer added as Smooth keeps its name" begin
    fig = Figure(@plot data((x = 1:9.0, y = 1:9.0)) * mapping(:x, :y) * visual(Scatter))
    @test run_edit(fig, "add_layer"; plottype_expr = "Smooth") === nothing
    @test shown_state(fig)["layers"][2]["plottype_expr"] == "Smooth"
end
