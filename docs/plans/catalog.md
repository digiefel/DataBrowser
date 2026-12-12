# Reopening a large workspace

A workspace of up to 10 million items should open in under 1 s, and its windows should be usable
in under 2 s. The benchmark measures both at 1 million items: `reopen_open_s` is the time until
`open_workspace` returns, and `reopen_usable_s` the time until a simulated DataBrowserLive client
has its first reads. In `bench/status.txt` they take 0.94 s and 2.45 s.
[ARCHITECTURE.md](../ARCHITECTURE.md#saving-and-reopening) describes how the catalog is saved and
reopened today, and [views.md](views.md#44-how-core-answers-a-page) how a view gets its items.

## Opening the workspace

Opening the workspace reads `catalog.lmdb` and the views that `databrowser.toml` keeps, then
restores the selections of those views and checks the code. No client takes part: a script that
calls `open_workspace` gets the same workspace. Items and values already load from `catalog.lmdb` a
page at a time, on first use, and the code check reads only the computations of the code keys
whose code changed.

Two parts of opening still grow with the number of items. `load_catalog` reads the entry of every
computation into memory, with its edges and the members of every group. The ids, labels and
metadata of the items also stay in memory once read. Both should load from `catalog.lmdb` a page at
a time, on first use, as items and values do, so that opening reads none of them.

A page that loads also stays in memory until the workspace closes, so work that goes over every
item, such as the scan for the source items that left, still holds the whole catalog in memory.
The catalog should keep a fixed number of pages: a page leaves memory once `catalog.lmdb` has every
change of its entries, and a page with changes still to write stays until the next batch. Then the
memory of a *paged* column depends only on the pages in use, and only the columns kept *in memory*
grow with the workspace.

## Opening a view

Opening, or reopening, a view does not load the whole workspace. Opening initializes the view
instances, whose windows then read only what they show at that moment. If a view is truly global
and needs an expensive initialization, that runs in the background after the first frame and
publishes progressively. The thread that answers windows never waits for this work.

The views that `databrowser.toml` keeps are already view instances of the workspace when a client
connects. The client reads the layout and the list of views, and each of its windows reads the
workspace through its view. Today the first read through `TreeView` after opening builds three
temporary tables over every item of `catalog.duckdb`;
[views.md](views.md#the-order-that-each-view-keeps) replaces them with the order that each view
instance keeps.

## Closing

Closing should take the same time whatever the number of items: nothing is saved at close beyond
the last batches of the writers. When a value is replaced, the catalog notes in the same
transaction which value its store must delete, by type and revision, and clears the note when the
store confirms; opening sends the remaining notes to the stores again. Today closing still goes
through every value to find them.

## Steps

| Step | What it does |
| --- | --- |
| 1 | Read ids, labels and metadata from disk, only for the items that a view shows. |
| 2 | Keep a fixed number of pages in memory: a page whose changes are written leaves it. |
| 3 | Load the entries of computations from `catalog.lmdb` a page at a time, on first use. |
| 4 | Read the workspace through every view with `read(workspace, view)` ([views.md](views.md#steps)). |
| 5 | Note replaced values for their stores when they are replaced, so that closing takes constant time. |

Each step ends with `bench/status.txt` measured and committed.

## Later

The catalog sits in the folder of the project's Julia environment, next to `databrowser.toml`; a
`catalog` setting in the project's section of `databrowser.toml` could name another folder. Once
the catalog has proven sturdy, the tags could move into it, and `tags.txt` would go away.

## Open questions

1. **Which writer writes `catalog.duckdb`.** Today it has its own writer, which writes at most
   every 10 s and rewrites the whole tags table on every tag change. The buffered writer of
   DataBrowserCache, which `DuckDBStore` uses for `values.duckdb`, writes every 2 s or sooner when
   a queue reaches its size limit, and makes the bookkeeper wait while a queue is full, which
   bounds its memory. Measure the cost of both at 1 million items before choosing.
2. **How opening knows that the two files agree.** Today both files save a stamp at close, so after
   any killed Julia opening writes every item of `catalog.duckdb` again. Proposal: each transaction
   of either file also writes the number of the last publish it holds, one key per transaction and
   nothing at close. Equal numbers mean the files agree; a lower number in `catalog.duckdb` means
   it lags. Opening then writes every item again, or only the items changed since that publish if
   `catalog.lmdb` keeps for each item the publish of its last change, 4 bytes per item.
