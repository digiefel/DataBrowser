const LIST_PADDING = 5     # above the first option and below the last
const TILE_HEIGHT = 50     # of an option with a drawing, in points
const BUTTON_WIDTH = 50    # of the button for the bins, beside the chosen column
const SLIDER_HEIGHT = 34   # of the line with the slider for the bins, below the chosen column
const MOST_BINS = 1000     # at the end of the slider. The user can type a larger number.

"""
A control that shows the chosen option, and opens a list of the options on a click. While the list is
open, letters that the user types leave only the options that contain them in this order. The list
shows as many lines of options as fit in the window, `rows` at most, and the mouse wheel or a drag scrolls
the rest.

Beside the chosen column of numbers, a list of columns has the button "binned", which puts the column into bins, and removes
the bins on a second click. While it is on, a slider below the column sets the number of bins of equal width. At its left end,
A for automatic, each distinct value is a category. The user can also type the number in the box beside the slider.

The user can also drag a control with a `grip`, such as the role of an argument, to another place:
`dragged` is how far the pointer has moved up since the press, and `nothing` once the user lets go.
"""
Makie.@Block Dropdown begin
    @attributes begin
        halign = :center
        valign = :center
        width = Makie.Auto()
        height = ROW_HEIGHT
        tellwidth = false
        tellheight = true
        alignmode = Makie.Inside()
        "The text of the control, usually the chosen option."
        label = ""
        labelcolor = :black
        font = TEXT_FONT
        color = :white
        palette = LIGHT
        "Whether the control shows an arrow at its right."
        arrow = true
        "Whether the control shows dots at its left, by which the user drags it."
        grip = false
        dragged = nothing
        options = String[]
        "A dim text at the right of each option, or no texts."
        notes = String[]
        "A drawing for each option, as pairs of a polygon and its color, or no drawings. They make the list a grid of four columns."
        drawings = Vector{Pair{Vector{Point2f}, RGBAf}}[]
        "How many lines of options the open list shows at once, at most."
        rows = 10
        is_open = false
        "A function that returns the part of the scene that the window shows, where the list has to fit."
        visible_area = Makie.automatic
        "The option that the user chose last."
        picked = ""
        "The number of bins of the chosen column, where 0 means no bins and 1 a category for each distinct value, or `nothing` for a list without a button for bins."
        bins = nothing
        "The number of bins that the user chose last."
        picked_bins = 0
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
    (; is_open, palette, grip) = dropdown
    hovered = Observable(false)
    query = Observable("")
    first_row = Observable(1)      # the line of options at the top of the open list
    typing = Observable(false)     # whether the user types the number of bins, so that the keys don't search
    pointed = Observable(0)        # the option under the pointer, counted from the first one that shows

    darker(color, h, palette) = h ? mix(rgbaf(color), palette.text, 0.1) : rgbaf(color)
    poly!(scene, bbox; color = lift(darker, scene, dropdown.color, hovered, palette), strokewidth = 0, inspectable = false)
    middle(bbox, x) = Point2f(x, minimum(bbox)[2] + widths(bbox)[2] / 2)
    left_end(bbox, grip) = minimum(bbox)[1] + (grip ? 21 : 9)
    text!(scene, lift((b, grip) -> middle(b, left_end(b, grip)), scene, bbox, grip);
        text = lift(scene, dropdown.label, bbox, is_open, query, grip, dropdown.arrow, dropdown.font, dropdown.bins) do label, bbox, open, query, grip, arrow, font, bins
            width = maximum(bbox)[1] - left_end(bbox, grip) - (arrow ? 22 : 4)
            open && !isempty(query) && return shorten(query, font, 13, width)
            ## A long name leaves room for the bins.
            before, after = something(bins, 0) == 0 ? ("", "") : ("binned(", bins == 1 ? ")" : ", $bins)")
            before * shorten(label, font, 13, width - text_width(before * after, font, 13)) * after
        end,
        color = dropdown.labelcolor, font = dropdown.font, fontsize = 13, align = (:left, :center), inspectable = false)
    if dropdown.arrow[]
        ends = lift(b -> [middle(b, maximum(b)[1] - 13) + Point2f(x, y) for (x, y) in ((-3.5, 1.8), (0, -1.7), (3.5, 1.8))], scene, bbox)
        lines!(scene, ends; color = dropdown.labelcolor, linewidth = 1.4, inspectable = false)
    end
    if grip[]
        dots = lift(b -> [Makie.Polygon([middle(b, minimum(b)[1] + 11) + p for p in dot]) for dot in GRIP_DOTS], scene, bbox)
        poly!(scene, dots; color = lift(c -> with_alpha(rgbaf(c), 0.55), scene, dropdown.labelcolor), strokewidth = 0, inspectable = false)
    end

    ## The places in `options` of the options that contain the typed letters, and those that the list shows.
    found = lift((options, q) -> findall(o -> contains_letters(q, o), options), scene, dropdown.options, query)
    has_drawings() = !isempty(dropdown.drawings[])
    columns() = has_drawings() ? 4 : 1
    line_height() = has_drawings() ? TILE_HEIGHT : 25
    line_count(found) = max(cld(length(found), columns()), 1)
    window() = dropdown.visible_area[] isa Makie.Automatic ? scene.viewport[] : dropdown.visible_area[]()
    ## The list opens below the control, or above it if it does not fit below and has more room there.
    room = lift(scene, bbox, dropdown.options, dropdown.rows, is_open, dropdown.bins) do bbox, options, rows, _, _
        fits(points) = floor(Int, (points - 2LIST_PADDING - (dropdown.bins[] === nothing ? 0 : SLIDER_HEIGHT)) / line_height())
        below = fits(minimum(bbox)[2] - minimum(window())[2])
        above = fits(maximum(window())[2] - maximum(bbox)[2])
        opens_below = below >= min(line_count(options), rows) || below >= above
        (; opens_below, rows = clamp(opens_below ? below : above, 1, rows))
    end
    shown = lift(scene, found, first_row, room) do found, first_row, room
        found[(columns() * (first_row - 1) + 1):min(end, columns() * (first_row - 1 + room.rows))]
    end
    ## The place of the chosen option in the shown ones, or 0, and the height of the line with the slider below it.
    chosen = lift(scene, dropdown.options, shown, dropdown.label) do options, shown, label
        something(findfirst(i -> i <= length(options) && options[i] == label, shown), 0)
    end
    slider_height(chosen, bins) = chosen > 0 && something(bins, 0) > 0 ? SLIDER_HEIGHT : 0
    ## The list is as wide as the control, or wider if an option needs it.
    list = lift(scene, bbox, shown, dropdown.options, room, chosen, dropdown.bins) do bbox, shown, options, room, chosen, bins
        height = line_height() * line_count(shown) + 2LIST_PADDING + slider_height(chosen, bins)
        left, right = minimum(bbox)[1], maximum(window())[1]
        longest = !is_open[] ? 0.0f0 : has_drawings() ? 4 * 74.0f0 :
            maximum(option -> text_width(option, TEXT_FONT, 13), options; init = 0.0f0) + (isempty(dropdown.notes[]) ? 28 : 120)
        width = max(widths(bbox)[1], min(longest, right - minimum(window())[1] - 8))
        left = max(min(left, right - width - 4), minimum(window())[1])
        Rect2f(left, room.opens_below ? minimum(bbox)[2] - height : maximum(bbox)[2], width, height)
    end
    function cell(list, i)
        width, height = (widths(list)[1] - 2) / columns(), line_height()
        row, column = fldmod1(i, columns())
        above = i > chosen[] ? slider_height(chosen[], dropdown.bins[]) : 0
        return Rect2f(minimum(list)[1] + 1 + width * (column - 1), maximum(list)[2] - LIST_PADDING - height * row - above, width, height)
    end
    ## The place of an option together with the slider below it, and those of the slider and of the button.
    function area(list, i)
        box = cell(list, i)
        below = i == chosen[] ? slider_height(i, dropdown.bins[]) : 0
        return Rect2f(minimum(box) .- (0, below), widths(box) .+ (0, below))
    end
    function slider_area(list, chosen, bins)
        (is_open[] && slider_height(chosen, bins) > 0) || return Rect2f(minimum(list), 0, 0)
        return Rect2f(minimum(area(list, chosen)), widths(list)[1] - 2, SLIDER_HEIGHT)
    end
    function bins_button(list, chosen, bins)
        (chosen == 0 || bins === nothing) && return Rect2f(minimum(list), 0, 0)
        row = cell(list, chosen)
        return Rect2f(maximum(row)[1] - 8 - BUTTON_WIDTH, minimum(row)[2] + 3, BUTTON_WIDTH, widths(row)[2] - 6)
    end
    on_bins_button(p) = p in bins_button(list[], chosen[], dropdown.bins[])
    ## Most lists of a panel never open, so the plots of a list are made when it first opens.
    function draw_list!()
        ## A menu's list is at z = 200 in Makie too, so it covers the other blocks.
        raise!(plot, z) = (translate!(plot, 0, 0, z); plot)
        shows = (; visible = is_open, inspectable = false)
        raise!(poly!(scene, lift(inner_edge, scene, list); color = lift(p -> p.ground, scene, palette),
            strokecolor = lift(p -> p.line, scene, palette), strokewidth = 1, shows...), 200)
        area_of(list, i) = i in eachindex(shown[]) ? area(list, i) : Rect2f(minimum(list), 0, 0)
        ## The line with the buttons keeps its color under the pointer, so that the slider stays visible on it.
        darkened = lift((pointed, chosen, bins) -> pointed == chosen && bins !== nothing ? 0 : pointed, scene, pointed, chosen, dropdown.bins)
        for (place, color) in (chosen => :field, darkened => :edge)
            raise!(poly!(scene, lift(area_of, scene, list, place); color = lift(p -> getfield(p, color), scene, palette), strokewidth = 0, shows...), 205)
        end
        ## The name of an option is below its drawing.
        tiled = has_drawings()
        fontsize = tiled ? 11 : 13
        names = lift(scene, dropdown.options, shown, list, chosen, dropdown.bins) do options, shown, list, chosen, bins
            width(i) = widths(list)[1] / columns() - 8 - (i == chosen && bins !== nothing ? BUTTON_WIDTH + 8 : 0)
            [shorten(options[k], TEXT_FONT, fontsize, width(i)) for (i, k) in enumerate(shown)]
        end
        place(box) = tiled ? Point2f(minimum(box)[1] + widths(box)[1] / 2, minimum(box)[2] + 11) : middle(box, minimum(box)[1] + 8)
        raise!(text!(scene, lift((list, names) -> [place(cell(list, i)) for i in eachindex(names)], scene, list, names); text = names,
            color = lift(p -> p.text, scene, palette), font = TEXT_FONT, fontsize, align = (tiled ? :center : :left, :center), shows...), 220)
        if tiled
            pictures = lift(scene, dropdown.drawings, shown, list) do drawings, shown, list
                [(Makie.Polygon([place(cell(list, i)) + Point2f(0, 20) + p for p in polygon]), color)
                    for (i, k) in enumerate(shown) for (polygon, color) in drawings[k]]
            end
            raise!(poly!(scene, lift(p -> first.(p), scene, pictures); color = lift(p -> last.(p), scene, pictures), strokewidth = 0, shows...), 220)
        end
        ## The button takes the place of the text at the right of the chosen column.
        remarks = lift(scene, dropdown.notes, shown, names, list, chosen, dropdown.bins) do notes, shown, names, list, chosen, bins
            [i in eachindex(notes) && !(place == chosen && bins !== nothing) ? shorten(notes[i], CODE_FONT, 10, widths(list)[1] - 34 - text_width(name, TEXT_FONT, 13)) : ""
             for (place, (i, name)) in enumerate(zip(shown, names))]
        end
        raise!(text!(scene, lift((list, r) -> [middle(cell(list, i), maximum(cell(list, i))[1] - 9) for i in eachindex(r)], scene, list, remarks); text = remarks,
            color = lift(p -> p.dim, scene, palette), font = CODE_FONT, fontsize = 10, align = (:right, :center), shows...), 220)
        ## A bar at the right edge tells that the list has more options, and where the shown ones are among them.
        bar = lift(scene, list, found, first_row) do list, found, first_row
            count, height = line_count(shown[]), widths(list)[2] - 2LIST_PADDING
            count < line_count(found) || return Rect2f(minimum(list), 0, 0)
            top = maximum(list)[2] - LIST_PADDING - height * (first_row - 1) / line_count(found)
            Rect2f(maximum(list)[1] - 5, top - height * count / line_count(found), 3, height * count / line_count(found))
        end
        raise!(poly!(scene, bar; color = lift(p -> p.dim, scene, palette), strokewidth = 0, shows...), 220)

        ## The button for the bins, and the slider for their number.
        is_on = lift(bins -> something(bins, 0) > 0, scene, dropdown.bins)
        button = lift(bins_button, scene, list, chosen, dropdown.bins)
        raise!(poly!(scene, button; color = lift((p, on) -> on ? p.text : p.ground, scene, palette, is_on),
            strokecolor = lift((p, on) -> on ? p.text : p.edge, scene, palette, is_on), strokewidth = 1, shows...), 220)
        raise!(text!(scene, lift(b -> Point2f(minimum(b) + widths(b) / 2), scene, button); text = lift(b -> widths(b)[1] > 0 ? "binned" : "", scene, button),
            color = lift((p, on) -> on ? p.ground : p.text, scene, palette, is_on), font = TEXT_FONT, fontsize = 12, align = (:center, :center), shows...), 225)
        place_of_slider = lift(slider_area, scene, list, chosen, dropdown.bins)
        slider = NumberSlider(scene; bbox = place_of_slider, palette, covers = true, low = 1, high = MOST_BINS, step = 1, logarithmic = true,
            low_is_automatic = true, value = max(something(dropdown.bins[], 1), 1), height = nothing)
        translate!(slider.blockscene, 0, 0, 230)
        connect!(typing, slider.typing)
        connect!(slider.blockscene.visible, lift(b -> widths(b)[1] > 0, scene, place_of_slider))
        on(bins -> something(bins, 0) > 0 && set!(slider.value, Float64(bins)), scene, dropdown.bins)
        on(value -> (dropdown.picked_bins[] = Int(value)), scene, slider.picked)
        return
    end
    drawn = Ref(false)
    on(scene, is_open) do open
        (open && !drawn[]) || return
        drawn[] = true
        draw_list!()
    end

    ## The option at `p`, or 0. The empty space beside the last ones counts as the last one.
    option_at(p) = p in list[] ? clamp(something(findfirst(i -> p in area(list[], i), 1:(columns() * line_count(shown[]))), 1), 1, max(length(shown[]), 1)) : 0
    function search!(text)
        first_row[] = 1
        query[] = text
        pointed[] = 1
        return
    end
    scroll_to!(first) = (first_row[] = clamp(first, 1, max(line_count(found[]) - room[].rows + 1, 1)); nothing)
    function pick!(i)
        is_open[] = false
        i in eachindex(shown[]) && (dropdown.picked[] = dropdown.options[][shown[][i]])
        return
    end

    ## An open list takes each event before the controls under it do: a `Field` listens with
    ## priority 70.
    ev = Makie.events(scene)
    ## A press in the list: the height of the pointer and the first line then, and whether the
    ## pointer has moved the list since. A finger scrolls the list this way.
    pressed = Ref{Union{Nothing, @NamedTuple{y::Float32, first_row::Int, moved::Bool}}}(nothing)
    on(scene, ev.mouseposition; priority = 80) do _
        is_open[] || return Consume(false)
        if pressed[] !== nothing
            press = pressed[]
            rows = round(Int, (pointer(scene)[2] - press.y) / line_height())
            pressed[] = (; press.y, press.first_row, moved = press.moved || rows != 0)
            scroll_to!(press.first_row + rows)
        end
        i = option_at(pointer(scene))
        i == 0 || i == pointed[] || (pointed[] = i)
        return Consume(i != 0 || pressed[] !== nothing)
    end
    ## A click picks an option when the button goes up, because until then it can become a drag.
    on(scene, ev.mousebutton; priority = 80) do button
        is_open[] || return Consume(false)
        i = option_at(pointer(scene))
        if button.action == Mouse.press
            i == 0 ? (is_open[] = false) : (pressed[] = (; y = pointer(scene)[2], first_row = first_row[], moved = false))
            return Consume(i != 0 || pointer(scene) in bbox[])
        end
        press, pressed[] = pressed[], nothing
        press === nothing && return Consume(false)
        i == 0 || press.moved || (on_bins_button(pointer(scene)) ? (dropdown.picked_bins[] = dropdown.bins[] == 0 ? 1 : 0) : pick!(i))
        return Consume(true)
    end
    on(scene, ev.scroll; priority = 80) do (_, y)
        is_open[] || return Consume(false)
        scroll_to!(first_row[] - Int(sign(y)))
        return Consume(true)
    end
    on(scene, ev.unicode_input; priority = 80) do letter
        (is_open[] && !typing[]) || return Consume(false)
        isprint(letter) && search!(query[] * letter)
        return Consume(true)
    end
    on(scene, ev.keyboardbutton; priority = 80) do button
        (is_open[] && !typing[] && button.action != Keyboard.release) || return Consume(false)
        key = button.key
        key == Keyboard.backspace && search!(chop(query[]))
        key == Keyboard.escape && (is_open[] = false)
        key == Keyboard.enter && pick!(pointed[])
        ## At the end of the shown options, the list scrolls.
        key == Keyboard.down && (pointed[] + columns() <= length(shown[]) ? (pointed[] += columns()) : scroll_to!(first_row[] + 1))
        key == Keyboard.up && (pointed[] > columns() ? (pointed[] -= columns()) : scroll_to!(first_row[] - 1))
        key == Keyboard.right && (pointed[] = min(pointed[] + 1, length(shown[])))
        key == Keyboard.left && (pointed[] = max(pointed[] - 1, 1))
        return Consume(true)
    end

    listen_to_press!(dropdown, hovered) do
        search!("")
        pointed[] = 0
        pressed[] = nothing
        is_open[] = true
    end
    return dropdown
end

# Call `click()` when the user presses the block and lets go, unless the press became a drag. A block without a grip leaves
# the drag to the panel, which scrolls.
function listen_to_press!(click, block, hovered)
    scene = block.blockscene
    bbox = block.layoutobservables.computedbbox
    (; grip, dragged) = block
    ev = Makie.events(scene)
    start = Ref{Union{Nothing, Point2f}}(nothing)
    on(scene, ev.mouseposition; priority = 60) do _
        position = pointer(scene)
        set!(hovered, position in bbox[])
        start[] === nothing && return Consume(false)
        moved = position - start[]
        if grip[]
            (dragged[] === nothing && abs(moved[2]) < DRAG_START) || (dragged[] = moved[2])
            return Consume(true)
        end
        maximum(abs, moved) < DRAG_START || (start[] = nothing)
        return Consume(false)
    end
    on(scene, ev.mousebutton; priority = 60) do button
        button.button == Mouse.left || return Consume(false)
        if button.action == Mouse.press
            pointer(scene) in bbox[] && (start[] = pointer(scene))
            return Consume(start[] !== nothing && grip[])
        end
        start[] === nothing && return Consume(false)
        start[] = nothing
        dragged[] === nothing || (dragged[] = nothing; return Consume(true))
        click()
        return Consume(true)
    end
    return
end
