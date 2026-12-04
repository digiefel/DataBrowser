# Sorting

Sorting belongs to a view: each view orders what it shows, as each window of a file manager sorts
its own folder. Two windows can show the same items in two orders, and the workspace itself has
no order.

## What a client sends

A client sorts a view by writing its state `sort`: a list of entries, each with a metadata name,
an ordering and a direction. The first entry decides, and the next one breaks its ties:

```json
"sort": [
  {"metadata": "color", "ordering": "rainbow"},
  {"metadata": "label", "ordering": "natural", "descending": true}
]
```

`label` and `id` count as metadata names. The client uses the names that it shows to the person,
and DBCore matches them to the way it stores the values.

An *ordering* is a Julia function, registered under a name. DataBrowser has a library of common
ones, such as `alphabetic`, `natural` (`run_2` before `run_10`) and `magnitude`, and a project, a
package or a script can register any other, such as one that orders colors along the rainbow or
text as Roman numerals. A client asks the workspace which orderings exist, as it asks which
metadata names exist, and offers them to the person. A new ordering needs no change to DBCore or to
any client.

DBCore orders nothing by itself, not even text: every order comes from an ordering that the sort
names. An item without the value comes after the items that have one, and items that tie on every
entry keep the order in which they came to the workspace.

## How DBCore answers a page

An ordering is written in one of two ways, as for Julia's `sort`:

- **A `by` function**, which gives each value something to compare, such as the hue of a color.
  DBCore calls it once for each item and metadata name, and keeps the results in a column of the
  table of items of `catalog.duckdb`. It calls it again only for an item whose value changed, and for
  every item when the code revision of the ordering changes. A page of the view is then one query,
  `ORDER BY` that column with a limit, whatever the number of items. For a small workspace, DuckDB
  can call the registered Julia function in the query itself, and no column is needed.
- **An `lt` function**, which tells whether one value comes before another. No query can sort by
  it, so DBCore sorts in Julia once, and saves the order with the catalog. A reopen reads the saved
  order back, and only the items that changed since are sorted into it.

The groups, filters and tags of a view apply in the same query: the members of a group are a table
of `catalog.duckdb`, and the conditions and tags become `WHERE` clauses.

## Changes

- The tree no longer sorts labels in natural order by itself: `natural` becomes an ordering of the
  library, and the default sort of a tree view names it.
- The state `sort` of a `TreeView` and a `MetadataTable`, today a list of `name => descending`,
  takes the ordering of each entry.
- Today the tree sorts each list in memory the first time a client reads it, which takes 12 s for
  a million items at the first level. With the columns and the saved orders, a reopen sorts nothing
  again (see the steps of [catalog.md](catalog.md)).
