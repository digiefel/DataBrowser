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
# The environment of a person's project has DataBrowser only, so its packages are reached through it.
using DataBrowser: JSON, visualize!, selection, TreeView, MetadataTable, SmartView, PlotView
import Profile
const Workspace = DataBrowser.DataBrowserCore.Workspace
say("loaded")

compiled() = first(Base.cumulative_compile_time_ns()) / 1e9
# The script of a person opens the workspace and its window itself. It runs as it is, except that no
# window opens: the client of the benchmark takes its place.
const REAL = haskey(ENV, "SESSION_REAL")
rewritten(x) = x
rewritten(x::Expr) = x == :(open_browser(workspace)) ? nothing :
    x == :(open_workspace(project)) ? :((say("project"); $x)) : Expr(x.head, map(rewritten, x.args)...)
if REAL
    include(rewritten, SCRIPT)
else
    include(SCRIPT)
    say("project")
    workspace = open_workspace(project)
end
# To test whether the memory limit of the tables behind the tree causes a result: another limit, in MiB.
if haskey(ENV, "SESSION_TREE_MIB")
    table = fetch(workspace.items.table)
    @lock table.reading parentmodule(typeof(table))._run(table.reader, "SET memory_limit = '$(ENV["SESSION_TREE_MIB"]) MiB'")
end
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
    ## The name of a frame that counts: one of DataBrowser or of the project, or `[...]` for what a
    ## library or Julia itself does below it.
    function name(f)
        file, func = String(f.file), String(f.func)
        startswith(file, REPOSITORY) && return endswith(file, "host.jl") ? "" : string(func, " ", basename(file))
        occursin("Compiler/", file) || occursin(r"jl_compile|LLVM|jl_type_infer|codegen", func) ? "[compile]" :
            occursin(r"jl_gc|gc_mark|gc_sweep", func) ? "[GC]" : occursin("/DuckDB", file) || occursin("duckdb", func) ? "[DuckDB]" :
            occursin("/LMDB", file) || startswith(func, "mdb_") ? "[LMDB]" : occursin("/Makie", file) ? "[Makie]" :
            occursin("/CSV/", file) || occursin("/Parsers/", file) ? "[CSV]" : REAL && startswith(file, FOLDER) ? "[project]" :
            occursin("/Revise", file) || occursin("CodeTracking", file) ? "[Revise]" :
            func in ("poptask", "jl_task_get_next", "task_done_hook") ? "[scheduler]" : ""
    end
    frames(ip) = get!(() -> filter(!isempty, map(name, reverse(Base.StackTraces.lookup(ip - 1)))), names, ip)
    inner(ips) = join((string(last(Base.StackTraces.lookup(ip - 1)).func) for ip in first(ips, 4)), " < ")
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
                ## Without a known frame, the innermost functions tell whether the thread waited.
                key = isempty(stack) ? "other: " * inner(ips) : join(stack, " > ")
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
        open(joinpath(ENV["SESSION_OUT"], "report-$(rest[1]).json"), "w") do io
            JSON.print(io, (; name=rest[1], rss=rss(), live=Base.gc_live_bytes() ÷ 2^20, compile=compiled(),
                gc=Base.gc_num().total_time / 1e9, stacks=profiled(),
                timeline=Dict(String(k) => collect(getproperty(timeline, k)) for k in propertynames(timeline))))
        end
        say("reported")
    elseif command == "memory"
        GC.gc(true)
        catalog = workspace.catalog
        ## The pages of each column that are in memory, without the text that they point to.
        columns_of(x) = x isa Workspace.Column ? (x,) : x isa Workspace.Links ? (getfield(x, n) for n in fieldnames(typeof(x)) if getfield(x, n) isa Workspace.Column) : ()
        bytes(column) = sum(n -> isassigned(column.pages, n) ? sizeof(column.pages[n]) : 0, eachindex(column.pages); init=0)
        fields = sort!([String(f) => sum(bytes, columns_of(getfield(catalog, f)); init=0) / 2^20 for f in fieldnames(typeof(catalog))
            if !isempty(columns_of(getfield(catalog, f)))]; by=last, rev=true)
        columns = sum(last, fields; init=0.0)
        live = Base.gc_live_bytes() ÷ 2^20
        ## `memory empty` also empties each `MemoryStore`, which tells how much its values hold.
        kept = filter(store -> nameof(typeof(store)) == :MemoryStore, unique(collect(values(workspace.stores.by_type))))
        held, left = sum(store -> length(store.values), kept; init=0), live
        if !isempty(rest)
            for store in kept
                found = Any[]
                parentmodule(typeof(store)).each_entry(entry -> push!(found, entry.key), store.values.values)
                foreach(key -> delete!(store.values, key), found)
            end
            GC.gc(true)
            left = Base.gc_live_bytes() ÷ 2^20
        end
        say("memory", JSON.json((; rss=rss(), live, held, left, columns, fields=first(fields, 12))))
    elseif command == "change"
        change!(source, parse(Int, rest[1]):parse(Int, rest[2]))
    elseif command == "redefine"
        ## Define the function `rest[2]` of the project's file `rest[1]` again with a statement more, as
        ## an edit at the REPL does. The file stays as it is.
        code = Meta.parseall(read(joinpath(FOLDER, rest[1]), String); filename=joinpath(FOLDER, rest[1]))
        found = only(x for x in code.args if x isa Expr && x.head == :function && x.args[1].args[1] == Symbol(rest[2]))
        pushfirst!(found.args[2].args, :(Base.donotdelete(0)))
        Core.eval(Main, found)
        say("redefined")
    elseif command == "close"
        started = time()
        close(server)
        close_workspace!(workspace)
        say("closed", JSON.json((; seconds=time() - started)))
        break
    end
end
