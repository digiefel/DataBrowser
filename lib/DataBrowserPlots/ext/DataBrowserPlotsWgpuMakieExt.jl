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
# TODO: the addresses `plot/<id>` are a workaround. A client reads what a view shows at
# `view/<id>/output`, as docs/plans/views.md section 6.1 plans for the plot views; a window then
# needs no addresses of its own, and finds no view by its id.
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

import DataBrowserAPI, DataBrowserCore, DataBrowserPlots, WgpuMakie
using DataBrowserCore: subscribe, views, write!
using DataBrowserCore.CodeRevisions: code_revision
using DataBrowserCore.Workspace: CODE_CHANGED, current_view, label, revision, shows!
using DataBrowserPlots: MakieView, GraficoView, faithful_code, unused_plot_file
using DataBrowserPlots.Grafico: graphic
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
    # The id of the window, and the id of the view that it shows.
    const id::String
    const view::String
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

    # The fields below belong to the task of the window, and to `own!`, which holds `owning`.
    # The stamp of the view, as `stamp` gives it, when the window last read the view.
    read_at::Union{Nothing,Tuple{Int,UInt,String}}
    const owning::ReentrantLock
    # The plot of the figure, an `ItemPlot` or a plot made by `@plot`.
    plot::Any
    # Whether the plot editor is open. The next figure, such as for other items, keeps it as the
    # user left it. It opens by itself once for each plot that has no lines yet, such as a new
    # one: `opened_for` is the last plot that it opened for.
    editing::Bool
    opened_for::Any
    # The size of the figure, which follows `size`.
    shown::Tuple{Int,Int}
    # The file of the plot, which wakes the window when it changes, such as after an edit in a
    # text editor, and the subscription to its address.
    followed::String
    following::Any
end
function PlotWindow(id::String, view::String, size::Tuple{Int,Int}, before::Int)
    loading = (; state="loading", message="", failed=Tuple{String,String}[], failures=0)
    return PlotWindow(id, view, size, Vector{UInt8}[], before, before, loading, Base.Event(true), false, nothing, [],
        nothing, ReentrantLock(), nothing, false, nothing, size, "", nothing)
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

# Show the view `view`, a `MakieView` or a `GraficoView`, in the window `id`: the figure of what
# `output` gives for it. A window that is open starts again with a new figure.
function open!(windows::PlotWindows, id::String, view::AbstractString, size::Tuple{Int,Int})
    workspace = windows.workspace
    haskey(views(workspace), view) || error("The workspace has no view '$view'")
    shows_figures(current_view(workspace, view), view)

    ## The numbers of the messages go on from those of the window before, so that a late
    ## confirmation of its messages drops none of the new ones.
    window = PlotWindow(id, String(view), size, close!(windows, id))
    @lock windows.lock windows.windows[id] = window
    foreach(what -> changed(windows, "plot/$id/$what"; bump=what != "output"), ("status", "size", "output"))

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
                Base.invokelatest(draw!, windows, window)
            catch error
                @error "Failed to draw the plot window '$id'" exception = (error, catch_backtrace())
                window.read_at = nothing
                clear!(windows, window)
                status!(windows, window, "failed"; message=first_line(error))
            end
        end
        clear!(windows, window)
        window.following === nothing || close(window.following)
        ## A window opened again under the same id shows its own items.
        @lock(windows.lock, haskey(windows.windows, id)) || shows!(workspace, "plot/$id", String[])
    end)
    ## The window reads the view again when its output changes: its items or one of its states.
    woken = [subscribe(_ -> notify(window.wake), workspace, "view/$view/output")]
    ## The window can close before it has its subscriptions.
    closed = @lock windows.lock (append!(window.subscriptions, woken); @atomic window.closed)
    closed && foreach(close, woken)
    return nothing
end

# A plot window shows the figure of a `MakieView` or a `GraficoView`.
shows_figures(::Union{MakieView,GraficoView}, view::AbstractString) = nothing
shows_figures(declared, view::AbstractString) =
    error("The view '$view' is a $(nameof(typeof(declared))), and a plot window shows a MakieView or a GraficoView")

first_line(error) = String(first(split(sprint(showerror, error), '\n')))

# Give the window a new status, and tell the watchers of `plot/<id>/status`. `failed` holds the ids
# of the items that failed.
function status!(windows::PlotWindows, window::PlotWindow, state::String; message="", failed=String[])
    workspace = windows.workspace
    explain(x) = (label(workspace, x), String(first(split(read(workspace, "view/$(window.view)/input/items"; path=[x]).message, '\n'))))
    status = (; state, message, failed=Tuple{String,String}[explain(x) for x in first(failed, 100)], failures=length(failed))
    status == window.status && return
    @lock windows.lock window.status = status
    (@atomic window.closed) || changed(windows, "plot/$(window.id)/status"; bump=true)
end

# Close the figure of the window, and drop its messages.
function clear!(windows::PlotWindows, window::PlotWindow)
    screen = @lock windows.lock begin
        screen, window.screen = window.screen, nothing
        window.start = window.dropped = total(window)
        empty!(window.messages)
        screen
    end
    screen === nothing || close(screen)
end

# The revision of the output of the view, the file of its plot and the code of its plot. The
# window reads the view again when one of them is another than at its last read. The text of the
# file stands for its revision, which follows a write only once the folder monitor has seen it. The
# code of the plot is that of the functions it calls, so a new method elsewhere, such as in the
# plot editor, changes nothing.
function stamp(workspace, window::PlotWindow)::Tuple{Int,UInt,String}
    file = window.followed
    return (revision(workspace, "view/$(window.view)/output"), isempty(file) ? UInt(0) : hash(read(workspace, "file/$file").text),
        window.plot === nothing ? "" : code_revision(Any[window.plot]).hash)
end

# Make a change to the view or to the file of its plot, which the figure shows already, so that
# the window does not read the view again for it. An edit in the plot editor makes its change on
# another task than the one that draws, so `owning` keeps `draw!` from comparing the stamps
# between the change and the new `read_at`.
# TODO: a change from elsewhere at the same moment waits for the next one.
function own!(change, workspace, window::PlotWindow)
    @lock window.owning begin
        before = stamp(workspace, window)
        change()
        window.read_at == before && (window.read_at = stamp(workspace, window))
    end
end

# Follow `file`, the file of the plot, or none when it is empty.
function follow!(workspace, window::PlotWindow, file::String)
    file == window.followed && return
    window.following === nothing || close(window.following)
    window.followed = file
    window.following = isempty(file) ? nothing : subscribe(_ -> notify(window.wake), workspace, "file/$file")
end

# Read the view again and draw a new figure, if the view, the file of its plot or the code of its
# plot changed since the last read. Otherwise, the figure takes the size of the window.
function draw!(windows::PlotWindows, window::PlotWindow)
    workspace, view, id = windows.workspace, window.view, window.id
    @lock(window.owning, stamp(workspace, window) == window.read_at) && return resize_figure!(window)
    at = stamp(workspace, window)
    ## Each window makes a figure of its own, laid out for its size, which the viewer then
    ## zooms and the plot editor changes. So the window calls `output` of the view itself, with
    ## the current states, and leaves alone the output that the workspace keeps for scripts at
    ## `view/<id>/output`: that output is one figure for every reader, and kept unchanged.
    local viewed
    found = try
        viewed = current_view(workspace, view)
        @lock WgpuMakie.FIGURE_LOCK DataBrowserAPI.output(workspace, viewed)
    catch error
        @error "Failed to draw the view '$view' in the plot window '$id'" exception = (error, catch_backtrace())
        window.read_at = at
        clear!(windows, window)
        return status!(windows, window, "failed"; message=first_line(error))
    end
    window.plot = found.plot
    follow!(workspace, window, isempty(found.files) ? "" : only(found.files))
    window.read_at = (at[1], stamp(workspace, window)[2:3]...)
    ## The data of the items of the plot stays in the cache while the window shows them.
    shows!(workspace, "plot/$id", [found.drawn; found.waiting])
    offer!(workspace, window, viewed, found.labels)
    clear!(windows, window)
    found.figure === nothing && return status!(windows, window, isempty(found.waiting) ? "no plot" : "loading"; found.failed)
    screen = display!(windows, window, found.figure)
    restore_limits!(workspace, window, found.figure)
    attach_editor!(workspace, window, screen, found)
    @lock windows.lock window.screen = screen
    ## The client can have confirmed messages before the window had its screen.
    confirm!(windows, window)
    status!(windows, window, "drawn"; found.failed)
end

function resize_figure!(window::PlotWindow)
    (window.screen === nothing || window.size == window.shown) && return
    window.shown = window.size
    @lock WgpuMakie.FIGURE_LOCK Makie.resize!(window.screen.scene, window.shown...)
    return nothing
end

# Show `figure` in the window: WgpuMakie gives the messages that draw it, which the window keeps for
# the client.
function display!(windows::PlotWindows, window::PlotWindow, figure)::WgpuMakie.Screen
    start = window.start
    window.shown = window.size
    return WgpuMakie.display_in_client(figure; size=window.shown) do bytes
        ## A figure that was replaced sends nothing more.
        added = @lock windows.lock window.start == start && !(@atomic window.closed) && (push!(window.messages, bytes); true)
        added && changed(windows, "plot/$(window.id)/output")
    end
end

# The state `limits` gives each axis the limits of its last zoom or pan, and each zoom, pan or reset
# changes the state. Makie zooms and pans the axes, so the state follows the limits that Makie aims
# for, `targetlimits`; a reset brings back the limits that Makie computed from the data, and removes
# the axis from the state.
# TODO: a write of `limits` from elsewhere shows only in the next figure.
function restore_limits!(workspace, window::PlotWindow, figure)
    address = "view/$(window.view)/state/limits"
    @lock WgpuMakie.FIGURE_LOCK begin
        limits = current_view(workspace, window.view).limits
        for axis in figure.content
            axis isa Makie.Axis || continue
            automatic = axis.targetlimits[]
            if haskey(limits, place(axis))
                x0, y0, x1, y1 = limits[place(axis)]
                axis.targetlimits[] = Makie.Rect2d(x0, y0, x1 - x0, y1 - y0)
            end
            Makie.on(axis.targetlimits) do target
                saved = copy(current_view(workspace, window.view).limits)
                if isapprox(target, automatic)
                    delete!(saved, place(axis))
                else
                    (x0, y0), (x1, y1) = minimum(target), maximum(target)
                    saved[place(axis)] = [x0, y0, x1, y1]
                end
                own!(() -> write!(workspace, address, saved), workspace, window)
            end
        end
    end
end

# An edit in the plot editor draws a new plot in the figure, and the view keeps its code in the file
# of its state `file`, so that a new figure, such as for other items, draws it too. A view without a
# file, such as one that a script gave a plot, gets a new file at its first edit. Only the figure of
# a plot made by `@plot` has an editor.
function attach_editor!(workspace, window::PlotWindow, screen::WgpuMakie.Screen, found)
    view = window.view
    source = graphic(found.figure)
    if source !== nothing && isempty(source[].lines) && found.plot !== window.opened_for
        window.editing, window.opened_for = true, found.plot
    end
    ## The viewer keeps its panels from the figure before, so it gets the state either way.
    WgpuMakie.set_editor!(screen, window.editing)
    Makie.on(visible -> window.editing = visible, screen.editor_visible)
    source === nothing && return
    files = found.files
    Makie.on(source) do plot
        code = faithful_code(plot)
        if code === nothing
            ## A file would give another plot to a second window or after a reopen, so the
            ## view keeps the plot in memory, in its state `plot`, as before its first edit.
            @warn "The plot of view '$view' uses values that its code cannot show, such as a table made outside `@plot`: it is kept until the workspace closes, and not saved to a file"
            own!(workspace, window) do
                write!(workspace, "view/$view/state/plot", plot)
                isempty(files) || write!(workspace, "view/$view/state/file", "")
                follow!(workspace, window, "")
            end
            files = String[]
            return
        end
        file = isempty(files) ? unused_plot_file(workspace, view) : only(files)
        own!(workspace, window) do
            write!(workspace, "file/$file", code)
            isempty(files) && write!(workspace, "view/$view/state/file", file)
            follow!(workspace, window, file)
        end
        files = [file]
    end
end

# A client offers the labels of the plots that fit the items as the values of the state `plot` of
# a `MakieView`, which the state `plots` holds. A `GraficoView` draws a plot made by `@plot`.
function offer!(workspace, window::PlotWindow, ::MakieView, labels::Vector{String})
    address = "view/$(window.view)/state/plots"
    labels == read(workspace, address).values || own!(() -> write!(workspace, address, labels), workspace, window)
end
offer!(workspace, window::PlotWindow, ::GraficoView, labels::Vector{String}) = nothing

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
