using GridLayoutBase: Protrusion, protrusionsobservable
using Makie: Makie, Block, Bottom, Figure, Fixed, GridLayout, GridPosition, GridSubposition, Label, Left, Mixed, Right, Top

get_layout(gl::GridLayout) = gl
get_layout(f::Union{Figure, GridPosition}) = f.layout
get_layout(l::Union{Block, GridSubposition}) = get_layout(l.parent)

_kwdict(d::OrderedDict{Symbol, Any}, ::Symbol)::OrderedDict{Symbol, Any} = copy(d)

function _kwdict(prs, keyword::Symbol)::OrderedDict{Symbol, Any}
    err = nothing
    dict = try
        _dict = OrderedDict{Symbol, Any}(pairs(prs))
    catch _err
        err = _err
    end
    if err !== nothing
        io = IOBuffer()
        Base.showerror(io, err)
        errmsg = String(take!(io))
        throw(ArgumentError("Can't convert value passed via the keyword `$keyword` to an `OrderedDict{Symbol,Any}`. If you intended to pass a single-element `NamedTuple`, check that you didn't write `$keyword = (key = value)` as this expression resolves to just `value`. Use either `$keyword = (; key = value)` or `$keyword = (key = value,)`. The invalid value that was passed was:\n\n$(repr(prs))\n\nThe underlying error message was:\n\n$errmsg"))
    end
    return dict
end
