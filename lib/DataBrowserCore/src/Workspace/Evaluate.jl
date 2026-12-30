# A computation, `Computation(f, args...; settings...)`, is a function call before it runs: reading
# one source item, the `process` of one item, or a function of your own, such as a fit. The workspace
# keeps each computation in its tables ([`Tables.jl`](Tables.md)), with its state: missing, stale,
# computed or errored. The pipeline adds a computation for each call of the project's code
# ([`Pipeline.jl`](Pipeline.md)), and scripts and windows add the others with `evaluate`:
#
# | Call                                | Gives                                  | Waits | Keeps in the workspace              |
# |:------------------------------------|:---------------------------------------|:------|:------------------------------------|
# | `materialize_items(workspace, ids)` | the latest version of each value       | yes   | nothing new                         |
# | `evaluate(workspace, computation)`  | the result of a computation            | yes   | the computation, until it closes    |
# | `workspace[id] = view(item, i...)`  | the item `id`, a part of `item`        | no    | its computation, until `delete!`    |
#
# ## Revisions
#
# Before a computation runs, the workspace computes its *revision*, a hash of the name and the code
# revision of its function, of the revisions of the results of its inputs, and of its other arguments
# and settings: the same revision means the same result, even in another session. A source item
# contributes its id and its fingerprint, such as the modification time of a file; a source item
# without a fingerprint gives a new revision each time, so that it is always read again.
#
# The result gets this revision, unless the computation had a result before and the new one is
# `isequal` to it: then it keeps the revision of its last result. Each value that a computation of
# the pipeline gives has a revision of its own, a hash of its id and the revision of the result, which
# the `process` of the value uses as the revision of its input, and under which the store of its type
# keeps it. A computation that is stale computes its revision before it runs, and when it is the
# revision of its last run, it becomes computed, or errored, again without running: when an edit of a
# `process` method changes nothing in what it returns, the computations that read its values do not
# run again.
#
# The code that describes the values of a computation, the `label`, `id`, `members`, `metadata` and
# `eager` methods of their types, has a revision too: when only that code changes, the computation
# takes its values from their stores and describes them again, without calling its function.
#
# ## Results
#
# A store keeps each value under its revision. The same revision means the same value, in any
# workspace and session: workspaces can share a store, and a store can keep its values from one
# session to the next. `storage(project, T, folder)` chooses the store for values of type `T`: items, or any
# other Julia value. By default, a type has no store: its values go to the cache of the workspace,
# where they stay while something still has to take them (see [`Consumers.jl`](Consumers.md)), and the
# computation runs again when something needs its value later. A project made with
# DataBrowserRecipes keeps what `process` gives in one `DuckDBStore`, from one session to the next. A
# project can choose another store:
#
# ```julia
# DataBrowserAPI.storage(::MyProject, ::Type{MyFit}, folder) = DuckDBStore(joinpath(folder, "fits.duckdb"))
# ```
#
# When `storage` throws, as when another Julia process has the file of a `DuckDBStore`
# open, the workspace warns and keeps the values of that type in a `MemoryCache` until it closes. A value that its
# store cannot read counts as lost. A store receives each value as the project's code returned it,
# and gives copies, so that a reader that changes its copy never changes the stored value. Four
# kinds of results never go to a store: `nothing`; a `Selection`, which holds only ids; a `SubItem`, and the results
# of `view` and `pick`, which are made again from their parent when needed.
#
# Every job takes its values from their stores. A computed computation whose store lost its value runs
# again when something needs the value (see [`recompute_unstored!`](@ref)).

# ## Revisions and code

"""
    revision(workspace, c) -> UInt64

The revision of the computation `c`, which it computes before it runs: the same revision means the
same result, even in another session.
"""
function revision(workspace::Workspace, c::ComputationKey)::UInt64
    catalog, kind = workspace.catalog, workspace.catalog.kind[c]
    code = code!(workspace, c)
    ## Types and symbols hash differently in another session; their names do not.
    seed = hash(code.revision.hash, hash(code.name))
    ## A read depends on its project too, by its name: projects that share a store keep their
    ## values apart.
    kind == READ && return hash(catalog.fingerprint[catalog.target[c]], hash(catalog.ids[catalog.target[c]], hash(project_name(workspace.project), seed)))
    if kind in (EVALUATE, ASSIGNED)
        value = catalog.computation[c]
        seed = foldl((seed, x) -> hash(argument_revision(workspace, taken(workspace, c, x)), seed), value.args; init=seed)
        return isempty(value.settings) ? seed : hash(repr(value.settings), seed)
    end
    seed = hash(catalog.value_revision[catalog.argument[c]], seed)
    kind == GROUP && return hash(catalog.group_members[c].revision, seed)
    kind == MEMBER && return hash(catalog.value_revision[catalog.group_value[c]], seed)
    return seed
end

# The revision of an argument of a computation given to `evaluate`.
argument_revision(workspace::Workspace, x::ComputationKey)::UInt64 = workspace.catalog.result[x]
argument_revision(workspace::Workspace, x::ItemKey)::UInt64 = workspace.catalog.value_revision[x]
argument_revision(workspace::Workspace, x::Union{Tuple,AbstractVector})::UInt64 = holds_values(x) ?
    foldl((seed, v) -> hash(argument_revision(workspace, v), seed), x; init=UInt64(0)) : hash(argument_id(x))
argument_revision(::Workspace, x::AbstractDataSourceItem)::UInt64 = hash(project_call(id, x), hash(repr(project_call(fingerprint, x))))
argument_revision(::Workspace, x)::UInt64 = hash(argument_id(x))

argument_type(workspace::Workspace, x::ComputationKey) = workspace.catalog.result_type[x]
argument_type(workspace::Workspace, x::ItemKey) = workspace.catalog.value_type[x]
argument_type(::Workspace, x) = typeof(x)

"""
    signature(workspace, c) -> Type

The signature of the computation `c`: its function and the types of its arguments. The computations
of the pipeline find it by their kind and the type of the value that they take, so that a
computation finds it without allocating.
"""
function signature(workspace::Workspace, c::ComputationKey)::Type
    catalog, kind = workspace.catalog, workspace.catalog.kind[c]
    if kind in (EVALUATE, ASSIGNED)
        value = catalog.computation[c]
        return catalog.signatures[(EVALUATE, c.index, Int32(0))] = Tuple{typeof(value.f),map(x -> argument_type(workspace, taken(workspace, c, x)), value.args)...}
    end
    x = catalog.target[c]
    key = code_key(workspace, c)
    return get!(catalog.signatures, key) do
        T = key[2]
        P, V = typeof(workspace.project), catalog.process_methods[T].T
        kind == READ && return Tuple{typeof(read),P,typeof(source_of(workspace, x)),is_source(catalog, x) ? Vector{AbstractDataSourceItem} : V}
        kind == PROCESS ? Tuple{typeof(process),P,V} : kind == GROUP ? Tuple{typeof(process),P,V,Members{catalog.process_methods[T].member_type}} :
            Tuple{typeof(process),P,V,Any}
    end
end

# The key of the code of the read or the process `c`: its kind, the type number of the value that it
# takes and, for a read, the id key of its source.
# TODO(typed keys): the key holds the id key of the source as an integer, as `catalog.lmdb` saves it.
function code_key(workspace::Workspace, c::ComputationKey)::Tuple{UInt8,Int32,Int32}
    catalog, kind = workspace.catalog, workspace.catalog.kind[c]
    kind == READ || return (kind, catalog.type_number[catalog.argument[c]], Int32(0))
    x = catalog.target[c]
    return (kind, type_number!(workspace, read_type(catalog, x)), catalog.owner[x].index)
end

# The code keys of the lists of `catalog.lmdb` that hold the computation `c`, for `confirm_code!`:
# the list of its code key, of the values of each type that it gives, `(DESCRIBE, type number, 0)`,
# and `FAILED_LIST` while it failed. A computation given to `evaluate` or assigned is in the list
# `(EVALUATE, 0, 0)` or `(ASSIGNED, 0, 0)`. Without `values`, the lists of the types of its values
# are left out. A removed computation is in no list. Each call fills the same vector,
# `catalog.lists`: use it before the next call.
function code_lists(catalog::Catalog, c::ComputationKey; values::Bool=true)::Vector{Tuple{UInt8,Int32,Int32}}
    lists = empty!(catalog.lists)
    state, kind = catalog.state[c], catalog.kind[c]
    state == REMOVED && return lists
    ## The code key of a read or a process, as `code_key` gives it: `tally` holds the type number
    ## that it takes (see `set_state!`).
    push!(lists, kind in (EVALUATE, ASSIGNED) ? (kind, Int32(0), Int32(0)) :
        (kind, catalog.tally[c], kind == READ ? catalog.owner[catalog.target[c]].index : Int32(0)))
    state == ERRORED && push!(lists, FAILED_LIST)
    values || return lists
    for v in values_of(catalog, c)
        key = (DESCRIBE, catalog.type_number[v], Int32(0))
        key in lists || push!(lists, key)
    end
    return lists
end

# The code that the computation `c` runs. A read or a process finds it by its key (see `code_key`).
function code!(workspace::Workspace, c::ComputationKey)::Code
    catalog, kind = workspace.catalog, workspace.catalog.kind[c]
    kind in (EVALUATE, ASSIGNED) && return code!(workspace, signature(workspace, c), catalog.computation[c].f)
    key = code_key(workspace, c)
    found = get(catalog.codes, key, nothing)
    found === nothing || return found
    found = catalog.codes[key] = code!(workspace, signature(workspace, c), kind == READ ? read : process)
    catalog.code_revisions[key] = stable_hash(found.revision.hash)
    return found
end

"""
    code!(workspace, signature, f) -> Code

The code that the computations of `signature` run, followed from the roots that
[`code_roots`](@ref) gives, with its code revision. It is computed once for each signature, and
again after a code change.
"""
code!(workspace::Workspace, signature::Type, f)::Code = get!(workspace.catalog.code, signature) do
    roots = code_roots(workspace.project, signature, f)
    code = Code(f, Base.invokelatest(function_name, f), roots, code_age(), code_revision(roots))
    warn_untracked(code, values(workspace.catalog.code))
    code
end

"""
    code_roots(project, signature, f) -> Vector

The functions, methods and types whose code runs when a function is called with the argument
types of `signature`. For `read` and `process`, these are the types of the arguments after the
project, and the methods of the project that can apply to them; the values of the members of a
group count as their type. For the signature `Tuple{typeof(label),P,T}`, which describes the values
of type `T`, these are `T` and its `label`, `id`, `members`, `metadata` and `eager` methods. Else the root is
the function. A callable object that is not a function, such as a fit, runs the methods that make
its type callable, whose parameters include the types of the functions it holds. A type, such as
`MyFit`, runs its constructors.
"""
function code_roots(project::AbstractProject, signature::Type, f)::Vector
    if f === read || f === process
        types = Any[T <: Members ? eltype(T) : T for T in fieldtypes(signature)[3:end]]
        return Any[types; collect(methods(f, Tuple{fieldtypes(signature)[2:end]...}))]
    end
    return f isa Function ? Any[f] : Any[f isa Type ? f : typeof(f); collect(methods(f))]
end
function code_roots(project::AbstractProject, ::Type{<:Tuple{typeof(label),Any,T}}, f)::Vector where {T}
    signatures = [(label, Tuple{typeof(project),T}), (label, Tuple{T}), (id, Tuple{T}), (members, Tuple{T}), (groups, Tuple{T}), (hash, Tuple{T,UInt}), (metadata, Tuple{T}),
        (eager, Tuple{typeof(project),T})]
    return Any[T; [method for (g, types) in signatures for method in methods(g, types)]]
end

# The code revision of the description of the values of the computation `c`: the `label`, `id`,
# `members`, `groups`, `hash`, `metadata` and `eager` methods of their types, which it finds by their type numbers.
description_revision(workspace::Workspace, c::ComputationKey)::UInt64 = foldl(values_of(workspace.catalog, c); init=UInt64(0)) do seed, v
    hash(describe_code!(workspace, workspace.catalog.type_number[v]).revision.hash, seed)
end

# The code that describes the values of the type with the number `T`.
function describe_code!(workspace::Workspace, T::Int32)::Code
    catalog, key = workspace.catalog, (DESCRIBE, T, Int32(0))
    found = get(catalog.codes, key, nothing)
    found === nothing || return found
    signature = get!(() -> Tuple{typeof(label),typeof(workspace.project),catalog.process_methods[T].T}, catalog.signatures, key)
    found = catalog.codes[key] = code!(workspace, signature, label)
    catalog.code_revisions[key] = stable_hash(found.revision.hash)
    return found
end

"""
    reuse_if_unchanged!(workspace, c) -> Bool

Make the computation `c`, stale or missing, which waits for no input, computed or errored again
without running, when its revision is the one of its last run, and the code that describes its
values did not change. When nothing that it reads changed, its revision is not computed again.
Return whether it did.
"""
function reuse_if_unchanged!(workspace::Workspace, c::ComputationKey)::Bool
    catalog = workspace.catalog
    (catalog.state[c] in (MISSING, STALE) && !catalog.running[c] && catalog.revision[c] != 0) || return false
    ## A computation of the pipeline keeps its values while it is stale, and one given to `evaluate`
    ## its one value.
    failed = catalog.outputs[c] < 0
    if catalog.changed[c]
        revision(workspace, c) == catalog.revision[c] || return false
        failed || catalog.kind[c] == EVALUATE || description_revision(workspace, c) == catalog.described[c] || return false
    end
    set_state!(workspace, c, failed ? ERRORED : COMPUTED)
    settle!(workspace, c, false)
    return true
end

"""
    build_job(workspace, c) -> Job

The job of the computation `c`, which starts now with its new revision: a job that only describes
its values again when its revision did not change, but the code that describes them did.
"""
function build_job(workspace::Workspace, c::ComputationKey)::Job
    catalog = workspace.catalog
    at = revision(workspace, c)
    describe = at == catalog.revision[c] && catalog.kind[c] != EVALUATE && catalog.outputs[c] >= 0
    kind = describe ? DESCRIBE : catalog.kind[c]
    previous = catalog.outputs[c] >= 0 ? Stored(workspace, c) : nothing
    return Job(workspace, c, kind, previous, at; takes=kind == PROCESS && only_consumer(workspace, c))
end

"""
    Job(workspace, c, kind, previous, revision=revision of c)

The job that runs the computation `c` with `revision`, with its arguments as a worker reads them, a
[`Stored`](@ref) for each value. A group process takes the values of its
members as a [`Members`](@ref) vector. A `process` that would be more than `MAX_VERSIONS` calls after
its `read` throws an error, which fails the computation. With `takes`, the job of a `process` takes its item out of the
cache (see [`only_consumer`](@ref)).
"""
function Job(workspace::Workspace, c::ComputationKey, kind::UInt8, previous, at::UInt64=workspace.catalog.revision[c]; takes::Bool=false)::Job
    catalog, project = workspace.catalog, workspace.project
    if catalog.kind[c] in (EVALUATE, ASSIGNED)
        value = catalog.computation[c]
        arguments = collect_arguments(value.args) do x
            found = taken(workspace, c, x)
            x isa Latest && found === NO_ITEM && error("The workspace has no value of the item \"$(x.id)\"")
            map_arguments(v -> prepare_argument(workspace, v), found)
        end
        return Job(c, kind, value.f, arguments, value.settings, previous, at, catalog.result[c])
    elseif catalog.kind[c] == READ
        arguments = Arguments(project, source_of(workspace, catalog.target[c]), read_item(workspace, catalog.target[c]))
        return Job(c, kind, read, arguments, (;), previous, at, catalog.result[c])
    end
    catalog.depth[c] > MAX_VERSIONS && error("`process` did not converge after $MAX_VERSIONS calls in a row")
    value = Stored(workspace, catalog.maker[catalog.argument[c]], catalog.argument[c]; takes)
    arguments = catalog.kind[c] == PROCESS ? Arguments(project, value) : Arguments(project, value,
        catalog.kind[c] == MEMBER ? prepare_argument(workspace, catalog.group_value[c]) : Members(workspace, c))
    return Job(c, kind, process, arguments, (;), previous, at, catalog.result[c])
end

# ## Arguments and results

"""
    Stored(workspace, c, v=NO_ITEM; takes=false)

The result of the computation `c`, or with `v` its value `v`, as a worker reads it without the
tables: the type and the revision of each value in its store. [`fetch_argument`](@ref) gives the result, and [`read_stored`](@ref) gives it when the
stores have it. With `takes`, `fetch_argument` takes the one value out of the cache instead of
copying it.
"""
struct Stored
    computation::ComputationKey
    id::String
    parts::Vector{Tuple{Type,UInt64}}
    vector::Bool
    takes::Bool
end
function Stored(workspace::Workspace, c::ComputationKey, v::ItemKey=NO_ITEM; takes::Bool=false)
    catalog = workspace.catalog
    keys = v == NO_ITEM ? collect(values_of(catalog, c)) : ItemKey[v]
    return Stored(c, v == NO_ITEM ? "" : catalog.ids[catalog.idkey[v]], Tuple{Type,UInt64}[(catalog.value_type[k], catalog.value_revision[k]) for k in keys],
        ## The result of `evaluate` is one value, also when it is a vector.
        v == NO_ITEM && catalog.kind[c] != EVALUATE && catalog.result_type[c] <: AbstractVector, takes)
end

# An argument as a worker reads it.
prepare_argument(workspace::Workspace, x::ItemKey) = Stored(workspace, workspace.catalog.maker[x], x)
function prepare_argument(workspace::Workspace, x::ComputationKey)
    catalog = workspace.catalog
    catalog.kind[x] == EVALUATE && catalog.first_value[x] != NO_ITEM && return prepare_argument(workspace, catalog.first_value[x])
    return Stored(workspace, x)
end
prepare_argument(::Workspace, x) = x

"""
    Reported(workspace, x)

The source item with the id key `x`, as the read of a worker takes it: its source, type, id and
revision, from which [`fetch_argument`](@ref) gets it from the store of its type, where `watch!`
writes it, or else from its source, with `read(source, ids)`. The *revision* of a source item is the
hash of its id and of its fingerprint, so the same revision is the same source item in any session.
"""
struct Reported
    source::AbstractDataSource
    type::Type
    id::String
    at::UInt64
end
function Reported(workspace::Workspace, x::IdKey)
    catalog = workspace.catalog
    return Reported(source_of(workspace, x), catalog.source_item_type[x], catalog.ids[x], source_item_revision(catalog.ids[x], catalog.fingerprint[x]))
end

"""
    LostSourceItem(id)

The failure of a read whose source item neither the store of its type nor its source can give
again, such as one of a stream: the read stays stale until the source reports the source item again.
"""
struct LostSourceItem <: Exception
    id::String
end
Base.showerror(io::IO, lost::LostSourceItem) = print(io, "neither its store nor its source can give the source item ",
    repr(lost.id), " again: the values made from it wait until the source reports it again")

# The revision of the source item with the id `x` and the hash of its fingerprint `at`.
source_item_revision(x::AbstractString, at::UInt64)::UInt64 = hash(at, hash(x))

# The source items that `reported` stand for: from the stores of their types, which the project
# chooses with `storage`, then from their sources, many at a time. A source gives a source item as
# it is now, so it does not go to the store under the revision that the catalog has.
function fetch_reported(workspace::Workspace, reported::AbstractVector{Reported})::Vector{AbstractDataSourceItem}
    found = Vector{Union{Nothing,AbstractDataSourceItem}}(nothing, length(reported))
    missed = Dict{Type,Vector{Int}}()
    foreach(((i, x),) -> push!(get!(Vector{Int}, missed, x.type), i), enumerate(reported))
    asked = Dict{AbstractDataSource,Vector{Int}}()
    for (type, places) in missed
        place = workspace.stores[type]
        values = place === nothing ? nothing : try
            read(place, type, [reported[i].at for i in places])
        catch error
            @warn("A store could not read source items: they come from their sources again", type, exception=(error, catch_backtrace()), maxlog=1)
            nothing
        end
        for (k, i) in enumerate(places)
            value = values === nothing ? nothing : values[k]
            value === nothing ? push!(get!(Vector{Int}, asked, reported[i].source), i) : (found[i] = value)
        end
    end
    for (source, places) in asked
        given = Base.invokelatest(read, source, String[reported[i].id for i in places])
        for (k, i) in enumerate(places)
            value = given === nothing ? nothing : given[k]
            value === nothing && throw(LostSourceItem(reported[i].id))
            found[i] = value
        end
    end
    return AbstractDataSourceItem[something(x) for x in found]
end

"""
    read_stored(workspace, stored::Vector{Stored}) -> Vector{Union{Nothing,Some}}

The result that each of `stored` stands for, from the stores, or `nothing` when a store lost one of
its values. The values of one type are read together, in one call of its store.
"""
function read_stored(workspace::Workspace, stored::Vector{Stored})::Vector{Union{Nothing,Some}}
    found = [Vector{Any}(nothing, length(x.parts)) for x in stored]
    lost = falses(length(stored))
    ## The place of each value to read, in `found`, by its type.
    by_type = IdDict{Type,Vector{Tuple{Int,Int}}}()
    for (i, x) in enumerate(stored), (n, (type, _)) in enumerate(x.parts)
        type === Nothing || push!(get!(Vector{Tuple{Int,Int}}, by_type, type), (i, n))
    end
    for (type, places) in by_type
        place = workspace.stores[type]
        values = place === nothing ? nothing : try
            read(place, type, [stored[i].parts[n][2] for (i, n) in places])
        catch error
            @warn("A store could not read results: they are computed again", type, exception=(error, catch_backtrace()), maxlog=1)
            nothing
        end
        for (k, (i, n)) in enumerate(places)
            value = values === nothing ? nothing : values[k]
            value === nothing ? (lost[i] = true) : (found[i][n] = value)
        end
    end
    return Union{Nothing,Some}[lost[i] ? nothing :
        Some(x.vector || x.id == "" && length(found[i]) != 1 ? identity.(found[i]) : only(found[i])) for (i, x) in enumerate(stored)]
end

"""
    fetch_argument(workspace, argument)

The value that a function receives for an argument that [`prepare_argument`](@ref) gave: for a
`Stored`, the result of a computation or one of its values, from the stores, or
computed again with [`recompute_unstored!`](@ref) when a store lost it. For a vector of `Stored`,
the values of one type are read together, and a computation whose values were lost runs once.
"""
function fetch_argument(workspace::Workspace, x::Stored)
    ## Most arguments are one value: it is read without grouping by type.
    (x.vector || length(x.parts) != 1 || x.parts[1][1] === Nothing) && return only(fetch_stored(workspace, [x]))
    type, at = x.parts[1]
    place = workspace.stores[type]
    value = place === nothing ? nothing : try
        x.takes && place === workspace.stores.cache ? pop!(place, type, at) : only(read(place, type, [at]))
    catch error
        @warn("A store could not read results: they are computed again", type, exception=(error, catch_backtrace()), maxlog=1)
        nothing
    end
    value === nothing || return value
    result = recompute_unstored!(workspace, x.computation)
    return x.id == "" ? result : pick(result, x.id)
end
# A vector of values is narrowed to the types of the values, as `workspace[ids]` gives it, so that
# the function can dispatch on them.
fetch_argument(workspace::Workspace, xs::Vector{Stored}) = identity.(fetch_stored(workspace, xs))
function fetch_stored(workspace::Workspace, xs::Vector{Stored})::Vector{Any}
    ## One computation can give many of the values, as the read of a source item that gives many items: it runs
    ## once for all those that their stores lost.
    computed = Dict{ComputationKey,Any}()
    return Any[found !== nothing ? something(found) :
        let result = get!(() -> recompute_unstored!(workspace, x.computation), computed, x.computation)
            x.id == "" ? result : pick(result, x.id)
        end for (found, x) in zip(read_stored(workspace, xs), xs)]
end
function fetch_argument(workspace::Workspace, x::Reported)
    ## Most arguments are one source item: it is read without grouping by type and source.
    place = workspace.stores[x.type]
    value = place === nothing ? nothing : try
        only(read(place, x.type, [x.at]))
    catch error
        @warn("A store could not read source items: they come from their sources again", type=x.type, exception=(error, catch_backtrace()), maxlog=1)
        nothing
    end
    value === nothing || return value
    given = Base.invokelatest(read, x.source, [x.id])
    value = given === nothing ? nothing : only(given)
    value === nothing && throw(LostSourceItem(x.id))
    return value
end
fetch_argument(workspace::Workspace, xs::Vector{Reported}) = fetch_reported(workspace, xs)
fetch_argument(workspace::Workspace, x::Tuple) = map(v -> fetch_argument(workspace, v), x)
# A vector that holds values to read is narrowed to the types of the values, as `workspace[ids]` gives
# it, so that the function can dispatch on them. Any other vector, such as the `Members` of a group,
# is passed as it is.
fetch_argument(workspace::Workspace, x::AbstractVector) =
    any(v -> v isa Union{Stored,Tuple,AbstractVector}, x) ? identity.(map(v -> fetch_argument(workspace, v), x)) : x
fetch_argument(::Workspace, x) = x
# The arguments of a job as its function takes them, each read from its store.
fetch_arguments(workspace::Workspace, a::Arguments)::Arguments = Arguments(a.count,
    a.count >= 1 ? fetch_argument(workspace, a.first) : nothing, a.count >= 2 ? fetch_argument(workspace, a.second) : nothing,
    a.count >= 3 ? fetch_argument(workspace, a.third) : nothing, a.count > 3 ? Any[fetch_argument(workspace, x) for x in a.more] : NO_MORE)

"""
    Members{T}

The values of the members of a group that its `process` receives: a vector that reads each value
from the catalog or its store when the code reads it, so that a group process holds only the members
that its code keeps. The vector reads `MEMBER_BATCH` values at a time and keeps only the last batch.
"""
mutable struct Members{T} <: AbstractVector{T}
    const workspace::Workspace
    const values::Vector{Stored}
    const lock::ReentrantLock
    batch::Int
    found::Vector{Any}
end

# TODO(scale): a batch of a number of values, whatever their size.
const MEMBER_BATCH = 256

# The `Members` of a group read their values when the code of the group process reads them.
fetch_argument(::Workspace, x::Members) = x

# The member values that the group process `c` takes, in the order of its members. A group process
# that takes a version made by a member process with the same group fails: the value of the group
# would depend on itself, and its final value on the order in which the source items arrive.
function Members(workspace::Workspace, c::ComputationKey)
    catalog = workspace.catalog
    values = Stored[]
    for (x, at) in member_values(workspace, c)
        v = find_value(workspace, at, x)
        v == NO_ITEM && continue
        version = at
        while catalog.kind[version] in (PROCESS, GROUP, MEMBER)
            catalog.kind[version] == MEMBER && catalog.group[version] == catalog.target[c] &&
                error("the member process of \"$(catalog.ids[x])\" in \"$(catalog.ids[catalog.target[c]])\" gives the version of \"$(catalog.ids[x])\" that this group process takes, so the value of the group depends on itself: change the type that one of them returns")
            version = catalog.input[version]
        end
        push!(values, Stored(workspace, at, v))
    end
    return Members{catalog.group_members[c].T}(workspace, values, ReentrantLock(), 0, Any[])
end

Base.size(members::Members) = (length(members.values),)

function Base.getindex(members::Members{T}, index::Int)::T where {T}
    @boundscheck checkbounds(members, index)
    batch = cld(index, MEMBER_BATCH)
    @lock members.lock begin
        if members.batch != batch
            numbers = (batch - 1) * MEMBER_BATCH + 1:min(batch * MEMBER_BATCH, length(members))
            members.found = fetch_stored(members.workspace, members.values[numbers])
            members.batch = batch
        end
        return members.found[index - (batch - 1) * MEMBER_BATCH]
    end
end

"""
    recompute_unstored!(workspace, c)

Compute the result of the computation `c` again, when it left its store or the cache, and keep it in
its stores, or in the cache while something else takes it.
The computation stays computed: it ran before with the same revision. Its last execution is this
one.

A job of a worker makes the result itself, and waits when another task makes it already. For a view or a
script, a worker makes it, in an `INTERACTIVE` job. After the workspace closed, no worker runs, so the
script makes it itself. A part of an item, as `view` gives it, is made at once, as it takes no time.
"""
function recompute_unstored!(workspace::Workspace, c::ComputationKey)
    on_worker = this_worker(workspace) !== nothing
    itself() = on_worker || workspace.bookkeeper === nothing
    ## `here` says whether this task makes the result itself: a job of a worker, or a part of an item.
    remake, here = onbookkeeper(workspace) do
        catalog = workspace.catalog
        at = catalog.result[c]
        found = get(workspace.remaking, (c, at), nothing)
        if found !== nothing
            found.takers += 1
            return found, itself()
        end
        places = Dict{String,UInt64}(catalog.ids[catalog.idkey[v]] => catalog.value_revision[v] for v in values_of(catalog, c))
        new = workspace.remaking[(c, at)] = Remake(Job(workspace, c, catalog.kind[c], Stored(workspace, c), at), places, false, Base.Event(), Base.Event(), 1, nothing)
        makes = itself() || new.job.f in (view, pick, SubItem)
        if !makes
            push!(workspace.prepared, Job(c, REMAKE, new, Arguments(), (;), nothing, at, at))
            workspace.running += 1
            catalog.queue.rush = true
        end
        return new, makes
    end
    here || wait(remake.turn)
    ## The workspace that closes wakes the tasks that wait, and no worker makes the result any more.
    if (@atomicreplace remake.claimed false => true).success
        make_again!(workspace, remake)
    else
        wait(remake.done)
    end
    remake.result isa Some || throw(remake.result)
    output = something(remake.result)
    return remake.takers == 1 ? output : safe_copy(output)
end

# Make the result of `remake`, claimed by this task, and give it to the tasks that wait.
function make_again!(workspace::Workspace, remake::Remake)::Nothing
    job, at = remake.job, remake.job.revision
    c = job.computation
    try
        arguments = fetch_arguments(workspace, job.arguments)
        started = time_ns()
        output = call_job(job, arguments)
        execution = ComputationExecution((time_ns() - started) / 1.0e9, now(), true)
        ## A later run of the computation may have given another result meanwhile: this one is not kept.
        ## The cache keeps it only for another consumer.
        current, cached = onbookkeeper(workspace) do
            catalog = workspace.catalog
            catalog.result[c] == at || return (false, false)
            catalog.execution[c] = execution
            (true, kept(catalog, c) || consumed(catalog, c))
        end
        ## The values go to their stores as the job that first made them wrote them. A store that
        ## refuses a value it took before fails the script or view that waits.
        current && for x in values_of_output(job, output)
            ## A value that the first run did not give has no place.
            job.kind == EVALUATE || haskey(remake.places, id(x)) || continue
            revision = job.kind == EVALUATE ? at : remake.places[id(x)]
            workspace.stores[typeof(x)] === workspace.stores.cache && !cached && continue
            refused = store_value!(workspace, x, revision)
            refused === nothing || throw(first(refused).exception)
        end
        ## The last consumer can be done before the write.
        cached && post!(() -> push!(workspace.catalog.released, c), workspace)
        remake.result = Some(output)
    catch error
        remake.result = error
    end
    ## No task takes it from now on, so `takers` stays what it is.
    try
        onbookkeeper(() -> delete!(workspace.remaking, (c, at)), workspace)
    finally
        notify(remake.done)
        notify(remake.turn)
    end
    return nothing
end

"""
    stores[type] -> Union{Nothing,AbstractStore}

The store that the project chooses for values of `type`, asked once for each type. It is `nothing`
for the types of values that are made each time something takes them, `Nothing`, `Selection`
and `SubItem`, and the cache of the workspace when `storage` gives `nothing`. When `storage` throws, it is a `MemoryCache`, with a warning.

A store file written by an older version of DataBrowser is handled as an old cache file: while the
cache rebuilds, its file is deleted and the store starts over; otherwise, the values stay in
memory, and the workspace keeps the error, so that the browser offers a rebuild.
"""
function Base.getindex(stores::Stores, type::Type)::Union{Nothing,AbstractStore}
    type <: Union{Nothing,Selection,SubItem} && return nothing
    ## The store of a type asked before, without the closure below.
    found = @lock stores.lock get(stores.by_type, type, missing)
    found === missing || return found
    return @lock stores.lock get!(stores.by_type, type) do
        place = try
            try
                Base.invokelatest(DataBrowserAPI.storage, stores.project, type, stores.folder)
            catch error
                error isa ProjectCacheSchemaError && stores.cache_files.operation === :rebuild || rethrow()
                DataBrowserCache._remove_cache_files!(error.path)
                Base.invokelatest(DataBrowserAPI.storage, stores.project, type, stores.folder)
            end
        catch error
            if error isa ProjectCacheSchemaError
                @atomicreplace stores.cache_files.disk_error nothing => error
                @warn("A store file is out of date: its results are kept in memory until the cache rebuilds",
                    store=error.path, maxlog=1)
            else
                @warn("The store of a result type cannot be used: its results are kept in memory", type,
                    exception=(error, catch_backtrace()), maxlog=1)
            end
            MemoryCache()
        end
        place === nothing || DataBrowserCache.set_write_limits!(place, write_limits(stores.config))
        something(place, stores.cache)
    end
end

function Base.close(stores::Stores)::Nothing
    opened = @lock stores.lock unique(values(stores.by_type))
    foreach(place -> place === nothing || close(place), opened)
    return nothing
end

# Delete the value of type `type` and revision `at` from its store or the cache, in the background (see
# `flush!`), since a job that started with the value may still read it.
# TODO: a deletion can reach the store after a worker wrote a value with the same revision again,
# when a computation gives a result it gave before; the value is then computed again when needed.
function forget!(workspace::Workspace, type::Type, at::UInt64)::Nothing
    (at == 0 || type === NoResult) && return nothing
    place = workspace.stores[type]
    place === nothing || push!(workspace.forgotten, (place, type, at))
    return nothing
end

# ## Code changes
#
# Each signature of a computation, its function and the types of its arguments, has a code revision:
# a content hash of the code it can reach from its roots ([`CodeRevisions.jl`](../CodeRevisions.md)).
# The roots of a computation of the pipeline are the types of its arguments and the methods of the
# project that can apply to them. A Recipes project defines these methods from its registrations,
# with the callbacks in them, so a changed callback is changed code too. The roots of any other
# computation are its function. A callable object that is not a function, such as a fit, has as
# roots its type and the methods that make the type callable. The workspace follows the code method
# by method into `Main` and into packages developed from a local folder (`Pkg.develop`), DataBrowser
# among them when it is developed; any other package that the code reaches counts by its version in
# the Manifest, with the packages that it depends on, and Base by the Julia version.
#
# The workspace looks 50 times a second for saved files that Revise tracks, and asks Revise to load
# them, even when the REPL is idle. It checks the code right after a load, and twice a second
# otherwise; `evaluate`, `workspace[ids]` and `materialize_items` do the same check first
# when a method was defined since the last check. When the code revision of a signature changed, its
# computations become stale, and with them every computation that reads them: source items are read
# again, as if the source had changed them, and items are processed again when a window shows them, a
# script reads them, or the project makes them `eager`. The same code defined
# again, as when a script runs again, changes nothing.
#
# The code revision does not see a mutable value changed in place, nor a change to a macro: the
# functions that use a macro keep their old expansion until they are defined again. The workspace
# warns about code that it cannot follow: a non-constant global, a call through `eval`,
# `invokelatest` or a computed name, a generated function, and a value it cannot read. The warning
# shows the way from the root to it.

"""
    check_code!(workspace)

Make the computations whose code changed stale, so that they are computed again, and add or release
the calls of the pipeline whose methods apply now, or no longer apply. A tree view whose groups
[`DataBrowserAPI.groupby`](@ref) now chooses otherwise groups its items again.
The code revision of a signature is computed again only when a method was defined or a constant tuned since the last
check, or when [`code_roots`](@ref) gives other roots.
"""
function check_code!(workspace::Workspace)::Nothing
    age = code_age()
    ## The roots and the methods that apply change only with a method definition, which changes the
    ## age of the code.
    ## Most checks find no new method, and copy nothing.
    found = onbookkeeper(workspace) do
        all(code -> code.age == age, values(workspace.catalog.code)) ? nothing :
            (copy(workspace.catalog.code), copy(workspace.catalog.process_methods))
    end
    found === nothing && return nothing
    known, asked = found
    current = IdDict{Type,Code}()
    for (signature, code) in known
        roots = code_roots(workspace.project, signature, code.f)
        checked = Code(code.f, code.name, roots, age, code_revision(roots, code.revision))
        warn_untracked(checked, Iterators.flatten((values(known), values(current))))
        current[signature] = checked
    end
    answers = ProcessMethods[ProcessMethods(workspace.project, found.T) for found in asked]
    foreach(((found, answer),) -> foreach(G -> takes(answer, G), keys(found.groups)), zip(asked, answers))
    onbookkeeper(workspace) do
        catalog = workspace.catalog
        changed = Set{Type}(signature for (signature, code) in current if code.revision.hash != catalog.code[signature].revision.hash)
        ## One message for each function, with the names of the methods and types that changed.
        for name in unique(current[signature].name for signature in changed)
            parts = [first(part) for signature in changed if current[signature].name == name
                     for part in symdiff(catalog.code[signature].revision.parts, current[signature].revision.parts)]
            filter!(!startswith("package "), parts)
            ## A drag of a slider gives a constant many values, and the user sees them.
            !isempty(parts) && all(startswith("constant "), parts) && continue
            changes = sort!(unique!([startswith(part, r"type |captured by ") ? part : String(first(split(part, ' '))) for part in parts]))
            @info("The code that `$name` runs changed, so DataBrowser computes its results again", changes)
        end
        merge!(catalog.code, current)
        empty!(catalog.codes)
        ## Types first seen while the answers were computed keep theirs.
        append!(answers, catalog.process_methods[length(answers)+1:end])
        if answers != catalog.process_methods
            catalog.process_methods = answers
            ## The calls of every version follow the methods that apply now.
            for x in eachkey(IdKey, length(catalog.ids)), version in collect(catalog.versions[x])
                sync_process_calls!(workspace, x, version)
            end
        end
        ## When `DataBrowserAPI.groupby` answers otherwise now for a type, the rows of its values
        ## in `catalog.duckdb` are written again, and the tree views group them so.
        hooked = @lock workspace.grouped copy(workspace.grouped[])
        moved = Set{Type}(T for T in keys(hooked) if Base.invokelatest(DataBrowserAPI.groupby, workspace.project, T)::Bool != hooked[T])
        if !isempty(moved)
            @lock workspace.grouped foreach(T -> delete!(workspace.grouped[], T), moved)
            for x in eachkey(IdKey, length(catalog.ids))
                catalog.type[x] in moved && append!(push!(workspace.changed, x), get(catalog.members, x, ()))
            end
        end
        isempty(changed) && return nothing
        @atomic workspace.code_changes = @atomic(workspace.code_changes) + 1
        described_by = Set{Type}(fieldtypes(signature)[3] for signature in changed if signature <: Tuple{typeof(label),Any,Any})
        for c in eachkey(ComputationKey, catalog.computations)
            catalog.state[c] == REMOVED && continue
            if signature(workspace, c) in changed
                mark_stale!(workspace, c)
            elseif catalog.kind[c] != EVALUATE && (catalog.state[c] == ERRORED || any(v -> catalog.value_type[v] in described_by, values_of(catalog, c)))
                ## The values are described again; their ids and members follow in their calls.
                mark_stale!(workspace, c; downstream=false)
            end
        end
        ## The views ask again for the inputs whose computations are stale now.
        notify(workspace.views.event)
    end
    return nothing
end

"""
    confirm_code!(workspace)

Make stale, while the workspace opens, the computations whose code changed since the catalog saved
them: each read or process whose code revision differs from the one that its computations last
saw, with the computations that take its results; and each computation whose values the code of
their type now describes otherwise, which describes them again. When the methods of `process`
apply otherwise, the calls of every version follow them. A computation given to `evaluate`, or
assigned to an item, computes its revision again. The check computes the code revision of each
read, process and type of value once, and reads from `catalog.lmdb` only the computations of the
code keys whose code changed (see `code_lists`): every other computation stays current, and the
check takes no time for them.

TODO: a computation given to `evaluate` or assigned to an item could keep its result, as a read or
a process does, when the catalog saved the code revision of its signature.
"""
function confirm_code!(workspace::Workspace)::Nothing
    catalog, catalog_file = workspace.catalog, workspace.catalog_file
    ## Without `catalog.lmdb`, the catalog is new and holds no result.
    catalog_file === nothing && return nothing
    saved = copy(catalog.code_revisions)
    known = 1:min(length(catalog.process_methods), length(catalog.method_revisions))
    ## TODO(scale): the calls of the versions of the types whose methods changed alone.
    if any(t -> method_revision(catalog.process_methods[t]) != catalog.method_revisions[t], known)
        for x in eachkey(IdKey, length(catalog.ids)), version in collect(catalog.versions[x])
            sync_process_calls!(workspace, x, version)
        end
    end
    ## The lists of the code keys whose code changed, read from `catalog.lmdb`: a computation of the
    ## list gives the signature whose code revision is computed again (see `code!`). The lists of
    ## descriptions come last, so that a computation in both runs again with its readers.
    changed, described = Tuple{UInt8,Int32,Int32}[(EVALUATE, Int32(0), Int32(0)), (ASSIGNED, Int32(0), Int32(0))], Tuple{UInt8,Int32,Int32}[]
    for (key, revision) in saved
        if first(key) == DESCRIBE
            stable_hash(describe_code!(workspace, key[2]).revision.hash) != revision && push!(described, key)
            continue
        end
        ## The items of a source that the project no longer has leave, whatever their code is.
        first(key) == READ && !any(opened -> opened.idkey.index == key[3], workspace.sources) && continue
        c = coded_computations(c -> key in code_lists(catalog, c; values=false), catalog_file, key; first=true)
        isempty(c) || stable_hash(code!(workspace, only(c)).revision.hash) == revision || push!(changed, key)
    end
    isempty(described) || push!(described, FAILED_LIST)
    for key in [changed; described], c in coded_computations(catalog_file, key)
        ## A key that went to another computation since its pair was saved is in other lists.
        catalog.state[c] in (COMPUTED, ERRORED) && key in code_lists(catalog, c) || continue
        ## The values are described again; their ids and members follow in their calls.
        mark_stale!(workspace, c; downstream=!(key in described))
    end
    return nothing
end

"""
Warn when code that a computation runs may change without the workspace noticing. The reasons that
the codes `known` have were in an earlier warning.

TODO: show this in the browser, next to the computation.
"""
function warn_untracked(code::Code, known)::Nothing
    because = setdiff(code.revision.untracked, (other.revision.untracked for other in known)...)
    isempty(because) || @warn("`$(code.name)` uses something that can change without DataBrowser noticing. After changing it, reopen the workspace.", because)
    return nothing
end

# ## Computations
#
# Scripts and windows ask the workspace for results with computations:
#
# ```julia
# item = only(materialize_items(workspace, ["a/1"]))
# fitted = evaluate(workspace, Computation(fit, item))
# ```
#
# `fit` is a function of your own. `evaluate` adds the computation to the workspace, keeps it until
# the workspace closes, runs it ahead of background work, and waits for its result. A value of the
# workspace among the arguments stands for its latest version, so the next `evaluate` computes it
# again after that value changed:
#
# ```text
#   Computation(fit, item)  ──bound──▶  fit(the latest value a/1 that has a result)
# ```
#
# A vector of items, as `workspace[ids]` gives it, stands for the latest version of each item in the
# same way. `computation(workspace, id)` gives the computation of the latest version of a value. A visualizer computes its value again when the `revision` of its input
# changes.
#
# Give computations named functions. An anonymous function has a generated name, such as `#3`,
# which can change from one session to the next: its result is then computed again.
#
# TODO: a way to let go of the computations that `evaluate` keeps; each stays, with its result, until
# the workspace closes.

"""
    bound(workspace, computation) -> Computation

`computation` with each data item among its arguments that is a value of the workspace replaced by
the `ItemKey` of its latest value that has a result, each `Computation(pick, c, id)` replaced by the
`ItemKey` of the value `id` of `c`, and each other computation by its `ComputationKey`, added when
the workspace does not have it. The bookkeeper runs it.
"""
bound(workspace::Workspace, value::Computation)::Computation =
    Computation(value.f, map_arguments(x -> bound(workspace, x), value.args), value.settings)
function bound(workspace::Workspace, x::AbstractDataItem)
    n = workspace.catalog.ids[id(x)]
    return isnone(n) || workspace.catalog.value[n] == NO_ITEM ? x : workspace.catalog.value[n]
end
bound(::Workspace, x) = x

"""
    key(workspace, computation) -> ComputationKey

The key of a computation with bound arguments (see [`bound`](@ref)): the computation given to
`evaluate`, or the computation of the pipeline that makes the same call; `NO_COMPUTATION` when
there is none.
"""
function key(workspace::Workspace, value::Computation)::ComputationKey
    catalog = workspace.catalog
    found = get(catalog.evaluated, value, NO_COMPUTATION)
    found == NO_COMPUTATION || return found
    return pipeline_key(catalog, value.f, value.args...)
end

# The key of the computation of the pipeline that calls `f(args...)`, or `NO_COMPUTATION`. Each
# method undoes one line of `public`.
pipeline_key(catalog::Catalog, ::typeof(read), project, source, item::AbstractString) = catalog.read[catalog.ids[item]]
pipeline_key(catalog::Catalog, ::typeof(read), project, source, item::AbstractDataSourceItem) = catalog.read[catalog.ids[project_call(id, item)]]
pipeline_key(catalog::Catalog, ::typeof(read), project, source, ::AbstractVector{<:Union{AbstractDataSourceItem,AbstractString}}) =
    catalog.read[catalog.ids[project_call(id, source)]]
pipeline_key(catalog::Catalog, ::typeof(process), project, v::ItemKey) =
    find_call(catalog, PROCESS, catalog.idkey[v], catalog.maker[v], NO_ID)
pipeline_key(catalog::Catalog, ::typeof(process), project, v::ItemKey, ::MemberValues) =
    find_call(catalog, GROUP, catalog.idkey[v], catalog.maker[v], NO_ID)
pipeline_key(catalog::Catalog, ::typeof(process), project, v::ItemKey, group::ItemKey) =
    find_call(catalog, MEMBER, catalog.idkey[v], catalog.maker[v], catalog.idkey[group])
pipeline_key(::Catalog, f, args...) = NO_COMPUTATION

# How `bound_keys` treats a computation among the arguments that the workspace does not have:
# `AddComputations` adds it, as `evaluate` does, and `FindComputations` leaves it as it is.
struct AddComputations end
struct FindComputations end

# The computation `value` with bound arguments (see `bound`), and each computation among them
# replaced by its key, or by the key of the value that it picks.
bound_keys(workspace::Workspace, policy, value::Computation)::Computation =
    bound(workspace, Computation(value.f, map_arguments(x -> argument_keys(workspace, policy, x), value.args), value.settings))

# The argument `x` with each computation in it replaced by its key. A pick of a value from a
# computation, `Computation(pick, computation, id)`, becomes the key of that value once the
# computation gave it.
function argument_keys(workspace::Workspace, policy, x::Computation{typeof(pick),<:Tuple{Computation,AbstractString}})
    c = computation_key(workspace, policy, x.args[1])
    v = c isa ComputationKey ? find_value(workspace, c, workspace.catalog.ids[x.args[2]]) : NO_ITEM
    v == NO_ITEM || return v
    return computation_key(workspace, policy, Computation(pick, (c, x.args[2]), x.settings))
end
argument_keys(workspace::Workspace, policy, x::Computation) = computation_key(workspace, policy, x)
argument_keys(::Workspace, policy, x) = x

computation_key(workspace::Workspace, ::AddComputations, value::Computation) = intern_evaluated!(workspace, value)
function computation_key(workspace::Workspace, policy::FindComputations, value::Computation)
    c = key(workspace, bound_keys(workspace, policy, value))
    return c == NO_COMPUTATION ? value : c
end

"""
    intern_evaluated!(workspace, computation) -> ComputationKey

The key of `computation`, given to `evaluate`: the computation that the workspace has, or a new
one, which the workspace keeps until it closes. A computation among the arguments is added too.
The bookkeeper runs it.
"""
function intern_evaluated!(workspace::Workspace, value::Computation)::ComputationKey
    catalog = workspace.catalog
    b = bound_keys(workspace, AddComputations(), value)
    c = key(workspace, b)
    c == NO_COMPUTATION || return c
    c = alloc_computation!(workspace, EVALUATE, NO_ID)
    catalog.computation[c], catalog.evaluated[b] = b, c
    push!(catalog.written.notes, c)
    foreach(input -> add_edge!(catalog, input, c), input_keys(workspace, b.args))
    map_arguments(x -> x isa ItemKey ? (catalog.uses[x] += 1; x) : x, b.args)
    return c
end

# The computations whose results the arguments `x` read.
input_keys(workspace::Workspace, x::ComputationKey) = ComputationKey[x]
input_keys(workspace::Workspace, x::ItemKey) = ComputationKey[workspace.catalog.maker[x]]
input_keys(workspace::Workspace, x::Union{Tuple,AbstractVector}) = isempty(x) ? ComputationKey[] : unique!(reduce(vcat, map(v -> input_keys(workspace, v), x); init=ComputationKey[]))
input_keys(::Workspace, x) = ComputationKey[]


"""
    public(workspace, c) -> Computation

The computation `c` as scripts see it: the call that it makes, with the computation of each value
among its arguments as `Computation(pick, c, id)`, where `c` is the computation that gives the value.
[`bound`](@ref) and [`key`](@ref) turn it back into `c`.
"""
function public(workspace::Workspace, c::ComputationKey)::Computation
    catalog, project = workspace.catalog, workspace.project
    kind, x = catalog.kind[c], catalog.target[c]
    kind in (EVALUATE, ASSIGNED) && return public(workspace, catalog.computation[c])
    ## A read takes its source item by its id, or for the source, the ids of its source items: the
    ## workspace gets them from their stores or their sources when the read runs.
    kind == READ && return Computation(read, project, source_of(workspace, x), is_source(catalog, x) ? catalog.source_ids[x] : catalog.ids[x])
    value = public(workspace, catalog.argument[c])
    kind == PROCESS && return Computation(process, project, value)
    kind == GROUP && return Computation(process, project, value, MemberValues{catalog.group_members[c].T}(catalog.ids[x]))
    return Computation(process, project, value, public(workspace, catalog.group_value[c]))
end
public(workspace::Workspace, x::ItemKey) =
    Computation(pick, public(workspace, workspace.catalog.maker[x]), workspace.catalog.ids[workspace.catalog.idkey[x]])
## The latest version of an item, or its id while the workspace has none.
public(workspace::Workspace, x::Latest) = let n = workspace.catalog.ids[x.id]
    isnone(n) || workspace.catalog.versions.latest[n] == NO_COMPUTATION ? x.id : Computation(pick, public(workspace, workspace.catalog.versions.latest[n]), x.id)
end
public(workspace::Workspace, value::Computation) = Computation(value.f, map_arguments(x -> public(workspace, x), value.args), value.settings)
public(::Workspace, x) = x

# The worker of `workspace` whose job this task runs, or `nothing`.
function this_worker(workspace::Workspace)::Union{Nothing,Worker}
    found = get(task_local_storage(), :databrowser_worker, nothing)
    return found !== nothing && first(found) === workspace ? last(found) : nothing
end

# Wait until `ready()` is true, between two passes of the bookkeeper. A job of a worker that waits runs
# the jobs that the wait needs on its own task (see `nested_job!`), and sleeps only while other
# workers run them.
function waited(ready, workspace::Workspace)::Nothing
    items = workspace.items
    @lock(items.lock, ready()) && return nothing
    worker = this_worker(workspace)
    worker === nothing || onbookkeeper(() -> waiting!(workspace, worker, 1), workspace)
    try
        while true
            if worker !== nothing
                job = onbookkeeper(() -> nested_job!(workspace, worker), workspace)
                if job !== NO_JOB
                    done = do_job!(workspace, worker, job)
                    onbookkeeper(() -> apply_nested!(workspace, worker, done), workspace)
                    @lock(items.lock, ready()) && return nothing
                    continue
                end
            end
            @lock items.lock begin
                ready() && return nothing
                items.closed && error("The workspace was closed")
                wait(items.published)
            end
        end
    finally
        worker === nothing || post!(() -> waiting!(workspace, worker, -1), workspace)
    end
end

# Whether the computation `c` is computed or errored; else, when nothing asks for it, it waits for a
# request.
done(catalog::Catalog, c::ComputationKey)::Bool = catalog.state[c] in (COMPUTED, ERRORED)
asked(catalog::Catalog, c::ComputationKey)::Bool = done(catalog, c) || catalog.running[c] || catalog.priority[c] > 0

"""
    evaluate(workspace, computation)

The result of `computation`, computed ahead of background work with the results that the workspace
keeps, and kept for later calls of `evaluate`. The workspace keeps the computation until it closes.
A failed computation, or one whose input failed, throws its error. Once `evaluate` returns or
throws, `last_execution`, `cache_info` and `revision` show the computation as it ended.
"""
function evaluate(workspace::Workspace, value::Computation)
    check_code!(workspace)
    catalog = workspace.catalog
    while true
        c = onbookkeeper(workspace) do
            c = intern_evaluated!(workspace, value)
            ## The result stays in the cache until `evaluate` has it.
            hold!(workspace, c)
            request!(catalog, c, INTERACTIVE)
            c
        end
        try
            waited(() -> !asked(catalog, c) || done(catalog, c), workspace)
            state, message, stored = onbookkeeper(() -> (catalog.state[c], last(get(catalog.errors, c, "" => "")), Stored(workspace, c)), workspace)
            state == ERRORED && error(message)
            state == COMPUTED && return fetch_argument(workspace, stored)
        finally
            post!(() -> release!(workspace, c), workspace)
        end
    end
end

"""
    workspace[id] = view(item, indices...)

Make the part of the data of `item` at `indices` an item of `workspace` with the id `id`, such as
the rows of a table that the user selects:

```julia
measurement = workspace["<item id>"]
workspace["peak"] = view(measurement, 3:5, :)
data(workspace["peak"])                    # view(data(measurement), 3:5, :)
workspace["peak"] = view(measurement, 8:9, :)
delete!(workspace, "peak")
```

The item is an item of the workspace like any other: it has versions, the calls of `process` take
it, and windows and scripts read it by its id. It follows the latest version of `item`: when `item`
gets a later version, so does the item `id`. Assigning other indices to the same id gives the item
a new version too, and the calls of `process` that take it become stale. The workspace makes the
item at once, ahead of background work, so that every window that shows the data of `item`
highlights the part that it holds.

The workspace keeps the item until `delete!(workspace, id)`, also in the next session. The item
belongs to no group of `item`, and goes to no store: the workspace makes it again from `item`
when something needs it.
"""
function Base.setindex!(workspace::Workspace, sub::SubItem, x::AbstractString)::Workspace
    value = Computation(SubItem, String(x), Latest(parent(sub)), sub.indices)
    onbookkeeper(workspace) do
        request!(workspace.catalog, assign!(workspace, String(x), value), INTERACTIVE)
        reselected!(workspace, x)
    end
    return workspace
end

"""
    workspace[id] = Selection(members)

Make a selection of the items `members` an item of `workspace` with the id `id`. The views that
take `workspace[id]` as their selection, or as an input, share it and follow it. The selection
belongs to no group of its members.

```julia
workspace["<selection id>"] = Selection(["<item id>"])
visualize!(workspace, <view type>(; selection=workspace["<selection id>"]); id="<view id>")    # shares the selection
visualize!(workspace, <view type>(; items="item/<selection id>"); id="<id of another view>")   # follows it
workspace["<selection id>"] = Selection(["<another item id>"])    # both views show it
members(workspace["<selection id>"])                              # ["<another item id>"]
delete!(workspace, "<selection id>")
```

The workspace keeps the item until `delete!(workspace, id)`, also in the next session.
"""
function Base.setindex!(workspace::Workspace, selection::Selection, x::AbstractString)::Workspace
    onbookkeeper(() -> assign_selection!(workspace, String(x), copy(selection.members)), workspace)
    return workspace
end

"""
    delete!(workspace, id)

Remove the item `id` that `workspace[id] = view(item, indices...)` or
`workspace[id] = Selection(members)` gave, with the results of the calls of `process` that took
it. A selection leaves with the subitems that views made for it.
"""
function Base.delete!(workspace::Workspace, x::AbstractString)::Workspace
    onbookkeeper(() -> unassign_selection!(workspace, String(x)), workspace)
    return workspace
end

"""
    computation(workspace, id) -> Computation

The computation that gives the latest version of a value, given as its id or as a data item: the
`read` or the `process` of the project that gave it. Its result can hold other values too. Its
[`inputs`](@ref) lead back to the source item the value comes from. `computation` gives the
computation without running it.
"""
function computation(workspace::Workspace, value::Union{AbstractString,AbstractDataItem})::Computation
    x = value isa AbstractDataItem ? id(value) : String(value)
    return onbookkeeper(workspace) do
        n = workspace.catalog.ids[x]
        (isnone(n) || workspace.catalog.versions.latest[n] == NO_COMPUTATION) && error("The workspace has no value with the id \"$x\"")
        public(workspace, workspace.catalog.versions.latest[n])
    end
end

# The key of a computation that the workspace has, or 0, without adding it.
key(workspace::Workspace, value::Computation, ::Nothing) =
    onbookkeeper(() -> key(workspace, bound_keys(workspace, FindComputations(), value)), workspace)

# The time of an execution covers the call of the function, with compilation and waits, and not the
# evaluation of its inputs or the storage of its result.
# The method of `DataBrowserAPI.last_execution` for a workspace.
function last_execution(workspace::Workspace, value::Computation)::Union{Nothing,ComputationExecution}
    c = key(workspace, value, nothing)
    return c != NO_COMPUTATION && done(workspace.catalog, c) ? workspace.catalog.execution[c] : nothing
end

# The method of `DataBrowserAPI.cache_info` for a workspace: whether the stores have each value of a
# computed computation, and their size.
function cache_info(workspace::Workspace, value::Computation)
    c = key(workspace, value, nothing)
    (c != NO_COMPUTATION && workspace.catalog.state[c] == COMPUTED) || return (cached=false, bytes=nothing)
    bytes = 0
    for (type, at) in onbookkeeper(() -> Stored(workspace, c).parts, workspace)
        place = workspace.stores[type]
        (place !== nothing && haskey(place, type, at)) || return (cached=false, bytes=nothing)
        bytes += DataBrowserAPI.stored_size(place, type, at)
    end
    return (cached=true, bytes)
end

"""
    revision(workspace, computation) -> UInt

A number that changes when the result of `computation` changes: when it becomes current, or stops
being so. A visualizer keeps the number it computed its value with, and computes the value again
when it differs. Reading it computes nothing.
"""
revision(workspace::Workspace, value::Computation)::UInt = revision(workspace.catalog, key(workspace, value, nothing))

# The part of a computation in a `revision`: it changes when the computation becomes computed, or
# stops being so.
revision(catalog::Catalog, c::ComputationKey)::UInt = c == NO_COMPUTATION ? UInt(0) : hash(c, hash(catalog.state[c] == COMPUTED, hash(catalog.changes[c])))

# TODO: an anonymous function gets its generated name, such as `#3`, which changes from session to
# session; make its name from the content of its code (docs/plans/processing.md, "Functions
# identified by their code").
"""
    function_name(f) -> String

The name of `f`, the function of a computation, which starts the `id` of the computation.
A package whose computations call values of its own type gives them a name:

```julia
DataBrowserCore.function_name(f::MyAnalysis) = "analysis"
```
"""
function_name(f) = string(nameof(f))

"""
    id(value::Computation) -> String

The id of a computation: the `function_name` of its function, then the id of each
argument, then the settings, such as `"mean([a.csv, b.csv]; scale = 2)"`. Two computations with one id are
one computation of the workspace.
"""
id(value::Computation) = string(function_name(value.f), "(",
    join(map(argument_id, value.args), ", "),
    isempty(value.settings) ? "" : "; " * join(("$name = $(repr(setting))" for (name, setting) in pairs(value.settings)), ", "),
    ")")
argument_id(x::Computation) = id(x)
argument_id(x::AbstractDataItem) = id(x)
argument_id(x::AbstractProject) = project_name(x)
argument_id(x::Union{AbstractDataSource,AbstractDataSourceItem}) = id(x)
argument_id(xs::Union{AbstractVector,Tuple}) = "[" * join(map(argument_id, xs), ", ") * "]"
argument_id(x) = repr(x)
label(value::Computation) = function_name(value.f)

# ## Values

"""
    materialize_items(workspace, ids) -> Vector{AbstractDataItem}

The latest version of the values with the ids `ids`, in the same order.

A version that is not computed yet is computed now, ahead of background work, and
`materialize_items` waits for it. A failed value throws its error.

The data and the metadata of each delivered value belong together: when a value changes while it is
loaded, it is loaded again.
"""
function materialize_items(workspace::Workspace, ids::AbstractVector{<:AbstractString})::Vector{AbstractDataItem}
    ## The data stays in the cache until the call has it.
    idkeys = IdKey[n for x in ids for n in (workspace.catalog.ids[x],) if !isnone(n)]
    post!(() -> foreach(n -> hold!(workspace, n), idkeys), workspace)
    try
        while true
            wait_processed(workspace, ids)
            at = revision(workspace, ids)
            stored = onbookkeeper(workspace) do
                catalog = workspace.catalog
                [let v = catalog.value[catalog.ids[x]]
                    v == NO_ITEM && error("The workspace has no value with the id \"$x\"")
                    Stored(workspace, catalog.maker[v], v)
                end for x in ids]
            end
            delivered = Vector{AbstractDataItem}(fetch_stored(workspace, stored))
            revision(workspace, ids) == at && return delivered
        end
    finally
        post!(() -> foreach(n -> release!(workspace, n), idkeys), workspace)
    end
end

"""
    processed(workspace, ids) -> Bool

Ask for the values `ids` ahead of background work, as `materialize_items` does, and tell whether the
latest version of each is computed now, or failed. The call does not wait, so a window can keep
showing what it showed until the values are ready.
"""
function processed(workspace::Workspace, ids::AbstractVector{<:AbstractString})::Bool
    catalog = workspace.catalog
    idkeys = [catalog.ids[x] for x in ids]
    all(n -> !isnone(n) && catalog.versions.latest[n] != NO_COMPUTATION && done(catalog, catalog.versions.latest[n]), idkeys) && return true
    post!(() -> request_items!(workspace, ids), workspace)
    return false
end

# Whether a call of `process` is missing or stale: else each value has its latest version.
calls_left(catalog::Catalog)::Bool = any(catalog.counts[Int(kind) + 1, Int(state) + 1] > 0 for kind in (PROCESS, GROUP, MEMBER) for state in (MISSING, STALE))

"""
    request_items!(workspace, ids) -> Vector{ComputationKey}

Request the latest version of each of `ids` that is not computed, and return the computations
requested. Throw the error of one that failed, and for an id that the workspace does not have.

A member `process` gives a later version of an item once the `process` of its group ran. For
example, the item `a` is in the group `g`:

```text
  read(a) ──▶ a ──────────────────────────────┐
                                              ├──▶ process(a, g) ──▶ a, a later version
  read(g) ──▶ g ──▶ process(g, [a, b]) ──▶ g ─┘
```

The call `process(a, g)` exists only once `process(g, [a, b])` gave its result, because the type of
the result says which method takes it. So when a method of `process` may take a version of an item
and a group, a request of the item also requests the latest version of its groups, and in the same
way of the groups that hold these. An eager `process` of a group can run before that of its members:
its request then requests the members too (see [`ask_members!`](@ref)), and it runs again with them.
"""
function request_items!(workspace::Workspace, ids)::Vector{ComputationKey}
    catalog, waiting = workspace.catalog, ComputationKey[]
    ## The groups to visit, and those met so far.
    groups, met = IdKey[], Set{IdKey}()
    function visit(n)
        c = catalog.versions.latest[n]
        if !done(catalog, c)
            request!(catalog, c, INTERACTIVE)
            push!(waiting, c)
            return nothing
        end
        calls_left(catalog) || return nothing
        for version in collect(catalog.versions[n])
            catalog.kind[version] == GROUP && append!(waiting, ask_members!(workspace, version, INTERACTIVE))
        end
        takes_group = any(version -> catalog.process_methods[catalog.type_number[find_value(workspace, version, n)]].with_group, catalog.versions[n])
        takes_group && for g in catalog.groups[n]
            g in met || (push!(met, g); push!(groups, g))
        end
    end
    for x in ids
        n = catalog.ids[x]
        isnone(n) && throw(KeyError(x))
        c = catalog.versions.latest[n]
        c == NO_COMPUTATION && error("The workspace has no value with the id \"$x\"")
        catalog.state[c] == ERRORED && error(last(catalog.errors[c]))
        haskey(catalog.lost, c) && throw(LostSourceItem(catalog.lost[c]))
        visit(n)
    end
    ## A group that failed or left gives the items no later version.
    while !isempty(groups)
        g = pop!(groups)
        c = catalog.versions.latest[g]
        c == NO_COMPUTATION || catalog.state[c] == ERRORED || haskey(catalog.lost, c) || visit(g)
    end
    return waiting
end

"""
    wait_processed(workspace, ids) -> Version

Ask for the values `ids` ahead of background work, wait until the latest version of each is
computed, and return the version of the items where they are. A failed value throws its error.
The latest version of an item can come from the groups that hold it (see
[`request_items!`](@ref)).
"""
function wait_processed(workspace::Workspace, ids::AbstractVector{<:AbstractString})::Version
    check_code!(workspace)
    catalog = workspace.catalog
    ## Each result can add a later version, as a `process` that a `read` added, which is requested next.
    while true
        waiting = onbookkeeper(() -> request_items!(workspace, ids), workspace)
        isempty(waiting) && break
        waited(() -> all(c -> done(catalog, c), waiting) || !all(c -> asked(catalog, c), waiting), workspace)
    end
    return published(workspace)
end

"""
    revision(workspace, ids) -> UInt

A number that changes when `materialize_items` would deliver other values for `ids`: a value has a
later version, or its latest version was computed again. A visualizer keeps the number it computed
its value with, and computes the value again when it differs.
"""
revision(workspace::Workspace, ids::AbstractVector{<:AbstractString})::UInt = foldl(ids; init=UInt(0)) do seed, x
    n = workspace.catalog.ids[x]
    hash(revision(workspace.catalog, isnone(n) ? NO_COMPUTATION : workspace.catalog.versions.latest[n]), hash(x, seed))
end

"""
    work_counts(workspace) -> (completed, total, running)

The jobs that ended, all jobs (ended, running and waiting), and the jobs that run now, as the
bookkeeper last counted them.
"""
work_counts(workspace::Workspace) = @atomic workspace.work
