# The desktop application DataBrowserLive. Pkg installs it as an artifact, built by the workflow
# `build` of the repository from the same commit as this code:
#
#     DataBrowserLive/ ── GitHub Actions ──▶ release build-<commit> ──▶ Artifacts.toml ──▶ Pkg
#
# With the setting `local_build`, DataBrowser runs the application built in its own folder instead,
# for work on DataBrowserLive.
const LOCAL_BUILD = @load_preference("local_build", false)

"""
    use_local_build!(on::Bool = true)

Make [`open_browser`](@ref) run the DataBrowserLive application built in the folder `DataBrowserLive`
of DataBrowser, instead of the one that Pkg installed. Takes effect when Julia starts again. The
setting lives in the `LocalPreferences.toml` of the active environment.
"""
function use_local_build!(on::Bool = true)
    @set_preferences!("local_build" => on)
    @info "open_browser runs the $(on ? "application built in $(joinpath(pkgdir(@__MODULE__), "DataBrowserLive"))" : "application installed by Pkg") after Julia starts again."
end

# The program of the application.
function application()
    LOCAL_BUILD || return joinpath(artifact"databrowser_live", "databrowser-live")
    path = joinpath(pkgdir(@__MODULE__), "DataBrowserLive", "src-tauri", "target", "release", "databrowser-live")
    isfile(path) || error("The local build of DataBrowserLive is missing: run `npm install && npm run tauri build -- --no-bundle` in '$(dirname(dirname(dirname(dirname(path)))))'")
    return path
end

"""
    Browser

What [`open_browser`](@ref) returns: the DataBrowserLive application that shows a workspace, with
the server that it connects to. `close` ends both.
"""
struct Browser
    server::Sockets.PipeServer
    application::Base.Process
end

function Base.close(browser::Browser)
    kill(browser.application)
    close(browser.server)
    return nothing
end

Base.isopen(browser::Browser) = process_running(browser.application)

Base.show(io::IO, browser::Browser) = print(io, "Browser(", isopen(browser) ? "open" : "closed", ")")

"""
    open_browser(workspace) -> Browser

Show `workspace` in the desktop application DataBrowserLive, and return at once. The application
runs as a process of its own, so the REPL stays free while its window is open.

```julia
workspace = open_workspace(project)
browser = open_browser(workspace)
# ...
close(browser)
```

A workspace that has no view gets four: a `TreeView` with the id `tree`, a `MetadataTable` with the
id `metadata`, a `PlotView` with the id `plot` and a `SmartView` with the id `data`. The tree and
the table show every item and select together, and the two others show the selected items. `open_browser` then calls
[`serve`](@ref), which the application connects to.

`close` on the returned `Browser` ends the application and the server. Closing the window of the
application does the same, and so does the end of the Julia process. The views stay in the
workspace, so the next `open_browser` shows them as they were.

Pkg installs the application with DataBrowser, for macOS on Apple silicon and for Linux on x86-64.
`DataBrowser.use_local_build!()` runs your own build instead.

`open_browser` throws when the project is already served.
"""
function open_browser(workspace)::Browser
    program = application()
    if isempty(read(workspace, "views").table.id)
        tree = visualize!(workspace, TreeView(); id="tree")
        visualize!(workspace, MetadataTable(; selection=selection(tree)); id="metadata")
        visualize!(workspace, PlotView(; items=selection(tree)); id="plot")
        visualize!(workspace, SmartView(; items=selection(tree)); id="data")
    end
    server = serve(workspace)
    ## The application reads the folder of the project and the start of the paths of its sockets
    ## from these variables. What it prints as an error shows in the REPL.
    command = addenv(`$program`, "DATABROWSER_WORKSPACE" => workspace.folder, "DATABROWSER_SOCKETS" => sockets(workspace))
    browser = Browser(server, run(pipeline(command; stderr); wait=false))
    ## A closed window leaves no server behind, so the workspace can be shown again.
    errormonitor(Threads.@spawn begin
        wait(browser.application)
        close(server)
    end)
    atexit(() -> close(browser))
    return browser
end
