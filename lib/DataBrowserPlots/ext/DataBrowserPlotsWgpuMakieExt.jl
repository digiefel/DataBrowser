# How windows show the output of a `MakieView` or a `GraficoView`: a Makie figure, which WgpuMakie turns into messages for the viewer of WgpuMakie in each
# window. All windows of a view show one figure. So a zoom in one window is there in every window, and the code of the plot runs once for all of them:
#
#     output(view) ──▶ OpenPlot: one figure ──┬──▶ PlotWindow on a computer: a screen of WgpuMakie ──▶ viewer
#                                             └──▶ PlotWindow on a phone:    a screen of WgpuMakie ──▶ viewer
#
# An `OpenPlot` exists while a window of its view is open. It calls `output` again at each new revision of the output, and gives the open figure the states `limits`, `size` and `selection`
# of the view when they change. A figure has one size, so the window that the user works in writes the state `size`, and the other windows scale the figure.
#
# The two parts of a view send each other the messages of `plot_view.jl`:
#
#     Open                       ──▶ shows the figure of the view in this window too
#     Input, Drawn               ──▶ WgpuMakie, for the screen of this window
#     ShowEditor, ResizeEditor   ──▶ makes, closes or resizes the plot editor
#     Status, Draw               ◀── how far the figure is, and what WgpuMakie draws
#
# A window of a `GraficoView` also has a plot editor, a second figure whose controls Grafico draws with Makie. Each window has its own, and all of them edit the one figure:
#
#     ┌──────────────────────┬─────────────┐
#     │ figure of the plot   │ plot editor │
#     └──────────────────────┴─────────────┘
#
# A window of a `GraficoView` that has no plot yet draws an empty one, with the plot editor open,
# for the user to build. The first edit writes the code to a new file, such as `plots/grafico1.jl`,
# whose address then becomes the code of the view.
module DataBrowserPlotsWgpuMakieExt

import DataBrowserAPI, DataBrowserCore, DataBrowserPlots, WgpuMakie
using DataBrowserAPI: Address
using DataBrowserCore: send, subscribe
using DataBrowserCore: RunStopped, ViewWindow, Workspace, all_failed, arguments, change_shown!, choice_labels, current_view, label, processed, revision, saves, select!, selection_id, shows!, start_run!, state_address, view_to_run
using DataBrowserPlots: AbstractPlotView, Draw, Drawn, GraficoView, Input, MakieView, Open, ResizeEditor, ShowEditor, Status, area, axis_at, drawn_items, faithful_code, files_of, picked_plot, place, selected_data, unused_plot_file
using DataBrowserPlots.Grafico: Graphic, graphic, plot_editor
using WgpuMakie: Makie

# What a window draws from messages: the figure of the plot, or its plot editor.
mutable struct Drawing
    # The number of the screen in its messages, 0 without one. It is random, so that a message for a screen that is gone, also in a host that ended, reaches no other one.
    number::Int
    screen::Union{Nothing,WgpuMakie.Screen}
end
Drawing() = Drawing(0, nothing)

# The plot of a view with at least one open window.
mutable struct OpenPlot
    const workspace::Workspace
    # The id of the view.
    const view::String
    # For the fields below, up to `status`, and for those of its windows.
    const lock::ReentrantLock
    # Each a `PlotWindow`, a type that comes later in this file.
    const windows::Vector{Any}
    figure::Union{Nothing,Makie.Figure}
    # How far the figure is, as in the message `Status`.
    status::@NamedTuple{state::String, message::String}
    # Wakes the task of the plot, which alone makes and closes figures.
    const wake::Base.Event

    # The fields below belong to the task of the plot, and to `own!`, which holds `owning`.
    # The revision of the output that the figure shows.
    read_at::Union{Nothing,Int}
    const owning::ReentrantLock
    # The last plot without lines for which the plot editor opened by itself.
    opened_for::Any
    # The state `limits` as the axes of the figure have it, the limits that Makie computed for each axis from the
    # data, and whether the axes are getting limits that no user gave them in a window.
    limits::Dict{String,Vector{Float64}}
    const automatic::IdDict{Makie.Axis,Makie.Rect2d}
    takes_limits::Bool
    # The items that the figure draws, and the figure and the rectangle for which the view selected its data last.
    drawn::Vector{String}
    selected_in::Tuple{Union{Nothing,Makie.Figure},Dict{String,Vector{Float64}}}
end
OpenPlot(workspace::Workspace, view::String) = OpenPlot(workspace, view, ReentrantLock(), [], nothing,
    (; state="loading", message=""), Base.Event(true),
    nothing, ReentrantLock(), nothing, Dict{String,Vector{Float64}}(), IdDict{Makie.Axis,Makie.Rect2d}(), false, String[], (nothing, Dict{String,Vector{Float64}}()))

mutable struct PlotWindow
    const window::ViewWindow
    const plot::OpenPlot
    const figure::Drawing
    # The plot editor of a `GraficoView`, its size in logical pixels while the client shows it, and the figure that it edits.
    const editor::Drawing
    editor_size::Union{Nothing,Tuple{Int,Int}}
    edited::Union{Nothing,Makie.Figure}
    # Whether the client should show the plot editor. The next figure, such as for other items, keeps it as the user left it.
    editing::Bool
    # What the last message `Status` said.
    told::Any
end
PlotWindow(window::ViewWindow, plot::OpenPlot) = PlotWindow(window, plot, Drawing(), Drawing(), nothing, nothing, false, nothing)
isclosed(window::PlotWindow) = @atomic window.window.closed

function DataBrowserAPI.receive(workspace::Workspace, ::AbstractPlotView, window::ViewWindow, ::Open)
    (; lock, hosts) = workspace.view_table
    plot, is_new = @lock lock begin
        is_new = !haskey(hosts, window.view_id)
        plot = get!(() -> OpenPlot(workspace, window.view_id), hosts, window.view_id)
        shown = window.host = PlotWindow(window, plot)
        @lock plot.lock begin
            ## A plot without lines opens the plot editor in the windows that come later too.
            shown.editing = plot.opened_for !== nothing && plot.figure !== nothing && is_empty(plot.figure)
            push!(plot.windows, shown)
        end
        plot, is_new
    end
    tell_status!(window.host)
    is_new && start!(plot)
    notify(plot.wake)
    return nothing
end
function Base.close(window::PlotWindow)
    notify(window.plot.wake)
    return nothing
end

function DataBrowserAPI.receive(::Workspace, ::GraficoView, window::ViewWindow, (; width, height)::ResizeEditor)
    ## The viewer itself tells an open plot editor its size, as input.
    window.host.editor_size = (max(1, width), max(1, height))
    notify(window.host.plot.wake)
end

function DataBrowserAPI.receive(::Workspace, ::GraficoView, window::ViewWindow, (; shown)::ShowEditor)
    window.host === nothing && return
    (; plot) = window.host
    @lock plot.lock begin
        window.host.editing = shown
        shown || (window.host.editor_size = window.host.edited = nothing)
    end
    notify(plot.wake)
    tell_status!(window.host)
end

function DataBrowserAPI.receive(::Workspace, ::AbstractPlotView, window::ViewWindow, (; figure, bytes)::Input)
    screen = numbered(window.host, figure)
    screen === nothing || WgpuMakie.receive!(screen, bytes)
end
function DataBrowserAPI.receive(::Workspace, ::AbstractPlotView, window::ViewWindow, (; figure, count)::Drawn)
    screen = numbered(window.host, figure)
    screen === nothing || WgpuMakie.confirm!(screen, count)
end
# The screen of the plot or of the plot editor, whichever has this number.
numbered(::Nothing, ::Int) = nothing
numbered(window::PlotWindow, number::Int)::Union{Nothing,WgpuMakie.Screen} =
    @lock window.plot.lock window.figure.number == number ? window.figure.screen : window.editor.number == number ? window.editor.screen : nothing

# Make the figure of the plot now, and again at each change until its last window closes.
function start!(plot::OpenPlot)::Nothing
    (; workspace, view) = plot
    ## The plot makes a new figure when the output of the view changes, and gives new limits, a new size and a new rectangle to the
    ## open figure (see `take_limits!`, `take_size!` and `take_rectangle!`).
    subscriptions = [subscribe(_ -> notify(plot.wake), workspace, "views/$view/$part") for part in ("output", "state/limits", "state/size", "state/selection", "state/plot_transition_s")]
    ## The task runs on a default thread, so that the code of the plot does not hold up the
    ## messages of the clients. The plots make and change their figures one at a time, so a plot
    ## that takes long to make delays the updates of the others.
    errormonitor(Threads.@spawn begin
        while keep_open!(plot)
            try
                ## The latest world, so that the plot can be a function defined after the window opened.
                Base.invokelatest(draw!, plot)
                foreach(window -> Base.invokelatest(show!, window), shown_windows(plot))
            catch error
                ## The view can go away together with its windows while the plot draws it.
                all(isclosed, shown_windows(plot)) && continue
                @error "Failed to draw the view '$view'" exception = (error, catch_backtrace())
                plot.read_at = nothing
                fail!(plot, error)
            end
        end
        foreach(close, subscriptions)
    end)
    return nothing
end
shown_windows(plot::OpenPlot)::Vector{PlotWindow} = @lock plot.lock PlotWindow[plot.windows...]

# Wait for a change, and take back what the windows that closed held. The answer is `false` once no window is left.
function keep_open!(plot::OpenPlot)::Bool
    wait(plot.wake)
    (; lock, hosts) = plot.workspace.view_table
    closed, is_open = @lock lock @lock plot.lock begin
        closed = filter(isclosed, plot.windows)
        filter!(!isclosed, plot.windows)
        isempty(plot.windows) && delete!(hosts, plot.view)
        closed, !isempty(plot.windows)
    end
    ## A code view that waits for the plot to run again runs it itself now.
    is_open || @lock plot.workspace.item_table.lock notify(plot.workspace.item_table.published)
    for window in closed
        clear!(plot, window.figure)
        clear!(plot, window.editor)
    end
    return is_open
end

first_line(error) = String(first(split(sprint(showerror, error), '\n')))

# Give the plot a new status.
function status!(plot::OpenPlot, state::String; message="")
    @lock plot.lock plot.status = (; state, message)
    foreach(tell_status!, shown_windows(plot))
end
function fail!(plot::OpenPlot, error)
    show_nothing!(plot)
    status!(plot, "failed"; message=first_line(error))
end
# Send the client the status, if it is another one than the last.
function tell_status!(window::PlotWindow)
    (; plot) = window
    wanted = figure_size(plot)
    @lock plot.lock begin
        (; status, figure) = plot
        ## A window that just opened gets the figure a moment later than the others, and the figure takes a new size a moment after the client has it.
        state = status.state == "drawn" && !shows(window, figure) ? "loading" : status.state
        working = state == "loading" || (state == "drawn" && !isempty(wanted) && collect(size(figure.scene)) != wanted)
        now = (; status..., state, window.editing, working)
        now == window.told && return
        window.told = now
        send(window.window, Status(now...))
    end
    return
end
shows(window::PlotWindow, figure)::Bool = figure !== nothing && window.figure.screen !== nothing && window.figure.screen.figure === figure

# Take the figure out of the drawing.
function clear!(plot::OpenPlot, drawing::Drawing)
    screen = @lock plot.lock begin
        (; screen) = drawing
        drawing.number, drawing.screen = 0, nothing
        screen
    end
    screen === nothing && return
    @lock WgpuMakie.FIGURE_LOCK begin
        scene = screen.scene
        close(screen)
        ## The figure stays open in the other windows.
        isempty(scene.current_screens) || (Makie.events(scene).window_open[] = true)
    end
end
function show_nothing!(plot::OpenPlot)
    @lock plot.lock plot.figure = nothing
    foreach(window -> clear!(plot, window.figure), shown_windows(plot))
end

# Make a change to the view or to the file of its plot, which the figure shows already, so that
# the plot does not call `output` again for it. An edit in the plot editor makes its change on
# another task than the one that draws, so `owning` keeps `draw!` from comparing the revisions
# between the change and the new `read_at`.
function own!(change, plot::OpenPlot)
    @lock plot.owning begin
        (before, after) = change_shown!(change, plot.workspace, plot.view)
        plot.read_at == before && (plot.read_at = after)
    end
end

# Get the figure of the view, if the output has another revision than the one that shows. Otherwise, only the limits or the size can have changed, and the open figure takes them.
function draw!(plot::OpenPlot)
    (; workspace, view) = plot
    address = "views/$view/output"
    @lock(plot.owning, revision(workspace, address) == plot.read_at) && return (take_size!(plot); take_limits!(plot); take_rectangle!(plot))
    ## A view that is behind runs when its first window opens. The end of the run wakes the task.
    (; mode, state) = read(workspace, "views/$view/run")
    if mode == "single" && plot.read_at === nothing && state != "current"
        state == "behind" && start_run!(workspace, view)
        return
    end
    before = plot.status
    ## Meanwhile, the clients show that the plot loads. A figure that is there stays until the next one is ready,
    ## and a message about the items before goes away: it says nothing about these.
    status!(plot, "loading")
    at = revision(workspace, address)
    shown, working, found = try
        shown = something(view_to_run(workspace, view), current_view(workspace, view))
        ## The figure needs every item computed or failed. Each one that is ready gives the output a new revision, which wakes the task again.
        working, failed, waiting = drawn_items(workspace, shown)
        ## The data of the items of the plot stays in the cache while a window shows them.
        shows!(workspace, address, [working; waiting])
        if !isempty(waiting) || isempty(working) && !isempty(failed)
            plot.read_at = at
            processed(workspace, waiting)
            show_nothing!(plot)
            return isempty(waiting) ? status!(plot, "no plot"; message=all_failed(workspace, failed)) :
                status!(plot, "loading"; message="Waiting for $(length(waiting)) of $(length(waiting) + length(working)) items")
        end
        ## The figure gets its zoom below, from `take_limits!`, which first needs the limits that Makie computes.
        @lock WgpuMakie.FIGURE_LOCK begin
            found, wanted = DataBrowserAPI.output(workspace.views[view]), figure_size(plot)
            found.figure === nothing || isempty(wanted) || Makie.resize!(found.figure.scene, wanted...)
            shown, working, found
        end
    catch error
        all(isclosed, shown_windows(plot)) && return
        plot.read_at = at
        if error isa RunStopped
            ## The windows keep the figure that they had.
            stopped = plot.figure === nothing ? (; before..., state="no plot", message="Stopped before the plot was drawn") : before
            @lock plot.lock plot.status = stopped
            return foreach(tell_status!, shown_windows(plot))
        end
        @error "Failed to draw the view '$view'" exception = (error, catch_backtrace())
        return fail!(plot, error)
    end
    plot.read_at = at
    all(isclosed, shown_windows(plot)) && return
    offer!(workspace, view, current_view(workspace, view).view, found.labels)
    if found.figure === nothing
        show_nothing!(plot)
        return status!(plot, "no plot"; found.message)
    end
    ## A plot without lines is there for the user to build.
    if is_empty(found.figure) && found.plot !== plot.opened_for
        plot.opened_for = found.plot
        @lock plot.lock foreach(window -> window.editing = true, plot.windows)
    end
    follow_size!(plot, found.figure)
    ## The windows get the figure with its zoom, so that a transition ends there.
    @lock WgpuMakie.FIGURE_LOCK begin
        Makie.update_state_before_display!(found.figure)
        empty!(plot.automatic)
        follow_limits!(plot, found.figure)
        plot.limits = Dict{String,Vector{Float64}}()
        take_limits!(plot, found.figure)
    end
    source = graphic(found.figure)
    source === nothing || save_edits!(plot, found.figure, source, files_of(picked_plot(shown.view)))
    follow_rectangle!(plot, found.figure)
    plot.drawn = working
    @lock plot.lock plot.figure = found.figure
    status!(plot, "drawn")
    take_rectangle!(plot)
end
is_empty(figure::Makie.Figure)::Bool = (source = graphic(figure); source !== nothing && isempty(source[].lines))

# Show the figure of the plot in `window`, and its plot editor if the client asks for it.
function show!(window::PlotWindow)
    (; plot) = window
    isclosed(window) && return
    figure = @lock plot.lock plot.figure
    if figure !== nothing && !shows(window, figure)
        display!(window, window.figure, figure)
    end
    tell_status!(window)
    edited, size_of_editor = @lock plot.lock window.edited, window.editor_size
    wanted = size_of_editor === nothing ? nothing : figure
    wanted === edited && (wanted !== nothing || window.editor.screen === nothing) && return
    clear!(plot, window.editor)
    @lock plot.lock window.edited = wanted
    wanted === nothing && return
    controls = @lock WgpuMakie.FIGURE_LOCK begin
        controls = plot_editor(figure).figure
        Makie.resize!(controls.scene, size_of_editor...)
        Makie.update_state_before_display!(controls)
        controls
    end
    display!(window, window.editor, controls; toolbar=false)
end

# Show `figure` in the drawing: WgpuMakie gives the messages that draw it, which go to the client. The screen of the drawing stays from one figure to the next, so
# WgpuMakie can turn the figure before into this one, which takes the seconds of `transition`.
function display!(window::PlotWindow, drawing::Drawing, figure; toolbar=true)::Nothing
    @lock WgpuMakie.FIGURE_LOCK begin
        drawing.screen === nothing && open_screen!(window, drawing; toolbar)
        drawing.screen.config.transition = transition(window.plot)
        ## The figure keeps its limits, which have the zoom of the view.
        display(drawing.screen, figure; update=false)
    end
    return nothing
end
# How many seconds one figure takes to turn into the next: the state `plot_transition_s` of the view, or, while it is `nothing`, the setting of the project with this name.
function transition(plot::OpenPlot)::Float64
    own = plot.workspace["views/$(plot.view)/state/plot_transition_s"]
    return own === nothing ? plot.workspace.config.plot_transition_s : own
end
function open_screen!(window::PlotWindow, drawing::Drawing; toolbar::Bool)
    (; plot) = window
    number, editor = Int(rand(UInt32)), drawing === window.editor
    screen = WgpuMakie.Screen(; toolbar) do bytes
        ## A screen that was closed sends nothing more.
        @lock plot.lock drawing.number == number && send(window.window, Draw(number, editor, bytes))
        editor || tell_status!(window)
    end
    @lock plot.lock drawing.number, drawing.screen = number, screen
end

# ## The size
#
# The state `size` alone says how large the figure is. Each viewer also tells Makie the size that it has, which can be an old one: while the
# user resizes the window on a computer, the viewer on a phone is a few sizes behind.
figure_size(plot::OpenPlot)::Vector{Int} = plot.workspace["views/$(plot.view)/state/size"]
function follow_size!(plot::OpenPlot, figure)
    area = Makie.events(figure.scene).window_area
    Makie.on(area; priority=typemax(Int)) do given
        wanted = figure_size(plot)
        isempty(wanted) || Makie.widths(given) == wanted || (area[] = Makie.Rect2i(0, 0, wanted...))
        return Makie.Consume(false)
    end
end
function take_size!(plot::OpenPlot)
    wanted, figure = figure_size(plot), plot.figure
    (figure === nothing || isempty(wanted) || collect(size(figure.scene)) == wanted) && return
    foreach(tell_status!, shown_windows(plot))
    @lock WgpuMakie.FIGURE_LOCK Makie.events(figure.scene).window_area[] = Makie.Rect2i(0, 0, wanted...)
    return
end

# ## The zoom
#
# The state `limits` gives each axis the limits of its last zoom or pan, and each zoom, pan or reset
# changes the state. Makie zooms and pans the axes, so the state follows the limits that Makie aims
# for, `targetlimits`; a reset brings back the limits that Makie computed from the data, and removes
# the axis from the state.
chosen_limits(plot::OpenPlot)::Dict{String,Vector{Float64}} = plot.workspace["views/$(plot.view)/state/limits"]

# Save each zoom, pan and reset of the axes of `figure` from now on. The axes have the limits that Makie
# computed from the data at this moment.
function follow_limits!(plot::OpenPlot, figure)
    for axis in figure.content
        axis isa Makie.Axis || continue
        followed = haskey(plot.automatic, axis)
        plot.automatic[axis] = axis.targetlimits[]
        followed && continue
        Makie.on(axis.targetlimits) do target
            plot.takes_limits && return
            saved = chosen_limits(plot)
            if isapprox(target, plot.automatic[axis])
                delete!(saved, place(axis))
            else
                (x0, y0), (x1, y1) = minimum(target), maximum(target)
                saved[place(axis)] = [x0, y0, x1, y1]
            end
            save_limits!(plot, saved)
        end
    end
end

function save_limits!(plot::OpenPlot, limits)
    plot.limits = limits
    plot.workspace["views/$(plot.view)/state/limits"] = limits
end

# Give the axes of the figure the state `limits` of the view, if it is another one than they have, such as after a script wrote it.
# The plot doesn't write these limits back: by then, the user can have zoomed further.
function take_limits!(plot::OpenPlot, figure=plot.figure)
    figure === nothing && return
    @lock WgpuMakie.FIGURE_LOCK begin
        limits = chosen_limits(plot)
        limits == plot.limits && return
        plot.limits, plot.takes_limits = copy(limits), true
        try
            for axis in figure.content
                axis isa Makie.Axis || continue
                target = haskey(limits, place(axis)) ? area(limits[place(axis)]) : get(plot.automatic, axis, axis.targetlimits[])
                isapprox(target, axis.targetlimits[]) || (axis.targetlimits[] = target)
            end
        finally
            plot.takes_limits = false
        end
    end
    return
end

# ## The selection
#
# The user draws a rectangle with a tool of WgpuMakie, in any window. The state `selection` saves it, and the data in it becomes the output `selection`:
#
#     the user drags ──▶ WgpuMakie.selection(figure) ──▶ views/<view id>/state/selection ──▶ selected_data ──▶ views/<view id>/output/selection
#                                      ▲                      │
#                                      └── take_rectangle! ◀──┘    also for a new figure, after the items changed
#
# TODO: when a script or another view changes a selection that the plot shares, the figure keeps its rectangle.
function follow_rectangle!(plot::OpenPlot, figure)
    Makie.on(WgpuMakie.selection(figure)) do selected
        saved = Dict{String,Vector{Float64}}()
        selected === nothing || (saved[place(selected.axis)] = [minimum(selected.limits)..., maximum(selected.limits)...])
        saved == rectangle(plot) || (plot.workspace["views/$(plot.view)/state/selection"] = saved)
    end
end
# The rectangle that the user drew, or `NO_RECTANGLE` if there is none, or if a script selected items. It is the value in the workspace itself, which `pick!` replaces at each
# new pick, and nothing may change it.
function rectangle(plot::OpenPlot)::Dict{String,Vector{Float64}}
    (; view_table) = plot.workspace
    picked = @lock view_table.lock haskey(view_table.views, plot.view) ? get(view_table.values, state_address(selection_id(view_table.views[plot.view], plot.view)), nothing) : nothing
    return picked isa Dict{String,Vector{Float64}} ? picked : NO_RECTANGLE
end
const NO_RECTANGLE = Dict{String,Vector{Float64}}()

# Show the rectangle in the figure, and select the data in it, if the figure is another one than before, or if the user or a script gave a rectangle since then.
function take_rectangle!(plot::OpenPlot)
    (; workspace, figure) = plot
    figure === nothing && return
    ## The user draws a rectangle with this lock, so none comes between the read and the change of the figure.
    axis, wanted, is_new = @lock WgpuMakie.FIGURE_LOCK begin
        wanted, (before, taken) = rectangle(plot), plot.selected_in
        axis = axis_at(figure, wanted)
        ## The same rectangle can come again after a script selected items, so an equal one can be new.
        is_new = before !== figure || taken !== wanted
        if is_new
            shown = WgpuMakie.selection(figure)
            limits = axis === nothing ? nothing : (; axis, limits=area(wanted[place(axis)]))
            shown[] == limits || (shown[] = limits)
        end
        axis, wanted, is_new
    end
    is_new || return
    plot.selected_in = (figure, wanted)
    ## Without a rectangle, the selection is the one that a script or `follow_rectangle!` assigned.
    isempty(wanted) && return
    ## A plot that draws its own selection would select again, without end.
    own = workspace["views/$(plot.view)/output/selection"].id
    any(x -> x == own || startswith(x, "$own/"), plot.drawn) && return
    select!(workspace, plot.view, axis === nothing ? String[] :
        (items = first(arguments(DataBrowserAPI.output, workspace, something(view_to_run(workspace, plot.view), current_view(workspace, plot.view)))); @lock(WgpuMakie.FIGURE_LOCK, selected_data(axis, area(wanted[place(axis)]), identity.(items)))))
    return
end

# An edit in the plot editor draws a new plot in the figure, and becomes the code of the view, in a file, so that a new figure, such as for other items, draws it too. `source` holds the
# plot of the figure, and `files` its file. A view without a file, such as one that a script gave a plot, gets
# a new file at its first edit.
function save_edits!(plot::OpenPlot, figure, source, files)
    (; workspace, view) = plot
    Makie.on(source) do edited
        ## Between two steps of the editor's timeline, the figure can show a plot that is no `Graphic`.
        edited isa Graphic || return
        ## Grafico has drawn the edited plot and reset the limits of its axes. An edit can also add axes, or
        ## move an axis to another place in the figure, such as when a color adds a colorbar beside it.
        follow_limits!(plot, figure)
        isempty(plot.limits) || save_limits!(plot, Dict{String,Vector{Float64}}())
        ## A workspace that saves nothing writes no file either.
        ## TODO: once `workspace.config.save` becomes `true`, save the plots that were edited before.
        code = saves(workspace) ? faithful_code(edited) : nothing
        if code === nothing
            ## A file would give another plot after a reopen, so the
            ## view keeps the plot itself as its code, in memory, as before its first edit.
            saves(workspace) && @warn "The plot of view '$view' uses values that its code cannot show, such as a table made outside `@plot`: it is kept until the workspace closes, and not saved to a file"
            own!(() -> replace_plot!(workspace, view, edited), plot)
            files = String[]
            return
        end
        file = isempty(files) ? unused_plot_file(workspace, view) : only(files)
        own!(plot) do
            workspace["files/$file"] = code
            isempty(files) && replace_plot!(workspace, view, Address("files/$file"))
        end
        files = [file]
    end
end
# Put `plot` in the place of the picked plot in the code of the `GraficoView` with the id `view`, and keep it picked.
function replace_plot!(workspace, view::String, plot::Union{Address,Graphic})
    (; code, choice) = current_view(workspace, view).view
    code isa Vector || return workspace["views/$view/code"] = plot
    at = something(findfirst(==(choice), choice_labels(code)), 1)
    plots = Union{Address,Graphic}[n == at ? plot : other for (n, other) in enumerate(code)]
    workspace["views/$view/code"] = plots
    workspace["views/$view/state/choice"] = choice_labels(plots)[at]
end

# A client offers the labels of the plots that fit the items as the values of the state `plot` of
# a `MakieView`, which the state `plots` holds. A `GraficoView` draws a plot made by `@plot`.
offer!(workspace, view::String, ::MakieView, labels::Vector{String}) =
    labels == workspace["views/$view/state/plots"] || (workspace["views/$view/state/plots"] = labels)
offer!(workspace, view::String, ::GraficoView, labels::Vector{String}) = nothing

end
