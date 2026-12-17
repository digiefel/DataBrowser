# Selections

What a view selects is an item: a `Selection` of the selected items, or of one `SubItem` for each
item with a selected part. [ARCHITECTURE](../ARCHITECTURE.md#Selections-and-waiting-for-work)
says how the workspace keeps them, and the docstrings of `Selection`, `view(item, indices...)`,
`write!` and `read` give the details. Three questions are still open.

1. **Whether the tree shows selection items, and where.** Today the tree shows no item assigned
   with `workspace[id] = ...`, and a `Selection` is in no group of its members.
2. **Highlighting in other windows while the person drags.** Today only the window under the mouse
   marks the rows during a drag, and the other windows highlight the subitem after the release.
3. **Subitems of Tables.jl tables that are no `DataFrame`.** A `CSV.File` or a named tuple of
   columns has no `view` method, and DataBrowser cannot add one, since `view` and these types
   belong to other packages. Their subitems fail, as for any data without a method.
