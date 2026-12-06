# The items of a view

Every workspace view gets the items it shows from Core: a table of metadata, the inbox, the failed
reads and a tree, and any view that a project or a script adds. This page says how a view asks for
them, how Core answers, and how the answers stay fast at 10 million items.

## What a view does

A view asks for one page of its items in one call, and gets back the ids on that page and the total:

```julia
total, ids = items(workspace, view.items; view.sort, view.filter, rows=1:40)
total, ids = items(workspace, view.items; group="w1", view.sort, view.filter, rows=1:40)
```

- `view.items` is the input of the view, such as `AllItems()` or the selection of another view.
- `sort` is the text of a SQL `ORDER BY` over the columns of the table `items` of
  `catalog.duckdb`: `id`, `label` and one column for each metadata key, such as
  `"pulse DESC, label"`. Any `ORDER BY` that DuckDB accepts is a valid sort. Items that tie keep the
  order in which they came to the workspace. A `sort` that DuckDB rejects throws an `ArgumentError`
  with DuckDB's message.
- `filter` keeps the items that meet its conditions (see [views.md](views.md#4-filtering-and-sorting)).
  A group that holds an item that meets them stays on the page too, so that a tree can open it.
- `group` gives the members of one group instead of the first level.
- `rows` picks the page.

The view writes no SQL other than its `sort`, opens no table and holds no transaction. Everything
else a view does with its page is its own: a tree places the members of its opened groups under
their group, and asks for each opened group with `group`; a table reads the cells of the ids on
screen.

```text
  view                         Core                                catalog.duckdb
  ─────────────────────────    ────────────────────────────────    ──────────────────────
  items(workspace, input;  ──▶ the query of the input, the     ──▶ items, states,
    sort, filter, group,       group, the filter and the sort,     members, tags
    rows)                      as SQL, with LIMIT and OFFSET
                          ◀──  total, ids of the page          ◀──
```

## What Core does

Core keeps nothing per item in memory to answer a view, and does nothing per item when a workspace
opens:

- The data is on disk, in `catalog.duckdb`, and Core reads it by query, for the rows on screen.
- DuckDB sorts and filters. The time of a page follows the size of the page and of the list it
  comes from, not a pass in Julia over every item.
- Core saves nothing at close. Whatever must be kept is written while the workspace runs, by a
  periodic task.

## How `catalog.duckdb` is written

The bookkeeper puts each changed row on the bounded write queue of DataBrowserCache, the same one
that the stores of values use (`Writer`, `RowStore` and `WideRowStore` in `cache_buffer.jl`):

```text
  bookkeeper ──▶ queue of each table ──▶ writer ──▶ catalog.duckdb
                 (items, states,          every 2 s, or when a queue
                  members, tags)          reaches its weight limit;
                                          the appender writes the rows
```

- `items` is a `WideRowStore`, which adds a column when a new metadata key appears; `states` is a
  `RowStore` keyed by id; `members` is a `RowStore` keyed by group and member, so that a changed
  membership deletes the old pair and appends the new one.
- When a queue reaches its weight limit, the bookkeeper waits for the writer. This wait is the
  memory pressure that keeps the queue bounded.
- The writer writes the batches of all the tables of the file in one transaction, so that a query
  never sees an item in `states` without its memberships.
- TODO: today both files save the stamp that keeps them in step when the workspace closes (see
  [catalog.md](catalog.md)). Under the rule that nothing is saved at close, the writers save it
  with their writes instead.

## Steps

1. Writes of `catalog.duckdb` go through the write queue, with one transaction per write.
2. `items(workspace, input; sort, filter, group, rows)` answers every view, and the views drop their
   own queries.
