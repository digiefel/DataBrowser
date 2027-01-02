# Views

A *view* is a declaration of something that a client can show, such as a table of the selected
items, a tree of every item, or a plot. You declare a view in Julia and add it to a workspace. The
workspace then holds the view, with its values, whether or not anything shows it. A *client* is a
program that shows views, such as the desktop application DataBrowserLive, and a *renderer* is the
part of a client that draws one kind of view.

```text
    your script                                the workspace                        a client
    ───────────                                ─────────────                        ────────
    workspace.views["<view id>"] = view   ──▶  the views, with the value     ◀──▶  one renderer for each
    workspace["views/<view id>/output"]   ◀──  and the revision of each of         kind of view: table,
                                               input, state and output             tree, plot, value
                                                    │
                                                    ▼
                                               databrowser.toml
```

The examples of this page use a workspace whose items are the tables in a folder of CSV files:

```julia
using DataBrowser                       # the project, the workspace and the browser
using DataBrowser.DataBrowserAPI, DataBrowser.DataBrowserCore   # the view types, and the functions of a view
using DataBrowserPlots: MakieView, GraficoView
using CSV
using DataFrames: DataFrame

project = define_project("<name of the project>"; sources=["<folder>"])
register_item!(project, :table;
    detect=file -> endswith(file.filename, ".csv"),
    read=file -> DataFrame(CSV.File(file.filepath)),
    label=(data, metadata) -> metadata[:filename],
)

workspace = open_workspace(project)
wait_workspace_idle!(workspace)
keys(workspace.items)    # the ids of the items, which the examples below write as "<item id>"
```

## Declaring a view

A view has four parts. Its output is what its code computes from its input and its state:

```text
    input                                state
    data from elsewhere, which           what changes as the user works in the view,
    the view only reads                  with what the user selected
      │                                    │
      └────────────────┬───────────────────┘
                       ▼
                      code
                       │
                       ▼
                     output
                     what a client draws, with the items or the
                     data that belong to what the user selected
```

You declare a view with a struct, which holds the state, and a method of `output`, which is the code. The arguments of the method before the view
are the input. This view shows a histogram of the numbers that its items hold, where `histogram(values, bins)` is a function of the project:

```julia
@kwdef struct HistogramView <: AbstractView
    bins::Int = 20
end
DataBrowserAPI.output(items, view::HistogramView) = (; counts=histogram(reduce(vcat, data.(items)), view.bins))

workspace.views["<view id>"] = HistogramView()
workspace["views/<view id>/input/items"] = "views/<id of the view to follow>/output/selection"    # shows what is selected in another view
workspace["views/<view id>/state/bins"] = 40
workspace["views/<view id>/output/counts"]                                                         # the 40 counts
```

Each part has an address, a text that says where in the workspace a value is. The word after `input` is the name of the argument, and the word after
`state` is the name of the field. Each field needs a default, which `@kwdef` gives. When the input or the state changes, the workspace computes the
output again, and each window that shows the view draws the new one. The workspace also gives every view a selection and a label, so the struct has no field for them.

The input is a vector of items when it follows items. When it follows another value, such as the output of another view, the
argument is that value. If some of the items failed, the method gets the others, and the window says how many failed
(see [Items that failed](#Items-that-failed)). A method can take several inputs, as in `output(items, reference, view::<view type>)`, and a view without an input has the method `output(view::<view type>)`.

A client draws the view with a *renderer*, a JavaScript function. In DataBrowserLive, a project gives it in a *mod*, a file in the project's folder `mods`:

```js
// mods/histogram.js
export default {
  view: 'HistogramView',
  render(el, view) {
    view.follow('output/counts', counts => drawBars(el, counts))
    el.onwheel = event => view.write({ bins: view.state.bins + Math.sign(event.deltaY) })
  },
}
```

`view.follow` calls the function with the counts at first, and again each time they change. `view.state` has the present value of each state, and `view.write` changes a state for every window of the view. A renderer that shows
only a part of a long output asks for this part, so the workspace sends nothing else:

```js
const show = view.follow('output/counts', counts => draw(el, counts), { from: 1, to: 100 })
show({ from: 101, to: 200 })    // after a scroll
```

DataBrowserLive loads a mod again each time the file is saved. A mod can also replace the renderer of a view type that DataBrowser provides, or declare a view type with
no Julia code: it gives the starting value of each state, and the workspace keeps such views as
[`ClientView`](@ref)s. The [README of DataBrowserLive](../lib/DataBrowserLive/README.md#mods) describes the two forms of a mod, and
[the runtime interface](runtime-interface.md#Writing-a-renderer) how a renderer works in any client.

When a view was saved before its type got a new field, the workspace gives that field its default as it opens the view again.

Some states change only how a client draws the output, such as the width of a column. The workspace sees which states `output` reads, as `view.<state>`. When a state
changes that it did not read, every window gets the new value, and `output` does not run again.

A client finds the renderer of a view by its *kind*, a name such as `:metadata`. The kind is the name of the view type, unless the type has a method of `kind`, with which several types
can share a renderer.

DataBrowser provides these view types:

| View type | Kind | Input | State |
| --- | --- | --- | --- |
| `MetadataTable` | `:metadata` | `items` | `range`, `columns`, `filter`, `sort`, and from the renderer `widths`, `order`, `hidden` |
| `TreeView` | `:tree` | | `range`, `columns`, `group`, `groupby`, `expanded`, `collapsed`, `failed`, `filter`, `search`, `sort` |
| `MakieView` | `:makie` | `items` | `choice`, and from the renderer `limits`, `size`, `plot_transition_s` |
| `GraficoView` | `:grafico` | `items` | `choice`, and from the renderer `limits`, `size`, `plot_transition_s` |
| `TableView` | `:data` | `items` | `range`, `choice` |
| `ImageView`, `TextView`, `PageView` | `:data` | `items` | `range` |
| `StructureView` | `:data` | `items` | `range`, `expanded` |
| `SmartView` | `:data` | `items` | `range`, `views`, `choice` |
| `CodeView` | `:code` | `code`, `items` | `views` |

Each type chooses its own states. A table and a tree list items, so they have a filter and a sort. A state that only the drawing uses, such as the zoom of a plot, comes from the renderer, so its address exists once a client
has connected or the saved view has a value for it.

A `MetadataTable` shows one row for each item of the workspace, groups included, with the metadata
of the item in the columns. With other `items`, it shows these. A `TreeView` shows items as a tree in which a group holds its members, for the kinds of
groups that its state `groupby` chooses. A source item whose read has given no result yet shows in
no tree, but in the list at the address `inbox`; one whose read failed shows in the list at `failed`,
and in the tree when its state `failed` is `"show"` or `"only"`. Two view types show a Makie figure of their items:

```text
MakieView    items ──▶ a plot that the project gives ──▶ Figure ──▶ Makie figure
GraficoView  items ──▶ a plot made by @plot ───────────▶ Figure ──▶ Makie figure
```

A `MakieView` shows a plot that the project gives for the type of the items, or the figure that code of your own makes, and a `GraficoView`
a plot made by `@plot` of Grafico, which the user builds in the plot editor. The state `limits`
of both keeps the zoom of each axis, so a new figure of other items, or of the same items after
the workspace opens again, shows the same part of each axis. As for every view, `workspace["views/<view id>/output"]` gives what a plot view shows, here with its Makie figure in the field `figure`.

The code of a `GraficoView` is its plot, and you can assign it, as a file of the project or as a plot:

```julia
workspace["views/<view id>/code"] = Address("files/plots/grafico1.jl")    # the code in this file makes the plot
workspace["views/<view id>/code"] = @plot mapping(:data.<x column>, :data.<y column>)
workspace["views/<view id>/code"] = [Address("files/plots/grafico1.jl"), Address("files/plots/grafico2.jl")]    # the user picks one in a menu
```

The plot editor changes the picked plot. It writes the code of this plot to its file after each edit. For a plot without a file, the first edit makes one.

A `CodeView` shows the code of the project that makes what another view shows. Its input `code` follows the code
of that view, at the address `views/<id of the view to follow>/code`, so it shows other code when the user chooses another
plot or edits the file:

| The view that it follows | The code that it shows |
| --- | --- |
| a view of a type that the project defines | the code that you gave to this view, if any, and then the methods of `output` |
| a view of a mod without Julia code | the file of the mod |
| a `MakieView` | the picked one of its functions. For a plot of the project: where it was made, such as the call of `register_plot!`, and its functions `setup` and `draw` |
| a `GraficoView` | the file of the picked plot, or the plot printed as code until it has a file |
| a view that comes with DataBrowser, such as a `TableView` | the code that you gave to this view, if any |

The code of a `GraficoView` is a file that the user can edit, so an edit in the
plot editor shows in the code view, and an edit of the file shows in the plot. The input
can also follow a file of the project, such as `files/plots/grafico1.jl`. A list shows several things at once, one below the other: files, codes of views, and functions, which no view
needs to use:

```julia
workspace.views["<id of the code view>"] = CodeView()
workspace["views/<id of the code view>/input/code"] = "views/<id of the view to follow>/code"
workspace["views/<id of the code view>/input/code"] = "files/<path>"    # show a file instead
workspace["views/<id of the code view>/input/code"] = [<function>, "files/<path>", "views/<id of the view to follow>/code"]
```

The output of a `CodeView` also says which parts of Julia code are a keyword, a string, a type and so on, so that
each client can color them.

A `CodeView` also shows what the code computes. In DataBrowserLive, each variable whose value it can show is underlined. A click on
the variable shows its value, and another click hides it. A short value, such as a number or `(x = 1, y = 2)`, stands at the
end of the line, and a larger one, such as a table, opens below. If the code gives a variable a value at several places, each place
shows its own. The values come from the run that made the plot, so the plot and the values always belong together.
The value of each variable has an address, so another view can show it:

```text
    the items of the plot ──▶ one run of `draw` ──┬──▶ the figure of the plot
                                                  │
                                                  └──▶ the value of each variable of `draw`, at
                                                       views/<id of the code view>/output/variables/2/<variable> ──▶ any other view
```

```julia
workspace.views["<id of the code view>"] = CodeView()
workspace["views/<id of the code view>/input/code"] = "views/<id of the view to follow>/code"

# The value, in Julia.
workspace["views/<id of the code view>/output/variables/<function>/<variable>"]
# Show the value in the code, as a click does.
workspace["views/<id of the code view>/state/views/<function>%2F<variable>"] = SmartView()
# Get the values for the items selected in a view, from a run of their own.
workspace["views/<id of the code view>/input/items"] = "views/<id of the view to follow>/output/selection"
# Show the value in another view.
workspace.views["<view id>"] = view::AbstractView
workspace["views/<view id>/input/items"] = "views/<id of the code view>/output/variables/<function>/<variable>"
```

`<function>` is the position of the function in the code view, counted from 1. The code of a plot has two functions, `setup`
and `draw`.

The state `views` of the code view has one entry for each value that it shows, under the key `<function>/<variable>`. In an address, each `/` starts a
new word, so a `/` inside a key or an id is written `%2F`.

A code view that shows a file works in the same way for each function in the file that DataBrowser runs, such as `process`, and for the functions that these call. As `process` runs once for each item,
the values are those for the item that the input `items` follows. In DataBrowserLive, this is the item selected last. In Julia:

```julia
workspace.views["<view id>"] = CodeView()
workspace["views/<view id>/input/code"] = "files/<path>"
workspace["views/<view id>/input/items"] = "views/<id of the view to follow>/output/selection"
workspace["views/<view id>/output/variables/process/<variable>"]    # its value in the call of `process` for the item selected in the other view
```

If the item was processed before you ask for a value, its `process` runs once more, and the workspace leaves out the result of that call. When an item fails,
the variables show the values from before the error.

### Run a script

A *script* is a Julia file of the project that no other code loads, for example one that exports a figure. A code view can run it as a whole. When you open a script,
it waits for a click on Run, or for the message `Run`. The button with two arrows, or the message `Start`, runs it at once and again after each save, while a window shows it. The project saves this choice, so the script
also runs when you open the project again with its code view:

```julia
workspace.views["<view id>"] = CodeView()
workspace["views/<view id>/input/code"] = "files/export.jl"
view = workspace.views["<view id>"]
wait(send(view, Run()))                                        # run the whole file
workspace["views/<view id>/output/variables/top-level/total"]  # the value of a variable outside its functions
workspace["views/<view id>/output/script/error"]               # the error that ended it, with its line, or `nothing`
send(view, Start())                                            # run it again after each save
```

A script runs in `Main`, as with `include` in the REPL. So it uses the variable that holds the workspace there, and the REPL has the variables of the script afterwards:

```julia
using DataBrowser

total = 0.0
for item in workspace.items[["<item id>", "<item id>"]]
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

**Other views can follow a widget.** The output of a widget is its value: `9` for a slider, and a `Date` for a calendar. If the widget is a list of
values, such as the line styles, its output is the whole list, and its selection is the chosen value. For the color picker, the output is the colors with a name, and the selection is the chosen color.

This view shows the value of the third constant in the first piece of the code, and gets each new value once it is in the file:

```julia
workspace.views["<view id>"] = SmartView()
workspace["views/<view id>/input/items"] = "views/<id of the code view>/output/parts/1/3/output"
```

For the chosen value of a list, the address ends in `/output/selection`.

**A widget for a type of your own.** Take a project with pulses, written as `Pulse(2, 0.8)` in its code. The widget is a view, so you declare it like
every other view: a struct whose fields are its states, an `output`, and a mod that draws it. Two more methods connect it to the code. `widget` gives the view for a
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
using DataBrowser: AbstractView, DataBrowserAPI, DataBrowserCore, DataBrowserWidgets
using Main: Pulse                      # struct Pulse; width::Float64; height::Float64; end

struct PulseView <: AbstractView
    width::Float64
    height::Float64
end
DataBrowserWidgets.widget(::Type{Pulse}, width::Real, height::Real) = PulseView(width, height)
DataBrowserCore.as_code(view::PulseView) = :(Pulse($(view.width), $(view.height)))
DataBrowserAPI.output(view::PulseView) = Pulse(view.width, view.height)
end
```

```js
// mods/pulse.js
export default {
  view: 'PulseView',
  render(el, view) {
    const slider = Object.assign(document.createElement('input'), { type: 'range', max: 8, step: 0.1 })
    view.follow(['width'], () => (slider.value = view.state.width))
    slider.oninput = () => view.write({ width: Number(slider.value) })
    el.append(slider)
  },
}
```

This widget has one slider. The example `examples/widgets` of the repository has the drawing.

While the user holds the mouse button or a finger down, the code view only tries each new value, and it saves the last one when the user lets go. In a call,
an argument with the same value keeps its text, and comments stay.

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
keys(workspace.modules)                  # "Colors", "Numbers", "pulse.jl" and so on
workspace.modules["pulse.jl"]            # true: the module is on
workspace.modules["pulse.jl"] = false    # Pulse(2, 0.8) then has two numbers with a slider each
workspace.modules["pulse.jl"] = true     # and the drawing again
```

A Julia file that you add to `mods` while the workspace is open loads when you save it. If it fails to load, DataBrowser prints the error, and tries again at the next save.

`databrowser.toml` keeps what is off:

```toml
[<name of the project>.modules]
"pulse.jl" = false
```

A module that is off stays in memory, and none of the methods that it adds to DataBrowser run. A change of the file while the module is off counts once it is on again.

### Change a file from Julia

A script or an agent changes a part of a file, and can try a value first:

```julia
(; text, version) = read(workspace, "files/<path>")
place = last(findfirst("width = 9", text))                # the character 9, in a file with only ASCII characters
change = (; version, first=place, last=place, new="12")

workspace.files["<path>"] = (; change..., trial=true)    # the plot shows it, and the file still has 9
workspace.files["<path>"] = change                       # the file has 12
```

`workspace.files["<path>"]` alone gives the text, and an assigned text replaces the whole file. `version` is another one after each change of the file. If someone edits the file between the read and the write, the write fails, since the character can
belong to another part of the code then. Read the file again after each of your own changes too.

A view type with a field `choice` lets the user pick one of a list of functions, and the method `DataBrowserAPI.code(view::<view type>)` gives the list that it starts with.

A *data view* gets the items that it shows, and a *workspace view*, such as the tree, gets the whole workspace. A method `output(items, view)` of a data view
can compute one output from all items, as a histogram does, or return one output for each item. DataBrowser provides five data
views that show each item on its own, whatever the type of its data: a `TableView` shows a value as a table, or an array as a grid, an `ImageView` as an image, a
`TextView` as text, a `PageView` as an HTML page, and a `StructureView` as a list of fields. Like
any view, a data view has the input `items` and a selection, here the rows that a user selects. These views also have the state `range`, the positions of the items that the output holds.

A `SmartView` is a data view that routes each value to another data view: the one that the user
chose for the type of the value, kept in its state `views`, or else the one that
`AbstractView(value)` gives. A project adds a data view of its own as a subtype of
`AbstractView`. If its `output` returns a generator over the items, which looks like a list in round brackets, the view shows each item on its own:

```julia
struct <view type> <: AbstractView end
DataBrowserAPI.output(items, view::<view type>) = (<what the client draws for `item`> for item in items)

workspace.views["<view id>"] = <view type>()
workspace["views/<view id>/input/items"] = "views/<id of the view to follow>/output/selection"
```

A `SmartView` needs a method for one value too, and can then choose the view for data of this type:

```julia
DataBrowserAPI.output(value::<type of the data>, view::<view type>) = <what the client draws>
DataBrowserAPI.output(items::AbstractVector{<:AbstractDataItem}, view::<view type>) = (output(data(item), view) for item in items)
DataBrowserAPI.AbstractView(::<type of the data>) = <view type>()    # the first choice for this type
```

`SmartView(view)` starts with `view` chosen for every type of value. The
section [Showing data as another kind](#Showing-data-as-another-kind) says what happens when a value
does not suit a data view.

## Adding a view to a workspace

`workspace.views` holds the views of a workspace by their ids. To add a view, assign it to an id:

```julia
workspace.views["<view id>"] = view::AbstractView
workspace.views["<view id>"]    # the view in the workspace, with the present values of its states
```

The arguments of the view type give the first value of its states. Assign its inputs after you add it, by their addresses:

```julia
workspace.views["<view id>"] = <view type>(; <state>=<value>)
workspace["views/<view id>/input/items"] = "views/<id of the view to follow>/output/selection"    # show what is selected in another view
```

Most views show nothing until they have an input. A `MetadataTable` shows every item until then.

A `MakieView` shows the plots that the project gives for the type of the items, with
`item_plots` or `register_plot!`. A `GraficoView` shows a plot made by `@plot` instead. The plot below shows two columns of the data of
each of its items, with a color for each value of a metadata key:

```julia
using Makie, Grafico
plot = @plot mapping(:data.<x column>, :data.<y column>; color = binned(:<metadata key>)) begin
    visual(Scatter; markersize = 4)
end
workspace.views["<view id>"] = GraficoView(plot)
workspace["views/<view id>/input/items"] = "views/<id of the view to follow>/output/selection"
```

Whoever adds a view gives its id, a script as a client does. The id names the view for as long as
it exists, and it cannot hold a `/`. A client shows the *label* of the view, for example in the title of its
window: a name that the view type gives, or the one that you assign.

```julia
workspace["views/<view id>/state/label"] = "<label>"
```

If the workspace already has a view with the same id, the new view takes its place, with the states, the
selection and the label of the new view. So a view that a script assigns at each start looks as the script says,
whatever the user changed before. To keep what the user changed, add the view only when the workspace does not have it:

```julia
haskey(workspace.views, "<view id>") || (workspace.views["<view id>"] = view::AbstractView)
```

The workspace saves its views in the file `databrowser.toml`, but not a plot made by `@plot`. When a script
keeps such a view from the last session, it therefore assigns the plot again:

```julia
workspace["views/<view id>/code"] = plot
```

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

The renderer of the view opens its window with `ws.open`, and gets the messages of the host part there:

```js
const host = ws.open(view.id, ({ type, fields }) => {
  if (type === 'Moved') text.textContent = `at ${fields.position} mm`
})
button.onclick = () => host.send('MoveTo', { position: 2.5 })
```

A script sends the same message with `send(workspace.views["<view id>"], MoveTo(2.5))`. A widget in the code view gets no messages: its renderer writes the states of the widget.

The output of a view is computed again at each change of its code, its items and its states. A plot can take long to compute, and you may want to keep it while you edit its code. So you can
stop a plot, and let it run only when you say so:

```julia
view = workspace.views["<view id>"]
send(view, Stop())        # keep what it shows
wait(send(view, Run()))   # compute the output once, with the present code, items and states
send(view, Start())       # compute at each change again
```

In DataBrowserLive, the button with two arrows in the title bar sends `Stop` and `Start`, and a plot or a code view that is stopped has a button for `Run`.

The values of the variables in a code view wait too while their plot is stopped, and `Run` to either view runs the code for both. You can also stop only the code view:
a click on a variable then starts no run, and its value comes with the next run of the plot or with `Run` to the code view.

To copy a view, assign it to another id. The copy starts with the same values, and changes on its own from then on:

```julia
workspace.views["<id of the copy>"] = workspace.views["<view id>"]
```

`delete!` removes a view with its values. The selection of the view also leaves the workspace, unless another
view shares or follows it. To bring the view back later, first read it in the form that `databrowser.toml` holds:

```julia
saved = read(workspace, "views/<view id>").view
delete!(workspace.views, "<view id>")
workspace.views["<view id>"] = saved    # the view, with the values that it had
```

A client adds and removes views in the same way, through the requests `view.add` and `view.remove`
of [the runtime interface](runtime-interface.md#Adding-and-removing-views). It adds a view of any
type that the address `viewtypes` lists: each type of the loaded code that has a constructor without arguments,
such as `HistogramView` above. The new view takes
the default of each field. When the client also names a selection, the input `items` of the new view
follows it, and a view that lists items shares it. The client gives the id of the new view, as a
script does.

## Where an input takes its value from

An input of a view says what the view shows. It holds an address, which says where in the workspace
that is, as a path says where a file is. For example, a view can show the items that the user selects in
another view, the *view to follow*:

```text
    the user selects items    the workspace keeps the                                        the view has this address in
    in the view to follow     selection at this address                                      its input, so it shows the items
    ┌──────────┐              ┌───────────────────────────────────────────────────┐          ┌─────────────────────────────────────────────────────────────┐
    │ ☑ item 1 │              │ views/<id of the view to follow>/output/selection │          │ "views/<id of the view to follow>/output/selection"         │
    │ ☑ item 2 │ ───────────▶ │   item 1, item 2                                  │ ───────▶ │   shows item 1 and item 2                                   │
    │ ☐ item 3 │              │                                                   │          │                                                             │
    └──────────┘              └───────────────────────────────────────────────────┘          └─────────────────────────────────────────────────────────────┘
```

When the selection changes, the view shows the new selection. To show something else, give the input another
address:

| What the view should show | The input |
| --- | --- |
| the items that the user selects in another view | `"views/<id of the view to follow>/output/selection"` |
| always the same item | `"items/<item id>"` |
| several items, always the same | `["items/<item id>", "items/<another item id>"]` |
| one item, and beside it the items that the user selects | `["items/<item id>", "views/<id of the view to follow>/output/selection"]` |
| the output of another view | `"views/<id of the view to follow>/output"` |
| one field of the output of another view | `"views/<id of the view to follow>/output/<field>"` |
| nothing | `String[]` |

A list shows each item once, even if two of its addresses lead to that item. It holds only addresses of items and of
selections. When an item gets new data, the view shows the new data.

You can change the input at any time:

```julia
workspace["views/<view id>/input/items"] = [
    "items/<item id>",                                     # an item that the view always shows
    "views/<id of the view to follow>/output/selection",   # and what is selected in the other view
]
```

`item_address(id)` gives the address of the item with that id, with `%2F` for each `/` in the id: the item
`lab/run 1` has the address `items/lab%2Frun 1`.

### Show the output of another view

A view can compute a value from its items, and another view can show that value:

```text
    the items ──▶ a view that computes a value ──▶ views/<id of the first view>/output ──▶ a view that shows it
```

The first view has a type of your own, with a method of `output` that computes the value from the items. The second view can be any data view:

```julia
struct <view type> <: AbstractView end
DataBrowserAPI.output(items, view::<view type>) = <a value computed from items>

workspace.views["<id of the first view>"] = <view type>()
workspace["views/<id of the first view>/input/items"] = "views/<id of the view to follow>/output/selection"
workspace.views["<id of the second view>"] = view::AbstractView
workspace["views/<id of the second view>/input/items"] = "views/<id of the first view>/output"
```

When the selection changes, the workspace computes the value again, and the second view shows the new one. A view cannot
follow its own output, directly or through other views.

### Give a view code of its own

The method of `output` belongs to a view type, so all views of the type share it. To merge, filter or sort the data in one view alone, give this view code of its own: a function that the
workspace calls with the items. The method of `output` then gets the result in place of the items:

```text
items ──▶ merged ──▶ strong ──▶ output(<one table>, view) ──▶ the window shows one table
          strong ∘ merged       the method for all views of the type
          the code of this view
```

The code can also be a list of functions, and the view type decides what the list means. A `SmartView`, a `TableView`, a `MakieView` and a `GraficoView` run one function of the list: a button
in the window shows the picked one, and a click on it lists them. Its label is the state `choice`, which a script can set too. A `MakieView` has a label for each type of item,
since each type has its own plots:

```julia
merged(items) = reduce(vcat, data.(items))                    # one table of all the items
strong(table) = table[table.<column> .> 1, :]

workspace["views/<view id>/code"] = strong ∘ merged           # `merged` runs first
workspace["views/<view id>/code"] = [merged, strong ∘ merged] # a list, of which the first is picked
workspace["views/<view id>/state/choice"] = "strong ∘ merged" # pick the other one
workspace["views/<id of a MakieView>/state/choice"] = Dict("<type of the items>" => "<label of a plot>")
code(workspace.views["<view id>"])                            # the list
workspace["views/<view id>/code"] = nothing                   # the items as they are
```

A function can also be the last value of a file, as in `Address("files/<path>")`. The code of another view, `Address("views/<id of another view>/code")`, gives both views the same
list, and each view picks its own function.

When you save the file of a function, the view shows the new result. A code view of the view shows the picked functions in the order in which they run, and then the methods of its type. The workspace
saves the name of each function with its module, and the path of a file. It can't save a function without a name, such as `items -> …`, or a
plot of the project in a list of your own.

Every view that shows items or their data can have code of its own. What the code can give depends on the view:

| View | What its code gives |
| --- | --- |
| a table, a histogram, or a view type of your own | any value that a method of `output` for this view takes |
| a `MakieView` | the figure. Without code of your own, the list has the plots of the project that fit the items |
| a `GraficoView` | the plot itself, so a list holds several plots or files of plots |
| a tree or a metadata table | the items to show, in their order unless the state `sort` gives another, as that of a tree does at first. The code gets all items of the workspace, or those of the input of the table |

A plot of the project is a function from items to a figure, so it goes together with functions of your own. Here, each plot draws only the first item:

```julia
first_item(items) = items[1:1]
workspace["views/<id of a MakieView>/code"] = [plot ∘ first_item for plot in code(workspace.views["<id of a MakieView>"])]
```

To give a list another meaning, such as to run all its functions and show the results side by side, a view type of your own has a field `code` in place of `choice`. Its method of `output` then gets the items as they are, and runs the functions itself:

```julia
@kwdef struct <view type> <: AbstractView
    code::Vector{Function} = Function[]
end
DataBrowserAPI.output(items, view::<view type>) = [f(items) for f in view.code]
```

A view type with neither field, such as `TreeView`, takes one function:

```julia
large(items) = filter(item -> item isa <item type> && length(data(item)) > 1000, items)    # a group is an item too, without data
workspace["views/<id of a tree>/code"] = large
```

If the code of a tree or a metadata table looks at the data of the items, the workspace computes every item that it looks at. A filter or a sort by metadata in the window needs no data, so it stays fast with many items.

### Items that failed

The `read` or the `process` of an item can throw an error. If a view gets such an item beside others, the method of `output` and the code of the view get only the others:

```text
items a, b, c; b failed ──▶ output([a, c], view) ──▶ what the window shows
                            b and its error      ──▶ the list of errors, which opens at the bottom left
```

So an average or a merged table is that of the items that work.

If every item failed, the view shows the error of the first one. A view that shows each item on its own, such as a `TableView`, shows the error in the place of the item.

### Share a state between views

A state can follow an address too, written as `Address("<address>")`, since a state can also be a plain text. Two views with the same address as a state share this state:

```julia
workspace["views/<id of another view>/state/sort"] = Address("views/<view id>/state/sort")
```

A new sort in either view then changes both. A state can also follow a value that no user changes, such as a field of the output of another view. It then changes with that value until
the user or a script gives the state a value of its own. To end the following and keep the present value, assign the state its own address.

### The inputs of the views that come with DataBrowser

In DataBrowserLive, the button beside the label of a window shows where its view takes
its items from. A drag from that button to another window makes the view follow the selection of that
window. A click on it lists the views to follow, and a choice that keeps the items shown now.

`MakieView()` and the view types that show data take no items unless you give them some. `MetadataTable()` shows
every item that the sources and `process` give, groups included, unless you give it some items. A `TreeView` has no input: it always
shows every item. At its first level are the items that are in no group that the tree groups by, and every other item shows
under its groups. Both leave out the source items whose read has given no result yet, and the items that a
script or a view assigns, such as a selection.

## Selecting items

Every view has a selection. It is a state, as it changes when the user works in the view, and it also has a result in the output, which other views follow:

```text
    the user selects items ──┐                                          ┌──────────────────────────────────┐        ┌──▶ input of another view
    in the view              ├──▶ views/<view id>/state/selection ─────▶│ views/<view id>/output/selection │ ───────┤
    a script assigns ids ────┘    what the user selected                │ the items that belong to it      │        └──▶ workspace[<address>]
                                                                        └──────────────────────────────────┘
```

In a table, the user selects items, so both hold the same items. In a plot, the user draws a rectangle, so the state holds the rectangle, and the output the data in it.
A script assigns the state and reads the output:

```julia
workspace["views/<view id>/state/selection"] = ["<item id>"]       # selects one item
picked = workspace["views/<view id>/output/selection"]             # Selection("views/<view id>/output/selection", ["<item id>"])
members(picked)                                                    # the ids of the selected items
workspace.items[members(picked)]                                   # the selected items, each with its data
```

With `view = workspace.views["<view id>"]`, `selection(view)` gives the same as the second line. A new selection leaves the rest of the output as it is, so a click computes nothing again.

Another view can use the selection in two ways. With the selection as its input, the other view *follows* it: it shows the selected items. With the same selection as its state,
the two views *share* it: they select together.

```julia
workspace["views/<id of another view>/input/items"] = "views/<view id>/output/selection"                  # follows the selection
workspace["views/<id of another view>/state/selection"] = Address("views/<view id>/state/selection")      # shares the selection
```

A shared selection stays in the workspace while any view uses it, including after the view that it came from is removed. To give a view a selection of its own again, assign the address of
its own state, `Address("views/<id of another view>/state/selection")`.

### Select something that is no item

In a view type of your own, the user may pick something that is neither an item nor a part of its data, such as a bar of a histogram. The renderer writes what the user picked, for example the position of the
bar, with `view.write({ selection: 3 })`. A method of `selected` then says which items, or which parts of their data, belong to it. It takes the same input as `output`:

```julia
function DataBrowserAPI.selected(items, view::HistogramView, bar::Integer)
    return [Base.view(item, in_bar(data(item), bar, view.bins)) for item in items]    # the values of each item in this bar
end
```

A view in which the user selects items or parts of their data needs no such method.

## Selecting parts of data

In a data view, a user selects rows of the tables that items hold. The members
of its selection are *subitems*, one for each item with a selected part. A subitem is an item whose
data is a view of the data of its parent, as `view(item, indices...)` makes it, and it follows the
latest version of the parent. Here, rows 3 to 5 of the table of one item are selected, with all its
columns:

```julia
workspace["views/<id of the data view>/state/selection"] = [view(workspace.items["<item id>"], 3:5, :)]
```

```text
    "views/<id of the data view>/output/selection"              Selection   members: ["views/<id of the data view>/output/selection/<item id>"]
    "views/<id of the data view>/output/selection/<item id>"    SubItem     data: view(data(workspace.items["<item id>"]), 3:5, :)
```

In a plot, the user selects data with a rectangle: the second button of the bar over the figure turns the tool on, and a drag draws the rectangle. The view then
selects the rows of each item whose points are in it, and for a heatmap the part of the matrix. This works for each kind of 2D plot that draws columns of the
data as they are, such as lines, bars and histograms, without any code in the project. A plot can also draw numbers that its code computed, such as the average of several items. No item has these numbers, so the selection
is then a new item with a table of the points in the rectangle, with the columns `x` and `y`:

```text
    the plot draws                       the user drags from x = 0.1 to 0.3        "views/<id of the plot>/output/selection" holds
    ──────────────────────────────       ──────────────────────────────────        ──────────────────────────────────────────────
    columns V and I of an item           rows 2 to 4 have V from 0.1 to 0.3        view(item, [2, 3, 4], :), with all its columns
    V and the average of I of 5 items    3 points are in the rectangle             a table with 3 rows: x is V, y is the average
```

If the items of the plot change, the rectangle stays, and the view selects again what is in it.

A view that follows this selection shows the subitems. A `TableView` shows their data, which is the
selected rows, a `MetadataTable` shows one row for each subitem, and a plot draws them with the plots registered for their parents:

```julia
workspace["views/<view id>/input/items"] = "views/<id of the data view>/output/selection"
```

Each change of the selected part gives its subitem a new version, so these views update. A subitem
leaves the workspace when its part is no longer selected.

Every window that shows the data of an item as a table or a grid highlights the parts that its subitems hold, whether a
view or a script, as `workspace.items["<id of the subitem>"] = view(item, 3:5, :)`, made them. The address
`items/<item id>/subitems` gives, for each subitem, its id and its `indices`: for each dimension of the
data, the positions of the subitem as sorted ranges, from `parentindices` of the subitem. A change
of the subitems of an item, as when a subitem is assigned, removed or follows a new version of the
item, gives the address `items/<item id>` a new revision, and the window
reads again. The views that show the item keep their output, since the data is the same:

```julia
workspace["items/<item id>/subitems"]
# [(id = "views/<id of the data view>/output/selection/<item id>", indices = [[3:1:5], [1:1:2]])]: rows 3 to 5, both columns
```

A client writes what the user selects as texts and numbers. For a view that selects items, it writes the
ids of the items. For a data view, it writes the part of each item by its id: one index for each dimension
of the data. An index is a list of positions, `":"` for all of them, or a value with the name of its
type under `type`, such as `Dict("type" => "Grafico.Within", "x" => "V", "from" => 0.2, "to" => 0.5)`:

```julia
workspace["views/<view id>/state/selection"] = ["<item id>", "<another item id>"]
workspace["views/<id of the data view>/state/selection"] = Dict("<item id>" => [[3, 4, 5], ":"])
```

The address `views/<view id>/state/selection` gives the selection in the same form, whether a client or a script made it.
Each view that shares a selection gives the same value.

## Addresses and revisions

The input, the state, the code and the output of a view each have an address and
a *revision*, a number that increases each time the value changes. The address `views` is the address of the
list of the views, and each client keeps its own settings at the addresses
`clients/<client name>/<setting>`. For example, DataBrowserLive keeps which windows it shows, and where,
at `clients/DataBrowserLive/layout`.

The addresses of a view and of the workspace:

| Address | Value | Gets a new revision when |
| --- | --- | --- |
| `views` | one row for each view | a view is added, replaced or removed, or gets a new label |
| `views/<view id>` | the view as saved in `databrowser.toml` | it is added or replaced, or one of its values is written |
| `viewtypes` | one row for each view type that a client can add | a method is defined, such as by a package that loads |
| `commands` | one row for each command of the project | a method is defined, such as after an edit of the project |
| `clients/<client name>/<setting>` | a setting of a client | the client or a script writes it |
| `config` | the settings of the project | a client or a script changes one |
| `modules` | which modules are on | a client or a script switches one |
| `views/<view id>/input/items` | the items of the input, one row for each | the input has other items, or one of its items gets a new result, label, tags or metadata |
| `views/<view id>/output` | what the view shows | an input of the view gets a new revision, its code changes, or a state that its code read is written; for a view of the whole workspace, such as a tree, any item of the workspace changes |
| `views/<view id>/run`, for a view that takes `Run`, `Start` and `Stop` | when the code runs, and whether the view is behind | a client or a script chooses when, a run starts or ends, or something changes after the last run |
| `views/<view id>/state/selection` | what the user selected in the view | the user or a script selects something, in this view or in another view that shares the selection |
| `views/<view id>/output/selection` | the items, or the parts of their data, that belong to it | the selection changes, or other items belong to it |
| `views/<view id>/code` | the functions in the code of the view | the code changes, others are assigned, or the user picks another one |
| `views/<view id>/state/<state>` | the value written last, and at first the one that the view was declared with | the view writes it |
| `views/<view id>/output/<field>` | one field of the output, and likewise any piece of a value | it has the revision of the output, and a subscriber is called only when the piece changed |
| `items/<item id>` | an item, with its data and metadata | the item gets a new result, label, tags, metadata or subitems |
| `views/<view id>/state/label` | the label of the view: the one written last, else the name that `DataBrowserAPI.label` gives for the view, such as `Items` or the name of the plot that a plot view draws | a client writes it, or the default name changes with a state |

A change of a selection also gives a new revision to each input that follows it.

## Reading what a view shows

A script can call `output` itself, with the same arguments as the workspace does. A tree and a table take the workspace, and a table then its input, where `nothing` stands for every item. So a script can get
any part of a tree or a table, with no window:

```julia
found = output(workspace, TreeView(; range=1:50, sort="label DESC"))
found.items.label    # the labels of the first 50 items of the tree, at most
found.total          # the number of all the items that the tree shows

output(workspace, nothing, MetadataTable(; range=1:30, columns=["id", "device"], sort="device, label DESC")).cells
output(workspace, nothing, MetadataTable(; range=1:30, sort="lower(label)")).cells    # without regard to case
```

`sort` is the text of a SQL `ORDER BY`, and `filter` a SQL condition, over a table of the items with the columns `id`, `label`
and one for each metadata key. Any expression that DuckDB can run works, and DuckDB does the sorting.

The output of a view of the workspace is at its address, where the windows read it too. Each state has the value written last. To use
another value of a state for one call alone, call `output` with the view of the workspace:

```julia
workspace["views/<view id>/output"]                         # as the window shows the view now
output(workspace.views["<view id>"]; <state>=<value>)       # with another value of one state
```

Each output is a computation that the workspace
keeps, so two windows that read a view with the same states share one result, and a read after a change that the view
does not depend on computes nothing. The workers compute it ahead of background work. If its `output` calls `evaluate`, or
reads `workspace.items[ids]` of items that are not computed yet, it computes them on its own worker while it waits.

The output of a plot is a Makie `Figure`. All windows of the view show the same figure, for example on a computer and on a phone, so a zoom in one of them shows in all.
Makie lays out a figure for one size, which is the size of the window that you work in, and the other windows scale the figure to fit. The first click in such a window
only gives the plot the size of that window. A script gets a figure of its own, with all of the data and the size that the code of the plot gives: each read of the output runs this code and gives a new `Figure`.

```julia
save("<file name>.png", workspace["views/<view id>/output/figure"])    # the plot, without the zoom of the windows
workspace["views/<view id>/state/size"] = [900, 600]                   # another size, in all windows
```

When a plot gets other items, its lines and axes move to their new places. The setting `plot_transition_s` of the project says how many seconds this takes. To give one plot a time of its own, change
its state with the same name:

```julia
workspace["views/<view id>/state/plot_transition_s"] = 1          # one second for this plot, and 0 shows the next figure at once
workspace["views/<view id>/state/plot_transition_s"] = nothing    # the time of the project again
```

If the output of your own view type has a size, such as an image that `output` draws, give the type a field `size::Vector{Int}`. The windows then share it in the same way
(see [`output`](@ref DataBrowserAPI.output)).

## Reading and writing from Julia

`workspace[address]` gives the value at an address, and an assignment gives it a new one. So a script can do everything that a client does:

```julia
workspace["views/<view id>/state/<state>"]              # the value of a state
workspace["views/<view id>/state/<state>"] = <value>    # a new value, converted to the type of the field
workspace["items/<item id>/label"]                      # the label of an item
```

`workspace.views`, `workspace.items`, `workspace.files`, `workspace.tags`, `workspace.modules` and `workspace.clients` are dictionaries of the
same values. They take each id as it is, so these two lines give the same item:

```julia
workspace.items["lab/run 1"]
workspace["items/lab%2Frun 1"]
```

The page [Reading and writing by address](code/lib/DataBrowserCore/src/Workspace/Addresses.md) lists every address, with what you can assign to it.

`workspace[address]` waits for a value that is not computed yet, and gives the whole value. A window has to show
something at once, and needs only the part of the value that is on screen. So a client reads through the [runtime interface](runtime-interface.md)
with the function `read(workspace, address; asked...)`. The value is any
Julia value, and the reply names its *kind* in `kind`, which says what a part is. The items of an
input have the kind `:items`: a read takes `range`, the positions of the items, counted from 1,
and the reply holds these items as `table`, a
[`TablePart`](@ref) with one vector for each column, and the number of items of the input as
`total`. Every reply also holds the revision that the part shows as `revision`.

```julia
found = read(workspace, "views/<view id>/input/items"; range=1:30, columns=["id", "label"])
found.table.label    # the labels of the first 30 items, at most
found.total          # the number of items of the input
```

What `read` returns depends on the address:

| Address | `kind` | The reply holds |
| --- | --- | --- |
| an input | `:items` | `table`, with one row for each item and the columns `id`, `label`, `groups`, `tags`, one for each metadata key of the workspace, and `readiness`, which is `"FAILED"` for an item that failed |
| the output of a view | `:output` | `output`, what the method of `output` returns (see [Reading what a view shows](#Reading-what-a-view-shows)) |
| an item, at `items/<item id>` | `:structure` | `data` and `metadata` of its latest version |
| the data of an item, at `items/<item id>/data` | the kind of the data | a part of the data; for an item that failed, the kind `:failure`, with `message`, the text of the error |
| a piece of a value, such as `views/<view id>/output/total` | the kind of the piece | a part of that piece |
| the selection of a view, in its state or its output | `:array` or `:structure` | the ids of the selected items, or the indices of the selected part of each item, by its id; in the state, also anything else that the user picked |
| a state | the kind of what was written | the value written last |
| the label of a view | `:text` | `value`, the label |
| a view, at `views/<view id>` | `:view` | `view`, the view as saved in `databrowser.toml`: a dictionary with the view as it was declared under `"view"`, its `"label"`, and the value of each input and state under `"input"` and `"state"` |
| `views` | `:views` | `table`, with one row for each view, in the order in which they were added, and the columns `id`, `label`, `kind`, `inputs` and `state`, each a dictionary from the name of an input or a state to its address, `follows`, from the name of each input that follows a value to the id of the selection or item, or to the address of any other value, and `selects`, with the `"id"` of the selection of the view and `"of"`, what the user selects there, `"items"` or `"parts"` |
| `viewtypes` | `:table` | `table`, with one row for each view type that a client can add, sorted by kind, and the columns `type`, the name of the type with its modules, such as `"DataBrowserPlots.MakieView"`, and `kind` |
| `commands` | `:table` | `table`, with one row for each command of the project, and the columns `name` and `title` |
| `clients/<client name>/<setting>` | `:text` | `text`, the setting as JSON text; `missing` before the first write |
| `config` | `:table` | `table`, one row for each setting of the project, with its value, the value that the project gives, and its docstring |
| `modules` | `:text` | `text`, each module with whether it is on, as JSON text |
| `grouptypes` | `:table` | `table`, with one row for each kind of the groups of the workspace, sorted by label, and the columns `kind`, the name that the state `groupby` of a tree takes, `label`, the name that the browser shows, and `groupby`, whether the project groups by it |

An address continues into its value, as the path of a file continues into a folder: after the
address of an item, an output, a state or an input, each word names a field of a structure, a key
of a dictionary, a column of a table or an element of an array, and an input continues by the id of
one of its items. In a word, `%25` stands for `%`, as `%2F` stands for `/`. The read gives that
piece alone, and a subscriber of the address is called only when the piece changes:

```julia
read(workspace, "views/<view id>/output/<field>")       # one field of the output
read(workspace, "views/<view id>/state/<state>/1")      # the first element of a state
```

The address `items/<item id>` holds the item with that id, and continues into its `data`, its
`metadata` and its `subitems`. The data is a value of any type, and a read gives a part of it in the
terms of its kind: rows and columns of a table, a range for each dimension of an array, a range of
bytes of a text, or a range of the fields of a struct:

```julia
read(workspace, "items/<item id>/data"; ranges=[1:30, 1:8]).values         # a 30×8 matrix
read(workspace, "items/<item id>/data"; ranges=[1:10:4000, 1:10:3000])     # every tenth element
read(workspace, "items/<item id>/data/points"; rows=1:100)                # a field that is a table
read(workspace, "items/<item id>/data"; mime="text/plain").bytes           # what the REPL prints
read(workspace, "items/<item id>/metadata/pulse").value                    # one value of its metadata
```

The docstring of `read` in [the API reference](api.md) describes each kind.

### Showing data as another kind

With `as`, a read first *casts* the value: it makes a value of another kind from it, such as a table
from a struct. The read then gives a part of the result. For example, the table of a struct has one
row for each field:

```julia
read(workspace, "items/<item id>/data"; as="table", rows=1:10).table    # the columns name and value
```

A data view casts a value that does not have the kind it shows. A `TableView` gives a table, and an
`ImageView` an array. DataBrowser casts a table to an array of its cells, and a struct or a
dictionary to a table of its fields. Any other cast fails, and the view shows the error. A project
adds a method of `cast` for a type of its own:

```julia
DataBrowserAPI.cast(::Val{:table}, value::<type of the data>) = (; <column>=value.<field>, <another column>=value.<another field>)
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
subscription = subscribe(workspace, "views/<view id>/input/items") do revision
    found = read(workspace, "views/<view id>/input/items"; range=1:30)
    println(found.total, " items at revision ", revision)
end
workspace["views/<view id>/input/items"] = "items/<item id>"    # prints again, shortly after
close(subscription)
```

After an assignment, a read gives the new value at once, and the workspace calls the subscribers of the address shortly after.

A client expands a group of a tree by writing the state `expanded`, which holds the ids of the
expanded groups:

```julia
workspace["views/<id of the tree>/state/expanded"] = ["<id of a group>"]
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
workspace["views/<id of the tree>/state/groupby"] = Dict("Folder" => true, "File" => true)
```

The address `grouptypes` lists the kinds of the groups of the workspace, each with its label and
whether the project groups by it. A project groups by the groups of a type `T` when it defines
`DataBrowserAPI.groupby(project, ::Type{<:T}) = true`.

The state `sort` orders the members of each group, and the first level, as it orders the rows of a
read of items:

```julia
workspace["views/<id of the tree>/state/sort"] = "label, pulse DESC"
```

The state `filter` is a SQL condition on the items. The tree shows the items that meet it, with the
groups that hold them above them, opened:

```julia
address = "views/<id of the tree>/state/filter"
workspace[address] = "contains(label, 'run') AND NOT contains(label, 'old')"
workspace[address] = "id IN (SELECT id FROM tags WHERE tag = 'check')"      # only the items tagged check
workspace[address] = "pulse BETWEEN 2 AND 5"
```

The state `search` holds words, as the user types them in the text field of the tree. The tree
shows the items whose label or kind contains one of them, and hides those that contain a word with
`-`:

```julia
workspace["views/<id of the tree>/state/search"] = "run, -old"
```

## What the workspace keeps between sessions

The workspace keeps the views in `databrowser.toml`, the settings file of the workspace. The
file is in the folder of the Julia environment that is active when the workspace opens, next to
`tags.txt`. For each project, the file holds:

- the views in the order in which they were added, each with its id, its type and the fields
  that differ from the defaults of the type;
- the value written last to each state whose value differs from the declared one;
- the address of each input, and of each state that follows an address;
- the settings of the project that differ from those that its code gives;
- for each client, a section with its own settings, such as its layout.

A workspace reads the file when it opens, so it has the same views with the same values as when
it closed. If the project saves nothing (see [`ProjectConfig`](api.md#Project-config)), the workspace
reads the file and never writes it. The catalog of the workspace keeps each selection with its subitems, and the output gets
back the value that made it. After a change of a view or a setting, the workspace writes the file within
about a second, and it writes the file again when it closes.

The code decides which views can exist, and the file only gives their settings. A workspace
rebuilds each view from the name of its type, so the type has to be defined before the workspace
opens. If a view has a type that is not defined, such as one of a package that is not loaded yet, the
workspace opens without the view and prints a warning. The view stays in the file, and opens again
once its type is defined. To remove it from the file, call `delete!(workspace.views, "<view id>")`. Each setting of a view comes back from the file with the type of its field. A setting that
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
as long as a window shows it. A view that a script adds gets a window, and
closing the last window of a view removes the view; undo (Cmd+Z) brings
both back as they were. Splitting a window gives the new window a copy of the view, with its own
choice of plot, columns and sort. The command `window.open-view` (Alt+O) replaces the view of a
window with a new one: choosing `plot` adds a plot view. The client offers each kind
that a view type of the workspace declares and that the client has a renderer for, so a view type
that a script defines while the client runs joins the list. DataBrowserLive keeps the arrangement of
its windows at the address `clients/DataBrowserLive/layout`, so the arrangement is the same after a restart.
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
