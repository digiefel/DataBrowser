# DataBrowser Architecture

Long-term product goals live in `docs/vision.md`, and open design proposals live in `docs/plans/`.

## What DataBrowser does

DataBrowser is a Julia environment for scientific data. Project code defines how to load files,
database records, or instrument runs into Julia values, how to compute derived results from them,
and how to plot them. DataBrowser scans the data source, runs those functions on worker threads,
keeps results in memory or on disk, and updates affected results automatically when source data or
project code changes.

The workspace also holds *views*, Julia descriptions of trees, tables and plots of its data, which
a script adds or the user opens in the app. A *client*, a program that draws views on screen,
connects to the workspace over a WebSocket. `DataBrowserLive` is the desktop client, while scripts
and the Julia REPL call workspace functions directly.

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
    grafico["<b>Grafico</b>, own repository<br/>the grammar of @plot"]
    wgpu["<b>WgpuMakie</b>, own repository<br/>Makie backend drawn with wgpu<br/>viewer for windows and web pages"]

    subgraph projects["Project code"]
        recipes["<b>DataBrowserRecipes</b><br/>user-friendly register_*! API"]
        userpkg["⋯<br/>any user-authored<br/>project package"]
    end

    plots["<b>DataBrowserPlots</b><br/>Makie figures of items<br/>MakieView, GraficoView"]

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
    plots -->|"items<br/>Computation<br/>evaluate"| core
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

A *project* is an analysis: its code, its name, its sources and its saved data. A *workspace* is one
live opening of a project, and a project has at most one at a time, in any process. Each *source* of
the project, such as a folder or a database, lists *source items*, its individual inputs, such as
the files of the folder.

The project's `read` turns each source item into one or more *items*. An item is a Julia value with
an *id*, a string that the project chooses and that stays the same across sessions, a label, data
and metadata. The project's `process` then takes an item and gives new ones. When a result keeps the
id of the item it took, it is a later *version* of that item, as a cleaned trace is a later version
of the raw trace it came from; a result with a new id, such as a fit, is a new item.

Two kinds of task do the work, and together they make the *engine*:

- The *bookkeeper* is one task that decides what runs. It keeps the *catalog*, the tables that
  list every item, every function call that the workspace tracks and every value, and it is the
  only task that changes them. Any other task asks it for a change by leaving a function in its
  inbox.
- The *workers* are tasks on Julia's threads that run the project's code. Each worker writes the
  values it computes to their stores and sends the bookkeeper a short description of each.

```text
    sources, code edits, scripts, views
                    │ ask for changes
                    ▼
        ┌──────────────────────────┐   saved while it runs    ┌──────────────┐
        │      the bookkeeper      │ ───────────────────────▶ │ catalog.lmdb │
        │ the only writer of the   │                          └──────────────┘
        │ catalog                  │ ───────────────────────▶ catalog.duckdb, which
        └─────┬──────────────▲─────┘   labels, metadata,       scripts query with SQL
          jobs│              │results  states and groups
              ▼              │
        worker 1 … worker n ─┘
        run read and process, ──────▶ stores: the cache in memory,
        and write each value           DuckDBStore on disk, or a store of the project
```

For one file `a.csv`, the steps are these:

1. The source reports `a.csv`. The bookkeeper adds it to the catalog with the label that the source
   gives, so trees and tables show it at once, and adds a call of `read` for it.
2. A worker runs `read`, which gives a `RawTrace` with id `"a.csv"`. The worker writes it to the
   store of its type and tells the bookkeeper.
3. The bookkeeper records the result and looks for a method of `process` that takes a `RawTrace`.
   If there is one, it adds that call. The call runs in the background when the project marks the
   item *eager*; else it waits until something asks for the item.
4. When a script asks for `workspace["a.csv"]` or a window shows its data, the call jumps ahead of
   background work. Its result, a `CleanTrace` with the same id, becomes the latest version of
   `"a.csv"`, and the script or window gets it from its store.

The catalog (`Catalog`) keeps its tables as columns, as in a spreadsheet where each key is a row:

```text
    table          indexed by                 one entry per
    ─────          ──────────                 ─────────────
    items          id key (1, 2, …)           string id seen in this session (item, group, source item)
    computations   ComputationKey (1, 2, …)   tracked call: READ, PROCESS, GROUP, MEMBER, EVALUATE, or ASSIGNED
    edges          edge key (1, 2, …)         dependency from an input computation to a reader computation
    values         ItemKey (1, 2, …)          item returned by a pipeline call, or result of EVALUATE
```

## The engine

### Priorities

Every call has a *priority*. What a window shows or a script waits for comes first. Background work
comes after it: first the reads of source items, which all other work needs, then the `process`
calls of eager items. A call that nothing asks for does not run, and its item shows as unprocessed.

When Julia has two or more threads for project code, one worker takes only the work that windows and
scripts ask for, so a user's request starts at once, however much background work runs:

```text
  worker 1, asked-for work only        ▐ what a user selected ▌
  worker 2, any work   ▐ read ▌▐ read ▌▐ process ▌▐ process ▌▐ process ▌
  worker 3, any work   ▐ read ▌▐ long process ────────────────────▌
```

With a single worker, a request waits for the call that runs, and the bookkeeper takes back the
lower-priority calls that wait behind it. Also, when one call runs long, the bookkeeper moves the
calls queued behind it to free workers.

### Groups and members

A *group* is an item whose *members* are other items, such as a folder of files or a sample with its
measurements. Membership is a link between ids: an item can belong to several groups, and a group
lists its members whatever their place in the tree. A project can process a group in two ways:

| Method | Takes | Gives, for example |
| --- | --- | --- |
| `process(project, x)` | one item | a cleaned trace |
| `process(project, g, members)` | a group and the values of its members of one type | a fit across the members |
| `process(project, x, g)` | one member and a group that holds it | the member, calibrated with the group's fit |

The project defines only the methods it needs: the workspace adds a call wherever a method of the
project takes a value. A group call takes each member at its latest version of the type that the
method asks for, and loads the members a few at a time, so it holds in memory only what its own code
keeps.

Suppose a source lists source items `a` and `b` plus a folder `g` whose members are `a` and `b`.
The project defines `read` returning `Item` for `a` and `b` and `Group` for `g`,
`process(project, x::Item)` returning `ProcessedItem`,
`process(project, g::Group, members::AbstractVector{ProcessedItem})` returning `FitItem` with id
`"fit"`, and `process(project, x::ProcessedItem, g::Group)` returning `CalibratedItem`. When every
value is `eager`, the bookkeeper builds nine computations, each with its kind:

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

The latest version of `a` is computation 7, of `b` computation 8, of `g` computation 5, and of the
new item `fit` computation 6.

### Versions, conflicts and when a chain ends

The versions of one id form a chain, and the last one with a result is what scripts and views see.
When a `process` call gives back a value `isequal` to the one it took, the chain ends there, so a
method that takes and returns the same type runs until its result stops changing.

The items settle to the same versions whatever order the calls finish in. When two calls give
different values for one id, and neither took an earlier version of it, or when the chain of an id
splits in two, the workspace keeps both results, uses neither, and shows the conflict as an error on
both. When a later change removes one side, the other takes effect without running again.

### Staleness and changes to code and sources

Each result carries a *revision*, a hash of the code of its function and of the revisions of its
inputs. A result is current until something shows that it changed:

- When a source reports a source item with a new *fingerprint*, a token such as the size and time
  of change of a file, its `read` turns stale.
- When the code that a call reaches changes, the call turns stale. The workspace hashes all the code
  that a call reaches, including closures, globals and methods added to other packages' functions,
  and follows Revise while it is open, so an edit at the REPL or in a file applies at once. Packages
  that are not under development enter the hash through their versions.
- What depends on a stale call turns stale with it.

Each computation has a `State`:

```text
    MISSING ──┐                                  ┌──▶ COMPUTED ──┐
              ├── worker or reuse_if_unchanged! ─┤               ├──▶ STALE
    STALE ────┘                                  └──▶ ERRORED ───┘      │
      ▲                                                                 │
      └───────────── code, input, or source fingerprint ────────────────┘
                     changes (then runs or verifies again)

    REMOVED: computation left the workspace; key returns to free_computations
```

A stale call whose revision comes out the same keeps its result without running. A call that runs
and gives a result `isequal` to its last one leaves the calls that read it as they are. So saving a
file with the same numbers, or an edit that changes no result, costs only the calls that it touched.
When the workspace cannot follow some code, such as `eval` or a global that is not constant, it warns.

Before a worker runs a stale computation, the bookkeeper decides whether it has to:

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

An item's *readiness* tells scripts and views where it stands: `CURRENT`, `WORKING`, `UNPROCESSED`
(nothing asked for it), `OUTDATED` (stale, and nothing asked for it), or `FAILED`. While a later
version is missing or running, the label and metadata of an item come from its last version with a
result.

### Failures

A call fails when its function throws, or when it gives something other than items. A failed call
stays failed, with its message and stack trace, until its code, an input or its source item changes,
also across sessions. What depends on it fails with the same message, and recovers when the failed
call is repaired. A source item whose `read` failed stays in the tree, marked as failed.

## Stores, saving, and reopening

### Where state lives

| State | Where it lives | After Julia restarts |
| --- | --- | --- |
| The catalog | `catalog.lmdb` and `catalog.duckdb`, in the folder of the project | Kept; losing it costs only a rerun |
| Selections | In `catalog.lmdb` | Kept, also when the catalog is rebuilt |
| Values whose type has no store | The cache of the workspace, in memory | Lost; computed again when something asks |
| Values in a store | Where the store keeps them, such as a DuckDB file | Kept |
| Tags | `tags.txt` | Kept |
| Views and the project's settings | `databrowser.toml` | Kept |

The folder of the project is the folder of the Julia environment that was active when the project
was made.

### Stores and the cache

A project chooses a *store* for each Julia type with `storage`: a promise to keep the values of that
type. `DataBrowserCache` supplies `DuckDBStore`, which keeps values in a DuckDB file, with tables
stored by column in their own DuckDB tables. A type without a store goes to the *cache*, a
`MemoryCache` of the workspace in memory. `DataBrowserRecipes` sends what `process` gives to a
`DuckDBStore` and what `read` gives to the cache.

A value never changes once it is in a store or the cache: both keep a safe copy of what they take
and give one out, so no call and no script can change a value that another one gets.

The cache holds data only while something still has to take it, a *consumer*:

| Consumer | Until |
| --- | --- |
| A call that runs or waits to run, for the data of its inputs | It has run, or nothing asks for it |
| A view, for the items whose data it shows | It shows other items, or its last window closes |
| A script that waits for items, as in `workspace[id]` | It has them |

When the last consumer is done, the data leaves. What `read` gives leaves once each `process` that
runs has taken it, and the result of `evaluate` stays until the workspace closes. The project's
config sets how much memory the cache may use; when the consumers together need more, the cache
drops some data and the workspace makes it again when its consumer takes it. Data that left the
cache, or that a store lost, is always computed again when something needs it.

Source items are inputs too. A source that can give its source items again on request lets them
leave after their `read`. A stream that cannot needs a store for its source items, else a stale
`read` waits until the stream reports the source item again.

### Saving and reopening

The catalog exists so that a project reopens at once and reuses its work: a workspace of up to 10
million items should open in under a second, and a source item that did not change is not read
again.

The workspace saves the catalog while it runs, so a session that ends in any way, even when Julia is
killed, loses only its last few results, and they run again. Closing lets the running calls finish
and writes the last changes, so it takes the same time whatever the number of items.

The catalog holds only what the engine can compute again, and the stores keep the values. So when a
catalog cannot be read, as after an update of DataBrowser, the workspace empties it and runs every
call again. The selections are the exception, since they record what a user did.

Opening reads nothing for each item: the catalog stays in its file, and the workspace reads a part
of it the first time it needs that part. Windows show the saved items and their orders at once, and
the workspace catches up with what changed while it was closed:

```text
  open_workspace
        │
        ├─▶ saved items and orders ─────────────▶ windows show them at once
        │
        ├─▶ code that changed while closed ─────▶ its calls turn stale, and what reads them
        │
        └─▶ each source reports its source items again
               ├─ same fingerprint ─▶ the read stays current, and its values stay in their stores
               ├─ new fingerprint  ─▶ the read runs again; a result isequal to the last one
               │                      ends the chain
               └─ gone from the source ─▶ the item, its calls and its values go
```

## How scripts and clients read the workspace

### Snapshots

Scripts and windows never wait for the bookkeeper to read. After each change, the bookkeeper
publishes a *snapshot* of the items, their readiness and their errors, and any task reads the latest
snapshot at once. Tags have a snapshot of their own, which `tag!` replaces after saving `tags.txt`.

```mermaid
flowchart LR
    workers["workers:<br/>read, process, evaluate"]
    bookkeeper["bookkeeper"]
    tables["Catalog<br/>(Columns)"]
    subgraph lockfree["read with atomic loads"]
        version["items.version:<br/>published Version & Columns"]
        shared["workspace.shared:<br/>tags"]
    end
    tell["tell! task:<br/>view revisions & subscribers"]
    callers["scripts & clients"]

    bookkeeper -- "jobs" --> workers
    workers -- "outs, done" --> bookkeeper
    bookkeeper -- "writes in place" --> tables
    bookkeeper -- "publishes" --> version
    callers -- "post! / onbookkeeper<br/>(evaluate, select!, write!)" --> bookkeeper
    callers -- "tag!, untag!" --> shared
    version --> tell
    shared --> tell
    lockfree --> callers
    tell --> callers
```

### Selections and waiting for work

A script reads a workspace in two steps. `query(workspace, sql)` runs SQL on the tables of the items
in `catalog.duckdb`, which holds the labels, metadata, states, groups and tags of every item, and
waits until that file shows every change made before the call. `workspace[ids]` then gives the items
themselves, as the project made them: it asks for those not computed yet ahead of background work,
waits for them, and reads them from their stores.

```mermaid
sequenceDiagram
    participant C as script
    participant D as catalog.duckdb
    participant W as workspace
    C->>D: query(workspace, "SELECT id FROM items WHERE device = 'D2'")
    D-->>C: ids, with no data
    C->>W: workspace[ids]
    Note over W: computes the items not computed yet,<br/>reads them from their stores
    W-->>C: Vector{IVCurve}
```

A *selection* is an item too: a `Selection` of the selected ids, or a `SubItem` for an item with a
selected part, such as some rows of its table. `select!` from a script and a click in a window both
assign it, and every view that follows that selection updates. A selection follows the latest
version of the items it holds, and the workspace keeps it across sessions.
`wait_workspace_idle!` waits until no work is left.

### Computations outside the pipeline

Scripts, plots and views also run functions of their own, such as a curve fit over chosen items, with
`evaluate(workspace, Computation(f, args...))`. The workspace tracks such a call like a `process`:
it runs it ahead of background work, keeps its result until the workspace closes, and marks it stale
when `f` or an argument changes. Calling `evaluate` twice with the same `Computation` gives the same
result without running it again. The workspace can also say which calls made an item and open their
code.

### Views and the runtime interface

A *view* is a Julia struct that says what to show: which items, through its inputs, and how, through
its state, such as the sort order or the range on screen. An input either keeps a list of items or
follows the address of a value, such as the selection of a tree or the output of another view, so
views chain one after another. `visualize!` adds a view to the workspace, which keeps it in
`databrowser.toml` whether or not a window shows it ([Views](views.md)). `output(workspace, view)`
gives what the view shows, and the workspace computes it like any other call, with the priority of
what a window shows.

Every input, output and state of a view has an *address*, a path such as `view/<view id>/output`,
with a revision that grows at each change. An address continues into its value, as the path of a
file continues into its folder: `item/<item id>/data` is the data of an item. Three functions reach
them: `subscribe` follows an address, `read` gives its value or the part that a window needs, such as
the rows on screen, without waiting for an item to compute, and `write!` changes a state or a
selection.

A *data view* turns one value, such as a table or an image, into what a client draws. It follows a
selection, and the workspace gives it the data of each selected item, the part on screen and what
the user selects in it, so a project adds a way to look at its data with one type and one method of
`output`. `SmartView` is a data view that routes each value to the data view that the user chose
for its type, or to a default one.

`serve(workspace)` offers these three functions to other programs over a WebSocket, through the
*runtime interface*, a protocol of MessagePack and Arrow messages
([the runtime interface](runtime-interface.md)):

```text
    script                       workspace                    DataBrowserLive
    ──────                       ─────────                    ───────────────
    visualize!, read, ◀────────▶ views, their      ◀────────▶ windows, layout,
    write!, subscribe            outputs and       WebSocket  commands; a renderer
                                 states                       for each kind of view
                                    │
                                    ▼
                              databrowser.toml
```

`DataBrowserLive` is the desktop client: a web client in TypeScript, which `open_browser` shows in
a window of the DataBrowserLive app on macOS, Linux and Windows. Its *shell* arranges *windows*,
each showing one view, into a layout, and runs commands, key bindings and terminals. Each
*renderer* draws one kind of view. For a plot, the host builds a Makie figure and sends it as
WgpuMakie messages, which the viewer of WgpuMakie, compiled to WebAssembly, draws in the window.

## Subpackages

The [code map](codemap.md) diagrams the types of the `lib/` packages, made from the code at each
documentation build.

### DataBrowserSources

`DataBrowserSources` gives `DirectorySource`, which lists the files and subfolders of a folder,
each subfolder with its files as members, and watches the folder for changes. The ids of its source items start
with the name of the source, as `measurements/run1/a.csv`. A file's fingerprint is its path, size
and time of change.

### DataBrowserRecipes

`DataBrowserRecipes` builds a project from plain functions of `(data, metadata)`, with
`define_project`, `register_item!`, `register_collection!` and `register_csv!`, on top of the type
API. Each registration says how to detect the files it reads, how to read them, and how to process
and analyse what it reads; Recipes turns these functions into methods of `read` and `process`.
Collections, such as a wafer and its devices, become groups, and their group and member `process`
methods carry results down to the items below them.
