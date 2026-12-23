# What the user types into the REPL of `runtests.jl`, in place of `open_browser(workspace)`: share the REPL
# with the desktop app, without a window, and write the address of the app into a file.
using DataBrowser

# The app runs from its source, or from the folder that the variable LIVE_BUNDLE names, which holds the
# compiled app.
const LIVE = joinpath(pkgdir(DataBrowser), "lib", "DataBrowserLive")
const BUNDLE = get(ENV, "LIVE_BUNDLE", "")
DataBrowser.desktop_command() = isempty(BUNDLE) ?
    `$(Base.julia_cmd()) --startup-file=no --threads=2 --project=$LIVE -m DataBrowserLive` :
    `$(joinpath(BUNDLE, "bin", Sys.iswindows() ? "databrowser-live.exe" : "databrowser-live"))`
DataBrowser.desktop_depot() = isempty(BUNDLE) ? join(DEPOT_PATH, Sys.iswindows() ? ';' : ':') : joinpath(BUNDLE, "share", "julia")

const APP = DataBrowser.desktop_app()
DataBrowser.share_repl!(APP)
const REPLS = DataBrowser.REPLs(mktempdir(; cleanup=false))

# Print as a C library does.
puts(text) = ccall(:puts, Cint, (Cstring,), text)

write(ENV["ADDRESS_FILE"] * ".new", APP.address)
mv(ENV["ADDRESS_FILE"] * ".new", ENV["ADDRESS_FILE"])
