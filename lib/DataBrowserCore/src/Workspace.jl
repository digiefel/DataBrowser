module Workspace

using Printf
using Dates: now
import Dates
using SHA: sha1
import Revise
import InteractiveUtils
import StructArrays, Tables
import FileWatching, JSON, LMDB, StructUtils, TOML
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

using Base.ScopedValues: ScopedValue, with
using ..CodeRevisions: CodeRevision, code_revision
using DataBrowserAPI: metadata_dict

using DataBrowserCache: ProjectCacheSchemaError, MemoryCache, drop!, safe_copy
import DataBrowserCache
import DataBrowserCache: query_items, read_tables, checkpoint!, edit!, ItemDatabase, ItemRow, ValueRow, ValueEdit, read_values, saved_values, metadata_types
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
import DataBrowserAPI: AbstractView, ViewInput, ViewOutput, SelectionOutput, SelectedItems, FixedItems, Link, Computed, kind, output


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

include("Workspace/Config.jl")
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
        state=column(State, REMOVED, ComputationKey, computations),
        revision=column(UInt64, UInt64(0), ComputationKey, computations),
        result=column(UInt64, UInt64(0), ComputationKey, computations),
        result_type=column(Type, Nothing, ComputationKey, computations),
        described=column(UInt64, UInt64(0), ComputationKey, computations),
        errors=Base.PersistentDict{ComputationKey,Pair{String,String}}(),
        group_members=PagedDict{ComputationKey,GroupCallMembers}(),
        computation=Dict{ComputationKey,Computation}(),
        assigned=Base.PersistentDict{String,Computation}(),
        edge_input=column(ComputationKey, NO_COMPUTATION, EdgeKey, edges),
        edge_reader=column(ComputationKey, NO_COMPUTATION, EdgeKey, edges),
        weak=column(Bool, false, EdgeKey, edges),
        idkey=column(IdKey, NO_ID, ItemKey, values),
        maker=column(ComputationKey, NO_COMPUTATION, ItemKey, values),
        value_type=column(Type, NoResult, ItemKey, values),
        value_members=column(Union{Nothing,Vector{String}}, nothing, ItemKey, values),
        value_groups=column(Vector{String}, NO_IDS, ItemKey, values),
        value_eager=column(Bool, false, ItemKey, values),
        value_parent=column(IdKey, NO_ID, ItemKey, values),
        value_parentindices=column(Vector{Vector{StepRange{Int,Int}}}, NO_PARENTINDICES, ItemKey, values),
        value_revision=column(UInt64, UInt64(0), ItemKey, values),
        value_hash=column(UInt64, UInt64(0), ItemKey, values),
        value_signature=ints(ItemKey, values),
        metadata_signatures=Vector{Pair{Symbol,Type}}[],
        signature_numbers=Dict{Vector{Pair{Symbol,Type}},Int32}(),
        signature_counts=Int[],
        signature=Pair{Symbol,Type}[],
        name_types=Dict{Symbol,Dict{Type,Int}}(),
        changed_names=Set{Symbol}(),
        column_types=Dict{Symbol,Type}(),
        code_revisions=Dict{Tuple{UInt8,Int32,Int32},UInt64}(),
        method_revisions=UInt64[],
        versions=VersionTable(links(ComputationKey, NO_COMPUTATION, IdKey, items)),
        value=column(ItemKey, NO_ITEM, IdKey, items),
        row_value=column(ItemKey, NO_ITEM, IdKey, items),
        type=column(Type, Any, IdKey, items),
        source=column(IdKey, NO_ID, IdKey, items),
        read=column(ComputationKey, NO_COMPUTATION, IdKey, items),
        claims=column(ItemKey, NO_ITEM, IdKey, items),
        memberships=column(Vector{Tuple{IdKey,Int32}}, Tuple{IdKey,Int32}[], IdKey, items),
        stated=column(Union{Nothing,Vector{Tuple{IdKey,IdKey}}}, nothing, ItemKey, values),
        parents=links(IdKey, NO_ID, IdKey, items),
        members=PagedDict{IdKey,Set{IdKey}}(),
        groups=links(IdKey, NO_ID, IdKey, items),
        group_calls=links(ComputationKey, NO_COMPUTATION, IdKey, items),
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
        unfinished=Int32[],
        hashed=BitSet(),
        value_rows=Pair{IdKey,Pair{ItemKey,ValueRow}}[],
        linked=Set{IdKey}(),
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
        needs=column(Bool, false, ComputationKey),
        consumers=ints(ComputationKey),
        held=Dict{Union{IdKey,ComputationKey},Int}(),
        turned=ComputationKey[],
        released=ComputationKey[],
        process_methods=ProcessMethods[],
        code=IdDict{Type,Code}(),
        signatures=Dict{Tuple{UInt8,Int32,Int32},Type}(),
        codes=Dict{Tuple{UInt8,Int32,Int32},Code}(),
        queue=PriorityQueue(INTERACTIVE),
        marks=ComputationKey[],
        settles=Tuple{ComputationKey,Bool}[],
        lost=Dict{ComputationKey,String}(),
        ready=ComputationKey[],
        demanded=ComputationKey[],
        asks=ComputationKey[],
        refreshes=Tuple{ComputationKey,IdKey}[],
        restates=IdKey[],
        joins=IdKey[],
        moves=Tuple{IdKey,IdKey}[],
        followed=Tuple{IdKey,Int32}[],
        old_values=ItemKey[],
        old_types=Int32[],
        raising=ComputationKey[],
        output_ids=IdKey[],
        given_ids=IdKey[],
        lists=Tuple{UInt8,Int32,Int32}[],
        written=(; items, computations, edges, values, notes=Set{ComputationKey}(), members=Set{Tuple{IdKey,IdKey}}(),
            taken=Set{Tuple{ComputationKey,IdKey}}(), coded=Set{Tuple{Tuple{UInt8,Int32,Int32},ComputationKey}}(),
            selections=Set{IdKey}(), sources=String[]),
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
not have the item; `type`, `value`, the key of the latest value that has a result, `groups` and
`source`), the `errors` and the counts of the workspace, the counts of each type of value that a
computation takes (see `TypeCounts`), and the generation of its publish. The columns are those of
the catalog, which the bookkeeper writes in place, so a reader sees changes at once; `errors`,
`counts`, `types` and `generation` stay as they were published. The labels and the metadata of the
values are in `catalog.duckdb` (see [`value_rows`](@ref)).
"""
struct Version
    catalog::Catalog
    columns::@NamedTuple{id::Column{String,IdKey}, version::Column{ComputationKey,IdKey}, type::Column{Type,IdKey},
        value::Column{ItemKey,IdKey}, groups::GroupIds, source::SourceIds}
    errors::Base.PersistentDict{ComputationKey,Pair{String,String}}
    counts::WorkspaceCounts
    types::Vector{Pair{Type,TypeCounts}}
    generation::Int
end
Version(catalog::Catalog, errors, counts::WorkspaceCounts, generation::Int, types=Pair{Type,TypeCounts}[]) = Version(catalog,
    (; id=catalog.ids.to_id, version=catalog.versions.latest, catalog.type, catalog.value, groups=GroupIds(catalog), source=SourceIds(catalog)),
    errors, counts, types, generation)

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
    ## Under `lock`: among those, the items whose rows of `members` and `inputs` change too.
    linked::Set{IdKey}
    written::Int
    queries::Int
    ## Under `lock`: the rows of `catalog.duckdb` that the bookkeeper handed to its writer and that
    ## it has not written yet, and those that it writes now, by item; a reader finds them there first
    ## (see `item_rows`). Each is the key of the latest value of the item and the label and the
    ## metadata of that value; or `NO_ITEM` and the label of an item without a value.
    rows::Dict{IdKey,Pair{ItemKey,ValueRow}}
    writing::Dict{IdKey,Pair{ItemKey,ValueRow}}
    ## Under `lock`: the bytes of memory that the rows of `rows` hold, as `byte_size` counts them,
    ## and a row that replaces another counts again. When they reach `row_byte_limit`, the setting
    ## `store_write_memory_limit` of the project, the writer writes at once, and the bookkeeper
    ## waits for it.
    row_bytes::Int
    @atomic row_byte_limit::Int
    ## What a generation of this session adds to in `catalog.duckdb`, so that it is higher than those
    ## of earlier sessions; and the generation there of the last transaction (see `item_table`).
    const base::Int
    @atomic saved::Int
    ## Whether the writer of `catalog.duckdb` has looked, as the workspace opened, for the values
    ## whose rows that file lost (see `describe_lost!`); until then the workspace is not idle.
    @atomic checked::Bool
end
Items(catalog::Catalog, table::Task, base::Int, saved::Int, row_byte_limit::Int) = (lock = ReentrantLock(); Items(Version(catalog, catalog.errors, WorkspaceCounts(), 0), lock, Threads.Condition(lock),
    Dict{Any,@NamedTuple{selection::Any, generation::Int, asked::Float64}}(), Set{IdKey}(), Set{IdKey}(), Base.Event(true), 0, 0, false, 0.0, false,
    table, Set{IdKey}(), Set{IdKey}(), -1, 0, Dict{IdKey,Pair{ItemKey,ValueRow}}(), Dict{IdKey,Pair{ItemKey,ValueRow}}(),
    0, row_byte_limit, base, saved, false))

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
    ## The event of the views, which wakes `tell!` when the subscription closes.
    const event::Base.Event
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
    ## The items whose data each place shows, such as a window or an input of a view; see `shows!`.
    const shown::Dict{String,Set{IdKey}}
    const lost::Vector{Pair{String,Any}}
    ## The ids of the views that `unvisualize!` removed since the workspace opened, which a view
    ## without an id does not take, so that a client can add a removed view again under its id.
    const removed::Set{String}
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
    ## Under `lock`: for each folder with a file that a function subscribes to, what follows the
    ## changes of its files; see `Files.jl`.
    const monitors::Dict{String,FileWatching.FolderMonitor}
    ## Under `lock`: the view types that clients described, each as a `ClientView` with the starting
    ## value of each state, by its name; and how many descriptions came since the workspace opened,
    ## which counts in the revision of `viewtypes`. See `describe_view!`.
    const described::Dict{String,AbstractView}
    descriptions::Int
    ## Owned by the bookkeeper: the computations of the outputs of each view that it keeps, the
    ## latest last; see `outputs`.
    const kept::Dict{String,Vector{ComputationKey}}
    ## Under `lock`: for each view, the error that its `output` threw last, with the values that it
    ## read with, as `OutputOf` writes them; see `view_output`.
    const thrown::Dict{String,Pair{String,Any}}
end

# One list of ids as a tree view shows it, at one place of the tree: the first level
# (`group = missing`), or the members of an expanded group, in the variant `variant` of the list
# (see Lists.jl). `length` is the number of its ids, `positions`
# holds the positions of the expanded groups that open there, `inner` the lists shown under each
# of them, and `after` the number of lines of this list up to the last line under each of them.
# `height` is the number of lines of the list, and `passed` whether a group above it passes the
# filters of the view, or the view has none. The order of the view holds the ids themselves.
struct Shown
    group::Union{Missing,String}
    variant::String
    depth::Int
    length::Int
    positions::Vector{Int}
    inner::Vector{Shown}
    after::Vector{Int}
    height::Int
    passed::Bool
end

# A block of a list of an order: its number and the number of its keys, then the keys of its items,
# or `nothing` once only `catalog.lmdb` holds them; and whether `catalog.lmdb` has a block with this
# number. The vector of keys never changes: a block that changes gets another one.
mutable struct OrderBlock
    const number::Int32
    const count::Int
    keys::Union{Nothing,Vector{Int32}}
    saved::Bool
end
OrderBlock(number, keys::Vector{Int32}; saved::Bool=false) = OrderBlock(number, length(keys), keys, saved)

# A list of an order: the id of its group, or `missing` for the first level, and its variant (see
# Lists.jl).
const ListKey = Tuple{Union{Missing,String},String}

# The parts of the filter of a view (see `split_filter`).
struct FilterParts
    whole::String
    hiding::String
    seeks::Bool
    alone::Bool
end
narrows(filters::FilterParts)::Bool = filters.whole != "true"

# The order of the items of one view, which each read of the view takes its page from (see Orders.jl).
mutable struct ViewOrder
    ## Held by each read of the view, and to save the order.
    const lock::ReentrantLock
    ## The number of the order in `catalog.lmdb`, and the highest number of its blocks.
    const number::Int32
    next::Int32
    ## What the lists follow: the states of the view (see `order_key`), the
    ## last filter that `split_filter` parsed, with its parts, the ids of the input of the
    ## view, or `nothing` for every item of the workspace, the expanded and the collapsed groups,
    ## and whether the reader of `catalog.duckdb` holds the tables of the filter (see Lists.jl).
    key::Union{Nothing,String}
    filter::String
    filters::FilterParts
    given::Union{Nothing,Vector{String}}
    expanded::Vector{String}
    collapsed::Vector{String}
    filtered::Bool
    const lists::Dict{ListKey,Vector{OrderBlock}}
    ## In each list, the items that can open: their positions, their ids and whether they pass.
    const opening::Dict{ListKey,Vector{Tuple{Int,String,Bool}}}
    ## The shape of the lines of a tree, or `nothing` after a change, and the number of the ids that
    ## show under each item that a read returned since then.
    shape::Union{Nothing,Shown}
    const counts::Dict{String,Int}
    ## Whether only `catalog.lmdb` holds the order, as the last session saved it; whether it changed
    ## since it was saved; and the numbers of the saved blocks that it no longer has.
    saved::Bool
    unsaved::Bool
    const freed::Vector{Int32}
    ## The generation of `catalog.duckdb` that the order follows (see `item_table`).
    generation::Int
end
ViewOrder(number::Integer) = ViewOrder(ReentrantLock(), number, 0, nothing, "", FilterParts("true", "true", false, true), nothing, String[], String[], false, Dict(), Dict(), nothing, Dict(), false, false, Int32[], -1)

# What the workspace keeps to list its items in views: the order of each view, by its id; what
# `DataBrowserAPI.groupby` answered for each type of the values (see `groups_by`); whether
# `open_orders!` ran, the file that holds the saved orders, and the highest number of an order; and
# the digest of the tags (see `tags_digest`).
mutable struct Trees
    const views::Dict{String,ViewOrder}
    const hooked::Dict{Type,Bool}
    opened::Bool
    file::Union{Nothing,CatalogFile}
    number::Int32
    digest::Pair{Any,String}
end
Trees() = Trees(Dict{String,ViewOrder}(), Dict{Type,Bool}(), false, nothing, 0, nothing => "")

"""
    OpenSource(source, idkey)

A source of the project while the project is open: the source as `open_source` gave it, and the
key of its id; the id keys of the source items that it reported since its last complete batch
(see `SourceChanges`), those that it reported in this session and still has, and those that are
not read, because another source has their ids; whether
it reported a source item that its list lacks, since the last batch; whether it sent a complete
batch yet, or stopped; its error,
the last failure that it reported until its next batch, which says whether it has source items that
are not read; and whether it can give a source item again, with a `read(source, ids)` of its own.
"""
mutable struct OpenSource
    const source::AbstractDataSource
    const idkey::IdKey
    ## TODO(typed keys): the id keys as integers, which a `BitSet` holds.
    const reported::BitSet
    const seen::BitSet
    const conflicts::BitSet
    added::Bool
    listed::Bool
    error::String
    const gives_again::Bool
end
OpenSource(source::AbstractDataSource, idkey::IdKey) =
    OpenSource(source, idkey, BitSet(), BitSet(), BitSet(), false, false, "", Base.invokelatest(which, read, Tuple{typeof(source),Vector{String}}) !==
        which(read, Tuple{AbstractDataSource,Vector{String}}))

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
    ## The jobs that wait for a worker outside the queue, by their priorities: those that the
    ## bookkeeper took back from a worker, and those that make a result again.
    prepared::Vector{Job}
    ## The results that are made again now, by their computations and revisions. Only the bookkeeper
    ## uses it.
    remaking::Dict{Tuple{ComputationKey,UInt64},Remake}
    ## The id keys of the items whose cells changed since the last publish.
    changed::Vector{IdKey}
    ## Jobs that run now, and jobs that ended since the workspace opened; and as `work_counts` gives
    ## them, written by the bookkeeper.
    running::Int
    completed::Int
    @atomic work::NTuple{3,Int}
    ## The values to delete from their stores, as (store, type, revision), which the bookkeeper
    ## hands to a task that deletes them; and whether such a task runs.
    forgotten::Vector{Tuple{AbstractStore,Type,UInt64}}
    @atomic deleting::Int
    ## The seconds of the jobs that gave values of each type, and their number, which say how long a
    ## value of the type takes to compute again (see `relieve_memory!`).
    computed::IdDict{Type,Tuple{Float64,Int}}
    ## The settings of the project; the bytes that the cache may hold, its `cache_memory_limit`; and
    ## whether a task drops values.
    config::ProjectConfig
    @atomic cache_limit::Int
    @atomic dropping::Bool
    ## The store that the project chooses for each result type, and the cache of the types without one.
    stores::Stores
    items::Items
    ## The shared state, and the lock that its writers take; see `share!`.
    @atomic shared::Shared
    shared_lock::ReentrantLock
    views::Views
    ## What the tree views keep, under its lock.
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
    views, config = Views(project, folder), ProjectConfig(project, folder)
    ## The milliseconds since 1970: a session takes fewer generations than it lasts milliseconds.
    base = max(round(Int, 1000time()), catalog_file === nothing ? 0 : (@atomic catalog_file.generation) + 1)
    workspace = Workspace(
        project, OpenSource[], folder, locked, catalog,
        Worker[], nothing, false, Base.Event(true), Any[], Threads.SpinLock(), false, nothing, Job[],
        Dict{Tuple{ComputationKey,UInt64},Remake}(), IdKey[], 0, 0, (0, 0, 0),
        Tuple{AbstractStore,Type,UInt64}[], 0, IdDict{Type,Tuple{Float64,Int}}(), config, byte_count(config.cache_memory_limit), false,
        Stores(project, cache_state, config),
        ## Opening `catalog.duckdb` takes milliseconds, which opening does not wait for.
        Items(catalog, Threads.@spawn(item_table(folder, project, catalog_file, base)), base,
            catalog_file === nothing ? -1 : (@atomic catalog_file.generation),
            byte_count(config.store_write_memory_limit, Val(:store_write_memory_limit))),
        (; tags(project, folder)..., generation=0),
        ReentrantLock(),
        views,
        Base.Lockable(Trees()),
        cache_state, catalog_file,
        cache,
        Base.Lockable(Task[]), ReentrantLock(),
        Base.Threads.Atomic{Int}(0), -1 => WorkspaceStatus(),
        CancellationTokenSource(), false,
        Timeline(),
        opened, Base.Event(),
    )
    setfield!(config, :changed, () -> apply_config!(workspace))
    return workspace
end

"""
    finish_opening!(workspace)

Internal. Finish opening the workspace, as the first work of its bookkeeper: remove the source
items of the sources that the project no longer has, restore the selections and the outputs of the views, check the code, and
start the tasks that serve windows and scripts. Until it ends, [`published`](@ref) waits.
"""
function finish_opening!(workspace::Workspace)::Nothing
    catalog, catalog_file = workspace.catalog, workspace.catalog_file
    ## The calls of `process` that take an `eager` value run without being asked, as when they were made.
    foreach(c -> want!(catalog, c, 0x01), catalog.eager)
    empty!(catalog.eager)
    append!(workspace.sources, OpenSource(source, get!(catalog.ids, id(source))) for source in workspace.pending_sources)
    foreach(opened -> catalog.owner[opened.idkey] = opened.idkey, workspace.sources)
    ## The source items of the sources that the project no longer has leave. Finding them reads
    ## the owner of every item, so it happens only when a source that the catalog saved at the last
    ## opening left, in batches between the other work of the bookkeeper.
    left = catalog_file === nothing ? Int32[] : setdiff(saved_sources(catalog_file), (opened.idkey.index for opened in workspace.sources))
    next = Int32(isempty(left) ? length(catalog.ids) + 1 : 1)
    ## The catalog saves the new list of sources in the same batch as the last removal of an item of
    ## a source that left, so that a session that ends before removes the rest at the next opening.
    save_sources!() = push!(empty!(catalog.written.sources), join((opened.idkey.index for opened in workspace.sources), ','))
    function leave_batch()
        stop = time_ns() + SLICE_NS
        while next <= length(catalog.ids) && time_ns() < stop
            x = IdKey(next)
            isnone(catalog.owner[x]) || any(opened -> opened.idkey == catalog.owner[x], workspace.sources) ||
                remove_source_item!(workspace, catalog.ids[x])
            next += Int32(1)
        end
        next <= length(catalog.ids) ? post!(leave_batch, workspace) : save_sources!()
        return nothing
    end
    isempty(left) ? save_sources!() : post!(leave_batch, workspace)
    ## Each view that `databrowser.toml` kept follows its states.
    foreach(id -> stated!(workspace, id, workspace.views.views[id]), workspace.views.order)
    catalog_file === nothing || restore_selections!(workspace)
    restore_outputs!(workspace)
    workspace.pending_sources = nothing
    ## Windows and scripts start from the items of the catalog.
    @atomic workspace.items.version = Version(catalog, catalog.errors, WorkspaceCounts(), 0)
    notify(workspace.opened)
    ## A sorted read of a window waits for `catalog.duckdb`, so its writer starts first.
    track_task!(workspace, Threads.@spawn write_items!(workspace.items, workspace))
    ## Comparing the code of every computation with the saved code takes the time of the number of
    ## computations, and only turns results stale: windows read meanwhile, and a later version
    ## shows the stale results. The bookkeeper shares its thread with the tasks that waited for
    ## the opening, so it lets them run first.
    yield()
    confirm_code!(workspace)
    ## A read that has to run waits until its source reports the source item, which may have left
    ## while the project was closed (see `watch!`).
    for c in unfinished_keys(catalog)
        catalog.kind[c] == READ && catalog.state[c] in (MISSING, STALE) && (catalog.want[c] = catalog.priority[c] = 0x00)
    end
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
include("Workspace/Consumers.jl")
include("Workspace/Pipeline.jl")
include("Workspace/Evaluate.jl")
include("Workspace/Catalog.jl")
include("Workspace/Operations.jl")
include("Workspace/Status.jl")
include("Workspace/Calls.jl")
include("Workspace/Values.jl")
include("Workspace/Views.jl")
include("Workspace/Files.jl")
include("Workspace/Lists.jl")
include("Workspace/Orders.jl")
include("Workspace/Tree.jl")

end
