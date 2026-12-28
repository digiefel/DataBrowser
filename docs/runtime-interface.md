# The runtime interface

The *runtime interface* is the protocol between a client, a program that shows the
[views](views.md) of a workspace, and the *host*, the Julia process that holds the workspace. A
client uses it to list the views, to follow their values and to write to them. The protocol has
the three operations that Julia code has: `subscribe`, `read` and `write`. A fourth operation,
`request`, asks a host to do something, such as starting the process of a terminal.

The first part of this page describes the messages. The second part shows how to write a
*renderer*, the part of the client DataBrowserLive that draws one kind of view; a renderer uses
the protocol through four functions and never builds a message itself.

## Connecting

`serve(workspace)` offers the runtime interface on a *WebSocket*, a connection that a web page
opens to a program with `new WebSocket(url)`, and over which both sides send messages at any
time. The host listens on the address 127.0.0.1, which only programs of the same computer reach,
at a port that the operating system picks. Since every program of the computer, of any user,
reaches that port, the address also holds a *token*, a random text that the host makes when it
starts, and the host refuses a client whose address lacks it. `DataBrowser.address(server)` gives
the whole address, and `open_browser` hands it to the page of its window.

```text
    page of DataBrowserLive ── ws://127.0.0.1:40123/3f9c… ──▶ the Julia host
    (renderers)                    subscribe, read,
                                   write, request
```

`open_browser` asks the desktop app DataBrowserLive for a window, and gives its page the address of the
WebSocket in the variable `window.databrowser`. Besides the token, the host also checks where a
connection comes from: it accepts one only from the window, from the web client that the host itself gave, from a webpage
of a server on the same computer, such as the development server of DataBrowserLive, and from a
program that is no page.

The host gives the web client of DataBrowserLive too, over HTTP at `http://127.0.0.1:40123/3f9c…/web/`, which
`DataBrowser.web_address(server)` returns. The web client opened there takes the address of the WebSocket from its own
address, and has no terminals, which need the desktop app. [Paired devices](#Paired-devices) says how a phone opens it.

Every value has an *address*, a string such as `views` or `view/metadata/output`, and a
*revision*, a number that increases each time the value changes;
[Addresses and revisions](views.md#Addresses-and-revisions) lists them.

The *desktop app DataBrowserLive* holds every window that one Julia process opens, and the
*terminal server*, which runs the processes of the terminals and keeps their screens. The Julia
process starts it as a child process, and it ends when the last of those windows closes. It speaks
the runtime interface on a WebSocket of its own, which the page connects to directly; its address,
with a token that the desktop app makes, is in `window.databrowserTerminals`. The page therefore sends every address that starts with
`terminal/` to the desktop app, and every other address to the host:

```text
    page of DataBrowserLive ── window.databrowser ──────────▶ the Julia host
                            ── window.databrowserTerminals ─▶ the desktop app DataBrowserLive
                                                              terminal/..., window/
```

So the terminals keep working while the host is busy. [Terminals](#Terminals) describes the
addresses of the terminals, and [Windows](#Windows) those of the windows. The terminals of a
workspace keep their snapshots in a folder of the first Julia depot, under `databrowser/terminals`,
which the page gives in `window.databrowserTerminalOutputs`.

A value travels as bytes in the answer to a read, also a large array.
TODO: the host reads a stored array in place, from a file that the host and the client both
map. No store has such a file today: a `DuckDBStore` keeps values inside `values.duckdb`, as
compressed columns, and a `MemoryCache` has no file.

## Messages

Each message of the client is one MessagePack map. The field `op` names the operation, and the
client gives each subscription, read and request a number `id`, which the answers carry. The
diagram writes each map as JSON.

```text
    client                                               host
    {"op":"subscribe","id":1,"address":A}             ─▶
                                                      ◀─ 1: {"revision":N}
                                                         now, and again at each new revision
    {"op":"unsubscribe","id":1}                       ─▶
    {"op":"read","id":2,"address":A,
     "part":{"rows":[first,last],...}}                ─▶
                                                      ◀─ 2: {"kind":K,"revision":N,"working":B,...}
    {"op":"write","id":4,"address":A,"value":V}       ─▶
                                                      ◀─ 4: {}
    {"op":"request","id":3,"address":A,
     "name":NAME,"arguments":{...}}                   ─▶
                                                      ◀─ 3: {"result":...}
                                                      ◀─ 3: {"op":"error","message":"..."}
                                                         in place of an answer, when a message fails
    {"op":"ping","id":5}                              ─▶
                                                      ◀─ 5: {}
```

Each answer is a MessagePack map too, and travels in *parts* of at most 1 MB, each a WebSocket
message of its own:

```text
    ┌──────────────────────┬───────────────────────────┬───────────────────────────────┐
    │ id: 4 bytes,         │ 1 byte: 1 in the last     │ up to 1 MB of the MessagePack │
    │ little-endian        │ part of the answer, else 0│ map of the answer             │
    └──────────────────────┴───────────────────────────┴───────────────────────────────┘
```

The answers that wait take turns, one part each, so a small answer does not wait for the end of a
large one. In Julia, the package RuntimeTransport cuts answers into parts and puts them
together again, and checks the token of each client, for the host and for the desktop app alike.

A read can wait seconds for a computation, so the host starts each read and goes on to the next
message. A read sees every write that the client sent before it, but two reads can get their answers
in either order:

```text
    client                                               host
    read 1: the output of a view that computes        ─▶
    write 2: the item that the user clicked           ─▶
                                                      ◀─ 2: {}
    read 3: the status                                ─▶
                                                      ◀─ 3: the status
                                                      ◀─ 1: the output, once it is computed
```

| Message from the client | What the host does | Answer |
| --- | --- | --- |
| `subscribe` | follows the value at `address` for this client | `{revision}`, at once and at each new revision |
| `unsubscribe` | stops following the value of the subscription `id` | none |
| `read` | reads the part `part` of the value at `address` | the kind of the value and the part |
| `write` | gives the output, the state, the selection or the setting of a client at `address` the value `value` | `{}` once the host has the value, when the write has an `id`; none without one |
| `request` | does what `name` names to what `address` names, with `arguments` | `{result}` |
| `ping` | nothing | `{}`, which shows that the host answers and the connection works |

A `subscribe`, `read` or `write` can also have a field `window`, the id of a window of the client
that has a value of its own in the host, such as a figure: [Plot windows](#Plot-windows) describes
these messages.

### Subscribing

After a `subscribe`, the host sends an answer with the current revision of the value,
and another one each time the value has a new revision. A `revision` message holds the latest
revision: when the value changes several times before the host sends the message, the client gets
one message. The client then asks for the value with a read.

The output of a view has no new revision when only a state changes that the output does not use, such as
the width of a column or the limits of a plot. The view type names these states in Julia, with
[`client_states`](@ref DataBrowserAPI.client_states). To draw them as another window changed them, the client
subscribes to the address of each state.

A second `subscribe` with the same `id` replaces the first. When a client disconnects, the host
ends its subscriptions.

### Reading

A read asks for a part of the value at an address. The value is any Julia value: the items of an
input, the [`data`](api.md) of one of these items, the result of a computation, or what a view
wrote. The reply names the *kind* of the value in `kind`, and the kind says what a part is:

| `kind` | The value is | The request names | The reply holds |
| --- | --- | --- | --- |
| `table` | a Tables.jl table, such as a `DataFrame` that is the data of an item, or a list of the workspace, such as `errors` | for data, `rows`; for a list, `range`, the positions of its entries; and `columns`, a list of names | `table`; `total`, the number of rows or entries; `columns`, the names of all its columns |
| `array` | any other array | `ranges`, a range for each dimension, where null is the whole dimension | `values` and `shape`; `ranges`, the ranges read; `size`, the size of the array |
| `text` | a string | `range`, a range of bytes | `text`, the characters that start in the range; `range`, the bytes that they take; `total`, the number of bytes |
| `bytes` | a vector of bytes | `range` | `bytes`; `range`; `total` |
| `scalar` | a number, a symbol, a character, `nothing` or `missing` | nothing | `value` |
| `structure` | anything else, such as a struct or a dictionary | `fields`, a range | `fields`, a list with the `name`, the `kind`, the `summary` (the text of a small value, such as `(0.0, 8.0)`, or else the name of the type, after the size for an array) and, for a scalar or a short text, the `value` of each field; `total`, the number of fields |
| `items` | the items of an input | `range`, the positions of the items, and `columns` | `table`, with one entry for each item; `total`, the number of items |
| `views` | the views of the workspace | `range` and `columns` | `table`, with one entry for each view; `total` |
| `representation` | any value, in a request with `mime` | `mime`, a MIME type | `mime`; `bytes`, what `show` writes for that MIME type |

`part` is an open map. It holds:

- The fields that name the part, from the table above. A range is `[first, last]`: the entries
  from `first`, counted from 0, up to the entry before `last`. A range `[first, last, step]` takes
  one entry in every `step`, which reads an array at a reduced resolution. Without a range, the
  reply holds the whole value.

The reply holds `revision`, the revision that the part shows, and `working`, which is true when a
later value is on its way. The reply of a value also holds `type`, the name of its Julia type,
and `representations`, the MIME types that the value can be shown as, among `text/plain`,
`text/html`, `image/svg+xml` and `image/png`. Every value has `text/plain`, so a client can show
a value of any type, such as a function, as the text that the REPL prints.

Every table of a reply, wherever it is, is a MessagePack binary field that holds the table as one
Arrow IPC stream, and the reply lists the path to each in `tables`: the names of the fields, and
the positions in lists counted from 0, that lead to it from the top of the reply, such as
`["table"]` or `["output", "cells"]`. The host writes each column with the Arrow type of its
cells. Numbers, strings, and lists of them keep their type. A column of another type, such as
dictionaries, structs or pairs, and a column whose cells have several types, such as numbers and
strings, hold the JSON text of each cell, and the host marks their Arrow field with the metadata
key `json`. A pair is the list of its two values.

Two other fields are binary too:

- `values` holds the elements of the part of an array as a table with one column, `values`, in
  which the first dimension runs fastest. `shape` is the size of that part.
- `bytes` holds the bytes as they are.

A read takes the time of the part that it returns, whatever the size of the value. The docstring
of `read` in [the API reference](api.md) lists the exceptions.

#### An address continues into its value

After the address of an item, of an output, of a state or of an input, each word of the address
names a part of the value, as the path of a file continues into a folder: the name of a field of a
structure, the text of a key of a dictionary, the name of a column of a table, or the number of an
element of an array. An input continues by the id of one of its items. A word that holds `/` or `%`
writes them as `%2F` and `%25`. A read of such an address gives that piece alone, and a
subscription to it wakes only when the piece changes:

```text
    {"op":"read","address":"view/tree/output"}                  the whole output, a structure
    {"op":"read","address":"view/tree/output/total"}            one field of it, a scalar
    {"op":"read","address":"view/plot/state/limits/1"}          one element of a state
```

#### The data of an item

The address `item/<id>` holds the item with that id, and continues into its `data`, its
`metadata` and its `subitems`. The words after `data` lead into the data:

```text
    {"op":"read","id":7,"address":"item/map%203/data",
     "part":{"ranges":[[0,30],[0,8]]}}                               ─▶
                                                      ◀─ 7: {"kind":"array","type":"Matrix{Float64}",
                                                          "size":[4000,3000],"ranges":[[0,30],[0,8]],"shape":[30,8],
                                                          "values":<binary>,"revision":12,"working":false,...}
```

The data is that of the latest version of the item, which is the result of `read` or of the last
`process` method. The host never waits for the data: while the item is computed, or read from its
store, the reply holds `missing` as a scalar with `working` true, and the address gets a new
revision when the data is there. A subscriber of `item/<id>` gets a new revision each time the item
changes.

With the field `as`, such as `"as":"table"`, the host first casts the value to that kind, and then
gives the part asked for (see [Showing data as another kind](views.md#Showing-data-as-another-kind)).
`type` and `representations` still describe the value itself. The host replies with an error when it
cannot cast the value.

The address `item/<id>/subitems` gives the subitems of the item, whose parts of the data a window
highlights. The reply has the kind `subitems`, and holds `subitems`, one entry for each subitem: its
`id`, and its `indices`, which hold for each dimension of the data the positions of the subitem, as
a list of ranges `[first, last, step]` that are sorted and do not overlap. A subitem is made by the
output of a view when a user selects a part of the data (see [Writing](#Writing)), or by a script,
as `workspace["peak"] = view(item, 3:5, :)` in Julia. The read takes the time of the number of
subitems and of their ranges, whatever the size of the data. A change of the subitems of an item is
a change of the item, so a client that subscribes to `item/<id>` reads again:

```text
    {"op":"read","id":8,"address":"item/a.csv/subitems"}   ─▶
                                ◀─ 8: {"kind":"subitems","revision":14,"working":false,
                                    "subitems":[{"id":"view/data/selection/a.csv","indices":[[[2,5,1]],[[0,2,1]]]}]}
```

Here the subitem holds the rows 3 to 5 and both columns, after a write of
`{"a.csv":[[3,4,5],":"]}`.

#### The values at each address

| Address | `kind` | The value |
| --- | --- | --- |
| `views` | `views` | one row for each view, with the columns `id`; `label`, the name that a client shows for the view; `kind`; `inputs`, `outputs` and `state`, each the JSON text of an object from the name of a field to its address; `follows`, the same from the name of each input that follows a value to the id of the selection or item that it follows, or to the address of another value, such as the output of a view; `selects`, the same from the name of each output that holds a selection to an object with its `id` and with `of`, what it holds: `items`, or `parts` of their data; and `messages`, the names of the messages that the view takes |
| `viewtypes` | `table` | one row for each view type that `view.add` can add, sorted by kind, with the columns `type`, the name of the type with its modules, such as `DataBrowserPlots.MakieView`, and `kind`. It lists the view types of the code loaded in the host, so a type that a script defines joins it; it gets a new revision when a method is defined |
| `commands` | `table` | one row for each command of the project, with the columns `name` and `title`; it gets a new revision when a method is defined in the host |
| `client/<client name>/<setting>` | `text` | a setting of a client, as JSON text; a scalar null before the first write |
| `config` | `text` | the settings of the project as JSON text, such as `{"save":true,"cache_memory_limit":"1 GB"}`; a `write` takes the settings to change |
| `modules` | `text` | the modules that the user can switch off, as the JSON text of an object with the name of each, such as `Colors`, or `pulse.jl` for a file in `mods`, and whether it is on; a `write` takes those to switch, such as `{"Colors":false}` |
| `mods` | `table` | one row for each Julia package that draws views of its own, with the columns `name`, the name of the package, and `source`, the text of its JavaScript file, which a client loads as a mod |
| `status` | `text` | how far the workspace has got, as the JSON text of an object: `level`, `label` and `detail` of `workspace_status`: when `level` is `error`, `label` says what failed, such as `Source Error`, and `detail` why; `busy`; `finding`, true while the source lists its source items; `sources` and `read`, the source items found and read; `items`; `completed` and `total`, the calls done and asked for; `errors`, the number of failures; `workers` and `working`, the workers and those with a job now; `heap`, the bytes in use in the Julia heap of the host |
| `types` | `table` | one row for each type of value that a computation takes: a read takes a source item, a call of `process` takes an item. The columns are `type`, the name of the type: for an item type, its `label`, and types of one name share a row; `read` and `reads`, the reads done (current or failed) and all of them; `processed` and `processes`, the same for the calls of `process`; `failed`; and `seconds` and `jobs`, the time of the jobs of this session and their number |
| `pictures` | `text` | the view that the hidden window has to draw, as the JSON text of an object with `view`, its id, `width` and `height`, or an empty text. See [Pictures of the views](#Pictures-of-the-views) |
| `errors` | `table` | one row for each computation that failed, ordered by `id`, the item that it gives or the source item that it reads; the other columns are `call`, `read`, `process` or `evaluate`; `summary`, the error: the second line of the message, after the line that names the call, as in `Failed to read a.csv from DirectorySource("data")`; and `message`, with the stack trace |
| `timeline` | `table` | one row for each second of the last 10 minutes, oldest first: what the engine did in it. `time` is the end of the second, counted from the opening of the workspace; `reads` and `processes` count the reads and the calls of `process` that ended; `workers` is the number of workers that ran a job, on average; `bookkeeper` the seconds of work of the bookkeeper, and `pass` its longest pass; `gc` the seconds of the garbage collector; `queued`, `given` and `unwritten` the longest queues: computations ready to run, jobs at the workers, and results that wait for their stores; `gap` the longest time in which work remained and the items were not published. The other columns are described in `Timeline.jl` |
| `inbox` | `items` | one entry for each source item whose read has given no result yet, in the order of the source, with the columns of the items of a tree view; the read takes `range` and `columns` |
| `failed` | `items` | one entry for each source item whose read failed, in the same form |
| `tags` | `table` | one row for each tag, the highest priority first, with the columns `name`, `color`, as `"#rrggbb"`, and `priority` |
| `metadata` | `table` | one row for each metadata key, in alphabetical order, with the columns `key`; `number`, whether its values are numbers; and `range`, whether Julia reads them from text and compares them, as numbers and dates |
| a view, such as `view/metadata` | `view` | `view`, the view as saved in `databrowser.toml`: an object with the view as it was declared under `view`, with the name of its type under `type`; its `label`; and the value written to each output and state, under `output` and `state`. It gets a new revision when a value of the view is written |
| an input, such as `view/metadata/input/items` | `items` | one row for each item, with the columns `id`, `label`, `groups`, `tags`, one for each metadata key of the workspace, and `readiness` |
| the output of a view, such as `view/tree/output` | `output` | `output`, what the view shows, whose tables `tables` lists as for any reply. See [The output of a view](#The-output-of-a-view) |
| the code of a view, such as `view/plot/code` | `table` | one row for each piece of the code of the project that makes what the view shows: `file`, the path of its file, from the folder of `databrowser.toml` when it is in there, or an empty text; `line`, the line where it starts; and `text`. A view that comes with DataBrowser has no rows |
| when the code of a view runs, such as `view/plot/run` | `run` | `mode`, which is `continuous` when the code runs at each change, or `single` when it runs only at the message `Start`; and `state`: `current`, `behind` when something changed since the last run, or `running`. A write of a mode chooses it. The mode of a code view says when a value of a variable may start a run, and `behind` means that a value waits for one. Only the views whose column `messages` in `views` has `Start` and `Stop` have this address |
| an item, such as `item/a.csv` | `structure` | `data` and `metadata` of the latest version of the item |
| the data of an item, such as `item/a.csv/data`, or a piece of it | the kind of the data | a part of the data; for an item that failed, the kind `failure`, with `message`, the text of the error |
| the subitems of an item, such as `item/a.csv/subitems` | `subitems` | one entry for each subitem |
| a piece of a value, such as `view/tree/output/total` | the kind of the piece | the piece |
| an output that holds a selection | `array` or `structure` | the ids of the selected items, as an array, or for parts, one field for each item with the indices of its part; empty when nothing is selected |
| any other output, or a state | the kind of what was written | a scalar null for an output that was never written |
| the label of a view, such as `view/tree/label` | `text` | the label |
| a file of the project, such as `file/plots/plot.jl` | `text` | the text of the file at that path from the folder of `databrowser.toml`; an empty text when the file does not exist. It gets a new revision each time the file changes on disk, also when a text editor saves it |

For example, the row of a tree view with the id `tree` in a read of `views` holds:

```text
    id        tree
    label     tree
    kind      tree
    inputs    {}
    outputs   {"selection":"view/tree/selection"}
    state     {"expanded":"view/tree/state/expanded","failed":"view/tree/state/failed","range":"view/tree/state/range","columns":"view/tree/state/columns","group":"view/tree/state/group","groupby":"view/tree/state/groupby","sort":"view/tree/state/sort","filter":"view/tree/state/filter","search":"view/tree/state/search","collapsed":"view/tree/state/collapsed"}
    follows   {}
    selects   {"selection":{"id":"view/tree/selection","of":"items"}}
```

### The output of a view

A read of `view/<id>/output` gives what the view shows, as `output(workspace, view)` returns it in Julia (see
[Reading what a view shows](views.md#Reading-what-a-view-shows)). The request can give values to the states of the view, such as
the part on screen, for this read alone. Each other state, such as the sort, has the value written last:

```text
    {"op":"read","id":9,"address":"view/tree/output","part":{"range":[100,150]}}   ─▶
                              ◀─ 9: {"kind":"output",
                                  "output":{"total":4210,"items":<Arrow IPC stream>},"tables":[["output","items"]],...}
```

| `kind` of the view | The output |
| --- | --- |
| `tree` | `total`, the number of items that the tree shows, and the table `items`, one row for each item in `range`, with the columns `id`, `label`, `depth`, `group`, `expanded`, `count`, `readiness`, `passes` and `color`. With `group`, the id of a group, the items are its members |
| `metadata` | `total`, the number of items; `names`, the names of all the columns; and the table `cells`, one row for each item in `range`, with the columns asked for in `columns` |
| `code` | `pieces`, a list of pieces of code, each with its `file`, `line`, `text` and `variables`, as at the address `view/<view id>/code`, and with `colors`, which characters are a keyword, a string and so on. For a script, a Julia file that no other code loads, `script` has the `message` and the `line` of the `error` that ended its last run |

The read fails when the view has no state of a name in the request. The address gets a new revision when the items of
an input of the view change, or any item for a view without inputs, and when a state of the view is written.

### Writing

A `write` gives a new value, with a new revision, to an output, to a state, to the label of a view or to a setting of a client. An empty label gives the view its default name again, such as `Plot`. A write to a file of the project, such as `file/plots/plot.jl`, saves the text as the file, and makes its folder when needed. The
host sends no reply, and the subscribers of the address get the new revision. `value` is any JSON
value. A state takes it made into the type of its field in Julia, such as a range `[first, last]` for
`range`, or the text of a SQL `ORDER BY` for the state `sort`, such as `"pulse DESC, label"`, and a SQL condition for the state `filter`, such as
`"pulse >= 2 AND contains(wafer, 'w1')"`. A
list of pairs in Julia is a list of lists of two values in JSON, and a struct is an object with a member for each
field.
A write to an input chooses what the view follows: `value` is the address of a selection, an output, an item, the
code of a view or a file, or a list of the addresses of items, which the input keeps.

A write to an output that holds a selection changes the selection, and with it every view that
shares or follows it (see [Selecting items](views.md#Selecting-items)). The column `selects` of
`views` says which of two forms the output takes:

- `items`: a list of ids, as a tree or a table writes: `["a.csv","b.csv"]`;
- `parts`: for the id of each item, a list with one index for each dimension of its data, as a value
  view writes: `{"a.csv":[[3,4,5],":"]}` for rows 3 to 5 with all the columns. An index is a list of
  positions, `":"` for all of them, or an object with the name of its type under `type`.

Every output that shares the selection gets a new revision, and a read of it gives the selection in
the same form. When a script selects something with `select!`, the outputs change in the same way.

Each client keeps its settings at the addresses `client/<client name>/<setting>`, under a name that
it chooses, and `databrowser.toml` has a section for each client. The host keeps a setting as the
client wrote it and returns it in a read as JSON text. For example, DataBrowserLive keeps which windows
it shows, and where, at `client/DataBrowserLive/layout`, as a tree of splits that
`lib/DataBrowserLive/README.md` describes.

`status`, `types`, `errors`, `inbox`, `failed`, `tags` and `metadata` get a new revision at each
change of the workspace, and `timeline` each second.

### Requesting

A `request` asks a host to do something that is no write of a value. `address` names what the
request is about; `name` names what to do, such as `terminal.start`; and `arguments` is a map.
The host answers with the `result`, or with an error.

```text
    {"op":"request","id":4,"address":"terminal/shell",
     "name":"terminal.start","arguments":{"command":"sh"}}    ─▶
                                                      ◀─ 4: {"result":{...}}
```

The desktop app DataBrowserLive has the requests that [Terminals](#Terminals) and [Windows](#Windows)
list, and the Julia host those
that [Adding and removing views](#Adding-and-removing-views), [REPLs](#REPLs) and
[Plot windows](#Plot-windows) list.

### Errors

When a subscription, a read, a write or a request fails, the host answers its `id` with
`{"op":"error","message":"..."}`, and a write without an `id` gets that answer for the `id` 0. So
a client that sends a write with an `id` learns why the host refused it, such as a setting of
`config` that is no size. A message
fails when its address names no value, when the host does not have its `op`, or when the
operation itself throws. The connection stays open after an error.

### Terminals

The terminal server owns the addresses that start with `terminal/`. A terminal with the id `x`
has five of them:

| Address | A read gives | A write | Gets a new revision when |
| --- | --- | --- | --- |
| `terminal/x/output` | the bytes that the process printed, as the kind `bytes` | | the process prints; the revision is the number of bytes printed so far |
| `terminal/x/screen` | a snapshot of the screen and the scrollback, as the kind `snapshot` | | the process prints |
| `terminal/x/text` | the screen and the scrollback as text without colors, for a program that reads what the user sees | | never; read it again |
| `terminal/x/input` | | sends bytes to the process, as if typed | |
| `terminal/x/size` | a structure with the fields `rows` and `columns` | `{"rows":R,"columns":C}` gives the terminal that size | the size changes |
| `terminal/x/status` | a structure with the field `state`, and `code` or `signal` after an exit | | the process starts or exits |

Every byte of an output has a *position*, the number of bytes printed before it, and positions
only increase. A read of an output names the positions to read in `range`, and one reply holds at
most 4 MiB. In the reply, `range` holds the positions of the bytes that it carries, `total` is
the position after the last byte printed, and `start` is the first position that the server
still keeps: beyond the limit of the terminal, the server drops the oldest bytes. A program lays its
text out for the size of the terminal, so the reply also gives `rows` and `columns`, the size when the
process printed these bytes, and ends where the size changes, with `resized` true. A client gives its emulator that size
before it adds the bytes. A change of size gives the output a new revision, with the same number. A client
therefore follows a terminal by reading, at each new revision, the bytes from the last position
that it read.

The server runs a terminal emulator of its own for each terminal: libghostty-vt, through the
package LibGhostty. The emulator reads all the output, as a client does, and so holds the screen
and the scrollback at every moment. It also answers the questions of the process, such as the place
of the cursor, so a client sends no answers. A read of `terminal/x/screen` gives the state of that
emulator in `bytes`, in the format of libghostty-vt's snapshots, and the position of the output
where it ends in `position`. A client that opens a terminal makes its own emulator from the
snapshot, then reads the output from that position, so it never reads old output.

The `state` of a status is `running`; `exited`; `ended`, for a terminal whose screen the server
restored from an earlier session and that has no process yet; or `absent` when the server does not
hold the terminal. An exit holds the exit code of the process in `code`, or the name of the signal
that ended it in `signal`.

The requests of the terminal server:

| Request | At the address | What the server does |
| --- | --- | --- |
| `terminal.start` | `terminal/x` | starts the process of the terminal `x`, from the arguments `command`, `args`, `folder`, `env`, `rows`, `columns`, `limit` and `outputs`, the folder of its output files; a terminal that runs stays as it is |
| `terminal.open` | `terminal/x` | as `terminal.start`, except for a terminal with a snapshot from an earlier session: its screen comes back, in the state `ended`, without a process |
| `terminal.stop` | `terminal/x` | stops the process, and deletes the output and the snapshot |
| `terminal.attach` | `terminal/x` | as `terminal.start`, and also shows the terminal in the terminal emulator where the program `pid` runs, at the path `terminal`, such as `/dev/ttys003`, or without a path on Windows |
| `terminal.detach` | `terminal/x` | gives the terminal emulator back to the program `pid` of `terminal.attach`, once it shows everything that the process of the terminal printed, and ends that process |
| `server.stop` | `terminal/` | saves the snapshots, stops every process and ends |

The server saves the snapshot of each terminal to a file a few seconds after it prints, and when the
server stops, with the folder that its process was last in. After the server starts again, every
terminal is `absent` until a client sends `terminal.open` for it. Its old screen then comes back
without a process, as a shell cannot outlive the app that ran it; the next `terminal.start` starts a
new process in the saved folder, which prints below the old screen.
The docstring of the package `TerminalServer` describes the server and its files.

The Julia host uses `terminal.attach` for `terminal/main`, the REPL of the terminal where Julia
started, once `open_browser` runs in such a REPL. That terminal and the windows
show the same text and both take keys. The size of the terminal is the one of the side that a person
uses: a client writes `terminal/main/size` only while its window has the keyboard focus, and the
terminal where Julia started takes the size back when it gets the focus. That terminal also answers
the questions of the process, such as the place of the cursor. `terminal.start` and `terminal.stop`
leave such a terminal as it is: it ends with Julia.

### Windows

The desktop app DataBrowserLive owns the address `window/`. A read gives the numbers of the windows
that are open, as the kind `array`, and the revision goes up each time a window opens or closes, so
a host learns when the user closes its window. A window belongs to the connection that opened it,
and closes when that connection closes.

| Request | At the address | What the desktop app does |
| --- | --- | --- |
| `window.open` | `window/` | opens a window on the page of the folder `folder`, or of the address `url`, with the title `title`, and runs the JavaScript `script` in the page before the page's own scripts. `width` and `height` give its size, and nobody sees the window if `hidden` is 1. The result is the number of the window |
| `window.close` | `window/` | closes the window numbered `window` |
| `window.picture` | `window/` | takes a picture of a rectangle of the page in the window `window`, whose corner is at `x` and `y` and whose size is `width` and `height`, in CSS pixels; the result holds the bytes of a PNG file |

### Running a command of the project

A command is a function of the project with a name, which `commands` lists. The request
`command.run` at `commands` runs the command `name` on the view with the id `view`, or on no view
when `view` is left out. The answer comes when the function returns, and holds no result. If the
function fails, the answer is an error with its message. The host answers the other messages of the
client meanwhile.

```text
    {"op":"request","id":6,"address":"commands",
     "name":"command.run","arguments":{"name":"tag-good","view":"tree"}}  ─▶
                                                      ◀─ 6: {"result":null}
```

### Adding and removing views

A client adds a view to the workspace, as `visualize!` does in Julia, and removes one, as
`unvisualize!` does:

| `name` | `address` | What the host does | `result` |
| --- | --- | --- | --- |
| `view.add` | `views` | adds a view of the type `type`, one of those that `viewtypes` lists, made by its keyword constructor with no arguments. With `selection`, the id of a selection, each input that has no items by default follows it, and a view that selects items shares it, unless it is a selection of parts. The view gets the id `id`, which the client chooses; if a view has that id already, the request fails, unless `replace` is true | `{"id": ID}` |
| `view.add` | `views` | adds the view `view`, in the form that a read of `view/<id>` gives, with its label and values, under the id `id`, with `replace` as above | `{"id": ID}` |
| `view.remove` | `view/<id>` | removes the view `id`, with its values | the view as a read of `view/<id>` gave it |
| a message of the view, one of its column `messages` in `views` | `view/<id>` | sends the view the message, whose fields have the values in `arguments`, as `send` does. `Start` runs the view once, and `Stop` ends that run | what the view answers |
| `viewtype.describe` | `viewtypes` | adds the view type `type`, which has no Julia code, as `describe_view!` does: `state` gives the starting value of each state by its name, `kind` the kind of its views, which is `type` when not given, and `file` the path of the file of the project that draws them, whose code a code view can show. `viewtypes` lists it from then on, and `view.add` adds views of it | `{"type": TYPE}` |
| `part.change` | `file/<path>` | changes the part of the code that a view in a code view stands for. `first` and `last` are its first and last character in the file, counted from 1, and `version` the version of the file in which the client counted them, as the piece in the output of the code view gives it. `state` has the new values of the states of the view, or `new` the new code of the part. With `trial` true, the views run with the new code and the file stays as it is. If Julia has not loaded the file, a trial changes the file too. The request fails if the file has another version now | `{"text": TEXT, "sample": SAMPLE, "version": VERSION}`: the new code of the part, what stands after it, such as a color, and the version of the file after the change |

```text
    {"op":"request","id":5,"address":"views",
     "name":"view.add","arguments":{"type":"DataBrowserPlots.MakieView","id":"makie1",
                                   "selection":"view/tree/selection"}}  ─▶
                                                      ◀─ 5: {"result":{"id":"makie1"}}
```

The table `views` then gets a new revision. The new view is saved in `databrowser.toml` as any
other view, so it stays after a restart.

A client copies a view by reading it at `view/<id>` and adding what it read. It brings back a view
that it removed by adding the result of `view.remove` under the old id:

```text
    {"op":"request","id":6,"address":"view/makie1","name":"view.remove","arguments":{}}  ─▶
                ◀─ 6: {"result":{"view":{"type":"DataBrowserPlots.MakieView",...},
                                                        "state":{"plot":"I–V",...},...}}
    {"op":"request","id":7,"address":"views",
     "name":"view.add","arguments":{"view":{"view":{...},"state":{...}},"id":"makie1"}}       ─▶
                                                      ◀─ 7: {"result":{"id":"makie1"}}
```

### REPLs

A *REPL* with the id `x` is a Julia REPL that runs in the process of the workspace, on the terminal
`terminal/x` of the desktop app, which a client shows as any other terminal. The host makes that
terminal with `terminal.start` when it starts the REPL. The process in the terminal is a *relay*, a
small process that passes the keys to the REPL and prints its text. The REPLs end with the process of
the workspace. After Ctrl+D, the status of the terminal is `exited`. The requests for a REPL go to the host:

| `name` | `address` | What the host does |
| --- | --- | --- |
| `repl.start` | `repl/x` | starts the REPL `x`, with the size `rows` and `columns`; a REPL that runs stays as it is |
| `repl.stop` | `repl/x` | stops the REPL at its next prompt, and stops its terminal |

An agent runs code in the REPLs over plain HTTP, at the address of the WebSocket with `http` in place of `ws`. The shells of
DataBrowserLive hold it in the variable `DATABROWSER_URL`. A read of that address gives the guide for agents. There it also
gets a picture of a view.

The key Ctrl+C stops the evaluation when it next waits, as in `sleep`, or prints. The REPL of the
terminal where Julia started is the terminal `terminal/main` of [Terminals](#Terminals).

### Paired devices

The button "Pair device" of DataBrowserLive, or `DataBrowser.pair_device(workspace)`, lets a phone open the
workspace through Tailscale, a private network between the devices of the user. A client shows the pairing from the text at the
address `pairing`, a JSON object. Its field `step` says what comes next: `install`, `start` and `https` are for the user to
do in Tailscale, `ready` means that the pairing can start, and `paired` comes with the `address` that the
phone opens and the number of `devices` that are connected.

| `name` | `address` | What the host does |
| --- | --- | --- |
| `pairing.start` | `pairing` | starts the pairing, or shows the step that is missing |
| `pairing.stop` | `pairing` | stops the pairing, and every paired device loses the workspace |
| `pairing.check` | `pairing` | looks at Tailscale again |
| `pairing.open` | `pairing` | opens the webpage where the user does the present step |

### Pictures of the views

Only a client knows how a view looks. So when an agent wants to see a view, the host opens a window of the desktop app that
nobody sees, with the page of DataBrowserLive, and that page follows the address `pictures`:

```text
host ── pictures: {"view": "wave", "width": 800, "height": 600} ──▶ hidden page: draws the view in its top left corner
host ◀── picture.ready ──────────────────────────────────────────── hidden page: has nothing left to draw
host ── window.picture ──▶ desktop app
host ◀── a PNG file ────── desktop app
```

| `name` | `address` | What the host does |
| --- | --- | --- |
| `picture.ready` | `pictures` | takes the picture of the view that the page drew for the `revision` of `pictures`. `complete` is false if the view still waited for something, such as an item that is processed, and `errors` lists the errors of the page, one text for each |

### Plot windows

A *plot window* is a window of a client that shows a `MakieView` or a `GraficoView`, and the host
keeps a figure for each one, so each window has its own size and zoom. WgpuMakie turns the figure
into messages, and the client draws it by giving these messages to the viewer of WgpuMakie.

A plot window uses the address of the output of its view, such as `view/plot/output`, and adds the
field `window` to each of its messages: an id that the client chooses, such as `w`. Its
subscription opens the window, with the size `width` and `height` in `part`, and the end of the
subscription closes it and deletes its figure. When a client disconnects, the host therefore
closes its plot windows.

A window of a `GraficoView` also has a *plot editor*, a second figure with the controls that change the plot. It has the address
`view/plot/output/editor`, where the same messages work, with the id of the same window. The client
subscribes to it while the status of the window has `editing`, and shows it beside the first figure.

| Message | `part` or `value` | What the host does |
| --- | --- | --- |
| `subscribe` | `part`: `width` and `height` | opens the window `w` for the view, with a figure of that size; at each new message and each new status, the answer is the reply to a read, with the messages that came after those of the last answer |
| `read` | `part`: `from` and `opened` | gives the status of the window, as the kind `messages`, and the messages from the `from`th, counted from 0 |
| `write` | `value`: `confirmed` and `opened` | deletes the messages that the viewer has drawn, the first `confirmed` ones |
| `write` | `value`: `input` and `opened` | gives the figure the bytes of a message from the viewer, such as a turn of the mouse wheel |
| `write` | `value`: `width` and `height` | makes the next figure with that size; the viewer itself tells the figure on screen its size, as an `input` |
| `write` | `value`: `editing` | shows the plot editor of a `GraficoView`, or hides it, for each client that reads the status |

`width` and `height` are in logical pixels. The viewer chooses how many pixels of its screen it
draws for each one, so the figure stays the same when the window moves to another screen.

Each message builds on those before it, so the viewer needs all of them, in order. The host keeps
a message until the client confirms it, so a client that missed one, for example because its viewer still
opened, can read it with `from`, the number of messages that it has, and `opened`:

```text
    client                                                       Julia host
      subscribe view/plot/output, window w,
                "part":{"width":800,"height":600}       ─▶  opens the window w
                                                        ◀─  "revision":4, "state":"drawn", "messages":[...],
                                                            "range":[0,4], "start":0, "opened":7215
      gives the 4 messages to the viewer
      write view/plot/output, window w,
            {"confirmed":4,"opened":7215}               ─▶  deletes the 4 messages
```

While the client has several messages to confirm, the host holds back the changes of the figure, such
as new points or axis limits, and combines them. It then sends them as one message, with the latest
values. A client that draws slowly therefore gets fewer messages, and always the last change.

In the reply to a read, `range` tells which messages it carries, `total` is the number of messages
so far, and `start` is the number of messages that came before the current figure. The host draws
a new figure when the items, the plot or its code change, and deletes the messages of the figure
before it. Each figure therefore has its own `start`: when a reply has another `start` than the
figure on screen, the client starts its viewer again with the messages from `start`.

`opened` is a random number that the host gives each opening of a window. A client that connects
again sends its subscriptions again, and a host that started again opens the window anew, with
another `opened` and messages counted from 0. A read whose `opened` differs from that of the window
therefore gets the messages of the whole figure, from `start`, and a `confirmed` or an `input`
whose `opened` differs changes nothing.

The reply also holds the status of the window: `state`, `message`, `failed`, `failures` and `editing`.
`state` is one of these:

| `state` | Meaning |
| --- | --- |
| `loading` | the host waits for the items, or draws the figure |
| `no plot` | the window has no items, every item failed, or no plot draws them; `message` says why, and is empty for a window without items |
| `failed` | the plot threw an error, and `message` is its first line |
| `drawn` | the window has a figure |

`failed` lists the items that failed, each as its label and one line that says why it failed. The list
holds 100 items at most, and `failures` is the number of all the items that failed.
`editing` says whether the window shows its plot editor. The host turns it on for a plot without lines,
such as the empty one of a new `GraficoView`.

`openViewer` in `web/page.js` of WgpuMakie is the viewer for a web page: it draws the messages
on a canvas, and turns the mouse, the keyboard and the fingers of the user into messages for the
input. It follows the size of its element and the pixels of the screen. Makie then zooms and pans the
figure in Julia, as in a window of its own.

## Writing a renderer

DataBrowserLive draws each view with the renderer of its kind. A renderer is a function that
draws one view into an element of the page:

```ts
type Renderer = (el: HTMLElement, rt: Runtime, view: View) => void
```

- `el` is the element of the window that shows the view.
- `view` holds the `id` and the `kind` of the view, and `inputs`, `outputs` and `state`, which map
  the name of each field of the view to its address. For a `MetadataTable`, `view.inputs.items` is
  the address of its input `items`.
- `rt` is the *runtime client*, the object through which the renderer reaches the workspace. It
  has the four operations of the protocol:

| Function | What it does |
| --- | --- |
| `rt.subscribe(address, f, window)` | calls `f(revision)` with the current revision of `address`, and again at each new revision. `f` gets the latest revision only, and the runtime client waits for a call of `f` to end before the next call. `rt.subscribe` returns a function that ends the calls. With `window`, `{ id, part }`, the subscription opens a window of this client in the host, such as a [plot window](#Plot-windows), and its end closes it. |
| `rt.read(address, part, window)` | sends a read and returns a promise of the reply. `part` holds the fields of the request that name the part, such as `{ rows, columns }` or `{ ranges }`. In the reply, `kind` says which fields it has; `table` is an Arrow table, `values` an array and `bytes` a `Uint8Array`. A read that fails rejects the promise. With `window`, the id of a window, the read reaches that window. |
| `rt.write(address, value, window)` | sends a write, and returns at once. With `window`, the write reaches that window. |
| `rt.request(address, name, arguments)` | sends a request and returns a promise of its result. A request that fails rejects the promise. |

`renderer(kind, draw)` adds a renderer to the client. The renderer below draws a view of the
kind `note` that has a state `text`:

```ts
import { renderer } from './renderer'

export default renderer('note', (el, rt, view) => {
  view.follow(['text'], () => (el.textContent = view.state.text))
})
```

`view.follow` calls the function once it has the value of each named state, and again after each change, whether
this window, another one or a script made it. `view.write({ text: 'New' })` changes the state in this window at once and
in the workspace. Both also take `selection`, what is selected in the view. The file `src/state.ts` explains how they keep
several windows the same.

The file of a renderer goes in `lib/DataBrowserLive/web/src`, and `src/main.ts` imports it, as it
imports `./metadata`. From then on, the client draws every view of that kind with it, and the command
`window.open-view` offers `New note` once the host also has a view type of the kind `note`. A view
whose kind has no renderer shows the name of its kind in its window.

### The metadata table renderer

`lib/DataBrowserLive/web/src/metadata.ts` draws the kind `metadata`, which is declared in Julia with the
input `items`, the output `selection`, and states such as `range`, `order` and `sort`. The
renderer holds only the rows and the columns on screen, so a table of any size costs the same.
It uses each part of the view in one place:

```text
    view.output ───────────── rt.subscribe ────────▶ draw, at each new revision
                              output, the items on screen
    the state range ───────── rt.read, once ───────▶ where to start
    each other state ──────── view.follow ─────────▶ which columns to show, where, how wide,
                                                     and sorted by which ones
    the selection ─────────── view.follow ─────────▶ which rows to mark as selected
    a sorted, resized, ────── view.write ──────────▶ the states
      moved or hidden column
    a scroll ──────────────── rt.write ────────────▶ the state range
    a click on a row ──────── view.write ──────────▶ the selection
```

Its function `draw` reads the rows that fit in the element, starting from the scroll position,
and only the columns on screen:

```ts
const first = Math.floor(top / ROW_HEIGHT)
const found = await output(rt, view.output, {
  first: first + 1, // the states count the items from 1
  count: Math.ceil(el.clientHeight / ROW_HEIGHT) + 1,
  columns: [...new Set(['id', ...placed.map(column => column.name)])],
})
```

The function `output` of `runtime.ts` reads the output of a view. The renderer learns the names of all the columns
from `names`, in a read of no items, `{ count: 0 }`, at each new revision of the output. A field of `found.cells` with
the metadata key `json` tells the renderer to read its cells as JSON. `found.total` gives the height of the whole table,
which the scroll bar needs, although the element holds only the read rows. The renderer calls
`draw` after each new revision of `view.output`, after a scroll, and after a change of the
size of the element.

A click on a row writes the ids of the selected items to the output, with
`view.write({ selection: ids })`. The selection holds ids, which keep their meaning
when the rows change. The renderer also follows it, with `view.follow(['selection'], draw)`, because the host or another
view can write it too.

The renderer follows each state in the same way. For
example, when a person moves a column, the renderer writes the new order with
`view.write({ order })`: the workspace keeps it, and every window of the view shows
it. The host sorts the items, so after a click on the name of a column, the renderer writes the state
`sort`, which gives the output a new revision, and reads the items on screen again.

When a window closes, the client ends the subscriptions that its renderer made through `rt`.

### Showing the data of items

A *data view*, such as a `TableView`, shows the data of each item of its input `items`, whatever
its type. In Julia, a data view is a type whose `output(value, view)` turns one value into what a
client draws. A `SmartView` is a data view that routes each value to another one: the data view that
the user chose for the type of the value, kept in its state `views`, or else the one that
`AbstractDataView(value)` gives. Every data view has the kind `data`. Its output lists the items, and
continues by the id of an item into what the view shows of its data:

| Address | The value |
| --- | --- |
| `view/{view}/output` | `total`, the number of items, and `items`, the id and label of each item in the state `range` |
| `view/{view}/output/{item}` | the output of the data view that shows the data of the item, read in parts |

A read of `view/{view}/output/{item}` gives, beside the part, `shown`: `view`, the name of the data
view that shows the value; `type`, the type of the value; `views`, the data views that a `SmartView`
can choose for the value; `itself`, whether the output is the data itself; and `state`, the data view
with the value of each of its states.

`lib/DataBrowserLive/web/src/data.ts` is the renderer of the kind `data`. It draws one section for
each item, with its label and the type of its data. Each section subscribes to the address of its
item, which gets a new revision only when the item or its data view changes. A *display*, the client
part of one data view, draws the output below them:

| Display | What it shows | What it reads |
| --- | --- | --- |
| `TableView` | a table, or a grid of the first two dimensions of an array | the rows and columns, or the elements, on screen |
| `ImageView` | the PNG or SVG image of the value, or an array with one pixel for each element | the image, or the elements of the array, with a step when it has more than 1024 in a dimension |
| `TextView` | a text, bytes in hexadecimal, or a single value | the text in pieces as it scrolls, or the first bytes |
| `PageView` | the HTML page of the value, in a sandboxed frame | the page |
| `StructureView` | one line for each field, which opens to show the value of the field | the first 200 fields, and each open field, at the address of the item followed by the name of the field |

`data.ts` first reads the output with a part that has no entries, to learn its kind and size. A new
display needs one call of the function `display`, with the name of its data view. This one draws
the output of a data view `JSONView` as JSON:

```ts
import { display, element } from './data'
import { whole } from './runtime'

display('JSONView', {
  draw: (body, { read }) => async () => body.replaceChildren(element('pre', '', JSON.stringify(whole(await read({}))))),
})
```

`draw` returns the function that draws the value again after a new revision. In a `SmartView`,
the title of each item has a button that picks another data view among `views`, or "Automatic". The
choice is a write to the piece of the state `views` for the type of the value, such as
`view/data/state/views/Matrix%7BFloat64%7D`, and `null` removes it.

The state `expanded` of a `StructureView` holds the keys of the open fields. In a `SmartView`, it is
part of the data view that the state `views` keeps for the type of the value.

`rows.ts` selects rows. A person selects the rows of a table with the mouse, and the view writes
them to its output `selection` once, at the release of the mouse: `{"a.csv":[[3,4,5],":"]}` for rows
3 to 5 with every column, counted from 1, `{"a.csv":[":",":"]}` for every row, and `{}` for none. A
view without this output selects no rows, and neither does a table that is a cast of the data or a
field of it. In each table and grid that shows the data of an item, the view also tints the cells of
the subitems of the item: those that a view selected, in this window or another one, and those that
a script made. It reads `item/<id>/subitems` once for each revision of the entry, and looks up the
cells on screen in the ranges of each subitem.

### Connections that close

The page tries to connect to the host again every 200 ms after its connection closes. On the
new connection it subscribes again to every address, so every subscriber is called again, and it
sends again each read and each request that has no reply yet. A write made while the connection is closed is lost.
