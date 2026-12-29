# Saving windows and views

DataBrowser cannot save a window that shows a plot that a script made with `@plot`, until the plot
editor changes that plot. Splitting the window, or closing it and undoing the close, loses such a
plot. More generally, a script and the application both set up views and windows. A view that a script assigns
at each start loses what the user changed in it, and if the script adds the view only once, a later change of the script has no effect. This page describes the problem and the questions to answer before the next step of persistence is built.

## An example

A script adds a plot and places its window:

```julia
plot = @plot mapping(:data.time, :data.brightness; color = binned(:star)) begin
    visual(Scatter; markersize = 4)
end
workspace.views["time"] = GraficoView(plot)
workspace["views/time/state/label"] = "Brightness"
workspace["clients/DataBrowserLive/layout"] = (; id="w-time", view="time")
open_browser(workspace)
```

The user then works in the application. They split the window, close another one, make the markers
larger, rename the plot and rearrange the windows. They expect all of this to be there the next
time that they run the script, as they left it.

## Why a larger file does not solve this

`databrowser.toml` holds the settings of a view as text, numbers, lists and tables, so it holds no
plot made by `@plot`, which can hold functions without a name and data. It could hold more, such as
the code of each `@plot`. However, the same plot is then in two places: the script and the file.
After a change in both, neither is clearly the right one. The code may also use variables and
functions of the script, such as `width` or a local table, which the text of the plot alone does not
bring back.

Keeping removed plots in the memory of Julia would fix splitting and undo within a session, but
nothing would be saved. This is a separate, smaller step, and it can be made without choosing how to
save windows.

## What the next step has to make possible

- **Reopening:** a project comes back as the user left it, including its plots, windows and links
  between views.
- **Code and application:** whatever the user can do in one, they can do in the other. A change
  made in the application is visible as code.
- **One owner:** each setting is either in the code or in a file, so running a script never undoes a
  change made in the application. The [roadmap](../roadmap.md) already states this rule for
  project settings.
- **Optional declarations:** a script that only calls `open_browser(workspace)` still opens useful
  windows, which the user can change and keep.
- **The user's code:** DataBrowser keeps their formatting, comments and variables, as the
  [plot editor](../plot-editor.md#editing) requires.
- **No repeated effects:** opening saved windows does not run an instrument command or an export
  again.
- **No data in settings:** `databrowser.toml` never holds the data of items, nor does generated
  code.

## What the other documents say

The other documents agree that work is saved as code, but differ on the windows:

- The [vision](../vision.md) saves workflows, such as selections and plots, as Julia code. It also
  puts the views and the layout of each client in `databrowser.toml`.
- [Tabs](tabs.md#declarations-and-windows) proposes that opening or changing a window in the
  application writes code in the file of its tab. Loading tab files and "Saving and undo" are open.
- The [roadmap](../roadmap.md) treats the layout of a client as separate from the code.
- The [plot editor](../plot-editor.md#from-an-edit-to-the-file) describes how an edit changes the
  source file. The host does not yet know which code made a plot, so it cannot find that code.

## Questions

1. **What is saved as code?** A view, its links and its plot describe the work. A scroll position
   does not, and may belong in a file. Which side do the label, the sort order, the expanded groups
   and the sizes of the windows belong on?
2. **Which file holds the code?** It could be the script that opens the project, a tab file, or a
   file that the application writes and the script includes. This includes a view made in a project
   that has no declarations yet.
3. **Does the code place the windows?** Each client has its own layout in `databrowser.toml`. If the
   code also places windows, for which clients does it do so?
4. **What code does each action write?** Splitting a window has to copy a view whose plot is a
   variable or a call. The new view could use the same plot, or get a plot of its own that can be
   edited separately. Closing a window could delete its declaration, or only hide the window.
   A view made by a loop has no declaration of its own to edit or delete.
5. **How does code run again after an edit?** A changed view has to take effect without running the
   rest of the file. Revise does not run a changed top-level call such as `workspace.views["time"] = …` again, so
   the declaration may need another form, such as a macro.
6. **When is the code written, and how does undo work?** It could be written after each action or
   when the user saves. Undo has to cover the windows and the file together, also after the user
   or an agent changes the file elsewhere.
7. **What happens when code cannot be edited safely?** Examples are a view made by a function and a
   plot that uses a local variable. The application could show the code for the user to edit, or
   keep the change apart from it. Keeping it apart gives the setting two owners again.

Questions 1 to 3 decide the model, and the others depend on them.
