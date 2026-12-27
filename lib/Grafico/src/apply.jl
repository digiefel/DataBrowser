using Tables: Tables

# Computations on groups of rows: `apply(source => f => name)` runs `f` once for each group of a
# layer's rows, on whole columns, and gives a new table, a `Result`.

"""
    unnest(; name = values, ...) -> NamedTuple of vectors

Put the data of several items together in one table, with one column for each keyword. Each value
has one entry for each item, such as `items.device` or `items.data.V`. The entries of one item
broadcast together, as in a Julia expression: a column of the data of the item gives one row for
each of its entries, and a single value, such as the device of the item, repeats on each of those
rows.
"""
function unnest(; columns...)
    names = keys(columns)
    values = Tuple(Base.values(columns))
    isempty(values) && return NamedTuple()
    count = length(first(values))
    all(value -> length(value) == count, values) ||
        error("unnest: each value needs one entry per item; the lengths are $(map(length, values))")
    collected = [Any[] for _ in names]
    for index in 1:count
        rows = broadcast(tuple, (_entries(value[index]) for value in values)...)
        for row in (rows isa Tuple ? (rows,) : rows), (column, entry) in zip(collected, row)
            push!(column, entry)
        end
    end
    return NamedTuple{Tuple(names)}(Tuple(identity.(column) for column in collected))
end

# The entries of one value of an item: each element of an array, or else the value itself, such as
# a polygon, which repeats on each row.
_entries(value::AbstractArray) = value
_entries(value) = Ref(value)

# The column of a layer's table that holds the place of each row's item in its input.
const ITEM = Symbol("#item")

"""
    unnest_items(items; columns...) -> NamedTuple of vectors

Build the table for a layer over `items`. Downstream packages may specialize this hook to attach
item indices for workspace computations.
"""
unnest_items(_; columns...) = unnest(; columns...)

struct Scaled
    channel::Symbol
end

"""
    scaled(channel::Symbol)

Access the value of a role of [`mapping`](@ref) after the function of its scale, such as `log10(y)` on a
logarithmic axis. The name is that of the role: `:x`, `:y2` or `:color`, whichever column it shows.

- Inside [`apply`](@ref), `apply(scaled(:y) => mean)` averages the values of `y` after the function of the
  axis, and converts the result back: on a `log10` axis, this is the geometric mean. `scaled(:color)` does the
  same with the `scale` of `Scales(color = ...)`. Without `scaled`, `apply(:height => mean)` averages the
  column `height`.
- In [`mapping`](@ref), it stands wherever a column can. `color = scaled(:x)` colors by `log10(x)`, and `x = binned(scaled(:x), 5)`
  makes five bins that look equally wide. A result that goes back to the role itself, like this one, returns to the units of
  the data. In a line of a `@plot` block that replaces `x`, `scaled(:x)` is the `x` of the header.
- With `visual(Hist)`, `color = scaled(:y)` colors each bar by its count, and
  `scaled(:x)` by its bin. If the bars lie along x, as with `mapping(y = :height)`, the count is on x: then
  `scaled(:x)` is the count and `scaled(:y)` the bin.
- In [`Axes`](@ref), `link = (scaled(:x), scaled(:x2))` puts the two values of a row at the same place,
  such as a wavelength on `x` and its energy on `x2`.
- For shape and mark coordinates, see `scaled(v::Real)`.
"""
scaled(channel::Symbol) = Scaled(channel)
Base.show(io::IO, s::Scaled) = (print(io, "scaled("); show(io, s.channel); print(io, ")"))

# When a `Scaled` symbol (e.g. `scaled(:oak)`) is used as a shape coordinate or combined with units,
# promote it to a category-referencing `Measure`.
_measure(s::Scaled) = Measure(0.0, 0.0, 0.0, :scaled, Pair{Any,Float64}[s.channel => 1.0])
Base.:+(a::Scaled, b::Union{Real,Measure,Scaled}) = _measure(a) + _measure(b)
Base.:+(a::Union{Real,Measure}, b::Scaled) = _measure(a) + _measure(b)
Base.:-(a::Scaled) = -_measure(a)
Base.:-(a::Scaled, b::Union{Real,Measure,Scaled}) = _measure(a) - _measure(b)
Base.:-(a::Union{Real,Measure}, b::Scaled) = _measure(a) - _measure(b)
Base.:*(k::Real, a::Scaled) = k * _measure(a)
Base.:*(a::Scaled, k::Real) = _measure(a) * k
Base.:/(a::Scaled, k::Real) = _measure(a) / k

struct Pixels
    channel::Any
end

"""
    pixels(channel)

Access the value of a role of [`mapping`](@ref) as it is drawn, such as the `RGBAf` of `:color` or the size in
pixels of `:markersize`. For instance, `strokecolor = pixels(:color => darker)` derives each marker's
stroke color from its resolved fill color.

For screen-space lengths in shapes and marks, see `pixels(n::Real)`.
"""
pixels(channel) = Pixels(channel)
Base.show(io::IO, p::Pixels) = (print(io, "pixels("); show(io, p.channel); print(io, ")"))

# The value of `scale` at `value`, or `NaN` where it has none, such as `log10` of a negative value.
scale_value(scale, value) = try
    scale(value)
catch err
    err isa DomainError ? NaN : rethrow()
end

# The function that places a value computed after `scale`, the function of an axis, back on that
# axis, such as `exp10` for `log10`.
function unscaled(scale)
    scale === identity && return identity
    inverse = Makie.inverse_transform(scale)
    inverse === nothing && error("The scale's function $scale has no inverse, so a value computed in its space cannot be placed back")
    return inverse
end

# The column a value of `mapping` names: `:R` in `:R`, in `:R => "R (Ω)"` and in `:R => f => "R"`.
column(value) = value isa Pair ? column(first(value)) : value
column(value::Binned) = column(value.selector)

# The values of `value` in the rows of `columns`. The function of several columns, as in
# `[:air, :feels] => -`, takes one argument from each.
function row_values(value, columns)
    source = column(value)
    source isa Symbol && return category.(Ref(value), columns[source])
    f = last(value) isa Pair ? first(last(value)) : last(value)
    return f.((columns[name] for name in source)...)
end

# Whether a value of `mapping` puts its values into bins.
isbinned(value) = false
isbinned(value::Binned) = true
isbinned(value::Pair) = isbinned(first(value))

# The category a group's value gives in a role: the value after the role's transformation, as in
# `:Chip => uppercase => "chip"` and `(:I => abs) => "|I|"`.
# A value that has a bin of its own keeps its value in a result, which a later mapping puts into the
# same bin; a value in a range becomes its bin.
category(value::Binned, raw) = Binning(value.edges)(category(value.selector, raw))
category(value::Binned{<:Any,Nothing}, raw) = category(value.selector, raw)
category(value, raw) = !(value isa Pair) ? raw : first(value) isa Union{Pair,Binned} ? category(first(value), raw) :
    last(value) isa Function ? last(value)(raw) :
    last(value) isa Pair && first(last(value)) isa Function ? first(last(value))(raw) : raw

# `value` with the edges of its bins, where `binned(:diameter, 5)` gives only their number, for the rows of `column`.
with_edges(value, column) = value
with_edges(value::Pair, column) = with_edges(first(value), column) => last(value)
with_edges(value::Binned{<:Any,<:Integer}, column) =
    Binned(value.selector, bin_edges(value.edges, map(raw -> category(value.selector, raw), column)), value.by, value.rev)

# ── `scaled` in a mapping ──
#
# `scaled(:x)` is the values of `x` after the function of its scale, and stands wherever a column can: `color = scaled(:x)`,
# `x = binned(scaled(:x), 5)`, `markersize = scaled(:y) => abs`. `with_scaled` computes all of them before anything else reads
# the layer, and puts each in a column of its own:
#
#     x = :length on a log10 axis      length   8.0    0.15    20.0
#     color = scaled(:x)         ──▶   color    0.9   -0.82     1.3     a new column of the table
#
# What goes back to the role that it reads, as in `x = binned(scaled(:x), 5)`, returns to the units of the data. So do the ends of
# bins, which other roles then show, such as 0.15–0.83 in a legend.

# `scaled(channel)` in a line of a plot that replaces `channel`: `value` is what the header maps to it.
struct ScaledHeader
    channel::Symbol
    value::Any
end
Base.show(io::IO, s::ScaledHeader) = show(io, Scaled(s.channel))
path_mapped(f, s::ScaledHeader) = ScaledHeader(s.channel, path_mapped(f, s.value))

# What `value` reads with `scaled`, or `nothing`.
scaled_in(value) = nothing
scaled_in(value::Union{Scaled,ScaledHeader}) = value
scaled_in(value::Pair) = scaled_in(first(value))
scaled_in(value::Binned) = scaled_in(value.selector)

# `value` with `new` in place of what it reads with `scaled`.
with_source(::Union{Scaled,ScaledHeader}, new) = new
with_source(value::Pair, new) = with_source(first(value), new) => last(value)
with_source(value::Binned, new) = Binned(with_source(value.selector, new), value.edges, value.by, value.rev)

# The layer with each value of its mapping replaced by `f(role, value)`.
function map_roles(f, layer::Layer)::Layer
    positional = Any[f(get((:x, :y, :z), i, nothing), value) for (i, value) in enumerate(layer.positional)]
    named = NamedArguments(role => f(role, value) for (role, value) in pairs(layer.named))
    return Layer(layer.steps, layer.data, positional, named, layer.inherited)
end

# The `line` of a plot, where `scaled(:x)` as a value of `x` is the `x` of the header.
scaled_from_header(header::Layer, line::Layer)::Layer = map_roles(line) do role, value
    source = scaled_in(value)
    source isa Scaled && source.channel === role || return value
    mapped = axis_value(header, role)
    return mapped === nothing ? value : with_source(value, ScaledHeader(role, mapped))
end

# The title of `value` that the user gives after `=>`, or `nothing`.
given_title(value) = nothing
given_title(value::Pair) = last(value) isa Union{AbstractString,Makie.RichText} ? last(value) : last(value) isa Pair ? last(last(value)) : nothing

function with_scaled(layer::Layer, axes)::Layer
    reads(value) = scaled_in(value) !== nothing && !(value isa Scaled && draws_bars(layer))
    any(reads, layer.positional) || any(reads, values(layer.named)) || return layer
    layer.data isa Columns || error("`scaled` got no data")
    table = copy(table_of(layer.data.columns))
    new = map_roles(layer) do role, value
        reads(value) || return value
        name = Symbol("scaled for ", role)
        table[name], shown = scaled_column(layer, axes, table, role, value)
        shown = something(given_title(value), shown)
        return value isa Binned || value isa Pair && first(value) isa Binned ? binned_again(value, name => shown) : name => shown
    end
    return Accessors.@set new.data = Columns(table, layer.data.code, layer.data.form)
end
binned_again(value::Pair, source) = binned_again(first(value), source)
binned_again(value::Binned, source) = Binned(source, nothing, value.by, value.rev)

# The values of a role that reads another one with `scaled`, one for each row of `table`, and their title.
function scaled_column(layer::Layer, axes, table::Table, role, value)
    source = scaled_in(value)
    channel = source.channel
    mapped = source isa ScaledHeader ? source.value : channel === role ? nothing : axis_value(layer, channel)
    if mapped === nothing
        channel === role || not_mapped(channel)
        error("`$role = $value` refers to itself")
    end
    mapped isa Binned && (mapped = mapped.selector)
    scaled_in(mapped) === nothing || error("`$value` refers to $channel, which uses `scaled` itself")
    settings = computing_settings(channel, axes)
    scale = _unobserve(get(settings, :scale, identity))
    back(v) = ismissing(v) ? v : get(() -> unscaled(scale), settings, :inverse)(v)
    raw = row_values(mapped, table)
    after(v) = (s = scale_value(scale, v); s isa Real && !isfinite(s) ? NaN : s)
    label = title(mapped)
    bins = value isa Pair && first(value) isa Binned ? first(value) : value
    selector = bins isa Binned ? bins.selector : value
    is_changed = selector isa Pair && !(last(selector) isa AbstractString)
    found = [category(with_source(selector, :value), after(v)) for v in raw]
    if !(bins isa Binned)
        returns = channel === role
        is_named = scale isa Function && scale !== identity && !startswith(string(nameof(scale)), '#')
        return identity.(returns ? back.(found) : found), returns || !is_named ? label : "$(nameof(scale))($label)"
    end
    in_data = channel === role || !is_changed
    place(v) = in_data ? back(v) : v
    edges = bins.edges isa Integer ? bin_edges(bins.edges, found) : bins.edges
    binning = Binning(edges)
    values = map(eachindex(found)) do i
        ## A value that is a bin of its own keeps its digits.
        edges === nothing && return is_changed ? binning(place(found[i])) : binning(raw[i])
        bin = binning(found[i])
        return ismissing(bin) ? bin : Bin(place(bin.value), minmax(place(bin.low), place(bin.high))...)
    end
    return identity.(values), label
end

# The roles of `named` and the positions that divide the rows of `columns` into groups: `group`,
# binned ones, such as `x = binned(:diameter, 0:5:50)`, and the roles of categories, such as
# `wrap = :site`. A role of numbers, such as a continuous color, does not divide the rows.
grouping(named::Vector, columns, positional::Vector = Any[]) = Pair{Symbol,Any}[Pair{Symbol,Any}(role, with_edges(value, columns[column(value)]))
    for (role, value) in [named; [Pair{Symbol,Any}(Symbol(:position, i), v) for (i, v) in enumerate(positional) if isbinned(v)]]
    if column(value) isa Symbol && haskey(columns, column(value)) &&
       (role === :group || isbinned(value) || !all(v -> v isa Number || ismissing(v), columns[column(value)]))]

# The rows of each group, given the key of each row: one vector of rows for each distinct key, in the
# order of their first rows, so a result keeps the order of the data. Keys are compared with
# `isequal`, so `missing` and `NaN` form groups of their own.
function group_rows(row_keys::AbstractVector)::Vector{Vector{Int}}
    index = Dict{eltype(row_keys),Int}()
    groups = Vector{Int}[]
    for (row, key) in pairs(row_keys)
        push!(groups[get!(() -> (push!(groups, Int[]); length(groups)), index, key)], row)
    end
    return groups
end

"""
A table that a line of a plot computed, such as the result of `apply`: its columns, and the
mapping of the roles that its columns had in the rows it came from. A result is a layer:
`c * visual(VLines)` draws it with that mapping, and `mapping(c.x, c.y) * visual(Lines)` reads its
columns by name. It is a Tables.jl table.
"""
struct Result
    ## The columns, by name.
    table::Table
    ## The values the rows mapped to positions, such as `:diameter`, for those of its columns.
    positional::Vector{Any}
    ## The named roles of its columns, such as `:color => :species`.
    named::Vector{Pair{Symbol,Any}}
    ## The columns that tell its groups apart, such as `:species`.
    keys::Vector{Symbol}
end

Result(table::NamedTuple, positional, named, keys) = Result(table_of(table), positional, named, keys)

# A column, such as `c.diameter`.
Base.getproperty(result::Result, name::Symbol) = getfield(result, :table)[name]
Base.propertynames(result::Result) = keys(getfield(result, :table))
Base.length(result::Result) = isempty(getfield(result, :table)) ? 0 : length(first(values(getfield(result, :table))))::Int
Tables.istable(::Type{Result}) = true
Tables.columnaccess(::Type{Result}) = true
Tables.columns(result::Result) = getfield(result, :table)

function Base.show(io::IO, ::MIME"text/plain", result::Result)
    table = getfield(result, :table)
    rows = length(result)
    println(io, "Result with $rows rows")
    shown = min(rows, 6)
    cell(v) = v isa Base.IEEEFloat ? string(round(v; sigdigits = 4)) : string(v)
    cells = [[string(name); [cell(table[name][row]) for row in 1:shown]] for name in keys(table)]
    widths = [maximum(length, column) for column in cells]
    for line in 1:(shown + 1)
        print(io, " ", join((rpad(cells[c][line], widths[c]) for c in eachindex(cells)), "  "))
        line == 1 || line <= shown ? println(io) : nothing
        line == 1 && println(io, " ", join((repeat("─", w) for w in widths), "  "))
    end
    rows > shown && print(io, "\n ⋮ $(rows - shown) more rows")
end
Base.show(io::IO, result::Result) = print(io, "Result(", join(keys(getfield(result, :table)), ", "), ")")

# For each group of `result`, the values of its columns that are the same on all of the group's
# rows, such as a parameter fitted to the group: one named tuple for each group.
function group_values(result::Result)::Vector{NamedTuple}
    table, keyed = getfield(result, :table), getfield(result, :keys)
    map(group_rows([Tuple(table[k][row] for k in keyed) for row in 1:length(result)])) do members
        constant = [name => table[name][first(members)] for name in Base.keys(table)
            if all(row -> isequal(table[name][row], table[name][first(members)]), members)]
        (; constant...)
    end
end

struct Apply
    computations::Vector{Any}
    ## Whether a single value repeats on each row of its group when the layer maps a column that
    ## varies within the group, as `mapping(:diameter, mean(:height))` does in `@plot`.
    rows::Bool
end
Apply(computations) = Apply(computations, false)

"""
    apply(source => f => name, ...; rows = false)
    apply(f)

Apply `f` once per group of rows in a layer, operating on whole columns (rather than row by row),
and return a [`Result`](@ref) table. Groups are defined by `group` and any binned/categorical roles
such as `color = binned(:species)`. Without grouping roles, `f` runs once over the entire dataset.

The `source` selector may be a single column (`:diameter`), a vector of columns passed as separate
arguments (`[:diameter, :height]`), or a transformed channel (`scaled(:y)`). Calling `apply(f)`
without a source passes each group's sub-table in the same format supplied to [`data`](@ref) (for
example, a vector of named tuples).

The return value of `f` determines the output shape:

- A scalar (e.g. `mean`) produces one row per group.
- A vector produces one value per row in the group, preserving the group's other columns.
- A `NamedTuple` produces one column per field (scalars broadcast across rows in the group);
  returning a single row from `apply(f)` yields one row per group.
- A vector of named tuples produces those rows directly for each group.

`name` sets the output column name (defaulting to the source column name when omitted). Grouping
columns and their mapped roles are preserved automatically (except `group`, which only partitions
rows), so the result can be plotted directly (e.g. `m * visual(VLines)`).

When `rows = true`, scalar outputs repeat across every row in their group when another mapped
column varies within the group. Inside [`@plot`](@ref), un-dotted column calls such as
`mapping(y = mean(:height))` lower to `apply(...; rows = true)`.
"""
apply(computations...; rows::Bool = false) = Apply(collect(Any, computations), rows)

Base.show(io::IO, a::Apply) = (print(io, "apply("); join(io, (sprint(code_of_computation, c) for c in a.computations), ", "); print(io, a.rows ? "; rows = true)" : ")"))
code_of_computation(io, c::Pair) = (code_of_computation(io, first(c)); print(io, " => "); code_of_computation(io, last(c)))
code_of_computation(io, c::Function) = code(io, c)
code_of_computation(io, c) = show(io, c)

# ── The formulas of a mapping, such as `mean(:air)` ──
#
# `@plot` makes two parts of `mapping(y = mean(:air))`: a step that computes a column with the name of the formula,
# `apply(:air => mean => Symbol("mean(air)"); rows = true)`, and a mapping that reads this column. The functions below find
# the formula again, to print it and to edit it.

# The first step of `layer` if it computes the formulas of the mapping, or else `nothing`.
function formula_step(layer)
    step = layer isa Layer && !isempty(layer.steps) ? first(layer.steps) : nothing
    return step isa Apply && step.rows ? step : nothing
end

# The formula of a computation, such as the expression `mean(:air)` for `:air => mean => Symbol("mean(air)")`, or `nothing` if the
# column does not have the name of the formula.
function formula(computation)
    source, f, name = parts(computation)
    columns = source isa Symbol ? [source] : source isa AbstractVector ? source : return nothing
    arguments = QuoteNode.(columns)
    if f isa Coded
        Meta.isexpr(f.code, :->) || return nothing
        given = Meta.isexpr(f.code.args[1], :tuple) ? f.code.args[1].args : [f.code.args[1]]
        length(given) == length(arguments) || return nothing
        replaced(e) = e isa Expr ? Expr(e.head, map(replaced, e.args)...) : e in given ? arguments[findfirst(==(e), given)] : e
        found = replaced(f.code.args[2])
    else
        startswith(string(nameof(f)), '#') && return nothing
        found = Expr(:call, nameof(f), arguments...)
    end
    return Symbol(formula_title(found)) === name ? found : nothing
end

# The columns that a value of `mapping` reads.
mapped_columns(value) = value isa Pair ? mapped_columns(first(value)) : value isa Binned ? mapped_columns(value.selector) :
    value isa AbstractVector ? reduce(vcat, map(mapped_columns, value); init = Symbol[]) :
    value isa Path && length(value.names) == 1 ? value.names : value isa Symbol ? [value] : Symbol[]
mapped_columns(layer::Layer) = mapped_columns(Any[layer.positional; collect(values(layer.named))])

# The formula of each row, such as `log10.(:air)`, that `@plot` made a pair `:air => log10 => "log10(air)"`, or `nothing`.
row_formula(value) = nothing
function row_formula(value::Pair)
    source, rest = value
    rest isa Pair && first(rest) isa Function && last(rest) isa AbstractString || return nothing
    names = source isa AbstractVector ? mapped_columns(source) : mapped_columns(Any[source])
    length(names) == (source isa AbstractVector ? length(source) : 1) || return nothing
    found = formula((source isa AbstractVector ? names : only(names)) => first(rest) => Symbol(last(rest)))
    return found === nothing ? nothing : dotted(found)
end
with_row_formulas(value) = (found = row_formula(value); found === nothing ? value : Written(found))
with_row_formulas(values::AbstractVector) = map(with_row_formulas, values)
# The formula with a dot in each of its calls, as in `:count ./ :total`.
dotted(e) = !Meta.isexpr(e, :call) ? e : (f = e.args[1]; arguments = map(dotted, e.args[2:end]);
    f isa Symbol && Base.isoperator(f) ? Expr(:call, Symbol(".", f), arguments...) : Expr(:., f, Expr(:tuple, arguments...)))

# The layer as its code shows it: with the formulas in its mapping, and without the step that computes them.
function with_formulas(layer::Layer)::Layer
    layer = map_roles((_, value) -> with_row_formulas(value), layer)
    step = formula_step(layer)
    step === nothing && return layer
    formulas = Dict(last(parts(c)) => formula(c) for c in step.computations)
    (any(isnothing, values(formulas)) || !issubset(keys(formulas), mapped_columns(layer))) && return layer
    shown(value) = value isa Pair ? shown(first(value)) => last(value) : value isa AbstractVector ? map(shown, value) :
        (found = mapped_columns(value); value isa Union{Path,Symbol} && haskey(formulas, only(found)) ? Written(formulas[only(found)]) : value)
    return Layer(layer.steps[2:end], layer.data, Any[shown(v) for v in layer.positional],
        NamedArguments(role => shown(v) for (role, v) in layer.named), layer.inherited)
end
struct Written
    code::Any
end

# `layer`, whose mapping changed from that of `before`, with the computations `added` for its new formulas, and without those
# of the formulas that it lost.
function with_computations(layer::Layer, before::Layer, added::Vector)::Layer
    step = formula_step(before)
    old = step === nothing ? Any[] : step.computations
    column(c) = last(parts(c))
    lost = setdiff(mapped_columns(before), mapped_columns(layer))
    kept = unique(column, [added; filter(c -> !(column(c) in lost), old)])
    others = layer.steps[(step === nothing ? 1 : 2):end]
    return Layer(isempty(kept) ? others : Any[Apply(kept, true); others], layer.data, layer.positional, layer.named, layer.inherited)
end

# An `apply` is a step of a layer, as `mapping(:x) * apply(:x => mean) * visual(VLines)` writes it.
Base.:*(layer::AbstractAlgebraic, step::Apply) = layer * transformation(step)
Base.:*(step::Apply, layer::AbstractAlgebraic) = transformation(step) * layer

# The source, the function and the name of one computation of `apply`.
function parts(computation)
    computation isa Pair || return (nothing, computation, nothing)
    source, rest = first(computation), last(computation)
    rest isa Pair && return (source, first(rest), last(rest) isa AbstractString ? Symbol(last(rest)) : last(rest))
    return (source, rest, nothing)
end

# The value of a role in the rows of a group, for `scaled`: the value it maps, after the function of
# its scale, and the way back.
function channel_value(channel::Symbol, columns, rows, positional::Vector, named::Vector, axes)
    index = findfirst(==(channel), (:x, :y, :z))
    value = index !== nothing ? (index <= length(positional) ? positional[index] : nothing) :
        get(Dict(named), channel, nothing)
    value === nothing && not_mapped(channel)
    source = column(value)
    raw = row_values(value, Table(name => columns[name][rows] for name in (source isa Symbol ? (source,) : source)))
    settings = get(axes, channel, (;))
    scale = _unobserve(get(settings, :scale, identity))
    return scale_value.(Ref(scale), raw), get(() -> unscaled(scale), settings, :inverse), source isa Symbol ? source : nothing
end
not_mapped(channel) = error("`$channel` of `scaled(:$channel)` not found in the mapping")

# The roles that the computations of `step` read with `scaled`.
scaled_roles(step::Apply)::Vector{Symbol} = [first(parts(c)).channel for c in step.computations if first(parts(c)) isa Scaled]

# The `step` for a layer on the axes `names`, such as `(:x, :y2)`, whose values are under `x` and `y`: there,
# `scaled(:y2)` is `scaled(:y)`.
function on_axes(names::Tuple{Symbol,Symbol}, step::Apply)::Apply
    names == (:x, :y) && return step
    return Apply(map(step.computations) do computation
        source = first(parts(computation))
        source isa Scaled && is_axis_name(source.channel) && source.channel !== :z || return computation
        index = findfirst(==(source.channel), names)
        index === nothing && (source.channel in (:x, :y) ? not_mapped(source.channel) : return computation)
        return scaled((:x, :y)[index]) => last(computation)
    end, step.rows)
end

# The arguments of `f` for the rows `rows` of `columns`, the function that places a value back in
# data space, and the name its column takes without a name.
function arguments(source, columns, rows, positional, named, axes, form = Tables.columntable)
    ## The whole group, as the kind of table that was given.
    source === nothing && return (form(Table(name => columns[name][rows] for name in keys(columns))),), identity, nothing
    values_of(name) = haskey(columns, name) ? columns[name][rows] : no_column(name)
    source isa Symbol && return (values_of(source),), identity, source
    source isa Union{AbstractVector,Tuple} && return Tuple(values_of(s) for s in source), identity, nothing
    if source isa Scaled
        values, back, name = channel_value(source.channel, columns, rows, positional, named, axes)
        return (values,), back, name
    end
    error("`$(code(source))` of `apply` is not a column")
end

# The columns of a value of `f` that is a table of its own: a named tuple of columns, a single row,
# or a vector of rows. Any other value gives `nothing`.
own_columns(value::NamedTuple) = OrderedDict{Symbol,Any}(pairs(value))
own_columns(value::AbstractVector{<:NamedTuple}) = OrderedDict{Symbol,Any}(pairs(Tables.columntable(value)))
own_columns(_) = nothing

# The table of one group: the values the computations of `step` give for the rows `rows` of
# `columns`, with the group's `key` columns.
function group_table(step::Apply, columns::Table, rows::Vector{Int}, key::Vector{Pair{Symbol,Any}}, positional, named, axes, form,
        repeat::Bool = false)::Table
    per_row = repeat
    ## The value of each name, in the order the computations first give it; a later one replaces it.
    merged = OrderedDict{Symbol,Any}()
    for computation in step.computations
        source, f, name = parts(computation)
        args, back, default = arguments(source, columns, rows, positional, named, axes, form)
        value = f(args...)
        table = own_columns(value)
        if table !== nothing
            merge!(merged, table)
            continue
        end
        value isa AbstractArray && !(value isa AbstractVector) && throw(ArgumentError(
            "`$(something(name, sprint(code_of_computation, computation)))` gives a $(join(size(value), "×")) $(value isa AbstractMatrix ? "matrix" : "array") instead of a column."))
        per_row |= value isa AbstractVector
        target = something(name, default, Some(nothing))
        target === nothing && error("The value of `$(sprint(code_of_computation, computation))` has no name")
        merged[target] = value isa AbstractVector ? back.(value) : back(value)
    end
    lengths = [v isa AbstractVector ? length(v) : 1 for v in values(merged)]
    if per_row
        ## A vector for each row keeps the other columns of the rows.
        all(==(length(rows)), lengths[[v isa AbstractVector for v in values(merged)]]) ||
            error("apply: a vector has one value for each row of its group; this group has $(length(rows)) rows, the vectors have $(lengths)")
        table = Table(name => columns[name][rows] for name in keys(columns))
        for (k, v) in merged
            table[k] = v isa AbstractVector ? v : fill(v, length(rows))
        end
        return table
    end
    count = maximum(lengths; init = 1)
    all(l -> l == 1 || l == count, lengths) || error("apply: the columns of a named tuple have different lengths: $lengths")
    table = Table(k => fill(v, count) for (k, v) in key)
    for (k, v) in merged
        table[k] = v isa AbstractVector ? collect(v) : fill(v, count)
    end
    return table
end

# The result of `step` over `columns`, a table whose columns `positional` and `named` map: one
# table for each group of rows, put together. `axes` holds the settings of the x and y scales.
function Result(step::Apply, columns::Table, positional::Vector, named::Vector; axes = (;), form = Tables.columntable)::Result
    roles = grouping(named, columns, positional)
    ## A group is the rows with equal values of the roles, each read as the role reads it: with
    ## `group = :diameter => bin`, the rows of one bin. The key column holds that value.
    keyed = unique(Symbol[column(v) for (_, v) in roles])
    readers = [roles[findfirst(((_, v),) -> column(v) === k, roles)][2] for k in keyed]
    count = isempty(columns) ? 0 : length(first(values(columns)))
    keys_of(row) = Pair{Symbol,Any}[Pair{Symbol,Any}(k, category(v, columns[k][row])) for (k, v) in zip(keyed, readers)]
    row_keys = keys_of.(1:count)
    ## A single value repeats on each row when the layer maps a column that varies within a group.
    varies(value) = column(value) isa Symbol && haskey(columns, column(value)) && !(column(value) in keyed)
    repeat = step.rows && (any(varies, filter(!isnothing, positional)) || any(((r, v),) -> r !== :group && varies(v), named))
    ## The groups follow their bins of numbers, so a line through the values of the bins goes from left to right.
    groups = group_rows(row_keys)
    in_bins = [i for (i, k) in enumerate(keyed) if isbinned(readers[i]) && all(v -> v isa Union{Missing,Real,Bin{<:Real}}, columns[k])]
    isempty(in_bins) || sort!(groups; by = rows -> [last(row_keys[first(rows)][i]) for i in in_bins])
    tables = [group_table(step, columns, rows, row_keys[first(rows)], positional, named, axes, form, repeat) for rows in groups]
    names = unique(reduce(vcat, [collect(keys(t)) for t in tables]; init = Symbol[]))
    all(t -> Set(keys(t)) == Set(names), tables) || error("The function of `apply` gave different columns for different groups")
    table = Table(name => identity.(reduce(vcat, [t[name] for t in tables]; init = Any[])) for name in names)
    ## The result keeps the roles of the columns it has. A role of a column that the rows lack, such
    ## as `:share` in `apply(:count => share => :share) * mapping(:share)`, waits for a later
    ## computation to make it. Positions stop at the first column the result dropped.
    keeps(value) = column(value) isa Symbol && (haskey(table, column(value)) || !haskey(columns, column(value)))
    kept = Any[]
    for value in positional
        (value !== nothing && keeps(value)) || break
        push!(kept, value)
    end
    ## `group` only splits the rows for the computation.
    carried = Pair{Symbol,Any}[Pair{Symbol,Any}(role, value) for (role, value) in named if role !== :group && keeps(value)]
    return Result(table, kept, carried, keyed)
end

# A result draws as a layer: its table, with the mapping of its columns' roles.
layer_of(result::Result)::Layer = data(getfield(result, :table)) *
    mapping(getfield(result, :positional)...; getfield(result, :named)...)

Base.:*(result::Result, layer::AbstractAlgebraic) = layer_of(result) * layer
Base.:*(layer::AbstractAlgebraic, result::Result) = layer * layer_of(result)
Base.:*(result::Result, step::Apply) = layer_of(result) * step
