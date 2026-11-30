# The host of `measure.rs`: a workspace with a table view, and a view whose input is a table of
# 100 000 rows and 10 columns of numbers. It serves the workspace of the folder given as its
# argument. For each number N on its standard input, it writes a state N times, 5 ms apart, and
# prints the revision before the first write and the time of each write, in seconds.
using DataBrowser, DataBrowserAPI, DataBrowserCore, CSV
using DataFrames: DataFrame

wide(_) = NamedTuple{Tuple(Symbol("c$i") for i in 1:10)}(Tuple(rand(100_000) for _ in 1:10))

Base.set_active_project(joinpath(ARGS[1], "Project.toml"))
project = define_project("Measure"; sources=[joinpath(@__DIR__, "..", "..", "..", "..", "test", "fixtures", "TASE")])
register_item!(project, :iv; detect=file -> endswith(file.filename, ".csv"),
    read=file -> DataFrame(CSV.File(file.filepath; ntasks=1)), label=(data, metadata) -> metadata[:filename])
workspace = open_workspace(project; cache=false)
wait_workspace_idle!(workspace)
visualize!(workspace, TableView(); id="table")
visualize!(workspace, TableView(; rows=Computed(wide, Link("table", :selection))); id="wide")
server = DataBrowser.serve(workspace)
println("Runtime interface at ", DataBrowser.sockets(workspace))
for line in eachline(stdin)
    times = Float64[]
    before = read(workspace, "view/table/state/scrollTop").revision
    for i in 1:parse(Int, line)
        push!(times, time())
        write!(workspace, "view/table/state/scrollTop", Float64(i))
        sleep(0.005)
    end
    println(before, " ", join(times, ","))
end
