# The first renderer of the plot view: each `PlotView` of a workspace gets a web page, served by
# Bonito, that holds its figure as a WGLMakie canvas. A client shows the page at the address in the
# state `url` of the view.
module DataBrowserPlotsWGLMakieExt

import Bonito, WGLMakie
import DataBrowserPlots
using Bonito: App, DOM, Observable
using DataBrowserAPI: items, label
using DataBrowserCore: scan, select, subscribe, write!
using DataBrowserPlots: registered_plots

# The style of a page: its content fills the window, and a text sits in the middle. Under a dark
# appearance of the system, the page shows the light figure with its lightness turned around.
# TODO: build the figure with the light or dark theme of the client, in place of the filter.
const STYLE = """
.page { position: fixed; inset: 0; display: grid; grid-template: minmax(0, 1fr) / minmax(0, 1fr);
    place-items: center; background: white; color: black; font: 12px system-ui, sans-serif; }
@media (prefers-color-scheme: dark) { .page { filter: invert(0.92) hue-rotate(180deg); } }
"""

function DataBrowserPlots.serve_plots(workspace; host::AbstractString="127.0.0.1", port::Integer=0)
    server = Bonito.Server(String(host), Int(port))
    served = Set{String}()
    ## TODO: end the page of a view that the workspace no longer has, and the subscriptions below
    ## when the server closes.
    subscribe(workspace, "views") do _
        views = scan(workspace, "views").table
        for (id, kind, inputs, state) in zip(views.id, views.kind, views.inputs, views.state)
            (kind == "plot" && !(id in served)) || continue
            push!(served, id)
            ## What the page shows: the figure, or a text while there is none. Bonito replaces the
            ## content of an open page when the observable changes.
            ## TODO: two open pages of one view share one Makie figure, which WGLMakie draws in the
            ## page opened last only.
            shown = Observable{Any}("Loading")
            Bonito.route!(server, "/$id" => App(() -> DOM.div(DOM.style(STYLE), DOM.div(shown; class="page"))))
            ## The ids and the plot label of the figure that the page shows.
            drawn = nothing
            drawing = ReentrantLock()
            ## Runs in a task of the workspace, off the main task, at each new revision of the
            ## items or of the state `plot`. Two revisions never draw at the same time, and each
            ## call reads the latest values.
            ## TODO(scale): the items get a new revision at each change of any item of the
            ## workspace, and the figure is then built again.
            ## TODO: build the figure again when the code of the plot changes.
            draw(_) = @lock drawing try
                ids = scan(workspace, inputs["items"]; columns=[:id]).table.id
                chosen = only(scan(workspace, state["plot"]).table.value)
                (ids, chosen) == drawn || (shown[] = "Loading")
                ## Waits for the items that are still processing.
                selection = select(workspace, ids)
                kinds = unique(label(typeof(item)) for item in items(selection))
                plots = length(kinds) == 1 ? registered_plots(workspace.project, only(kinds)) : []
                at = findfirst(plot -> isempty(chosen) || plot.label == chosen, plots)
                if at === nothing
                    shown[] = "No plot"
                else
                    figure = plots[at].setup(selection)
                    plots[at].draw(selection, figure)
                    ## The figure takes the size of the element around it, which fills the page.
                    shown[] = DOM.div(WGLMakie.WithConfig(figure; resize_to=:parent); style="width:100%;height:100%")
                end
                drawn = (ids, chosen)
            catch error
                @error "Failed to draw the plot view '$id'" exception = (error, catch_backtrace())
                drawn = nothing
                shown[] = sprint(showerror, error)
            end
            subscribe(draw, workspace, inputs["items"])
            subscribe(draw, workspace, state["plot"])
            write!(workspace, state["url"], Bonito.online_url(server, "/$id"))
        end
    end
    return server
end

end
