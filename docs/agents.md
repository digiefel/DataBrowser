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

## Write a view

A *view* shows something in a window. You write two functions, and DataBrowser runs them:

- `output`, in Julia, computes what to show.
- `render`, in JavaScript, draws it, and turns what the user does into new values.

```text
 input: data from elsewhere                          state: values that the user changes
        │                                                   │            ▲
        └────────────────▶ output(items, view) ◀────────────┘            │ view.write({ bins: 40 })
                                   │                                     │
                                   ▼ a value, such as (; counts, low, high)
                           render(el, view) ─── the user clicks or drags ┘
```

When the input or the state changes, DataBrowser calls `output` again and gives the result to `render`. It also saves the state, and
shows the same state in every window of the view.

### 1. Decide where each value belongs

| The value | Where it goes |
| --- | --- |
| comes from elsewhere, such as the selected items or the result of another view | input: an argument of `output`, before the view |
| the user changes it, and the result depends on it | state: a field of the struct, with a default |
| the user changes it, and only the drawing depends on it, such as a color, a zoom or a threshold that colors points | state of the drawing: `state` in the JavaScript file. A change does not run `output`, and it is saved as well |
| is computed from the data | output: compute it in Julia, not in JavaScript |
| what the user picks, for other views to show | `selection`, which every view has |
| matters only while the mouse moves | a variable in `render` |

Look at the data first: `data(workspace.items["<item id>"])`.

### 2. Compute in Julia

This view shows how often each current occurs in the selected files. The user changes the number of bars, and a click on a bar selects its rows.
Each view type gets a file with one module in the folder `mods`, next to `databrowser.toml`:

```julia
# mods/histogram.jl
module Histogram
using DataBrowser: DataBrowserAPI, data

Base.@kwdef struct HistogramView <: DataBrowserAPI.AbstractView
    bins::Int = 20
end

# `items` holds what the user selected: maybe nothing, and maybe a group, whose data is `nothing`.
measured(items) = [item for item in items if data(item) !== nothing]
function edges(items, view)
    currents = reduce(vcat, [data(item).current for item in measured(items)]; init=Float64[])
    low, high = isempty(currents) ? (0.0, 1.0) : extrema(currents)
    return range(low, high; length=view.bins + 1)
end
bar(current, edges) = clamp(searchsortedlast(edges, current), 1, length(edges) - 1)

function DataBrowserAPI.output(items, view::HistogramView)
    at = edges(items, view)
    counts = zeros(Int, view.bins)
    for item in measured(items), current in data(item).current
        counts[bar(current, at)] += 1
    end
    return (; counts, low=first(at), high=last(at))
end

# The rows that belong to the bar that the user picked, as parts of the items.
function DataBrowserAPI.selected(items, view::HistogramView, picked::Integer)
    at = edges(items, view)
    return [Base.view(item, findall(current -> bar(current, at) == picked, data(item).current), :) for item in measured(items)]
end
end
```

Return only what the window draws, as numbers, texts, arrays, tables and named tuples of these. Leave out `selected` if the user picks nothing, or picks whole items: then write
their ids to `selection`. A view without an input has the method `output(view)`, and one with two inputs `output(items, reference, view)`.

### 3. Draw in JavaScript

```js
// mods/histogram.js
export default {
  view: 'HistogramView',
  state: { color: '#2563eb' },
  render(el, view) {
    el.innerHTML = `
      <div class="toolbar"><div class="buttons">
        <input type="range" min="2" max="100"> <input type="color"> <span></span>
      </div></div>
      <div style="display: flex; align-items: flex-end; gap: 1px; height: calc(100% - 60px)"></div>`
    const [slider, color] = el.querySelectorAll('input')
    const [range, bars] = [el.querySelector('span'), el.lastElementChild]

    // What the user does becomes a new value of a state.
    slider.oninput = () => view.write({ bins: Number(slider.value) })
    color.oninput = () => view.write({ color: color.value })

    // Each value is drawn at first, and again after each change, whoever made it.
    const mark = () => [...bars.children].forEach((bar, k) => {
      bar.style.background = view.state.color
      bar.style.opacity = view.state.selection === k + 1 ? 1 : 0.5
    })
    view.follow('bins', () => (slider.value = view.state.bins))
    view.follow('color', () => (color.value = view.state.color))
    view.follow(['color', 'selection'], mark)
    view.follow('output', ({ counts, low, high }) => {
      const highest = Math.max(...counts, 1)
      bars.replaceChildren(...Array.from(counts, (count, k) => {
        const bar = document.createElement('div')
        bar.style.cssText = `flex: 1; height: ${(100 * count) / highest}%`
        bar.onclick = () => view.write({ selection: k + 1 })    // Julia counts from 1
        return bar
      }))
      range.textContent = `${low.toFixed(2)} to ${high.toFixed(2)}`
      mark()
    })
  },
}
```

Draw only in the functions that you give to `view.follow`, so that a change by another window or by a script shows too.
Follow the output on its own: its value comes as the argument of the function, while `view.state` has the states. If the output is long, follow a part of it:
`const show = view.follow('output/<field>', draw, { from: 1, to: 100 })`, then `show({ from: 101, to: 200 })` after a scroll. For the colors of the theme, use
`var(--text)`, `var(--background)`, `var(--line)` and `var(--accent)`.

If the view is a Makie figure, write no JavaScript: assign a function that returns a figure to a `MakieView`, as [below](#show-data-in-a-view-that-exists).

### 4. Open it

Both files load a few seconds after you save them, and again after each change. `workspace.modules["histogram.jl"]` is `true` once the first one is loaded. This opens a window for the user:

```julia
workspace.views["<view id>"] = Histogram.HistogramView()
workspace["views/<view id>/input/items"] = "views/<id of the tree>/output/selection"    # the items that the user selects there
```

`workspace.views` lists the views with their ids. The view and its state come back when the project opens again.

### 5. Check it

```julia
using DataBrowser: DataBrowserAPI, data
view, items = Histogram.HistogramView(), workspace["views/<view id>/input/items"]
DataBrowserAPI.output(items, view)                        # what `render` gets
DataBrowserAPI.output([], view)                           # the user selected nothing
data.(DataBrowserAPI.selected(items, view, 3))            # the rows behind the third bar
workspace["views/<view id>/state/bins"] = 5               # as if the user moved the slider
workspace.views["<view id>"]                              # every address of the view, with its value
```

```sh
curl -s "$DATABROWSER_URL/view/<view id>"                 # the path of a picture, which you open, and the errors of the view
```

DataBrowser leaves out items that failed. You can't use the mouse in the window, so ask the user to try what needs it, and say what you could not check.

More is in the folder that `pkgdir(DataBrowser)` gives: `docs/views.md`, and "Mods" in `lib/DataBrowserLive/README.md`, also for a view that is a whole web page.

## Show data in a view that exists

If one of these types shows what the user wants, write no new one:

| The user wants to see | Type of the view |
| --- | --- |
| the data of the items, in the way that fits it | `SmartView()` |
| the data as a table | `TableView()` |
| the metadata, with one row for each item | `MetadataTable()` |
| a plot | `MakieView()` |
| the code that makes another view | `CodeView()`, with the input `input/code` in place of `input/items` |

Open it as in step 4. To merge or filter the items first, or to draw another plot than those of the project, give the view a function of the items, its *code*:

```julia
using DataBrowser: data, id
using DataFrames: DataFrame, insertcols
using DataBrowser.WgpuMakie
function merged(items)                             # for a `TableView`: one table
    tables = [insertcols(data(item), :item => id(item)) for item in items if data(item) isa DataFrame]
    return isempty(tables) ? DataFrame() : reduce(vcat, tables)
end
function compared(items)                           # for a `MakieView`: one figure
    figure = Figure()
    axis = Axis(figure[1, 1])
    for item in items
        data(item) isa DataFrame || continue
        lines!(axis, data(item).<x column>, data(item).<y column>)
    end
    return figure
end
workspace["views/<view id>/code"] = merged
```

A list of functions gives the user a menu, and `nothing` removes the code. The workspace saves the name of the function, so write the function into a file that the file of the project includes before
`open_workspace`. A function without a name is not saved. Do not change `process` for this: it changes the data for every view.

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
