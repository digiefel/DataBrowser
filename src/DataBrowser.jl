"""
DataBrowser and all its parts. `using DataBrowser` loads DataBrowserAPI, DataBrowserRecipes,
DataBrowserSources, DataBrowserCore and DataBrowserPlots, and exports the names that each of them
exports. It also exports [`serve`](@ref), which offers a workspace to clients on a
Unix domain socket.
"""
module DataBrowser

using PrecompileTools
using Reexport

@reexport using DataBrowserAPI
@reexport using DataBrowserRecipes
@reexport using DataBrowserSources
@reexport using DataBrowserCore
@reexport using DataBrowserPlots

include("RuntimeInterface.jl")
include("Precompile.jl")

export serve

end
