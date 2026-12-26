# Pictures of the views, so that an agent sees what it made (`AgentInterface.jl`). A view is drawn by the page of a
# client, so the host opens a window of the desktop app that nobody sees, with the same page. The page draws one view at a
# time, and the desktop app takes a picture of it:
#
#     host ── the address `pictures` gets a new revision: the view, and its size ──▶ page of the hidden window
#     host ◀── the request `picture.ready`: the view is drawn, with the errors ───── page of the hidden window
#     host ── the request `window.picture` ──▶ desktop app
#     host ◀── a PNG file ──────────────────── desktop app
#
# The windows of the user take no part in it, so it doesn't matter what they show. The hidden window opens for the first
# picture. It takes memory, so it closes when no agent has asked for a while.

# The size of the hidden window, which is also the largest size of a picture, in pixels of the page.
const PICTURE_LIMIT = (1600, 1200)
# The hidden window closes this many seconds after the last picture.
const PICTURE_WINDOW_IDLE = 60
# How long the host waits for the page, in seconds. The page answers within 10 seconds of its start, also when the view is
# not finished.
const PICTURE_WAIT = 30

"""
    Pictures(workspace)

What a server offers at the address `pictures`, for its hidden window. A read gives what the page has to draw as JSON
text, with the id of the `view`, `width` and `height`, or an empty text. The request `picture.ready` says that the page has
drawn it.
"""
mutable struct Pictures
    const workspace::Any
    # Julia deletes the folder of the files when it ends.
    const folder::String
    # The address of the server, once it runs.
    address::String
    # Whoever holds it opens the window, asks for a picture or closes the window.
    const turn::ReentrantLock
    # The desktop app that holds the hidden window, and the number of the window in it.
    window::Union{Nothing,Tuple{DesktopApp,Int}}
    closing::Timer
    # `lock` guards the fields below: what the page has to draw, how often that changed, the function that tells the page,
    # and what the page answers.
    const lock::ReentrantLock
    asked::String
    revision::Int
    tell::Any
    ready::Channel{Dict{String,Any}}
end
Pictures(workspace) = Pictures(workspace, mktempdir(), "", ReentrantLock(), nothing, Timer(0), ReentrantLock(), "", 0, Returns(nothing), Channel{Dict{String,Any}}(1))

# The subscription of the page. The page connects again after a lost connection, so the last subscription counts.
struct PicturesSubscription end
Base.close(::PicturesSubscription) = nothing
function DataBrowserCore.subscribe(f, pictures::Pictures, address::AbstractString; _...)
    f(@lock pictures.lock (pictures.tell = f; pictures.revision))
    return PicturesSubscription()
end

Base.read(pictures::Pictures, address::AbstractString; _...) =
    @lock pictures.lock (; kind=:text, text=pictures.asked, revision=pictures.revision, working=false)

function request(pictures::Pictures, address::AbstractString, name::AbstractString, arguments)
    name == "picture.ready" || error("The host has no request '$name' at 'pictures'")
    ## A page that was too slow may answer when the host already asks for another picture.
    @lock pictures.lock arguments["revision"] == pictures.revision && isopen(pictures.ready) && put!(pictures.ready, arguments)
    return nothing
end

"""
    picture(pictures::Pictures, view, width, height) -> (; bytes, complete, errors)

Draw the view with the id `view` at this size, in pixels of the page, and give its picture as a PNG file: `bytes`.
`complete` is false if the view still waited for something, such as an item that is processed. `errors` holds the errors of
the page, which include those of the mods.
"""
function picture(pictures::Pictures, view::AbstractString, width::Int, height::Int)
    @lock pictures.turn begin
        close(pictures.closing)
        try
            ready = Channel{Dict{String,Any}}(1)
            revision, tell = @lock pictures.lock begin
                pictures.asked, pictures.ready = JSON.json((; view, width, height)), ready
                pictures.revision += 1
                pictures.revision, pictures.tell
            end
            ## The page of a new window finds the view at its first read.
            window_open(pictures.window) ? tell(revision) : open_window!(pictures)
            late = Timer(_ -> close(ready), PICTURE_WAIT)
            answer = try
                take!(ready)
            catch
                error("The hidden window did not draw the view within $PICTURE_WAIT seconds. Ask again.")
            finally
                close(late)
            end
            bytes = take_picture(pictures.window, width, height)
            ## The page may still draw this view later, so the next picture gets a new page.
            answer["complete"] || close_window!(pictures)
            return (; bytes, complete=answer["complete"]::Bool, errors=String[answer["errors"]...])
        catch
            ## The next picture gets a new window.
            close_window!(pictures)
            rethrow()
        finally
            pictures.closing = Timer(_ -> close(pictures), PICTURE_WINDOW_IDLE)
        end
    end
end

window_open(::Nothing) = false
window_open((app, _)::Tuple{DesktopApp,Int}) = !HTTP.WebSockets.isclosed(app.socket)

# Open the hidden window, and start the desktop app if none runs.
function open_window!(pictures::Pictures)
    close_window!(pictures)
    app = desktop_app()
    try
        width, height = PICTURE_LIMIT
        pictures.window = app, open_page(app, pictures.workspace, pictures.address, "window.databrowserPictures = true"; hidden=1, width, height)
    catch
        release(app)
        rethrow()
    end
    return nothing
end

take_picture((app, window), width, height)::Vector{UInt8} =
    request(app, "window/", "window.picture", Dict{String,Any}("window" => window, "x" => 0, "y" => 0, "width" => width, "height" => height))

function close_window!(pictures::Pictures)
    pictures.window === nothing && return nothing
    app, window = pictures.window
    pictures.window = nothing
    close_window(app, window)
    release(app)
    return nothing
end
function Base.close(pictures::Pictures)
    close(pictures.closing)
    @lock pictures.turn close_window!(pictures)
end

# Save a picture of the view `id` for an agent, and give the path of the file with the errors of the page.
function view_picture(workspace, pictures::Pictures, id::String, width::Int, height::Int)::Tuple{Int,String}
    known = collect(String, keys(views(workspace)))
    id in known || return 404, "No view `$id`. " * (isempty(known) ? "The workspace has none." : "The views: " * join(known, ", ") * ".")
    size = clamp.((width, height), 1, PICTURE_LIMIT)
    (; bytes, complete, errors) = picture(pictures, id, size...)
    path = joinpath(pictures.folder, replace(id, r"[^\w-]" => "_") * ".png")
    write(path, bytes)
    return 200, join(["Picture: $path"; complete ? [] : ["The view was not finished: it still waited for something, such as an item that is processed."];
                      isempty(errors) ? "No errors." : "Errors:\n\n" * join(errors, "\n\n")], '\n')
end
