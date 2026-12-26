# Use the cross-section view from Julia: include this file in a REPL of DataBrowser.
# The functions read and write what the view holds; the view computes the potential (see device.jl).
using DataBrowser: views, output, write!

const view_id = "device"

# What the view shows now.
shown(workspace) = output(views(workspace)[view_id])

"""
    set_shapes!(workspace, shapes)

Draw `shapes` in place of all shapes of the view. Each shape is a named tuple
`(; x, y, width, height, voltage, permittivity)`: the lower left corner and the size in nm, with `y`
upward from the lower edge of the drawing. A metal has `permittivity=nothing`, and an insulator
`voltage=nothing`. Where shapes overlap, the later one counts. The view names them `metal 1`,
`insulator 1` and so on.
"""
function set_shapes!(workspace, shapes)
    count = Dict("metal" => 0, "insulator" => 0)
    drawn = map(collect(shapes)) do s
        (s.voltage === nothing) != (s.permittivity === nothing) ||
            throw(ArgumentError("Give a shape either a voltage or a permittivity, and the other as nothing: $s"))
        type = s.voltage === nothing ? "insulator" : "metal"
        value = something(s.voltage, s.permittivity)
        all(isfinite, (s.x, s.y, s.width, s.height, value)) && s.width > 0 && s.height > 0 &&
            (type == "metal" || value > 0) ||
            throw(ArgumentError("A shape needs finite numbers, a positive size and, for an insulator, a positive permittivity: $s"))
        count[type] += 1
        Dict{String,Any}("name" => "$type $(count[type])", "type" => type, "value" => Float64(value),
                         "x" => Float64(s.x), "y" => Float64(s.y), "w" => Float64(s.width), "h" => Float64(s.height))
    end
    write!(workspace, "view/$view_id/state/shapes", drawn)
    return nothing
end

"""
    shapes(workspace)

The shapes that the view shows now, in the form that [`set_shapes!`](@ref) takes, from back to front.
"""
shapes(workspace) = map(shown(workspace).shapes) do s
    metal = s["type"] == "metal"
    value = Float64(s["value"])
    (; x=Float64(s["x"]), y=Float64(s["y"]), width=Float64(s["w"]), height=Float64(s["h"]),
       voltage=metal ? value : nothing, permittivity=metal ? nothing : value)
end

# Fail for a point outside the drawing.
check_point(drawing, x, y) = 0 <= x <= drawing.width && 0 <= y <= drawing.height ||
    throw(ArgumentError("($x, $y) nm is outside the drawing of $(drawing.width) × $(drawing.height) nm"))

"""
    potential(workspace, x, y)

The potential in volts that the view shows at the point `(x, y)` in nm: that of the square of about
3 nm that holds the point, as the view reads it out under the mouse. Without a metal the view shows
no potential, and this fails.
"""
function potential(workspace, x, y)
    drawing = shown(workspace)
    check_point(drawing, x, y)
    drawing.solved || error("The view shows no potential: add a metal")
    values = reinterpret(Float32, drawing.potential)   # row by row from the bottom
    i = min(floor(Int, x / drawing.width * drawing.nx), drawing.nx - 1)
    j = min(floor(Int, y / drawing.height * drawing.ny), drawing.ny - 1)
    return Float64(values[j * drawing.nx + i + 1])
end

"""
    screen_position(workspace, x, y, width, height)

Where the view shows the point `(x, y)` in nm, as `(from_left, from_top)` in pixels, if the area of
the view, below the title bar of its window, is `width` by `height` pixels.
"""
function screen_position(workspace, x, y, width, height)
    drawing = shown(workspace)
    check_point(drawing, x, y)
    # The layout of mods/crosssection.js: 8 px around, the fields (60 px), a gap of 6 px, the drawing,
    # a gap of 6 px and the color bar (18 px).
    left, top = 8, 8 + 60 + 6
    w, h = width - 16, height - 16 - 60 - 18 - 12
    w > 0 && h > 0 || throw(ArgumentError("A view of $width × $height pixels has no room for the drawing"))
    # The drawing keeps its shape, with a margin of 4 nm, and is centered in its space.
    margin = 4
    scale = min(w / (drawing.width + 2margin), h / (drawing.height + 2margin))
    from_left = left + w / 2 + (x - drawing.width / 2) * scale
    from_top = top + h / 2 - (y - drawing.height / 2) * scale
    return (from_left, from_top)
end
