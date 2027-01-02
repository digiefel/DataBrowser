"""
Text in one or more lines, which the user can select with the mouse and copy with Ctrl+C, or with Cmd+C on macOS. The line breaks
are in `text`, and the copy has spaces in their place.

Makie draws and selects the text with its recipe for a text that the user edits. While `focused` is `true`, the keys that move
the selection go to that recipe. Any other key ends the selection, and goes on to the rest of the panel.
"""
Makie.@Block SelectableText begin
    @attributes begin
        halign = :left
        valign = :center
        width = Makie.Auto()
        height = Makie.Auto()
        tellwidth = false
        tellheight = true
        alignmode = Makie.Inside()
        text = ""
        color = :black
        font = TEXT_FONT
        fontsize = 12
        "Whether the user has clicked the text last, so that a selection shows."
        focused = false
    end
end

const MODIFIERS = (Keyboard.left_shift, Keyboard.right_shift, Keyboard.left_alt, Keyboard.right_alt,
    Keyboard.left_control, Keyboard.right_control, Keyboard.left_super, Keyboard.right_super)

function Makie.initialize_block!(block::SelectableText)
    scene = block.blockscene
    bbox = block.layoutobservables.computedbbox
    corner = lift(bbox -> Point2f(minimum(bbox)[1], maximum(bbox)[2]), scene, bbox)
    drawn = Makie.editabletext!(scene, block.text; position = corner, align = (:left, :top), focused = block.focused, color = block.color,
        font = block.font, fontsize = block.fontsize, cursor_width = 0, space = :pixel, manage_focus = false)
    on(scene, block.text; update = true) do text
        drawn.cursors[] = [Makie.EditCursor(0)]
        block.layoutobservables.autosize[] = (nothing, text_height(text, block.font[], block.fontsize[]))
    end

    ## The recipe starts a selection at a press, with priority 60, if the text has the focus by then.
    ev = Makie.events(scene)
    on(scene, ev.mousebutton; priority = 70) do event
        event.button == Mouse.left && event.action == Mouse.press && set!(block.focused, pointer(scene) in bbox[])
        return Consume(false)
    end
    on(scene, ev.keyboardbutton; priority = 70) do event
        (block.focused[] && event.action != Keyboard.release && !(event.key in MODIFIERS)) || return Consume(false)
        control = !isdisjoint(ev.keyboardstate, (Keyboard.left_control, Keyboard.right_control, Keyboard.left_super, Keyboard.right_super))
        if control && event.key == Keyboard.c
            copy_text(replace(selected_text(block.text[], drawn.cursors[]), '\n' => ' '))
            return Consume(true)
        end
        moves = event.key in (Keyboard.left, Keyboard.right, Keyboard.up, Keyboard.down) || control && event.key == Keyboard.a
        moves || (block.focused[] = false)
        return Consume(false)
    end
    on(scene, ev.unicode_input; priority = 70) do _
        set!(block.focused, false)
        return Consume(false)
    end
    return
end

selected_text(text, cursors) = join((chop(first(text, max(cursor.anchor, cursor.head)); head = min(cursor.anchor, cursor.head), tail = 0) for cursor in cursors), '\n')

# The height of the lines of `text` in points.
function text_height(text, font, fontsize)
    font = Makie.to_font(font)
    return fontsize * (Makie.FreeTypeAbstraction.ascender(font) - Makie.FreeTypeAbstraction.descender(font) +
        count('\n', text) * font.height / font.units_per_EM)
end

# Give `text` to the clipboard, and return whether that worked. On Linux, Julia needs the program xclip, xsel or wl-clipboard for this.
function copy_text(text)
    isempty(text) && return true
    try
        clipboard(text)
        return true
    catch
        return false
    end
end
