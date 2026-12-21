# Client API

Clients interact with a workspace through public Julia functions and, from other programs, through
the [runtime interface](../runtime-interface.md). [Architecture](../ARCHITECTURE.md) and
[Views](../views.md) cover how clients read and write today, and the [vision](../vision.md) sets
out the split into DBCore, the Julia host, and clients; the public API changes and the protocol
questions below remain open.

## Proposed changes to public functions

These changes await approval.

**What `query` cannot read yet.** A script finds items with `query(workspace, sql)`, which reads
the tables of the items in `catalog.duckdb`. These tables lack two things that a script may need:
the id of the source item of each item, which the internal `source_item_id(workspace, id)` gives
today, and the readiness of each item (`CURRENT`, `WORKING`, `FAILED` or `UNPROCESSED`), where the
table `states` holds the state of its latest version instead (`computed`, `errored`, `stale` or
`missing`).

**The workspace.**

```julia
workspace.project, workspace.source    # documented, as passed to `open_workspace`
status(workspace)                      # documented fields: counts, errors, scan, cache, tags;
                                       # today `workspace_status(workspace)`
isopen(workspace)                      # today the field `workspace.closed`
close(workspace)                       # today `close_workspace!(workspace)`
wait_workspace_idle!(workspace)        # throws on timeout
generation(workspace)                  # public, with a docstring; today internal
```


**The selection.** `select!(tree, ids)` retains ids of items that do not exist yet, so a
selection set before a scan finishes keeps items that arrive later. Today it throws for missing ids.

**Removals.**

| Today | Replaced by |
| --- | --- |
| `materialize_items(workspace, ids)` | `workspace[ids]` |
| `close_workspace!` | `close` and `isopen` |
| `workspace_status(workspace)` | `status(workspace)` |
| `generation(workspace)`, internal | `generation(workspace)`, public |

With these changes, a script can tag the items of one device and read back its update at once:

```julia
workspace = open_workspace(project)
wait_workspace_idle!(workspace)
d2 = filter((id, m) -> get(m, :device, nothing) == "D2", workspace)
tag!(workspace, Tag("check"))
tag!(workspace, d2.id, "check")
@assert sort(items(workspace, Tag("check"))) == sort(d2.id)
```

## What clients still need

A client follows the values of views with `subscribe`, and reads the part that it shows with
`read`, so a read costs only as much as the rows on screen. Beyond these, clients need:

- **Priority for what is on screen.** A client declares which items it shows, and DBCore runs
  their work ahead of background work, as proposed in [runtime and clients](runtime-and-clients.md).
  Today only `workspace[ids]` and `evaluate` give work a higher priority.
- **Conditions and orders as data**, for clients in other languages that cannot send a Julia
  function.
- **Status details**: counts of queued jobs and pending cache writes, plus memory usage.

## Open questions

- **Cross-protocol conditions and orders.** Today every filter takes a Julia function, while
  the state `sort` of a tree view already expresses an order as data. Because DBCore stores only data, metadata
  conditions (comparisons and boolean combinations) could cross the protocol as small expression
  trees evaluated by DBCore on changed items, while arbitrary Julia functions passed to `select` run either in the client or in the Julia host.
- **Uncached reads without waiting on the bookkeeper.** How does a client read a computation's
  result when its store lacks that value? Today `computed!` asks the bookkeeper via `onbookkeeper`
  to build a `Job` from the tables, runs the function in the caller's own task, and calls
  `onbookkeeper` again to record the execution time before writing to the store. Instead, the
  caller could read its inputs from a published `Version`, or DBCore could dispatch the computation
  to a worker so views show the item as `WORKING` until it finishes.
