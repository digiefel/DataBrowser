# The Julia host of the checks of single features: it serves a workspace with values of many types,
# and opens no window.
#
#     julia --project=examples --threads=auto -i lib/DataBrowserLive/web/test/features.jl FOLDER
#
# FOLDER is the folder of the project. The source items are files that this script writes below it:
# runs in two folders, `north` and `south`, one file that cannot be read, and a value of each other
# type in `values`.
using DataBrowser
# The functions that a client of the workspace calls, beside those of a project script.
using DataBrowser: wait_workspace_idle!, Selection, TreeView, MetadataTable, MakieView, SmartView, serve, Tag
using DataFrames: DataFrame
using Makie

folder = only(ARGS)
# The project saves its views and its values in the folder of the active Julia environment.
Base.set_active_project(joinpath(folder, "Project.toml"))

files = mkpath(joinpath(folder, "files"))
for (place, pulse) in [("north", 1), ("north", 2), ("north", 10), ("south", 3), ("south", 4)]
    write(joinpath(mkpath(joinpath(files, place)), "run $pulse.run"), "$pulse")
end
write(joinpath(files, "south", "broken.run"), "no number")
mkpath(joinpath(files, "values"))
foreach(name -> touch(joinpath(files, "values", "$name.value")), ["image", "text", "settings", "number", "page", "bytes"])

struct Page end
Base.show(io::IO, ::MIME"text/html", ::Page) = print(io, "<h1>A page</h1>")

value(name) =
    name == "image" ? [Float64(x + y) for y in 1:20, x in 1:30] :
    name == "text" ? join(("line $i" for i in 1:5000), '\n') :
    name == "settings" ? (gain=2, inside=(offset=0.5, steps=collect(1:4))) :
    name == "number" ? 42 :
    name == "page" ? Page() : UInt8[0x00:0x1f;]

# A file of the project, which a code view can show.
write(joinpath(folder, "reading.jl"), """
    function read_run(file)
        pulse = parse(Int, read(file.filepath, String))
        time = 0.0:0.1:1.0
        return (data=DataFrame(time=time, signal=pulse .* time), metadata=(pulse=pulse, operator=isodd(pulse) ? "Ada" : "Bo"))
    end
    """)
include(joinpath(folder, "reading.jl"))

project = define_project("Features"; sources=[files])
register_item!(project, :run;
    detect=file -> endswith(file.filename, ".run"),
    read=read_run,
    label=(data, metadata) -> "run $(metadata[:pulse])",
)
register_item!(project, :value;
    detect=file -> endswith(file.filename, ".value"),
    read=file -> value(first(splitext(file.filename))),
    label=(data, metadata) -> first(splitext(metadata[:filename])),
)
register_plot!(project, :run; label="Signal",
    setup=(data, metadata) -> Figure(),
    draw=function (data, metadata, figure)
        axis = Axis(figure[1, 1]; xlabel="Time", ylabel="Signal")
        foreach(d -> lines!(axis, d.time, d.signal), data)
    end)

workspace = open_workspace(project)
wait_workspace_idle!(workspace)
workspace.tags["check"] = Tag("check"; color="#d62728")
workspace["tags/check/items"] = ["files/north/run 2.run"]
workspace.views["tree"] = TreeView()
workspace["views/tree/state/selection"] = ["files/north/run 1.run"]
workspace.views["table"] = MetadataTable()
workspace["views/table/input/items"] = "views/tree/output/selection"
workspace.views["data"] = SmartView()
workspace["views/data/input/items"] = "views/tree/output/selection"
workspace.views["plot"] = MakieView()
workspace["views/plot/input/items"] = "views/tree/output/selection"

# The desktop app DataBrowserLive gives each REPL its terminal. Here it runs from its source, so the
# checks need no build of it.
include("../../test/from_source.jl")
DataBrowser.desktop_command() = APP_FROM_SOURCE
DataBrowser.desktop_depot() = join(DEPOT_PATH, Sys.iswindows() ? ';' : ':')
println("Terminals at ", DataBrowser.desktop_app().address)

# A Tailscale that is ready, so that "Pair device" works on a computer without one. The tokens of the user stay
# as they are.
const TOKENS = mktempdir()
DataBrowser.token_file(name::String) = joinpath(TOKENS, name)
DataBrowser.tailscale_program() = "tailscale"
DataBrowser.tailscale(arguments::Vector{String}) = true, arguments != ["status", "--json"] ? "{}" : """{"BackendState": "Running",
    "CertDomains": ["desk.example.ts.net"], "Self": {"DNSName": "desk.example.ts.net.", "UserID": 1}, "User": {"1": {"LoginName": "ada@example.com"}}}"""

server = serve(workspace)
# The checks read the two addresses from these lines.
println("Runtime interface at ", DataBrowser.address(server))
while !isinteractive()
    sleep(1)
end
