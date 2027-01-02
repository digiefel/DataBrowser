# The panel of the plot editor. A tab describes what the panel shows as *lines*, one for each row of
# controls. For the code at the left, the tab with the plot shows the lines at the right:
#
#     @plot mapping(:month, color = :city) begin   Argument      ⠿ x        month            ▾ ƒ ×
#                                                  Argument      ⠿ color    city             ▾ ƒ ×
#         visual(Lines; linewidth = 2)             ItemTitle     ▾ Lines                 ƒ eye ×
#                                                  Property      │ type       Lines           ▾ ƒ ×
#                                                  Property      │ linewidth  ───▮─────── 2    ƒ ×
#         Axes(x = (; scale = log10))              SectionTitle  ▸ Axes       x scale log10       ×
#     end
#
# After each change of the figure, the panel compares the new lines with the ones that it shows. Making
# the blocks of a line takes far longer than showing other values in them, so a new line takes over the
# blocks of a line that has gone, if they fit. For example, when the user opens the second layer, the
# controls of the first layer move there.

"""
A line in the panel: its blocks in a grid of one row, and the function that shows another line in them.
The functions that react to the user read `line`, because the blocks can move to another line.
"""
mutable struct Row
    line::Any
    const grid::GridLayout
    const blocks::Vector{Any}
    show!::Any
    # How far above its place the user holds the row while dragging it, in points.
    lifted::Float32
    # The color of the vertical line at its left, for a line inside an open item.
    edge::Union{Nothing, RGBAf}
end

# What the panel shows for one tab. Making the controls of a tab takes far longer than showing them
# again, so each tab keeps its own, in an area that the panel hides while another tab shows.
mutable struct Page
    const area::ScrollArea
    # The grid of the rows, and its place, which follows the window while the page shows.
    const grid::GridLayout
    const bbox::Observable{Rect2f}
    rows::Vector{Row}
    # The rows that no line needs now. They wait outside the window for the next line that they fit.
    spare::Vector{Row}
    # The vertical lines beside the rows of the open items: their places and colors.
    const edges::Observable{Tuple{Vector{Rect2f}, Vector{RGBAf}}}
end

"A tab of the panel. `lines(panel, tab)` returns the lines that it shows."
abstract type Tab end

"""
The panel of the plot editor for the figure of `editor`: `figure` is the Makie figure that holds its
controls. Make one with [`plot_editor`](@ref).
"""
mutable struct PlotEditor
    const editor::FigureEditor
    const figure::Figure
    const palette::Palette
    # The part of the window below the bar, which the pages share.
    const below::Scene
    # The bar above the lines: a button for each tab, and those of undo and redo.
    const bar::Dict{Any, Plate}
    state::Dict{String, Any}
    tab::Tab
    # The page of each tab that the user has opened, and the one that shows.
    const pages::Dict{Tab, Page}
    page::Page
    # What shows its settings: a layer, a plot, an annotation, or a section such as `"Axes"`.
    open_item::Any
    # The part of each section whose settings show, such as `"x"` of `"Axes"`.
    const parts::Dict{Any, String}
    # The settings whose value the user types as code.
    const typed::Set{Any}
    # The layer and the role that the user is about to give a column. The layer is `nothing` for the mapping of the plot.
    asked::Union{Nothing, Tuple{Union{Nothing, UInt32}, String}}
    # The line whose field or list takes the keyboard once the panel has made it.
    focus::Any
    # The line that the user drags, and the places among its neighbors from and to which it moves.
    moving::Union{Nothing, @NamedTuple{subject::Any, from::Int, to::Int}}
    # Whether a task already waits to show the last change of the figure.
    const refreshing::Threads.Atomic{Bool}
end

"""
    plot_editor(figure) -> PlotEditor

Make the panel of the plot editor for a figure. Show it with `display(plot_editor(figure))`, in a window
of its own. An edit in the panel changes the figure, and a change of the figure from the code or from
the editor inside its own window shows in the panel.

For a figure of a plot, an edit changes the plot and its code. For any other Makie figure, it changes the
attributes of the axes and the plots. Ctrl+Z in the panel, or Cmd+Z on macOS, takes back the last
edit: it moves the figure back along [`Grafico.timeline`](@ref).

The panel is dark if the background of the figure is.
"""
function plot_editor(figure::Figure)
    editor = Grafico.editor(figure)
    panel = PlotEditor(editor)
    follows = [
        on(state -> update!(panel, state), editor.state),
        ## A zoom, or code that changes an axis, updates the window without a new state.
        on(_ -> is_live(panel, panel.tab) && refresh!(panel), services(figure).updated),
        on(_ -> refresh!(panel), editor.selection),
        on(_ -> refresh!(panel), editor.brush_selection),
    ]
    ## Once the user closes the window of the panel, nothing needs the updates.
    on(open -> open || foreach(off, follows), Makie.events(panel.figure).window_open)
    return panel
end
plot_editor(figure::Makie.FigureAxisPlot) = plot_editor(figure.figure)

"Whether the tab shows values that Makie holds, which change without a new state of the editor."
is_live(panel, ::Tab) = false

const BAR_HEIGHT = 44
const PANEL_SIZE = (340, 760)
const SIDE = 12          # the space at the left and the right of the panel, in points
const ROW_GAP = 4        # between two rows

function PlotEditor(editor::FigureEditor)
    insert_drawn_letters!(Makie.get_texture_atlas())
    state = read_state(editor)
    background = rgbaf(editor.figure.scene.backgroundcolor[])
    palette = background.r + background.g + background.b < 1.5 ? DARK : LIGHT
    window = Figure(; size = PANEL_SIZE, backgroundcolor = palette.ground)
    below = lift(v -> Rect2i(0, 0, widths(v)[1], max(widths(v)[2] - BAR_HEIGHT, 1)), window.scene, window.scene.viewport)
    below = Scene(window.scene; viewport = below, camera = campixel!)
    tabs = available_tabs(state)
    page = Page(below)
    ## After the page, so that it covers contents that the user scrolled up.
    bar = draw_bar!(window.scene, tabs, palette)
    panel = PlotEditor(editor, window, palette, below, bar, state, first(tabs), Dict{Tab, Page}(first(tabs) => page), page,
        nothing, Dict{Any, String}(), Set{Any}(), nothing, nothing, nothing, Threads.Atomic{Bool}(false))
    panel.open_item = first_item(panel)
    listen_to_bar!(panel, tabs)
    on(_ -> fit!(panel.page), below, below.viewport)
    @lock figure_lock(panel) update!(panel)
    return panel
end

function Page(below::Scene)
    ## All the rows are in one scene, so an open list, which is higher, covers them.
    area = ScrollArea(below)
    bbox = Observable(Rect2f(0, 0, 1, 1); ignore_equal_values = true)
    grid = GridLayout(; bbox, valign = :top, tellheight = false, parent = nothing, default_rowgap = ROW_GAP)
    edges = Observable((Rect2f[], RGBAf[]))
    poly!(area.scene, lift(edges -> isempty(edges[1]) ? [Rect2f(0, 0, 0, 0)] : edges[1], area.scene, edges);
        color = lift(edges -> isempty(edges[2]) ? [CLEAR] : edges[2], area.scene, edges), strokewidth = 0, inspectable = false)
    page = Page(area, grid, bbox, Row[], Row[], edges)
    area.drags = () -> drags(page)
    fit!(page)
    on(_ -> page.area.visible && fit!(page), area.scene, area.scene.viewport)
    return page
end

# The places where a finger drags a control instead of scrolling: the handles, or everything while a list or a color picker is open.
function drags(page::Page)
    controls = [block for row in page.rows for block in row.blocks if block isa Union{Dropdown, ColorButton, Plate}]
    any(control -> !(control isa Plate) && control.is_open[], controls) && return [visible_area(page.area)]
    return Rect2f[control.layoutobservables.computedbbox[] for control in controls if control isa Union{Dropdown, Plate} && control.grip[]]
end

# Give the rows the width of the window.
function fit!(page::Page)
    window, room = page.area.parent.viewport[], page.area.scene.viewport[]
    page.bbox[] = Rect2f(SIDE, 0, widths(window)[1] - 2SIDE, widths(room)[2] - 14)
    ## Texts and words break into as many lines as they need.
    foreach(row -> row.line isa Union{Actions, Note, CodeText} && row.show!(row.line), page.rows)
    show_edges!(page)
    return
end

# Draw a vertical line along the rows of each open item.
function show_edges!(page::Page)
    boxes, colors = Rect2f[], RGBAf[]
    for (i, row) in enumerate(page.rows)
        row.edge === nothing && continue
        box = row.grid.layoutobservables.suggestedbbox[]
        (x, y), (_, height) = minimum(box), widths(box)
        ## A line also covers the gap above it.
        above = i == 1 ? ROW_GAP : line_gap(page.rows[i - 1].line, row.line)
        push!(boxes, Rect2f(x, y - row.lifted, 3, height + above))
        push!(colors, row.edge)
    end
    set!(page.edges, (boxes, colors))
    return
end

# Show the page of the present tab, and hide the one before.
function turn_page!(panel::PlotEditor)
    page = get!(() -> Page(panel.below), panel.pages, panel.tab)
    page === panel.page && return page
    foreach(row -> foreach(leave!, row.blocks), panel.page.rows)
    set_visible!(panel.page.area, false)
    panel.page = page
    fit!(page)
    set_visible!(page.area, true)
    return page
end

function Base.display(panel::PlotEditor)
    screen = display(services(panel.editor.figure).open("Plot editor"), panel.figure)
    errormonitor(@async make_pages!(() -> isopen(screen), panel))
    return screen
end

# Make the pages that the user has not opened yet, so that a click on their tab shows them at once. The
# task makes one row at a time and lets others run in between, so it never delays the user for long. It
# stops once `goes_on()` is false, such as after the user closes the window.
function make_pages!(goes_on, panel::PlotEditor)
    for tab in available_tabs(panel.state)
        page = @lock figure_lock(panel) begin
            haskey(panel.pages, tab) && continue
            page = Page(panel.below)
            set_visible!(page.area, false)
            panel.pages[tab] = page
        end
        found = lines(panel, tab)::Vector{Any}
        for step in 1:(length(found) + 1)
            sleep(0.005)
            @lock figure_lock(panel) begin
                goes_on() || return
                ## The user has opened the tab, which made the rest.
                page === panel.page && break
                in_one_update(panel) do
                    if step <= length(found)
                        row = Row(panel, page, found[step])
                        put_aside!(row)
                        push!(page.spare, row)
                    else
                        fill_page!(panel, page, tab)
                    end
                end
            end
        end
    end
    return
end
Base.show(io::IO, panel::PlotEditor) = print(io, "PlotEditor(", title(panel.tab), ")")

# The lock that a task holds while it changes the figure or the panel.
figure_lock(panel::PlotEditor) = services(panel.editor.figure).lock

# Edit the figure after the present event, because the edit can delete the control that sent it. Of the
# edits of one setting that wait, such as those of a drag, only the last one runs.
function send!(panel::PlotEditor, command)
    (; editor) = panel
    add_waiting!(editor, command)
    errormonitor(@async @lock figure_lock(panel) services(editor.figure).update_once(() -> run_waiting!(editor)))
    return
end
send!(::PlotEditor, ::Nothing) = nothing

# Run `change!`, which changes what the panel shows and not the figure, after the present event.
function after_event(change!, panel::PlotEditor)
    errormonitor(@async @lock figure_lock(panel) begin
        change!()
        update!(panel)
    end)
    return
end

# Show what changed in the figure, once for all the changes that happen before the task runs.
function refresh!(panel::PlotEditor)
    Threads.atomic_xchg!(panel.refreshing, true) && return
    errormonitor(@async begin
        panel.refreshing[] = false
        @lock figure_lock(panel) update!(panel)
    end)
    return
end

"Show the tab `tab`, such as `CodeTab()`."
function show_tab!(panel::PlotEditor, tab::Tab)
    panel.tab = tab
    update!(panel)
    return
end

"""
A line for the setting, with the control if it can show the value `code`, and else with a field. `columns`
are those that the setting can take its values from, as an argument of the mapping.
"""
function property_line(panel, setting, control, code; removable = removal(setting) !== nothing, columns = NO_COLUMNS)
    text = unfinished_text(panel, setting)
    typed = text !== nothing || name(setting) in panel.typed || !shows(control, code)
    return Property(setting, control, something(text, code), typed, removable || text !== nothing, columns)
end

# The text that the user typed for the setting if it gives no value, or `nothing`. The line of the setting shows it, so that
# the user can correct it.
unfinished_text(panel, setting) = (kept = get(panel.state["unfinished"], name(setting), nothing); kept === nothing ? nothing : kept.code)

# Remove the text that gives no value, which brings back the value from before, or else the setting.
remove!(panel, setting) = forget_text!(panel, name(setting)) || send!(panel, removal(setting))
# Returns whether the setting with the given name had such a text.
function forget_text!(panel, setting)
    is_kept = haskey(panel.state["unfinished"], setting)
    is_kept && send!(panel, command("forget_text"; setting))
    return is_kept
end

"""
Show the state of the figure, or the one that the panel has after a change of what it shows. For
example, the user has opened another layer.
"""
function update!(panel::PlotEditor, state = panel.state)
    ## The new state has the line that the user has dropped at its new place.
    state === panel.state || (panel.moving = nothing)
    panel.state = state
    in_one_update(() -> change_blocks!(panel), panel)
    return
end

# Run `change!`, after which the window of the panel shows all of its changes at once.
in_one_update(change!, panel::PlotEditor) = services(panel.figure).update_once(change!)

function change_blocks!(panel::PlotEditor)
    show_bar!(panel)
    page = turn_page!(panel)
    fill_page!(panel, page, panel.tab)
    i = panel.focus === nothing ? nothing : findfirst(row -> isequal(subject(row.line), panel.focus), page.rows)
    if i !== nothing
        (; blocks) = page.rows[i]
        k = findlast(block -> block isa Union{Field, Dropdown}, blocks)
        k === nothing || focus!(blocks[k])
        panel.focus = nothing
    end
    return
end

# Show the lines of `tab` in `page`.
function fill_page!(panel::PlotEditor, page::Page, tab::Tab)
    before, spare = page.rows, copy(page.spare)
    take_rows!(panel, page, with_failures(panel, lines(panel, tab)::Vector{Any}))
    page.rows == before && return show_edges!(page)
    suspend!(page.grid)
    empty_grid!(page.grid)
    foreach(put_aside!, setdiff(page.spare, spare))
    place_rows!(page)
    arrange!(page.grid)
    show_edges!(page)
    height = something(Makie.GridLayoutBase.determinedirsize(page.grid, Makie.GridLayoutBase.Row()), 0.0f0)
    content_height!(page.area, height + 40)
    return
end

# The lines, with each error below the line of the setting that caused it. An error stands at the top if no line shows that setting,
# or if no edit caused it, for example when a saved plot has a logarithmic scale and its new data has negative values.
function with_failures(panel::PlotEditor, lines)
    (; state) = panel
    texts = Dict{Any, Vector{String}}(setting => [kept.error] for (setting, kept) in state["unfinished"])
    failure = state["failure"]
    failure === nothing || push!(get!(Vector{String}, texts, failure.setting), failure.text)
    shown = Any[]
    placed = Set{String}()
    for line in lines
        push!(shown, line)
        inner = line isa Inside ? line.line : line
        setting = failing_setting(inner)
        setting === nothing && continue
        for text in pop!(texts, setting, String[])
            note = Failure(text, setting)
            push!(shown, line isa Inside ? Inside(note, line.color) : note)
            push!(placed, text)
        end
    end
    others = setdiff(unique!([state["error"] === nothing ? String[] : [state["error"]]; reduce(vcat, values(texts); init = String[])]), placed)
    return [[Failure(text) for text in others]; shown]
end

focus!(field::Field) = set!(field.focused, true)
focus!(dropdown::Dropdown) = set!(dropdown.is_open, true)

# Give the page a row for each of `lines`. A line keeps its row, a new line takes one that no line needs
# any more, and only the lines that find none get new blocks.
function take_rows!(panel::PlotEditor, page::Page, lines)
    unused = [page.rows; page.spare]
    edges = [line isa Inside ? line.color : nothing for line in lines]
    lines = [line isa Inside ? line.line : line for line in lines]
    function take!(fits, line, edge)
        i = findfirst(row -> same_blocks(row.line, line) && (row.edge === nothing) == (edge === nothing) && fits(row.line), unused)
        i === nothing && return nothing
        unused[i].edge = edge
        return popat!(unused, i)
    end
    kept = [take!(old -> isequal(subject(old), subject(line)), line, edge) for (line, edge) in zip(lines, edges)]
    page.rows = map(lines, edges, kept) do line, edge, row
        row === nothing || return show!(row, line)
        row = take!(Returns(true), line, edge)
        row === nothing && return Row(panel, page, line, edge)
        show!(row, line)
        foreach(leave!, row.blocks)
        return row
    end
    page.spare = unused
    return
end

function put_aside!(row::Row)
    foreach(leave!, row.blocks)
    ## A field can still hold a text that the user typed, and that the figure did not take.
    row.show!(row.line)
    resume!(row.grid)
    box = row.grid.layoutobservables.suggestedbbox
    box[] = Rect2f(Point2f(-10_000, 0), widths(box[]))
    return
end

function show!(row::Row, line)
    before, row.line = row.line, line
    same_values(before, line) || row.show!(line)
    return row
end

## A row shows a line again only if it differs, so that a field keeps the text that the figure did not take. The functions of a
## line show nothing.
same_values(a::T, b::T) where {T} = all(f -> alike(getfield(a, f), getfield(b, f)), fieldnames(T))
alike(a, b) = isequal(a, b)
alike(::Function, ::Function) = true

# End what the user was doing in a block that now belongs to another line.
leave!(field::Field) = set!(field.focused, false)
leave!(block::Union{Dropdown, ColorButton}) = set!(block.is_open, false)
leave!(text::SelectableText) = set!(text.focused, false)
leave!(block) = nothing

# Put the rows of `page` in its grid.
function place_rows!(page::Page)
    Makie.trim!(page.grid)
    for (i, row) in enumerate(page.rows)
        page.grid[i, 1] = row.grid
        row.lifted = 0
    end
    for i in 1:(length(page.rows) - 1)
        row, next = page.rows[i], page.rows[i + 1]
        ## An open item ends with some space.
        least = row.edge !== nothing && next.edge === nothing ? 12 : 0
        rowgap!(page.grid, i, max(line_gap(row.line, next.line), least))
    end
    return
end

# Hold a row `points` above its place, and over the other rows.
function lift!(row::Row, points)
    row.lifted == points && return
    box = row.grid.layoutobservables.suggestedbbox
    box[] += Vec2f(0, points - row.lifted)
    row.lifted = points
    foreach(block -> translate!(block.blockscene, 0, 0, points == 0 ? 0 : 60), row.blocks)
    return
end

const INDENT = 12     # of a line inside an open item, in points

Row(panel::PlotEditor, page::Page, line::Inside) = Row(panel, page, line.line, line.color)
function Row(panel::PlotEditor, page::Page, line, edge = nothing)
    grid = quiet_grid(1, 1; alignmode = Outside(edge === nothing ? 0 : INDENT, 0, 0, 0))
    row = Row(line, grid, [], identity, 0, edge)
    row.show! = draw!(LinePlace(panel, page, row, row.grid), line)
    return row
end

# Give an observable a value, if it has another one: each change makes the viewer draw again.
# `inferencebarrier` hides the types of attributes that can hold any value. Without it, a package that
# adds a method to `isequal` makes Julia compile every caller of `set!` again.
set!(observable, value) =
    Base.inferencebarrier(isequal)(observable[], value)::Bool || (Base.inferencebarrier(setindex!)(observable, value); true)

blocks(panel::PlotEditor) = [block for row in panel.page.rows for block in row.blocks]

## Placing blocks. Makie computes the layout again after each block that joins it, so the grids of the
## panel wait while it adds blocks, and `arrange!` computes the layout once at the end.

function empty_grid!(grid::GridLayout)
    while !isempty(grid.content)
        Makie.GridLayoutBase.remove_from_gridlayout!(first(grid.content))
    end
    return
end

function quiet_grid(size...; kw...)
    grid = GridLayout(size...; tellwidth = false, kw...)
    grid.block_updates = true
    return grid
end

inner_grids(grid::GridLayout) = (cell.content for cell in grid.content if cell.content isa GridLayout)

function suspend!(grid::GridLayout)
    grid.block_updates = true
    foreach(suspend!, inner_grids(grid))
    return
end

function resume!(grid::GridLayout)
    grid.block_updates = false
    foreach(resume!, inner_grids(grid))
    return
end

# Compute the layout of `grid` and of the grids inside it, from the innermost.
function arrange!(grid::GridLayout)
    foreach(arrange!, inner_grids(grid))
    grid.block_updates = false
    Makie.GridLayoutBase.update!(grid)
    return
end

## The bar above the rows. It does not scroll.

const TAB_WIDTH = 34     # of a tab that is not open, in points

# A button of the open tab also shows its name.
function draw_bar!(window::Scene, tabs, palette)
    strip = lift(v -> Rect2i(0, max(widths(v)[2] - BAR_HEIGHT, 0), widths(v)[1], BAR_HEIGHT), window, window.viewport)
    scene = Scene(window; viewport = strip, camera = campixel!)
    ## GLMakie draws the scrolled contents past the edge of their area, so the bar has a background, which
    ## lies above them and above an open list.
    translate!(scene, 0, 0, 500)
    for (color, bottom) in ((palette.ground, 0), (palette.edge, BAR_HEIGHT - 1))
        poly!(scene, lift(v -> Rect2f(0, 0, widths(v)[1], widths(v)[2] - bottom), scene, scene.viewport); color, strokewidth = 0, inspectable = false)
        translate!(scene.plots[end], 0, 0, -10)
    end
    button(drawing; settings...) = Plate(scene; height = BAR_HEIGHT, drawing, drawingcolor = fill(palette.dim, length(drawing)), settings...)
    bar = Dict{Any, Plate}(tab => button(icon(tab); label = title(tab), font = TITLE_FONT, padding = 30, align = :left, drawing_at = 15) for tab in tabs)
    at_right(x) = lift(v -> Rect2f(widths(v)[1] - x, 0, 30, BAR_HEIGHT), scene, scene.viewport)
    bar[:undo] = button(UNDO_ICON; bbox = at_right(66))
    bar[:redo] = button(REDO_ICON; bbox = at_right(36))
    return bar
end

function listen_to_bar!(panel::PlotEditor, tabs)
    (; bar) = panel
    for tab in tabs
        on_click(() -> after_event(() -> show_tab!(panel, tab), panel), bar[tab])
    end
    on_click(() -> send!(panel, command("seek"; to = "previous_step")), bar[:undo])
    on_click(() -> send!(panel, command("seek"; to = "next_step")), bar[:redo])
    events = Makie.events(panel.figure)
    on(panel.figure.scene, events.keyboardbutton) do event
        control = !isdisjoint(events.keyboardstate, (Keyboard.left_control, Keyboard.right_control, Keyboard.left_super, Keyboard.right_super))
        ## In a text field, the user types, and has not sent the edit yet.
        typing = any(block -> block isa Field && block.focused[] || block isa Dropdown && block.is_open[], blocks(panel))
        (event.action == Keyboard.press && control && !typing) || return Consume(false)
        shift = !isdisjoint(events.keyboardstate, (Keyboard.left_shift, Keyboard.right_shift))
        event.key == Keyboard.z && send!(panel, command("seek"; to = shift ? "next_step" : "previous_step"))
        event.key == Keyboard.y && send!(panel, command("seek"; to = "next_step"))
        return Consume(event.key in (Keyboard.z, Keyboard.y))
    end
    return
end

function show_bar!(panel::PlotEditor)
    (; bar, palette, state) = panel
    paint!(plate, color) = set!(plate.drawingcolor, fill(color, length(plate.drawing[])))
    x = SIDE - 6
    for tab in available_tabs(state)
        plate, is_open = bar[tab], tab == panel.tab
        width = is_open ? 36 + text_width(title(tab), TITLE_FONT, 13) : TAB_WIDTH
        plate.layoutobservables.suggestedbbox[] = Rect2f(x, 0, width, BAR_HEIGHT)
        set!(plate.labelcolor, is_open ? palette.text : CLEAR)
        set!(plate.underline, is_open ? palette.text : CLEAR)
        paint!(plate, is_open ? palette.text : palette.dim)
        x += width + 2
    end
    paint!(bar[:undo], state["previous_step"] === nothing ? palette.edge : palette.text)
    paint!(bar[:redo], state["next_step"] === nothing ? palette.edge : palette.text)
    return
end
