# DataBrowser for agents

DataBrowser shows data and the results of computations in *views*, such as a tree of items, a table or
a plot. A project is Julia code: it says where the data comes from, how to read it into *items*, how to process them and
how to draw them. One Julia process runs that code, holds the open workspace, and keeps running between your commands.

You run Julia code in that process with `curl`, from a terminal of DataBrowser. The variable `DATABROWSER_URL` holds the
address. The address changes when DataBrowser restarts, and it gives full access to the process, so don't
write it into a file or a message.

## Run code

```sh
curl -s "$DATABROWSER_URL/repl/agent" --data-binary @- <<'END'
x = [1, 2, 3]
println("sum: ", sum(x))
x .^ 2
END
```

The answer is the text that a Julia REPL would show: what the code prints, then the value of its last line, or
the error. Quote `'END'`, so that the shell leaves `$` and `\` alone. For one short line, `--data-raw 'sum(x)'` also works.

`agent` is a REPL, which starts when you first send it code. The user can open it in a window, where your code and its
results appear, and can type there too. Every REPL evaluates in `Main`, so you and the user have the same variables. A variable
that you assign replaces the one of the user with that name: choose new names.

| Command | Answer |
| --- | --- |
| `curl -s "$DATABROWSER_URL/repl/agent?wait=10" --data-binary …` | waits 10 seconds for the code instead of 60; the code runs on |
| `curl -s "$DATABROWSER_URL/repl/agent/wait"` | the result of code that still ran |
| `curl -s -X POST "$DATABROWSER_URL/repl/agent/stop"` | stops the code once it next waits or prints; a pure computation runs to its end |
| `curl -s "$DATABROWSER_URL/repl/<REPL id>?lines=100"` | the last lines that the window of a REPL shows, also of one where the user works |
| `curl -s "$DATABROWSER_URL/view/<view id>"` | the path of a picture of the view, 800 by 600 pixels unless you add `?width=…&height=…`, and the errors of its page |
| `curl -s "$DATABROWSER_URL"` | this guide, with the REPLs that run now |

## Look things up

The documentation of every function is in Julia. Send `?` and a name as the code, such as `?query`, and read it before you use a
function for the first time. `names(DataBrowser)` lists the functions of DataBrowser.

```julia
using DataBrowser: data, id            # Grafico has another `data`
workspace                              # what the workspace holds, and where
keys(workspace.items)                  # the id of every item
item = workspace.items["<item id>"]    # one item
data(item)                             # its data, any Julia value
query(workspace, "SELECT * FROM items LIMIT 5")    # the metadata of the items, with SQL
workspace.errors                       # why items failed
workspace.views                        # the ids of the views
workspace.views["<view id>"]           # one view, with the addresses of its values
workspace.views["<id of a new view>"] = MetadataTable()    # add a view; the types of views end in View or Table
```

An *address* is a text that says where a value is, as a path says where a file is. `workspace[<address>]` reads the value there, and an
assignment changes it:

```julia
workspace["views/<view id>/output/selection"]                     # what is selected in a view
workspace["views/<view id>/state/selection"] = ["<item id>"]      # select one item there
workspace["items/<item id>/failure"]                              # why one item failed
```

In an address, each `/` starts a new word, so a `/` inside an id is written `%2F`: `items/lab%2Frun 1` for the item `lab/run 1`.
`workspace.items["lab/run 1"]` takes the id as it is. In the folder that `pkgdir(DataBrowser)` gives, the first lines of
`lib/DataBrowserCore/src/Workspace/Addresses.jl` list all addresses.

The names for plots, such as `Figure`, `Axis` and `lines!`, are those of Makie, and come with `using DataBrowser.WgpuMakie`.

## Change the project

The code of the project is in files of its folder, and what should stay belongs there: code that you send to a REPL is gone
when Julia ends. After you save a changed function in a file, DataBrowser loads it and computes again what the change affects.
A new call such as `register_plot!(project, …)` does not run by itself: write it into the file, and also send it to the
REPL. Then check the result, for example with `data(workspace.items["<item id>"])`.

## Show data in a view

A *view* shows data in a window. Create it with its type, which says how to draw. Then set its input, its code and its state, each at its address. The window follows every assignment:

```julia
# how to draw; opens the window
workspace.views["<view id>"] = TableView()
# which items: those selected in another view
workspace["views/<view id>/input/items"] = "views/<id of the view to follow>/output/selection"
# what to do with them first, if anything
workspace["views/<view id>/code"] = <function>
# what the user can also change
workspace["views/<view id>/state/label"] = "<title of the window>"
# what the window draws, in the form that the client needs
workspace["views/<view id>/output"]
```

| The user wants to see | Type of the view |
| --- | --- |
| the data of the items, in the way that fits it | `SmartView()` |
| the data as a table | `TableView()` |
| the metadata, with one row for each item | `MetadataTable()` |
| a plot | `MakieView()` |
| all items by group | `TreeView()`, without an input |
| the code that makes another view | `CodeView()`, with the input `input/code` in place of `input/items` |

| The user says | You run |
| --- | --- |
| "What is open?" | `workspace.views` |
| "The items that I selected" | `workspace["views/<id of the tree>/output/selection"]` |
| "Show these two items" | `workspace["views/<view id>/input/items"] = ["items/<item id>", "items/<item id>"]`, with `%2F` for each `/` in an id |
| "Select this item in the tree" | `workspace["views/<id of the tree>/state/selection"] = ["<item id>"]` |
| "Sort the table by date" | `workspace["views/<id of a MetadataTable>/state/sort"] = "<metadata key> DESC"`, in SQL |
| "Only those above 300 K" | `workspace["views/<id of a MetadataTable>/state/filter"] = "<metadata key> > 300"`, in SQL |
| "Show me the code of this plot" | `workspace["views/<id of a CodeView>/input/code"] = "views/<id of the plot>/code"` |
| "Close what you opened" | `delete!(workspace.views, "<view id>")`, only for views that you added |

To see every address of a view with its value, run `workspace.views["<view id>"]`.

The `output` of a `TableView` or a `SmartView` is a list with an entry for each item, not a table. Get a table from it by the name of its entry: `workspace["views/<view id>/output/<item id>"]`, or `workspace["views/<view id>/output/value"]` for the table that the code of the view made.

### Merge or filter the data of one view

Write a function that takes the items, and assign it. The view shows what the function returns. Expect any selection of the user: no items, or a group, which is an item without data.

```julia
using DataBrowser: data, id
using DataFrames: DataFrame, insertcols
function merged(items)
    tables = [insertcols(data(item), :item => id(item)) for item in items if data(item) isa DataFrame]
    return isempty(tables) ? DataFrame() : reduce(vcat, tables)
end
merged(workspace["views/<view id>/input/items"])    # the result for the items of the view
workspace["views/<view id>/code"] = merged
```

`workspace["views/<view id>/code"] = nothing` shows the items as they are again. Do not change `process` for this: it changes the data for every view.

### Draw a plot

Without code, a `MakieView` draws the plots that the project has for its items. For another plot, assign a function that returns a figure:

```julia
using DataBrowser.WgpuMakie
function compared(items)
    figure = Figure()
    axis = Axis(figure[1, 1])
    for item in items
        data(item) isa DataFrame || continue
        lines!(axis, data(item).<x column>, data(item).<y column>)
    end
    return figure
end
workspace.views["<view id>"] = MakieView()
workspace["views/<view id>/input/items"] = "views/<id of the view to follow>/output/selection"
workspace["views/<view id>/code"] = compared
```

### Let the user choose

Assign a list of functions to a `SmartView`, a `TableView` or a `MakieView`. The window shows their names in a menu:

```julia
largest(table) = table[[argmax(table.<column>)], :]
workspace["views/<view id>/code"] = [merged, largest ∘ merged]    # `largest ∘ merged` runs `merged` first
workspace["views/<view id>/state/choice"] = "largest ∘ merged"    # pick one yourself, in a `SmartView` or a `TableView`
```

### Check and keep it

Look at the view after each change. The answer is the path of a picture, and the errors:

```sh
curl -s "$DATABROWSER_URL/view/<view id>"
```

The workspace saves the view, with the name of its function. To keep the function too, write it into a file, and include that file in the file of the project, before `open_workspace`. A function without a name, such as `items -> …`, is never saved.

## Make a new type of view

If the user wants a tool, such as something to draw in or to move with the mouse, make a new type of view. It has two parts. In Julia, a struct
holds its *states*, the values that the user changes and the workspace saves, and `output` computes from them. In
JavaScript, a *mod* draws the result in the window, in a file of the folder `mods` of the project. When the mod writes a state, `output` runs again:

```text
┌──────────────────────┐   state    ┌──────────────────────┐
│ mods/wave.js         │───────────▶│ wave.jl              │
│ draws in the window  │◀───────────│ computes in Julia    │
└──────────────────────┘   output   └──────────────────────┘
```

This view shows a sine wave, and a slider changes its frequency. Its Julia part, `wave.jl`:

```julia
using DataBrowser: DataBrowserAPI

Base.@kwdef struct WaveView <: DataBrowserAPI.AbstractView
    frequency::Float64 = 2.0                       # a state, with its starting value
end
DataBrowserAPI.output(view::WaveView) = (; heights=[sin(view.frequency * x) for x in range(0, 2π, 200)])
```

Its mod, `mods/wave.js`:

```js
export default {
  view: 'WaveView',
  render(el, view) {
    el.innerHTML = '<input type="range" min="1" max="10" step="0.1"><br><canvas width="400" height="200"></canvas>'
    const [slider, canvas] = [el.querySelector('input'), el.querySelector('canvas')]
    slider.oninput = () => view.write({ frequency: Number(slider.value) })
    view.follow(['frequency'], () => (slider.value = view.state.frequency))
    view.follow('output/heights', heights => {       // one field of the output, at first and after each change
      const pen = canvas.getContext('2d')
      pen.clearRect(0, 0, 400, 200)
      pen.beginPath()
      heights.forEach((height, k) => pen.lineTo(2 * k, 100 - 90 * height))
      pen.stroke()
    })
  },
}
```

If the view shows data, its method takes the data as an argument before the view, its *input*, and an assignment says where the input comes from:

```julia
DataBrowserAPI.output(items, view::<view type>) = <what the mod draws, computed from the items>
workspace["views/<view id>/input/items"] = "views/<id of another view>/output/selection"    # the items selected in another view
```

Include `wave.jl` in the file of the project, before `open_workspace`, so that the saved view comes back. Then load it now,
and add the view:

```julia
include("wave.jl")
workspace.views["<view id>"] = WaveView()
```

The window of the view opens at once, and draws again each time you save the mod. Look at it after each change: this
gives the path of a PNG file, which you open, and the errors of the mod. DataBrowser draws the view for this picture in a
window of its own, with the values and mods of this moment, so you need not wait, and a scroll or a zoom that the user made
only in their window is not in it.

```sh
curl -s "$DATABROWSER_URL/view/<view id>"
```

You can read and change in Julia what the mod reads and changes, to check the computation and to see how the view looks
in another state:

```julia
workspace["views/<view id>/state/frequency"] = 3.0
workspace["views/<view id>/output/heights"]
```

You can't use the mouse in the window, so ask the user to try what needs it, and say what you could not check.

More is in the folder that `pkgdir(DataBrowser)` gives: `docs/views.md` describes inputs, such as the items selected in a tree, and
"Mods" in `lib/DataBrowserLive/README.md` describes mods that are a whole web page.

## Make a widget for a value in the code

If the user wants to change a value in the code by hand, such as the shape of a pulse, make a widget: a control that opens below the line after a
click on the value in a code view. While the user moves it, the plot follows. The widget is a view with an `output`, the value
that other views can follow, and two more methods connect it to the code. This one is for `Pulse(2, 0.8)`, in a file of the folder `mods` that holds one module:

```julia
# mods/pulse.jl
module PulseWidget
using DataBrowser: AbstractView, DataBrowserAPI, DataBrowserCore, DataBrowserWidgets
using Main: Pulse

struct PulseView <: AbstractView
    width::Float64
    height::Float64
end
DataBrowserWidgets.widget(::Type{Pulse}, width::Real, height::Real) = PulseView(width, height)
DataBrowserCore.as_code(view::PulseView) = :(Pulse($(view.width), $(view.height)))
DataBrowserAPI.output(view::PulseView) = Pulse(view.width, view.height)
end
```

A mod draws it, as it draws any other view:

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

During a drag, the plot follows `view.write`, and the file changes when the user lets go. If you add `mods/pulse.jl` while the workspace is open, load it with
`workspace.modules["pulse.jl"] = true`. The docstring of `DataBrowserWidgets.widget` shows the methods for
other code, such as a tuple. This opens the code of a plot, where the user finds the value:

```julia
using DataBrowser: CodeView
workspace.views["<id of the code view>"] = CodeView()
workspace["views/<id of the code view>/input/code"] = "views/<view id>/code"
```

## Pair a device

The user can open the workspace on a phone. The button "Pair device" at the bottom of the DataBrowser window starts this, and you can
start and stop the same pairing in a REPL:

```julia
DataBrowser.pair_device(workspace)      # gives the address to open on the phone
DataBrowser.unpair_devices(workspace)   # ends it for every device
```

A paired device can run any code on this computer. So before you start a pairing, tell the user this, ask whether to go on, and wait
for a yes in your conversation. Then give the user the address, in this conversation only. A click on "Pair device" shows
the same address as a QR code.

The devices connect through Tailscale, a private network between the devices of the user. If something is missing, such as
Tailscale on this computer, the error says what the user has to do. Never change the settings of Tailscale yourself, and never run
`tailscale serve` or `tailscale funnel`.
