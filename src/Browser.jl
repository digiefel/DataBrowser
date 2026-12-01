# The DataBrowserLive application of a development checkout: the program that `npm run tauri build`
# makes in the folder `DataBrowserLive` of the repository.
# TODO: find a packaged application, such as one installed in `/Applications` or an artifact.
const APPLICATION = joinpath(pkgdir(@__MODULE__), "DataBrowserLive", "src-tauri", "target", "release", "databrowser-live")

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
id `metadata`, a `PlotView` with the id `plot` and a `ValueView` with the id `value`. The tree and
the table show every item and select together, and the two others show the selected items. `open_browser` then calls
[`serve`](@ref), which the application connects to.

`close` on the returned `Browser` ends the application and the server. Closing the window of the
application does the same, and so does the end of the Julia process. The views stay in the
workspace, so the next `open_browser` shows them as they were.

The application is the program `DataBrowserLive/src-tauri/target/release/databrowser-live` of
the repository of DataBrowser. Build it once, and again after a change in the folder
`DataBrowserLive`:

```bash
cd DataBrowserLive
npm install
npm run tauri build -- --no-bundle
```

`open_browser` throws when the application is not built, and when the project is already served.
"""
function open_browser(workspace)::Browser
    isfile(APPLICATION) || error("DataBrowserLive is not built: run `npm install && npm run tauri build -- --no-bundle` in '$(joinpath(pkgdir(@__MODULE__), "DataBrowserLive"))'")
    if isempty(read(workspace, "views").table.id)
        tree = visualize!(workspace, TreeView(); id="tree")
        visualize!(workspace, MetadataTable(; selection=selection(tree)); id="metadata")
        visualize!(workspace, PlotView(; items=selection(tree)); id="plot")
        visualize!(workspace, ValueView(; items=selection(tree)); id="value")
    end
    server = serve(workspace)
    ## The application reads the folder of the project and the start of the paths of its sockets
    ## from these variables. What it prints as an error shows in the REPL.
    command = addenv(`$APPLICATION`, "DATABROWSER_WORKSPACE" => workspace.folder, "DATABROWSER_SOCKETS" => sockets(workspace))
    browser = Browser(server, run(pipeline(command; stderr); wait=false))
    ## A closed window leaves no server behind, so the workspace can be shown again.
    errormonitor(Threads.@spawn begin
        wait(browser.application)
        close(server)
    end)
    atexit(() -> close(browser))
    return browser
end
