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
| `src/runtime.ts` | The runtime client: `subscribe`, `scan` and `write` over a WebSocket |
| `src/renderer.ts` | The renderers of this client, one for each kind of view |
| `src/table.ts` | The renderer of the kind `table` |
| `src/plot.ts` | The renderer of the kind `plot` |
| `src-tauri/` | The Tauri application: one OS window that loads the shell |
| `test/` | A mock host and a browser test |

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
| `Alt+O` | `window.open-view` | Pick a view and show it in the focused window; views with no window come first |
| `Alt+V` | `window.split-right` | Split the focused window; the new window is on the right |
| `Alt+S` | `window.split-down` | Split the focused window; the new window is below |
| `Alt+Q` | `window.close` | Close the focused window; the last window stays |
| `Alt+Z` | `window.zoom` | Zoom the focused window to the whole screen, and back |
| `Alt+H` `J` `K` `L` | `window.focus-left`, `-down`, `-up`, `-right` | Move the focus to the window on that side |
| `Alt+Shift+H` `J` `K` `L` | `window.swap-left`, `-down`, `-up`, `-right` | Swap the focused window with the window on that side |
| `Ctrl+Alt+H` `J` `K` `L` | `window.resize-left`, `-down`, `-up`, `-right` | Move the nearest border of the focused window |
| `Alt+C` | `table.columns` | Pick a column of the table in the focused window, to hide it or show it again |

The arrow keys work in place of `H`, `J`, `K` and `L`.

With the mouse: click a window to focus it, use the buttons of its title bar to split, zoom or
close it, click the view's id to open another view, drag a border to resize, and drag a title bar
onto another window to swap the two. The status bar opens the list of views and the command palette.

In a table: click a row to select it, click with Cmd or Ctrl to add a row to the selection or
remove it, click with Shift to select every row from the last one clicked, and press Up or Down to
move the selection. Click a header to sort the rows by its column, again to reverse the order, and
a third time to remove the sort. Drag a header to move its column, and drag the right border of a
header to change the width of its column. The workspace keeps the widths, the order, the hidden
columns and the sort, as the state of the view.

The key bindings are the table `keys` in `src/commands.ts`, from a key to the name of a command,
and the commands are the table `commands`.

## Run

```bash
npm install
npm run tauri dev
```

The client connects to the host at `ws://127.0.0.1:8710/runtime`. Set `DATABROWSER_HOST` to use
another address:

```bash
DATABROWSER_HOST=ws://127.0.0.1:9000/runtime npm run tauri dev
```

Without a Julia host, `npm run mock-host` starts a mock host at the default address, with one
table of 100 000 rows, a smaller table, and a view with no renderer.

The shell also runs in a browser: `npm run dev`, then open
`http://localhost:1420/?host=ws://127.0.0.1:8710/runtime`.

## Test

```bash
npm test
```

The test checks the types, then drives the shell in headless Chromium against the mock host. The
first run needs the browser of Playwright: `npx playwright install chromium`.

## Add a renderer

A renderer draws one kind of view into an element, and reaches the workspace only through `rt`:

```ts
import { renderer } from './renderer'

export default renderer('text', (el, rt, view) => {
  rt.subscribe(view.inputs.text, async () => {
    const batch = await rt.scan(view.inputs.text)
    el.textContent = String(batch.table.getChildAt(0)?.get(0))
  })
})
```

Import the file in `src/main.ts`, as `table.ts` is.
