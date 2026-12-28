"""
DataBrowser and all its parts, for a project described with the functions of DataBrowserRecipes.
`using DataBrowser` exports what such a project script calls:

- `define_project`, `register_item!`, `register_collection!`, `register_csv!`,
  `register_plot!` and `register_command!` of DataBrowserRecipes, which describe the project, its
  plots and its commands;
- `open_workspace` and `close_workspace!` of DataBrowserCore, which open the project and close it,
  and [`open_browser`](@ref), which shows a workspace in a window of
  DataBrowserLive;
- `items` and `query`, which find the ids of the items of a workspace: `items(workspace)` gives
  every id, and `query(workspace, sql)` runs SQL on the tables of the items, such as
  `"SELECT id FROM items WHERE temperature > 300"`;
- the other functions of a [`Workspace`](@ref DataBrowserCore.Workspace.Workspace) of
  DataBrowserCore: `workspace_status` and `wait_workspace_idle!` for its background work, `views`,
  `visualize!`, `unvisualize!`, `selection`, `send` and `messages` for its views, with the types of the views, such as
  `TreeView`, and `tags`, `tag!` and `untag!` for the tags of items;
- `data` of DataBrowserAPI, the data of an item, as in `data(workspace["<item id>"])`.

Grafico also exports a function `data`, which starts a plot declaration. A script that loads
DataBrowser and Grafico picks one `data` by name, and writes the other with its package:

```julia
using DataBrowser, Grafico
using DataBrowser: data
data(workspace["<item id>"])              # the data of an item
Grafico.data(rows) * mapping(:V)           # a plot declaration
```

The other packages export the rest of the API: the types and methods of a project
(DataBrowserAPI), computations and the values of views (DataBrowserCore), and the plot declarations
of Grafico. Load them by name when you need them, as in `using DataBrowser, DataBrowserCore`.
`DataBrowserCore.select!`, which changes the selection of a view, is one of them, because DataFrames
exports a function with the same name.

`using DataBrowser` also loads WgpuMakie, which draws the plot windows of the clients, and
WgpuMakie becomes the active Makie backend. To display figures of your own with another backend,
load that backend after DataBrowser, as in `using DataBrowser, GLMakie`, or call its `activate!`.
The plot windows are drawn with WgpuMakie whichever backend is active.
"""
module DataBrowser

using PrecompileTools
using Artifacts: @artifact_str
using SHA: sha1
using Sockets: listen, @ip_str
import TOML

using DataBrowserAPI
using DataBrowserRecipes
using DataBrowserSources
using DataBrowserCore
using DataBrowserPlots
# The widgets for the values in the code, for a project that adds one of its own.
import DataBrowserWidgets

# WgpuMakie draws the figure of each window that shows a plot, and gives `receive` its methods.
import WgpuMakie

include("REPLs.jl")
include("AgentInterface.jl")
include("WebClient.jl")
include("RuntimeInterface.jl")
include("Pairing.jl")
include("Browser.jl")
include("ViewPictures.jl")
include("SharedREPL.jl")
include("Precompile.jl")

# The precompile workload serves a workspace, which sets the flag in the saved image.
__init__() = (CLOSE_AT_EXIT[] = false; nothing)

# The project, its settings and its plots
export define_project, ProjectConfig, register_item!, register_collection!, register_csv!, register_plot!, register_command!
# The workspace and the desktop application
export open_workspace, close_workspace!, open_browser
# Reading the workspace: `workspace[ids]` gives the items
export items, query
# The type of a workspace, its background work, its views and its tags
const Workspace = DataBrowserCore.Workspace.Workspace
export Workspace, workspace_status, wait_workspace_idle!
export views, visualize!, unvisualize!, selection, send, messages, Run, Start, Stop
export TreeView, MetadataTable, SmartView, TableView, ImageView, TextView, PageView, StructureView, CodeView, MakieView
export Tag, tags, tag!, untag!
# The data of items
using DataBrowserAPI: data
export data

end
