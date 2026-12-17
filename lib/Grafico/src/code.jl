# The code of the values of a plot: `repr(value)` is code that makes the value again, as the lines
# of `@plot` write it, such as `mapping(:x, :y) * visual(Lines; color = :red)`. A table of data or an
# anonymous function prints as the code that gave it in the `@plot` block, such as `data(rows)` or
# `:y => (v -> v + 1)`. One made outside a `@plot` block has no code, and prints as a comment that
# says what it is, such as `data(#= table with columns x, y =#)`.
_unnamed(io::IO, what) = print(io, "#= ", what, " =#")

# The code that a `@plot` block gave for a value: an expression prints as written, such as
# `chip $(:chip)` in quotes, and a literal, such as a string, prints as its value.
_kept(io::IO, code) = code isa Union{Expr,Symbol} ? print(io, code) : show(io, code)

# The code of a value inside the code of a plot. A named function prints as its name, and a value
# that holds others prints each of them as code.
code(io::IO, x) = show(io, x)
code(io::IO, f::Function) = startswith(String(nameof(f)), '#') ? _unnamed(io, "function") : print(io, nameof(f))
# An anonymous function prints in parentheses, so that `:y => (v -> v + 1)` keeps its meaning.
code(io::IO, f::Coded) = f.code isa Symbol ? print(io, f.code) : (print(io, "("); _kept(io, f.code); print(io, ")"))
code(io::IO, p::Pair) = (code(io, first(p)); print(io, " => "); code(io, last(p)))
code(io::IO, v::AbstractVector) = (print(io, "["); _join(io, v); print(io, "]"))
code(io::IO, t::Tuple) = (print(io, "("); _join(io, t); print(io, length(t) == 1 ? ",)" : ")"))
code(io::IO, nt::NamedTuple) = isempty(nt) ? print(io, "(;)") : (print(io, "(; "); _keywords(io, pairs(nt)); print(io, ")"))
code(io::IO, T::Type) = print(io, T)
code(x) = sprint(code, x)
# The size of a column or a row of a layout, as `layout(colsizes = [Auto(1.4), Relative(0.5), 200])`
# takes it, where a number is a size in pixels. A `Float32` size prints as its shortest decimal.
_size(x::Real) = _number(round(Float64(x); sigdigits=6))
code(io::IO, s::Makie.Auto) = s.trydetermine ? _call(io, "Auto", (_size(s.ratio),)) : show(io, s)
code(io::IO, s::Makie.Relative) = _call(io, "Relative", (_size(s.x),))
code(io::IO, s::Makie.Fixed) = code(io, _size(s.x))

_join(io::IO, values) = for (i, v) in enumerate(values); i > 1 && print(io, ", "); code(io, v); end
_keywords(io::IO, kwargs) = for (i, (k, v)) in enumerate(kwargs); i > 1 && print(io, ", "); print(io, k, " = "); code(io, v); end

# A call such as `name(a, b; k = v)` or `name(k = v)`.
function _call(io::IO, name, args, kwargs=())
    print(io, name, "(")
    _join(io, args)
    isempty(kwargs) || (print(io, isempty(args) ? "" : "; "); _keywords(io, kwargs))
    print(io, ")")
end

# The keywords of `value` whose fields differ from those of `default`, as the function that makes it
# takes them, such as `linear(; interval = :prediction)`.
_changed(value, default) = [name => getfield(value, name) for name in fieldnames(typeof(value))
    if !isequal(getfield(value, name), getfield(default, name))]

Base.show(io::IO, d::DirectData) = _call(io, "direct", (d.data,))
Base.show(io::IO, v::Verbatim) = _call(io, "verbatim", (v.x,))

function Base.show(io::IO, v::Visual)
    name = v.target === nothing ? "visual" : "subvisual"
    args = v.plottype === Plot{plot} ? Any[] : Any[v.plottype]
    v.target === nothing || pushfirst!(args, v.target)
    _call(io, name, args, pairs(v.attributes))
end

Base.show(io::IO, a::LinearAnalysis) = _call(io, "linear", (), _changed(a, LinearAnalysis()))
Base.show(io::IO, a::SmoothAnalysis) = _call(io, "smooth", (), _changed(a, SmoothAnalysis()))
Base.show(io::IO, a::DensityAnalysis) = _call(io, "density", (), _changed(a, DensityAnalysis()))
Base.show(io::IO, ::ExpectationAnalysis) = print(io, "expectation()")
Base.show(io::IO, ::FrequencyAnalysis) = print(io, "frequency()")
Base.show(io::IO, a::HistogramAnalysis{P}) where {P} =
    _call(io, "histogram", P === Plot{plot} ? () : (P,), _changed(a, HistogramAnalysis{P}()))
Base.show(io::IO, a::ContoursAnalysis) = _call(io, "contours", (), [:levels => a.levels; collect(pairs(a.kwargs))])
Base.show(io::IO, a::FilledContoursAnalysis) = _call(io, "filled_contours", (),
    [[k => getfield(a, k) for k in (:bands, :levels) if getfield(a, k) !== nothing]; collect(pairs(a.kwargs))])
Base.show(io::IO, m::MarkTransformation) = _call(io, "visual", (m.f,))

# The data of a layer: a table prints as the code that gave it in a `@plot` block, such as `rows`,
# or else as a comment with the names of its columns.
function _data_code(io::IO, data)
    print(io, "data(")
    if data isa Columns
        data.code === nothing ? _unnamed(io, "table with columns " * join(Tables.columnnames(data.columns), ", ")) : _kept(io, data.code)
    else
        is_item_source(data) ? _unnamed(io, "items") : code(io, data)
    end
    print(io, ")")
end

# A layer as the product of its data, its mapping and the steps of its transformation, such as
# `data(df) * mapping(:x, :y) * linear() * visual(Lines)`.
function Base.show(io::IO, layer::Layer)
    factors = String[]
    layer.data === nothing || push!(factors, sprint(_data_code, layer.data; context=io))
    isempty(layer.positional) && isempty(layer.named) ||
        push!(factors, sprint(_call, "mapping", layer.positional, pairs(layer.named); context=io))
    append!(factors, [sprint(code, step; context=io) for step in steps(layer.transformation)])
    print(io, isempty(factors) ? "mapping()" : join(factors, " * "))
end

Base.show(io::IO, layers::Layers) = join(io, (sprint(show, l; context=io) for l in layers.layers), " + ")

# The layers as the REPL shows them: the code of each layer, one per line.
function Base.show(io::IO, ::MIME"text/plain", layers::Layers)
    println(io, "Layers with $(length(layers.layers)) elements:")
    join(io, ("  " * sprint(show, l; context=io) for l in layers.layers), "\n")
end

# A line that reads a named result prints the paths it reads as fields of that result, such as
# `mapping(f.a)`.
function Base.show(io::IO, line::InputLine)
    line.result === nothing && return code(io, line.layer)
    line.layer === nothing && return print(io, line.result)
    reads = line.layer isa Union{Layer,Layers} && reads_input(line.layer)
    reads ? code(IOContext(io, :grafico_result => line.result), line.layer) :
        (print(io, line.result, " * "); code(io, line.layer))
end

# The code of each line of `plot`, without the header, as in a `@plot` block.
function _line_code(io::IO, line::PlotLine)
    line.layers isa InputLine && line.layers.layer === nothing && line.layers.result === nothing && return print(io, "nothing")
    line.drawn || print(io, "@invisible ")
    code(io, line.layers)
end

# Each setting of `plot` as a line of a `@plot` block, such as `scales(x = (; label = "gap"))`.
function _setting_lines(io::IO, plot::Graphic)::Vector{String}
    lines = String[]
    add(f) = push!(lines, sprint(f; context=io))
    roles = first.(plot.scales)
    if !isempty(plot.scales)
        allunique(roles) ? add(io -> _call(io, "scales", (), plot.scales)) :
            foreach(pair -> add(io -> _call(io, "scales", (), [pair])), plot.scales)
    end
    texts = [role => (text isa AbstractString ? text : text isa LegendText ? text : _Unnamed("legend text")) for (role, text) in plot.texts]
    isempty(plot.legend) && isempty(texts) || add(io -> _call(io, "legend", (), [collect(pairs(plot.legend)); texts]))
    for step in plot.coords
        points = haskey(step, :points) ? (step.points,) : ()
        add(io -> _call(io, "coord", points, pairs(Base.structdiff(step, NamedTuple{(:points,)}))))
    end
    plot.theme === nothing || add(io -> show(io, plot.theme))
    plot.inspector === nothing || add(io -> show(io, plot.inspector))
    foreach(a -> add(io -> code(io, a)), plot.annotations)
    foreach(inset -> add(io -> show(io, inset)), plot.insets)
    plot.layout === nothing || add(io -> show(io, plot.layout))
    isempty(plot.colorbar) || add(io -> _call(io, "colorbar", (), pairs(plot.colorbar)))
    return lines
end

# A value without code of its own, such as a legend text made by an anonymous function.
struct _Unnamed
    what::String
end
Base.show(io::IO, u::_Unnamed) = _unnamed(io, u.what)

Base.show(io::IO, text::LegendText) = _kept(io, text.code)
Base.show(io::IO, formula::Formula) = _kept(io, formula.code)
Base.show(io::IO, theme::PlotTheme) =
    _call(io, "theme", theme.base === nothing ? () : (theme.base,), pairs(theme.settings))
Base.show(io::IO, layout::LayoutSpec) = _call(io, "layout", (), pairs(layout.settings))

function Base.show(io::IO, ins::InspectorSpec)
    ins.callback === nothing || return _call(io, "inspector", (ins.callback,))
    !ins.show && isempty(ins.fields) && return print(io, "inspector(false)")
    default = inspector()
    kwargs = [k => getfield(ins, k) for k in (:show, :title, :show_coords, :digits) if getfield(ins, k) != getfield(default, k)]
    _call(io, "inspector", ins.fields, kwargs)
end

function Base.show(io::IO, ins::InsetSpec)
    default = inset()
    kwargs = [k => getfield(ins, k) for k in (:visible, :bbox, :xlimits, :ylimits, :show_box) if getfield(ins, k) != getfield(default, k)]
    _call(io, "inset", (), [kwargs; collect(pairs(ins.kwargs))])
end

function Base.show(io::IO, a::AnnotationSpec)
    content = a.fit_result isa Named ? (a.fit_result,) : a.fit_result isa Result ? (_Unnamed("fit result"),) :
        isempty(a.text) ? () : (a.text,)
    kwargs = [collect(pairs(a.kwargs)); a.visible ? Pair{Symbol,Any}[] : [:visible => false]]
    _call(io, "annotate", (QuoteNode(a.kind), content...), kwargs)
end
code(io::IO, s::Symbol) = show(io, s)
# A named line of the block, such as the fit `f` in `annotate(:fit_label, f)`.
Base.show(io::IO, n::Named) = print(io, n.name)
code(io::IO, q::QuoteNode) = show(io, q.value)

# A plot as a `@plot` block: its header, its named lines, its lines and its settings. A plot without
# a header prints its only line as the header, or else `mapping()`, which adds nothing to the lines.
function Base.show(io::IO, plot::Graphic)
    settings = _setting_lines(io, plot)
    steps = [string(name, " = ", sprint(show, line; context=io)) for (name, line) in plot.steps]
    lines = [sprint(_line_code, line; context=io) for line in plot.lines]
    ## A line that adds nothing to the header, as a block of settings alone has.
    alone(line) = line.drawn && line.layers isa InputLine && line.layers.result === nothing && (layer = line.layers.layer;
        layer isa Layer && layer.transformation === identity && layer.data === nothing && isempty(layer.positional) && isempty(layer.named))
    header = if plot.header !== nothing
        length(plot.lines) == 1 && alone(only(plot.lines)) && (lines = String[])
        sprint(code, plot.header; context=io)
    elseif length(plot.lines) == 1 && only(plot.lines).drawn && isempty(steps)
        popfirst!(lines)
    else
        "mapping()"
    end
    ## `@plot` draws the header for a block of settings alone, so a plot without lines but with
    ## settings starts its block with `nothing`, a line that draws nothing.
    isempty(plot.lines) && !isempty([steps; settings]) && pushfirst!(lines, "nothing")
    block = [steps; lines; settings]
    print(io, "@plot ", header)
    ## A plot without lines keeps its empty block, which `@plot` reads back as no lines.
    isempty(block) && !isempty(plot.lines) && return
    print(io, " begin\n")
    foreach(line -> println(io, "    ", line), block)
    print(io, "end")
end

# A number of a mark, such as `5` or `0.85rel`.
_rel(v) = Measure(0.0, 0.0, Float64(v), :edge)
_is(m::Measure, v::Measure) = m == v

# The keywords of the style of a mark, without those equal to `defaults`.
_style(t::MarkTransform, defaults=(;)) = [k => v for (k, v) in pairs(t.style) if !(haskey(defaults, k) && isequal(defaults[k], v))]

# The mark `m` in its own coordinates, as the function that makes it writes it: `TextMark("peak")`,
# `VSpanMark(3, 5)` or `PolygonMark([(0, 0), (1, 0), (0, 1)])`. A circle prints as the polygon of
# its points.
# TODO: keep which function made a mark, so that a circle prints as `CircleMark(...)`.
function _body(io::IO, m::PrimitiveMark)
    p = m.points
    style = _style(m.transform)
    if m.kind === :text
        x, y = only(p)
        at = [k => v for (k, v) in ((:x, x), (:y, y)) if !iszero(v) || v.origin === :edge]
        _call(io, "TextMark", (m.text,), [at; style])
    elseif m.kind === :arrow
        _call(io, "ArrowMark", (p[1], p[2]), style)
    elseif m.kind === :lines && length(p) == 2 && _is(p[1][2], _rel(0)) && _is(p[2][2], _rel(1)) && p[1][1] == p[2][1]
        _call(io, "VLineMark", (p[1][1],), style)
    elseif m.kind === :lines && length(p) == 2 && _is(p[1][1], _rel(0)) && _is(p[2][1], _rel(1)) && p[1][2] == p[2][2]
        _call(io, "HLineMark", (p[1][2],), style)
    elseif m.kind === :lines
        length(p) == 2 ? _call(io, "Segment", (p[1], p[2]), style) : _call(io, "LineMark", (p,), style)
    elseif m.kind === :poly && length(p) == 4 && all(i -> _is(p[i][2], _rel(i <= 2 ? 0 : 1)), 1:4) &&
            p[1][1] == p[4][1] && p[2][1] == p[3][1]
        _call(io, "VSpanMark", (p[1][1], p[2][1]), _style(m.transform, (; color=(:gray50, 0.2))))
    elseif m.kind === :poly && length(p) == 4 && all(i -> _is(p[i][1], _rel(i in (1, 4) ? 0 : 1)), 1:4) &&
            p[1][2] == p[2][2] && p[3][2] == p[4][2]
        _call(io, "HSpanMark", (p[1][2], p[3][2]), _style(m.transform, (; color=(:gray50, 0.2))))
    elseif m.kind === :poly && length(p) == 4 && all(c -> iszero(c.pixel) && iszero(c.relative) && c.origin !== :edge, Iterators.flatten(p)) &&
            p[1][2] == p[2][2] && p[3][2] == p[4][2] && p[1][1] == p[4][1] && p[2][1] == p[3][1] &&
            p[1][1].data < p[2][1].data && p[1][2].data < p[3][2].data
        (x1, y1), (x2, y2) = (p[1][1].data, p[1][2].data), (p[3][1].data, p[3][2].data)
        at = [k => _number(v) for (k, v) in ((:x, (x1 + x2) / 2), (:y, (y1 + y2) / 2)) if !iszero(v)]
        _call(io, "RectMark", (), [:w => _number(x2 - x1); :h => _number(y2 - y1); at; style])
    else
        _call(io, "PolygonMark", (p,), style)
    end
end

# The translation of a mark, `T(x, y)`, or `nothing` when it has none.
_translation(t::MarkTransform) = t.tx == _NONE && t.ty == _NONE ? nothing : (t.tx, t.ty)

# The rotation and scaling of a mark, such as `R(0.5) * U(2)`, before its body.
function _matrix_code(io::IO, t::MarkTransform)
    (t.a, t.b, t.c, t.d) == (1, 0, 0, 1) && return
    θ, sx, sy = atan(t.c, t.a), hypot(t.a, t.c), hypot(t.b, t.d)
    if !(t.b ≈ -sin(θ) * sy && t.d ≈ cos(θ) * sy)
        _unnamed(io, "transform"); print(io, " * ")
        return
    end
    iszero(θ) || (_call(io, "R", (θ,)); print(io, " * "))
    sx ≈ 1 && sy ≈ 1 || (_call(io, "U", sx ≈ sy ? (sx,) : (sx, sy)); print(io, " * "))
end

function Base.show(io::IO, m::PrimitiveMark)
    place = _translation(m.transform)
    place === nothing || (_call(io, "T", place); print(io, " * "))
    _matrix_code(io, m.transform)
    _body(io, m)
end

# Marks placed together, as `T(x, y) * (TextMark("peak") + ArrowMark((0, 0), (1, 1)))` places them,
# print with their common place once.
function Base.show(io::IO, m::CompositeMark)
    places = [child isa PrimitiveMark ? _translation(child.transform) : nothing for child in m.marks]
    common = !isempty(places) && first(places) !== nothing && allequal(places) &&
        all(child -> (child.transform.a, child.transform.b, child.transform.c, child.transform.d) == (1, 0, 0, 1), m.marks)
    if common
        _call(io, "T", first(places))
        print(io, " * (")
        join(io, (sprint(_body, child; context=io) for child in m.marks), " + ")
        print(io, ")")
    else
        join(io, (sprint(show, child; context=io) for child in m.marks), " + ")
    end
end
