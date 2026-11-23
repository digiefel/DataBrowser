# Each workspace has one *catalog*, which holds the computations of the workspace, decides which of
# them run, in which order, and which results are out of date. A computation,
# `Computation(f, args...; settings...)`, is a function call before it runs: a function with its
# arguments and its keyword arguments, which are called *settings*.
#
# The catalog is a table with one row for each computation, and each row contains the computation,
# its state, the rows that it reads and the rows that read it, and its priority. The rest of the
# workspace refers to a row by its *key*, its position in the table, as in a spreadsheet:
# `ComputationKey(3)` is the key of the third row.
#
# Each value that a computation returns has a key too, an [`ItemKey`](@ref): when a `process`
# returns two items, each of them has its own `ItemKey`. A computation that takes such a value has
# its `ItemKey` among its arguments, and a computation that takes the whole result of another
# computation has the `ComputationKey` of that computation. The catalog knows which computation
# returned each value from the function `call` that the workspace gives it.
#
# Two other parts of the workspace keep information about a row: the stores keep the result of each
# row, and the cache keeps the revision of each result and the error of each failed row (see
# [`Evaluate.jl`](Workspace/Evaluate.md)). The cache also numbers the computations and the values,
# so that the same computation gets the same key in each session, and so does each value that it
# returns; a position that no row has is empty.
#
# When an argument is the key of another computation or of one of its values, that computation is
# an *input* of the row, and the row is a *reader* of it. The rows and their inputs form a graph.
# The workspace can also give a row inputs that are not among its arguments, with `connect!`: the
# row of a group process reads the rows of the values of its members.
#
# When a plot window draws a fit of the item `a/1`, which the `process` of the table in the source
# item `a.csv` gives, the catalog has three rows:
#
# ```text
#     row 1   read(project, source, a.csv)        read the table of the source item a.csv:
#               │                                 its value a has the ItemKey 1
#               ▼
#     row 2   process(project, ItemKey(1))        process it into the items a/1 and a/2,
#               │                                 the values with the ItemKeys 2 and 3
#               ▼
#     row 3   fit(ItemKey(2))                     the fit that the plot window draws
#
#     ▼  the row below reads the result of the row above
# ```
#
# The workspace adds row 1 when it finds `a.csv`, and row 2 when reading `a.csv` gives the table.
# It *holds* both rows with `hold!` while `a.csv` is in the workspace, so that they stay in the
# catalog. When `a.csv` is removed, the workspace calls `release!` on both.
#
# When the plot window opens, the workspace adds row 3, holds it, and *requests* it with `request!`,
# with the priority of what a window shows: a requested row runs before the rows with a lower
# priority, until it has a result. Row 3 reads row 2, so row 2 gets the same request when it has no
# result yet, and runs first. Each run of a row is a *job*: the *bookkeeper*, a task of the
# workspace, takes the jobs and gives them to the *workers*, the tasks that run them.
#
# When the code of `process` changes, row 2 becomes *stale*: it ran with code that is no longer
# current. Row 3 reads row 2, so row 3 becomes stale too. The plot window then requests row 3
# again, and both rows run again. When row 2 gives items `isequal` to those it gave before, with the
# same ids, row 3 becomes current without calling `fit`.
#
# Two computations are one row when their functions, arguments and settings are equal with
# `isequal`, as the keys of a `Dict` are. When two windows draw the same fit of the same item, the
# fit runs once. Two closures that capture other values are other computations, and a vector given
# as an argument must not change afterwards.
#
# ## States
#
# A row is in one of five states:
#
# ```text
#     MISSING ──┐                                  ┌──▶ CURRENT ──┐
#               ├── take! … finish!, or restore! ──┤              │
#     STALE ────┘                                  └──▶ FAILED ───┤
#       ▲                                                         │
#       └── invalidate! or replace!, or an input lost its result ──┘
#
#     any state ──▶ REMOVED, when its last hold goes while no row reads it, or its last
#                   reader goes while it has no hold. REMOVED is final.
#
#     While a job runs, from take! to finish!, the row stays MISSING or STALE.
# ```
#
# A row becomes stale when the code of its function or something that it reads outside the catalog,
# such as a file, changes (`invalidate!`), when it gets another computation (`replace!`), or when
# one of its inputs becomes stale. A current or failed row that becomes stale *loses its result*:
# the workspace forgets the result or the error that it kept for the row.
#
# A failed row is finished, as a current row is: it runs again only when it becomes stale.
# A row is *stuck* when it failed, or when it reads a failed row, directly or through other rows. A
# stuck row that did not fail runs once the failed row is current again.
# Three rules decide what happens to a row:
#
# - **Current.** A row is current when it was computed with the current code of its function and
#   the current results of its inputs.
# - **Compute.** A row runs when the workspace wants it or requests it, it is missing or stale, and
#   its inputs are current. A row passes its priority on to its inputs, so that they run first. A
#   want lasts: an input keeps the highest priority that it inherited from a want. A request lasts
#   until the row is current or failed.
# - **Hold.** A row is removed when it loses its last hold while no row reads it, or its last reader
#   while it has no hold.
#
# Holding and wanting are separate. A row that is held stays, but it runs only when it is wanted or
# requested. The workspace holds the rows of each value while the value is in the workspace. It
# always wants the rows of source items; it wants the rows of `process` in the background only when
# it was opened with `background_processing=true`. A window that shows an item, or a script that
# reads it, requests its row, which then runs before everything else. The priorities of the
# workspace go from `VIEWED_ITEM` (6), for what a window shows or a script reads, down to
# `BACKGROUND_ITEM` (3), and 0 means that nothing wants or requests the row (see
# [`Bookkeeper.jl`](Workspace/Bookkeeper.md)).
#
# ## Who calls what
#
# The catalog keeps the rows and applies the rules, and the workspace and its bookkeeper call it:
#
# | Caller                      | Calls                                                              |
# | --------------------------- | ------------------------------------------------------------------ |
# | the workspace               | `add!`, `replace!`, `connect!`, `disconnect!`, `hold!`, `release!`, `want!`, `request!`, `invalidate!`, `restore!`, `lost!` |
# | the bookkeeper              | `take!`, then `finish!`                                            |
# | the progress display        | `count`, `queued`                                                  |
#
# The workspace decides what a row computes, where its result and its error are kept, and which rows
# to add when a row finishes: see [`Evaluate.jl`](Workspace/Evaluate.md) and
# [`Pipeline.jl`](Workspace/Pipeline.md).
#
# Two numbers follow each row. Its *revision* identifies its result: the workspace computes it from
# the code of the function, the revisions of the results of the inputs, and the other arguments and
# settings. The same revision means the same result, even in another session. When a row runs again
# and its result is `isequal` to its last result, the workspace gives it the revision of its last
# result, so that its readers find the revisions they last ran with and do not call their functions
# again. Its number of *changes* protects a running job: a job keeps the number of changes of its
# row from its start, and the number rises when the code, an input, a file that it reads or the
# computation of the row changes, or when the row is removed. When the number differs at the end of
# the job, `finish!` drops its result.

"""
The computations of a workspace as one table and one graph. Each row of a [`Catalog`](@ref) is one
computation, and the rows among its arguments are its inputs. A row is missing, stale, current,
failed or removed (see [`State`](@ref)). The catalog decides which rows run and which stay; the
bookkeeper of the workspace starts and ends their jobs with [`take!`](@ref) and [`finish!`](@ref).
"""
module Catalogs

using ..DataBrowserCore: Computation

"""
    ComputationKey(index)

The key of a row of a [`Catalog`](@ref): its position in the table, so `ComputationKey(3)` is the
key of the third row. The key is also the key of the row in the cache and in the stores, and the
same computation gets the same key in each session, because the cache keeps it. A new row always
takes a new key, so a `ComputationKey` refers to one row for as long as the catalog exists, even
when [`replace!`](@ref) gives that row another computation; `in` tells whether the row is still
there. Among the arguments of a computation, it stands for the result of that row.
"""
struct ComputationKey
    index::Int32
end

"""
    ItemKey(index)

The key of one value that a computation returned: each value has its own key, also when two
computations return values with the same id, as two versions of one item. When the `process` of
the table of `a.csv` returns the items `a/1` and `a/2`, each has an `ItemKey`, and a fit of `a/1`
receives the `ItemKey` of `a/1` among its arguments. When the computation that returned the value
becomes stale, so does each row that takes the value, and each of those rows runs again once that
computation has run. The cache keeps the key of each value, so that the same computation gives
its value the same key in each session. When no row takes the value among its arguments (see
[`uses`](@ref)) and no computation returns it any more, the workspace frees its key, which can then
go to another value.
"""
struct ItemKey
    index::Int32
end

"""
    State

The state of a row:

- `MISSING`: it was never computed;
- `STALE`: its code, something that it reads outside the catalog, one of its inputs, or its
  computation changed since it was computed;
- `CURRENT`: it was computed with its current code, from the current results of its inputs;
- `FAILED`: it was computed like a current row, and its function threw an error. It does not run
  again until it becomes stale, and every row that reads it is stuck;
- `REMOVED`: it left the catalog, because nothing held it and no row read it.
"""
@enum State::UInt8 MISSING STALE CURRENT FAILED REMOVED

"""
    Touched()

The rows whose cells the workspace must read again, each once, in a list with a flag for each row,
as a column: `push!` adds a row that is not in the list, `pop!` takes the last one.
"""
struct Touched
    rows::Vector{ComputationKey}
    flags::Vector{Bool}
    Touched() = new(ComputationKey[], Bool[])
end
function Base.push!(touched::Touched, row::ComputationKey)
    length(touched.flags) < row.index && append!(touched.flags, falses(max(row.index, 2length(touched.flags)) - length(touched.flags)))
    touched.flags[row.index] && return touched
    touched.flags[row.index] = true
    push!(touched.rows, row)
    return touched
end
function Base.pop!(touched::Touched)::ComputationKey
    row = pop!(touched.rows)
    touched.flags[row.index] = false
    return row
end
Base.length(touched::Touched) = length(touched.rows)
Base.isempty(touched::Touched) = isempty(touched.rows)

# TODO: each row has two vectors, its inputs and its readers, and each of its inputs an entry of
# `edges`. Keep them in flat vectors when a workspace with millions of items needs it.
"""
    Catalog(key, call)

The table of the computations of one workspace, with one row for each. `key(computation)` gives the
[`ComputationKey`](@ref) of each new row, a key that no row of the catalog had: [`add!`](@ref) calls
it with the computation after it replaced the computations among its arguments with their keys.
`call(item)` gives the `ComputationKey` of the computation that returned the value with the
[`ItemKey`](@ref) `item`. The bookkeeper and the other tasks of the workspace share the catalog:
every function reads and changes the fields inside `@lock catalog.lock`, except `findfirst`, which
takes no lock.
"""
mutable struct Catalog
    const lock::ReentrantLock
    ## Notified at every change: for the bookkeeper, which waits for rows that can run.
    const changed::Base.Event
    const key::Function
    const call::Function
    ## One column for each fact of a row, at the index of its key; a position that no row has is
    ## `REMOVED`. Each row has its computation; its inputs, each once and in no order, the rows
    ## among its arguments and those that `connect!` gave it; the rows that read it; its state,
    ## whether a job runs for it and its number of `changes`; how many of its inputs are not
    ## current, and how many failed or are stuck; the priority given with `want!`, the highest
    ## priority it inherited from a want of a reader, and the priority of a request that waits for
    ## its result (see `request!`); its holds; the priority at which it waits in the queue, or 0;
    ## and the revision and the type of its result (see `finish!`).
    const computation::Vector{Computation}
    const inputs::Vector{Vector{ComputationKey}}
    const readers::Vector{Vector{ComputationKey}}
    const state::Vector{State}
    const running::Vector{Bool}
    const changes::Vector{UInt32}
    const waiting::Vector{Int32}
    const blocked::Vector{Int32}
    const priority::Vector{Int}
    const inherited::Vector{Int}
    const requested::Vector{Int}
    const holds::Vector{Int32}
    const rank::Vector{Int}
    const revision::Vector{UInt64}
    const type::Vector{Type}
    ## The row of each computation, after `add!` instanced it, or the rows that have it in the order
    ## they took it, when `replace!` gave one computation to several rows. `findfirst` reads it
    ## under `index_lock` alone, so that it never waits for a change of the catalog.
    const row_of::Dict{Computation,Union{ComputationKey,Vector{ComputationKey}}}
    const index_lock::ReentrantLock
    ## For each row and each of its inputs: the place of the input among the inputs of the row, the
    ## place of the row among the readers of the input, and how many times the row reads the input.
    const edges::Dict{Tuple{ComputationKey,ComputationKey},@NamedTuple{input::Int32, reader::Int32, uses::Int32}}
    ## The rows that can run, by priority, in the order they became able to run; the priorities
    ## that have a bucket, highest first; and the number of rows in the queue. A row whose priority
    ## changed stays in the bucket of its old priority, and `take!` skips it there.
    const queue::Dict{Int,Vector{ComputationKey}}
    const ranks::Vector{Int}
    queued::Int
    ## The rows that lost their result or were removed since the last `lost!`.
    const lost::Vector{ComputationKey}
    ## For each `ItemKey`, the number of times that the computations of the rows take it among their
    ## arguments; and the keys whose number fell to 0 since the last `unused!`.
    const uses::Vector{Int32}
    const unused::Vector{ItemKey}
    ## The rows that are new, or whose computation, state, priority, job or the state of an input
    ## changed, until the workspace reads them for the cells of its rows (see `keep!`).
    const touched::Touched
    ## The number of rows in each state, by the type of their function.
    const counts::IdDict{Type,Vector{Int}}
    ## Set by `close`: the bookkeeper stops.
    closed::Bool
end

Catalog(key::Function, call::Function) = (lock = ReentrantLock(); Catalog(lock, Base.Event(true), key, call,
    Computation[], Vector{ComputationKey}[], Vector{ComputationKey}[], State[], Bool[], UInt32[], Int32[], Int32[],
    Int[], Int[], Int[], Int32[], Int[], UInt64[], Type[], Dict{Computation,Union{ComputationKey,Vector{ComputationKey}}}(), ReentrantLock(),
    Dict{Tuple{ComputationKey,ComputationKey},@NamedTuple{input::Int32, reader::Int32, uses::Int32}}(),
    Dict{Int,Vector{ComputationKey}}(), Int[], 0, ComputationKey[], Int32[], ItemKey[], Touched(),
    IdDict{Type,Vector{Int}}(), false))

function Base.show(io::IO, catalog::Catalog)
    rows = @lock catalog.index_lock sum(x -> x isa ComputationKey ? 1 : length(x), values(catalog.row_of); init=0)
    print(io, "Catalog(", rows, " rows)")
end

"""
    count(catalog, F, state) -> Int

The number of rows in `state` whose function has type `F`, such as `typeof(process)`: the progress
of one kind of work.
"""
Base.count(catalog::Catalog, F::Type, state::State)::Int =
    @lock catalog.lock get(catalog.counts, F, zeros(Int, 5))[Int(state) + 1]

# Add 1 to the number of rows in the state of a row (`change` 1), or subtract 1 before its state
# changes (`change` -1).
function tally!(catalog::Catalog, i::Integer, change::Int)::Nothing
    get!(() -> zeros(Int, 5), catalog.counts, typeof(catalog.computation[i].f))[Int(catalog.state[i]) + 1] += change
    return nothing
end

# ## The facts of a row
#
# These functions give the facts of one row. `getindex` and `in` lock the catalog themselves; call
# the others inside `@lock catalog.lock`. The bookkeeper can change a row at any time, so read the facts
# that belong together under one lock, as
# `@lock catalog.lock (state(catalog, row), stuck(catalog, row))`.

"""
    catalog[row] -> Computation

The computation of `row`. Each argument that was a computation is the [`ComputationKey`](@ref) of
its row.
"""
Base.getindex(catalog::Catalog, row::ComputationKey)::Computation = @lock catalog.lock catalog.computation[row.index]

"""
    row in catalog -> Bool

Whether `row` is in the catalog: a row has its position, and it was not removed.
"""
Base.in(row::ComputationKey, catalog::Catalog)::Bool =
    @lock catalog.lock checkbounds(Bool, catalog.state, row.index) && catalog.state[row.index] != REMOVED

"""
    state(catalog, row) -> State

The state of `row`; see [`State`](@ref). Call it inside `@lock catalog.lock`.
"""
state(catalog::Catalog, row::ComputationKey)::State = catalog.state[row.index]

"""
    changes(catalog, row) -> UInt32

The number of changes of `row`: it rises when the code, an input, a file that it reads or the
computation of `row` changes, or when `row` is removed. A job of the row keeps the number from its
start; see [`keepable`](@ref). Call it inside `@lock catalog.lock`.
"""
changes(catalog::Catalog, row::ComputationKey)::UInt32 = catalog.changes[row.index]

"""
    inputs(catalog, row) -> Vector{ComputationKey}
    readers(catalog, row) -> Vector{ComputationKey}

The rows that `row` reads, each once, and the rows that read it. Call them inside
`@lock catalog.lock`.
"""
inputs(catalog::Catalog, row::ComputationKey)::Vector{ComputationKey} = catalog.inputs[row.index]
readers(catalog::Catalog, row::ComputationKey)::Vector{ComputationKey} = catalog.readers[row.index]

"""
    reads(catalog, row, other) -> Bool

Whether `row` reads `other`, directly or through other rows: then `other` must not read `row`,
which would make a cycle. Call it inside `@lock catalog.lock`.
"""
function reads(catalog::Catalog, row::ComputationKey, other::ComputationKey)::Bool
    seen, next = Set{ComputationKey}(), ComputationKey[row]
    while !isempty(next)
        at = pop!(next)
        at == other && return true
        at in seen || (push!(seen, at); append!(next, inputs(catalog, at)))
    end
    return false
end

"""
    running(catalog, row) -> Bool

Whether a job runs for `row` now. Call it inside `@lock catalog.lock`.
"""
running(catalog::Catalog, row::ComputationKey)::Bool = catalog.running[row.index]

"""
    wanted(catalog, row) -> Bool

Whether something wants or requests `row`: its [`priority`](@ref) is above 0. Call it inside
`@lock catalog.lock`.
"""
wanted(catalog::Catalog, row::ComputationKey)::Bool = priority(catalog, row) > 0

"""
    stuck(catalog, row) -> Bool

Whether `row` is stuck: it failed, or it reads a row that failed, directly or through other rows.
Call it inside `@lock catalog.lock`.
"""
stuck(catalog::Catalog, row::ComputationKey)::Bool = stuck(catalog, row.index)
stuck(catalog::Catalog, i::Integer)::Bool = catalog.state[i] == FAILED || catalog.blocked[i] > 0

"""
    revision(catalog, row) -> UInt64
    result_type(catalog, row) -> Type

The revision and the type of the result of `row`, as [`finish!`](@ref) or [`restore!`](@ref) gave
them: `0` and `Nothing` for a row that never had a result. A stale or failed row keeps the revision
and the type of its last result. Call them inside `@lock catalog.lock`.
"""
revision(catalog::Catalog, row::ComputationKey)::UInt64 = catalog.revision[row.index]
result_type(catalog::Catalog, row::ComputationKey)::Type = catalog.type[row.index]

"""
    priority(catalog, row) -> Int

The priority of `row`: the one [`want!`](@ref) gave it, the highest that it inherited from a
reader, or the one of a [`request!`](@ref), whichever is highest. A row with priority 0 does not
run. Call it inside `@lock catalog.lock`.
"""
priority(catalog::Catalog, row::ComputationKey)::Int = priority(catalog, row.index)
priority(catalog::Catalog, i::Integer)::Int = max(catalog.priority[i], catalog.inherited[i], catalog.requested[i])

# ## Instancing
#
# `add!` gives each computation one row, after it *instances* the computation: each computation
# among its arguments is added as a row first, and replaced by the `ComputationKey` of that row.
# `findfirst` finds the row of the instanced computation, so two equal computations find the same
# row.
#
# `input_keys(catalog, argument)` finds the inputs among the arguments, and
# `argument(catalog, argument, add)` instances one argument. Both look inside tuples and vectors.
# When an argument of your own type contains computations, define a method of each function for
# it, as the workspace does for a selection:
#
# ```julia
# Catalogs.input_keys(catalog::Catalog, x::MyArgument) = Catalogs.input_keys(catalog, x.items)
# Catalogs.argument(catalog::Catalog, x::MyArgument, add::Bool) =
#     MyArgument(Catalogs.argument(catalog, x.items, add))
# ```
#
# Without these methods, the computations inside the argument are not inputs, and the row does not
# become stale when they change.

"""
    input_keys(catalog, argument)

The keys of the rows whose results `argument` stands for, among the arguments of a computation, as
a vector or a tuple: the row of a `ComputationKey`, and the row that returned the value of an
`ItemKey`. `input_keys` skips a vector whose element type is concrete and cannot contain keys, such
as a `Vector{Float64}`.
"""
input_keys(::Catalog, value::ComputationKey) = (value,)
input_keys(catalog::Catalog, value::ItemKey) = (catalog.call(value)::ComputationKey,)
input_keys(catalog::Catalog, values::Tuple) = foldl((keys, x) -> append!(keys, input_keys(catalog, x)), values; init=ComputationKey[])
function input_keys(catalog::Catalog, values::AbstractVector{T}) where {T}
    T === ComputationKey && return values
    isconcretetype(T) && !(T <: Union{ComputationKey,ItemKey,Tuple,AbstractVector}) && return ()
    return foldl((keys, x) -> append!(keys, input_keys(catalog, x)), values; init=ComputationKey[])
end
input_keys(::Catalog, _) = ()

# `value` with each computation among its arguments replaced by its key. With `add`, the
# computations that the catalog does not have are added; without, they become `NOWHERE`.
instanced(catalog::Catalog, value::Computation; add::Bool) =
    Computation(value.f, argument(catalog, value.args, add), value.settings)
argument(catalog::Catalog, value::Computation, add::Bool) =
    add ? add!(catalog, value) : something(findfirst(isequal(value), catalog), NOWHERE)
argument(catalog::Catalog, values::Tuple, add::Bool) = map(x -> argument(catalog, x, add), values)
function argument(catalog::Catalog, values::AbstractVector{T}, add::Bool) where {T}
    isconcretetype(T) && !(T <: Union{Computation,Tuple,AbstractVector}) && return values
    return map(x -> argument(catalog, x, add), values)
end
argument(_, value, _) = value

# Add `change` to the uses of each `ItemKey` among the arguments `value`, looking inside tuples and
# vectors as `input_keys` does.
function uses!(catalog::Catalog, value::ItemKey, change::Int)::Nothing
    length(catalog.uses) < value.index && append!(catalog.uses, zeros(Int32, value.index - length(catalog.uses)))
    (catalog.uses[value.index] += change) == 0 && push!(catalog.unused, value)
    return nothing
end
uses!(catalog::Catalog, values::Tuple, change::Int) = foreach(x -> uses!(catalog, x, change), values)
function uses!(catalog::Catalog, values::AbstractVector{T}, change::Int) where {T}
    isconcretetype(T) && !(T <: Union{ItemKey,Tuple,AbstractVector}) && return nothing
    return foreach(x -> uses!(catalog, x, change), values)
end
uses!(_, _, _) = nothing

"""
    NOWHERE

The key of no computation, `ComputationKey(0)`.
"""
const NOWHERE = ComputationKey(0)

"""
    findfirst(isequal(computation), catalog) -> Union{ComputationKey,Nothing}

The key of the row of `computation`, or `nothing` when the catalog does not have it. `findfirst` leaves the
catalog as it is, and never waits for the lock of the catalog.
"""
function Base.findfirst(equal::Base.Fix2{typeof(isequal),<:Computation}, catalog::Catalog)
    value = instanced(catalog, equal.x; add=false)
    found = @lock catalog.index_lock get(catalog.row_of, value, nothing)
    return found isa Vector ? first(found) : found
end

# Make `row` one of the rows of the computation `value` in `row_of`, or no longer one.
function index!(catalog::Catalog, value::Computation, row::ComputationKey)::Nothing
    @lock catalog.index_lock begin
        found = get(catalog.row_of, value, nothing)
        catalog.row_of[value] = found === nothing ? row : [found; row]
    end
    return nothing
end

function unindex!(catalog::Catalog, value::Computation, row::ComputationKey)::Nothing
    @lock catalog.index_lock begin
        found = catalog.row_of[value]
        rows = found isa ComputationKey ? ComputationKey[] : filter(!=(row), found)
        isempty(rows) ? delete!(catalog.row_of, value) : (catalog.row_of[value] = length(rows) == 1 ? only(rows) : rows)
    end
    return nothing
end

# The inputs and the readers of each position that no row ever had; never changed.
const NO_KEYS = ComputationKey[]

"""
    add!(catalog, computation) -> ComputationKey

The key of the row of `computation`, which `add!` adds when the catalog does not have it, together
with each computation among its arguments that the catalog does not have. The `key` of the catalog
gives the key of each new row. A new row is `MISSING`, and nothing wants or holds it. A row is removed
only when it loses its last hold or its last reader (see [`hold!`](@ref)), so a row that is never
held and never read stays. `add!` throws an error when an input of the computation was removed.
"""
function add!(catalog::Catalog, value::Computation)::ComputationKey
    @lock catalog.lock begin
        row = findfirst(isequal(value), catalog)
        row === nothing || return row
        ## The catalog does not have the computation, nor will it after the inputs are added.
        value = instanced(catalog, value; add=true)
        any(input -> catalog.state[input.index] == REMOVED, input_keys(catalog, value.args)) &&
            error("An input of the computation was removed from the workspace")
        row = ComputationKey(catalog.key(value))
        i = row.index
        if length(catalog.state) < i
            ## Each column grows to the same length; a new position has no row.
            n = max(i, 2length(catalog.state))
            append!(catalog.computation, Iterators.repeated(Computation(nothing), n - length(catalog.computation)))
            append!(catalog.inputs, Iterators.repeated(NO_KEYS, n - length(catalog.inputs)))
            append!(catalog.readers, Iterators.repeated(NO_KEYS, n - length(catalog.readers)))
            append!(catalog.state, Iterators.repeated(REMOVED, n - length(catalog.state)))
            append!(catalog.type, Iterators.repeated(Nothing, n - length(catalog.type)))
            for column in (catalog.running, catalog.changes, catalog.waiting, catalog.blocked, catalog.priority,
                    catalog.inherited, catalog.requested, catalog.holds, catalog.rank, catalog.revision)
                append!(column, zeros(eltype(column), n - length(column)))
            end
        end
        ## A position that a removed row had takes a new row; its number of changes keeps rising.
        catalog.computation[i], catalog.state[i], catalog.running[i] = value, MISSING, false
        catalog.inputs[i] === NO_KEYS ? (catalog.inputs[i] = ComputationKey[]) : empty!(catalog.inputs[i])
        catalog.readers[i] === NO_KEYS ? (catalog.readers[i] = ComputationKey[]) : empty!(catalog.readers[i])
        catalog.waiting[i] = catalog.blocked[i] = catalog.holds[i] = 0
        catalog.priority[i] = catalog.inherited[i] = catalog.requested[i] = catalog.rank[i] = 0
        catalog.revision[i], catalog.type[i] = 0, Nothing
        tally!(catalog, i, 1)
        push!(catalog.touched, row)
        index!(catalog, value, row)
        uses!(catalog, value.args, 1)
        foreach(input -> connect!(catalog, row, input), input_keys(catalog, value.args))
        return row
    end
end

"""
    replace!(catalog, row, computation) -> ComputationKey

Make `row` compute `computation` from now on. The row and its readers become stale; its holds,
its priority, its readers and the inputs that [`connect!`](@ref) gave it stay. The workspace uses it
when the source item that a row reads changed, or when a `process` takes its value from another
row: its readers keep reading the same row.
"""
function Base.replace!(catalog::Catalog, row::ComputationKey, value::Computation)::ComputationKey
    @lock catalog.lock begin
        value = instanced(catalog, value; add=true)
        i = row.index
        before = input_keys(catalog, catalog.computation[i].args)
        unindex!(catalog, catalog.computation[i], row)
        index!(catalog, value, row)
        ## A value among both computations keeps its uses above 0.
        uses!(catalog, value.args, 1)
        uses!(catalog, catalog.computation[i].args, -1)
        tally!(catalog, i, -1)
        catalog.computation[i] = value
        tally!(catalog, i, 1)
        push!(catalog.touched, row)
        ## The rows among the new arguments are connected first, so that a row among both stays.
        foreach(input -> connect!(catalog, row, input), input_keys(catalog, value.args))
        foreach(input -> disconnect!(catalog, row, input), before)
        invalidate!(catalog, row, true)
        return row
    end
end

"""
    connect!(catalog, row, input)
    disconnect!(catalog, row, input)

Give `row` one more input, or one less: `add!` connects the rows among the arguments of a
computation, and the workspace connects the row of a group to the rows of the values of its
members. A row that is connected to an input more than once reads it until it is disconnected as
many times. Both make `row` stale, and `connect!` passes on the priority and the request of `row`
to `input`. Apart from making `row` stale, each takes the same time whatever the number of inputs
and readers. `disconnect!`
removes `input` when it is left with no hold and no reader.
"""
function connect!(catalog::Catalog, row::ComputationKey, input::ComputationKey)::Nothing
    @lock catalog.lock begin
        i, j = row.index, input.index
        edge = get(catalog.edges, (row, input), nothing)
        if edge === nothing
            push!(catalog.inputs[i], input)
            push!(catalog.readers[j], row)
            catalog.edges[(row, input)] = (input=length(catalog.inputs[i]), reader=length(catalog.readers[j]), uses=1)
            catalog.waiting[i] += catalog.state[j] != CURRENT
            stuck(catalog, j) && block!(catalog, row, 1)
        else
            catalog.edges[(row, input)] = (; edge..., uses=edge.uses + 1)
        end
        inherit!(catalog, input, max(catalog.priority[i], catalog.inherited[i]))
        request!(catalog, input, catalog.requested[i])
        invalidate!(catalog, row, true)
    end
    return nothing
end

function disconnect!(catalog::Catalog, row::ComputationKey, input::ComputationKey)::Nothing
    @lock catalog.lock begin
        edge = catalog.edges[(row, input)]
        edge.uses > 1 ? (catalog.edges[(row, input)] = (; edge..., uses=edge.uses - 1)) : unlink!(catalog, row, input)
        invalidate!(catalog, row, true)
        remove_unheld!(catalog, input)
    end
    return nothing
end

# Take `input` from the inputs of `row`, and `row` from the readers of `input`: the last element of
# each vector takes the place of the one that leaves.
function unlink!(catalog::Catalog, row::ComputationKey, input::ComputationKey)::Nothing
    edge = pop!(catalog.edges, (row, input))
    i, j = row.index, input.index
    moved = pop!(catalog.inputs[i])
    moved == input || (catalog.inputs[i][edge.input] = moved;
        catalog.edges[(row, moved)] = (; catalog.edges[(row, moved)]..., input=edge.input))
    moved = pop!(catalog.readers[j])
    moved == row || (catalog.readers[j][edge.reader] = moved;
        catalog.edges[(moved, input)] = (; catalog.edges[(moved, input)]..., reader=edge.reader))
    catalog.waiting[i] -= catalog.state[j] != CURRENT
    stuck(catalog, j) && block!(catalog, row, -1)
    return nothing
end

# ## Holding and removing rows

"""
    hold!(catalog, row)
    release!(catalog, row)

Hold `row` so that it stays, or let go of one hold; call `release!` once for each `hold!`. A row is
removed when it loses its last hold while no row reads it, or its last reader while it has no hold.
Each input of a removed row that is then left with no hold and no reader is removed too.
"""
hold!(catalog::Catalog, row::ComputationKey)::Nothing = @lock catalog.lock (catalog.holds[row.index] += 1; nothing)

function release!(catalog::Catalog, row::ComputationKey)::Nothing
    @lock catalog.lock (catalog.holds[row.index] -= 1; remove_unheld!(catalog, row))
    return nothing
end

# Remove a row that has no hold and no reader, and then each of its inputs that is left with neither.
function remove_unheld!(catalog::Catalog, row::ComputationKey)::Nothing
    i = row.index
    (catalog.state[i] == REMOVED || catalog.holds[i] > 0 || !isempty(catalog.readers[i])) && return nothing
    push!(catalog.lost, row)
    before = copy(catalog.inputs[i])
    foreach(input -> unlink!(catalog, row, input), before)
    unindex!(catalog, catalog.computation[i], row)
    uses!(catalog, catalog.computation[i].args, -1)
    catalog.rank[i] == 0 || (catalog.rank[i] = 0; catalog.queued -= 1)
    tally!(catalog, i, -1)
    catalog.state[i] = REMOVED
    catalog.changes[i] += 1
    foreach(input -> remove_unheld!(catalog, input), before)
    notify(catalog.changed)
    return nothing
end

# ## Priority

# TODO: an input keeps what it inherited after its reader is lowered, replaced or removed. The
# workspace lowers only source rows, which read no rows.
"""
    want!(catalog, row, priority)

Give `row` this priority until the next `want!` of `row`: the higher the priority, the sooner it
runs, and 0 means that nothing wants it. The workspace has a constant for each priority, such as
`BACKGROUND_ITEM` for the `process` of an item in the background. Each row that `row` reads,
directly or through other rows, inherits the priority when it has a lower one.
"""
function want!(catalog::Catalog, row::ComputationKey, priority::Int)::Nothing
    @lock catalog.lock begin
        i = row.index
        catalog.priority[i] = priority
        push!(catalog.touched, row)
        queue!(catalog, row)
        foreach(input -> inherit!(catalog, input, priority), catalog.inputs[i])
    end
    return nothing
end

# Give a row, and the rows that it reads, at least `priority` as their inherited priority.
function inherit!(catalog::Catalog, row::ComputationKey, priority::Int)::Nothing
    i = row.index
    catalog.inherited[i] >= priority && return nothing
    catalog.inherited[i] = priority
    push!(catalog.touched, row)
    queue!(catalog, row)
    foreach(input -> inherit!(catalog, input, priority), catalog.inputs[i])
    return nothing
end

"""
    request!(catalog, row, priority)

Ask for the result of `row`: until the row is current or failed, it has at least this priority,
and so does each row that it reads, directly or through other rows, until that row is current or
failed. A row that is current or failed does not change. A row that reads a failed row keeps its
request, and runs once the failed row is current again. When a row becomes stale while the request
of a reader waits, it gets that request. The workspace requests what a window shows and what a
script reads with `VIEWED_ITEM`.
"""
function request!(catalog::Catalog, row::ComputationKey, priority::Int)::Nothing
    @lock catalog.lock begin
        i = row.index
        (catalog.state[i] in (MISSING, STALE) && catalog.requested[i] < priority) || return nothing
        catalog.requested[i] = priority
        push!(catalog.touched, row)
        queue!(catalog, row)
        foreach(input -> request!(catalog, input, priority), catalog.inputs[i])
    end
    return nothing
end

# ## Stale rows

"""
    invalidate!(catalog, row)

Make `row` stale, and every row that reads it, directly or through other rows. The workspace calls
it when the code of the function of `row` changed, or when something that `row` reads outside the
catalog, such as a file, changed. A job that runs for one of these rows can finish, but `finish!`
drops its result, and the row runs again.
"""
invalidate!(catalog::Catalog, row::ComputationKey)::Nothing = @lock catalog.lock invalidate!(catalog, row, true)

# `outside` is true for the row whose code or outside input changed. A reader that is missing or
# stale and has no job made its own readers stale already, so `invalidate!` goes no further from it.
function invalidate!(catalog::Catalog, row::ComputationKey, outside::Bool)::Nothing
    i = row.index
    had = catalog.state[i] in (CURRENT, FAILED)
    (had || catalog.running[i] || outside) || return nothing
    catalog.state[i] == REMOVED && return nothing
    catalog.changes[i] += 1
    ## The readers of a row without a result have none either, and passed their requests on to it.
    if had
        push!(catalog.lost, row)
        set!(catalog, row, STALE)
        foreach(reader -> invalidate!(catalog, reader, false), catalog.readers[i])
        ## A reader whose request waits needs this row again.
        request!(catalog, row, maximum(reader -> catalog.requested[reader.index], catalog.readers[i]; init=0))
    end
    queue!(catalog, row)
    return nothing
end

# Change the state of a row, and update in each reader the counts of its inputs that are not
# current and that are stuck.
function set!(catalog::Catalog, row::ComputationKey, state::State)::Nothing
    i = row.index
    was_current, was_stuck = catalog.state[i] == CURRENT, stuck(catalog, i)
    tally!(catalog, i, -1)
    catalog.state[i] = state
    push!(catalog.touched, row)
    ## A request ends with a result.
    state in (CURRENT, FAILED) && (catalog.requested[i] = 0)
    tally!(catalog, i, 1)
    for reader in catalog.readers[i]
        j = reader.index
        push!(catalog.touched, reader)
        catalog.waiting[j] += was_current - (state == CURRENT)
        catalog.waiting[j] == 0 && queue!(catalog, reader)
    end
    stuck(catalog, i) == was_stuck || foreach(reader -> block!(catalog, reader, stuck(catalog, i) ? 1 : -1), catalog.readers[i])
    notify(catalog.changed)
    return nothing
end

# Count one more (`change` 1) or one less (`change` -1) stuck input of a row, and pass on to its
# readers a change of whether the row itself is stuck.
function block!(catalog::Catalog, row::ComputationKey, change::Int)::Nothing
    i = row.index
    was_stuck = stuck(catalog, i)
    catalog.blocked[i] += change
    push!(catalog.touched, row)
    stuck(catalog, i) == was_stuck || foreach(reader -> block!(catalog, reader, stuck(catalog, i) ? 1 : -1), catalog.readers[i])
    return nothing
end

# Whether a job can start for a row: it is missing or stale, no job runs for it, and its inputs are
# current, whatever its priority.
startable(catalog::Catalog, i::Integer)::Bool = catalog.state[i] in (MISSING, STALE) && !catalog.running[i] && catalog.waiting[i] == 0

# Put a row that can run and is wanted in the queue, at its priority. A row in the queue at another
# priority goes in again; `take!` skips its old place.
function queue!(catalog::Catalog, row::ComputationKey)::Nothing
    i = row.index
    rank = priority(catalog, i)
    (rank > 0 && startable(catalog, i)) || return nothing
    catalog.rank[i] == rank && return nothing
    catalog.rank[i] == 0 && (catalog.queued += 1)
    catalog.rank[i] = rank
    bucket = get(catalog.queue, rank, nothing)
    if bucket === nothing
        bucket = catalog.queue[rank] = ComputationKey[]
        insert!(catalog.ranks, searchsortedfirst(catalog.ranks, rank; rev=true), rank)
    end
    push!(bucket, row)
    notify(catalog.changed)
    return nothing
end

# ## Jobs
#
# The bookkeeper starts the job of a row with `take!`, which gives `nothing` when no row can run,
# and waits for `catalog.changed` until a row may be able to run. A worker computes the result, and
# the bookkeeper ends the job with `finish!`:
#
# ```julia
# job = take!(catalog)                 # under `@lock catalog.lock`
# ...                                  # a worker calls `catalog[job.row]` with the results of its inputs
# finish!(catalog, job; revision, type=typeof(result))   # `false`: the row changed meanwhile
# finish!(catalog, job; failed=true)   # when the function threw
# ```
#
# The workspace computes `revision` before the function runs; [`Bookkeeper.jl`](Workspace/Bookkeeper.md)
# shows the bookkeeper and the workers.

"""
    Job

One row to compute, with the number of [`changes`](@ref) of the row when the job started.
"""
struct Job
    row::ComputationKey
    changes::UInt32
end

"""
    take!(catalog) -> Union{Job,Nothing}

Start the job of the row with the highest priority that can run: it is wanted, it is missing or
stale and no job runs for it, and its inputs are current. Rows of one priority start in the order
they became able to run. `take!` does not wait: it gives `nothing` when no row can run.
"""
function Base.take!(catalog::Catalog)::Union{Job,Nothing}
    @lock catalog.lock for rank in catalog.ranks
        bucket = catalog.queue[rank]
        while !isempty(bucket)
            row = popfirst!(bucket)
            i = row.index
            catalog.rank[i] == rank || continue
            catalog.rank[i] = 0
            catalog.queued -= 1
            startable(catalog, i) || continue
            catalog.running[i] = true
            push!(catalog.touched, row)
            notify(catalog.changed)
            return Job(row, catalog.changes[i])
        end
    end
    return nothing
end

"""
    keepable(catalog, job) -> Bool

Whether the result of `job` can still be kept: its row is in the catalog, and its number of
[`changes`](@ref) did not rise since the job started, as it does when its code or an input changes.
"""
keepable(catalog::Catalog, job::Job)::Bool = @lock catalog.lock (
    catalog.state[job.row.index] != REMOVED && catalog.changes[job.row.index] == job.changes)

"""
    finish!(catalog, job; revision, type) -> Bool
    finish!(catalog, job; failed=true) -> Bool

End `job`. Its row becomes current, with the `revision` and the `type` of its result, or failed;
then `finish!` gives `true`. The workspace computes the revision before the job runs, and gives the
revision of the last result of the row instead when the new result is `isequal` to it (see
[`Evaluate.jl`](Workspace/Evaluate.md)); it chooses the store of the result by its type. When the
result is not [`keepable`](@ref), the row does not change, `finish!` gives `false`, and the row runs
again when it can.
"""
function finish!(catalog::Catalog, job::Job; failed::Bool=false, revision::UInt64=UInt64(0), type::Type=Nothing)::Bool
    @lock catalog.lock begin
        i = job.row.index
        catalog.running[i] = false
        push!(catalog.touched, job.row)
        if !keepable(catalog, job)
            queue!(catalog, job.row)
            notify(catalog.changed)
            return false
        end
        failed || (catalog.revision[i] = revision; catalog.type[i] = type)
        set!(catalog, job.row, failed ? FAILED : CURRENT)
        return true
    end
end

"""
    restore!(catalog, row; revision, type) -> Bool
    restore!(catalog, row; failed=true) -> Bool

Give `row` a result that the cache saved, with the `revision` and the `type` of that result, without
a job: the row becomes current or failed. Gives `false`, and changes nothing, when an input is not
current or the row is not missing or stale. The workspace restores the rows of a source item first,
then the rows that read them.
"""
function restore!(catalog::Catalog, row::ComputationKey; failed::Bool=false, revision::UInt64=UInt64(0), type::Type=Nothing)::Bool
    @lock catalog.lock begin
        i = row.index
        (catalog.waiting[i] == 0 && catalog.state[i] in (MISSING, STALE) && !catalog.running[i]) || return false
        failed || (catalog.revision[i] = revision; catalog.type[i] = type)
        set!(catalog, row, failed ? FAILED : CURRENT)
        return true
    end
end

"""
    close(catalog)

Close the catalog: the task that waits for `catalog.changed`, the bookkeeper, wakes up and sees
`catalog.closed`.
"""
Base.close(catalog::Catalog)::Nothing = @lock catalog.lock (catalog.closed = true; notify(catalog.changed); nothing)

"""
    lost!(catalog) -> Vector{ComputationKey}

Return and clear the list of the rows that lost their result or were removed since the last call;
a row can appear more than once. The workspace calls it after each change that can make rows lose
their result or be removed, and then forgets the results and errors that it keeps for those rows.

"""
lost!(catalog::Catalog)::Vector{ComputationKey} = @lock catalog.lock (lost = copy(catalog.lost); empty!(catalog.lost); lost)

"""
    unused!(catalog) -> Vector{ItemKey}

Return and clear the list of the values that no row takes among the arguments of its computation
any more, since the last call; a value can appear more than once, and a row may take it again
meanwhile, which [`uses`](@ref) shows. The workspace calls it after `lost!`.
"""
unused!(catalog::Catalog)::Vector{ItemKey} = @lock catalog.lock (unused = copy(catalog.unused); empty!(catalog.unused); unused)

"""
    uses(catalog, item) -> Int

The number of times that the computations of the rows take the value with the [`ItemKey`](@ref)
`item` among their arguments. Call it inside `@lock catalog.lock`.
"""
uses(catalog::Catalog, item::ItemKey)::Int = get(catalog.uses, item.index, 0)

"""
    queued(catalog) -> Int

The number of rows that wait for a worker.
"""
queued(catalog::Catalog)::Int = @lock catalog.lock catalog.queued

end
