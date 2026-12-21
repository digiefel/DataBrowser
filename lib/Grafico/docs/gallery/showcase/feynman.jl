# # Feynman Diagram
#
# Draws an electron–positron annihilation diagram (e⁻ e⁺ → γ → q q̄ g) with a coordinate-free custom
# coordinate-free custom mark (`Propagator`). Because `Propagator` has no `x` or `y` fields, each
# edge places itself directly from its complex endpoint coordinates while pixel-sized arrowheads
# keep their proportions across figure sizes.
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

vertices = (
    e1 = 0 + 1im,
    e2 = 0 - 1im,
    a = 1 + 0im,
    b = 2.2 + 0im,
    q = 3.5 + 1.1im,
    g = 2.85 + 0.55im,
    gluon = 3.6 + 0.05im,
    qbar = 3.5 - 1.1im,
)

propagators = [
    (from = :e1, to = :a, particle = :fermion, label = "e⁻"),
    (from = :a, to = :e2, particle = :fermion, label = "e⁺"),
    (from = :a, to = :b, particle = :photon, label = "γ"),
    (from = :b, to = :g, particle = :fermion, label = ""),
    (from = :g, to = :q, particle = :fermion, label = "q"),
    (from = :qbar, to = :b, particle = :fermion, label = "q̄"),
    (from = :g, to = :gluon, particle = :gluon, label = "g"),
]

path(::Val{:fermion}, from, to) = [from, to]

function path(::Val{:photon}, from, to)
    along = to - from
    return [
        from + s * along + 0.06sin(2π * 6s) * im * along / abs(along) for
        s in range(0, 1; length = 300)
    ]
end

function path(::Val{:gluon}, from, to)
    along = (to - from) / abs(to - from)
    θ = 2π * 6 .* range(0, 1; length = 400)
    return @. from + (abs(to - from) * θ / 12π - 0.05sin(θ)) * along -
              0.07(1 - cos(θ)) * im * along
end

struct Propagator
    from::ComplexF64
    to::ComplexF64
    particle::Symbol
    label::String
end

function Grafico.visual(p::Propagator)
    middle = (p.from + p.to) / 2
    side = im * (p.to - p.from) / abs(p.to - p.from)
    line = visual(
        Lines,
        reim.(path(Val(p.particle), p.from, p.to));
        color = :black,
        linewidth = 1.6,
    )
    at = middle + 0.2side
    label = visual(
        Makie.Text,
        real(at),
        imag(at);
        text = p.label,
        align = (:center, :center),
        fontsize = 20,
    )
    p.particle === :fermion || return line + label
    along = (p.to - p.from) / abs(p.to - p.from)
    head = [7along, -5along + 4im * along, -5along - 4im * along]
    corners = [
        (real(middle) + pixels(real(c)), imag(middle) + pixels(imag(c)))
        for c in head
    ]
    return line + visual(Poly, corners; color = :black) + label
end

@plot data(propagators) begin
    mapping(
        from = :from => (v -> vertices[v]),
        to = :to => (v -> vertices[v]),
        particle = :particle,
        label = :label,
    ) * visual(Propagator)
    Theme(size = (640, 420), Axis = (; aspect = DataAspect(), blank...))
end
#-
