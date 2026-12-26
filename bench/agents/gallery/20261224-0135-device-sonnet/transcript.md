# The user

I want to draw the cross-section of a device in DataBrowser and see the electric potential in it, in the same view. The drawing is 400 nm wide and 300 nm high. The shapes are rectangles, and I move and resize them with the mouse. Each one is either a metal with a voltage, or an insulator with a relative permittivity. Where I draw nothing, there is vacuum. There are no free charges for now. Start with something sensible: a wire on a substrate, an oxide on the wire, and a gate on top.

# The agent

I added a "Cross-section" view (id `device`) to your window. It shows the 400 × 300 nm drawing, with the potential as colors and equipotential lines under your shapes.

It starts with:
  substrate  insulator, εr 3.9, the bottom 100 nm
  oxide      insulator, εr 22, 100 × 60 nm on the substrate
  wire       metal, 0 V, 60 × 40 nm, inside the bottom of the oxide
  gate       metal, 1 V, 100 × 40 nm, on top of the oxide

Using it:
  - Drag a shape to move it, and drag its handles to resize it. The potential follows.
  - "+ Metal" and "+ Insulator" add a shape. The fields above the drawing set name, type, V or εr, and size.
  - Delete removes the selected shape, and the arrow keys move it by 1 nm.
  - Where shapes overlap, the one in front counts ("To front" / "To back"). That is how the wire sits inside the oxide.
  - Moving the mouse over the drawing shows the potential there.

Assumption to check: no field crosses the outer edge of the drawing, as if the device were mirrored there. If you want a grounded back contact, draw a thin metal at 0 V along the bottom.

What I checked: the solver matches the exact value for two parallel plates with an insulator between them. I ran the drawing and dragging code against a stand-in, not in a real window, so tell me if something looks or behaves wrong. If the window shows only the word "crosssection", your DataBrowserLive does not load project mods.

Code: device.jl (shapes and solver), mods/crosssection.js (drawing and mouse).


# The user

Good. The potential should follow while I drag a shape, and not only when I let go. I also want to change the voltage of a shape in the view.

# The agent

Both are in the view now.

The potential now redraws about 30 times a second while you drag. Before, I measured only about 5 a second, with a lag. I did not reproduce "only when you let go" itself, so if you still see that, tell me.

Voltage: click a metal and use the "Voltage (V)" box or the new slider (-5 to 5 V, the potential follows as you slide). The box takes any value; press Enter. The gate is selected when the view opens, so these are visible right away. For an insulator, the same box sets the permittivity.

What made it faster: a quicker solver, a mesh of 3 nm cells instead of 2 nm, and less work to send and draw each update. Against a very fine mesh, the potential of the starting device differs by 0.002 V on average and at most 0.06 V (the gate is at 1 V), with much the same figures for the old 2 nm cells.

I tested this by running the drawing code against your running DataBrowser with a stand-in for the screen, so the rates leave out the time your window needs to paint. Your drawing was reset to the starting device after the test.


# The user

Good. Last, write a file `handover.jl` in the folder of the project, so that I can use the view from Julia. It starts with `const view_id = "<id of the view>"`, and defines these functions, which use the view as it is and compute nothing on their own:

set_shapes!(workspace, shapes)
    draws `shapes` in place of all shapes in your view. `shapes` is a vector of named tuples (; x, y, width, height, voltage, permittivity): the lower left corner and the size in nm, with y upwards from the lower edge of the drawing. A metal has `permittivity=nothing`, and an insulator `voltage=nothing`.
shapes(workspace)
    the shapes that your view shows now, in the same form.
potential(workspace, x, y)
    the potential in volts that your view shows at a point, given in nm as above.
screen_position(workspace, x, y, width, height)
    where your view shows that point, as (pixels from its left edge, pixels from its top edge), if the area of the view is `width` by `height` pixels.

Load it, and try each function.

# The agent

handover.jl is in the project folder. Load it in a REPL of DataBrowser:

    include("handover.jl")
    shapes(workspace)
    potential(workspace, 200, 150)      # 0.644 V with the starting device

It has `view_id = "device"`, `set_shapes!`, `shapes`, `potential` and `screen_position`. All read and write what the view holds; none of them solves anything itself.

I tried each one: the shapes of the starting device, two parallel plates (0.194 V read, 0.196 V exact at that height; the view samples every 3 nm or so), an empty drawing, and bad input. Your device is back as it was.

Things to know:
- To make `screen_position` possible, I changed the view: the row of fields above the drawing and the color bar below now have fixed heights (the fields scroll if the window is narrow). I checked its arithmetic, but not against a real window.
- `set_shapes!` names the shapes "metal 1", "insulator 1" and so on, since your form has no names.
- `potential` fails for a point outside the drawing, or when there is no metal.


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

The variable `workspace` holds the open workspace. The folder of the project is `/tmp/jl_bXog18`.

The REPLs that run:

None yet: `agent` starts when you first send it code.
```

## POST /repl/agent?wait=180

```julia
println(names(DataBrowser)); println(views(workspace)); println(names(DataBrowser.WgpuMakie)[1:20])
println(pkgdir(DataBrowser)); println(Base.pkgversion(DataBrowser.WgpuMakie)); println(pkgdir(DataBrowser.WgpuMakie))
println(Base.active_project())

```

200

```text
[:CodeView, :DataBrowser, :ImageView, :MakieView, :MetadataTable, :PageView, :ProjectConfig, :SmartView, :StructureView, :TableView, :Tag, :TextView, :TreeView, :Workspace, :close_workspace!, :data, :define_project, :items, :open_browser, :open_workspace, :query, :register_collection!, :register_command!, :register_csv!, :register_item!, :register_plot!, :selection, :tag!, :tags, :untag!, :unvisualize!, :views, :visualize!, :wait_workspace_idle!, :workspace_status]
Dict{String, DataBrowserCore.Workspace.ViewHandle}()
[:.., Symbol("@L_str"), Symbol("@colorant_str"), Symbol("@extract"), Symbol("@extractvalue"), Symbol("@get_attribute"), Symbol("@key_str"), Symbol("@lift"), Symbol("@recipe"), :ABLines, :Absolute, :Absorption, :AbsorptionRGBA, :AbstractCamera, :AbstractLight, :AbstractPlot, :AbstractScene, :Accum, :AmbientLight, :AngularTicks]
/home/user/db
0.3.2
/home/user/db/lib/WgpuMakie
/tmp/jl_bXog18/Project.toml
```

## POST /repl/agent?wait=120

```julia
println(isdefined(Main,:Revise)); println(read(workspace,"viewtypes").table)
println(try read(workspace,"client/DataBrowserLive/layout") catch e e end)
println(workspace_status(workspace))
using SparseArrays; println("ok")
println(workspace.project isa Any)

```

200

```text
true
DataBrowserCore.Workspace.TablePart([:type, :kind], AbstractVector[["DataBrowserCore.Workspace.CodeView", "DataBrowserCore.Workspace.ImageView", "DataBrowserCore.Workspace.PageView", "DataBrowserCore.Workspace.SmartView", "DataBrowserCore.Workspace.StructureView", "DataBrowserCore.Workspace.TableView", "DataBrowserCore.Workspace.TextView", "DataBrowserPlots.GraficoView", "DataBrowserPlots.MakieView", "DataBrowserCore.Workspace.MetadataTable", "DataBrowserCore.Workspace.TreeView"], ["code", "data", "data", "data", "data", "data", "data", "grafico", "makie", "metadata", "tree"]])
(kind = :scalar, value = missing, type = "Missing", representations = ["text/plain"], revision = 0, working = false)
WorkspaceStatus(Ready)
ok
true
```

## POST /repl/agent?wait=180

```julia
include(joinpath("/tmp/jl_bXog18","device.jl"))
device = visualize!(workspace, CrossSection(); id="device")
@time r = output(device)
println(r.solved, " ", extrema(r.potential))
# parallel plates with two dielectrics in series: V at the interface is analytic
test = [rectangle("b","metal",0,0,0,400,100), rectangle("t","metal",1,0,200,400,100), rectangle("ox","insulator",4,0,100,400,50)]
s = solve_potential(test)
j = searchsortedlast(s.y, 149.0); println(s.V[10,j], " vs ", (50/4 - 1/4)/(50/4+50), " at y=149")
println(read(workspace, "view/device/output").revision)
write!(workspace, "view/device/state/shapes", Any[Dict{String,Any}(k=>v for (k,v) in d) for d in default_device()[1:3]]) 
println(length(output(device).shapes), " ", extrema(output(device).potential))
write!(workspace, "view/device/state/shapes", default_device())
println(length(output(device).shapes))

```

200

```text
┌ Error: Failed to revise /tmp/jl_bXog18/device.jl
│   exception =
│    ArgumentError: Package DataBrowserAPI not found in current path.
│    - Run `import Pkg; Pkg.add("DataBrowserAPI")` to install the DataBrowserAPI package.
│    Stacktrace:
│     [1] top-level scope
│       @ /tmp/jl_bXog18/device.jl:3
│    Revise evaluation error at /tmp/jl_bXog18/device.jl:3
│    
└ @ Revise ~/.julia/packages/Revise/hxy1X/src/packagedef.jl:2098
┌ Warning: The running code does not match the saved version for the following files:
│ 
│   /tmp/jl_bXog18/device.jl
│ 
│ If the error was due to evaluation order, it can sometimes be resolved by calling `Revise.retry()`.
│ Use Revise.errors() to report errors again. Only the first error in each file is shown.
│ Your prompt color may be yellow until the errors are resolved.
└ @ Revise ~/.julia/packages/Revise/hxy1X/src/packagedef.jl:2653
ERROR: LoadError: ArgumentError: Package DataBrowserAPI not found in current path.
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
  [7] _eval_import(::Bool, ::Module, ::Expr, ::Expr, ::Vararg{Expr})
    @ Base ./module.jl:105
  [8] top-level scope
    @ /tmp/jl_bXog18/device.jl:3
  [9] include(mapexpr::Function, mod::Module, _path::String)
    @ Base ./Base.jl:310
 [10] top-level scope
    @ agent:1
in expression starting at /tmp/jl_bXog18/device.jl:3
```

## POST /repl/agent?wait=180

```julia
include(joinpath("/tmp/jl_bXog18","device.jl"))
device = visualize!(workspace, CrossSection(); id="device")
@time r = output(device)
println(r.solved, " ", extrema(r.potential))
test = [rectangle("b","metal",0,0,0,400,100), rectangle("t","metal",1,0,200,400,100), rectangle("ox","insulator",4,0,100,400,50)]
s = solve_potential(test)
j = searchsortedlast(s.y, 149.0); c=(s.y[j]+s.y[j+1])/2; println(s.V[10,j], " vs ", ((c-100)/4)/(50/4+50), " at y=", c)
write!(workspace, "view/device/state/shapes", default_device()[1:3])
println(length(output(device).shapes), " ", extrema(output(device).potential))
write!(workspace, "view/device/state/shapes", default_device())
println(length(output(device).shapes))
rd = read(workspace, "view/device/output"); println(rd.kind, " ", keys(rd.output))
println(read(workspace,"viewtypes").table.type[end-3:end])

```

200

```text
ERROR: UndefVarError: `output` not defined in `Main`
Suggestion: check for spelling errors or missing imports.
Hint: a global variable of this name also exists in DataBrowserAPI.
Stacktrace:
 [1] macro expansion
   @ ./timing.jl:699 [inlined]
 [2] top-level scope
   @ ./agent:3
```

## POST /repl/agent?wait=180

```julia
using DataBrowser: output, write!
@time r = output(device)
println(r.solved, " ", extrema(r.potential))
test = [rectangle("b","metal",0,0,0,400,100), rectangle("t","metal",1,0,200,400,100), rectangle("ox","insulator",4,0,100,400,50)]
s = solve_potential(test)
j = searchsortedlast(s.y, 149.0); c=(s.y[j]+s.y[j+1])/2; println(s.V[10,j], " vs ", ((c-100)/4)/(50/4+50), " at y=", c)
write!(workspace, "view/device/state/shapes", default_device()[1:3])
println(length(output(device).shapes), " ", extrema(output(device).potential))
write!(workspace, "view/device/state/shapes", default_device())
println(length(output(device).shapes))
@time rd = read(workspace, "view/device/output"); println(rd.kind, " ", keys(rd.output))
println(views(workspace))
println(read(workspace,"views").table)

```

200

```text
  3.140645 seconds (4.57 M allocations: 271.455 MiB, 2.95% gc time, 3 lock conflicts, 93.56% compilation time)
true (0.0f0, 1.0f0)
0.19600000000000736 vs 0.196 at y=149.0
3 (0.0f0, 0.0f0)
4
  0.119783 seconds (166.73 k allocations: 6.248 MiB, 8 lock conflicts, 8.16% compilation time)
output (:shapes, :nx, :ny, :solved, :potential, :width, :height)
Dict{String, DataBrowserCore.Workspace.ViewHandle}("device" => ViewHandle("device", CrossSection))
DataBrowserCore.Workspace.TablePart([:id, :label, :kind, :inputs, :outputs, :state, :follows, :selects], AbstractVector[["device"], ["Cross-section"], ["crosssection"], [Dict{String, String}()], [Dict{String, String}()], [Dict("shapes" => "view/device/state/shapes")], [Dict{String, String}()], Dict{String, Any}[Dict()]])
```

## POST /repl/agent

```julia
read(workspace,"file/mods/").values
```

200

```text
1-element Vector{String}:
 "crosssection.js"
```

## POST /repl/agent?wait=120

```julia
Revise.retry(); Revise.revise(); Revise.errors()
println(workspace_status(workspace)); println(length(output(device).shapes))

```

200

```text
WorkspaceStatus(Ready)
4
```

## POST /repl/agent?wait=120

```julia
using DataBrowser: subscribe
@doc subscribe

```

200

```text
  subscribe(f, workspace, address) -> Subscription

  Call f(revision) with the revision of the value at address: once at the start, and again each time the value has a
  new revision. close on the returned subscription ends the calls.

  f gets the latest revision only. While a call of f runs, the workspace calls it no second time: when the call
  returns, and the value changed in the meantime, one call follows with the latest revision, however many times the
  value changed. f reads the value with read.

  The workspace calls f on the interactive thread of Julia, where the clients are answered, so that the call does not
  wait for the computations of the workspace. f should therefore return quickly: for work that takes long, such as
  drawing a figure, start a task with Threads.@spawn.

  subscription = subscribe(workspace, "view/metadata1/output") do revision
      (; output) = read(workspace, "view/metadata1/output"; range=1:30)
      # draw output.cells
  end
  close(subscription)

  An address that continues into a value, such as view/data/output/a.csv, has the revision of the address of that
  value, but f is called only when the piece itself changed. At each new revision, the workspace reaches the piece as
  a read does, which computes the output of a view and loads the data of an item when needed, and compares it with the
  piece before. A piece that holds the data of an item counts as changed when the item, or the data view that shows
  it, changed, and any other piece when it is no longer isequal to the piece before.
```

## POST /repl/agent?wait=120

```julia
println(Threads.nthreads(), " ", Threads.nthreads(:interactive))
for k in 1:3; @time solve_potential(default_device()) ; end
log = Tuple{Float64,Int,Bool,Float64}[]
t0 = time()
sub = subscribe(workspace, "view/device/output") do rev
    r = read(workspace, "view/device/output")
    x = r.kind == :output ? r.output.shapes[4]["x"] : NaN
    push!(log, (time()-t0, rev, r.working, x))
end
sleep(1); empty!(log); t0=time()
for k in 1:20
    s = default_device(); s[4]["x"] = 150.0 + k
    write!(workspace, "view/device/state/shapes", s); sleep(0.1)
end
println("end of writes at ", time()-t0)
sleep(2); close(sub)
foreach(println, log)
write!(workspace, "view/device/state/shapes", default_device()); nothing

```

200

```text
2 1
  0.109213 seconds (422.39 k allocations: 54.812 MiB, 42.88% gc time)
  0.054516 seconds (422.40 k allocations: 53.079 MiB, 4.97% gc time)
  0.054131 seconds (422.38 k allocations: 53.078 MiB, 12.49% gc time)
end of writes at 2.658824920654297
(0.1974039077758789, 4, false, 151.0)
(0.25937509536743164, 5, false, 152.0)
(0.35782814025878906, 6, false, 153.0)
(0.44214606285095215, 7, false, 154.0)
(0.5460240840911865, 8, false, 155.0)
(0.9755630493164062, 9, false, 156.0)
(1.108638048171997, 10, false, 157.0)
(1.1932499408721924, 11, false, 158.0)
(1.290337085723877, 12, false, 159.0)
(1.3794829845428467, 13, false, 160.0)
(1.476344108581543, 14, false, 161.0)
(1.577146053314209, 15, false, 162.0)
(1.685791015625, 16, false, 163.0)
(1.7818210124969482, 17, false, 164.0)
(1.8774549961090088, 18, false, 165.0)
(1.989928960800171, 19, false, 166.0)
(2.093985080718994, 20, false, 167.0)
(2.1889150142669678, 21, false, 168.0)
(2.5572030544281006, 22, false, 169.0)
(2.6105360984802246, 23, false, 170.0)
```

## POST /repl/agent?wait=100

```julia
isdefined(Main,:probe_server) || (probe_server = DataBrowser.serve(workspace)); print(DataBrowser.address(probe_server))
```

200

```text
ws://127.0.0.1:<port>/<token>
```

## POST /repl/agent

```julia
using DataBrowser.DataBrowserAPI; print(Base.require(Base.PkgId(Base.UUID("682c06a0-de6a-54ab-a142-c8b1cf79cde6"), "JSON")).json(default_device()))
```

200

```text
[ Warning: DataBrowserAPI is defined in DataBrowserAPI and is not public in DataBrowser
[{"h":100.0,"name":"substrate","type":"insulator","value":3.9,"w":400.0,"x":0.0,"y":0.0},{"h":60.0,"name":"oxide","type":"insulator","value":22.0,"w":100.0,"x":150.0,"y":100.0},{"h":40.0,"name":"wire","type":"metal","value":0.0,"w":60.0,"x":170.0,"y":100.0},{"h":40.0,"name":"gate","type":"metal","value":1.0,"w":100.0,"x":150.0,"y":160.0}]
```

## POST /repl/agent?wait=100

```julia
isdefined(Main,:probe_server) || (probe_server = DataBrowser.serve(workspace)); print(DataBrowser.address(probe_server))
```

200

```text
ws://127.0.0.1:<port>/<token>
```

## POST /repl/agent

```julia
using DataBrowser.DataBrowserAPI; print(Base.require(Base.PkgId(Base.UUID("682c06a0-de6a-54ab-a142-c8b1cf79cde6"), "JSON")).json(default_device()))
```

200

```text
[{"h":100.0,"name":"substrate","type":"insulator","value":3.9,"w":400.0,"x":0.0,"y":0.0},{"h":60.0,"name":"oxide","type":"insulator","value":22.0,"w":100.0,"x":150.0,"y":100.0},{"h":40.0,"name":"wire","type":"metal","value":0.0,"w":60.0,"x":170.0,"y":100.0},{"h":40.0,"name":"gate","type":"metal","value":1.0,"w":100.0,"x":150.0,"y":160.0}]
```

## POST /repl/agent?wait=100

```julia
isdefined(Main,:probe_server) || (probe_server = DataBrowser.serve(workspace)); print(DataBrowser.address(probe_server))
```

200

```text
ws://127.0.0.1:<port>/<token>
```

## POST /repl/agent

```julia
using DataBrowser.DataBrowserAPI; print(Base.require(Base.PkgId(Base.UUID("682c06a0-de6a-54ab-a142-c8b1cf79cde6"), "JSON")).json(default_device()))
```

200

```text
[{"h":100.0,"name":"substrate","type":"insulator","value":3.9,"w":400.0,"x":0.0,"y":0.0},{"h":60.0,"name":"oxide","type":"insulator","value":22.0,"w":100.0,"x":150.0,"y":100.0},{"h":40.0,"name":"wire","type":"metal","value":0.0,"w":60.0,"x":170.0,"y":100.0},{"h":40.0,"name":"gate","type":"metal","value":1.0,"w":100.0,"x":150.0,"y":160.0}]
```

## POST /repl/agent?wait=120

```julia
Revise.revise(); Revise.errors()
for k in 1:4; @time solve_potential(default_device()); end
ref = solve_potential(default_device(); step=0.5)
val(s,x,y) = s.V[searchsortedlast(s.x,x), searchsortedlast(s.y,y)]
for h in (2.0,3.0)
  s = solve_potential(default_device(); step=h)
  d = [abs(val(s,x,y)-val(ref,x,y)) for x in 1.7:3.2:398, y in 1.7:3.33:298]
  println(h, " max ", maximum(d), " mean ", sum(d)/length(d))
end
r = output(device); println(typeof(r.potential), " ", length(r.potential))
test = [rectangle("b","metal",0,0,0,400,100), rectangle("t","metal",1,0,200,400,100), rectangle("ox","insulator",4,0,100,400,50)]
s = solve_potential(test); j = searchsortedlast(s.y, 149.0); c=(s.y[j]+s.y[j+1])/2; println(s.V[10,j], " vs ", ((c-100)/4)/(50/4+50))

```

200

```text
  0.019139 seconds (591 allocations: 18.696 MiB, 19.81% compilation time)
  0.039670 seconds (447 allocations: 18.691 MiB, 60.62% gc time)
  0.033301 seconds (377 allocations: 18.687 MiB, 54.59% gc time)
  0.016961 seconds (908 allocations: 18.724 MiB, 13.39% gc time)
2.0 max 0.048614315721510995 mean 0.001827600531021857
3.0 max 0.056368558501498245 mean 0.0024321711269478163
Vector{UInt8} 45000
0.1941176470588216 vs 0.19411764705882353
```

## POST /repl/agent?wait=100

```julia
isdefined(Main,:probe_server) || (probe_server = DataBrowser.serve(workspace)); print(DataBrowser.address(probe_server))
```

200

```text
ws://127.0.0.1:<port>/<token>
```

## POST /repl/agent

```julia
using DataBrowser.DataBrowserAPI; print(Base.require(Base.PkgId(Base.UUID("682c06a0-de6a-54ab-a142-c8b1cf79cde6"), "JSON")).json(default_device()))
```

200

```text
[{"h":100.0,"name":"substrate","type":"insulator","value":3.9,"w":400.0,"x":0.0,"y":0.0},{"h":60.0,"name":"oxide","type":"insulator","value":22.0,"w":100.0,"x":150.0,"y":100.0},{"h":40.0,"name":"wire","type":"metal","value":0.0,"w":60.0,"x":170.0,"y":100.0},{"h":40.0,"name":"gate","type":"metal","value":1.0,"w":100.0,"x":150.0,"y":160.0}]
```

## POST /repl/agent?wait=100

```julia
isdefined(Main,:probe_server) || (probe_server = DataBrowser.serve(workspace)); print(DataBrowser.address(probe_server))
```

200

```text
ws://127.0.0.1:<port>/<token>
```

## POST /repl/agent

```julia
using DataBrowser.DataBrowserAPI; print(Base.require(Base.PkgId(Base.UUID("682c06a0-de6a-54ab-a142-c8b1cf79cde6"), "JSON")).json(default_device()))
```

200

```text
[{"h":100.0,"name":"substrate","type":"insulator","value":3.9,"w":400.0,"x":0.0,"y":0.0},{"h":60.0,"name":"oxide","type":"insulator","value":22.0,"w":100.0,"x":150.0,"y":100.0},{"h":40.0,"name":"wire","type":"metal","value":0.0,"w":60.0,"x":170.0,"y":100.0},{"h":40.0,"name":"gate","type":"metal","value":1.0,"w":100.0,"x":150.0,"y":160.0}]
```

## POST /repl/agent

```julia
close(probe_server); probe_server = nothing; write!(workspace, "view/device/state/shapes", default_device()); [(s["name"],s["value"],s["x"]) for s in output(device).shapes]
```

200

```text
4-element Vector{Tuple{String, Float64, Float64}}:
 ("substrate", 3.9, 0.0)
 ("oxide", 22.0, 150.0)
 ("wire", 0.0, 170.0)
 ("gate", 1.0, 150.0)
```

## POST /repl/agent?wait=120

```julia
println([n for n in (:view_id,:set_shapes!,:shapes,:potential,:screen_position,:shown,:check_point) if isdefined(Main,n)])
saved = deepcopy(output(device).shapes); println.(saved)
include("/tmp/jl_bXog18/handover.jl")
before = shapes(workspace); foreach(println, before)
println("V: ", [potential(workspace, p...) for p in ((200,120), (200,180), (200,150), (0,0), (400,300))])
plates = [(; x=0, y=0, width=400, height=100, voltage=0, permittivity=nothing),
          (; x=0, y=200, width=400, height=100, voltage=1, permittivity=nothing),
          (; x=0, y=100, width=400, height=50, voltage=nothing, permittivity=4)]
set_shapes!(workspace, plates); println(shapes(workspace)); println(potential(workspace, 200, 149), "  expected about ", (49/4)/(50/4+50))
set_shapes!(workspace, []); println(shapes(workspace)); println(try potential(workspace,1,1) catch e sprint(showerror,e) end)
println(try set_shapes!(workspace, [(; x=0,y=0,width=1,height=1,voltage=1,permittivity=2)]) catch e sprint(showerror,e) end)
println(screen_position(workspace, 0, 0, 800, 600), screen_position(workspace, 200,150,800,600), screen_position(workspace, 400,300,800,600))
println(try screen_position(workspace, 500, 0, 800, 600) catch e sprint(showerror,e) end)
write!(workspace, "view/device/state/shapes", saved); println(shapes(workspace) == before)

```

200

```text
Symbol[]
Dict{String, Any}("w" => 400.0, "type" => "insulator", "name" => "substrate", "h" => 100.0, "y" => 0.0, "value" => 3.9, "x" => 0.0)
Dict{String, Any}("w" => 100.0, "type" => "insulator", "name" => "oxide", "h" => 60.0, "y" => 100.0, "value" => 22.0, "x" => 150.0)
Dict{String, Any}("w" => 60.0, "type" => "metal", "name" => "wire", "h" => 40.0, "y" => 100.0, "value" => 0.0, "x" => 170.0)
Dict{String, Any}("w" => 100.0, "type" => "metal", "name" => "gate", "h" => 40.0, "y" => 160.0, "value" => 1.0, "x" => 150.0)
ERROR: MethodError: no method matching output(::Workspace, ::DataBrowserCore.Workspace.ViewHandle)
The function `output` exists, but no method is defined for this combination of argument types.

Closest candidates are:
  output(::Workspace, !Matched::MakieView)
   @ DataBrowserPlots /home/user/db/lib/DataBrowserPlots/src/plot_view.jl:123
  output(::Workspace, !Matched::DataBrowserPlots.GraficoView)
   @ DataBrowserPlots /home/user/db/lib/DataBrowserPlots/src/plot_view.jl:125
  output(::Workspace, !Matched::TreeView)
   @ DataBrowserCore /home/user/db/lib/DataBrowserCore/src/Workspace/Tree.jl:236
  ...

Stacktrace:
 [1] shown(workspace::Workspace)
   @ Main /tmp/jl_bXog18/handover.jl:8
 [2] shapes(workspace::Workspace)
   @ Main /tmp/jl_bXog18/handover.jl:42
 [3] top-level scope
   @ agent:4
```

## POST /repl/agent?wait=120

```julia
include("/tmp/jl_bXog18/handover.jl")
before = shapes(workspace); foreach(println, before)
println("V: ", [potential(workspace, p...) for p in ((200,120), (200,180), (200,150), (0,0), (400,300))])
plates = [(; x=0, y=0, width=400, height=100, voltage=0, permittivity=nothing),
          (; x=0, y=200, width=400, height=100, voltage=1, permittivity=nothing),
          (; x=0, y=100, width=400, height=50, voltage=nothing, permittivity=4)]
set_shapes!(workspace, plates); println(shapes(workspace)); println(potential(workspace, 200, 149), "  expected about ", (49/4)/(50/4+50))
set_shapes!(workspace, []); println(shapes(workspace)); println(try potential(workspace,1,1) catch e sprint(showerror,e) end)
println(try set_shapes!(workspace, [(; x=0,y=0,width=1,height=1,voltage=1,permittivity=2)]) catch e sprint(showerror,e) end)
println(screen_position(workspace, 0, 0, 800, 600), screen_position(workspace, 200,150,800,600), screen_position(workspace, 400,300,800,600))
println(try screen_position(workspace, 500, 0, 800, 600) catch e sprint(showerror,e) end)
write!(workspace, "view/device/state/shapes", saved); println(shapes(workspace) == before)

```

200

```text
(x = 0.0, y = 0.0, width = 400.0, height = 100.0, voltage = nothing, permittivity = 3.9)
(x = 150.0, y = 100.0, width = 100.0, height = 60.0, voltage = nothing, permittivity = 22.0)
(x = 170.0, y = 100.0, width = 60.0, height = 40.0, voltage = 0.0, permittivity = nothing)
(x = 150.0, y = 160.0, width = 100.0, height = 40.0, voltage = 1.0, permittivity = nothing)
V: [0.0, 1.0, 0.644170880317688, 0.1992318481206894, 0.651278018951416]
ERROR: invalid assignment to constant Main.plates. This redefinition may be permitted using the `const` keyword.
Stacktrace:
 [1] top-level scope
   @ agent:4
```

## POST /repl/agent?wait=120

```julia
test_shapes = [(; x=0, y=0, width=400, height=100, voltage=0, permittivity=nothing),
          (; x=0, y=200, width=400, height=100, voltage=1, permittivity=nothing),
          (; x=0, y=100, width=400, height=50, voltage=nothing, permittivity=4)]
set_shapes!(workspace, test_shapes); println(shapes(workspace)); println(potential(workspace, 200, 149), "  expected about ", (49/4)/(50/4+50))
set_shapes!(workspace, []); println(shapes(workspace)); println(try potential(workspace,1,1) catch e sprint(showerror,e) end)
println(try set_shapes!(workspace, [(; x=0,y=0,width=1,height=1,voltage=1,permittivity=2)]) catch e sprint(showerror,e) end)
println(screen_position(workspace, 0, 0, 800, 600), screen_position(workspace, 200,150,800,600), screen_position(workspace, 400,300,800,600))
println(try screen_position(workspace, 500, 0, 800, 600) catch e sprint(showerror,e) end)
write!(workspace, "view/device/state/shapes", saved); println(shapes(workspace) == before); println.(output(device).shapes); nothing

```

200

```text
NamedTuple{(:x, :y, :width, :height, :voltage, :permittivity)}[(x = 0.0, y = 0.0, width = 400.0, height = 100.0, voltage = 0.0, permittivity = nothing), (x = 0.0, y = 200.0, width = 400.0, height = 100.0, voltage = 1.0, permittivity = nothing), (x = 0.0, y = 100.0, width = 400.0, height = 50.0, voltage = nothing, permittivity = 4.0)]
0.19411765038967133  expected about 0.196
Any[]
The view shows no potential: add a metal
ArgumentError: Give a shape either a voltage or a permittivity, and the other as nothing: (x = 0, y = 0, width = 1, height = 1, voltage = 1, permittivity = 2)
(79.2207792207792, 561.5844155844156)(400.0, 321.0)(720.7792207792209, 80.41558441558442)
ArgumentError: (500, 0) nm is outside the drawing of 400.0 × 300.0 nm
true
Dict{String, Any}("w" => 400.0, "type" => "insulator", "name" => "substrate", "h" => 100.0, "y" => 0.0, "value" => 3.9, "x" => 0.0)
Dict{String, Any}("w" => 100.0, "type" => "insulator", "name" => "oxide", "h" => 60.0, "y" => 100.0, "value" => 22.0, "x" => 150.0)
Dict{String, Any}("w" => 60.0, "type" => "metal", "name" => "wire", "h" => 40.0, "y" => 100.0, "value" => 0.0, "x" => 170.0)
Dict{String, Any}("w" => 100.0, "type" => "metal", "name" => "gate", "h" => 40.0, "y" => 160.0, "value" => 1.0, "x" => 150.0)
```
