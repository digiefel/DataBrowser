# Views

This page is a proposal. Nothing in it is built, except where it says "today". It describes what a
view is, how DataBrowserCore (Core below) runs it, and how a client draws it. A *view* is something
that a client can show, such as a tree, a table or a plot. A *client* is a program that shows views,
such as DataBrowserLive (DBLive below), and a *renderer* is the part of a client that draws one type
of view.

The whole model is:

- A view is a Julia struct, with a method of `read` that returns what a window needs to draw. This
  page calls what the method returns the *content* of the view.
- A *workspace view* reads the workspace. A *data view* reads one value, such as a table, an image or
  a signal, and the workspace view `SmartView` shows data views for the items that a person selects.
- A renderer keeps the content that it has, draws from it at each frame, and asks for other content
  by giving other values for the fields of the struct. DataBrowser does the rest: loading, waiting,
  updates, errors, code changes and saving.

```text
   project author            view author                         view author or client author
   ──────────────            ───────────                         ────────────────────────────
   read, process      ┌──▶ workspace view ── read(workspace, view) ──┐
        │             │                                              ├─ content ─▶ renderer ─▶ screen
        ▼             │                                              │                │
    workspace ────────┴──▶ data view ─────── read(data, view) ───────┘                │
        ▲                        ▲                                                    │
        └── selections, state ───┴── the state to read with, such as a range ─────────┘
```

## 1. What a person can do, and what a view author writes

### 1.1 The person using the app

| User wants to | They use |
| --- | --- |
| find items, or see how items are linked | a `TreeView`, a `GraphView`, or other workspace views |
| see the data of one or more items, each in its own section | a `SmartView`, which chooses a data view for each value; the user can pick another one for each type of data |
| see the metadata of all or selected items | a `MetadataTable` |
| plot items together, from their data and metadata | a `MakieView` or a `GraficoView` |
| see several items in any other way, such as in one table | a function that combines them, or a workspace view (section 6) |
| see something in a new way | a view that they or an agent write, which appears when its files are saved |

Scrolling, zooming and panning redraw at once. While new content is on its way, the window keeps its
last drawing and shows `Loading`. If `read` or the renderer fails, the window keeps its last drawing
and shows the error. Each setting can be changed in the window and in code, and returns when the
workspace reopens.

### 1.2 The view author

| Code | Who writes it | Where |
| --- | --- | --- |
| how files become items with data and metadata (`read`, `process`, `register_item!`) | project author, who never mentions views | the project |
| a struct and a method of `read` | view author | a script or a package, in Julia |
| a renderer | view author or client author | for DBLive, one JavaScript file |
| which views to open, with their items and settings | the person, in the app or a script | the window, or `visualize!` |

This is a complete data view, which can also be tried without a workspace, as
`read("some text", TextView())`:

```julia
struct TextView <: AbstractDataView end
Base.read(text::AbstractString, ::TextView) = text
```

And this is its renderer in DBLive:

```js
// mods/text.js
export default {
  view: 'TextView',
  render(el, view) {
    const text = view.subscribe({}, () => { el.textContent = text.content })
  },
}
```

When the text changes, DBLive runs the arrow function again. A view whose content is a Makie figure
needs only its Julia code in a client that has a Makie backend (section 7).

## 2. The contract

### 2.1 Workspace views and data views

| | Workspace view | Data view |
| --- | --- | --- |
| Supertype | `AbstractView` | `AbstractDataView` (new) |
| The author defines | `Base.read(workspace, view)` | `Base.read(data, view)` |
| It can use | all of the workspace | its own fields and one value |
| A script opens it with | `visualize!(workspace, view)` | `visualize!(workspace, SmartView(view; items))` |
| Core reads it again when | its fields, its code or its items change (section 3.3) | its state, its code or the value changes |

The last column is what makes data views easy to write. Their `read` gets a value that is already
loaded, so the author never deals with items that are missing, running or failed. The content
depends only on the arguments, so Core knows when to read it again, and no update can be missed.

Both kinds take the view last. A workspace view takes the workspace first, as Core's `read` and
`evaluate` do, and a data view takes its value in the same place. Base also has
`read(filename::AbstractString, args...)`, whose `args...` accepts a view. When the author gives the
data a type, dispatch still chooses the method of the view: `read(text::AbstractString, ::TextView)`
is more specific than the method of Base. However, a view that shows any value, here called
`ShowView`, has the method `read(value, ::ShowView)`, and a call with a text is then ambiguous. Its
author settles it with one more method, `read(text::AbstractString, ::ShowView)`. For the same
reason, `applicable(read, text, view)` is `true` for every view. To find the views that can show a
value, Core calls `which(read, Tuple{typeof(value), typeof(view)})` and keeps the view if the method
it gets has a view type as its last argument.

The value of a data view is what `data(item)` returns, or a value inside it. A project gives its
data in ordinary types, such as tables, arrays and text, or the types of a data package, such as a
mesh. Data views have methods for those types. An item with a struct of its own as data opens in a
`StructureView`, where the person can open each field with its own view.

### 2.2 The fields of a view

A field keeps the meaning it has today:

- In a workspace view, a field of type `ViewInput` is an *input*, which says which items the view is
  about, and a `SelectionOutput` field holds what is selected in the view. A field can also be a
  `ViewOutput`, as today.
- Every other field is *state*, such as the sort order or the range on screen. All fields of a data
  view are state. `SmartView` holds the items and the selection for its data views.

The method `read` takes no keywords, because the state of a view already says what `read` returns. A
renderer knows the size of its window and what is on screen, so it gives the values of some state
fields with each request. Core puts them in a copy of the view, converts each one to the type of its
field, and calls the author's method with the copy. The values of one request are never saved. To
keep values, such as the last zoom, the renderer also *writes* them to the state, and the workspace
saves them as it does today. A script can use the same fields to get exactly what the window shows:

```julia
read(workspace, TreeView(; first=101, count=50))     # 50 items through TreeView, from item 101
read(signal, SignalView(; from=2e6, to=3e6))         # what a window zoomed to that range needs
```

Each state field needs a default, which `Base.@kwdef` gives. The default is also the value in an
older saved view that lacks the field. Core finds view types by their methods of `read`, and refers
to each one by its name, such as `SignalView`. So the method of `kind` goes away.

### 2.3 Workspace views

The tree becomes an ordinary workspace view. The comments say what its new fields do:

```julia
Base.@kwdef struct TreeView <: AbstractView
    selection::SelectionOutput{AbstractDataItem} = SelectionOutput{AbstractDataItem}()
    first::Int = 1                                # the position of the first item to return
    count::Int = 100                              # the largest number of items to return
    columns::Vector{String} = String[]            # the columns to return; empty returns all
    group::String = ""                            # show only the members of this group
    groupby::Dict{String,Bool} = Dict{String,Bool}()
    expanded::Vector{String} = String[]
    collapsed::Vector{String} = String[]
    failed::String = "hide"
    filter::Conditions = []                       # section 4
    search::String = ""                           # words, as `filter` holds today: "run, -old"
    sort::String = "label"                        # a SQL ORDER BY, section 4
end
```

Its `read` returns `(; first, total, items)`, as today. To find the items, it uses the order that the tree keeps (see [4.4](#44-how-core-answers-a-page)).
A script can also read a tree that no window shows. A tree shows all items of the workspace, so it needs no input.

`MetadataTable` works the same way. It returns `(; first, total, names, cells)`, and its fields
include `first`, `count`, `columns`, `filter`, `search` and `sort`. Its field
`items::Union{Nothing,ViewInput}` is `nothing` for the whole workspace, and an input for selected
items only.

A graph shows how the selected items are linked, so it uses the groups and members of each item.
Here is the whole Julia part of the view:

```julia
Base.@kwdef struct GraphView <: AbstractView
    selection::SelectionOutput{AbstractDataItem} = SelectionOutput{AbstractDataItem}()
    count::Int = 200                 # the largest number of links to return
end

function Base.read(workspace, view::GraphView)
    chosen = first(items(workspace, view.selection), view.count)
    links = Tuple{String,String}[]   # from each group to one of its members
    for id in chosen
        append!(links, [(group, id) for group in groups(workspace, id)])
        append!(links, [(id, member) for member in first(members(workspace, id), view.count)])
    end
    links = first(unique(links), view.count)
    ids = union(chosen, first.(links), last.(links))
    return (; ids, labels=[label(workspace, id) for id in ids], links)
end
```

A graph opened with `visualize!(workspace, GraphView(; selection=selection(tree)))` shares the
selection of the tree: a click on an item in the graph also selects it in the tree, and the graph
then shows the links of that item. The client calculates where the items go, so dragging one needs no
call to Julia. `count` limits the size of the graph, even when a group has a million members.

### 2.4 Data views

A `SmartView` holds the items, what is selected in their data, and the data views that the person
chose:

```julia
Base.@kwdef struct SmartView <: AbstractView
    items::ViewInput = FixedItems(String[])
    selection::SelectionOutput{SubItem} = SelectionOutput{SubItem}()
    views::Dict{String,AbstractDataView} = Dict{String,AbstractDataView}()   # by the name of a type of data
    first::Int = 1                   # the first item to show
    count::Int = 20                  # the largest number of items to show
end
SmartView(view::AbstractDataView; options...) = SmartView(; views=Dict("Any" => view), options...)
```

For each value, it uses the view saved in `views` under the name of the value's type. If there is
none, it uses the one saved under `"Any"`, and otherwise the default. So
`SmartView(TableView(); items=selection(tree))` shows every item as a table, and `SmartView` lets a
person pick another view for one type. Each choice includes the state of the view, such as its zoom,
which all values of that type in the window share. The view picker lists the views that have a method
for the value. If a saved view has no method for a new value, its section says so and offers the
picker.

The default view comes from a function with one method for each type of data. Julia uses the same
pattern when `IndexStyle(array)` chooses how to index an array: a call to the abstract type returns
a concrete value.

```julia
AbstractDataView(data) = showable("image/png", data) ? ImageView() :
    showable("text/html", data) ? PageView() : StructureView()
AbstractDataView(::Tables.Columns) = TableView()
AbstractDataView(::AbstractArray) = TableView()
AbstractDataView(::Union{AbstractString,Number,Symbol,Nothing,Missing}) = TextView()
```

Core defines these methods. A package can add one for its own type of data, and a project's script
can add one for any type, because it has the last word on that project's defaults.

Tables need one more rule, because Julia has no common supertype for them. Tables.jl, which Core
already uses, has the type `Tables.Columns`, which wraps any table and reads it by column. When data
is a table, Core first looks for a method whose argument is declared as `Tables.Columns`, and
otherwise for a method for the value itself. The same rule applies to the default. Core wraps each
table once, when it loads its data. `TableView` therefore works with a `DataFrame`, a vector of named
tuples and every other Tables.jl table. `PageView`, whose method has no type on its argument, gets
the original `DataFrame`, with its own HTML.

Here are the data parts of four more views:

```julia
Base.@kwdef struct TableView <: AbstractDataView
    first::Int = 1                       # the first row to return
    count::Int = 100                     # the largest number of rows to return
    columns::Vector{String} = String[]   # the columns to return; empty returns all
end

function Base.read(table::Tables.Columns, view::TableView)
    names = isempty(view.columns) ? [String(name) for name in Tables.columnnames(table)] : view.columns
    total = Tables.rowcount(table)
    rows = view.first:min(view.first + view.count - 1, total)
    return (; view.first, total, names, cells=[Tables.getcolumn(table, Symbol(name))[rows] for name in names])
end

Base.@kwdef struct ImageView <: AbstractDataView
    top::Float64 = 1                     # the part of the image to return
    bottom::Float64 = Inf
    left::Float64 = 1
    right::Float64 = Inf
    pixels::Int = 1024                   # the largest number of pixels to return in each direction
end

function Base.read(image::AbstractMatrix{<:Real}, view::ImageView)
    rows = floor(Int, max(view.top, 1)):ceil(Int, min(view.bottom, size(image, 1)))
    columns = floor(Int, max(view.left, 1)):ceil(Int, min(view.right, size(image, 2)))
    step = max(1, cld(max(length(rows), length(columns)), view.pixels))
    return (; top=first(rows), left=first(columns), step, size=size(image),
        values=Float32.(@view image[rows[1:step:end], columns[1:step:end]]))
end

Base.@kwdef struct SignalView <: AbstractDataView
    from::Float64 = 1                    # the positions to return
    to::Float64 = Inf
    pieces::Int = 4000                   # how many pieces to divide them into, at most
end

# The smallest and the largest value of each piece, so that no peak is lost.
function Base.read(signal::AbstractVector{<:Real}, view::SignalView)
    positions = floor(Int, max(view.from, 1)):ceil(Int, min(view.to, length(signal)))
    size = max(1, cld(length(positions), view.pieces))   # the number of values in each piece
    found = [extrema(@view signal[piece]) for piece in Iterators.partition(positions, size)]
    return (; from=first(positions), size, low=first.(found), high=last.(found), total=length(signal))
end

using GeometryBasics: Mesh, coordinates, faces

struct MeshView <: AbstractDataView end
Base.read(mesh::Mesh, ::MeshView) =
    (; points=stack(coordinates(mesh)), triangles=stack(convert.(Int32, convert.(Int, face)) for face in faces(mesh)))
```

`TableView` also gets a method for arrays, which it shows as a grid as it does today. A renderer
keeps all of a mesh and turns it without a call to Julia. Rows and columns are part of the table and
image views only. Each view decides which state describes the content that it needs, so the
contract works for any data.

### 2.5 New names

The rest of this page also defines `Conditions`, `SortKeys`, the keywords of `items`, and `results`,
and section 7 lists the names used in JavaScript. These are all the other new Julia names:

| New name | Why it is needed |
| --- | --- |
| `AbstractDataView`, and a method of it for data | sets apart the two methods of `read`, and gives the default view for a type of data |
| `GraphView`, `SignalView`, `MeshView` | new types of view; the other view types exist today |
| the state fields shown above, and `SmartView(view; options...)` | hold what a window asks for; the constructor is like `GraficoView(plot; items)` today |
| `read(workspace, view)` and `read(view, data)` | new methods of `read`, which the view author defines |
| `workspace[input]` | a new method that returns the value of an input, for use in a workspace view. Like the function of a `Computed`, it gets the items as an `ItemTable`, or the result of a `Computed` input |
| `items(workspace, view.selection)` | a new method for a selection, beside the one for an input today |
| `members(workspace, id)` | a new method, which returns the ids of the members of a group from Core's tables, without loading data. `groups(workspace, id)` exists today, but is internal; it becomes public |
| `read(tree; state...)`, `write!(tree; state...)`, `subscribe(f, tree)` | new methods for the `ViewHandle` that `visualize!` returns, here called `tree`, so that a script or a Julia client needs no addresses |
| `"view/<id>/content"` and `"view/<id>/data/<item id>"` | the addresses of the content of a view, and of one value in a `SmartView` |

`workspace[input]` waits for its items, as `workspace[ids]` does. It leaves out items that failed,
so that one failed item does not hide the others, and Core sends the names of the failed items and
their errors to the window. Inside `read`, `data(table)` uses the values that Core keeps for views,
so panning never loads them again. Views share those values, so a view must not change them.

## 3. One request, from the client to Julia and back

### 3.1 The path of a request

In this example, a person pans a signal in the `SmartView` with the id `data`. The signal is the
data of the item `run 12`.

```text
 DBLive                                     host (Julia)                      Core (Julia)
 ──────                                     ────────────                      ────────────
 1 the person pans
   the renderer writes from and to,
   and draws the next frame from
   the content that it already has
 2 the renderer asks for a range
   around the screen ────────────────▶ 3 starts a task for the read
                                         and takes the next message
                                         at once ──────────────────▶ 4 finds the value,
                                                                       the view and its state
                                                                     5 calls the author's method
                                                                       read(data, view)
                                       6 turns the content into
                                         a message ◀─────────────────
 7 keeps the content, and draws ◀──────
   the next frame with it
```

1. The renderer saves the new range with `view.write({ from, to })`. DBLive changes its own copy
   first and sends the write afterwards, so drawing never waits. While a write has no reply yet,
   DBLive ignores older values of the same fields, so the drawing does not jump back.
2. The renderer asks for a range around the screen with `near.change({ from, to, pieces })`
   (section 5). If the range has changed, DBLive sends this message. The example writes it as JSON:

   ```json
   {"op": "read", "request": 12, "replaces": 11, "address": "view/data/data/run 12",
    "state": {"from": 49283072, "to": 51380224, "pieces": 8000}, "known": "9f3c"}
   ```

   `state` holds the values chosen by the renderer. `replaces` names the read that this one makes
   out of date. `known` is a key for the content that the renderer already has (step 4). These three
   fields are new.
3. The host starts a task for each read, so a slow read never holds up later messages. For each
   subscription, at most one read calculates while the newest one waits for it, and Core ignores
   all reads in between (section 3.2).
4. Core finds the item's data in the values that it keeps. If the data isn't there yet, Core asks
   the workspace for it ahead of background work, replies `working`, and raises the address's
   revision when the data arrives, as today. Core then finds the data view for the value. It makes a
   copy of the view with the values in `state`, using `StructUtils.make`, which already does this
   for a state write. A number therefore becomes the type of its field: MessagePack gives the integer
   `3` as a `UInt8`, and a field of type `Float64` gets `3.0`. A wrong name or value gives an error
   that names the field and its type. From the copy, the code that `read` uses and the version of
   the data, Core makes a key. If it matches `known`, Core replies `unchanged` and calls nothing.
5. Core calls the author's method.
6. The host sends the content, the name of the view type, the saved state and the key. Section 7.2
   says how each Julia type reaches JavaScript.
7. DBLive keeps the content and calls the renderer's drawing function at the next frame.

For a workspace view, the address ends with `content`, step 4 does not load any data, and Core calls
`read(workspace, view)`. Scripts and Julia clients follow the same path through
`read(tree; first=101, count=50)`, without messages. `read(workspace, address; path, state)` does
the same with an address. Its existing keyword `path` still opens a value inside the data, such as
a field of a struct.

### 3.2 Where a read runs

If reads used the threads of the project, a window could wait for a call of `process` that takes 100
seconds. If they used only the thread that handles messages, a slow view could hold up every
window. Reads therefore run on Julia's interactive threads, and one of those threads always stays
free for messages and for the bookkeeper. At most `nthreads(:interactive) - 1` reads calculate at a
time. `julia --threads=auto,4` gives four interactive threads, so three reads can run together. These
threads mostly wait, so they take little time from the project. Today's single interactive thread
still works, but a slow read then holds up messages, though never drawing in DBLive. `serve` warns
when there is only one interactive thread. Loading data from a store for a view also moves to these
threads.

A read that waits in `workspace[input]`, `workspace[ids]` or `evaluate` gives its place to another
read. When a newer read replaces it, Core ends the wait. It does this with the cancellation tokens
that Core already uses. A read that is already calculating finishes, and Core drops its content. If
a view needs a long calculation, its author uses
`evaluate(workspace, Computation(f, args...))`. That runs on a worker, and the workspace keeps the
result. The function `f` itself must not call `evaluate`, because each such call holds a worker while
it waits. When every worker waits in this way, none is left to compute the results, and they wait
forever. This can happen today.

### 3.3 When Core reads a view again

Core raises the revision of an address as follows, and DBLive then sends the request again for each
subscription:

| Address | Its revision goes up after a change of |
| --- | --- |
| `"view/<id>/data/<item id>"` | the value, the view used for it, its saved state or its code |
| `"view/<id>/content"`, with inputs | the items of an input, the fields of the view or its code |
| `"view/<id>/content"`, without inputs | any item or tag in the workspace, or the fields of the view or its code |

Nothing needs to be declared for this. The inputs of a view say what it depends on, and a view
without inputs depends on the whole workspace. For that reason, `GraphView` has a selection and no
input: it also shows the groups and members of the selected items. An input whose value is `nothing`,
as in `MetadataTable`, counts as no input. While items are being computed, Core publishes changes at
most every 0.05 seconds, as today. A slow view is read less often, because the newest read waits for
the one that is running.

A subscription ignores writes to the state fields that it sets itself. For example, the coarse
content in section 5 always covers the whole signal, so panning never reads it again.

### 3.4 What happens in each case

| Case | What happens |
| --- | --- |
| a click | DBLive marks the item at once and writes the selection. Each view that uses the selection gets a new revision. If the plot takes a second to draw, it uses one of the three read threads, and the tree still answers. |
| a pan | Section 5: the renderer draws from the content that it has. |
| a new result | Only the views that show the item, or have no input, read again. The last drawing stays until then. |
| an error in `read` or in the renderer | The window keeps its last drawing and shows the error, and the Julia log gets the full message. The next change reads or draws again. |
| an edit to `read` | Revise loads it. Core compares the code that each `read` uses, as it does for `process`, and reads only the affected views again. |
| an edit to the fields | Core makes each open view again from its saved form. New fields take their defaults, and removed ones are dropped, as when a workspace reopens today. |
| an edit to a renderer | DBLive loads the file again and calls `render` with the same state and the same content. |
| a save and reopen | The state, inputs and selections return from `databrowser.toml`. Until a type is defined, its saved view stays in the file, and it opens when the type is defined. |
| a script | `write!(tree; search="run")` changes every window of the view, and `read(tree)` returns the content. |
| a lost connection | Drawing goes on. After reconnecting, DBLive sends its subscriptions and reads again, as today. |
| a million items | `read` returns the items on screen. Core updates the order and the filters only for the items that change (section 4.3). |

## 4. Filtering and sorting

### 4.1 One form for every client

A view's `filter` and `sort` are SQL text over the columns of the items: `id`, `label` and one
column for each metadata key, with the tables of tags, members and states beside them (see
[4.4](#44-how-core-answers-a-page)). Text is the one form that every client can send, whatever its
language, and agents write SQL well. Views pass the text through to Core and never build it.

```julia
write!(tree; filter="pulse >= 2 AND contains(wafer, 'w1')", sort="pulse DESC, label")
```

Not everyone knows SQL, so each client translates from what its users write. A Julia client, the
REPL included, writes a filter as a list of *conditions*, each a key and a Julia function that
takes the value of that key, and Core's Julia API translates the list into SQL:

```julia
write!(tree; filter=[
    :pulse => >=(2),                    # the metadata value `pulse` is at least 2
    :wafer => contains("w1"),           # the metadata value `wafer` contains "w1"
    :tags  => !∋("check"),              # the item does not have the tag `check`
    :date  => >=(Date(2026, 11, 5)),    # after `using Dates`
    promising,                          # a named function of the whole item
])
```

Nothing in this syntax is new. Julia already gives `>=(2)`, the function `x -> x >= 2`, as an object
with the fields `f` (`>=`) and `x` (`2`). In the same way, `contains("w1")` holds the function
`contains` and the text `"w1"`, and `∋("check")` asks whether a list contains `"check"`. A `!`
before any of them gives its opposite. Because these objects hold ordinary values, the translation
reads each condition as a key, an operation and a value. DataFrames.jl uses the same
`key => function` pairs in `filter` and `subset`.

A key is `:id`, `:label`, `:groups`, `:tags` or a metadata key. The operations are `==`, `!=`, `<`,
`<=`, `>`, `>=`, `in`, `contains`, `startswith`, `endswith`, `∋` and `ismissing`. A named function
such as `promising`, of the project or the script, takes the whole item; Core registers it with
DuckDB as a scalar function, so the SQL calls it. A sort can call such a function too, as in
`ORDER BY roman(label)`. A client's filter builder and its search field write SQL in the same way.

### 4.2 The rules

- An item needs to meet every condition. `in` gives a choice of values, such as
  `:wafer => in(["w1", "w2"])`, and a named function can hold any other rule.
- An item without the key meets no condition except `ismissing`. `!` keeps exactly the items that
  the condition without `!` leaves out. So `:wafer => !contains("w1")` also keeps items without
  `wafer`, as hiding them does today. `:pulse => !ismissing` keeps only items with `pulse`.
- `<`, `<=`, `>` and `>=` compare numbers with numbers, dates with dates and text with text. Any
  other pair, such as `"n/a"` and `2`, doesn't meet the condition. If any other function fails for
  an item, Core leaves that item out, as `filter(f, workspace)` does today, and the window shows the
  first error.
- In a tree, a group that meets the conditions without `!` also shows its members, and a group that
  holds a matching item shows above it. A condition with `!` hides items everywhere in the tree.
  These rules are the same as today's `only` and `hide`.

Saved views and messages use lists and text, which any language can read and write:

| Julia | In a message, and in `databrowser.toml` |
| --- | --- |
| `:pulse => >=(2)` | `["pulse", ">=", 2]` |
| `:wafer => !contains("w1")` | `["wafer", "!contains", "w1"]` |
| `:wafer => contains(r"w1"i)`, which ignores case | `["wafer", "contains", {"type": "Regex", "pattern": "w1", "flags": "i"}]` |
| `:date => >=(Date(2026, 11, 5))` | `["date", ">=", {"type": "Dates.Date", "value": "2026-11-05"}]` |
| `:pulse => !ismissing` | `["pulse", "!ismissing"]` |
| `promising`, defined in `Main` | `{"function": "Main.promising"}` |
| `sort="pulse DESC, label"` | `"pulse DESC, label"` |

Functions of Base use their short names, and other functions include their module. As with a
`Computed` today, a function must have a name to be saved. Core still uses one without a name for
the current session and warns that it cannot be saved. The window shows a function of the whole item
by its name. A person can add, remove or negate it there, and change what it does in its code.

### 4.3 The cost, and the same filters in other views

Any workspace view gets a page of its items from `read(workspace, view)`, with its filter and its
sort as state:

```julia
read(workspace, MetadataTable(; first=1, count=40, sort="pulse DESC, label", filter=[:wafer => contains("w1")]))
```

[4.4](#44-how-core-answers-a-page) describes how Core answers it at 10 million items.

On one thread, with the values of a million items in plain vectors, a comparison of numbers took
15–19 ms, `contains("w1")` took 30 ms, and the form that ignores case took 53 ms. Sorting a million
texts in plain order took 0.35 s. These times don't include looking up metadata in Core's tables,
the order for numbers in labels, the groups of a tree, or the first compilation of a new type of
condition. While Core does this for the first time, the window shows the last order.

### 4.4 How Core answers a page

Every workspace view gets the items it shows from Core: a table of metadata, the inbox, the failed
reads, a tree, and any view that a project or a script adds. A sort is the text of a SQL `ORDER BY`
over the columns of the items, and Core answers every view with one call that gives a page of its
items, fast at 10 million items.

#### What a view does

A view gets one page of its items from `read(workspace, view)`, as [2.2](#22-the-fields-of-a-view)
describes. The page and the order are state fields of the view:

```julia
read(workspace, TreeView(; first=101, count=50, sort="pulse DESC, label"))
read(workspace, TreeView(; group="w1", first=1, count=50, sort="label"))     # the members of w1
read(workspace, MetadataTable(; items=selection(tree), first=1, count=40, sort="label"))
```

- `first` and `count` pick the page, and `read` also returns `total`.
- `sort` is the text of a SQL `ORDER BY` over the columns of the table `items` of
  `catalog.duckdb`: `id`, `label` and one column for each metadata key, such as
  `"pulse DESC, label"`. Any `ORDER BY` that DuckDB accepts is a valid sort. Items that tie keep the
  order in which they came to the workspace. A `sort` that DuckDB rejects throws an `ArgumentError`
  with DuckDB's message.
- `filter` and `search` keep the items that meet them (see [4.1](#41-one-form-for-every-client)
  and [4.2](#42-the-rules)). A group that holds an item that meets them stays on the page too, so
  that a tree can open it.
- `group` gives the members of one group instead of the first level.

The `read` of a view writes no SQL other than its `sort`, opens no table and holds no transaction.

#### The order that each view keeps

Each view instance keeps the order of its items: Core sorts and filters them once, in DuckDB, and
each later `read` of the view takes its page from that order without sorting again. Core sorts them
again after the sort, the filter or the items of the view change, and when one item changes, Core
moves it to its new place without sorting the rest.

The state of a view, such as its `sort`, `filter`, `groupby` and `expanded`, is what the person
chose: it is small, and `databrowser.toml` keeps it. The order follows from that state and the
workspace, and its size follows the number of items, so `catalog.lmdb` keeps it under the id of the
view instance, written periodically with the rest of the file. A reopen therefore does not sort
again, and a lost order costs one sort.

```text
  read(workspace, view)        Core                                 catalog.duckdb
  ─────────────────────────    ─────────────────────────────────    ──────────────────────
  the view, with its       ──▶ the order of this view: made     ──▶ items, states,
  sort and its filter          once, then read from                 members, tags
                          ◀──  what the view shows             ◀──
```

#### What Core does

Core keeps nothing per item in memory to answer a view, and does nothing per item when a workspace
opens:

- The data is on disk, in `catalog.duckdb`, and Core reads it by query, for the rows on screen.
- DuckDB sorts and filters. The time of a page follows the size of the page and of the list it
  comes from, not a pass in Julia over every item.
- Core saves nothing at close. Whatever must be kept is written while the workspace runs, by a
  periodic task.

#### How `catalog.duckdb` is written

The bookkeeper puts each changed row on the bounded write queue of DataBrowserCache, the same one
that the stores of values use (`Writer`, `RowStore` and `WideRowStore` in `cache_buffer.jl`):

```text
  bookkeeper ──▶ queue of each table ──▶ writer ──▶ catalog.duckdb
                 (items, states,          every 2 s, or when a queue
                  members, tags)          reaches its weight limit;
                                          the appender writes the rows
```

- `items` is a `WideRowStore`, which adds a column when a new metadata key appears; `states` is a
  `RowStore` keyed by id; `members` is a `RowStore` keyed by group and member, so that a changed
  membership deletes the old pair and appends the new one.
- When a queue reaches its weight limit, the bookkeeper waits for the writer. This wait is the
  memory pressure that keeps the queue bounded.
- The writer writes the batches of all the tables of the file in one transaction, so that a query
  never sees an item in `states` without its memberships.
- Each write also adds the items that it changed to the table `recent`. After a killed Julia, the next
  session finds there what `catalog.lmdb` lacks (see [catalog.md](catalog.md)).

#### Steps

1. Writes of `catalog.duckdb` go through the write queue, with one transaction per write.
2. `read(workspace, view)` of every view takes from the order that the view keeps, and the views
   drop their own queries.

### 4.5 Other forms

| Form | Why it isn't used |
| --- | --- |
| only plain functions, such as `x -> x.pulse >= 2` | A window can't show or edit their parts, a file can't save functions without names, and a client in another language can't write them. Named functions still hold any other rule. |
| a struct for conditions, such as today's `MetadataCondition` | It repeats comparisons that Julia already has, and each new one needs new Julia code and window controls. |
| an expression or a macro, such as `:(pulse >= 2)` | Every client would need to parse Julia, and Core would need to find each name in the right module and compile the code. Grafico has an internal type `Formula`, which the macro `@plot` makes from expressions in a plot, but it has nothing for filters. Grafico has no `@formula`. |
| text such as `"pulse >= 2"` | It needs a new language and its rules for names, dates and missing values. |
| SQL | Users would need to know how Core stores values, and a project could not use its own functions. Open: whether a client such as DBLive sends SQL that it builds, or the lists above, is not decided yet (see [10](#10-choices-to-make)). |

## 5. Data views and panning

A renderer draws each frame from content that it already has, so a pan never waits for Julia. For the
signal, it keeps two contents:

- *coarse*: the whole signal, in 4,000 pieces. It can always be drawn, even after a sudden jump.
- *fine*: at least one screen on each side of the range on screen, with at least one piece per
  pixel. It replaces the coarse content wherever the renderer has it.

```text
 coarse  ├──────────────────────── the whole signal, always ────────────────────────┤
 fine                    ├─────────┼═════════ screen ═════════┼─────────┤
                          at least one screen                 at least one screen
```

Both contents come from the same `read` method of `SignalView`, with different values of `from`, `to`
and `pieces`. Core therefore needs no idea of zoom and no stored copies at lower resolution. Other
views use the same approach with their own state: the table keeps rows and the tree keeps lines around the screen, as
today, and an image can keep a small version of itself and a sharper part around the screen.

This is the complete renderer in DBLive. Section 7.1 describes the functions of `view`:

```js
// mods/signal.js
export default {
  view: 'SignalView',

  render(el, view) {
    const canvas = el.appendChild(document.createElement('canvas'))
    const pen = canvas.getContext('2d')
    let near // the fine content, once `draw` has asked for it

    // The range on screen, or the whole signal when the saved range starts after its end.
    const visible = () => {
      const { total } = whole.content
      const { from, to } = view.state
      return from < total ? [from, Math.min(to, total)] : [1, total]
    }

    const draw = () => {
      canvas.width = el.clientWidth
      canvas.height = el.clientHeight
      const [from, to] = visible()
      const length = Math.max(to - from, 1)

      // Ask for four spans, where a span is at least as long as the screen. The request changes
      // only when the screen moves to another span, or the zoom passes a power of 2.
      const span = 2 ** Math.ceil(Math.log2(length))
      const start = Math.floor(from / span) * span
      const around = { from: start - span, to: start + 3 * span, pieces: 8 * canvas.width }
      if (near) near.change(around)
      else near = view.subscribe(around, draw)

      const lowest = whole.content.low.reduce((a, b) => Math.min(a, b), Infinity)
      const highest = whole.content.high.reduce((a, b) => Math.max(a, b), -Infinity)
      const x = position => ((position - from) / length) * canvas.width
      const y = value => ((highest - value) / (highest - lowest || 1)) * canvas.height
      const line = ({ from, size, low, high }) => {
        pen.beginPath()
        for (let i = 0; i < low.length; i++) {
          pen.lineTo(x(from + i * size), y(low[i]))
          pen.lineTo(x(from + i * size), y(high[i]))
        }
        pen.stroke()
      }
      line(whole.content)
      if (!near.content) return
      const { from: begin, size, low } = near.content
      pen.clearRect(x(begin), 0, x(begin + size * low.length) - x(begin), canvas.height)
      line(near.content)
    }
    const whole = view.subscribe({ from: 1, to: Infinity, pieces: 4000 }, draw)

    // A vertical scroll zooms around the mouse, and a horizontal scroll pans.
    canvas.onwheel = event => {
      event.preventDefault()
      if (!whole.content) return
      const [from, to] = visible()
      const { total } = whole.content
      const length = Math.min(Math.max((to - from) * Math.exp(event.deltaY / 500), 10), total - 1)
      const at = event.offsetX / canvas.width
      const left = from + at * (to - from - length) + (event.deltaX / canvas.width) * length
      const start = Math.min(Math.max(left, 1), total - length)
      view.write({ from: start, to: start + length })
    }
  },

  commands: {
    'signal.whole': { title: 'Show the whole signal', run: view => view.write({ from: 1, to: Infinity }) },
  },
}
```

On one thread, with 100 million `Float64` values in memory, the coarse read took 13 ms. With 8,000
pieces, a fine read took 0.2 ms for one million values and 0.6 ms for four million. A fine read of
the whole signal takes about as long as the coarse one. The results were each the best of four runs.
Sending the content and drawing it were not measured.

In a test of this renderer with immediate replies, a 1,000-pixel window panned eight screens in 400
frames. The renderer asked for new fine content five times, and the fine content always covered the
screen. If a reply is late, or the person moves past the fine content, the coarse content appears
there until the reply arrives.

The first drawing waits for the data to load. A value that is still on disk, such as a memory-mapped
array, works with the same method, but each coarse read goes through the whole array. If that is too
slow, the project's `process` can also return a smaller array as an item of its own. Core limits the
values that it keeps by their total size in bytes. Today, it limits their number to 16.

## 6. Plots, and how items and metadata combine

### 6.1 The plot views

`MakieView` and `GraficoView` are workspace views. A plot takes several items, uses both their data
and their metadata, and runs its fits in the workspace, so it needs the workspace. Each view gains
the state `mime`: with a MIME type, its `read` returns the bytes of a file instead of a figure.

Its `read` does what a plot window does today. It finds the plot from the types of the items, without
loading their data, calls the existing `Grafico.figure(plot, workspace, ids)`, and applies `limits`
to the axes. Its content is `(; figure, plots, results)`: a Makie figure, or `nothing` when no plot
takes the items; the labels of the plots that fit these items; and the result of each named line,
such as `f = fit(...)`. This replaces the state field `plots`, which the host writes today. With a
`mime`, its content is the bytes written by Julia's `show` for that type, which needs a Makie backend
that can write it, such as CairoMakie for SVG.

- `@plot` is for the person using the app or an agent. It maps data and metadata without any code
  for each project: `@plot mapping(:data.time, :data.brightness; color = :star)` colors each item by
  its metadata value `star`.
- `item_plots`, or `register_plot!` of DataBrowserRecipes, is for a project author who writes plots for one type of item. Their functions
  `setup` and `draw` still get data and metadata. They never become methods of a view, and
  `MakieView` lists them.

The figure waits for every item that did not fail, so that it does not fit and draw again after
each one. Until then, the window keeps its last figure. The client zooms and pans a figure itself and then writes its limits. DBLive reads
the figure with `limits: []` and applies the saved limits to it itself, so a zoom makes no new
figure. A new figure keeps the same limits, also after reopening. If a script reads the figure, the
saved limits are part of it.

### 6.2 Fits and other results

Each fit is already a computation in the workspace. `DataBrowserPlots` makes one for each group of
points, so drawing a plot again uses the same results. However, other code has no public function to
ask for them. A new function in Grafico returns them by the names in the plot, without drawing.

`results(plot, input)` returns a named tuple with the `Result` of each named line of `plot`, where
`input` is what `Grafico.figure(plot, input)` takes:

```julia
straight(x; a, b) = a + b * x                    # the curve to fit, with its parameters

plot = @plot mapping(:period, :radius) begin
    f = fit(straight, (a = 0.1, b = 0.0))
    visual(Scatter)
    f * visual(Lines)
end
found = results(plot, workspace[ids])            # the fits that the plot also uses
found.f.a                                        # the value of `a` for each group
DataFrame(found.f)                               # a `Result` is already a Tables.jl table
```

Its code is the first part of Grafico's `resolve(plot, input)`, which already runs these lines before
it draws. In a check, calling this code for a plot that was already computed, and then drawing the
plot, added no computations.

A workspace view can call `results(plot, workspace[view.items])` in its `read`. A `Computed` must not
call it, because a fit calls `evaluate` (section 3.2). To use a value from a fit of one item in a
filter, a sort or another plot's color, the project calculates it in `analyze` of `register_item!`.
The value is then metadata, which all of them can use, and both the project and the plot can use the
same curve function.

### 6.3 Who combines items, and data with metadata

| What to see | Who writes it | How |
| --- | --- | --- |
| each value in its own section | nobody | `SmartView` |
| one value made from several items, with or without metadata | the person or project author | a function in a `Computed`, shown in a `SmartView` |
| several items in one drawing, with only what is on screen | view author | a workspace view, which can call the `read` of a data view |
| a plot of items | the person or project author | `GraficoView` with `@plot`, or `MakieView` with `register_plot!` |

For example, this function makes one table from data and metadata, where each value of `brightness`
gets its item's value of `star`. `unnest` and `Computed` exist today:

```julia
together(table) = unnest(; star = table.star, brightness = data(table).brightness)
visualize!(workspace, SmartView(TableView(); items=Computed(together, selection(tree))))
```

`together` runs on a worker. The workspace updates and keeps its result, which has no metadata of
its own when it reaches `TableView`. With `SmartView(; items=Computed(together, selection(tree)))`,
a person can choose any view for the table.

With long signals, such a function would copy every value. The view below returns only what is on
screen, and shows each item in the color of its metadata:

```julia
Base.@kwdef struct SignalsView <: AbstractView
    items::ViewInput = FixedItems(String[])
    color::Symbol = :label                      # the metadata key, or the column, of the colors
    from::Float64 = 1
    to::Float64 = Inf
    pieces::Int = 4000
end

function Base.read(workspace, view::SignalsView)
    table = workspace[view.items]
    signalview = SignalView(view.from, view.to, view.pieces)
    return [(; label, color, read(values, signalview)...)
        for (label, color, values) in zip(table.label, getproperty(table, view.color), data(table))]
end
```

Data views don't get metadata. If they did, each one would need rules for missing keys and for
several items, and would be read again after changes to metadata that it doesn't use. A view that
uses metadata is a workspace view, which gets it with all its items. A view that needs the result of
another calculation gets it as data. A `SmartView` shows the label of each item above its section.
When a person needs its metadata too, a `MetadataTable` can follow the same selection in another
window.

## 7. Clients and mods

### 7.1 A mod in DBLive

Core knows structs, methods of `read` and state. Any client can use them, and each client has its
own renderers. DBLive calls its renderers *mods*. A mod is a JavaScript file that DBLive loads again
when it is saved. The renderers that come with DBLive take the same form. A project keeps its mods
in the folder `mods`, next to its `databrowser.toml`. If a project's mod is for the same type as a
built-in one, DBLive uses the project's mod.

Core has no mods. Its part is the Julia code: a package or script defines the struct and the method,
and Revise loads each change. A mod connects drawing code to those Julia functions: a call of
`view.subscribe` in JavaScript leads to a call of `read` in Julia, and both can change while the
workspace is open. If Core also had mods, it would need its own way to load code, beside the one
that Julia already has.

A mod exports one object. All of its keys are new:

| Key | Required? | What it is, and why it is there |
| --- | --- | --- |
| `view` | yes | the name of the Julia type that the mod draws, which links the two; a mod with two types gives a list |
| `render(el, view)` | yes | draws the view in the element `el`. DBLive calls it once for each window, or for each value in a `SmartView`. |
| `export(view)` | no | returns a `Blob` to save as a file. Without it, DBLive saves a screenshot. JavaScript allows this name for a function in an object, although a function declaration can't use it. |
| `commands` | no | commands for the palette and for keys, by name. Each has a `title`, and a function `run(view)` that gets the view of the active window. Today's commands have the same form, but `run` gets no view. |

`render` gets the object `view`. Its functions are named like the Julia functions that they lead to,
and replace the `view` and `rt` arguments of today's renderers:

| Name | What it is or does |
| --- | --- |
| `view.state` | the state of the view, including changes in other windows and scripts |
| `view.write(state)` | changes state fields or a `ViewOutput`, and saves them. `view.state` changes at once. |
| `view.selected`, `view.select(selection)` | what is selected, and a function to change it: the ids of items, or in a `SmartView`, the indices of data, as `write!` takes them today |
| `view.subscribe(state, draw)` | asks for content and calls `draw` after each new content, change of `view.state` or `view.selected`, or change of size. It returns a *subscription*: `.content` holds the last content, and `.change(state)` asks for another content, unless the state is the same as before. |
| `view.read(state)` | returns a promise of one content, such as all rows for an export |
| `view.show(el, name)` | draws a value inside this view: the item with the id `name` in a `SmartView`, or the field `name` in a data view. The value gets its own data view. |
| `view.runtime` | today's `rt`, for addresses of the workspace such as `tags` and `inbox` |

A subscription has no content until the first reply. `draw` runs only once there is content, and at
most once per frame, however many subscriptions share it. When a value has no data view with a
method for it, or a view has no mod, the window says so. When a window closes, its requests end.

The mod of `GraphView` shows the parts that most workspace views need:

```js
// mods/graph.js
export default {
  view: 'GraphView',

  render(el, view) {
    const canvas = el.appendChild(document.createElement('canvas'))
    const pen = canvas.getContext('2d')
    const places = new Map() // where each item is drawn, by its id

    const draw = () => {
      const { ids, labels, links } = graph.content
      canvas.width = el.clientWidth
      canvas.height = el.clientHeight
      places.clear()
      ids.forEach((id, i) => {
        const angle = (2 * Math.PI * i) / ids.length
        places.set(id, [canvas.width * (0.5 + 0.4 * Math.cos(angle)), canvas.height * (0.5 + 0.4 * Math.sin(angle))])
      })
      pen.beginPath()
      for (const [group, member] of links) {
        pen.moveTo(...places.get(group))
        pen.lineTo(...places.get(member))
      }
      pen.stroke()
      ids.forEach((id, i) => {
        pen.font = view.selected.includes(id) ? 'bold 13px sans-serif' : '13px sans-serif'
        pen.fillText(labels[i], ...places.get(id))
      })
    }
    const graph = view.subscribe({}, draw)

    // A click selects the nearest item.
    canvas.onclick = event => {
      const distance = ([, [x, y]]) => Math.hypot(x - event.offsetX, y - event.offsetY)
      const [nearest] = [...places].sort((a, b) => distance(a) - distance(b))
      if (nearest) view.select([nearest[0]])
    }
  },
}
```

For a table, `export` reads all rows and returns a CSV file, as a `Blob`. The export of a plot uses
its `mime`, as in `view.read({ mime: 'image/svg+xml' })`.

### 7.2 How content reaches JavaScript

| Julia | JavaScript |
| --- | --- |
| a named tuple, a dictionary or another struct | an object with the same names |
| `nothing` or `missing` | `null` |
| a number, a text or a `Bool` | the same kind of value; a number of a type that MessagePack lacks, such as a measurement with its uncertainty, becomes text |
| a `Symbol`, a date or a time | text |
| a vector of numbers of one type that JavaScript has, such as `Float64` or `Int32` | a typed array, such as `Float64Array`; its bytes are sent as they are. An `Int64` vector becomes a `BigInt64Array`, so a view that draws those numbers returns them as `Int32` or `Float64`. |
| an array of those numbers with more dimensions | `{ size, values }`, where `values` is a typed array and the first dimension changes fastest |
| any other vector or tuple | a list |
| a Makie figure | an object whose `show(el, { limits, zoomed })` draws it, applies `limits`, and calls `zoomed(limits)` after a zoom or pan |

Any other value, such as a function, gives an error that says which field has it. These rules use
MessagePack, which the messages use today, so content has no need for Arrow. Today the tables in the content of a tree and of a
metadata table are Arrow, as are the tables at other addresses, such as `timeline`. Other clients can change content into types of
their own language, and a Julia client gets the content itself.

### 7.3 Makie and other clients

When content has a Makie figure, the host keeps it for that window and sends the messages of
WgpuMakie, as it does today for a `MakieView`. The viewer of WgpuMakie in DBLive draws the figure and
handles zooming and panning itself. Plot windows keep these messages, and only the source of the
figure changes: a `read`. A view whose content is a figure, or has one under `figure`,
needs no mod: DBLive shows the figure. A Julia client shows it in its own Makie backend.

Each client finds its renderer by the name of the view type, so any client can draw any view. A
terminal could draw the lines of a tree as text, and a Makie client could draw the pieces of a signal
as lines. Python or another language uses the same addresses and messages. If a client has no
renderer for a view, it says so, unless the content is a figure that it can show. Core stores no
drawing code and needs no changes for a new client.

## 8. What changes, and the first step

### 8.1 By package

| Where | Change | Deleted |
| --- | --- | --- |
| DataBrowserAPI | `AbstractDataView` and its default method | `kind`, `cast` |
| Core | ordinary `read` methods for its views; the addresses for content and data; reads again when a view's items or code change; `workspace[input]`, and `members`, `groups` and `items` as described above; conditions and sort keys; trees kept by `groupby`; values for views kept up to a total size, and wrapped once as a table if they are one; an end to waits for replaced reads | the special case for `TreeView` in `read`; reading an input by its address; the keywords of `read` that slice values or turn them into others (`rows`, `columns`, `ranges`, `mime` and `as`), and `part`, which does the slicing, where workspace addresses don't use them; `AllItems`; `MetadataCondition`; the tree fields `items`, `tags`, `conditions` and `scrollTop`; the fields `items` and `selection` of `TableView`, and `items` of the other views that show data; `scrollTop` of `MetadataTable`, and `expanded` of `SmartView`, which its `StructureView` keeps instead |
| the host | each read in its own task, with at most one calculating for each subscription; a limit on reads, and a warning with only one interactive thread; `state`, `replaces`, `known` and `unchanged`; replies to writes; typed arrays and figures in any content | `plot.open` for the id of a view: a plot window now opens for a figure |
| DataBrowserPlots and Grafico | `MakieView` and `GraficoView` as views with a `read` method, its `limits` and `mime`; `results` | the state field `plots` |
| DBLive | the mod object; the `mods` folder; `view` with its functions; a picker for data views and one for conditions | `display`, `fits`, `as` and the empty read that tries out each value; the limit of 20 items, because `SmartView` reads them in pages |

The existing functions `visualize!`, `select!`, `selection`, `Link`, `Computed` and selections of
parts of data still work as they do today. `SmartView` still highlights selected data, through the
existing read of subitems at its data address, and sends the indices that the person selects. In a
`SmartView`, the id of a section is the id of its item, or empty when a `Computed` gives a single
value. `write!(workspace, "view/<id>", state)` changes several state fields at once, and
`write!(workspace, "view/<id>/data/<item id>", state)` changes the view saved for that type of data.
If the view is still the default, the write saves it under the name of that type. In
`viewtypes`, the column `kind` goes away and data views are added. A person who picks a data view in
`New view` gets a `SmartView` that uses it. In the window, `TreeView` uses the column names of
`columns`, and a command such as "select the members" reads only the ids with
`view.read({ group, count, columns: ['id'] })`.

### 8.2 The costs

- A new type of view needs code in Julia and in each client that shows it, except for Makie figures.
- While its data loads, a view has no content. The coarse content covers places that the renderer
  has not read yet, so it can have less detail there for a moment.
- The app should be started with `--threads=auto,4`. With three slow views running, a fourth waits
  for one of them, but never for `process`.
- A view without inputs may read up to 20 times per second while the workspace is computing. A
  workspace view needs to limit its content, as the `count` fields do.
- In a `SmartView`, all values of one type share one zoom and other state. Core makes a copy of a
  table stored by row, so that it can read it by column.
- Every item in a plot must be ready, or have failed, before it is drawn. A saved plot made by
  `@plot` returns only when its script adds it again, as today.
- A change to the tree's filter has the cost given in section 4.3. A condition that is turned off
  leaves the filter (section 10).

### 8.3 The first step

The first step adds one new view and leaves every existing view as it is. It builds:

1. a task for each read, in the host (Core already has the address for content);
2. `view.state`, `view.write`, `view.select`, `view.subscribe` and the mod object, in DBLive, for
   this view;
3. `items(workspace, view.selection)`, `groups(workspace, id)` and `members(workspace, id)`;
4. `GraphView` and the mod of section 7.1.

With a line such as `visualize!(workspace, GraphView(; selection=selection(tree)))`, the result can
be seen beside the tree in `examples/planets.jl`. A click on a star in the tree shows its links in
the graph, and a click in the graph selects an item in the tree. An edit to either file shows up
without a restart.

After that, each step replaces part of today's code: the tree, then conditions and sorting in every
view, then `SmartView` and the data views with the signal, and finally plots and their results.

## 9. Other models

Each model was compared using the same seven views. The table says what its author would have to
write, or what would not work:

| View | Core slices data by `kind`; clients compute the rest (today) | Julia draws, the client shows pictures | The client queries tables, such as with SQL | Julia and the client keep the same state up to date, as in notebook widgets |
| --- | --- | --- | --- | --- |
| tree | a special case in Core, and a renderer | a picture for each scroll | recursive queries over groups | handlers to update the lines for each scroll and expanded group |
| graph | a new `kind` in Core for links | a picture for each drag | recursive queries over groups and members | handlers to send the links after each selection |
| table | works well | a picture for each scroll | works well | a handler for each visible range |
| image | skipping pixels works, but any other way to reduce it needs a new `kind` | a picture for each pan | pixels have to become table rows | a handler for each visible part |
| signal of 100 million values | skipping values loses peaks; keeping them needs a new `kind` | a picture for each pan | works when the signal is a table | a handler for each range, and a check for late replies |
| plot of several items | special addresses for plots | works well | Makie plots and Julia fits don't work | works if the whole figure is in the shared state |
| mesh | one read for each field, then code in the client to build the mesh | a picture for each turn | it has no useful form as a table | works for a small mesh; code to send large data |

The first model grows the list of values of `kind` in Core, and every client has to work around its limits. The
second makes every interaction wait for Julia. The third suits tables and databases, but has no place
for other data or Julia functions. The last one works for small values, but every author has to
handle messages, late replies and repeated updates. In the proposed model, each view has one
function that says what to send. Core sends only its content, and every renderer uses the same few
functions to handle state and updates.

These smaller variants of the proposed model were also considered:

| Choice | Why it isn't used |
| --- | --- |
| `read(workspace, view; keywords...)` | The view author can't know how large the window is, so the renderer has to choose the values. Julia does not give Core the types of keywords. If a client sends `3`, an author's keyword `from::Float64` throws an error. The same value would also need both a keyword and a state field that saves it. |
| a separate type for each request | It would hold a second list of the same fields, such as the range of the signal and the saved zoom. |
| one supertype, with Core telling the two apart by their methods of `read` | It saves one name. But a view with only `read(data, view)` would still need fields for items and selections, and so know about items. |
| data views that also receive metadata | Section 6.3. |
| a function that says whether a view can show a value | A method of `read` already says so, and `AbstractDataView(data)` chooses the default. |
| one copy of state for each window | A view that is shown in two windows should look the same in both. Splitting a window already copies its view, when each should have its own state. |
| values that clients can turn into other types, as `cast` does today | Multiple dispatch gives each view a method for each type it can show. To use another value, a function makes it. |

## 10. Choices to make

1. **How a plot gets the data and the metadata of several items.** Take a plot of the I–V sweeps
   of the selected devices: one line for each item, from its data, with a color for each value of
   its metadata `device`. Its author wants to write only this, with plain Julia values:

   ```julia
   draw(sweeps, devices)    # sweeps: the data of each item, any Julia value; devices: its metadata
   ```

   Neither kind of view gives that:

   | | gets | handles by itself |
   | --- | --- | --- |
   | data view, `read(data, view)` | the data of one item | nothing |
   | workspace view, `read(workspace, view)` | the whole workspace | which items are computed, running or failed; asking for the others; loading their data; keeping it in the cache |

   This is a fault of the contract. Because neither kind fits, the plot views had to become
   workspace views, and DataBrowserPlots now copies what Core does for the other views (its
   `fitting`). The open question is how a view asks for the data and the metadata of several
   items, and only the parts it uses, while Core does the waiting and the loading.
2. **Who draws a view, the host or the client.** Today the two draw differently:

   ```text
   plot:   Julia host: data ──▶ Makie figure ──▶ WgpuMakie messages ──▶ client: viewer draws them
           zoom, hover, plot editor: in the viewer, and each zoom or edit goes back to the host
   table:  Julia host: data ──▶ client: renderer in TypeScript draws the rows
           scrolling: in the client, which reads the next rows from the host
   ```

   A view drawn by the host is one Julia function, but every interaction that changes it waits for
   the host, and each window needs a figure of its own in the host (the addresses `plot/<id>`). A
   view drawn by the client answers at once, but its author writes it in the client's language, for
   each client, and the host has to send it its values in a form that client reads. Neither fits
   every view: an I–V plot with fits wants Julia, a table of a million rows wants to scroll in the
   client. The open question is how one view contract covers both, and how an author chooses
   without writing a view twice.
3. **Zoom and scrolling between items.** In this proposal, all values of the same type in a
   `SmartView` share them. They stay as they are when another item is selected, which helps to
   compare similar signals or images. The other choice is to save them for each item. Each one then
   opens where the person left it, but the settings file grows with each item viewed.
4. **Conditions that are turned off.** Today, a condition with `show="show"` stays saved but
   changes nothing. In this proposal, the filter holds only conditions that apply, and a window keeps the
   ones that are turned off until it closes. To keep them after reopening, they need a second list
   in the state, which scripts can also change.
5. **What a client sends to filter and sort a view.** This proposal has the client send the lists of
   [4.2](#42-the-rules), and Core writes the SQL for `catalog.duckdb`. The other choice is that a
   client such as DBLive builds the SQL itself from what the person picks in its sort and filter
   builder. Core then needs to give clients the names of its tables and columns.
