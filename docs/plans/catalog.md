# The catalog

The *catalog* is the record of a workspace's work: each computation with its state and revisions,
the latest value of each item and the members of each group. It lets a project reopen at once and
run only what changed. A workspace of up to 10 million items should open in under 1 s, and its
windows should be usable in under 2 s. The benchmark measures both at 1 million items, as
`reopen_open_s` and `reopen_usable_s` in `bench/status.txt`. The roadmap item "Open a workspace with
no work per item" in [0.2.3](../roadmap.md) tracks this plan.

## The items stay in the files

The ids, labels and metadata of the items stay in memory once read: about 300 MB at 1 million
items. They should stay in `catalog.lmdb` and `catalog.duckdb`, and a window should read only those
of the items that it shows.

## A fixed number of pages in memory

The catalog reads `catalog.lmdb` a page at a time, and a page that was read stays in memory until the
workspace closes. So work that goes over every item, such as the scan for the source items that
left, still brings the whole catalog into memory. The catalog should keep a fixed number of pages: a
page leaves memory once `catalog.lmdb` holds every change of its entries, and a page with changes
still to write stays until the next batch. The memory of the catalog then follows the pages in use,
whatever the number of items.

## One writer for `catalog.duckdb`

`catalog.duckdb` has a writer task of its own. It should go through the bounded write queue of
DataBrowserCache, the one that the stores of values use, with all its tables in one transaction:

```text
  bookkeeper ──▶ queue of each table ──▶ writer ──▶ catalog.duckdb
                 (items, states,          when a queue reaches its weight
                  members, tags)          limit, or after a short wait
```

- `items` adds a column when a new metadata key appears; `states` has one row for each id;
  `members` has one row for each pair of group and member, so that a changed membership deletes the
  old pair and appends the new one.
- When a queue reaches its weight limit, the bookkeeper waits for the writer. This wait keeps the
  memory of the queue bounded.
- One transaction holds the batches of every table, so that a query never sees an item in `states`
  without its memberships.

Measure both writers at 1 million items before switching.

## Values that their stores must forget

When a result replaces another, its store must forget the old value. If Julia is killed before the
store does, the first close of the next session goes over every value to find those left behind.
Instead, the catalog should note, in the transaction that replaces a result, which value its store
must forget, by type and revision, and clear the note when the store confirms. Opening then sends
the remaining notes to the stores again, and no close goes over every value.

## The thread that answers windows

No pass of the bookkeeper should hold the interactive thread long enough to delay a window.

## Later

The catalog sits in the folder of the project's Julia environment, next to `databrowser.toml`; a
`catalog` setting in the project's section of `databrowser.toml` could name another folder. Once
the catalog has proven sturdy, the tags could move into it, and `tags.txt` would go away.

Each step ends with `bench/status.txt` measured and committed.
