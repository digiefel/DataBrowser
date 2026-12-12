# The Julia process of the session benchmark: it opens a project and serves it, as the script of a
# person does, and says when it reached each point. `run.jl` starts it, and is the client.
#
#     julia --project=bench --threads=4 host.jl <project script> <folder>
#
# It prints one line `@ <Unix time> <name> <JSON>` for each event, and takes commands from its
# standard input: `profile`, `report <name>`, `change <first> <last>`, `close`.
const SCRIPT, FOLDER = ARGS
say(name, value="null") = (println("@ ", time(), " ", name, " ", value); flush(stdout))
say("started")
Base.cumulative_compile_timing(true)
using Revise
using DataBrowser
import DataBrowserCore.Workspace as Workspace
using DataBrowserCore: visualize!, selection, views, TreeView, MetadataTable, SmartView
using DataBrowserPlots: PlotView
using DataBrowser: JSON
import Profile
say("loaded")

Base.set_active_project(joinpath(FOLDER, "Project.toml"))
include(SCRIPT)
say("project")
compiled() = first(Base.cumulative_compile_time_ns()) / 1e9
const workspace = open_workspace(project)
say("opened", JSON.json((; compile=compiled())))
if isempty(read(workspace, "views").table.id)
    tree = visualize!(workspace, TreeView(); id="tree")
    visualize!(workspace, MetadataTable(; selection=selection(tree)); id="metadata")
    visualize!(workspace, PlotView(; items=selection(tree)); id="plot")
    visualize!(workspace, SmartView(; items=selection(tree)); id="data")
end
say("views")
const server = DataBrowser.serve(workspace)
say("served", JSON.json((; path=DataBrowser.sockets(workspace) * "-host.sock", compile=compiled())))

# The samples of the profiler, by the task that was running: the outermost function of DataBrowser
# on its stack, and below it the functions of DataBrowser that it called. Counts are in milliseconds
# of one thread.
Profile.init(; n=40_000_000, delay=0.002)
const REPOSITORY = pkgdir(DataBrowser)
function profiled()
    data, names = Profile.fetch(; include_meta=true), Dict{UInt64,Vector{String}}()
    frames(ip) = get!(names, ip) do
        ## Outermost first. A frame of DataBrowser, or of the project, has a name.
        [string(f.func, " ", basename(String(f.file))) for f in reverse(Base.StackTraces.lookup(ip - 1))
            if startswith(String(f.file), REPOSITORY) && !startswith(basename(String(f.file)), "host.jl")]
    end
    stacks, block = Dict{String,Int}(), UInt64[]
    i = 1
    while i <= length(data)
        if Profile.is_block_end(data, i)
            ## The last words of a block: the thread, the task, the cycle clock and whether it slept.
            asleep = data[i-Profile.META_OFFSET_SLEEPSTATE] == 2
            ips = filter(!iszero, block[1:max(0, length(block) - Profile.nmeta - 1)])
            empty!(block)
            if !asleep
                stack = String[]
                foreach(ip -> append!(stack, frames(ip)), Iterators.reverse(ips))
                unique!(stack)
                key = isempty(stack) ? "other" : join(stack, " > ")
                stacks[key] = get(stacks, key, 0) + 1
            end
        else
            push!(block, data[i])
        end
        i += 1
    end
    return sort!([(; stack=k, ms=2v) for (k, v) in stacks]; by=x -> -x.ms)
end

rss() = parse(Int, strip(read(`ps -o rss= -p $(getpid())`, String))) ÷ 1024
for line in eachline(stdin)
    command, rest = first(split(line)), split(line)[2:end]
    if command == "profile"
        Profile.clear()
        Profile.start_timer()
        say("profiling")
    elseif command == "report"
        Profile.stop_timer()
        timeline = read(workspace, "timeline").table
        ## The processes that compile, the memory and the timeline until now.
        open(joinpath(FOLDER, "report-$(rest[1]).json"), "w") do io
            JSON.print(io, (; name=rest[1], rss=rss(), live=Base.gc_live_bytes() ÷ 2^20, compile=compiled(),
                gc=Base.gc_num().total_time / 1e9, stacks=profiled(),
                timeline=Dict(String(k) => collect(timeline[k]) for k in keys(timeline))))
        end
        say("reported")
    elseif command == "memory"
        GC.gc(true)
        catalog = workspace.catalog
        fields = sort!([String(f) => Base.summarysize(getfield(catalog, f)) ÷ 2^20 for f in fieldnames(typeof(catalog))
            if !(getfield(catalog, f) isa Union{Function,Module})]; by=last, rev=true)
        say("memory", JSON.json((; rss=rss(), live=Base.gc_live_bytes() ÷ 2^20, fields=first(fields, 12))))
    elseif command == "change"
        change!(source, parse(Int, rest[1]):parse(Int, rest[2]))
    elseif command == "close"
        started = time()
        close(server)
        close_workspace!(workspace)
        say("closed", JSON.json((; seconds=time() - started)))
        break
    end
end
