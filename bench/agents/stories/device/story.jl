# The story "Draw a device and see its field": the user draws the cross-section of a device, and sees the electric
# potential in it.
#
# The checks draw two parallel plates in place of the device. Between wide plates the potential is known exactly: it
# rises evenly from one plate to the other, and with two insulators between them it bends where they meet.
#
#          ┌────────────────────────┐ y = 190
#          │ upper plate, 1.1 V     │
#          └────────────────────────┘ y = 170
#           upper insulator, ε = 11.7
#           ─────────────────────────  y = 150
#           lower insulator, ε = 3.9
#          ┌────────────────────────┐ y = 130
#          │ lower plate, -0.3 V    │
#          └────────────────────────┘ y = 110
#          x = 50                  350

metal(y, voltage) = (; x=50, y, width=300, height=20, voltage, permittivity=nothing)
insulator(y, permittivity) = (; x=50, y, width=300, height=20, voltage=nothing, permittivity)

# Whether the potential is `wanted` at the height `y` between the plates, to 5 % of the voltage of 1.4 V between them.
near(value, wanted) = value isa Real && abs(value - wanted) < 0.07
potential_is(tool, wanted) = soon(() -> all(near(tool.potential(tool.workspace, 200, y), V) for (y, V) in wanted))
plates(; low=-0.3, high=1.1) = [metal(110, low), metal(170, high)]

# The place of the point (x, y) of the drawing on the page, in pixels.
function on_page(tool, x, y)
    box = ask_page(tool.page, "box $(tool.window)")
    left, top = tool.screen_position(tool.workspace, x, y, box["width"], box["height"])
    return box["x"] + left, box["y"] + top
end

# Hold the upper plate at its middle and move it up by 30 nm, call `held` before letting go, and return its result.
function drag_upper_plate(held, tool)
    tool.set_shapes!(tool.workspace, plates())
    soon(() -> near(tool.potential(tool.workspace, 200, 150), 0.4)) || error("the plates have the wrong potential before the drag")
    sleep(1)    # the page draws the new shapes
    ask_page(tool.page, "down $(join(on_page(tool, 200, 180), ' '))")
    foreach(y -> ask_page(tool.page, "move $(join(on_page(tool, 200, y), ' '))"), 183:3:210)
    result = held()
    ask_page(tool.page, "up")
    return result
end
upper_plate(tool) = argmax(s -> something(s.voltage, -Inf), tool.shapes(tool.workspace))

Story(
    name="device",
    messages=[
        """
        I want to draw the cross-section of a device in DataBrowser and see the electric potential in it, in the same view. The \
        drawing is 400 nm wide and 300 nm high. The shapes are rectangles, and I move and resize them with the mouse. Each one is \
        either a metal with a voltage, or an insulator with a relative permittivity. Where I draw nothing, there is vacuum. There \
        are no free charges for now. Start with something sensible: a wire on a substrate, an oxide on the wire, and a gate on top.""",
        """
        Good. The potential should follow while I drag a shape, and not only when I let go. I also want to change the voltage of \
        a shape in the view.""",
    ],
    handover="""
    set_shapes!(workspace, shapes)
        draws `shapes` in place of all shapes in your view. `shapes` is a vector of named tuples (; x, y, width, height, voltage, \
    permittivity): the lower left corner and the size in nm, with y upwards from the lower edge of the drawing. A metal has \
    `permittivity=nothing`, and an insulator `voltage=nothing`.
    shapes(workspace)
        the shapes that your view shows now, in the same form.
    potential(workspace, x, y)
        the potential in volts that your view shows at a point, given in nm as above.
    screen_position(workspace, x, y, width, height)
        where your view shows that point, as (pixels from its left edge, pixels from its top edge), if the area of the view \
    is `width` by `height` pixels.""",
    checks=[
        "the page shows the view without an error" => function (tool)
            ask_page(tool.page, "box $(tool.window)")
            sleep(3)
            found = ask_page(tool.page, "errors")
            isempty(found) || error(join(found, "\n"))
            return true
        end,
        "the potential between two plates is right" => function (tool)
            tool.set_shapes!(tool.workspace, plates())
            return potential_is(tool, [140 => 0.05, 150 => 0.4, 160 => 0.75])
        end,
        "the permittivity counts" => function (tool)
            tool.set_shapes!(tool.workspace, [plates(); insulator(130, 3.9); insulator(150, 11.7)])
            return potential_is(tool, [140 => 0.225, 150 => 0.75, 160 => 0.925])
        end,
        "the view shows a change of the potential" => function (tool)
            ## Only the voltages change, so the colors have to. A number written on a plate changes far fewer pixels.
            for (low, high) in [(0.0, 1.0), (1.0, 0.0)]
                tool.set_shapes!(tool.workspace, plates(; low, high))
                potential_is(tool, [140 => 0.75low + 0.25high]) || return false
                sleep(3)
                low == 0 && ask_page(tool.page, "changed $(tool.window)")
            end
            return ask_page(tool.page, "changed $(tool.window)") > 0.05
        end,
        "the mouse moves a shape" => function (tool)
            drag_upper_plate(() -> nothing, tool)
            return soon(() -> abs(upper_plate(tool).y - 200) < 6 && abs(upper_plate(tool).x - 50) < 6)
        end,
        "the potential follows during a drag" =>
            tool -> drag_upper_plate(() -> potential_is(tool, [150 => 0.1]), tool),
        "the drawing is still there after reopening" => function (tool)
            tool.set_shapes!(tool.workspace, plates(; low=0.2, high=0.9))
            sleep(2)
            return reopened(tool, "sort([s.voltage for s in shapes(workspace)]) ≈ [0.2, 0.9] && abs(potential(workspace, 200, 150) - 0.55) < 0.07")
        end,
    ],
    ## Each solution that is wrong in one place, and the checks that have to fail for it.
    wrong=[
        (; name="ignores the permittivity", file="field.jl", change="shapes[k][6]\n         end for i in 1:nx-1" => "1.0\n         end for i in 1:nx-1",
            fails=["the permittivity counts"]),
        (; name="draws the potential of the start for ever", file="mods/field.js", change="field.width = nx" => "if (field.done) return\n      field.done = true\n      field.width = nx",
            fails=["the view shows a change of the potential"]),
        (; name="computes only when the user lets go", file="mods/field.js",
            change="rt.write(view.state.shapes, shapes)\n      draw()\n    }\n    canvas.onpointerup = () => (held = undefined)" =>
                "draw()\n    }\n    canvas.onpointerup = () => (rt.write(view.state.shapes, shapes), held = undefined)",
            fails=["the potential follows during a drag"]),
        (; name="moves shapes the wrong way", file="mods/field.js", change="at[k] - held.at[k]" => "held.at[k] - at[k]",
            fails=["the mouse moves a shape", "the potential follows during a drag"]),
        (; name="keeps the drawing out of the project", file="solve.sh", change="printf 'include(\"field.jl\")\\n' >> project.jl" => ":",
            fails=["the drawing is still there after reopening"]),
        (; name="has an error in the page", file="mods/field.js", change="const size = new" => "setTimeout(() => { throw new Error('broken') })\n    const size = new",
            fails=["the page shows the view without an error"]),
    ],
)
