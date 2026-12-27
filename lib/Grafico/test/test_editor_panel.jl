# Tests of the plot editor's panel. They click and type in it as a user does, and check the figure.
# The module keeps the names of the helper functions, such as `lines`, apart from those of Makie.

module EditorPanelTests

using CairoMakie.Makie.GeometryBasics
using Grafico
using Test
using CairoMakie
using Grafico: EditorPanel
using Grafico.EditorPanel: AxesTab, CodeTab, ColorButton, InspectorTab, LayersTab, MarksTab, Plate, StyleTab, show_tab!, update!

"A figure with its panel, and the states of the editor that the panel gets after each edit."
struct PanelUser
    figure::Any
    panel::EditorPanel.PlotEditor
    states::Channel{Any}
end
function PanelUser(figure)
    panel = Grafico.plot_editor(figure)
    states = Channel{Any}(Inf)
    ## The panel makes each edit in a task, after which the editor has a new state.
    on(state -> put!(states, state), panel.editor.state)
    return PanelUser(figure, panel, states)
end
function new_state(user)
    timedwait(() -> isready(user.states), 60) === :ok || error("The edit did not reach the figure.")
    return take!(user.states)
end

lines(user) = [row.line for card in user.panel.page.cards for row in card.rows]
rows(user) = [row for card in user.panel.page.cards for row in card.rows]
controls(user) = EditorPanel.blocks(user.panel)
"The blocks of the setting with the given name in the panel, such as `X Label`."
setting(user, name) = only(row for row in rows(user) if any(b -> b isa Makie.Label && b.text[] == name, row.blocks)).blocks
control(user, label) = first(b for b in controls(user) if b isa Union{Plate, EditorPanel.Dropdown} && b.label[] == label)
shows(user, label) = any(b -> b isa Union{Plate, EditorPanel.Dropdown} && b.label[] == label, controls(user))

events(user) = Makie.events(user.panel.page.area.scene)
"The box of a block in the scene that holds it."
box(block) = block.layoutobservables.computedbbox[]
"The box of a block in the window, where the pointer finds it."
window_box(block) = box(block) + minimum(block.blockscene.viewport[])
button(user, action) = events(user).mousebutton[] = Makie.MouseButtonEvent(Mouse.left, action)
function click_at(user, position)
    events(user).mouseposition[] = Tuple(Float64.(position))
    button(user, Mouse.press)
    button(user, Mouse.release)
end
function click(user, block; below = nothing)
    (x, y), (width, height) = minimum(window_box(block)), widths(window_box(block))
    return click_at(user, (x + min(20, width / 2), below === nothing ? y + height / 2 : y - below))
end
"Open the list of a control, and choose its `i`th option."
function choose(user, dropdown, i)
    click(user, dropdown)
    click(user, dropdown; below = 5 + 23 * (i - 0.5))
end
function type_code(user, field, text)
    click(user, field)
    field.text[] = text
    events(user).keyboardbutton[] = Makie.KeyEvent(Keyboard.enter, Keyboard.press)
    return new_state(user)
end
field(blocks) = only(b for b in blocks if b isa EditorPanel.Field)

# `lines(ys)` takes its only column as y, so the panel shows the column as y and offers to add x.
@testset "The panel adds x to a mapping of one column" begin
    user = PanelUser(Figure(@plot data((; a = 1:5, b = 5:-1:1)) * mapping(:b) * visual(Lines)))
    source = Grafico.graphic(user.figure)
    @test any(b -> b isa Makie.Label && b.text[] == "y", controls(user))
    new = first(row for row in rows(user) if row.line isa EditorPanel.NewMapping)
    @test new.line.role == "x"
    choose(user, only(b for b in new.blocks if b isa EditorPanel.Dropdown), 1)
    new_state(user)
    @test occursin("x = :a", repr(source[]))
    axis = only(b for b in user.figure.content if b isa Makie.Axis)
    line = only(p for p in Makie.collect_atomic_plots(axis.scene) if p isa Lines)
    @test line[1][] == Point2f.(1:5, 5:-1:1)
end

@testset "The panel maps a column to the role that the user chooses" begin
    user = PanelUser(Figure(@plot data((; a = 1:5, b = 5:-1:1)) * mapping(:a, :b) * visual(Scatter)))
    new = last([row for row in rows(user) if row.line isa EditorPanel.NewMapping])
    roles, columns = filter(b -> b isa EditorPanel.Dropdown, new.blocks)
    choose(user, roles, findfirst(==("color"), roles.options[]))
    choose(user, columns, 1)
    new_state(user)
    @test occursin("color = :a", repr(Grafico.graphic(user.figure)[]))
end

@testset "The panel asks for the arguments that the plot type needs, and no others" begin
    table = (; a = 1:5, b = 5:-1:1)
    asked(plot) = [(line.layer === nothing ? "header" : "layer", line.role) for line in lines(PanelUser(Figure(plot)))
        if line isa EditorPanel.NewMapping && line.role !== nothing]
    @test asked(@plot(data(table) * mapping())) == [("header", "x"), ("header", "y")]
    @test isempty(asked(@plot data(table) * mapping(:a, :b) begin visual(Scatter) end))
    @test isempty(asked(@plot data(table) * mapping(:a) begin visual(Hist) end))
    ## A line that needs more than the others asks for it in its own card, here the open card of the heatmap.
    @test asked(@plot data(table) * mapping(x = :a, y = :b) begin
        visual(Heatmap)
        visual(Scatter)
    end) == [("layer", "values")]
end

@testset "A list with more options than fit in the window scrolls to its last one" begin
    user = PanelUser(Figure(@plot data((; a = 1:5, b = 5:-1:1)) * mapping(:a, :b) * visual(Scatter)))
    resize!(user.panel.figure, 300, 237)
    new = first(row for row in rows(user) if row.line isa EditorPanel.NewMapping)
    roles = first(b for b in new.blocks if b isa EditorPanel.Dropdown)
    click(user, roles)
    ## Five options fit below the control. A drag up scrolls the list to its end.
    fifth = minimum(window_box(roles)) + Vec2f(20, -5 - 4.5 * 23)
    events(user).mouseposition[] = Tuple(Float64.(fifth))
    button(user, Mouse.press)
    events(user).mouseposition[] = Tuple(Float64.(fifth + Vec2f(0, 300)))
    button(user, Mouse.release)
    @test roles.is_open[]
    click_at(user, fifth)
    @test roles.label[] == "group"
end

@testset "The panel edits the layers of a Grafico plot and shows its changes" begin
    table = [(x = Float64(i), y = Float64(i)^2) for i in 1:5]
    user = PanelUser(Figure(@plot data(table) * mapping(:x, :y) begin
        visual(Scatter; marker = :circle, markersize = 9, rotation = 0.1)
        visual(Lines)
    end))
    (; panel) = user
    source = Grafico.graphic(user.figure)
    code() = repr(source[])

    ## The second option of the open list is `:rect`.
    click(user, control(user, ":circle"))
    click(user, control(user, ":circle"); below = 40)
    new_state(user)
    @test occursin("marker = :rect", code())

    type_code(user, field(setting(user, "rotation")), "1 / 4")
    @test occursin("rotation = 0.25", code())

    ## Code that fails leaves the plot as it is.
    @test type_code(user, field(setting(user, "rotation")), "no_such_name")["error"] !== nothing
    @test occursin("rotation = 0.25", code())

    ## A change from the code shows in the panel.
    source[] = Grafico.set_visual(source[], 1, :markersize, 21)
    new_state(user)
    @test shows(user, "21")

    ## The controls of the first layer move to the second one when it opens, and edit that layer.
    ## `update!` stands for the task that opens a layer after a click on its title.
    source[] = Grafico.set_visual(source[], 2, :overdraw, false)
    new_state(user)
    before = controls(user)
    panel.open_item = EditorPanel.LayerItem(panel.state["layers"][2]["id"])
    update!(panel)
    @test issubset(controls(user), before)
    type_code(user, field(setting(user, "overdraw")), "1 > 0")
    @test occursin("rotation = 0.25", code())
    @test occursin("overdraw = true", code())

    click(user, control(user, "+ Add Layer"))
    new_state(user)
    @test length(source[].lines) == 3
    @test count(card -> card.key isa EditorPanel.LayerItem, panel.page.cards) == 3
end

@testset "The other tabs edit a Grafico plot" begin
    user = PanelUser(Figure(@plot data((; x = 1:5, y = 1:5, c = ["a", "b", "a", "b", "a"])) * mapping(:x, :y; color = binned(:c)) * visual(Scatter)))
    (; panel) = user
    source = Grafico.graphic(user.figure)
    code() = repr(source[])
    axis = only(b for b in user.figure.content if b isa Makie.Axis)

    show_tab!(panel, AxesTab())
    type_code(user, field(setting(user, "Title")), "Rain")
    type_code(user, field(setting(user, "X Label")), "Day")
    type_code(user, field(setting(user, "Y Limits")), "(0, 8)")
    ## The second scale is `log10`.
    dropdown = only(b for b in setting(user, "X Scale") if b isa EditorPanel.Dropdown)
    click(user, dropdown)
    click(user, dropdown; below = 40)
    new_state(user)
    click(user, control(user, "Reverse Y"))
    new_state(user)
    axis = only(b for b in user.figure.content if b isa Makie.Axis)
    @test (axis.title[], axis.xlabel[], axis.xscale[], axis.yreversed[]) == ("Rain", "Day", log10, true)
    @test extrema(axis.finallimits[])[2][2] == 8

    ## Each edit is a step on the timeline of the figure, and the buttons move along it.
    before = code()
    click_at_bar(name) = (panel.bar[name].clicks[] += 1; new_state(user))
    click_at_bar(:undo)
    @test !only(b for b in user.figure.content if b isa Makie.Axis).yreversed[]
    click_at_bar(:redo)
    @test code() == before

    show_tab!(panel, MarksTab())
    click(user, control(user, "+"))
    new_state(user)
    @test occursin("Makie.Text", code())
    click(user, control(user, "×"))
    new_state(user)
    @test !occursin("Makie.Text", code())
    ## The second kind of mark is a horizontal line, here in the middle of the limits from 0 to 8.
    kinds = control(user, "Text")
    click(user, kinds)
    click(user, kinds; below = 40)
    click(user, control(user, "+"))
    new_state(user)
    @test occursin("visual(HLines, 4)", code())
    type_code(user, field(only(row for row in rows(user) if row.line isa EditorPanel.Mark).blocks), "visual(HLines, 5)")
    @test occursin("visual(HLines, 5)", code())

    show_tab!(panel, StyleTab())
    click(user, control(user, "dark"))
    new_state(user)
    @test source[].theme.base === :dark
    click(user, control(user, "T"))
    new_state(user)
    @test occursin("position = :top", code())
    ## The chosen side has a button that removes the setting.
    click(user, only(b for b in setting(user, "Position") if b isa Plate && b.label[] == "×"))
    new_state(user)
    @test !occursin("position", code())

    ## The first color gives the setting a value that the user can remove. The picker stays open, so
    ## the user can go on.
    swatch = only(b for b in setting(user, "Fill") if b isa ColorButton)
    click(user, swatch)
    for x in (0.2, 0.8)
        click_at(user, minimum(window_box(swatch)) .+ (8 + 180x, 150 - EditorPanel.PICKER_SIZE[2] - 3))
        new_state(user)
        @test swatch.is_open[]
    end
    @test occursin("backgroundcolor", code())
    events(user).keyboardbutton[] = Makie.KeyEvent(Keyboard.escape, Keyboard.press)
    @test !swatch.is_open[]

    show_tab!(panel, InspectorTab())
    type_code(user, field(setting(user, "Columns")), "x, c")
    @test source[].inspector.fields == [:x, :c]

    show_tab!(panel, CodeTab())
    click(user, control(user, "Imports"))
    @test occursin("using", new_state(user)["code"])
    @test any(line -> line isa EditorPanel.CodeText && occursin("using", line.text), lines(user))

    ## The user comes back to a tab, and finds its controls.
    show_tab!(panel, AxesTab())
    @test field(setting(user, "Title")).text[] == "Rain"
    @test all(block -> minimum(box(block))[1] >= 0, controls(user))
    @test all(row -> all(block -> maximum(box(block))[1] < 0, row.blocks), panel.page.spare)
    ## They are the same ones, and the user finds the tab scrolled as before. The controls of the other
    ## tab do not react meanwhile.
    before = controls(user)
    resize!(panel.figure, 300, 200)
    EditorPanel.scroll!(panel.page.area, 20)
    show_tab!(panel, StyleTab())
    @test panel.page.area.scrolled == 0
    @test !any(block -> events(user).mouseposition[] in window_box(block), before)
    show_tab!(panel, AxesTab())
    @test controls(user) == before
    @test panel.page.area.scrolled == 20

    ## The panel makes the tabs that the user has not opened when it has nothing else to do.
    other = Grafico.plot_editor(user.figure)
    EditorPanel.make_pages!(() -> true, other)
    @test length(other.pages) == length(EditorPanel.available_tabs(other.state))
    @test all(page -> !isempty(EditorPanel.rows(page)), values(other.pages))
end

@testset "The panel edits a plain Makie figure" begin
    figure = Figure(size = (300, 300))
    axis = Axis(figure[1, 1]; title = "Wind")
    line = lines!(axis, 1:5; color = :red, linewidth = 2, label = "north")
    dots = scatter!(axis, 1:5; color = 1:5)
    user = PanelUser(figure)
    (; panel) = user
    @test shows(user, "Axis 1: Wind") && shows(user, "Lines: north") && shows(user, "Scatter")
    @test !any(tab -> tab isa StyleTab, keys(panel.bar))

    ## The user picks a color: the middle of the square, then the start of the strip of the opacity.
    swatch = only(b for b in setting(user, "color") if b isa ColorButton)
    click(user, swatch)
    @test swatch.is_open[]
    corner = minimum(window_box(swatch)) .- (0, EditorPanel.PICKER_SIZE[2] + 3)
    click_at(user, corner .+ (98, 112))
    new_state(user)
    @test line.color[] ≈ RGBAf(0.5, 0.25, 0.25, 1) atol = 0.01
    click_at(user, corner .+ (98, 15))
    new_state(user)
    @test Makie.to_color(line.color[]).alpha ≈ 0.5 atol = 0.01
    ## A click beside the picker closes it.
    click_at(user, (1, 1))
    @test !swatch.is_open[]

    show_tab!(panel, AxesTab())
    type_code(user, field(setting(user, "Title")), "Rain")
    type_code(user, field(setting(user, "X Limits")), "(-1, 9)")
    @test axis.title[] == "Rain"
    @test axis.limits[] == ((-1, 9), nothing)

    show_tab!(panel, InspectorTab())
    panel.editor.selection[] = (dots, 3)
    timedwait(() -> shows(user, "Copy Point"), 5)
    @test shows(user, "3")
end

@testset "Two fingers scroll an area, with inertia and elastic ends" begin
    ## A window of 300 points on contents of 1300, moved at given times, in seconds.
    function moved_area(system_coasts)
        area = EditorPanel.ScrollArea(Scene(size = (400, 300), camera = campixel!))
        EditorPanel.content_height!(area, 1300)
        area.system_coasts = system_coasts
        return area
    end
    fingers!(area, phase, points, time) =
        EditorPanel.scrolled!(area, EditorPanel.FingerScroll{phase}(points), 0.0, time)
    ## The places in the frames after `from`, until the contents rest.
    function frames!(area, from)
        places = Float64[]
        while EditorPanel.moves(area.motion) && length(places) < 1000
            EditorPanel.advance!(area, from + 0.01 * (length(places) + 1))
            push!(places, area.scrolled)
        end
        return places
    end
    ## The fingers push the contents up by 20 points in each of ten frames, and leave.
    function flick!(area)
        fingers!(area, :started, 0.0, 0.0)
        foreach(i -> fingers!(area, :moved, -20.0, 0.01i), 1:10)
        fingers!(area, :ended, 0.0, 0.1)
    end

    area = moved_area(false)
    flick!(area)
    @test area.scrolled == 200
    places = frames!(area, 0.1)
    @test issorted(places) && 600 < last(places) < 1000

    ## macOS sends the movement after a flick.
    area = moved_area(true)
    flick!(area)
    @test isempty(frames!(area, 0.1))
    fingers!(area, :started, -15.0, 0.11)
    @test area.scrolled == 215
    ## It carries the contents past their end, and the spring brings them back, whatever macOS sends
    ## after that.
    foreach(i -> fingers!(area, :moved, -100.0, 0.11 + 0.01i), 1:9)
    places = Float64[]
    for i in 1:80
        EditorPanel.advance!(area, 0.2 + 0.01i)
        ## A busy computer gets some of it late.
        isodd(i ÷ 10) && fingers!(area, :moved, -1.0, 0.2 + 0.01i)
        push!(places, area.scrolled)
    end
    @test maximum(places) > 1010 && last(places) == 1000
    fingers!(area, :ended, 0.0, 1.01)
    @test area.scrolled == 1000

    ## Fingers that pull past the top move the contents about half as far.
    area = moved_area(true)
    fingers!(area, :started, 0.0, 0.0)
    fingers!(area, :moved, 60.0, 0.01)
    @test -35 < area.scrolled < -25
    fingers!(area, :ended, 0.0, 0.02)
    places = frames!(area, 0.02)
    @test issorted(places) && last(places) == 0

    ## A browser smooths the scroll itself, and stops at the ends.
    fingers!(area, :unknown, -40.0, 1.0)
    @test area.scrolled == 40 && isempty(frames!(area, 1.0))
    fingers!(area, :unknown, 90.0, 1.1)
    @test area.scrolled == 0
end

@testset "The letters saved when Grafico was compiled are right" begin
    drawn = EditorPanel.draw_letters((EditorPanel.TEXT_FONT, EditorPanel.CODE_FONT), [' ':'~'; '…'; '×'; 'ƒ'])
    @test drawn == EditorPanel.DRAWN_LETTERS
end

end
