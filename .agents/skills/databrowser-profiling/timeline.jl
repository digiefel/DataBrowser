# Print the timeline of a workspace: what its engine did in each second, as a chart of rows, then
# each pause and each drop of the reads with what happened in it. The workspace writes the timeline
# to `timeline.tsv` next to its catalog, one line each second, so the file of a workspace that is
# still open is read as far as it goes.
#
#     julia timeline.jl [file] [rows]
#
# Without `file`, the script reads the newest `timeline.tsv` in the folder `databrowser` of the
# first Julia depot. `rows` is the number of rows of the chart, 40 by default: each row sums or
# takes the maximum of several seconds.
using Printf

file = length(ARGS) >= 1 ? ARGS[1] : let folder = joinpath(first(DEPOT_PATH), "databrowser")
    found = filter(isfile, [joinpath(folder, name, "timeline.tsv") for name in readdir(folder)])
    isempty(found) && error("No timeline.tsv in $folder")
    found[argmax(mtime.(found))]
end
chart_rows = length(ARGS) >= 2 ? parse(Int, ARGS[2]) : 40

lines = readlines(file)
names = Symbol.(split(lines[1], '\t'))
windows = [NamedTuple{Tuple(names)}(Tuple(parse(Float64, x) for x in split(line, '\t'))) for line in lines[2:end] if !isempty(line)]
isempty(windows) && (println("$file has no window yet."); exit())
workers = max(1, ceil(Int, maximum(w -> w.workers, windows)))
println(file)
@printf("%d s: %d reads, %d processes. GC %.1f s in %d collections, bookkeeper %.1f s, %d of %d workers busy at most.\n\n",
    round(Int, windows[end].time), sum(w -> w.reads, windows), sum(w -> w.processes, windows),
    sum(w -> w.gc, windows), sum(w -> w.collections, windows), sum(w -> w.bookkeeper, windows),
    ceil(Int, maximum(w -> w.workers, windows)), workers)

# The chart: each row covers `step` seconds. Rates are per second; queues and the longest times are
# the maximum of the row. The bar shows the reads per second. A pass of the bookkeeper counts in the
# second in which it ends, so a long pass can take more than 100% of one second.
step = max(1, cld(length(windows), chart_rows))
groups = [windows[i:min(i + step - 1, end)] for i in 1:step:length(windows)]
top = maximum(g -> sum(w -> w.reads, g) / length(g), groups)
println("   time  reads/s  proc/s  workers  bookkeeper  GC  store  queued  given  unwritten  held  longest: pass  gap  job")
for g in groups
    n = length(g)
    reads = sum(w -> w.reads, g) / n
    bar = top > 0 ? repeat('█', round(Int, 20reads / top)) : ""
    @printf("%6.0fs  %7.1f  %6.1f  %7.1f  %9.0f%%  %2.0f%%  %4.0f%%  %6d  %5d  %9d  %4d  %12.2fs %4.1fs %4.1fs  %s\n",
        g[end].time, reads, sum(w -> w.processes, g) / n, sum(w -> w.workers, g) / n,
        100sum(w -> w.bookkeeper, g) / n, 100sum(w -> w.gc, g) / n, 100sum(w -> w.store, g) / n,
        maximum(w -> w.queued, g), maximum(w -> w.given, g), maximum(w -> w.unwritten, g), sum(w -> w.held, g),
        maximum(w -> w.pass, g), maximum(w -> w.gap, g), maximum(w -> w.job, g), bar)
end

# What happened in a window, from the largest share of its time down.
function causes(w)
    found = Tuple{Float64,String}[]
    w.gc >= 0.1 && push!(found, (w.gc, @sprintf("GC %.2f s in %d collections (%d full), threads stopping %.2f s", w.gc, w.collections, w.full, w.safepoint)))
    w.pass >= 0.1 && push!(found, (w.pass, @sprintf("bookkeeper busy %.2f s, longest pass %.2f s", w.bookkeeper, w.pass)))
    w.compile >= 0.1 && push!(found, (w.compile, @sprintf("compiler %.2f s", w.compile)))
    w.held > 0 && push!(found, (1.0, @sprintf("store backpressure: up to %d results wait for their stores, %d passes held jobs back", w.unwritten, w.held)))
    w.store >= 0.5 && push!(found, (w.store, @sprintf("store writes %.2f s", w.store)))
    w.job >= 0.5 && push!(found, (w.job, @sprintf("a job of %.1f s ended", w.job)))
    w.workers < 0.5workers && w.queued == 0 && push!(found, (0.5, @sprintf("workers idle (%.1f of %d busy), nothing ready to run", w.workers, workers)))
    w.late >= 0.2 && push!(found, (w.late, @sprintf("the interactive thread was held up %.2f s", w.late)))
    isempty(found) && return "no cause recorded"
    return join(last.(sort!(found; by=first, rev=true)), "; ")
end

# Consecutive seconds as one span: times and counts add up, the longest times and queues are the
# maximum, and the busy workers the mean.
function span(ws)
    adds = (:reads, :processes, :bookkeeper, :store, :written, :held, :gc, :collections, :full, :safepoint, :compile, :allocated)
    means = (:workers, :heap)
    merged(name) = name === :time ? ws[end].time : name in adds ? sum(w -> w[name], ws) :
        name in means ? sum(w -> w[name], ws) / length(ws) : maximum(w -> w[name], ws)
    return NamedTuple{Tuple(names)}(Tuple(merged(name) for name in names))
end
function spans(selected)
    runs = Vector{eltype(selected)}[]
    for w in selected
        isempty(runs) || w.time - runs[end][end].time > 1.5 ? push!(runs, [w]) : push!(runs[end], w)
    end
    return [(ws[1].time - 1, span(ws)) for ws in runs]
end

# A pause: work remained, and the items were not published for half a second, or nothing ended.
working(w) = w.queued + w.given + w.unwritten > 0
paused(w) = working(w) && (w.gap >= 0.5 || w.reads + w.processes == 0)
println("\nPauses: seconds with work left in which nothing ended, or the items were not published for 0.5 s")
for (from, w) in spans(filter(paused, windows))
    @printf("  %6.0f–%.0fs  longest gap %.1f s, %d reads: %s\n", from, w.time, w.gap, w.reads, causes(w))
end

# A drop: before the last read, reads per second below half the median of the seconds that read.
reading = sort([w.reads for w in windows if w.reads > 0])
median = isempty(reading) ? 0.0 : reading[cld(length(reading), 2)]
last_read = isempty(reading) ? 0.0 : windows[findlast(w -> w.reads > 0, windows)].time
@printf("\nDrops: seconds before the last read that read fewer than half of the median, %.0f reads/s\n", median)
for (from, w) in spans(filter(w -> w.time < last_read && working(w) && !paused(w) && w.reads < median / 2, windows))
    @printf("  %6.0f–%.0fs  %.0f reads/s: %s\n", from, w.time, w.reads / max(1, w.time - from), causes(w))
end
