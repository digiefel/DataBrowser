# Saving windows and views

DataBrowser cannot save a window that shows a plot that a script made with `@plot`, until the plot
editor changes that plot. Splitting the window, or closing it and undoing the close, loses such a
plot. More generally, a script and the
application both set up views and windows, and no single rule decides which of them wins. This page
describes the problem and the questions to answer before the next step of persistence is built.

## An example

A script adds a plot and places its window:

```julia
plot = @plot mapping(:data.time, :data.brightness; color = :star) begin
    visual(Scatter; markersize = 4)
end
visualize!(workspace, GraficoView(plot); id="time", label="Brightness")
write!(workspace, "layout", (; id="w-time", view="time"))
open_browser(workspace)
```

A person then works in the application. They split the window, close another one, make the markers
larger, rename the plot and rearrange the windows. They expect all of this to be there the next
time that they run the script, as they left it.

## Today

The workspace holds the views and the layout, which says where the windows go. It saves both in
`databrowser.toml`. For each view, the file keeps the type and its settings as text, numbers, lists
and tables. It keeps a named function by its name, such as `Base.sum`. A plot made by `@plot` can
hold functions without a name and data, so the file keeps it as an empty text:

```text
script ── GraficoView(plot) ──▶ workspace ──▶ databrowser.toml
                              the plot       plot = ""
```

Splitting a window, and undoing a close, also use this saved form. The application asks for the
view as the file would keep it, and sends it back to make the copy or restore the view. The plot is
lost even though Julia still has it in memory.

The plot editor, however, writes the code of each plot that it changes to a file of its own, such
as `plots/time.jl`, and the state `file` of the view keeps the path. While that state is not empty,
the view draws the plot of the file:

```text
plot editor ── each edit ──▶ plots/time.jl ◀── file = "plots/time.jl" ── databrowser.toml
```

| Action | Result |
|---|---|
| Split the window of a `@plot` plot that the editor never changed | The copy has no plot. |
| Close that window, then undo | The view comes back without its plot. |
| Reopen the project without running the script | The view comes back without its plot. |
| Split the window of a plot that has a file | Both views draw the code of the same file, and an edit in either changes both. |
| Change the plot in the editor, then reopen and run the script | The view draws the file, and the plot of the script has no effect. |
| Add a view in the application, then reopen and run the script | The view is kept, though a layout written by the script may give it no window. |
| Close a view that the script adds, then reopen and run the script | The view comes back. |
| Rename a view that the script names, then reopen and run the script | The new name is kept. |
| Move the windows, then reopen and run a script that writes `layout` | The layout of the script replaces that of the person. |

These results follow from several rules:

- **Labels:** the saved value wins over the script.
- **Layout:** the last write wins, so a script that writes `layout` wins each time it runs.
- **Views:** a view stays removed only until a script adds it again.
- **States, such as the sort order of a table:** the saved value wins, unless the script declares
  another value than before. A `@plot` plot always counts as another value after a reopen, because
  it was saved as an empty text.

## Why a larger file does not solve this

`databrowser.toml` could hold more, such as the code of each `@plot`, as the file of an edited plot
already does. However, the same plot is then in two places: the script and the file. After a change
in both, neither is clearly the right one. The code may also use variables and functions of the script, such as `width` or a local
table, which the text of the plot alone does not bring back.

Keeping removed plots in the memory of Julia would fix splitting and undo within a session, but
nothing would be saved. This is a separate, smaller step, and it can be made without choosing how to
save windows.

## What the next step has to make possible

- **Reopening:** a project comes back as the person left it, including its plots, windows and links
  between views.
- **Code and application:** whatever a person can do in one, they can do in the other. A change
  made in the application is visible as code.
- **One owner:** each setting is either in the code or in a file, so running a script never undoes a
  change made in the application. The [roadmap](../roadmap.md) already states this rule for
  project settings.
- **Optional declarations:** a script that only calls `open_browser(workspace)` still opens useful
  windows, which a person can change and keep.
- **The person's code:** DataBrowser keeps their formatting, comments and variables, as the
  [plot editor](../plot-editor.md#editing) requires.
- **No repeated effects:** opening saved windows does not run an instrument command or an export
  again.
- **No data in settings:** `databrowser.toml` never holds the data of items, nor does generated
  code.

## What the other documents say

The other documents agree that work is saved as code, but differ on the windows:

- The [vision](../vision.md) saves workflows, such as selections and plots, as Julia code. It also
  puts views and the layout in `databrowser.toml`, as today.
- [Tabs](tabs.md#declarations-and-windows) proposes that opening or changing a window in the
  application writes code in the file of its tab. Loading tab files and "Saving and undo" are open.
- The [roadmap](../roadmap.md) treats the layout of a client as separate from the code. If each
  client has its own layout, one shared `layout` in the workspace does not fit.
- The [plot editor](../plot-editor.md#from-an-edit-to-the-file) describes how an edit changes the
  source file. The host does not yet know which code made a plot, so it cannot find that code.

## Questions

1. **What is saved as code?** A view, its links and its plot describe the work. A scroll position
   does not, and may belong in a file. Which side do the label, the sort order, the expanded groups
   and the sizes of the windows belong on?
2. **Which file holds the code?** It could be the script that opens the project, a tab file, or a
   file that the application writes and the script includes. This includes a view made in a project
   that has no declarations yet.
3. **Does the code place the windows?** If it does, how do several clients with different layouts
   open the same project? If it does not, where does each client keep its layout?
4. **What code does each action write?** Splitting a window has to copy a view whose plot is a
   variable or a call. The new view could use the same plot, or get a plot of its own that can be
   edited separately. Closing a window could delete its declaration, or only hide the window.
   A view made by a loop has no declaration of its own to edit or delete.
5. **How does code run again after an edit?** A changed view has to take effect without running the
   rest of the file. Revise does not run a changed top-level call such as `visualize!` again, so
   the declaration may need another form, such as a macro.
6. **When is the code written, and how does undo work?** It could be written after each action or
   when the person saves. Undo has to cover the windows and the file together, also after a person
   or an agent changes the file elsewhere.
7. **What happens when code cannot be edited safely?** Examples are a view made by a function and a
   plot that uses a local variable. The application could show the code for the person to edit, or
   keep the change apart from it. Keeping it apart gives the setting two owners again.

Questions 1 to 3 decide the model, and the others depend on them.
