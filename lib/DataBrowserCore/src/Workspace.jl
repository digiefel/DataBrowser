using Printf
using Dates: now
import Dates
using SHA: sha1
import Revise
import CodeTracking
using Base: JuliaSyntax
import JuliaSyntaxHighlighting
import InteractiveUtils
import Tables
import FileWatching, JSON, LMDB, StructUtils, TOML
using DataBrowserAPI: @timed_dbg
using CancellationTokens:
    CancellationToken,
    CancellationTokenSource,
    OperationCanceledException,
    cancel,
    get_token,
    is_cancellation_requested

using Base.ScopedValues: ScopedValue, with
using .CodeRevisions: CodeRevision, Tuned, changeable, code_age, code_revision, content, tune!
using DataBrowserAPI: metadata_dict

using DataBrowserCache: ProjectCacheSchemaError, MemoryCache, drop!, safe_copy, sql_text
import DataBrowserCache
import DataBrowserCache: query, read_tables, checkpoint!, edit!, ItemDatabase, ItemRow, ValueRow, SavedRow, SavedMetadata, rebuilt, ValueEdit, read_values, saved_values, metadata_types
import DataBrowserAnnotations: Tags
import DataBrowserAnnotations.Tags: Tag, TagState
using DataBrowserAPI: ComputationExecution
import DataBrowserAPI: last_execution, cache_info
using DataBrowserAPI: AbstractStore
import DataBrowserAPI: computation, inputs, evaluate
using DataBrowserAPI: ProjectConfig, explanation, settings, byte_count
using DataBrowserAPI: Command, commands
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
    selection,
    watch_source
import DataBrowserAPI: AbstractView, Address, ViewInput, kind, output, selected, code, view_methods, receive,
    escape_word, unescape_word


"""
The *shared state* of a workspace: its tags, as `tags.txt` keeps them, and why that file could not
be read, if it could not; and the generation of the write that made it. Clients set it, and every
client sees it: a script that tags items tags them in the browser too.

A write replaces the shared state whole with [`share!`](@ref), so a reader loads
`@atomic workspace.shared` and reads it without a lock. A published value never changes.
"""
const Shared = @NamedTuple{tags::TagState, tags_error::String, generation::Int}

"""
The cache of a workspace: the error that keeps a store file from use, such as an old layout, for
which the browser offers a rebuild, and whether the last opening loaded the saved tables (`:update`)
or started empty (`:rebuild`). A store sets `disk_error` when it first opens, from any thread.
"""
mutable struct WorkspaceCache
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

A script gets it from `workspace.status`. A client reads the address `status`, which gives the
same `level`, `label`, `detail` and `busy`, with the number of the errors and other counts. The status is
computed again only after the workspace changed.

- `level` drives the watcher's color/emphasis: `:busy`, `:fresh` or `:error`.
- `label` is a short word for a button or chip ("Working", "Ready", "Errors").
- `detail` is a sentence: the live activity while `busy`, otherwise the state. When a source failed,
  `tags.txt` could not be read or the engine stopped, it says why.
- `busy` is true until each source reported every source item, and while any work runs.
- `counts` carries the numbers shown by status watchers.
- `errors` lists failures as `failed => message`, streamed as they occur. `failed` is the id of the
  source item or item that failed, or else the name of the computation.
"""
struct WorkspaceStatus
    level::Symbol
    label::String
    detail::String
    busy::Bool
    counts::WorkspaceCounts
    errors::Vector{Pair{String,String}}
end

WorkspaceStatus() =
    WorkspaceStatus(
        :none, "Opening", "Opening the project…", true,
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
        source_item_type=column(Type, Nothing, IdKey, items),
        source_ids=column(Vector{String}, NO_IDS, IdKey, items),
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
        value_rows=Pair{IdKey,Pair{ItemKey,SavedRow}}[],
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
What windows and scripts read of a workspace, and wait for: the latest published [`Version`](@ref)
and the passes of the bookkeeper. See [`Items.jl`](Workspace/Items.md).
"""
mutable struct Items
    @atomic version::Version
    const lock::ReentrantLock
    ## Notified at each publish, at each write of the shared state, and when the table closes.
    const published::Threads.Condition
    ## Under `lock`: the items that changed in the versions that `tell!` has not told the views of.
    untold::Set{IdKey}
    ## Under `lock`: the items whose subitems changed in these versions.
    untold_parts::Set{IdKey}
    ## The number of passes that the bookkeeper started, which only the bookkeeper changes, and under
    ## `lock`, the number of the last pass that found no work; see `wait_workspace_idle!`.
    @atomic passes::Int
    idle::Int
    closed::Bool
    ## Owned by the bookkeeper: the `time()` of the last publish, and whether work ran then.
    published_at::Float64
    working::Bool
    ## The task that opens the tables of the items for queries, in `catalog.duckdb`, which `fetch`
    ## gives; under `lock`, the items that changed since `write_items!` last wrote them there, the
    ## generation that the tables show, and the calls of `query` that wait for them.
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
    rows::Dict{IdKey,Pair{ItemKey,SavedRow}}
    writing::Dict{IdKey,Pair{ItemKey,SavedRow}}
    ## Under `lock`: about the bytes of memory that the rows of `rows` hold, as the workers count them,
    ## and a row that replaces another counts again. When they reach `row_byte_limit`, the setting
    ## `store_write_memory_limit` of the project, the writer writes at once, and the bookkeeper
    ## waits for it.
    row_bytes::Int
    @atomic row_byte_limit::Int
    ## Whether the last write of `catalog.duckdb` failed, as when the disk is full (see `held`).
    @atomic failed::Bool
    ## What a generation of this session adds to in `catalog.duckdb`, so that it is higher than those
    ## of earlier sessions; and the generation there of the last transaction (see `item_table`).
    const base::Int
    @atomic saved::Int
    ## Whether the writer of `catalog.duckdb` has looked, as the workspace opened, for the values
    ## whose rows that file lost (see `describe_lost!`); until then the workspace is not idle.
    @atomic checked::Bool
end
Items(catalog::Catalog, table::Task, base::Int, saved::Int, row_byte_limit::Int) = (lock = ReentrantLock(); Items(Version(catalog, catalog.errors, WorkspaceCounts(), 0), lock, Threads.Condition(lock),
    Set{IdKey}(), Set{IdKey}(), 0, 0, false, 0.0, false,
    table, Set{IdKey}(), Set{IdKey}(), -1, 0, Dict{IdKey,Pair{ItemKey,SavedRow}}(), Dict{IdKey,Pair{ItemKey,SavedRow}}(),
    0, row_byte_limit, false, base, saved, false))

"""
    Wake()

An event that wakes one task, and that counts how often it was notified and how many of those
notifications the task has handled, so that [`wait_workspace_idle!`](@ref) knows whether the task
still has work. `wait` returns the count that the task takes, and the task passes it to `handled!`
when it is done.
"""
mutable struct Wake
    const event::Base.Event
    @atomic notified::Int
    @atomic handled::Int
end
Wake() = Wake(Base.Event(true), 0, 0)
Base.notify(wake::Wake) = (@atomic wake.notified += 1; notify(wake.event); nothing)
Base.wait(wake::Wake)::Int = (wait(wake.event); @atomic wake.notified)
handled!(wake::Wake, taken::Int) = (@atomic wake.handled = taken; nothing)
# Whether the task handled every notification.
handled(wake::Wake) = (@atomic wake.handled) == (@atomic wake.notified)

"""
A function that [`subscribe`](@ref) registered for the value at an address. `close(subscription)`
ends it.
"""
mutable struct Subscription
    const f::Any
    const address::String
    ## The base of `address`, whose revision the subscription follows (see `split_address`).
    const base::String
    ## For an address that continues into a value: the function that gives what the value at
    ## `address` follows from, and what it gave before the last call of `f`; see `subscribe`.
    const stamp_of::Any
    stamp::Any
    ## Under the lock of the views: the last revision given to `f`, and whether a call of `f` runs.
    sent::Int
    running::Bool
    @atomic closed::Bool
    ## The event of the views, which wakes `tell!` when the subscription closes.
    const event::Wake
end

# A script and its last run: the file, the text that ran, or `nothing` before the first run, the values of its variables, and the error that ended it.
struct Script
    path::String
    text::Union{Nothing,String}
    values::Dict{String,Any}
    failure::Union{Nothing,@NamedTuple{message::String, line::Int}}
end
Script(path) = Script(path, nothing, Dict{String,Any}(), nothing)

# The last run of a view: the view as it was then, with the items that its inputs held; a number for these items and their
# data; and the outputs of the view, by the values of the states that each was read with.
struct LastRun
    view::AbstractView
    stamp::UInt
    outputs::Dict{Vector{Any},Any}
end

# What the workspace keeps of the runs of a view in the mode `single`, and of a code view in both modes, under the lock of the views; see `Runs.jl`.
mutable struct ViewRuns
    ## `nothing` until the first run has its items.
    last::Union{Nothing,LastRun}
    ## How many runs started or were stopped. A run that finds a higher number than its own at its end has no effect.
    run_number::Int
    ## Whether a run waits for its items, and how many calls of the code of the view run.
    waiting::Bool
    computing::Int
    ## Whether something changed since the last run. With `needs_run`, only a run ends that, as after a change of the code. Otherwise, the
    ## view is up to date again when its items and states are those of the last run again.
    behind::Bool
    needs_run::Bool
    ## The script that a code view shows (see `Scripts.jl`), and a lock for one run of the code view at a time.
    script::Union{Nothing,Script}
    const run_lock::ReentrantLock
end
ViewRuns() = ViewRuns(nothing, 0, false, 0, false, false, nothing, ReentrantLock())

# The values that one code view wants (see `Variables.jl`): the code that it shows, and for each of its functions the signatures of its methods and the runs that can give them.
const WantedFunction = @NamedTuple{signatures::Vector{Any}, runs::Vector{Any}}
struct WantedValues
    code::String
    functions::Dict{String,WantedFunction}
end
# The runs whose variables the code views show, under the lock of the views (see `Variables.jl`).
struct WatchedRuns
    ## What each code view wants, by its id, the runs among these, and the last recording of each run.
    wanted::Dict{String,WantedValues}
    runs::Set{Any}
    recordings::Dict{Any,Any}
end
WatchedRuns() = WatchedRuns(Dict(), Set(), Dict())

"""
The views of a workspace, by their ids and in the order in which they were added, with the
addresses that their inputs follow and the values written to their states. The workspace saves them in the file `databrowser.toml` between sessions. See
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
    ## The items whose data a read loaded and a function follows; see `loaded`.
    const loaded::Vector{Any}
    ## The items whose data each place shows, such as the output or an input of a view; see `shows!`.
    const shown::Dict{String,Set{IdKey}}
    const lost::Vector{Pair{String,Any}}
    unsaved::Bool
    ## Under `lock`: whether the last write of `databrowser.toml` failed, as when the disk is full.
    failed::Bool
    ## The errors that a read of `errors` last listed, with their computations in the order of the
    ## list; see `read`.
    failures::Pair{Any,Vector{ComputationKey}}
    ## Notified when the revision of an address may have changed, and when the workspace stops: it
    ## wakes `tell!`.
    const event::Wake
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
    ## Under `lock`: for each view whose code was read, the addresses of the files that are that code; see `view_code`.
    const code_files::Dict{String,Vector{String}}
    ## Under `lock`: for each view that ran, the revision of its output and the code that made it; see `check_outputs!`.
    const made::Dict{String,Tuple{Int,Any}}
    ## Under `lock`: for the address of each file with a value that the user tries, the text of the file, the text with
    ## that value, and the time of the last try; see `tried_text`.
    const trials::Dict{String,@NamedTuple{text::String, tried::String, used::Float64}}
    ## Under `lock`: the names of the modules that the user switched off (see `Modules.jl`).
    const modules_off::Set{String}
    ## Under `lock`: what the workspace keeps of the runs of the views in the mode `single` and of the code views; see `Runs.jl`.
    const runs::Dict{String,ViewRuns}
    ## Under `lock`: what the host part of a view keeps for all windows of the view together, while one is open, such as the figure of a plot.
    const hosts::Dict{String,Any}
    const watched::WatchedRuns
    ## Under `lock`: the address that each state with an `Address` follows, by the address of the state; and for each view with something
    ## picked in it, the revision of its output for which the items that belong to it were found. See `follow!` and `pick!`.
    const follows::Dict{String,String}
    const picked_at::Dict{String,Int}
    ## Under `lock`: the items that the code of a tree or a metadata table chose, by the id of the view, with what they were computed from (see `coded_ids`).
    const coded::Dict{String,Any}
    ## Under `lock`: for each kind of view, the states that only its renderer uses, each with its starting value; see `describe_view!`.
    const drawing::Dict{Symbol,Vector{Pair{Symbol,Any}}}
    ## How many tasks of the views run now, for `wait_workspace_idle!`: the functions given to
    ## `subscribe` (see `call_subscribers!`), and the reads of the data of items (see `loaded`).
    @atomic tasks::Int
end

# The variant of a list of an order (see Lists.jl): every member of its group (`LIST_ALL`), when the
# view has no filter; the members that pass or hold an item that passes (`LIST_SEEK`); or every
# member of a group that passes (`LIST_PASSED`). The SQL of the lists names them by the texts of
# `VARIANT_TEXTS`, which `catalog.lmdb` keeps too.
@enum ListVariant::UInt8 LIST_ALL LIST_SEEK LIST_PASSED
const VARIANT_TEXTS = ("all", "seek", "passed")
variant_text(variant::ListVariant)::String = VARIANT_TEXTS[Int(variant)+1]
list_variant(text::AbstractString)::ListVariant = ListVariant(something(findfirst(==(text), VARIANT_TEXTS)) - 1)

"""
    OrderRequest(; sort="", filter="", shelf="tree", groupby=nothing, expanded=String[], collapsed=String[], given=nothing)

Internal. What a read asks of the order of a view: the arguments of [`page`](@ref) that decide its
lists. Two requests are equal when each of their fields is.
"""
Base.@kwdef struct OrderRequest
    sort::String = ""
    filter::String = ""
    shelf::String = "tree"
    groupby::Union{Nothing,Dict{String,Bool}} = nothing
    expanded::Vector{String} = String[]
    collapsed::Vector{String} = String[]
    given::Union{Nothing,Vector{String}} = nothing
end
Base.:(==)(a::OrderRequest, b::OrderRequest) = a.sort == b.sort && a.filter == b.filter && a.shelf == b.shelf &&
    isequal(a.groupby, b.groupby) && a.expanded == b.expanded && a.collapsed == b.collapsed && isequal(a.given, b.given)

# One list of ids as a tree view shows it, at one place of the tree: the first level
# (`group = missing`), or the members of an expanded group, in the variant `variant` of the list
# (see Lists.jl). `length` is the number of its ids, `positions`
# holds the positions of the expanded groups that open there, `inner` the lists shown under each
# of them, and `after` the number of lines of this list up to the last line under each of them.
# `height` is the number of lines of the list, and `passed` whether a group above it passes the
# filters of the view, or the view has none. The order of the view holds the ids themselves.
struct Shown
    group::Union{Missing,String}
    variant::ListVariant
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
const ListKey = Tuple{Union{Missing,String},ListVariant}

# The parts of the filter of a view: the text that a view gives, then what `split_filter` makes of
# it.
struct FilterParts
    text::String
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
    ## What the lists follow: the text that names what they hold and how they are sorted (see
    ## `order_key`), or `nothing` when the next read sorts every item; the request of the last read
    ## that changed them; the filter of the view and its parts; and whether the reader of
    ## `catalog.duckdb` holds the tables of the filter (see Lists.jl).
    key::Union{Nothing,String}
    request::OrderRequest
    filters::FilterParts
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
ViewOrder(number::Integer) = ViewOrder(ReentrantLock(), number, 0, nothing, OrderRequest(), FilterParts("", "true", "true", false, true), false, Dict(), Dict(), nothing, Dict(), false, false, Int32[], -1)

# The orders of the views of the workspace, by the ids of the views; whether `open_orders!` ran,
# the file that holds the saved orders, and the highest number of an order; and the digest of the
# tags (see `tags_digest`).
mutable struct ViewOrders
    const views::Dict{String,ViewOrder}
    opened::Bool
    file::Union{Nothing,CatalogFile}
    number::Int32
    digest::Pair{Any,String}
end
ViewOrders() = ViewOrders(Dict{String,ViewOrder}(), false, nothing, 0, nothing => "")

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
    ## The id and the label of the source, which the project gives once, when the source opens.
    const id::String
    const label::String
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
    OpenSource(source, project_call(id, source), project_call(label, source), idkey, BitSet(), BitSet(), BitSet(), false, false, "",
        Base.invokelatest(which, read, Tuple{typeof(source),Vector{String}}) !== which(read, Tuple{AbstractDataSource,Vector{String}}))

"""
    RemovedSource(id)

Internal. Stands for the source with the id `id` that the project had at its last opening and no
longer has. The workspace removes the items of such a source in slices after it opens (see
[`finish_opening!`](@ref)), and a function that needs the source of one of these items meanwhile
gets a `RemovedSource`. It cannot give a source item again.
"""
struct RemovedSource <: AbstractDataSource
    id::String
end
DataBrowserAPI.id(source::RemovedSource) = source.id
DataBrowserAPI.label(source::RemovedSource) = source.id

"""
    project_call(f, x, args...; settings...)

Internal. Call `f(x, args...)`, a function such as `id` or `fingerprint` that a project defines for
its own types, so that Julia finds its method when the call runs. If Julia compiled the call for
the methods that exist when the package precompiles, each method that a project adds would make
every function that calls it compile again when the project loads, which takes seconds at the
first opening of a workspace.
"""
project_call(f, x, args...; settings...) = Base.invokelatest(f, x, args...; settings...)

"""
    EngineState

Internal. Everything of an open workspace that a rebuild makes anew: the sources, the catalog, the
engine, the stores, the table `items`, the orders of the views, the config and the timeline.
[`modify_workspace!`](@ref) builds a new one and puts it in place of the old one in a single atomic
write, so a task that reads the workspace finds either the old state whole or the new one whole.
A [`Workspace`](@ref) gives the fields of its engine state as its own, as in `workspace.catalog`.

The bookkeeper alone writes `catalog`; other tasks change it by giving the bookkeeper a function to
run, with `post!` or `onbookkeeper` (see [`Engine.jl`](Workspace/Engine.md)).
"""
Base.@kwdef mutable struct EngineState
    const project::AbstractProject
    const sources::Vector{OpenSource} = OpenSource[]
    ## The folder of the project, with its `tags.txt` and `databrowser.toml`; the folder with the
    ## catalog and the stores, which is the same one, or a temporary one when the project saves
    ## nothing; and the file there whose lock says that the project is open (see `lock_project`).
    const folder::String
    const saved_folder::String
    const locked::IOStream
    const catalog::Catalog
    ## The workers and the bookkeeper task; whether it sleeps, and the event that wakes it; the
    ## functions that other tasks give it to run, under `inbox_lock`; whether it stops; and, once it
    ## stopped, the error that a function given to it then throws.
    const workers::Vector{Worker} = Worker[]
    bookkeeper::Union{Nothing,Task} = nothing
    @atomic sleeping::Bool
    const wake::Base.Event = Base.Event(true)
    const inbox::Vector{Any} = Any[]
    const inbox_lock::Threads.SpinLock = Threads.SpinLock()
    @atomic stopping::Bool
    ## While the first call of a function waits for a thread: the event that says that it started, for
    ## which the background workers wait before their next job (see `do_job!`).
    @atomic first_call::Union{Nothing,Base.Event}
    ## How many times the code of the project changed (see `check_code!`).
    @atomic code_changes::Int
    failure::Union{Nothing,Exception} = nothing
    ## The jobs that wait for a worker outside the queue, by their priorities: those that the
    ## bookkeeper took back from a worker, and those that make a result again.
    const prepared::Vector{Job} = Job[]
    ## The results that are made again now, by their computations and revisions. Only the bookkeeper
    ## uses it.
    const remaking::Dict{Tuple{ComputationKey,UInt64},Remake} = Dict{Tuple{ComputationKey,UInt64},Remake}()
    ## The id keys of the items whose cells changed since the last publish.
    changed::Vector{IdKey} = IdKey[]
    ## The id keys of the items whose subitems changed since the last publish.
    selected_parts::Vector{IdKey} = IdKey[]
    ## Jobs that run now, and jobs that ended since the workspace opened; and as `work_counts` gives
    ## them, written by the bookkeeper.
    running::Int = 0
    completed::Int = 0
    @atomic work::NTuple{3,Int}
    ## The values to delete from their stores, as (store, type, revision), which the bookkeeper
    ## hands to a task that deletes them; and whether such a task runs.
    const forgotten::Vector{Tuple{AbstractStore,Type,UInt64}} = Tuple{AbstractStore,Type,UInt64}[]
    @atomic deleting::Int
    ## The seconds of the jobs that gave values of each type, and their number, which say how long a
    ## value of the type takes to compute again (see `relieve_memory!`).
    const computed::IdDict{Type,Tuple{Float64,Int}} = IdDict{Type,Tuple{Float64,Int}}()
    ## What `DataBrowserAPI.groupby` answered for each type of the values, under its lock (see
    ## `groups_by`).
    const grouped::Base.Lockable{Dict{Type,Bool},ReentrantLock} = Base.Lockable(Dict{Type,Bool}())
    ## The settings of the project; the bytes that the cache may hold, its `cache_memory_limit`; and
    ## whether a task drops values.
    const config::ProjectConfig
    @atomic cache_limit::Int
    @atomic dropping::Bool
    ## The store that the project chooses for each result type, and the cache of the types without one.
    const stores::Stores
    const item_table::Items
    ## The orders of the items of the views, under its lock.
    const orders::Base.Lockable{ViewOrders,ReentrantLock} = Base.Lockable(ViewOrders())
    const cache::WorkspaceCache
    ## The open file `catalog.lmdb`, which saves `catalog` while the workspace runs. It is `nothing`
    ## once the workspace closed the file or failed to write it.
    catalog_file::Union{Nothing,CatalogFile}
    ## The tasks that `stop!` waits for; see `track_task!`.
    const background_tasks::Base.Lockable{Vector{Task},ReentrantLock} = Base.Lockable(Task[])
    ## The last computed status with the generation it reflects, replaced as one value so that
    ## concurrent readers of `workspace.status` never pair a status with the wrong generation.
    @atomic last_status::Pair{Int,WorkspaceStatus}
    const cancel_source::CancellationTokenSource = CancellationTokenSource()
    closed::Bool = false
    ## What the engine did in each second; see `Timeline.jl`.
    const timeline::Timeline = Timeline()
    ## The sources of the project until the bookkeeper finishes opening, `nothing` after; and the
    ## event that windows and scripts wait for before they read the items (see `finish_opening!`).
    pending_sources::Union{Nothing,Vector{AbstractDataSource}}
    const opened::Base.Event = Base.Event()
end

# A workspace has two parts. Its own fields are what a client keeps of the workspace while it runs,
# and what a rebuild keeps: its views, its shared state with the tags, the generation of its
# changes, and the lock that `modify_workspace!` and `close_workspace!` hold. Its `engine` is an
# `EngineState`, which a rebuild replaces whole. `workspace.catalog`, and so on for every field of
# `EngineState`, reads the field of the current engine state:
#
# ```text
#     Workspace ── views, shared, generation, lifecycle_lock: kept by a rebuild
#         │
#         └─ engine::EngineState ── catalog, workers, stores, items, orders, config, …
#                                   modify_workspace! puts a new one in place
# ```
"""
    Workspace

A project while it is open, as [`open_workspace`](@ref) returns it. The workspace reads the source
items of the project, such as its files, and processes the data in the background. It holds the
resulting items and the views that show them, and follows changes to the files and to the code of the
project until [`close_workspace!`](@ref).

Everything in it is under one of the properties below, and also at an *address*, the same path written as one text. For example, each item
has an *id*, a text such as `"a.csv"`:

```julia
workspace = open_workspace(project)
keys(workspace.items)                          # the id of every item
item = workspace.items["<item id>"]            # one item
data(item)                                     # its data
workspace["items/<item id>/data"]              # the same data, by its address
workspace.views["<view id>"] = TreeView()      # adds a view
workspace["views/<view id>/state/label"] = "Files"   # changes its label
delete!(workspace.views, "<view id>")          # removes it
```

In an address each `/` starts a new word, so a `/` inside an id is written `%2F`: the item `lab/a.csv` is at `items/lab%2Fa.csv`, and
`workspace.items["lab/a.csv"]` takes the id as it is. In the REPL, Tab completes an address and shows what can follow.

# Properties

| Property | Value |
|:---|:---|
| `workspace.views` | The views, each a [`ViewHandle`](@ref), by id. |
| `workspace.items` | The items, by id. `workspace.items[ids]` gives several at once. |
| `workspace.files` | The files of the project, by path. |
| `workspace.tags` | The tags, each a [`Tag`](@ref), by name. |
| `workspace.modules` | The modules that can be switched off, by name, and whether each is on. |
| `workspace.clients` | The settings of each client, such as its layout, by the name of the client. |
| `workspace.status` | The work in progress, the number of items and the errors, a [`WorkspaceStatus`](@ref). |
| `workspace.errors` | A list of the errors, each a pair of what failed, such as the id of an item, and the message. |
| `workspace.commands` | The commands of the project, by name. [`run_command`](@ref) runs one. |
| `workspace.config` | The settings of the project, a [`ProjectConfig`](@ref). Assign to one to change it. |
| `workspace.project` | The project, as `open_workspace` got it. |

[`Addresses.jl`](code/lib/DataBrowserCore/src/Workspace/Addresses.md) lists the addresses below these. The other fields are internal, and can change in any version.

# Functions

| Function | Result |
|:---|:---|
| `workspace[address]`, `workspace[address] = value` | The value at an address, or a new value there. |
| `haskey(workspace, address)`, `delete!(workspace, address)` | Whether something is there, and its removal. |
| [`query`](@ref) | A table that SQL selects from the items. |
| [`wait_workspace_idle!`](@ref) | Returns when the background work is done. |
| [`send`](@ref), [`messages`](@ref) | Send a message to a view, such as `Run()`, which computes its output once, and list those that it takes. |
| [`subscribe`](@ref) | Calls a function each time the value at an address changes. |
"""
mutable struct Workspace
    ## Held for the whole of `modify_workspace!` and `close_workspace!`, so that one waits for the
    ## other.
    const lifecycle_lock::ReentrantLock
    ## The shared state, and the lock that its writers take; see `share!`.
    @atomic shared::Shared
    const shared_lock::ReentrantLock
    const view_table::Views
    ## Increased on every change: each publish of the items or of the shared state takes the next
    ## number as its generation.
    const generation::Base.Threads.Atomic{Int}
    @atomic engine::EngineState
end

"""
    Contents{name}

What a workspace holds under one name, as a dictionary: `workspace.items` is a `Contents{:items}`, and its keys are the ids of the
items. The other names are `views`, `files`, `tags`, `modules`, `clients` and `commands`. See [`Addresses.jl`](Workspace/Addresses.md).
"""
struct Contents{name} <: AbstractDict{String,Any}
    workspace::Workspace
end

# The fields of `Workspace` itself; every other property is a field of its `engine`.
own_field(name::Symbol)::Bool =
    name === :lifecycle_lock || name === :shared || name === :shared_lock || name === :view_table || name === :generation || name === :engine

@inline Base.getproperty(workspace::Workspace, name::Symbol) =
    own_field(name) ? getfield(workspace, name) :
    name in (:views, :items, :files, :tags, :modules, :clients, :commands) ? Contents{name}(workspace) :
    name === :status ? WorkspaceStatus(workspace) : name === :errors ? WorkspaceStatus(workspace).errors :
    getfield(getfield(workspace, :engine, :acquire), name)
@inline Base.getproperty(workspace::Workspace, name::Symbol, order::Symbol) =
    own_field(name) ? getfield(workspace, name, order) : getfield(getfield(workspace, :engine, :acquire), name, order)
@inline function Base.setproperty!(workspace::Workspace, name::Symbol, x)
    own_field(name) && return setfield!(workspace, name, convert(fieldtype(Workspace, name), x))
    return setfield!(getfield(workspace, :engine, :acquire), name, convert(fieldtype(EngineState, name), x))
end
@inline function Base.setproperty!(workspace::Workspace, name::Symbol, x, order::Symbol)
    own_field(name) && return setfield!(workspace, name, convert(fieldtype(Workspace, name), x), order)
    return setfield!(getfield(workspace, :engine, :acquire), name, convert(fieldtype(EngineState, name), x), order)
end
@inline function Base.swapproperty!(workspace::Workspace, name::Symbol, x, order::Symbol)
    own_field(name) && return swapfield!(workspace, name, convert(fieldtype(Workspace, name), x), order)
    return swapfield!(getfield(workspace, :engine, :acquire), name, convert(fieldtype(EngineState, name), x), order)
end
# Tab in the REPL lists the public properties, which the docstring of `Workspace` describes.
Base.propertynames(::Workspace, private::Bool=false) = private ?
    (filter(own_field, fieldnames(Workspace))..., fieldnames(EngineState)...) :
    (:views, :items, :files, :tags, :status, :errors, :commands, :modules, :clients, :config, :project)

# What a package of views, such as DataBrowserPlots, calls besides the functions that DataBrowserCore
# exports: whether a workspace is saved, the readiness of its items, the items of a view input, the current states of a view, the items that a window shows,
# revisions, and the hooks for values of its own types in computations and in `databrowser.toml`.
# These names are public, so their meaning is kept, and unexported, because a project script has no use for them.
public saves, Readiness, CURRENT, WORKING, UNPROCESSED, OUTDATED, FAILED, items,
    label, processed, current_view, view_to_run, input_ids, all_failed, readiness, RUN_IN, arguments, shows!, revision, made_from, file_versions, shares_output, change_shown!, start_run!, RunStopped, stored, function_name, id, add_module!, add_renderers!

# Create the state of `project` in `folder` with its sources `opened` and its `config`, with the
# computations that its catalog in `saved` has. The lock of the project, `locked`, is held already.
# Nothing runs until `start!`, and the bookkeeper then finishes opening (see `finish_opening!`).
function Workspace(
    project::AbstractProject,
    opened::Vector{AbstractDataSource},
    config::ProjectConfig,
    folder::String,
    saved::String,
    locked::IOStream;
    rebuild::Bool=false,
)::Workspace
    workspace = Workspace(ReentrantLock(), (; tags(project, folder)..., generation=0), ReentrantLock(), Views(project, folder),
        Base.Threads.Atomic{Int}(0), EngineState(project, opened, config, folder, saved, locked; rebuild))
    setfield!(config, :changed, () -> apply_config!(workspace))
    return workspace
end

"""
    EngineState(project, opened, config, folder, saved, locked; rebuild=false)

Internal. The engine state of a workspace of `project` in `folder` with its sources `opened` and its
`config`, with the computations that its catalog in the folder `saved` has, as `Workspace` and
`modify_workspace!` build it.
"""
function EngineState(
    project::AbstractProject,
    opened::Vector{AbstractDataSource},
    config::ProjectConfig,
    folder::String,
    saved::String,
    locked::IOStream;
    rebuild::Bool=false,
)::EngineState
    ## A rebuild empties the tables that `catalog.lmdb` saved for this project.
    catalog_file = open_catalog_file(joinpath(saved, CATALOG_FILENAME), project; rebuild)
    catalog = load_catalog(catalog_file, project)
    cache_state = WorkspaceCache(nothing, rebuild ? :rebuild : :update)
    ## The milliseconds since 1970: a session takes fewer generations than it lasts milliseconds.
    base = max(round(Int, 1000time()), (@atomic catalog_file.generation) + 1)
    ## `@kwdef` gives no defaults to atomic fields.
    return EngineState(;
        project, folder, saved_folder=saved, locked, catalog, config,
        sleeping=false, stopping=false, first_call=nothing, code_changes=0, work=(0, 0, 0), deleting=0, dropping=false, last_status=-1 => WorkspaceStatus(),
        cache_limit=byte_count(config.cache_memory_limit),
        stores=Stores(project, saved, cache_state, config),
        ## Opening `catalog.duckdb` takes milliseconds, which opening does not wait for.
        item_table=Items(catalog, Threads.@spawn(item_table(saved, project, catalog_file, base)), base,
            @atomic(catalog_file.generation),
            byte_count(config.store_write_memory_limit, Val(:store_write_memory_limit))),
        cache=cache_state, catalog_file,
        pending_sources=opened,
    )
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
    append!(workspace.sources, OpenSource(source, get!(catalog.ids, project_call(id, source))) for source in workspace.pending_sources)
    foreach(opened -> catalog.owner[opened.idkey] = opened.idkey, workspace.sources)
    ## The source items of the sources that the project no longer has leave. Finding them reads
    ## the owner of every item, so it happens only when a source that the catalog saved at the last
    ## opening left, in batches between the other work of the bookkeeper.
    current = Int32[opened.idkey.index for opened in workspace.sources]
    left = setdiff(saved_sources(catalog_file), current)
    ## Until the last item of a source that left is removed, the catalog saves the sources that left
    ## with the current ones, so that if Julia is killed before, the next opening removes the rest.
    save_sources!(sources=current) = push!(empty!(catalog.written.sources), join(sources, ','))
    save_sources!([left; current])
    function leave(n::Int)
        x = IdKey(n)
        isnone(catalog.owner[x]) || any(opened -> opened.idkey == catalog.owner[x], workspace.sources) ||
            remove_source_item!(workspace, catalog.ids[x])
        return nothing
    end
    isempty(left) || post!(() -> in_slices!(leave, workspace, 1, () -> length(catalog.ids), save_sources!), workspace)
    ## Each view saved in `databrowser.toml` follows its states.
    foreach(file -> follow_file(workspace, file), Iterators.flatten((Iterators.flatten(map(followed_files, values(workspace.view_table.views))), filter(startswith("files/"), collect(values(workspace.view_table.follows))))))
    restore_selections!(workspace)
    restore_outputs!(workspace)
    workspace.pending_sources = nothing
    ## Windows and scripts start from the items of the catalog.
    @atomic workspace.item_table.version = Version(catalog, catalog.errors, WorkspaceCounts(), 0)
    notify(workspace.opened)
    ## A sorted read of a window waits for `catalog.duckdb`, so its writer starts first.
    track_task!(workspace, Threads.@spawn write_items!(workspace.item_table, workspace))
    ## Each source starts to report, and its task to compare what it reports with `catalog.lmdb`, on
    ## the default threads. What these tasks ask of the bookkeeper runs once it finished opening.
    foreach(opened -> track_task!(workspace, Threads.@spawn watch!(workspace, opened)), workspace.sources)
    ## Comparing the code of every computation with the saved code takes the time of the number of
    ## computations, and only turns results stale: windows read meanwhile, and a later version
    ## shows the stale results. The bookkeeper shares its thread with the tasks that waited for
    ## the opening, so it lets them run first.
    yield()
    confirm_code!(workspace)
    ## A read that has to run waits until its source reports the source item, which may have left
    ## while the project was closed (see `watch!`).
    for c in unfinished_keys(catalog)
        catalog.kind[c] == READ && catalog.state[c] in (MISSING, STALE) && (catalog.want[c] = 0x00; refresh_priority!(catalog, c))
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
    return @atomic workspace.item_table.version
end

"""
    saves(workspace) -> Bool

Whether `workspace` saves the project in its folder, as the setting `save` of its
[`ProjectConfig`](@ref) says.
"""
saves(workspace::Workspace)::Bool = workspace.saved_folder == workspace.folder

# Whether the workspace has every source item that its sources had when it opened.
sources_listed(workspace::Workspace)::Bool = all(opened -> opened.listed, workspace.sources)

# The source that gives the source item with the id key `x`, or the source with that id key.
function source_of(workspace::Workspace, x::IdKey)::AbstractDataSource
    return opened_source(workspace, x).source
end
# The open source that holds the item `x`, or a `RemovedSource` when the project no longer has it.
function opened_source(workspace::Workspace, x::IdKey)::OpenSource
    owner = workspace.catalog.owner[x]
    n = findfirst(opened -> opened.idkey == owner, workspace.sources)
    return n === nothing ? OpenSource(RemovedSource(workspace.catalog.ids[owner]), owner) : workspace.sources[n]
end

# ---------------------------------------------------------------------------
# Pretty printing
# ---------------------------------------------------------------------------

Base.show(io::IO, workspace::Workspace) = print(
    io,
    "Workspace(", project_name(workspace.project), ", ", length(workspace.items), " items)",
)

function Base.show(io::IO, ::MIME"text/plain", workspace::Workspace)
    ## Each part with the property that shows more of it.
    status = workspace.status
    rows = [
        ("folder", workspace.folder * (saves(workspace) ? "" : " (saves nothing)"), ""),
        ("sources", join((opened.id for opened in workspace.sources), ", "), ""),
        ("status", workspace.closed ? "Closed" : status.label, "workspace.status"),
        ("errors", string(length(status.errors)), "workspace.errors"),
        ((name, string(length(getproperty(workspace, Symbol(name)))), "workspace.$name") for name in ("items", "views", "files", "tags", "commands", "clients"))...,
        ("modules", "$(count(values(workspace.modules))) on", "workspace.modules"),
        ("config", "", "workspace.config"),
    ]
    print(io, "Workspace · ", project_name(workspace.project))
    width = maximum(row -> isempty(row[3]) ? 0 : textwidth(row[2]), rows)
    for (part, value, more) in rows
        print(io, "\n  ", rpad(part, 9), isempty(more) ? value : rpad(value, width + 3))
        printstyled(io, more; color=:light_black)
    end
end

# In the REPL, `?workspace` shows the documentation of the type of the variable `workspace`. Without
# this method, Julia lists the internal fields.
Base.Docs.getdoc(::Workspace) = Base.Docs.doc(Workspace)

include("Workspace/Items.jl")
include("Workspace/Reading.jl")
include("Workspace/Engine.jl")
include("Workspace/Consumers.jl")
include("Workspace/Pipeline.jl")
include("Workspace/Evaluate.jl")
include("Workspace/Catalog.jl")
include("Workspace/Operations.jl")
include("Workspace/Status.jl")
include("Workspace/Values.jl")
include("Workspace/Views.jl")
include("Workspace/Selections.jl")
include("Workspace/Addresses.jl")
include("Workspace/Tags.jl")
include("Workspace/DataViews.jl")
include("Workspace/ViewCode.jl")
include("Workspace/Files.jl")
include("Workspace/Lists.jl")
include("Workspace/Orders.jl")
include("Workspace/Tree.jl")
include("Workspace/Parts.jl")
include("Workspace/Code.jl")
include("Workspace/Messages.jl")
include("Workspace/Runs.jl")
include("Workspace/Recorders.jl")
include("Workspace/Variables.jl")
include("Workspace/Scripts.jl")
include("Workspace/Previews.jl")
include("Workspace/Constants.jl")
include("Workspace/Modules.jl")
include("Workspace/Commands.jl")
