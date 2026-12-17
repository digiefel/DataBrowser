# The plot windows of the clients: each window of a client that shows a `MakieView` or a `GraficoView`
# has a figure of its own here, and the client draws it with the viewer of WgpuMakie. A window has five addresses, under
# `plot/` and the id of the window:
#
#     plot/<id>/status    ──▶ `loading`, `no plot`, `failed` or `drawn`; `absent` without `plot.open`
#     plot/<id>/output    ──▶ the messages that draw the figure, by their number
#     plot/<id>/confirmed ◀── the number of messages that the client has applied
#     plot/<id>/input     ◀── a message of the viewer, such as the axis limits after a zoom
#     plot/<id>/size      ◀── the size of the window
#
# The requests `plot.open` and `plot.close` open and close a window. A window of a `GraficoView` that
# has no plot yet draws an empty one, with the plot editor open, for the user to build. The first
# edit writes the code to a new file, such as `plots/grafico1.jl`, which the state `file` names.
#
# Each message builds on those before it, so the client applies all of them, in order. The host
# keeps a message until the client confirms it. A new figure starts with messages that draw all of
# it, and the host then drops the messages of the figure before it.
# While the client has messages to confirm, WgpuMakie combines the changes of the figure into one
# update, and sends it after the client confirmed them all.
# TODO: the figure of a client that leaves without `plot.close` stays in memory.
module DataBrowserPlotsWgpuMakieExt

import DataBrowserCore, DataBrowserPlots, WgpuMakie
using DataBrowserCore: subscribe, write!
using DataBrowserCore.CodeRevisions: code_revision
using DataBrowserCore.Workspace: CODE_CHANGED, current_view, label, processed, revision, shows!
using DataBrowserPlots: GraficoView, MakieView, fitting, reads_items, plot_code, plot_of_code, unused_plot_file
using DataBrowserPlots.Grafico: Graphic, PlotLine, takes_input, graphic, mapping
using WgpuMakie: Makie

# The place of `axis` in the grid of its figure, the key of the state `limits` of a view:
# `"1,2"` for `fig[1, 2]`, and `"1,1/2,1"` for the place `[2, 1]` of a layout at `fig[1, 1]`.
function place(axis::Makie.Axis)
    places = String[]
    content = Makie.GridLayoutBase.gridcontent(axis)
    while content !== nothing
        pushfirst!(places, "$(first(content.span.rows)),$(first(content.span.cols))")
        content = content.parent === nothing ? nothing : Makie.GridLayoutBase.gridcontent(content.parent)
    end
    return join(places, "/")
end

mutable struct PlotWindow
    # In logical pixels. The client alone knows the pixels of its screen.
    size::Tuple{Int,Int}
    # The messages that the client has not confirmed, and the number of messages before them.
    const messages::Vector{Vector{UInt8}}
    dropped::Int
    # The number of messages before those of the current figure.
    start::Int
    # `failed` holds the label and the error of the items that failed, 100 at most, and `failures` counts them all.
    status::@NamedTuple{state::String, message::String, failed::Vector{Tuple{String,String}}, failures::Int}
    # Wakes the task of the window, which alone builds, resizes and closes its figure.
    const wake::Base.Event
    @atomic closed::Bool
    screen::Union{Nothing,WgpuMakie.Screen}
    subscriptions::Vector{Any}
end
total(window::PlotWindow) = window.dropped + length(window.messages)

# The windows of one server, and the functions that follow their addresses.
struct PlotWindows
    workspace::Any
    lock::ReentrantLock
    windows::Dict{String,PlotWindow}
    watchers::Dict{String,Vector{Any}}
    # The revision of each status and size; the revision of an output is the number of its messages.
    revisions::Dict{String,Int}
    closed::Threads.Atomic{Bool}
end

function DataBrowserPlots.plot_windows(workspace)
    windows = PlotWindows(workspace, ReentrantLock(), Dict{String,PlotWindow}(), Dict{String,Vector{Any}}(), Dict{String,Int}(), Threads.Atomic{Bool}(false))
    ## The workspace wakes this task after each definition of a method, such as an edit of the
    ## project that Revise loads. Each window then draws again when its plot or its code is another one.
    errormonitor(Threads.@spawn while !windows.closed[]
        @lock CODE_CHANGED wait(CODE_CHANGED)
        foreach(window -> notify(window.wake), @lock(windows.lock, collect(values(windows.windows))))
    end)
    return windows
end

# `plot/<id>/<what>` as the id and what; `plot/<id>` has no what.
function parts(address::AbstractString)
    words = split(address, '/')
    return String(words[2]), length(words) > 2 ? String(words[3]) : ""
end

function current(windows::PlotWindows, address::AbstractString)::Int
    id, what = parts(address)
    return @lock windows.lock what == "output" && haskey(windows.windows, id) ? total(windows.windows[id]) : get(windows.revisions, address, 0)
end

# Tell the watchers of `address` its revision; with `bump`, a status or a size has a new revision first.
function changed(windows::PlotWindows, address::AbstractString; bump=false)
    watchers = @lock windows.lock begin
        bump && (windows.revisions[address] = get(windows.revisions, address, 0) + 1)
        copy(get(windows.watchers, address, []))
    end
    number = current(windows, address)
    foreach(watcher -> watcher(number), watchers)
end

struct PlotWatch
    windows::PlotWindows
    address::String
    f::Any
end
Base.close(watch::PlotWatch) = @lock watch.windows.lock filter!(!=(watch.f), get(watch.windows.watchers, watch.address, []))

function DataBrowserCore.subscribe(f, windows::PlotWindows, address::AbstractString)::PlotWatch
    @lock windows.lock push!(get!(Vector{Any}, windows.watchers, address), f)
    f(current(windows, address))
    return PlotWatch(windows, address, f)
end

function Base.read(windows::PlotWindows, address::AbstractString; range=nothing, _...)
    id, what = parts(address)
    field(name, kind, value) = (; name, kind, summary=string(typeof(value)), value)
    @lock windows.lock begin
        window = get(windows.windows, id, nothing)
        window === nothing && what != "status" && error("No plot window '$id': open it with the request `plot.open`")
        if what == "status"
            status = window === nothing ? (; state="absent", message="", failed=Tuple{String,String}[], failures=0) : window.status
            fields = [field("state", "text", status.state), field("message", "text", status.message),
                field("failed", "array", status.failed), field("failures", "scalar", status.failures)]
        elseif what == "size"
            fields = [field("width", "scalar", window.size[1]), field("height", "scalar", window.size[2])]
        elseif what == "output"
            ## A range counts messages from 1, as a read request gives it. A client that has none of
            ## the messages of the current figure gets them from `start`, for a new viewer.
            count = total(window)
            first = clamp(range === nothing ? window.dropped : Base.first(range) - 1, window.dropped, count)
            last = clamp(range === nothing ? count : Base.last(range), first, count)
            messages = window.messages[first-window.dropped+1:last-window.dropped]
            return (; kind="messages", revision=count, working=false, messages, range=first+1:last, total=count, start=window.start)
        else
            error("A plot window has no address '$address' to read")
        end
        return (; kind="structure", revision=get(windows.revisions, address, 0), working=false, total=length(fields), fields)
    end
end

function DataBrowserCore.write!(windows::PlotWindows, address::AbstractString, value)
    id, what = parts(address)
    window = @lock windows.lock get(windows.windows, id, nothing)
    window === nothing && error("No plot window '$id': open it with the request `plot.open`")
    if what == "confirmed"
        @lock windows.lock begin
            confirmed = clamp(Int(value) - window.dropped, 0, length(window.messages))
            deleteat!(window.messages, 1:confirmed)
            window.dropped += confirmed
        end
        confirm!(windows, window)
    elseif what == "input"
        ## A message of a viewer whose figure was closed has nothing to change.
        screen = window.screen
        screen === nothing || WgpuMakie.receive!(screen, Vector{UInt8}(value))
    elseif what == "size"
        @lock windows.lock window.size = size_of(value)
        changed(windows, address; bump=true)
        notify(window.wake)
    else
        error("A plot window has no address '$address' to write")
    end
    return nothing
end

# Tell the figure of `window` how many of its messages the client has confirmed.
function confirm!(windows::PlotWindows, window::PlotWindow)
    screen, count = @lock windows.lock window.screen, window.dropped - window.start
    screen === nothing || WgpuMakie.confirm!(screen, count)
end

# The size that a client gives, in logical pixels.
size_of(value) = (max(1, Int(value["width"])), max(1, Int(value["height"])))

function DataBrowserCore.request(windows::PlotWindows, address::AbstractString, name::AbstractString, arguments)
    id, _ = parts(address)
    if name == "plot.open"
        open!(windows, id, arguments["view"], size_of(arguments))
    elseif name == "plot.close"
        close!(windows, id)
    else
        error("A plot window has no request '$name'")
    end
    return nothing
end

# The plot of a `GraficoView` that has none yet: it maps nothing and has no lines, and draws the
# items of its view once the user maps their paths in the plot editor, such as `:data.V`. `@plot mapping() begin end` would not do: with
# an empty block, `@plot` draws the header as a line, and `mapping()` alone fails to draw.
new_plot() = Graphic(PlotLine[]; header=mapping())

# What the two plot views draw, by the type of the view. A window takes the view with its current
# states at each draw.

# The file whose code makes the plot of `view`, or `""`.
plot_file(::MakieView) = ""
plot_file(view::GraficoView) = view.file

# The plot that `view` draws, given the plot of its file, or `nothing`: the label of a registered
# plot for a `MakieView`. A `GraficoView` draws the plot of its file, or else the plot that a script
# gave it, or else `blank`, an empty plot for the user to build in the plot editor.
chosen_plot(view::MakieView, from_file, blank) = view.plot
chosen_plot(view::GraficoView, from_file, blank) = something(from_file, view.plot, blank)

# Give the view `x` the `labels` of the plots that fit its items: a `MakieView` keeps them in its
# state `plots`, which a client offers as the values of its state `plot`.
offer!(workspace, x, view::MakieView, labels) = view.plots == labels || write!(workspace, "view/$x/state/plots", labels)
offer!(workspace, x, ::GraficoView, labels) = nothing

# The states of `view` whose change draws its window again. A state that holds nothing has no address.
redrawn_by(::MakieView) = (:plot,)
redrawn_by(view::GraficoView) = view.plot === nothing ? (:file,) : (:plot, :file)

# Show the view `x`, a `MakieView` or a `GraficoView`, in the window `id`. A window that is open
# starts again with a new figure.
# TODO(docs/plans/views.md, section 6.1): the view should make its own figure, at addresses of its
# own. Until then, a client opens a plot window with the id of a view, and the window finds the view
# in the workspace by that id.
function open!(windows::PlotWindows, id::String, x::AbstractString, size::Tuple{Int,Int})
    workspace = windows.workspace
    views = workspace.views
    ## The view with its latest states.
    latest() = @lock views.lock current_view(views, x)
    first_view = @lock views.lock haskey(views.views, x) ? latest() : nothing
    first_view isa Union{MakieView,GraficoView} || error("The workspace has no MakieView or GraficoView '$x'")
    items = "view/$x/input/items"
    blank = new_plot()

    ## The numbers of the messages go on from those of the window before, so that a late
    ## confirmation of its messages drops none of the new ones.
    before = close!(windows, id)
    window = PlotWindow(size, Vector{UInt8}[], before, before,
        (; state="loading", message="", failed=Tuple{String,String}[], failures=0), Base.Event(true), false, nothing, [])
    @lock windows.lock windows.windows[id] = window
    foreach(what -> changed(windows, "plot/$id/$what"; bump=what != "output"), ("status", "size", "output"))

    function status!(state; message="", failed=String[])
        explain(item) = (label(workspace, item), String(first(split(read(workspace, items; path=[item]).message, '\n'))))
        status = (; state, message, failed=Tuple{String,String}[explain(x) for x in first(failed, 100)], failures=length(failed))
        status == window.status && return
        @lock windows.lock window.status = status
        (@atomic window.closed) || changed(windows, "plot/$id/status"; bump=true)
    end

    # Close the figure of the window, and drop its messages.
    function clear!()
        screen = @lock windows.lock begin
            screen, window.screen = window.screen, nothing
            window.start = window.dropped = total(window)
            empty!(window.messages)
            screen
        end
        screen === nothing || close(screen)
    end

    ## What the figure was drawn from: the ids of its items, the revision of their results, its
    ## plot, by label for a registered one, and the code of the plot. `nothing` when there is no
    ## figure of these.
    drawn = nothing
    ## The plot that the last edit in the plot editor drew in the figure.
    edited = nothing
    ## Whether the plot editor is open. It stays open in the next figure, such as for other items,
    ## and opens by itself on a plot that has no lines yet.
    editing = false
    ## The last answer of `fitting`, which the next one starts from, and the size of the figure.
    found, shown = nothing, size
    ## The file of the plot, its code and the plot that the code made, so that the code runs again
    ## only when it changes.
    loaded = ("", "", nothing)
    ## The file that wakes the window when it changes, such as after an edit in a text editor, and
    ## the subscription to its address.
    followed, following = "", nothing
    function follow(file::String)
        file == followed && return
        following === nothing || close(following)
        followed, following = file, isempty(file) ? nothing : subscribe(_ -> notify(window.wake), workspace, "file/$file")
    end
    function draw()
        view = latest()
        file = plot_file(view)
        follow(file)
        ## The code of the file runs again only when it changes.
        code = isempty(file) ? "" : read(workspace, "file/$file").text
        (file, code) == loaded[1:2] || (loaded = (file, code, isempty(file) ? nothing : plot_of_code(code, file)))
        chosen = chosen_plot(view, loaded[3], blank)
        ## A plot with data of its own draws without items.
        has_data = chosen isa Graphic && !reads_items(chosen)
        ids = has_data ? String[] : read(workspace, items; columns=[:id]).table.id
        found = fitting(workspace, ids, chosen, found)
        ## The data of the items of the plot stays in the cache while the window shows them.
        shows!(workspace, "plot/$id", found.plot === nothing ? String[] : [found.drawn; found.waiting])
        offer!(workspace, x, view, found.labels)
        isempty(found.asking) || processed(workspace, found.asking)
        ## A plot made by `@plot` that reads nothing yet draws even without items, so that the
        ## user can start it in the plot editor.
        empty = chosen isa Graphic && !takes_input(chosen)
        if !isempty(found.waiting) || found.plot === nothing || (isempty(found.drawn) && !has_data && !empty)
            drawn = nothing
            clear!()
            return isempty(found.waiting) ? status!("no plot"; found.failed) : status!("loading")
        end
        plot, roots = found.plot isa Graphic ? (found.plot, Any[found.plot]) : (found.plot.label, Any[found.plot.setup, found.plot.draw])
        key = (found.drawn, revision(workspace, found.drawn), plot, code_revision(roots).hash)
        ## An edit in the plot editor drew the plot of the state `plot` in the figure already.
        if drawn !== nothing && key[1:2] == drawn[1:2] && edited === chosen
            drawn = key
        end
        if key == drawn
            if window.size != shown
                shown = window.size
                @lock WgpuMakie.FIGURE_LOCK WgpuMakie.Makie.resize!(window.screen.scene, shown...)
            end
            return status!("drawn"; found.failed)
        end
        drawn === nothing && status!("loading")
        figure = try
            @lock WgpuMakie.FIGURE_LOCK DataBrowserPlots.Grafico.figure(found.plot, workspace, found.drawn)
        catch error
            @error "Failed to draw the view '$x' in the plot window '$id'" exception = (error, catch_backtrace())
            drawn = nothing
            clear!()
            return status!("failed"; message=String(first(split(sprint(showerror, error), '\n'))), found.failed)
        end
        clear!()
        start, shown = window.start, window.size
        screen = WgpuMakie.display_in_client(figure; size=shown) do bytes
            ## A figure that was replaced sends nothing more.
            added = @lock windows.lock window.start == start && !(@atomic window.closed) && (push!(window.messages, bytes); true)
            added && changed(windows, "plot/$id/output")
        end
        ## The state `limits` gives each axis the limits of its last zoom or pan in the viewer, and
        ## each zoom, pan or reset in the viewer changes the state.
        ## TODO: a write of `limits` from elsewhere shows only in the next figure.
        @lock WgpuMakie.FIGURE_LOCK begin
            limits = view.limits
            for axis in figure.content
                axis isa Makie.Axis && haskey(limits, place(axis)) || continue
                x0, y0, x1, y1 = limits[place(axis)]
                axis.targetlimits[] = Makie.Rect2d(x0, y0, x1 - x0, y1 - y0)
            end
        end
        Makie.on(screen.axislimits) do (; axis, limits)
            saved = copy(latest().limits)
            limits === nothing ? delete!(saved, place(axis)) : (saved[place(axis)] = limits)
            write!(workspace, "view/$x/state/limits", saved)
        end
        ## An edit in the plot editor draws a new plot in the figure, and the view keeps its code in
        ## the file of the state `file`, so that a new figure, such as for other items, draws it too.
        ## A plot without a file, such as one that a script gave, gets a new file at its first edit.
        source = graphic(figure)
        (editing || chosen isa Graphic && isempty(chosen.lines)) && WgpuMakie.set_editor!(screen, true)
        Makie.on(visible -> editing = visible, screen.editor_visible)
        if source !== nothing
            edited = source[]
            Makie.on(source) do plot
                edited = plot
                saved = plot_file(latest())
                file = isempty(saved) ? unused_plot_file(workspace, x) : saved
                ## The window reads the file again after the write, and finds the plot of the edit.
                code = plot_code(plot)
                loaded = (file, code, plot)
                write!(workspace, "file/$file", code)
                isempty(saved) && write!(workspace, "view/$x/state/file", file)
            end
        end
        @lock windows.lock window.screen = screen
        ## The client can have confirmed messages before the window had its screen.
        confirm!(windows, window)
        drawn = key
        status!("drawn"; found.failed)
    end

    ## The task draws on a default thread, so that the code of the plot does not hold up the
    ## messages of the clients. The windows make and change their figures one at a time, so a plot
    ## that takes long to make delays the updates of the others. The task draws
    ## again each time it is woken, with the latest values, until the window closes.
    errormonitor(Threads.@spawn begin
        while true
            wait(window.wake)
            (@atomic window.closed) && break
            try
                ## The latest world, so that the plot can be a function defined after the window opened.
                Base.invokelatest(draw)
            catch error
                @error "Failed to draw the plot window '$id'" exception = (error, catch_backtrace())
                drawn = nothing
                clear!()
                status!("failed"; message=String(first(split(sprint(showerror, error), '\n'))))
            end
        end
        clear!()
        following === nothing || close(following)
        ## A window opened again under the same id shows its own items.
        @lock(windows.lock, haskey(windows.windows, id)) || shows!(workspace, "plot/$id", String[])
    end)
    woken = [subscribe(_ -> notify(window.wake), workspace, address) for address in (items, ("view/$x/state/$name" for name in redrawn_by(first_view))...)]
    ## The window can close before it has its subscriptions.
    closed = @lock windows.lock (append!(window.subscriptions, woken); @atomic window.closed)
    closed && foreach(close, woken)
    return nothing
end

# Close the window `id`, if it is open, and give the number of messages that it had. Its task then
# closes its figure.
function close!(windows::PlotWindows, id::String)::Int
    window = @lock windows.lock pop!(windows.windows, id, nothing)
    window === nothing && return 0
    subscriptions, count = @lock windows.lock begin
        @atomic window.closed = true
        copy(window.subscriptions), total(window)
    end
    foreach(close, subscriptions)
    notify(window.wake)
    changed(windows, "plot/$id/status"; bump=true)
    return count
end

# Close every window, as the server closes, and end the task that follows the code.
function Base.close(windows::PlotWindows)
    windows.closed[] = true
    foreach(id -> close!(windows, id), @lock(windows.lock, collect(keys(windows.windows))))
    @lock CODE_CHANGED notify(CODE_CHANGED)
    return nothing
end

end
