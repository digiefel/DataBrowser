# The plot windows of the clients: each window of a client that shows a `MakieView` or a
# `GraficoView` has a figure of its own here, and the client draws it with the viewer of WgpuMakie.
# A window reads, follows and writes the address of the output of its view, `view/<id>/output`,
# and names itself with an id of its own choice, such as `w`:
#
#     subscribe view/<id>/output as w, with its size  ──▶ opens the window, with a figure of its own, and then
#                                                          gives the status and the new messages at each change
#     read view/<id>/output as w, from N               ──▶ the status, and the messages from the Nth
#     write view/<id>/output as w: confirmed, input
#       or the size                                    ◀── what the viewer has drawn, a message of
#                                                          the viewer, or the new size of the window
#     unsubscribe                                      ──▶ closes the window, and deletes its figure
#
# A window of a `GraficoView` also has a plot editor, a second figure whose controls Grafico draws with Makie. The client
# shows it beside the first one while the status of the window says `editing`, and uses it with the same
# messages, at the address `view/<id>/output/editor`:
#
#     ┌──────────────────────┬─────────────┐
#     │ view/<id>/output     │ …/editor    │
#     │ figure of the plot   │ plot editor │
#     └──────────────────────┴─────────────┘
#
# A window of a `GraficoView` that has no plot yet draws an empty one, with the plot editor open,
# for the user to build. The first edit writes the code to a new file, such as `plots/grafico1.jl`,
# which the state `file` names.
#
# Each message builds on those before it, so the client applies all of them, in order. The host
# keeps a message until the client confirms it. A new figure starts with messages that draw all of
# it, and the host then drops the messages of the figure before it.
# While the client has messages to confirm, WgpuMakie combines the changes of the figure into one update,
# and sends it when the client can keep up.
#
# DEPRECATED: a plot window is the one place where a view has an address protocol of its own. Every
# other view gives its output at `view/<id>/output`, and a client reads that output, and any piece of
# it at the address that continues into it, with the same `read`, `subscribe` and `write!` as any
# value of the workspace. A plot window instead names itself with `window`, opens with a subscription
# whose `part` holds its size, and reads and writes messages that only this file understands.
# TODO: give plots an output as every other view has: the figure, or what a client needs to draw it,
# with the size of the window as a state of the read, and the messages of the viewer as a value of
# the workspace that a client writes. Then remove `client_window`, the field `window` of the
# messages of the runtime interface, and this protocol.
module DataBrowserPlotsWgpuMakieExt

import DataBrowserAPI, DataBrowserCore, DataBrowserPlots, WgpuMakie
using DataBrowserCore: subscribe, views, write!
using DataBrowserCore.CodeRevisions: code_revision
using DataBrowserCore.Workspace: CODE_CHANGED, current_view, items, label, revision, saves, shows!
using DataBrowserPlots: ItemPlot, MakieView, GraficoView, faithful_code, fitting, item_error, unused_plot_file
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

# A figure that the viewer of a client draws from messages: the figure of the plot, or its plot editor.
mutable struct Drawing
    # In logical pixels. The client alone knows the pixels of its screen.
    size::Tuple{Int,Int}
    # The messages that the client has not confirmed, and the number of messages before them.
    const messages::Vector{Vector{UInt8}}
    dropped::Int
    # The number of messages before those of the current figure.
    start::Int
    screen::Union{Nothing,WgpuMakie.Screen}
    # The input for the current figure that came before `screen` was set; see `accept_input!`.
    const early_input::Vector{Vector{UInt8}}
    # Increases at each new message and each new status. The function `tell` of the subscription that opened the drawing then gets
    # the status and the messages after the first `told`, which it already has. So a client needs no read, and shows a change
    # after one trip of the connection instead of two. `telling` keeps the messages in their order.
    revision::Int
    const tell::Any
    told::Int
    const telling::ReentrantLock
end
Drawing(size::Tuple{Int,Int}, tell) = Drawing(size, Vector{UInt8}[], 0, 0, nothing, Vector{UInt8}[], 0, tell, 0, ReentrantLock())
total(drawing::Drawing) = drawing.dropped + length(drawing.messages)

# The plot that a window drew, or tried to draw, the world counter of Julia at that time, which a new method increases, and the
# hash of the code of the plot, empty until `follow_code!` has computed it.
mutable struct DrawnCode
    const plot::ItemPlot
    const world::UInt
    hash::String
end

mutable struct PlotWindow
    # The id of the window, which the client chose, and the id of the view that it shows.
    const id::String
    const view::String
    # A random number for this opening of the window, which tells a client that a host that started
    # again, or a window opened again under the same id, counts its messages from 0.
    const opened::UInt32
    const figure::Drawing
    # The plot editor of a `GraficoView`, while the client shows it.
    editor::Union{Nothing,Drawing}
    # `failed` holds the label and the error of the items that failed, 100 at most, and `failures` counts them all.
    status::@NamedTuple{state::String, message::String, failed::Vector{Tuple{String,String}}, failures::Int}
    # Whether the client should show the plot editor. The next figure, such as for other items, keeps it as
    # the user left it. It opens by itself once for each plot that has no lines yet, such as a new
    # one: `opened_for` is the last plot that it opened for.
    editing::Bool
    opened_for::Any
    # Wakes the task of the window, which alone builds and closes its figures.
    const wake::Base.Event
    @atomic closed::Bool
    subscriptions::Vector{Any}

    # The fields below belong to the task of the window, and to `own!`, which holds `owning`.
    # The stamp of the view, as `stamp` gives it, when the window last read the view.
    read_at::Union{Nothing,Tuple{Int,UInt,Any,Vector{String}}}
    const owning::ReentrantLock
    # The plot of the figure, an `ItemPlot` or a plot made by `@plot`.
    plot::Any
    # The code of the plot of a `MakieView`, and whether it is other code now, so that the window has to draw again.
    @atomic drawn::Union{Nothing,DrawnCode}
    @atomic outdated::Bool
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
function PlotWindow(id::String, view::String, size::Tuple{Int,Int}, tell)
    loading = (; state="loading", message="", failed=Tuple{String,String}[], failures=0)
    return PlotWindow(id, view, rand(UInt32), Drawing(size, tell), nothing, loading, false, nothing, Base.Event(true), false, [],
        nothing, ReentrantLock(), nothing, nothing, false, nothing, "", nothing, Dict{String,Vector{Float64}}(), IdDict{Makie.Axis,Makie.Rect2d}(), false)
end
# The windows of one server.
struct PlotWindows
    workspace::Any
    lock::ReentrantLock
    windows::Dict{String,PlotWindow}
    # Wakes the task that follows the code of the plots.
    code::Base.Event
    closed::Threads.Atomic{Bool}
end

function DataBrowserPlots.plot_windows(workspace)
    windows = PlotWindows(workspace, ReentrantLock(), Dict{String,PlotWindow}(), Base.Event(true), Threads.Atomic{Bool}(false))
    every() = @lock windows.lock collect(values(windows.windows))
    ## The workspace wakes this task after each definition of a method, such as an edit of the
    ## project that Revise loads. Each window then draws again when its plot or its code is another one.
    errormonitor(Threads.@spawn while !windows.closed[]
        @lock CODE_CHANGED wait(CODE_CHANGED)
        foreach(window -> notify(window.wake), every())
        notify(windows.code)
    end)
    errormonitor(Threads.@spawn while !windows.closed[]
        wait(windows.code)
        foreach(window -> Base.invokelatest(follow_code!, window), every())
    end)
    return windows
end

# The window `id` of a client, as the target of its messages.
struct ClientWindow
    windows::PlotWindows
    id::String
end
DataBrowserPlots.client_window(windows::PlotWindows, id::AbstractString) = ClientWindow(windows, String(id))

# The id of the view whose output is at `address`, such as `plot` for `view/plot/output`, and whether the
# address is the one of its plot editor, such as `view/plot/output/editor`.
function viewed(address::AbstractString)::Tuple{String,Bool}
    found = match(r"^view/(.+)/output(/editor)?$", address)
    found === nothing && error("A plot window shows the output of a view, at `view/<id>/output`, and not '$address'")
    return String(found[1]), found[2] !== nothing
end

# The window that the client opened as `target` for the view at `address`, and its figure there.
function opened_drawing(target::ClientWindow, address::AbstractString)::Tuple{PlotWindow,Drawing}
    view, is_editor = viewed(address)
    window = @lock target.windows.lock get(target.windows.windows, target.id, nothing)
    drawing = window === nothing || window.view != view ? nothing : is_editor ? window.editor : window.figure
    drawing === nothing && error("No window '$(target.id)' shows '$address': a subscription to the address opens it")
    return window, drawing
end

# Give the drawing a new revision, and tell it to the subscription that opened it.
function changed(windows::PlotWindows, window::PlotWindow, drawing::Drawing)
    @lock windows.lock drawing.revision += 1
    (@atomic window.closed) || tell(windows, window, drawing)
end
function tell(windows::PlotWindows, window::PlotWindow, drawing::Drawing)
    @lock drawing.telling begin
        reply = @lock windows.lock begin
            from, drawing.told = drawing.told, total(drawing)
            shown(window, drawing, from)
        end
        drawing.tell(reply)
    end
    return nothing
end

# The subscription that closes the window `window`, or only its plot editor `editor`, when it ends.
struct PlotWatch
    windows::PlotWindows
    window::PlotWindow
    editor::Union{Nothing,Drawing}
end
function Base.close(watch::PlotWatch)
    (; windows, window, editor) = watch
    editor === nothing && return close!(windows, window)
    @lock windows.lock window.editor === editor && (window.editor = nothing)
    notify(window.wake)
    return nothing
end

function DataBrowserCore.subscribe(f, target::ClientWindow, address::AbstractString; width, height)::PlotWatch
    (; windows, id) = target
    view, is_editor = viewed(address)
    size = size_of(width, height)
    if is_editor
        window, _ = opened_drawing(target, "view/$view/output")
        has_editor(current_view(windows.workspace, view), view)
        editor = Drawing(size, f)
        @lock windows.lock window.editor = editor
        tell(windows, window, editor)
        notify(window.wake)
        return PlotWatch(windows, window, editor)
    end
    window = open!(windows, id, view, size, f)
    tell(windows, window, window.figure)
    return PlotWatch(windows, window, nothing)
end

# The status of the window, and the messages from the `from`th, counted from 0, of the opening
# `opened` of the window. A client that has none of the messages of the current figure, or has
# messages of another opening, as after a restart of the host, gets them from `start`, for a new viewer.
function Base.read(target::ClientWindow, address::AbstractString; from::Integer=0, opened::Integer=-1, _...)
    window, drawing = opened_drawing(target, address)
    return @lock target.windows.lock shown(window, drawing, opened == window.opened ? from : 0)
end
function shown(window::PlotWindow, drawing::Drawing, from::Integer)
    count, status = total(drawing), window.status
    first = from > count ? drawing.dropped : max(from, drawing.dropped)
    messages = drawing.messages[first-drawing.dropped+1:end]
    ## A later revision is on its way while the task draws the figure, or while the figure takes a new size.
    working = status.state == "loading" ||
        (status.state == "drawn" && drawing.screen !== nothing && size(drawing.screen.scene) != drawing.size)
    return (; kind="messages", revision=drawing.revision, working, window.opened, start=drawing.start,
        range=first+1:count, total=count, messages, status..., window.editing)
end

# A write of the client: `confirmed`, the number of messages that its viewer has drawn; `input`,
# a message of its viewer, such as a turn of the mouse wheel; `width` and `height`, the size at which
# the next figure starts; or `editing`, whether the window shows its plot editor. A write can hold
# several of them. `confirmed` and `input` come with `opened`, and a client that has not read the window since
# it opened again, as after a restart of the host, changes nothing.
function DataBrowserCore.write!(target::ClientWindow, address::AbstractString, value::AbstractDict)
    windows = target.windows
    window, drawing = opened_drawing(target, address)
    current = get(value, "opened", -1) == window.opened
    if current && haskey(value, "confirmed")
        @lock windows.lock begin
            confirmed = clamp(Int(value["confirmed"]) - drawing.dropped, 0, length(drawing.messages))
            deleteat!(drawing.messages, 1:confirmed)
            drawing.dropped += confirmed
        end
        confirm!(windows, drawing)
    end
    if current && haskey(value, "input")
        input = Vector{UInt8}(value["input"])
        ## The client shows a figure from its first messages, while the task of the window still
        ## prepares its axes, so the input waits for `accept_input!`. A client that has
        ## confirmed no message of the figure still shows the one before it, which is closed.
        screen = @lock windows.lock begin
            drawing.screen === nothing && drawing.dropped > drawing.start && push!(drawing.early_input, input)
            drawing.screen
        end
        screen === nothing || WgpuMakie.receive!(screen, input)
    end
    if haskey(value, "width")
        ## The viewer itself tells its figure about a new size, as input.
        @lock windows.lock drawing.size = size_of(value["width"], value["height"])
    end
    if haskey(value, "editing")
        has_editor(current_view(windows.workspace, window.view), window.view)
        @lock windows.lock window.editing = value["editing"]
        changed(windows, window, window.figure)
    end
    return nothing
end

# Give the drawing its `screen`, whose figure is ready for the input of the client, after the input
# that came while the window prepared the figure, such as a zoom of a plot that had just appeared.
function accept_input!(windows::PlotWindows, drawing::Drawing, screen::WgpuMakie.Screen)
    while true
        input = @lock windows.lock begin
            isempty(drawing.early_input) && (drawing.screen = screen; break)
            popfirst!(drawing.early_input)
        end
        WgpuMakie.receive!(screen, input)
    end
    ## The client can have confirmed messages before the drawing had its screen.
    confirm!(windows, drawing)
end

# Tell the figure of `drawing` how many of its messages the client has confirmed.
function confirm!(windows::PlotWindows, drawing::Drawing)
    screen, count = @lock windows.lock drawing.screen, drawing.dropped - drawing.start
    screen === nothing || WgpuMakie.confirm!(screen, count)
end

# The size that a client gives, in logical pixels.
size_of(width, height) = (max(1, Int(width)), max(1, Int(height)))

# The place of the cache whose items stay in memory while the window shows them; see `shows!`.
place(window::PlotWindow) = "view/$(window.view)/output in the window $(window.id)"

# Show the view `view`, a `MakieView` or a `GraficoView`, in the window `id`: the figure of what
# `output` gives for it. A window that is open under the same id closes first. `tell` gets each
# new revision of the window.
function open!(windows::PlotWindows, id::String, view::String, size::Tuple{Int,Int}, tell)::PlotWindow
    workspace = windows.workspace
    haskey(views(workspace), view) || error("The workspace has no view '$view'")
    shows_figures(current_view(workspace, view), view)

    window = PlotWindow(id, view, size, tell)
    before = @lock windows.lock begin
        before = get(windows.windows, id, nothing)
        windows.windows[id] = window
        before
    end
    before === nothing || close!(windows, before)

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
                Base.invokelatest(show_editor!, windows, window)
            catch error
                ## The view can go away together with its window while the window draws it.
                (@atomic window.closed) && break
                @error "Failed to draw the plot window '$id'" exception = (error, catch_backtrace())
                window.read_at = nothing
                clear!(windows, window.figure)
                status!(windows, window, "failed"; message=first_line(error))
            end
        end
        clear!(windows, window.figure)
        window.edited === nothing || clear!(windows, first(window.edited))
        window.following === nothing || close(window.following)
        shows!(workspace, place(window), String[])
    end)
    ## The window makes a new figure when the output of the view changes, and gives new limits to the
    ## open figure (see `take_limits!`).
    woken = [subscribe(_ -> notify(window.wake), workspace, "view/$view/output"),
        subscribe(_ -> notify(window.wake), workspace, "view/$view/state/limits")]
    ## The window can close before it has its subscriptions.
    closed = @lock windows.lock (append!(window.subscriptions, woken); @atomic window.closed)
    closed && foreach(close, woken)
    return window
end

# A plot window shows the figure of a `MakieView` or a `GraficoView`.
shows_figures(::Union{MakieView,GraficoView}, view::AbstractString) = nothing
shows_figures(declared, view::AbstractString) =
    error("The view '$view' is a $(nameof(typeof(declared))), and a plot window shows a MakieView or a GraficoView")

# Only a `GraficoView` has a plot editor: Grafico keeps the definition of its plot, so it can change the plot and
# save the edits as code. The figure of a `MakieView` comes from a function of the project.
has_editor(::GraficoView, view::AbstractString) = nothing
has_editor(declared, view::AbstractString) =
    error("The view '$view' is a $(nameof(typeof(declared))), and only a GraficoView has a plot editor")

first_line(error) = String(first(split(sprint(showerror, error), '\n')))

# Give the window a new status, and a new revision. `failed` holds the ids of the items that failed.
function status!(windows::PlotWindows, window::PlotWindow, state::String; message="", failed=String[])
    workspace = windows.workspace
    explain(x) = (label(workspace, x), item_error(workspace, x))
    status = (; state, message, failed=Tuple{String,String}[explain(x) for x in first(failed, 100)], failures=length(failed))
    status == window.status && return
    @lock windows.lock window.status = status
    changed(windows, window, window.figure)
end

# Close the figure of the drawing, and drop its messages.
function clear!(windows::PlotWindows, drawing::Drawing)
    screen = @lock windows.lock begin
        screen, drawing.screen = drawing.screen, nothing
        drawing.start = drawing.dropped = total(drawing)
        empty!(drawing.messages)
        empty!(drawing.early_input)
        screen
    end
    screen === nothing || close(screen)
end

# The revision of all that the figure is made from: of the view, the file of its plot, and for a `MakieView` the plot that
# draws its items and the labels of the plots that fit them. The window reads the view again when one of them is another
# than at its last read. The text of the file stands for its revision, which follows a write only once
# the folder monitor has seen it. A `MakieView` looks for its plot
# again, because the project can give another one under the same label.
function stamp(workspace, window::PlotWindow)::Tuple{Int,UInt,Any,Vector{String}}
    file, viewed = window.followed, current_view(workspace, window.view)
    plot, labels = window.plot, String[]
    viewed isa MakieView && ((; plot, labels) = fitting(workspace, items(workspace, viewed.items), viewed.plot))
    return (revision(workspace, "view/$(window.view)/output"), isempty(file) ? UInt(0) : hash(read(workspace, "file/$file").text), plot, labels)
end

# The hash of the code of the functions that draw a plot, and the world counter that it holds for. The hash covers all code that
# the functions can reach, also in packages that the user develops, and all constants that this code reads, so it can take
# seconds. A new method anywhere in Julia can change it, as each edit in the plot editor, each function defined in a REPL
# and each file that Revise loads makes one. So a window shows its plot first, and `follow_code!` computes the hash
# afterwards, on a task of its own.
# TODO: a plot made by `@plot` can hold functions too, such as one in its mapping; follow them without
# hashing the data that the plot holds, and without delaying each edit.
drawing_code(plot::ItemPlot)::Tuple{String,UInt} = @lock DRAWING_CODE begin
    codes, world = DRAWING_CODE[], Base.get_world_counter()
    codes.world == world || (empty!(codes.hashes); codes.world = world)
    get!(() -> code_revision(Any[plot.setup, plot.draw]).hash, codes.hashes, (plot.setup, plot.draw)), world
end

# The hash of the code of each plot, by its functions. Several windows can show one plot, so the hashes stay until
# a new method changes the world counter of Julia.
mutable struct DrawingCodes
    world::UInt
    const hashes::Dict{Tuple{Any,Any},String}
end
const DRAWING_CODE = Base.Lockable(DrawingCodes(0, Dict()))

# Let the window draw again if the code of its plot is no longer the code that drew it.
function follow_code!(window::PlotWindow)
    drawn = @atomic window.drawn
    drawn === nothing && return
    hash, world = drawing_code(drawn.plot)
    ## The first hash is that of the code that drew the figure, unless a method was defined in between. The window
    ## then draws once more, as nothing tells whether that method changed the plot.
    same = isempty(drawn.hash) ? world == drawn.world : hash == drawn.hash
    drawn.hash = hash
    same && return
    @atomic window.outdated = true
    notify(window.wake)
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

# Read the view again and draw a new figure if the view, its plot, or the file or the code of its plot changed since the
# last read. Otherwise, only the limits can have changed, and the open figure takes them.
function draw!(windows::PlotWindows, window::PlotWindow)
    workspace, view, id = windows.workspace, window.view, window.id
    outdated = @atomicswap window.outdated = false
    !outdated && @lock(window.owning, stamp(workspace, window) == window.read_at) && return take_limits!(workspace, window)
    world, at = Base.get_world_counter(), stamp(workspace, window)
    @atomic window.drawn = at[3] isa ItemPlot ? DrawnCode(at[3], world, "") : nothing
    draw_figure!(windows, window, at)
    notify(windows.code)
end
function draw_figure!(windows::PlotWindows, window::PlotWindow, at)
    workspace, view, id = windows.workspace, window.view, window.id
    ## Each window makes a figure of its own, laid out for its size, which the viewer then
    ## zooms and the plot editor changes. So the window calls `output` of the view itself, with
    ## the current states, and leaves alone the output that the workspace keeps for scripts at
    ## `view/<id>/output`: that output is one figure for every reader, and kept unchanged.
    ## Meanwhile, the client shows that the window loads. A figure that is there stays until the next one is ready,
    ## and a message about the items before goes away: it says nothing about these.
    status!(windows, window, "loading")
    local viewed
    found = try
        viewed = current_view(workspace, view)
        @lock WgpuMakie.FIGURE_LOCK DataBrowserAPI.output(workspace, viewed)
    catch error
        (@atomic window.closed) && return
        @error "Failed to draw the view '$view' in the plot window '$id'" exception = (error, catch_backtrace())
        window.read_at = at
        clear!(windows, window.figure)
        return status!(windows, window, "failed"; message=first_line(error))
    end
    window.plot = found.plot
    follow!(workspace, window, isempty(found.files) ? "" : only(found.files))
    window.read_at = (at[1], stamp(workspace, window)[2:4]...)
    ## The data of the items of the plot stays in the cache while the window shows them.
    shows!(workspace, place(window), [found.drawn; found.waiting])
    offer!(workspace, window, viewed, found.labels)
    clear!(windows, window.figure)
    found.figure === nothing && return status!(windows, window, isempty(found.waiting) ? "no plot" : "loading";
        message=isempty(found.waiting) ? found.message : "Waiting for $(length(found.waiting)) of $(length(found.waiting) + length(found.drawn)) items", found.failed)
    source = graphic(found.figure)
    ## A plot without lines is there for the user to build.
    if source !== nothing && isempty(source[].lines) && found.plot !== window.opened_for
        window.editing, window.opened_for = true, found.plot
    end
    screen = display!(windows, window, window.figure, found.figure)
    restore_limits!(workspace, window, found.figure)
    source === nothing || save_edits!(workspace, window, found.figure, source, found.files)
    accept_input!(windows, window.figure, screen)
    status!(windows, window, "drawn"; found.failed)
end

# Show `figure` in the drawing: WgpuMakie gives the messages that draw it, which the drawing keeps for the client.
function display!(windows::PlotWindows, window::PlotWindow, drawing::Drawing, figure; options...)::WgpuMakie.Screen
    start = drawing.start
    return WgpuMakie.display_in_client(figure; size=drawing.size, options...) do bytes
        ## A figure that was replaced sends nothing more.
        added = @lock windows.lock drawing.start == start && !(@atomic window.closed) && (push!(drawing.messages, bytes); true)
        added && changed(windows, window, drawing)
    end
end

# Show the controls of the plot editor for the present figure, if the client asks for them. The editor of
# the figure before closes, or the one that the client no longer shows.
function show_editor!(windows::PlotWindows, window::PlotWindow)
    drawing, screen = @lock windows.lock window.editor, window.figure.screen
    window.edited == (drawing, screen) && return
    window.edited === nothing || clear!(windows, first(window.edited))
    window.edited = nothing
    (drawing === nothing || screen === nothing) && return
    window.edited = (drawing, screen)
    @lock WgpuMakie.FIGURE_LOCK begin
        controls = plot_editor(screen.figure).figure
        accept_input!(windows, drawing, display!(windows, window, drawing, controls; toolbar=false))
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

# Close `window`, unless it closed already. Its task then closes its figure.
function close!(windows::PlotWindows, window::PlotWindow)
    subscriptions = @lock windows.lock begin
        (@atomic window.closed) && return nothing
        @atomic window.closed = true
        get(windows.windows, window.id, nothing) === window && delete!(windows.windows, window.id)
        copy(window.subscriptions)
    end
    foreach(close, subscriptions)
    notify(window.wake)
    return nothing
end

# Close every window, as the server closes, and end the task that follows the code.
function Base.close(windows::PlotWindows)
    windows.closed[] = true
    foreach(window -> close!(windows, window), @lock(windows.lock, collect(values(windows.windows))))
    @lock CODE_CHANGED notify(CODE_CHANGED)
    notify(windows.code)
    return nothing
end

end
