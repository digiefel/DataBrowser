# # Generative Mondrian
#
# A port of [plotnine's Mondrian](https://plotnine.org/gallery/mondrian.html). Recursively splits a
# unit square into `Rect2f` rectangles and passes literal colors through `verbatim` so the color
# scale leaves them untouched.
#
#-
using Grafico, CairoMakie

noise(i) = sin(12.9898i) * 43758.5453 % 1
blank = (;
    xgridvisible = false,
    ygridvisible = false,
    xticksvisible = false,
    yticksvisible = false,
    xticklabelsvisible = false,
    yticklabelsvisible = false,
    xlabelvisible = false,
    ylabelvisible = false,
    leftspinevisible = false,
    rightspinevisible = false,
    topspinevisible = false,
    bottomspinevisible = false,
)

function split_canvas(piece, depth, i = 1)
    w, h = piece.widths
    (depth == 0 || max(w, h) < 0.15 || abs(noise(53i)) < 0.1) && return [piece]
    t = 0.3 + 0.4abs(noise(37i))
    a, b =
        w > h ?
        (
            Rect2f(piece.origin, (t * w, h)),
            Rect2f(piece.origin + Vec2f(t * w, 0), ((1 - t) * w, h)),
        ) :
        (
            Rect2f(piece.origin, (w, t * h)),
            Rect2f(piece.origin + Vec2f(0, t * h), (w, (1 - t) * h)),
        )
    return vcat(
        split_canvas(a, depth - 1, 2i),
        split_canvas(b, depth - 1, 2i + 1),
    )
end

paint(i) =
    abs(noise(11i)) < 0.62 ? "white" :
    ("#d40920", "#1356a2", "#f7d842", "#111111")[1+i%4]

canvas = [
    (piece = piece, paint = paint(i)) for
    (i, piece) in enumerate(split_canvas(Rect2f(0, 0, 1, 1), 7))
]

@plot data(canvas) * mapping(:piece; color = :paint => verbatim) begin
    visual(Poly; strokecolor = :black, strokewidth = 12)
    Theme(size = (800, 800), Axis = blank)
end
#-
