# A view of rectangles that the user draws, and of the electric potential in them.
using DataBrowser, LinearAlgebra, SparseArrays
using DataBrowser: DataBrowserAPI

const WIDTH, HEIGHT = 400, 300    # size of the drawing in nm
const STEP = 2                    # distance between two points of the grid in nm

# Each shape is [x, y, width, height, metal, value]: its lower left corner and its size in nm, 1 for a metal
# or 0 for an insulator, and the voltage of the metal or the relative permittivity of the insulator.
@kwdef struct FieldView <: DataBrowserAPI.AbstractView
    shapes::Vector{Vector{Float64}} = [
        [0, 0, 400, 80, 0, 3.9],       # substrate
        [160, 80, 80, 50, 0, 11.7],    # wire
        [140, 130, 120, 20, 0, 3.9],   # oxide
        [140, 150, 120, 30, 1, 1.0],   # gate
        [0, 0, 400, 10, 1, 0.0],       # back contact
    ]
end
DataBrowserAPI.kind(::Type{FieldView}) = :field
DataBrowserAPI.label(::FieldView) = "Field"
DataBrowserAPI.output(workspace, view::FieldView) = (; potential=solve(view.shapes), step=STEP)

inside((x, y, w, h), px, py) = x <= px <= x + w && y <= py <= y + h

# The potential at each point of the grid, from ∇·(ε∇V) = 0 with the metals at their voltages. A later shape lies on top.
function solve(shapes)
    nx, ny = WIDTH ÷ STEP + 1, HEIGHT ÷ STEP + 1
    ε = [begin
             k = findlast(s -> s[5] == 0 && inside(s, (i - 0.5) * STEP, (j - 0.5) * STEP), shapes)
             k === nothing ? 1.0 : shapes[k][6]
         end for i in 1:nx-1, j in 1:ny-1]
    fixed = [begin
                 k = findlast(s -> s[5] == 1 && inside(s, (i - 1) * STEP, (j - 1) * STEP), shapes)
                 k === nothing ? NaN : shapes[k][6]
             end for i in 1:nx, j in 1:ny]
    all(isnan, fixed) && return zeros(nx, ny)
    at = LinearIndices(fixed)
    I, J, A, b = Int[], Int[], Float64[], zeros(nx * ny)
    add!(p, q, weight) = weight == 0 || (append!(I, (p, p, q, q)); append!(J, (p, q, q, p)); append!(A, (weight, -weight, weight, -weight)))
    cell(i, j) = checkbounds(Bool, ε, i, j) ? ε[i, j] / 2 : 0.0
    for j in 1:ny, i in 1:nx
        i < nx && add!(at[i, j], at[i+1, j], cell(i, j - 1) + cell(i, j))
        j < ny && add!(at[i, j], at[i, j+1], cell(i - 1, j) + cell(i, j))
    end
    ## A metal holds its points at its voltage by a weight that is large beside the others.
    for p in eachindex(fixed)
        isnan(fixed[p]) && continue
        push!(I, p); push!(J, p); push!(A, 1e8)
        b[p] = 1e8 * fixed[p]
    end
    return reshape(cholesky(Symmetric(sparse(I, J, A, nx * ny, nx * ny))) \ b, nx, ny)
end
