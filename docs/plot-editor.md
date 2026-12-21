# Plot editor

Design decisions, curated on 21 October 2026. This plan owns panel interaction and source editing.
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
- Explicit GUI actions may insert code, for example adding a layer or fit. This later decision
  supersedes the earlier blanket rule that structural changes must always be typed.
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

## What is built

The viewer of WgpuMakie has an editor panel for a figure drawn from a `@plot` plot, in its native
window and in the plot windows of DataBrowserLive, where the same egui panel runs inside the
WebAssembly viewer. In DataBrowserLive, a new `GraficoView` draws an empty plot with the editor open,
and its editor lists the paths of the selected items, such as `:chip` and `:data.V`. The view
keeps the code of the plot in a file of the project, such as `plots/grafico1.jl`, which its state
`file` names from the first edit on. Each edit writes the whole file again, so the plot stays when the selection changes
and when the project opens again. A change of the file in a text editor draws the plot again, and
the button with the name of the file shows the file in a code view, which shows the code only. A
plot is a value of type `Graphic`, and each change in the panel makes a new plot from the old one
with an editing function of Grafico, such as `set_visual(plot, 1, :color, :red)`; the figure then
draws the new plot. The code under the figure is `repr(plot)`, code that makes the plot again. Text
typed in the panel is evaluated, so the code shows its value: `6 * 4` becomes `24`. A table of data
or an anonymous function has no name in the plot, so it shows as a comment, such as
`data(#= table with columns x, y =#)`.

Keeping the formatting and comments of the file through an edit, typing in the code view, the
Inspector panel at the right, the code overlays and selection from the code are not built.
Makie's own data inspector shows the values of the plot element under the mouse as a tooltip.

The [graphics plan](plans/graphics-grammar.md#accepted-single-panel-source-form) owns the accepted
single-panel form: a shared header, one layer per statement, explicit `*` within a layer and named
results usable by dependent lines, such as `contacts = fit(resistance, (Rc=1.0, Rsh=1.0))`.
Separate-panel composition remains deferred. The HTML mockups of the panels and the prototype
`fit-capture-probe.jl` left the repository in commit `99e6737`;
`git show 00f1e65:work/gui-editing/fit-capture-probe.jl` prints the prototype.
