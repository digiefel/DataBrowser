module Workspace

using Printf
using Dates: now
import Dates
using SHA: sha1
import Revise
import InteractiveUtils
import StructArrays, Tables
import JSON, LMDB, StructUtils, TOML
using PrettyTables: @text__no_horizontal_lines, @text__no_vertical_lines, TextTableFormat, pretty_table
using StructArrays: LazyRow, LazyRows, StructArray
using DataBrowserAPI: @timed_dbg
using CancellationTokens:
    CancellationToken,
    CancellationTokenSource,
    OperationCanceledException,
    cancel,
    get_token,
    is_cancellation_requested

using ..CodeRevisions: CodeRevision, code_revision
using DataBrowserAPI: metadata_dict

using DataBrowserCache: ProjectCacheSchemaError
import DataBrowserCache
import DataBrowserCache: query_items, edit!, ItemDatabase, ItemRow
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
    SubItem,
    Selection,
    close_source!,
    fingerprint,
    id,
    data,
    label,
    members,
    groups,
    metadata,
    process,
    eager,
    read,
    reconstruct,
    open_source,
    project_folder,
    project_name,
    sources,
    items,
    select!,
    selection,
    watch_source
import DataBrowserAPI: AbstractView, ViewInput, ViewOutput, SelectionOutput, SelectedItems, FixedItems, Link, Computed, kind


"""
The *shared state* of a workspace: its tags, as `tags.txt` keeps them, and why that file could not
be read, if it could not; and the generation of the write that made it. Clients set it, and every
client sees it: a script that tags items tags them in the browser too.

A write replaces the shared state whole with [`share!`](@ref), so a reader loads
`@atomic workspace.shared` and reads it without a lock. A published value never changes.
"""
const Shared = @NamedTuple{tags::TagState, tags_error::String, generation::Int}

"""
The cache of a workspace: whether it saves its catalog to `catalog.lmdb` while it runs
(`persistent`; see [`Catalog.jl`](Workspace/Catalog.md)), the error that keeps a store file from use, such
as an old layout, for which the browser offers a rebuild, and whether the last opening loaded the
saved tables (`:update`) or started empty (`:rebuild`). A store sets `disk_error` when it first
opens, from any thread.
"""
mutable struct WorkspaceCache
    persistent::Bool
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
recomputed only after the engine publishes a version and after discovery progress, so an idle render loop reads a
cached value instead of rebuilding strings every frame.

- `level` drives the watcher's color/emphasis: `:busy`, `:fresh` or `:error`.
- `label` is a short word for a button or chip ("Working", "Ready", "Errors").
- `detail` is the one merged human line: the live activity while `busy`, otherwise a short state.
- `busy` is true until each source reported every source item, and while any work runs.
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
        :none, "Opening", "Opening the project…", true, nothing,
        WorkspaceCounts(), Pair{String,String}[])

include("Workspace/Tables.jl")
include("Workspace/Timeline.jl")

function Catalog()
    ## The columns that `catalog.lmdb` saves mark the keys written in the changes of their table.
    items, computations, edges, values = Changes(), Changes(), Changes(), Changes()
    column(T, default, K, changes=nothing) = Column{T,K}(default, changes)
    ints(K, changes=nothing) = Column{Int32,K}(Int32(0), changes)
    links(V, default, K, changes) = Links(column(V, default, K, changes))
    ## Each field by its name, so that the fields of `Catalog` can come in any order.
    fields = (;
        ids=IdTable(Dict{String,IdKey}(), column(String, "", IdKey, items), ReentrantLock(), IdKey[], nothing),
        source_item=column(Any, nothing, IdKey, items),
        fingerprint=column(UInt64, UInt64(0), IdKey, items),
        owner=column(IdKey, NO_ID, IdKey, items),
        kind=column(UInt8, 0x00, ComputationKey, computations),
        target=column(IdKey, NO_ID, ComputationKey, computations),
        input=column(ComputationKey, NO_COMPUTATION, ComputationKey, computations),
        argument=column(ItemKey, NO_ITEM, ComputationKey, computations),
        group=column(IdKey, NO_ID, ComputationKey, computations),
        group_value=column(ItemKey, NO_ITEM, ComputationKey, computations),
        state=column(State, REMOVED, ComputationKey),
        revision=column(UInt64, UInt64(0), ComputationKey, computations),
        result=column(UInt64, UInt64(0), ComputationKey, computations),
        result_type=column(Type, Nothing, ComputationKey, computations),
        described=column(UInt64, UInt64(0), ComputationKey, computations),
        errors=Base.PersistentDict{ComputationKey,Pair{String,String}}(),
        group_members=Dict{ComputationKey,GroupCallMembers}(),
        computation=Dict{ComputationKey,Computation}(),
        assigned=Base.PersistentDict{String,Computation}(),
        edge_input=column(ComputationKey, NO_COMPUTATION, EdgeKey, edges),
        edge_reader=column(ComputationKey, NO_COMPUTATION, EdgeKey, edges),
        weak=column(Bool, false, EdgeKey, edges),
        idkey=column(IdKey, NO_ID, ItemKey, values),
        maker=column(ComputationKey, NO_COMPUTATION, ItemKey, values),
        value_type=column(Type, NoResult, ItemKey, values),
        value_label=column(String, "", ItemKey, values),
        value_members=column(Union{Nothing,Vector{String}}, nothing, ItemKey, values),
        value_groups=column(Vector{String}, NO_IDS, ItemKey, values),
        value_eager=column(Bool, false, ItemKey, values),
        value_parent=column(IdKey, NO_ID, ItemKey, values),
        value_parentindices=column(Vector{Vector{StepRange{Int,Int}}}, NO_PARENTINDICES, ItemKey, values),
        value_revision=column(UInt64, UInt64(0), ItemKey, values),
        value_hash=column(UInt64, UInt64(0), ItemKey, values),
        metadata=MetadataColumns(values),
        code_revisions=Dict{Tuple{UInt8,Int32,Int32},UInt64}(),
        method_revisions=UInt64[],
        versions=VersionTable(links(ComputationKey, NO_COMPUTATION, IdKey, items)),
        value=column(ItemKey, NO_ITEM, IdKey, items),
        label=column(String, "", IdKey, items),
        type=column(Type, Any, IdKey, items),
        source=column(IdKey, NO_ID, IdKey, items),
        read=column(ComputationKey, NO_COMPUTATION, IdKey, items),
        claims=column(ItemKey, NO_ITEM, IdKey, items),
        memberships=column(Vector{Tuple{IdKey,Int32}}, Tuple{IdKey,Int32}[], IdKey, items),
        stated=column(Union{Nothing,Vector{Tuple{IdKey,IdKey}}}, nothing, ItemKey, values),
        parents=links(IdKey, NO_ID, IdKey, items),
        members=Dict{IdKey,Set{IdKey}}(),
        groups=links(IdKey, NO_ID, IdKey, items),
        group_calls=links(ComputationKey, NO_COMPUTATION, IdKey, nothing),
        subitems=column(Vector{ItemKey}, NO_SUBITEMS, IdKey, items),
        shared=column(Union{Nothing,SharedRoots}, nothing, IdKey, items),
        stating=column(ItemKey, NO_ITEM, IdKey, items),
        depth=column(Int32, Int32(-1), ComputationKey, computations),
        origin=column(IdKey, NO_ID, ComputationKey, computations),
        height=ints(ComputationKey, computations),
        first_value=column(ItemKey, NO_ITEM, ComputationKey, computations),
        outputs=column(Int32, Int32(-1), ComputationKey, computations),
        first_call=column(ComputationKey, NO_COMPUTATION, ComputationKey, computations),
        next_call=column(ComputationKey, NO_COMPUTATION, ComputationKey, computations),
        tally=ints(ComputationKey, computations),
        conflicts=Dict{ComputationKey,Vector{IdKey}}(),
        evaluated=Dict{Computation,ComputationKey}(),
        followers=Dict{IdKey,Vector{ComputationKey}}(),
        free_computations=ComputationKey[],
        computations=Int32(0),
        first_input=column(EdgeKey, NO_EDGE, ComputationKey, computations),
        first_reader=column(EdgeKey, NO_EDGE, ComputationKey, computations),
        next_input=column(EdgeKey, NO_EDGE, EdgeKey, edges),
        prev_input=column(EdgeKey, NO_EDGE, EdgeKey, edges),
        next_reader=column(EdgeKey, NO_EDGE, EdgeKey, edges),
        prev_reader=column(EdgeKey, NO_EDGE, EdgeKey, edges),
        free_edges=EdgeKey[],
        edges=Int32(0),
        type_number=column(Int32, Int32(1), ItemKey, values),
        next_value=column(ItemKey, NO_ITEM, ItemKey, values),
        next_claim=column(ItemKey, NO_ITEM, ItemKey, values),
        uses=ints(ItemKey, values),
        free_values=ItemKey[],
        values=Int32(0),
        type_numbers=IdDict{Type,Int32}(NoResult => Int32(1)),
        counts=zeros(Int, 6, 5),
        type_counts=TypeCounts[],
        hashed=BitSet(),
        eager=ComputationKey[],
        running=column(Bool, false, ComputationKey),
        again=column(Bool, false, ComputationKey),
        waiting=ints(ComputationKey),
        changed=column(Bool, false, ComputationKey),
        priority=column(UInt8, 0x00, ComputationKey),
        want=column(UInt8, 0x00, ComputationKey),
        request=column(UInt8, 0x00, ComputationKey),
        changes=column(UInt32, UInt32(0), ComputationKey, computations),
        execution=column(Union{Nothing,ComputationExecution}, nothing, ComputationKey),
        pending=column(Bool, false, EdgeKey),
        held=column(Any, nothing, ItemKey),
        process_methods=ProcessMethods[],
        code=IdDict{Type,Code}(),
        signatures=Dict{Tuple{UInt8,Int32,Int32},Type}(),
        codes=Dict{Tuple{UInt8,Int32,Int32},Code}(),
        queue=PriorityQueue(VIEWED_ITEM),
        marks=ComputationKey[],
        settles=Tuple{ComputationKey,Bool}[],
        ready=ComputationKey[],
        demanded=ComputationKey[],
        asks=ComputationKey[],
        refreshes=Tuple{ComputationKey,IdKey}[],
        restates=IdKey[],
        joins=IdKey[],
        moves=Tuple{IdKey,IdKey}[],
        followed=Tuple{IdKey,Int32}[],
        old_values=ItemKey[],
        output_ids=IdKey[],
        given_ids=IdKey[],
        written=(; items, computations, edges, values, members=Set{Tuple{IdKey,IdKey}}(),
            taken=Set{Tuple{ComputationKey,IdKey}}(), selections=Set{IdKey}()),
    )
    return Catalog((fields[name] for name in fieldnames(Catalog))...)
end

"""
The ids of the groups of each item, as a column of `Vector{String}`: each cell is a new vector.
"""
struct GroupIds <: AbstractVector{Vector{String}}
    catalog::Catalog
end
Base.size(groups::GroupIds) = size(groups.catalog.ids.to_id)
Base.getindex(groups::GroupIds, n::Union{Integer,IdKey}) = let catalog = groups.catalog
    found = catalog.groups.first[n]
    isnone(found) ? String[] : String[catalog.ids[g] for g in catalog.groups[n]]
end

"""
The id of the source item of each item, as a column of `String`, or `""`.
"""
struct SourceIds <: AbstractVector{String}
    catalog::Catalog
end
Base.size(sources::SourceIds) = size(sources.catalog.ids.to_id)
Base.getindex(sources::SourceIds, n::Union{Integer,IdKey}) = let catalog = sources.catalog
    catalog.versions.latest[n] == NO_COMPUTATION ? "" : catalog.ids[catalog.source[n]]
end

"""
A *version* of the items of a workspace, as windows and scripts read it: the columns of the items
by their id keys (`id`; `version`, the computation of the latest version, 0 when the workspace does
not have the item; `label`, `type`, `value`, the key of the latest value that has a result,
`groups` and `source`), the metadata columns by the keys of the values, the `errors` and the counts
of the workspace, the counts of each type of value that a computation takes (see `TypeCounts`), and
the generation of its publish. The columns are those of the catalog, which the bookkeeper writes in
place, so a reader sees changes at once; `metadata`, `errors`, `counts`, `types` and `generation`
stay as they were published.
"""
struct Version
    catalog::Catalog
    columns::@NamedTuple{id::Column{String,IdKey}, version::Column{ComputationKey,IdKey}, label::Column{String,IdKey}, type::Column{Type,IdKey},
        value::Column{ItemKey,IdKey}, groups::GroupIds, source::SourceIds}
    metadata::Dict{Symbol,Column}
    errors::Base.PersistentDict{ComputationKey,Pair{String,String}}
    counts::WorkspaceCounts
    types::Vector{Pair{Type,TypeCounts}}
    generation::Int
end
Version(catalog::Catalog, errors, counts::WorkspaceCounts, generation::Int, types=Pair{Type,TypeCounts}[]) = Version(catalog,
    (; id=catalog.ids.to_id, version=catalog.versions.latest, catalog.label, catalog.type, catalog.value, groups=GroupIds(catalog), source=SourceIds(catalog)),
    copy(catalog.metadata), errors, counts, types, generation)

"""
What windows and scripts read of a workspace, and wait for: the latest published [`Version`](@ref),
the answers of `filter(f, workspace)`, and the passes of the bookkeeper. See [`Items.jl`](Workspace/Items.md).
"""
mutable struct Items
    @atomic version::Version
    const lock::ReentrantLock
    ## Notified at each publish, at each pass of `answer!`, and when the table closes.
    const published::Threads.Condition
    ## Under `lock`: the answer for each function given to `filter`, with the generation that it
    ## shows and the time when it was last asked for; the items whose cells shown by `filter` changed
    ## in the versions that `answer!` did not answer from yet; and the same items for `tell!`.
    const answers::Dict{Any,@NamedTuple{selection::Any, generation::Int, asked::Float64}}
    pending::Set{IdKey}
    untold::Set{IdKey}
    ## Notified when answers are asked for, after a publish that changes them, and at each write of
    ## the shared state: it wakes `answer!`.
    const asking::Base.Event
    ## Under `lock`: the passes of the bookkeeper that found no work, and the number of the last
    ## pass; see `wait_workspace_idle!`.
    passes::Int
    idle::Int
    closed::Bool
    ## Owned by the bookkeeper: the `time()` of the last publish, and whether work ran then.
    published_at::Float64
    working::Bool
    ## The task that opens the tables of the items for queries, in `catalog.duckdb`, which `fetch`
    ## gives; under `lock`, the items that changed since `write_items!` last wrote them there, the
    ## generation that the tables show, and the calls of `query_items` that wait for them.
    const table::Task
    unwritten::Set{IdKey}
    written::Int
    queries::Int
end
Items(catalog::Catalog, table::Task) = (lock = ReentrantLock(); Items(Version(catalog, catalog.errors, WorkspaceCounts(), 0), lock, Threads.Condition(lock),
    Dict{Any,@NamedTuple{selection::Any, generation::Int, asked::Float64}}(), Set{IdKey}(), Set{IdKey}(), Base.Event(true), 0, 0, false, 0.0, false,
    table, Set{IdKey}(), -1, 0))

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
    ## input and, under "views", the views added and removed; the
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
    ## The errors that a read of `errors` last listed, with their computations in the order of the
    ## list; see `read`.
    failures::Pair{Any,Vector{ComputationKey}}
    ## Notified when the revision of an address may have changed, and when the workspace stops: it
    ## wakes `tell!`.
    const event::Base.Event
    ## Notified when a view or a value changed, and when the workspace stops: it wakes `save!`.
    const changed::Base.Event
    @atomic closed::Bool
end

# What the tree views of one workspace keep, as values join and leave groups, and the order of its
# items:
#
# - `lists`, under `:all`, the items that `AllItems` gives: their ids and their id keys, in the
#   order of these keys, and the number of changes of the list. The bookkeeper
#   changes it as an item joins or leaves (see `shown!`), so a read takes only the rows it returns.
# - `members`, the lists `:inbox`, the source items whose read has given no result yet, and
#   `:failed`, those whose read failed, in the order in which they first came to the workspace,
#   which is the order of the source. `idkeys` holds the key of each id,
#   which gives that order. `moved` holds, for each list, the values that joined or left it since
#   the last read, with their keys; a read applies them, so that a value takes no time to join
#   or leave.
# - `filed`, the list of each source item, by its id key, that shows in the inbox (`:inbox`) or with
#   the failed reads (`:failed`); every other value shows in the tree. Only the bookkeeper uses it.
# - `changes`, the number of changes of `members`.
# - `views`, what each tree view kept from its last read (see `ViewTree`), and `orders`, the
#   orders of each view with a `sort`, by the id of the view (see `ViewOrder`).
# - `placements`, where each tree view places the items, by the id of the view (see `Placement`).

# One list of ids as a tree view shows it, at one place of the tree: the first level, or the
# members of an expanded group. `positions` holds the positions in `list` of the expanded groups
# that open there, `inner` the lists shown under each of them, and `after` the number of lines of
# this list up to the last line under each of them. `height` is the number of lines of the list,
# and `passed` whether a group above it passes the filters of the view, or the view has none.
struct Shown
    list::Vector{String}
    depth::Int
    positions::Vector{Int}
    inner::Vector{Shown}
    after::Vector{Int}
    height::Int
    passed::Bool
end

# What one tree view keeps from its last read: the lists that it showed, as `shape`, with `key`,
# what they were made from (see `lines`); and the filters `filters` of the view, with what they
# found for each item in `verdicts`: whether they hide the item, and whether it passes them.
mutable struct ViewTree
    key::Any
    shape::Shown
    filters::Any
    verdicts::Dict{String,Tuple{Bool,Bool}}
end
ViewTree() = ViewTree(nothing, Shown(String[], 0, Int[], Shown[], Int[], 0, true), nothing, Dict{String,Tuple{Bool,Bool}}())

# What one view with a `sort` keeps from its last read: the entries `sort` that it sorted by, and
# under the key of each list that it sorted, in `orders`, what the list was sorted from, the ids in
# the order of the view, and a place for the sort key of each, which `ordered!` fills only while it
# searches (see `ordered!`). A tree view sorts each list that
# it shows, and another view the rows of its input.
mutable struct ViewOrder
    sort::Vector{Tuple{Symbol,Function,Bool}}
    orders::Dict{Any,Tuple{Any,Vector{String},Vector{Any}}}
end
ViewOrder() = ViewOrder(Tuple{Symbol,Function,Bool}[], Dict{Any,Tuple{Any,Vector{String},Vector{Any}}}())

# The table of the tree view with the id `view`: where it places each item, as its state `groupby`
# says (see `place!`). The bookkeeper changes it, under the lock of the trees, except for `wanted`,
# the state `groupby` that the view last had:
#
# - `groupby`, the state `groupby` that the items are placed by, and `hooked`, what
#   `DataBrowserAPI.groupby` answered for each type that a group of the workspace has.
# - `places`, the groups that each item shows under, by the id of the item: the id of each group,
#   or `(:failed, id)` for a failed read. An item that shows under no group has no entry.
# - `lists`, the other direction: under the id of a group, the items that show under it, under
#   `(:failed, id)` the failed reads among them, and under `:roots` and `(:failed, :roots)` the
#   items at the first level. Each list holds the ids and their id keys, in the
#   order of these keys, and the number of its changes. `changes` counts every change.
# - `sweep`, the number of the last time that the bookkeeper started to place every item again.
mutable struct Placement
    const view::String
    wanted::Union{Nothing,Dict{String,Bool}}
    groupby::Dict{String,Bool}
    hooked::Dict{Type,Bool}
    places::Dict{String,Vector{Any}}
    lists::Dict{Any,Tuple{Vector{String},Vector{IdKey},Int}}
    changes::Int
    sweep::Int
end
Placement(view::String) = Placement(view, nothing, Dict{String,Bool}(), Dict{Type,Bool}(), Dict{String,Vector{Any}}(),
    Dict{Any,Tuple{Vector{String},Vector{IdKey},Int}}(), 0, 0)

struct Trees
    lists::Dict{Any,Tuple{Vector{String},Vector{IdKey},Int}}
    members::Dict{Any,Vector{String}}
    idkeys::Dict{Any,Vector{IdKey}}
    moved::Dict{Any,Vector{Tuple{String,IdKey,Bool}}}
    filed::Dict{IdKey,Symbol}
    changes::Base.RefValue{Int}
    views::Dict{String,ViewTree}
    orders::Dict{String,ViewOrder}
    placements::Dict{String,Placement}
end
Trees() = Trees(Dict{Any,Tuple{Vector{String},Vector{IdKey},Int}}(), Dict{Any,Vector{String}}(), Dict{Any,Vector{IdKey}}(), Dict{Any,Vector{Tuple{String,IdKey,Bool}}}(), Dict{IdKey,Symbol}(),
    Ref(0), Dict{String,ViewTree}(), Dict{String,ViewOrder}(), Dict{String,Placement}())

"""
    OpenSource(source, idkey)

A source of the project while the project is open: the source as `open_source` gave it, and the
key of its id; the id keys of the source items that it reported since its last complete batch
(see `SourceChanges`), and those that are not read, because another source has their ids; whether
it sent a complete batch yet, or stopped; and its error, the last failure that it reported until
its next batch, which says whether it has source items that are not read.
"""
mutable struct OpenSource
    const source::AbstractDataSource
    const idkey::IdKey
    ## TODO(typed keys): the id keys as integers, which a `BitSet` holds.
    const reported::BitSet
    const conflicts::BitSet
    listed::Bool
    error::String
end
OpenSource(source::AbstractDataSource, idkey::IdKey) = OpenSource(source, idkey, BitSet(), BitSet(), false, "")

"""
One open project and all package-managed state belonging to it.

The bookkeeper alone writes `catalog`; other tasks change it by giving the bookkeeper a function to
run, with `post!` or `onbookkeeper` (see [`Engine.jl`](Workspace/Engine.md)).
"""
mutable struct Workspace
    project::AbstractProject
    sources::Vector{OpenSource}
    ## The folder of the project, which holds its saved data, such as `tags.txt` and
    ## `databrowser.toml`; and the file whose lock says that the project is open (see
    ## `lock_project`).
    folder::String
    locked::IOStream
    catalog::Catalog
    ## The workers and the bookkeeper task; whether it sleeps, and the event that wakes it; the
    ## functions that other tasks give it to run, under `inbox_lock`; whether it stops; and, once it
    ## stopped, the error that a function given to it then throws.
    workers::Vector{Worker}
    bookkeeper::Union{Nothing,Task}
    @atomic sleeping::Bool
    wake::Base.Event
    inbox::Vector{Any}
    inbox_lock::Threads.SpinLock
    @atomic stopping::Bool
    failure::Union{Nothing,Exception}
    ## The jobs that the bookkeeper took back from a worker, to give to another.
    revoked::Vector{Job}
    ## The id keys of the items whose cells changed since the last publish.
    changed::Vector{IdKey}
    ## Jobs that run now, and jobs that ended since the workspace opened; and as `work_counts` gives
    ## them, written by the bookkeeper.
    running::Int
    completed::Int
    @atomic work::NTuple{3,Int}
    ## The results that wait to go to their stores, as (store, type, revision, value) or a
    ## `delete!` as (store, type, revision, nothing), which the bookkeeper hands to `write!` tasks;
    ## and how many of these tasks run.
    writes::Vector{Write}
    @atomic writing::Int
    ## The values whose results wait to go to their stores: the catalog holds them until then.
    unwritten::Set{ItemKey}
    ## The store that the project chooses for each result type, or a `MemoryStore` when `storage`
    ## throws.
    stores::Stores
    items::Items
    ## The shared state, and the lock that its writers take; see `share!`.
    @atomic shared::Shared
    shared_lock::ReentrantLock
    views::Views
    ## What the tree views keep, under its lock; `filed!`, `place!` and `regroup!` change it.
    trees::Base.Lockable{Trees,ReentrantLock}
    cache::WorkspaceCache
    ## The open file `catalog.lmdb`, which saves `catalog` while the workspace runs with a cache.
    catalog_file::Union{Nothing,CatalogFile}
    ## Requested disk cache. Kept even when a schema error falls back to a memory cache, so a
    ## rebuild can open a real disk cache again.
    disk_cache::Bool
    ## The tasks that `stop!` waits for; see `track_task!`.
    background_tasks::Base.Lockable{Vector{Task},ReentrantLock}
    ## Held for the whole of `modify_workspace!` and `close_workspace!`, so that one waits for the
    ## other.
    lifecycle_lock::ReentrantLock
    ## Increased on every change: each publish of the items or of the shared state takes the next
    ## number as its generation.
    generation::Base.Threads.Atomic{Int}
    ## The last computed status with the generation it reflects, replaced as one value so that
    ## concurrent callers of `workspace_status` never pair a status with the wrong generation.
    @atomic status::Pair{Int,WorkspaceStatus}
    cancel_source::CancellationTokenSource
    closed::Bool
    ## What the engine did in each second; see `Timeline.jl`.
    timeline::Timeline
    ## The sources of the project until the bookkeeper finishes opening, `nothing` after; and the
    ## event that windows and scripts wait for before they read the items (see `finish_opening!`).
    pending_sources::Union{Nothing,Vector{AbstractDataSource}}
    opened::Base.Event
end

"""
Create the state of `project` with its sources `opened`, with the computations that the cache saved
in `folder`. The lock of the project, `locked`, is held already. Nothing runs until
[`start!`](@ref), and the bookkeeper then finishes opening (see [`finish_opening!`](@ref)).
"""
function Workspace(
    project::AbstractProject,
    opened::Vector{AbstractDataSource},
    folder::String,
    locked::IOStream;
    rebuild::Bool=false,
    cache::Bool=true,
)::Workspace
    ## A rebuild empties the tables that `catalog.lmdb` saved for this project.
    catalog_file = cache ? open_catalog_file(joinpath(folder, CATALOG_FILENAME), project; rebuild) : nothing
    catalog = catalog_file === nothing ? fresh_catalog(project) : load_catalog(catalog_file, project)
    cache_state = WorkspaceCache(cache, nothing, rebuild ? :rebuild : :update)
    workspace = Workspace(
        project, OpenSource[], folder, locked, catalog,
        Worker[], nothing, false, Base.Event(true), Any[], Threads.SpinLock(), false, nothing, Job[], IdKey[], 0, 0, (0, 0, 0),
        Write[], 0, Set{ItemKey}(),
        Stores(project, cache_state),
        ## Opening `catalog.duckdb` takes milliseconds, which opening does not wait for.
        Items(catalog, Threads.@spawn item_table(folder, project, catalog_file)),
        (; tags(project, folder)..., generation=0),
        ReentrantLock(),
        Views(project, folder),
        Base.Lockable(Trees()),
        cache_state, catalog_file,
        cache,
        Base.Lockable(Task[]), ReentrantLock(),
        Base.Threads.Atomic{Int}(0), -1 => WorkspaceStatus(),
        CancellationTokenSource(), false,
        Timeline(),
        opened, Base.Event(),
    )
    return workspace
end

"""
    finish_opening!(workspace)

Internal. Finish opening the workspace, as the first work of its bookkeeper: place the items in the
views, remove the sources that the
project no longer has, restore the selections and the outputs of the views, check the code, and
start the tasks that serve windows and scripts. Until it ends, [`published`](@ref) waits.
"""
function finish_opening!(workspace::Workspace)::Nothing
    catalog, catalog_file = workspace.catalog, workspace.catalog_file
    ## The calls of `process` that take an `eager` value run without being asked, as when they were made.
    for c in catalog.eager
        catalog.state[c] != REMOVED && catalog.kind[c] in (PROCESS, GROUP, MEMBER) && want!(catalog, c, BACKGROUND_ITEM)
    end
    empty!(catalog.eager)
    append!(workspace.sources, OpenSource(source, get!(catalog.ids, id(source))) for source in workspace.pending_sources)
    foreach(opened -> catalog.owner[opened.idkey] = opened.idkey, workspace.sources)
    ## The views show the items of the catalog, and the source items of the sources that the
    ## project no longer has leave. Both read every item, so the bookkeeper does them in batches
    ## between its other work, as after a change of `groupby` (see `regroup!`): windows read at
    ## once, and a view shows the items placed so far until every item has its place.
    next = Int32(1)
    function place_batch()
        stop = time_ns() + PLACING_NS
        while next <= length(catalog.ids) && time_ns() < stop
            x = IdKey(next)
            if isnone(catalog.owner[x]) || any(opened -> opened.idkey == catalog.owner[x], workspace.sources)
                filed!(workspace, x); shown!(workspace, x)
            else
                remove_source_item!(workspace, catalog.ids[x])
            end
            next += Int32(1)
        end
        next <= length(catalog.ids) && post!(place_batch, workspace)
        return nothing
    end
    post!(place_batch, workspace)
    ## Each view that `databrowser.toml` kept follows its states.
    foreach(id -> stated!(workspace, id, workspace.views.views[id]), workspace.views.order)
    catalog_file === nothing || restore_selections!(workspace)
    catalog_file === nothing || restore_orders!(workspace)
    restore_outputs!(workspace)
    workspace.pending_sources = nothing
    ## Windows and scripts start from the items as opening placed them.
    @atomic workspace.items.version = Version(catalog, catalog.errors, WorkspaceCounts(), 0)
    notify(workspace.opened)
    ## Comparing the code of every computation with the saved code takes the time of the number of
    ## computations, and only turns results stale: windows read meanwhile, and a later version
    ## shows the stale results. The bookkeeper shares its thread with the tasks that waited for
    ## the opening, so it lets them run first.
    yield()
    confirm_code!(workspace)
    start_tasks!(workspace)
    return nothing
end

"""
    published(workspace) -> Version

Internal. The items of `workspace` as windows and scripts read them: the [`Version`](@ref) that the
bookkeeper published last, once the workspace has finished opening. It waits until then, and throws
when opening failed.
"""
function published(workspace::Workspace)::Version
    wait(workspace.opened)
    workspace.pending_sources === nothing || error("The workspace failed to open: ", something(workspace.failure, "closed"))
    return @atomic workspace.items.version
end

# Whether the workspace has every source item that its sources had when it opened.
sources_listed(workspace::Workspace)::Bool = all(opened -> opened.listed, workspace.sources)

# The source that gives the source item with the id key `x`, or the source with that id key.
function source_of(workspace::Workspace, x::IdKey)::AbstractDataSource
    owner = workspace.catalog.owner[x]
    return workspace.sources[findfirst(opened -> opened.idkey == owner, workspace.sources)].source
end

# ---------------------------------------------------------------------------
# Pretty printing
# ---------------------------------------------------------------------------

Base.show(io::IO, workspace::Workspace) = print(
    io,
    "Workspace(", project_name(workspace.project), ", ", length(items(workspace)), " items)",
)

function Base.show(io::IO, ::MIME"text/plain", workspace::Workspace)
    println(io, "Workspace · ", project_name(workspace.project))
    println(io, "  folder:       ", workspace.folder)
    println(io, "  sources:      ", join((id(opened.source) for opened in workspace.sources), ", "))
    println(io, "  listed:       ", sources_listed(workspace))
    println(io, "  items:        ", length(items(workspace)))
    print(io,   "  failures:     ", length((@atomic workspace.items.version).errors))
    workspace.closed && print(io, "\n  (closed)")
end

include("Workspace/Items.jl")
include("Workspace/Tags.jl")
include("Workspace/ItemTable.jl")
include("Workspace/Engine.jl")
include("Workspace/Pipeline.jl")
include("Workspace/Evaluate.jl")
include("Workspace/Catalog.jl")
include("Workspace/Operations.jl")
include("Workspace/Status.jl")
include("Workspace/Calls.jl")
include("Workspace/Values.jl")
include("Workspace/Sorting.jl")
include("Workspace/Views.jl")
include("Workspace/Tree.jl")

end
