# Selections

A *selection* is an item, like any other: the workspace stores it, gives it versions and tracks what
it depends on. A view writes only what the person selected, such as some items, some rows or a
rectangle of an image, and the workspace makes the item from it. The output of the view then holds
only the id of the item, so `databrowser.toml` never holds its data or a list of its members.

```text
 tree, item table                      value view                              plot
 selects a.csv and b.csv               selects rows 3:5 of a.csv, 1:2 of b.csv  none yet: Grafico adds it
        │                                        │
        ▼                                        ▼
 Selection "tree/selection"             Selection "value/selection"
   members: a.csv, b.csv                  members: value/selection/a.csv, value/selection/b.csv
   (the items keep their own ids)               │                          │
                                                ▼                          ▼
                                        SubItem of a.csv, (3:5, :)    SubItem of b.csv, (1:2, :)
                                        data: view(data(a.csv), 3:5, :)
```

A selection is always a group, even of one item, so a view that takes a selection always takes the
members of a group. Selecting whole items gives a group of those items. Selecting parts of the data
of items gives a group of *subitems*, one for each item. As `view(A, i)` gives a `SubArray` of the
array `A`, `view(item, i)` gives a `SubItem` of `item`: an item with its own id, which holds a view
of the data of `item` and knows its parent and where it is in it.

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

TODO: `view(item, selection)` and `item[selection]` of `Selection.jl` make an item of the type of
`item` with `reconstruct`. A `SubItem` takes their place.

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
value, so that Julia chooses the method, and the output then holds the id of the selection.

| View | The client writes | The workspace makes |
| --- | --- | --- |
| tree, item table | `["a.csv", "b.csv"]` | a `Selection` with those members |
| value view, rows | `{"a.csv": [[3, 4, 5], ":"]}` | one `SubItem` for each id, at `([3, 4, 5], :)`, and the `Selection` of them |
| value view, by value | `{"a.csv": [{"type": "Grafico.Within", "x": "V", "from": 0.2, "to": 0.5}]}` | one `SubItem` for each id, at `(Within(:V, 0.2, 0.5),)` |

Each index is a list of positions, `":"` for all of them, or a value with a `type`, which names a
Julia type. The workspace builds such a value with the code that already rebuilds the views from
`databrowser.toml` (`rebuilt` in `Views.jl`), so an extension's kind of selection needs no code to
arrive from a client.

## In the engine

A selection item is made by a computation that `workspace[id] = computation` assigns to the item
`id`, as `evaluate` makes values, with two additions: its value is an item with versions, and an item
argument follows the latest version of its item, as the input of a `process` call does.
`delete!(workspace, id)` removes the item. Both are built:

```julia
measurement = only(materialize_items(workspace, ["a.csv"]))
workspace["value/selection/a.csv"] = Computation(SubItem, "value/selection/a.csv", measurement, ([3, 4, 5], :))
workspace["value/selection/a.csv"] = Computation(SubItem, "value/selection/a.csv", measurement, ([8, 9], :))
delete!(workspace, "value/selection/a.csv")
```

Each new computation for an id takes the place of the one before, in the same rows of the engine
tables, so a session of many selections uses no more memory than one selection. The computation
takes data items and plain values; a computation among its arguments is refused for now.

```text
 Engine table   the selection of rows 3:5 of a.csv in the view `value`
 ────────────   ───────────────────────────────────────────────────────────────────────────────
 items          "value/selection"                        "value/selection/a.csv"
 computations   Computation(Selection, id, members)      Computation(SubItem, id, ⟨a.csv⟩, (3:5, :))
 edges          none                                     the latest version of a.csv ──▶ the SubItem
 values         an item, with members                    an item
 stores         none: made again from its computation    none: made again from a.csv, as the results of `view` are today
 catalog        the database "selections": the function and its arguments, by id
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
- **Saving.** The catalog saves the computation, with `([3, 4, 5], :)` among its arguments. The data
  comes again from the store of `a.csv`, so nothing is stored twice. A range such as `3:5` is saved
  as the vector of its positions, from which the next session cannot build the range again yet: the
  selection is dropped with a warning when the workspace opens.

## Where a selection is kept

Everything else in the catalog is what the engine computes again, but a selection is what the
person did. So the catalog keeps the selections in a database of their own, `selections`, with one
entry for each selection item: its id, and the function and arguments of its computation, as the
catalog already writes those of an evaluated computation. `databrowser.toml` keeps only the id, in
the output of the view.

The catalog drops the databases of the engine in three cases today: a rebuild (`rebuild_cache!`), an
update of DataBrowser that changes the layout of their entries (`CATALOG_VERSION`), and a catalog
that cannot be read. None of them drops `selections`. When the workspace opens, it adds the
computation of each selection item from `selections`, as it adds the read of each source item from
the source, and the engine computes the items again from there.

`selections` has a version of its own, which changes only with the layout of its entries. A
selection is lost when that version changes, when its entry cannot be read, as when a type of its
arguments is no longer defined, or when the folder of the catalog is deleted.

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
other windows highlight it.

## Views that take a selection

An input linked to a selection, `Link("value", :selection)`, takes the members of its group: the
selected items, or the subitems. `PlotView` looks for the plots of the kind of its items, and a
subitem has the kind of its parent, so the plot of `a.csv` draws its subitem with the selected rows.

## Open

- Ranges among the arguments of a saved selection (see Saving above).
- The ids: `"<view>/<output>"` for a selection and `"<view>/<output>/<parent id>"` for a subitem can
  meet a project's own ids, which may hold `/` too.
- Whether the tree shows selection items, and where. Today it shows each subitem at its root.
- `Selection` is also the name of the type of Core for the items of the shared selection,
  `selection(workspace)`. The shared selection could become a `Selection` item, and the type of Core
  go.
- Highlighting in other windows while the person drags.
