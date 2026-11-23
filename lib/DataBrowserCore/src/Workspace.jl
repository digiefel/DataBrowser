module Workspace

using Printf
using Dates: now
import Revise
import InteractiveUtils
import StructArrays, Tables
import JSON, StructUtils, TOML
using PrettyTables: @text__no_horizontal_lines, @text__no_vertical_lines, TextTableFormat, pretty_table
using StructArrays: LazyRow, LazyRows, StructArray
using DataBrowserAPI: @timed_dbg
using DataBrowserSources
using CancellationTokens:
    CancellationToken,
    CancellationTokenSource,
    OperationCanceledException,
    cancel,
    get_token,
    is_cancellation_requested

using ..Catalogs
using ..Catalogs: Catalog, ComputationKey, ItemKey, Job, add!, hold!, release!, want!, request!, finish!, keepable, lost!, queued
using ..CodeRevisions: CodeRevision, code_revision
using DataBrowserAPI: metadata_dict

using DataBrowserCache:
    CacheDB,
    BuildMetrics,
    ProjectCacheSchemaError,
    ProjectCacheIdentity,
    SavedItem,
    cache_pending_counts,
    close_cache_db!,
    computation_key!,
    item_identity,
    item_key!,
    open_cache_db,
    project_cache_identity,
    reset_build_metrics!,
    source_item_key!
import DataBrowserCache
import DataBrowserCache: query_items
import DataBrowserAnnotations: Tags
import DataBrowserAnnotations.Tags: Tag, TagState, Untagged
import ..DataBrowserCore
using ..DataBrowserCore: Computation, MemberValues, pick
using DataBrowserAPI: ComputationExecution
import DataBrowserAPI: last_execution, cache_info
using DataBrowserAPI: AbstractStore
import DataBrowserAPI: computation, inputs, evaluate
import DataBrowserAPI
import DataBrowserAPI:
    AbstractDataSource,
    AbstractDataSourceItem,
    AbstractDataItem,
    AbstractGroup,
    AbstractProject,
    SourceChanges,
    SourceError,
    SourceGroup,
    close_source!,
    fingerprint,
    id,
    data,
    label,
    members,
    metadata,
    process,
    read,
    reconstruct,
    open_source,
    project_name,
    items,
    select!,
    selection,
    watch_source
import DataBrowserAPI: AbstractView, ViewInput, ViewOutput, LiveSelection, FixedItems, Link, Computed, kind


"""
State of the workspace's source scan: running or idle, cancel token, and how many sources were found.
"""
mutable struct WorkspaceScan
    state::Symbol
    error::String
    cancel_token::Union{Nothing,CancellationTokenSource}
    discovered::Base.Threads.Atomic{Int}
end

WorkspaceScan()::WorkspaceScan = WorkspaceScan(:idle, "", nothing, Base.Threads.Atomic{Int}(0))

"""
The *shared state* of a workspace: the ids of its selection, in the order given, with ids of items
that the workspace does not have yet or no longer has; its tags, as `tags.txt` keeps them, and why
that file could not be read, if it could not; the order of its items, set by `sort!`; and the
generation of the write that made it. Clients
set it, and every client sees it: a script that selects items selects them in the browser too.

A write replaces the shared state whole with [`share!`](@ref), so a reader loads
`@atomic workspace.shared` and reads it without a lock. A published value never changes.
"""
const Shared = @NamedTuple{selection::Vector{String}, tags::TagState, tags_error::String,
    order::@NamedTuple{by::Any, order::Base.Order.Ordering}, generation::Int}

"""
Loaded cache state for one workspace.
"""
mutable struct WorkspaceCache
    identity::ProjectCacheIdentity
    db::CacheDB
    ## The error that keeps the cache file, or a store file, from use, such as an old layout: the
    ## browser then offers a rebuild. A store sets it when it first opens, from any thread.
    @atomic disk_error::Union{Nothing,Exception}
    operation::Symbol
end

"""
The counts that status watchers show: source items found and read, items, and the results of
`process` that are current.
"""
struct WorkspaceCounts
    sources::Int
    read::Int
    items::Int
    processed::Int
end

WorkspaceCounts()::WorkspaceCounts = WorkspaceCounts(0, 0, 0, 0)

"""
A single snapshot of everything a watcher needs to show about a workspace's background work.

This is the stable contract between the engine and any watcher (the GUI today, scripts and workflows
later): watchers read `WorkspaceStatus` and nothing else about jobs, progress, or the cache. It is
recomputed only after engine publications and discovery progress, so an idle render loop reads a
cached value instead of rebuilding strings every frame.

- `level` drives the watcher's color/emphasis: `:none`, `:busy`, `:fresh`, `:stale`, `:missing`,
  `:error`.
- `label` is a short word for a button or chip ("Building", "Fresh", "Errors").
- `detail` is the one merged human line: the live activity while `busy`, otherwise a short state.
- `busy` is true while any scan, processing, or cache work runs.
- `progress` is a determinate fraction when counts are known, or `nothing` for an indeterminate or
  absent bar.
- `counts` carries the numbers shown by status watchers.
- `errors` lists failures as `failed => message`, streamed as they occur. `failed` is the id of the
  source item or item that failed, or else the name of the computation.
"""
struct WorkspaceStatus
    level::Symbol
    label::String
    detail::String
    busy::Bool
    progress::Union{Nothing,Float32}
    counts::WorkspaceCounts
    errors::Vector{Pair{String,String}}
end

WorkspaceStatus() =
    WorkspaceStatus(
        :none, "Opening", "Opening the source…", true, nothing,
        WorkspaceCounts(), Pair{String,String}[])

"""
The code that the rows of one signature run: the function and its name, the roots that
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
    NoResult

The type of the value of a version without a result: a computation that did not run yet, or that
failed. No method of `process` takes it, whatever the methods of the project. Its key is
`NO_RESULT`, at which every cell of the values holds its default.
"""
struct NoResult end

# The key of the value of a version without a result.
const NO_RESULT = ItemKey(0)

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

"""
    takes(found::ProcessMethods, G) -> Bool

Whether a method of `process` takes a value of the type of `found` and a group of type `G`.
"""
takes(found::ProcessMethods, G::Type)::Bool = found.with_group && get!(found.groups, G) do
    Base.invokelatest(hasmethod, process, Tuple{typeof(found.project),found.T,G})
end
takes(::ProcessMethods, ::Type{NoResult}) = false

"""
The member values that the computation of a group process takes: the values of type `T` of the ids
`root`, by their numbers in the table `items`, and for a group without one, those of its members,
and so on below them. For each id that it reaches, `versions` holds the computation of the version
that it takes, or `NOWHERE` when it takes none or takes the members of the group in its place; the revision of the value that it takes
(see `value_revision`); and the number of ids above that lead to it. `revision` is the sum of these
revisions, so that it follows the change of one member value at once, whatever the number of members.
"""
mutable struct Taken
    T::Type
    root::Vector{Int32}
    versions::Dict{Int32,@NamedTuple{version::ComputationKey, term::UInt64, paths::Int32}}
    revision::UInt64
end

# ## The bookkeeper and the workers
#
# The types below carry jobs between the bookkeeper and the workers; see
# [`Bookkeeper.jl`](Workspace/Bookkeeper.md).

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
it is empty.
"""
struct Ring{T}
    buffer::Memory{Union{Nothing,T}}
    mask::Int
    ## Written by the task that pushes, and by the task that pops.
    head::Counter
    tail::Counter
end
Ring{T}(capacity::Int) where {T} = (@assert ispow2(capacity);
    Ring{T}(fill!(Memory{Union{Nothing,T}}(undef, capacity), nothing), capacity - 1, Counter(), Counter()))

"""
One job that the bookkeeper gives a worker, with what the worker needs to run it without reading
the catalog: the computation of the row, its arguments as the stores keep them (see `prepared`),
the revision of the row, and what the row had before. The worker writes the outcome into the same
`Work` and gives it back. `state` tells whether a worker took it (`CLAIMED`) or the bookkeeper took
it back (`REVOKED`) to give it to another worker.
"""
mutable struct Work
    const job::Job
    const value::Computation
    const depth::Union{Nothing,Int}
    const at::UInt64
    const arguments::Tuple
    ## The revision and the type of the last result of the row, and how to read it from the stores,
    ## or `nothing` when it had none; see `facts`.
    const previous::Tuple{UInt64,Type}
    const before::Any
    ## For a row whose values only need to be described again: the record of the cache, the ids of
    ## its values, and the types and revisions under which the stores keep them.
    const record::Any
    const record_ids::Vector{String}
    const parts::Vector{Tuple{Type,UInt64}}
    ## The id of the value whose version a `process` takes, or `nothing`.
    const taken::Union{Nothing,String}
    ## The epoch in which the job started; see `called!`.
    const epoch::Int
    @atomic state::UInt8
    ## Written by the worker.
    output::Any
    described::Vector{@NamedTuple{id::String, label::String, type::Type, members::Union{Nothing,Vector{String}}}}
    item_metadata::Vector{Dict{Symbol,Any}}
    same::Bool
    result::UInt64
    execution::Union{Nothing,ComputationExecution}
    ## `nothing`, or the revision under which the cache saves the failure, the error, its backtrace
    ## and the types of the values that the row gave.
    failure::Union{Nothing,Tuple{Union{Nothing,UInt64},Any,Any,Vector{Type}}}
end

const QUEUED, CLAIMED, REVOKED = 0x00, 0x01, 0x02

"""
One worker task: the jobs that the bookkeeper gives it and the jobs that it gives back, each in a
[`Ring`](@ref). The worker sleeps on `wake` while it has no job. `started` is the `time_ns` at the
start of its current job, 0 between jobs. `sent` belongs to the bookkeeper: the jobs it gave the
worker and did not get back, in their order.
"""
mutable struct Worker
    const jobs::Ring{Work}
    const done::Ring{Work}
    const wake::Base.Event
    @atomic sleeping::Bool
    @atomic stop::Bool
    @atomic started::UInt64
    const sent::Vector{Work}
    task::Union{Nothing,Task}
end

"""
How far the work for a row of the catalog is, and so for each item whose latest version is that
row. See [`readiness`](@ref).

- `CURRENT`: its latest version is current.
- `WORKING`: a result that is not current is wanted or requested, or its job runs.
- `UNPROCESSED`: its latest version is not current and nothing wants or requests it.
- `FAILED`: a computation failed, or waits for one that failed.
"""
@enum Readiness::UInt8 CURRENT WORKING UNPROCESSED FAILED

# ## The table `items`

# The cells in each block of a column of the table `items`. A writer copies a block at its first
# change after a publish, and with it the list of the blocks of its column: larger blocks make that
# list shorter, and the copy of each changed block larger.
const BLOCK = 1024

# The shortest time between two versions of the table `items`, in seconds, while a scan or a job
# runs or waits and no reader waits.
const PUBLISH_INTERVAL = 0.05

"""`BLOCK` cells of a column of the table `items`, with the number of the draft that copied them."""
struct Block{T}
    draft::Int
    cells::Vector{T}
end

"""
A column of the draft of the table `items`. Published versions share its blocks: a writer copies the
list of blocks, and each block, before it first changes them in a draft, so a published version
never changes.
"""
mutable struct Column{T}
    blocks::Vector{Block{T}}
    ## The draft that copied `blocks`.
    draft::Int
    ## The cells of a block that no writer changed, and of each cell past the blocks.
    const empty::Block{T}
end
Column{T}(default) where {T} = Column{T}(Block{T}[], 0, Block{T}(0, fill!(Vector{T}(undef, BLOCK), default)))

"""A column of a published version of the table `items`, with one cell for each item number."""
struct Cells{T} <: AbstractVector{T}
    blocks::Vector{Block{T}}
    empty::Block{T}
    count::Int
end
Cells(column::Column, count::Integer) = Cells(column.blocks, column.empty, Int(count))
Base.size(cells::Cells) = (cells.count,)

# The cell of the item `number`, of a row or of a value, in the draft or in a version. A `view` of
# the cells checks the bounds. The cell of `NOWHERE`, or of `NO_RESULT`, is the default.
function Base.getindex(column::Union{Column,Cells}, number::Integer)
    block, cell = fldmod1(number, BLOCK)
    return get(column.blocks, block, column.empty).cells[cell]
end
Base.getindex(column::Union{Column,Cells}, key::Union{ComputationKey,ItemKey}) = column[key.index]

# The type and the default cell of each column of the table `items`.
const COLUMNS = (id = (String, ""), version = (ComputationKey, Catalogs.NOWHERE), label = (String, ""),
    type = (Type, Any), value = (ItemKey, NO_RESULT), groups = (Vector{String}, String[]), source = (String, ""))

# The type and the default cell of each column of the values, by their `ItemKey`.
const VALUES = (id = (String, ""), number = (Int32, Int32(0)), type = (Type, NoResult), type_number = (Int32, Int32(1)), label = (String, ""),
    members = (Union{Nothing,Vector{String}}, nothing), revision = (UInt64, UInt64(0)))

# The type and the default cell of each column of the computations of the catalog.
const COMPUTATIONS = (readiness = (Readiness, UNPROCESSED), failure = (String, ""), changes = (UInt32, UInt32(0)),
    depth = (Union{Nothing,Int}, nothing), outputs = (Union{Nothing,Vector{ItemKey}}, nothing),
    stored = (Union{Nothing,Tuple{Type,UInt64}}, nothing), execution = (Union{Nothing,ComputationExecution}, nothing),
    computation = (Union{Nothing,Computation}, nothing), signature = (Union{Nothing,Type}, nothing),
    members = (Vector{ComputationKey}, ComputationKey[]))

"""
A published version of the table `items`, which never changes: the index, which gives the number of
each id and which all versions share, the cells of each column, the cells of each computation of
the catalog, the cells of each value, the metadata, the `errors` and the counts of the workspace,
and the generation of its publish. It also holds the catalog whose computations its cells follow: a
reader finds the key of a computation in the catalog of the version that it reads, also while a
rebuild replaces both.
"""
struct Version
    index::Dict{String,Int32}
    index_lock::ReentrantLock
    columns::NamedTuple{keys(COLUMNS),Tuple{(Cells{T} for (T, _) in COLUMNS)...}}
    computations::NamedTuple{keys(COMPUTATIONS),Tuple{(Cells{T} for (T, _) in COMPUTATIONS)...}}
    values::NamedTuple{keys(VALUES),Tuple{(Cells{T} for (T, _) in VALUES)...}}
    metadata::Dict{Symbol,Cells}
    errors::Base.PersistentDict{ComputationKey,Pair{String,String}}
    counts::WorkspaceCounts
    generation::Int
    catalog::Catalog
end

"""
The table `items` of a workspace: one row for each item, groups included, numbered 1, 2, 3… in the
order in which the workspace first sees them. An id keeps its number until the workspace closes, also
while it is not an item, as an id that a group names before any value has it, and `index` gives the number of each id: a writer adds a number under the
`index_lock` and the catalog lock, and a reader takes `index_lock` alone. The columns hold, for each
item, its id; its latest version, the key of a computation of the catalog; its label and type;
`value`, the `ItemKey` of its latest value that has a result, or `NO_RESULT`; the ids of its groups; and `source`, the id of the
source item that it comes from. When an item leaves the workspace, its version in the draft is
`Catalogs.NOWHERE`.

Each computation of the catalog keeps cells in `computations`, at its key: its
[`Readiness`](@ref), the message of its failure, its number of changes (see `Catalogs.changes`), for
a computation of the pipeline its depth (see [`Pipeline.jl`](Workspace/Pipeline.md)) and the values
that it gave when it last ran, for a current computation the type and the revision of its result,
under which the store of that type keeps the result of a computation outside the pipeline, the last
execution of its function, its computation as the catalog keeps it, the signature of its call, and
for a group process the computations of the member values that it took when it last ran. An item
reads its readiness, its failure and its revision from the computation of its latest version, and
`computation` and `calls` read the computation, the signature and the members.

Each value that a computation of the pipeline gives keeps its cells in `values`, at its `ItemKey`: its id
and the number of that id, type and the number of that type (see `type_number!`), label, the ids of its members when it is a group, and its revision, under which the store of
its type keeps it (see `value_revision`). It keeps its metadata in `metadata`, in the cells at its
key: one column for each metadata key, with `missing` where a value has none. An item shows the
metadata of its value, which is the value of an earlier version when its latest version has no result, as
when its `process` fails.

The bookkeeper writes the cells of a draft with [`write!`](@ref) and [`store!`](@ref), under the catalog
lock. The task [`keep!`](@ref) makes the draft a new `Version` and stores it in `version`, and the
task [`answer!`](@ref) keeps the answers of `select(workspace, f)` current. A reader loads
`version` and reads it without a lock; it takes `lock` only to ask for items or for answers, so it
never waits for the bookkeeper.
"""
mutable struct Items
    ## Under the catalog lock: the number of the draft, which each publish increases; the highest
    ## number; the index, the columns, the computations and the metadata of
    ## the draft; the items whose cells shown by `select` changed; and whether a cell changed since
    ## the last publish.
    draft::Int
    count::Int32
    const index::Dict{String,Int32}
    const index_lock::ReentrantLock
    const columns::NamedTuple{keys(COLUMNS),Tuple{(Column{T} for (T, _) in COLUMNS)...}}
    const computations::NamedTuple{keys(COMPUTATIONS),Tuple{(Column{T} for (T, _) in COMPUTATIONS)...}}
    const values::NamedTuple{keys(VALUES),Tuple{(Column{T} for (T, _) in VALUES)...}}
    const metadata::Dict{Symbol,Column}
    shown::Set{Int32}
    changed::Bool
    ## Notified at each change of the catalog, at each request, and when the table closes.
    const event::Base.Event
    @atomic version::Version
    ## Under `lock`: for each reader that waits in `wait_processed`, the ids that it waits for, and
    ## for each call of `evaluate`, a box that holds its computation until `keep!` adds it to the
    ## catalog, then its row, or the error of adding it. While a reader waits, `keep!` publishes
    ## without waiting for `PUBLISH_INTERVAL`.
    const readers::Vector{Union{AbstractVector{<:AbstractString},Base.RefValue{Any}}}
    const lock::ReentrantLock
    ## Notified at each publish, at each pass of `answer!`, and when the table closes.
    const published::Threads.Condition
    ## Under `lock`: the ids asked for by readers, until a version follows their request; the
    ## answer for each function given to `select`, with the generation that it shows and the time
    ## when it was last asked for; the items whose cells shown by `select` changed in the
    ## versions that `answer!` did not answer from yet; and the same items for `tell!`, the task
    ## that gives the inputs of the views their revisions.
    const requested::Set{String}
    const answers::Dict{Any,@NamedTuple{selection::Any, generation::Int, asked::Float64}}
    pending::Set{Int32}
    untold::Set{Int32}
    ## Notified when answers are asked for, after a publish that changes them, and at each write of
    ## the shared state: it wakes `answer!`.
    const asking::Base.Event
    ## Under `lock`: the passes of `keep!` that reached their last part, and the number of the last
    ## of them that found no scan, no cache loading and no job; see `wait_workspace_idle!`.
    passes::Int
    idle::Int
    closed::Bool
end
function Items(catalog::Catalog)
    lock, index, index_lock, columns = ReentrantLock(), Dict{String,Int32}(), ReentrantLock(), map(((T, default),) -> Column{T}(default), COLUMNS)
    computations, values = map(((T, default),) -> Column{T}(default), COMPUTATIONS), map(((T, default),) -> Column{T}(default), VALUES)
    return Items(1, 0, index, index_lock, columns, computations, values, Dict{Symbol,Column}(), Set{Int32}(), false, Base.Event(true),
        Version(index, index_lock, map(column -> Cells(column, 0), columns), map(column -> Cells(column, 0), computations),
            map(column -> Cells(column, 0), values), Dict{Symbol,Cells}(),
            Base.PersistentDict{ComputationKey,Pair{String,String}}(), WorkspaceCounts(), 0, catalog),
        Union{AbstractVector{<:AbstractString},Base.RefValue{Any}}[], lock, Threads.Condition(lock), Set{String}(),
        Dict{Any,@NamedTuple{selection::Any, generation::Int, asked::Float64}}(), Set{Int32}(), Set{Int32}(), Base.Event(true), 0, 0, false)
end

"""
    write!(items, column, number, value) -> Bool

Write `value` in the cell of the item `number` in a `column` of the draft of `items`, or a copy of
it when it is a vector, and return whether the cell changed. The caller holds the catalog lock.
"""
function write!(items::Items, column::Column{T}, number::Integer, value)::Bool where {T}
    block, cell = fldmod1(number, BLOCK)
    found = get(column.blocks, block, column.empty)
    isequal(found.cells[cell], value) && return false
    ## The first change in a draft copies the list of blocks, and the block of the cell.
    column.draft == items.draft || (column.blocks = copy(column.blocks); column.draft = items.draft)
    append!(column.blocks, Iterators.repeated(column.empty, max(0, block - length(column.blocks))))
    found.draft == items.draft || (found = column.blocks[block] = Block{T}(items.draft, copy(found.cells)))
    found.cells[cell] = value isa Vector ? copy(value) : value
    items.changed = true
    return true
end

"""
A function that [`subscribe`](@ref) registered for the value at an address. `close(subscription)`
ends it.
"""
mutable struct Subscription
    const f::Any
    const address::String
    ## Under the lock of the views: the last revision given to `f`, and whether a call of `f` runs.
    sent::Int
    running::Bool
    @atomic closed::Bool
end

"""
The views of a workspace, by their ids and in the order in which `visualize!` added them, with the
values written to their outputs and states. The file `databrowser.toml` keeps them between sessions. See
[`Views.jl`](Workspace/Views.md).
"""
mutable struct Views
    const lock::ReentrantLock
    ## Under `lock`: the views; the value last written at each address of an output or a state; the
    ## revision of each address, which counts the writes of an output or a state, the changes of an
    ## input and, under "views", the views added; the
    ## subscriptions of each address; the views of `databrowser.toml` whose type is not defined, as the
    ## file keeps them; and whether a view or a value changed since the file was last written.
    const views::Dict{String,AbstractView}
    const order::Vector{String}
    const values::Dict{String,Any}
    const revisions::Dict{String,Int}
    const subscriptions::Dict{String,Vector{Subscription}}
    ## For each `Computed` input, its last result that is ready; see `tell!`.
    const computed::Dict{Computed,Any}
    ## The items that the reads of their data loaded last, the latest first; see `loaded`.
    const loaded::Vector{Any}
    const lost::Vector{Pair{String,Any}}
    unsaved::Bool
    ## Notified when the revision of an address may have changed, and when the workspace stops: it
    ## wakes `tell!`.
    const event::Base.Event
    ## Notified when a view or a value changed, and when the workspace stops: it wakes `save!`.
    const changed::Base.Event
    @atomic closed::Bool
end

# The kinds of the calls of the pipeline: `read`, and the three calls of `process` (see `Calls`).
const READ, PROCESS, GROUP, MEMBER = Int32(0), Int32(1), Int32(2), Int32(3)

"""
    Dense{K,V}()

A table with one slot for each number, as a column: the keys are numbers of ids (`Int32`) or keys
of computations, and the table finds the value of a key at its position, without hashing. It has
the methods of a `Dict` that the pipeline uses.
"""
mutable struct Dense{K,V} <: AbstractDict{K,V}
    const slots::Vector{Union{Nothing,V}}
    count::Int
    Dense{K,V}() where {K,V} = new{K,V}(Union{Nothing,V}[], 0)
end
slot_of(x::Int32) = Int(x)
slot_of(x::ComputationKey) = x.index
Base.length(table::Dense) = table.count
function Base.get(table::Dense, key, default)
    at = slot_of(key)
    found = 0 < at <= length(table.slots) ? table.slots[at] : nothing
    return found === nothing ? default : found
end
Base.haskey(table::Dense, key) = get(table, key, nothing) !== nothing
Base.getindex(table::Dense, key) = something(get(table, key, nothing))
function Base.setindex!(table::Dense{K,V}, value, key) where {K,V}
    at = slot_of(key)
    at > length(table.slots) && append!(table.slots, Iterators.repeated(nothing, max(at, 2length(table.slots)) - length(table.slots)))
    table.slots[at] === nothing && (table.count += 1)
    table.slots[at] = value
    return table
end
function Base.delete!(table::Dense, key)
    at = slot_of(key)
    0 < at <= length(table.slots) && table.slots[at] !== nothing && (table.slots[at] = nothing; table.count -= 1)
    return table
end
Base.get!(f::Union{Function,Type}, table::Dense, key) = let found = get(table, key, nothing)
    found === nothing ? (table[key] = f(); table[key]) : found
end
function Base.iterate(table::Dense{K}, at=1) where {K}
    while at <= length(table.slots)
        found = table.slots[at]
        found === nothing || return (K(at) => found, at + 1)
        at += 1
    end
    return nothing
end

"""
    Calls

The computation of each call of the pipeline of a workspace (see [`Pipeline.jl`](Workspace/Pipeline.md)).
A call is four numbers: its kind, the number of a value in the table `items`, the index of a
computation and the number of a group, with 0 where the kind has none:

| Call                       | The computation of                                                    |
| -------------------------- | --------------------------------------------------------------------- |
| `(READ, x, 0, 0)`          | the read of the source item `x`, or of the source group when `x` is the source |
| `(PROCESS, x, c, 0)`       | `process(project, v)`, where `v` is the version of `x` that `c` gives  |
| `(GROUP, x, c, 0)`         | `process(project, v, members)`                                        |
| `(MEMBER, x, c, g)`        | `process(project, v, group)`, for the group `g`                       |

`calls[call] = computation` adds the computation of a call to the catalog, or gives it a new
computation, and `delete!(calls, call)` releases it. Both run under the catalog lock.
"""
mutable struct Calls{W}
    ## The read of each source item, by its number; and the calls of `process` of each version, by
    ## the index of the computation that gives the version, each as its kind, the number of the
    ## value, the number of the group and the computation of the call.
    const reads::Dense{Int32,ComputationKey}
    const processes::Dense{ComputationKey,Vector{Tuple{Int32,Int32,Int32,ComputationKey}}}
    ## Set once the workspace exists, and again when `modify_workspace!` moves the table into it.
    workspace::W
    Calls{W}() where {W} = new{W}(Dense{Int32,ComputationKey}(), Dense{ComputationKey,Vector{Tuple{Int32,Int32,Int32,ComputationKey}}}())
end
function Base.get(calls::Calls, (kind, x, c, g)::NTuple{4,Int32}, default)
    kind == READ && return get(calls.reads, x, default)
    for (k, y, h, computation) in get(calls.processes, ComputationKey(c), ())
        (k, y, h) == (kind, x, g) && return computation
    end
    return default
end
Base.getindex(calls::Calls, call::NTuple{4,Int32}) = something(get(calls, call, nothing))
Base.haskey(calls::Calls, call::NTuple{4,Int32}) = get(calls, call, nothing) !== nothing
Base.values(calls::Calls) = Iterators.flatten((values(calls.reads), (last(call) for found in values(calls.processes) for call in found)))

"""
One open project/source pair and all package-managed state belonging to it.

Every field from `catalog` to `completed` is read and written under `catalog.lock`, except
`workers`, `bookkeeper` and `sleeping`, which the bookkeeper and the workers share without a lock.
"""
mutable struct Workspace
    project::AbstractProject
    source::AbstractDataSource
    ## The folder of the Julia environment that was active when the workspace opened; it holds
    ## `tags.txt` and `databrowser.toml`, the settings of the workspace.
    folder::String
    catalog::Catalog
    ## The tables of the pipeline know each id by its number in the table `items` (see `number!`).
    ## The computation of each call of the pipeline.
    calls::Calls{Workspace}
    ## For each computation of the pipeline, by its index: the number of the value whose version it
    ## takes, and of the source item that its values come from (see `version_of` and `source`).
    version_numbers::Vector{Int32}
    source_numbers::Vector{Int32}
    ## The computations that give a version of each value, in the order of their depth: the last one
    ## gives its latest version. A computation that did not run yet counts for the value it is
    ## expected to give.
    versions::Dense{Int32,Vector{ComputationKey}}
    ## The computations whose results give each id, also those whose results conflict, and the ids
    ## of each computation whose results conflict with those of another (see `given!`).
    claims::Dense{Int32,Vector{ComputationKey}}
    conflicts::Dense{ComputationKey,Vector{Int32}}
    ## The members of each group, the groups of each value, and the groups whose members name each
    ## id, which can be a source item.
    members::Dense{Int32,Vector{Int32}}
    groups::Dense{Int32,Vector{Int32}}
    parents::Dense{Int32,Vector{Int32}}
    ## The member values that each group process takes, and the group processes that take each
    ## value (see `input!`).
    taken::Dense{ComputationKey,Taken}
    takers::Dense{Int32,Vector{ComputationKey}}
    ## The number of each type of value, which the cells `type_number` of the values hold; and what
    ## the methods of `process` say about each type, by its number, until the next code change.
    ## `NoResult` has the number 1.
    type_numbers::IdDict{Type,Int32}
    process_methods::Vector{ProcessMethods}
    ## The code each row ran with, as signatures: the signature of its call first, then those of the
    ## code that describes its items (see `revision`). Also, the code of each signature. When the
    ## revision of a signature's code changes, the rows of that signature are stale.
    signatures::Dict{ComputationKey,Vector{Type}}
    code::IdDict{Type,Code}
    ## The subject and the message of each failed row; see `subject`. Each version of the table
    ## `items` keeps the errors of its time.
    errors::Base.PersistentDict{ComputationKey,Pair{String,String}}
    ## One lock per row whose result is computed again outside its job.
    row_locks::Dict{ComputationKey,ReentrantLock}
    ## TODO: rows that `evaluate` added stay until the workspace closes; release those nothing uses.
    evaluated::Set{ComputationKey}
    ## The workers, the bookkeeper task, whether it sleeps, and the jobs that it took back from a
    ## worker and gives to another (see `Bookkeeper.jl`).
    workers::Vector{Worker}
    bookkeeper::Union{Nothing,Task}
    @atomic sleeping::Bool
    revoked::Vector{Work}
    ## Jobs that run now, and jobs that ended since the workspace opened; and as `work_counts` gives
    ## them, written by the bookkeeper.
    running::Int
    completed::Int
    @atomic work::NTuple{3,Int}
    ## Under the catalog lock: the epoch, which rises each time `publish!` frees the keys of values,
    ## and the number of computations that run now by the epoch of their start; see `publish!`.
    epoch::Int
    started::Dict{Int,Int}
    ## The store that the project chooses for each result type, or a `MemoryStore` when `storage`
    ## throws.
    stores::IdDict{Type,Union{Nothing,AbstractStore}}
    stores_lock::ReentrantLock
    items::Items
    ## The shared state, and the lock that its writers take; see `share!`.
    @atomic shared::Shared
    shared_lock::ReentrantLock
    views::Views
    cache::WorkspaceCache
    scan::WorkspaceScan
    ## The cache is the persistence side of the scan, not a separately cancellable job, so it needs
    ## only a visible state and last error.
    cache_state::Symbol
    cache_error::String
    ## Last recoverable failure reported by the source watcher; cleared by the next good update.
    source_error::String
    background_processing::Bool
    ## Requested disk cache. Kept even when a schema error falls back to a memory cache, so a
    ## rebuild can open a real disk cache again.
    disk_cache::Bool
    ## The tasks that `stop!` waits for; see `track_task!`.
    background_tasks::Base.Lockable{Vector{Task},ReentrantLock}
    metrics::BuildMetrics
    ## Held for the whole of `modify_workspace!` and `close_workspace!`, so that one waits for the
    ## other.
    lifecycle_lock::ReentrantLock
    ## Increased on every change: each publish of the table `items` or of the shared state takes
    ## the next number as its generation.
    generation::Base.Threads.Atomic{Int}
    ## The last computed status with the generation it reflects, replaced as one value so that
    ## concurrent callers of `workspace_status` never pair a status with the wrong generation.
    @atomic status::Pair{Int,WorkspaceStatus}
    cancel_source::CancellationTokenSource
    closed::Bool
end

# The priorities of rows. Source rows come before the background work on values.
const SOURCES_FIRST = 4
const BACKGROUND_ITEM = 3
# What a view asks for: above all background work.
const VIEWED_ITEM = 6

"""
Open the cache for one project/source pair, falling back to memory on a schema error.
"""
function _open_workspace_cache(
    project::AbstractProject,
    source::AbstractDataSource,
    metrics::BuildMetrics;
    rebuild::Bool,
    cache::Bool,
)::Tuple{CacheDB,Union{Nothing,Exception},ProjectCacheIdentity}
    identity = project_cache_identity(project_name(project), source)
    disk_error::Union{Nothing,Exception} = nothing
    cache_db::CacheDB = try
        @timed_dbg open_cache_db(identity, metrics; rebuild, persistent=cache)
    catch error
        if cache && !rebuild && error isa ProjectCacheSchemaError
            disk_error = error
            @warn(
                "Generated project cache is unavailable; continuing without disk cache",
                cache=identity.cache_path,
                error,
            )
            open_cache_db(identity, metrics; persistent=false)
        else
            rethrow()
        end
    end
    return cache_db, disk_error, identity
end

"""
Create the empty state for one project-owned source. Nothing runs until [`start!`](@ref).
"""
function Workspace(
    project::AbstractProject,
    source::AbstractDataSource;
    rebuild::Bool=false,
    cache::Bool=true,
    background_processing::Bool=false,
)::Workspace
    metrics = BuildMetrics()
    cache_db, disk_error, identity =
        _open_workspace_cache(project, source, metrics; rebuild, cache)
    folder = dirname(Base.active_project())
    ## The cache numbers the computations and their values, for the next session.
    catalog = Catalog(value -> computation_key!(cache_db, project, source, value),
        item -> ComputationKey(item_identity(cache_db, item.index).call))
    ## The table `items` takes the metadata of every value that the cache saved, under the key of the
    ## value, so that a row that the cache restores shows its metadata at once.
    items = Items(catalog)
    for (key, values) in read(cache_db.item_metadata)
        store!(items, ItemKey(key), values)
    end
    workspace = Workspace(
        project, source, folder, catalog,
        Calls{Workspace}(), Int32[], Int32[], Dense{Int32,Vector{ComputationKey}}(),
        Dense{Int32,Vector{ComputationKey}}(), Dense{ComputationKey,Vector{Int32}}(),
        Dense{Int32,Vector{Int32}}(), Dense{Int32,Vector{Int32}}(), Dense{Int32,Vector{Int32}}(),
        Dense{ComputationKey,Taken}(), Dense{Int32,Vector{ComputationKey}}(),
        IdDict{Type,Int32}(NoResult => Int32(1)), ProcessMethods[ProcessMethods(project, NoResult)],
        Dict{ComputationKey,Vector{Type}}(), IdDict{Type,Code}(),
        Base.PersistentDict{ComputationKey,Pair{String,String}}(),
        Dict{ComputationKey,ReentrantLock}(), Set{ComputationKey}(),
        Worker[], nothing, false, Work[], 0, 0, (0, 0, 0), 0, Dict{Int,Int}(),
        IdDict{Type,Union{Nothing,AbstractStore}}(), ReentrantLock(),
        items,
        ## The items sort by their labels until a call to `sort!`.
        (; selection=String[], tags(project, folder)..., order=let labels = SortKeys([:label => false])
            (by=labels, order=Base.Order.ord(labels, Base.identity, false))
        end, generation=0),
        ReentrantLock(),
        Views(project, folder),
        WorkspaceCache(identity, cache_db, disk_error, :load),
        WorkspaceScan(),
        :idle, "", "",
        background_processing, cache,
        Base.Lockable(Task[]), metrics, ReentrantLock(),
        Base.Threads.Atomic{Int}(0), -1 => WorkspaceStatus(),
        CancellationTokenSource(), false,
    )
    workspace.calls.workspace = workspace
    return workspace
end

# ---------------------------------------------------------------------------
# Pretty printing
# ---------------------------------------------------------------------------

Base.show(io::IO, workspace::Workspace) = print(
    io,
    "Workspace(", project_name(workspace.project), ", ", label(workspace.source),
    ", ", length(items(workspace)), " items)",
)

function Base.show(io::IO, ::MIME"text/plain", workspace::Workspace)
    println(io, "Workspace · ", project_name(workspace.project))
    println(io, "  source label: ", label(workspace.source))
    println(io, "  source:       ", id(workspace.source))
    println(io, "  scan:         ", workspace.scan.state)
    println(io, "  cache:        ", workspace.cache_state)
    println(io, "  items:        ", length(items(workspace)))
    print(io,   "  failures:     ", length((@atomic workspace.items.version).errors))
    workspace.closed && print(io, "\n  (closed)")
end

include("Workspace/Items.jl")
include("Workspace/Tags.jl")
include("Workspace/Selection.jl")
include("Workspace/Pipeline.jl")
include("Workspace/Evaluate.jl")
include("Workspace/Bookkeeper.jl")
include("Workspace/Operations.jl")
include("Workspace/Status.jl")
include("Workspace/Calls.jl")
include("Workspace/Values.jl")
include("Workspace/Views.jl")
include("Workspace/TerminalView.jl")
include("Workspace/Tree.jl")
include("Workspace/MemoryDiagnostics.jl")

function open_workspace(
    project::AbstractProject,
    root_path::AbstractString;
    recursive::Bool=true,
    rebuild::Bool=false,
    cache::Bool=true,
    background_processing::Bool=false,
)::Workspace
    return open_workspace(
        project,
        DataBrowserSources.DirectorySource(root_path; recursive);
        rebuild,
        cache,
        background_processing,
    )
end

end
