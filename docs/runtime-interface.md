# The runtime interface

The *runtime interface* is the protocol between a client, a program that shows the
[views](views.md) of a workspace, and the *host*, the Julia process that holds the workspace. A
client uses it to list the views, to follow their values and to write to them. The protocol has
the three operations that Julia code has: `subscribe`, `scan` and `write`.

The first part of this page describes the messages. The second part shows how to write a
*renderer*, the part of the client DataBrowserLive that draws one kind of view; a renderer uses
the protocol through three functions and never builds a message itself.

## Connecting

`serve(workspace)` offers the runtime interface on a Unix domain socket. The operating system
limits the path of a socket to about 100 bytes, so the socket is the file `host.sock` in a new
temporary folder, and `serve` writes its path to the text file `databrowser.socket` in the folder
of the workspace, next to `databrowser.toml`. A client reads that file to find the host of a
workspace, and any program of the same user can connect. `close` on the server removes both files.

```text
    the folder of the workspace           a temporary folder
    ┌──────────────────────────────┐      ┌───────────────────────┐
    │ databrowser.toml             │      │ host.sock             │◀── a client connects here
    │ databrowser.socket ──────────┼─────▶│                       │
    └──────────────────────────────┘      └───────────────────────┘
```

Every value has an *address*, a string such as `views` or `view/table/input/rows`, and a
*revision*, a number that increases each time the value changes;
[Addresses and revisions](views.md#Addresses-and-revisions) lists them.

DataBrowserLive, the desktop client, has two sides. Its Rust side connects to the socket, and its
web page, which draws the views, reaches the Rust side through the commands of Tauri. The Rust
side holds a list of *hosts*, each with the prefix of the addresses that it owns, and sends each
message to the host with the longest prefix that the address starts with. The Julia host has the
prefix `""`, so it owns every address that no other host owns.

```text
    web page ── subscribe, scan, write ──▶ Rust side ──┬── socket ──▶ the Julia host, prefix ""
    (renderers)   commands of Tauri        (router)    └── socket ──▶ another host, with its prefix
```

The crate `DataBrowserLive/src-tauri/router` is the Rust side without a window: `Router` has the
same three operations for Rust code.

## Messages

A message is one *frame*: a length of 4 bytes, little-endian, followed by one MessagePack map of
that many bytes. The field `op` of the map names the operation. The diagram writes each map as
JSON.

```text
    client                                               host
    {"op":"hello"}                                    ─▶
                                                      ◀─ {"op":"hello","capabilities":["subscribe","scan","write"]}
    {"op":"subscribe","address":A}                    ─▶
                                                      ◀─ {"op":"revision","address":A,"revision":N}
                                                         now, and again at each new revision
    {"op":"unsubscribe","address":A}                  ─▶
    {"op":"scan","request":R,"address":A,
     "rows":[first,last],"columns":[...]}             ─▶
                                                      ◀─ {"op":"scan","request":R,"address":A,"kind":K,
                                                          "revision":N,"total":M,"table":<binary>}
    {"op":"write","address":A,"value":V}              ─▶
                                                      ◀─ {"op":"error","request":R,"message":"..."}
                                                         in place of a reply, when a message fails
```

| Message from the client | What the host does | Reply |
| --- | --- | --- |
| `hello` | nothing | `hello`, with the operations that the host has |
| `subscribe` | follows the value at `address` for this client | `revision`, at once and at each new revision |
| `unsubscribe` | stops following the value at `address` | none |
| `scan` | reads the rows `rows` and the columns `columns` of the value at `address` | `scan`, with the rows in a binary field |
| `write` | gives the output, the state or the layout at `address` the value `value` | none |

### Subscribing

After a `subscribe`, the host sends a `revision` message with the current revision of the value,
and another one each time the value has a new revision. A `revision` message holds the latest
revision: when the value changes several times before the host sends the message, the client gets
one message. The client then reads the value with a scan.

A client has one subscription for each address. A second `subscribe` to the same address replaces
the first, and the host sends the current revision again. When a client disconnects, the host
ends its subscriptions.

### Scanning

A scan asks for a part of the value at an address, as a table:

- `request` is a number chosen by the client. The reply holds the same number, so a client
  matches each reply to its scan.
- `rows` is `[first, last]`: the rows from `first`, counted from 0, up to the row before `last`.
  Without `rows`, the reply holds every row.
- `columns` is a list of column names. Without `columns`, the reply holds every column.

The reply holds `revision`, the revision that the rows show, `total`, the number of rows of the
whole value, and `table`, a MessagePack binary field with the rows as one Arrow IPC stream.

Each address gives a table of its own shape:

| Address | Rows | Columns |
| --- | --- | --- |
| `views` | one for each view | `id`; `kind`; and `inputs`, `outputs` and `state`, each the JSON text of an object from the name of a field to its address |
| `layout` | one | `value`: the layout as JSON text, or null before the first write |
| an input, such as `view/table/input/rows` | one for each item | `id`, `label`, `groups`, `tags`, and one for each metadata key of the workspace |
| the input of a tree view | one for each line of the tree | `id`, `label`, `depth`, `group`, `expanded`, `count`, `readiness` |
| an output or a state | one | `value`: null for an output that was never written |

For example, the row of a tree view with the id `tree` in a scan of `views` holds:

```text
    id        tree
    kind      tree
    inputs    {"items":"view/tree/input/items"}
    outputs   {"selection":"view/tree/output/selection"}
    state     {"expanded":"view/tree/state/expanded","scrollTop":"view/tree/state/scrollTop"}
```

The host writes each column with the Arrow type of its cells. Numbers, strings, and lists of
them keep their type, and a cell of another type, such as a dictionary, becomes its JSON text.
Also, a column whose cells have several types, such as numbers and strings, holds the JSON text
of each cell, and the host marks its Arrow field with the metadata key `json`.

### Writing

A `write` gives a new value, with a new revision, to an output, to a state or to `layout`. The
host sends no reply, and the subscribers of the address get the new revision. `value` is any JSON
value. A state takes it converted to the type of its field in Julia, such as a number for
`scrollTop`. A write to an input fails, because an input takes its value from its declaration.

The address `layout` holds one value for the client, in which it keeps which windows it shows,
and where. The host keeps this value as the client wrote it and returns it in a scan as JSON
text. DataBrowserLive writes a tree of splits there, which `DataBrowserLive/README.md` describes.

### Errors

When a message fails, the host sends `{"op":"error","request":R,"message":"..."}` in place of a
reply. `request` is the request number of a scan, and `null` for every other message. A message
fails when its address names no value, when its `op` is none of the five, or when the operation
itself throws. The connection stays open after an error.

## Writing a renderer

DataBrowserLive draws each view with the renderer of its kind. A renderer is a function that
draws one view into an element of the page:

```ts
type Renderer = (el: HTMLElement, rt: Runtime, view: View) => void
```

- `el` is the element of the window that shows the view.
- `view` holds the `id` and the `kind` of the view, and `inputs`, `outputs` and `state`, which map
  the name of each field of the view to its address. For a `TableView`, `view.inputs.rows` is the
  address of its input `rows`.
- `rt` is the *runtime client*, the object through which the renderer reaches the workspace. It
  has the three operations of the protocol:

| Function | What it does |
| --- | --- |
| `rt.subscribe(address, f)` | calls `f(revision)` with the current revision of `address`, and again at each new revision. `f` gets the latest revision only, and the runtime client waits for a call of `f` to end before the next call. `rt.subscribe` returns a function that ends the calls. |
| `rt.scan(address, { rows, columns })` | sends a scan and returns a promise of `{ table, revision, totalRows }`, where `table` is an Arrow table. A scan that fails rejects the promise. |
| `rt.write(address, value)` | sends a write, and returns at once. |

`renderer(kind, draw)` adds a renderer to the client. The renderer below draws a view of the
kind `note` that has a state `text`:

```ts
import { renderer } from './renderer'

export default renderer('note', (el, rt, view) => {
  rt.subscribe(view.state.text, async () => {
    const batch = await rt.scan(view.state.text)
    el.textContent = String(batch.table.getChildAt(0)?.get(0))
  })
})
```

The file of a renderer goes in `DataBrowserLive/src`, and `src/main.ts` imports it, as it
imports `./table`. From then on, the client draws every view of that kind with it. A view whose
kind has no renderer shows the name of its kind in its window.

### The table renderer

`DataBrowserLive/src/table.ts` draws the kind `table`, which is declared in Julia with the input
`rows`, the output `selection`, and states such as `scrollTop`, `order` and `sortBy`. The
renderer holds only the rows and the columns on screen, so a table of any size costs the same.
It uses each part of the view in one place:

```text
    view.inputs.rows ──────── rt.subscribe ────────▶ draw, at each new revision
                              rt.scan, the rows on screen
    view.state.scrollTop ──── rt.scan, once ───────▶ where to start
    each other state ──────── rt.subscribe, ───────▶ which columns to show, where, how wide,
                              rt.scan                and sorted by which one
    view.outputs.selection ── rt.subscribe, ───────▶ which rows to mark as selected
                              rt.scan
    a scroll, a sorted, ───── rt.write ────────────▶ the states
      resized, moved or
      hidden column
    a click on a row ──────── rt.write ────────────▶ view.outputs.selection
```

Its function `draw` scans the rows that fit in the element, starting from the scroll position,
and only the columns on screen:

```ts
const first = Math.floor(top / ROW_HEIGHT)
const batch = await rt.scan(view.inputs.rows, {
  rows: [first, first + Math.ceil(el.clientHeight / ROW_HEIGHT) + 1],
  columns: [...new Set(['id', ...placed.map(column => column.name)])],
})
```

The renderer learns the names of all the columns from a scan of no rows, `{ rows: [0, 0] }`,
at each new revision of the input. A field of `batch.table` with the metadata key `json` tells
the renderer to read its cells as JSON. `batch.totalRows` gives the height of the whole table,
which the scroll bar needs, although the element holds only the scanned rows. The renderer calls
`draw` after each new revision of `view.inputs.rows`, after a scroll, and after a change of the
size of the element.

A click on a row writes the ids of the selected items to the output, with
`rt.write(view.outputs.selection, selected)`. The selection holds ids, which keep their meaning
when the rows change. The renderer also subscribes to the output, because the host or another
view can write it too:

```ts
rt.subscribe(view.outputs.selection, async () => {
  selected = [...((await rt.scan(view.outputs.selection)).table.getChildAt(0)?.get(0) ?? [])].map(String)
  draw()
})
```

The scan of an output or a state returns a table of one row with the column `value`, so
`table.getChildAt(0)?.get(0)` is the value. The renderer follows each state in the same way. For
example, when a person moves a column, the renderer writes the new order with
`rt.write(view.state.order, order)`: the workspace keeps it, and every window of the view shows
it. The host sorts the rows, so the renderer only writes the states `sortBy` and `descending`
and scans the rows on screen again.

When a window closes, the client ends the subscriptions that its renderer made through `rt`.

### Connections that close

The Rust side of the client tries to connect again every 200 ms after a connection closes. On the
new connection it subscribes again to every address, so every subscriber is called again, and it
sends again each scan that has no reply yet. A write made while the connection is closed is lost.
