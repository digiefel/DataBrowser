# # Clifford Attractor (2M Points)
#
# Renders two million points from the Clifford map using `Makie.DataShader`, which bins points into
# pixels and shades by density directly inside the plot layer.
#
#-
using Grafico, CairoMakie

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

function clifford(n; a = -1.3, b = -1.3, c = -1.8, d = -1.9)
    x, y = 0.1, 0.1
    points = Vector{Point2f}(undef, n)
    for i = 1:n
        x, y = sin(a * y) + c * cos(a * x), sin(b * x) + d * cos(b * y)
        points[i] = Point2f(x, y)
    end
    return points
end

data((; point = clifford(2_000_000))) *
mapping(:point) *
visual(Makie.DataShader; colormap = :inferno) *
Theme(size = (600, 600), Axis = blank)
#-
