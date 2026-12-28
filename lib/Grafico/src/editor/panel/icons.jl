# The drawings of the buttons: polygons, with points measured from the center of the button.

const Drawing = Vector{Vector{Point2f}}

# Lines through `points`, `width` points wide, as a polygon for each line.
function strokes(points...; width = 1.4)
    corners = Point2f[Point2f(point) for point in points]
    return Drawing(map(1:(length(corners) - 1)) do i
        a, b = corners[i], corners[i + 1]
        along = normalize(b - a) * width / 2
        across = Point2f(-along[2], along[1])
        [a - along + across, b + along + across, b + along - across, a - along - across]
    end)
end
box(x, y, width, height) = Drawing([[(x, y), (x + width, y), (x + width, y + height), (x, y + height)]])
circle(x, y, radius) = Drawing([[Point2f(x + radius * cos(t), y + radius * sin(t)) for t in range(0, 2pi; length = 17)[1:16]]])

const RIGHT_ARROW = strokes((-1.8, 3.5), (1.7, 0), (-1.8, -3.5))
const DOWN_ARROW = strokes((-3.5, 1.8), (0, -1.7), (3.5, 1.8))
const GRIP_DOTS = reduce(vcat, [box(x - 1, y - 1, 2, 2) for x in (-2, 2) for y in (-4, 0, 4)])
const EYE = [strokes((-7, 0), (-4, 3.4), (0, 4.6), (4, 3.4), (7, 0), (4, -3.4), (0, -4.6), (-4, -3.4), (-7, 0); width = 1.2); circle(0, 0, 1.9)]
const CLOSED_EYE = strokes((-7, 1.5), (-4, -1.6), (0, -2.8), (4, -1.6), (7, 1.5); width = 1.2)

const UNDO_ICON = [strokes((6, -5), (6, 1.5), (-5.5, 1.5)); strokes((-2, 5), (-5.5, 1.5), (-2, -2))]
const REDO_ICON = [map(p -> Point2f(-p[1], p[2]), polygon) for polygon in UNDO_ICON]
const PLOT_ICON = [strokes((-5.5, 5.5), (-5.5, -5), (6, -5)); strokes((-3, -2), (4.5, 3.5))]
const ANNOTATIONS_ICON = [strokes((-5, -2), (-5, 4.5), (5, 4.5), (5, -2), (-5, -2)); strokes((0, -2), (0, -6))]
const CODE_ICON = [strokes((-2, 4.5), (-6.5, 0), (-2, -4.5)); strokes((2, 4.5), (6.5, 0), (2, -4.5))]

bars(heights; width = 7) = reduce(vcat, [box(-14.5 + (width + 1) * (i - 1), -9, width, h) for (i, h) in enumerate(heights)])
dots(points...) = reduce(vcat, [circle(x, y, 2) for (x, y) in points])
line(points...) = strokes(points...; width = 1.6)
const CURVE = ((-14, -7), (-4, 1), (4, -2), (14, 8))

"A drawing for each plot type of the list of layers, 36 points wide and 22 points high."
const PLOT_DRAWINGS = [
    "Scatter" => dots((-12, -6), (-4, 1), (4, -2), (12, 7)),
    "Lines" => line(CURVE...),
    "ScatterLines" => [line(CURVE...); dots(CURVE...)],
    "Smooth" => [line(((x, -7 + 13 / (1 + exp(-x / 4))) for x in -14:2:14)...); dots((-11, -3), (-5, -8), (4, 7), (11, 3))],
    "Stairs" => line((-14, -7), (-6, -7), (-6, 0), (2, 0), (2, 4), (9, 4), (9, 8), (14, 8)),
    "Stem" => [line((-14, -9), (14, -9)); line((-10, -9), (-10, 0)); line((0, -9), (0, 6)); line((10, -9), (10, 3)); dots((-10, 0), (0, 6), (10, 3))],
    "LineSegments" => [line((-14, -6), (-4, 2)); line((-2, -6), (6, 5)); line((7, -2), (14, 7))],
    "BarPlot" => bars((9, 17, 13)),
    "Hist" => bars((5, 13, 18, 10)),
    "Density" => Drawing([[(-14, -9), (-8, -7), (-4, 2), (0, 8), (4, 2), (8, -7), (14, -9)]]),
    "BoxPlot" => [line((-7, -5), (7, -5), (7, 4), (-7, 4), (-7, -5)); line((-7, 0), (7, 0)); line((0, 4), (0, 9)); line((0, -5), (0, -10))],
    "Violin" => Drawing([[(0, 10), (2, 4), (7, 0), (3, -5), (0, -10), (-3, -5), (-7, 0), (-2, 4)]]),
    "Band" => Drawing([[(-15, -2), (-4, 6), (5, 3), (15, 9), (15, 0), (5, -5), (-4, -2), (-15, -10)]]),
    "Errorbars" => reduce(vcat, [[line((x, y - 5), (x, y + 5)); line((x - 3, y - 5), (x + 3, y - 5)); line((x - 3, y + 5), (x + 3, y + 5)); circle(x, y, 1.8)] for (x, y) in ((-10, -3), (0, 3), (10, 0))]),
    "Rangebars" => reduce(vcat, [[line((x, y - 5), (x, y + 5)); line((x - 3, y - 5), (x + 3, y - 5)); line((x - 3, y + 5), (x + 3, y + 5))] for (x, y) in ((-10, -3), (0, 3), (10, 0))]),
    "Heatmap" => reduce(vcat, [box(-13 + 9i, -9 + 6j, 8, 5) for (i, j) in ((0, 0), (0, 2), (1, 1), (2, 0), (2, 2), (1, 2))]),
    "Contour" => [strokes(((r * cos(t), 0.6r * sin(t)) for t in range(0, 2pi; length = 17))...; width = 1.3) for r in (4, 9, 14)] |> parts -> reduce(vcat, parts),
    "Surface" => [line((-14, -3), (-3, -9), (14, -3), (3, 7), (-14, -3)); line((-9, -6), (9, 2)); line((6, -6), (-6, 2))],
    "Image" => [line((-13, -9), (13, -9), (13, 9), (-13, 9), (-13, -9)); Drawing([[(-11, -7), (-4, 3), (1, -3), (5, 1), (11, -7)]]); circle(6, 5, 1.8)],
    "Mesh" => [line((-13, -8), (0, 8), (13, -8), (-13, -8)); line((-6.5, 0), (6.5, 0), (0, -8), (-6.5, 0))],
    "MeshScatter" => [circle(-9, -3, 3.5); circle(1, 4, 3.5); circle(10, -4, 3.5)],
    ## `Text` alone means Base's `Text` wherever Makie is loaded, so the code needs the module.
    "Makie.Text" => [strokes((-6, 7), (6, 7); width = 2); strokes((0, 7), (0, -8); width = 2)],
]
