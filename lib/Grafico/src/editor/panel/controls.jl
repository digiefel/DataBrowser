# The controls that edit the value of a setting, and the function that makes each of them.

"A field that takes any Julia code."
struct CodeField end
"A value that the panel only shows, such as one color for each point."
struct ReadOnly end
"A field for text, without the quotes that the code has around it."
struct TextField end
"A list of options, with a note for each one or no notes."
struct Choice
    options::Vector{String}
    notes::Vector{String}
end
Choice(options) = Choice(options, String[])
alike(a::Choice, b::Choice) = same_values(a, b)
"A button for each option: the text of the button, and the code of the option."
struct Segments
    options::Vector{Pair{String, String}}
end
"A list of colormaps, with a strip that shows the colors of the chosen one."
struct ColormapChoice end
"The themes, each with a small picture."
struct ThemeChoice end
"The types of plots, each with a small picture."
struct PlotTypeChoice end
"A number from `low` to `high`, a multiple of `step`, that the user drags along a line."
struct Range
    low::Float64
    high::Float64
    step::Float64
end
"A box that shows the color, and opens a color picker."
struct Swatch end
const Control = Union{CodeField, ReadOnly, TextField, Choice, Segments, ColormapChoice, ThemeChoice, PlotTypeChoice, Range, Swatch}

## Without these methods, two lists with the same options would differ.
Base.:(==)(a::Choice, b::Choice) = a.options == b.options && a.notes == b.notes
Base.:(==)(a::Segments, b::Segments) = a.options == b.options

const NO_COLUMNS = Choice(String[])
const YES_NO = Segments(["yes" => "true", "no" => "false"])
const COLORMAPS = [":viridis", ":plasma", ":inferno", ":magma", ":cividis", ":turbo", ":coolwarm", ":RdBu",
    ":grays", ":thermal", ":haline", ":batlow", ":balance", ":roma", ":vik"]
const MARKERS = [":circle", ":rect", ":diamond", ":utriangle", ":dtriangle", ":cross", ":xcross", ":star5"]
const LINESTYLES = ["solid" => ":solid", "dash" => ":dash", "dot" => ":dot"]
const THEMES = ["none", "default", "dark", "black", "light", "minimal", "ggplot2", "latexfonts"]

_color(code) = try
    Makie.to_color(evaluate_attribute(code))
catch
    nothing
end
# The text that the code `"Rainfall"` stands for, or `nothing` for other code.
text_of(code) = (value = Meta.parse(code; raise = false); value isa String ? value : nothing)

"Whether the control can show the value `code`. If it cannot, the panel shows a `CodeField`."
shows(::Union{CodeField, ReadOnly, ThemeChoice, PlotTypeChoice}, code) = true
shows(::TextField, code) = text_of(code) !== nothing
shows(control::Choice, code) = code in control.options
shows(control::Segments, code) = any(option -> last(option) == code, control.options)
shows(::ColormapChoice, code) = code in COLORMAPS
shows(::Range, code) = tryparse(Float64, code) !== nothing
shows(::Swatch, code) = _color(code) isa Colorant

"Whether the control has the button `ƒ`, which changes it to a field for code."
takes_code(::Control) = true
takes_code(::Union{CodeField, ReadOnly, ThemeChoice}) = false

"The control for an attribute of a plot, such as `alpha`."
function attribute_control(key)
    key in ("color", "strokecolor", "glowcolor") && return Swatch()
    key == "markersize" && return Range(1, 40, 0.5)
    key == "fontsize" && return Range(4, 72, 1)
    key in ("linewidth", "strokewidth", "glowwidth") && return Range(0, 12, 0.5)
    key == "alpha" && return Range(0, 1, 0.05)
    key == "span" && return Range(0, 1, 0.05)
    key == "degree" && return Range(0, 2, 1)
    key == "bins" && return Range(1, 100, 1)
    key == "colormap" && return ColormapChoice()
    key == "marker" && return Choice(MARKERS)
    key == "linestyle" && return Segments(LINESTYLES)
    key in ("text", "label") && return TextField()
    return CodeField()
end

## Making blocks. A function that runs later, such as after a click, reads `place.row.line`, the line
## that the blocks show then.

"The place of a line: its row, and the grid in it that takes the blocks."
struct LinePlace
    panel::PlotEditor
    page::Page
    row::Row
    grid::GridLayout
end
palette(place::LinePlace) = place.panel.palette

# Make a block of the type `B` in the given columns of the line.
function add!(place::LinePlace, B, columns; kw...)
    block = B(place.page.area.scene; kw...)
    ## The layout sets the place of every block again at each change. A block that stays in its place
    ## then needs no new plots.
    block.layoutobservables.computedbbox.ignore_equal_values = true
    push!(place.row.blocks, block)
    place.grid[1, columns] = block
    return block
end

# The place for blocks side by side in the given columns of the line.
function inside(place::LinePlace, columns, count; gap = 0)
    inner = quiet_grid(1, count)
    place.grid[1, columns] = inner
    count > 1 && colgap!(inner, gap)
    return LinePlace(place.panel, place.page, place.row, inner)
end

const NAME_WIDTH = 98        # of the role of an argument, or the name of a setting, in points
const CODE_WIDTH = 28        # of the button `ƒ`
const REMOVE_WIDTH = 28      # of the button at the end of a line

# The place for a name, a control, its list of columns, its `ƒ` button and the button at the end of the
# line, which have the same width in every line.
function aligned(place::LinePlace; name = NAME_WIDTH, columns = 0)
    inner = inside(place, 1, 5)
    ## The controls of a line inside an open item stand below those of the other lines.
    place.row.edge === nothing || (name -= INDENT)
    for (i, width) in (1 => name, 3 => columns, 4 => CODE_WIDTH, 5 => REMOVE_WIDTH)
        colsize!(inner.grid, i, Fixed(width))
    end
    colgap!(inner.grid, 4, 2)
    return inner
end

# The functions stop with the scene of the block, when the panel deletes the block.
on_click(f, plate) = on(_ -> f(), plate.blockscene, plate.clicks)

plate!(place, columns; settings...) = add!(place, Plate, columns; labelcolor = palette(place).text, height = ROW_HEIGHT, settings...)
# The name of a setting. It shows as much of a long name as fits.
name!(place, label) = plate!(place, 1; label, labelcolor = palette(place).dim, fontsize = 12, align = :left)

# The button that removes something, which shows only while `show!(true)`.
function remove_button!(place, columns)
    (; error) = palette(place)
    button = plate!(place, columns; label = "×", labelcolor = error, fontsize = 17, padding = 0)
    return button, on -> set!(button.labelcolor, on ? error : CLEAR)
end

# The button `ƒ`, which changes between the control of the line and a field for its code.
function code_button!(place, columns)
    p = palette(place)
    button = plate!(place, columns; label = "ƒ", font = TITLE_FONT, fontsize = 16, padding = 0)
    function show!(line)
        set!(button.color, line.typed ? p.code_on : p.code)
        set!(button.labelcolor, line.typed ? RGBAf(1, 1, 1, 1) : p.code_text)
    end
    show!(place.row.line)
    on_click(() -> type_code!(place, !place.row.line.typed), button)
    return show!
end
function type_code!(place, typed)
    (; panel, row) = place
    key = subject(row.line)
    ## Without the field, the line shows the value from before.
    typed || forget_text!(panel, failing_setting(row.line))
    after_event(panel) do
        typed ? push!(panel.typed, key) : delete!(panel.typed, key)
        typed && (panel.focus = key)
    end
end

# A field for typed text, which `commit` receives when the user presses Enter or leaves the field.
# Escape brings back the text from before.
function field!(commit, place, columns, text; hint = "", font = CODE_FONT, takes_empty = false)
    field = add!(place, Field, columns; text, hint, font, palette = palette(place))
    shown = Ref(text)
    on(field.blockscene, field.focused) do focused
        typed = strip(field.text[])
        focused || (isempty(typed) && !takes_empty) || typed == shown[] || commit(String(typed))
    end
    on(field.blockscene, Makie.events(field.blockscene).keyboardbutton; priority = 75) do button
        field.focused[] && button.key == Keyboard.escape && button.action == Keyboard.press && (field.text[] = shown[])
        return Consume(false)
    end
    function show_text!(text)
        shown[] = text
        set!(field.text, text)
    end
    return field, show_text!
end

function dropdown!(pick, place, columns, options::Choice, label; settings...)
    p = palette(place)
    dropdown = add!(place, Dropdown, columns; options = options.options, notes = options.notes, label, palette = p,
        color = p.field, labelcolor = p.text, visible_area = () -> visible_area(place.page.area), settings...)
    on(pick, dropdown.blockscene, dropdown.picked)
    return dropdown
end

function show_options!(dropdown, options::Choice)
    set!(dropdown.options, options.options)
    set!(dropdown.notes, options.notes)
    return
end

"""
Make the control of a setting with the value `code`. It calls `edit(code)` with each new value, and
`type_code()` when the user wants to type the value. Returns the function that shows a value of another
control of the same type, such as another list of options.
"""
function control!(edit, type_code, place, ::CodeField, code)
    _, show_code! = field!(edit, place, 2, code)
    return (_, code) -> show_code!(code)
end

function control!(edit, type_code, place, ::ReadOnly, code)
    text = plate!(place, 2:4; label = code, labelcolor = palette(place).dim, align = :left)
    return (_, code) -> set!(text.label, code)
end

function control!(edit, type_code, place, ::TextField, code)
    _, show_text! = field!(text -> edit(repr(text)), place, 2, something(text_of(code), ""); font = TEXT_FONT, takes_empty = true)
    return (_, code) -> show_text!(something(text_of(code), ""))
end

function control!(edit, type_code, place, control::Choice, code)
    dropdown = dropdown!(edit, place, 2, control, code)
    return function (control, code)
        show_options!(dropdown, control)
        set!(dropdown.label, code)
    end
end

function control!(edit, type_code, place, control::Segments, code)
    p = palette(place)
    inner = inside(place, 2, length(control.options); gap = 2)
    colors(option, code) = last(option) == code ? (p.text, p.ground) : (p.field, p.text)
    plates = map(enumerate(control.options)) do (i, option)
        color, labelcolor = colors(option, code)
        plate = plate!(inner, i; label = first(option), color, labelcolor, fontsize = 12, padding = 2)
        on_click(() -> edit(last(place.row.line.control.options[i])), plate)
        plate
    end
    ## A longer word gets a wider button, so that all of them can be read in a narrow panel.
    fit(options) = for (i, (label, _)) in enumerate(options)
        colsize!(inner.grid, i, Auto(false, text_width(label, TEXT_FONT, 12) + 4))
    end
    fit(control.options)
    return function (control, code)
        fit(control.options)
        for (plate, option) in zip(plates, control.options)
            color, labelcolor = colors(option, code)
            set!(plate.label, first(option))
            set!(plate.color, color)
            set!(plate.labelcolor, labelcolor)
        end
    end
end

function control!(edit, type_code, place, ::ColormapChoice, code)
    colors(code) = Makie.to_color.(Makie.resample_cmap(Symbol(code[2:end]), 6))
    strip = reduce(vcat, [box(6x, -7, 6, 14) for x in -3:2])
    inner = inside(place, 2, 2)
    preview = plate!(inner, 1; color = palette(place).field, drawing = strip, drawingcolor = colors(code))
    dropdown = dropdown!(edit, inner, 2, Choice(COLORMAPS), code)
    colsize!(inner.grid, 1, Fixed(46))
    return function (_, code)
        set!(preview.drawingcolor, colors(code))
        set!(dropdown.label, code)
    end
end

function control!(edit, type_code, place, ::PlotTypeChoice, code)
    drawings = [[polygon => palette(place).text for polygon in drawing] for (_, drawing) in PLOT_DRAWINGS]
    dropdown = dropdown!(edit, place, 2, Choice(first.(PLOT_DRAWINGS)), code; drawings)
    return (_, code) -> set!(dropdown.label, code)
end

function control!(edit, type_code, place, ::ThemeChoice, code)
    dropdown = dropdown!(name -> edit(name), place, 2:4, Choice(THEMES), code; drawings = [theme_drawing(theme, palette(place)) for theme in THEMES])
    return (_, code) -> set!(dropdown.label, code)
end

function control!(edit, type_code, place, ::Swatch, code)
    inner = inside(place, 2, 2)
    p = palette(place)
    swatch = add!(inner, ColorButton, 1; color = _color(code), palette = p, visible_area = () -> visible_area(place.page.area))
    colsize!(inner.grid, 1, Fixed(32))
    text = plate!(inner, 2; label = code, color = p.field, align = :left, padding = 6)
    translate!(swatch.blockscene, 0, 0, 1)
    on(color -> edit(color_code(color)), swatch.blockscene, swatch.picked)
    on_click(() -> after_event(() -> swatch.is_open[] = true, place.panel), text)
    return function (_, code)
        set!(swatch.color, _color(code))
        set!(text.label, code)
    end
end

function control!(edit, type_code, place, control::Range, code)
    slider = add!(place, NumberSlider, 2; low = control.low, high = control.high, step = control.step, value = parse(Float64, code), palette = palette(place))
    on(value -> edit(number_code(value, slider.step[])), slider.blockscene, slider.picked)
    on_click(type_code, slider)
    return function (control, code)
        set!(slider.low, control.low)
        set!(slider.high, control.high)
        set!(slider.step, control.step)
        set!(slider.value, parse(Float64, code))
    end
end
