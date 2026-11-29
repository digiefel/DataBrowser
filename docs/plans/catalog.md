# The catalog

The *catalog* is the record of a workspace's work: each computation with its state and revisions,
the latest value of each item and the members of each group. When a project opens
again, the workspace reads its catalog and runs only what changed. The values themselves stay in
their stores; the catalog keeps what the workspace needs to find them and to tell whether they are
current.

Today the workspace saves its tables to `catalog.lmdb` while it runs, and opening reads all of
them into memory. It also writes the items that each publish changes to `catalog.duckdb`, which
`query_items` reads. This page describes the rest of the catalog: an engine that keeps only the
numbers of its computations in memory, and the order of each view. The roadmap
item "Open a workspace with no work per item" in [0.2.3](../roadmap.md) tracks the work.

## What the user gets

- Opening a project shows the last session's tree, selection and windows at once. Opening reads
  only what the clients show, so its time follows what is visible, whatever the number of items.
- Reopening reuses work: an unchanged source item is not read again, and its items are not
  processed again, as long as their stores keep their values.
- The workspace saves each change as it happens. Any exit, even a killed Julia, loses only the
  results of the last fraction of a second, and they run again.
- After a reopen, the workspace knows which results are stale, also when code or source items
  changed while it was closed. A failed computation stays failed, with its message, until its code
  or an input changes.
- Anyone can query the catalog from the REPL, or open it with any DuckDB tool: the ids, labels,
  metadata, tags, memberships, inputs, states and errors of the items.
- `tags.txt` keeps the tags, and the catalog keeps a copy of them for queries, so that losing the
  catalog never loses what the user wrote. Once the catalog has proven sturdy, the tags move into
  it and `tags.txt` goes away.
- The catalog sits in the folder of the project's Julia environment, next to `databrowser.toml`. A
  `catalog` setting in the project's section of `databrowser.toml` can name another folder.
- Saving the catalog costs the workers nothing: two writer threads save it while the workers
  compute, as fast as the workers give results.
- Losing the catalog costs only a rerun. Until the first release, the workspace deletes a catalog
  in an older format and runs everything again.
- Closing takes constant time.

## Two files, one for each kind of reader

The catalog has two kinds of readers. The engine and the tree read one computation, one item or
one page of a group at a time, by number, thousands of times per second. Queries from the REPL or a
query form read over every item: counts, filters, means of metadata. DuckDB counts a million items
by type and state in about 2 ms, but reads one computation by number in about 1.5 ms; LMDB reads it
in about 1.5 µs. So the catalog keeps two files, each written by its own task:

```text
                          ┌─▶ batch ───────────────▶ LMDB writer ───▶ catalog.lmdb     engine and tree,
                          │                                                             by number
  workers ─▶ bookkeeper ──┤
                          └─▶ publish: the items ──▶ DuckDB writer ─▶ catalog.duckdb   queries over
                              that changed                                              every item
```

The *bookkeeper* is the task that applies results to the engine's tables. After each pass, it hands
the entries that changed to the LMDB writer, as a batch. When it publishes the items for windows
and scripts, it hands the items that changed to the DuckDB writer, which writes their rows: a row
gathers the entries of an item, of its latest version and of its value, and the publish already
lists the items whose rows changed. Each writer commits one transaction at a time, and goes on with
everything that came meanwhile. While work runs, both commit at most once every 10 seconds. A commit
to `catalog.lmdb` waits for the disk, 10 to 30 ms on macOS, on a thread that a worker could use:
committing after every pass took 20% of the time of a scan at 1 thread. The DuckDB writer so also
writes once an item that changes after its `read` and again after its `process`. A query that
waits, and the end of the work, make the DuckDB writer write at once; the end of the work makes the
bookkeeper hand its last batch.

### `catalog.lmdb`: read by number

[LMDB](http://www.lmdb.tech/doc/) is a small key-value database in one memory-mapped file. A reader
never waits for the writer. Its keys are the engine's integers:

```text
  key                       value
  item number               its id, label, latest value, the type of its source item,
                            fingerprint, versions, groups and memberships
  computation number        its entry, about 100 bytes: state, kind, target, input, argument,
                            group, depth, origin, height, revision, result, inputs, error
  edge number               the computation that it reads and the one that reads it
  value number              its id, type, label, members, memberships and metadata
  group and member          nothing: the pair is the membership
  group process and item    the edge that reads the item, and the revision that took it
```

Step 2 adds two keys: an id gives its item number, and a kind of computation and a type give their
code revision and the numbers of their computations. The writer changes each entry in place, so the
file always holds the current state.

Neither file keeps an order. An order belongs to the view that shows the items, as each window of a
file manager sorts its own folder, and the cost of an order follows the group that the view shows,
whatever the size of the workspace.

### The order of a view

Today `sort!(workspace; by, lt, rev)` sets one order for the whole workspace: the order of every
answer of `select`, and of the tree. To keep it, the answers of `select` keep the place of every
item in that order. A `TableView` already has an order of its own instead, in two fields of its
state: `sortBy` names a column, and `descending` gives the direction.

The tree takes the same two fields, and `sort!(workspace)`, the order of the workspace and
`SortKeys` go away:

```julia
# The order of each view is part of its state, as for a table.
visualize!(workspace, TreeView(; sortBy = "gap", descending = true); id = "tree")
write!(workspace, "view/tree/state/sortBy", "label")    # what the Sort menu writes

# A query orders its own answer, as any Julia vector.
s = select(workspace, x -> x.gap > 1)
s[sortperm(s.gap; rev = true)]
```

- `sortBy` names a column, with the names that the table uses: `"label"`, `"id"` or a metadata key.
  A new tree sorts by `"label"`, with the numbers in labels by their value: `a2` before `a10`.
- An order by a computation of the user's own is a metadata key that `process` gives, and then a
  column like any other. So the state of a view stays data, which `databrowser.toml` saves.
- A page of a group is one query of `catalog.duckdb`, `ORDER BY` the column with a limit.
  TODO: check that DuckDB can order labels with their numbers by value; if not, the table of items
  keeps a key for that order next to each label.
- `select` gives its answer in the order of the ids.

### What the engine keeps in memory

The engine keeps the numbers of every computation in memory: its entry in `catalog.lmdb`, about 100
bytes, or 100 MB for a million items. It loads them in the background after the first frame, which
took 0.75–1.0 s at a million items through LMDB.jl. The ids, labels and metadata stay in the files,
and the tree reads those of the items it shows.

TODO(scale): near 100 million items, 8 GB of numbers is too much, and the engine would read entries
from `catalog.lmdb` when needed. That pays only if a direct read of the mapped file costs about as
much as a read from memory, which is not measured.

### Opening

Opening reads `catalog.lmdb` and the entries that the clients show, and the clients draw. What grows
with the number of items runs afterwards, in the background, and only turns results stale:

- The workspace computes again the code revision of each kind of computation and type of value,
  such as `process` on values of one type, and compares it with the saved one. A project has a few
  dozen of them. When one changed, its key in `catalog.lmdb` lists its computations, which turn
  stale, and their readers follow.
- The source gives its source items again, and the workspace compares the fingerprint of each one
  with the saved one: a changed fingerprint turns the read stale. The catalog saves the first 8
  bytes of the SHA-1 of its `repr`, which are the same in every session. A read that must run for
  another reason, such as a changed `read` method, runs when the source gives its source item.

### `catalog.duckdb`: queries over every item

DuckDB keeps the facts that queries ask about, under a schema for each project and source: a
table of items with their id, label and metadata in columns, as `StructUtils.lower` gives them; a
table of their states, with the type of the value, the state of the latest version (`computed`,
`errored`, `stale` or `missing`) and the error text; and tables of members, inputs and tags. The table of tags is a copy of
`tags.txt`: the writer copies the tags each time they change, and an opening with a lost catalog
fills it again from `tags.txt`.

Each row is written once for each change that the writer sees. When an item changes, the writer appends its rows and
deletes the rows they replace, in the same transaction. The tables therefore hold only current
facts, so a query needs no view that picks the latest version, and nothing needs a cleanup. A query
sees one consistent state even while the writer writes, and `query_items` waits until the tables
show the last publish.

The only periodic event is DuckDB's own checkpoint, which moves its log into the file when the log
reaches 16 MB. It holds up neither the engine nor the tree, since both read LMDB.

TODO(catalog): opening makes every computation stale, and each one becomes computed again without
running, so the writer writes every row again at each opening. Step 2 removes that.

### Measured speeds

On a synthetic catalog, with 4 Julia threads and 4 DuckDB threads:

```text
                                              73,000 items    1,000,000 items
  write one result to both files              5.6 µs          6.6–12 µs
  read one computation, LMDB                  1.3–1.5 µs      2.0–2.2 µs
  read a page of 100 members of a group       4–5 µs          4–5 µs
  read one item with all its metadata, DuckDB 0.6 ms          0.9 ms
  count items by type and state, DuckDB       0.3–0.5 ms      1.5–1.7 ms
  open LMDB                                   0.25–1.6 ms
  size of catalog.duckdb                      27 MB           329 MB
```

## Keeping the files and the stores in step

A kill or a power loss can land between the commits of the two files, or between the catalog and a
store. The user never has to repair anything: the catalog follows three rules, so that such an exit
costs at most a rerun of the results it lost, and a catalog that fails to open is deleted and built
again, which costs a full rerun. The rules:

1. When the workspace closes, both files save the same random stamp after their last writes, and
   opening deletes the stamp of `catalog.duckdb`. When opening finds different stamps, as after a
   killed Julia, `catalog.duckdb` may lag `catalog.lmdb`, and the writer writes every item again.
2. When a result replaces another, the catalog notes in the same transaction which value its store
   must forget, by type and revision, and clears the note when the store confirms. On opening, the
   workspace sends the remaining notes to the stores again. This replaces the pass over every value
   that closing makes today.
3. When a store and the catalog disagree about one value, the engine already handles both cases. A
   value that the store has and the catalog lacks is written again under the same key when its
   computation runs again. A value that the catalog has and the store lacks is computed again when
   something needs it.

## What stays the same

The design changes where and how the catalog saves the engine's tables. What the engine means by
them stays the same:

- An id is a string that the project chooses, and it stays the same between sessions. Inside the
  engine each id has one integer, and strings appear only at public boundaries.
- Each version of an id has its own item key, and a computation is the identity of a call.
- Equal values that several calls give with one id are one shared value, and the outcome never
  depends on the order in which jobs finish.
- A group is an item. Membership is stated from both sides, counted for each pair of member and
  group, and forms a graph in which cycles are allowed. What a call reads and what a group holds
  stay two relations.
- A computation's revision combines its code revision and its inputs' revisions. A computation
  whose revision did not change becomes current without a job, and a group's revision follows a
  changed member in constant time.
- A result `isequal` to the previous one leaves its readers unchanged.
- A job's revision is written only when the job ends.
- Each computation sits higher than its inputs, so two computations that read each other stop the
  bookkeeper with an error.
- Code that changed while the workspace was closed makes its results stale, and so do methods
  added or removed.
- A failure is a result: it is saved, it propagates downstream, and it turns stale like any result.
- Julia's `hash` is never a content hash, and the workspace compares a hash saved in the catalog
  only with hashes of the same session.
- The catalog keeps only what the engine can compute again. Values stay in their stores, and
  priorities, waits and queues are built again at each opening.
- `cache=false` writes no catalog. `rebuild=true` starts from an empty catalog and keeps the
  selection, the tags and the views.

## Steps

Each step ends with a measured change on the test project:

1. Save in `catalog.lmdb` only the facts, which nothing else gives, and build the rest at opening.
   Today it saves about 49 columns and 15 dictionaries of the engine, linked lists, heights and
   counts included. TODO(fields): list the facts first. Measured: the size of the file and the time
   of opening on the test project.
2. Keep only the numbers of the computations in memory, and check the code per kind and type.
   Measured: time to the first frame and memory, at 73,000 items and on a synthetic million, and
   the time of a page of a group of a million members in a view's order.
3. Move the order into the views, as described above, and delete `sort!(workspace)`. Measured: the
   time of `select` on the test project, which no longer keeps the place of every item.
