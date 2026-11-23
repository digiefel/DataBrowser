# The first renderer of the plot view: each `PlotView` of a workspace gets a web page, served by
# Bonito, that holds its figure as a WGLMakie canvas. A client shows the page at the address in the
# state `url` of the view.
module DataBrowserPlotsWGLMakieExt

import Bonito, WGLMakie
import DataBrowserPlots
using Bonito: App, DOM, Observable, @js_str
using DataBrowserCore: select, subscribe, write!
using DataBrowserCore.CodeRevisions: code_revision
using DataBrowserCore.Workspace: CODE_CHANGED, label, processed, revision
using DataBrowserPlots: fitting

# The style of a page: its content fills the window, and a text sits in the middle. The line of
# the failed items sits in the lower left corner, over the figure, and its list opens above it.
# TODO: the look of a figure belongs to Grafico: its defaults, the project and each user set it.
# The page draws a figure as the code of its plot and the Makie theme in use give it.
const STYLE = """
.page { position: fixed; inset: 0; display: grid; grid-template: minmax(0, 1fr) / minmax(0, 1fr);
    place-items: center; background: #ffffff; color: #6a7180; font: 12px system-ui, sans-serif; }
.failed { position: fixed; left: 8px; bottom: 6px; max-width: 90%; max-height: 60%; overflow: auto;
    padding: 2px 6px; border-radius: 4px; background: #ffffffe6; color: #b3261e; }
.failed summary { cursor: pointer; }
.failed ul { margin: 4px 0; padding-left: 16px; color: #3c4150; }
"""

# What a page does by itself. It tells the host that it is connected, through `connected`. It also
# sends each key pressed with Alt to the window around it, where a client such as DataBrowserLive
# has its key bindings.
script(connected) = js"""
$(connected).notify(true)
addEventListener('keydown', event => {
    if (!event.altKey || parent === window) return
    event.preventDefault()
    const { code, key, altKey, ctrlKey, shiftKey, metaKey } = event
    parent.postMessage({ keydown: { code, key, altKey, ctrlKey, shiftKey, metaKey } }, '*')
}, true)
"""

function DataBrowserPlots.serve_plots(workspace; host::AbstractString="127.0.0.1", port::Integer=0)
    server = Bonito.Server(String(host), Int(port))
    ## The open pages, each with the id of its view and the function that wakes its task, which
    ## draws the figure again when the code of its plot changed.
    pages = Dict{Bonito.Session,Tuple{String,Function}}()
    pages_lock = ReentrantLock()

    # The content of one open page of the view `id`. Each page builds a figure of its own, so two
    # windows of one view each show the plot.
    function page(session, id, inputs, state)
        ## What the page shows: the figure, or a text while there is none. Bonito replaces the
        ## content of the page when the observable changes.
        shown, connected = Observable{Any}("Loading"), Observable(false)
        ## What the figure on the page was drawn from: the ids of its items, the revision of
        ## their results, the label and the code of its plot. `nothing` when the page shows no
        ## figure of these.
        drawn = nothing
        ## The last answer of `fitting`, which the next one starts from.
        found = nothing
        ## Wakes the task of the page: at each new revision of the items or of the state `plot`,
        ## when the page connects, after a change of code, and when the page closes.
        wake, closed = Base.Event(true), Ref(false)
        function draw()
            ids = read(workspace, inputs["items"]; columns=[:id]).table.id
            chosen = read(workspace, state["plot"]).text
            found = fitting(workspace, ids, chosen, found)
            ## A client offers these labels as the values of the state `plot`.
            found.labels == read(workspace, state["plots"]).values || write!(workspace, state["plots"], found.labels)
            ## The workspace computes the items ahead of its other work, and the input gets a
            ## new revision as each one is ready or fails.
            isempty(found.asking) || processed(workspace, found.asking)
            if !isempty(found.waiting)
                drawn = nothing
                return isequal(shown[], "Loading") || (shown[] = "Loading")
            end
            failed = isempty(found.failed) ? nothing : failures(found.failed)
            if found.plot === nothing || isempty(found.drawn)
                drawn = nothing
                return shown[] = DOM.div(found.plot === nothing ? "No plot" : "", failed)
            end
            key = (found.drawn, revision(workspace, found.drawn), found.plot.label, code_revision(Any[found.plot.setup, found.plot.draw]).hash)
            key == drawn && return
            drawn === nothing && (shown[] = "Loading")
            figure = try
                selection = select(workspace, found.drawn)
                figure = found.plot.setup(selection)
                found.plot.draw(selection, figure)
                figure
            catch error
                @error "The plot '$(found.plot.label)' of the plot view '$id' failed" exception = (error, catch_backtrace())
                drawn = nothing
                return shown[] = DOM.div("Plot failed: ", first(split(sprint(showerror, error), '\n')), failed)
            end
            ## The figure takes the size of the element around it, which fills the page.
            shown[] = DOM.div(DOM.div(WGLMakie.WithConfig(figure; resize_to=:parent); style="width:100%;height:100%"), failed;
                style="width:100%;height:100%")
            drawn = key
        end
        ## The items that failed, as a line that a person opens to see each item with the first
        ## line of its error, which `read` gives as the data of the item.
        function failures(ids)
            message(x) = first(split(read(workspace, inputs["items"]; path=[x]).message, '\n'))
            listed = [DOM.li(DOM.b(label(workspace, x)), ": ", message(x)) for x in first(ids, 100)]
            length(ids) > 100 && push!(listed, DOM.li("and $(length(ids) - 100) more"))
            return DOM.details(DOM.summary("$(length(ids)) failed"), DOM.ul(listed...); class="failed")
        end
        ## The task of the page draws on a default thread, where the code of the plot and the
        ## reads of the data delay no client. It draws again each time it is woken, with the
        ## latest values, from the moment the page is connected until its window closes.
        errormonitor(Threads.@spawn while true
            wait(wake)
            closed[] && break
            connected[] || continue
            try
                ## The latest world, so that the plot can be a function defined after the page opened.
                Base.invokelatest(draw)
            catch error
                @error "Failed to draw the plot view '$id'" exception = (error, catch_backtrace())
                drawn = nothing
                shown[] = "Plot failed"
            end
        end)
        Bonito.on(_ -> notify(wake), connected)
        subscriptions = [subscribe(_ -> notify(wake), workspace, inputs["items"]), subscribe(_ -> notify(wake), workspace, state["plot"])]
        @lock pages_lock pages[session] = (id, () -> notify(wake))
        ## Bonito closes the session of a page about 30 seconds after its window closed, and at
        ## once when the server closes.
        Bonito.on(session.on_close) do _
            foreach(close, subscriptions)
            @lock pages_lock delete!(pages, session)
            closed[] = true
            notify(wake)
        end
        Bonito.evaljs(session, script(connected))
        return DOM.div(DOM.style(STYLE), DOM.div(shown; class="page"))
    end

    served = Set{String}()
    following = subscribe(workspace, "views") do _
        views = read(workspace, "views").table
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
    ## project that Revise loads. Each page then finds its plot again, and draws when the plot
    ## or its code is another one.
    errormonitor(Threads.@spawn while Bonito.HTTPServer.isrunning(server)
        @lock CODE_CHANGED wait(CODE_CHANGED)
        foreach(((_, woken),) -> woken(), @lock(pages_lock, collect(values(pages))))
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
