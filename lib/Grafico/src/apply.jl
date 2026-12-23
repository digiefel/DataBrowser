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
- In [`mapping`](@ref), `color = scaled(:y)` with `visual(Hist)` colors each bar by its count, and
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

# The roles of `named` and the positions that divide the rows of `columns` into groups: `group`,
# binned ones, such as `x = binned(:diameter, 0:5:50)`, and the roles of categories, such as
# `wrap = :site`. A role of numbers, such as a continuous color, does not divide the rows.
grouping(named::Vector, columns, positional::Vector = Any[]) = Pair{Symbol,Any}[Pair{Symbol,Any}(role, value)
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

Base.show(io::IO, a::Apply) = (print(io, "apply("); join(io, (sprint(code_of_computation, c) for c in a.computations), ", "); print(io, ")"))
code_of_computation(io, c::Pair) = (code_of_computation(io, first(c)); print(io, " => "); code_of_computation(io, last(c)))
code_of_computation(io, c::Function) = code(io, c)
code_of_computation(io, c) = show(io, c)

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
not_mapped(channel) = error("scaled(:$channel) reads the role $channel, which the `mapping` of the layer does not give")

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
    source isa Symbol && return (columns[source][rows],), identity, source
    source isa AbstractVector && return Tuple(columns[s][rows] for s in source), identity, nothing
    source isa Tuple && return Tuple(columns[s][rows] for s in source), identity, nothing
    if source isa Scaled
        values, back, name = channel_value(source.channel, columns, rows, positional, named, axes)
        return (values,), back, name
    end
    error("apply takes a column, such as :x, several columns, such as [:x, :y], or scaled(:y); not $source")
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
        target === nothing && error("Name the value of $(sprint(code_of_computation, computation)), as `=> :name`: its source has several columns")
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
    tables = [group_table(step, columns, rows, row_keys[first(rows)], positional, named, axes, form, repeat)
              for rows in group_rows(row_keys)]
    names = unique(reduce(vcat, [collect(keys(t)) for t in tables]; init = Symbol[]))
    all(t -> Set(keys(t)) == Set(names), tables) || error("apply: each group gives the same columns")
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
