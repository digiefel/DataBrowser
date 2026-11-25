# Views

A *view* is a declaration of something that a client can show, such as a table of the selected
items, a tree of every item, or a plot. You declare a view in Julia and add it to a workspace. The
workspace then holds the view, with its values, whether or not anything shows it. A *client* is a
program that shows views, such as the desktop application DataBrowserLive, and a *renderer* is the
part of a client that draws one kind of view.

```text
    your script                     the workspace                        a client
    ───────────                     ─────────────                        ────────
    visualize!(workspace, view) ──▶ the views, with the value     ◀──▶  one renderer for each
    subscribe, read, write!    ◀──▶ and the revision of each of         kind of view: table,
                                    their inputs, outputs and           tree, plot, terminal
                                    states
                                         │
                                         ▼
                                    databrowser.toml
```

The examples of this page continue the script `examples/live.jl` of the repository, which opens a
workspace on a folder of CSV files and selects them:

```julia
using DataBrowser                       # the project, the workspace and the browser
using DataBrowserAPI, DataBrowserCore   # the view types, and the functions that read and write views
using DataBrowserPlots: PlotView
using CSV
using DataFrames: DataFrame

project = define_project("Live")
register_item!(project, :iv;
    detect=file -> endswith(file.filename, ".csv"),
    read=file -> DataFrame(CSV.File(file.filepath)),
    label=(data, metadata) -> metadata[:filename],
)

workspace = open_workspace(project, "test/fixtures/TASE"; cache=false)
wait_workspace_idle!(workspace)
files = filter(endswith(".csv"), query_items(workspace))    # the ids of the items read from the files
select!(workspace, files)
```

## Declaring a view

A view is a struct whose supertype is `AbstractView`. Each field of the struct is one of three
things, and the type of the field says which:

- A field of type `ViewInput` is an *input*: a list of items that the view shows. The field holds
  where these items come from, for example the selection of the workspace.
- A field of type `ViewOutput` is an *output*: a value that the view writes, such as the ids of the
  items that a person selects in it.
- A field of any other type is *state*: a value that the workspace keeps for the view, such as how
  far a table is scrolled. The field holds the first value of the state.

`TableView`, the table that DataBrowser provides, has one input, one output and six states:

```julia
struct TableView <: AbstractView
    rows::ViewInput                 # input: the items, one row for each
    selection::ViewOutput           # output: the ids of the items selected in the table
    scrollTop::Float64              # state: how far the table is scrolled, in pixels
    widths::Dict{String,Float64}    # state: the width of each resized column, in pixels
    order::Vector{String}           # state: the names of the columns, in the order to show them
    hidden::Vector{String}          # state: the names of the columns that the table does not show
    sortBy::String                  # state: the name of the column that the table is sorted by
    descending::Bool                # state: whether the largest cell comes first
end
DataBrowserAPI.kind(::Type{TableView}) = :table
```

A client writes the states as a person scrolls the table, sorts it, or resizes, moves or hides a
column.

The method of `kind` gives the *kind* of the view, a name such as `:table`. A client draws each
view of a kind that it has a renderer for, so two view types of the same kind share a renderer.
Every view type defines this method.

You declare a view type of your own in the same way. The view below has an input and a state:

```julia
struct NoteView <: AbstractView
    items::ViewInput
    text::String
end
DataBrowserAPI.kind(::Type{NoteView}) = :note
```

A client shows a `NoteView` once it has a renderer for the kind `note`;
[the runtime interface](runtime-interface.md#Writing-a-renderer) describes how to write one.

DataBrowser provides five view types:

| View type | Kind | Input | Output | State |
| --- | --- | --- | --- | --- |
| `TableView` | `:table` | `rows` | `selection` | `scrollTop`, `widths`, `order`, `hidden`, `sortBy`, `descending` |
| `TreeView` | `:tree` | `items` | `selection` | `expanded`, `failed`, `scrollTop` |
| `PlotView` | `:plot` | `items` | | `plot`, `url` |
| `ValueView` | `:value` | `items` | | `image`, `expanded` |
| `TerminalView` | `:terminal` | | | `command`, `args`, `folder`, `env`, `limit`, `scrollBack` |

A `TableView` shows one row for each item of its input, with the metadata of the item in the
columns. A `TreeView` shows items as a tree in which each group holds its members. A source item
whose read has given no result yet shows in no tree, but in the list at the address `inbox`;
one whose read failed shows in the list at `failed`, and in the tree when its state `failed` is
`"show"` or `"only"`. A `PlotView`
shows a plot that `register_plot!` added for the type of its items. A `ValueView` shows the data
of each item, which is a value of any type: a table, an array, a text, a struct, or a function.
A `TerminalView` shows a process, such as a shell; [Terminals](#Terminals) describes it.

## Adding a view to a workspace

`visualize!(workspace, view; id)` adds a view to a workspace under an id, and returns the id:

```julia
visualize!(workspace, TreeView(); id="tree")
visualize!(workspace, TableView(); id="table")
visualize!(workspace, PlotView(); id="plot")
```

The id names the view from then on, and it cannot hold a `/`. Without `id`, the view gets its kind
and a number, such as `table1`.

When the workspace already has a view with the same id, the new view replaces it, and each output
and state keeps the value that it had under the same name. A script that runs at each start
therefore gives each of its views an id: the views then keep the values of the last session.

## Where the items of an input come from

The value of an input is a list of items. The field of the input holds one of four values, which
says where the list comes from:

| Value of the field | The items of the input |
| --- | --- |
| `LiveSelection()` | the items selected in the workspace; the input follows the selection as it changes |
| `FixedItems(ids)` | the items with the ids `ids`, whatever the workspace selects |
| `AllItems()` | every item of the workspace |
| `Link(view, output)` | the items whose ids were written to the output `output` of the view with the id `view` |

`TableView()` and `PlotView()` take `LiveSelection()` unless you give another value, and
`TreeView()` takes `AllItems()`. In a tree, `AllItems()` puts the items that are in no group at
the first level, so every other item shows under its groups.

```julia
visualize!(workspace, TableView(; rows=FixedItems(files[1:1])); id="reference")
```

A *link* makes an input of one view take the value of an output of another view. The two tables
below are linked: the table `picked` shows the items that a person selects in the table `all`.

```julia
visualize!(workspace, TableView(; rows=AllItems()); id="all")
visualize!(workspace, TableView(; rows=Link("all", :selection)); id="picked")
```

```text
    view "all"                                   view "picked"
    ┌───────────────────────┐                    ┌───────────────────────┐
    │ input  rows           │◀── AllItems()      │ input  rows           │◀─┐
    │ output selection      │──┐                 │ output selection      │  │
    │ state  scrollTop      │  │                 │ state  scrollTop      │  │
    └───────────────────────┘  │                 └───────────────────────┘  │
                               └────── Link("all", :selection) ─────────────┘
```

The link is the only connection between the two views. While the output was never written, the
linked input has no items.

## Outputs that select in the workspace

An output declared with `ViewOutput()` only keeps the value written to it. An output declared with
`ViewOutput(LiveSelection())` is also the selection of the workspace: when a view writes ids to
it, the workspace selects these items, as `select!` does, and every input that is a
`LiveSelection` follows.

```julia
visualize!(workspace, TableView(; rows=AllItems(), selection=ViewOutput(LiveSelection())); id="chooser")
```

The output `selection` of a `TreeView` is always declared this way. In `examples/live.jl`, a
person therefore selects items in the tree, and the table and the plot show them:

```text
    "tree"  output selection ──▶ the selection of the workspace ──▶ "table"  input rows
     TreeView()                   select!, selection                 "plot"   input items
```

## Addresses and revisions

Each input, output and state of a view is a value with an *address*, a string that names it, and
a *revision*, a number that increases each time the value changes. The address is made of the id
of the view, the part of the view and the name of the field. Besides, the workspace has two
addresses of its own: `views` is the list of the views, and `layout` holds one value in which a
client keeps which windows it shows, and where.

For the view `table` of the example:

| Address | Value | Gets a new revision when |
| --- | --- | --- |
| `views` | one row for each view | `visualize!` adds or replaces a view |
| `layout` | the value that a client wrote last | a client writes it |
| `view/table/input/rows` | the items of the input, one row for each | the input has other items, or one of its items gets a new result, label, tags or metadata |
| `view/table/output/selection` | the value that the view wrote last | the view writes it |
| `view/table/state/scrollTop` | the value that the view wrote last, `0.0` at first | the view writes it |

A link passes revisions on: a write to `view/all/output/selection` also gives
`view/picked/input/rows` a new revision.

## Reading and writing from Julia

Three functions read and write the values at these addresses. A client uses the same three
through the [runtime interface](runtime-interface.md), so a script can do everything that a
client does.

`read(workspace, address; asked...)` reads a part of the value at an address. The value is any
Julia value, and the reply names its *kind* in `kind`, which says what a part is. The items of an
input have the kind `:items`: the reply holds the rows asked for as `table`, a named tuple with
one vector for each column, and the number of items of the input as `total`. Every reply also
holds the revision that the part shows as `revision`.

```julia
found = read(workspace, "view/table/input/rows"; rows=1:30, columns=["id", "label"])
found.table.label    # the labels of the first 30 items, at most
found.total          # the number of items of the input
```

What `read` returns depends on the address:

| Address | `kind` | The reply holds |
| --- | --- | --- |
| an input | `:items` | `table`, with one row for each item and the columns `id`, `label`, `groups`, `tags`, one for each metadata key of the workspace, and `readiness`, which is `"FAILED"` for an item that failed |
| the input of a `TreeView` | `:items` | `table`, with one row for each *line*, an item at one place of the tree, and the columns `id`, `label`, `depth`, `group`, `expanded`, `count`, `readiness` |
| an input, with `path=[id, "data"]` | the kind of the data | a part of the data of the item with that id |
| an input, with a `path` that starts with the id of an item that failed | `:failure` | `message`, the text of the error |
| an output or a state | the kind of what was written | that value; `missing` for an output that was never written |
| `views` | `:views` | `table`, with one row for each view, in the order in which they were added, and the columns `id`, `kind`, and `inputs`, `outputs` and `state`, each a dictionary from the name of a field to its address |
| `layout` | `:text` | `text`, the layout as JSON text; `missing` before the first write |

The data of an item is a value of any type, and a read gives a part of it in the terms of its
kind: rows and columns of a table, a range for each dimension of an array, a range of bytes of a
text, or a range of the fields of a struct. The names that follow `"data"` in `path` lead to a
field, a column or an element:

```julia
at = "view/value/input/items"
read(workspace, at; path=["map 3", "data"], ranges=[1:30, 1:8]).values         # a 30×8 matrix
read(workspace, at; path=["map 3", "data"], ranges=[1:10:4000, 1:10:3000])     # every tenth element
read(workspace, at; path=["run 12", "data", "points"], rows=1:100)             # a field that is a table
read(workspace, at; path=["fit 2", "data"], mime="text/plain").bytes           # what the REPL prints
```

The docstring of `read` in [the API reference](api.md) describes each kind.

`read` never waits for an item. An item that is not computed yet shows the label and metadata of
its latest version that has a result, and an id that the workspace does not have shows empty
cells. Likewise, while the data of an item is computed or read from its store, the reply holds
`missing` with `working=true`, and the input gets a new revision when the data is there. Also,
`read` takes the time of the part that it returns, whatever the number of items and the size of
the data. A table with a state `sortBy` is the exception: each read of its input sorts every row.

`subscribe(f, workspace, address)` calls `f(revision)` once at the start, and again each time the
value at the address has a new revision. `f` gets the latest revision only: while a call of `f`
runs, the value may change several times, and one call follows with the latest revision. `close`
on the returned subscription ends the calls.

```julia
subscription = subscribe(workspace, "view/table/input/rows") do revision
    found = read(workspace, "view/table/input/rows"; rows=1:30)
    println(found.total, " selected items at revision ", revision)
end
select!(workspace, files[1:1])    # prints again, shortly after
close(subscription)
```

`write!(workspace, address, value)` gives an output, a state or `layout` a new value, with a new
revision. `write!` returns at once, and the subscribers of the address are called afterwards. A
state takes the value converted to the type of its field. An input takes its value from what its
field holds, so `write!` to an input throws.

```julia
write!(workspace, "view/table/state/hidden", ["id", "groups", "tags"])    # hide three columns

write!(workspace, "view/all/output/selection", files)
read(workspace, "view/picked/input/rows").table.id == files    # through the link
```

A client expands a group of a tree by writing the state `expanded`, which holds the ids of the
expanded groups. The first line of the tree of the example is the group of the folder:

```julia
lines = read(workspace, "view/tree/input/items").table
write!(workspace, "view/tree/state/expanded", [lines.id[1]])
read(workspace, "view/tree/input/items").total    # 3: the group and its two members
```

## Terminals

A `TerminalView` is a view of a process: it shows what the process prints, and a person types
into it. Its fields are all state. Five of them say what to start, and a client writes the sixth:

```julia
struct TerminalView <: AbstractView
    command::String             # state: the program to run; the shell of the user when empty
    args::Vector{String}        # state: the arguments of the program
    folder::String              # state: where the program starts; the folder of the workspace when empty
    env::Dict{String,String}    # state: environment variables for the program
    limit::Int                  # state: the largest number of bytes of output to keep
    scrollBack::Int             # state: how many lines the terminal is scrolled back from its last line
end
DataBrowserAPI.kind(::Type{TerminalView}) = :terminal
```

```julia
visualize!(workspace, TerminalView(); id="terminal")                    # a shell
visualize!(workspace, TerminalView(; command="julia", args=["--project"]); id="repl")
```

The workspace holds the view and its state, and it runs no process. The client DataBrowserLive
runs the process in its *terminal server*, a program of its own that keeps the processes of the
terminals running, and keeps what they print in files. When a window shows the view, the client
reads the state and asks the terminal server to start the terminal with the id of the view. A
terminal that already runs stays as it is.

```text
    the workspace                                 DataBrowserLive                the terminal server
    view/terminal/state/command, args, ──────▶   a window that shows  ──────▶   the process, and its
      folder, env, limit                          the view starts the            output in the folder
    view/terminal/state/scrollBack     ◀──────   terminal `terminal`  ◀──────   databrowser.terminals
```

What a terminal keeps depends on what restarts:

| What restarts | The process | The output | The state of the view |
| --- | --- | --- | --- |
| the client, or the Julia process | keeps running | kept | kept |
| the terminal server, or the machine | a new process of the same command starts | kept: the new process prints after it | kept |

The values of a terminal that change many times a second are in the terminal server, at
addresses that start with `terminal/` followed by the id of the view:
[the runtime interface](runtime-interface.md#Terminals) lists them. A script changes what a
terminal runs by writing its state, and the change takes effect when the process next starts:

```julia
write!(workspace, "view/repl/state/args", ["--project", "--threads=4"])
```

TODO: `read` and `write!` of Julia do not reach the addresses of the terminal server, so a script
cannot read the output of a terminal or type into it.

## What the workspace keeps between sessions

The workspace keeps the views in `databrowser.toml`, the settings file of the workspace. The
file is in the folder of the Julia environment that is active when the workspace opens, next to
`tags.txt`. For each project, the file holds:

- the views in the order in which they were added, each with its id, its type and the values of
  its fields;
- the value written last to each output, to each state and to `layout`;
- the revision of each address.

A workspace reads the file when it opens, so it has the same views with the same values as when
it closed. After a `visualize!` or a `write!`, the workspace writes the file within about a
second, and it writes the file again when it closes.

A workspace rebuilds each view from the name of its type, so the type has to be defined before
the workspace opens. A view whose type is not defined is left out with a warning, and it stays in
the file until a view with its id replaces it. A state comes back from the file with the type of
its field.

## Showing the views in a client

`serve(workspace)` offers the workspace to clients on a Unix domain socket, and returns the
server at once. It writes the path of the socket to the file `databrowser.socket` in the folder
of the workspace, where a client finds it. `close` on the server ends every connection.

```julia
server = serve(workspace)
```

To have plot views drawn, load WGLMakie and Bonito before the call of `serve`: `serve` then also
draws each `PlotView` in a web page, and the client shows that page.

```julia
using WGLMakie, Bonito
server = serve(workspace)
```

DataBrowserLive, the desktop client, is in the folder `DataBrowserLive` of the repository. It
connects to the host of the workspace in the folder that the environment variable
`DATABROWSER_WORKSPACE` names, or in the current folder:

```bash
cd DataBrowserLive
npm install
DATABROWSER_WORKSPACE=FOLDER npm run tauri dev
```

```text
    julia examples/live.jl FOLDER                        npm run tauri dev
    ┌──────────────────────────┐    the socket named     ┌──────────────────────────────┐
    │ the workspace            │◀─ in FOLDER/        ───▶│ DataBrowserLive              │
    │                          │   databrowser.socket    │                              │
    │   tree, table, plot,     │                         │ ┌─────────┬────────────────┐ │
    │   terminal               │                         │ │ tree    │ table          │ │
    │ serve(workspace)         │                         │ │         ├────────────────┤ │
    └──────────────────────────┘                         │ │         │ plot           │ │
                                                         │ │         ├────────────────┤ │
                                                         │ │         │ terminal       │ │
                                                         │ └─────────┴────────────────┘ │
                                                         └──────────────────────────────┘
```

The client shows each view in a *window*, a part of the screen with a title bar, and one view can
show in several windows. Closing a window leaves the view and its values in the workspace. The
client keeps the arrangement of its windows at the address `layout`, so the arrangement is the
same after a restart. `DataBrowserLive/README.md` lists the commands and the keys of the client.

The whole example runs with:

```bash
julia --project=examples --threads=auto examples/live.jl
```
