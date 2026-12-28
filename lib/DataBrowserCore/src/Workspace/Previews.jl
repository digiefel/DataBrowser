# # The values beside the code
#
# A code view shows the value of a variable at the end of its line, if it fits there: a short value as text, and a long list or a
# matrix of numbers as a small drawing. This file makes both, and only the code view uses it. Any other value shows below the line,
# as its data view gives it.
#
# ```text
#     peak = maximum(smooth)     2.73922                       the text, from `one_line`
#     smooth = mean(signal, 9)   ▁▂▅█▅▂▁▁▁  -0.27 … 2.74       the drawing, from `sketch`
#     table = DataFrame(…)       below the line, as a table
# ```

# What `sketch` gives: a curve or an image. `values` counts through one column after the other, as Julia does.
const Sketch = @NamedTuple{curve::Bool, size::Vector{Int}, low::Float64, high::Float64, values::Vector{Union{Nothing,Float64}}}

# What the code view shows of the variable that `shown` follows.
struct VariableShown
    shown::ValueShown
end

# The value of a variable as its data view shows it, with its text or its drawing for the end of the line. A client gets these two in
# `shown`, beside the parts that every data view gives (see [`DataShown`](@ref)).
struct Previewed
    found::DataShown
    line::Union{Nothing,String}
    sketch::Union{Nothing,Sketch}
end
kindof(x::Previewed) = kindof(x.found)
part(x::Previewed; asked...) = (given = part(x.found; asked...); merge(given, (; shown=merge(given.shown, (; x.line, x.sketch)))))
field(x::Previewed, name::AbstractString) = field(x.found, name)

function reached(walk::Walk, x::VariableShown)
    (; address, view) = x.shown
    value = value_or_failure(walk.workspace, address)
    chosen = Base.invokelatest(routed, view, value)
    found = shown(value, chosen, view)
    ## A value that the user gave a data view shows below the line, as an image and a page do.
    fits = view isa SmartView && isempty(filter(in((found.type, "Any")), keys(view.views))) && !(chosen isa Union{ImageView,PageView})
    line = fits ? Base.invokelatest(one_line, value) : nothing
    return Some(Previewed(found, line, fits && line === nothing ? Base.invokelatest(sketch, value) : nothing))
end

const PART = 1000

"""
    sketch(value) -> Union{Nothing,Sketch}

Internal. A small drawing of a list or a matrix of real numbers for the end of a line of code, or `nothing` for another value:

```text
    signal = read(…)      ╭╮  ╭─╮            size = [2, 60]: the least and the greatest value in each of 60 parts of the
                        ──╯╰──╯ ╰──          list, so that a narrow peak stays visible
    parts = spectrum(…)   ▒▓█▓▒░             size = [12, 40]: at most 16 rows and 48 columns of the matrix, evenly spaced
```

`low` and `high` are the least and the greatest of `values`. A missing or infinite number is `nothing`. The cost has a limit: from a long list,
each part gives at most $PART evenly spaced values, so a peak narrower than that spacing can be missing.
"""
sketch(_) = nothing
sketch(values::AbstractVector{<:Union{Missing,Real}}) = isempty(values) ? nothing : drawn(true, 2, map(part -> finite_extrema(@view values[part]), evenly(eachindex(values), 60)))
sketch(values::AbstractMatrix{<:Union{Missing,Real}}) = isempty(values) ? nothing :
    (rows = thinned(axes(values, 1), 16); drawn(false, length(rows), [finite(values[i, j]) for i in rows, j in thinned(axes(values, 2), 48)]))

function drawn(curve::Bool, rows::Int, parts)::Union{Nothing,Sketch}
    values = collect(Union{Nothing,Float64}, Iterators.flatten(parts))
    known = filter(!isnothing, values)
    return isempty(known) ? nothing : (; curve, size=[rows, length(values) ÷ rows], low=minimum(known), high=maximum(known), values)
end
finite(x) = ismissing(x) || !isfinite(x) ? nothing : Float64(x)
function finite_extrema(values)
    known = filter(!isnothing, [finite(values[i]) for i in thinned(eachindex(values), PART)])
    return isempty(known) ? (nothing, nothing) : extrema(known)
end
# `range` in at most `count` parts of about the same length, and at most `count` evenly spaced places of it.
evenly(range, count) = (n = length(range); count = min(n, count); [range[(k-1)*n÷count+1:k*n÷count] for k in 1:count])
thinned(range, count) = length(range) <= count ? range : [range[round(Int, i)] for i in Base.range(1, length(range), count)]
