# The catalog

The *catalog* is the record of a workspace's work: each computation with its state and revisions,
the latest value of each item and the members of each group. When a project opens
again, the workspace reads its catalog and runs only what changed. The values themselves stay in
their stores; the catalog keeps what the workspace needs to find them and to tell whether they are
current.

Today the workspace saves its catalog to `catalog.lmdb` while it runs, and opening reads a part of it
only when something needs that part. It also writes the items that each publish changes to `catalog.duckdb`, which
`query_items` reads, and each view keeps its own order. The roadmap
item "Open a workspace with no work per item" in [0.2.3](../roadmap.md) tracks the work.

## What the user gets

- Opening a project reopens the views and windows of the last session, with their selections, at
  once: in under 1 s for any workspace of up to 10 million items. Opening reads only what the clients show and builds
  nothing again, so its time follows what is visible, whatever the number of items.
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

The catalog has two kinds of readers. The engine reads one computation, one edge or one page of a
group at a time, by key, thousands of times per second. Everything that the user sees is read with
queries over many items: the labels and metadata that a view shows, and the sorts, filters and
counts over them. DuckDB, a database that keeps each column of a table together, counts a million
items by type and state in about 2 ms, but reads one computation by its key in about 1.5 ms; LMDB
reads it in about 1.5 µs. So the catalog keeps two files, each written by its own task. Labels and
metadata are only in `catalog.duckdb`. States and memberships are in both, since the engine reads
them by key and queries filter on them:

| | `catalog.lmdb` | `catalog.duckdb` |
| --- | --- | --- |
| Holds | what the engine needs to schedule and run: ids and their keys, versions, computations with their states, revisions and errors, edges, groups and memberships, fingerprints, the orders of the views | what the user sees and queries: labels, metadata, the type and state of each item, members, inputs, tags |
| Read | by key, an entry or a page at a time, from the file | with SQL over every item |
| Example | the bookkeeper finds the computations that read a changed item | a view sorts its items by temperature, among those whose sample is `a` |

A view joins the two files through the ids. To sort, it sends its `ORDER BY` to `catalog.duckdb`,
which gives the ids in that order; the workspace saves the order in `catalog.lmdb`, and the view
reads its pages from there.

```text
                          ┌─▶ batch ───────────────▶ LMDB writer ───▶ catalog.lmdb     bookkeeper, tree,
                          │                                                             by key
  workers ─▶ bookkeeper ──┤
                          └─▶ labels, metadata, ───▶ DuckDB writer ─▶ catalog.duckdb   queries over
                              states that changed                                       every item
```

The *bookkeeper* is the task that applies results to the catalog in memory. After each pass, it hands
the entries that changed to the LMDB writer, as a batch. When it publishes the items for windows
and scripts, it hands the DuckDB writer the label and metadata of each new version, as the worker
gave them, and the states that changed. Neither stays in the catalog in memory. Each writer commits one transaction at a time, and goes on with
everything that came meanwhile. While work runs, both commit at most once a second. A commit
to `catalog.lmdb` waits for the disk, 10 to 30 ms on macOS, on a thread that a worker could use:
committing after every pass took 20% of the time of a scan at 1 thread. The DuckDB writer so also
writes once an item that changes after its `read` and again after its `process`. A query that
waits, and the end of the work, make the DuckDB writer write at once; the end of the work makes the
bookkeeper hand its last batch.

### `catalog.lmdb`: read by key

[LMDB](http://www.lmdb.tech/doc/) is a small key-value database in one memory-mapped file. A reader
never waits for the writer. Its keys are the keys of the tables of the catalog:

```text
  key                       value
  id key                    its id, latest value, the type of its source item,
                            fingerprint, versions, groups and memberships
  computation key           its entry, about 100 bytes: state, kind, target, input, argument,
                            group, depth, origin, height, revision, result, inputs, error
  edge key                  the computation that it reads and the one that reads it
  item key                  its id, type, members and memberships
  group and member          nothing: the pair is the membership
  group process and item    the edge that reads the item, and the revision that took it
```

Step 2 adds two keys: an id gives its id key, and a kind of computation and a type give their
code revision and the keys of their computations. The writer changes each entry in place, so the
file always holds the current state.

### What the catalog keeps in memory

The catalog keeps in memory the pages that something read since the workspace opened, each with the
entries of 4096 keys. Opening reads the pages of the computations that still have to run, and the
computations that failed. The other pages stay in the file until a window, a script or a change needs
them.

TODO(scale): a page that was read stays in memory until the workspace closes.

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

DuckDB keeps the facts that queries ask about, under a schema for each project: a
table of items with their id, label and metadata in columns, as `StructUtils.lower` gives them; a
table of their states, with the type of the value, the state of the latest version (`computed`,
`errored`, `stale` or `missing`), the error text and the kinds of the nearest groups; a table of the
members of each group, which says whether the group is one of the nearest of the member; and tables
of inputs and tags. The table of tags is a copy of `tags.txt`: the writer copies the tags each time they change, and an opening with a lost catalog
fills it again from `tags.txt`.

Each table is written when the facts it holds change, and only then:

| What happened | Table written | Its columns |
| --- | --- | --- |
| a worker gave a new version of an id | `items` | id, label, one column for each metadata name |
| the latest version of an id, or the state or error of its computation, changed | `states` | type, state, error, shelf, kind, group, groupby, group_kinds |
| the groups of an item changed | `members` | group_id, member_id, nearest |
| what the computation of an item read changed | `inputs` | id, input_id |

The label and metadata of a version so reach `catalog.duckdb` once, from the worker's result,
through the bounded write queue of DataBrowserCache, whose limit holds back the bookkeeper while
too many rows wait in memory. A state change, the most frequent change while work runs, writes one
narrow row of `states`. In each table, the writer deletes the rows of an item and appends the new
ones in one transaction. The tables therefore hold only current facts, so a query needs no view
that picks the latest version, and nothing needs a cleanup. A query sees one consistent state even
while the writer writes, and `query_items` waits until the tables show the last publish.

Windows and scripts read labels and metadata from `catalog.duckdb` too, one query for each page
that they show, so they stay in memory only while a window shows them. A workspace of 1 million
items therefore holds no column of labels or metadata in memory, which would take about 300 MB.

The only periodic event is DuckDB's own checkpoint, which moves its log into the file when the log
reaches 16 MB. It holds up neither the bookkeeper nor the tree, since both read LMDB.

#### Measurements behind this design

In an opening of 40,000 one-row items (scaling sweep of the benchmark, 4 threads, 19 December
2026), the writer of `catalog.duckdb` wrote each item 1.6 times, as a whole row with its label,
metadata, groups and inputs, built as a Julia object for each write: 40,001 rows the first time,
and 25,504 again. Of these, 22,790 differed from the row before only in the type and the state,
and 2,714 did not differ at all. The rows took 1,100 to 1,500 bytes per item, besides the metadata
columns of the catalog in memory.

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

1. The LMDB writer commits a batch only once the DuckDB writer has committed the labels, metadata
   and states of the same results. So `catalog.lmdb` never marks a result as done whose rows
   `catalog.duckdb` lacks. After a kill, `catalog.duckdb` can hold rows of results that
   `catalog.lmdb` does not know; their computations run again and write the rows again. Nothing
   has to be saved when the workspace closes.
2. When a result replaces another, the catalog notes in the same transaction which value its store
   must forget, by type and revision, and clears the note when the store confirms. On opening, the
   workspace sends the remaining notes to the stores again. This replaces the pass over every value
   that the first close after a killed session makes today.
3. When a store and the catalog disagree about one value, the engine already handles both cases. A
   value that the store has and the catalog lacks is written again under the same key when its
   computation runs again. A value that the catalog has and the store lacks is computed again when
   something needs it.

## What stays the same

The design changes where and how the workspace saves its catalog. What the catalog means stays the
same:

- An id is a string that the project chooses, and it stays the same between sessions. Inside the
  catalog each id has one integer, and strings appear only at public boundaries.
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
- `catalog.lmdb` keeps only what the engine can compute again. Values stay in their stores, and
  priorities, waits and queues are built again at each opening.
- `cache=false` writes no catalog files. `rebuild=true` starts from an empty catalog and keeps the
  selection, the tags and the views.

## Steps

The goal: a workspace of 1 million items reopens in under 1 s (`reopen_open_s` in
`bench/status.txt`), and its windows can be used in under 2 s (`reopen_usable_s`). On 6 December
2026 they took 1.39 s and 4.36 s. On 13 December 2026, `open_workspace` took 2 ms with 50,000 items and
with 400,000, and the windows could be used after 0.08 s and 0.14 s. The first page of a tree took 13 ms and 15 ms, since
it comes from the order that the session before saved. Most of what still grows is the first read of a value, whose
queries take longer the more values the store holds (0.1 s).

| Step | What it does | State |
| --- | --- | --- |
| 1 | Opening reads the items and the values of `catalog.lmdb` a page at a time, when a window or a script needs them | done |
| 2 | A view is sorted by a SQL `ORDER BY` over `catalog.duckdb` | done |
| 3 | Closing closes `catalog.duckdb`; once the work ends, DuckDB moves its log into the file | done |
| 4 | Opening checks the code of the computations by reading, from `catalog.lmdb`, only the computations whose code changed | done |
| 5 | Opening reads the computations, their edges and the members of the groups a page at a time too, and closing goes over no value | done |
| 6 | Labels and metadata go from the worker's result to `catalog.duckdb` only, through the bounded write queue of DataBrowserCache; state changes write only `states`; `catalog.lmdb` and the catalog in memory keep no labels or metadata | next |
| 7 | Each view that lists items of the workspace keeps its order in `catalog.lmdb`, and reads its pages from it | done |
| 8 | `output(workspace, view)` computes what a view shows; no view writes SQL | done |
| 9 | Windows and scripts read the labels and metadata that they show from `catalog.duckdb`, a page at a time, and the ids from `catalog.lmdb` | after 6 |
| 10 | No pass of the bookkeeper holds the interactive thread long enough to delay a window | after 9 |

Each step ends with `bench/status.txt` measured and committed.
