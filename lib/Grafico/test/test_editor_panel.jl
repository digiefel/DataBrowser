# Tests of the plot editor's panel. They click and type in it as a user does, and check the figure.
# The module keeps the names of the helper functions, such as `lines`, apart from those of Makie.

module EditorPanelTests

using CairoMakie.Makie.GeometryBasics
using Grafico
using Test
using CairoMakie
using Grafico: EditorPanel
using Grafico.EditorPanel: AnnotationsTab, CodeTab, ColorButton, Dropdown, Plate, PlotTab, show_tab!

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

rows(user) = user.panel.page.rows
controls(user) = EditorPanel.blocks(user.panel)
"The name that a line of the panel shows: the role of an argument, or the name of a setting, a layer or a section."
name(line::EditorPanel.Argument) = line.name
name(line::EditorPanel.Property) = EditorPanel.title(line.setting)
name(line::Union{EditorPanel.ItemTitle, EditorPanel.SectionTitle, EditorPanel.Title}) = line.text
name(line::EditorPanel.Fact) = "$(line.name): $(line.value)"
name(_) = ""
names(user) = filter(!isempty, [name(row.line) for row in rows(user)])
"The controls of the first line with the given name."
line(user, text) = rows(user)[findfirst(row -> name(row.line) == text, rows(user))].blocks
"The controls of the last such line, for example an argument of a layer that has the name of one of the plot."
last_line(user, text) = rows(user)[findlast(row -> name(row.line) == text, rows(user))].blocks
only_a(type, blocks) = only(b for b in blocks if b isa type)
"The button of a line with the given text, such as `×`."
button_of(blocks, label) = only(b for b in blocks if b isa Plate && b.label[] == label)

events(user) = Makie.events(user.panel.figure.scene)
"The box of a block in the scene that holds it."
box(block) = block.layoutobservables.computedbbox[]
"The box of a block in the window, where the pointer finds it."
window_box(block) = box(block) + minimum(block.blockscene.viewport[])
point_at(user, position) = events(user).mouseposition[] = Tuple(Float64.(position))
button(user, action) = events(user).mousebutton[] = Makie.MouseButtonEvent(Mouse.left, action)
"Press at `from`, move to the other positions, and let go."
function drag(user, from, positions...)
    point_at(user, from)
    button(user, Mouse.press)
    foreach(position -> point_at(user, position), positions)
    button(user, Mouse.release)
end
center(block) = minimum(window_box(block)) .+ widths(window_box(block)) ./ 2
click(user, block) = drag(user, center(block))
"Open the list of a control, and choose the option with the given name."
function choose(user, dropdown, option)
    click(user, dropdown)
    i = findfirst(==(option), dropdown.options[])
    drag(user, minimum(window_box(dropdown)) .+ (20, -5 - 25 * (i - 0.5)))
end
"Wait until the code of the plot contains `text`."
has_code(user, text) = waits_for(() -> occursin(text, code(user)))
"Click a word such as `+ color`, in the first or in the last line that has it."
function click_word(user, word; among = last)
    links = among([b for b in controls(user) if b isa EditorPanel.Links && word in b.names[]])
    i = findfirst(==(word), links.names[])
    place = EditorPanel.flow(links.names[], links.fontsize[], widths(box(links))[1])[i]
    corner = minimum(window_box(links)) .+ (0, widths(window_box(links))[2])
    drag(user, corner .+ (place.x + 5, -EditorPanel.ROW_HEIGHT * (place.line + 0.5)))
end
function type_code(user, blocks, text)
    field = only_a(EditorPanel.Field, blocks)
    click(user, field)
    field.text[] = text
    events(user).keyboardbutton[] = Makie.KeyEvent(Keyboard.enter, Keyboard.press)
    return new_state(user)
end
waits_for(condition) = timedwait(condition, 20) === :ok
code(user) = repr(Grafico.graphic(user.figure)[])
"The axis that the figure has now. An edit can draw a new one."
axis(user) = only(b for b in user.figure.content if b isa Makie.Axis)

const TABLE = (; a = [1.0, 2, 3, 4, 5], b = [5.0, 4, 3, 2, 1], group = ["u", "v", "u", "v", "u"])

@testset "The panel shows the arguments that are active and those that the plot type needs" begin
    arguments(plot) = [(line.name, line.code) for line in (row.line for row in rows(PanelUser(Figure(plot)))) if line isa EditorPanel.Argument]
    @test arguments(@plot(data(TABLE) * mapping())) == [("x", nothing), ("y", nothing)]
    @test arguments(@plot data(TABLE) * mapping(:a, :b) * visual(Scatter)) == [("x", ":a"), ("y", ":b")]
    @test arguments(@plot data(TABLE) * mapping(:a) * visual(Hist)) == [("x", ":a")]
    ## A layer that needs more than the others asks for it below its own title.
    @test last(arguments(@plot data(TABLE) * mapping(x = :a, y = :b) begin
        visual(Heatmap)
        visual(Scatter)
    end)) == ("values", nothing)
end

@testset "The user adds, moves and names arguments" begin
    user = PanelUser(Figure(@plot data(TABLE) * mapping(:a, :b) begin visual(Scatter) end))
    ## A click on the word shows the argument with its list open. It goes again if the user chooses no column.
    click_word(user, "+ marker"; among = first)
    @test waits_for(() -> "marker" in names(user))
    drag(user, (1, 1))
    click(user, button_of(line(user, "marker"), "×"))
    @test waits_for(() -> !("marker" in names(user)))
    click_word(user, "+ color"; among = first)
    @test waits_for(() -> "color" in names(user) && any(b -> b isa Dropdown && b.is_open[], line(user, "color")))
    list = last(b for b in line(user, "color") if b isa Dropdown)
    drag(user, minimum(window_box(list)) .+ (20, -5 - 25 * 2.5))
    @test has_code(user, "mapping(:a, :b; color = binned(:group))")

    ## A drag of the second handle above the first one swaps the two positions. An argument with a role stays below them.
    step(n) = (0, n * (EditorPanel.ROW_HEIGHT + EditorPanel.ROW_GAP))
    start = center(first(line(user, "y")))
    swap() = drag(user, start, start .+ step(0.5), start .+ step(1))
    swap()
    @test has_code(user, "mapping(:b, :a; color = binned(:group))")
    swap()
    @test has_code(user, "mapping(:a, :b; color = binned(:group))")
    swap()
    @test has_code(user, "mapping(:b, :a; color = binned(:group))")
    start = center(first(line(user, "color")))
    drag(user, start, start .+ step(1), start .+ step(2))
    waits_for(() -> user.panel.moving === nothing)
    @test has_code(user, "mapping(:b, :a; color = binned(:group))")

    ## The handle is also the button that gives an argument a role, or takes it away.
    choose(user, first(line(user, "y")), "markersize")
    @test has_code(user, "mapping(:b; ") && has_code(user, "markersize = :a")
    choose(user, first(line(user, "markersize")), "by position")
    @test has_code(user, "mapping(:b, :a; color = binned(:group))")
    click(user, button_of(line(user, "color"), "×"))
    @test waits_for(() -> !occursin("color", code(user)))
end

@testset "A list with more options than fit in the window scrolls to its last one" begin
    user = PanelUser(Figure(@plot data(TABLE) * mapping(:a, :b) * visual(Scatter)))
    resize!(user.panel.figure, 300, 322)
    roles = first(line(user, "x"))
    click(user, roles)
    ## A drag up scrolls the list to its end, and leaves it open.
    lowest = minimum(window_box(roles)) .+ (20, -5 - 25 * 5.5)
    drag(user, lowest, lowest .+ (0, 600))
    @test roles.is_open[]
    drag(user, lowest)
    new_state(user)
    @test occursin("mapping(:b; group = :a)", code(user))
end

@testset "The user edits the layers of a plot" begin
    user = PanelUser(Figure(@plot data(TABLE) * mapping(:a, :b) begin
        visual(Scatter; marker = :circle, markersize = 9, rotation = 0.1)
        visual(Lines)
    end))
    (; panel) = user
    source = Grafico.graphic(user.figure)

    choose(user, only_a(Dropdown, [b for b in line(user, "marker") if b isa Dropdown && b.label[] == ":circle"]), ":rect")
    new_state(user)
    @test occursin("marker = :rect", code(user))

    type_code(user, line(user, "rotation"), "1 / 4")
    @test occursin("rotation = 0.25", code(user))
    ## Code that fails leaves the plot as it is.
    @test type_code(user, line(user, "rotation"), "no_such_name")["error"] !== nothing
    @test occursin("rotation = 0.25", code(user))

    ## `ƒ` turns the slider into a field for code.
    click(user, button_of(line(user, "markersize"), "ƒ"))
    @test waits_for(() -> any(b -> b isa EditorPanel.Field, line(user, "markersize")))
    type_code(user, line(user, "markersize"), "3 * 7")
    @test occursin("markersize = 21", code(user))

    ## A change from the code shows in the panel.
    source[] = Grafico.set_visual(source[], 1, :markersize, 22)
    new_state(user)
    @test only_a(EditorPanel.Field, line(user, "markersize")).text[] == "22"

    click_word(user, "+ visual")
    new_state(user)
    @test length(source[].lines) == 3
    @test count(row -> row.line isa EditorPanel.ItemTitle, rows(user)) == 3

    ## A drag of the title moves a layer, and a click on it opens it.
    start = center(first(line(user, "Lines")))
    drag(user, start, start .+ (0, 20), start .+ (0, 60))
    new_state(user)
    @test findfirst("Lines", code(user)) < findfirst("Scatter", code(user))
    click(user, line(user, "Scatter")[2])
    @test waits_for(() -> "rotation" in names(user))
    only_a(Dropdown, line(user, "type")).picked[] = "ScatterLines"
    @test has_code(user, "visual(ScatterLines")
    click(user, button_of(line(user, "ScatterLines"), "ƒ"))
    @test waits_for(() -> any(b -> b isa EditorPanel.Field, line(user, "ScatterLines")))
    type_code(user, line(user, "ScatterLines"), "visual(Stem; marker = :rect)")
    @test has_code(user, "visual(Stem; marker = :rect)")
end

@testset "Code that reads a column goes to the mapping, and stays in its line until it is right" begin
    user = PanelUser(Figure(@plot data(TABLE) * mapping(:a, :b) * visual(Scatter; color = :red)))
    click(user, button_of(line(user, "color"), "ƒ"))
    @test waits_for(() -> any(b -> b isa EditorPanel.Field, line(user, "color")))
    type_code(user, line(user, "color"), "log10.(:a)")
    @test occursin("color = log10.(:a)", code(user)) && !occursin("color = :red", code(user))

    user = PanelUser(Figure(@plot data(TABLE) * mapping(:a, :b) begin visual(Scatter); visual(Lines) end))
    click_word(user, "+ color"; among = first)
    @test waits_for(() -> "color" in names(user))
    drag(user, (1, 1))
    click(user, button_of(line(user, "color"), "ƒ"))
    @test waits_for(() -> any(b -> b isa EditorPanel.Field, line(user, "color")))
    @test type_code(user, line(user, "color"), "log10(:a)")["error"] !== nothing
    @test only_a(EditorPanel.Field, line(user, "color")).text[] == "log10(:a)"
    @test type_code(user, line(user, "color"), "log10.(:a)")["error"] === nothing
    ## Code that does not parse stays in its line too, and the plot keeps the value until × brings it back.
    @test type_code(user, line(user, "color"), "log10(:b")["error"] !== nothing
    @test only_a(EditorPanel.Field, line(user, "color")).text[] == "log10(:b"
    click(user, button_of(line(user, "color"), "×"))
    @test waits_for(() -> only_a(EditorPanel.Field, line(user, "color")).text[] == "log10.(:a)")
    @test occursin("color = log10.(:a)", code(user))
end

@testset "Code that gives no value stays with its layer and its argument" begin
    user = PanelUser(Figure(@plot data(TABLE) * mapping(:a, :b) * visual(Scatter; markersize = 9)))
    fields(name) = [b.text[] for row in rows(user) if EditorPanelTests.name(row.line) == name for b in row.blocks if b isa EditorPanel.Field]
    for name in ("markersize", "y")
        click(user, button_of(line(user, name), "ƒ"))
        @test waits_for(() -> any(b -> b isa EditorPanel.Field, line(user, name)))
    end
    type_code(user, line(user, "markersize"), "3 *")
    type_code(user, line(user, "y"), "log10(:b")
    @test fields("markersize") == ["3 *"] && fields("y") == ["log10(:b"]
    ## The mapping of the only layer becomes the mapping of the plot once there is another layer.
    click_word(user, "+ visual")
    new_state(user)
    @test fields("y") == ["log10(:b"]
    start = center(first(line(user, "Scatter")))
    drag(user, start, start .+ (0, -20), start .+ (0, -60))
    new_state(user)
    click(user, line(user, "Scatter")[2])
    @test waits_for(() -> fields("markersize") == ["3 *"])
    @test fields("y") == ["log10(:b"]
end

@testset "The list of columns puts the chosen column into bins" begin
    user = PanelUser(Figure(@plot data(TABLE) * mapping(:a, :b => "Length") begin visual(Scatter) end))
    list() = last(b for b in line(user, "y") if b isa Dropdown)
    ## A place in the open list: `x` from its left side, in the given line. `b` is the second column.
    place(x, line) = minimum(window_box(list())) .+ (x, -5 - 25 * (line - 0.5))
    right_end = widths(window_box(list()))[1]
    click(user, list())
    drag(user, place(right_end - 25, 2))
    @test has_code(user, "mapping(:a, binned(:b) => \"Length\")")
    ## The slider in the line below sets the number of bins.
    drag(user, place(60, 3), place(70, 3), place(80, 3))
    @test has_code(user, r"mapping\(:a, binned\(:b, \d+\) => \"Length\"\)")
    @test list().is_open[]
    ## The user can also type the number, also one above the end of the slider.
    drag(user, place(right_end - 25, 3))
    foreach(digit -> events(user).unicode_input[] = digit, "1500")
    events(user).keyboardbutton[] = Makie.KeyEvent(Keyboard.enter, Keyboard.press)
    @test has_code(user, "mapping(:a, binned(:b, 1500) => \"Length\")")
    @test list().is_open[]
    drag(user, place(right_end - 25, 3))
    foreach(digit -> events(user).unicode_input[] = digit, "12")
    events(user).keyboardbutton[] = Makie.KeyEvent(Keyboard.left, Keyboard.press)
    events(user).unicode_input[] = '3'
    events(user).keyboardbutton[] = Makie.KeyEvent(Keyboard.enter, Keyboard.press)
    @test has_code(user, "mapping(:a, binned(:b, 132) => \"Length\")")

    ## Another column keeps the bins without the name.
    count = list().bins[]
    drag(user, place(20, 1))
    @test has_code(user, "mapping(:a, binned(:a, $count))")
    ## The left end of the slider makes a category of each value again, and a second click on the button removes the bins.
    click(user, list())
    drag(user, place(80, 2), place(40, 2), place(15, 2))
    @test has_code(user, "mapping(:a, binned(:a))")
    drag(user, place(right_end - 25, 1))
    @test has_code(user, "mapping(:a, :a)")
    ## A column of texts has no bins of numbers.
    drag(user, place(20, 3))
    @test has_code(user, "binned(:group)")
    @test waits_for(() -> list().bins[] === nothing)
end

@testset "A setting that the figure can't draw stays, with an error below it that the user can select, until the user changes it" begin
    user = PanelUser(Figure(@plot data((; a = 1:3, b = [-1, 2, 3])) * mapping(:a, :b) begin visual(Scatter) end))
    resize!(user.panel.figure, 340, 1000)
    errors() = [row for row in rows(user) if row.line isa EditorPanel.Note && row.line.setting !== nothing]
    click(user, first(line(user, "Axes")))
    @test waits_for(() -> any(b -> b isa Plate && b.label[] == "y", controls(user)))
    before = rows(user)
    click(user, button_of(controls(user), "y"))
    @test waits_for(() -> rows(user) !== before)
    click_word(user, "+ scale")
    @test waits_for(() -> length(errors()) == 1)
    i = findfirst(row -> name(row.line) == "scale", rows(user))
    @test rows(user)[i + 1] === only(errors())
    @test axis(user).yscale[] === identity

    ## A drag from the start of the text to its last line selects all of it but the end of that line.
    text = only_a(EditorPanel.SelectableText, only(errors()).blocks)
    corners = extrema(window_box(text))
    drag(user, (corners[1][1] + 1, corners[2][2] - 3), (corners[2][1], corners[2][2] - 3))
    selected = EditorPanel.selected_text(text.text[], only(p for p in text.blockscene.plots if p isa Makie.EditableText).cursors[])
    @test selected == first(split(text.text[], '\n'))

    choose_scale(name) = click(user, button_of(line(user, "scale"), name))
    choose_scale("linear")
    @test waits_for(() -> isempty(errors()))
    choose_scale("log10")
    @test waits_for(() -> length(errors()) == 1)
    click(user, user.panel.bar[:undo])
    @test waits_for(() -> isempty(errors()))
end

@testset "The user edits the axes, the theme and the layout of a plot" begin
    user = PanelUser(Figure(@plot data(TABLE) * mapping(:a, :b) begin visual(Scatter) end))
    (; panel) = user
    open_section(name) = (click(user, first(line(user, name))); waits_for(() -> panel.open_item == name && any(row -> name == EditorPanel.subject(row.line) && row.line.open, rows(user))))
    resize!(panel.figure, 340, 1000)

    open_section("Axes")
    click_word(user, "+ scale")
    @test waits_for(() -> axis(user).xscale[] === log10)
    click_word(user, "+ label")
    @test has_code(user, "label = \"\"")
    type_code(user, line(user, "label"), "Day")
    @test waits_for(() -> axis(user).xlabel[] == "Day")
    click(user, button_of(line(user, "scale"), "×"))
    @test waits_for(() -> axis(user).xscale[] === identity)

    ## `Scales` can add the first argument that has a scale.
    color = PanelUser(Figure(@plot data(TABLE) * mapping(:a, :b) begin
        visual(Scatter)
    end))
    click(color, first(line(color, "Scales")))
    @test waits_for(() -> color.panel.open_item == "Scales")
    click_word(color, "+ color")
    @test waits_for(() -> "color" in names(color))
    drag(color, minimum(window_box(last(b for b in line(color, "color") if b isa Dropdown))) .+ (20, -5 - 25 * 0.5))
    @test waits_for(() -> occursin("color = :a", code(color)))
    click_word(color, "+ scale")
    @test has_code(color, "Scales(color = (; scale = log10))")

    ## Each edit is a step on the timeline of the figure, and the buttons move along it.
    before = code(user)
    click(user, panel.bar[:undo])
    @test waits_for(() -> axis(user).xscale[] === log10)
    click(user, panel.bar[:redo])
    @test waits_for(() -> code(user) == before)

    ## The panel offers `Layout` once the plot has several panels.
    @test !("Layout" in names(user))
    click_word(user, "+ col")
    waits_for(() -> "col" in names(user))
    drag(user, minimum(window_box(last(b for b in line(user, "col") if b isa Dropdown))) .+ (20, -5 - 25 * 2.5))
    @test waits_for(() -> "Layout" in names(user))

    open_section("Theme")
    click_word(user, "+ colgap")
    @test has_code(user, "Theme(colgap = 32)")
    ## The first color gives the setting a value that the user can remove. The picker stays open, so
    ## the user can go on.
    click_word(user, "+ backgroundcolor")
    @test waits_for(() -> "backgroundcolor" in names(user))
    swatch = only_a(ColorButton, line(user, "backgroundcolor"))
    click(user, swatch)
    before = code(user)
    for x in (0.2, 0.8)
        drag(user, minimum(window_box(swatch)) .+ (8 + 180x, 150 - EditorPanel.PICKER_SIZE[2] - 3))
        @test waits_for(() -> code(user) != before)
        @test swatch.is_open[]
        before = code(user)
    end
    events(user).keyboardbutton[] = Makie.KeyEvent(Keyboard.escape, Keyboard.press)
    @test !swatch.is_open[]
end

@testset "The user adds annotations, and reads the code" begin
    user = PanelUser(Figure(@plot data(TABLE) * mapping(:a, :b) * visual(Scatter); axis = (; limits = (0, 8, 0, 8))))
    (; panel) = user
    show_tab!(panel, AnnotationsTab())
    click_word(user, "+ HLines")
    new_state(user)
    @test occursin("visual(HLines, 4)", code(user))
    click(user, line(user, "HLines")[2])
    waits_for(() -> "y" in names(user))
    type_code(user, line(user, "y"), "5")
    @test occursin("visual(HLines, 5)", code(user))
    click(user, button_of(line(user, "HLines"), "×"))
    new_state(user)
    @test !occursin("HLines", code(user))

    show_tab!(panel, CodeTab())
    click(user, button_of(line(user, "using"), "yes"))
    @test occursin("using", new_state(user)["code"])
    @test any(row -> row.line isa EditorPanel.CodeText && occursin("using", row.line.text), rows(user))

    ## The user comes back to a tab, and finds it scrolled as before. The controls of the other tab do not
    ## react meanwhile.
    resize!(panel.figure, 300, 200)
    show_tab!(panel, PlotTab())
    before = controls(user)
    EditorPanel.scroll!(panel.page.area, 20)
    show_tab!(panel, AnnotationsTab())
    @test panel.page.area.scrolled == 0
    @test !any(block -> events(user).mouseposition[] in window_box(block), before)
    show_tab!(panel, PlotTab())
    @test controls(user) == before
    @test panel.page.area.scrolled == 20

    ## The panel makes the tabs that the user has not opened when it has nothing else to do.
    other = Grafico.plot_editor(user.figure)
    EditorPanel.make_pages!(() -> true, other)
    @test length(other.pages) == length(EditorPanel.available_tabs(other.state))
    @test all(page -> !isempty(page.rows), values(other.pages))
end

@testset "One finger scrolls the panel, also when it starts on a button" begin
    user = PanelUser(Figure(@plot data(TABLE) * mapping(:a, :b) * visual(Scatter; markersize = 9)))
    (; panel) = user
    resize!(panel.figure, 340, 300)
    before = code(user)
    for blocks in (line(user, "Scatter")[2:2], [b for b in line(user, "markersize") if b isa EditorPanel.NumberSlider])
        EditorPanel.scroll!(panel.page.area, 0)
        start = center(only(blocks))
        drag(user, start, start .+ (0, 20), start .+ (0, 40))
        @test panel.page.area.scrolled >= 40
    end
    @test code(user) == before && "markersize" in names(user)
end

@testset "The panel edits a plain Makie figure" begin
    figure = Figure(size = (300, 300))
    axis = Axis(figure[1, 1]; title = "Wind")
    line_plot = lines!(axis, 1:5; color = :red, linewidth = 2, label = "north")
    dots = scatter!(axis, 1:5; color = 1:5)
    user = PanelUser(figure)
    (; panel) = user
    @test ["Axis 1: Wind", "Lines", "Scatter"] ⊆ names(user)
    @test !any(tab -> tab isa CodeTab, keys(panel.bar))

    ## The user picks a color: the middle of the square, then the start of the strip of the opacity.
    click(user, line(user, "Lines")[2])
    waits_for(() -> "color" in names(user))
    swatch = only_a(ColorButton, line(user, "color"))
    click(user, swatch)
    @test swatch.is_open[]
    corner = minimum(window_box(swatch)) .- (0, EditorPanel.PICKER_SIZE[2] + 3)
    drag(user, corner .+ (98, 112))
    new_state(user)
    @test line_plot.color[] ≈ RGBAf(0.5, 0.25, 0.25, 1) atol = 0.01
    drag(user, corner .+ (98, 15))
    new_state(user)
    @test Makie.to_color(line_plot.color[]).alpha ≈ 0.5 atol = 0.01
    ## A click beside the picker closes it.
    drag(user, (1, 1))
    @test !swatch.is_open[]

    click(user, first(line(user, "Axis")))
    waits_for(() -> "title" in names(user))
    type_code(user, line(user, "title"), "Rain")
    @test axis.title[] == "Rain"

    ## A click on a point in the figure shows its values at the top.
    panel.editor.selection[] = (dots, 3)
    @test waits_for(() -> "x: 3" in names(user))
end

@testset "A window learns how far a finger can scroll the panel, and which controls the finger drags instead" begin
    user = PanelUser(Figure(@plot data(TABLE) * mapping(:a, :b) begin visual(Scatter) end))
    (; panel) = user
    resize!(panel.figure, 340, 200)
    limits() = panel.page.area.camera.scroll_limits()
    room = limits().up
    EditorPanel.scroll!(panel.page.area, 20)
    @test room > 20 && (limits().up, limits().down) == (room - 20, 20)
    drags(block) = any(place -> center(block) in place, limits().drags)
    role, column = [b for b in line(user, "x") if b isa Dropdown]
    @test drags(role) && !drags(column)
    ## A drag scrolls an open list, not the panel.
    column.is_open[] = true
    @test drags(column)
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
    drawn = EditorPanel.draw_letters((EditorPanel.TEXT_FONT, EditorPanel.TITLE_FONT, EditorPanel.CODE_FONT), [' ':'~'; '…'; '×'; 'ƒ'])
    @test drawn == EditorPanel.DRAWN_LETTERS
end

end
