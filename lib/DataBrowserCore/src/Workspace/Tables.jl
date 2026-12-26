# The *catalog* of a workspace, its tables of items, computations and values, and the types that
# carry jobs between its tasks. One task, the *bookkeeper*, is the only writer of every table
# ([`Engine.jl`](Engine.md)); the *workers* run the project's code, and windows and scripts read the
# tables without a lock.
#
# Each table is a set of columns, as in a spreadsheet, and a key is a position in them. Each table
# has a key type of its own, so a key of one table cannot index the columns of another:
#
# | Table          | Key              | One entry for each                                            |
# |:---------------|:-----------------|:--------------------------------------------------------------|
# | items          | `IdKey`          | id that the workspace saw: an item, a source item             |
# | computations   | `ComputationKey` | computation: a `read`, a `process`, an `evaluate`             |
# | edges          | `EdgeKey`        | edge: a computation that reads the result of another          |
# | values         | `ItemKey`        | value that a computation gave, one version of an item         |

"""
    Key

The key of an entry of one of the tables of the catalog: its position in the columns of that
table, from 1. Each table has its own subtype, and the key 0 of each, such as `NO_COMPUTATION`,
stands for no entry.
"""
abstract type Key end

"""
    IdKey(index)

The key of an id that the workspace saw, an item or a source item: its position in the table of
items. An id keeps its key until the workspace closes.
"""
struct IdKey <: Key
    index::Int32
end

"""
    ComputationKey(index)

The key of a computation of a workspace: its position in the table of computations, so
`ComputationKey(3)` is the third. The key of a computation stays the same in the next session,
because the workspace saves its tables when it closes. Among the arguments of a computation, it
stands for the result of that computation.
"""
struct ComputationKey <: Key
    index::Int32
end

"""
    EdgeKey(index)

The key of an edge, which says that one computation reads the result of another: its position in
the table of edges.
"""
struct EdgeKey <: Key
    index::Int32
end

"""
    ItemKey(index)

The key of one value that a computation gave: each value has its own key, also when two
computations give values with the same id, as two versions of one item. Among the arguments of a
computation, it stands for that value.
"""
struct ItemKey <: Key
    index::Int32
end

# The key of no entry of each table: a column holds it where it refers to no id, computation, edge
# or value.
const NO_ID, NO_COMPUTATION, NO_EDGE, NO_ITEM = IdKey(0), ComputationKey(0), EdgeKey(0), ItemKey(0)

# The metadata of the row of an item without a value (see `row!`), which no caller changes.
const NO_METADATA = SavedMetadata()
Base.isless(a::K, b::K) where {K<:Key} = a.index < b.index
# Whether `key` is the key of no entry.
isnone(key::Key) = key.index == 0
# A typed key never equals an integer, so a comparison of the two is a mistake.
Base.:(==)(a::Key, b::Integer) = throw(ArgumentError("cannot compare the key $a with the integer $b"))
Base.:(==)(a::Integer, b::Key) = b == a
Base.isequal(a::Key, b::Integer) = a == b
Base.isequal(a::Integer, b::Key) = b == a

"""
    eachkey(K, last)

The keys of type `K` from 1 to `last`, as a vector: `eachkey(ComputationKey, 3)` holds the first
three computations.
"""
struct KeyRange{K<:Key} <: AbstractVector{K}
    last::Int32
end
eachkey(::Type{K}, last::Integer) where {K<:Key} = KeyRange{K}(Int32(last))
Base.size(keys::KeyRange) = (Int(keys.last),)
Base.getindex(keys::KeyRange{K}, n::Int) where {K} = K(Int32(n))

"""
    Changes()

The keys of one table that the bookkeeper wrote since it last handed them to `catalog.lmdb` (see
[`Catalog.jl`](Catalog.md)), each key once. `mark!(changes, key)` adds a key, the bookkeeper reads
`changes.keys`, and `empty!(changes)` starts again from none.
"""
struct Changes
    marked::BitVector
    keys::Vector{Int32}
end
Changes() = Changes(falses(0), Int32[])

mark!(changes::Changes, key::Key)::Nothing = mark!(changes, key.index)
function mark!(changes::Changes, key::Integer)::Nothing
    marked = changes.marked
    if key > length(marked)
        had = length(marked)
        resize!(marked, max(Int(key), 2had, 1024))
        marked[had+1:end] .= false
    end
    @inbounds marked[key] && return nothing
    @inbounds marked[key] = true
    push!(changes.keys, key)
    return nothing
end

Base.isempty(changes::Changes) = isempty(changes.keys)
function Base.empty!(changes::Changes)::Changes
    for key in changes.keys
        @inbounds changes.marked[key] = false
    end
    empty!(changes.keys)
    return changes
end

# The cells in each page of a column.
const PAGE_BITS = 12
const PAGE = 1 << PAGE_BITS

"""
    Saved(pages, read)

The pages of a table that `catalog.lmdb` saved and that no task has read yet, which the columns of
the table share (see [`Column`](@ref)). The first task that reads or writes a cell of such a page
calls `read(keys)`, which decodes the saved entries of the keys `keys` into every column of the
table, with `store!`; meanwhile the other tasks wait for it. A table opens with `pages` pages
unread.
"""
mutable struct Saved
    const unread::AtomicMemory{Bool}
    const lock::ReentrantLock
    ## Decodes the entries of a range of keys; `nothing` once the file is closed, when the pages
    ## that are still unread give the default of each cell.
    read::Any
    ## The pages that the task holding `lock` reads: when the task reads or writes a cell of one of
    ## them meanwhile, it goes on.
    const reading::Vector{Int}
end
function Saved(pages::Integer, read)
    unread = AtomicMemory{Bool}(undef, pages)
    foreach(n -> @atomic(unread[n] = true), 1:pages)
    return Saved(unread, ReentrantLock(), read, Int[])
end

# Whether no task has read the page of the cell `key` of `column` from `catalog.lmdb` yet, so that
# the file holds the cell as it is.
function is_unread(column::AbstractVector, key::Integer)::Bool
    saved, page = column.saved, (Int(key) - 1) >> PAGE_BITS + 1
    return saved !== nothing && page <= length(saved.unread) && @atomic(:acquire, saved.unread[page])
end

# Read the page `page` of the table of `saved` unless a task read it already.
@inline function read_page!(saved::Saved, page::Int)::Nothing
    (1 <= page <= length(saved.unread) && @atomic(:acquire, saved.unread[page])) || return nothing
    return read_unread_page!(saved, page)
end
@noinline function read_unread_page!(saved::Saved, page::Int)::Nothing
    @lock saved.lock begin
        (page in saved.reading || !@atomic(saved.unread[page])) && return nothing
        push!(saved.reading, page)
        try
            ## TODO(catalog): an entry that cannot be read leaves the defaults in the cells of its
            ## page, and the next session reads the page again.
            read = saved.read
            read === nothing || try
                read(PAGE * (page - 1) + 1:PAGE * page)
            catch error
                @error "Some items of the catalog cannot be read: they are left out" exception=(error, catch_backtrace())
            end
        finally
            pop!(saved.reading)
        end
        @atomic :release saved.unread[page] = false
    end
    return nothing
end

"""
    Column{T,K}(default)

A column of a table: one cell of type `T` for each key of type `K`, `K(1)`, `K(2)`, `K(3)`…, and
`default` in each cell that was never written. A column that `catalog.lmdb` saves marks each key written in the `Changes` of its
table. The bookkeeper writes the cells with `column[key] = value`; any task reads them
with `column[key]`, without a lock. The column keeps its cells in pages of fixed size that never
move, and a new page goes into a new list of pages, which replaces the old one in one atomic step,
so a reader never sees a cell move. A reader can see the cells of a change that the bookkeeper has
only half made, so a reader reads each cell once, and asks the bookkeeper for answers that must
agree with each other.

A column of a table that `catalog.lmdb` saved reads each page of its cells from the file the first
time that a task reads or writes a cell of the page (see [`Saved`](@ref)).
"""
mutable struct Column{T,K} <: AbstractVector{T}
    @atomic pages::Memory{Memory{T}}
    @atomic length::Int
    const default::T
    changes::Union{Nothing,Changes}
    saved::Union{Nothing,Saved}
    ## A page of defaults that stands for every page without a written cell, so that a column whose
    ## last page is read first makes that page alone.
    blank::Memory{T}
end
Column{T,K}(default, changes::Union{Nothing,Changes}=nothing) where {T,K} =
    Column{T,K}(Memory{Memory{T}}(undef, 0), 0, default, changes, nothing, Memory{T}(undef, 0))

Base.size(column::Column) = (@atomic(:acquire, column.length),)
Base.IndexStyle(::Type{<:Column}) = IndexLinear()

@inline Base.getindex(column::Column{T,K}, key::K) where {T,K<:Key} = column[key.index]
@inline function Base.getindex(column::Column{T}, key::Integer)::T where {T}
    at = Int(key) - 1
    page = at >> PAGE_BITS + 1
    saved = column.saved
    saved === nothing || read_page!(saved, page)
    pages = @atomic :acquire column.pages
    (at < 0 || page > length(pages)) && return column.default
    return @inbounds pages[page][at & (PAGE - 1) + 1]
end

Base.setindex!(column::Column{T,K}, value, key::K) where {T,K<:Key} = setindex!(column, value, key.index)
function Base.setindex!(column::Column{T}, value, key::Integer) where {T}
    saved = column.saved
    saved === nothing || read_page!(saved, (Int(key) - 1) >> PAGE_BITS + 1)
    ## A cell that keeps its value leaves the entry as `catalog.lmdb` saved it.
    changes = column.changes
    store!(column, value, key) && changes !== nothing && mark!(changes, key)
    return column
end

# Write the cell `key` of `column` without reading its page from `catalog.lmdb` and without
# marking it, as reading the page does, and give whether the cell changed.
function store!(column::Column{T}, value, key::Integer)::Bool where {T}
    pages = column.pages
    at = Int(key) - 1
    page = at >> PAGE_BITS + 1
    if page > length(pages) || @inbounds(pages[page]) === column.blank
        ## A task that reads a page from `catalog.lmdb` adds pages too, under the lock of `saved`.
        saved = column.saved
        pages = saved === nothing ? add_page!(column, page) : @lock(saved.lock, add_page!(column, page))
    end
    cells = @inbounds pages[page]
    before = @inbounds cells[at & (PAGE - 1) + 1]
    @inbounds cells[at & (PAGE - 1) + 1] = value
    key > column.length && @atomic column.length max Int(key)
    return @inbounds(cells[at & (PAGE - 1) + 1]) !== before
end

# The pages of `column`, with the page `page`, in which cells can be written.
function add_page!(column::Column{T}, page::Int)::Memory{Memory{T}} where {T}
    pages = column.pages
    page <= length(pages) && pages[page] !== column.blank && return pages
    page > length(pages) + 1 && isempty(column.blank) && (column.blank = fill!(Memory{T}(undef, PAGE), column.default))
    added = Memory{Memory{T}}(undef, max(page, length(pages)))
    copyto!(added, pages)
    foreach(n -> added[n] = column.blank, length(pages)+1:page-1)
    added[page] = fill!(Memory{T}(undef, PAGE), column.default)
    @atomic :release column.pages = added
    return added
end

# A column with the cells of `column`, of the wider type `T`: the bookkeeper replaces a column of
# metadata with it when a value of another type comes.
function Base.convert(::Type{Column{T}}, column::Column{S,K}) where {T,S,K}
    wider = Column{T,K}(column.default, column.changes)
    for key in 1:length(column)
        wider[key] = column[key]
    end
    return wider
end

"""
    PagedDict{K,V}()

A dictionary whose entries `catalog.lmdb` saved and that reads them a page of keys at a time, as a
[`Column`](@ref) reads its cells: the first time that the bookkeeper asks for a key of a page,
`saved` reads the entries of all its keys. Only the bookkeeper uses it.
"""
mutable struct PagedDict{K<:Key,V}
    const entries::Dict{K,V}
    saved::Union{Nothing,Saved}
end
PagedDict{K,V}() where {K,V} = PagedDict{K,V}(Dict{K,V}(), nothing)
# The entries, after reading the page of `key`.
function entries(dict::PagedDict, key::Key)
    dict.saved === nothing || read_page!(dict.saved, (Int(key.index) - 1) >> PAGE_BITS + 1)
    return dict.entries
end
Base.get(dict::PagedDict, key::Key, default) = get(entries(dict, key), key, default)
Base.get!(f::Base.Callable, dict::PagedDict, key::Key) = get!(f, entries(dict, key), key)
Base.haskey(dict::PagedDict, key::Key) = haskey(entries(dict, key), key)
Base.getindex(dict::PagedDict, key::Key) = entries(dict, key)[key]
Base.setindex!(dict::PagedDict, value, key::Key) = (entries(dict, key)[key] = value; dict)
Base.delete!(dict::PagedDict, key::Key) = (delete!(entries(dict, key), key); dict)

"""
    Links(first)

For each key of a table, a list of keys that is usually empty or holds one or two keys, as
the groups of an item: the first two keys in [`Column`](@ref)s, and the others, in the rare case
that there are more, as a vector in a third column. `links[key]` gives the list, `push!(links, key, n)` adds a
key at its end and `delete!(links, key, n)` removes it. Only the bookkeeper reads and writes it,
except the column `first`, which any task can read.
"""
struct Links{K,V}
    first::Column{V,K}
    second::Column{V,K}
    ## A new vector at each change, as the default vector is shared.
    more::Column{Vector{V},K}
end
Links(first::Column{V,K}) where {V,K} = Links(first, Column{V,K}(first.default, first.changes), Column{Vector{V},K}(V[], first.changes))
# The columns of `links`, which the table of its keys reads from `catalog.lmdb` (see `Saved`).
columns(links::Links) = (links.first, links.second, links.more)

"""The keys linked to one key of [`Links`](@ref), first the two in the columns."""
struct Linked{K,V} <: AbstractVector{V}
    links::Links{K,V}
    key::K
end
Base.getindex(links::Links{K}, key::K) where {K} = Linked(links, key)
Base.size(found::Linked) = (isnone(found.links.first[found.key]) ? 0 : isnone(found.links.second[found.key]) ? 1 :
    2 + length(found.links.more[found.key]),)
Base.getindex(found::Linked, n::Int) = n == 1 ? found.links.first[found.key] : n == 2 ? found.links.second[found.key] :
    found.links.more[found.key][n - 2]
Base.setindex!(found::Linked, value, n::Int) = n == 1 ? (found.links.first[found.key] = value) :
    n == 2 ? (found.links.second[found.key] = value) : (found.links.more[found.key] = setindex!(copy(found.links.more[found.key]), value, n - 2))
Base.isempty(found::Linked) = isnone(found.links.first[found.key])
Base.haskey(links::Links{K}, key::K) where {K} = !isnone(links.first[key])

function Base.push!(links::Links{K,V}, key::K, n)::Links where {K,V}
    if isnone(links.first[key])
        links.first[key] = n
    elseif isnone(links.second[key])
        links.second[key] = n
    else
        links.more[key] = push!(copy(links.more[key]), n)
    end
    return links
end

function Base.delete!(links::Links{K,V}, key::K, n)::Links where {K,V}
    found = links[key]
    ## A loop, so that `found` stays on the stack.
    at = 0
    for m in 1:length(found)
        found[m] == n && (at = m; break)
    end
    at == 0 && return links
    ## Each later key moves up one place, and the last place empties.
    last = length(found)
    for m in at:last-1
        found[m] = found[m + 1]
    end
    if last <= 2
        found[last] = links.first.default
    else
        more = links.more[key][1:end-1]
        links.more[key] = isempty(more) ? links.more.default : more
    end
    return links
end

"""
    Chain(next, first)

A list of keys that a column links: `first`, then `next[first]`, and so on until 0, as the
values of a computation follow each other in `next_value`. A loop walks it without a vector, and
reads the next key before the body runs, so the body can unlink the current one.
"""
struct Chain{K<:Key}
    next::Column{K,K}
    first::K
end
Base.iterate(chain::Chain{K}, v::K=chain.first) where {K} = isnone(v) ? nothing : (v, chain.next[v])
Base.IteratorSize(::Type{<:Chain}) = Base.SizeUnknown()
Base.eltype(::Type{Chain{K}}) where {K} = K


"""
    NoResult

The type of the value of a version without a result: a computation that did not run yet, or that
failed. No method of `process` takes it, whatever the methods of the project. Its key is
`NO_ITEM`, at which every cell of the values holds its default.
"""
struct NoResult end

"""
    State

The state of a computation:

- `MISSING`: it never ran;
- `STALE`: its code, an input, or the source item that it reads changed since it ran;
- `COMPUTED`: it ran with its current code, on the current results of its inputs;
- `ERRORED`: it ran like a computed one, and threw an error, or an input failed. It runs again
  only when it becomes stale.
- `REMOVED`: it left the workspace; its key goes to a later computation.
"""
@enum State::UInt8 MISSING STALE COMPUTED ERRORED REMOVED

"""
How far the work for a computation is, and so for each item whose latest version it gives. See
[`readiness`](@ref).

- `CURRENT`: its latest version is current.
- `WORKING`: a result that is not current is wanted or requested, or its job runs.
- `UNPROCESSED`: its latest version never had a result and nothing wants or requests it.
- `OUTDATED`: its latest version had a result or failed, an input changed since, and nothing wants
  or requests it.
- `FAILED`: a computation failed, or one that it needs failed.
"""
@enum Readiness::UInt8 CURRENT WORKING UNPROCESSED OUTDATED FAILED

# The kinds of computations: the read of a source item, or of the source (the source group), the
# three calls of `process` (see [`Pipeline.jl`](Pipeline.md)), a computation given to `evaluate`, and
# a computation that `workspace[id] = view(item, indices...)` assigns to an item.
const READ, PROCESS, GROUP, MEMBER, EVALUATE, ASSIGNED = 0x00, 0x01, 0x02, 0x03, 0x04, 0x05

"""
    Latest(id)

Among the arguments of a computation assigned to an item (see `assign!`), the latest version of
the item `id`: the computation takes the value of that version when it runs, and becomes stale when
the item gets a later version, as a call of `process` follows a new result of the version that it
takes.
"""
struct Latest
    id::String
end

"""
The computations of the pipeline that take values of one type, as the status window of a client
shows them: how many reads and how many calls of `process` are in each state, `MISSING`, `STALE`,
`COMPUTED` and `ERRORED`, and the seconds that their jobs took in this session, with the number of
these jobs. A read takes a source item, and a call of `process` takes an item.
"""
mutable struct TypeCounts
    const reads::Vector{Int}
    const processes::Vector{Int}
    seconds::Float64
    jobs::Int
end
TypeCounts() = TypeCounts(zeros(Int, 4), zeros(Int, 4), 0.0, 0)
Base.copy(x::TypeCounts) = TypeCounts(copy(x.reads), copy(x.processes), x.seconds, x.jobs)

# The highest priority of a job, for what a click or a scroll in a window needs at once: the output of a
# view, and the part of the data of an item that the user selects.
const IMMEDIATE = 0x04
# The priority of what a window shows or a script asks for and the code of the project computes, such as
# the items that the user selects. Background work has lower numbers, which the catalog gives (see
# `want!`), and 0 means that nobody wants a computation.
const INTERACTIVE = 0x03

"""
The code that the computations of one signature run: the function and its name, the roots that
[`code_roots`](@ref) gives, the world they were read in, and their code revision.
"""
mutable struct Code
    const f::Any
    const name::String
    const roots::Vector
    const world::UInt
    const revision::CodeRevision
end

"""
    ProcessMethods(project, T)

What the methods of `process` of `project` say about the values of the type `T`: whether one takes
a `T` alone (`alone`); the type of the member values that one takes after a `T`, as a group, or
`nothing` (`member_type`); whether one may take a `T` and a group (`with_group`); and, for each
type of group asked about, whether one takes a `T` and a group of that type (`groups`, see
[`takes`](@ref)). The workspace asks once for each type, and again after a code change (see
[`check_code!`](@ref)). It looks at the latest methods, also when the caller runs in an older world,
as code that defines the methods of a project and opens its workspace in one function.
"""
mutable struct ProcessMethods
    const project::Any
    const T::Type
    const alone::Bool
    const member_type::Union{Nothing,Type}
    const with_group::Bool
    const groups::IdDict{Type,Bool}
end
ProcessMethods(project, T::Type) = Base.invokelatest() do
    P = typeof(project)
    ProcessMethods(project, T, hasmethod(process, Tuple{P,T}), member_type(process, P, T),
        !isempty(methods(process, Tuple{P,T,Any})), IdDict{Type,Bool}())
end
ProcessMethods(project, ::Type{NoResult}) = ProcessMethods(project, NoResult, false, nothing, false, IdDict{Type,Bool}())
Base.:(==)(a::ProcessMethods, b::ProcessMethods) = a.T === b.T && a.alone == b.alone &&
    a.member_type === b.member_type && a.with_group == b.with_group && a.groups == b.groups

# The revision of what the methods of `process` say about a type of value, the same in every
# session, so that `catalog.lmdb` can save it.
method_revision(found::ProcessMethods)::UInt64 = stable_hash(string(found.alone, " ", found.member_type, " ", found.with_group))

"""
    takes(found::ProcessMethods, G) -> Bool

Whether a method of `process` takes a value of the type of `found` and a group of type `G`.
"""
takes(found::ProcessMethods, G::Type)::Bool = found.with_group && get!(found.groups, G) do
    Base.invokelatest(hasmethod, process, Tuple{typeof(found.project),found.T,G})
end
takes(::ProcessMethods, ::Type{NoResult}) = false

"""
The member values that a group process takes: the values of type `T` of the members of its group,
and for a member that is a group without one, those of its members, and so on below them. For each
id that it reaches, `versions` holds the edge to the computation of the version that it takes (see
[`add_edge!`](@ref)), or `NO_EDGE` when it takes none or takes the members of the group in its place; the
revision of the value that it takes; and the number of ids above that lead to it. `revision` is the
sum of these revisions, so that it follows the change of one member value at once, whatever the
number of members, and whatever their order.
"""
mutable struct GroupCallMembers
    T::Type
    versions::Dict{IdKey,@NamedTuple{edge::EdgeKey, term::UInt64, paths::Int32}}
    revision::UInt64
end

"""
The values of one id that come from computations that take no version of it, when there are two or
more: how many there are, how many have the hash `hash` (0 when no hash is known yet), the
computation that stands for them when they are one shared value, whether they conflict, and whether
the shared value is the latest value of the id, so that every computation that gives it states its
memberships.
"""
mutable struct SharedRoots
    count::Int32
    matching::Int32
    hash::UInt64
    rep::ComputationKey
    conflicted::Bool
    shared_on::Bool
end

"""
    IdTable()

The table of ids of a workspace: maps each string id to its [`IdKey`](@ref), and back. `ids[id]`
gives the key of `id`, or `NO_ID` when the workspace never saw it; `ids[x]` gives the id with the
key `x` without a lock; `get!(ids, id)` assigns the next key to a new id.

The keys of the ids that `catalog.lmdb` saved come from the file the first time that a task asks
for them, through `find`, and the keys that `get!` assigned since the last batch wait in `added`
for the next batch (see `take_batch!`).
"""
mutable struct IdTable
    const to_key::Dict{String,IdKey}
    const to_id::Column{String,IdKey}
    const lock::ReentrantLock
    const added::Vector{IdKey}
    ## The key that `catalog.lmdb` saved for an id, or `NO_ID`; `nothing` without a file.
    find::Any
end
IdTable() = IdTable(Dict{String,IdKey}(), Column{String,IdKey}(""), ReentrantLock(), IdKey[], nothing)
Base.getindex(ids::IdTable, x::IdKey)::String = ids.to_id[x]
Base.length(ids::IdTable) = length(ids.to_id)
function Base.getindex(ids::IdTable, x::AbstractString)::IdKey
    @lock ids.lock begin
        found = get(ids.to_key, x, NO_ID)
        if isnone(found) && ids.find !== nothing
            found = ids.find(x)::IdKey
            isnone(found) || (ids.to_key[String(x)] = found)
        end
        return found
    end
end
function Base.get!(ids::IdTable, x::AbstractString)::IdKey
    @lock ids.lock begin
        found = ids[x]
        isnone(found) || return found
        s = String(x)
        found = ids.to_key[s] = IdKey(length(ids.to_id) + 1)
        ids.to_id[found] = s
        push!(ids.added, found)
        return found
    end
end

"""
    VersionTable()

The versions of each item, ordered from deepest to shallowest: the latest version in `latest`,
earlier versions after it in `links`, and the count of items with at least one version in `items_count`.
`versions[x]` lists the version computations of item `x`; `push!(versions, x, c, depth)` inserts
`c` by its depth; `delete!(versions, x, c)` removes it.
"""
mutable struct VersionTable
    const latest::Column{ComputationKey,IdKey}
    const links::Links{IdKey,ComputationKey}
    items_count::Int
end
VersionTable(links::Links{IdKey,ComputationKey}) = VersionTable(links.first, links, 0)

Base.length(table::VersionTable) = table.items_count
Base.getindex(table::VersionTable, x::IdKey) = table.links[x]

function Base.push!(table::VersionTable, x::IdKey, c::ComputationKey, depth::Column{Int32,ComputationKey})::VersionTable
    found = table[x]
    isempty(found) && (table.items_count += 1)
    push!(table.links, x, c)
    ## `c` moves up before the versions that are not deeper.
    at = length(found)
    while at > 1 && depth[found[at - 1]] <= depth[c]
        found[at] = found[at - 1]
        at -= 1
    end
    found[at] = c
    return table
end

function Base.delete!(table::VersionTable, x::IdKey, c::ComputationKey)::VersionTable
    c in table[x] || return table
    delete!(table.links, x, c)
    isnone(table.latest[x]) && (table.items_count -= 1)
    return table
end

"""
    PriorityQueue(levels)

Computations waiting to run, by their priorities from 1 to `levels`, highest first.
`push!(queue, c, priority)` places `c` in `priority` (or removes it when `priority == 0`), and sets
`queue.rush` for `INTERACTIVE` and higher priorities. `pop!(queue, lowest=1)` returns the
computation of highest priority, at least `lowest`, skipping stale entries. `delete!(queue, c)`
removes `c`; `c in queue` reports whether `c` is queued.
"""
mutable struct PriorityQueue
    const buckets::Vector{Vector{ComputationKey}}
    const level::Column{UInt8,ComputationKey}
    count::Int
    rush::Bool
end
PriorityQueue(levels::Integer) = PriorityQueue([ComputationKey[] for _ in 1:levels], Column{UInt8,ComputationKey}(0x00), 0, false)

Base.length(queue::PriorityQueue) = queue.count
Base.isempty(queue::PriorityQueue) = queue.count == 0
Base.in(c::ComputationKey, queue::PriorityQueue)::Bool = queue.level[c] != 0

function Base.push!(queue::PriorityQueue, c::ComputationKey, p::UInt8)::PriorityQueue
    p >= INTERACTIVE && (queue.rush = true)
    queue.level[c] == p && return queue
    (queue.level[c] == 0) == (p == 0) || (queue.count += p == 0 ? -1 : 1)
    queue.level[c] = p
    p == 0 || push!(queue.buckets[p], c)
    return queue
end

function Base.delete!(queue::PriorityQueue, c::ComputationKey)::PriorityQueue
    queue.level[c] == 0 && return queue
    queue.count -= 1
    queue.level[c] = 0x00
    return queue
end

function Base.pop!(queue::PriorityQueue, lowest::Integer=1)::ComputationKey
    for level in length(queue.buckets):-1:lowest
        bucket = queue.buckets[level]
        while !isempty(bucket)
            c = pop!(bucket)
            queue.level[c] == level || continue
            queue.level[c] = 0x00
            queue.count -= 1
            return c
        end
    end
    return NO_COMPUTATION
end

"""
    Stores(project, folder, cache, config)

The stores chosen by `project` for each value type, whose files are in `folder`, opened lazily under a lock.
`stores[T]` returns the store for values of type `T`, the cache of the workspace, `cache`, when
the project chooses none (see [`Consumers.jl`](Consumers.md)), or `nothing` when values of `T` are
made each time something takes them; `close(stores)` closes all opened stores.
"""
struct Stores
    project::AbstractProject
    folder::String
    cache_files::WorkspaceCache
    by_type::IdDict{Type,Union{Nothing,AbstractStore}}
    cache::MemoryCache
    lock::ReentrantLock
    ## For the write limits of each `DuckDBStore` that opens.
    config::ProjectConfig
end
Stores(project::AbstractProject, folder::String, cache_files::WorkspaceCache, config::ProjectConfig) =
    Stores(project, folder, cache_files, IdDict{Type,Union{Nothing,AbstractStore}}(), MemoryCache(), ReentrantLock(), config)

# ## The bookkeeper and the workers

"""
A number that one task writes and another reads, alone on its cache line, with the writer's last
view of the other side's number in `seen`.
"""
mutable struct Counter
    @atomic value::Int
    seen::Int
    const pad::NTuple{14,Int}
end
Counter() = Counter(0, 0, ntuple(_ -> 0, 14))

"""
    Ring{T}(capacity)

A queue of fixed `capacity`, a power of two, with one task that pushes and one task that pops:
neither takes a lock. `trypush!` gives `false` when it is full, and `trypop!` gives `nothing` when
it is empty. The entries sit in the memory of the queue, so a push allocates nothing.
"""
struct Ring{T}
    buffer::Memory{T}
    mask::Int
    head::Counter
    tail::Counter
end
Ring{T}(capacity::Int, empty::T) where {T} = (@assert ispow2(capacity);
    Ring{T}(fill!(Memory{T}(undef, capacity), empty), capacity - 1, Counter(), Counter()))

"""
    Arguments(first, second[, third])

The arguments of a job, `count` of them: the first three in fields of their own, and the others in
`more`. So a job of up to three arguments, as each `read` and `process` is, allocates no vector.
Each argument keeps its own box, which the project, a source and a stored value already have, so
that a job of any project needs no new tuple of their types.
"""
struct Arguments
    count::Int
    first::Any
    second::Any
    third::Any
    more::Vector{Any}
end
const NO_MORE = Any[]
Arguments() = Arguments(0, nothing, nothing, nothing, NO_MORE)
Arguments(first, second) = Arguments(2, first, second, nothing, NO_MORE)
Arguments(first, second, third) = Arguments(3, first, second, third, NO_MORE)
# The arguments `f(x)` for each `x` in `xs`.
function collect_arguments(f, xs)::Arguments
    count = length(xs)
    return Arguments(count, count >= 1 ? f(xs[1]) : nothing, count >= 2 ? f(xs[2]) : nothing,
        count >= 3 ? f(xs[3]) : nothing, count > 3 ? Any[f(xs[i]) for i in 4:count] : NO_MORE)
end
Base.getindex(a::Arguments, i::Int) = i == 1 ? a.first : i == 2 ? a.second : i == 3 ? a.third : a.more[i - 3]

"""
    call_latest(f, arguments::Arguments, settings)

Call `f(arguments...; settings...)` in the latest world. With three arguments or fewer, the call
passes the fields of `arguments` one by one, which allocates nothing.
"""
function call_latest(@nospecialize(f), a::Arguments, @nospecialize(settings))
    isempty(settings) || return Base.invokelatest(f, (a[i] for i in 1:a.count)...; settings...)
    a.count == 0 && return Base.invokelatest(f)
    a.count == 1 && return Base.invokelatest(f, a.first)
    a.count == 2 && return Base.invokelatest(f, a.first, a.second)
    a.count == 3 && return Base.invokelatest(f, a.first, a.second, a.third)
    return Base.invokelatest(f, a.first, a.second, a.third, a.more...)
end

"""
One job that the bookkeeper gives a worker: the computation `computation`, its kind, and the call
to make, `f(arguments...; settings...)`, with each argument as a [`Stored`](@ref) to read from the
stores. `previous` is the last result of the computation as a `Stored`, for the `isequal` cutoff, or
`nothing`. A job of kind `DESCRIBE` only describes the values of `previous` again. `revision` is the
revision of the result the job gives, and `result` the revision of the result the computation has
now, under which its values stay when the job gives a result `isequal` to it.
"""
struct Job
    computation::ComputationKey
    kind::UInt8
    f::Any
    arguments::Arguments
    settings::Any
    previous::Any
    revision::UInt64
    result::UInt64
end
const NO_JOB = Job(NO_COMPUTATION, 0x00, nothing, Arguments(), (;), nothing, 0, 0)

# A job that only describes values again: their labels, ids, members, metadata and `eager`.
const DESCRIBE = 0x06

# A job that makes a result again that left its store or the cache, for a view or a script (see `Remake`).
const REMAKE = 0x07

"""
The result of a computation that left its store or the cache, while it is made again: the job that
makes it, and `places`, the revision of each of its values by their ids. The task that
sets `claimed` first makes it, so that it is made once, and the others wait for `done`. The task of a
view or a script first waits for `turn`, which comes when a worker made the result, or stops.
`takers` counts them, and `result` is then `Some(result)`, or the exception.
"""
mutable struct Remake
    const job::Job
    const places::Dict{String,UInt64}
    @atomic claimed::Bool
    const turn::Base.Event
    const done::Base.Event
    takers::Int
    result::Any
end

# The code key of the list of the computations that failed, which `catalog.lmdb` keeps beside the
# lists of each code key (see `code_lists`).
const FAILED_LIST = (0xff, Int32(0), Int32(0))

"""
One value that a job gave, as the worker describes it: the value, its id and label; the ids that
[`members`](@ref) gives, or `nothing` for a value without a `members` method, and the ids that
[`groups`](@ref) gives, each sorted without repeats; its metadata, in the form that `catalog.duckdb`
saves, and whether it is [`eager`](@ref). For a `SubItem`, also the id of its parent, or `""`, and
where it is in the data of its parent (see [`positions`](@ref)).
"""
struct Out
    value::Any
    id::String
    label::String
    members::Union{Nothing,Vector{String}}
    groups::Vector{String}
    hash::UInt64
    metadata::SavedMetadata
    eager::Bool
    parent::String
    parentindices::Vector{Vector{StepRange{Int,Int}}}
end
# The ids of no groups, shared by the values that name none; the place of a value that is a part
# of no item; and the subitems of an item without subitems.
const NO_IDS = String[]
const NO_PARENTINDICES = Vector{StepRange{Int,Int}}[]
const NO_SUBITEMS = ItemKey[]
const NO_OUT = Out(nothing, "", "", nothing, NO_IDS, UInt64(0), NO_METADATA, false, "", NO_PARENTINDICES)

"""
    positions(index) -> Vector{StepRange{Int,Int}}

The positions of `index`, one index of what `parentindices` gives, as sorted ranges without
repeats: a range stays one range, and a list of positions becomes one range for each run of evenly
spaced positions, so `[1, 3, 5, 6]` becomes `[1:2:5, 6:1:6]`, and an integer one range of one
position.
"""
positions(index::Integer) = [Int(index):1:Int(index)]
positions(index::AbstractRange{<:Integer}) = isempty(index) ? StepRange{Int,Int}[] :
    [step(index) > 0 ? (Int(first(index)):Int(step(index)):Int(last(index))) : (Int(last(index)):Int(-step(index)):Int(first(index)))]
function positions(index::AbstractVector{<:Integer})
    ## Once sorted, `unique!` compares neighbours, and a list already sorted takes one pass of each.
    sorted = unique!(sort!(Vector{Int}(index)))
    found = StepRange{Int,Int}[]
    at = 1
    while at <= length(sorted)
        ## A run takes the step to the next position, and every later position at that step.
        stop = at == length(sorted) ? at : at + 1
        while stop < length(sorted) && sorted[stop + 1] - sorted[stop] == sorted[at + 1] - sorted[at]
            stop += 1
        end
        push!(found, sorted[at]:(stop == at ? 1 : sorted[at + 1] - sorted[at]):sorted[stop])
        at = stop + 1
    end
    return found
end

"""
How a job ended. `GAVE_RESULT`: its function returned a result. `FAILED_CALL`: its function, or the
description of a value it gave, threw. `STORE_REFUSED`: a store refused one of its values, which
fails the computation until the workspace opens again. `SOURCE_ITEM_LOST`: neither its store nor
its source could give the source item that a `read` takes. `REMADE`: the job made a result again
that had left its store (see `Remake`), which changes nothing in the catalog.
"""
@enum Ending::UInt8 GAVE_RESULT FAILED_CALL STORE_REFUSED SOURCE_ITEM_LOST REMADE

"""
The end of a job, as the worker gives it back: the job, how it ended (see `Ending`), how
many values it gave (in the ring `outs` of the worker, then in `more` once the ring was full), and
the execution of its function. A job that gave a result also has the result (for a computation of
the pipeline, the type of its result) and whether it is `isequal` to the last result. A job that
failed has the errors, as `current_exceptions()` gives them. A job whose source item was lost has
the id of that source item.

A `Done` is one concrete type, built by `gave_result`, `failed_call`,
`store_refused`, `source_item_lost` and `remade`, so that the queue of
ended jobs of a worker holds each `Done` in place and a job's end allocates nothing.
"""
struct Done
    job::Job
    ending::Ending
    outputs::Int32
    more::Union{Nothing,Vector{Out}}
    result::Any
    errors::Union{Nothing,Base.ExceptionStack}
    same::Bool
    lost::String
    execution::Union{Nothing,ComputationExecution}
end
gave_result(job::Job, outputs::Integer, more, @nospecialize(result), same::Bool, execution) =
    Done(job, GAVE_RESULT, outputs, more, result, nothing, same, "", execution)
failed_call(job::Job, outputs::Integer, more, errors::Base.ExceptionStack, execution) =
    Done(job, FAILED_CALL, outputs, more, nothing, errors, false, "", execution)
store_refused(job::Job, outputs::Integer, more, errors::Base.ExceptionStack, execution) =
    Done(job, STORE_REFUSED, outputs, more, nothing, errors, false, "", execution)
source_item_lost(job::Job, id::String) = Done(job, SOURCE_ITEM_LOST, 0, nothing, nothing, nothing, false, id, nothing)
remade(job::Job) = Done(job, REMADE, 0, nothing, nothing, nothing, false, "", nothing)
failed(done::Done)::Bool = done.ending == FAILED_CALL || done.ending == STORE_REFUSED
const NO_DONE = remade(NO_JOB)

"""
One worker task, with the jobs that the bookkeeper gives it and the jobs it gives back, each in a
[`Ring`](@ref), and the values of these jobs in `outs`. The worker sleeps on `wake` while it has no
job. `started` is the `time_ns` at the start of its current job, 0 between jobs, and `busy` the
nanoseconds of the jobs that it ran, for the timeline and the status. The worker accepts jobs of the priority `lowest`
or a higher one. `waiting` counts the waits of its job for other results, during which its task runs
the jobs that the wait needs (see [`nested_job!`](@ref)). `called` holds the [`call_types`](@ref) of
the calls that a worker of the interactive thread can make there, each with the number of code changes
before it (see [`do_job!`](@ref)).
"""
mutable struct Worker
    const lowest::UInt8
    @atomic waiting::Int
    const jobs::Ring{Job}
    const done::Ring{Done}
    const outs::Ring{Out}
    const wake::Base.Event
    @atomic sleeping::Bool
    @atomic stop::Bool
    @atomic started::UInt64
    @atomic busy::UInt64
    ## Owned by the worker: the job that it runs.
    job::Job
    ## For each slot of `jobs`, the position in the queue of the job that it holds, times 4, plus
    ## whether the job waits, was taken by the worker, taken back by the bookkeeper or stolen by
    ## another worker (see `claim`).
    const claims::AtomicMemory{UInt64}
    ## Owned by the bookkeeper: the number of jobs given and not given back, these jobs with their
    ## positions, in their order, and the values of the job given back last, popped from `outs`.
    out::Int
    const sent::Vector{Tuple{Int,Job}}
    const popped_outs::Vector{Out}
    task::Union{Nothing,Task}
    ## Owned by the worker.
    const called::Set{Tuple{Int,Vector{Any}}}
end

"""
The catalog of a workspace: the tables that the bookkeeper alone writes, the items by the keys of
their ids, the computations by their keys, the edges by their keys and the values by their keys, each
as [`Column`](@ref)s, and what belongs to them. See the page [`Engine.jl`](Engine.md).

The fields come in three parts:

- the *facts*, which nothing else gives, and which `catalog.lmdb` saves;
- the *indexes*, which the bookkeeper builds from the facts so that it finds things fast, and which
  `catalog.lmdb` saves too, so that opening builds almost nothing again (see `Catalog.jl`);
- the *session state*: what runs and what waits, which a new session starts
  again from nothing.
"""
mutable struct Catalog
    ## ━━ Facts ━━
    ## The key of each id, and the id of each key. An id keeps its key until the workspace
    ## closes. Only the id of each key is a fact: the key of each id is an index.
    const ids::IdTable
    ## For each id key: for a source item, its type, as the store of that type keeps the source
    ## item (see `Reported`), and `Nothing` for any other id; for a source, the ids of its source
    ## items, and `NO_IDS` for any other id; the `stable_hash` of the fingerprint of a source item;
    ## and the id key of the source that gives a source item, which is its own key for a source
    ## (see `is_source`), and 0 for any other id.
    const source_item_type::Column{Type,IdKey}
    const source_ids::Column{Vector{String},IdKey}
    const fingerprint::Column{UInt64,IdKey}
    const owner::Column{IdKey,IdKey}

    ## For each computation: its kind; the id key of the item whose version it takes (for a read,
    ## of its source item); the computation whose version it takes; the key of the value that it
    ## takes, and for a member process, the id key of the group and the key of the group value that
    ## it takes.
    const kind::Column{UInt8,ComputationKey}
    const target::Column{IdKey,ComputationKey}
    const input::Column{ComputationKey,ComputationKey}
    const argument::Column{ItemKey,ComputationKey}
    const group::Column{IdKey,ComputationKey}
    const group_value::Column{ItemKey,ComputationKey}
    ## Its state; a new session keeps only whether it is removed, ran or never ran.
    const state::Column{State,ComputationKey}
    ## Its revision, written when its job ends; the revision and the type of its result; the code
    ## revision of the description of its values (see `revision`).
    const revision::Column{UInt64,ComputationKey}
    const result::Column{UInt64,ComputationKey}
    const result_type::Column{Type,ComputationKey}
    const described::Column{UInt64,ComputationKey}
    ## The subject and the message of each failed computation; see `subject`.
    errors::Base.PersistentDict{ComputationKey,Pair{String,String}}
    ## For each group process, the member values that it takes.
    const group_members::PagedDict{ComputationKey,GroupCallMembers}
    ## The computations given to `evaluate`, by their keys.
    const computation::Dict{ComputationKey,Computation}
    ## For each item that a computation is assigned to (see `assign!`), this computation, by the id
    ## of the item. The bookkeeper replaces the dictionary, so every task can read it.
    @atomic assigned::Base.PersistentDict{String,Computation}

    ## The *edges*: each says that a computation, the reader, reads the result of another, the input.
    ## For each edge, its input and its reader, and whether it is *weak*, from a member version to a
    ## group process.
    const edge_input::Column{ComputationKey,EdgeKey}
    const edge_reader::Column{ComputationKey,EdgeKey}
    const weak::Column{Bool,EdgeKey}

    ## For each value: the key of its id; the computation that gave it; its type; the
    ## ids that its `members` and its `groups` give; whether the calls of `process` that take it run
    ## without being asked (see `eager`); for a `SubItem`, the id key of its parent and where it is
    ## in the data of the parent (see `positions`), or 0 and no ranges; its revision, under which the
    ## store of its type keeps it; its hash, for a group or a value described again.
    const idkey::Column{IdKey,ItemKey}
    const maker::Column{ComputationKey,ItemKey}
    const value_type::Column{Type,ItemKey}
    const value_members::Column{Union{Nothing,Vector{String}},ItemKey}
    const value_groups::Column{Vector{String},ItemKey}
    const value_eager::Column{Bool,ItemKey}
    const value_parent::Column{IdKey,ItemKey}
    const value_parentindices::Column{Vector{Vector{StepRange{Int,Int}}},ItemKey}
    const value_revision::Column{UInt64,ItemKey}
    const value_hash::Column{UInt64,ItemKey}
    ## The metadata names of each value with the types of their values, as the number of a
    ## signature, or 0 for none. Each signature is listed once, with the number of values that have
    ## it; `name_types` counts the signatures that values have by name and type. A name with values
    ## of two types is in conflict (see `update_conflicts!`), and `changed_names` holds the names
    ## whose conflict started or ended since the bookkeeper last followed them (see `follow_names!`).
    const value_signature::Column{Int32,ItemKey}
    const metadata_signatures::Vector{Vector{Pair{Symbol,Type}}}
    const signature_numbers::Dict{Vector{Pair{Symbol,Type}},Int32}
    const signature_counts::Vector{Int}
    const name_types::Dict{Symbol,Dict{Type,Int}}
    const changed_names::Set{Symbol}
    ## The type of the column of each metadata name in `catalog.duckdb`. A row leaves out a value of
    ## another type, which only a name in conflict has (see `column_metadata`).
    const column_types::Dict{Symbol,Type}
    ## The code revision of the read or the process of each kind, type number and source, under the
    ## keys of `codes`, as the computations that run it last saw it; and the revision of what the
    ## methods of `process` say about each type of value, by type number, as the last session saw it.
    ## Opening compares both with the code of the new session (see `confirm_code!`).
    const code_revisions::Dict{Tuple{UInt8,Int32,Int32},UInt64}
    const method_revisions::Vector{UInt64}

    ## ━━ Indexes ━━
    ## The versions of each item, latest first, and the count of items with at least one version.
    const versions::VersionTable
    ## For each id key: the key of its latest value that has a result; the type of that value; the id key of the source item that it comes from; the read of a source item; the
    ## first value of the id among the values of the computations, the others following through
    ## `next_claim`.
    const value::Column{ItemKey,IdKey}
    ## The value whose label and metadata the row of each item in `catalog.duckdb` holds, or
    ## `NO_ITEM` for a row with a label alone. An item whose latest value becomes one without a row
    ## has that value described again (see `sync_item_row!`).
    const row_value::Column{ItemKey,IdKey}
    const type::Column{Type,IdKey}
    const source::Column{IdKey,IdKey}
    const read::Column{ComputationKey,IdKey}
    const claims::Column{ItemKey,IdKey}
    ## The *memberships*, pairs of a member and a group, both by their id keys (see
    ## [`Pipeline.jl`](Pipeline.md)): for each member, the groups of the memberships that more than
    ## one value states, with how many do, in a new vector at each change;
    ## for each value, the memberships that it states, sorted. For each id, the groups in which it
    ## has a membership, and for each group, its members as they joined in `propagate!`. For each
    ## id, the groups that hold it, also through its source item, and the group processes that
    ## take it.
    const memberships::Column{Vector{Tuple{IdKey,Int32}},IdKey}
    const stated::Column{Union{Nothing,Vector{Tuple{IdKey,IdKey}}},ItemKey}
    const parents::Links{IdKey,IdKey}
    const members::PagedDict{IdKey,Set{IdKey}}
    const groups::Links{IdKey,IdKey}
    const group_calls::Links{IdKey,ComputationKey}
    ## For each id, the values of its *subitems*, the values whose `value_parent` it is (see
    ## `set_parent!`). The bookkeeper puts a new vector in the cell at each change, so a window reads
    ## it without the bookkeeper.
    const subitems::Column{Vector{ItemKey},IdKey}
    ## For each id that several computations give without taking a version of it, their counts
    ## (see `count_root!`); for each id whose latest value states memberships, that value (see
    ## `restate!`).
    const shared::Column{Union{Nothing,SharedRoots},IdKey}
    const stating::Column{ItemKey,IdKey}

    ## For each computation: its depth, -1 outside the pipeline; the id key of the source item that
    ## its values come from; its height, above the height of each computation that it reads (see
    ## `reads`).
    const depth::Column{Int32,ComputationKey}
    const origin::Column{IdKey,ComputationKey}
    const height::Column{Int32,ComputationKey}
    ## Its values, the first one and the others through `next_value`, and how many, -1 when it has
    ## no result; the calls that take its versions, the first one and the others through
    ## `next_call`.
    const first_value::Column{ItemKey,ComputationKey}
    const outputs::Column{Int32,ComputationKey}
    const first_call::Column{ComputationKey,ComputationKey}
    const next_call::Column{ComputationKey,ComputationKey}
    ## The number of the type under which `type_counts` counts it, 0 for none.
    const tally::Column{Int32,ComputationKey}
    ## the keys of the ids in conflict of each computation (see `replace_outputs!`).
    const conflicts::Dict{ComputationKey,Vector{IdKey}}
    ## The key of each computation given to `evaluate`.
    const evaluated::Dict{Computation,ComputationKey}
    ## For each item that computations assigned to other items take (see `Latest`), these
    ## computations.
    const followers::Dict{IdKey,Vector{ComputationKey}}
    ## The keys of removed computations, which later computations take, and the highest key.
    const free_computations::Vector{ComputationKey}
    computations::Int32

    ## For each computation, the first of the edges of its inputs and the first of the edges of its
    ## readers; for each edge, the next and the previous edge of the same reader and of the same
    ## input. The keys of removed edges, and the highest key.
    const first_input::Column{EdgeKey,ComputationKey}
    const first_reader::Column{EdgeKey,ComputationKey}
    const next_input::Column{EdgeKey,EdgeKey}
    const prev_input::Column{EdgeKey,EdgeKey}
    const next_reader::Column{EdgeKey,EdgeKey}
    const prev_reader::Column{EdgeKey,EdgeKey}
    const free_edges::Vector{EdgeKey}
    edges::Int32

    ## For each value: the number of its type; the next value of its computation and of its id; how
    ## many computations given to `evaluate` take it. The keys of removed values, and the highest key.
    const type_number::Column{Int32,ItemKey}
    const next_value::Column{ItemKey,ItemKey}
    const next_claim::Column{ItemKey,ItemKey}
    const uses::Column{Int32,ItemKey}
    const free_values::Vector{ItemKey}
    values::Int32
    ## The number of each type of value.
    const type_numbers::IdDict{Type,Int32}
    ## The number of computations of each kind in each state, and the counts of each type of value
    ## by its number.
    const counts::Matrix{Int}
    const type_counts::Vector{TypeCounts}
    ## For each page of the computations, the number of its computations that are missing or stale:
    ## opening reads only the pages that have one (see `load_catalog`).
    const unfinished::Vector{Int32}

    ## ━━ Session state ━━
    ## The rows of `catalog.duckdb` that the bookkeeper made since it last handed them to their
    ## writer, in order, by item: the label and the metadata of a value that a worker described, or
    ## under `NO_ITEM` the label of an item that has no value with a result yet, such as a source item before its read (see `row!` and `hand_rows!`).
    const value_rows::Vector{Pair{IdKey,Pair{ItemKey,SavedRow}}}
    ## The items whose groups, or whose latest version's inputs, changed since the last publish:
    ## their rows of `members` and `inputs` in `catalog.duckdb` are written again. A state change
    ## alone writes only their row of `states`.
    const linked::Set{IdKey}
    ## The keys of the values that got their hash in this session, or left. Any other value with a
    ## hash has the hash that an earlier session gave, which compares only with the hashes of that
    ## session, as `hash` can differ from one session to the next (see `earlier_hash`).
    const hashed::BitSet
    ## The missing and stale calls of `process` that take an `eager` value, which opening read, and
    ## which the bookkeeper wants once it has finished opening (see `finish_opening!`).
    const eager::Vector{ComputationKey}
    ## For each computation: whether a job runs for it, and whether it became stale while it ran;
    ## the number of its inputs that it waits for, and whether what it reads may have changed since
    ## it last ran (see [`propagate!`](@ref)); its priority, the priority of its background want and
    ## of a request; the number of its changes, which rises at each change of what it computes; what
    ## its last run took.
    const running::Column{Bool,ComputationKey}
    const again::Column{Bool,ComputationKey}
    const waiting::Column{Int32,ComputationKey}
    const changed::Column{Bool,ComputationKey}
    const priority::Column{UInt8,ComputationKey}
    const want::Column{UInt8,ComputationKey}
    const request::Column{UInt8,ComputationKey}
    const changes::Column{UInt32,ComputationKey}
    const execution::Column{Union{Nothing,ComputationExecution},ComputationKey}
    ## For each edge, whether its reader waits for it.
    const pending::Column{Bool,EdgeKey}
    ## For each computation, whether it needs the data of its inputs, and the number of the
    ## computations that need its own; the number of views and scripts that hold each item or
    ## computation; and the computations whose need, or whose last consumer, may have changed in this
    ## pass (see [`Consumers.jl`](Consumers.md)).
    const needs::Column{Bool,ComputationKey}
    const consumers::Column{Int32,ComputationKey}
    const held::Dict{Union{IdKey,ComputationKey},Int}
    const turned::Vector{ComputationKey}
    const released::Vector{ComputationKey}

    ## What the methods of `process` say about each type of value; the code of each signature; the
    ## signature, and the code, of the read or the process of each kind, type number and, for a
    ## read, id key of the source, whose type can differ from that of another source with the same
    ## source items. So a computation finds its code without a method lookup.
    process_methods::Vector{ProcessMethods}
    const code::IdDict{Type,Code}
    const signatures::Dict{Tuple{UInt8,Int32,Int32},Type}
    const codes::Dict{Tuple{UInt8,Int32,Int32},Code}
    ## The computations that can run, by priority, the last one first.
    const queue::PriorityQueue
    ## The work of [`propagate!`](@ref): the computations whose readers start to wait for them, the
    ## computations that are current or failed now, with whether their result changed, and the
    ## computations whose inputs are all current or failed; the computations that a request reaches;
    ## and the group processes that a request reached, whose members it asks for next (see `ask_members!`).
    const marks::Vector{ComputationKey}
    const settles::Vector{Tuple{ComputationKey,Bool}}
    ## The computations whose last job lost a source item that neither its store nor its source can
    ## give again, with the id of that source item: a request for one fails until it runs again.
    const lost::Dict{ComputationKey,String}
    const ready::Vector{ComputationKey}
    const demanded::Vector{ComputationKey}
    const asks::Vector{ComputationKey}
    ## The work of the pipeline that `propagate!` does first: the versions whose calls follow their
    ## values again, each a computation and the key of an id (see `sync_downstream!`); the ids
    ## whose memberships follow their latest value again (see `restate!`); and the ids that got
    ## their first version, lost their last or changed their source item (see `rejoin!`); the
    ## memberships whose count left 0 or came back to 0 (see `join!`). The ids
    ## that a group process follows next, each with its change (see `sync_group_call_member!`). The
    ## values of a computation before its new result, the ids that it gives, and the ids of which it
    ## gives a version (see `replace_outputs!`). The lists of `catalog.lmdb` that hold one
    ## computation (see `code_lists`).
    const refreshes::Vector{Tuple{ComputationKey,IdKey}}
    const restates::Vector{IdKey}
    const joins::Vector{IdKey}
    const moves::Vector{Tuple{IdKey,IdKey}}
    const followed::Vector{Tuple{IdKey,Int32}}
    const old_values::Vector{ItemKey}
    const old_types::Vector{Int32}
    ## The computations whose readers `raise_height!` raises next.
    const raising::Vector{ComputationKey}
    const output_ids::Vector{IdKey}
    const given_ids::Vector{IdKey}
    const lists::Vector{Tuple{UInt8,Int32,Int32}}
    ## The keys of each table written since `catalog.lmdb` last saved them, the computations whose
    ## conflicts, error or call changed (see `encode_note`), the pairs of a group
    ## and a member, and of a group process and an item that it takes, the pairs of a code key and
    ## a computation whose list may have changed (see `code_lists`), the items whose assigned
    ## computation changed (see `Catalog.jl`), and the new list of the sources, when it changed.
    const written::@NamedTuple{items::Changes, computations::Changes, edges::Changes, values::Changes,
        notes::Set{ComputationKey}, members::Set{Tuple{IdKey,IdKey}}, taken::Set{Tuple{ComputationKey,IdKey}},
        coded::Set{Tuple{Tuple{UInt8,Int32,Int32},ComputationKey}}, selections::Set{IdKey},
        sources::Vector{String}}
end

"""
The bytes of a batch of the catalog, `size` of them written so far, in `chunks` that follow one
another: the first chunk holds 4 KiB, and each next one twice as many, up to `CHUNK_BYTES`. The
bytes grow by adding a chunk, and copy none of those written before. `starts` has the position of
the first byte of each chunk, and `chunk` is the chunk where the next byte goes.
"""
mutable struct Bytes <: IO
    const chunks::Vector{Memory{UInt8}}
    const starts::Vector{Int}
    size::Int
    chunk::Int
end
Bytes() = Bytes([Memory{UInt8}(undef, FIRST_CHUNK_BYTES)], [0], 0, 1)
const FIRST_CHUNK_BYTES = 4096
const CHUNK_BYTES = 2^20

"""
The entries of one batch, encoded one after the other in `bytes`: for each of the four tables,
the key of each entry and where its bytes end; for the members and the items that group processes
take, the key of each pair and where its bytes end, or -1 for a pair that no longer holds; for the
selections, the id of each and where its bytes end, or -1 for a selection that left; the types that
the batch names first; and what the catalog keeps for all its tables.
"""
struct Batch
    bytes::Bytes
    entries::NTuple{4,Vector{Tuple{Int32,Int}}}
    ## The conflicts, the error and the call of each computation of `written.notes`, as `pairs`.
    notes::Vector{Tuple{Int32,Int}}
    pairs::NTuple{2,Vector{Tuple{UInt64,Int}}}
    selections::Vector{Tuple{String,Int}}
    ## The pairs of a code key and a computation to add to `coded`, `true`, or to delete from it,
    ## `false` (see `code_list_key!`).
    coded::Vector{Tuple{Tuple{UInt8,Int32,Int32},ComputationKey,Bool}}
    ## The ids that the workspace saw first since the last batch, with their keys.
    ids::Vector{Tuple{String,Int32}}
    ## The key, the owner and the fingerprint of each item of `entries` (see `listed` of `CatalogFile`).
    listed::Vector{Tuple{Int32,Int32,UInt64}}
    types::Vector{Pair{UInt32,String}}
    ## The keys of the sources of the workspace, separated by commas, when they changed.
    sources::Vector{String}
    counts::Bytes
    ## The bytes of an entry that two chunks of `bytes` hold, joined for LMDB, which copies them.
    joined::Vector{UInt8}
    ## The new entry of `unwritten`: its generation, then the keys of its items, or nothing; and the
    ## entries that leave.
    unwritten::Vector{Int}
    shown::Vector{UInt32}
end
Batch() = Batch(Bytes(), ntuple(_ -> Tuple{Int32,Int}[], 4), Tuple{Int32,Int}[], ntuple(_ -> Tuple{UInt64,Int}[], 2), Tuple{String,Int}[],
    Tuple{Tuple{UInt8,Int32,Int32},ComputationKey,Bool}[], Tuple{String,Int32}[], Tuple{Int32,Int32,UInt64}[],
    Pair{UInt32,String}[], String[], Bytes(), UInt8[], Int[], UInt32[])

"""
The open file `catalog.lmdb` of a workspace (see [`Catalog.jl`](Catalog.md)): its LMDB environment
and the databases of its tables and of its selections, the number under which its entries name
each type, the type of each number, its batch, and whether the writer writes the batch. Each batch takes the memory of
the one before, once the writer has written it, unless the bookkeeper gave back the memory of a large one (see `release_memory!`).
"""
mutable struct CatalogFile
    const env::LMDB.Environment
    const items::LMDB.Database
    const computations::LMDB.Database
    const edges::LMDB.Database
    const values::LMDB.Database
    const members::LMDB.Database
    const taken::LMDB.Database
    const types::LMDB.Database
    const info::LMDB.Database
    const selections::LMDB.Database
    ## The key of each id, by the id.
    const ids::LMDB.Database
    ## The computations of each code key, one entry for each pair (see `code_lists`).
    const coded::LMDB.Database
    ## The owner and the fingerprint of each item, by its key, as one `UInt128` (see `listed_entry`):
    ## a listing of a source compares with them, without reading the entries of the items.
    const listed::LMDB.Database
    ## The conflicts, the error and the call of the few computations that have any (see `encode_note`).
    const notes::LMDB.Database
    ## The order of each view, by the id of the view, and the blocks of its lists (see Orders.jl).
    const orders::LMDB.Database
    const order_blocks::LMDB.Database
    ## The items that each recent batch changed, which `catalog.duckdb` may not show (see `item_table`).
    const unwritten::LMDB.Database
    ## Whether the last session closed the workspace, instead of ending in another way, such as a
    ## killed Julia.
    const closed::Bool
    const type_numbers::IdDict{Type,UInt32}
    ## A column, as any task can read a type while the bookkeeper adds another, when it reads a page
    ## of items (see `Saved`).
    numbered_types::Column{Type,UInt32}
    const batch::Batch
    @atomic writing::Bool
    ## Whether the last write failed, as when the disk is full. `batch` then waits to be written again.
    @atomic failed::Bool
    ## When the bookkeeper last gave the writer a batch (see `save_changes!`).
    taken_at::Float64
    ## Whether the order of a view changed since the orders were saved, and when that was.
    @atomic orders_changed::Bool
    orders_saved_at::Float64
    ## The last generation of `catalog.duckdb` whose changes the file has, as of its last commit;
    ## and that of the batch that the writer writes.
    @atomic generation::Int
    taken_generation::Int
    ## Owned by the bookkeeper: the items that changed since the last batch; and the entries of
    ## `unwritten`, each with the generation from which `catalog.duckdb` shows its items.
    const changed::Set{IdKey}
    const logged::Vector{Pair{UInt32,Int}}
    log_number::UInt32
end

# The counts of the type with the number `t`, new for a type counted first.
function type_counts!(catalog::Catalog, t::Integer)::TypeCounts
    found = catalog.type_counts
    while length(found) < t
        push!(found, TypeCounts())
    end
    return found[t]
end
