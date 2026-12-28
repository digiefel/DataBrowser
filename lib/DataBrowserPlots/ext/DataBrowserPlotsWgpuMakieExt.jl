# The figures of the windows that show a `MakieView` or a `GraficoView`: each window has a figure of its own here, and draws it with the
# viewer of WgpuMakie. The two parts send each other the messages of `plot_view.jl`:
#
#     Resize             ──▶ makes the figure at the first one, and gives later figures their size
#     Input, Drawn       ──▶ WgpuMakie, for the figure
#     ShowEditor         ──▶ makes or closes the plot editor
#     Status, Draw       ◀── how far the figure is, and what WgpuMakie draws
#
# A window of a `GraficoView` also has a plot editor, a second figure whose controls Grafico draws with Makie:
#
#     ┌──────────────────────┬─────────────┐
#     │ figure of the plot   │ plot editor │
#     └──────────────────────┴─────────────┘
#
# A window of a `GraficoView` that has no plot yet draws an empty one, with the plot editor open,
# for the user to build. The first edit writes the code to a new file, such as `plots/grafico1.jl`,
# which the state `file` names.
#
# A window makes a new figure when the items, the plot or its file change, and when the code of the plot changes: an edit that Revise loads, a method
# defined in the REPL, or another `item_plots` method. TODO: a plot with data of its own does not follow the items in that data.
module DataBrowserPlotsWgpuMakieExt

import DataBrowserAPI, DataBrowserCore, DataBrowserPlots, WgpuMakie
using DataBrowserCore: send, subscribe, write!
using DataBrowserCore.CodeRevisions: code_revision
using DataBrowserCore.Workspace: CODE_CHANGED, ViewWindow, Workspace, change_shown!, current_view, draws!, items, label, raise_output!, recorded, revision, run_code, saves, shows!, start_run!, tried_text, view_to_run
using DataBrowserPlots: AbstractPlotView, Draw, Drawn, GraficoView, Input, ItemPlot, MakieView, Resize, ShowEditor, Status, faithful_code, fitting, item_error, unused_plot_file
using DataBrowserPlots.Grafico: Graphic, graphic, plot_editor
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

# A figure that a window draws from messages: the figure of the plot, or its plot editor.
mutable struct Drawing
    # In logical pixels. The client alone knows the pixels of its screen.
    size::Tuple{Int,Int}
    # The number of the figure in its messages, 0 without one. It is random, so that a message for a figure that is gone, also in a host that ended, reaches no other one.
    number::Int
    screen::Union{Nothing,WgpuMakie.Screen}
    # The input for the figure that came before `screen` was set (see `accept_input!`), and the number of its messages that the window has drawn.
    const early_input::Vector{Vector{UInt8}}
    drawn::Int
end
Drawing(size::Tuple{Int,Int}) = Drawing(size, 0, nothing, Vector{UInt8}[], 0)

mutable struct PlotWindow
    const window::ViewWindow
    const workspace::Workspace
    # The id of the view.
    const view::String
    # For the fields below, up to `opened_for`.
    const lock::ReentrantLock
    const figure::Drawing
    # The plot editor of a `GraficoView`, while the client shows it.
    editor::Union{Nothing,Drawing}
    # How far the figure is, as in the message `Status`, and what the last one said.
    status::@NamedTuple{state::String, message::String, failed::Vector{Tuple{String,String}}, failures::Int}
    told::Any
    # Whether the client should show the plot editor. The next figure, such as for other items, keeps it as
    # the user left it. It opens by itself once for each plot that has no lines yet, such as a new
    # one: `opened_for` is the last plot that it opened for.
    editing::Bool
    opened_for::Any
    # Wakes the task of the window, which alone builds and closes its figures.
    const wake::Base.Event
    subscriptions::Vector{Any}

    # The fields below belong to the task of the window, and to `own!`, which holds `owning`.
    # The stamp of the view, as `stamp` gives it, when the window last read the view.
    read_at::Union{Nothing,Tuple{Int,UInt,String}}
    const owning::ReentrantLock
    # The plot of the figure, an `ItemPlot` or a plot made by `@plot`.
    plot::Any
    # The drawing that shows the plot editor, and the screen of the figure that it edits.
    edited::Union{Nothing,Tuple{Drawing,WgpuMakie.Screen}}
    # The file of the plot, which wakes the window when it changes, such as after an edit in a
    # text editor, and the subscription to its address.
    followed::String
    following::Any
    # The state `limits` as the axes of the figure have it, the limits that Makie computed for each axis from the
    # data, and whether the window is giving the axes limits that another window wrote.
    limits::Dict{String,Vector{Float64}}
    const automatic::IdDict{Makie.Axis,Makie.Rect2d}
    takes_limits::Bool
end
PlotWindow(window::ViewWindow, size::Tuple{Int,Int}) = PlotWindow(window, window.workspace, window.view_id, ReentrantLock(), Drawing(size), nothing,
    (; state="loading", message="", failed=Tuple{String,String}[], failures=0), nothing, false, nothing, Base.Event(true), [],
    nothing, ReentrantLock(), nothing, nothing, "", nothing, Dict{String,Vector{Float64}}(), IdDict{Makie.Axis,Makie.Rect2d}(), false)
isclosed(window::PlotWindow) = @atomic window.window.closed

function DataBrowserAPI.receive(::Workspace, ::AbstractPlotView, window::ViewWindow, (; editor, width, height)::Resize)
    size = (max(1, width), max(1, height))
    shown = window.host
    shown === nothing && return editor ? nothing : (window.host = open!(PlotWindow(window, size)))
    @lock shown.lock begin
        drawing = editor ? shown.editor : shown.figure
        ## The viewer itself tells an open figure its size, as input.
        drawing === nothing ? (shown.editor = Drawing(size)) : (drawing.size = size)
    end
    editor && notify(shown.wake)
    tell_status!(shown)
end

function DataBrowserAPI.receive(::Workspace, ::GraficoView, window::ViewWindow, (; shown)::ShowEditor)
    plot = window.host
    plot === nothing && return
    @lock plot.lock begin
        plot.editing = shown
        shown || (plot.editor = nothing)
    end
    notify(plot.wake)
    tell_status!(plot)
end

function DataBrowserAPI.receive(::Workspace, ::AbstractPlotView, window::ViewWindow, (; figure, bytes)::Input)
    drawing = numbered(window.host, figure)
    drawing === nothing && return
    ## The client shows a figure from its first messages, while the task of the window still
    ## prepares its axes, so the input waits for `accept_input!`.
    screen = @lock window.host.lock begin
        drawing.screen === nothing && push!(drawing.early_input, bytes)
        drawing.screen
    end
    screen === nothing || WgpuMakie.receive!(screen, bytes)
end

function DataBrowserAPI.receive(::Workspace, ::AbstractPlotView, window::ViewWindow, (; figure, count)::Drawn)
    drawing = numbered(window.host, figure)
    drawing === nothing && return
    screen = @lock window.host.lock (drawing.drawn = count; drawing.screen)
    screen === nothing || WgpuMakie.confirm!(screen, count)
end

# The figure or the plot editor of the window, whichever has this number.
numbered(::Nothing, ::Int) = nothing
function numbered(window::PlotWindow, number::Int)::Union{Nothing,Drawing}
    @lock window.lock begin
        window.figure.number == number && return window.figure
        return window.editor !== nothing && window.editor.number == number ? window.editor : nothing
    end
end

# Give the drawing its `screen`, whose figure is ready for the input of the client, after the input
# that came while the window prepared the figure, such as a zoom of a plot that had just appeared.
function accept_input!(window::PlotWindow, drawing::Drawing, screen::WgpuMakie.Screen)
    while true
        input = @lock window.lock begin
            isempty(drawing.early_input) && (drawing.screen = screen; break)
            popfirst!(drawing.early_input)
        end
        WgpuMakie.receive!(screen, input)
    end
    ## The client can have drawn messages before the drawing had its screen.
    WgpuMakie.confirm!(screen, @lock window.lock drawing.drawn)
end

# The place of the cache whose items stay in memory while the window shows them; see `shows!`.
place(window::PlotWindow) = "view/$(window.view)/output in the window $(objectid(window))"

# Draw the figure of the view in `window` now, and again at each change until the window closes.
function open!(window::PlotWindow)::PlotWindow
    (; workspace, view) = window
    tell_status!(window)
    ## The task draws on a default thread, so that the code of the plot does not hold up the
    ## messages of the clients. The windows make and change their figures one at a time, so a plot
    ## that takes long to make delays the updates of the others. The task draws
    ## again each time it is woken, with the latest values, until the window closes.
    draws!(workspace, view, 1)
    errormonitor(Threads.@spawn begin
        while true
            wait(window.wake)
            isclosed(window) && break
            try
                ## The latest world, so that the plot can be a function defined after the window opened.
                Base.invokelatest(draw!, window)
                Base.invokelatest(show_editor!, window)
            catch error
                ## The view can go away together with its window while the window draws it.
                isclosed(window) && break
                @error "Failed to draw the view '$view'" exception = (error, catch_backtrace())
                window.read_at = nothing
                clear!(window, window.figure)
                status!(window, "failed"; message=first_line(error))
            end
        end
        clear!(window, window.figure)
        window.edited === nothing || clear!(window, first(window.edited))
        window.following === nothing || close(window.following)
        draws!(workspace, view, -1)
        shows!(workspace, place(window), String[])
    end)
    ## The workspace says so after each definition of a method, such as an edit of the
    ## project that Revise loads. The window then draws again if its plot or its code is another one.
    errormonitor(Threads.@spawn while !isclosed(window)
        @lock CODE_CHANGED wait(CODE_CHANGED)
        notify(window.wake)
    end)
    ## The window makes a new figure when the output of the view changes, and gives new limits to the
    ## open figure (see `take_limits!`).
    window.subscriptions = [subscribe(_ -> notify(window.wake), workspace, "view/$view/$part") for part in ("output", "state/limits")]
    return window
end

function Base.close(window::PlotWindow)
    foreach(close, window.subscriptions)
    notify(window.wake)
    @lock CODE_CHANGED notify(CODE_CHANGED)
    return nothing
end

first_line(error) = String(first(split(sprint(showerror, error), '\n')))

# Give the window a new status. `failed` holds the ids of the items that failed.
function status!(window::PlotWindow, state::String; message="", failed=String[])
    explain(x) = (label(window.workspace, x), item_error(window.workspace, x))
    status = (; state, message, failed=Tuple{String,String}[explain(x) for x in first(failed, 100)], failures=length(failed))
    @lock window.lock window.status = status
    tell_status!(window)
end
# Send the client the status, if it is another one than the last.
function tell_status!(window::PlotWindow)
    @lock window.lock begin
        (; status, figure, editing) = window
        ## The figure takes a new size a moment after the client has it.
        working = status.state == "loading" || (status.state == "drawn" && figure.screen !== nothing && size(figure.screen.scene) != figure.size)
        now = (; status..., editing, working)
        now == window.told && return
        window.told = now
        send(window.window, Status(now...))
    end
    return
end

# Close the figure of the drawing.
function clear!(window::PlotWindow, drawing::Drawing)
    screen = @lock window.lock begin
        screen, drawing.screen = drawing.screen, nothing
        drawing.number = drawing.drawn = 0
        empty!(drawing.early_input)
        screen
    end
    screen === nothing || close(screen)
end

# The revision of all that the figure is made from, the file of its plot, and the code of its plot with the
# labels of the plots that fit its items. The window reads the view again when one of them is another
# than at its last read. The text of the file stands for its revision, which follows a write only once
# the folder monitor has seen it. The code of the plot is that of the functions it calls, so a new
# method elsewhere, such as in the plot editor, changes nothing. A `MakieView` looks for its plot
# again, because the project can give another one under the same label.
function stamp(workspace, window::PlotWindow)::Tuple{Int,UInt,String}
    file, viewed = window.followed, something(view_to_run(workspace, window.view), current_view(workspace, window.view))
    plot, labels = window.plot, String[]
    viewed isa MakieView && ((; plot, labels) = fitting(workspace, items(workspace, viewed.items), viewed.plot))
    return (revision(workspace, "view/$(window.view)/output"), isempty(file) ? UInt(0) : hash(tried_text(workspace, "file/$file")),
        join([drawing_code(plot); labels], '\n'))
end

# The hash of the code of the functions that draw a plot, which the window follows. A plot made by
# `@plot` has no such function and skips the hash: after each new method, as each edit in the plot
# editor makes, `code_revision` reads the whole method table, which takes tens of milliseconds.
# TODO: a plot made by `@plot` can hold functions too, such as one in its mapping; follow them without
# hashing the data that the plot holds, and without delaying each edit.
function drawing_code(plot::ItemPlot)
    (; hash, objects) = code_revision(Any[plot.setup, plot.draw])
    return string(hash, objects)
end
drawing_code(plot) = ""

# Make a change to the view or to the file of its plot, which the figure shows already, so that
# the window does not read the view again for it. An edit in the plot editor makes its change on
# another task than the one that draws, so `owning` keeps `draw!` from comparing the stamps
# between the change and the new `read_at`.
# TODO: a change from elsewhere at the same moment waits for the next one.
function own!(change, workspace, window::PlotWindow)
    @lock window.owning begin
        before = stamp(workspace, window)
        change_shown!(change, workspace, window.view)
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

# Read the view again and draw a new figure if the view, the file of its plot or the code of its plot changed since the
# last read. Otherwise, only the limits can have changed, and the open figure takes them. A view in the mode `single` gives its output
# a new revision at each run, so its window keeps the figure until then, and only tells that the file or the code changed.
function draw!(window::PlotWindow)
    (; workspace, view) = window
    @lock(window.owning, stamp(workspace, window) == window.read_at) && return take_limits!(workspace, window)
    at, followed = stamp(workspace, window), window.followed
    single = read(workspace, "view/$view/run").mode == "single"
    if single && window.read_at !== nothing && first(at) == first(window.read_at)
        raise_output!(workspace, view; needs_run=true)
        return take_limits!(workspace, window)
    end
    ## A view that is behind runs when a window opens, so that every window shows the same figure.
    if single && window.read_at === nothing && read(workspace, "view/$view/run").state == "behind"
        start_run!(workspace, view)
        return
    end
    before = window.status
    ## Each window makes a figure of its own, laid out for its size, which the viewer then
    ## zooms and the plot editor changes. So the window calls `output` of the view itself, with
    ## the current states, and leaves alone the output that the workspace keeps for scripts at
    ## `view/<view id>/output`: that output is one figure for every reader, and kept unchanged.
    ## Meanwhile, the client shows that the window loads. A figure that is there stays until the next one is ready,
    ## and a message about the items before goes away: it says nothing about these.
    status!(window, "loading")
    viewed = view_to_run(workspace, view)
    ## The first run of the view waits for its items, and wakes the window at its end.
    viewed === nothing && return
    found = try
        run_code(() -> recorded(() -> @lock(WgpuMakie.FIGURE_LOCK, DataBrowserAPI.output(workspace, viewed)), workspace, view), workspace, view)
    catch error
        isclosed(window) && return
        @error "Failed to draw the view '$view'" exception = (error, catch_backtrace())
        window.read_at = at
        clear!(window, window.figure)
        return status!(window, "failed"; message=first_line(error))
    end
    if found === nothing
        ## The user stopped the run, and the window keeps the figure that it had.
        window.read_at = at
        stopped = window.figure.screen === nothing ? (; before..., state="no plot", message="Stopped before the plot was drawn") : before
        @lock window.lock window.status = stopped
        return tell_status!(window)
    end
    found = something(found)
    window.plot = found.plot
    follow!(workspace, window, isempty(found.files) ? "" : only(found.files))
    (_, text, plot_code) = stamp(workspace, window)
    ## A change of the file since `at` can be missing from the figure, so the window then draws again.
    window.read_at = (at[1], window.followed == followed ? at[2] : text, plot_code)
    ## The data of the items of the plot stays in the cache while the window shows them.
    shows!(workspace, place(window), [found.drawn; found.waiting])
    offer!(workspace, window, viewed, found.labels)
    clear!(window, window.figure)
    found.figure === nothing && return status!(window, isempty(found.waiting) ? "no plot" : "loading";
        message=isempty(found.waiting) ? found.message : "Waiting for $(length(found.waiting)) of $(length(found.waiting) + length(found.drawn)) items", found.failed)
    source = graphic(found.figure)
    ## A plot without lines is there for the user to build.
    if source !== nothing && isempty(source[].lines) && found.plot !== window.opened_for
        window.editing, window.opened_for = true, found.plot
    end
    screen = display!(window, window.figure, found.figure)
    restore_limits!(workspace, window, found.figure)
    source === nothing || save_edits!(workspace, window, found.figure, source, found.files)
    accept_input!(window, window.figure, screen)
    status!(window, "drawn"; found.failed)
end

# Show `figure` in the drawing: WgpuMakie gives the messages that draw it, which go to the client.
function display!(window::PlotWindow, drawing::Drawing, figure; options...)::WgpuMakie.Screen
    number, editor = Int(rand(UInt32)), drawing !== window.figure
    @lock window.lock drawing.number = number
    screen = WgpuMakie.Screen(; options...) do bytes
        ## A figure that was replaced sends nothing more.
        @lock window.lock drawing.number == number && send(window.window, Draw(number, editor, bytes))
        editor || tell_status!(window)
    end
    return @lock WgpuMakie.FIGURE_LOCK begin
        Makie.resize!(figure.scene, drawing.size...)
        display(screen, figure)
    end
end

# Show the controls of the plot editor for the present figure, if the client asks for them. The editor of
# the figure before closes, or the one that the client no longer shows.
function show_editor!(window::PlotWindow)
    drawing, screen = @lock window.lock window.editor, window.figure.screen
    window.edited == (drawing, screen) && return
    window.edited === nothing || clear!(window, first(window.edited))
    window.edited = nothing
    (drawing === nothing || screen === nothing) && return
    window.edited = (drawing, screen)
    @lock WgpuMakie.FIGURE_LOCK begin
        controls = plot_editor(screen.figure).figure
        accept_input!(window, drawing, display!(window, drawing, controls; toolbar=false))
    end
end

# The state `limits` gives each axis the limits of its last zoom or pan, and each zoom, pan or reset
# changes the state. Makie zooms and pans the axes, so the state follows the limits that Makie aims
# for, `targetlimits`; a reset brings back the limits that Makie computed from the data, and removes
# the axis from the state.
function restore_limits!(workspace, window::PlotWindow, figure)
    @lock WgpuMakie.FIGURE_LOCK begin
        empty!(window.limits)
        empty!(window.automatic)
        follow_limits!(workspace, window, figure)
        take_limits!(workspace, window, figure)
    end
end

# Save each zoom, pan and reset of the axes of `figure` from now on. The axes have the limits that Makie
# computed from the data at this moment.
function follow_limits!(workspace, window::PlotWindow, figure)
    for axis in figure.content
        axis isa Makie.Axis || continue
        followed = haskey(window.automatic, axis)
        window.automatic[axis] = axis.targetlimits[]
        followed && continue
        Makie.on(axis.targetlimits) do target
            window.takes_limits && return
            saved = copy(current_view(workspace, window.view).limits)
            if isapprox(target, window.automatic[axis])
                delete!(saved, place(axis))
            else
                (x0, y0), (x1, y1) = minimum(target), maximum(target)
                saved[place(axis)] = [x0, y0, x1, y1]
            end
            save_limits!(workspace, window, saved)
        end
    end
end

function save_limits!(workspace, window::PlotWindow, limits)
    window.limits = limits
    write!(workspace, "view/$(window.view)/state/limits", limits)
end

# Give the axes of the figure the state `limits` of the view, if it is another one than they have, such as after a zoom of the
# same view on another device. The window doesn't write these limits back: by then, the user can have zoomed further there.
function take_limits!(workspace, window::PlotWindow, figure=shown_figure(window))
    figure === nothing && return
    @lock WgpuMakie.FIGURE_LOCK begin
        limits = current_view(workspace, window.view).limits
        limits == window.limits && return
        window.limits, window.takes_limits = copy(limits), true
        try
            for axis in figure.content
                axis isa Makie.Axis || continue
                target = haskey(limits, place(axis)) ? rectangle(limits[place(axis)]) : get(window.automatic, axis, axis.targetlimits[])
                isapprox(target, axis.targetlimits[]) || (axis.targetlimits[] = target)
            end
        finally
            window.takes_limits = false
        end
    end
    return
end
rectangle((x0, y0, x1, y1)) = Makie.Rect2d(x0, y0, x1 - x0, y1 - y0)
shown_figure(window::PlotWindow) = (screen = window.figure.screen; screen === nothing ? nothing : screen.figure)

# An edit in the plot editor draws a new plot in the figure, and the view keeps its code in the file
# of its state `file`, so that a new figure, such as for other items, draws it too. `source` holds the
# plot of the figure, and `files` its file. A view without a file, such as one that a script gave a plot, gets
# a new file at its first edit.
function save_edits!(workspace, window::PlotWindow, figure, source, files)
    view = window.view
    Makie.on(source) do plot
        ## Between two steps of the editor's timeline, the figure can show a plot that is no `Graphic`.
        plot isa Graphic || return
        ## Grafico has drawn the edited plot and reset the limits of its axes. An edit can also add axes, or
        ## move an axis to another place in the figure, such as when a color adds a colorbar beside it.
        follow_limits!(workspace, window, figure)
        isempty(window.limits) || save_limits!(workspace, window, Dict{String,Vector{Float64}}())
        ## A workspace that saves nothing writes no file either.
        ## TODO: once `workspace.config.save` becomes `true`, save the plots that were edited before.
        code = saves(workspace) ? faithful_code(plot) : nothing
        if code === nothing
            ## A file would give another plot to a second window or after a reopen, so the
            ## view keeps the plot in memory, in its state `plot`, as before its first edit.
            saves(workspace) && @warn "The plot of view '$view' uses values that its code cannot show, such as a table made outside `@plot`: it is kept until the workspace closes, and not saved to a file"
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

end
