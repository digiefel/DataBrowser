# Client API

Clients interact with a workspace through public Julia functions and, from other programs, through
the [runtime interface](../runtime-interface.md). [Architecture](../ARCHITECTURE.md) and
[Views](../views.md) cover how clients read and write today, and the [vision](../vision.md) sets
out the split into DBCore, the Julia host, and clients; the public API changes and the protocol
questions below remain open.

## Proposed changes to public functions

These changes await approval.

**What `query` cannot read yet.** A script finds items with `query(workspace, sql)`, which reads
the tables of the items in `catalog.duckdb`. These tables lack two things that a script may need: the id of the source item of
each item, and its readiness (`CURRENT`, `WORKING`, `FAILED` or `UNPROCESSED`), where the
table `states` holds the state of its latest version instead (`computed`, `errored`, `stale` or
`missing`). A script gets both for one item at a time, at the addresses `items/<item id>/source` and `items/<item id>/readiness`.

**The workspace.**

```julia
isopen(workspace)                      # today the field `workspace.closed`
close(workspace)                       # in place of `close_workspace!(workspace)`
generation(workspace)                  # public, with a docstring; today internal
```

## What clients still need

A client follows the values of views with `subscribe`, and reads the part that it shows with
`read`, so a read costs only as much as the rows on screen. Beyond these, clients need:

- **Priority for what is on screen.** A client declares which items it shows, and DBCore runs
  their work ahead of background work, as proposed in [runtime and clients](runtime-and-clients.md).
  Today only `workspace.items[ids]` and `evaluate` give work a higher priority.
- **Status details**: counts of queued jobs and pending cache writes, plus memory usage.

## Open questions

- **Conditions that are no SQL.** The states `filter` and `sort` of a view hold SQL text, which any
  client can write. How a client gives a condition that SQL cannot express, such as a Julia function of
  the metadata, and whether it runs in the client or in the Julia host, remains open.
- **Uncached reads without waiting on the bookkeeper.** How does a client read a computation's
  result when its store lacks that value? Today `computed!` asks the bookkeeper via `onbookkeeper`
  to build a `Job` from the tables, runs the function in the caller's own task, and calls
  `onbookkeeper` again to record the execution time before writing to the store. Instead, the
  caller could read its inputs from a published `Version`, or DBCore could dispatch the computation
  to a worker so views show the item as `WORKING` until it finishes.
