# The catalog

The *catalog* is the record of a workspace's work: each computation with its state and revisions,
the latest value of each item and the members of each group. When a project opens
again, the workspace reads its catalog and runs only what changed. The values themselves stay in
their stores; the catalog keeps what the workspace needs to find them and to tell whether they are
current.

Today the workspace writes its whole tables to one file, `catalog.jls`, with Julia's
`Serialization`, every few seconds. This page describes the catalog that replaces it. The roadmap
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
- The catalog sits in the project folder, next to `databrowser.toml`, and a project can choose
  another place.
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
in about 1.5 µs. So the catalog keeps two files, each written by its own thread:

```text
                                       ┌─▶ LMDB writer ───▶ catalog.lmdb     engine and tree,
                                       │                                      by number
  workers ─▶ bookkeeper ─▶ batch n ────┤
                                       └─▶ DuckDB writer ─▶ catalog.duckdb   queries over
                                                                              every item
```

The *bookkeeper* is the task that applies results to the engine's tables. After it applies a batch
of results, it hands the batch to both writers and goes on with the next one. Each writer commits
one transaction per batch.

### `catalog.lmdb`: read by number

[LMDB](http://www.lmdb.tech/doc/) is a small key-value database in one memory-mapped file. A reader
never waits for the writer. Its keys are the engine's integers:

```text
  key                   value
  computation number    its entry, about 80 bytes: state, kind, type, revision,
                        result revision, code revision, fingerprint, height, target,
                        input, argument, group, depth, origin, changes, inputs
  item number           its id, its label, its latest value
  id                    its item number
  group number          the numbers of its members
  kind and type         its code revision and the numbers of its computations
```

The writer changes each entry in place, so the file always holds the current state. Neither file
keeps an order: the order is whatever `sort!` sets, a function of the user's choice. When a group
opens, the tree computes `by` for each of its members, sorts their numbers, and keeps that order in
memory while the group stays open, 4 bytes per member. A page of the tree is then a slice of that
order, and a scrollbar knows every position. With the default order, by label, sorting took 22–39 µs
for 50 members and 54 ms for 98,000.

### What the engine keeps in memory

The engine keeps the numbers of every computation in memory: its entry in `catalog.lmdb`, about 80
bytes, or 80 MB for a million items. It loads them in the background after the first frame, which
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
- The source gives its source items again, and the workspace compares each fingerprint with the
  saved one (open question 1).

### `catalog.duckdb`: queries over every item

DuckDB keeps the facts that queries ask about: a table of items with their id, label, type, state
and error text; their metadata in columns, as `StructUtils.lower` gives them; and tables of
memberships, inputs and tags. The table of tags is a copy of `tags.txt`: each `tag!` writes
both, and an opening with a lost catalog fills it again from `tags.txt`.

Each result is written once. When a computation gives a new result, the writer appends it and
deletes the result it replaces, in the same transaction. The tables therefore hold only current
facts, so a query needs no view that picks the latest version, and nothing needs a cleanup. A query
sees one consistent state even while the writer writes.

The only periodic event is DuckDB's own checkpoint, which moves its log into the file. The writer
asks for one every 250,000 results; it takes 0.35–1.05 s on the writer's thread. It holds up
neither the engine nor the tree, since both read LMDB.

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

A kill can land between the commits of the two files, or between the catalog and a store, so the
catalog follows three rules:

1. Each batch has a number that only grows, and each file saves the number of its last batch in
   the batch's transaction. On opening, the lower of the two numbers wins: a computation whose
   result in the other file is newer turns stale and runs again. With DuckDB 5,000 or 20,000
   results ahead, the repair took 65 ms, and then both files agreed.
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
  selection, the tags, the sort order and the views.

## Steps

Each step ends with a measured change on the test project:

1. Write the catalog to the two files while the workspace runs, and open from them; delete
   `catalog.jls` and `keep_catalog!`. Measured: the bookkeeper's time in a full scan (catalog
   saves take 6 s of it today) and the time to reopen (20 s today).
2. Keep only the numbers of the computations in memory, and check the code per kind and type.
   Measured: time to the first frame and memory, at 73,000 items and on a synthetic million.

## Open questions

1. **Source items that changed while the workspace was closed.** The source gives all its source
   items again at opening, and the workspace compares each fingerprint with the saved one in the
   background. Before that pass ends, a read that must run either waits for it, or the source finds
   a source item by its id.
2. **LMDB ahead of DuckDB.** A power loss, unlike a kill, can leave LMDB ahead. The repair then
   needs a pass over the computations in LMDB, or a short list of the last batches kept in LMDB; it
   is not measured. The measurements also ran without a sync to disk at each LMDB commit, whose cost
   is not measured either.
3. **Where a project puts its catalog.** Proposal: a `catalog` setting in `databrowser.toml` that
   names a folder, by default the project folder.
4. **The top level of the tree.** The tree orders the items at the top level in the same way, and
   how long that takes for millions of items is not measured; it depends on `by`. The orders of the
   Sort menu (`SortKeys`) name only the label, the id and metadata keys, which are columns of
   `catalog.duckdb`. Proposal: let DuckDB sort by them, and compute `by` in Julia only for an order
   that a function of the user sets.
5. **Jobs with many computations.** A job holds one computation today. A job could instead hold a
   batch of computations of one function, such as 1,000 calls to `process(project, x)` for items
   of one type: the worker runs them in a typed loop, and the bookkeeper applies the batch in one
   pass. If one call throws, its computation fails and the rest of the batch goes on. Batches would
   shrink while a window or a script waits for results, so that a query with interactive priority
   never waits behind a large batch.
