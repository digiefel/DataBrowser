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
                                    their inputs, outputs and           tree, plot, value
                                    states
                                         │
                                         ▼
                                    databrowser.toml
```

The examples of this page use a workspace on `measurements`, a folder of CSV files:

```julia
using DataBrowser                       # the project, the workspace and the browser
using DataBrowser.DataBrowserAPI, DataBrowser.DataBrowserCore   # the view types, and the functions that read and write views
using DataBrowserPlots: MakieView, GraficoView
using CSV
using DataFrames: DataFrame

project = define_project("Measurements"; sources=["measurements"])
register_item!(project, :iv;
    detect=file -> endswith(file.filename, ".csv"),
    read=file -> DataFrame(CSV.File(file.filepath)),
    label=(data, metadata) -> metadata[:filename],
)

workspace = open_workspace(project)
wait_workspace_idle!(workspace)
files = sort(filter(endswith(".csv"), items(workspace)))    # the ids of the items read from the files
```

## Declaring a view

A view is a struct whose supertype is `AbstractView`. The type of each field says which part of the
view it is:

- A field of type `ViewInput` is an *input*: what the view shows. The field holds where that comes
  from, for example the items selected in a tree, or the output of another view.
- A field of type `SelectionOutput` is an *output* that holds what is selected in the view. Its
  parameter says what that is: `AbstractDataItem` for items, or `SubItem` for parts of their data,
  such as rows of a table.
- A field of type `ViewOutput` is an output that holds any other value that the view writes, such
  as the range that a person draws in a plot.
- A field of any other type is *state*: a value that the workspace keeps for the view, such as the
  sort of a table. The field holds the first value of the state.

`MetadataTable`, the table of metadata that DataBrowser provides, has one input, one output and these
states:

```julia
struct MetadataTable <: AbstractView
    items::Union{Nothing,ViewInput} # input: the items, one row for each; `nothing` for every item
    selection::SelectionOutput{AbstractDataItem}    # output: the items selected in the table
    first::Int                      # state: the position of the first item to read, 1 for the top
    count::Int                      # state: the largest number of items to read
    columns::Vector{String}         # state: the names of the columns to read, or empty for all
    filter::String                  # state: which items to show, as a SQL condition, such as "pulse > 2"
    widths::Dict{String,Float64}    # state: the width of each resized column, in pixels
    order::Vector{String}           # state: the names of the columns, in the order to show them
    hidden::Vector{String}          # state: the names of the columns that the table does not show
    sort::String                    # state: the order of the rows, as a SQL ORDER BY, such as "pulse DESC"
end
DataBrowserAPI.kind(::Type{MetadataTable}) = :metadata
```

A client writes the states as a person scrolls the table, sorts it, or resizes, moves or hides a
column.

The method of `kind` gives the *kind* of the view, a name such as `:metadata`. A client draws each
view of a kind that it has a renderer for, so two view types of the same kind share a renderer.
Every view type defines this method.

A new value of a state gives the view a new output, which every window then reads. Some states change only
how a client draws the output, such as the width of a column. The view type names them, and a new width then
reaches every window without a new output:

```julia
DataBrowserAPI.client_states(::MetadataTable) = (:widths, :order, :hidden)
```

You declare a view type of your own in the same way. The view below has an input and a state:

```julia
struct NoteView <: AbstractView
    items::ViewInput
    text::String
end
NoteView(; items=String[], text::AbstractString="") = NoteView(items, text)
DataBrowserAPI.kind(::Type{NoteView}) = :note
```

The keyword constructor gives each field its default. It takes `items` of any type, because
an address, such as `"view/tree/selection"`, becomes a `ViewInput` only in the field. When a view was saved before its type got a
new field, the workspace gives that field the value of `NoteView()` as it opens the view again.

A client shows a `NoteView` once it has a renderer for the kind `note`;
[the runtime interface](runtime-interface.md#Writing-a-renderer) describes how to write one. In
DataBrowserLive, a project gives that renderer as a *mod*, a file in the project's folder `mods` that
names the view type it draws, and DataBrowserLive loads it again each time the file is saved. A mod
can also replace the renderer of a view type that DataBrowser provides, or declare a view type with
no Julia code: it gives the starting value of each state, and the workspace keeps such views as
[`ClientView`](@ref)s. The
[README of DataBrowserLive](../lib/DataBrowserLive/README.md#mods) describes its two forms.

DataBrowser provides these view types:

| View type | Kind | Input | Output | State |
| --- | --- | --- | --- | --- |
| `MetadataTable` | `:metadata` | `items` | `selection` | `range`, `columns`, `filter`, `widths`, `order`, `hidden`, `sort` |
| `TreeView` | `:tree` | | `selection` | `range`, `columns`, `group`, `expanded`, `failed`, `groupby`, `sort`, `filter`, `collapsed` |
| `MakieView` | `:makie` | `items` | | `plot`, `plots`, `limits` |
| `GraficoView` | `:grafico` | `items` | | `plot`, `file`, `limits` |
| `TableView`, `ImageView`, `TextView`, `PageView` | `:data` | `items` | `selection` | `range` |
| `StructureView` | `:data` | `items` | `selection` | `range`, `expanded` |
| `SmartView` | `:data` | `items` | `selection` | `range`, `views` |
| `CodeView` | `:code` | `code`, `items` | | `views` |

A `MetadataTable` shows one row for each item of the workspace, groups included, with the metadata
of the item in the columns. With other `items`, it shows these. A `TreeView` shows items as a tree in which a group holds its members, for the kinds of
groups that its state `groupby` chooses. A source item whose read has given no result yet shows in
no tree, but in the list at the address `inbox`; one whose read failed shows in the list at `failed`,
and in the tree when its state `failed` is `"show"` or `"only"`. Two view types show a Makie figure of their items:

```text
MakieView    items ──▶ a plot that the project gives ──▶ Figure ──▶ Makie figure
GraficoView  items ──▶ a plot made by @plot ───────────▶ Figure ──▶ Makie figure
```

A `MakieView` shows a plot that the project gives for the type of the items, and a `GraficoView`
a plot made by `@plot` of Grafico, which the user builds in the plot editor. The state `limits`
of both keeps the zoom of each axis, so a new figure of other items, or of the same items after
the workspace opens again, shows the same part of each axis. The state `file` of a `GraficoView`
names a file of the project, such as `plots/grafico1.jl`, whose code makes the plot; the plot editor
writes the code of the plot there after each edit. As for every view, `output(workspace, view)` gives what a plot
view shows: its Makie figure, as `output(workspace, view).figure`.

A `CodeView` shows the code of the project that makes what another view shows. Its input `code` follows the code
of that view, at the address `view/<view id>/code`, so it shows other code when the user chooses another
plot or edits the file:

| The view that it follows | The code that it shows |
| --- | --- |
| a view of a type that the project defines | its method of `output` |
| a view of a mod without Julia code | the file of the mod |
| a `MakieView` | the functions that draw its plot, such as the call of `register_plot!` |
| a `GraficoView` | the file of its plot, or the plot printed as code until it has a file |
| a view that comes with DataBrowser, such as a `TreeView` | none |

The file of a `GraficoView` is both its code and what the view keeps of its plot, so an edit in the
plot editor shows in the code view, and an edit of the file shows in the plot. The input
can also follow a file of the project, such as `file/plots/grafico1.jl`:

```julia
visualize!(workspace, CodeView(; code="view/<view id>/code"); id="code")
read(workspace, "view/<view id>/code")                     # the same code, without a code view
write!(workspace, "view/code/input/code", "file/<path>")   # show a file instead
```

The output of a `CodeView` also says which parts of Julia code are a keyword, a string, a type and so on, so that
each client can color them.

A `CodeView` also shows what the code computes. In DataBrowserLive, each variable whose value it can show is underlined. A click on
the variable shows its value, and another click hides it. A short value, such as a number or `(x = 1, y = 2)`, stands at the
end of the line, and a larger one, such as a table, opens below. If the code gives a variable a value at several places, each place
shows its own. The values come from the run that made the plot, so the plot and the values always belong together. The value of each variable
has an address, so any other view can follow it:

```text
    the items of the plot ──▶ one run of `draw` ──┬──▶ the figure in the plot window
                                                  │
                                                  ├─ data    view/code/output/variables/2/data
                                                  └─ peak    view/code/output/variables/2/peak ──▶ any other view
```

```julia
output(view).variables[2]["peak"]                                       # the value, in Julia
write!(workspace, "view/code/state/views/2%2Fpeak", SmartView())        # show it in the code, as a click does
write!(workspace, "view/code/input/items", "view/<view id>/selection")  # the values for other items than those of the plot, from a run of their own
visualize!(workspace, TableView(); items="view/code/output/variables/2/peak", id="peak")
```

The number is that of the function: the code of a plot has two, `setup` and `draw`.

A code view that shows a file works in the same way for each function in the file that DataBrowser runs, such as `process`, and for the functions that these call. As `process` runs once for each item,
the values are those for the item that the input `items` follows. In DataBrowserLive, this is the item selected last. In Julia:

```julia
view = visualize!(workspace, CodeView(; code="file/<path>", items="view/<id of a tree>/selection"); id="file")
output(view).variables["process"]["total"]      # `total` in the call of `process` for the item selected in the tree
```

If the item was processed before you ask for a value, its `process` runs once more, and the workspace leaves out the result of that call. When an item fails,
the variables show the values from before the error.

### Run a script

A *script* is a Julia file of the project that no other code loads, for example one that exports a figure. A code view can run it as a whole. When you open a script,
it waits for a click on Run, or for the message `Run`. The button with two arrows, or the message `Start`, runs it at once and again after each save, while a window shows it:

```julia
view = visualize!(workspace, CodeView(; code="file/export.jl"); id="script")
send(view, Run())                                         # run the whole file
output(view).variables["script"]["total"]                 # the value of a variable outside its functions
output(view).script.error                                 # the error that ended it, with its line, or `nothing`
send(view, Start())                                       # run it again after each save
```

A script runs in `Main`, as with `include` in the REPL. So it uses the variable that holds the workspace there, and the REPL has the variables of the script afterwards:

```julia
using DataBrowser

total = 0.0
for item in workspace[["<item id>", "<item id>"]]
    global total += maximum(data(item).signal)    # a click on `total` or `item` shows the last value
end
write(joinpath(@__DIR__, "total.txt"), string(total))
```

### Change a value in the code

A *constant* is a value that is written out in the code, such as `9` or `:crimson`. In DataBrowserLive, a click on a constant with a gray
background opens its *widget*, a control below the line, such as a slider. While the user moves the slider, the plot follows,
and once the user lets go, the new value is in the file.

| Written in the code | Widget |
| --- | --- |
| `width = 9`, `1.5e-9` | a slider, and a field with buttons for one step |
| `0.5 .. 3` | a slider and a field for each end |
| `grid = true` | none: a click changes it to `false` |
| `:crimson`, `"#dc143c"`, `colorant"red"`, `(:gray, 0.5)`, `RGBf(1, 0, 0)` | a color picker with opacity |
| `Date(2026, 12, 20)`, `DateTime("2026-12-20T14:30:00")`, `Time(14, 30)` | a calendar, and fields for the time |
| `:dash`, `:star5`, `:viridis` | the line styles, markers or colormaps of Makie, each with a sample |
| `"a text"`, `:other_symbol`, `x[1]`, `0x1f` | none |

**A constant can contain others.** Then the outermost one has the widget, and its parts have none:

```julia
start = DateTime(2026, 12, 20)       # one date, with a calendar
start = DateTime(year, 12, 20)       # two numbers, 12 and 20: the date is known only when the code runs
color = (:gray, 0.5)                 # one color with its opacity
color = (:gray, alpha)               # one color, :gray
limits = (0, 8)                      # two numbers, since this tuple has no widget of its own
```

**A widget for a type of your own.** Take a project with pulses, written as `Pulse(2, 0.8)` in its code. The widget is a view, so you declare it like
every other view: a struct whose fields are its states, and a mod that draws it. Two methods connect it to the code. `widget` gives the view for a
piece of code, and `as_code` gives the code for a view:

```text
 code        pulse = Pulse(2, 0.8)
                        │  widget(Pulse, 2, 0.8)
                        ▼
 view        PulseView(2.0, 0.8)     ◀──▶   mods/pulse.js: a drawing of the pulse, whose corner the user drags
                        │                   view.write({ width: 3.1, height: 1.2 })
                        ▼
 view        PulseView(3.1, 1.2)
                        │  as_code(view)
                        ▼
 code        pulse = Pulse(3.1, 1.2)
```

```julia
# mods/pulse.jl
module PulseWidget
using DataBrowser: AbstractView, DataBrowserCore, DataBrowserWidgets
using Main: Pulse                      # struct Pulse; width::Float64; height::Float64; end

struct PulseView <: AbstractView
    width::Float64
    height::Float64
end
DataBrowserWidgets.widget(::Type{Pulse}, width::Real, height::Real) = PulseView(width, height)
DataBrowserCore.as_code(view::PulseView) = :(Pulse($(view.width), $(view.height)))
end
```

```js
// mods/pulse.js
export default {
  view: 'PulseView',
  render(el, rt, view) {
    const slider = Object.assign(document.createElement('input'), { type: 'range', max: 8, step: 0.1 })
    view.follow(['width'], () => (slider.value = view.state.width))
    slider.oninput = () => view.write({ width: Number(slider.value) })
    el.append(slider)
  },
}
```

This widget has one slider. The example `examples/widgets` of the repository has the drawing.

While the user holds the mouse button or a finger down, the code view only tries each new value, and it saves the last one when the user lets go. In a call,
an argument with the same value keeps its text, and comments stay. If the view computes something in Julia, give it a method of `output`, as for other views.

A method of `widget` gets the function that the code calls, and then the arguments, for every way to write a value:

```julia
DataBrowserWidgets.widget(::typeof(tuple), low::Real, high::Real) = RangeView(low, high)       # (0.5, 3)
DataBrowserWidgets.widget(::typeof(Base.vect), pulses::Pulse...) = TrainView(collect(pulses))  # [Pulse(2, 0.8), Pulse(1, 0.4)]
DataBrowserWidgets.widget(::Type{Pulse}; width::Real, height::Real) = PulseView(width, height) # Pulse(; width=2, height=0.8)
```

**A list of symbols.** A method of `DataBrowserWidgets.choices` gives the symbols that can stand in place of each other. After this one, a click on
`:sine` in the code shows all three:

```julia
DataBrowserWidgets.choices(::Val{:waveform}) = [:sine => "∿", :square => "⊓", :triangle => "△"]
```

The text after each symbol is a sample that the list shows beside it. It is one of three things: a character, as here; the lengths of the dashes and
gaps of a line, such as `"3 3"`; or colors, such as `"#440154 #21918c #fde725"`. The match goes by the symbol alone, so `:sine` has the
list wherever it stands in the code.

`methods(DataBrowserWidgets.widget)` and `methods(DataBrowserWidgets.choices)` show all widgets and lists in the REPL.

**Other views in the code.** The widgets come from the package DataBrowserWidgets, which extends the code view through one function,
`DataBrowserCore.code_parts`. Another package or a project can extend it in the same way. This extension puts a view on each `TODO` in the code:

```julia
using DataBrowser.DataBrowserCore: DataBrowserCore, CodePart
function DataBrowserCore.code_parts(::Val{:todos}, text, mod)
    first(at) = length(text, 1, at.offset)          # the number of the character
    return [CodePart(first(at), first(at) + 3, TodoView()) for at in eachmatch(r"TODO", text)]
end
```

### Switch a module off

A Julia file in the folder `mods` of the project holds one module, such as `mods/pulse.jl` above, and it loads with the workspace. You can switch such a module
off and on while the workspace is open, and also each group of widgets:

```julia
modules(workspace)                                      # "Colors" => true, "Numbers" => true, "pulse.jl" => true, ...
write!(workspace, "modules", Dict("pulse.jl" => false))    # Pulse(2, 0.8) has two numbers with a slider each now
write!(workspace, "modules", Dict("pulse.jl" => true))     # and the drawing again
```

`databrowser.toml` keeps what is off:

```toml
[Filters.modules]
"pulse.jl" = false
```

A module that is off stays in memory, and none of the methods that it adds to DataBrowser run. A change of the file while the module is off counts once it is on again.

### Change a file from Julia

A script or an agent changes a part of a file, and can try a value first:

```julia
(; text, version) = read(workspace, "file/<path>")
place = last(findfirst("width = 9", text))                # the character 9, in a file with only ASCII characters
change = (; version, first=place, last=place, new="12")

write!(workspace, "file/<path>", (; change..., trial=true))   # the plot shows it, and the file still has 9
write!(workspace, "file/<path>", change)                      # the file has 12
```

`version` is another one after each change of the file. If someone edits the file between the read and the write, the write fails, since the character can
belong to another part of the code then. Read the file again after each of your own changes too.

A view type whose `output` calls functions that the user chooses says where their code is with a method of
`DataBrowserAPI.code`.

A *data view* shows the data of each of its items, which is a value of any type, through a method
`output(value, view)` that turns one value into what a client draws. DataBrowser provides five data
views: a `TableView` shows a value as a table, or an array as a grid, an `ImageView` as an image, a
`TextView` as text, a `PageView` as an HTML page, and a `StructureView` as a list of fields. Like
any view, a data view follows a selection, and the workspace gives every data view its input
`items`, its state `range` and its output `selection`, the rows that a user selects. The author of a
data view writes only its own state, such as `expanded` of a `StructureView`.

A `SmartView` is a data view that routes each value to another data view: the one that the user
chose for the type of the value, kept in its state `views`, or else the one that
`AbstractDataView(value)` gives. A project adds a data view of its own as a subtype of
`AbstractDataView` with a method of `output`:

```julia
struct SpectrumView <: AbstractDataView end
DataBrowserAPI.output(spectrum::Spectrum, ::SpectrumView) = (; spectrum.energy, spectrum.counts)
DataBrowserAPI.AbstractDataView(::Spectrum) = SpectrumView()      # the data view chosen at first

visualize!(workspace, SpectrumView(); items="view/tree/selection", id="spectra")   # every item as a spectrum
visualize!(workspace, SmartView(); items="view/tree/selection", id="data")         # each item as what fits it
```

`SmartView(view)` starts with `view` chosen for every type of value. The
section [Showing data as another kind](#Showing-data-as-another-kind) says what happens when a value
does not suit a data view.

## Adding a view to a workspace

`visualize!(workspace, view; id)` adds a view to a workspace under an id, and returns the view of
the workspace. The tree below starts with every file selected. The table shows every item and
selects together with the tree, and the plot shows the selected items:

```julia
tree = visualize!(workspace, TreeView(; selection=Selection(files)); id="tree")
visualize!(workspace, MetadataTable(; selection=selection(tree)); id="metadata")
visualize!(workspace, MakieView(; items="view/tree/selection"); id="plot")
```

`views(workspace)["tree"]` gives the view `tree` again later, such as in the REPL.

This `MakieView` shows the plots that the project gives for the type of the items, with
`item_plots` or `register_plot!`. A `GraficoView` shows a plot made by `@plot` instead. The plot below shows the columns `time` and `brightness` of the data of each selected
item, with a color for each value of the metadata `star`:

```julia
using Makie, Grafico
plot = @plot mapping(:data.time, :data.brightness; color = binned(:star)) begin
    visual(Scatter; markersize = 4)
end
visualize!(workspace, GraficoView(plot; items="view/tree/selection"); id="brightness")
```

Whoever adds a view gives its id, a script as a client does. The id names the view for as long as
it exists, and it cannot hold a `/`. If the workspace already has a view with the same id, the call
fails, unless it says `replace=true`. Then the new view replaces the old one, and each output and
state keeps the value that it had under the same name. A script that runs at each start therefore
replaces its views, which keep the values of the last session.

However, when the script declares a state with another value than before, such as another plot,
the state takes the new value. In the same way, a view keeps what is selected in it until the
script starts it with other ids. In the example below, a person scrolls the table between the two
calls. The second call hides other columns, and the table stays where it was scrolled:

```julia
visualize!(workspace, MetadataTable(; selection=selection(tree)); id="metadata", replace=true)
visualize!(workspace, MetadataTable(; selection=selection(tree), hidden=["id", "groups"]); id="metadata", replace=true)
```

The workspace saves its views in the file `databrowser.toml`, but not a plot made by `@plot`. The
view shows that plot again once the script has added it.

A view has a host part, its Julia code, and a client part, which draws it in each window. A *message* is a Julia object that one part sends to the other when something happens, such as a
turn of the mouse wheel over a plot. Every message arrives, in order, while a client that reads a state or an output gets only its latest value. `messages(view)`
lists the messages that the host part takes. The author of a view type adds one with a method of [`receive`](@ref DataBrowserAPI.receive):

```julia
"Move the stage to a position in mm."
struct MoveTo
    position::Float64
end
struct Moved
    position::Float64
end
function DataBrowserAPI.receive(workspace, view::<type of the view>, window, message::MoveTo)
    <move the stage to message.position>
    send(window, Moved(message.position))
end
```

The renderer of the view opens its window with `rt.open`, and gets the messages of the host part there:

```js
const window = rt.open(view.id, ({ type, fields }) => {
  if (type === 'Moved') text.textContent = `at ${fields.position} mm`
}, () => {})
button.onclick = () => window.send('MoveTo', { position: 2.5 })
```

A script sends the same message with `send(views(workspace)["<view id>"], MoveTo(2.5))`.

The output of a view is computed again at each change of its code, its items and its states. A plot can take long to compute, and you may want to keep it while you edit its code. So you can
stop a plot, and let it run only when you say so:

```julia
view = views(workspace)["<view id>"]
send(view, Stop())     # keep what it shows
send(view, Run())      # compute the output once, with the present code, items and states
send(view, Start())    # compute at each change again
```

In DataBrowserLive, the button with two arrows in the title bar sends `Stop` and `Start`, and a plot or a code view that is stopped has a button for `Run`. A view of your own gets these buttons if its type has methods of `receive` for the three messages.

The values of the variables in a code view wait too while their plot is stopped, and `Run` to either view runs the code for both. You can also stop only the code view:
a click on a variable then starts no run, and its value comes with the next run of the plot or with `Run` to the code view.

`unvisualize!(workspace, id)` removes the view `id`, with its values, and returns it as it
was saved in `databrowser.toml`. The selection of the view also leaves the workspace, unless another
view shares or follows it.
`visualize!` takes that form back, so the view returns with its values:

```julia
removed = unvisualize!(workspace, "reference")
visualize!(workspace, removed; id="reference")
```

A read of the address `view/<id>` gives the same form without removing the view, so `visualize!`
also makes a copy of a view, with the same settings, that changes on its own from then on:

```julia
visualize!(workspace, read(workspace, "view/plot").view; id="plot2")    # a second plot view
```

A client adds and removes views in the same way, through the requests `view.add` and `view.remove`
of [the runtime interface](runtime-interface.md#Adding-and-removing-views). It adds a view of any
type that the address `viewtypes` lists: each type of the loaded code that has a method of `kind`
and a keyword constructor that takes no arguments, such as `NoteView` above. The new view takes
the default of each field. When the client also names a selection, each input that has no items by
default follows it, and a view of items shares it. The client gives the id of the new view, as a
script does to `visualize!`.

## Where an input takes its value from

An input takes the address of the value that it follows, in the same form from a script and from a
client. A client writes it to the address of the input, such as `view/plot/input/items`:

| What the input takes | The value of the input |
| --- | --- |
| `"view/tree/selection"` | the items selected in the view `tree`; the input follows the selection as it changes |
| `"item/picked"` | the members of the item `picked`, a `Selection`, as it changes; for an item that is no selection, that item |
| `"view/merged/output"` | the output of the view `merged`, computed again when it changes; also a piece of it, such as `"view/merged/output/total"`, or a state of a view |
| `["item/a.csv", "item/b.csv"]` | these items, with their latest data, whatever the selections do; `String[]` holds none |

A view can follow the output of another view, forming a chain. Each view in the chain has its own
code in its method of `output`, which reads the value of each input with `workspace[input]`. Two runs merged into one table, which a data view then shows:

```julia
@kwdef struct Merged <: AbstractView
    runs::ViewInput = String[]
end
DataBrowserAPI.kind(::Type{Merged}) = :merged
DataBrowserAPI.output(workspace, view::Merged) = reduce(vcat, data.(workspace[view.runs]))

visualize!(workspace, Merged(; runs="view/tree/selection"); id="merged")
visualize!(workspace, TableView(); items="view/merged/output", id="table")
```

When the selection of the tree changes, the output of `merged` and then the output of `table` get a
new revision, and a window that shows the table reads the merged table again. A view cannot follow
its own output, directly or through other views. A data view that follows a value that holds no
items, such as the merged table, shows that value as one entry, `value`.

`item_address(id)` gives the address of the item with the id `id`, such as `"item/lab%2Frun 1"` for
`"lab/run 1"`. In DataBrowserLive, the button beside the label of a window shows where its view takes
its items from. A drag from that button to another window makes the view follow the selection of that
window, and a click on it lists the views to follow, and a choice that keeps the items shown now.

`MakieView()` and the view types that show data take no items unless you give them some. `MetadataTable()` shows
every item that the sources and `process` give, groups included, unless you give it some items. A `TreeView` has no input: it always
shows every item. At its first level are the items that are in no group that the tree groups by, and every other item shows
under its groups. Both leave out the source items whose read has given no result yet, and the items that a
script or a view assigns, such as a selection.

```julia
visualize!(workspace, MakieView(; items=item_address.(files[1:1])); id="reference")
```

## Selecting items

Each view in which a person can select something has a *selection*: the items selected in it, or
the selected parts of their data. `selection(view)` gives what is selected now, and `select!`
changes it:

```julia
selection(tree)                                   # Selection("view/tree/selection", files)
members(selection(tree))                          # the ids of the selected items
workspace[members(selection(tree))]               # the table of these items
select!(tree, files[1:1])                         # the table selects the first file, and the plot shows it
```

`selection(tree)` is an item of the workspace, of type `Selection`, whose members are the selected
ids. A view that takes it keeps its id and looks up the members, so it follows the selection,
whether a person or a script changes it:

```text
    a click in the tree ─────┐                                    ┌──▶ "tree"       output selection
                             ├──▶ view/tree/selection ─────┼──▶ "metadata"   output selection
    select!(tree, files) ────┘    a Selection                     └──▶ "plot"       input items
```

As its own output, a view can take the selection of another view, as the table above does. Both
views then select together: a click on a row of the table also selects the item in the tree, and the
plot follows.

Views that select items can share a selection with each other, and so can views that select parts
of data. `visualize!` throws when one view selects items and the other selects parts of data. A
shared selection stays in the workspace while any view uses it, including after the view that it
came from is removed.

A selection can also have an id of your own. The views that take it share it or follow it, and it
stays until `delete!(workspace, "picked")`:

```julia
workspace["picked"] = Selection(files[1:1])
visualize!(workspace, TreeView(; selection=workspace["picked"]); id="picking")
visualize!(workspace, MakieView(; items="item/picked"); id="picked")
workspace["picked"] = Selection(files)            # both views show the change
```

`Selection(ids)` has no id, so it only gives a view the ids that are selected at first.

## Selecting parts of data

In a data view, a user selects rows of the tables that items hold. The members
of its selection are *subitems*, one for each item with a selected part. A subitem is an item whose
data is a view of the data of its parent, as `view(item, indices...)` makes it, and it follows the
latest version of the parent. Here, rows 3 to 5 of the table of one file are selected, with all its
columns:

```julia
table = visualize!(workspace, TableView(); items="view/tree/selection", id="table")
select!(table, [view(workspace["measurements/a.csv"], 3:5, :)])
```

```text
    "view/table/selection"               Selection   members: ["view/table/selection/measurements/a.csv"]
    "view/table/selection/measurements/a.csv"    SubItem     data: view(data(workspace["measurements/a.csv"]), 3:5, :)
```

A view that takes `selection(table)` shows the subitems. A `TableView` shows their data, which is the
selected rows, a `MetadataTable` shows one row for each subitem, and a plot draws them with the plots registered for their parents:

```julia
visualize!(workspace, MakieView(; items="view/table/selection"); id="part")
```

Each change of the selected part gives its subitem a new version, so these views update. A subitem
leaves the workspace when its part is no longer selected.

Every window that shows the data of an item as a table or a grid highlights the parts that its subitems hold, whether a
view or a script, as `workspace["peak"] = view(item, 3:5, :)`, made them. A read of
`item/{item}/subitems` gives, for each subitem, its id and its `indices`: for each dimension of the
data, the positions of the subitem as sorted ranges, from `parentindices` of the subitem. A change
of the subitems of an item, as when a subitem is assigned, removed or follows a new version of the
item, is a change of the item, so the address `item/{item}` gets a new revision and the window
reads again:

```julia
read(workspace, "item/measurements%2Fa.csv/subitems").subitems
# [(id = "view/table/selection/measurements/a.csv", indices = [[3:1:5], [1:1:2]])]: rows 3 to 5, both columns
```

A client writes what a person selects to the output of the view. A tree or a metadata table writes the
ids of the items. A table view writes the part of each item by its id: one index for each dimension
of the data. An index is a list of positions, `":"` for all of them, or a value with the name of its
type under `type`, such as `Dict("type" => "Grafico.Within", "x" => "V", "from" => 0.2, "to" => 0.5)`:

```julia
write!(workspace, "view/tree/selection", ["measurements/a.csv", "measurements/b.csv"])
write!(workspace, "view/table/selection", Dict("measurements/a.csv" => [[3, 4, 5], ":"]))
```

A read of the output gives the selection in the same form, whether a client or a script made it.
Each view that shares a selection gives the same value.

## Addresses and revisions

Each input, output and state of a view is a value with an *address*, a string that names it, and
a *revision*, a number that increases each time the value changes. The address is made of the id
of the view, the part of the view and the name of the field. Besides, `views` is the address of the
list of the views, and each client keeps its own settings at the addresses
`client/<client name>/<setting>`. For example, DataBrowserLive keeps which windows it shows, and where,
at `client/DataBrowserLive/layout`.

For the view `metadata` of the example:

| Address | Value | Gets a new revision when |
| --- | --- | --- |
| `views` | one row for each view | `visualize!` adds or replaces a view, `unvisualize!` removes one, or a view gets a new label |
| `view/metadata` | the view as saved in `databrowser.toml` | `visualize!` adds it, or one of its values is written |
| `viewtypes` | one row for each view type that a client can add | a method is defined, such as by a package that loads |
| `commands` | one row for each command of the project | a method is defined, such as after an edit of the project |
| `client/<client name>/<setting>` | a setting of a client | the client or a script writes it |
| `config` | the settings of the project | a client or a script changes one |
| `modules` | which modules are on | a client or a script switches one |
| `view/metadata/input/items` | the items of the input, one row for each | the input has other items, or one of its items gets a new result, label, tags or metadata |
| `view/metadata/output` | what the view shows | an input of the view gets a new revision, or one of its states is written, except its `client_states`; for a view without inputs, any item of the workspace changes |
| `view/<view id>/run`, for a view that takes `Run`, `Start` and `Stop` | when the code runs, and whether the view is behind | a client or a script chooses when, a run starts or ends, or something changes after the last run |
| `view/metadata/selection` | the ids of the items selected in the table | the selection changes, in this view, another view that shares it, or a script |
| `view/metadata/state/range` | the value that the view wrote last, `1:100` at first | the view writes it |
| `view/metadata/output/total` | one field of the output, and likewise any piece of a value | it has the revision of the output, and a subscriber is called only when the piece changed |
| `item/a.csv` | the item `a.csv`, with its data and metadata | the item gets a new result, label, tags, metadata or subitems |
| `view/metadata/label` | the label of the view: the one written last, else the one given to `visualize!`, else the name that `DataBrowserAPI.label` gives for the view, such as `Items` or the name of the plot that a plot view draws | a client writes it, or the default name changes with a state |

A change of a selection also gives a new revision to each input that follows it: in the example,
a click in the tree gives `view/plot/input/items` a new revision.

## Reading what a view shows

`output(workspace, view)` computes what a view shows, its *output*, from the items of the workspace. The states of the
view say what to compute, so a script can get any part of a tree or a table, with no window:

```julia
found = output(workspace, TreeView(; range=1:50, sort="label DESC"))
found.items.label    # the labels of the first 50 items of the tree, at most
found.total          # the number of all the items that the tree shows

output(workspace, MetadataTable(; range=1:30, columns=["id", "device"], sort="device, label DESC")).cells
output(workspace, MetadataTable(; range=1:30, sort="lower(label)")).cells    # without regard to case
```

`sort` is the text of a SQL `ORDER BY`, and `filter` a SQL condition, over a table of the items with the columns `id`, `label`
and one for each metadata key. Any expression that DuckDB can run works, and DuckDB does the sorting.

For a view of the workspace, `output` takes what `visualize!` returned. Each state has the value written last, as in the
window, and a keyword gives another one for this call alone:

```julia
output(tree).total                             # as the window shows the tree now
output(tree; range=101:150).items             # the next items, with the same sort and filter
```

A window reads the same output at the address `view/<id>/output`. Each output is a computation that the workspace
keeps, so two windows that read a view with the same states share one result, and a read after a change that the view
does not depend on computes nothing. The workers compute it ahead of background work. If its `output` calls `evaluate`, or
reads `workspace[ids]` of items that are not computed yet, it computes them on its own worker while it waits.

When you declare a view type of your own that shows items, give it a method of `output`. The method returns any value:

```julia
DataBrowserAPI.output(workspace, view::NoteView) = (; view.text, labels=workspace[items(workspace, view.items)].label)
```

## Reading and writing from Julia

Three functions read and write the values at these addresses. A client uses the same three
through the [runtime interface](runtime-interface.md), so a script can do everything that a
client does.

`read(workspace, address; asked...)` reads a part of the value at an address. The value is any
Julia value, and the reply names its *kind* in `kind`, which says what a part is. The items of an
input have the kind `:items`: a read takes `range`, the positions of the items, counted from 1,
and the reply holds these items as `table`, a
[`TablePart`](@ref) with one vector for each column, and the number of items of the input as
`total`. Every reply also holds the revision that the part shows as `revision`.

```julia
found = read(workspace, "view/metadata/input/items"; range=1:30, columns=["id", "label"])
found.table.label    # the labels of the first 30 items, at most
found.total          # the number of items of the input
```

What `read` returns depends on the address:

| Address | `kind` | The reply holds |
| --- | --- | --- |
| an input | `:items` | `table`, with one row for each item and the columns `id`, `label`, `groups`, `tags`, one for each metadata key of the workspace, and `readiness`, which is `"FAILED"` for an item that failed |
| the output of a view | `:output` | `output`, what `output(workspace, view)` returns (see [Reading what a view shows](#Reading-what-a-view-shows)) |
| an item, such as `item/map 3` | `:structure` | `data` and `metadata` of its latest version |
| the data of an item, such as `item/map 3/data` | the kind of the data | a part of the data; for an item that failed, the kind `:failure`, with `message`, the text of the error |
| a piece of a value, such as `view/tree/output/total` | the kind of the piece | a part of that piece |
| an output that holds a selection | `:array` or `:structure` | the ids of the selected items, or the indices of the selected part of each item, by its id |
| any other output, or a state | the kind of what was written | that value; `missing` for an output that was never written |
| the label of a view | `:text` | `value`, the label |
| a view, such as `view/metadata` | `:view` | `view`, the view as saved in `databrowser.toml`: a dictionary with the view as it was declared under `"view"`, its `"label"`, and the value written to each output and state under `"output"` and `"state"` |
| `views` | `:views` | `table`, with one row for each view, in the order in which they were added, and the columns `id`, `label`, `kind`, `inputs`, `outputs` and `state`, each a dictionary from the name of a field to its address, `follows`, from the name of each input that follows a value to the id of the selection or item, or to the address of any other value, and `selects`, from the name of each output that holds a selection to its `"id"` and to `"of"`, what it holds, `"items"` or `"parts"` |
| `viewtypes` | `:table` | `table`, with one row for each view type that a client can add, sorted by kind, and the columns `type`, the name of the type with its modules, such as `"DataBrowserPlots.MakieView"`, and `kind` |
| `commands` | `:table` | `table`, with one row for each command of the project, and the columns `name` and `title` |
| `client/<client name>/<setting>` | `:text` | `text`, the setting as JSON text; `missing` before the first write |
| `config` | `:text` | `text`, the settings of the project as JSON text |
| `modules` | `:text` | `text`, each module with whether it is on, as JSON text; `modules(workspace)` gives a dictionary |
| `grouptypes` | `:table` | `table`, with one row for each kind of the groups of the workspace, sorted by label, and the columns `kind`, the name that the state `groupby` of a tree takes, `label`, the name that the browser shows, and `groupby`, whether the project groups by it |

An address continues into its value, as the path of a file continues into a folder: after the
address of an item, an output, a state or an input, each word names a field of a structure, a key
of a dictionary, a column of a table or an element of an array, and an input continues by the id of
one of its items. A word that holds `/` or `%` writes them as `%2F` and `%25`. The read gives that
piece alone, and a subscriber of the address is called only when the piece changes:

```julia
read(workspace, "view/tree/output/total").value         # one field of the output of the tree
read(workspace, "view/plot/state/limits/1")             # the first element of a state
```

The address `item/{item}` holds the item with that id, and continues into its `data`, its
`metadata` and its `subitems`. The data is a value of any type, and a read gives a part of it in the
terms of its kind: rows and columns of a table, a range for each dimension of an array, a range of
bytes of a text, or a range of the fields of a struct:

```julia
read(workspace, "item/map 3/data"; ranges=[1:30, 1:8]).values         # a 30×8 matrix
read(workspace, "item/map 3/data"; ranges=[1:10:4000, 1:10:3000])     # every tenth element
read(workspace, "item/run 12/data/points"; rows=1:100)                # a field that is a table
read(workspace, "item/fit 2/data"; mime="text/plain").bytes           # what the REPL prints
read(workspace, "item/map 3/metadata/pulse").value                    # one value of its metadata
```

The docstring of `read` in [the API reference](api.md) describes each kind.

### Showing data as another kind

With `as`, a read first *casts* the value: it makes a value of another kind from it, such as a table
from a struct. The read then gives a part of the result. For example, the table of a struct has one
row for each field:

```julia
read(workspace, "item/fit 2/data"; as="table", rows=1:10).table    # the columns name and value
```

A data view casts a value that does not have the kind it shows. A `TableView` gives a table, and an
`ImageView` an array. DataBrowser casts a table to an array of its cells, and a struct or a
dictionary to a table of its fields. Any other cast fails, and the view shows the error. A project
adds a method of `cast` for a type of its own:

```julia
DataBrowserAPI.cast(::Val{:table}, spectrum::Spectrum) = (; energy=spectrum.energy, counts=spectrum.counts)
```

`read` never waits for an item. An item that is not computed yet shows the label and metadata of
its latest version that has a result, and an id that the workspace does not have shows empty
cells. Likewise, while the data of an item is computed or read from its store, the reply holds
`missing` with `working=true`, and the address gets a new revision when the data is there. Also,
`read` takes the time of the part that it returns, whatever the number of items and the size of
the data. With `sort`, the first read sorts every item of the input, and the workspace keeps the
last order of each view. After items join or leave the input, the next read goes once through all
its ids, and sorts only the items that joined.

`subscribe(f, workspace, address)` calls `f(revision)` once at the start, and again each time the
value at the address has a new revision. `f` gets the latest revision only: while a call of `f`
runs, the value may change several times, and one call follows with the latest revision. `close`
on the returned subscription ends the calls.

```julia
subscription = subscribe(workspace, "view/plot/input/items") do revision
    found = read(workspace, "view/plot/input/items"; range=1:30)
    println(found.total, " selected items at revision ", revision)
end
select!(tree, files[1:1])    # prints again, shortly after
close(subscription)
```

`write!(workspace, address, value)` gives an output, a state or a setting of a client a new value,
with a new revision. `write!` returns at once, and the subscribers of the address are called afterwards. A
selection changes shortly after `write!` returns, so a script that reads it next calls `select!`,
which waits for the change. A state takes the value converted to the type of its field. An input takes
the address that it follows, or a list of the addresses of items, as
[Where an input takes its value from](#Where-an-input-takes-its-value-from) shows.

```julia
write!(workspace, "view/table/state/hidden", ["id", "groups", "tags"])    # hide three columns
```

A client expands a group of a tree by writing the state `expanded`, which holds the ids of the
expanded groups. The first item of the tree of the example is the group of the folder:

```julia
write!(workspace, "view/tree/state/expanded", [output(tree).items.id[1]])
output(tree).total # 3: the group and its two members
```

The state `groupby` says which groups the tree groups by. Each group has a *kind*, the name of the
type of its value, as `kind(T)` gives it. An item shows under its nearest groups of a kind that
the tree groups by, and at the first level when it has none. A group of any other kind is an item
like any other: it shows as a line at its own place, with nothing under it. The state maps a kind
to `true` or `false`, and a kind that it does not name follows the project, through
`DataBrowserAPI.groupby`. A project groups by no kind unless it says otherwise, so the tree is then
a flat list of every item, the groups among them. For a folder `run`, a group of kind `Folder`,
that holds a file `a.dat`, a group of kind `File` that lists the two items read from it:

```text
    groupby                                   the tree
    ───────                                   ────────
    Dict()                                    a.dat
                                              a.dat#1
                                              a.dat#2
                                              run

    Dict("File" => true)                      ▾ a.dat
                                                  a.dat#1
                                                  a.dat#2
                                              run

    Dict("Folder" => true, "File" => true)    ▾ run
                                                  ▾ a.dat
                                                      a.dat#1
                                                      a.dat#2
```

The tree reads its lines from `catalog.duckdb`. The table `members` holds the groups of each item
and says which of these are the nearest, and the table `states` holds the kinds of the nearest
groups. The workspace writes both when the groups of an item change, for any choice of kinds. So
after a change of `groupby`, the next read shows every item in its new place.

```julia
write!(workspace, "view/tree/state/groupby", Dict("Folder" => true, "File" => true))
```

The address `grouptypes` lists the kinds of the groups of the workspace, each with its label and
whether the project groups by it. A project groups by the groups of a type `T` when it defines
`DataBrowserAPI.groupby(project, ::Type{<:T}) = true`.

The state `sort` orders the members of each group, and the first level, as it orders the rows of a
read of items:

```julia
write!(workspace, "view/tree/state/sort", "label, pulse DESC")
```

The state `filter` is a SQL condition on the items. The tree shows the items that meet it, with the
groups that hold them above them, opened:

```julia
show!(text) = write!(workspace, "view/tree/state/filter", text)
show!("contains(label, 'run') AND NOT contains(label, 'old')")
show!("id IN (SELECT id FROM tags WHERE tag = 'check')")      # only the items tagged check
show!("pulse BETWEEN 2 AND 5")
```

The state `search` holds words, as a person types them in the text field of the tree. The tree
shows the items whose label or kind contains one of them, and hides those that contain a word with
`-`:

```julia
write!(workspace, "view/tree/state/search", "run, -old")
```

## What the workspace keeps between sessions

The workspace keeps the views in `databrowser.toml`, the settings file of the workspace. The
file is in the folder of the Julia environment that is active when the workspace opens, next to
`tags.txt`. For each project, the file holds:

- the views in the order in which they were added, each with its id, its type and the fields
  that differ from the defaults of the type;
- the value written last to each state whose value differs from the declared one, and to each output
  that holds no selection;
- for each output that holds a selection, the id of the selection;
- the settings of the project that differ from those that its code gives;
- for each client, a section with its own settings, such as its layout.

A workspace reads the file when it opens, so it has the same views with the same values as when
it closed. If the project saves nothing (see [`ProjectConfig`](api.md#Project-config)), the workspace
reads the file and never writes it. The catalog of the workspace keeps each selection with its subitems, and the output gets
back the value that made it. After a `visualize!` or a `write!`, the workspace writes the file within
about a second, and it writes the file again when it closes.

The code decides which views can exist, and the file only gives their settings. A workspace
rebuilds each view from the name of its type, so the type has to be defined before the workspace
opens. If a view has a type that is not defined, such as one of a package that is not loaded yet, the
workspace opens without the view and prints a warning. The view stays in the file, and opens again
once its type is defined. To remove it from the file, call `unvisualize!` with its id. Each setting of a view comes back from the file with the type of its field. A setting that
the file lacks, holds with another type, or names with a type that is not defined takes the value
that the keyword constructor of the view type gives, with a warning that names the setting, and a
setting whose field the type no longer has is dropped with a warning too. The view itself always
opens. After such a change, the workspace writes the file again, within about a second.

## Showing the views in a client

`open_browser(workspace)` shows the workspace in DataBrowserLive, the desktop client:

```julia
browser = open_browser(workspace)
```

[`open_browser`](@ref DataBrowser.open_browser) says how to build the client. It calls
`serve(workspace)`, which lets a client connect to the workspace, and then starts the client:

```text
    Julia                                    DataBrowserLive
    ┌──────────────────────────┐             ┌──────────────────────────────┐
    │ the workspace            │             │ ┌─────────┬────────────────┐ │
    │                          │             │ │ tree    │ table          │ │
    │   tree, table, plot      │◀── serve ──▶│ │         ├────────────────┤ │
    │                          │             │ │         │ plot           │ │
    │ open_browser(workspace)  │             │ └─────────┴────────────────┘ │
    └──────────────────────────┘             └──────────────────────────────┘
```

To start a client yourself, such as the page in a browser, call `DataBrowser.serve(workspace)` in
place of `open_browser`, and connect the client to the address that `DataBrowser.address(server)` gives, such as
`ws://127.0.0.1:40123/3f9c…`. [The runtime interface](runtime-interface.md) describes how a client connects, and
`lib/DataBrowserLive/README.md` shows how to start one.

The client shows each view in a *window*, a part of the screen with a title bar, and a view lives
as long as a window shows it. A view that a script adds with `visualize!` gets a window, and
closing the last window of a view removes the view, as `unvisualize!` does; undo (Cmd+Z) brings
both back as they were. Splitting a window gives the new window a copy of the view, with its own
choice of plot, columns and sort. The command `window.open-view` (Alt+O) replaces the view of a
window with a new one: choosing `plot` adds a plot view. The client offers each kind
that a view type of the workspace declares and that the client has a renderer for, so a view type
that a script defines while the client runs joins the list. DataBrowserLive keeps the arrangement of
its windows at the address `client/DataBrowserLive/layout`, so the arrangement is the same after a restart.
`lib/DataBrowserLive/README.md` lists the commands and the keys of the client.

A window can also show a *terminal*, a shell of the user that starts in the folder of the
workspace. The command `terminal.new` (Alt+T) opens one in a new window, and closing its last
window stops it. The shell runs in the desktop app DataBrowserLive, which also holds the windows of
the client, so the shell responds while Julia is busy. A snapshot of each terminal's screen stays in a folder of
the Julia depot, so after a restart each terminal shows its old screen, with a button that starts a new shell below it. [The runtime interface](runtime-interface.md#Terminals) describes it.

A window can also show a *REPL* of the workspace: the Julia REPL, running in the Julia process
that holds the workspace. It runs code in `Main`, where the script that opened the workspace
defined `workspace` and its other names, and it has the help, package and shell modes of the Julia
REPL. The command `repl.new` (Alt+R) opens one in a new window, and closing its last window stops
it. The REPL shows what its code prints, also from the tasks and the programs that the code starts,
and Ctrl+C stops the code when it waits, as in `sleep` or `readline`, or when it prints. The
REPL evaluates on a thread of its own, beside the other REPLs, where Julia can't stop code that does
neither: a long computation, or a loop that reads files, runs to its end. A program of its shell mode,
such as `vim`, gets the keys of the window. The REPL ends with the Julia process, and `exit()` ends that process. The
next `open_browser` shows its old screen, with a new REPL below it, as for a shell.

When you call `open_browser` from a Julia REPL in a terminal, a window can show that same REPL:
"Open view" (Alt+O) lists it as `main REPL`. The terminal and the window show the
same text and the same line while you type, in either of them. The REPL has the size of the one that
you use, and goes on when you close the window.

The script `examples/transistors/transistors.jl` of the repository opens a tree, two plots and a
table of metadata on measured data:

```bash
julia --project=examples --threads=auto examples/transistors/transistors.jl
```
