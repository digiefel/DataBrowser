"""
    DataBrowserWindow

The desktop window of DataBrowserLive: a program that opens a native window with the system web
view and shows the page in it. The Julia host starts it as a process of its own:

```text
julia -m DataBrowserWindow --folder DataBrowserLive/dist --script "window.databrowser = 'ws://127.0.0.1:PORT'"
```

The window needs a process of its own because macOS, GTK and Windows take every window, menu and
input event on one thread of a process, the *main thread*, which runs an endless loop that hands events to
the windows. A window inside the Julia host would stop responding whenever the host holds that
thread: while it compiles, collects garbage or runs a long computation. In its own process the
window only runs that loop, and the page runs in the web view's own processes, so a busy host delays
only the replies with data.

The program uses only foreign function calls with fixed types, so `juliac --trim` can compile it to a
small binary. The web view is the one that the system provides: WebKit's `WKWebView` on macOS,
WebKitGTK on Linux and WebView2, from Microsoft Edge, on Windows.
"""
module DataBrowserWindow

include("files.jl")
include("objc.jl")

"""
    Options

What a window shows. With `folder`, the window serves the files of that folder at
`databrowser://localhost/` and opens `index.html`; otherwise it opens `url`, such as the address of
Vite's development server. `script` runs in the page before the page's own scripts, so it can set
`window.databrowser`, the address of the runtime interface.
"""
Base.@kwdef struct Options
    url::String = ""
    folder::String = ""
    script::String = ""
    title::String = "DataBrowser"
    width::Float64 = 1200
    height::Float64 = 800
end

"""The scheme of the address at which the window serves the files of the page."""
const SCHEME = "databrowser"

"""The name of the web view's message handler on macOS and Linux."""
const MESSAGE_HANDLER_NAME = "databrowserWindow"

"""How the page sends a message to the program on macOS and Linux, where the web view is WebKit."""
const WEBKIT_POST = "window.webkit.messageHandlers." * MESSAGE_HANDLER_NAME * ".postMessage(text)"

"""
    page_script(options::Options, post::String) -> String

The script that runs in the page before the page's own scripts: it defines
`window.databrowserWindow.postMessage(text)`, which sends `text` to the program with the web view's
own function `post`, and then runs the script of `options`.
"""
page_script(options::Options, post::String) =
    "window.databrowserWindow = { postMessage: (text) => " * post * " };\n" * options.script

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

"""
    received_message(text::String)

Print a message of the page on a line of standard output, where the Julia host reads it. The message
`"quit"` ends the program.
"""
function received_message(text::String)
    if text == "quit"
        quit_application()
    else
        print_line(1, text)
    end
    return nothing
end

@static if Sys.isapple()
    include("macos.jl")
elseif Sys.islinux()
    include("linux.jl")
elseif Sys.iswindows()
    include("windows.jl")
end

const USAGE = """
usage: julia -m DataBrowserWindow (--folder FOLDER | --url URL) [--script JAVASCRIPT] [--title TITLE]

Opens a window with the system web view. The page sends a message with
window.databrowserWindow.postMessage(text): the program prints each message on a line of standard
output, and the message "quit" ends the program."""

"""
    parse_options(args::Vector{String}) -> Union{Options, Nothing}

Read the command-line arguments of the program, or return `nothing` when they are wrong.
"""
function parse_options(args::Vector{String})::Union{Options, Nothing}
    url = ""
    folder = ""
    script = ""
    title = "DataBrowser"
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

function (@main)(args::Vector{String})::Cint
    options = parse_options(args)
    if options === nothing
        print_line(2, USAGE)
        return 2
    end
    @static if Sys.isapple() || Sys.islinux() || Sys.iswindows()
        run_application(options)
        return 0
    else
        print_line(2, "DataBrowserWindow does not run on this system yet.")
        return 1
    end
end

end
