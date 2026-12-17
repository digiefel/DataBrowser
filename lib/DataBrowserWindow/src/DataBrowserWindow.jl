"""
    DataBrowserWindow

The desktop window of DataBrowserLive: a program that opens a native window with the system web
view and shows the page in it. The Julia host starts it as a process of its own:

```text
julia -m DataBrowserWindow --folder DataBrowserLive/dist --script "window.databrowser = 'ws://127.0.0.1:PORT'"
```

The window needs a process of its own because macOS takes every window, menu and input event on
the first thread of a process, the *main thread*, which runs an endless loop that hands events to
the windows. A window inside the Julia host would stop responding whenever the host holds that
thread: while it compiles, collects garbage or runs a long computation. In its own process the
window only runs that loop, and the page runs in the web view's own processes, so a busy host delays
only the replies with data.

The program uses only foreign function calls with fixed types, so `juliac --trim` can compile it to a
small binary. Today it runs on macOS, with WebKit's `WKWebView`.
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

include("macos.jl")

const USAGE = """
usage: julia -m DataBrowserWindow (--folder FOLDER | --url URL) [--script JAVASCRIPT] [--title TITLE]

Opens a window with the system web view. The page sends a message with
window.webkit.messageHandlers.databrowserWindow.postMessage(text): the program prints each message
on a line of standard output, and the message "quit" ends the program."""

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
        println(Core.stderr, USAGE)
        return 2
    end
    if !Sys.isapple()
        println(Core.stderr, "DataBrowserWindow runs only on macOS today.")
        return 1
    end
    run_application(options)
    return 0
end

end
