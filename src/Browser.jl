# The desktop app DataBrowserLive and its web client, which shows a workspace in a window of the app.
# They come from the first of two places that has them:
#
#     built in this checkout (developers)            released build (users)
#     ─────────────────────────────────────────────  ─────────────────────────────
#     lib/DataBrowserLive/build, after               artifact `databrowser_live`
#     `scripts/build.sh`
#
# A copy that Pkg installs never holds a build, so users always get the released one. The workflow
# `build` of the repository builds the released one for each version:
#
#     version in Project.toml ── GitHub Actions ──▶ release v<version> ──▶ Artifacts.toml ──▶ Pkg
#
# If the code of DataBrowserLive differs from its last build, or from the release when this checkout
# holds no build, DataBrowser still loads that older build without a warning.
function live_folder()::String
    built = joinpath(pkgdir(@__MODULE__), "lib", "DataBrowserLive", "build")
    ispath(joinpath(built, "bin")) && ispath(joinpath(built, "page", "index.html")) && return built
    return artifact"databrowser_live"
end

# The folder of the web client, which each window loads: `index.html` and the files that it loads.
web_client()::String = joinpath(live_folder(), "page")

# The folder where the terminals of a project keep their snapshots, in the first Julia depot, so that
# nothing appears in the folder of the project. Its name is a hash of the folder of the project and
# of the name of the project, since one folder can hold several projects. Moving the folder of the
# project leaves the old snapshots behind.
# TODO: name the folder after an id of the project that stays when the folder moves.
function terminal_outputs(workspace)::String
    key = realpath(workspace.folder) * "\0" * DataBrowserAPI.project_name(workspace.project)
    return joinpath(first(DEPOT_PATH), "databrowser", "terminals", bytes2hex(sha1(key))[1:16])
end

# The command of the desktop app DataBrowserLive, which holds the windows of this Julia process and
# their terminals.
desktop_command()::Cmd = `$(joinpath(live_folder(), "bin", Sys.iswindows() ? "databrowser-live.exe" : "databrowser-live"))`

# The depot that the bundle of the desktop app holds, with the libraries it loads, such as
# libghostty-vt. The app gets it as its only depot: a JULIA_DEPOT_PATH of this Julia process without
# a trailing separator would otherwise leave it out, and the app would fail to start.
desktop_depot()::String = joinpath(live_folder(), "share", "julia")

"""
    DesktopApp

The desktop app DataBrowserLive of this Julia process: its process, and the connection to it, which
speaks the runtime interface: the WebSocket, and for each subscription, read and request that waits
for answers, the channel that receives them. `browsers` counts the windows that this process has
open in it.
"""
mutable struct DesktopApp
    const process::Base.Process
    const address::String
    const socket::HTTP.WebSockets.WebSocket
    const answers::Dict{UInt32,Channel{Any}}
    const lock::ReentrantLock
    const last::Threads.Atomic{UInt32}
    browsers::Int
end

# The desktop app of this Julia process, while one runs, and the lock that guards it and its count
# of browsers.
const DESKTOP_APP = Ref{Union{DesktopApp,Nothing}}(nothing)
const DESKTOP_APP_LOCK = ReentrantLock()

"""
    start_desktop_app() -> DesktopApp

Start the desktop app DataBrowserLive as a child of this Julia process, and connect to it. Its
errors go to the standard error of Julia. It closes its windows and ends when the connection closes,
which also happens when Julia ends.
"""
function start_desktop_app()::DesktopApp
    ## The folder keeps the output of terminals that name no folder of their own, such as the REPLs.
    ## The desktop app still writes there as it ends, after Julia, so Julia leaves the folder to the
    ## system, which deletes old temporary files.
    command = addenv(`$(desktop_command()) --folder $(mktempdir(; cleanup=false))`, "JULIA_DEPOT_PATH" => desktop_depot())
    process = open(pipeline(command; stderr=stderr))
    address = readline(process)
    startswith(address, "ws://") || error("DataBrowserLive did not start")
    socket = HTTP.WebSockets.open(address)
    connection = DesktopApp(process, address, socket, Dict{UInt32,Channel{Any}}(), ReentrantLock(), Threads.Atomic{UInt32}(0), 0)
    ## Each answer arrives in parts, which `receive!` of RuntimeTransport puts together.
    errormonitor(Threads.@spawn try
        parts = Parts()
        for part in socket
            received = receive!(parts, part)
            received === nothing && continue
            id, bytes = received
            channel = @lock connection.lock get(connection.answers, id, nothing)
            channel === nothing || put!(channel, MsgPack.unpack(bytes))
        end
    finally
        ## The desktop app ended or Julia closed the connection: nothing waits for an answer any more.
        @lock connection.lock foreach(close, values(connection.answers))
    end)
    return connection
end



# Send `message` with a new id, and return the id and the channel that receives its answers. The
# channel stays in `connection.answers` until `forget` removes it.
function start(connection::DesktopApp, message::Dict{String,Any})::Tuple{UInt32,Channel{Any}}
    id = Threads.atomic_add!(connection.last, UInt32(1)) + UInt32(1)
    answers = Channel{Any}(Inf)
    @lock connection.lock connection.answers[id] = answers
    HTTP.WebSockets.send(connection.socket, MsgPack.pack(merge(message, Dict("id" => id))))
    return id, answers
end

# Stop waiting for the answers of the message `id`.
forget(connection::DesktopApp, id::UInt32) = (@lock connection.lock delete!(connection.answers, id); nothing)

# Send `message`, which gets one answer, such as a read or a request, and give that answer.
function ask(connection::DesktopApp, message::Dict{String,Any})
    id, answers = start(connection, message)
    try
        return take!(answers)
    finally
        forget(connection, id)
    end
end

"""
    request(connection::DesktopApp, address, name, arguments) -> Any

Ask the desktop app DataBrowserLive to do what `name` names at `address`, and give the result.
"""
function request(connection::DesktopApp, address::String, name::String, arguments::Dict{String,Any})
    answer = ask(connection, Dict{String,Any}("op" => "request", "address" => address, "name" => name, "arguments" => arguments))
    get(answer, "op", "") == "error" && error("DataBrowserLive: " * answer["message"])
    return answer["result"]
end

# Open a window of `app` with the web client, which connects to the server of `workspace` at `address`, and give its number.
# `script` sets what else the page needs, and `options` are further fields of the request `window.open`.
function open_page(app::DesktopApp, workspace, address::String, script::String; options...)::Int
    ## The window serves the mods of the project at `/mods/`, so that a mod can be a folder of files.
    page = (; folder=web_client(), mods=joinpath(realpath(workspace.folder), "mods"), script="window.databrowser = '$address'; $script", title="DataBrowser")
    return request(app, "window/", "window.open", Dict{String,Any}(String(name) => value for (name, value) in pairs((; page..., options...))))
end

function close_window(app::DesktopApp, window::Int)
    HTTP.WebSockets.isclosed(app.socket) && return nothing
    try
        request(app, "window/", "window.close", Dict{String,Any}("window" => window))
    catch
        ## The desktop app ended.
    end
    return nothing
end

"""
    Browser

What [`open_browser`](@ref) returns: the window of DataBrowserLive that shows a workspace, with
the server that it connects to and the desktop app that holds the window. `close` closes the
window and ends the server.
"""
mutable struct Browser
    const server::RuntimeServer
    const app::DesktopApp
    const window::Int
    closed::Bool
end

"""
    desktop_app() -> DesktopApp

The desktop app of this Julia process, started when none runs, with one more browser counted.
"""
function desktop_app()::DesktopApp
    @lock DESKTOP_APP_LOCK begin
        app = DESKTOP_APP[]
        if app === nothing || !process_running(app.process) || HTTP.WebSockets.isclosed(app.socket)
            app = DESKTOP_APP[] = start_desktop_app()
        end
        app.browsers += 1
        return app
    end
end

# Count one browser less in `app`. After the last one, close the connection, so that the desktop app
# ends with the processes of its terminals, unless it shows the REPL of this Julia process: it then
# ends with Julia.
function release(app::DesktopApp)
    @lock DESKTOP_APP_LOCK begin
        app.browsers -= 1
        if app.browsers == 0 && !(SHARED[] !== nothing && SHARED[].app === app)
            close(app.socket)
            DESKTOP_APP[] === app && (DESKTOP_APP[] = nothing)
        end
    end
    return nothing
end

# The browsers that are open. When Julia ends, `close_all` closes them.
const OPEN_BROWSERS = Set{Browser}()

function Base.close(browser::Browser)
    @lock DESKTOP_APP_LOCK begin
        browser.closed && return nothing
        browser.closed = true
    end
    @lock OPEN_LOCK delete!(OPEN_BROWSERS, browser)
    close_window(browser.app, browser.window)
    release(browser.app)
    close(browser.server)
    return nothing
end

# Whether the window of `browser` is open: `close` marks it closed, also when the user closes the
# window.
Base.isopen(browser::Browser)::Bool = @lock DESKTOP_APP_LOCK !browser.closed

Base.show(io::IO, browser::Browser) = print(io, "Browser(", isopen(browser) ? "open" : "closed", ")")

# Close `browser` once the user closes its window: the desktop app gives a new revision of `window/`
# each time a window opens or closes, and a read of `window/` lists the windows that are open.
function close_with_window(browser::Browser)
    app = browser.app
    id, revisions = start(app, Dict{String,Any}("op" => "subscribe", "address" => "window/"))
    try
        for _ in revisions
            browser.closed && return nothing
            answer = ask(app, Dict{String,Any}("op" => "read", "address" => "window/"))
            browser.window in answer["values"] && continue
            close(browser)
            return nothing
        end
        ## The desktop app ended, and the window with it.
        close(browser)
    finally
        forget(app, id)
        try
            HTTP.WebSockets.send(app.socket, MsgPack.pack(Dict("op" => "unsubscribe", "id" => id, "address" => "window/")))
        catch
            ## The connection closed.
        end
    end
    return nothing
end

"""
    open_browser(workspace) -> Browser

Show `workspace` in a window of DataBrowserLive, and return at once. The window belongs to the
desktop app DataBrowserLive, a child process of this Julia process that holds all its windows and
their terminals: the first `open_browser` starts it, and each call asks it for a window. The REPL
stays free while the window is open, and the window and its terminals respond while Julia compiles
or collects garbage.

```julia
workspace = open_workspace(project)
browser = open_browser(workspace)
# ...
close(browser)
```

A workspace that has no view gets four: a `TreeView` with the id `tree`, a `MetadataTable` with the
id `metadata`, a `MakieView` with the id `plot` and a `SmartView` with the id `data`. The tree and
the table show every item and select together, and the two others show the selected items. `open_browser` then calls
[`serve`](@ref), which the web client connects to.

A call from the REPL also shows that REPL in the windows, where the command "Open view" lists it as
`main REPL`. The terminal and the windows show the same text and the same line while you type, in
either of them, and the REPL has the size of the one that you use. It stays when no window shows it,
and the desktop app then runs without windows until Julia ends.

`close` on the returned `Browser` closes the window and ends the server. Closing the window
ends the server too, and the end of the Julia process closes the window. After the last window of
this Julia process closes, the desktop app ends, and the processes of its terminals with it, unless
it shows the REPL. The
output of each terminal stays in a folder of the first Julia depot, `databrowser/terminals`, and the
views stay in the workspace, so the next `open_browser` shows them as they were.

Pkg installs the desktop app and its web client with DataBrowser, as the artifact `databrowser_live`.
A checkout of DataBrowser uses its own build first (`lib/DataBrowserLive/README.md` says how to make
one).
"""
function open_browser(workspace)::Browser
    add_first_views!(workspace)
    server = serve(workspace)
    app = desktop_app()
    share_repl!(app)
    window = try
        ## Terminals start in the folder of the workspace.
        open_page(app, workspace, address(server), "window.databrowserTerminals = '$(app.address)'; " *
            "window.databrowserFolder = $(JSON.json(realpath(workspace.folder))); " *
            "window.databrowserTerminalOutputs = $(JSON.json(terminal_outputs(workspace)))")
    catch
        release(app)
        close(server)
        rethrow()
    end
    browser = Browser(server, app, window, false)
    @lock OPEN_LOCK push!(OPEN_BROWSERS, browser)
    ## A closed window leaves no server behind, so the workspace can be shown again.
    errormonitor(Threads.@spawn close_with_window(browser))
    return browser
end

# Give `workspace` the views that a new window shows, unless it has views already.
function add_first_views!(workspace)::Nothing
    isempty(read(workspace, "views").table.id) || return nothing
    tree = visualize!(workspace, TreeView(); id="tree")
    visualize!(workspace, MetadataTable(; selection=selection(tree)); id="metadata")
    visualize!(workspace, MakieView(; items="view/tree/selection"); id="plot")
    visualize!(workspace, SmartView(); items="view/tree/selection", id="data")
    return nothing
end

# Close every browser and server that is open, when Julia ends.
function close_all()
    foreach(stop_pairing, @lock OPEN_LOCK collect(keys(PAIRINGS)))
    foreach(close, @lock OPEN_LOCK collect(OPEN_BROWSERS))
    foreach(close, @lock OPEN_LOCK collect(OPEN_SERVERS))
    return nothing
end
