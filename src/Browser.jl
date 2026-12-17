# The page of DataBrowserLive, which shows a workspace in the window of NativeWebViews. Pkg installs
# the page as an artifact, which the workflow `build` of the repository builds for each version:
#
#     version in Project.toml ── GitHub Actions ──▶ release v<version> ──▶ Artifacts.toml ──▶ Pkg
#
# With the setting `local_build`, DataBrowser shows the page built in its own folder instead, for
# work on DataBrowserLive.
const LOCAL_BUILD = @load_preference("local_build", false)

"""
    use_local_build!(on::Bool = true)

Make [`open_browser`](@ref) show the page of DataBrowserLive built in the folder `DataBrowserLive`
of DataBrowser, instead of the one that Pkg installed. Takes effect when Julia starts again. The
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

# The command that opens the window of NativeWebViews on the page, connected to `server`.
# TODO: run the program that `juliac --trim` compiles, which starts in a third of the time.
function window_command(server)::Cmd
    project = joinpath(pkgdir(@__MODULE__), "lib", "NativeWebViews")
    script = "window.databrowser = 'ws://127.0.0.1:$(port(server))'"
    return `$(Base.julia_cmd()) --startup-file=no --threads=2 --project=$project -m NativeWebViews --folder $(page()) --script $script --title DataBrowser`
end

"""
    Browser

What [`open_browser`](@ref) returns: the window of DataBrowserLive that shows a workspace, with
the server that it connects to. `close` ends both.
"""
struct Browser
    server::RuntimeServer
    window::Base.Process
end

function Base.close(browser::Browser)
    kill(browser.window)
    close(browser.server)
    return nothing
end

Base.isopen(browser::Browser) = process_running(browser.window)

Base.show(io::IO, browser::Browser) = print(io, "Browser(", isopen(browser) ? "open" : "closed", ")")

"""
    open_browser(workspace) -> Browser

Show `workspace` in a window of DataBrowserLive, and return at once. The window runs in a process of
its own, a program of the package NativeWebViews, so the REPL stays free while the window is open,
and the window responds while Julia compiles or collects garbage.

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

`close` on the returned `Browser` ends the window and the server. Closing the window
does the same, and so does the end of the Julia process. The views stay in the
workspace, so the next `open_browser` shows them as they were.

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
    ## What the window prints as an error shows in the REPL.
    browser = Browser(server, run(pipeline(window_command(server); stderr); wait=false))
    ## A closed window leaves no server behind, so the workspace can be shown again.
    errormonitor(Threads.@spawn begin
        wait(browser.window)
        close(server)
    end)
    atexit(() -> close(browser))
    return browser
end
