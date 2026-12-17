# Selections

A *selection* is an item, like any other: the workspace stores it, gives it versions and tracks what
it depends on. A view writes only what the person selected, such as some items, some rows or a
rectangle of an image, and the workspace makes the item from it. The view then keeps only the id of
the item. With `catalog.lmdb`, `databrowser.toml` therefore holds no list of its members. Without
it, such as with `cache=false`, the file keeps what the client wrote: the ids and indices.
`databrowser.toml` never holds the data of a selection.

```text
 tree, item table                      table view                              plot
 selects a.csv and b.csv               selects rows 3:5 of a.csv, 1:2 of b.csv  none yet: Grafico adds it
        │                                        │
        ▼                                        ▼
 Selection                              Selection
 "view/tree/output/selection"           "view/table/output/selection"
   members: a.csv, b.csv                  members: view/table/output/selection/a.csv, …/b.csv
   (the items keep their own ids)               │                          │
                                                ▼                          ▼
                                        SubItem of a.csv, (3:5, :)    SubItem of b.csv, (1:2, :)
                                        data: view(data(a.csv), 3:5, :)
```

A selection is always a group, even of one item, so a view that takes a selection always takes the
members of a group. Selecting whole items gives a group of those items. Selecting parts of the data
of items gives a group of *subitems*, one for each item. As `view(A, i)` gives a `SubArray` of the
array `A`, `view(item, i)` gives a `SubItem` of `item`: an item, which holds a view of the data of
`item` and knows its parent and where it is in it. Assigned to an id, `workspace[id] = view(item, i)`,
it is an item of the workspace.

## Types

The types belong to DataBrowserAPI, since project code dispatches on them.

```julia
"""
    Selection(id, members)

The selection of a view, as a group: the items selected in a tree or a table, or the subitems
selected in the data of items. Its data is `nothing`.
"""
struct Selection <: AbstractGroup
    id::String
    members::Vector{String}
end

"""
    SubItem(id, item, indices)

An item that holds the data of `item` at `indices`, `view(data(item), indices...)`, such as some
rows of a table. `T` is the type of `item`, `I` the type of `indices` and `D` the type of the data.
"""
struct SubItem{T<:AbstractDataItem,I<:Tuple,D} <: AbstractDataItem
    id::String
    parent::String               # the id of `item`
    indices::I
    data::D
    metadata::Dict{Symbol,Any}   # the metadata of `item`
end
SubItem(id::AbstractString, item::T, indices::I) where {T,I<:Tuple} =
    SubItem{T,I,typeof(view(data(item), indices...))}(id, DataBrowserAPI.id(item), indices, view(data(item), indices...), copy(metadata(item)))
```

`indices` holds the indices as Julia takes them, one for each dimension: `(3:5, :)` for rows of a
table, `(10:50, 20:80)` for a rectangle of an image. No type of DataBrowser wraps them.

## Generic functions

No function is new. These are the methods that the types above add:

| Function | Meaning for a selection |
| --- | --- |
| `view(data, indices...)` | the data of `data` at `indices`: the data of a `SubItem` |
| `parent(sub)` | the id of the item that `sub` is a subitem of |
| `parentindices(sub)` | where `sub` is in the data of its parent, such as `(3:5, Base.OneTo(2))`; a view uses it to highlight the subitem |
| `members(selection)` | the ids of what was selected |
| `label(SubItem{T})` | `label(T)`, so a subitem counts as its parent's kind, and the plots registered for that kind draw it |

```julia
id(sub::SubItem) = sub.id
data(sub::SubItem) = sub.data
metadata(sub::SubItem) = sub.metadata
label(::Type{<:SubItem{T}}) where {T} = label(T)
Base.parent(sub::SubItem) = sub.parent
Base.parentindices(sub::SubItem) = parentindices(sub.data)
# A subitem keeps the default `groups`, none: it joins no group of its parent.

id(selection::Selection) = selection.id
members(selection::Selection) = selection.members
data(::Selection) = nothing
```

`parentindices` asks the data, not `indices`, so it gives the positions also when the indices select
by value, such as `Within` below.

## Common kinds of data

Julia and DataFrames already have the cut for these, and its result already knows where it is in
its parent, so DataBrowser adds no method:

| Data | What a view lets you select | `indices` | `view(data, indices...)` gives | `parentindices` |
| --- | --- | --- | --- | --- |
| a `DataFrame` | rows | `(3:5, :)` | `SubDataFrame` | `(3:5, Base.OneTo(2))` |
| a vector, such as a time series | elements | `(100:250,)` | `SubArray` | `(100:250,)` |
| an image: a matrix, or an array of three dimensions | a rectangle | `(10:50, 20:80)` | `SubArray` | `(10:50, 20:80)` |
| a text | characters | `(7:11,)` | `SubString` | `(7:11,)` |
| items, in a tree or an item table | items | their ids | nothing: `Selection` lists the items | — |

A view offers a selection only for data that it can show in parts: a number, for example, has none.

TODO: a table of Tables.jl that is no `DataFrame`, such as a `CSV.File` or a named tuple of columns,
has no `view` method, and DataBrowser cannot add one, since `view` and these types belong to other
packages. Its subitems fail, as for any data without a method.

## What an extension writes

An extension adds methods to the same functions, for a new kind of selection, a new kind of data,
or both.

A new kind of selection, as Grafico would add for a brush along x:

```julia
"""The rows of a table whose column `x` lies between `from` and `to`."""
struct Within
    x::Symbol
    from::Float64
    to::Float64
end
Base.view(table::AbstractDataFrame, s::Within) = view(table, s.from .<= table[!, s.x] .<= s.to, :)
```

A project with data of its own type:

```julia
struct Spectrum{V<:AbstractVector{Float64}}
    wavelength::V
    counts::V
end
Base.view(s::Spectrum, i) = Spectrum(view(s.wavelength, i), view(s.counts, i))
Base.parentindices(s::Spectrum) = parentindices(s.counts)

# A process method that takes only the subitems of a spectrum, such as a peak that a person selected:
process(project::MyProject, peak::SubItem{<:SpectrumItem}) = PeakFit(...)
```

## From the client to a Julia value

A client writes what the person selected to the output of the view. The workspace makes it a Julia
value, so that Julia chooses the method, and assigns it to the id of the selection. The
first two rows of the table below are built: `TableView` has the output `selection`, and the
client of the table view writes the rows that a person selects in a table.

| View | The client writes | The workspace makes |
| --- | --- | --- |
| tree, item table | `["a.csv", "b.csv"]` | a `Selection` with those members |
| table view, rows | `{"a.csv": [[3, 4, 5], ":"]}` | one `SubItem` for each id, at `([3, 4, 5], :)`, and the `Selection` of them |
| table view, by value | `{"a.csv": [{"type": "Grafico.Within", "x": "V", "from": 0.2, "to": 0.5}]}` | one `SubItem` for each id, at `(Within(:V, 0.2, 0.5),)` |

Each index is a list of positions, `":"` for all of them, or a value with a `type`, which names a
Julia type. The workspace builds such a value with the code that already rebuilds the views from
`databrowser.toml` (`rebuilt` in `Views.jl`), so an extension's kind of selection needs no code to
arrive from a client.

## In the engine

A script, and the workspace for a view, makes a subitem an item of the workspace by assigning it to
an id. `view(item, indices...)` gives a `SubItem` without an id yet, whose id is `""`, and the
assignment gives it its id. `delete!(workspace, id)` removes the item. Both are built:

```julia
a = workspace["a.csv"]
workspace["view/table/output/selection/a.csv"] = view(a, 3:5, :)
data(workspace["view/table/output/selection/a.csv"])          # view(data(a), 3:5, :)
workspace["view/table/output/selection/a.csv"] = view(a, 8:9, :)
delete!(workspace, "view/table/output/selection/a.csv")
```

Inside, the assignment adds the computation `Computation(SubItem, id, ⟨a.csv⟩, (3:5, :))`, as
`evaluate` makes values, with two additions: its value is an item with versions, and its argument
`⟨a.csv⟩` follows the latest version of `a.csv`, as the input of a `process` call does. Each new
computation for an id takes the place of the one before, in the same rows of the catalog, so a
session of many selections uses no more memory than one selection.

```text
 Catalog        the selection of rows 3:5 of a.csv in the view `value`
 ────────────   ───────────────────────────────────────────────────────────────────────────────
 items          S = "view/table/output/selection"        S * "/a.csv"
 computations   Computation(Selection, id, members)      Computation(SubItem, id, ⟨a.csv⟩, (3:5, :))
 edges          none                                     the latest version of a.csv ──▶ the SubItem
 values         an item, with members                    an item
 stores         none: made again from its computation    none: made again from a.csv, as the results of `view` are today
 catalog.lmdb   the database "selections": the function and its arguments, by id
```

The rest is what the engine already does for every item:

- **Versions.** When the person selects again, the arguments of the computation change, so its
  revision changes, and the item gets a new version, as a read does when its source item changes.
  The `process` calls that take the item become stale.
- **Lazy `process`.** Subitems are not eager, so a `process` method runs on a subitem only when
  something needs its result, such as a window or a script.
- **No double counting.** A subitem comes from no source item and names no group, so a group of its
  parent never counts it: a group `process` over that group takes the parent once.
- **Removal.** A subitem that is no longer selected leaves the workspace as a removed source item
  does, with the calls that took it.
- **Saving.** `catalog.lmdb` saves the computation, with `(3:5, :)` among its arguments, each value
  with the name of its type, so that `3:5` comes back as a range and an extension's index, such as
  `Within`, as itself. The data comes again from the store of `a.csv`, so nothing is stored twice.

## Where a selection is kept

Everything else in `catalog.lmdb` is what the engine computes again, but a selection is what the
person did. So the file keeps the selections in a database of their own, `selections`, with one
entry for each selection item: its id, and the function and arguments of its computation, as it
already writes those of an evaluated computation. `databrowser.toml` keeps only the id, with
the view.

The workspace empties the databases of `catalog.lmdb` in three cases today: a rebuild (`rebuild_cache!`), an
update of DataBrowser that changes the layout of their entries (`CATALOG_VERSION`), and a file
that cannot be read. None of them drops `selections`. When the workspace opens, it adds the
computation of each selection item from `selections`, as it adds the read of each source item from
the source, and the engine computes the items again from there.

`selections` has a version of its own, which changes only with the layout of its entries. A
selection is lost when that version changes, when its entry cannot be read, as when a type of its
arguments is no longer defined, or when the folder `catalog.lmdb` is deleted.

## When a view has no method, and when the parent changes

- **No `view` method** for the data and the indices: the computation of the subitem fails as any
  computation fails, and the subitem shows the error.
- **No `parentindices` method** for the data of a subitem: views that show its parent draw no
  highlight, and the subitem stays an item for every other use.
- **The parent changes:** the subitem follows it, with the same indices, as a `process` call follows
  a new version of its input. Positions select the same positions in the new data; a selection by
  value, such as `Within`, selects the same values. When the indices no longer fit, such as row 250
  of a table that now has 200 rows, the subitem fails and shows the error.

## Dragging

While the person drags, the client draws the highlight in its own window, and writes nothing. When
the mouse is released, it writes the selection once, so the item gets one new version, and the
other windows highlight it, as the next section describes.

## Highlighting the subitems of an item

Every window that shows the data of an item highlights the parts that its subitems hold, whether a
view or a script made them. The highlight comes from the values of the subitems, as any item comes
from its values: each value of a `SubItem` knows where it is in the data of its parent.

**Where a value is in its parent.** A worker describes each value that a job gives: its id, its
label, its members and its metadata. For a `SubItem`, it also calls `parent` and `parentindices`,
once, and writes the positions in each dimension as sorted ranges without repeats. A range stays one
range, and a list of positions becomes one range for each run of evenly spaced positions, so the
rows `[1, 3, 5, …, 999999]` become `1:2:999999`. A value whose `parentindices` throws is a part of
no item, and the windows draw no highlight for it.

The catalog keeps these facts with the other cells of each value, and an index of them for each
item:

| Column of the catalog | One cell for each | The cell holds |
| --- | --- | --- |
| `value_parent` | value | the number of the item that the value is a part of, or 0 |
| `value_parentindices` | value | for each dimension, the positions in the data of that item, as a vector of ranges |
| `subitems` | item | the values that are parts of the data of the item |

`subitems` follows `value_parent` as `groups` follows the memberships that values state: the
bookkeeper changes it as it writes and frees values, and when the workspace opens, it builds it
again from the values that `catalog.lmdb` saved. At each change, the bookkeeper puts a new vector in
the cell, so a window reads it without the bookkeeper, and an item without subitems holds the one
shared empty vector. A change of `subitems`, or of the `value_parentindices` of one of its values,
counts as a change of the item: the item goes to `workspace.changed`, as it does when it gets a
new value, and the next publish gives a new revision to each input that holds it.

**What a client reads.** `read` with `path=[id, "subitems"]` through an input that holds the item
gives one entry for each subitem: its `id`, and its `indices`, one vector of ranges for each
dimension. Over the runtime interface, each range is `[first, last, step]`, as in a read request:

```text
    {"op":"read","request":8,"address":"view/other/input/items","path":["a.csv","subitems"]}   ─▶
                                ◀─ {"op":"read","request":8,"kind":"subitems","revision":14,"working":false,
                                    "subitems":[{"id":"view/table/output/selection/a.csv","indices":[[[2,5,1]],[[0,2,1]]]}]}
```

The read needs no data of the item, and takes the time of the number of subitems and of their
ranges, whatever the size of the data. It also asks for the subitems whose value is stale, as after
a new version of the parent, ahead of background work. A client reads it once for each revision of
the input, builds from it a lookup of the positions of each dimension, and tints the cells on
screen that it finds there.

**The path of a change.**

```text
 window A: mouse release ── write! {"a.csv": [[3, 4, 5], ":"]} ──▶ the bookkeeper assigns the
     SubItem "view/table/output/selection/a.csv" and asks for it ahead of background work
         ──▶ a worker makes the SubItem and describes it: parent "a.csv", indices ([3:5], [1:2])
         ──▶ the bookkeeper writes the value: subitems[a.csv] gets it, a.csv goes to workspace.changed
         ──▶ publish! ──▶ tell!: each input that holds a.csv gets a new revision
         ──▶ window B reads ["a.csv", "subitems"], and tints the cells on screen
```

A script that assigns `workspace["peak"] = view(a, 2:3, :)` takes the same path from the
assignment on. A new version of `a.csv` makes the subitem stale: the read of window B asks for it,
and its new value changes `a.csv` again when its place changed. A subitem that leaves frees its
value, which leaves `subitems`.

## Views that take a selection

An input that follows a selection, such as `selection(value)`, takes the members of its group: the
selected items, or the subitems. A view can also share the selection of another view
([Selecting items](../views.md#Selecting-items)). `MakieView` looks for the plots of the kind of its items, and a
subitem has the kind of its parent, so the plot of `a.csv` draws its subitem with the selected rows.
This is built.

## Open

- Whether the tree shows selection items, and where. Today it shows no item assigned with
  `workspace[id] = ...`, and a `Selection` is in no group of its members.
- Highlighting in other windows while the person drags.
