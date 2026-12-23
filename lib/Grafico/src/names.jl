# # Names of the parts of a figure
#
# When a figure turns into another one, the parts with the same name are the same thing. So a name says what a part is in
# the plot, and stays when the plot changes around it:
#
#     axis                  the axis of a plot with one panel
#     axis north            the axis of the panel `north`, when the plot has facets
#     axis north y2         a further axis of this panel
#     plot 1 2/axis         the axis of the plot in row 1 and column 2 of a grid of plots
#     legend, colorbar 2    the legend, and the second colorbar
#     f                     what the line `f = fit(…)` of the plot draws in an axis
#     line 1/odd            what the first line draws for the group `odd`

# The names of the blocks and of the plots that Grafico drew.
const PART_NAMES = WeakKeyDict{Any,String}()

"""
    part_name(part) -> Union{String,Nothing}

The name of `part`, a block or a plot of a Makie figure that Grafico drew, such as `"axis north"` or `"f"`. The name of
a plot says which one of its axis it is. The name is `nothing` if Grafico didn't draw the part.
"""
part_name(part) = get(PART_NAMES, part, nothing)

# The hook that names a block when it is drawn.
struct PartName <: Function
    name::String
end
(hook::PartName)(block) = (PART_NAMES[block] = hook.name; nothing)

function named!(block::Makie.BlockSpec, name::String)::Makie.BlockSpec
    filter!(hook -> !(hook isa PartName), block.then_funcs)
    block.then(PartName(name))
    return block
end

# A copy of `grid`, which is drawn at the place `cell` of a grid of plots, with this place in the names of its blocks. The
# plot of a cell keeps `grid` itself, and gives it again when another cell changes.
named_within(grid, cell::String) = name_within!(_copy_layout(grid, IdDict{Any,Any}()), cell)
function name_within!(block::Makie.BlockSpec, cell::String)
    for hook in block.then_funcs
        hook isa PartName && return named!(block, "$cell/$(hook.name)")
    end
    return block
end
function name_within!(grid::Makie.GridLayoutSpec, cell::String)
    foreach(((_, child),) -> name_within!(child, cell), grid.content)
    return grid
end

# The name of what `layer` draws in an axis: its line, and the group that it is, such as `line 1/odd`. The name of the axis
# has the facets already.
function layer_name(layer::ProcessedLayer)::String
    group = String[string(value) for (key, value) in pairs(layer.primary) if !(key in (:row, :col, :wrap))]
    line = string(something(layer.line, "plot"))
    return isempty(group) ? line : "$line/$(join(group, ", "))"
end

# The names of the facets of `panel`, such as `north, 2024`.
function facet_name(wraps, rows, cols, panel::CartesianIndex{2})::String
    found = String[]
    for (scale, place) in ((wraps, Tuple(panel)), (rows, panel[1]), (cols, panel[2]))
        scale === nothing && continue
        at = findfirst(isequal(place), plotvalues(scale))
        at === nothing || push!(found, string(datavalues(scale)[at]))
    end
    return join(found, ", ")
end

# The name of a part of a panel. `rest` says more, if the panel has several such parts.
panel_part(kind::String, facets::String, rest::String = "")::String = join(filter(!isempty, (kind, facets, rest)), " ")
