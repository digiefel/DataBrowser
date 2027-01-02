# DataBrowserLive

DataBrowserLive is the desktop client of DataBrowser. It has two parts:

```text
lib/DataBrowserLive/
├── Project.toml, src/   the desktop app: a Julia program, compiled with juliac, that opens the
│                        windows and runs the terminals
├── NativeWebViews/      the package that opens a window with the system's web view
├── TerminalServer/      the package that runs the processes of the terminals and keeps their screens
└── web/                 the web client: the HTML, TypeScript and CSS that each window loads and
                         shows, with the views of the workspace, the terminals and the plot windows
```

The web client connects to a running Julia host through the runtime interface and keeps no data of
its own. The design is in
[the embeddable visualization plan](../../docs/plans/DataBrowser%20embeddable%20visualization%20plan.md).

## Parts

| File | What it holds |
| --- | --- |
| `web/src/main.ts` | The shell: the tiling layout, windows, and the commands that change them |
| `web/src/layout.ts` | The layout as a value: a tree of splits |
| `web/src/phone.ts`, `web/src/phone.css` | What the web client does differently on a phone: screens to swipe through, the menu of a window, and sizes for a finger |
| `web/src/pair.ts` | The button that pairs a device, such as a phone, and its panel with the QR code |
| `web/src/commands.ts` | Commands, the keys that run them, and the command palette |
| `web/src/settings.ts` | The settings screen, with a line for each setting of the project and each module that the host lists |
| `web/src/theme.ts` | Shows the chosen theme and color scheme, and has the commands that choose them |
| `web/src/appearance.css`, `web/themes/` | The themes: the fonts, corners, shadows and spaces, and which color goes where |
| `web/src/colors.css`, `web/colors/` | The color schemes |
| `web/src/controls.css` | The controls that every view uses: a toolbar, and the fields, buttons, menus and chips in it |
| `web/src/picker.ts` | The picker: a list that filters as the user types |
| `web/src/runtime.ts` | The workspace as renderers use it: `subscribe`, `read`, `write`, `request` and `open`, over a WebSocket to the Julia host, and the addresses under `terminal/` over a WebSocket to the desktop app |
| `web/src/renderer.ts` | The renderers of this client, one for each kind of view |
| `web/src/mods.ts` | The mods: renderers in the folder `mods` of the project and in Julia packages, loaded while the app runs, and the bridge of a mod that is an HTML page in a frame |
| `web/src/metadata.ts` | The renderer of the kind `metadata`: the metadata of the items as one table |
| `web/src/table.ts` | What every table draws with: its cells, its header and its rows |
| `web/src/plot.ts` | The renderer of the kind `plot`: it draws a plot and its plot editor from the messages of the host, with the web viewer of WgpuMakie, in `lib/WgpuMakie/web` |
| `web/src/code.ts` | The renderer of the kind `code`: the code of a file of the project, with the number of each line, again each time the file changes, and the button that chooses the file |
| `web/src/data.ts` | The renderer of the kind `data`, for every data view: one section for each item, which shows the output of the data view that shows its data, the button of a `SmartView` that chooses another data view for a type of value, and the list of displays, one for each data view |
| `web/src/rows.ts` | The rows that the user selects in a table of data, and the cells that subitems hold |
| `web/src/grid.ts`, `web/src/image.ts`, `web/src/text.ts`, `web/src/page.ts`, `web/src/structure.ts` | One display each, for the data views `TableView`, `ImageView`, `TextView`, `PageView` and `StructureView`: a table or a grid, an image, text, an HTML page, and the fields of a structure |
| `web/src/terminal.ts` | The renderer of the kind `terminal`: it starts the process, draws what the process prints, and sends it the keys |
| `web/src/ghostty.ts` | The terminal emulator: the program that turns the bytes printed by a process into a screen of cells with colors. It is libghostty-vt, the emulator of the terminal Ghostty, compiled to WebAssembly |
| `web/fetch-ghostty-vt.mjs` | Downloads `web/src/ghostty-vt.wasm`, the release 1.0.1 of libghostty-vt, at `npm install`, and checks its SHA-256 |
| `src/DataBrowserLive.jl` | The desktop app DataBrowserLive, written in Julia and compiled with `juliac --trim`: it opens the windows, each with the system's web view (package `NativeWebViews`), and runs the processes of the terminals and keeps their screens (package `TerminalServer`) |
| `web/test/` | Checks of the web client against the Julia host |
| `test/` | Tests of the desktop app |

## Windows

The shell is a tiling window system: windows divide the screen, and each window shows a view of the
workspace, a terminal or a REPL, under a title bar with its label and kind. A view whose kind has
no renderer shows the name of its kind.

A view lives as long as a window shows it. A split gives the new window a copy of the view, with
its settings, such as the chosen plot, the hidden columns and the sort, and from then on the
settings of the two views change separately. When items can be selected in the view, the copy
shares its selection, so the other windows follow a click in either. When parts of data can be
selected, such as rows of a table, nothing is selected in the copy at first.

A new view that you pick with Alt+O shows the items selected in the window that you used last, and
in a new tree or metadata table, you select the same items as there.

Closing the last window of a view removes the view from the workspace, for every client, and undo brings back the window and the view as they were. To show
one view in two windows, mirror the window:

```text
 split (Alt+V)                              mirror (command palette)
 ┌───────────┐      ┌─────┬─────┐           ┌───────────┐      ┌─────┬─────┐
 │ plot      │ ───▶ │plot │plot6│           │ plot      │ ───▶ │plot │plot │
 │           │      │     │     │           │           │      │     │     │
 └───────────┘      └─────┴─────┘           └───────────┘      └─────┴─────┘
                    two views                                  one view
```

Every view of the workspace has a window. A view that a script adds while the
client runs gets a window, which takes half of the largest window and leaves the focus where it
was, and the windows of a view that a script removes close.

Cmd+Z undoes the last change of the windows: a split, a close, a choice in the view picker, a
mirror, a move, a swap or a moved border; Cmd+Shift+Z redoes it. On Linux and Windows, the keys
are Ctrl+Z and Ctrl+Shift+Z. The client keeps the changes in memory until it closes. A terminal or
a REPL that undo brings back starts again, without its old output, since closing its last window
stopped it.

The workspace stores the layout with the settings of this client, at the address
`clients/DataBrowserLive/layout`, so the arrangement survives a restart, and every DataBrowserLive
connected to the workspace shows the same one. Another client keeps a layout of its own. The value
of the layout is a tree, or `null` for a screen without windows. A window is `{ id, view }`, where `view` is the id of the view it shows,
and the first window of a view has the id `w-<view>`. A *split* divides its area between two
layouts: `second` is to the right of `first`, or below it, and `ratio` is the share of `first`.

```json
{ "split": "right", "ratio": 0.4,
  "first": { "id": "w-t1", "view": "t1" },
  "second": { "split": "down", "ratio": 0.5,
    "first": { "id": "w-p1", "view": "p1" },
    "second": { "id": "3f9a12c0", "view": "t1" } } }
```

## Commands and keys

A *command* is a named function. Keys, the command palette and the buttons of the shell all run
commands by name. The command palette lists every command with its key, filters the list as you
type, and runs the chosen command with Enter. A project can add commands of its own, and you can
change every key: see [Choose the keys](#choose-the-keys) and
[Add a command](#add-a-command). The table gives the default keys. Alt is the Option key on a Mac,
and Cmd the Command key.

| Key | Command | What it does |
| --- | --- | --- |
| `Alt+P` | `palette.open` | Open the command palette |
| `Alt+O` | `window.open-view` | Pick what the focused window shows in place of its view: under "Running", a terminal or REPL that runs; under "New", a new terminal or REPL, or a kind, such as `plot`, for a new view of that kind, for each kind that a view type of the host declares and that this client has a renderer for. A kind with several view types is one line with ›: Enter on it lists its view types, with the kind in the text field, and Backspace goes back. Typed text lists them too, after their kind. The old view goes, as with `window.close` |
| `Alt+V` | `window.split-right` | Split the focused window; the new window is on the right, with a copy of the view, or a new terminal or REPL |
| `Alt+S` | `window.split-down` | Split the focused window; the new window is below |
| | `window.mirror` | Show the view of the focused window in a second window, on the right |
| `Alt+Q` | `window.close` | Close the focused window, and remove its view unless another window shows it |
| `Cmd+Z` | `window.undo` | Undo the last change of the windows; `Ctrl+Z` on Linux and Windows |
| `Cmd+Shift+Z` | `window.redo` | Redo the change that undo took back last; `Ctrl+Shift+Z` on Linux and Windows |
| `Alt+N` | `window.rename` | Rename what the focused window shows: a view, for every client, or a terminal or a REPL; an empty label gives back the automatic one. A double click on a title bar does the same |
| `Alt+Z` | `window.zoom` | Zoom the focused window to the whole screen, and back |
| `Alt+H` `J` `K` `L` | `window.focus-left`, `-down`, `-up`, `-right` | Move the focus to the window on that side |
| `Alt+Shift+H` `J` `K` `L` | `window.swap-left`, `-down`, `-up`, `-right` | Swap the focused window with the window on that side |
| `Ctrl+Alt+H` `J` `K` `L` | `window.resize-left`, `-down`, `-up`, `-right` | Move the nearest border of the focused window |
| `Alt+T` | `terminal.new` | Open a new terminal in a window below the focused one |
| `Alt+R` | `repl.new` | Open a new REPL of the workspace in a window below the focused one |
| `Alt+C` | `metadata.columns` | Pick a column of the metadata table in the focused window, to hide it or show it again |
| `Cmd+,` | `settings.open` | Open the settings screen, or close it; `Ctrl+,` on Linux and Windows |
| | `keys.change` | Choose the keys of a command |

The arrow keys work in place of `H`, `J`, `K` and `L`.

With the mouse: click a window to focus it, use the buttons of its title bar to split, zoom or
close it, click its label to pick what it shows, and drag a border to resize. The status bar opens
the command palette. A screen without windows shows one button, `Open view`, which opens the view
picker.

Drag a title bar to move its window. While you drag, a tinted preview shows where the window
lands, and the drop decides it:

- near an edge of another window, the window takes that half of it;
- in the middle of another window, the two windows swap places;
- within 24 pixels of an edge of the screen, the window takes that half of the whole screen.

```
 ┌───────────────── screen ─────────────────┐
 │ ░░░░░░░░░░░ top half of the screen ░░░░░ │
 │ ░ ┌────────── another window ─────────┐ ░│
 │ ░ │ ╲             up              ╱   │ ░│
 │ ░ │   ╲  ┌───────────────────┐  ╱     │ ░│
 │ ░ │left  │ middle: swap      │  right │ ░│
 │ ░ │   ╱  └───────────────────┘  ╲     │ ░│
 │ ░ │ ╱            down             ╲   │ ░│
 │ ░ └───────────────────────────────────┘ ░│
 │ ░░░░░░░░░░ bottom half of the screen ░░░ │
 └──────────────────────────────────────────┘
```

The other side of the split that held the window takes its old place. Escape, or a drop anywhere
else, leaves the window where it was. A window cannot be dragged while a window is zoomed, nor when
it is the only window.

On the left, the status bar shows what the workspace does: `Finding` while the source
lists its source items, `Reading` and `Processing` with the items done and in all, then `Errors`
or `Ready`. A click there opens the status window, which shows:

- the activity: the source items found, read and processed, with a bar and the items per second
  of the last 5 seconds;
- one line for each type of value: the reads and the calls of `process` done and in all, the
  failures, and the mean time of a job;
- the host: the workers that have a job, and the memory in use in the Julia heap;
- the errors, one line each, with the item, `read` or `process`, and the first line of the
  message. A click on a line, or Enter, selects the item. The right arrow shows the whole
  message, and the field at the top filters the lines.

When the status bar shows `Errors`, a click opens the window at its errors. Escape closes it.

When Julia does not answer, for example because the phone changed to another network, the status bar shows
`No answer from Julia` and the windows fade until the web client has connected again. The title bar of a
window shows the error when its view failed to draw. A plot shows a spinner while Julia makes its next figure.

When you select another item, its plot does not appear at once: the lines and the axes of the plot before move to their new places in
0.25 seconds. To change this time, change the setting `plot_transition_s` of the project. With 0, each plot appears at once. The workspace saves the setting in `databrowser.toml`:

```julia
workspace.config.plot_transition_s = 0
```

A plot also appears at once if it has other axes than the plot before, if you go through the items faster than the transition takes, or if
your system is set to reduce motion.

In a tree, the button Group by opens a menu with a line for each kind of the groups of the
workspace, and a click on a line checks or unchecks it. A group of a checked kind holds its members
under it, and the items in no such group show at the first level. A group of an unchecked kind
shows as a line like any other item, with nothing under it; with no kind checked, the tree is a
flat list of every item. The project chooses the kinds checked at first, and the workspace keeps
the choice as the state `groupby` of the view.

In a metadata table: click a row to select it, click with Cmd or Ctrl to add a row to the selection or
remove it, click with Shift to select every row from the last one clicked, and press Up or Down to
move the selection. Click a header to sort the rows by its column, again to reverse the order, and
a third time to remove the sort. Drag a header to move its column, and drag the right border of a
header to change the width of its column. The workspace keeps the widths, the order, the hidden
columns and the sort, as the state of the view.

In a data view, such as a `TableView` or a `SmartView`, on the table that an item holds: click a row to select it, drag across rows to select them,
click with Shift to select every row from the last one clicked, and click with Cmd or Ctrl to add
rows to the selection or remove one. Cmd-A or Ctrl-A selects every row of every table of the view,
and Escape or a click beside the rows clears the selection. The view writes the selection
once, when you release the mouse. A data view that follows the selection then shows the selected
rows, and every window that shows the data of the item as a table tints them.

A `SmartView` shows each value through a data view: as a table, an image, text, an HTML page or a
list of fields. The button at the right of the title of an item shows which one, and a click on it
opens the list of the data views that can show the value. The choice then applies to every value of
that type in the view, and "Automatic" takes it back. If a value cannot show in the chosen way, the
view shows the error, and the button still changes the choice.

### Change the settings

Cmd+, or Ctrl+, opens the settings screen, and so does "Settings" in the command palette. On a phone,
it is in the menu of a window. The screen shows:

- each setting of the project, such as the most memory that the cache takes, with what it does. A click on an
  explanation that goes on shows the rest;
- each module that you can switch off, such as the color picker of the code view;
- the button that changes the keys.

A change counts at once. If the workspace refuses a value, the screen says why, and Escape gives the
last value back. "Reset" shows beside a setting that differs from the code of the project, and
brings back the value that the code gives. The windows stay usable while the screen is open.

The screen lists what the workspace holds, so a new setting or module shows without a change of the client:
see `ProjectConfig` in [the API](../../docs/api.md#Project-config).

### Choose the keys

Run "Change keys" from the command palette or from the settings, pick a command, press the keys that should run it, and
press Enter. The new keys take the place of the ones that the command had, and the panel lists the
other commands that lose their keys. If you press several keys one after the other, they become a
*chord*, a sequence of keys that runs one command, such as Ctrl+K and then G. If you press Enter
without any other key, the command has no key any more.

The workspace saves your keys in `databrowser.toml`, with the other settings of DataBrowserLive in
this project. The file holds only what differs from the table above. For example, for a project
named `wafers`:

```toml
[wafers.clients.DataBrowserLive.keys]
"Alt+G" = "tag-good"           # Alt+G runs the command "tag-good" of the project
"Ctrl+K Z" = "window.zoom"     # Ctrl+K, then Z, zooms the window
"Alt+Z" = ""                   # Alt+Z runs nothing
```

You can also edit the file while the project is closed. While it is open, a script changes the keys,
and the windows follow at once. The dictionary replaces the whole table of the file:

```julia
workspace["clients/DataBrowserLive/keys"] = Dict("Alt+G" => "tag-good", "Alt+Z" => "")
```

A key is written as its modifiers, `Ctrl`, `Alt`, `Cmd` and `Shift`, and then its place on a US
keyboard, such as `G`, `5`, `F2`, `Left`, `Space` or `/`. `Mod` stands for Cmd on a Mac and for Ctrl
on Linux and Windows, so one file works on all of them.

While a chord waits for its next key, the status bar shows the keys pressed so far, and Escape or a
click ends the chord. A key that starts a chord only starts it: with `Alt+Z R` in the table, Alt+Z
alone runs nothing.

A terminal takes every key without Alt or Cmd, and a text field every key without Alt. So a key that
should also work there needs Alt.

### Add a command

A command of the project is a Julia function that gets the workspace and the view in the focused
window. When that window shows a terminal or a REPL, the view is `nothing`. This command tags the
items that are selected in the view:

```julia
using DataBrowser
using DataBrowser: Tag, members, selection

function tag_good(workspace, view)
    haskey(workspace.tags, "good") || (workspace.tags["good"] = Tag("good"))
    workspace["tags/good/items"] = union(workspace["tags/good/items"], members(selection(view)))
end
register_command!(project, "tag-good"; title="Tag as good", run=tag_good)
```

The command palette then lists "Tag as good", and a key can run it by its name, `tag-good`. A project
made with types gives its commands with a method of `DataBrowserAPI.commands`. If you edit the
function while the project is open, the next press of the key runs the new code.

The function runs in the Julia process of the workspace, and DataBrowserLive stays usable
meanwhile. The status bar shows the title until the function returns, or the error if it fails; the
Julia REPL also shows the stack trace. From Julia, `workspace.commands` lists the commands of the
project, and `run_command(workspace, "tag-good"; view)` runs one.

## Run

`open_browser(workspace)` in Julia opens the client. Pkg installs the client with DataBrowser, as an
artifact that the workflow `.github/workflows/build.yml` builds for macOS on Apple silicon, for
Linux and for Windows, each time the version in `Project.toml` is raised. The example of the repository opens it:

```bash
julia --project=examples --threads=auto examples/transistors/transistors.jl    # from the repository
```

The artifact holds the desktop app in `bin` and the web client in `page`. To work on either, build
them from your checkout with `sh scripts/build.sh` in the repository, as
[the development setup](../../docs/development.md) shows; `open_browser` then uses that build.
The web viewer of WgpuMakie, which draws the plots, comes from `lib/WgpuMakie/web`, so the viewer
and the Julia host read the same messages.

Two processes take part when `open_browser(workspace)` runs:

```text
   Julia process (the host)                         desktop app DataBrowserLive
   ┌──────────────────────────┐   starts as a child ┌──────────────────────────────┐
   │ workspaces, project code │ ──────────────────▶ │ windows: one web view each   │
   │ serve(workspace):        │   window.open       │ terminals: shells on PTYs    │
   │   WebSocket on 127.0.0.1 │                     │ WebSocket on 127.0.0.1       │
   └────────────▲─────────────┘                     └──────────────▲───────────────┘
                │ views                                            │ terminal/…
                └──────────── web client (shell, renderers) ───────┘
```

The first `open_browser` of a Julia process starts its desktop app, and every later window of that
Julia process, for the same project or another, opens in the same desktop app. Another Julia process
starts a desktop app of its own, so two Julia processes, or two versions of DataBrowser, share
nothing. The address of each WebSocket holds a random token that its process makes at start, and
each process refuses a client whose address lacks it, so other programs of the computer cannot use
the workspace or the terminals. The windows belong to the Julia process that opened them: when it ends, its windows close.
After the last window closes, the desktop app ends, and the shells of its terminals with it. Each
terminal keeps a snapshot of its screen and scrollback in a folder of the first Julia depot, under
`databrowser/terminals`. In the next session the terminal shows its old screen, with a button that
starts a new shell below it. Errors of the desktop app go to the standard error
of Julia. When the desktop app has no display, as on a server, it opens no window and serves the
terminals alone.

A window that shows a terminal starts from a snapshot of the screen and the scrollback, up to 16
MiB, which the desktop app keeps, then reads the bytes that the process prints. In a terminal, a key
with Alt or Cmd runs its command, and every other key goes to the process. For example, Ctrl+Z goes
to the process, also on Linux and Windows, where it is the key for undo in the other windows.
Cmd+Delete deletes to the start of the line.

Drag across a terminal or a REPL to select text, double-click to select a word, and triple-click to
select a line. Cmd+C copies the selected text, and Cmd+V pastes.

`terminal.new` opens a new terminal, which runs the shell of the user in the folder of the
workspace. Closing the last window of a terminal stops it, and a shell that exits, as after Ctrl+D,
closes the windows that show it. When the desktop app ends, the layout keeps the windows of its
terminals, and in the next session each shows its old screen with the button "Restart shell". The layout names
the window of a terminal `terminal/<id>`.

`repl.new` opens a new REPL of the workspace: the Julia REPL, which the Julia host runs in the
process of the workspace, on a terminal of the desktop app. Its window is a terminal window, named
`repl/<id>` in the layout, and closing its last window stops the REPL. Every REPL has the same
variables, and each one shows only what the code typed in it prints. When Julia starts again, the
window shows the old screen, with a new REPL below it.

When `open_browser` runs in a Julia REPL in a terminal, that REPL is the terminal `terminal/main`,
which "Open view" lists as `main REPL`. The terminal and the windows show the same text, and both
take keys. Ctrl+D in a window of the main REPL closes that window, and the REPL keeps running in its
terminal.

Ctrl+C stops what the REPL runs. The main REPL stops any code, as Julia does in a terminal. Each
further REPL evaluates on a thread of its own, so the REPLs run side by side. Code there stops when it
waits, as in `sleep` or `readline`, or when it prints. Code that does neither runs to its end, such as a
long computation or a loop that reads files, and so does a command of the package mode. Julia has no reliable
way to stop running code yet, so Ctrl+C can also fail now and then.

## Test

From `lib/DataBrowserLive`:

```bash
npm --prefix web test                             # the shell, the renderers and the mods
node web/test/check-terminal.mjs pictures         # the terminal alone, with pictures in the folder `pictures`
PICTURES=pictures node web/test/check-tree.mjs sort    # the steps of the tree whose name contains "sort", with a picture of each that fails
julia --project=TerminalServer/test -e 'using Pkg; Pkg.instantiate()'    # once
julia --project=TerminalServer/test test/runtests.jl      # the windows of the desktop app; under xvfb-run on Linux without a display
```

The checks start the Julia host `web/test/host.jl` on a temporary folder. `npm test` checks
the types, then drives the web client in headless Chromium. `web/test/check-host.mjs` checks the shell, the
tree, the table, the plot and the value. Six checks press the keys and the mouse of each action, on the
host `web/test/features.jl`: `web/test/check-windows.mjs` for the commands of the windows, `web/test/check-size.mjs` for
a plot in windows of two sizes,
`web/test/check-tree.mjs` for the tree, the metadata table and the status, `web/test/check-phone.mjs` for the web client on a phone,
`web/test/check-pair.mjs` for the button that pairs a device, and `web/test/check-data.mjs` for the
data views, the plots, the plot editor and the REPL. On the same host, `web/test/check-connection.mjs` silences the
connection to Julia and takes the graphics card away, and checks that the windows recover. A step that fails there does not stop the later ones.
`web/test/check-mods.mjs` checks a mod of each form and how
it loads again when its file changes, and `web/test/check-terminal.mjs` checks the terminal against
the desktop app DataBrowserLive, which `web/test/desktop.mjs` starts without a window: typing, a new size,
50 MB of output and a web client that loads again.
The plots need the web viewer of WgpuMakie, which `sh scripts/build.sh` in the repository builds.
The first run needs the browser of Playwright: `npx playwright install chromium`.
The workflow `.github/workflows/test.yml` runs `npm test` on GitHub after each change of the code that DataBrowserLive uses.

## Mods

A *mod* is a file that changes how DataBrowserLive draws one type of view, also of a view that stands in the code (see [Widgets](#widgets)). For example,
`mods/note.js` draws every view of the type `Note`, and a file `mods/table.js` for `MetadataTable`
would change how the metadata table looks. You put the file in the folder `mods` of your project,
next to `databrowser.toml`. DataBrowserLive picks it up while it runs, with no build and no restart.
Each time you save the file, the open windows of that type draw again with the new code. If you
delete the file, they go back to how DataBrowserLive draws them.

A mod can also make a new type of view. Each view keeps some values, its *states*, such as the text
of a note: the windows of the view share them, and the workspace saves them in `databrowser.toml`.
The new type is declared in one of two places:

- in the mod, which lists the states with their starting values, as `note.js` below does with
  `state: { text: '' }`. DataBrowserLive tells the Julia host about the type when it loads the mod,
  and the command "Open view" then offers "Note";
- in Julia, as a struct whose fields are the states, as `views.jl` below does for `Counter`. Only
  this way can the view also compute something in Julia, with a method of `output`.

Either way, the workspace keeps, shares and saves the views of the type in the same way. A view whose
type is not declared yet, such as a note while DataBrowserLive has not loaded `note.js`, stays in
`databrowser.toml` and comes back once its type is declared.

```text
project folder
├── databrowser.toml
├── views.jl              struct Counter <: AbstractView; count::Int end
└── mods/
    ├── note.js           a module:   export default { view: 'Note', state: { text: '' }, render(el, view, ws) }
    ├── counter.html      a page:     <meta name="databrowser-view" content="Counter">
    └── typst/            a folder:   the page index.html, and the files that it loads
        ├── index.html                <meta name="databrowser-view" content="Typst"> <script src="editor.js">
        └── editor.js
```

A mod takes one of three forms.

A *module* is a JavaScript file that exports one object, `{ view, state, render }`. `view` is the
name of the type, such as `'Note'`, or for a Julia type also its full name, such as
`'Main.Counter'`. `state` gives the starting value of each
state. For a Julia type, it lists only the states that the struct lacks because just the drawing uses them, such as a color:
Julia never gets them, so a change of the color draws the view again and computes nothing. If the struct has a field of that name, the mod does not load. DataBrowserLive calls `render(el, view, ws)` to
draw a view in the element `el`, as it calls its own renderers, which [Add a renderer](#add-a-renderer)
describes. The module runs inside the web client, so it can use its styles, such as `color: var(--accent)` for a color of
`web/src/colors.css`, and the classes of `web/src/controls.css` for its controls:

```js
el.innerHTML = `
  <div class="toolbar">
    <input class="field" placeholder="Filter">
    <div class="buttons"><button class="button">Sort: label</button></div>
  </div>`
```

The toolbar then looks like the one of the tree, in every theme, and fits a narrow window. It can import other
modules only by their full address, such as `https://esm.sh/d3`.

A *page* is an HTML file. Its line `<meta name="databrowser-view" content="Counter">` says which type
it draws, and for a new type, a line such as `<meta name="databrowser-state" content='{"text": ""}'>`
gives the starting value of each state. DataBrowserLive shows the page in a frame of the window, and the page can reach the
workspace only through the object `databrowser`, which DataBrowserLive adds before the page's own
scripts run:

| Name | What it is or does |
| --- | --- |
| `databrowser.view` | the view: its `id`, and the addresses of its states, in `addresses`, of its `inputs`, and of its `output` |
| `databrowser.view.state` | the present value of each state, from the workspace, a moment after the page opens |
| `databrowser.view.write(values)` | gives states new values, such as `{ count: 3 }`, here at once and in the workspace |
| `databrowser.view.follow(names, f)` | calls `f()` once the states `names` are known, and after each change of one. For the output, or a part of it such as `'output/counts'`, it calls `f(value)`, and `{ from, to }` as a third argument asks for these entries alone |
| `databrowser.read(address, part)` | a promise of the value at `address`, as `ws.read` gives it, where each Arrow table is a list of rows |
| `databrowser.write(address, value)` | writes `value` to `address` |
| `databrowser.subscribe(address, f)` | calls `f(revision)` at each new revision of `address`, and returns the function that stops it |
| `databrowser.open(view, receive, begin)` | gets the messages of the view with the id `view`: calls `receive({ type, fields })` for each, and returns an object whose `send(type, fields)` sends the view one. `begin`, which can be left out, is called at the start and after a lost connection |
| `databrowser.request(address, name, args)` | a promise of the result of the request `name` |

When the window closes or draws the view again, the subscriptions of the page end.

A *folder* is a page with files of its own: the page is the file `index.html` in the folder, and it
loads the other files by their paths, such as `<script src="editor.js">` or
`<img src="images/logo.png">`. The window of the desktop app serves the folder `mods` of the
project at the address `/mods/`, so the page finds `mods/typst/editor.js` at `/mods/typst/editor.js`.
When you save any file in the folder, the page loads again. A page or a folder can be made with any
tools, as long as the result is HTML and JavaScript that a browser runs.

This is the mod of `Counter` in `examples/mods`, whole:

```html
<!doctype html>
<meta name="databrowser-view" content="Counter" />
<p><span id="count">…</span> <button id="up">Count</button></p>
<script>
  const { view } = databrowser
  view.follow(['count'], () => (document.getElementById('count').textContent = view.state.count))
  document.getElementById('up').onclick = () => view.write({ count: view.state.count + 1 })
</script>
```

`Counter` has one field, `count`. Two windows of one counter show the same number, and a click in
either counts in both, because both windows read and write the same `count` in the workspace.

To try the example, build the web client of this branch as [Run](#run) shows, since the released
DataBrowserLive has no mods yet. Then, from the folder of the repository, open the example. Revise
loads the view type `Counter` from `examples/mods/views.jl`:

```bash
julia --project=bench --threads=auto -i examples/mods/notes.jl
```

The window shows one counter in two windows. "Open view" then offers "Note", which `mods/note.js`
declares. Change `mods/note.js`, `mods/counter.html` or `views.jl` while it is open, and save: the
windows of that type draw again. If a mod names a Julia type that does not exist yet, it waits until
Revise loads the type.

### Widgets

A *widget* is a view that opens below a line of a code view after a click on a value in the code, such as a slider for a number. A mod draws it as any other
view, and the [page on views](../../docs/views.md#change-a-value-in-the-code) shows its methods in Julia. This one
changes the width of `Pulse(2, 0.8)` with two buttons:

```js
export default {
  view: 'PulseView',
  render(el, view) {
    for (const factor of [0.5, 2]) {
      const button = el.appendChild(document.createElement('button'))
      button.textContent = `× ${factor}`
      button.onclick = () => view.write({ width: factor * view.state.width })    // the code is Pulse(4.0, 0.8) after × 2
    }
  },
}
```

`view.state` has the values from the code, and `view.write` changes the code. While a mouse button or a finger is down in the widget, a write is only tried: the
plot follows, and the file changes when the user lets go. For a value that the user only looks at, such as the one under the mouse in a list, use
`view.write({ … }, { trial: true })`, and write the value from before when the user looks away. The file stays as it is if Julia has loaded it. The file of a plot from the plot editor changes with each trial. `ws.read(view.output)` gives what the method of `output` returns.

The widgets of DataBrowser are mods too, in the file `web/widgets.js` of the package DataBrowserWidgets. The file exports a list of mods, one for each of
its views: `NumberView`, `IntervalView`, `ColorView`, `DateView`, `ChoiceView` and `FailedView`. A mod of the project for the same view takes its place.

The folder `examples/widgets` has a whole example, a drawing of a pulse whose corner the user drags:

```bash
julia --project=bench --threads=auto -i examples/widgets/widgets.jl
```

## Add a renderer

A renderer draws one kind of view into an element. `view.follow` gives it the output of the view, or a part of it, and `view.follow` and `view.write` keep the states of the view the
same in all its windows. The third argument `ws`, which this renderer leaves out, reaches everything else in the workspace, such as another view:

```ts
import { renderer } from './renderer'

export default renderer('text', (el, view) => {
  view.follow('output/text', text => (el.textContent = text))
})
```

Import the file in `web/src/main.ts`, as `metadata.ts` is. A renderer may return a function, which
the window calls when it draws the view again or closes, after it ended the subscriptions of `ws`.
