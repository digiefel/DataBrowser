"""
DataBrowser and all its parts. `using DataBrowser` loads DataBrowserAPI, DataBrowserRecipes,
DataBrowserSources, DataBrowserCore and DataBrowserPlots, and exports the names that each of them
exports.
"""
module DataBrowser

using PrecompileTools
using Reexport

@reexport using DataBrowserAPI
@reexport using DataBrowserRecipes
@reexport using DataBrowserSources
@reexport using DataBrowserCore
@reexport using DataBrowserPlots

include("Precompile.jl")

end
