# The code of a DataBrowserRecipes project in a plain loop, without a workspace: the baseline of a
# scan. For each file of the folder, the loop runs what the read of a scan runs: the `detect`,
# `read`, `expand`, `id`, `collection` and `label` callbacks of the registration that takes it, and
# `process` and `analyze` when the registration is `eager`. It prints the files read per 10 s, the
# total time and the time of the garbage collector.
#
#     julia --project=<project> --threads=4 --heap-size-hint=4G plain_loop.jl <script> [tasks] [files]
#
# `<script>` is the script of the project, such as `browser.jl`: it runs in a module of its own,
# without Revise, GLMakie, plots, a workspace or a browser, so that only its registrations remain.
# `tasks` is the number of tasks that read files at the same time (1 by default), and `files` reads
# only the first files, for a quick check. The loop keeps no result and writes no store.
using DataBrowser, Printf
# The project's environment has DataBrowser only, so its packages are reached through it.
using DataBrowser.DataBrowserAPI: metadata_dict, metadata, AbstractDataSourceItem
using DataBrowser.DataBrowserSources: DataBrowserSources, DirectorySource, SourceFile

script = abspath(ARGS[1])
tasks = length(ARGS) >= 2 ? parse(Int, ARGS[2]) : 1
limit = length(ARGS) >= 3 ? parse(Int, ARGS[3]) : typemax(Int)

# The script without what a plain loop does not need: the calls that open a workspace or a browser
# give `nothing`, plots are not registered, and `includet` of Revise is `include`.
function plain(x)
    x isa Expr || return x
    if x.head === :using
        kept = filter(p -> !(p isa Expr && p.args[end] in (:Revise, :GLMakie)), x.args)
        return isempty(kept) ? nothing : Expr(:using, kept...)
    end
    if x.head === :call
        x.args[1] in (:open_workspace, :open_browser, :register_plot!) && return :(nothing)
        x.args[1] === :includet && (x = Expr(:call, :include, x.args[2:end]...))
    end
    return Expr(x.head, map(plain, x.args)...)
end
const Project = Module(:Project)
Core.eval(Project, :(include(path) = Base.include($plain, $Project, path)))
Core.eval(Project, :(using DataBrowser))
Base.include(plain, Project, script)
project = Project.project
root = only(unique(m.captures[1] for m in eachmatch(r"root = expanduser\(\"([^\"]+)\"\)", read(script, String))))
recipes = project.recipes
any(r -> r.eager, recipes) && println("Eager registrations: ", join([r.kind for r in recipes if r.eager], ", "))
any(c -> c.eager, project.collections) && @warn "An eager collection runs in a scan, and not in this loop"

# The files of the folder, in the order of the source, without the folders.
found = AbstractDataSourceItem[]
source = DirectorySource(expanduser(root))
DataBrowserSources.walk!(found, source, source.root_path, DataBrowserSources.CancellationToken(parentmodule(DataBrowserSources.CancellationToken).CancellationTokenSource()))
files = first(filter(x -> x isa SourceFile, found), limit)

split_value(x) = x isa NamedTuple && keys(x) == (:data, :metadata) ? (x.data, metadata_dict(x.metadata)) : (x, Dict{Symbol,Any}())

# What the read of a scan runs for one file; the number of items it gives.
function run_file(file)
    for r in recipes
        r.detect(file)::Bool || continue
        data, read_metadata = split_value(r.read(file))
        item_metadata = merge(metadata_dict(metadata(file)), read_metadata)
        entries = r.expand === nothing ? [(data, item_metadata)] :
            [(d, merge(copy(item_metadata), m)) for (d, m) in map(split_value, r.expand(data, item_metadata))]
        for (d, m) in entries
            r.id === nothing || r.id(d, m)
            r.collection === nothing || r.collection(d, m)
            if r.eager
                d = r.process === nothing ? d : r.process(d, m)
                r.analyze === nothing || merge!(m, metadata_dict(r.analyze(d, m)))
            end
            r.label === nothing || r.label(d, m)
        end
        return length(entries)
    end
    return 0
end

done, items, failed = Threads.Atomic{Int}(0), Threads.Atomic{Int}(0), Threads.Atomic{Int}(0)
gc_start, start = Base.gc_num(), time()
rows = Tuple{Float64,Int,Float64}[]
running = Ref(true)
sampler = Threads.@spawn begin
    last_t, last_done, last_gc = start, 0, gc_start.total_time
    while true
        sleep(0.1)
        stop = !running[]
        (time() - last_t >= 10 || stop) || continue
        now, n, gc = time(), done[], Base.gc_num().total_time
        push!(rows, (now - start, n, (gc - last_gc) / 1e9))
        @printf("%7.1f s  %6d files  %6.1f files/s  GC %4.1f s\n", now - start, n, (n - last_done) / (now - last_t), (gc - last_gc) / 1e9)
        last_t, last_done, last_gc = now, n, gc
        stop && break
    end
end
println("$(length(files)) files, $tasks task(s), $(Threads.nthreads()) thread(s)")
next = Threads.Atomic{Int}(1)
@sync for _ in 1:tasks
    Threads.@spawn while (i = Threads.atomic_add!(next, 1)) <= length(files)
        try
            Threads.atomic_add!(items, run_file(files[i]))
        catch
            Threads.atomic_add!(failed, 1)
        end
        Threads.atomic_add!(done, 1)
        ## With one thread, the task that prints the rates runs between two files.
        yield()
    end
end
running[] = false
wait(sampler)
wall, gc = time() - start, Base.GC_Diff(Base.gc_num(), gc_start)
@printf("Total: %d files, %d items, %d failed in %.1f s: %.1f files/s; GC %.1f s (%.0f%%) in %d pauses, %.1f GB allocated\n",
    done[], items[], failed[], wall, done[] / wall, gc.total_time / 1e9, 100gc.total_time / 1e9 / wall, gc.pause, gc.allocd / 2^30)
