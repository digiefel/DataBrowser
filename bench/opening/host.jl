# Opens a project as its script does, serves it without a window, and saves what the interactive
# thread did at each moment: `probe.mjs` starts it, and is the client.
#     julia --project=... --threads=... host.jl <script> <folder> <out> <library> <seconds>
const SCRIPT, FOLDER, OUT, LIBRARY, SECONDS = ARGS
say(name, value="null") = (println("@ ", time(), " ", name, " ", value); flush(stdout))
say("started")
const REAL = haskey(ENV, "SESSION_REAL")
using Revise
using DataBrowser
using DataBrowser: JSON, visualize!, selection, TreeView, MetadataTable, SmartView, MakieView
import Profile, Libdl
const Workspace = DataBrowser.DataBrowserCore.Workspace
const CLOCK = Libdl.dlopen(LIBRARY)
const PROFILE = get(ENV, "PROBE_PROFILE", "1") == "1"
cycles() = ccall(Libdl.dlsym(CLOCK, :cycles), UInt64, ())
marks = Tuple{Float64,UInt64}[]
mark() = push!(marks, (time(), cycles()))
function begin_record()
    ccall(:jl_gc_set_cb_pre_gc, Cvoid, (Ptr{Cvoid}, Cint), Libdl.dlsym(CLOCK, :pre_gc), 1)
    ccall(:jl_gc_set_cb_post_gc, Cvoid, (Ptr{Cvoid}, Cint), Libdl.dlsym(CLOCK, :post_gc), 1)
    mark()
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
const VIEWS = read(workspace, "views").table.id
"tree" in VIEWS || visualize!(workspace, TreeView(); id="tree")
"metadata" in VIEWS || visualize!(workspace, MetadataTable(; selection=selection(Workspace.ViewHandle(workspace, "tree"))); id="metadata")
"data" in VIEWS || visualize!(workspace, SmartView(); items="view/tree/selection", id="data")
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
function save()
    PROFILE && Profile.stop_timer()
    mark()
    n = ccall(Libdl.dlsym(CLOCK, :gc_count), Cint, ())
    gcs = [(ccall(Libdl.dlsym(CLOCK, :gc_begin), UInt64, (Cint,), i) / 1e9, ccall(Libdl.dlsym(CLOCK, :gc_end), UInt64, (Cint,), i) / 1e9) for i in 0:n-1]
    timeline = read(workspace, "timeline").table
    found, others = PROFILE ? thread_samples() : (Tuple{Float64,Int,String}[], Dict{String,Int}())
    write(OUT, JSON.json((; gcs, samples=found, others, started=first(marks)[1],
        timeline=Dict(String(k) => collect(getproperty(timeline, k)) for k in propertynames(timeline)))))
end
for line in eachline(stdin)
    line == "save" && (save(); say("saved"))
    line == "close" && (close(server); close_workspace!(workspace); say("closed"); break)
end
