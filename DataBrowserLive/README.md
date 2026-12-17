# DataBrowserLive

DataBrowserLive is the Tauri client of DataBrowser: a desktop application that shows the views of
a workspace in windows. It connects to a running host through the runtime interface and keeps no
data of its own. The design is in
[the embeddable visualization plan](../docs/plans/DataBrowser%20embeddable%20visualization%20plan.md).

## Parts

| File | What it holds |
| --- | --- |
| `src/main.ts` | The shell: the tiling layout, windows, and the commands that change them |
| `src/layout.ts` | The layout as a value: a tree of splits |
| `src/commands.ts` | Commands, key bindings and the command palette |
| `src/picker.ts` | The picker: a list that filters as the user types |
| `src/runtime.ts` | The runtime client: `subscribe`, `read`, `write` and `request`, over a WebSocket to the router |
| `src/renderer.ts` | The renderers of this client, one for each kind of view |
| `src/metadata.ts` | The renderer of the kind `metadata`: the metadata of the items as one table |
| `src/table.ts` | What every table draws with: its cells, its header and its rows |
| `src/plot.ts` | The renderer of the kind `plot`: it opens a plot window of the host, and draws its messages with the web viewer of WgpuMakie, which `copy-viewer.jl` copies into `viewer/` |
| `src/code.ts` | The renderer of the kind `code`: the code of a file of the project, with the number of each line, again each time the file changes |
| `src/data.ts` | What every view that shows the data of items shares, and the list of displays, the ways to show one value |
| `src/rows.ts` | The rows that a person selects in a table of data, and the cells that subitems hold |
| `src/grid.ts`, `src/image.ts`, `src/text.ts`, `src/page.ts`, `src/structure.ts` | One display each: a table or a grid, an image, text, an HTML page, and the fields of a structure |
| `src/smart.ts` | The renderer of the kind `smart`, which chooses a display for each value |
| `src/terminal.ts` | The renderer of the kind `terminal`: it starts the process, draws what the process prints, and sends it the keys |
| `src/ghostty.ts` | The terminal emulator: the program that turns the bytes printed by a process into a screen of cells with colors. It is libghostty-vt, the emulator of the terminal Ghostty, compiled to WebAssembly |
| `fetch-ghostty-vt.mjs` | Downloads `src/ghostty-vt.wasm`, the release 1.0.1 of libghostty-vt, at `npm install`, and checks its SHA-256 |
| `src-tauri/` | The Tauri application: one OS window that loads the shell, and a router |
| `src-tauri/router/` | The crate `databrowser-router`: it connects web pages over a WebSocket, and sends each address to the host that owns it, on that host's socket. Its program `databrowser-web` is the router for a page in a browser |
| `terminal-server/` | The terminal server: the program that runs the processes of the terminals and keeps their output, which the router starts when a terminal needs it |
| `test/` | A check of the shell and the renderers against the Julia host |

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

Closing the last window of a view removes the view from the workspace, for every client, as
`unvisualize!` does in Julia, and undo brings back the window and the view as they were. To show
one view in two windows, mirror the window:

```text
 split (Alt+V)                              mirror (command palette)
 ┌───────────┐      ┌─────┬─────┐           ┌───────────┐      ┌─────┬─────┐
 │ plot      │ ───▶ │plot │plot6│           │ plot      │ ───▶ │plot │plot │
 │           │      │     │     │           │           │      │     │     │
 └───────────┘      └─────┴─────┘           └───────────┘      └─────┴─────┘
                    two views                                  one view
```

Every view of the workspace has a window. A view that a script adds with `visualize!` while the
client runs gets a window, which takes half of the largest window and leaves the focus where it
was, and the windows of a view that a script removes with `unvisualize!` close.

Cmd+Z undoes the last change of the windows: a split, a close, a choice in the view picker, a
mirror, a move, a swap or a moved border; Cmd+Shift+Z redoes it. On Linux and Windows, the keys
are Ctrl+Z and Ctrl+Shift+Z. The client keeps the changes in memory until it closes. A terminal or
a REPL that undo brings back starts again, without its old output, since closing its last window
stopped it.

The layout is stored in the workspace, at the address `layout`, so the arrangement survives a
restart and every client of the workspace shows the same one. Its value is a tree, or `null` for a
screen without windows. A window is `{ id, view }`, where `view` is the id of the view it shows,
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
type, and runs the chosen command with Enter. Alt is the Option key on a Mac, and Cmd the Command key.

| Key | Command | What it does |
| --- | --- | --- |
| `Alt+P` | `palette.open` | Open the command palette |
| `Alt+O` | `window.open-view` | Pick what the focused window shows in place of its view: a kind, such as `plot`, for a new view of that kind, for each kind that a view type of the host declares and that this client has a renderer for; a running terminal or REPL; or a new one. The old view goes, as with `window.close` |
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

In a `TableView` or a `SmartView`, on the table that an item holds: click a row to select it, drag across rows to select them,
click with Shift to select every row from the last one clicked, and click with Cmd or Ctrl to add
rows to the selection or remove one. Cmd-A or Ctrl-A selects every row of every table of the view,
and Escape or a click beside the rows clears the selection. The view writes the selection
once, when you release the mouse. A `TableView` that follows the selection then shows the selected
rows, and every window that shows the data of the item as a table tints them. In
`examples/live.jl`, the views `data` and `part` show this.

A `SmartView` shows each value as a table, an image, text, an HTML page or a list of fields. The
button at the right of the title of an item shows which one, and a click on it opens the list to
choose from. The choice then applies to every value of that type in the view. If a value cannot
show in the chosen way, the view shows the error, and the button still changes the choice.

The key bindings are the table `keys` in `src/commands.ts`, from a key to the name of a command,
and the commands are the table `commands`.

## Run

`open_browser(workspace)` in Julia opens the client. Pkg installs the client with DataBrowser, as an
artifact that the workflow `.github/workflows/build.yml` builds for macOS on Apple silicon and for
Linux, each time the version in `Project.toml` is raised. The example of the repository opens it:

```bash
julia --project=examples --threads=auto examples/live.jl    # from the repository
```

To work on the client, build it, and make `open_browser` run your build, which takes effect when
Julia starts again:

```bash
npm install
npm run tauri build -- --no-bundle
julia --project=.. -e 'using DataBrowser; DataBrowser.use_local_build!()'
```

The build copies the web viewer of WgpuMakie, which draws the plots, with `copy-viewer.jl`. The
viewer comes from the WgpuMakie of the Julia environment of DataBrowser, so the viewer and the
Julia host read the same messages.

### While you change the client

`npm run tauri dev` opens the client and loads each change of the page at once. Start the Julia
host separately, because `open_browser` opens the built client. The client finds the project with
two environment variables:

- `DATABROWSER_WORKSPACE` is the folder of the project, which holds `databrowser.toml`. In Julia,
  it is `workspace.folder`.
- `DATABROWSER_SOCKETS` is the start of the paths of the sockets of the project, such as
  `/tmp/databrowser-501/0f3a9c…`. In Julia, it is `DataBrowser.sockets(workspace)`.

Start the client with these values, here `FOLDER` and `SOCKETS`. They stay the same each time the
project opens. For example, `test/host.jl` serves the workspace of the checks in a new folder
`/tmp/live`, and prints the value of `SOCKETS` after `Runtime interface at`:

```bash
mkdir /tmp/live
julia --project=../examples --threads=auto test/host.jl /tmp/live
DATABROWSER_WORKSPACE=FOLDER DATABROWSER_SOCKETS=SOCKETS npm run tauri dev    # in another terminal
```

The client also runs as a page in a browser that supports WebGPU, which draws the plots. The
program `databrowser-web` takes the place of the desktop application:

```bash
julia --project=.. copy-viewer.jl
(cd src-tauri && cargo build -p databrowser-router -p terminal-server)
DATABROWSER_WORKSPACE=FOLDER DATABROWSER_SOCKETS=SOCKETS src-tauri/target/debug/databrowser-web
npm run dev    # in another terminal; then open http://localhost:1420
```

In both, the web page reaches the workspace only through the router:

```text
    web page ── WebSocket ──▶ router ──┬── Unix socket ──▶ Julia host
    (shell, renderers)                 └── Unix socket ──▶ terminal server
```

The router starts the terminal server when the first terminal needs it. The server keeps the
output of the terminals in a folder of the project, inside `databrowser.terminals`, and keeps their
processes running while the client restarts; `terminal-server/README.md` describes it.

A window that shows a terminal reads the last 1 MiB of its output, then the bytes that the process
prints, and older output when the user scrolls back, up to 16 MiB. In a terminal, the keys of the
table above run their commands, and every other key goes to the process. So does Ctrl with a key
and without Alt, as Ctrl+C and Ctrl+Z, also on Linux and Windows, where Ctrl+Z undoes elsewhere.

`terminal.new` opens a new terminal, which runs the shell of the user in the folder of the
workspace. Closing the last window of a terminal stops it, and a shell that exits, as after Ctrl+D,
closes the windows that show it, also when it exits while the app is closed. The layout names the window of a
terminal `terminal/<id>`.

`repl.new` opens a new REPL of the workspace: the Julia REPL, which the Julia host runs in the
process of the workspace. Its window is a terminal window, named `repl/<id>` in the layout, and
closing its last window stops the REPL.

## Test

```bash
npm test                                          # the shell and the renderers
node test/check-terminal.mjs pictures             # the terminal alone, with pictures in the folder `pictures`
(cd src-tauri && cargo test -p databrowser-router)    # the router
```

The checks start the Julia host `test/host.jl` on a temporary folder. `npm test` checks
the types, then drives the page in headless Chromium, with the router of `databrowser-web`.
`test/check-host.mjs` checks the shell, the tree, the table, the plot and the value, and
`test/check-terminal.mjs` checks the terminal against the terminal server: typing, a new size,
50 MB of output, a page that loads again, and a terminal server that starts again.
The plots need the web viewer of WgpuMakie, which `julia --project=.. copy-viewer.jl` copies.
The first run needs the browser of Playwright: `npx playwright install chromium`. `cargo test`
checks the router on the socket of the host, with a second host that owns a prefix.

## Add a renderer

A renderer draws one kind of view into an element, and reaches the workspace only through `rt`:

```ts
import { renderer } from './renderer'
import { whole } from './runtime'

export default renderer('text', (el, rt, view) => {
  rt.subscribe(view.inputs.text, async () => {
    el.textContent = String(whole(await rt.read(view.inputs.text)))
  })
})
```

Import the file in `src/main.ts`, as `metadata.ts` is.
