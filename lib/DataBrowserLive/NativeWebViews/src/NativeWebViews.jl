"""
    NativeWebViews

Native windows with the system's web view, each showing a web page, as Tauri does for Rust. The
web view is the one that the system provides: WebKit's `WKWebView` on macOS, WebKitGTK on Linux and
WebView2, from Microsoft Edge, on Windows.

A program calls [`run`](@ref) on its main thread. `run` gives the main thread to the system's event
loop, the endless loop in which macOS, GTK and Windows hand every window, menu and input event to
the windows. The rest of the program runs in tasks on other threads: it opens and closes windows
with [`open_window`](@ref) and [`close_window`](@ref), and takes what happens in the windows from
[`EVENTS`](@ref).

```text
 main thread                                  other threads (tasks)
+------------------------------------------+  +----------------------------------+
| system event loop                        |  | open_window(options) -> 1        |
|   runs the requests of the tasks  <------+--+ close_window(1), quit()          |
|   calls back on page messages and closes |  |                                  |
|      Event(1, :message, "hello") --------+--+-> take!(EVENTS)                  |
+------------------------------------------+  +----------------------------------+
```

The main thread runs no task while the event loop runs, so the program needs at least two
threads: `julia --threads=2`, or `--jl-option threads=2` when `juliac` compiles it. Julia's garbage
collector stops every thread, so a program that keeps little memory, such as this one, pauses for
a millisecond or less.

The package is also a program that opens one window:

```text
julia --threads=2 -m NativeWebViews --folder lib/DataBrowserLive/web/dist --script "window.databrowser = 'ws://127.0.0.1:PORT'"
```

The program uses only foreign function calls with fixed types, so `juliac --trim` can compile it to a
small binary.
"""
module NativeWebViews

include("files.jl")
include("objc.jl")

"""
    Options

What a window shows. With `folder`, the window serves the files of that folder at
`nativewebviews://localhost/` (on Windows, `https://nativewebviews.localhost/`) and opens `index.html`;
otherwise it opens `url`, such as the address of
Vite's development server. `script` runs in the page before the page's own scripts, so it can set
a global variable that the page reads, such as DataBrowserLive's `window.databrowser`.

`folders` adds other folders, each at a path of its own: with `["mods" => "/home/ada/project/mods"]`,
the window serves the file `/home/ada/project/mods/typst/index.html` at `/mods/typst/index.html`.

Nobody sees a window with `hidden`, for a page of which the program only wants pictures ([`take_picture`](@ref)). Its page
draws as in any other window.
"""
Base.@kwdef struct Options
    url::String = ""
    folder::String = ""
    folders::Vector{Pair{String,String}} = Pair{String,String}[]
    script::String = ""
    title::String = "NativeWebViews"
    width::Float64 = 1200
    height::Float64 = 800
    hidden::Bool = false
end

"""
    served_file(options::Options, path::String) -> Union{String, Nothing}

The file that a window with `options` serves at the path of a request: a file of the folder in
`options.folders` whose name begins the path, or else a file of `options.folder`.
"""
function served_file(options::Options, path::String)::Union{String, Nothing}
    for (name, folder) in options.folders
        prefix = "/" * name * "/"
        startswith(path, prefix) && return page_file(folder, path[length(prefix):end])
    end
    return page_file(options.folder, path)
end

"""The scheme of the address at which the window serves the files of the page."""
const SCHEME = "nativewebviews"

"""The name of the web view's message handler on macOS and Linux."""
const MESSAGE_HANDLER_NAME = "nativeWebViews"

"""How the page sends a message to the program on macOS and Linux, where the web view is WebKit."""
const WEBKIT_POST = "window.webkit.messageHandlers." * MESSAGE_HANDLER_NAME * ".postMessage(text)"

"""
    page_script(window::Int, options::Options, post::String) -> String

The script that runs in the page before the page's own scripts: it defines
`window.nativeWebViews.postMessage(text)`, which sends `text` to the program with the web view's
own function `post`, and `window.nativeWebViews.window`, the number of the window, and then runs the
script of `options`.
"""
page_script(window::Int, options::Options, post::String) =
    "window.nativeWebViews = { postMessage: (text) => " * post * ", window: " * string(window) * " };\n" * options.script

"""
    Event

Something that happened in the window numbered `window`: `kind` is `:message` when its page sent
the message `text` with `window.nativeWebViews.postMessage(text)`, and `:closed` when the window
closed, by the user or by [`close_window`](@ref).
"""
struct Event
    window::Int
    kind::Symbol
    text::String
end

"""
The events of every window, in the order they happened. The event loop puts them in; the tasks of
the program take them out.
"""
const EVENTS = Channel{Event}(Inf)

"""
    Area(x, y, width, height)

A part of a page, in pixels of the page, from its top left corner.
"""
struct Area
    x::Float64
    y::Float64
    width::Float64
    height::Float64
end

# A request of a task to the main thread: open the window `window` with `options`, close it, take the
# picture numbered `picture` of the part `area` of its page, or end the event loop.
struct Command
    kind::Symbol
    window::Int
    options::Options
    picture::Int
    area::Area
end
Command(kind::Symbol, window::Int, options::Options) = Command(kind, window, options, 0, Area(0, 0, 0, 0))

# The requests that wait for the main thread. The callbacks of the event loop run Julia code on the
# main thread inside the system's own functions, where a task must never wait; a spin lock never
# waits as a task does.
const COMMANDS = Command[]
const COMMANDS_LOCK = Threads.SpinLock()
const LAST_WINDOW = Threads.Atomic{Int}(0)

"""
    open_window(options::Options) -> Int

Open a window that shows the page of `options`, and return its number, which its events carry.
Any thread may call it; the window opens on the main thread.
"""
function open_window(options::Options)::Int
    window = Threads.atomic_add!(LAST_WINDOW, 1) + 1
    post(Command(:open, window, options))
    return window
end

"""
    close_window(window::Int)

Close the window numbered `window`, as the user does with its close button. Its event `:closed`
follows.
"""
close_window(window::Int) = post(Command(:close, window, Options()))

"""
    Picture

A picture that [`take_picture`](@ref) asked for. `fetch(picture)` waits for it, and gives a PNG file as bytes, or no
bytes when the system gave none, as for a window that closed. `cancel(picture)` ends the wait.
"""
struct Picture
    number::Int
    bytes::Channel{Vector{UInt8}}
end
Base.fetch(picture::Picture)::Vector{UInt8} = fetch(picture.bytes)
cancel(picture::Picture) = picture_taken(picture.number, UInt8[])

# The pictures that the system has not given yet, by number, which the lock of `COMMANDS` guards.
const PICTURES = Dict{Int,Picture}()
const LAST_PICTURE = Threads.Atomic{Int}(0)

"""
    take_picture(window::Int, area::Area) -> Picture

Ask the system for a picture of the part `area` of the page in the window numbered `window`, as the user sees it.
Any thread may call it.
"""
function take_picture(window::Int, area::Area)::Picture
    picture = Picture(Threads.atomic_add!(LAST_PICTURE, 1) + 1, Channel{Vector{UInt8}}(1))
    lock(COMMANDS_LOCK)
    try
        PICTURES[picture.number] = picture
    finally
        unlock(COMMANDS_LOCK)
    end
    post(Command(:picture, window, Options(), picture.number, area))
    return picture
end

# The picture `number` is `bytes`. Only the first call for a number counts.
function picture_taken(number::Int, bytes::Vector{UInt8})
    lock(COMMANDS_LOCK)
    picture = try
        pop!(PICTURES, number, nothing)
    finally
        unlock(COMMANDS_LOCK)
    end
    picture === nothing || put!(picture.bytes, bytes)
    return nothing
end

"""
    quit()

End the event loop, so that [`run`](@ref) returns. The windows close with the process.
"""
quit() = post(Command(:quit, 0, Options()))

function post(command::Command)
    lock(COMMANDS_LOCK)
    try
        push!(COMMANDS, command)
    finally
        unlock(COMMANDS_LOCK)
    end
    wake_main_thread()
    return nothing
end

# Run the requests that wait, on the main thread.
function run_commands()
    lock(COMMANDS_LOCK)
    commands = try
        splice!(COMMANDS, 1:length(COMMANDS))
    finally
        unlock(COMMANDS_LOCK)
    end
    for command in commands
        if command.kind === :open
            open_native_window(command.window, command.options)
        elseif command.kind === :close
            close_native_window(command.window)
        elseif command.kind === :picture
            haskey(WINDOWS, command.window) ? take_native_picture(command.window, command.picture, command.area) :
                picture_taken(command.picture, UInt8[])
        elseif command.kind === :quit
            quit_application()
        end
    end
    return nothing
end

# Called by the event loop on the main thread: the page of `window` sent `text`, or `window` closed.
received_message(window::Int, text::String) = put!(EVENTS, Event(window, :message, text))
window_closed(window::Int) = put!(EVENTS, Event(window, :closed, ""))

"""
    print_line(output::Int, text::String)

Write `text` and a line break to standard output (`output` 1) or standard error (`output` 2)
with the system's own write function. The window's event loop never runs Julia's, so `println`
could leave the text queued: on Windows a second line to a pipe never left the process.
"""
function print_line(output::Int, text::String)
    line = codeunits(text * "\n")
    GC.@preserve line begin
        @static if Sys.iswindows()
            handle = ccall((:GetStdHandle, "kernel32"), Ptr{Cvoid}, (UInt32,), output == 1 ? 0xFFFFFFF5 : 0xFFFFFFF4)
            written = Ref{UInt32}(0)
            ccall((:WriteFile, "kernel32"), Cint, (Ptr{Cvoid}, Ptr{UInt8}, UInt32, Ref{UInt32}, Ptr{Cvoid}),
                  handle, pointer(line), length(line), written, C_NULL)
        else
            ccall(:write, Cssize_t, (Cint, Ptr{UInt8}, Csize_t), output, pointer(line), length(line))
        end
    end
    return nothing
end

# `juliac --trim` compiles only the code that it sees called, and it does not follow a function
# through `Task`, so the body of a task would be missing from a trimmed program. A call to the
# body that never runs shows the compiler the call.
const SEE_CALL = Ref(false)

"""
    run_task(body) -> Task

Run the function `body`, which takes no argument, in a task of its own on a thread of the default
thread pool, as `Threads.@spawn` does, in a way that `juliac --trim` can compile.
"""
function run_task(body::F)::Task where {F}
    SEE_CALL[] && body()
    task = Task(body)
    task.sticky = false
    Threads._spawn_set_thrpool(task, :default)
    schedule(task)
    return task
end

"""
    run_windows(start; name = "NativeWebViews") -> Bool

Prepare the system's windows, call `start()`, then run the system's event loop on the main thread
until [`quit`](@ref). `name` is the name of the program in the menu bar of macOS. `start` runs on the main thread and must return at once: it starts the tasks of
the program, and may open the first window. Return `false` without calling `start` when the program
cannot have windows: on Linux without a display, on Windows without WebView2, or with a single
thread, where no task would ever run.
"""
function run_windows(start::F; name::String = "NativeWebViews")::Bool where {F}
    if Threads.maxthreadid() < 2
        print_line(2, "NativeWebViews needs a second thread: start Julia with --threads=2.")
        return false
    end
    start_application(name) || return false
    start()
    event_loop()
    return true
end

@static if Sys.isapple()
    include("macos.jl")
elseif Sys.islinux()
    include("linux.jl")
elseif Sys.iswindows()
    include("windows.jl")
end

const USAGE = """
usage: julia --threads=2 -m NativeWebViews (--folder FOLDER | --url URL) [--script JAVASCRIPT] [--title TITLE]

Opens a window with the system web view. The page sends a message with
window.nativeWebViews.postMessage(text): the program prints each message on a line of standard
output, and the message "quit" ends the program."""

"""
    parse_options(args::Vector{String}) -> Union{Options, Nothing}

Read the command-line arguments of the program, or return `nothing` when they are wrong.
"""
function parse_options(args::Vector{String})::Union{Options, Nothing}
    url = ""
    folder = ""
    script = ""
    title = "NativeWebViews"
    isodd(length(args)) && return nothing
    for i in 1:2:length(args)
        name, value = args[i], args[i + 1]
        if name == "--url"
            url = value
        elseif name == "--folder"
            folder = abspath(value)
        elseif name == "--script"
            script = value
        elseif name == "--title"
            title = value
        else
            return nothing
        end
    end
    isempty(url) == isempty(folder) && return nothing
    return Options(; url, folder, script, title)
end

# Print the messages of the window's page, and end the program when it sends "quit" or closes.
function print_messages()
    while true
        event = take!(EVENTS)
        if event.kind === :closed || event.text == "quit"
            quit()
            return nothing
        end
        print_line(1, event.text)
    end
end

function (@main)(args::Vector{String})::Cint
    options = parse_options(args)
    if options === nothing
        print_line(2, USAGE)
        return 2
    end
    @static if Sys.isapple() || Sys.islinux() || Sys.iswindows()
        opened = run_windows(@noinline () -> begin
            open_window(options)
            run_task(print_messages)
            return nothing
        end)
        return opened ? 0 : 1
    else
        print_line(2, "NativeWebViews does not run on this system yet.")
        return 1
    end
end

end
