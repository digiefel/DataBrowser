# The first renderer of the plot view: each `PlotView` of a workspace gets a web page, served by
# Bonito, that holds its figure as a WGLMakie canvas. A client shows the page at the address in the
# state `url` of the view.
module DataBrowserPlotsWGLMakieExt

import Bonito, WGLMakie
import DataBrowserPlots
using Bonito: App, DOM, Observable, @js_str
using DataBrowserAPI: items, label
using DataBrowserCore: scan, select, subscribe, write!
using DataBrowserCore.CodeRevisions: code_revision
using DataBrowserCore.Workspace: CODE_CHANGED
using DataBrowserPlots: registered_plots
using WGLMakie: Makie

# The style of a page: its content fills the window, and a text sits in the middle. The colours are
# the ones of a window of DataBrowserLive, under a light or a dark appearance of the system.
const STYLE = """
:root { color-scheme: light dark; }
.page { position: fixed; inset: 0; display: grid; grid-template: minmax(0, 1fr) / minmax(0, 1fr);
    place-items: center; background: light-dark(#ffffff, #15161a); color: light-dark(#6a7180, #868c99);
    font: 12px system-ui, sans-serif; }
"""

# What a page does by itself. It tells the host `dark`, whether the system has a dark appearance,
# at the start and at each change. It also sends each key pressed with Alt to the window around
# it, where a client such as DataBrowserLive has its key bindings.
script(dark) = js"""
const scheme = matchMedia('(prefers-color-scheme: dark)')
const tell = () => $(dark).notify(scheme.matches)
scheme.addEventListener('change', tell)
tell()
addEventListener('keydown', event => {
    if (!event.altKey || parent === window) return
    event.preventDefault()
    const { code, key, altKey, ctrlKey, shiftKey, metaKey } = event
    parent.postMessage({ keydown: { code, key, altKey, ctrlKey, shiftKey, metaKey } }, '*')
}, true)
"""

# The Makie theme of a figure under a light or a dark appearance: the background, the text, the
# axes and the grid take the colours of a window of DataBrowserLive. The colours that the series
# take in turn are the same under both.
# TODO: a plot that sets a colour of its own, such as a black line, keeps it under both.
function theme(dark::Bool)
    background, text, dim, line = dark ? ("#15161a", "#dcdfe5", "#868c99", "#2b2e36") : ("#ffffff", "#1b1e24", "#6a7180", "#d9dce2")
    return Makie.Theme(; backgroundcolor=background, textcolor=text, linecolor=text, markercolor=text,
        Axis=(; backgroundcolor=background, xgridcolor=line, ygridcolor=line,
            leftspinecolor=dim, rightspinecolor=dim, bottomspinecolor=dim, topspinecolor=dim,
            xtickcolor=dim, ytickcolor=dim, xminortickcolor=dim, yminortickcolor=dim),
        Legend=(; backgroundcolor=background, framecolor=line))
end

function DataBrowserPlots.serve_plots(workspace; host::AbstractString="127.0.0.1", port::Integer=0)
    server = Bonito.Server(String(host), Int(port))
    ## The open pages, each with the id of its view and the function that builds its figure again
    ## when the code of its plot changed.
    pages = Dict{Bonito.Session,Tuple{String,Function}}()
    pages_lock = ReentrantLock()

    # The content of one open page of the view `id`. Each page builds a figure of its own, so two
    # windows of one view each show the plot.
    function page(session, id, inputs, state)
        ## What the page shows: the figure, or a text while there is none. Bonito replaces the
        ## content of the page when the observable changes.
        shown, dark = Observable{Any}("Loading"), Observable(false)
        ## The ids, the plot label and the appearance of the figure that the page shows; then the
        ## kinds of its items, the plot label and what `fitting` gave for them, or nothing after a
        ## failure.
        drawn, built = nothing, nothing
        drawing = ReentrantLock()
        ## The plot that draws items of `kinds` when the state `plot` holds `chosen`, or nothing
        ## when none fits; then the labels of the plots that fit; then the revision of the code of
        ## that plot.
        function fitting(kinds, chosen)
            plots = length(kinds) == 1 ? registered_plots(workspace.project, only(kinds)) : []
            labels = String[plot.label for plot in plots]
            at = findfirst(plot -> isempty(chosen) || plot.label == chosen, plots)
            at === nothing && return nothing, labels, ""
            return plots[at], labels, code_revision(Any[plots[at].setup, plots[at].draw]).hash
        end
        ## Runs off the main task: in a task of the workspace at each new revision of the items or
        ## of the state `plot`, and when the page tells its appearance. Two calls never draw at
        ## the same time, and each call reads the latest values.
        ## TODO(scale): the items get a new revision at each change of any of them, and the figure
        ## is then built again.
        draw(_=nothing) = @lock drawing try
            ## A page draws from the moment it is connected, when it tells its appearance, until
            ## its window closes.
            isopen(session) || return
            ids = scan(workspace, inputs["items"]; columns=[:id]).table.id
            chosen = scan(workspace, state["plot"]).text
            (ids, chosen, dark[]) == drawn || (shown[] = "Loading")
            ## Waits for the items that are still processing.
            selection = select(workspace, ids)
            kinds = unique(label(typeof(item)) for item in items(selection))
            plot, labels, code = fitting(kinds, chosen)
            ## A client offers these labels as the values of the state `plot`.
            labels == scan(workspace, state["plots"]).values || write!(workspace, state["plots"], labels)
            if plot === nothing
                shown[] = "No plot"
            else
                figure = Makie.with_theme(theme(dark[])) do
                    figure = plot.setup(selection)
                    plot.draw(selection, figure)
                    return figure
                end
                ## The figure takes the size of the element around it, which fills the page.
                shown[] = DOM.div(WGLMakie.WithConfig(figure; resize_to=:parent); style="width:100%;height:100%")
            end
            drawn, built = (ids, chosen, dark[]), (kinds, chosen, labels, code)
        catch error
            @error "Failed to draw the plot view '$id'" exception = (error, catch_backtrace())
            drawn, built = nothing, nothing
            shown[] = sprint(showerror, error)
        end
        ## The latest world, so that the plot can be a function defined after the page opened.
        Bonito.on(_ -> Threads.@spawn(Base.invokelatest(draw)), dark)
        subscriptions = [subscribe(draw, workspace, inputs["items"]), subscribe(draw, workspace, state["plot"])]
        ## After a method definition: draw when the code of the plot changed, when `register_plot!`
        ## added or removed a plot for the items, and after a failure, which new code may end.
        check() = @lock drawing begin
            built !== nothing && Base.tail(fitting(built[1], built[2])) == built[3:4] || draw()
        end
        @lock pages_lock pages[session] = (id, check)
        ## Bonito closes the session of a page about 30 seconds after its window closed, and at
        ## once when the server closes.
        Bonito.on(session.on_close) do _
            foreach(close, subscriptions)
            @lock pages_lock delete!(pages, session)
        end
        Bonito.evaljs(session, script(dark))
        return DOM.div(DOM.style(STYLE), DOM.div(shown; class="page"))
    end

    served = Set{String}()
    following = subscribe(workspace, "views") do _
        views = scan(workspace, "views").table
        plots = [id for (id, kind) in zip(views.id, views.kind) if kind == "plot"]
        ## A view that the workspace no longer has as a plot view loses its address and its open
        ## pages. A plot view that replaces another keeps both.
        for id in setdiff(served, plots)
            delete!(served, id)
            Bonito.delete_route!(server, "/$id")
            foreach(close, [session for (session, shown) in @lock(pages_lock, collect(pages)) if first(shown) == id])
        end
        for (id, inputs, state) in zip(views.id, views.inputs, views.state)
            (id in plots && !(id in served)) || continue
            push!(served, id)
            Bonito.route!(server, "/$id" => App(session -> page(session, id, inputs, state)))
            write!(workspace, state["url"], Bonito.online_url(server, "/$id"))
        end
    end
    ## The workspace wakes this task after each definition of a method, such as an edit of the
    ## project that Revise loads.
    errormonitor(Threads.@spawn while Bonito.HTTPServer.isrunning(server)
        @lock CODE_CHANGED wait(CODE_CHANGED)
        for (id, check) in @lock(pages_lock, collect(values(pages)))
            try
                ## The latest world, so that the check sees the new code.
                Base.invokelatest(check)
            catch error
                @error "Failed to check the code of the plot view '$id'" exception = (error, catch_backtrace())
            end
        end
    end)
    ## `close` on the server closes the open pages. Here end the subscription to the views and
    ## the task above.
    errormonitor(Threads.@spawn begin
        wait(server)
        close(following)
        @lock CODE_CHANGED notify(CODE_CHANGED)
    end)
    return server
end

end
