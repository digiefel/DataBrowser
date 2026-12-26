# The cross-section of a device and the electric potential in it.
# The view `CrossSection` holds the drawing; `mods/crosssection.js` draws it and edits it with the mouse.
using DataBrowser: DataBrowserAPI
using .DataBrowserAPI: AbstractView
using LinearAlgebra, SparseArrays

const DEVICE_WIDTH = 400.0   # nm
const DEVICE_HEIGHT = 300.0  # nm

"""
    rectangle(name, type, value, x, y, w, h)

One shape of a cross-section. `type` is `"metal"`, with `value` in volts, or `"insulator"`, with
`value` the relative permittivity. `x`, `y` is the lower left corner, in nm, with y upward.
"""
rectangle(name, type, value, x, y, w, h) =
    Dict{String,Any}("name" => name, "type" => type, "value" => Float64(value),
                     "x" => Float64(x), "y" => Float64(y), "w" => Float64(w), "h" => Float64(h))

default_device() = [
    rectangle("substrate", "insulator", 3.9, 0, 0, 400, 100),
    rectangle("oxide", "insulator", 22, 150, 100, 100, 60),
    rectangle("wire", "metal", 0, 170, 100, 60, 40),
    rectangle("gate", "metal", 1, 150, 160, 100, 40),
]

"""
The cross-section of a device, $(Int(DEVICE_WIDTH)) nm wide and $(Int(DEVICE_HEIGHT)) nm high. `shapes` are made with
[`rectangle`](@ref); where shapes overlap, the later one in the list counts. Elsewhere is vacuum.
"""
struct CrossSection <: AbstractView
    shapes::Vector{Dict{String,Any}}
end
CrossSection(; shapes=default_device()) = CrossSection(shapes)
DataBrowserAPI.kind(::Type{CrossSection}) = :crosssection
DataBrowserAPI.label(::CrossSection) = "Cross-section"

# The mesh lines along one axis: every edge of a shape, and lines between them at most `step` apart.
function mesh_lines(edges, length, step)
    marks = sort!(unique!(round.(clamp.([0.0; length; edges], 0, length); digits=3)))
    lines = [0.0]
    for (a, b) in zip(marks, marks[2:end])
        n = ceil(Int, (b - a) / step)
        append!(lines, range(a, b; length=n + 1)[2:end])
    end
    return lines
end

"""
    solve_potential(shapes; step=3.0) -> (; x, y, V)

Solve `∇⋅(ε∇V) = 0` in the drawing, with each metal at its voltage and no free charge. No field
crosses the outer edge of the drawing. `x` and `y` are the lines of the mesh in nm, and `V[i, j]` is
the potential in volts in the cell between `x[i:i+1]` and `y[j:j+1]`. Without a metal, `V` is all
`NaN`, since nothing fixes the potential. `step` is the largest width of a cell in nm.
"""
function solve_potential(shapes; step=3.0)
    x = mesh_lines(Float64[e for s in shapes for e in (s["x"], s["x"] + s["w"])], DEVICE_WIDTH, step)
    y = mesh_lines(Float64[e for s in shapes for e in (s["y"], s["y"] + s["h"])], DEVICE_HEIGHT, step)
    nx, ny = length(x) - 1, length(y) - 1
    dx, dy = diff(x), diff(y)
    cx, cy = x[1:nx] .+ dx ./ 2, y[1:ny] .+ dy ./ 2
    ε = ones(nx, ny)              # vacuum
    fixed = fill(NaN, nx, ny)     # the voltage of a metal cell
    # The cells whose centers lie between `low` and `low + size`.
    covered(centers, low::Float64, size::Float64) = searchsortedfirst(centers, low):searchsortedlast(centers, low + size)
    for s in shapes
        cells = CartesianIndices((covered(cx, Float64(s["x"]), Float64(s["w"])), covered(cy, Float64(s["y"]), Float64(s["h"]))))
        value = Float64(s["value"])
        if s["type"] == "metal"
            fixed[cells] .= value
        else
            value > 0 || error("The permittivity of $(s["name"]) has to be positive")
            fixed[cells] .= NaN
            ε[cells] .= value
        end
    end
    all(isnan, fixed) && return (; x, y, V=fill(NaN, nx, ny))

    index = zeros(Int, nx, ny)
    free = findall(isnan, fixed)
    index[free] = eachindex(free)
    I, J, A, b = Int[], Int[], Float64[], zeros(length(free))
    # Couple the neighboring cells `p` and `q` across a face of length `face`; `dp` and `dq` are the
    # widths of the cells across that face. A metal starts at the face.
    function couple(p, q, face, dp, dq)
        m, n = index[p], index[q]
        m == 0 && n == 0 && return
        if m != 0 && n != 0
            g = face / (dp / 2ε[p] + dq / 2ε[q])
            append!(I, (m, n, m, n)); append!(J, (m, n, n, m)); append!(A, (g, g, -g, -g))
        else
            m, p, dp, q = m != 0 ? (m, p, dp, q) : (n, q, dq, p)
            g = face / (dp / 2ε[p])
            push!(I, m); push!(J, m); push!(A, g)
            b[m] += g * fixed[q]
        end
    end
    for j in 1:ny, i in 1:nx
        i < nx && couple(CartesianIndex(i, j), CartesianIndex(i + 1, j), dy[j], dx[i], dx[i+1])
        j < ny && couple(CartesianIndex(i, j), CartesianIndex(i, j + 1), dx[i], dy[j], dy[j+1])
    end
    V = copy(fixed)
    isempty(free) || (V[free] = cholesky(Symmetric(sparse(I, J, A, length(free), length(free)))) \ b)
    return (; x, y, V)
end

# What the window draws: the shapes, and the potential at the centers of squares of 3.2 to 3.3 nm,
# row by row from the bottom, as the bytes of `Float32` numbers, which reach the window faster than a
# list of numbers. From Julia, `solve_potential` gives the potential as numbers.
function DataBrowserAPI.output(workspace, view::CrossSection)
    (; x, y, V) = solve_potential(view.shapes)
    nx, ny = 125, 90
    at(lines, p) = clamp(searchsortedlast(lines, p), 1, length(lines) - 1)
    potential = Float32[V[at(x, (i - 0.5) * DEVICE_WIDTH / nx), at(y, (j - 0.5) * DEVICE_HEIGHT / ny)]
                        for j in 1:ny for i in 1:nx]
    solved = !any(isnan, potential)
    return (; view.shapes, nx, ny, solved, potential=solved ? Vector(reinterpret(UInt8, potential)) : UInt8[],
            width=DEVICE_WIDTH, height=DEVICE_HEIGHT)
end
