# The page of DataBrowserLive, which shows a workspace in a window of the program DataBrowserLive.
# Pkg installs the page and the program as an artifact, which the workflow `build` of the
# repository builds for each version:
#
#     version in Project.toml ── GitHub Actions ──▶ release v<version> ──▶ Artifacts.toml ──▶ Pkg
#
# With the setting `local_build`, DataBrowser shows the page built in its own folder instead, and
# runs the program from its source, for work on DataBrowserLive.
const LOCAL_BUILD = @load_preference("local_build", false)

"""
    use_local_build!(on::Bool = true)

Make [`open_browser`](@ref) show the page of DataBrowserLive built in the folder `DataBrowserLive`
of DataBrowser, and run the program DataBrowserLive from its source in `DataBrowserLive/program`,
instead of the ones that Pkg installed. Takes effect when Julia starts again. The
setting lives in the `LocalPreferences.toml` of the active environment.
"""
function use_local_build!(on::Bool = true)
    @set_preferences!("local_build" => on)
    @info "open_browser shows the $(on ? "page built in $(joinpath(pkgdir(@__MODULE__), "DataBrowserLive", "dist"))" : "page installed by Pkg") after Julia starts again."
end

# The folder of the page: `index.html` and the files that it loads.
function page()::String
    LOCAL_BUILD || return joinpath(artifact"databrowser_live", "page")
    folder = joinpath(pkgdir(@__MODULE__), "DataBrowserLive", "dist")
    isfile(joinpath(folder, "index.html")) || error("The local build of DataBrowserLive is missing: run `npm install && npm run build` in '$(dirname(folder))'")
    return folder
end

# The folder where the program DataBrowserLive keeps the output of the terminals of this machine,
# in the first depot. `Pkg.gc` deletes scratch spaces that Scratch.jl did not record, so the folder
# is outside `scratchspaces`.
terminals_folder()::String = joinpath(first(DEPOT_PATH), "databrowser", "terminals")

# The command of the program DataBrowserLive, which holds the windows and the terminals of this
# machine. With `local_build`, Julia runs the program from its source in `DataBrowserLive/program`.
function program_command()::Cmd
    if LOCAL_BUILD
        project = joinpath(pkgdir(@__MODULE__), "DataBrowserLive", "program")
        return `$(Base.julia_cmd()) --startup-file=no --threads=2 --project=$project -m DataBrowserLive`
    end
    return `$(joinpath(artifact"databrowser_live", "bin", Sys.iswindows() ? "databrowser-live.exe" : "databrowser-live"))`
end

"""
    start_program() -> String

Start the program DataBrowserLive, or find the one that runs on this machine, and return the address
of its WebSocket. The program leaves the session of Julia, so it outlives this process; what it
prints as an error goes to `program.log` in the folder of the terminals.
"""
function start_program()::String
    folder = mkpath(terminals_folder())
    log = joinpath(folder, "program.log")
    process = open(pipeline(`$(program_command()) --folder $folder`; stderr=log, append=true))
    address = readline(process)
    startswith(address, "ws://") || error("DataBrowserLive did not start; see '$log'")
    return address
end

"""
    ProgramConnection

The connection of the host to the program DataBrowserLive, which speaks the runtime interface: the
WebSocket, and for each subscription, read and request that waits for answers, the channel that
receives them.
"""
struct ProgramConnection
    socket::HTTP.WebSockets.WebSocket
    answers::Dict{UInt32,Channel{Any}}
    lock::ReentrantLock
    last::Threads.Atomic{UInt32}
end

function ProgramConnection(address::String)
    socket = HTTP.WebSockets.open(address)
    connection = ProgramConnection(socket, Dict{UInt32,Channel{Any}}(), ReentrantLock(), Threads.Atomic{UInt32}(0))
    ## Each answer arrives in parts: the id as 4 little-endian bytes, a byte that is 1 in the last
    ## part, then the bytes.
    errormonitor(Threads.@spawn try
        parts = Dict{UInt32,Vector{UInt8}}()
        for part in socket
            id = ltoh(reinterpret(UInt32, part[1:4])[1])
            append!(get!(Vector{UInt8}, parts, id), view(part, 6:length(part)))
            part[5] == 1 || continue
            answer = MsgPack.unpack(pop!(parts, id))
            channel = @lock connection.lock get(connection.answers, id, nothing)
            channel === nothing || put!(channel, answer)
        end
    finally
        ## The program ended or the host closed the connection: nothing waits for an answer any more.
        @lock connection.lock foreach(close, values(connection.answers))
    end)
    return connection
end

Base.close(connection::ProgramConnection) = close(connection.socket)

# Send `message` with a new id, and return the channel that receives its answers.
function start(connection::ProgramConnection, message::Dict{String,Any})::Channel{Any}
    id = Threads.atomic_add!(connection.last, UInt32(1)) + UInt32(1)
    answers = Channel{Any}(Inf)
    @lock connection.lock connection.answers[id] = answers
    HTTP.WebSockets.send(connection.socket, MsgPack.pack(merge(message, Dict("id" => id))))
    return answers
end

"""
    request(connection::ProgramConnection, address, name, arguments) -> Any

Ask the program DataBrowserLive to do what `name` names at `address`, and give the result.
"""
function request(connection::ProgramConnection, address::String, name::String, arguments::Dict{String,Any})
    answer = take!(start(connection, Dict{String,Any}("op" => "request", "address" => address, "name" => name, "arguments" => arguments)))
    get(answer, "op", "") == "error" && error("DataBrowserLive: " * answer["message"])
    return answer["result"]
end

"""
    Browser

What [`open_browser`](@ref) returns: the window of DataBrowserLive that shows a workspace, with
the server that it connects to and the connection to the program that holds the window. `close`
closes the window and ends the server.
"""
struct Browser
    server::RuntimeServer
    program::ProgramConnection
    window::Int
end

function Base.close(browser::Browser)
    if !HTTP.WebSockets.isclosed(browser.program.socket)
        try
            request(browser.program, "window/", "window.close", Dict{String,Any}("window" => browser.window))
        catch
            ## The program ended.
        end
        close(browser.program)
    end
    close(browser.server)
    return nothing
end

Base.isopen(browser::Browser) = isopen(browser.server)

Base.show(io::IO, browser::Browser) = print(io, "Browser(", isopen(browser) ? "open" : "closed", ")")

# Close the server of `browser` once the user closes its window: the program gives a new revision of
# `window/` each time a window opens or closes, and a read of `window/` lists the windows that are open.
function close_with_window(browser::Browser)
    revisions = start(browser.program, Dict{String,Any}("op" => "subscribe", "address" => "window/"))
    for _ in revisions
        answer = take!(start(browser.program, Dict{String,Any}("op" => "read", "address" => "window/")))
        browser.window in answer["values"] && continue
        close(browser.program)
        close(browser.server)
        return nothing
    end
    return nothing
end

"""
    open_browser(workspace) -> Browser

Show `workspace` in a window of DataBrowserLive, and return at once. The window belongs to the
program DataBrowserLive, a process of its own that holds every window and terminal of this
machine: `open_browser` starts it, or finds the one that runs, and asks it for a window. The REPL
stays free while the window is open, and the window and its terminals respond while Julia compiles
or collects garbage.

```julia
workspace = open_workspace(project)
browser = open_browser(workspace)
# ...
close(browser)
```

A workspace that has no view gets four: a `TreeView` with the id `tree`, a `MetadataTable` with the
id `metadata`, a `PlotView` with the id `plot` and a `SmartView` with the id `data`. The tree and
the table show every item and select together, and the two others show the selected items. `open_browser` then calls
[`serve`](@ref), which the page connects to.

`close` on the returned `Browser` closes the window and ends the server. Closing the window
ends the server too, and the end of the Julia process closes the window. Terminals keep running in
the program, and the views stay in the workspace, so the next `open_browser` shows them as they
were.

Pkg installs the page with DataBrowser. `DataBrowser.use_local_build!()` shows your own build instead.
"""
function open_browser(workspace)::Browser
    if isempty(read(workspace, "views").table.id)
        tree = visualize!(workspace, TreeView(); id="tree")
        visualize!(workspace, MetadataTable(; selection=selection(tree)); id="metadata")
        visualize!(workspace, PlotView(; items=selection(tree)); id="plot")
        visualize!(workspace, SmartView(; items=selection(tree)); id="data")
    end
    server = serve(workspace)
    address = start_program()
    program = ProgramConnection(address)
    ## Terminals start in the folder of the workspace.
    script = "window.databrowser = 'ws://127.0.0.1:$(port(server))'; window.databrowserTerminals = '$address'; " *
             "window.databrowserFolder = $(JSON.json(realpath(workspace.folder)))"
    window = request(program, "window/", "window.open",
                     Dict{String,Any}("folder" => page(), "script" => script, "title" => "DataBrowser"))
    browser = Browser(server, program, window)
    ## A closed window leaves no server behind, so the workspace can be shown again.
    errormonitor(Threads.@spawn close_with_window(browser))
    atexit(() -> close(browser))
    return browser
end
