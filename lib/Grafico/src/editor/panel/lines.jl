# The kinds of lines. `draw!(place, line)` makes the blocks of a line, and returns the function that
# shows another line in the same blocks.

"Whether the blocks that show the line `a` can show `b`, once `show!` gives them its values."
same_blocks(a, b) = false

"What a line is about, which stays the same when its values change."
subject(line) = nothing

"The space between a line and the next one, in points."
line_gap(line, next) = ROW_GAP

"What a click on a word or a button does: it sends a command, or calls a function with the panel."
act!(panel, command::AbstractDict) = send!(panel, command)
act!(panel, action) = after_event(() -> action(panel), panel)

content_width(place) = widths(place.page.area.parent.viewport[])[1] - 2SIDE - (place.row.edge === nothing ? 0 : INDENT)

"""
A line that belongs to an open item, such as a setting of a layer. It is indented, and a vertical line in the given color
joins it to the title of the item.
"""
struct Inside
    line::Any
    color::RGBAf
end
# The lines of an open item, the first of which is its title.
with_edge(lines, color) = Any[first(lines); [Inside(line, color) for line in lines[2:end]]]

"A sentence for the user, such as an error. The user can select and copy it. An error stands below the line of `setting`, if it has one."
struct Note
    text::String
    is_error::Bool
    setting::Any
end
Note(text) = Note(text, false, nothing)
Failure(text, setting = nothing) = Note(text, true, setting)
same_blocks(a::Note, b::Note) = a.is_error == b.is_error
subject(line::Note) = line.setting === nothing ? nothing : (:note, line.setting)

function draw!(place::LinePlace, line::Note)
    message(line) = wrap(line.text, TEXT_FONT, 12, content_width(place); lines = 12)
    text = add!(place, SelectableText, 1; text = message(line), color = line.is_error ? palette(place).error : palette(place).dim)
    return line -> set!(text.text, message(line))
end

"The name of the setting whose error stands below the line, or `nothing`."
failing_setting(line) = nothing

"The name of an axis or of another part of the panel."
struct Title
    text::String
end
same_blocks(::Title, ::Title) = true
subject(line::Title) = line.text
line_gap(line, ::Title) = 18

function draw!(place::LinePlace, line::Title)
    text = plate!(place, 1; label = line.text, font = TITLE_FONT, align = :left, padding = 0)
    return line -> set!(text.label, line.text)
end

"A thin line between two parts of the panel."
struct Rule end
same_blocks(::Rule, ::Rule) = true
line_gap(line, ::Rule) = 14
line_gap(::Rule, line) = 14
line_gap(::Rule, ::Title) = 14
function draw!(place::LinePlace, ::Rule)
    add!(place, Plate, 1; height = 1, color = palette(place).edge)
    return identity
end

"Words that the user clicks, such as `+ color`, each with what a click does. `about` distinguishes the line from others."
struct Actions
    about::Any
    items::Vector{Pair{String, Any}}
end
same_blocks(::Actions, ::Actions) = true
subject(line::Actions) = (:actions, line.about)

function draw!(place::LinePlace, line::Actions)
    grid = quiet_grid(1, 1; alignmode = Outside(9, 0, 0, 0))
    place.grid[1, 1] = grid
    names(line) = first.(line.items)
    height(line) = flow_height(names(line), 13, content_width(place) - 9)
    links = add!(LinePlace(place.panel, place.page, place.row, grid), Links, 1; names = names(line), height = height(line), palette = palette(place))
    on(clicked -> act!(place.panel, last(place.row.line.items[clicked[]])), links.blockscene, links.clicked)
    return line -> (set!(links.names, names(line)); set!(links.height, height(line)))
end

# ## Dragging a line to another place

"""
The place of a line among its neighbors, and the places to which the user can drag it. For example, the second
of three layers has the place 2 of `1:3`. `move(from, to)` returns the command that moves the line.
"""
struct Seat
    at::Int
    places::UnitRange{Int}
    move::Any
end
alike(a::Seat, b::Seat) = same_values(a, b)
is_movable(seat::Seat) = length(seat.places) > 1

# While the user drags the grip of `handle`, the line follows the pointer, and its neighbors make room.
function follow_drag!(place::LinePlace, handle)
    (; panel, row) = place
    step = ROW_HEIGHT + ROW_GAP
    ## The page can give the line another row at each change, so find its row anew.
    held() = panel.page.rows[findfirst(row -> isequal(subject(row.line), panel.moving.subject), panel.page.rows)]
    from = Ref{Any}(nothing)
    on(handle.blockscene, handle.dragged) do up
        (; line) = row
        from[] === nothing && (from[] = (line.seat, subject(line)))
        seat, key = from[]
        if up === nothing
            from[] = nothing
            after_event(panel) do
                panel.moving === nothing && return
                (; to) = panel.moving
                lift!(held(), 0)
                ## The panel keeps the line at its new place until the figure has changed.
                seat.at == to ? (panel.moving = nothing) : send!(panel, seat.move(seat.at, to))
            end
            return
        end
        to = clamp(seat.at - round(Int, up / step), seat.places)
        errormonitor(@async @lock figure_lock(panel) begin
            if (panel.moving === nothing ? nothing : panel.moving.to) != to
                panel.moving = (; subject = key, from = seat.at, to)
                update!(panel)
            end
            highest, lowest = (seat.at - first(seat.places)) * step, (seat.at - last(seat.places)) * step
            panel.moving === nothing || lift!(held(), clamp(up, lowest, highest) - (seat.at - to) * step)
        end)
    end
    return
end

# The entries in the order that they have while the user drags one of them.
function in_new_order(panel, entries, subjects)
    (; moving) = panel
    order = collect(eachindex(entries))
    (moving === nothing || !any(isequal(moving.subject), subjects)) && return order
    return insert!(order, moving.to, popat!(order, moving.from))
end

# ## Lines with a value

"""
An argument of a mapping. The handle at its left shows its role, or in a pale color what its position means to
the plot type. The user drags the handle to change the order, and clicks it to choose a role.
"""
struct Argument
    setting::Mapped
    ## The role or the meaning, and whether it is a role.
    name::String
    has_role::Bool
    ## The code of the value, or `nothing` until the user has chosen a column.
    code::Union{Nothing, String}
    typed::Bool
    columns::Choice
    ## The roles that the argument can get, and the command for each of them.
    roles::Vector{String}
    take_role::Any
    seat::Seat
end
has_handle(line::Argument) = !isempty(line.roles)
same_blocks(a::Argument, b::Argument) = (a.typed, has_handle(a)) == (b.typed, has_handle(b))
subject(line::Argument) = name(line.setting)
failing_setting(line::Argument) = name(line.setting)

# The code that maps a column to `role`. Texts have no place on an axis or a scale, so they need bins there.
function column_code(panel, role, name)
    column = panel.state["columns"][findfirst(column -> column["name"] == name, panel.state["columns"])]
    splits = role in PANEL_ROLES || role == "group"
    code = plain_code(name)
    return column["kind"] == "text" && !splits ? "binned($code)" : code
end
# A name such as `data.V` is the path to a column of an item.
plain_code(name) = all(Base.isidentifier, split(name, '.')) ? ":$name" : repr(Symbol(name))

# The column of numbers that `code` maps, and the number of its bins: `(; name = "length", bins = 5)` for `binned(:length, 5)`, and
# `(; name = "length", bins = 0)` for `:length`. For `binned(:length)`, which makes a category of each distinct value, `bins` is 1.
# The answer is `nothing` for any other code, such as `mean(:length)`.
function binned_column(panel, code)
    code === nothing && return nothing
    for (; name) in ((; name = column["name"]) for column in panel.state["columns"] if column["kind"] == "number")
        plain = plain_code(name)
        code == plain && return (; name, bins = 0)
        code == "binned($plain)" && return (; name, bins = 1)
        start = "binned($plain, "
        bins = startswith(code, start) ? tryparse(Int, chop(chopprefix(code, start))) : nothing
        something(bins, 0) > 1 && return (; name, bins)
    end
    return nothing
end
with_bins(code, bins) = bins == 0 ? code : bins == 1 ? "binned($code)" : "binned($code, $bins)"

const BY_POSITION = "by position"

function draw!(place::LinePlace, line::Argument)
    (; panel, row) = place
    p = palette(place)
    place = aligned(place)
    colors(line) = line.has_role ? (ROLE_COLOR, INK) : (p.place, p.place_text)
    color, labelcolor = colors(line)
    handle = if has_handle(line)
        roles = dropdown!(role -> send!(panel, row.line.take_role(role == BY_POSITION ? nothing : role)), place, 1, Choice([BY_POSITION; line.roles]), line.name;
            color, labelcolor, arrow = false, grip = true)
        follow_drag!(place, roles)
        roles
    else
        plate!(place, 1; label = line.name, color, labelcolor, align = :left)
    end
    edit(code) = isequal(code, row.line.code) || send!(panel, typed_change(row.line.setting, code))
    ## The list shows the name of a column, and a field its code.
    numbers(line) = binned_column(panel, line.code)
    shown(line) = line.code === nothing ? ("choose a column", p.warning) : numbers(line) !== nothing ? (numbers(line).name, p.text) : (replace(line.code, r"^Symbol\(.(.*).\)$" => s"\1", r"^:" => ""), p.text)
    show_value! = if line.typed
        _, show_code! = field!(edit, place, 2:3, something(line.code, ""); hint = ":column")
        line -> show_code!(something(line.code, ""))
    else
        text, textcolor = shown(line)
        bins(line) = numbers(line) === nothing ? nothing : numbers(line).bins
        list = dropdown!(place, 2:3, line.columns, text; labelcolor = textcolor, bins = bins(line)) do column
            code = column_code(panel, row.line.setting.key, column)
            ## Another column of numbers keeps the bins.
            code = binned_column(panel, code) === nothing ? code : with_bins(code, something(bins(row.line), 0))
            ## The name that the user gave to the values belongs to the column from before.
            (; layer, key, transform) = row.line.setting
            code == row.line.code || send!(panel, typed_change(Mapped(layer, key, nothing, transform), code))
        end
        on(count -> edit(with_bins(plain_code(numbers(row.line).name), count)), list.blockscene, list.picked_bins)
        function (line)
            text, textcolor = shown(line)
            show_options!(list, line.columns)
            set!(list.label, text)
            set!(list.labelcolor, textcolor)
            set!(list.bins, bins(line))
        end
    end
    show_code_button! = code_button!(place, 4)
    remove, show_remove! = remove_button!(place, 5)
    ## An argument that the plot type needs stays when it has no column.
    can_go(line) = line.code !== nothing || line.has_role
    show_remove!(can_go(line))
    on_click(remove) do
        row.line.code === nothing ? after_event(() -> panel.asked = nothing, panel) : remove!(panel, row.line.setting)
    end
    return function (line)
        color, labelcolor = colors(line)
        set!(handle.color, color)
        set!(handle.labelcolor, labelcolor)
        set!(handle.label, line.name)
        has_handle(line) && set!(handle.options, [BY_POSITION; line.roles])
        show_value!(line)
        show_code_button!(line)
        show_remove!(can_go(line))
    end
end

"The name, the control and the value of one setting."
struct Property
    setting::Setting
    control::Control
    code::String
    ## Whether the user turned on `ƒ`, to type code in place of the control, or the control cannot show the value.
    typed::Bool
    ## Whether the line has the button that removes the setting.
    removable::Bool
    ## The columns that can give the setting its values.
    columns::Choice
end
has_columns(line::Property) = !isempty(line.columns.options)
## `Segments` with another number of options need other blocks.
blocks_of(control::Control) = typeof(control)
blocks_of(control::Segments) = length(control.options)
## `removable` can change without new blocks: the first edit of a setting often gives it a value that
## the user can remove, and the user may still be dragging in the control.
same_blocks(a::Property, b::Property) = (blocks_of(a.control), a.typed, has_columns(a)) == (blocks_of(b.control), b.typed, has_columns(b))
subject(line::Property) = name(line.setting)
failing_setting(line::Property) = name(line.setting)

# The setting that takes the typed `code`. An attribute of a layer, such as `color`, is an argument of the mapping once its code
# reads a column or a role, as `log10.(:length)` and `scaled(:x)` do.
setting_of(panel, setting, code) = setting
function setting_of(panel, setting::Visual, code)
    parsed = Meta.parse(code; raise = false)
    reads = any(path -> join(path, '.') in columns_of(panel).options, Grafico.paths(parsed)) || Grafico.uses(parsed, :scaled)
    return reads && setting.key in ATTRIBUTE_ROLES ? Mapped(setting.layer, setting.key) : setting
end

function draw!(place::LinePlace, line::Property)
    (; panel, row) = place
    place = aligned(place; columns = has_columns(line) ? 24 : 0)
    label = name!(place, title(line.setting))
    edit(code) = code == row.line.code || send!(panel, typed_change(row.line.setting, code))
    show_value! = if line.typed
        _, show_code! = field!(code -> send!(panel, typed_change(setting_of(panel, row.line.setting, code), code, row.line.setting)), place, 2, line.code)
        (_, code) -> show_code!(code)
    else
        control!(edit, () -> type_code!(place, true), place, line.control, line.code)
    end
    show_columns! = identity
    if has_columns(line)
        list = dropdown!(place, 3, line.columns, "") do column
            role = row.line.setting.key
            send!(panel, typed_change(Mapped(row.line.setting.layer, role), column_code(panel, role, column), row.line.setting))
        end
        show_columns! = line -> show_options!(list, line.columns)
    end
    show_code_button! = takes_code(line.control) ? code_button!(place, 4) : identity
    remove, show_remove! = remove_button!(place, 5)
    show_remove!(line.removable)
    on_click(() -> row.line.removable && remove!(panel, row.line.setting), remove)
    return function (line)
        set!(label.label, title(line.setting))
        show_value!(line.control, line.code)
        show_columns!(line)
        show_code_button!(line)
        show_remove!(line.removable)
    end
end

# ## Titles

"""
The title of a layer, a plot or an annotation: its name, a summary of its settings, `ƒ` for its whole code, the button that
hides it, and the button that removes it. A click on the name or the summary opens it, so that its settings show below, or
closes it.
"""
struct ItemTitle
    item::Union{LayerItem, PlotItem, AnnotationItem}
    text::String
    summary::String
    visible::Bool
    open::Bool
    ## The setting that holds the whole code, or `nothing` for a plot that has none.
    setting::Union{Nothing, Setting}
    code::String
    typed::Bool
    removable::Bool
    seat::Union{Nothing, Seat}
end
# The title with the text of its `ƒ` field, which can be one that gives no value.
function ItemTitle(panel::PlotEditor, item, text, summary, visible, open, setting, code, removable, seat)
    kept = setting === nothing ? nothing : unfinished_text(panel, setting)
    return ItemTitle(item, text, summary, visible, open, setting, something(kept, code), kept !== nothing || item in panel.typed, removable, seat)
end
can_move(line::ItemTitle) = line.seat !== nothing && is_movable(line.seat)
same_blocks(a::ItemTitle, b::ItemTitle) = (typeof(a.setting), a.typed, can_move(a)) == (typeof(b.setting), b.typed, can_move(b))
subject(line::ItemTitle) = line.item
failing_setting(line::ItemTitle) = line.setting === nothing ? nothing : name(line.setting)
line_gap(line, ::ItemTitle) = 14
line_gap(::ItemTitle, ::ItemTitle) = ROW_GAP
line_gap(::Rule, ::ItemTitle) = 14

moved(drawing, x) = Drawing([[p + Point2f(x, 0) for p in polygon] for polygon in drawing])
# The arrow of a title that opens: it points right while the title is closed, and down while it is open.
arrow_colors(open, color) = [fill(open ? CLEAR : color, length(RIGHT_ARROW)); fill(open ? color : CLEAR, length(DOWN_ARROW))]

function draw!(place::LinePlace, line::ItemTitle)
    (; panel, row) = place
    p = palette(place)
    place = aligned(place; columns = line.setting === nothing ? 0 : CODE_WIDTH)
    colgap!(place.grid, 3, 2)
    show_title! = if line.typed
        edit(code) = code == row.line.code || send!(panel, typed_change(row.line.setting, code))
        _, show_code! = field!(edit, place, 1:2, line.code)
        line -> show_code!(line.code)
    else
        fold() = fold!(panel, row.line.item)
        grip = can_move(line)
        start = grip ? 32 : 13      # the middle of the arrow
        dots = grip ? moved(GRIP_DOTS, 11) : Drawing()
        name = plate!(place, 1; label = line.text, font = TITLE_FONT, align = :left, padding = start + 11, grip,
            drawing = [dots; moved(RIGHT_ARROW, start); moved(DOWN_ARROW, start)], drawing_at = 0, drawingcolor = fill(CLEAR, length(dots) + length(RIGHT_ARROW) + length(DOWN_ARROW)))
        summary = plate!(place, 2; label = line.summary * " ", fontsize = 12, align = :left)
        foreach(plate -> on_click(fold, plate), (name, summary))
        grip && follow_drag!(place, name)
        function (line)
            ground, text = line.open ? (LAYER_COLOR, INK) : (mix(p.ground, LAYER_COLOR, 0.25), p.text)
            foreach(plate -> (set!(plate.color, ground); set!(plate.labelcolor, text)), (name, summary))
            set!(name.label, line.text)
            set!(name.drawingcolor, [fill(with_alpha(text, 0.55), length(dots)); arrow_colors(line.open, text)])
            set!(summary.label, line.summary * " ")
            colsize!(place.grid, 1, Fixed(min(ceil(start + 15 + text_width(line.text, TITLE_FONT, 13)), 170)))
        end
    end
    eye = plate!(place, 4; color = p.field, color_hover = p.edge, drawing = [EYE; CLOSED_EYE])
    on_click(() -> send!(panel, visibility(row.line.item, !row.line.visible)), eye)
    show_code_button! = line.setting === nothing ? identity : code_button!(place, 3)
    remove, show_remove! = remove_button!(place, 5)
    on_click(() -> row.line.removable && send!(panel, removal(row.line.item)), remove)
    function show!(line)
        show_title!(line)
        set!(eye.drawingcolor, [fill(line.visible ? p.text : CLEAR, length(EYE)); fill(line.visible ? CLEAR : p.dim, length(CLOSED_EYE))])
        show_code_button!(line)
        show_remove!(line.removable)
    end
    show!(line)
    return show!
end

## The code of a title belongs to its setting, so `ƒ` gives the item to `panel.typed`.
fold!(panel, key) = after_event(() -> panel.open_item = isequal(panel.open_item, key) ? nothing : key, panel)

"The name of a line of settings of the plot, such as `Axes`, with a summary of what it sets."
struct SectionTitle
    key::Any
    text::String
    summary::String
    open::Bool
    ## The command that removes all of it, or `nothing`.
    remove::Any
end
same_blocks(::SectionTitle, ::SectionTitle) = true
subject(line::SectionTitle) = line.key

function draw!(place::LinePlace, line::SectionTitle)
    (; panel, row) = place
    p = palette(place)
    place = aligned(place)
    is_set(line) = line.open || !isempty(line.summary)
    name = plate!(place, 1; label = line.text, font = TITLE_FONT, align = :left, padding = 24, drawing = [RIGHT_ARROW; DOWN_ARROW], drawing_at = 13)
    summary = plate!(place, 2:4; label = line.summary * " ", labelcolor = p.dim, fontsize = 12, align = :left)
    foreach(plate -> on_click(() -> fold!(panel, row.line.key), plate), (name, summary))
    remove, show_remove! = remove_button!(place, 5)
    on_click(() -> row.line.remove === nothing || send!(panel, row.line.remove), remove)
    function show!(line)
        color = is_set(line) ? p.text : p.dim
        set!(name.color, is_set(line) ? p.block : CLEAR)
        set!(name.labelcolor, color)
        set!(name.drawingcolor, arrow_colors(line.open, color))
        set!(name.label, line.text)
        set!(summary.label, line.summary * " ")
        show_remove!(line.remove !== nothing)
    end
    show!(line)
    return show!
end

"The parts of a section, such as `x` and `y` of `Axes`. The user chooses the one whose settings show."
struct Parts
    section::Any
    names::Vector{String}
    chosen::String
end
same_blocks(a::Parts, b::Parts) = length(a.names) == length(b.names)
subject(line::Parts) = (:parts, line.section)

function draw!(place::LinePlace, line::Parts)
    (; panel, row) = place
    p = palette(place)
    inner = inside(place, 1, length(line.names) + 1)
    plates = map(enumerate(line.names)) do (i, name)
        plate = plate!(inner, i; label = name, font = TITLE_FONT, fontsize = 12)
        on_click(() -> after_event(() -> panel.parts[row.line.section] = row.line.names[i], panel), plate)
        plate
    end
    function show!(line)
        for (i, (plate, name)) in enumerate(zip(plates, line.names))
            set!(plate.label, name)
            set!(plate.labelcolor, name == line.chosen ? p.text : p.dim)
            set!(plate.underline, name == line.chosen ? p.text : CLEAR)
            colsize!(inner.grid, i, Fixed(text_width(name, TITLE_FONT, 12) + 18))
        end
    end
    show!(line)
    return show!
end

# ## Other lines

"The line for an attribute that the panel does not list: the user types its name and its value."
struct NewAttribute
    layer::UInt32
end
same_blocks(::NewAttribute, ::NewAttribute) = true
subject(line::NewAttribute) = (:new, line.layer)

function draw!(place::LinePlace, line::NewAttribute)
    (; panel, row) = place
    place = aligned(place)
    colgap!(place.grid, 1, 4)
    name, show_name! = field!(identity, place, 1, ""; hint = "attribute")
    value, show_value! = field!(place, 2:4, ""; hint = "value") do code
        key = strip(name.text[])
        isempty(key) && return
        panel.asked = nothing
        setting = Visual(row.line.layer, String(key))
        send!(panel, typed_change(setting_of(panel, setting, code), code, setting))
    end
    on_click(() -> after_event(() -> panel.asked = nothing, panel), first(remove_button!(place, 5)))
    return _ -> (show_name!(""); show_value!(""))
end

"A value that the panel shows with its name, such as a coordinate of the point that the user clicked."
struct Fact
    name::String
    value::String
end
same_blocks(::Fact, ::Fact) = true
subject(line::Fact) = line.name
line_gap(::Fact, ::Fact) = -6

function draw!(place::LinePlace, line::Fact)
    inner = inside(place, 1, 2)
    colsize!(inner.grid, 1, Fixed(NAME_WIDTH + 40))
    name = name!(inner, line.name)
    value = plate!(inner, 2; label = line.value, font = CODE_FONT, fontsize = 12, align = :left)
    return function (line)
        set!(name.label, line.name)
        set!(value.label, line.value)
    end
end

"The code of the plot."
struct CodeText
    text::String
end
same_blocks(::CodeText, ::CodeText) = true

# `text` with a line break in each line of more than `count` letters, at a space if there is one. The
# rest of the line starts two letters further in than the line.
function break_lines(text, count)
    function break_line(line, indent)
        letters = collect(line)
        length(letters) <= count && return String(line)
        space = findlast(==(' '), view(letters, 1:count))
        stop = space === nothing || space < count ÷ 2 ? count : space
        rest = " "^indent * lstrip(String(letters[(stop + 1):end]))
        return rstrip(String(letters[1:stop])) * "\n" * break_line(rest, indent)
    end
    indent(line) = min(something(findfirst(!=(' '), line), 1) + 1, count ÷ 2 - 1)
    return join((break_line(line, indent(line)) for line in split(text, '\n')), '\n')
end

# The code with the plot types, the columns and other symbols, and the texts in colors of their own.
function colored_code(text, palette)
    kinds = [r"^\"" => palette.code_text, r"^:" => mix(ROLE_COLOR, palette.text, 0.35), r"^[A-Z]" => palette.warning]
    parts = map(eachmatch(r"\"(?:[^\"\\]|\\.)*\"|:[\p{L}_][\w.]*|[\p{L}_@][\w!.]*|\s+|.", text)) do found
        i = findfirst(kind -> startswith(found.match, first(kind)), kinds)
        i === nothing ? String(found.match) : rich(String(found.match); color = last(kinds[i]))
    end
    return rich(parts...)
end

function draw!(place::LinePlace, line::CodeText)
    count = floor(Int, content_width(place) / text_width("0", CODE_FONT, 12))
    code(line) = colored_code(break_lines(line.text, count), palette(place))
    label = add!(place, Label, 1; text = code(line), color = palette(place).text, font = CODE_FONT, fontsize = 12, lineheight = 1.25,
        justification = :left, halign = :left, tellwidth = false)
    return line -> set!(label.text, code(line))
end
