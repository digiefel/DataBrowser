"""
    save("figure.svg", :name => plot, :other => other_plot, ...; size = (600, 400))

Save multiple Grafico plots as named states inside a single SVG file. Requires `CairoMakie` to be
loaded. Opening the file in a browser displays the first state.

Each state is wrapped in an SVG group with `data-state="<name>"`, and each plot or axis component
inside it carries `data-name="<component>"`. Component names match across states so external tools
can animate or transition between them: plotted layers use their variable name (e.g. `m` for
`m = apply(...)`) or positional name (`line 1`, `line 2`, ...), while axis elements use Makie's
element names (e.g. `x axis/ticklabels`).
"""
function Makie.save(path::AbstractString, first::Pair{Symbol,<:Graphic}, rest::Pair{Symbol,<:Graphic}...;
                    size = (600, 400))
    lowercase(splitext(path)[2]) == ".svg" || throw(ArgumentError(
        "Named states are saved as SVG: give a path that ends in .svg."))
    Base.get_extension(@__MODULE__, :GraficoCairoMakieExt) === nothing && throw(ArgumentError(
        "Load CairoMakie: it draws the states of a figure saved as SVG."))
    _write_states(path, [first; rest...]; size)
end

# The states of a figure as one SVG file, drawn by CairoMakie: `_write_states(path, states; size)`.
function _write_states end

# A function that gives the name of each Makie plot that `fig` draws, as a file of states names its
# parts. A plot drawn by a line of a Grafico plot takes the line's name, such as `f`, or its place,
# such as `line 1`; the parts of an axis take Makie's names, such as `axis/xgridlines` or `x axis/ticklabels`; anything
# else takes the name of its block, such as `legend`.
function _part_names(fig)
    owners = IdDict{Any,String}()
    kinds = Dict{String,Int}()
    for block in fig.content
        kind = lowercase(string(nameof(typeof(block))))
        n = kinds[kind] = get(kinds, kind, 0) + 1
        # TODO: with several blocks of a kind, the second is `axis 2`, by the order the figure keeps.
        name = n == 1 ? kind : "$kind $n"
        hasproperty(block, :blockscene) && (owners[block.blockscene] = name)
        block isa Makie.Axis || continue
        for (key, element) in block.elements
            owners[element] = "$name/$key"
        end
        for (axis, letter) in ((block.xaxis, "x"), (block.yaxis, "y")), (key, element) in axis.elements
            owners[element] = "$letter $name/$key"
        end
        for p in block.scene.plots
            line = get(DRAWN_LINES, p, nothing)
            line === nothing || (owners[p] = string(line))
        end
    end
    # A plot takes the name of the nearest of its parents, or of its scene's parents, that has one.
    return function (p)
        x = p
        while x !== nothing && !haskey(owners, x)
            x = x isa Union{Makie.AbstractPlot,Makie.Scene} ? x.parent : nothing
        end
        x === nothing ? "part" : owners[x]
    end
end
