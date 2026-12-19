# DataBrowser Architecture

Long-term product goals live in `docs/vision.md`, and open design proposals live in `docs/plans/`.

## What DataBrowser does

DataBrowser is a Julia environment for scientific data. Project code defines how to load files,
database records, or instrument runs into Julia values, how to compute derived results from them,
and how to plot them. DataBrowser scans the data source, runs those functions on worker threads,
keeps results in memory or on disk, and updates affected results automatically when source data or
project code changes.

A project also declares *views*, descriptions of tables, trees, and plots that expose
workspace data. A *client*, a program that draws views on screen, connects to the workspace over a
WebSocket; `DataBrowserLive` is the desktop client, while scripts and the Julia REPL call workspace
functions directly.

## Package map

A solid arrow from A to B means A depends on B to build, and an arrow to a box applies to every
package inside it. A dotted arrow from A to B means A calls generic functions whose methods B
defines. A double arrow joins two programs communicating over a WebSocket. Edge labels name key types
and functions, `@timed_dbg` marks instrumentation hooks for `DataBrowserProfiling`, and 🦆 marks
DuckDB. Grafico and WgpuMakie live in repositories of their own, which the `[sources]` of
`Project.toml` name. DataBrowserLive and the viewers of WgpuMakie, programs written in Julia, Rust and TypeScript, come
prebuilt: GitHub Actions builds them for each version of their package, and Pkg
installs them as artifacts, files that a package lists in its `Artifacts.toml`.

```mermaid
flowchart TB
    live["<b>DataBrowserLive</b><br/>desktop client, a web page in a NativeWebViews window<br/>windows, commands, renderers"]
    db["<b>DataBrowser</b><br/>install target<br/>re-exports the public API<br/>serve: the runtime interface"]
    prof["<b>DataBrowserProfiling</b><br/>internal tooling"]
    grafico["<b>Grafico</b>, own repository<br/>the grammar of @plot<br/>least-squares solver of fit"]
    wgpu["<b>WgpuMakie</b>, own repository<br/>Makie backend drawn with wgpu<br/>viewer for windows and web pages"]

    subgraph projects["Project code"]
        recipes["<b>DataBrowserRecipes</b><br/>user-friendly register_*! API"]
        userpkg["⋯<br/>any user-authored<br/>project package"]
    end

    plots["<b>DataBrowserPlots</b><br/>plot declarations and registration<br/>PlotView"]

    subgraph host["Julia host"]
        core["<b>DataBrowserCore</b><br/>workspace, engine: bookkeeper and workers,<br/>catalog, views"]
        src["<b>DataBrowserSources</b><br/>DirectorySource, ..."]
        cache["<b>DataBrowserCache</b> 🦆<br/>MemoryCache, DuckDBStore, ItemDatabase"]
        ann["<b>DataBrowserAnnotations</b><br/>tags, notes"]
    end

    subgraph contracts["Contracts"]
        api["<b>DataBrowserAPI</b><br/>project, source, item, group,<br/>store and view interfaces"]
    end

    live <==>|"subscribe, read, write<br/>on a WebSocket"| db
    db --> recipes
    db --> plots
    db --> host
    db --> contracts
    db --> wgpu
    live -->|"web viewer"| wgpu
    plots -->|"ItemTable<br/>Computation<br/>evaluate"| core
    plots --> grafico
    plots --> api
    core --> cache
    core --> ann
    core --> api
    src --> api
    cache --> api
    recipes --> src
    recipes --> cache
    recipes --> api
    userpkg --> api
    prof --> api

    core -.->|"read<br/>process"| projects
    cache -.->|"@timed_dbg"| prof
    core -.->|"@timed_dbg"| prof
    plots -.->|"@timed_dbg"| prof
    recipes -.->|"@timed_dbg"| prof

    classDef umbrellaC fill:#f7c9b8,stroke:#b5623f,color:#2b2b2b
    classDef plotsC fill:#f2c6d4,stroke:#b0466a,color:#2b2b2b
    classDef coreC fill:#bcd4f0,stroke:#3f6fb0,color:#2b2b2b
    classDef recipesC fill:#f5ecc0,stroke:#b09a3f,color:#2b2b2b
    classDef srcC fill:#c9e4c5,stroke:#5a9a52,color:#2b2b2b
    classDef cacheC fill:#f5d6a8,stroke:#c08a3f,color:#2b2b2b
    classDef annC fill:#b8e0d2,stroke:#4f9a86,color:#2b2b2b
    classDef profC fill:#ded7ef,stroke:#8a7fb0,color:#2b2b2b
    classDef apiC fill:#cfd8e3,stroke:#5a6b80,color:#1e1e1e
    classDef ghostC fill:#f2f2f2,stroke:#9aa0a6,stroke-dasharray:5 4,color:#5f6368

    class userpkg ghostC
    class live ghostC
    class db umbrellaC
    class plots plotsC
    class grafico plotsC
    class core coreC
    class recipes recipesC
    class src srcC
    class cache cacheC
    class ann annC
    class prof profC
    class api apiC
```

## How an item moves through the workspace

A *project* (`AbstractProject`) is an analysis: its code, its name, its sources and its saved data.
The folder of the project (`project_folder`) and its name (`project_name`) identify it. A
*workspace* is one live opening of a project, and a project has at most one at a time. Each of the
project's `sources` (`AbstractDataSource`) lists *source items*, individual inputs such as files in
a folder or records in a database. One task, the *bookkeeper*, keeps the *catalog*, the tables of
the items, the computations and their values, in memory: it is the only task that writes them,
decides which calls run, and applies their results. A pool of *workers*, tasks running on Julia's
default threads, execute project code and pass results back through fixed-size queues. Together, the
bookkeeper and the workers are the *engine*. Computed values go to *stores*, objects chosen per
Julia type that keep results in memory or on disk. While the workspace runs, it saves its catalog to
`catalog.lmdb`, an LMDB database next to `databrowser.toml`, which keeps databases of their own for
each project opened in that folder.

```text
    source scan, source watcher, code watcher, scripts, views
                        │
                        │ functions in workspace.inbox
                        ▼
        ┌───────────────────────────────┐   after each pass   ┌──────────────┐
        │         the bookkeeper        │ ◀─────────────────▶ │ catalog.lmdb │
        │  sole writer of the catalog   │   and on opening    └──────────────┘
        └───┬───────────▲───────────┬───┘
       jobs │      outs │           │ deletions           published Version & Columns
     (ring) │    & done │           ▼                     (read with atomic loads)
            ▼   (rings) │ delete_from_stores! task            │
        worker 1 … worker n ──────▶ stores                     ▼
        run read, process,   (MemoryCache, DuckDBStore)  scripts, filter(f, ws),
        and evaluate, write the values                   views, DataBrowserLive
```

`open_workspace(project)` locks the project, opens its sources and loads its catalog. The lock is a
`flock` on the file `<hash>.lock` in `catalog.lmdb`, whose name is the hash of `project_name`. A
second `open_workspace` therefore throws before it reads the catalog, in any process, and the
operating system releases the lock when a process ends in any way. Each source has its own watcher
task, complete batches and error, kept in an `OpenSource`, so one failed source leaves the others
running. `close_workspace!` finishes in-flight worker jobs and store deletions, writes the last changes
to `catalog.lmdb`, closes the stores and the sources, and releases the lock; an `atexit` hook closes
any workspace still open when Julia exits. Inside `DataBrowserCore.Workspace`, `modify_workspace!`
asks for `sources(project)` again and replaces the catalog, and `rebuild_cache!` rebuilds the
workspace after emptying the tables of `catalog.lmdb` for its project, all but its selections. Both keep the
selections, tags, views, folder and lock.

The catalog keeps the source of each source item in its column `owner`, and `catalog.lmdb` saves it.
When a project opens, the source items of a source that it no longer has leave, with the
`SourceGroup` of that source. A complete batch removes only source items of the source that sent it.
When two sources report one id, the workspace reads the source item reported first, and shows an
error for the source that reported it later. A source item known only from `catalog.lmdb` goes to the
source that reports it now.

Each measurement or derived result is an *item*, a value of a subtype of `AbstractDataItem` with an
*id* (a string chosen by the project that stays the same across sessions), a label, data, and
metadata. For one file `"a.csv"`, five steps lead from discovery to a client read:

1. **Discovery (`watch!`, `apply!`, `upsert_source_item!`).** When the workspace opens, each source
   has a task that runs `watch!`, which calls `watch_source`. The source reports its source items in
   batches, and the bookkeeper applies each batch with `apply!`. For
   `"a.csv"`, `upsert_source_item!` assigns the string `"a.csv"` integer position `1` in
   `catalog.ids`, hashes its *fingerprint* (a change token from the source, such as a file's path,
   size, and modification time), and adds a *computation*, a function call tracked in the
   catalog before and after it runs, for `read(project, source, file)`. Before `read` finishes,
   entry `1` already appears in `items` under the label `label(file)` from the source. After each
   batch, `read_source!` adds the `read` computation of the whole source,
   `read(project, source, source_items)`, or makes it stale; by default it gives the `SourceGroup`
   holding every id that the source reported so far.
2. **Dispatch (`pass!`, `prepare_job!`, `build_job`).** On its next pass, the bookkeeper pops
   computation `1` from `catalog.queue`, computes the hash that will identify its result, packs
   `read(project, source, file)` into a *job* (a struct carrying the function, its prepared
   arguments, and that hash), and pushes the job onto a worker's `jobs` queue.
3. **Worker execution (`work!`, `run_job!`).** A worker pops the job and calls
   `read(project, source, file)` in the latest Julia world age. For each `AbstractDataItem`
   returned — say `RawTrace("a.csv", ...)` — the worker calls `id(x)`, `label(project, x)`,
   `members(x)` (if `x` is a group), `metadata(x)`, and `eager(project, x)`, writes `x` to the
   store of its type under the revision `value_revision(id, job.revision)`, pushes an `Out`
   description onto its `outs` queue, pushes a `Done` record onto its `done` queue, and wakes the
   bookkeeper.
4. **Applying `read` and adding `process` (`apply_done!`, `set_outputs!`, `sync_process_calls!`).**
   The bookkeeper pops `Done` and `Out`, writes `catalog.revision[1] = job.revision`, marks
   computation `1` `COMPUTED`, allocates `ItemKey(1)` in the `values` table, writes the item's
   metadata into `catalog.metadata[ItemKey(1)]`, and gives it the revision under which the worker
   wrote `RawTrace` to its store. Next, `sync_process_calls!` checks whether any project `process`
   method accepts `RawTrace`. When `process(project, ::RawTrace)` exists, `upsert_process_call!`
   adds computation `2` in state `MISSING` taking `ItemKey(1)` and links computation `1` to `2` in
   the edge table. Entry `1` in `items` now points its latest computation to `2` while keeping
   `ItemKey(1)` as its latest available value, so trees and tables immediately display `RawTrace`'s
   label and metadata with readiness `UNPROCESSED` (or `WORKING` when `RawTrace` is `eager`).
5. **On-demand `process` and reading data (`workspace[ids]`, `materialize_items`, `loaded`).** When a
   script evaluates `workspace["a.csv"]` or a client reads `"a.csv"`'s data in a
   view, the workspace raises computation `2` to top priority (`INTERACTIVE`), ahead of remaining
   source reads and background processing. The bookkeeper builds computation `2`'s job with a
   `Stored` for `ItemKey(1)`, and the worker reads a copy of `RawTrace` from its store. It runs `process(project, raw_trace)` and returns
   `CleanTrace("a.csv", ...)`. Because `CleanTrace` carries the id `"a.csv"` of the `RawTrace` it
   took, it becomes a later *version* of `"a.csv"`: the bookkeeper describes it at `ItemKey(2)`,
   points `items` entry `1` to `ItemKey(2)` with readiness `CURRENT`, and wakes the caller, which
   reads a copy of `CleanTrace` from its store.

## The catalog and the tasks of the engine

### What each table holds

`Catalog` (`Tables.jl`) stores workspace state across columnar tables, as in a spreadsheet where each
key is a 1-based integer position across parallel columns:

```text
    table          indexed by                 one entry per
    ─────          ──────────                 ─────────────
    items          id key (1, 2, …)           string id seen in this session (item, group, source item)
    computations   ComputationKey (1, 2, …)   tracked call: READ, PROCESS, GROUP, MEMBER, EVALUATE, or ASSIGNED
    edges          edge key (1, 2, …)         dependency from an input computation to a reader computation
    values         ItemKey (1, 2, …)          item returned by a pipeline call, or result of EVALUATE
```

Every string id seen during the session — whether of a source item, an item, a group, or the source
itself — receives an integer *id key* (`1, 2, …`) in `catalog.ids` (`IdTable`) that it keeps until
the workspace closes. Internally the catalog links computations, items, and groups by these `Int32`
keys, converting back to string ids only at public boundaries:

| Table | Columns and auxiliary maps | What they hold |
| --- | --- | --- |
| `items` | `ids`, `versions`, `value`, `label`, `type`, `source` | `IdTable` mapping string ids and id keys; `VersionTable` holding `latest` (`ComputationKey` of the deepest version, `0` when absent), `older` (shallower versions ordered deepest-first), and `items_count`; `ItemKey` of the deepest version that already has a result (`0` before any version finishes); label, Julia type, and id key of the origin source item. |
| | `read`, `source_item`, `fingerprint`, `owner` | For a source item (or a source), its `READ` computation key, the type of its `AbstractDataSourceItem` (or, for the source, the vector of the ids of its source items), the `UInt64` hash of its fingerprint, and the id key of its source (for a source, its own key). |
| | `claims`, `groups`, `parents`, `group_calls`, `members`, `subitems` | Head `ItemKey` of values claiming this id; groups containing this item, groups naming this id in `members(g)`, group computations reading this id, and the id keys of the members of a group; the `ItemKey`s of the values that are parts of its data (`SubItem`s), a new vector at each change so that views read it without the bookkeeper. |
| `computations` | `kind`, `target`, `input`, `argument`, `group`, `group_value`, `depth`, `origin`, `height` | Call kind (`READ`, `PROCESS`, `GROUP`, `MEMBER`, `EVALUATE`, `ASSIGNED` for an item that `workspace[id] = …` gives); target id key; upstream computation and input `ItemKey`; group id key and group `ItemKey` (for `MEMBER`); chain depth (`0` for `READ`, `-1` for `EVALUATE`); id key of the origin source item; topological `height` strictly above every input computation's height. |
| | `state`, `running`, `again`, `waiting`, `changed`, `priority`, `want`, `request`, `changes` | Current `State`; whether a worker runs it; whether it turned stale mid-run; count of pending input edges (`waiting`); whether what it reads may have changed since its last run (`changed`); effective, wanted, and requested priority (`0..3`); count of staleness transitions. |
| | `revision`, `result`, `result_type`, `described` | Hash written when its job ends; hash of its current result (`0` before running or when `ERRORED`); Julia return type; combined code hash of `id`, `label`, `members`, `metadata`, and `eager` for its returned item types. |
| | `first_value`, `outputs`, `first_call`, `next_call`, `execution` | Head `ItemKey` of its outputs (`outputs == -1` before running or when `ERRORED`, `>= 0` when `COMPUTED`); linked list of downstream pipeline calls; `ComputationExecution` duration and end time from this session. |
| | `conflicts`, `group_members`, `evaluated`, `computation`, `errors`, `queue` | Conflicting id keys; `GroupCallMembers` state for `GROUP` calls; `Computation` structs for `EVALUATE` calls; `PersistentDict` of error messages; `PriorityQueue` of ready computations. |
| `edges` | `first_input`, `first_reader`, `edge_input`, `edge_reader`, `next_input`, `prev_input`, `next_reader`, `prev_reader`, `weak`, `pending` | Doubly-linked input and reader edge lists per computation; whether an edge is *weak* (from a member version to a `GROUP` process) and whether its reader currently waits for it (`pending`). |
| `values` | `idkey`, `maker`, `value_type`, `type_number`, `value_label`, `value_members`, `value_eager`, `value_parent`, `value_parentindices`, `value_revision` | Id key (`0` for `EVALUATE`); producing computation; Julia type and index into `process_methods`; display label; group member ids (or `nothing`); `eager` flag; for a `SubItem`, the id key of its parent and its `parentindices` as sorted ranges per dimension, described once by the worker; `UInt64` store key. |
| | `next_value`, `next_claim`, `uses` | Next `ItemKey` of the same computation; next `ItemKey` claiming the same id; count of `EVALUATE` computations referencing this `ItemKey`. |
| | `metadata` | `MetadataColumns` wrapping `Dict{Symbol,Column}` with one `Column` per metadata key, indexed by `ItemKey` (`missing` where an item lacks that key). |

When a pipeline computation, edge, or value leaves the workspace — for instance after a source item
is deleted or a `read` returns different ids — its key goes into `free_computations`, `free_edges`,
or `free_values` (once `uses == 0`) for reuse by later entries. When two items supply values of
different types under the same metadata key (such as `temperature = 300` and `temperature = 300.5`),
writing `catalog.metadata[ItemKey(v)] = dict` replaces that key's `Column` with a wider one of
element type `Union{Missing,Int,Float64}`, regardless of the order in which jobs finish.

The fields of `Catalog` come in three parts. The *facts* are what nothing else gives, such as the
kind, target and revision of each computation, the input and reader of each edge, and the id key,
maker, type and metadata of each value. The *indexes* are what the bookkeeper builds from the facts
to find things fast, such as `versions`, `claims`, `memberships`, `depth`, `height` and the linked
lists of the edges. The *session state* is what runs and what waits, such as `queue`,
`priority` and `waiting`, and a new session starts it from nothing. `catalog.lmdb` saves the
facts and most of the indexes, so that opening runs no computation and builds only a few indexes again.

### Who writes what

Only the bookkeeper writes `Catalog` columns and dictionaries, with one narrow lock: `get!(catalog.ids,
id)` adds new `String => Int32` entries to `catalog.ids.to_key` under `catalog.ids.lock`, so reader
tasks can translate an id string to its key via `catalog.ids[id]` under that lock alone. Any other
task changes the tables by adding a zero-argument function to the *inbox*, a SpinLock-protected
queue of functions on the workspace (`post!` enqueues and returns at once; `onbookkeeper` enqueues
and waits for the return value). At the start of every `pass!`, the bookkeeper drains the inbox and
runs those functions in order before processing finished worker jobs.

Every table column is a `Column{T}(default)`, which stores cells in fixed-size pages of 4,096
(`2^12`) elements that stay in place once allocated. When a write extends past the current pages,
`setindex!` allocates a new outer `Memory` array of page references, copies existing page pointers
into it, allocates new default-filled pages, and swaps `@atomic column.pages` with `:release`
ordering. Any task can therefore read `column[key]` with a single `:acquire` load while the
bookkeeper appends new entries. Because a reader task can observe cells partway through a bookkeeper
pass, direct cell readers read each cell once, while operations requiring a consistent view across
tables run a short closure via `onbookkeeper`.

### Workers, queues, and job revocation

`start_workers!` spawns the bookkeeper on Julia's `:interactive` thread pool when Julia has one
(such as `--threads=auto,1`), leaving worker tasks on `:default` threads so long project calls keep
bookkeeping and client subscriptions responsive. It spawns `max(1, nthreads(:default) - !interactive)`
workers on `:default` threads; between jobs, each worker yields at least every 10 ms so plot tasks
and filter tasks on `:default` threads continue running.

Each worker communicates with the bookkeeper through three single-producer, single-consumer `Ring`
queues backed by preallocated `Memory` buffers with cache-line-padded atomic `head` and `tail`
counters:

- `jobs::Ring{Job}` (capacity 64): jobs pushed by the bookkeeper (up to `DEPTH = 32` in flight per
  worker) and popped by the worker;
- `done::Ring{Done}` (capacity 128): completion summaries pushed by the worker and popped by the
  bookkeeper;
- `outs::Ring{Out}` (capacity 4,096): described output items pushed by the worker for `READ`,
  `PROCESS`, `GROUP`, and `MEMBER` jobs (`done.outputs` tells the bookkeeper how many `Out` entries
  belong to each `Done`; once `outs` fills during a job returning thousands of items, remaining
  `Out` descriptions travel in `done.more` so the worker finishes without waiting on the bookkeeper).

Each slot in `worker.jobs` has an atomic state byte in `worker.claims`: `QUEUED`, `CLAIMED`, or
`REVOKED`. On each pass, the bookkeeper walks the workers in order, refills each worker up to
`DEPTH` jobs, and stops after the first worker whose `jobs` queue was already empty, so cheap jobs
run on one worker while the others stay asleep, and slower jobs spill across additional workers.
Also, when a worker's active job has been running for longer than `REVOKE_SECONDS` (`0.05` s) and
additional jobs sit queued behind it, `revoke!` on the bookkeeper atomically transitions those
waiting slots from `QUEUED` to `REVOKED` and moves their `Job` structs to `workspace.prepared`,
ordered by priority and oldest-revoked first among ties. When dispatching to free workers, a
revoked job runs ahead of bucket computations only when its priority is at least as high (`>=`),
while the slow worker skips `REVOKED` slots once its active job ends. Thus a long `process` call or
a visualizer waiting on another computation lets unrelated jobs queued behind it move to free
workers.

Every job has a *priority*, a number. A free worker takes the waiting job with the highest one.
What a view shows or a script asks for has the highest, `INTERACTIVE`. Background work has lower
numbers: 2 for the reads of source items, which all other work needs, and 1 for the `process` calls
of [`eager`](api.md) items. Each worker also has a lowest priority that it accepts: `INTERACTIVE` for
the first worker, 1 for the others. So what a person selects starts at once, whatever background
calls run:

```text
  worker 1, from INTERACTIVE           ▐ what a person selected ▌
  worker 2, from 1     ▐ read ▌▐ read ▌▐ process ▌▐ process ▌▐ process ▌
  worker 3, from 1     ▐ read ▌▐ long process ────────────────────▌
```

A single worker accepts any job, so interactive work then starts when the call that runs ends. Since
jobs wait at the workers too, `revoke!` takes back those of lower priority when an `INTERACTIVE` job
comes.

When a view or a script needs data that left the cache, `recompute_unstored!` asks for an
`INTERACTIVE` job of kind `REMAKE`. A job that needs such data makes it itself. Either way, a
`Remake` holds the result while it is made, so tasks that need the same data have it made once.

## The pipeline: items, versions, and groups

### Project methods and versions

A project defines methods of `read` and `process` (`DataBrowserAPI`), documented on the
[API](api.md) page:

| Method | Arguments | Returns |
| --- | --- | --- |
| `read(project, source, s)` | source item `s` from `source` | an `AbstractDataItem` or `AbstractVector{<:AbstractDataItem}` (`[]` when `s` yields no item) |
| `process(project, x)` | item `x` | an item or vector of items derived from `x` |
| `process(project, g, members::AbstractVector{T})` | group `g` and its matching member items of type `T` | an item or vector of items derived from `g` and `members`, such as a fit across them |
| `process(project, x, g)` | member item `x` and a group `g` holding `x` | an item or vector of items derived from `x` together with `g` |

None of these functions has a fallback method: `sync_process_calls!` adds a computation only when
`ProcessMethods` finds a matching project method for that item's Julia type (queried via
`hasmethod` / `methods` in the latest world age once per seen type, and refreshed after code
edits). A source item can supply its own metadata via `metadata(s)` (such as `:filename` on a
`SourceFile`); an item holds only what `metadata(item)` returns, and `DataBrowserRecipes` merges
`metadata(s)` into the items it builds.

Suppose a source lists source items `a` and `b` plus a directory or sample source item `g` whose
members are `a` and `b`. The project defines `read` returning `Item` for `a` and `b` and `Group`
for `g`, `process(project, x::Item)` returning `ProcessedItem`,
`process(project, g::Group, members::AbstractVector{ProcessedItem})` returning `FitItem` with id
`"fit"`, and `process(project, x::ProcessedItem, g::Group)` returning `CalibratedItem`. When every
value is `eager`, the bookkeeper builds nine computations:

```text
    #   call                                kind      depth   inputs     produces
    ─   ────                                ────      ─────   ──────     ────────
    1   read(project, source, a)            READ        0                a::Item
    2   process(project, a)                 PROCESS     1     1          a::ProcessedItem
    3   read(project, source, b)            READ        0                b::Item
    4   process(project, b)                 PROCESS     1     3          b::ProcessedItem
    5   read(project, source, g)            READ        0                g::Group (members: a, b)
    6   process(project, g, [a, b])         GROUP       1     5, 2, 4    fit::FitItem (new id)
    7   process(project, a, g)              MEMBER      2     2, 5       a::CalibratedItem
    8   process(project, b, g)              MEMBER      2     4, 5       b::CalibratedItem
    9   read(project, source, [a, b, g])    READ        0                source group
```

The *depth* of a pipeline computation is the number of `process` calls between it and `read`: `0`
for `READ` computations, and `input_depth + 1` for each `PROCESS`, `GROUP`, or `MEMBER` call. When
a `process` call returns an item with the id of the item it took (`catalog.target[c]`), that item
becomes a newer *version* of that id; returning an item with a fresh id (such as `"fit"` in
computation 6) creates a new item in `items` sharing the same origin source item. The versions of
one id line up in a chain, and the *latest version* is the last one in the chain: computation 7 for
`a`, computation 8 for `b`, computation 5 for `g`, and computation 6 for `fit`. A chain that splits
is a conflict (see "Order-independent conflicts" below), so every other chain has one last version,
and `catalog.versions` finds it as the version at the greatest depth.
The *inputs* of a computation are the earlier computations whose results it reads.

When a `process` call returns an item with the same id as the item `taken` that it received and
`isequal(x, taken)` holds, the worker omits `x` from `outs`. On the bookkeeper, `replace_outputs!`
removes that computation from `catalog.versions[x]` and adds no further `process` calls below it,
ending the chain at `taken`. Thus a `process` method that returns the same Julia type it accepts
runs repeatedly until two consecutive versions are `isequal`. `DataBrowserAPI` defines default
`isequal` and `hash` methods for `AbstractDataItem` from `typeof(x)`, `data(x)`, and `metadata(x)`
(plus `members(x)` for `AbstractGroup`); projects can override both for custom equality such as
numerical tolerances.

### Groups and members

A *group* is an item with *members*, a subtype of `AbstractGroup` where `members(g)` returns a
vector of member ids. A membership is a pair of ids: a group lists the id with `members`, or the
item names the group with `groups`, and the membership holds while some value states it. The members
of a group are exactly those ids, each with its own value; an id that also names a source item
stands for nothing more than the item with that id.

Every call takes its secondary inputs at their deepest version that does not depend (directly or
transitively via `reads`) on the call's own output. Each computation keeps a topological `height`
strictly above every input computation's height (maintained monotonically by `raise_height!`; a
height exceeding `catalog.computations` stops the bookkeeper with a cycle error), so `reads(ws, c,
other)` returns `false` in constant time whenever `height[c] <= height[other]`:

- **Group `process` (`GROUP`).** `member_type` extracts the element type `T` from the method's
  `AbstractVector{T}` parameter. For each member id of `g` in order, `sync_group_call_member!`
  selects the deepest non-dependent version whose output has type `<: T` — in computation 6 of the
  example, computations 2 and 4 (`ProcessedItem`), skipping computations 7 and 8 (`CalibratedItem`)
  — and links it with a weak edge (`weak = true`). When the members are not `eager`,
  `sync_group_call_member!` also considers a deeper version without a result yet if that version is
  already running, queued (`other in catalog.queue`), or `ERRORED`, while leaving unscheduled
  `process` versions untouched so the group uses the earlier computed version instead of triggering
  unwanted processing. Any member lacking a version of type `<: T` is omitted unless that member is
  itself a group, in which case `sync_group_call_member!` expands it into its own members
  recursively so a top-level group reaches nested items at any depth. Workers receive the `members`
  argument as a `Members{T}` vector (`Evaluate.jl`), which loads at most `MEMBER_BATCH` (256) items
  at a time from their stores so a group `process` holds in memory only what its
  own code retains.
- **Member `process` (`MEMBER`).** For each group holding item `x` and each version `v` of `x`,
  `sync_member_call!` checks whether `process` accepts `(project, v, g_latest)`, where `g_latest`
  is the deepest version of `group` independent of the member call itself. To bound the chain on a
  single group, `sync_member_call!` skips adding a `MEMBER` call for `group` when `v` already came
  from a `MEMBER` call of `group`. Likewise, if a `GROUP` call on `g` would take a member version
  whose upstream chain includes a `MEMBER` call for `g`, `Members` throws an error and fails the
  `GROUP` call, preventing the group and member from triggering new versions of each other without
  end.

### Order-independent conflicts

Workspace items settle to the same versions regardless of the order in which worker jobs finish.
`update_conflicts!` flags a conflict whenever two computations both return an item with id `x` and
either:

- neither computation took an earlier version of `x` (`catalog.target[c] != x &&
  catalog.target[other] != x`) and the two values are not `isequal`, such as two source files both
  producing a different item with id `"sample_1"`; or
- the chain of versions of `x` splits, so that it ends in two versions with a result, such as when
  `process(project, v)` and `process(project, v, g)` both return a new version of `id(v)`
  (`unreplaced` finds whether a version is the last one in its chain).

Both computations keep their `COMPUTED` state and stored values, while neither supplies a version
of `x` (if all outputs of a computation conflict, it stands in as a version without a result on its
own input id) and `catalog.errors` records the conflict message on both. If a later source or code
change removes `x` from one of the two computations, `replace_outputs!` re-evaluates
`update_conflicts!` on the other and restores its version of `x` immediately without running its
function again.

### Source updates

While the workspace is open, `watch_source` gives each batch of changes, `SourceChanges(upserts,
removals)`, to the bookkeeper, which applies it with `apply!`; a `SourceError` sets the error of the
source. The batches found when the workspace opens arrive the same way. In `apply!`, each id in
`removals` calls `remove_source_item!`, which calls `delete_pipeline_tree!` to recursively remove
its `READ` and downstream `process` computations, drop their values from `items`, groups, and
stores, and update any `GROUP` calls that read them. Each source item in `upserts` runs
`upsert_source_item!`, adding a `READ` for new source items or calling `mark_stale!` when
`fingerprint(s)` changed, and `read_source!` gives the read of the whole source the new list of
source items.

When a workspace reopens, the source reports every source item again, and nearly all of them are
unchanged. Until its first complete batch, `watch!` compares each source item on its own thread
with the table `listed` of `catalog.lmdb`, which holds the owner and the fingerprint of each item by
its key. The bookkeeper gets only the source items that are new or changed, and at the end those
that left. An unchanged source item counts as reported, and its read keeps the result that it has.
An id that this listing removed or gave to the bookkeeper is not compared again, since the file may
not have its change yet. When the first complete batch ends, or the source stops before it, the
bookkeeper wants the reads of the unchanged source items, so that they run again once they turn
stale, as after an edit to `read`, and runs those that are stale already, as after code that changed
while the workspace was closed.

The catalog keeps no source item, only its type, which picks the method of `read`. Before the
bookkeeper gets a new or changed source item, `watch!` writes it to the store of its type, which the
project chooses with `storage`, under its *revision*: the hash of its id and of its fingerprint. A
read takes a `Reported`, which the worker turns into the source item: from that store, or else from
the source, with `read(source, ids)`, for many ids at once. When neither gives it, as for a stream
whose project keeps no store of its source items, the read stays stale until the source reports the
source item again.

Once a read has run, its source item leaves the cache if the source has a method of
`read(source, ids)`, since only another run of the read needs it. The source items of a stream
without that method stay, and so do those in a durable store. When memory is short, the source items
that stayed are the last values that the workspace drops from the cache.

The bookkeeper shares the interactive thread with the tasks that answer windows, so `watch!` gives
it a large batch in slices of at most `SLICE_NS` (1 ms), and windows get answers between them. Also,
the list of source items of the whole source is built again only when a source item left the source
or is new to it, since comparing a million ids takes a large part of a second.

## Priorities, revisions, staleness, and failures

### Computation states and item readiness

Each computation in `catalog.state` has a `State` (`Tables.jl`):

```text
    MISSING ──┐                                  ┌──▶ COMPUTED ──┐
              ├── worker or reuse_if_unchanged! ─┤               ├──▶ STALE
    STALE ────┘                                  └──▶ ERRORED ───┘      │
      ▲                                                                 │
      └───────────── code, input, or source fingerprint ────────────────┘
                     changes (then runs or verifies again)

    REMOVED: computation left the workspace; key returns to free_computations
```

- `MISSING`: added to the tables and never run yet;
- `STALE`: previously `COMPUTED` or `ERRORED`, and marked for verification or re-execution after a
  code edit, upstream staleness, or source-item fingerprint change;
- `COMPUTED`: current for its code and inputs;
- `ERRORED`: threw an error (or depends on an `ERRORED` input); stays `ERRORED` until marked
  `STALE`;
- `REMOVED`: deleted from the pipeline.

An item's *readiness*, a `Readiness` value (`Items.jl`), summarizes the state of its latest version
(`catalog.versions.latest[x]`) for callers and views, while `label`, `valuetype`, and `metadata`
read from `catalog.value[x]` (the deepest version that already has a result):

| Latest version `c = versions.latest[x]` | `readiness(workspace, id)` | `label`, `valuetype`, `metadata` come from |
| --- | --- | --- |
| `COMPUTED` | `CURRENT` | `c` |
| `MISSING` or `STALE`, running or `priority > 0` | `WORKING` | deepest earlier `COMPUTED` version (or source label before `READ`) |
| `MISSING`, idle with `priority == 0` | `UNPROCESSED` | source label before `READ` |
| `STALE`, idle with `priority == 0` | `OUTDATED` | deepest earlier `COMPUTED` version |
| `ERRORED` | `FAILED` | deepest earlier `COMPUTED` version (or source label when `READ` failed) |

### Priorities, edges, and `propagate!`

The engine schedules `MISSING` and `STALE` computations across three priority levels in
`catalog.queue` (`PriorityQueue`), popped highest-priority first and LIFO within each level:

1. `INTERACTIVE` (`0x03`): computations needed by `workspace[ids]`, `materialize_items`, `evaluate`, a view loading item data (`loaded`), or a subscribed `Computed`
   view input;
2. `0x02`: all `READ` computations, including the read of the whole source;
3. `0x01`: `PROCESS`, `GROUP`, and `MEMBER` computations that take an
   `eager` value, enabled once the initial source scan finishes.

The workspace *wants* background work permanently for the session (`want!`), whereas a script or
view *requests* specific computations until they finish (`request!`, cleared by `settle!` once the
computation reaches `COMPUTED` or `ERRORED`). Each computation runs at `max(want[c], request[c])`;
a computation with priority `0` stays idle as `UNPROCESSED`, or `OUTDATED` when it is stale. A
request of a group process also requests its member versions (`ask_members!`), so that it runs
once with all their results.

Each dependency edge `(input -> reader)` carries `pending` (whether `reader` currently waits for
`input`) and `weak` (`true` on member edges of a `GROUP` call), and `catalog.waiting[reader]` counts
its pending input edges. Whenever `want!` or `request!` raises a computation's priority, `demand!`
pushes that priority up strong pending edges (`pending && !weak`) and adds computations with
`waiting == 0` to `catalog.ready`. On every pass, one loop (`propagate!`) drains three worklists in
strict order until all three are empty:

1. **`marks`:** for each newly stale computation, every reader edge whose input may produce a new
   result becomes `pending` (`mark_edge_pending!`, incrementing `waiting[reader]`) and marks its
   reader dirty (`mark_dirty!`).
2. **`settles`:** for each computation that just reached `COMPUTED` or `ERRORED` (`settle!`), its
   reader edges clear `pending` (`clear_edge_pending!`, decrementing `waiting[reader]` and pushing
   readers that reach `waiting == 0` onto `ready`). When the computation's result changed, its
   readers also set `changed = true` and become dirty.
3. **`ready`:** for each computation with `waiting == 0`, `decide!` first tries
   `reuse_if_unchanged!`, then fails the computation if any input edge points to an `ERRORED`
   input, and otherwise calls `enqueue!` to place it in `catalog.queue` at its priority.

Because `marks` drain before `settles` and `ready`, every computation that enters `decide!` or
`prepare_job!` already has all of its inputs settled.

### Revisions, `reuse_if_unchanged!`, `isequal` cutoff, and `description_revision`

Before dispatching a computation `c`, the bookkeeper computes its *revision*, a 64-bit hash
(`revision(workspace, c)` in `Evaluate.jl`) that identifies its result across sessions. Pipeline
computations look up their `Code` by `(kind, type_number)` in `catalog.codes` (cleared on code
changes) to avoid repeated method lookups:

- Every computation starts from `hash(code.revision.hash, hash(code.name))`, combining the function
  name and its code revision.
- A `READ` hashes that seed with `project_name(project)` (so projects sharing a store file stay
  distinct), the source item's `id`, and `catalog.fingerprint[x]`
  (for the read of the source, the hash of the ids of its source items; for a source item whose
  `fingerprint` returns `nothing`, `upsert_source_item!` generates a random `UInt64` so `read`
  always runs).
- A `PROCESS` hashes the seed with `value_revision` of its input `ItemKey`, where an item's
  `value_revision` is `hash(hash(item_id), result[maker])`. A `MEMBER` also hashes `value_revision`
  of its group `ItemKey`, and a `GROUP` also hashes `group_members[c].revision` (the hash of root
  member ids plus the sum of `hash(hash(member_id), result[member_comp])` over taken members,
  updated in constant time per member change).
- An `EVALUATE` folds `argument_revision` across `args` (`result[k]` for a `ComputationKey`,
  `value_revision[k]` for an `ItemKey`, input revisions for an `ItemTable`, fingerprint or random
  `UInt64` for a source item, and `hash(argument_id(x))` otherwise) plus `repr(settings)`.

```text
    computation c is MISSING or STALE, and waiting[c] == 0 (in decide!)
                                │
                                ▼
       changed[c] ?  (if false, reuse_if_unchanged! skips hashing)
       └── compute at = revision(workspace, c)
                                │
            at == catalog.revision[c] ?
            ├── yes, and description_revision(c) == catalog.described[c] (or ERRORED / EVALUATE)
            │     └──▶ reuse_if_unchanged!: state becomes COMPUTED or ERRORED with no worker job,
            │          and settle!(ws, c, false) wakes downstream readers in propagate!
            │
            ├── yes, and only description_revision(c) changed (id, label, members, metadata, eager)
            │     └──▶ DESCRIBE job: worker loads previous value from its store
            │          (re-calling f only if lost) and re-runs id, label, members, metadata, eager
            │
            └── no
                  └──▶ full worker job calls f(arguments...; settings...);
                       apply_done! writes catalog.revision[c] = job.revision when the job ends:
                         ├── throws ──▶ ERRORED (saved with catalog.revision[c] = at)
                         └── returns output:
                               isequal(output, previous) ?
                               ├── yes (`same = true`) ──▶ keeps earlier catalog.result[c];
                               │                           settle!(ws, c, false)
                               └── no  (`same = false`) ─▶ catalog.result[c] = at;
                                                           settle!(ws, c, true)
```

Because `apply_done!` writes `catalog.revision[c] = job.revision` only when a job finishes, a
computation whose job is still running when the workspace closes keeps the revision of its previous
completed result.

This two-step check (`reuse_if_unchanged!` before running, `isequal` after running) cuts off
redundant downstream work. Suppose file `a` is re-saved with identical numbers: its
`FileFingerprint` modification time changes, so `upsert_source_item!` marks computation 1 `STALE`,
and `propagate!` marks downstream computations 2, 6, and 7 `STALE` with it while keeping `changed`
false on them. Computation 1 runs `read`, produces an `Item` `isequal` to `previous` (fetched via
`job.previous`), keeps its earlier `catalog.result[1]` and `value_revision`, and calls
`settle!(ws, 1, false)`. Because `changed` stayed false on computations 2, 6, and 7, `decide!`
passes `reuse_if_unchanged!` on each of them without even recomputing their hashes or running any
worker jobs. Editing a function in a way that still produces `isequal` outputs cuts off downstream
work in the same way.

### Live code tracking

Each signature `(f, argtypes...)` has a *code revision*, a SHA-1 content hash of all changeable
code reachable from that call (`CodeRevisions.jl`). For `read` and `process`, `code_roots` starts
from the argument types after `project` and the matching project methods; for item descriptions, it
starts from the item type and its `label`, `id`, `members`, `groups`, `hash`, `metadata`, and
`eager` methods; for `EVALUATE`, it starts from `f` (or `typeof(f)` and its callable methods). The
walker hashes lowered ASTs, referenced globals, captured closure fields, struct layouts, and methods
added by changeable modules to external functions (such as `Base` methods on project types).
Modules count as changeable when they live in `Main`, in a package developed from a local path
(`Pkg.develop`), or in a package that an environment on `Base.load_path()` is itself. DataBrowser's
own packages count too when the environment develops them: an edit of DataBrowser code that a
computation reaches gives that computation a new code revision. Any other package that the code
reaches enters the hash through its `Manifest.toml` entry and those of its dependencies, and `Base`
and the standard library through the Julia `VERSION`.

While a workspace is open, `watch_code` (`Operations.jl`) checks `Revise.revision_queue` 50 times a
second (`0.02` s) and calls `Revise.revise()` even while the REPL is idle. It runs `check_code!`
right after any Revise load that advances Julia's world counter and every `0.5` s otherwise (catching
methods defined at the REPL), and `evaluate` and `wait_processed` also call `check_code!` before
waiting. When a signature's code hash changes, `check_code!` clears `catalog.codes`, refreshes
`ProcessMethods` (adding or deleting pipeline calls whose method applicability changed), and calls
`mark_stale!` on affected computations; when only description methods (`label`, `id`, `members`,
`metadata`, `eager`) changed for type `T`, it marks pipeline computations returning `T` — as well
as `ERRORED` pipeline computations, which may have failed inside those methods — `STALE` with
`downstream=false`.

`warn_untracked` logs a warning when reachable code uses constructs the static walk cannot track:
`eval`, `invokelatest`, `include`, dynamic `getglobal`, generated functions, or non-`const`
globals. Also, `value_hash!` records the hash of a mutable constant when first seen so internal
caches or counters do not trigger endless reruns, which means mutating a global container in place
goes unseen until a method changes or the workspace reopens; macro edits likewise take effect only
once caller functions are redefined.

If `mark_stale!` hits a computation whose worker job is currently running (`catalog.running[c] ==
true`), it sets `catalog.again[c] = true` while letting the running job finish. When `apply_done!`
receives that job's `Done`, it applies the result as usual, sets the computation back to `STALE`
with `changed = true`, and queues it in `catalog.ready` when `waiting == 0` so it runs once more
with the latest code and inputs — coalescing rapid bursts of member or file updates into a single
follow-up run.

### Failures

A job fails when its function throws, when `read` or `process` returns something other than an
`AbstractDataItem` or vector of `AbstractDataItem`s, when a single call returns two items with the
same id, or when `id`, `label`, `members`, `metadata`, or `eager` throws on the worker. On the
bookkeeper, `fail_computation!` formats the error and stack trace into `catalog.errors[c]`, logs it
via `DataBrowserAPI.report_error`, sets `catalog.state[c] = ERRORED` and `catalog.result[c] = 0`,
and clears its outputs; `settle!` then wakes downstream readers in `propagate!`:

- **Failure caching (`saved=true`).** Ordinary execution failures keep `catalog.revision[c]`, so the
  computation stays `ERRORED` — including across workspace restarts via the catalog — until its
  code, an input, or its source fingerprint changes, or the workspace opens with `rebuild=true`.
- **Upstream failure propagation (`from=input`).** When `decide!` sees an `ERRORED` input
  (including a failed member in a `GROUP` call), it calls `fail_computation!` with the input's
  error message, sets `catalog.revision[c] = 0`, and calls `settle!`, so repairing the upstream
  computation recovers the dependent one automatically.
- **Failed `READ` vs failed `PROCESS`.** When a `READ` has not run yet or is `ERRORED`
  (`outputs == -1`), any items returned by an earlier run of that `READ` leave the workspace, while
  the source item itself stays in `items` (and in `SourceGroup` and parent groups) under its
  source-item id and label with `type = Any`, empty metadata, and `readiness == FAILED`. When a
  `PROCESS`, `GROUP`, or `MEMBER` call is `ERRORED`, any shallower `COMPUTED` version of that id
  continues supplying `label`, `valuetype`, and `metadata` while `readiness` reports `FAILED` and
  `workspace[ids]` throws the error.
- **Store write failures.** If a store's `write(place, at, value)` throws in the worker that runs
  the job, the job fails, and `apply_done!` marks the computation `ERRORED` with `saved=false`
  (`catalog.revision[c] = 0`) so the next session runs it again. By contrast,
  `DuckDBStore`'s `write` only enqueues onto its internal `WriteQueue`; if `prepare!` later fails
  to encode an item (for example, metadata that `StructUtils` cannot round-trip into a DuckDB
  column) or the database `Writer` fails on disk, `DuckDBStore` logs `@error` and drops that entry
  from the store while the computation remains `COMPUTED` in the catalog, recomputing via
  `recompute_unstored!` only if a reader later requests the value.

| Page | Contents |
| --- | --- |
| [`Engine.jl`](code/lib/DataBrowserCore/src/Workspace/Engine.md) | Bookkeeper loop, worker loop, ring queues, job revocation, edges, `propagate!`, `demand!`, `decide!`, `prepare_job!`, `apply_done!`, `fail_computation!`, and the `delete_from_stores!` task |
| [`Consumers.jl`](code/lib/DataBrowserCore/src/Workspace/Consumers.md) | What stays in the cache: `needs_inputs`, `consumed`, `drop_unneeded!`, `hold!`, `release!`, and `shows!` for views |
| [`Config.jl`](code/lib/DataBrowserCore/src/Workspace/Config.md) | `ProjectConfig`, the settings of a project, and how `databrowser.toml` keeps them |
| [`Tables.jl`](code/lib/DataBrowserCore/src/Workspace/Tables.md) | `Column`, `Links`, `Chain`, `IdTable`, `MetadataColumns`, `VersionTable`, `PriorityQueue`, `Stores`, `ComputationKey`, `ItemKey`, `State`, `Readiness`, `Job`, `Done`, `Out`, and `Catalog` |
| [`Pipeline.jl`](code/lib/DataBrowserCore/src/Workspace/Pipeline.md) | Source items, `SourceGroup`, versions, group member resolution, conflict detection, and metadata columns |
| [`Evaluate.jl`](code/lib/DataBrowserCore/src/Workspace/Evaluate.md) | Revisions, `reuse_if_unchanged!`, `DESCRIBE` jobs, `Stored`, `Members`, `recompute_unstored!`, stores, `check_code!`, and `evaluate` |
| [`Catalog.jl`](code/lib/DataBrowserCore/src/Workspace/Catalog.md) | Saving the catalog to `catalog.lmdb` after each pass, loading them on opening, the selections, and `query_items` |
| [`Lists.jl`](code/lib/DataBrowserCore/src/Workspace/Lists.md) | The SQL that finds the items of each list of a view: the filter, and the groups and their members as `catalog.duckdb` has them |
| [`Orders.jl`](code/lib/DataBrowserCore/src/Workspace/Orders.md) | `page`, the one call that gives a view its items, from the order of the view: sorting it, moving the items that changed, and saving it to `catalog.lmdb` |
| [`CodeRevisions.jl`](code/lib/DataBrowserCore/src/CodeRevisions.md) | Reachable-code hashing and untracked-code warnings |

## Stores, saving, and reopening

### Where state lives

A workspace separates the catalog, computed values, tags, and view settings across distinct files:

| State | Where it lives | Across Julia restarts |
| --- | --- | --- |
| The catalog (`Catalog`) | Saved after each pass to `<folder>/catalog.lmdb`, in LMDB databases of their own for each `project_name`; skipped with `open_workspace(...; cache=false)` | Restored for the same project when `cache=true` (and `rebuild=false`) |
| Selections (`workspace[id] = …` and view outputs) | The `selections` database of `catalog.lmdb`; in `databrowser.toml` with `cache=false` | Kept, also by `rebuild=true` and a new catalog version |
| The cache (values whose type has no store, the default) | A `MemoryCache` of the workspace, in Julia RAM, only while something still has to take them (see [What stays in the cache](#what-stays-in-the-cache)) | Lost; computations re-execute on demand when results are read |
| `DuckDBStore` (`DataBrowserRecipes`, for what `process` gives) | `<folder>/<project name>.values.duckdb` (or project-chosen path) | Kept on disk (even when `open_workspace` receives `cache=false`, since `workspace.stores[T]` calls `storage(project, T)` unconditionally) |
| Tags (`tags.txt`) | `<folder>/tags.txt`, one section per `project_name` | Written immediately by `tag!` and `untag!` |
| Views, window layout and project config (`databrowser.toml`) | `<folder>/databrowser.toml`, one section per `project_name` | Written ~1 s after `visualize!`, `write!` or a change of `workspace.config`, and on close |

`<folder>` is `project_folder(project)`, which Core asks for once, when the project opens. The
default is `dirname(Base.active_project())` at that moment. `define_project` of DataBrowserRecipes
keeps the folder of the environment that is active when it is called.

### Stores, and recomputing lost values

When a pipeline computation produces an item, the worker that ran its job writes the item to
`workspace.stores[typeof(item)]` under its `value_revision(id, result)`, before it gives the job
back, so a vector returned by `read` or `process` stores each element individually in the store of
that element's type. When the job gives a result `isequal` to the last one, the values keep the
revision of the last result, and the worker writes only the groups again, whose members `isequal`
leaves out. When a later run gives a different `value_revision` under the same `ItemKey`, `forget!`
queues a `delete!` of the old revision, which a `delete_from_stores!` task runs in the background.
An `EVALUATE` computation stores its single result whole under `result[c]`. Five kinds of results skip stores altogether: `nothing` (`Nothing`), `ItemTable`
(which queries workspace tables on demand), a `Selection` and a `SubItem` (rebuilt on demand from
their `ASSIGNED` computation), and `EVALUATE` calls whose function is `Base.view` or
`DataBrowserCore.pick` (rebuilt on demand from their input item). When `storage(project, T)`
returns `nothing`, as it does by default, `workspace.stores[T]` is the cache of the workspace; when
`storage` throws, `workspace.stores[T]` warns and is a `MemoryCache` that keeps its values until the workspace closes (unless `rebuild=true` catches a `ProjectCacheSchemaError`,
in which case it deletes the outdated DuckDB file and retries `storage`).

Every job that takes a value reads it from its store or the cache, as a `Stored`. A value that is no
longer there is computed again when needed.

#### What stays in the cache

A store saves data because the project wants it later. The cache belongs to the engine, and holds
data only while something still has to take it, a *consumer*:

| Consumer | Until |
| --- | --- |
| A computation that runs or waits to run, for the data of its inputs | It is computed, or nothing asks for it |
| A view, for the items whose data it shows | It shows other items, or its last window closes |
| A script that waits for items, as in `workspace[id]` | It has them |

When the last consumer is done, the data leaves in the same pass of the bookkeeper. So what `read`
gives leaves at once when no `process` takes it, and else once each `process` that is `eager` or
asked for has taken it. A `process` that nothing asks for is no consumer, and neither is the
selection of a tree: the view that shows the selected items is. The result of `evaluate` stays until
the workspace closes, because a script asked the workspace to keep it.

The items that one call gives stay or leave together. `Consumers.jl` counts the consumers of each
computation: `needs[c]` says whether `c` needs its inputs, `consumers[c]` is the number of
computations that need the data of `c`, and `held` counts the views and scripts that hold an item.
`tell!` finds the items that a view no longer shows, and a plot window says which items it shows with
`shows!`.

The setting `cache_memory_limit` says how much data the cache holds at most, 1 GB by default. It
matters only when the consumers together need more, such as 100 selected items of 50 MB: the
workspace then drops some of the data, and makes it again when its consumer takes it.
The setting is part of the config of the project, `workspace.config`, a [`ProjectConfig`](api.md#Project-config).
Change it there, as in `workspace.config.cache_memory_limit = "2 GB"`, or in the Status window of the
browser. The workspace follows it at once, and `databrowser.toml` keeps it:

```toml
[wafers.config]
cache_memory_limit = "2 GB"
```

Three more settings say when a `DuckDBStore` writes the values that wait in memory to its file:
`store_write_interval` after its last write (`"0.5 s"`), or as soon as `store_write_item_limit`
items (`10000`) wait, or `store_write_memory_limit` (`"64 MB"`) of data, or of metadata. While the
items or the memory are at their limit, `process` waits for the write, so the values that wait to be written
take bounded memory, however fast the workers are.

Data that leaves with its last consumer has two costs. After an edit of `read`, the engine can compare a new result with the last one
only while the last one is in the cache or a store; else each `process` that takes it runs again,
even if the result is equal. And when one member of a group without a store changes, the other members
are read again for the `process` of the group.

`DataBrowserCache` provides two `AbstractStore` implementations. Once a value goes into a store, it
never changes: both stores pass each value through `safe_copy` when `write` takes it and when `read`
gives it out. `safe_copy` gives the value itself when its type holds nothing that can change
(numbers, strings, symbols and immutable structs of them), since Julia treats changing such a value
as undefined behavior. Otherwise it copies the value by following the types of its fields, with code
compiled once for each type: arrays element by element, a `Dict` value by value, and a struct field
by field. A type whose values refer to themselves defines its own method of `safe_copy`. So no computation, and no script, can change a value that another one
receives. `test_native_storage.jl` checks this for both stores, and `test_computations.jl` for a
chain of computations whose functions change what they take and what they return.

- **`MemoryCache` (`MemoryCache.jl`).** Wraps `KeyedValues{Tuple{Type,UInt64},Any}`, which no task ever
  waits for: 4,096 tries, chosen by the hash of the key, that never change once built. A write builds
  a new path to its value and swaps the root of its trie with one compare-and-swap, and a read
  follows the root it loads. Each entry keeps the time of its last use. `write` keeps a safe copy
  with its size, which `byte_size` adds up by following the types of the fields as `safe_copy` does.
  The bookkeeper deletes the values that nothing has to take, and calls `relieve_memory!` in each
  pass for the others: when the cache of the workspace holds more than `cache_memory_limit`, a task
  drops values until it holds three quarters of it. `drop!` orders them by whether a job that runs
  or waits takes them (`needed_values`), by the mean time of the jobs that gave values of their type
  (`computed`), to the nearest power of two, and by their last use.
- **`DuckDBStore` (`DuckDBStore.jl`, `cache_buffer.jl`).** Persists values in a DuckDB database
  keyed by two plain columns, `type` (`VARCHAR`, holding `string(T)`) and `revision` (`UBIGINT`,
  holding the `UInt64` revision). Beyond its queues and DuckDB's page buffer, it keeps in memory
  only the key of each value that it knows, and the place of the data of each item in its tables:
  `read` takes the id, the type and the metadata of an item from the file. `write` and `delete!` push `(key, value)` onto a bounded `WriteQueue`, a ring of 256
  places that tasks fill and empty without locks, and a deletion travels as a `Deleted` value, so
  that one task applies writes and deletions in their order. Meanwhile `pending`, a map without
  locks, gives `read` the value or the deletion that waits. A `prepare!` task drains that
  ring: for an `AbstractDataItem` that `reconstruct(T, id, data, metadata)` can rebuild, it puts
  metadata into `WideRowStore` (`stored_item_metadata`, with one typed DuckDB column
  `name::JuliaType` per metadata name and Julia type via `StructUtils.lower` / `make`), puts
  `StoredShell` (`id` and serialized type) into `stored_item_types`, and puts `data(item)` either
  into `TabularFamilyStore` (columnar `payload_<id>` tables for DuckDB-compatible Tables.jl tables)
  or into `stored_values` as a `Serialization` blob alongside the item's `id`; non-reconstructible
  items (such as `SourceGroup`, keeping their `id`) and non-item values (with `id` set to
  `missing`) go whole into `stored_values`. One `Writer` task per DuckDB file flushes queued table
  mutations when one of its `WriteLimits` is reached: `store_write_interval` since the last write
  (0.5 s), `store_write_item_limit` items waiting in one queue (10,000), or `store_write_memory_limit`
  bytes waiting in one queue (64 MB), three settings of the project config. Each queue is checked on
  its own, since every worker writes the counters of the queues at once. While a queue is at a limit, a task that adds a change to it waits for the write. It executes queries and commits on
  DuckDB's own threads (`gc_safe=true`) so Julia threads stay free. Each read takes a connection of its own from a pool
  of the file, which it gives back after, so reads on several threads run at once. If a disk flush throws, the
  file stops accepting writes for the rest of the session. Opening the file reads none of its
  values: `learn!` looks up which tables hold a key, and the place of its data, the first time that
  `read` or `haskey` needs it, and the store keeps them, with those of each key that it writes or
  deletes in the session, in a map without locks (`keys`). Each store of a table keeps its changes in
  such a map too, which the writer takes whole once no task is adding to it. A file without values at open makes every key known.
  A key that the store never read and now deletes or replaces goes to `ForgottenKeys`, the first
  store of the `Writer`, whose flush deletes its rows from every table of values by their key before
  the rest of the batch. On `close`, `DuckDBStore` drains `WriteQueue`, flushes `Writer`, deletes the
  earlier versions of the items that `prune!` named, which happens only when the session before ended
  without closing, and runs `CHECKPOINT` to fold the write-ahead
  log into the database file.

When `fetch_argument` reads a `Stored` reference whose value is absent from its store or the cache — after its last consumer was done, after restarting, or when `DuckDBStore` drops or fails to deserialize an entry —
`recompute_unstored!(workspace, c)` recomputes it in the caller's own task: it calls `onbookkeeper`
once to build `Job(workspace, c, ...)` together with `c`'s current result revision `at` and output
`(value_type, value_revision)` map, recursively fetches inputs, and runs `job.f`. Afterward it
checks on the bookkeeper that `catalog.result[c] == at`; if `c` has not produced a newer result in
the meantime, it records `ComputationExecution` and writes the fresh output back to its store, or to
the cache if something else takes it, while `c` remains `COMPUTED`.

### Saving and reopening

During `close_workspace!`, `stop_workers!` signals workers to stop while the bookkeeper continues
running `pass!(workspace; dispatch=false)` until every worker finishes its active job, every inbox
callback runs, and every `delete_from_stores!` task drains — ensuring jobs finishing at shutdown keep
their results before the bookkeeper sets `workspace.failure` to
reject new `post!` calls. Next, when `cache=true`, `close_catalog!` (`Catalog.jl`) writes the
changes that no batch held yet, and closes `catalog.lmdb`.

The workspace does not wait for closing to save. Each column that `catalog.lmdb` saves marks the keys
written to it (`catalog.written`), and so does each change of an entry of a dictionary of the catalog.
After a pass, `save_changes!` encodes the changed entries (`take_batch!`) and hands them to a
writer task, which commits them in one LMDB transaction (`write_batch!`); while work remains, it
hands a batch at most every `WRITE_INTERVAL` (1 s). So a session that ends in any way, even when
Julia is killed, loses only its last batch, whose computations run again. If a batch cannot be
encoded or written, the workspace warns and stops saving, and the next session reads the last batch
that was written. The session state of the catalog (`process_methods`, `code`, `signatures`, `codes`,
`execution`, running, wait, priority, queue, and propagation worklists) are never saved.

Each project keeps its own databases in `catalog.lmdb` (`items`, `computations`,
`edges`, `values`, `members`, `taken`, `types`, `info`, `selections`, `ids`, `coded`, `listed`,
`notes`, `unwritten`, `orders` and `order_blocks`),
named by a hash of `project_name(project)`. `listed` repeats the owner and the fingerprint of each
item, so that a listing of a source can be compared with them without reading the entries of the
items (see [Source updates](#source-updates)). An entry holds the cells of one item, computation, edge
or value under its key, with types named by a number of the file (`types`), metadata values
in the form that `StructUtils.lower` gives them, and the call of an `EVALUATE` or `ASSIGNED`
computation as its function's name and its arguments. `notes` holds what few computations have: their
error, the ids that they give in conflict, and the call of an `EVALUATE` computation. An `EVALUATE` computation whose call cannot
be read back is marked `REMOVED`, and its edges are unlinked. When the
`CATALOG_VERSION` of the file differs from the code's — as after upgrading DataBrowser — or `load_catalog`
cannot read it, the databases of the project are emptied, all but `selections`, and the workspace
warns and starts with an empty `Catalog`.

`orders` and `order_blocks` hold the *order* of each view that lists items of the workspace, such as a
`TreeView` or a `MetadataTable`: the keys of its items, sorted as the view shows them (`Orders.jl`).
DuckDB sorts them once, by the SQL `ORDER BY` of the view, and each page that the view reads comes
from this order, with one call, `page`. When items change, the next read moves only these items to
their new places, and evaluates the filter of the view for them alone. It sorts every item again when
the view shows the items of another view, when its filter compares an item with others, or when so
many items changed that sorting them all is as fast. The order is cut in blocks of about 1024 keys, so that a page
reads only its own blocks, and a change writes only the blocks that it touches. `save_orders!` writes
the blocks when the workspace becomes idle, and every 10 s while work runs (`ORDERS_INTERVAL`). An order
also keeps the number of the last write to `catalog.duckdb` that it follows. So when Julia is killed
before the last changes reach the order, the next read moves the items that changed since that write.

`catalog.duckdb` repeats the items in tables that a query can sort and filter. A writer task of its own
(`write_items!`) fills them, so a killed Julia can leave one of the two files behind the other. Each file
therefore lists the items of its last writes, `catalog.lmdb` in `unwritten` and `catalog.duckdb` in the
table `recent`, with the number of each write. The next session compares the two lists, and writes to
`catalog.duckdb` only the items that one file has and the other may lack. It writes every item when the
two files do not belong together, as when a person deleted one of them.

When the next session opens the project, `load_catalog` leaves the tables in the file. A `Column` or a
`PagedDict` reads a page of 4096 keys the first time that a task asks for one of them (`Saved`).
Opening reads only `notes` and the pages of the computations that are `MISSING` or `STALE`, which the
catalog counts by page (`unfinished`), and sets `pending = true` on each strong edge whose input is one
of them. It also rebuilds `ProcessMethods` for each saved type. So an opening takes the same time
whatever the number of items, and more only when work is left or calls failed (if the databases are
empty, it starts with an empty `Catalog`). A computation that failed before it
could compute its revision becomes `STALE`. Then `restore_selections!` assigns each kept selection
to its item again, and `confirm_code!` compares the code of the new session with the code that the
saved results came from: the catalog saves the code revision of each read and process by its key
(kind, type number of the value it takes, and source), the code revision of the description of each
type of value, and what the methods of `process` say about each type. `confirm_code!` computes each
of these once, and calls `mark_stale!` only on the computations whose code changed, on those whose
values are described otherwise (`downstream=false`), and on the computations given to `evaluate` or
assigned to an item, which compute their revision again; when the methods of `process` apply
otherwise, the calls of every version follow them. Every other result stays `COMPUTED`, so opening
runs nothing and the writer writes nothing again. `Workspace` then populates `Items(catalog)` and
`workspace.trees` (`shown!` and `listed!`) so restored items and tree views display keys, labels,
groups, and metadata at once. Next, the `watch!` task of each source passes on its batches, and
`apply!` runs `upsert_source_item!` on their source items:

- For each unchanged source item, `fingerprint[x]` matches the saved hash, and its `READ`
  computation and what follows it stay `COMPUTED`. Stored values stay on disk in `DuckDBStore`
  until a script, group `process`, or view actually reads their data.
- A changed source item has a new `fingerprint[x]`: `mark_stale!` makes its `READ` and the
  downstream calls `STALE`, to run again (with `isequal` cutting off downstream calls whose inputs
  end up unchanged).
- When a source sends its complete batch, `remove_source_item!` deletes the source items of that
  source that it did not report, freeing their computations, values, and store entries.

Opening with `rebuild=true` (or calling `rebuild_cache!`) empties the databases of the project, all
but `selections`, so the workspace starts from an empty `Catalog` and executes every computation
again, while the databases of other projects stay intact. Existing `DuckDBStore` files stay in place and overwrite entries as computations run, unless
opening a store throws `ProjectCacheSchemaError`, in which case `workspace.stores[T]` removes the
outdated DuckDB file and its `.wal` log first.

## How scripts and clients read the workspace

### Publishing `Version`s and shared state

Scripts and views read workspace state through two atomic snapshots alongside the lock-free `Catalog`
columns (`Items.jl`, `Operations.jl`):

- **`workspace.items.version` (`Version`).** Holds references to `Catalog`'s item columns (`id`,
  `latest`, `label`, `type`, `value`, `GroupIds`, `SourceIds`), a shallow copy of the
  `catalog.metadata` column dictionary, the `PersistentDict` of `errors`, `WorkspaceCounts`, and the
  publish `generation`. `publish!` installs a new `Version` when items, errors, or active-work
  status changed together with one of three timing conditions: work just started, work just ended,
  or at least `PUBLISH_INTERVAL` (`0.05` s) has elapsed since the previous publish (if changes are
  still waiting to publish when the bookkeeper sleeps during a long worker job, `bookkeep!` wakes
  after `0.05` s to publish them). Direct lookup functions (`items`, `haskey`, `label`, `valuetype`,
  `source_item_id`, `metadata`, `readiness`, `failure`, and `workspace_status`) read
  `@atomic workspace.items.version` without waiting.
- **`catalog.assigned`.** A `Base.PersistentDict` from the id of each assigned item, such as a
  selection, to its computation. The bookkeeper replaces it at each assignment, and any task reads
  it with an atomic load.
- **`workspace.shared` (`Shared`).** The *shared state* is an immutable named tuple holding the
  tags loaded from `tags.txt`. `tag!` and `untag!` take `workspace.shared_lock` one writer at a time,
  persist tag edits to `tags.txt` first, and atomically install a merged `Shared` tuple via
  `share!`.

```mermaid
flowchart LR
    workers["workers:<br/>read, process, evaluate"]
    bookkeeper["bookkeeper"]
    tables["Catalog<br/>(Columns)"]
    subgraph lockfree["read with atomic loads"]
        version["items.version:<br/>published Version & Columns"]
        shared["workspace.shared:<br/>tags"]
    end
    answer["answer! task:<br/>filter(f, ws) answers"]
    tell["tell! task:<br/>view revisions & subscribers"]
    callers["scripts & clients"]

    bookkeeper -- "jobs" --> workers
    workers -- "outs, done" --> bookkeeper
    bookkeeper -- "writes in place" --> tables
    bookkeeper -- "publishes" --> version
    callers -- "post! / onbookkeeper<br/>(evaluate, select!, write!)" --> bookkeeper
    callers -- "tag!, untag!" --> shared
    version --> answer
    shared --> answer
    version --> tell
    shared --> tell
    lockfree --> callers
    answer --> callers
    tell --> callers
```

Every publish of a `Version` or replacement of the shared state increments the workspace
*generation*, an atomic integer counter.

### Selections and waiting for work

`workspace[ids]` and `filter(f, workspace)` return an `ItemTable` (`ItemTable.jl`), an immutable `StructArray`-backed
Tables.jl table with columns `id`, `label`, `groups`, and `tags`, plus one column per metadata key
present on its items, while keeping item payloads outside the table in `data(table)` (`ItemData`):

- **Filtering (`filter(f, workspace)`).** A background task (`answer!`) maintains an *answer*, the
  latest `ItemTable` of items for which `f(row) === true`, in the order of their rows in the table
  `items`. Each view orders its own items, as the state `sort` of a tree view does. On the
  first call for a function `===` to `f`, `answer!` evaluates `f` on every item; on subsequent
  wakeups, it re-evaluates `f` only on items whose cells or tags changed, merges them in row
  order, and stamps each answer with `max(version.generation, shared.generation)`.
  `filter(f, workspace)` reads the current generation before locking and waits until the answer's
  generation is at least that high, so a script calling `tag!` followed immediately by
  `filter(f, workspace)` always sees its own update:

```mermaid
sequenceDiagram
    participant C as script
    participant S as workspace.shared
    participant A as answer! task
    C->>S: tag!(workspace, ids, "check")
    Note over S: writes tags.txt, replaces Shared<br/>at generation 413
    S-->>C: tag! returns
    C->>A: filter(x -> "check" in x.tags, workspace)
    Note over A: evaluates f on re-tagged items,<br/>builds ItemTable at generation 413
    A-->>C: ItemTable containing tagged items
```

  `answer!` drops cached answers 10 s after the last `filter` call for `f`. `filter(f, workspace)`
  evaluates `f` immediately on each item's latest available metadata and label, leaving unprocessed
  items in their current state.
- **Getting items by id and reading data (`workspace[ids]`, `data(table)`).** `workspace[ids]`
  calls `wait_processed`, which runs `check_code!`, posts `request_items!` on the bookkeeper at `INTERACTIVE` priority, and
  waits on `items.published` (notified by `record_pass!` after each busy or quiet bookkeeper pass)
  until each item's `versions.latest` computation is `COMPUTED` (throwing `KeyError` if an id is unknown, and the error if
  `ERRORED`, and looping if a finished `process` call added a deeper `process` call). Accessing
  `data(table)[i]` or iterating `data(table)` calls `materialize_items`, which runs
  `wait_processed`, reads `Stored` descriptors on the bookkeeper, fetches copies from the
  stores in a single batched `read` call per item type, and retries if the
  items' revisions changed during loading. Property paths such as `data(table).V` build lazy
  `ItemData` wrappers that extract table column or struct field `V` when indexed, and
  `unnest(device = table.device, V = data(table).V)` broadcasts per-item scalars across
  per-item vectors into one flat column table.
- **Assigned items (`workspace[id] = view(item, indices...)`, `workspace[id] = Selection(ids)`).**
  `assign!` adds an `ASSIGNED` computation for `id`, whose data item arguments stand for the latest
  version of their ids (`catalog.followers`), so the item gets a new version when its parent does,
  and when `id` gets another computation, which takes the rows of the one before. A view with a
  `SelectionOutput` has a `Selection` under the address of the output, such as
  `"view/tree/output/selection"`, or under the id of the selection that it shares. `select!`, which
  waits for the bookkeeper, and `write!`, which does not, assign this `Selection` and one `SubItem`
  `"<selection id>/<item id>"` for each item with a selected part. The `Selection` is the only copy
  of what is selected: outputs and inputs hold its id and read its members from
  `catalog.assigned`. `reselected!` gives a new revision to every output and input that uses it, and
  `release_selections!` removes one made for an output once no view uses it. `catalog.lmdb` keeps each assigned computation in its `selections`
  database, which a rebuild and a new catalog version keep, and `restore_selections!` assigns them
  again when the workspace opens. A view or a script that assigns a `SubItem` requests it at
  `INTERACTIVE`; the worker that makes it describes its `parent` and `parentindices`, which
  `set_parent!` keeps in the `subitems` of the parent, and the parent goes to `workspace.changed`,
  so the inputs that hold it get a new revision. A read of `[id, "subitems"]` gives them to a
  client, and requests the subitems that are stale ([selections](plans/selections.md#Highlighting-the-subitems-of-an-item)).
- **Waiting for idle (`wait_workspace_idle!`).** Blocks until a bookkeeper pass completes with zero
  running jobs, zero queued computations, zero pending or active `delete_from_stores!` tasks,
  and no running source scan, throwing on timeout.

### Standalone computations (`evaluate`)

Scripts, plots, and views also run functions outside project `process` methods — such as a curve fit
over user-chosen items — with `evaluate(workspace, Computation(f, args...; settings...))`:

1. `evaluate` calls `check_code!`, then runs `intern_evaluated!` on the bookkeeper, which binds any
   `AbstractDataItem` in `args` to the `ItemKey` of its latest available value, recursively adds
   nested `Computation` arguments (collapsing `Computation(pick, c, id)` to an `ItemKey` when
   ready), deduplicates against existing `EVALUATE` and pipeline computations via `key`, or creates
   a new `EVALUATE` entry kept until the workspace closes.
2. It requests the computation at `INTERACTIVE` priority (which `propagate!` then settles via
   `decide!` and `reuse_if_unchanged!`), waits for `COMPUTED` or `ERRORED`, and returns a deep copy
   of the result (or throws the error). Calling `evaluate(c)` without a workspace invokes `f`
   directly without caching.

For provenance and inspection (`Calls.jl`, `Evaluate.jl`), `computation(workspace, id)` reconstructs
the public `Computation` that produces an item's latest version (using `Computation(pick, c, id)`
for pipeline outputs and `MemberValues{T}(group_id)` for group `process` arguments), `inputs(c)`
returns direct upstream `Computation`s without loading data, `calls(workspace, ids)` groups items
sharing the same method chain into a `Call` graph with source locations for `InteractiveUtils.edit`,
`last_execution(workspace, c)` returns the `ComputationExecution` from the current session (or
`nothing` when restored via `reuse_if_unchanged!` from `catalog.lmdb`), and `cache_info(workspace, c)`
reports whether every part of a `COMPUTED` result currently resides in its store along with its
byte size.

| Page | Contents |
| --- | --- |
| [`Items.jl`](code/lib/DataBrowserCore/src/Workspace/Items.md) | `publish!`, `Version`, `answer!` for `filter(f, workspace)`, and single-item lookups |
| [`ItemTable.jl`](code/lib/DataBrowserCore/src/Workspace/ItemTable.md) | `ItemTable`, `ItemData`, `getindex`, `filter`, `data`, `selection`, and `unnest` |
| [`Operations.jl`](code/lib/DataBrowserCore/src/Workspace/Operations.md) | `open_workspace`, `modify_workspace!`, `rebuild_cache!`, `close_workspace!`, `share!`, and `watch_code` |
| [`Status.jl`](code/lib/DataBrowserCore/src/Workspace/Status.md) | `workspace_status` and `WorkspaceStatus` snapshots |
| [`Calls.jl`](code/lib/DataBrowserCore/src/Workspace/Calls.md) | `Call` provenance graphs and `edit(call)` |

### Views and the runtime interface

A view (`AbstractView`) is a Julia struct whose fields declare its `ViewInput` inputs (`SelectedItems`,
`FixedItems`, `Link`, or `Computed`), its `SelectionOutput` and `ViewOutput` outputs, and
its persisted state fields (such as `first` or `expanded`). `visualize!(workspace, view; id)` registers the view in
the workspace, which keeps it across sessions in `databrowser.toml` even while zero clients are
connected ([Views](views.md)). `output(workspace, view)` returns what a view shows: each type of view that lists items
has a method of it, which takes its items from one internal function, `page`.

Every input, output, and state of a view has an *address*, a path string such as
`view/metadata/input/items`, and an integer revision counter incremented on each change. Three
functions access them: `subscribe(f, workspace, address)` runs `f(revision)` on the `:interactive`
thread initially and whenever the revision advances (coalescing intermediate updates while `f`
runs), `read(workspace, address; path, asked...)` returns a slice of the value (such as visible
table rows, strided array ranges, or `path=[id, "data"]` for an item's payload, returning `missing`
with `working=true` while an item computes or loads from its store and caching the 16 most recently
loaded items in `views.loaded`), and `write!(workspace, address, value)` updates an output, a
state, or `layout`. A background task (`tell!`) wakes on `Version` publishes, `Shared` updates, and
`write!` calls, advancing only the inputs whose items or linked outputs changed.

`serve(workspace)` in `DataBrowser` exposes `subscribe`, `read`, and `write!` over a WebSocket
through the *runtime interface*, a MessagePack and Arrow IPC protocol
([the runtime interface](runtime-interface.md)):

```text
    project script                the workspace                 serve                  DataBrowserLive
    ──────────────                ─────────────                 ─────                  ───────────────
    visualize!(workspace, view) ▶ views, values, and      ◀───▶ runtime interface ◀──▶ shell: windows, layout,
    subscribe, read, write!   ◀─▶ revisions of inputs,          on a WebSocket         commands, key bindings
                                  outputs, and states                                  renderers: table, tree,
                                       │                                               plot, value, terminal
                                       ▼
                                  databrowser.toml
```

`DataBrowserLive` is the desktop client: a web page in TypeScript, which `open_browser` shows in a
window of the desktop app DataBrowserLive, a compiled Julia program that holds the windows and
terminals of one Julia process and shows each page in the system's web view. Its *shell* manages
tiling *windows* (screen panes that each display one view), the *layout* (saved in the workspace at
address `layout`), commands, and key bindings, while each *renderer* draws one view kind (such as
`:tree`, `:plot` or `:table`), or a terminal, which the client runs itself. The host gives each plot
window a figure, and sends it as the messages of WgpuMakie. The plot renderer draws them with the
viewer of WgpuMakie, compiled to WebAssembly.

| Page | Contents |
| --- | --- |
| [Views](views.md) | Declaring views, inputs, links, addresses, and `subscribe`, `read`, and `write!` |
| [The runtime interface](runtime-interface.md) | WebSocket messages, MessagePack, Arrow tables, terminals, and writing renderers |
| [`view_contract.jl`](code/lib/DataBrowserAPI/src/view_contract.md) | `AbstractView`, `ViewInput`, `SelectedItems`, `FixedItems`, `Link`, `Computed`, `SelectionOutput`, and `ViewOutput` |
| [`Views.jl`](code/lib/DataBrowserCore/src/Workspace/Views.md) | `MetadataTable`, `SmartView` and the other view types that show data, `visualize!`, `tell!`, `loaded`, `read`, `write!`, and `databrowser.toml` |
| [`Tree.jl`](code/lib/DataBrowserCore/src/Workspace/Tree.md) | `TreeView`, the inbox and the failed reads, and where an item shows in a tree: its nearest groups and their kinds, which the bookkeeper writes to `catalog.duckdb` |
| [`RuntimeInterface.jl`](code/src/RuntimeInterface.md) | `serve` and the answers to each WebSocket client |

## Subpackages

The [code map](codemap.md) diagrams the structs and abstract types of the `lib/` packages grouped
by package and file, with arrows for supertypes and field types, generated from the codebase at
each documentation build.

### DataBrowserSources

`DataBrowserSources` implements `DirectorySource`, which scans a folder into `SourceFile` entries
(and `SourceDirectory` entries for non-empty subfolders when `recursive=true`, skipping hidden
`.`-prefixed names and symbolic links to directories) and watches the folder for changes. Each
`SourceDirectory` lists its direct children via `members(source, dir)` so a project's `read` can
turn folders into groups. The id of a `DirectorySource` is its `name`, by default the name of its
folder, and the ids of its source items start with it, as `measurements/run1/a.csv`. Each
`SourceFile` carries a `FileFingerprint` (absolute path, byte
size, and nanosecond modification time). Extending `DataBrowserAPI` generics (`id`, `label`,
`fingerprint`, `members`, `metadata`) lets `DataBrowserCore`, `DataBrowserCache`, and
`DataBrowserPlots` work with source items without depending on `DataBrowserSources` directly.

### DataBrowserRecipes

`DataBrowserRecipes` builds projects from plain functions of `(data, metadata)` over the public
type API: `define_project(name; sources)`, `register_item!`, `register_collection!`, and `register_csv!`
generate standard `read`, `process`, and `label` methods on `Project{Name}` (`methods.jl`). `read` runs
the `detect`, `read` and `expand` callbacks. When an item registration includes `process` or
`analyze` callbacks, these callbacks run inside `process` (scheduled at `INTERACTIVE` priority, or
1 for an `eager` item) on the `RegisteredDataItem{kind,:read,0}` items that `read`
gives, and produce `RegisteredDataItem{kind,:processed,1}` items. The stage, the last of these
parameters, counts the `process` calls that led to a value. What `process` gives goes to the
`DuckDBStore` of the project, and what `read` gives to the cache of the workspace. The items of a
registered project are those that its registrations read, and the collections that hold them: a
folder, or a file that `expand` splits, is no item. The read of the whole source gives the
`SourceGroup` of every source item. A
`collection` callback makes each read also give the item's chain of `NamedCollection{level,:read,0}`
groups, each naming the one above it with `groups`, the top one naming the group of the source. The
ids of these groups start with the id of the source, as `measurements/wafer:W1/device:A`, so each
source has its own.
Collection callbacks also define a group `process` per collection level that computes updated
member data and metadata, and member `process` methods that pass those results down, one stage
later, into the items and the collections below. `DataBrowserAPI.groupby` makes a tree view group by the
collections. `DataBrowserAPI.project_name(project)` defaults to a
project type's name and returns `project.name` for `DataBrowserRecipes.Project`, naming its
databases in `catalog.lmdb` and its sections in `tags.txt` and `databrowser.toml`.
