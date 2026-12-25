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

# The revision of the code of a project that prints and runs a program. If sharing the REPL changed it,
# DataBrowser would compute every result again.
project_code() = (println("text"), run(`program`))
revision() = DataBrowser.DataBrowserCore.CodeRevisions.code_revision(Any[project_code]).hash

const APP = DataBrowser.desktop_app()
const REVISION = revision()
DataBrowser.share_repl!(APP)
same_revision() = Base.invokelatest(revision) == REVISION

# The screens of the REPLs go into a temporary folder.
const OUTPUTS = mktempdir(; cleanup=false)
DataBrowser.terminal_outputs(_) = OUTPUTS
const REPLS = DataBrowser.REPLs(OUTPUTS)

# An empty workspace, which two servers offer. An agent runs code in the REPLs at the address of either.
workspace = open_workspace(define_project("Agents"; sources=[], config=ProjectConfig(save=false)))
const SERVER = DataBrowser.serve(workspace)
const OTHER_SERVER = DataBrowser.serve(workspace)

# Print as a C library does.
puts(text) = ccall(:puts, Cint, (Cstring,), text)

write(ENV["ADDRESS_FILE"] * ".new", join([APP.address, DataBrowser.address(SERVER), DataBrowser.address(OTHER_SERVER)], "\n"))
mv(ENV["ADDRESS_FILE"] * ".new", ENV["ADDRESS_FILE"])
