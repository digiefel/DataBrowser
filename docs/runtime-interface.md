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

A value travels as bytes in the reply to a scan, also a large array.
TODO: the Rust side reads a stored array in place, from a file that the host and the client both
map. No store has such a file today: a `DuckDBStore` keeps values inside `values.duckdb`, as
compressed columns and as bytes of Julia's Serialization, and a `MemoryStore` has no file.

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
     "path":[...],"rows":[first,last],...}            ─▶
                                                      ◀─ {"op":"scan","request":R,"address":A,"kind":K,
                                                          "revision":N,"working":B,...}
    {"op":"write","address":A,"value":V}              ─▶
                                                      ◀─ {"op":"error","request":R,"message":"..."}
                                                         in place of a reply, when a message fails
```

| Message from the client | What the host does | Reply |
| --- | --- | --- |
| `hello` | nothing | `hello`, with the operations that the host has |
| `subscribe` | follows the value at `address` for this client | `revision`, at once and at each new revision |
| `unsubscribe` | stops following the value at `address` | none |
| `scan` | reads a part of the value at `address` | `scan`, with the kind of the value and the part |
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

A scan asks for a part of the value at an address. The value is any Julia value: the items of an
input, the [`data`](api.md) of one of these items, the result of a computation, or what a view
wrote. The reply names the *kind* of the value in `kind`, and the kind says what a part is:

| `kind` | The value is | The request names | The reply holds |
| --- | --- | --- | --- |
| `table` | a Tables.jl table, such as a `DataFrame` | `rows`, a range, and `columns`, a list of names | `table`; `total`, the number of rows of the table; `columns`, the names of all its columns |
| `array` | any other array | `ranges`, a range for each dimension, where null is the whole dimension | `values` and `shape`; `ranges`, the ranges read; `size`, the size of the array |
| `text` | a string | `range`, a range of bytes | `text`, the characters that start in the range; `range`, the bytes that they take; `total`, the number of bytes |
| `bytes` | a vector of bytes | `range` | `bytes`; `range`; `total` |
| `scalar` | a number, a symbol, a character, `nothing` or `missing` | nothing | `value` |
| `structure` | anything else, such as a struct or a dictionary | `fields`, a range | `fields`, a list with the `name`, the `kind`, the `summary` and, for a scalar or a short text, the `value` of each field; `total`, the number of fields |
| `items` | the items of an input | `rows` and `columns` | `table`, with one row for each item; `total` |
| `views` | the views of the workspace | `rows` and `columns` | `table`, with one row for each view; `total` |
| `representation` | any value, in a request with `mime` | `mime`, a MIME type | `mime`; `bytes`, what `show` writes for that MIME type |

The request is an open map. Beside `op` and `address`, it holds:

- `request`, a number chosen by the client. The reply holds the same number, so a client matches
  each reply to its scan.
- The fields that name the part, from the table above. A range is `[first, last]`: the entries
  from `first`, counted from 0, up to the entry before `last`. A range `[first, last, step]` takes
  one entry in every `step`, which reads an array at a reduced resolution. Without a range, the
  reply holds the whole value.
- `path`, a list of names that leads from the value at the address to the value to read. A name
  is a field of a structure, a key of a dictionary, a column of a table, or the number of an
  element of an array, counted from 1.

The reply holds `revision`, the revision that the part shows, and `working`, which is true when a
later value is on its way. The reply of a value also holds `type`, the name of its Julia type,
and `representations`, the MIME types that the value can be shown as, among `text/plain`,
`text/html`, `image/svg+xml` and `image/png`. Every value has `text/plain`, so a client can show
a value of any type, such as a function, as the text that the REPL prints.

Three fields are MessagePack binary fields:

- `table` holds the rows as one Arrow IPC stream. The host writes each column with the Arrow type
  of its cells. Numbers, strings, and lists of them keep their type, and a cell of another type,
  such as a dictionary, becomes its JSON text. Also, a column whose cells have several types,
  such as numbers and strings, holds the JSON text of each cell, and the host marks its Arrow
  field with the metadata key `json`.
- `values` holds the elements of the part of an array as an Arrow IPC stream with one column,
  `values`, in which the first dimension runs fastest. `shape` is the size of that part.
- `bytes` holds the bytes as they are.

A scan takes the time of the part that it returns, whatever the size of the value. The docstring
of `scan` in [the API reference](api.md) lists the exceptions.

#### The data of an item

The data of an item is reached through an input that holds the item, with a `path` that starts
with the id of the item and the name `data`. The names that follow lead into the data:

```text
    {"op":"scan","request":7,"address":"view/value/input/items",
     "path":["map 3","data"],"ranges":[[0,30],[0,8]]}                ─▶
                                                      ◀─ {"op":"scan","request":7,"kind":"array","type":"Matrix{Float64}",
                                                          "size":[4000,3000],"ranges":[[0,30],[0,8]],"shape":[30,8],
                                                          "values":<binary>,"revision":12,"working":false,...}
```

The data is that of the latest version of the item, which is the result of `read` or of the last
`process` method. The name `metadata` in place of `data` reads the metadata of the item. The host
never waits for the data: while the item is computed, or read from its store, the reply holds
`missing` as a scalar with `working` true, and the input gets a new revision when the data is
there.

#### The values at each address

| Address | `kind` | The value |
| --- | --- | --- |
| `views` | `views` | one row for each view, with the columns `id`; `kind`; and `inputs`, `outputs` and `state`, each the JSON text of an object from the name of a field to its address |
| `layout` | `text` | the layout as JSON text; a scalar null before the first write |
| an input, such as `view/table/input/rows` | `items` | one row for each item, with the columns `id`, `label`, `groups`, `tags`, and one for each metadata key of the workspace |
| the input of a tree view | `items` | one row for each line of the tree, with the columns `id`, `label`, `depth`, `group`, `expanded`, `count`, `readiness` |
| an input with a `path` | the kind of the value that the path reaches | an item, its data or its metadata |
| an output or a state | the kind of what was written | a scalar null for an output that was never written |

For example, the row of a tree view with the id `tree` in a scan of `views` holds:

```text
    id        tree
    kind      tree
    inputs    {"items":"view/tree/input/items"}
    outputs   {"selection":"view/tree/output/selection"}
    state     {"expanded":"view/tree/state/expanded","scrollTop":"view/tree/state/scrollTop"}
```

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
| `rt.scan(address, part)` | sends a scan and returns a promise of the reply. `part` holds the fields of the request that name the part, such as `{ rows, columns }` or `{ path, ranges }`. In the reply, `kind` says which fields it has; `table` is an Arrow table, `values` an array and `bytes` a `Uint8Array`. A scan that fails rejects the promise. |
| `rt.write(address, value)` | sends a write, and returns at once. |

`renderer(kind, draw)` adds a renderer to the client. The renderer below draws a view of the
kind `note` that has a state `text`:

```ts
import { renderer } from './renderer'
import { whole } from './runtime'

export default renderer('note', (el, rt, view) => {
  rt.subscribe(view.state.text, async () => {
    el.textContent = String(whole(await rt.scan(view.state.text)))
  })
})
```

`whole(reply)`, from `./runtime`, gives the value of a reply that holds a small value, such as a
state: a number, a text, a list, or an object with the fields of a structure.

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
the renderer to read its cells as JSON. `batch.total` gives the height of the whole table,
which the scroll bar needs, although the element holds only the scanned rows. The renderer calls
`draw` after each new revision of `view.inputs.rows`, after a scroll, and after a change of the
size of the element.

A click on a row writes the ids of the selected items to the output, with
`rt.write(view.outputs.selection, selected)`. The selection holds ids, which keep their meaning
when the rows change. The renderer also subscribes to the output, because the host or another
view can write it too:

```ts
rt.subscribe(view.outputs.selection, async () => {
  selected = (whole(await rt.scan(view.outputs.selection)) ?? []).map(String)
  draw()
})
```

The renderer follows each state in the same way. For
example, when a person moves a column, the renderer writes the new order with
`rt.write(view.state.order, order)`: the workspace keeps it, and every window of the view shows
it. The host sorts the rows, so the renderer only writes the states `sortBy` and `descending`
and scans the rows on screen again.

When a window closes, the client ends the subscriptions that its renderer made through `rt`.

### The value renderer

`DataBrowserLive/src/value.ts` draws the kind `value`, which a `ValueView` declares in Julia. It
shows the data of each item of the input `items`, whatever its type, and asks only for the part
on screen. It first scans `{ path: [id, 'data'], rows: [0, 0], ranges: [[0, 0]], range: [0, 0], fields: [0, 0] }`,
a part with no entries, to learn the kind of the data. It then draws by kind:

| Kind | What the renderer shows | What it scans |
| --- | --- | --- |
| `table` | the rows and columns, drawn as the table renderer draws them | the rows and the columns on screen |
| `array` | a grid of the first two dimensions, or an image when the state `image` is true | the elements on screen; for an image, one element for each pixel of the window, with a step |
| `text` | the text | the first bytes |
| `bytes` | the bytes in hexadecimal | the first bytes |
| `structure` | one line for each field, which opens to show the value of the field | the fields, and the value under each open field with a longer `path` |
| any other value | its best representation: `image/png` or `image/svg+xml` as an image, `text/html` in a sandboxed frame, or `text/plain` | that representation |

The state `expanded` holds the paths of the open fields, so every window of the view shows the
same fields.

### Connections that close

The Rust side of the client tries to connect again every 200 ms after a connection closes. On the
new connection it subscribes again to every address, so every subscriber is called again, and it
sends again each scan that has no reply yet. A write made while the connection is closed is lost.
