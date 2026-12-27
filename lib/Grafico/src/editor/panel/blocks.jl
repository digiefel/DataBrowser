# The controls of the editor panel that Makie has no block for, made as Makie blocks: `Plate`, a
# shape with a text, `Links`, words to click, and `Dropdown`, a list that opens. `Field`, for text, is in field.jl, and
# `ColorButton` in color_picker.jl. The panel uses Makie's own `Label` and `Slider` for the rest.

rgb(r, g, b, a = 255) = RGBAf(r / 255, g / 255, b / 255, a / 255)

"""
The colors of the panel, those of the website of Grafico. A block has them in its attribute `palette`.
"""
struct Palette
    ground::RGBAf        # behind everything
    field::RGBAf         # of a control
    edge::RGBAf          # of thin lines, and of a control under the pointer
    line::RGBAf          # around an open list
    text::RGBAf
    dim::RGBAf           # of names and hints
    warning::RGBAf       # of an argument without a column
    error::RGBAf
    block::RGBAf         # behind the name of a line of settings, such as `Axes`
    place::RGBAf         # behind an argument that counts by its position
    place_text::RGBAf
    code::RGBAf          # behind `ƒ`, and the same three for an `ƒ` that is on
    code_text::RGBAf
    code_on::RGBAf
end
Palette(; colors...) = Palette((RGBAf(parse(RGB, colors[name]), 1) for name in fieldnames(Palette))...)

const LIGHT = Palette(ground = "#ffffff", field = "#f4f2ed", edge = "#c9c4b9", line = "#17140f", text = "#17140f", dim = "#6b665e",
    warning = "#c25000", error = "#b3261e", block = "#dedad0", place = "#d9ecf8", place_text = "#4b6474",
    code = "#cdeadd", code_text = "#00624a", code_on = "#007a59")
const DARK = Palette(ground = "#171511", field = "#25221c", edge = "#4a453c", line = "#a39d92", text = "#f3efe7", dim = "#a39d92",
    warning = "#ff7a2e", error = "#ff8f80", block = "#3a362e", place = "#1c3442", place_text = "#8fb4c9",
    code = "#123f33", code_text = "#5fe0b4", code_on = "#008562")

const ROLE_COLOR = rgb(86, 180, 233)      # behind the role of an argument
const LAYER_COLOR = rgb(255, 122, 46)     # behind the plot type of a layer
const INK = rgb(23, 20, 15)               # the text on these two
const CLEAR = rgb(0, 0, 0, 0)

const DRAG_START = 5       # how far the pointer moves before a press becomes a drag, in points

font_path(name) = joinpath(@__DIR__, "..", "..", "..", "assets", "fonts", name)
const TEXT_FONT = font_path("Inter-Regular.ttf")
const TITLE_FONT = font_path("Inter-SemiBold.ttf")
const CODE_FONT = font_path("JetBrainsMono-Regular.ttf")
const ROW_HEIGHT = 28      # of a control, in points

# The place of the pointer in the coordinates of `scene`.
pointer(scene) = Point2f(Makie.mouseposition_px(scene))

rgbaf(color) = Base.inferencebarrier(RGBAf)(Makie.to_color(color))::RGBAf
rgbaf(color::RGBAf) = color

mix(a, b, t) = RGBAf(((1 - t) .* (a.r, a.g, a.b) .+ t .* (b.r, b.g, b.b))..., 1)
with_alpha(c, alpha) = RGBAf(c.r, c.g, c.b, alpha)

# The rectangle inside `bbox`, `inset` points from its sides.
inner_edge(bbox, inset = 0.5f0) = Rect2f(minimum(bbox) .+ inset, max.(widths(bbox) .- 2inset, 0))

# The width of `text` in points.
function text_width(text, font, fontsize)
    font = Makie.to_font(font)
    advance(c) = Makie.FreeTypeAbstraction.hadvance(Makie.FreeTypeAbstraction.get_extent(font, c))
    return fontsize * sum(advance, text; init = 0.0f0)
end

# `text`, or as much of its start as fits in `width` points, with "…" after it.
function shorten(text, font, fontsize, width)
    (isempty(text) || text_width(text, font, fontsize) <= width) && return String(text)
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

"""
A rectangle with a text and a small drawing. The panel uses it for each button.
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
        color = :transparent
        "The color under the pointer, or `automatic` for the same color."
        color_hover = Makie.automatic
        strokecolor = :transparent
        strokecolor_hover = Makie.automatic
        "The text, cut off where the block ends. A block made with an empty text never shows one."
        label = ""
        labelcolor = :black
        font = TEXT_FONT
        fontsize = 13
        "The side of the text: `:left` or `:center`."
        align = :center
        "The distance between the text and the side of the block."
        padding = 9
        "The drawing: polygons, with points measured from the center of the block. A block made with no polygons never shows any."
        drawing = Vector{Point2f}[]
        "Where the middle of the drawing is, from the left side of the block, or `automatic` for the middle of the block."
        drawing_at = Makie.automatic
        "One color for each polygon of the drawing."
        drawingcolor = RGBAf[]
        "The color of a thick line at the bottom."
        underline = CLEAR
        "Whether the user can drag the block, as a `Dropdown` with a grip. It then shows dots at its left."
        grip = false
        dragged = nothing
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
    shape = lift((bbox, stroke) -> inner_edge(bbox, stroke.alpha > 0 ? 0.5f0 : 0.0f0), scene, bbox, stroke)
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
            plate.drawing_at[] === Makie.automatic || (center = Point2f(minimum(bbox)[1] + plate.drawing_at[], center[2]))
            [Makie.Polygon(Point2f[center + p for p in polygon]) for polygon in drawing::Drawing]
        end
        poly!(scene, polygons; color = plate.drawingcolor, strokewidth = 0, inspectable = false)
    end

    poly!(scene, lift(b -> Rect2f(minimum(b), widths(b)[1], 2), scene, bbox); color = plate.underline, strokewidth = 0, inspectable = false)

    if plate.grip[]
        listen_to_press!(() -> plate.clicks[] += 1, plate, hovered)
        return plate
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

"""
Words that the user clicks, such as `+ color  + marker`, in as many lines as they need. `clicked` is
the place of the word that the user clicked last, and changes with each click.
"""
Makie.@Block Links begin
    @attributes begin
        halign = :left
        valign = :center
        width = Makie.Auto()
        height = ROW_HEIGHT
        tellwidth = false
        tellheight = true
        alignmode = Makie.Inside()
        names = String[]
        palette = LIGHT
        fontsize = 13
        clicked = Ref(0)
    end
end

const LINK_GAP = 13     # between two words, in points

# The place of each word: its left end, and its line from the top.
function flow(names, fontsize, width)
    x, line = 0.0f0, 0
    return map(names) do name
        size = text_width(name, TEXT_FONT, fontsize)
        x > 0 && x + size > width && ((x, line) = (0.0f0, line + 1))
        place = (; x, line, size)
        x += size + LINK_GAP
        place
    end
end

# The height of the words in an area of the given width.
flow_height(names, fontsize, width) = ROW_HEIGHT * (1 + maximum(place -> place.line, flow(names, fontsize, width); init = 0))

function Makie.initialize_block!(links::Links)
    scene = links.blockscene
    bbox = links.layoutobservables.computedbbox
    places = lift((names, fontsize, bbox) -> flow(names, fontsize, widths(bbox)[1]), scene, links.names, links.fontsize, bbox)
    box(place, bbox) = Rect2f(minimum(bbox)[1] + place.x, maximum(bbox)[2] - ROW_HEIGHT * (place.line + 1), place.size, ROW_HEIGHT)
    boxes = lift((places, bbox) -> [box(place, bbox) for place in places], scene, places, bbox)
    hovered = Observable(0)
    text!(scene, lift(boxes -> [Point2f(minimum(box)[1], minimum(box)[2] + ROW_HEIGHT / 2) for box in boxes], scene, boxes);
        text = links.names, font = TEXT_FONT, fontsize = links.fontsize, align = (:left, :center), inspectable = false,
        color = lift((names, i, palette) -> [k == i ? palette.text : palette.dim for k in eachindex(names)], scene, links.names, hovered, links.palette))
    poly!(scene, lift((boxes, i) -> i in eachindex(boxes) ? Rect2f(minimum(boxes[i]) .+ (0, 5), widths(boxes[i])[1], 1) : Rect2f(0, 0, 0, 0), scene, boxes, hovered);
        color = lift(palette -> palette.text, scene, links.palette), strokewidth = 0, inspectable = false)
    find(position) = something(findfirst(box -> position in box, boxes[]), 0)
    mouse = Makie.addmouseevents!(scene, bbox)
    Makie.onmouseover(event -> (set!(hovered, find(event.px)); Consume(false)), mouse)
    Makie.onmouseout(_ -> (set!(hovered, 0); Consume(false)), mouse)
    for on_click in (Makie.onmouseleftclick, Makie.onmouseleftdoubleclick)
        on_click(mouse) do event
            i = find(event.px)
            i == 0 || (links.clicked[] = Ref(i))
            return Consume(false)
        end
    end
    return links
end

"""
A number that the user drags along a line, from `low` to `high` in steps of `step`. While the user
drags, `picked` gets each new number.
"""
Makie.@Block NumberSlider begin
    @attributes begin
        halign = :center
        valign = :center
        width = Makie.Auto()
        height = ROW_HEIGHT
        tellwidth = false
        tellheight = true
        alignmode = Makie.Inside()
        palette = LIGHT
        low = 0.0
        high = 1.0
        step = 0.1
        value = 0.0
        picked = 0.0
        "How many times the user has clicked the number."
        clicks = 0
    end
end

const NUMBER_WIDTH = 40     # of the number at the right of a slider, in points

function Makie.initialize_block!(slider::NumberSlider)
    scene = slider.blockscene
    bbox = slider.layoutobservables.computedbbox
    ## The part of the block in which the middle of the handle moves.
    track = lift(b -> (minimum(b)[1] + 9, max(maximum(b)[1] - NUMBER_WIDTH - 8, minimum(b)[1] + 10)), scene, bbox)
    middle(b) = minimum(b)[2] + widths(b)[2] / 2
    poly!(scene, lift((b, (left, right)) -> Rect2f(left, middle(b) - 1, right - left, 2), scene, bbox, track);
        color = lift(p -> p.edge, scene, slider.palette), strokewidth = 0, inspectable = false)
    handle = lift(scene, bbox, track, slider.low, slider.high, slider.value) do bbox, (left, right), low, high, value
        Rect2f(left + (right - left) * clamp((value - low) / (high - low), 0, 1) - 4, middle(bbox) - 8, 8, 16)
    end
    poly!(scene, handle; color = lift(p -> p.text, scene, slider.palette), strokewidth = 0, inspectable = false)
    text!(scene, lift(b -> Point2f(maximum(b)[1] - 8, middle(b)), scene, bbox); text = lift(v -> number_code(v, slider.step[]), scene, slider.value),
        color = lift(p -> p.text, scene, slider.palette), font = CODE_FONT, fontsize = 12, align = (:right, :center), inspectable = false)

    ## A press becomes a drag when the pointer moves to the side. A finger that moves up or down scrolls the panel.
    start = Ref{Union{Nothing, Point2f}}(nothing)
    held = Ref(false)
    function choose!(x)
        left, right = track[]
        (; low, high, step) = slider
        value = low[] + clamp((x - left) / (right - left), 0, 1) * (high[] - low[])
        value = clamp(round(value / step[]) * step[], low[], high[])
        value == slider.value[] && return
        slider.value[] = value
        slider.picked[] = value
        return
    end
    ev = Makie.events(scene)
    on(scene, ev.mousebutton; priority = 60) do event
        event.button == Mouse.left || return Consume(false)
        position = pointer(scene)
        if event.action == Mouse.press
            position in bbox[] && (start[] = position)
            return Consume(false)
        end
        start[] === nothing && return Consume(false)
        held[] || (position[1] > track[][2] + 8 ? (slider.clicks[] += 1) : choose!(position[1]))
        start[], held[] = nothing, false
        return Consume(true)
    end
    on(scene, ev.mouseposition; priority = 60) do _
        start[] === nothing && return Consume(false)
        x, y = pointer(scene) - start[]
        if !held[]
            max(abs(x), abs(y)) < DRAG_START && return Consume(true)
            abs(x) < abs(y) && (start[] = nothing; return Consume(false))
            held[] = true
        end
        choose!(pointer(scene)[1])
        return Consume(true)
    end
    return slider
end

# The number as code, at a multiple of `step`: `9`, `9.5` or `0.82`.
function number_code(value, step)
    value = round(round(value / step) * step; digits = 3)
    return isinteger(value) ? string(Int(value)) : string(value)
end
