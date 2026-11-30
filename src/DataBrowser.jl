"""
DataBrowser and all its parts, for a project described with the functions of DataBrowserRecipes.
`using DataBrowser` exports what such a project script calls:

- `define_project`, `register_item!`, `register_collection!` and `register_csv!` of
  DataBrowserRecipes, which describe the project;
- `open_workspace` and `close_workspace!` of DataBrowserCore, which open the project on a source
  and close it, and [`open_browser`](@ref), which shows a workspace in the desktop application
  DataBrowserLive;
- `register_plot!` of DataBrowserPlots, which adds a plot for a kind of item.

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

# The project
export define_project, register_item!, register_collection!, register_csv!
# The workspace and the desktop application
export open_workspace, close_workspace!, open_browser
# Plots
export register_plot!

end
