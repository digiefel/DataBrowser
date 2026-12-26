# The controls of the editor panel that Makie has no block for, made as Makie blocks: `Plate`, a
# shape with a text, and `Dropdown`, a list that opens. `Field`, for text, is in field.jl, and
# `ColorButton` in color_picker.jl. The panel uses Makie's own `Label` for the rest. The colors are
# those of the panel that the viewer draws with egui, a Rust library for user interfaces.

rgb(r, g, b, a = 255) = RGBAf(r / 255, g / 255, b / 255, a / 255)

const PANEL_COLOR = rgb(27, 27, 27)
const CARD_COLOR = rgb(31, 35, 42)
const LAYER_COLOR = rgb(38, 43, 51)
const BORDER_COLOR = rgb(54, 60, 72)
const FIELD_COLOR = rgb(22, 25, 30)
const CONTROL_COLOR = rgb(50, 50, 50)
const HOVER_COLOR = rgb(70, 70, 70)
const CHOSEN_COLOR = rgb(0, 92, 128)
const MUTED_TEXT = rgb(168, 178, 192)
const VALUE_TEXT = rgb(222, 226, 232)
const HINT_TEXT = rgb(128, 130, 133)
const TEAL = rgb(64, 190, 178)
const INDIGO = rgb(112, 146, 245)
const CORAL = rgb(230, 118, 96)
const STEEL = rgb(110, 165, 220)
const VIOLET = rgb(170, 128, 232)
const AMBER = rgb(232, 168, 66)

font_path(name) = joinpath(@__DIR__, "..", "..", "..", "assets", "fonts", name)
const TEXT_FONT = font_path("Ubuntu-Light.ttf")
const CODE_FONT = font_path("Hack-Regular.ttf")

# The place of the pointer in the coordinates of `scene`.
pointer(scene) = Point2f(Makie.mouseposition_px(scene))

rgbaf(color) = Base.inferencebarrier(RGBAf)(Makie.to_color(color))::RGBAf
rgbaf(color::RGBAf) = color

mix(a, b, t) = RGBAf(((1 - t) .* (a.r, a.g, a.b) .+ t .* (b.r, b.g, b.b))..., 1)
with_alpha(c, alpha) = RGBAf(c.r, c.g, c.b, alpha)

# The width of `text` in points.
function text_width(text, font, fontsize)
    font = Makie.to_font(font)
    advance(c) = Makie.FreeTypeAbstraction.hadvance(Makie.FreeTypeAbstraction.get_extent(font, c))
    return fontsize * sum(advance, text; init = 0.0f0)
end

# `text`, or as much of its start as fits in `width` points, with "…" after it.
function shorten(text, font, fontsize, width)
    text_width(text, font, fontsize) <= width && return String(text)
    start(count) = first(text, count) * "…"
    return start(something(findlast(n -> text_width(start(n), font, fontsize) <= width, 1:length(text)), 0))
end

# `text` with line breaks between words, so that it fits in `width` points, or the first `lines` lines of it.
function wrap(text, font, fontsize, width; lines)
    broken = [""]
    for word in split(text)
        longer = isempty(broken[end]) ? String(word) : broken[end] * " " * word
        text_width(longer, font, fontsize) <= width ? (broken[end] = longer) : push!(broken, String(word))
    end
    return join((shorten(line, font, fontsize, width) for line in first(broken, lines)), '\n')
end

# The number of points that draw one rounded corner
const ARC_POINTS = 8

# The outline of `rect` with a radius for each corner: top left, top right, bottom right, bottom left.
function rounded(rect, (tl, tr, br, bl))
    (x0, y0), (x1, y1) = minimum(rect), maximum(rect)
    outline = sizehint!(Point2f[], 4 * ARC_POINTS)
    corners = (
        (x1 - tr, y1 - tr, tr, 0), (x0 + tl, y1 - tl, tl, pi / 2),
        (x0 + bl, y0 + bl, bl, pi), (x1 - br, y0 + br, br, 3pi / 2),
    )
    for (x, y, r, start) in corners
        for i in 1:(r == 0 ? 1 : ARC_POINTS)
            t = start + (i - 1) / (ARC_POINTS - 1) * pi / 2
            push!(outline, Point2f(x + r * cos(t), y + r * sin(t)))
        end
    end
    return outline
end

"""
A shape with a radius for each corner, a text and a small drawing. The panel uses it for each button,
and for the background of each card and control.
"""
Makie.@Block Plate begin
    @attributes begin
        halign = :center
        valign = :center
        width = Makie.Auto()
        height = Makie.Auto()
        tellwidth = false
        tellheight = true
        alignmode = Makie.Inside()
        "The radii of the corners: top left, top right, bottom right, bottom left."
        corners = (4, 4, 4, 4)
        color = :transparent
        "The color under the pointer, or `automatic` for the same color."
        color_hover = Makie.automatic
        strokecolor = :transparent
        strokecolor_hover = Makie.automatic
        "The text, cut off where the block ends. A block made with an empty text never shows one."
        label = ""
        labelcolor = VALUE_TEXT
        font = TEXT_FONT
        fontsize = 13
        "The side of the text: `:left` or `:center`."
        align = :center
        "The distance between the text and the side of the block."
        padding = 4
        "The drawing: polygons, with points measured from the center of the block. A block made with no polygons never shows any."
        drawing = Vector{Point2f}[]
        "One color for each polygon of the drawing."
        drawingcolor = RGBAf[]
        "How many times the user has clicked the block."
        clicks = 0
    end
end

function Makie.initialize_block!(plate::Plate)
    scene = plate.blockscene
    bbox = plate.layoutobservables.computedbbox
    hovered = Observable(false)
    pick(hovered, color, hover) = Makie.to_color(hovered && hover !== Makie.automatic ? hover : color)
    stroke = lift(pick, scene, hovered, plate.strokecolor, plate.strokecolor_hover)
    ## The border is one point wide and lies inside the block.
    shape = lift(scene, bbox, plate.corners, stroke) do bbox, corners, stroke
        inset = stroke.alpha > 0 ? 0.5f0 : 0.0f0
        rounded(Rect2f(minimum(bbox) .+ inset, max.(widths(bbox) .- 2inset, 0)), corners)
    end
    poly!(scene, shape; color = lift(pick, scene, hovered, plate.color, plate.color_hover),
        strokecolor = stroke, strokewidth = 1, inspectable = false)

    ## Each plot takes time at every change of the window, so a block has only those that it needs.
    if !isempty(plate.label[])
        position = lift(scene, bbox, plate.align, plate.padding) do bbox, align, padding
            x = align === :left ? minimum(bbox)[1] + padding : minimum(bbox)[1] + widths(bbox)[1] / 2
            Point2f(x, minimum(bbox)[2] + widths(bbox)[2] / 2)
        end
        label = lift(scene, bbox, plate.label, plate.font, plate.fontsize, plate.padding) do bbox, label, font, fontsize, padding
            shorten(label, font, fontsize, widths(bbox)[1] - padding)
        end
        text!(scene, position; text = label, color = plate.labelcolor, font = plate.font,
            fontsize = plate.fontsize, align = lift(align -> (align, :center), scene, plate.align), inspectable = false)
    end

    if !isempty(plate.drawing[])
        polygons = lift(scene, bbox, plate.drawing) do bbox, drawing
            center = Point2f(minimum(bbox) .+ widths(bbox) ./ 2)
            [Makie.Polygon(Point2f[center + p for p in polygon]) for polygon in drawing::Drawing]
        end
        poly!(scene, polygons; color = plate.drawingcolor, strokewidth = 0, inspectable = false)
    end

    mouse = Makie.addmouseevents!(scene, bbox)
    Makie.onmouseover(mouse) do _
        hovered[] = true
        return Consume(false)
    end
    Makie.onmouseout(mouse) do _
        hovered[] = false
        return Consume(false)
    end
    ## The second of two fast clicks counts too, such as on the undo button.
    for on_click in (Makie.onmouseleftclick, Makie.onmouseleftdoubleclick)
        on_click(mouse) do _
            plate.clicks[] += 1
            return Consume(false)
        end
    end
    return plate
end

const ROW_HEIGHT = 23      # of an option in an open list, in points
const LIST_PADDING = 5     # above the first option and below the last

"""
A control that shows the chosen option, and opens a list of the options on a click. While the list is
open, letters that the user types leave only the options that contain them in this order. The list
shows as many options as fit in the window, `rows` at most, and the mouse wheel or a drag scrolls the rest.
"""
Makie.@Block Dropdown begin
    @attributes begin
        halign = :center
        valign = :center
        width = Makie.Auto()
        height = 20
        tellwidth = false
        tellheight = true
        alignmode = Makie.Inside()
        "The radii of the corners: top left, top right, bottom right, bottom left."
        corners = (4, 4, 4, 4)
        "The text of the control, usually the chosen option."
        label = ""
        labelcolor = VALUE_TEXT
        options = String[]
        "A dim text at the right of each option, or no texts."
        notes = String[]
        "How many options the open list shows at once, at most."
        rows = 10
        is_open = false
        "A function that returns the part of the scene that the window shows, where the list has to fit."
        visible_area = Makie.automatic
        "The option that the user chose last."
        picked = ""
    end
end

# Whether `label` contains the letters of `query` in the same order, ignoring case.
function contains_letters(query, label)
    letters = Iterators.Stateful(lowercase(label))
    return all(q -> any(==(q), letters), lowercase(query))
end

function Makie.initialize_block!(dropdown::Dropdown)
    scene = dropdown.blockscene
    bbox = dropdown.layoutobservables.computedbbox
    is_open = dropdown.is_open
    hovered = Observable(false)
    query = Observable("")
    first_row = Observable(1)      # the option at the top of the open list
    row = Observable(0)            # the option under the pointer, counted from the top of the list

    poly!(scene, lift(rounded, scene, bbox, dropdown.corners);
        color = lift(h -> h ? HOVER_COLOR : CONTROL_COLOR, scene, hovered), strokewidth = 0, inspectable = false)
    text!(scene, lift(b -> Point2f(minimum(b)[1] + 4, minimum(b)[2] + widths(b)[2] / 2), scene, bbox);
        text = lift((l, b, open, q) -> shorten(open && !isempty(q) ? q : l, TEXT_FONT, 13, widths(b)[1] - 22),
            scene, dropdown.label, bbox, is_open, query),
        color = dropdown.labelcolor, font = TEXT_FONT, fontsize = 13, align = (:left, :center), inspectable = false)
    arrow = lift(scene, bbox) do bbox
        center = Point2f(maximum(bbox)[1] - 11, minimum(bbox)[2] + widths(bbox)[2] / 2)
        [center + Point2f(-5, 3.2), center + Point2f(5, 3.2), center + Point2f(0, -3.2)]
    end
    poly!(scene, arrow; color = VALUE_TEXT, strokewidth = 0, inspectable = false)

    ## The places in `options` of the options that contain the typed letters, and those that the list shows.
    found = lift((options, q) -> findall(o -> contains_letters(q, o), options), scene, dropdown.options, query)
    window() = dropdown.visible_area[] isa Makie.Automatic ? scene.viewport[] : dropdown.visible_area[]()
    ## The list opens below the control, or above it if it does not fit below and has more room there.
    room = lift(scene, bbox, dropdown.options, dropdown.rows, is_open) do bbox, options, rows, _
        fits(points) = floor(Int, (points - 2LIST_PADDING) / ROW_HEIGHT)
        below = fits(minimum(bbox)[2] - minimum(window())[2])
        above = fits(maximum(window())[2] - maximum(bbox)[2])
        opens_below = below >= min(length(options), rows) || below >= above
        (; opens_below, rows = clamp(opens_below ? below : above, 1, rows))
    end
    shown = lift(scene, found, first_row, room) do found, first_row, room
        found[first_row:min(end, first_row + room.rows - 1)]
    end
    ## The list is as wide as the control, or wider if an option needs it.
    list = lift(scene, bbox, shown, dropdown.options, room) do bbox, shown, options, room
        height = ROW_HEIGHT * max(length(shown), 1) + 2LIST_PADDING
        left, right = minimum(bbox)[1], maximum(window())[1]
        longest = is_open[] ? maximum(option -> text_width(option, TEXT_FONT, 13), options; init = 0.0f0) + 28 : 0.0f0
        width = max(widths(bbox)[1], min(longest, right - left))
        Rect2f(left, room.opens_below ? minimum(bbox)[2] - height : maximum(bbox)[2], width, height)
    end
    ## Most lists of a panel never open, so the plots of a list are made when it first opens.
    function draw_list!()
        left(list, i) = Point2f(minimum(list)[1] + 14, maximum(list)[2] - LIST_PADDING - ROW_HEIGHT * (i - 0.5f0))
        right(list, i) = left(list, i) + Point2f(widths(list)[1] - 22, 0)
        ## A menu's list is at z = 200 in Makie too, so it covers the other blocks.
        raise!(plot, z) = (translate!(plot, 0, 0, z); plot)
        raise!(poly!(scene, lift(l -> rounded(l, (5, 5, 5, 5)), scene, list); color = PANEL_COLOR,
            strokecolor = rgb(60, 60, 60), strokewidth = 1, visible = is_open, inspectable = false), 200)
        names = lift(scene, dropdown.options, shown, list) do options, shown, list
            [shorten(options[i], TEXT_FONT, 13, widths(list)[1] - 22) for i in shown]
        end
        pill(list, name, i) = rounded(Rect2f(left(list, i) - Point2f(8, 10), Vec2f(text_width(name, TEXT_FONT, 13) + 16, 20)), (4, 4, 4, 4))
        pill_at(list, names, i) = i in eachindex(names) ? pill(list, names[i], i) : fill(minimum(list), 4)
        chosen = lift((options, shown, label) -> something(findfirst(i -> options[i] == label, shown), 0),
            scene, dropdown.options, shown, dropdown.label)
        raise!(poly!(scene, lift(pill_at, scene, list, names, row); color = HOVER_COLOR, strokewidth = 0,
            visible = is_open, inspectable = false), 205)
        raise!(poly!(scene, lift(pill_at, scene, list, names, chosen); color = CHOSEN_COLOR, strokewidth = 0,
            visible = is_open, inspectable = false), 210)
        raise!(text!(scene, lift((l, n) -> [left(l, i) for i in eachindex(n)], scene, list, names); text = names,
            color = VALUE_TEXT, font = TEXT_FONT, fontsize = 13, align = (:left, :center), visible = is_open, inspectable = false), 220)
        remarks = lift(scene, dropdown.notes, shown, names, list) do notes, shown, names, list
            [i in eachindex(notes) ? shorten(notes[i], TEXT_FONT, 10, widths(list)[1] - 34 - text_width(name, TEXT_FONT, 13)) : ""
             for (i, name) in zip(shown, names)]
        end
        raise!(text!(scene, lift((l, r) -> [right(l, i) for i in eachindex(r)], scene, list, remarks); text = remarks,
            color = MUTED_TEXT, font = TEXT_FONT, fontsize = 10, align = (:right, :center), visible = is_open, inspectable = false), 220)
        ## A bar at the right edge tells that the list has more options, and where the shown ones are among them.
        bar = lift(scene, list, found, first_row) do list, found, first_row
            count, height = length(shown[]), widths(list)[2] - 2LIST_PADDING
            count < length(found) || return Rect2f(minimum(list), 0, 0)
            top = maximum(list)[2] - LIST_PADDING - height * (first_row - 1) / length(found)
            Rect2f(maximum(list)[1] - 5, top - height * count / length(found), 3, height * count / length(found))
        end
        raise!(poly!(scene, bar; color = HINT_TEXT, strokewidth = 0, visible = is_open, inspectable = false), 220)
        return
    end
    drawn = Ref(false)
    on(scene, is_open) do open
        (open && !drawn[]) || return
        drawn[] = true
        draw_list!()
    end

    row_at(p) = p in list[] ? clamp(1 + floor(Int, (maximum(list[])[2] - LIST_PADDING - p[2]) / ROW_HEIGHT), 1, max(length(shown[]), 1)) : 0
    function search!(text)
        first_row[] = 1
        query[] = text
        row[] = 1
        return
    end
    scroll_to!(first) = (first_row[] = clamp(first, 1, max(length(found[]) - room[].rows + 1, 1)); nothing)
    function pick!(i)
        is_open[] = false
        i in eachindex(shown[]) && (dropdown.picked[] = dropdown.options[][shown[][i]])
        return
    end

    ## An open list takes each event before the controls under it do: a `Field` listens with
    ## priority 70.
    ev = Makie.events(scene)
    ## A press in the list: the height of the pointer and the option at the top then, and whether the
    ## pointer has moved the list since. A finger scrolls the list this way.
    pressed = Ref{Union{Nothing, @NamedTuple{y::Float32, first_row::Int, moved::Bool}}}(nothing)
    on(scene, ev.mouseposition; priority = 80) do _
        is_open[] || return Consume(false)
        if pressed[] !== nothing
            press = pressed[]
            rows = round(Int, (pointer(scene)[2] - press.y) / ROW_HEIGHT)
            pressed[] = (; press.y, press.first_row, moved = press.moved || rows != 0)
            scroll_to!(press.first_row + rows)
        end
        i = row_at(pointer(scene))
        i == 0 || i == row[] || (row[] = i)
        return Consume(i != 0 || pressed[] !== nothing)
    end
    ## A click picks an option when the button goes up, because until then it can become a drag.
    on(scene, ev.mousebutton; priority = 80) do button
        is_open[] || return Consume(false)
        i = row_at(pointer(scene))
        if button.action == Mouse.press
            i == 0 ? (is_open[] = false) : (pressed[] = (; y = pointer(scene)[2], first_row = first_row[], moved = false))
            return Consume(i != 0 || pointer(scene) in bbox[])
        end
        press, pressed[] = pressed[], nothing
        press === nothing && return Consume(false)
        i == 0 || press.moved || pick!(i)
        return Consume(true)
    end
    on(scene, ev.scroll; priority = 80) do (_, y)
        is_open[] || return Consume(false)
        scroll_to!(first_row[] - Int(sign(y)))
        return Consume(true)
    end
    on(scene, ev.unicode_input; priority = 80) do letter
        is_open[] || return Consume(false)
        isprint(letter) && search!(query[] * letter)
        return Consume(true)
    end
    on(scene, ev.keyboardbutton; priority = 80) do button
        (is_open[] && button.action != Keyboard.release) || return Consume(false)
        key = button.key
        key == Keyboard.backspace && search!(chop(query[]))
        key == Keyboard.escape && (is_open[] = false)
        key == Keyboard.enter && pick!(row[])
        ## At the end of the shown options, the list scrolls.
        key == Keyboard.down && (row[] < length(shown[]) ? (row[] += 1) : scroll_to!(first_row[] + 1))
        key == Keyboard.up && (row[] > 1 ? (row[] -= 1) : scroll_to!(first_row[] - 1))
        return Consume(true)
    end
    on(scene, ev.mouseposition; priority = 60) do _
        hovered[] == (pointer(scene) in bbox[]) || (hovered[] = !hovered[])
        return Consume(false)
    end
    on(scene, ev.mousebutton; priority = 60) do button
        (button.button == Mouse.left && button.action == Mouse.press && pointer(scene) in bbox[]) || return Consume(false)
        search!("")
        row[] = 0
        pressed[] = nothing
        is_open[] = true
        return Consume(true)
    end
    return dropdown
end
