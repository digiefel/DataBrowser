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
code(io::IO, r::UnitRange) = show(io, r)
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
# takes them, such as `Grafico.histogram(; bins = 10)`.
_changed(value, default) = [name => getfield(value, name) for name in fieldnames(typeof(value))
    if !isequal(getfield(value, name), getfield(default, name))]

Base.show(io::IO, d::DirectData) = _call(io, "direct", (d.data,))
Base.show(io::IO, v::Verbatim) = _call(io, "verbatim", (v.x,))

function Base.show(io::IO, v::Visual)
    name = v.target === nothing ? "visual" : "subvisual"
    args = v.plottype === Plot{plot} ? Any[] : Any[v.plottype; v.arguments]
    v.target === nothing || pushfirst!(args, v.target)
    _call(io, name, args, [collect(pairs(v.fixed)); collect(pairs(v.attributes))])
end

Base.show(io::IO, m::MarkVisual) = _call(io, "visual", (m.mark,), pairs(m.constants))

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
# `data(df) * mapping(:x, :y) * visual(Lines)`.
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
    line.layer isa ResultShape && return _kept(io, line.layer.code)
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

# Each setting of `plot` as a line of a `@plot` block, such as `Scales(color = :batlow)` or
# `Axes(y = (; limits = (-10, 30)))`.
function _scale_code_value(role::Symbol, nt::NamedTuple)
    if length(nt) == 1
        k, v = first(pairs(nt))
        if role in (:size, :markersize, :linewidth) && k === :range && !(v isa NamedTuple)
            return v
        elseif !(role in (:size, :markersize, :linewidth)) && k === :palette && !(v isa NamedTuple)
            return v
        end
    end
    return nt
end

function _setting_lines(io::IO, plot::Graphic)::Vector{String}
    lines = String[]
    add(f) = push!(lines, sprint(f; context=io))
    # Combine scale entries with entry label templates (`labels = ...`) for each role.
    scale_order = Symbol[]
    scale_map = Dict{Symbol, NamedTuple}()
    for (role, val) in plot.scales
        role in scale_order || push!(scale_order, role)
        nt = val isa NamedTuple ? val : NamedTuple(pairs(_normalize_scale_value(role, val)))
        scale_map[role] = haskey(scale_map, role) ? merge(scale_map[role], nt) : nt
    end
    for (role, text) in plot.texts
        role in scale_order || push!(scale_order, role)
        lbl = text isa AbstractString ? text : text isa LegendText ? text : _Unnamed("legend label")
        prev = get(scale_map, role, (;))
        scale_map[role] = merge(prev, (; labels = lbl))
    end
    if !isempty(scale_order)
        scale_pairs = Pair{Symbol,Any}[role => _scale_code_value(role, scale_map[role]) for role in scale_order]
        add(io -> _call(io, "Scales", (), scale_pairs))
    end
    for step in plot.axes
        first_arg = haskey(step, :points) ? (step.points,) : haskey(step, :axis) ? (step.axis,) : ()
        add(io -> _call(io, "Axes", first_arg, pairs(Base.structdiff(step, NamedTuple{(:points, :axis)}))))
    end
    plot.theme === nothing || add(io -> show(io, plot.theme))
    plot.inspector === nothing || add(io -> show(io, plot.inspector))
    foreach(inset -> add(io -> show(io, inset)), plot.insets)
    plot.layout === nothing || add(io -> show(io, plot.layout))
    return lines
end

# A value without code of its own, such as a legend text made by an anonymous function.
struct _Unnamed
    what::String
end
Base.show(io::IO, u::_Unnamed) = _unnamed(io, u.what)

Base.show(io::IO, text::LegendText) = _kept(io, text.code)
Base.show(io::IO, formula::Formula) = _kept(io, formula.code)
# A theme with a base, such as Makie's `theme_dark()`, prints as that base merged with its settings.
# TODO: `theme_blank()` prints as the `Theme(...)` of all its settings; print it by name.
function Base.show(io::IO, theme::PlotTheme)
    theme.base === nothing && return _call(io, "Theme", (), pairs(theme.settings))
    print(io, "merge("); _call(io, "Theme", (), pairs(theme.settings)); print(io, ", theme_", theme.base, "())")
end
Base.show(io::IO, layout::Layout) = _call(io, "Layout", (), pairs(layout.settings))

function Base.show(io::IO, ins::Inspector)
    ins.callback === nothing || return _call(io, "Inspector", (ins.callback,))
    !ins.show && isempty(ins.fields) && return print(io, "Inspector(false)")
    default = Inspector()
    kwargs = [k => getfield(ins, k) for k in (:show, :title, :show_coords, :digits) if getfield(ins, k) != getfield(default, k)]
    _call(io, "Inspector", ins.fields, kwargs)
end

function Base.show(io::IO, ins::InsetSpec)
    default = inset()
    kwargs = [k => getfield(ins, k) for k in (:visible, :bbox, :xlimits, :ylimits, :show_box) if getfield(ins, k) != getfield(default, k)]
    _call(io, "inset", (), [kwargs; collect(pairs(ins.kwargs))])
end

function Base.show(io::IO, a::AnnotationMark)
    if a.code === nothing
        print(io, "annotate(")
        show(io, a.mark)
        kwargs = Pair{Symbol,Any}[]
        a.autolimits && push!(kwargs, :autolimits => true)
        a.inspectable && push!(kwargs, :inspectable => true)
        if !isempty(kwargs)
            print(io, "; ")
            join(io, ("$(k) = $(repr(v))" for (k, v) in kwargs), ", ")
        end
        return print(io, ")")
    end
    target, args, kw = a.code
    extra = Pair{Symbol,Any}[]
    a.autolimits && push!(extra, :autolimits => true)
    a.inspectable && push!(extra, :inspectable => true)
    _call(io, "annotate", (target, args...), [collect(pairs(kw)); extra])
end
code(io::IO, s::Symbol) = show(io, s)
# A named line of the block, such as the fit `f` in `annotate(LabelBox, f)`.
Base.show(io::IO, n::Named) = print(io, n.name)
code(io::IO, q::QuoteNode) = show(io, q.value)

# A plot inside other code, such as a term of a sum: a plot of one line prints as a product, such as
# `data(df) * mapping(:x, :y) * Scales(color = :blues)`, and another as its `@plot` block.
function code(io::IO, plot::Graphic)
    is_grid(plot) && return show(io, plot)
    is_sum(plot) && return (print(io, "("); show(io, plot); print(io, ")"))
    plot.header === nothing && isempty(plot.steps) && length(plot.lines) == 1 && only(plot.lines).drawn ||
        return (print(io, "("); show(io, plot); print(io, ")"))
    line = sprint(_line_code, only(plot.lines); context=io)
    several = only(plot.lines).layers.layer isa Layers && length(only(plot.lines).layers.layer.layers) > 1
    join(io, [several ? "($line)" : line; _setting_lines(io, plot)], " * ")
end

# A sum prints as its terms and the settings of its panel, such as `(a + b * Axes(...)) * Theme(...)`.
function _show_sum(io::IO, plot::Graphic)
    settings = _setting_lines(io, plot)
    added = join([sprint(_line_code, line; context=io) for line in plot.lines], " + ")
    join(io, [isempty(settings) ? added : "($added)"; settings], " * ")
end

# A grid prints the position and code of each plot, such as `Graphic([(1, 1) => a, (1, 2) => b]) * Layout(...)`.
function _show_grid(io::IO, plot::Graphic)
    cells = join(["    $(sprint(code, cell; context=io)),\n" for cell in plot.cells])
    join(io, ["Graphic([\n$cells])"; _setting_lines(io, plot)], " * ")
end

# A plot as a `@plot` block: its header, its named lines, its lines and its settings. A plot without
# a header prints its only line as the header, or else `mapping()`, which adds nothing to the lines.
function Base.show(io::IO, plot::Graphic)
    is_grid(plot) && return _show_grid(io, plot)
    is_sum(plot) && return _show_sum(io, plot)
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

# The shape `m` in its own coordinates, as the visual that makes it: `visual(Lines, [0, 1], [0, 1])`,
# `visual(Poly, [(0, 0), (1, 0), (0, 1)])` or `visual(Text, 0, 0; text = "peak")`.
_body(io::IO, m::PrimitiveMark) = _call(io, "visual", (m.plottype, _code_arguments(m.plottype, m.points)...), pairs(m.attributes))

_code_arguments(::Type, p) = (first.(p), last.(p))
_code_arguments(::Type{<:Makie.Text}, p) = length(p) == 1 ? only(p) : (first.(p), last.(p))
_code_arguments(::Type{<:Poly}, p) = (p,)
_code_arguments(::Type{<:Arrows2D}, p) =
    (first.(p[1:2:end]), last.(p[1:2:end]), first.(p[2:2:end]) .- first.(p[1:2:end]), last.(p[2:2:end]) .- last.(p[1:2:end]))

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

# Shapes placed together, as `T(x, y) * (visual(Text, 0, 0; text = "peak") + visual(Lines, [0, 1], [0, 1]))`
# places them, print with their common place once.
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
