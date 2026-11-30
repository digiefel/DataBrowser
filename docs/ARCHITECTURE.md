# DataBrowser Architecture

The long-term direction of DataBrowser lives in `docs/vision.md`, and proposals for its next steps
live in `docs/plans/`.

## What DataBrowser does

DataBrowser is a Julia environment for scientific data. It performs the steps a scientist
otherwise runs by hand in a REPL: finding files or database records, loading them, extracting tables,
computing values, and writing figure code. You open a project, select measurements, and plot them
without reading the same source data again.

Project code describes a project as a script would: which measurements the data contains, how to
load them, and how to display them. The DataBrowser packages scan the source, maintain the cache,
and run background jobs. A workspace stays open while source items arrive or change, so its results
follow them without a reload.

A project also declares *views*, such as a tree of its items, a table and a plot. A *client*, a
program that shows views, connects to the workspace and draws them: `DataBrowserLive` is the
desktop client.

## Package map

A solid arrow from A to B means A depends on B to build, and an arrow to a box points to every
package inside it. A dotted arrow from A to B means A calls functions whose methods B defines,
without depending on B. A thick arrow joins two programs that exchange messages. The labels name
functions and types that A uses from B, and `@timed_dbg` marks code timed by
`DataBrowserProfiling`. 🦆 marks DuckDB.

```mermaid
flowchart TB
    live["<b>DataBrowserLive</b><br/>desktop client, in TypeScript and Tauri<br/>windows, commands, renderers"]
    db["<b>DataBrowser</b><br/>install target<br/>re-exports the public API<br/>serve: the runtime interface"]
    prof["<b>DataBrowserProfiling</b><br/>internal tooling"]
    grafico["<b>Grafico</b><br/>the grammar of @plot<br/>least-squares solver of fit"]

    subgraph projects["Project code"]
        recipes["<b>DataBrowserRecipes</b><br/>user-friendly register_*! API"]
        userpkg["⋯<br/>any user-authored<br/>project package"]
    end

    plots["<b>DataBrowserPlots</b><br/>plot declarations and registration<br/>PlotView"]

    subgraph engine["Engine"]
        core["<b>DataBrowserCore</b><br/>workspace, job scheduling, coordination,<br/>views and their values"]
        src["<b>DataBrowserSources</b><br/>DirectorySource, ..."]
        cache["<b>DataBrowserCache</b> 🦆<br/>Caching and persistence"]
        ann["<b>DataBrowserAnnotations</b><br/>tags, notes"]
    end

    subgraph contracts["Contracts"]
        api["<b>DataBrowserAPI</b><br/>project, source, item, group,<br/>store and view interfaces"]
    end

    live <==>|"subscribe, read, write<br/>on a Unix socket"| db
    db --> recipes
    db --> plots
    db --> engine
    db --> contracts
    plots -->|"Selection<br/>Computation<br/>evaluate"| core
    plots --> grafico
    plots --> api
    core --> src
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

## The workspace

A *workspace* is one live opening of a project. It reads one source, such as a folder of files, a
database, or an instrument, which lists *source items* such as individual files or database tables.
The project, a value of a subtype of `AbstractProject`, defines in Julia how to read each source
item and how to process the resulting items. The workspace runs those functions, stores their
results, and reruns them when the source or the code changes. You open a workspace from a script
or the REPL:

```text
                              scripts, and clients through the runtime interface
                                         │ ask for items, their results and the views
                                         ▼
    the source ── source items ──▶ the workspace, with its tables ─ reads, writes ─▶ the catalog
                                         │       ▲                                   and the stores
                          function calls │       │ results                           of the project
                                         ▼       │
                                   the project: read and process
```

`open_workspace(project, source)` opens a workspace, and `open_workspace(project, path)` creates a
`DirectorySource` for the folder at `path`. `close_workspace!` closes the workspace, and Julia
closes any workspace still open when it exits. `modify_workspace!` rebuilds an open workspace with
another source or other options, while `rebuild_cache!` empties its cache and scans the source
again; both preserve the selection and the tags.

### Items and groups

An *item* is one project value, such as one measurement: a value of a project-defined subtype of
`AbstractDataItem`, carrying an *id*, a label, data, and metadata. Its id is a string chosen by the
project that stays the same across sessions. A *group* is an item with *members*, a subtype of
`AbstractGroup` where `members(g)` returns the member ids of group `g`. When a member id names a
source item, that member stands for the items produced by reading that source item. Thus `read` on
a source item that holds other source items, such as a sample holding its measurements, can return a
project group whose members are those source items. Every read hangs from the read of the whole
source, `read(project, source, source_items)`, which takes every source item that the source lists
and by default gives one `SourceGroup` with all source items as its members; a project can also give
the groups that make the structure of the source there, before any `process` runs.

A source item can carry metadata of its own via `metadata(source_item)`, such as the file name of a
`SourceFile`. An item's own metadata holds only what `metadata(item)` returns; `DataBrowserRecipes`
copies source-item metadata into the items it creates.

The project defines these methods, described on the [API](api.md) page:

| Function call | Returns |
| --- | --- |
| `read(project, source, s)` | the item for source item `s`, or a group of the source items inside `s` |
| `process(project, x)` | an item or a vector of items made from item `x` |
| `process(project, g, members)` | items made from group `g` and the vector `members` of its member items, such as a fit across them |
| `process(project, x, g)` | items made from member `x` together with its group `g` |

None of these functions has a default: the workspace makes a call only when a project method matches
its arguments. It checks for matching methods on every returned item, so a chain ends at an item
accepted by no method. A method returning the same type it received runs again in a loop until its
result is `isequal` to its input. `DataBrowserAPI` defines `isequal` and `hash` for every
`AbstractDataItem` from its type, `data`, and `metadata` (and from `members` for a group); a
project can define its own methods for another rule, such as a tolerance. A chain fails after
`MAX_VERSIONS` (100) versions of the same id, and a call also fails if it returns the same id
twice.

The workspace keeps every function call in its tables as a *computation*, a function call before or
after it runs, with a number. The *inputs* of a computation are the earlier computations whose
results it reads. For example, suppose a source lists source items `a` and `b` plus a group
source item `g` whose members are `a` and `b`. Its project defines `read` returning `Item` for `a`
and `b` and `Group` for `g`, `process(project, x::Item)` returning `ProcessedItem`,
`process(project, g::Group, members::AbstractVector{ProcessedItem})`, and
`process(project, x::ProcessedItem, g::Group)` returning a fourth type. When every
value is `eager`, which runs every computation, the workspace holds these computations:

```text
    #    function call                      kind             inputs   returns
    1    read(project, source, a)           read                      a, an Item
    2    process(project, a)                process          1        a later version of a
    3    read(project, source, b)           read                      b, an Item
    4    process(project, b)                process          3        a later version of b
    5    read(project, source, g)           read                      g, a Group with members a and b
    6    process(project, g, [a, b])        group process    5, 2, 4  fit, a new item
    7    process(project, a, g)             member process   2, 5     a later version of a
    8    process(project, b, g)             member process   4, 5     a later version of b
    9    read(project, source, [a, b, g])   read                      the source group

    Each item has the id of its source item. [a, b] is the items of members a and b.
```

The workspace adds a `read` computation when the source lists a source item, and adds a `process`
computation once the input version it needs has a result. Each computation runs after its inputs:
computation 2 calls `process` on the item returned by computation 1. A computation that takes an
item and returns one with the same id creates a later *version* of it: computations 1, 2, and 7
produce three versions of `a`. The *depth* of a version is the number of `process` calls between it
and `read`: 0 for computation 1, 1 for computation 2, and 2 for computation 7.

The *latest version* of each item is its deepest version: here `a` from computation 7, `b` from
computation 8, `g` from computation 5, and `fit` (a new item) from computation 6. A call receives each other input at its
latest version that does not depend on the call's own result. Thus a group `process` receives, for
each member, its latest version matching the method's parameter type — here from computations 2
and 4, because computations 7 and 8 produce a different type. A member with no version of that type is omitted,
while a member that is itself a group without that type expands into the matching versions of its
own members, so a method on the top group reaches everything below it. When a member's latest
version failed, the group `process` fails with it, until the member is repaired. A member `process`
does not run on a version that a member `process` of the same group gave. By default
no value is `eager`: the workspace runs reads automatically, and runs a `process`
computation only when a script asks for its item, so computations 7 and 8 appear only after
computations 2 and 4 run. A group `process` then takes each member at the latest matching version among versions that
already have a result or are scheduled to run. When a script or a window requests a group, it also
requests the `process` of each member, and the group `process` runs once with all their results.

Results never depend on the order in which computations finish. When two computations return
versions of the same item at the same depth, or when two computations that take no earlier version
of an item both return it, neither result counts as a version and the status of the workspace shows
the conflict next to both. Once one of them stops returning that id, the other supplies its version
again without running again.
Also, a group `process` fails if it takes a member version produced by a member `process` of the
same group, because each would endlessly trigger a later version of the other (for example,
computation 6 would fail if computation 7 returned a `ProcessedItem`). The
[`Pipeline.jl`](code/lib/DataBrowserCore/src/Workspace/Pipeline.md) page covers these rules.

### Keys and revisions

The workspace gives each computation a `ComputationKey`, its number in the tables, and each value
that a computation returns an `ItemKey`, one for each computation and id, since a `process` call can
return several items. The tables keep the facts of each computation, such as its function, its
state and its inputs, and the facts of each value, such as its id, type, label and metadata, in
columns indexed by these keys, as in a spreadsheet. The workspace uses ids only where people see
them. When a value leaves, as after its source item changed, its key goes to a later value.

While the workspace runs, it saves its tables in the *catalog*, the folder `catalog.lmdb` next to
`databrowser.toml`: an [LMDB](http://www.lmdb.tech/doc/) database with one entry for each item,
each computation and each value. While work runs, the bookkeeper hands the entries that changed to
a writer task every 10 seconds, and at once when the work ends, so a session that ends in any way,
even when Julia is killed, loses only the results of its last 10 seconds. The next session of the project on the same source opens it, so
each computation and each value keeps its key, and restored items show their labels and metadata
before their data loads. The catalog holds only what the workspace can compute again: a catalog
that cannot be read, as after an update of DataBrowser, is emptied, and every computation runs
again. A computation given to `evaluate` whose function has no name in the next session, such as a
closure, is left out.

Next to it, the catalog keeps `catalog.duckdb`, a DuckDB database for queries over every item: a
table of the items, with their id, label and one column for each metadata name, and tables of
their states and errors, of the members of each group, of the inputs of each item and of the tags. A task writes
the items that changed, at most every 10 seconds while work runs and at once when a query waits, and
`query_items` reads them, as can any DuckDB tool while no
workspace has the file open. When the workspace closes, both files save the same stamp; an opening
that finds different stamps, as after a killed Julia, writes every item to `catalog.duckdb` again.

A *store* holds computed values. It keeps each call's result under its *revision*, a hash
identifying that result (see "When a computation runs"), and stores each item returned by a `read`
or `process` under its own revision: a hash of the item's id and the revision of the result of its
computation. The same revision
always stands for the same result across workspaces and sessions, so several workspaces can share a
store and a store can keep results across sessions:

```text
    part                    under                  what it holds, for computation 2: process(project, a)
    the tables, in memory   key 2                  the computation, its state, its inputs, the
                                                   computations that read it, its priority, the
                                                   revision of its result or its error
                            item key 12            the item a returned by computation 2: its id,
                                                   label, type and metadata
    the catalog, a file     the same keys          the tables, saved when the workspace closes
    store of its type       the revision of a      the item a
```

A computation evaluated by a script returns one result, stored under its result revision;
when a computation gets a result with a new revision, its previous result leaves the store.
`storage(project, T)` chooses the store for results of type `T`:

| Part | Where it lives | After Julia exits |
| --- | --- | --- |
| the catalog | a file per project in the Julia depot, written when the workspace closes; none with `open_workspace(...; cache=false)` | kept, unless `cache=false` |
| a `MemoryStore`, the default store | Julia memory | lost: computations run again when their results are needed |
| a `DuckDBStore`, the store of a `DataBrowserRecipes` project | `values.duckdb` in the active Julia environment folder, shared by its projects | kept |

A task of the workspace hands the results to their stores, so neither the bookkeeper nor a worker
waits for a store. A `DuckDBStore` keeps its changes in memory, in a queue for each table, and each
DuckDB file has one *writer*, a task that writes the queues of the file every 2 seconds, or sooner
when one is full. Each store, a `MemoryStore` as well as a `DuckDBStore`, also has a queue of the
values given to `write`, so a result is handed over without measuring or serializing it. A task of a `MemoryStore`
measures each value, so its limit of bytes may lag behind the writes by the length of the queue,
while a task of a `DuckDBStore` splits each item into its metadata and its data and adds them to
the queues of its tables. Besides,
the writer leaves each commit to DuckDB's own threads, so its Julia thread runs other tasks
meanwhile. When a
write fails, the file takes no more writes in that session, and the next session computes again
what it lacks. Closing the workspace writes what is queued and moves DuckDB's log into the file.

By default, each result type has its own `MemoryStore`. When the process holds more memory than
Julia's heap size hint, or half the machine's memory without one, the stores in memory drop their
least recently used results after a garbage collection, so computations may run again within a
session. When `storage` returns `nothing`, the
workspace stores no results of that type; when `storage` throws, it warns and falls back to a
`MemoryStore`. The workspace writes each result to its store as the project's code returned it,
and stores return copies, so a reader that changes its copy never changes the stored result. Any result a store
cannot read counts as lost, so its computation runs again. A `DuckDBStore` saves an item's data and
metadata separately and rebuilds it with `reconstruct(T, id, data, metadata)`; when `reconstruct`
returns `nothing` (as for `SourceGroup`), it stores the whole item serialized.
`view(item, selection)` and `item[selection]` also use `reconstruct` to build an item holding only
part of its data.

### When a computation runs

A computation is *missing* until it first runs, then becomes *current* with a result or *failed* with
the error thrown by its function. A failure depends on code and inputs just like a value: a failed
computation runs again only when it becomes *stale*. A computation turns stale when its function's
code changes, when an input turns stale, or when a source item it reads changes. A `read` or
`process` call fails if it returns anything other than an item or a vector of items, or if its store
refuses the metadata it returns. When a `read` fails, its values leave the workspace until a later
`read` succeeds; a failed `process` stays the latest version of its input item, and fails the
computations that take it, groups included. When a store's `write` throws, the computation fails
until the next session, which runs it again.

```text
    missing ──┐                    ┌──▶ current ──┐
              ├── a worker runs it ┤              │
    stale ────┘                    └──▶ failed ───┤
      ▲                                           │
      └── its code, an input or its source item changes

    A computation calls its function only when its revision is not the one of its last result.
```

The workspace *wants* every `read` (and every call of `process` on an `eager` value)
to run in the background. A script *requests* the computations it needs, which run ahead of wanted
ones. A computation runs only when something wants or requests it, or a computation that reads it.
One task, the *bookkeeper*, takes the missing or stale computations that are wanted or requested,
and gives each to a *worker*, a task that runs project code: one per Julia thread that runs project
code. The *revision of a result* is a hash identifying that result across sessions. Before running a
computation, the workspace computes the *revision of the computation* that its result will receive:

```text
    the revision of the computation, a hash of:
        the code revision of its function   a hash of the code reachable from the function
        the revisions of the results of its inputs
        its other arguments                 such as a source item, with its fingerprint
        its settings                        the keyword arguments of its computation
        │
        ▼
    is it the revision of its last result? ── yes ─▶ current, or failed with the same error,
        │ no                                          without calling the function
        ▼
    call the function ── throws ─▶ failed: the tables keep the error with the revision
        │ returns
        ▼
    current: the result gets the revision of the computation, or the revision of the last result
    when the two results are isequal
```

When source item `a` is saved again with identical content, computation 1 turns stale because `a`'s
*fingerprint* (a change token such as a file's size and modification time) changed. Computations 2,
6, and 7 depend on computation 1 directly or through other computations, so they turn stale too.
Computation 1 then runs and returns an item `isequal` to the previous one, keeping its earlier result
revision. Computations 2, 6, and 7 compute the same revisions they ran with last time, and turn
current without calling their functions — only `read` ran. An edit to a function that still returns
`isequal` results ends the same way.

When a workspace reopens, each computation of the catalog computes its revision in the same way. Any
computation whose revision is the one that the catalog saved becomes current or failed without
running: it reads its result from its store when needed, or runs again if the store lost the result
(as a `MemoryStore` does when Julia exits). A `read` whose source item kept its fingerprint becomes
current without calling `read`. To run failed computations again without changing code or data,
open the workspace with `rebuild=true`, which deletes the catalog so every computation calls its
function again.

The tables also keep each computation's *item revision*: the combined code revision of `label`,
`id`, `members`, and `metadata` for the item types returned by that computation. When only the item
revision changed (for example, after editing a `label` method), the computation reads its items from
their stores without calling `read` or `process`, and recomputes their labels, ids, members, and
metadata; any computation whose store lost an item calls its function.

While a workspace is open, a background task checks 50 times a second for saved edits noticed by
Revise and updates the project's code revisions. The workspace tracks code only in `Main` and in
packages added with `Pkg.develop`; for other packages, only the Julia version and Manifest enter the
revision. It warns about code it cannot track, such as values modified in place. If a computation
turns stale while its function is running, the workspace lets that call finish, keeps its result as
stale, and runs the computation once more.

These pages of `DataBrowserCore` explain the details:

| Page | What it explains |
| --- | --- |
| [`Engine.jl`](code/lib/DataBrowserCore/src/Workspace/Engine.md) | the bookkeeper and the workers, their queues, and how a result is applied |
| [`Tables.jl`](code/lib/DataBrowserCore/src/Workspace/Tables.md) | the tables of computations and values, their columns, and the keys |
| [`Pipeline.jl`](code/lib/DataBrowserCore/src/Workspace/Pipeline.md) | the calls of `read` and `process`, item versions, groups and members, and when calls are added |
| [`Evaluate.jl`](code/lib/DataBrowserCore/src/Workspace/Evaluate.md) | how computations run, result revisions, stores, and code changes |
| [`Catalog.jl`](code/lib/DataBrowserCore/src/Workspace/Catalog.md) | the catalog, which saves the tables while the workspace runs, for the next session, and the tables of the items for queries |
| [`CodeRevisions.jl`](code/lib/DataBrowserCore/src/CodeRevisions.md) | function code revisions: what Revise tracks and what it misses |

### How scripts read the workspace

Workers execute project code without any lock, and never read or change the tables: each has two
queues of fixed size that need no lock, one for the jobs that the bookkeeper gives it and one for
the results it gives back. The bookkeeper is the only task that changes the tables. Another task
changes them by giving the bookkeeper a function to run between two of its passes, as `evaluate`
does to add its computation. Scripts read two things without waiting for the bookkeeper:

- The *table `items`*, with one entry per item (including groups): its id, label, type, readiness,
  groups, metadata, and where its latest version lives. The bookkeeper writes its columns in place,
  and *publishes* a version of it whenever items change — at once when no work remains, and
  otherwise at most every 0.05 s.
- The *shared state*: the workspace selection and tags. `select!`, `tag!` and `untag!` replace it
  whole, one update at a time. Before
  installing the new state, `tag!` saves tags to `tags.txt` in the active Julia environment folder
  with one section per project. Every script sees the same shared state.

```mermaid
flowchart LR
    workers["the workers:<br/>read and process"]
    bookkeeper["the bookkeeper"]
    tables["the tables"]
    subgraph published["read without a lock"]
        table["the table items,<br/>and its published version"]
        shared["the shared state:<br/>selection, tags"]
    end
    clients["scripts"]
    bookkeeper -- "jobs" --> workers
    workers -- "results" --> bookkeeper
    bookkeeper -- "writes" --> tables
    bookkeeper -- "writes, publishes" --> table
    clients -- "evaluate: a function<br/>for the bookkeeper" --> bookkeeper
    clients -- "select!, tag!:<br/>replace it" --> shared
    published -- "read" --> clients
```

Each time the workspace publishes `items` or the shared state, it advances a counter called its
*generation*. `select(workspace, f)` returns the items passing filter function `f`, such as items with a tag.
Another background task maintains each filter's answer: it runs `f` only on items that changed
since its last pass, and stamps the answer with the generation it
reflects. `select(workspace, f)` returns an answer only once it reaches at least the latest
generation at call time, so a script always sees its own updates right away:

```mermaid
sequenceDiagram
    participant C as a script
    participant S as the shared state
    participant A as the answers of select
    C->>S: tag!(workspace, ids, "check")
    Note over S: replaced whole,<br/>generation 413
    S-->>C: tag! returns
    C->>A: select(workspace, x -> "check" in x.tags)
    Note over A: the answer for generation 413,<br/>from the items whose tags changed
    A-->>C: the items with the tag
```

The workspace keeps a filter answer until 10 s after the last call with `f`. An answer holds its
items in the order in which they came to the workspace. The workspace has no order of its own:
each view orders what it shows, as the state `sort` of a `TreeView` and `sortBy` of a `TableView`
do.

A `Selection` is a Tables.jl table with columns `id`, `label`, `groups`, and `tags`, plus one
column per metadata key. Accessing `selection.data` reads item data only on demand, and property
access follows paths into that data: `selection.data.V` selects column `V` of a table or field `V`
of other data. `unnest(device = selection.device, V = selection.data.V)` combines values from
several items into one table, repeating each single-item value across every row of that item's data.
`selection(workspace)` returns the shared selection set by `select!(workspace, ids)`.

`select(workspace, ids)`, `evaluate`, and `wait_workspace_idle!` wait for work. The first two
schedule the requested items or computation ahead of background work and wait for their results,
while `wait_workspace_idle!` waits until no scan and no job remain. Each call waits in its own task
for a table version showing what it requested, so multiple callers can wait concurrently.

Also, `modify_workspace!` replaces the tables and the `items` table together so a reader never sees
one out of sync with the other.

When a script fetches a result whose store no longer holds it, the script's own task computes it
again: it asks the bookkeeper for the computation and its inputs, then runs the function. A
`MemoryStore` loses every result when Julia exits.
Four other kinds of results never enter a store: `nothing`; a `Selection`, which queries the
workspace whenever read; the part of an item given by `view(item, selection)`, such as some rows of
a table; and
one item extracted from another computation's result (such as an item from a `process` call
returning a vector), which the store of that computation already holds.

| Page | What it explains |
| --- | --- |
| [`Items.jl`](code/lib/DataBrowserCore/src/Workspace/Items.md) | the table `items`, its published versions, the task answering `select(workspace, f)`, and reads by id |
| [`Selection.jl`](code/lib/DataBrowserCore/src/Workspace/Selection.md) | `select`, the `Selection` it returns, and reading item data |
| [`Operations.jl`](code/lib/DataBrowserCore/src/Workspace/Operations.md) | opening, rebuilding, and closing a workspace, `select!`, and shared state |

### Views

A *view* is a declaration of something that a client can show, such as a table of the selected
items. It is a struct, a subtype of `AbstractView`, whose fields are its *inputs*, the lists of
items that it shows; its *outputs*, the values that it writes, such as the ids of the items that a
person selects in it; and its *state*, such as how far a table is scrolled.
`visualize!(workspace, view; id)` adds a view to the workspace, which holds it whether or not a
client shows it. The [Views](views.md) page explains how to declare and use views.

Each input, output and state is a value with an *address*, a string such as
`view/table/input/rows`, and a *revision*, a number that increases each time the value changes.
Three functions read and write these values: `subscribe` calls a function at each new revision of
an address, `read` gives a part of a value as a table, such as the rows that fit on a screen, and
`write!` gives an output or a state a new value. An input takes its items from the selection of
the workspace (`LiveSelection`), from a list of ids (`FixedItems`), from every item (`AllItems`),
or from an output of another view (`Link`). A background task gives an input a new revision when
it holds other items, or when one of its items gets a new result, label, tags or metadata. The
work of this task follows the number of items that changed, and a read takes the time of the rows
that it returns.

`serve(workspace)` of `DataBrowser` offers the same three operations to other programs on a
Unix domain socket. This protocol is the *runtime interface*, and it is all that a client uses of the
workspace:

```text
    project script                the workspace                 serve                  DataBrowserLive
    ──────────────                ─────────────                 ─────                  ───────────────
    visualize!(workspace, view) ▶ the views, with the value ◀─▶ the runtime      ◀───▶ the shell: windows, layout,
    subscribe, read, write!   ◀─▶ and the revision of each      interface, on          commands, key bindings
                                  input, output and state       a Unix socket          the renderers: table,
                                       │                                               tree, plot
                                       ▼
                                  databrowser.toml
```

`DataBrowserLive` is the desktop client, written in TypeScript and run by Tauri. Its *shell* is
the fixed part of the client: *windows*, each a part of the screen that shows one view, a tiling
*layout* that divides the screen among them, commands and key bindings. A *renderer* draws one
kind of view, and the client has renderers for the table, the tree and the plot. The client keeps
its layout in the workspace, at the address `layout`. The host gives
each plot window a figure, and sends it as the messages of WgpuMakie. The plot renderer draws them
with the viewer of WgpuMakie, compiled to WebAssembly.

The workspace keeps the views, the values written to them and the layout in `databrowser.toml`,
next to `tags.txt`, so a workspace that opens again has the same views with the same values.

| Page | What it explains |
| --- | --- |
| [Views](views.md) | declaring views, their inputs, links, addresses, and `subscribe`, `read` and `write!` |
| [The runtime interface](runtime-interface.md) | the messages between a client and the host, and how to write a renderer |
| [`view_contract.jl`](code/lib/DataBrowserAPI/src/view_contract.md) | the types that declare a view |
| [`Views.jl`](code/lib/DataBrowserCore/src/Workspace/Views.md) | how the workspace keeps views, gives revisions and calls subscribers |
| [`Tree.jl`](code/lib/DataBrowserCore/src/Workspace/Tree.md) | the lines of a tree view |
| [`RuntimeInterface.jl`](code/src/RuntimeInterface.md) | `serve` and the messages that it answers |

<!-- TODO: move the sections below into the code that they describe (Items.jl, Calls.jl). -->

### Other computations

Scripts also compute results outside any project `process` method because a user picks
their inputs directly, such as the items in a plot fit. `evaluate(workspace, c)` runs a computation
`c = Computation(f, args...; settings...)`: the workspace adds it to its tables, runs it ahead of
background work, waits for its result, and keeps it until the workspace closes. In subsequent
sessions, the same computation keeps its key and loads its result from its store if kept. Any workspace item passed among `args` refers to its latest version, so the next `evaluate`
reruns after that item changes.

`computation(workspace, id)` returns the computation for an item's latest version, and `inputs(c)`
returns the computations among `c`'s arguments without loading results or running project code.
`last_execution(workspace, c)` returns the duration and end time of the run that produced `c`'s
current result in this session (or `nothing` if restored from the catalog), while `cache_info` reports
whether the store keeps its result and its byte size. Calling `evaluate(c)` without a workspace
calls `f` directly.

## Subpackages

The [code map](codemap.md) diagrams the types of every package in boxes by file and package, with
arrows showing supertypes and field types. It is generated from the codebase on each documentation
build, and every type links directly to its source.

### DataBrowserSources

`DataBrowserSources` provides `DirectorySource`, which lists files in a folder as `SourceFile`s and
subfolders as `SourceDirectory`s while watching the folder for changes. A `SourceDirectory` holds
members so a project's `read` can return a group for it, and a file's `FileFingerprint` (its path,
size, and modification time) serves as its fingerprint. `DataBrowserSources` adds methods to
`DataBrowserAPI` functions such as `id` and `label` on `SourceFile`, allowing `DataBrowserCache`
and `DataBrowserPlots` to call them through `DataBrowserAPI` without depending on
`DataBrowserSources`.

### DataBrowserRecipes

`DataBrowserRecipes` defines a project using callbacks instead of custom types: `define_project`,
`register_item!`, `register_collection!`, and `register_csv!` supply the project's `read` and
`process` methods. `project_name` names its cache folder and its `tags.txt` section, defaulting to
the project type name.
