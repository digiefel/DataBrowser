# The plots of `register_plot!`, as DataBrowserPlots finds the plots of a type of item: the plots
# of a registered project for an item type are those registered for its kind, `kind` of the type.
module DataBrowserRecipesPlotsExt

import DataBrowserAPI
using DataBrowserPlots: DataBrowserPlots, ItemPlot
using DataBrowserRecipes: DataBrowserRecipes, PlotRecipe, Project

DataBrowserPlots.item_plots(project::Project, T::Type{<:DataBrowserAPI.AbstractDataItem}) =
    ItemPlot[DataBrowserRecipes.plot_of(r) for r in project.plots if r.kind === DataBrowserAPI.kind(T)]
DataBrowserRecipes.plot_of(recipe::PlotRecipe) = ItemPlot(recipe.label, recipe.setup, recipe.draw; made_at=recipe.registered)

end
