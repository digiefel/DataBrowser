# The orders of the workspace views.
#
# A workspace view for which an order is defined, such as a `TreeView` or a `MetadataTable`, has the
# state `sort`: a list of entries `(key, ordering, last_first)`. The key is `:id`, `:label` or a
# metadata key, and the *ordering* is a function that gives each value of the key something to
# compare, as the `by` of Julia's `sort` does:
#
# ```text
#     sort = [(:pulse, magnitude, true), (:label, natural, false)]
#
#     item   pulse  label     magnitude(pulse)  natural(label)        line
#     r1     5      run_10    5                 [run_, 10]            1
#     r2     5      run_2     5                 [run_, 2]             2  ← ties on pulse; run_2 < run_10
#     r3     2      run_1     2                 [run_, 1]             3
#     r4     -      run_0     missing           [run_, 0]             4  ← no pulse: last
# ```
#
# The first entry decides, and the next one breaks its ties. An item without the value of a key,
# or whose value the ordering does not order (`missing`), comes after the others, in both
# directions. Items that tie on every entry keep the order in which they came to the workspace.
#
# Each view keeps its own order of each list that it shows, in its `ViewOrder` (see `ordered!`), as
# each window of a file manager sorts its own folder. Closing saves these orders in `catalog.lmdb`,
# and opening reads them back (see `restore_orders!`), so a reopen sorts only the items that joined.

"""
    SortKeys

The type of the state `sort` of a workspace view: a list of entries `(key, ordering, last_first)`.
`key` is `:id`, `:label` or a metadata key; `ordering` is one of [`orderings`](@ref), such as
[`natural`](@ref); and `last_first = true` puts the last value of the ordering first. The first
entry decides, and the next one breaks its ties.

In `databrowser.toml` and in the messages of a client, an entry is a list of the key, the name of
the ordering and, for `last_first = true`, `"descending"`:

| Julia | In a message, and in `databrowser.toml` |
| --- | --- |
| `(:label, natural, false)` | `["label", "natural"]` |
| `(:pulse, magnitude, true)` | `["pulse", "magnitude", "descending"]` |
| `(:color, rainbow, false)`, with `rainbow` defined in `Main` | `["color", "Main.rainbow"]` |
"""
const SortKeys = Vector{Tuple{Symbol,Function,Bool}}

"""
    natural(value)

The ordering of numbers and text that a person expects: numbers by their value, then text, in
which each run of digits counts as a whole number, so that `"run_2"` comes before `"run_10"`, and
the rest of the text compares without regard to case. A decimal point or a minus sign counts as
text, so `"1.5"` comes before `"1.25"`. Any other value orders as its text.
"""
natural(value::Real) = (1, value, NO_RUNS)
natural(value) = (2, 0, natural_key(value isa AbstractString ? value : string(value)))
const NO_RUNS = Tuple{Bool,Int,String}[]

# The runs of `text` that `natural` compares: `(true, number, "")` for each run of digits and
# `(false, 0, text)` for the rest, in lowercase. The runs of all texts have one type, so that
# comparing two of them compiles nothing new.
natural_key(text::AbstractString)::Vector{Tuple{Bool,Int,String}} = [
    all(isdigit, part.match) ? (true, parse(Int, part.match), "") : (false, 0, lowercase(part.match))
    for part in eachmatch(r"\d+|\D+", String(text))]

"""
    alphabetic(value)

The ordering of text letter by letter, without regard to case, so that `"run_10"` comes before
`"run_2"`. Any other value orders as its text.
"""
alphabetic(value) = lowercase(value isa AbstractString ? value : string(value))

"""
    magnitude(value)

The ordering of numbers by their value. Any other value, such as text, comes after the numbers.
"""
magnitude(value) = value isa Real ? value : missing

# The orderings that a client can offer, in the order in which they were registered. A project or
# a script adds its own with `register_ordering`.
const ORDERINGS = Function[natural, alphabetic, magnitude]
const ORDERINGS_LOCK = ReentrantLock()

"""
    register_ordering(f) -> f

Make the function `f` an ordering that [`orderings`](@ref) lists, so that a client offers it. `f`
takes a value and gives something to compare, as the `by` of Julia's `sort` does, or `missing` for
a value that it does not order, which comes last. `f` needs a name, so that a view that sorts by it
can be saved:

```julia
rainbow(color) = findfirst(==(color), ["red", "orange", "yellow", "green", "blue", "violet"])
register_ordering(rainbow)
write!(workspace, "view/tree/state/sort", [(:color, rainbow, false)])
```
"""
function register_ordering(f::Function)
    @lock ORDERINGS_LOCK f in ORDERINGS || push!(ORDERINGS, f)
    return f
end

"""
    orderings() -> Vector{String}

The names of the orderings that a view can sort by: [`natural`](@ref), [`alphabetic`](@ref),
[`magnitude`](@ref), and those that [`register_ordering`](@ref) added. The address `orderings`
gives the same list to a client, in the column `name`.
"""
orderings()::Vector{String} = @lock ORDERINGS_LOCK map(ordering_name, ORDERINGS)

# The name of the ordering `f` in messages and in `databrowser.toml`: its own name for an ordering
# of DataBrowser, such as "natural", and else the name with its modules, such as "Main.rainbow".
ordering_name(f::Function)::String = parentmodule(f) === @__MODULE__() ? String(nameof(f)) : qualified(f)

# The ordering with the name `name`, as `ordering_name` gives it.
function ordering_named(name::AbstractString)::Function
    found = @lock ORDERINGS_LOCK findfirst(f -> ordering_name(f) == name, ORDERINGS)
    found !== nothing && return ORDERINGS[found]
    occursin('.', name) || throw(ArgumentError("No ordering is named \"$name\"; see `orderings()`"))
    return named(name)
end

# One entry of a `sort` as `SortKeys` holds it, from a tuple of Julia or a list of a message:
# `(key, ordering)` or `(key, ordering, last_first)`, where the ordering can be its name and
# `last_first` can be `"descending"`.
function sort_entry(entry)::Tuple{Symbol,Function,Bool}
    key, ordering = entry[1], entry[2]
    last_first = length(entry) >= 3 ? entry[3] : false
    last_first isa Bool || last_first == "descending" ||
        throw(ArgumentError("The third value of a sort entry is `true`, `false` or \"descending\", not $(repr(last_first))"))
    return (Symbol(key), ordering isa Function ? ordering : ordering_named(String(ordering)), last_first === true || last_first == "descending")
end
sort_keys(entries)::SortKeys = SortKeys([sort_entry(entry) for entry in entries])

# An entry of a `sort` as `databrowser.toml` and the messages hold it, which `sort_entry` reads back.
# TODO(sorting): warn when the ordering has no name, as a closure, so that the view cannot be saved.
stored_entry((key, ordering, last_first)::Tuple{Symbol,Function,Bool}) =
    Any[String(key), ordering_name(ordering), (last_first ? ("descending",) : ())...]

# The sort key of the item `x` in `version` for the entries `sort`: for each entry, what its
# ordering gives for the value of the key, or `missing`; then the place of the item in the order in
# which the items came to the workspace, and the id. An ordering that fails for a value gives
# `missing`.
# TODO(sorting): show the first error of an ordering, as the filters will.
function rank(version::Version, x::String, sort::SortKeys)
    n = idkey(version, x)
    values = map(sort) do (key, ordering, _)
        value = key === :id ? x : key === :label ? (isnone(n) ? x : version.columns.label[n]) :
            isnone(n) || !haskey(version.metadata, key) ? missing : version.metadata[key][version.columns.value[n]]
        value === missing ? missing : something(try ordering(value) catch; missing end, missing)
    end
    return (values, isnone(n) ? typemax(Int) : Int(n.index), x)
end

# Whether the sort key `a` of an item comes before the key `b` of another: the first entry where
# they differ decides, in the direction of that entry, with `missing` last. When every entry is
# equal, the order in which the items came to the workspace decides, so that no two items tie.
function before(sort::SortKeys, a, b)::Bool
    for (x, y, (_, _, last_first)) in zip(a[1], b[1], sort)
        isequal(x, y) && continue
        (ismissing(x) || ismissing(y)) && return ismissing(y)
        return last_first ? isless(y, x) : isless(x, y)
    end
    return isless((a[2], a[3]), (b[2], b[3]))
end

"""
    ordered!(order::ViewOrder, version, list, ids, source) -> Vector{String}

Internal. The ids `ids` of the list `list` of a view in the order of its entries `order.sort`,
where `source` is what `ids` was taken from. The view keeps the order in `order.orders`, so a later
call with the same `source` gives it back at once. After a change of `source`, the ids that left
the list leave the order, and each id that joined goes into it by a binary search, while the
others keep their place. The view keeps no sort keys: a search computes the key of each id that it
compares, so placing an id that joined computes about `log2(length(ids))` keys, and an order that
the catalog saved (see `restore_orders!`) needs nothing more. The caller holds the lock of the trees. Every view with a `sort` orders
its lists so: a tree view each list that it shows, and another view the rows of its input (see
`item_rows`).
"""
# TODO: a change of the label or the metadata of an item leaves it where it was.
# TODO(scale): after a change of `source`, finding the ids that joined and left goes through every
# id of the list, as after each reopen.
function ordered!(order::ViewOrder, version::Version, list, ids::Vector{String}, source)::Vector{String}
    isempty(order.sort) && return ids
    kept = get(order.orders, list, nothing)
    kept !== nothing && kept[1] === source && return kept[2]
    earlier, ranks = kept === nothing ? (NO_IDS, Any[]) : (kept[2], kept[3])
    present, known = Set(ids), Set(earlier)
    at = [n for n in eachindex(earlier) if earlier[n] in present]
    staying, keys = earlier[at], ranks[at]
    ## The sort key of the id at the position `n` of `staying`.
    key(n) = keys[n] === nothing ? (keys[n] = rank(version, staying[n], order.sort)) : keys[n]
    joined = String[x for x in ids if !(x in known)]
    added = Any[rank(version, x, order.sort) for x in joined]
    sorted = sortperm(added; order=Base.Order.Lt((a, b) -> before(order.sort, a, b)))
    joined, added = joined[sorted], added[sorted]
    ## The place of each id that joined: before the first id that it comes before, so it comes after
    ## the ids with which it ties.
    places = map(added) do a
        low, high = 1, length(staying) + 1
        while low < high
            middle = (low + high) >>> 1
            before(order.sort, a, key(middle)) ? (high = middle) : (low = middle + 1)
        end
        low
    end
    found, found_keys = sizehint!(String[], length(ids)), sizehint!(Any[], length(ids))
    n = 1
    for (m, place) in enumerate(places)
        append!(found, view(staying, n:place-1)); append!(found_keys, view(keys, n:place-1))
        push!(found, joined[m]); push!(found_keys, added[m])
        n = place
    end
    append!(found, view(staying, n:length(staying))); append!(found_keys, view(keys, n:length(keys)))
    ## The sort keys take more memory than the ids, as a text keeps its runs: the view keeps none,
    ## and the next search computes those that it compares.
    order.orders[list] = (source, found, fill!(found_keys, nothing))
    return found
end
