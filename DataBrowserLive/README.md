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
| `src/table.ts` | The renderer of the kind `table` |
| `src/plot.ts` | The renderer of the kind `plot`: it opens a plot window of the host, and draws its messages with the viewer of WgpuMakie, `lib/WgpuMakie/web/viewer.js` |
| `src/value.ts` | The renderer of the kind `value`: the data of items, whatever its type |
| `src/terminal.ts` | The renderer of the kind `terminal`: it starts the process, draws what the process prints, and sends it the keys |
| `src/ghostty.ts` | The terminal emulator: the program that turns the bytes printed by a process into a screen of cells with colors. It is libghostty-vt, the emulator of the terminal Ghostty, compiled to WebAssembly |
| `fetch-ghostty-vt.mjs` | Downloads `src/ghostty-vt.wasm`, the release 1.0.1 of libghostty-vt, at `npm install`, and checks its SHA-256 |
| `src-tauri/` | The Tauri application: one OS window that loads the shell, and a router |
| `src-tauri/router/` | The crate `databrowser-router`: it connects web pages over a WebSocket, and sends each address to the host that owns it, on that host's socket. Its program `databrowser-web` is the router for a page in a browser |
| `terminal-server/` | The terminal server: the program that runs the processes of the terminals and keeps their output, which the router starts when a terminal needs it |
| `test/` | A check of the shell and the renderers against the Julia host |

## Windows

The shell is a tiling window system: windows divide the screen, and each window shows one view
under a title bar with the view's id and kind. A view whose kind has no renderer shows the name of
its kind. One view can be shown in several windows, and closing a window leaves the view alone.

The layout is stored in the workspace, at the address `layout`, so the arrangement survives a
restart and every client of the workspace shows the same one. Its value is a tree. A window is
`{ id, view }`, where `view` is the id of the view it shows. A *split* divides its area between
two layouts: `second` is to the right of `first`, or below it, and `ratio` is the share of `first`.

```json
{ "split": "right", "ratio": 0.4,
  "first": { "id": "w-t1", "view": "t1" },
  "second": { "split": "down", "ratio": 0.5,
    "first": { "id": "w-p1", "view": "p1" },
    "second": { "id": "3f9a12c0", "view": "t1" } } }
```

Until the workspace has a layout, the shell shows a window for each view.

## Commands and keys

A *command* is a named function. Keys, the command palette and the buttons of the shell all run
commands by name. The command palette lists every command with its key, filters the list as you
type, and runs the chosen command with Enter. Alt is the Option key on a Mac.

| Key | Command | What it does |
| --- | --- | --- |
| `Alt+P` | `palette.open` | Open the command palette |
| `Alt+O` | `window.open-view` | Pick a view, a running terminal or REPL, or a new one, and show it in the focused window; views with no window come first |
| `Alt+V` | `window.split-right` | Split the focused window; the new window is on the right |
| `Alt+S` | `window.split-down` | Split the focused window; the new window is below |
| `Alt+Q` | `window.close` | Close the focused window; the last window stays |
| `Alt+N` | `window.rename` | Rename what the focused window shows: a view, for every client, or a terminal or a REPL; an empty label gives back the automatic one. A double click on a title bar does the same |
| `Alt+Z` | `window.zoom` | Zoom the focused window to the whole screen, and back |
| `Alt+H` `J` `K` `L` | `window.focus-left`, `-down`, `-up`, `-right` | Move the focus to the window on that side |
| `Alt+Shift+H` `J` `K` `L` | `window.swap-left`, `-down`, `-up`, `-right` | Swap the focused window with the window on that side |
| `Ctrl+Alt+H` `J` `K` `L` | `window.resize-left`, `-down`, `-up`, `-right` | Move the nearest border of the focused window |
| `Alt+T` | `terminal.new` | Open a new terminal in a window below the focused one |
| `Alt+R` | `repl.new` | Open a new REPL of the workspace in a window below the focused one |
| `Alt+C` | `table.columns` | Pick a column of the table in the focused window, to hide it or show it again |

The arrow keys work in place of `H`, `J`, `K` and `L`.

With the mouse: click a window to focus it, use the buttons of its title bar to split, zoom or
close it, click the view's id to open another view, and drag a border to resize. The status bar
opens the list of views and the command palette.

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

Between its two buttons, the status bar shows what the workspace does: `Finding` while the source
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

In a table: click a row to select it, click with Cmd or Ctrl to add a row to the selection or
remove it, click with Shift to select every row from the last one clicked, and press Up or Down to
move the selection. Click a header to sort the rows by its column, again to reverse the order, and
a third time to remove the sort. Drag a header to move its column, and drag the right border of a
header to change the width of its column. The workspace keeps the widths, the order, the hidden
columns and the sort, as the state of the view.

The key bindings are the table `keys` in `src/commands.ts`, from a key to the name of a command,
and the commands are the table `commands`.

## Run

`open_browser(workspace)` in Julia opens the client, once it is built. The example of the
repository does so:

```bash
julia --project=examples --threads=auto examples/live.jl    # from the repository
```

Build the client once, and again after a change in this folder:

```bash
npm install
npm run tauri build -- --no-bundle
```

The second command also builds the viewer of the plots, which needs the target
`wasm32-unknown-unknown` of Rust (`rustup target add wasm32-unknown-unknown`), and
`wasm-bindgen-cli` at the version of `wasm-bindgen` in `lib/WgpuMakie/crates/Cargo.lock`.

### While you change the client

`npm run tauri dev` opens the client and loads each change of the page at once. Start the Julia
host separately, because `open_browser` opens the built client. The client
shows the workspace whose folder the environment variable `DATABROWSER_WORKSPACE`
names, or the workspace of the current folder. The folder is the one that holds
`databrowser.toml`: `serve(workspace)` in Julia writes there, in `databrowser.socket`, the path of
the socket that the client connects to. For example, with the workspace of the checks in a new folder `/tmp/live`:

```bash
mkdir /tmp/live
julia --project=../examples --threads=auto test/host.jl /tmp/live
DATABROWSER_WORKSPACE=/tmp/live npm run tauri dev    # in another terminal
```

The client also runs as a page in a browser that supports WebGPU, which draws the plots. The
program `databrowser-web` takes the place of the desktop application:

```bash
sh ../lib/WgpuMakie/web/build.sh
(cd src-tauri && cargo build -p databrowser-router -p terminal-server)
DATABROWSER_WORKSPACE=/tmp/live src-tauri/target/debug/databrowser-web
npm run dev    # in another terminal; then open http://localhost:1420
```

In both, the web page reaches the workspace only through the router:

```text
    web page ── WebSocket ──▶ router ──┬── Unix socket ──▶ Julia host
    (shell, renderers)                 └── Unix socket ──▶ terminal server
```

The router starts the terminal server when the first terminal needs it. The server keeps the
output of the terminals in the folder `databrowser.terminals` of the workspace, and keeps their
processes running while the client restarts; `terminal-server/README.md` describes it.

A window that shows a terminal reads the last 1 MiB of its output, then the bytes that the process
prints, and older output when the user scrolls back, up to 16 MiB. In a terminal, the keys of the
table above run their commands, and every other key goes to the process.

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
The plots need the viewer of WgpuMakie, which `sh ../lib/WgpuMakie/web/build.sh` builds.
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

Import the file in `src/main.ts`, as `table.ts` is.
