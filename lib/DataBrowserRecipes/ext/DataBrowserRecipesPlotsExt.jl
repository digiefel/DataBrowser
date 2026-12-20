# The plots of `register_plot!`, as DataBrowserPlots finds the plots of a type of item: the plots
# of a registered project for an item type are those registered for its kind, the `label` of the type.
module DataBrowserRecipesPlotsExt

import DataBrowserAPI
using DataBrowserPlots: DataBrowserPlots, ItemPlot
using DataBrowserRecipes: Project

DataBrowserPlots.item_plots(project::Project, T::Type{<:DataBrowserAPI.AbstractDataItem}) =
    ItemPlot[ItemPlot(r.label, r.setup, r.draw) for r in project.plots if r.kind === DataBrowserAPI.label(T)]

end
