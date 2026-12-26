# The user

I would like a simple 3D whiteboard sketching / ultralight CAD tool. It should let me make and view 3D blocks with the simplicity with which tldraw lets me draw 2D pictures. I should be able to draw 1D lines and 2D shapes, and then be able to extrude them along a direction or around an axis. Pressing the x/y/z keys on my keyboard, or in the view orientation gizmo shown by the tool, should let the camera project to that plane, and let me draw there. I should be able to copy, paste, cut, and edit shapes based on how they're made. Grouping them for easy access. If never going into 3D mode, the tool should basically be a 2D canvas. Unlike most free whiteboarding tools, I should be able to do ultra-lightweight and intuitive parametric drawings, with a base unit, formulas, and distances derived between elements if derived, and constraint locking. Parameters and variables should be settable by outside, and the blocks moved around and exported. Both parameters, derived values, and the geometry should be accessible as an output. The interface should be minimal and lightweight, with few contextual actions appearing when relevant. Follow standard UX patterns for the O circle/ellipse tool, R square tool, A arrow, L line, T text. No wasted tool, no duplicate thing, no extra complexity. Simple and clever.

# The agent

I built the sketch tool. It is the view "sketch", which your window's layout now shows. I could not see it on screen: I tested the Julia side in DataBrowser, and the page's code against a stand-in for the browser. So the look and the feel are untested.

Drawing
- R rectangle, O ellipse, L line (drag for one segment, click for a polygon), A arrow, T text, V select. Shift keeps squares, circles and 45 degrees.
- X, Y, Z, or the gizmo at the top right, look along that axis and draw on that plane. "3D" on the gizmo, or a right-drag, turns the view. Scroll pans, Ctrl+scroll zooms.
- E or "Extrude": move the mouse to set the depth, then click. "lean u/v" extrudes in a slanted direction.
- "Revolve" turns a shape around a vertical or horizontal axis. Select a shape and a line to turn it around that line.
- Ctrl+C, X, V, Z and Ctrl+G (group) work as usual. Buttons appear next to the selection only when they apply.

Parametric drawing
- Every size field takes a number or a formula, such as width/2, r1.w + 2cm or r1.volume. Add parameters and set the base unit under "ƒx Parameters". {formula} inside a text shows its value.
- Select two shapes and click "Distance". Typing a value into that distance, or "Lock distance", keeps the second shape that far from the first.
- Dragging never overwrites a formula. "Lock" fixes a shape in place.

From Julia
- set_parameter!("width", 60), set!("r1"; h="width/3"), move!("o1", 10, 0, 0)
- sketch() gives the parameters, derived values, geometry and errors. export_sketch("part.obj") writes OBJ, SVG or JSON. The panel's export buttons save to exports/.

The code is in sketch.jl and mods/sketch.html.

Limits: no true solids (no union or cut), and faces that cross each other can draw in the wrong order.


# The user

Now draw something with it that shows what it can do, and leave it open. I'll look at it and try the tool.

# The agent

I drew a parametric table in the "sketch" view and left it open in 3D. It has:
- a tabletop and four legs, extruded, with the legs grouped as "legs";
- a vase, a half profile turned all the way around;
- a bowl, turned three quarters so you can see its section;
- a distance between the two front legs, and two texts that show computed values.

Things to try:
1. Under "ƒx Parameters", change width from 120 to 180. The legs, vase, bowl, distance and texts follow.
2. Press Z for the top view, X or Y for the sides. Right-drag to turn again.
3. Click the tabletop and change "depth" (its thickness) in the card on the right.
4. With the top view, press R and draw on the tabletop (the new shape sits on top of it), then press E to pull it up.
5. Click "▣ legs" to select the four legs at once.

I still could not see the window. I checked that every formula evaluates without errors, and ran the page's code on this drawing with a stand-in for the browser. Please tell me what looks or feels wrong.


# What the agent sent to DataBrowser

## GET 

```julia

```

200

```text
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
| `curl -s "$DATABROWSER_URL"` | this guide, with the REPLs that run now |

## Look things up

The documentation of every function is in Julia. Send `?` and a name as the code, such as `?visualize!`, and read it before you use a
function for the first time. `names(DataBrowser)` lists the functions of DataBrowser.

```julia
items(workspace)                 # the id of every item
item = workspace["<item id>"]    # one item
data(item)                       # its data, any Julia value
query(workspace, "SELECT * FROM items LIMIT 5")   # the metadata of the items, with SQL
workspace_status(workspace).errors                # why items failed
views(workspace)                 # the views by their id
visualize!(workspace, MetadataTable(); id="<view id>")   # add a view; the types of views end in View or Table
```

The names for plots, such as `Figure`, `Axis` and `lines!`, are those of Makie, and come with `using DataBrowser.WgpuMakie`.

## Change the project

The code of the project is in files of its folder, and what should stay belongs there: code that you send to a REPL is gone
when Julia ends. After you save a changed function in a file, DataBrowser loads it and computes again what the change affects.
A new call such as `register_plot!(project, …)` does not run by itself: write it into the file, and also send it to the
REPL. Then check the result, for example with `data(workspace["<item id>"])`.

## Now

The variable `workspace` holds the open workspace. The folder of the project is `/tmp/jl_rrtno9/project`.

The REPLs that run:

None yet: `agent` starts when you first send it code.
```

## POST /repl/agent?wait=200

```julia
println(names(DataBrowser))
println(views(workspace))

```

200

```text
[:CodeView, :DataBrowser, :ImageView, :MakieView, :MetadataTable, :PageView, :ProjectConfig, :SmartView, :StructureView, :TableView, :Tag, :TextView, :TreeView, :Workspace, :close_workspace!, :data, :define_project, :items, :open_browser, :open_workspace, :query, :register_collection!, :register_command!, :register_csv!, :register_item!, :register_plot!, :selection, :tag!, :tags, :untag!, :unvisualize!, :views, :visualize!, :wait_workspace_idle!, :workspace_status]
Dict{String, DataBrowserCore.Workspace.ViewHandle}()
```

## POST /repl/agent?wait=100

```julia
?PageView
```

200

```text
search: PageView ImageView TableView MakieView TreeView CodeView SmartView TextView

  PageView()

  A data view: the HTML page that show writes for a value and the MIME type text/html, as text. A client shows the
  page without running its scripts.
```

## POST /repl/agent?wait=100

```julia
?MakieView
```

200

```text
search: MakieView TableView PageView TreeView ImageView CodeView

  MakieView(; items=String[], plot="")

  A view of kind :makie: a Makie figure of the items of its input items, which a plot that item_plots gives for the
  type of those items makes. A GraficoView makes its figure from a plot made by @plot and shows it the same way.

    •  The state plot holds the label of the plot. While it is empty, the view shows the first plot, by label,
       that item_plots gives for the items.
    •  The state plots holds the labels of the plots that item_plots gives for the items, for a client to offer
       as the values of plot. It is empty until a plot window shows the view (see plot_windows).
    •  The state limits holds the limits of each axis that the user zoomed or panned, as [xmin, ymin, xmax,
       ymax]. Its key is the place of the axis in the grid of the figure: "1,2" for fig[1, 2], and "1,1/2,1" for
       the place [2, 1] of a layout at fig[1, 1]. An axis without a key has its automatic limits, and a reset of
       its zoom removes its key. A new figure, such as after a change of the items, keeps the limits. TODO: when
       a plot has an axis for each group, a change of the items can move a zoom to the axis of another group.

  visualize!(workspace, MakieView(; items="view/tree/selection"); id="plot")
  write!(workspace, "view/plot/state/plot", "X–Y")
```

## POST /repl/agent?wait=100

```julia
?visualize!
```

200

```text
search: visualize! unvisualize! finalizer finalize resize! splice! isvalid

  visualize!(workspace, view; id, label, replace=false) -> ViewHandle

  Add view to workspace under id, and return the view of the workspace. Whoever adds a view gives its id, a script as
  a client does, and the id names the view for as long as it exists: in the addresses of its values, such as
  view/<id>/input/items, and in databrowser.toml. An id cannot hold a /. If the workspace already has a view with the
  id id, or keeps one whose type is not loaded, or another view still shares the selection of a view that had the id,
  the call fails, unless replace is true.

  As an item does, a view also has a label, the name that a client shows for it, such as in the title of its window.
  The label is label, or without it the name that DataBrowserAPI.label gives for the view, such as "Plot", which
  follows the states of the view. A client renames a view by writing its label to the address view/<id>/label, and an
  empty label gives the view that name again.

  The workspace holds the view from then on, whether or not a client shows it, and also after it closes and opens
  again. With replace=true, view replaces the view with the id id, and each output, state and label of view keeps the
  value that the earlier view had. However, a state takes the value that view gives when the earlier view was declared
  with another one, and so does a selection when view gives other ids, as Selection(ids). So a script that runs at
  each start replaces its views, finds the values of the last session, and shows a change of the script. Adding a view
  gives the address views a new revision. unvisualize! removes a view.

  ────────────────────────────────────────────────────────────────────────────────────────────────────────────────────

  visualize!(workspace, stored::AbstractDict; id, replace=false) -> ViewHandle

  Add the view that stored holds, with its label and the value of each of its outputs and states, under id, and return
  the view of the workspace. A selection that other views still use keeps what is selected now. stored is a view as
  saved in databrowser.toml, which unvisualize! returns and a read of the address view/<id> gives. id and replace are
  as for a view of a type.

  So a view that unvisualize! removed comes back as it was, and a view gets a copy:

  removed = unvisualize!(workspace, "table")
  visualize!(workspace, removed; id="table")                       # as it was
  
  copy = visualize!(workspace, read(workspace, "view/plot").view; id="plot2")  # a second plot, with the same settings

  A setting that cannot be read takes its default, with a warning, as when the workspace opens.

  ────────────────────────────────────────────────────────────────────────────────────────────────────────────────────

  visualize!(workspace, view::AbstractDataView; items, selection, range, id, label, replace=false) -> ViewHandle

  Add the data view view to workspace, to show the data of the items of items, as visualize! adds any view (see
  visualize!). items, selection and range are the fields that the workspace gives every data view (see OnItems), and
  the fields of view are its states:

  visualize!(workspace, TableView(); items="view/tree/selection", id="table")
  visualize!(workspace, SmartView(); items="view/tree/selection", id="data")      # each value as fits it best
  read(workspace, "view/table/output/map 3"; ranges=[1:30, 1:8])           # a part of the data of `map 3`
```

## POST /repl/agent?wait=100

```julia
?register_plot!
```

200

```text
search: register_plot! register_item! register_csv! register_collection! register_command! reinterpret

  register_plot!(project, kind; label, setup, draw) -> project

  Add a plot for the items of kind, a kind of register_item! or a level of register_collection!, shown in the browser
  as label. With DataBrowserPlots loaded, as using DataBrowser does, a plot view offers it for these items.

  setup(data, metadata) creates the figure, and draw(data, metadata, figure) draws into it. As in the callbacks of
  register_collection!, data and metadata are vectors with one entry for each item to plot, in the order of the
  selection. metadata[i] is the metadata of the item as a Dict{Symbol,Any}.

  This example draws one line per item, using the x and y columns of its data and the metadata device of each item:

  register_plot!(project, :series; label="X–Y",
      setup = (data, metadata) -> Figure(),
      draw = function (data, metadata, figure)
          axis = Axis(figure[1, 1])
          for (d, m) in zip(data, metadata)
              lines!(axis, d.x, d.y; label=m[:device])
          end
      end)

  A plot that shows the label of an item calls the project's own label function, such as the label callback given to
  register_item!, with the data and the metadata of the item.

  Registering the same kind and label again replaces the plot. A window that shows the plot draws it again when the
  code of setup or draw changes, or the code of the project functions they call, for example when Revise updates a
  file.
```

## POST /repl/agent?wait=100

```julia
?register_command!
```

200

```text
search: register_command! register_item! register_csv! register_collection! register_plot!

  register_command!(project, name; title=name, run) -> project

  Add a command, an action that the user starts from the command palette of DataBrowserLive or with a key. The palette
  shows it as title, and run(workspace, view) does the work. view is the view in the focused window, or nothing when
  that window shows a terminal or a REPL.

  This example tags the items that are selected in the view:

  using DataBrowser
  using DataBrowser: Tag, tag!, members, selection
  
  function tag_good(workspace, view)
      tag!(workspace, Tag("good"))
      tag!(workspace, members(selection(view)), "good")
  end
  register_command!(project, "tag-good"; title="Tag as good", run=tag_good)

  To run the command with a key, choose the key with the command "Change keys" of the palette, or write it in
  databrowser.toml:

  [traces.clients.DataBrowserLive.keys]
  "Alt+G" = "tag-good"

  In Julia, run_command(workspace, "tag-good"; view) runs the command, and commands(workspace) lists the commands of
  the project. Registering the same name again replaces the command, also while the workspace is open.
```

## POST /repl/agent?wait=100

```julia
?register_item!
```

200

```text
search: register_item! register_plot! register_csv! register_command! register_collection! reinterpret

  register_item!(project, [kind]; read, detect, expand, process, analyze, label, id, collection, eager=false) -> project

  Register or replace one item pipeline: the callbacks that make the items of kind from source items, such as files.
  read is the only required callback. The callbacks after read receive the data and the metadata of an item.

    •  detect(source_item) returns whether the pipeline reads the source item. The default accepts every source
       item. The first pipeline in the order of registration whose detect accepts a source item reads it. A
       source item that no pipeline accepts gives no item.
    •  read(source_item) returns the data of the source item, or (data=..., metadata=...). The metadata of the
       item also holds the metadata of the source item, such as :filename for a file. The item has the id of the
       source item, such as measurements/a.csv.
    •  expand(data, metadata) returns a vector of entries, each data or (data=..., metadata=...), for a source
       item that holds several items, such as a file with a table for each channel. Each entry is an item, with
       the metadata of read and its own, and the source item is no item. expand runs right after read.
    •  id(data, metadata) returns the key of an entry, such as its channel number, so that the entry keeps its id
       when the order of the entries changes. The default is the position of the entry. The id of an entry is the
       id of its source item, the kind and the key, such as measurements/a.csv#trace:2.
    •  process(data, metadata) returns new data for the item.
    •  analyze(data, metadata) runs right after process on the processed data, and returns metadata that the
       processed item gets.
    •  label(data, metadata) returns the label of the item. It runs when the item is created, and again after
       process and analyze with the metadata they added, so a label can show analysis results once they exist.
    •  collection(data, metadata) returns a named tuple that names the collections of the item from the top level
       down, such as (wafer = metadata[:wafer], device = metadata[:device]). register_collection! registers the
       callbacks that run in the collections of a level. Without collection, the item is in no collection. The
       collections of the top level are in the group of the source. A tree view groups the items by their
       collections.

  With eager=true, the process and analyze callbacks run as soon as the item is read, and the items take the results
  of their collections at once. Otherwise they run when the browser shows an item or a script asks for it.

  Returned metadata may be a dictionary, named tuple, single pair, or any iterable accepted by Dict. Keys are
  converted to symbols and values must be supported metadata values.

  Calling the unnamed form again replaces the project's unnamed registration. Calling the named form again with the
  same name replaces that registration in place.
```

## POST /repl/agent?wait=100

```julia
?define_project
```

200

```text
search: define_project Base.active_project reinterpret project

  define_project(name; sources, description="", config=ProjectConfig()) -> project

  Create the project name, which reads its source items from sources. Each of them is the path of a folder, or any
  other source, such as a DirectorySource with a name of its own. Register the items and the collections of the
  project afterwards, then open it with open_workspace.

  project = define_project("traces"; sources=["~/campaign/measurements", "~/campaign/simulations"])
  register_item!(project, :trace; read=read_trace)
  workspace = open_workspace(project)

  The saved data of the project stays in the folder of the Julia environment that is active when the project is
  defined, whichever environment is active later. Each project of that folder has a name of its own.

  The values of the project are kept there in the file <name>.values.duckdb, so they stay available when the workspace
  opens again. An item that read gives is not kept, unless the process or analyze of an eager registration takes it: a
  view that needs it reads its source item again.

  With config=ProjectConfig(save=false), the project saves nothing: each opening starts from the views and the tags in
  the folder, and the changes last until the workspace closes. ProjectConfig lists the other settings.

  Each registration defines methods of read, process and label for the type of the project, which holds the name of
  the project. So projects with the same name share these methods. Also, a function that registers and then calls
  these methods itself needs @invokelatest, as for any method defined while the function runs.
```

## POST /repl/agent?wait=100

```julia
?register_collection!
```

200

```text
search: register_collection! register_plot! register_command! register_item! register_csv!

  register_collection!(project, level; members=nothing, process=nothing, analyze=nothing, eager=false) -> project

  Register the callbacks that run in every collection of one level, such as :device: a level that the collection
  callback of register_item! names.

  process(data, metadata) receives the data and the metadata of the items below the collection, as vectors, and
  returns new data for each item, in the same order. analyze(data, metadata) receives the data that process returned
  and the metadata of the items, and returns metadata for each item, in the same order. A value that is the same for
  every item, such as the number of items, is repeated in each item's metadata. When collections of two levels give an
  item new data, or metadata under the same name, the higher level wins.

  members limits both callbacks to the items of one registration, such as :trace; by default they receive every item
  below the collection. Registering the same level and members again replaces the callbacks.

  With eager=true, the callbacks run as soon as the items below the collection are ready, and in the collections of
  the level as soon as the collection above has its results. Otherwise they run when the browser shows the collection
  or an item below it, or a script asks for it.

  Each collection is a group whose members are the collections and the items directly below it. Its id names its
  levels from the top down: wafer:W1/device:A for (wafer = "W1", device = "A").
```

## POST /repl/agent?wait=60

```julia
println(read(workspace, "client/DataBrowserLive/layout"))
println(read(workspace,"viewtypes").table.type)
println(Base.pkgversion(DataBrowser)); println(isdefined(Main,:JSON), isdefined(Main,:Revise))
println(keys(Base.loaded_modules) |> collect |> x->filter(k->k.name in ("JSON","JSON3","Revise","TOML","DataBrowserAPI"),x))
println(project)
println(DataBrowser.DataBrowserAPI.project_folder(project))

```

200

```text
(kind = :scalar, value = missing, type = "Missing", representations = ["text/plain"], revision = 0, working = false)
["DataBrowserCore.Workspace.CodeView", "DataBrowserCore.Workspace.ImageView", "DataBrowserCore.Workspace.PageView", "DataBrowserCore.Workspace.SmartView", "DataBrowserCore.Workspace.StructureView", "DataBrowserCore.Workspace.TableView", "DataBrowserCore.Workspace.TextView", "DataBrowserPlots.GraficoView", "DataBrowserPlots.MakieView", "DataBrowserCore.Workspace.MetadataTable", "DataBrowserCore.Workspace.TreeView"]
0.2.0
truetrue
Base.PkgId[Base.PkgId(Base.UUID("fa267f1f-6049-4f14-aa54-33bafae1ed76"), "TOML"), Base.PkgId(Base.UUID("08de5a46-6e49-4091-bc31-d2c451d3c374"), "DataBrowserAPI"), Base.PkgId(Base.UUID("682c06a0-de6a-54ab-a142-c8b1cf79cde6"), "JSON"), Base.PkgId(Base.UUID("295af30f-e4ad-537b-8983-00126c2a3abe"), "Revise")]
Project("Empty", 0 item kinds)
/tmp/jl_rrtno9/project
```

## POST /repl/agent?wait=200

```julia
using DataBrowserAPI
struct ProbeView <: DataBrowserAPI.AbstractView
    shapes::Vector{Dict{String,Any}}
    parameters::Dict{String,String}
end
ProbeView(; shapes=Dict{String,Any}[], parameters=Dict{String,String}()) = ProbeView(shapes, parameters)
DataBrowserAPI.kind(::Type{ProbeView}) = :probe
DataBrowserAPI.output(workspace, v::ProbeView) = (; n=length(v.shapes), list=[Dict{String,Any}("id"=>"a", "p"=>[[1.0,2.0,3.0]], "c"=>true)], values=Dict("a.w"=>1.0), empty=Dict{String,Float64}(), errors=String[])
visualize!(workspace, ProbeView(); id="probe")
write!(workspace, "view/probe/state/shapes", Any[Dict{String,Any}("id"=>"r1","w"=>3, "pts"=>[[1,2]])])
sleep(1)
println(read(workspace, "view/probe/state/shapes"))
println(read(workspace, "view/probe/output"))
println(output(views(workspace)["probe"]).values)
unvisualize!(workspace, "probe")

```

200

```text
ERROR: ArgumentError: Package DataBrowserAPI not found in current path.
- Run `import Pkg; Pkg.add("DataBrowserAPI")` to install the DataBrowserAPI package.
Stacktrace:
 [1] macro expansion
   @ ./loading.jl:2559 [inlined]
 [2] macro expansion
   @ ./lock.jl:376 [inlined]
 [3] __require(into::Module, mod::Symbol)
   @ Base ./loading.jl:2542
 [4] require
   @ ./loading.jl:2518 [inlined]
 [5] eval_import_path
   @ ./module.jl:40 [inlined]
 [6] eval_import_path_all(at::Module, path::Expr, keyword::String)
   @ Base ./module.jl:64
 [7] _eval_using(to::Module, path::Expr)
   @ Base ./module.jl:141
 [8] top-level scope
   @ agent:1
```

## POST /repl/agent?wait=200

```julia
const API = DataBrowser.DataBrowserAPI
struct ProbeView <: API.AbstractView
    shapes::Vector{Dict{String,Any}}
    parameters::Dict{String,String}
end
ProbeView(; shapes=Dict{String,Any}[], parameters=Dict{String,String}()) = ProbeView(shapes, parameters)
API.kind(::Type{ProbeView}) = :probe
API.output(workspace, v::ProbeView) = (; n=length(v.shapes), list=[Dict{String,Any}("id"=>"a", "p"=>[[1.0,2.0,3.0]], "c"=>true)], values=Dict("a.w"=>1.0), empty=Dict{String,Float64}(), errors=String[])
visualize!(workspace, ProbeView(); id="probe")
DataBrowser.write!(workspace, "view/probe/state/shapes", Any[Dict{String,Any}("id"=>"r1","w"=>3, "pts"=>[[1,2]])])
sleep(1)
println(read(workspace, "view/probe/state/shapes"))
println(read(workspace, "view/probe/output"))
println(DataBrowser.output(views(workspace)["probe"]).values)
unvisualize!(workspace, "probe")

```

200

```text
[ Warning: DataBrowserAPI is defined in DataBrowserAPI and is not public in DataBrowser
[ Warning: write! is defined in DataBrowserCore.Workspace and is not public in DataBrowser
(kind = :table, table = DataBrowserCore.Workspace.TablePart([:w, :id, :pts], AbstractVector[[3], ["r1"], [[[1, 2]]]]), total = 1, columns = ["w", "id", "pts"], type = "Vector{Dict{String, Any}}", representations = ["text/plain"], revision = 2, working = false)
(kind = :output, output = (n = 1, list = Dict{String, Any}[Dict("p" => [[1.0, 2.0, 3.0]], "id" => "a", "c" => true)], values = Dict("a.w" => 1.0), empty = Dict{String, Float64}(), errors = String[]), revision = 2, working = false)
Dict("a.w" => 1.0)
Dict{String, Any} with 2 entries:
  "state" => Dict{String, Any}("shapes"=>Any[Dict{String, Any}("w"=>3, "id"=>"r1", "pts"=>Any[Any[1, 2]])])
  "view"  => Dict{String, Any}("type"=>"Main.ProbeView")
```

## POST /repl/agent?wait=200

```julia
println(Base.active_project())
try; @eval using JSON; println("JSON ok"); catch e; println(e); end
println(isdefined(DataBrowser,:JSON), " ", isdefined(DataBrowser.DataBrowserCore.Workspace, :JSON))
import TOML; println(keys(TOML.parsefile(Base.active_project())["deps"]))

```

200

```text
/tmp/jl_rrtno9/project/Project.toml
JSON ok
true true
ERROR: KeyError: key "deps" not found
Stacktrace:
 [1] getindex(h::Dict{String, Any}, key::String)
   @ Base ./dict.jl:479
 [2] top-level scope
   @ agent:4
```

## POST /repl/agent?wait=300

```julia
include("/tmp/jl_rrtno9/project/sketch.jl")
visualize!(workspace, SketchView(); id="sketch", replace=true)
DataBrowser.DataBrowserCore.Workspace.write!(workspace, "client/DataBrowserLive/layout", (; id="w-sketch", view="sketch"))
demo = Dict("unit"=>"mm","shapes"=>[
  Dict("id"=>"r1","type"=>"rect","plane"=>"xy","x"=>0,"y"=>0,"w"=>"width","h"=>"width/2","op"=>"extrude","depth"=>"1cm"),
  Dict("id"=>"o1","type"=>"ellipse","plane"=>"xy","x"=>80,"y"=>0,"w"=>20,"h"=>20),
  Dict("id"=>"d1","type"=>"dim","plane"=>"xy","from"=>"r1","to"=>"o1"),
  Dict("id"=>"l1","type"=>"line","plane"=>"xy","x"=>-30,"y"=>0,"pts"=>[[0,30]]),
  Dict("id"=>"r2","type"=>"rect","plane"=>"xy","x"=>-25,"y"=>0,"w"=>5,"h"=>10,"op"=>"revolve","axis"=>"l1","angle"=>270),
  Dict("id"=>"t1","type"=>"text","plane"=>"xy","x"=>0,"y"=>-10,"text"=>"width {width}, volume {r1.volume}")])
save_document("sketch", demo)
set_parameter!("width", 40)
sleep(1)
s = sketch(); println(s["values"]); println(s["errors"])
println([(t["id"], length(t["faces"])) for t in s["shapes"]])
set_parameter!("width", 60); move!("o1", 10, 5); sleep(1); println(sketch()["values"]["r1.volume"], " ", sketch()["values"]["d1.value"])
set!("o1"; x="r1.cx + (50)*1.0 - o1.ox", y="o1.x"); sleep(1); println(sketch()["values"]["d1.value"], sketch()["errors"])
set!("o1"; y="o1.y + 1"); sleep(1); println(sketch()["errors"])
println(export_sketch(joinpath(mktempdir(), "a.obj")))

```

200

```text
JSON.Object{String, Any}("d1.value" => 70.178344238091, "l1.area" => 0.0, "l1.at" => 0.0, "l1.cx" => -30.0, "l1.cy" => 15.0, "l1.h" => 30.0, "l1.length" => 30.0, "l1.ox" => 0.0, "l1.oy" => 15.0, "l1.w" => 0.0, "l1.x" => -30.0, "l1.y" => 0.0, "o1.area" => 314.1592653589793, "o1.at" => 0.0, "o1.cx" => 90.0, "o1.cy" => 10.0, "o1.h" => 20.0, "o1.ox" => 10.0, "o1.oy" => 10.0, "o1.w" => 20.0, "o1.x" => 80.0, "o1.y" => 0.0, "r1.area" => 800.0, "r1.at" => 0.0, "r1.cx" => 20.0, "r1.cy" => 10.0, "r1.depth" => 10.0, "r1.h" => 20.0, "r1.ox" => 20.0, "r1.oy" => 10.0, "r1.volume" => 8000.0, "r1.w" => 40.0, "r1.x" => 0.0, "r1.y" => 0.0, "r2.angle" => 270.0, "r2.area" => 50.0, "r2.at" => 0.0, "r2.cx" => -22.5, "r2.cy" => 5.0, "r2.h" => 10.0, "r2.ox" => 2.5, "r2.oy" => 5.0, "r2.volume" => 1767.1458676442585, "r2.w" => 5.0, "r2.x" => -25.0, "r2.y" => 0.0, "t1.at" => 0.0, "t1.x" => 0.0, "t1.y" => -10.0, "width" => 40.0)
JSON.Object{String, Any}()
[("r1", 6), ("o1", 1), ("d1", 0), ("l1", 0), ("r2", 110), ("t1", 0)]
18000.0 70.178344238091
82.15838362577492JSON.Object{String, Any}()
JSON.Object{String, Any}("o1.y" => "o1.y depends on itself")
/tmp/jl_UuOqhd/a.obj
```

## POST /repl/agent?wait=300

```julia
include("/tmp/jl_rrtno9/project/sketch.jl")
visualize!(workspace, SketchView(); id="sketch", replace=true)
set!("o1"; x=80, y=0); sleep(1)
println(sketch()["values"]["d1.value"], " ", sketch()["errors"])
write("/tmp/jl_rrtno9/project/.scene.json", DataBrowser.output(sketch_view("sketch")).json)
write("/tmp/jl_rrtno9/project/.doc.json", DataBrowser.output(sketch_view("sketch")).document)

```

200

```text
60.207972893961475 JSON.Object{String, Any}()
528
```

## POST /repl/agent?wait=300

```julia
s = evaluate_sketch(read("/tmp/jl_rrtno9/project/.final.json", String), Dict("width"=>"60"))
println(s["errors"]); println([(t["id"], length(t["faces"]), length(t["lines"])) for t in s["shapes"]])
println(sketch()["errors"], " ", [t["id"] for t in sketch()["shapes"]])
println(DataBrowser.workspace_status(workspace))
println(views(workspace))

```

200

```text
Dict{String, String}()
[("r1", 6, 0), ("o1", 1728, 0), ("d1", 0, 1), ("l1", 0, 1), ("r2", 110, 0), ("t1", 0, 0), ("r3", 1, 1), ("o2", 1, 1), ("a1", 0, 1), ("l2", 1, 1), ("l3", 1, 1)]
JSON.Object{String, Any}() ["r1", "o1", "d1", "l1", "r2", "t1"]
WorkspaceStatus(Ready)
Dict{String, DataBrowserCore.Workspace.ViewHandle}("sketch" => ViewHandle("sketch", SketchView))
```

## POST /repl/agent?wait=60

```julia
# Keep what the user may have drawn meanwhile.
println(document_of("sketch")["shapes"] .|> s -> s["id"]); println(sketch()["parameters"])

```

200

```text
["r1", "o1", "d1", "l1", "r2", "t1"]
JSON.Object{String, Any}("width" => "60")
```

## POST /repl/agent?wait=300

```julia
let
    rect(id, x, y, w, h; more...) = Dict{String,Any}("id"=>id, "type"=>"rect", "plane"=>"xy", "x"=>x, "y"=>y, "w"=>w, "h"=>h, (String(k)=>v for (k,v) in more)...)
    leg(id, x, y) = rect(id, x, y, "leg", "leg"; op="extrude", depth="height - top", group="legs")
    shapes = [
        rect("r1", 0, 0, "width", "depth"; at="height - top", op="extrude", depth="top"),
        leg("r2", "inset", "inset"), leg("r3", "width - inset - leg", "inset"),
        leg("r4", "width - inset - leg", "depth - inset - leg"), leg("r5", "inset", "depth - inset - leg"),
        # The half profile of a vase, turned around the vertical axis through its left edge.
        Dict("id"=>"l1", "type"=>"line", "plane"=>"xz", "x"=>"width*0.75", "y"=>"height", "at"=>"depth/2", "closed"=>true,
            "pts"=>[["vase*0.6",0], ["vase",8], ["vase*0.35",20], ["vase*0.6",28], [0,28]],
            "op"=>"revolve", "axis"=>"v", "pivot"=>"width*0.75", "angle"=>360),
        # A bowl, three quarters of a turn, so that its section shows.
        Dict("id"=>"l2", "type"=>"line", "plane"=>"xz", "x"=>"width*0.3", "y"=>"height", "at"=>"depth/2", "closed"=>true,
            "pts"=>[[8,0], [17,9], [15,9], [7,2], [0,2]], "op"=>"revolve", "axis"=>"v", "pivot"=>"width*0.3", "angle"=>270),
        Dict("id"=>"d1", "type"=>"dim", "plane"=>"xy", "from"=>"r2", "to"=>"r3"),
        Dict("id"=>"t1", "type"=>"text", "plane"=>"xy", "x"=>0, "y"=>-18,
            "text"=>"Table {width} × {depth} × {height} cm. Change width under ƒx."),
        Dict("id"=>"t2", "type"=>"text", "plane"=>"xy", "x"=>0, "y"=>-30,
            "text"=>"Wood: {(r1.volume + 4*r2.volume)/1000} litres"),
    ]
    for (name, value) in ["width"=>"120", "depth"=>"70", "height"=>"75", "top"=>"4", "leg"=>"6", "inset"=>"5", "vase"=>"11"]
        set_parameter!(name, value)
    end
    save_document("sketch", Dict("unit"=>"cm", "shapes"=>shapes))
end
sleep(2)
s = sketch(); println(s["errors"]); println(s["parameters"]); println([(t["id"], length(t["faces"]), get(t, "text", "")) for t in s["shapes"]])
println(s["values"]["d1.value"], " ", s["values"]["r1.volume"])
# Check that the whole table follows one parameter, then restore it.
set_parameter!("width", 160); sleep(1); println(sketch()["values"]["d1.value"], " ", sketch()["values"]["r3.x"], sketch()["errors"])
set_parameter!("width", 120); sleep(1)
# Open the window again, so that it fits the new drawing.
DataBrowser.DataBrowserCore.Workspace.write!(workspace, "client/DataBrowserLive/layout", (; id="w-sketch-demo", view="sketch"))

```

200

```text
JSON.Object{String, Any}()
JSON.Object{String, Any}("depth" => "70", "height" => "75", "inset" => "5", "leg" => "6", "top" => "4", "vase" => "11", "width" => "120")
[("r1", 6, ""), ("r2", 6, ""), ("r3", 6, ""), ("r4", 6, ""), ("r5", 6, ""), ("l1", 216, ""), ("l2", 164, ""), ("d1", 0, "104.0 cm"), ("t1", 0, "Table 120.0 × 70.0 × 75.0 cm. Change width under ƒx."), ("t2", 0, "Wood: 43.82 litres")]
104.0 33600.0
144.0 149.0JSON.Object{String, Any}()
```

## POST /repl/agent?wait=300

```julia
include("/tmp/jl_rrtno9/project/sketch.jl")
visualize!(workspace, SketchView(); id="sketch", replace=true)
sleep(1)
o = DataBrowser.output(sketch_view("sketch"))
write("/tmp/jl_rrtno9/project/.scene.json", o.json); write("/tmp/jl_rrtno9/project/.doc.json", o.document)
s = sketch(); println(s["errors"], length(s["shapes"]), " ", s["parameters"]["width"], " vase volume ", s["values"]["l1.volume"])
DataBrowser.DataBrowserCore.Workspace.write!(workspace, "client/DataBrowserLive/layout", (; id="w-sketch-2", view="sketch"))
println(DataBrowser.workspace_status(workspace))

```

200

```text
[ Warning: output is defined in DataBrowserAPI and is not public in DataBrowser
JSON.Object{String, Any}()10 120 vase volume 4927.787044690435
WorkspaceStatus(Ready)
```
