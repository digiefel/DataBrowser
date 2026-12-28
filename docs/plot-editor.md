# Plot editor

This plan owns panel interaction and source editing.
[Graphics grammar](plans/graphics-grammar.md) owns declarations; [tabs](plans/tabs.md) owns files
and [fitting](plans/fitting.md) owns numerical fitting.

## Layout

```
┌──────────────┬────────────────────────┬───────────────┐
│ Editor       │         plot           │ Inspector     │
│ mappings     │                        │ selected      │
│ layers       │                        │ element       │
├──────────────┴────────────────────────┴───────────────┤
│ code                                                 │
└──────────────────────────────────────────────────────┘
```

Editor is the left panel; Inspector is the separate right panel. Mapping controls, layers and
available fields live in Editor. Data input and live state stay in the top bar.

Editor, Inspector and code can each be hidden independently without losing definition, selection
or zoom. Data input, live state and Export stay visible above the plot. Every visualizer offers
Export: by default a window screenshot; a visualizer can provide an appropriate export such as
CSV or a Makie figure format.

## Editing

- The source file belongs to the user. They edit real code in the panel or another editor and
  see code produced by GUI actions. A fake/read-only transcript does not meet this requirement.
- Preserve the user's text, formatting and comments. The code view overlays recognized controls,
  evaluated values, docstrings or debug markers; plain-text mode shows the source alone.
- Inline controls replace only a recognized literal value: a number, symbol or string.
- Explicit GUI actions may insert code, for example adding a layer or fit.
- Clicking a drawn element marks the source lines that set it. Edit recognized literal values
  there; unsupported expressions remain ordinary editable Julia code.

GUI editing is defined for a supported declaration grammar with named Julia extensions. It does
not promise arbitrary-function rewriting. Source identity, external-edit reconciliation, undo and
revision checks before a patch remain implementation work. An insertion action does not authorize
reformatting existing code.

## From an edit to the file

An edit in the GUI changes the plot first, and then the file that holds its code:

```
 Grafico            makes the new plot and prints its definition
        │
        ▼
 DataBrowserPlots   compares the definitions before and after the edit, to find what changed
        │
        ▼
 Julia host         finds the code of the plot, changes that part and saves the file
        │
        ▼
 client             shows the code, and sends the edits of the user
```

Grafico works with plots and their definitions, and the Julia host with files and with the code
behind each output. DataBrowserPlots connects the two, so every client edits plots in the same way.

When the user sets a color, for example, Grafico's definition of the layer changes:

```julia
visual(Lines, linewidth = 2)                  # before the edit
visual(Lines, linewidth = 2, color = :red)    # after the edit
```

The host adds the color to the code in the file, and keeps the variable and the comment there:

```julia
visual(Lines, linewidth = width)  # thin for print                  before the edit
visual(Lines, linewidth = width, color = :red)  # thin for print    after the edit
```

When the user changes the line width instead, the value in the file is the variable `width`, so
the client opens that line for the user to edit.

TODO: the host does not know which code made a plot. It can keep track of this as it runs the code,
for every kind of output, and `@plot` can add its file and line to the plot.

TODO: comparing two definitions may not always tell what changed. DataBrowserPlots can then also
use the edit itself, such as `set_visual(plot, 1, :color, :red)`.

## Inspector

The Inspector shows evaluated values of the clicked plot element: a plot primitive, axis, legend
or colorbar. Each value identifies the source line, theme or default that supplied it.

```
 Lines
 linewidth   2            line 5
 color       ■            line 2
 slope       2.48         line 4
 r2          0.981        line 4
 joinstyle   miter        theme
 ▸ more defaults
```

A source location is clickable. Values from themes/defaults are read-only for now. The Inspector
itself does not edit and does not list generated marks. Statistical results are evaluated values
alongside presentation values; “Show in a window” opens a table over groups.

Selecting code alone does not select a group or invent an evaluated Inspector value. Selection
from the code view and overriding theme/default values are still open interaction questions.

## What remains

Today the plot editor of Grafico writes the whole file of the plot again at each edit, so the
formatting and the comments of the user do not survive. [`GraficoView`](views.md) describes how a view
keeps its plot in a file. The work that remains:

1. Keep the formatting and comments of the file through an edit in the plot editor.
2. Edit the code in the code view as text.
3. The Inspector panel at the right.
4. Selecting a plot element from its code, and its code from the element.
