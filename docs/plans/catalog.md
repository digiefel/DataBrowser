# Opening a workspace with no work per item

[Architecture](../ARCHITECTURE.md) describes the tables of a workspace and the catalog that saves
them, and the roadmap item "Open a workspace with no work per item" in [0.2.3](../roadmap.md) tracks
the work ahead. How a workspace opens with no work per item, keeps its memory bounded, and runs its
computations in batches remains open.

## Goal

- Opening a workspace takes constant time regardless of item count, doing no work per item, so the
  client displays the previous session's tree, selection, and windows at once.
- Once a computation is in memory, querying it costs no more than today: reading a column of the
  tables with no DuckDB query and no lock (plus checking whether that computation has finished
  loading while the background load runs).
- Memory stays bounded. The numeric columns fit in memory up to roughly 100 million items (and
  bounding them further waits until a project reaches a billion items); ids, labels, metadata, and
  errors stay in memory while their computations are active, and reading an evicted entry costs one
  query.
- Running project functions through the workspace costs little more than calling them in a plain
  loop: about 3 µs of the engine's own work per item, whatever the project code does.
- A failed computation remains a result like any value, turning stale when its code, an input, or
  its source item changes, including changes made while the workspace was closed.

## Today

When the workspace closes, it writes its whole tables to `catalog.jls` with Julia's
`Serialization`; the next session reads the whole file, makes every computation stale, and computes
each revision again, which costs about 6 µs per item at 40,000 items. A session that ends without
closing, as in a crash, writes no catalog, so the next session runs everything again.

One bookkeeper task applies each result, one computation at a time, and is the limit of the first
opening: at 40,000 items, a settle costs about 7.6 µs per item with 4 worker threads, and the
bookkeeper is busy the whole time.

## Proposal

Keep the whole catalog on disk while keeping compact numbers per computation in memory and bounded
caches for active computations:

```text
                          on disk                                   in memory
    per computation       computation id, depth, state, revision,   state, function, revisions,
                          revision of the result, type, error,      inputs and readers, as numbers:
                          inputs                                    ≈ 35 B
    per value             id, computation, label, type, members,    id → key: ≈ 20 B
                          metadata
    per source item       id, fingerprint, members
    per function          code revision                             code revision
    per active                                                      priority and requests; ids,
      computation                                                   labels, metadata, errors and
                                                                    values, in caches of bounded size

    ≈ 130 B per item (estimate): 130 MB at a million items, 13 GB at 100 million, 130 GB at a billion
```

On startup, opening follows this sequence:

```text
    open the file                                    nothing per item
    load the computations that the last session      a few reads
      showed: the tree, the selection, the windows     → the client shows them
    then, in the background:
      load the numbers of every computation           one scan
      compare the code revision of each function     one comparison per function
        with the saved one                             → the computations of a changed function
                                                         become stale
      walk the source and compare each fingerprint   one fingerprint per source item
        with the saved one                             → the computations of a changed source item
                                                         become stale; a new source item adds
                                                         computations; a missing one removes them
```

Any question touching a computation that has not loaded yet pulls it to the front of the background
load and waits for one read.

### Running computations in batches

A job holds one computation today. A job could instead hold a batch of computations of one function,
such as 1,000 calls to `process(project, x)` for items `x` of one type: the worker calls the function
in one loop, compiled for their types, and the bookkeeper applies the batch at once. If one function
call throws, its own computation fails while the rest of the batch continues. Batches shrink when a
window or script requests computations, so interactive work never waits behind a large batch.

## Steps

Each step ends with a measured benchmark change:

1. Cut the bookkeeper's work per result until it is no longer the limit at 4 worker threads.
   Measured: first-opening time per item against a direct loop calling the same functions.
2. Shrink the tables in memory to numeric columns, reading a computation from disk only when it
   runs. Measured: memory per item.
3. Run computations in type-uniform batches per function. Measured: first-opening time per item at
   10 threads and at 1.
4. Load the catalog in the background, prioritizing the computations shown in the previous session.
   Measured: time to first frame, which must no longer grow with item count.
5. Evict ids, labels, metadata, and errors outside active caches, reading the catalog in batches for
   the tree, status line, and full selection.
6. At a billion items, bound the numeric columns in memory too.

## Open questions

- Before the background source walk completes, the workspace holds only the id of each `read`'s
  source item; either the source supports lookup by id, or a `read` that needs to run waits for the
  walk.
- Project method definitions determine which computations exist (for example,
  `process(project, g, members)` controls group processes), so the catalog must record enough method
  information for reopening to detect added or removed methods while the workspace was closed.
- In an id-to-key table storing only hashes, two out of a billion ids collide under a 64-bit hash
  with ~3% probability; either matches must verify against the file, or the hash must be wider.
- The catalog is written only when the workspace closes, so a crash loses the whole session's
  catalog; writing it in parts while the workspace runs would keep most of it.
- Sorting top-level tree items by label when millions of items sit at the top remains open.
- Because stores write one item at a time via `write(store, key, item)`, batch writes will extend
  the store contract.
