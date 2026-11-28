# Mark lines of a plot document: a line of `@plot` such as `T(4.2, 1.6) * TextMark("peak")`. The
# document keeps the whole code of the line, and the editor drags a mark by rewriting the numbers
# of its code.

const _MARK_FUNCTIONS = (:T, :U, :R, :Style, :CircleMark, :Circle, :RectMark, :Rect, :PolygonMark,
    :LineMark, :Segment, :TextMark, :SectorMark, :Wedge, :RibbonMark, :ArrowMark, :VSpanMark,
    :HSpanMark, :VLineMark, :HLineMark, :anchor, :beside, :above, :atop)

# The code of a mark as the user writes it, such as `T(4.2, 1.6) * TextMark("peak")` and `0.5rel`.
_mark_code(e) = string(_strip_lines(e))

_is_call(e, names...) = Meta.isexpr(e, :call) && e.args[1] in names

# Whether `e` is the code of a mark: a mark function, a product that starts with one, or a sum of
# marks. A line such as `mapping(...) * mark(f)` is a layer of the data.
function _is_mark_expr(@nospecialize(e))
    _is_call(e, _MARK_FUNCTIONS...) && return true
    _is_call(e, :*) && return _is_mark_expr(e.args[2])
    _is_call(e, :+) && return all(_is_mark_expr, e.args[2:end])
    return false
end

"""
    is_mark(layer::LayerSpec) -> Bool

Whether the line `layer` of a [`PlotDocument`](@ref) is a mark, such as
`T(4.2, 1.6) * TextMark("peak")`, rather than a layer of the data.
"""
is_mark(layer::LayerSpec) =
    isempty(layer.plottype_expr) && isempty(layer.mapping) && layer.analysis_expr !== nothing &&
    _is_mark_expr(Meta.parse(layer.analysis_expr))

# A number of mark code as `(value, unit)`: `4.2` is `(4.2, :data)` and `0.85rel` is
# `(0.85, :relative)`. Any other code, such as `x` or `14px`, is `nothing`: the editor cannot drag it.
_coordinate(e::Real) = (Float64(e), :data)
_coordinate(e) = _is_call(e, :*) && length(e.args) == 3 && e.args[2] isa Real && e.args[3] === :rel ?
    (Float64(e.args[2]), :relative) : nothing

function _coordinate_code(value::Real, unit::Symbol)
    v = round(Float64(value); sigdigits=6)
    v = isinteger(v) && abs(v) < 1e6 ? Int(v) : v
    return unit === :relative ? Expr(:call, :*, v, :rel) : v
end

_pair(e) = Meta.isexpr(e, :tuple, 2) ? (_coordinate(e.args[1]), _coordinate(e.args[2])) : (nothing, nothing)

# The handles of a mark: points that the editor shows and drags. Each is `(name, x, y)`, where `x`
# and `y` are `(value, unit)`, or `nothing` on an axis that the handle does not move.
function _mark_handles(e)
    handles = NamedTuple[]
    add!(name, x, y) = (x === nothing && y === nothing) || push!(handles, (; name, x, y))
    if _is_call(e, :*) && length(e.args) >= 3 && _is_call(e.args[2], :T) && length(e.args[2].args) == 3
        place = (_coordinate(e.args[2].args[2]), _coordinate(e.args[2].args[3]))
        add!(:place, place...)
        # A callout: `T(x, y) * (TextMark(...) + ArrowMark((0, 0), (dx, dy)))`.
        rest = length(e.args) == 3 ? e.args[3] : nothing
        terms = _is_call(rest, :+) ? rest.args[2:end] : Any[rest]
        arrow = findfirst(t -> _is_call(t, :ArrowMark) && length(t.args) >= 3, terms)
        if arrow !== nothing
            tip = _pair(terms[arrow].args[3])
            same(a, b) = a !== nothing && b !== nothing && a[2] === b[2]
            all(i -> same(place[i], tip[i]), 1:2) &&
                add!(:tip, (place[1][1] + tip[1][1], place[1][2]), (place[2][1] + tip[2][1], place[2][2]))
        end
    elseif _is_call(e, :ArrowMark, :Segment) && length(e.args) >= 3
        add!(:start, _pair(e.args[2])...)
        add!(:stop, _pair(e.args[3])...)
    elseif _is_call(e, :VSpanMark, :HSpanMark) && length(e.args) >= 3
        across = e.args[1] === :VSpanMark ? 1 : 2
        for (name, arg) in ((:min, e.args[2]), (:max, e.args[3]))
            c = _coordinate(arg)
            across == 1 ? add!(name, c, nothing) : add!(name, nothing, c)
        end
    elseif _is_call(e, :VLineMark) && length(e.args) >= 2
        add!(:at, _coordinate(e.args[2]), nothing)
    elseif _is_call(e, :HLineMark) && length(e.args) >= 2
        add!(:at, nothing, _coordinate(e.args[2]))
    end
    return handles
end

"""
    mark_handles(layer::LayerSpec) -> Vector{NamedTuple}

The points of the mark `layer` that an editor can drag, such as the place `T(x, y)` of a label or
the two edges of a `VSpanMark`. Each handle is `(; name, x, y)`, where `x` and `y` are
`(value, unit)` with `unit` either `:data` or `:relative`, or `nothing` on an axis that the handle
does not move. See [`move_mark!`](@ref).
"""
mark_handles(layer::LayerSpec) = is_mark(layer) ? _mark_handles(Meta.parse(layer.analysis_expr)) : NamedTuple[]

# The call `call` with the keyword `key` set to `value`, or removed when `value` is `nothing`.
function _set_keyword(call::Expr, key::Symbol, value)
    call = copy(call)
    is_key(a) = Meta.isexpr(a, :kw) && a.args[1] === key
    filter!(a -> !is_key(a), call.args)
    params = findfirst(a -> Meta.isexpr(a, :parameters), call.args)
    if params !== nothing
        call.args[params] = Expr(:parameters, filter(a -> !is_key(a), call.args[params].args)...)
    end
    if value === nothing
        params === nothing || isempty(call.args[params].args) && deleteat!(call.args, params)
        return call
    end
    params === nothing && (insert!(call.args, 2, Expr(:parameters)); params = 2)
    push!(call.args[params].args, Expr(:kw, key, value))
    return call
end

# The code `e` with the handle `name` moved to `x` and `y`, each in the unit of that handle, or in
# `unit` when given.
function _move_handle(e, name::Symbol, x, y, unit::Union{Nothing,Symbol}=nothing)
    e = copy(e)
    handle = something(findfirst(h -> h.name === name, _mark_handles(e)), 0)
    handle == 0 && throw(ArgumentError("The mark has no handle `$name`."))
    h = _mark_handles(e)[handle]
    write(old, new) = old === nothing || new === nothing ? nothing : _coordinate_code(new, something(unit, old[2]))
    set_pair!(tuple, nx, ny) = (nx === nothing || (tuple.args[1] = nx); ny === nothing || (tuple.args[2] = ny))
    nx, ny = write(h.x, x), write(h.y, y)
    if name === :place
        t = e.args[2] = copy(e.args[2])
        nx === nothing || (t.args[2] = nx)
        ny === nothing || (t.args[3] = ny)
        # A label placed in the panel grows away from its nearest edges, so it stays inside the panel;
        # a label placed on the data takes its default alignment again.
        if unit !== nothing && length(e.args) == 3 && _is_call(e.args[3], :TextMark)
            align = unit === :relative ? Expr(:tuple, QuoteNode(x < 0.5 ? :left : :right), QuoteNode(y > 0.5 ? :top : :bottom)) : nothing
            e.args[3] = _set_keyword(e.args[3], :align, align)
        end
    elseif name === :tip
        place = (_coordinate(e.args[2].args[2]), _coordinate(e.args[2].args[3]))
        rest = e.args[3] = copy(e.args[3])
        terms = _is_call(rest, :+) ? rest.args : Any[nothing, rest]
        i = findfirst(t -> _is_call(t, :ArrowMark), terms)
        arrow = copy(terms[i])
        arrow.args[3] = copy(arrow.args[3])
        set_pair!(arrow.args[3], _coordinate_code(x - place[1][1], place[1][2]), _coordinate_code(y - place[2][1], place[2][2]))
        _is_call(rest, :+) ? (rest.args[i] = arrow) : (e.args[3] = arrow)
    elseif name in (:start, :stop)
        i = name === :start ? 2 : 3
        e.args[i] = copy(e.args[i])
        set_pair!(e.args[i], nx, ny)
    elseif name in (:min, :max)
        e.args[name === :min ? 2 : 3] = something(nx, ny)
    elseif name === :at
        e.args[2] = something(nx, ny)
    end
    return e
end

"""
    add_mark!(ep::EditablePlot, code::AbstractString) -> Int

Add the mark `code`, such as `"T(4.2, 1.6) * TextMark(\\"peak\\")"`, as the last line of the plot
of `ep`, and return the id of its line. Remove it with [`remove_layer!`](@ref) and hide it with
[`set_layer_visible!`](@ref), as any line.
"""
function add_mark!(ep::EditablePlot, code::AbstractString)::Int
    expr = Meta.parse(code)
    _is_mark_expr(expr) || throw(ArgumentError("`$code` is not a mark."))
    return add_layer!(ep; plottype="", analysis=_mark_code(expr))
end

"""
    set_mark!(ep::EditablePlot, id::Int, code::AbstractString) -> EditablePlot

Replace the code of the mark line `id` with `code`.
"""
function set_mark!(ep::EditablePlot, id::Int, code::AbstractString)
    expr = Meta.parse(code)
    _is_mark_expr(expr) || throw(ArgumentError("`$code` is not a mark."))
    return set_analysis!(ep, id, _mark_code(expr))
end

"""
    move_mark!(ep::EditablePlot, id::Int, handle::Symbol, x, y; unit=nothing) -> EditablePlot

Move the handle `handle` of the mark line `id` to `(x, y)` by rewriting the numbers of its code.
The numbers are in the unit of that handle, or in `unit` when given: `:data` for values on the axes
and `:relative` for fractions of the panel. See [`mark_handles`](@ref) for the handles of a mark.

When `unit` is given for the place of a label, `T(x, y) * TextMark(...)`, the label also takes an
alignment: in `:relative` units, it grows away from its nearest edges of the panel, such as
`align = (:left, :top)` near the top-left corner; in `:data` units, it loses its `align`.
"""
function move_mark!(ep::EditablePlot, id::Int, handle::Symbol, x, y; unit::Union{Nothing,Symbol}=nothing)
    _, _, layer = _find_layer_target(ep, id)
    layer === nothing || is_mark(layer) || throw(ArgumentError("Line $id is not a mark."))
    # TODO: move the mark in place, without compiling the plot again, as a drag of a layer's visual does.
    return set_analysis!(ep, id, _mark_code(_move_handle(Meta.parse(layer.analysis_expr), handle, x, y, unit)))
end
