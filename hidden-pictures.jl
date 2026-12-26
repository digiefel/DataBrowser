# Try the pictures of PR 168 on a real machine: opens no visible window, prints times, keeps the PNG files in ARGS[1].
#     julia --project=test/repls --threads=auto hidden-pictures.jl <folder for the pictures>
using DataBrowser, DataBrowser.WgpuMakie
const HTTP = DataBrowser.HTTP
const LIVE = joinpath(pkgdir(DataBrowser), "lib", "DataBrowserLive")
const KEEP = mkpath(abspath(ARGS[1]))
DataBrowser.desktop_command() = `$(Base.julia_cmd()) --startup-file=no --threads=2 --project=$LIVE -m DataBrowserLive`
DataBrowser.desktop_depot() = join(DEPOT_PATH, Sys.iswindows() ? ';' : ':')
DataBrowser.web_client() = joinpath(LIVE, "web", "dist")
folder = mktempdir(); write(joinpath(folder, "Project.toml"), ""); mkpath(joinpath(folder, "mods")); mkpath(joinpath(folder, "data"))
Base.set_active_project(joinpath(folder, "Project.toml"))
foreach(k -> write(joinpath(folder, "data", "$k.txt"), string(k)), 1:3)
project = define_project("Pictures"; sources=[joinpath(folder, "data")])
register_item!(project, :line; detect=_ -> true, read=file -> (; k=parse(Int, read(file.filepath, String))))
register_plot!(project, :line; label="Waves", setup=(d, m) -> Figure(), draw=(d, m, f) -> begin
    axis = Axis(f[1, 1]; xlabel="x", ylabel="sin")
    foreach(x -> lines!(axis, 0:0.01:6, t -> sin(x.k * t)), d)
end)
workspace = open_workspace(project); wait_workspace_idle!(workspace)
visualize!(workspace, TreeView(; selection=DataBrowser.Selection(filter(endswith(".txt"), collect(items(workspace))))); id="tree")
visualize!(workspace, MetadataTable(); id="table")
visualize!(workspace, MakieView(; items="view/tree/selection"); id="plot")
write(joinpath(folder, "mods", "table.html"), """<!doctype html><meta name="databrowser-view" content="MetadataTable"><h1 id="t">waiting</h1>
<script>databrowser.read('views').then(r => t.textContent = 'views: ' + r.table.map(v => v.id))</script>""")
server = DataBrowser.serve(workspace)
url = replace(DataBrowser.address(server), "ws:" => "http:")
ask(v) = String(HTTP.get("$url/view/$v"; status_exception=false, retry=false).body)
for v in ("tree", "table", "plot")
    first = @elapsed said = ask(v)
    println("== ", v, ": first ", round(Int, 1000first), " ms\n", said)
    times = sort([@elapsed(ask(v)) for _ in 1:20])
    println("   then median ", round(Int, 1000times[10]), " ms, longest ", round(Int, 1000times[end]), " ms"); flush(stdout)
    m = match(r"Picture: (.*)", said); m === nothing || cp(m[1], joinpath(KEEP, "$v.png"); force=true)
end
if Sys.isapple()
    println(read(pipeline(`ps -axo pid,rss,comm`, `grep -E 'WebKit|DataBrowserLive'`), String))
end
flush(stdout); close(server); close_workspace!(workspace); exit()
