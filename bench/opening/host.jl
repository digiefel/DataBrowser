# Opens a project as its script does, serves it without a window, and saves what the interactive
# thread did at each moment: `probe.mjs` starts it, and is the client.
#     julia --project=... --threads=... host.jl <script> <folder> <out> <library> <seconds>
const SCRIPT, FOLDER, OUT, LIBRARY, SECONDS = ARGS
say(name, value="null") = (println("@ ", time(), " ", name, " ", value); flush(stdout))
say("started")
const REAL = haskey(ENV, "SESSION_REAL")
using Revise
using DataBrowser
using DataBrowser: Address, JSON, TreeView, MetadataTable, SmartView, MakieView
import Profile, Libdl
using DataBrowser: DataBrowserCore
const CLOCK = Libdl.dlopen(LIBRARY)
# The share of the allocations to record, such as 0.0002, in place of the samples of the threads.
const ALLOCS = parse(Float64, get(ENV, "PROBE_ALLOCS", "0"))
const PROFILE = ALLOCS == 0 && get(ENV, "PROBE_PROFILE", "1") == "1"
cycles() = ccall(Libdl.dlsym(CLOCK, :cycles), UInt64, ())
marks = Tuple{Float64,UInt64}[]
mark() = push!(marks, (time(), cycles()))
function begin_record()
    ccall(:jl_gc_set_cb_pre_gc, Cvoid, (Ptr{Cvoid}, Cint), Libdl.dlsym(CLOCK, :pre_gc), 1)
    ccall(:jl_gc_set_cb_post_gc, Cvoid, (Ptr{Cvoid}, Cint), Libdl.dlsym(CLOCK, :post_gc), 1)
    mark()
    ALLOCS > 0 && Profile.Allocs.start(; sample_rate=ALLOCS)
    PROFILE && (Profile.init(; n=60_000_000, delay=0.002); Profile.clear(); Profile.start_timer())
end
say("loaded")
rewritten(x) = x
rewritten(x::Expr) = x == :(open_browser(workspace)) ? nothing :
    x == :(open_workspace(project)) ? :((begin_record(); say("project"); $x)) : Expr(x.head, map(rewritten, x.args)...)
if REAL
    include(rewritten, SCRIPT)
else
    include(SCRIPT)
    begin_record()
    say("project")
    workspace = open_workspace(project)
end
say("opened")
# The views that `open_browser` adds to a workspace without views; a project that keeps others gets the missing ones.
haskey(workspace.views, "tree") || (workspace.views["tree"] = TreeView())
if !haskey(workspace.views, "metadata")
    workspace.views["metadata"] = MetadataTable()
    workspace["views/metadata/state/selection"] = Address("views/tree/state/selection")
end
if !haskey(workspace.views, "data")
    workspace.views["data"] = SmartView()
    workspace["views/data/input/items"] = "views/tree/output/selection"
end
const server = DataBrowser.serve(workspace)
say("served", JSON.json((; address=DataBrowser.address(server), threads=(Threads.nthreads(:default), Threads.nthreads(:interactive)), gcthreads=Threads.ngcthreads())))

const REPOSITORY = pkgdir(DataBrowser)
function kindof(f)
    file, func = String(f.file), String(f.func)
    startswith(file, REPOSITORY) && return endswith(file, "host.jl") ? "" : func
    occursin("Compiler/", file) || occursin(r"jl_compile|LLVM|llvm|jl_type_infer|codegen|jitlink|orc::", func) ? "[compile]" :
        occursin(r"jl_gc_collect|gc_mark|gc_sweep|jl_safepoint_wait_gc|jl_set_gc_and_wait", func) ? "[GC]" :
        occursin("/DuckDB", file) || occursin("duckdb", func) ? "[DuckDB]" :
        occursin("/LMDB", file) || startswith(func, "mdb_") ? "[LMDB]" :
        occursin("/Arrow", file) ? "[Arrow]" : occursin("/HTTP", file) || occursin("/Reseau", file) ? "[HTTP]" :
        occursin("/Revise", file) || occursin("CodeTracking", file) ? "[Revise]" :
        func in ("jl_mutex_wait", "_jl_mutex_wait") ? "[lock]" : ""
end
# One entry for each sample of an interactive thread: its time, its thread, and its stack from the
# outside in, in functions of DataBrowser and groups of others.
function thread_samples()
    data = Profile.fetch(; include_meta=true)
    (t1, c1), (t2, c2) = first(marks), last(marks)
    wanted = Set(Threads.threadpooltids(:interactive))
    names, found, others = Dict{UInt64,Vector{String}}(), Tuple{Float64,Int,String}[], Dict{String,Int}()
    frames(ip) = get!(() -> filter(!isempty, map(kindof, reverse(Base.StackTraces.lookup(ip - 1)))), names, ip)
    from = 1
    for i in eachindex(data)
        Profile.is_block_end(data, i) || continue
        thread = Int(data[i-Profile.META_OFFSET_THREADID])
        clock = data[i-Profile.META_OFFSET_CPUCYCLECLOCK]
        asleep = data[i-Profile.META_OFFSET_SLEEPSTATE] == 2
        last_ip = i - Profile.nmeta - 2
        at = t1 + (Int128(clock) - Int128(c1)) / (Int128(c2) - Int128(c1)) * (t2 - t1)
        stack = String[]
        if !asleep
            for k in last_ip:-1:from
                data[k] == 0 || append!(stack, frames(data[k]))
            end
            unique!(stack)
        end
        if thread in wanted
            inner = asleep || !isempty(stack) ? "" : join((string(last(Base.StackTraces.lookup(data[k] - 1)).func) for k in from:min(last_ip, from + 4) if data[k] != 0), " < ")
            push!(found, (at, thread, asleep ? "[asleep]" : isempty(stack) ? "other: $inner" : join(stack, " > ")))
        else
            ## The other threads, by group alone.
            group = asleep ? "[asleep]" : "[compile]" in stack ? "[compile]" : "[GC]" in stack ? "[GC]" : isempty(stack) ? "other" : "work"
            others[group] = get(others, group, 0) + 1
        end
        from = i + 1
    end
    return found, others
end
# The bytes allocated until now, and the share of them that each function allocated: of the project,
# when one of its functions is on the stack, with the package that it called, else of DataBrowser.
# Only a share of the allocations is recorded, so a few large arrays can weigh too much or too little.
function allocated()
    totals, of_type = Dict{String,NTuple{2,Int}}(), Dict{String,Int}()
    folder, owners = dirname(abspath(SCRIPT)), Dict{Base.StackTraces.StackFrame,Tuple{Symbol,String}}()
    owner(f) = get!(owners, f) do
        file = String(f.file)
        startswith(file, folder) && return (:project, String(f.func))
        startswith(file, REPOSITORY) && return endswith(file, "host.jl") ? (:none, "") : (:databrowser, "$(f.func) ($(basename(file)))")
        package = match(r"packages/([^/]+)/", file)
        return package === nothing ? (:none, "") : (:package, String(package[1]))
    end
    for x in Profile.Allocs.fetch().allocs
        found = [o for f in x.stacktrace for o in (owner(f),) if first(o) != :none]
        at(kind) = findfirst(o -> first(o) == kind, found)
        name = if at(:project) !== nothing
            called = findfirst(o -> first(o) == :package, view(found, 1:at(:project)))
            "project: $(last(found[findlast(o -> first(o) == :project, found)]))" * (called === nothing ? "" : " > $(last(found[called]))")
        elseif at(:databrowser) !== nothing
            "DataBrowser: " * join(reverse(last.(first(filter(o -> first(o) == :databrowser, found), 3))), " > ")
        else
            isempty(found) ? "Julia" : "package $(last(found[1]))"
        end
        count, bytes = get(totals, name, (0, 0))
        totals[name] = (count + 1, bytes + x.size)
        of_type[string(x.type)] = get(of_type, string(x.type), 0) + x.size
    end
    return (; bytes=Base.gc_num().total_allocd + Base.gc_num().allocd, live=Base.gc_live_bytes(), functions=totals, types=of_type)
end
function save()
    PROFILE && Profile.stop_timer()
    ALLOCS > 0 && Profile.Allocs.stop()
    mark()
    n = ccall(Libdl.dlsym(CLOCK, :gc_count), Cint, ())
    gcs = [(ccall(Libdl.dlsym(CLOCK, :gc_begin), UInt64, (Cint,), i) / 1e9, ccall(Libdl.dlsym(CLOCK, :gc_end), UInt64, (Cint,), i) / 1e9) for i in 0:n-1]
    timeline = read(workspace, "timeline").table
    found, others = PROFILE ? thread_samples() : (Tuple{Float64,Int,String}[], Dict{String,Int}())
    allocs = ALLOCS > 0 ? allocated() : nothing
    write(OUT, JSON.json((; gcs, samples=found, others, allocs, started=first(marks)[1],
        timeline=Dict(String(k) => collect(getproperty(timeline, k)) for k in propertynames(timeline)))))
end
for line in eachline(stdin)
    line == "save" && (save(); say("saved"))
    line == "close" && (close(server); close_workspace!(workspace); say("closed"); break)
end
