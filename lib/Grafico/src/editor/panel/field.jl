"""
A field for one line of text on a dark background, which shows `hint` while it is empty. The user ends
typing with Enter, Escape or a click beside the field, and `focused` is `true` until then. The text
moves to the left where the cursor would leave the field.

Makie's `Textbox` finds its place only in a scene that starts at the corner of the window, and the
scenes of a [`ScrollArea`](@ref) start where the user has scrolled them.
"""
Makie.@Block Field begin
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
        "The text, also while the user types."
        text = ""
        hint = ""
        "Whether the user types in the field."
        focused = false
        font = CODE_FONT
        fontsize = 13
    end
end

const FIELD_PADDING = 4     # between the text and the sides of the field, in points

function Makie.initialize_block!(field::Field)
    outer = field.blockscene
    bbox = field.layoutobservables.computedbbox
    border = lift(focused -> focused ? INDIGO : with_alpha(INDIGO, 0), outer, field.focused)
    outline = lift(outer, bbox, field.corners) do bbox, corners
        rounded(Rect2f(minimum(bbox) .+ 0.5f0, max.(widths(bbox) .- 1, 0)), corners)
    end
    poly!(outer, outline; color = FIELD_COLOR, strokecolor = border, strokewidth = 1, inspectable = false)

    ## The text is in a scene of its own, which cuts it off at the sides of the field.
    area = lift(outer, bbox, outer.viewport; ignore_equal_values = true) do bbox, window
        Rect2i(round.(Int, minimum(bbox)) .+ minimum(window), max.(round.(Int, widths(bbox)), 0))
    end
    inner = Scene(outer, area; camera = campixel!)
    moved = Observable(0.0f0; ignore_equal_values = true)
    position = lift((area, moved) -> Point2f(FIELD_PADDING - moved, widths(area)[2] / 2), outer, area, moved)
    if !isempty(field.hint[])
        text!(inner, position; text = field.hint, visible = lift(isempty, outer, field.text), color = HINT_TEXT,
            font = field.font, fontsize = field.fontsize, align = (:left, :center), inspectable = false)
    end
    typed = Makie.editabletext!(inner, field.text; position, align = (:left, :center), focused = field.focused, color = VALUE_TEXT,
        font = field.font, fontsize = field.fontsize, cursor_color = :white, space = :pixel, multiline = false,
        manage_focus = false, on_submit = _ -> (field.focused[] = false))
    on(text -> set!(field.text, text), outer, typed.text)

    ## Keep the cursor inside the field, and no empty space after a text that is longer than the field.
    onany(outer, typed.cursors, field.text, area) do cursors, text, area
        width(text) = text_width(text, field.font[], field.fontsize[])
        room = widths(area)[1] - 2FIELD_PADDING
        cursor = isempty(cursors) ? 0.0f0 : width(first(text, first(cursors).head))
        moved[] = clamp(clamp(moved[], cursor - room, cursor), 0, max(width(text) - room, 0))
    end

    ## The text puts the cursor where the user clicks, with priority 60, if the field has the focus by then.
    on(outer, Makie.events(outer).mousebutton; priority = 70) do event
        event.button == Mouse.left && event.action == Mouse.press && set!(field.focused, pointer(outer) in bbox[])
        return Consume(false)
    end
    on(outer, Makie.events(outer).keyboardbutton; priority = 70) do event
        event.key == Keyboard.escape && event.action == Keyboard.press && set!(field.focused, false)
        return Consume(false)
    end
    return
end
