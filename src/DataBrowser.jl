"""
DataBrowser and all its parts. `using DataBrowser` loads DataBrowserAPI, DataBrowserRecipes,
DataBrowserSources, DataBrowserCore and DataBrowserPlots, and exports the names that each of them
exports. It also exports [`open_browser`](@ref), which shows a workspace in the desktop application
DataBrowserLive, and [`serve`](@ref), which offers a workspace to clients on a Unix domain socket.

`using DataBrowser` also loads WGLMakie, which draws the plot views, and WGLMakie becomes the
active Makie backend. To display figures of your own with another backend, load that backend after
DataBrowser, as in `using DataBrowser, GLMakie`, or call its `activate!`. The plot views are drawn
with WGLMakie whichever backend is active.
"""
module DataBrowser

using PrecompileTools
using Reexport

@reexport using DataBrowserAPI
@reexport using DataBrowserRecipes
@reexport using DataBrowserSources
@reexport using DataBrowserCore
@reexport using DataBrowserPlots

# WGLMakie draws the figure of each plot view in a web page that Bonito serves. Loading the two
# gives `serve_plots` of DataBrowserPlots its method.
import Bonito, WGLMakie

include("RuntimeInterface.jl")
include("Browser.jl")
include("Precompile.jl")

export open_browser, serve

end
