"""
DataBrowser and all its parts, for a project described with the functions of DataBrowserRecipes.
`using DataBrowser` exports what such a project script calls:

- `define_project`, `register_item!`, `register_collection!` and `register_csv!` of
  DataBrowserRecipes, which describe the project;
- `open_workspace` and `close_workspace!` of DataBrowserCore, which open the project and close it,
  and [`open_browser`](@ref), which shows a workspace in a window of
  DataBrowserLive;
- `register_plot!` of DataBrowserPlots, which adds a plot for a kind of item;
- `items` and `query`, which find the ids of the items of a workspace: `items(workspace)` gives
  every id, and `query(workspace, sql)` runs SQL on the tables of the items, such as
  `"SELECT id FROM items WHERE temperature > 300"`;
- `data` of DataBrowserAPI, the data of an item, as in `data(workspace["data/a.csv"])`.

Grafico also exports a function `data`, which starts a plot declaration. A script that loads
DataBrowser and Grafico picks one `data` by name, and writes the other with its package:

```julia
using DataBrowser, Grafico
using DataBrowser: data
data(workspace["data/a.csv"])              # the data of an item
Grafico.data(rows) * mapping(:V)           # a plot declaration
```

The other packages export the rest of the API: the types and methods of a project
(DataBrowserAPI), the selection and the views of a workspace (DataBrowserCore), and the plot
declarations of Grafico. Load them by name when you need them, as in
`using DataBrowser, DataBrowserCore`.

`using DataBrowser` also loads WgpuMakie, which draws the plot windows of the clients, and
WgpuMakie becomes the active Makie backend. To display figures of your own with another backend,
load that backend after DataBrowser, as in `using DataBrowser, GLMakie`, or call its `activate!`.
The plot windows are drawn with WgpuMakie whichever backend is active.
"""
module DataBrowser

using PrecompileTools
using Artifacts: @artifact_str
using SHA: sha1

using DataBrowserAPI
using DataBrowserRecipes
using DataBrowserSources
using DataBrowserCore
using DataBrowserPlots

# WgpuMakie draws the figure of each plot window of a client, and gives `plot_windows` its method.
import WgpuMakie

include("REPLs.jl")
include("RuntimeInterface.jl")
include("Browser.jl")
include("Precompile.jl")

# The precompile workload serves a workspace, which sets the flag in the saved image.
__init__() = (CLOSE_AT_EXIT[] = false; nothing)

# The project
export define_project, register_item!, register_collection!, register_csv!
# The workspace and its window
export open_workspace, close_workspace!, open_browser
# Plots
export register_plot!
# Reading the workspace: `workspace[ids]` gives the items
export items, query
# The data of items
using DataBrowserAPI: data
export data

end
