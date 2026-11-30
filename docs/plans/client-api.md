# Client API

Clients interact with a workspace through public Julia functions and, from other programs, through
the [runtime interface](../runtime-interface.md). [Architecture](../ARCHITECTURE.md) and
[Views](../views.md) cover how clients read and write today, and the [vision](../vision.md) sets
out the split into DBCore, the Julia host, and clients; the public API changes and the protocol
questions below remain open.

## Proposed changes to public functions

These changes await approval.

**The function passed to `filter`.** `filter(f, workspace)` calls `f(id, metadata)` once per item.
Here `id` is the item's id, and `metadata` behaves like the `Dict` returned by the project's
`metadata` method for the item's latest version, so `metadata[:device]`, `get(metadata, :gap, 0)`,
and `haskey(metadata, :gap)` work as on that `Dict`. Because the workspace stores metadata in one
column per key and `metadata` reads one item's cells from those columns, `filter` allocates nothing
per item. Also, `f` never receives item data, so filtering never waits for processing, and an item
with no result yet has no metadata.

```julia
filter((id, m) -> startswith(id, "IV") && get(m, :device, nothing) == "D2", workspace)
```

Today, `f` receives a single value holding the item's id, label, groups, tags, and one field per
metadata key, so the workspace drops any metadata key named `id`, `label`, `groups`, `tags`, or
`data`.

Besides metadata, the workspace tracks the following fields per item, each with calls of its own:

| Information | What it holds | Today |
| --- | --- | --- |
| `label` | the item's label | passed to `f` by `select` |
| `type` | type of its latest version, or `Any` before it has one | `valuetype(workspace, id)`, internal |
| `readiness` | `CURRENT`, `WORKING`, `FAILED`, or `UNPROCESSED` (`Readiness` values) | `readiness(workspace, id)`, internal |
| `source` | id of its source item | `source_item_id(workspace, id)`, internal |
| `groups` | ids of the groups that hold it | passed to `f` by `select` |
| `tags` | names of its tags from shared state | `items(workspace, tag)` returns ids with a tag |

TODO: design the calls that return items by readiness, top-level items, and a group's members in
order.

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

**Items with their data.** `workspace[ids]` returns immediately without reading data; each
item's data loads only when code accesses `data(chosen)`, and only that access waits for the items.
Today `workspace[ids]` waits eagerly.

**The selection.** `select!(workspace, ids)` retains ids of items that do not exist yet, so a
selection set before a scan finishes keeps items that arrive later. Today it throws for missing ids.

**Removals.**

| Today | Replaced by |
| --- | --- |
| `query_items(workspace)` | `sort!(items(workspace))` |
| `query_items(workspace, sql)` | `filter(f, workspace)` |
| `materialize_items(workspace, ids)` | `workspace[ids]` |
| `close_workspace!` | `close` and `isopen` |
| `workspace_status(workspace)` | `status(workspace)` |
| `generation(workspace)`, internal | `generation(workspace)`, public |

With these changes, a script can tag the items of one device and read back its update at once:

```julia
workspace = open_workspace(project, source)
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
