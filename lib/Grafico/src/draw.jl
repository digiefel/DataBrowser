using GridLayoutBase: Protrusion, protrusionsobservable
using Makie: Makie, Block, Bottom, Figure, Fixed, GridLayout, GridPosition, GridSubposition, Label, Left, Mixed, Right, Top

get_layout(gl::GridLayout) = gl
get_layout(f::Union{Figure, GridPosition}) = f.layout
get_layout(l::Union{Block, GridSubposition}) = get_layout(l.parent)

_kwdict(d::OrderedDict{Symbol, Any}, ::Symbol)::OrderedDict{Symbol, Any} = copy(d)

function _kwdict(prs, keyword::Symbol)::OrderedDict{Symbol, Any}
    try
        return OrderedDict{Symbol, Any}(pairs(prs))
    catch
        throw(ArgumentError("`$keyword` is not a named tuple: $(repr(prs))"))
    end
end
