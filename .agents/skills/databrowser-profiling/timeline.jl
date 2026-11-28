# Print the timeline of a workspace: what its engine did in each second, as a chart of rows, then
# each pause and each drop of the reads with what happened in it. The workspace keeps the last 10
# minutes of its timeline in memory, at the address `timeline`. In a session that has a workspace:
#
#     include(".agents/skills/databrowser-profiling/timeline.jl")
#     windows = timeline_windows(workspace)   # the seconds that the workspace keeps now
#     print_timeline(windows)                 # with `rows`, the rows of the chart: 40 by default
#     write_timeline("timeline.tsv", windows) # a file, one line each second
#
# A scan that lasts more than 10 minutes calls `timeline_windows(workspace, windows)` every few
# minutes, which adds to `windows` the seconds that it lacks. From the shell, the script prints a
# file that `write_timeline` wrote:
#
#     julia timeline.jl file [rows]
using Printf

"""The seconds of the timeline of `workspace` that `windows` lacks, added to it, oldest first."""
function timeline_windows(workspace, windows=NamedTuple[])
    table = read(workspace, "timeline").table
    names = Tuple(keys(table))
    for i in eachindex(table.time)
        w = NamedTuple{names}(Tuple(Float64(table[name][i]) for name in names))
        isempty(windows) || w.time > windows[end].time || continue
        push!(windows, w)
    end
    return windows
end

function write_timeline(file, windows)
    open(file, "w") do io
        println(io, join(keys(windows[1]), '\t'))
        foreach(w -> println(io, join((@sprintf("%.4g", x) for x in w), '\t')), windows)
    end
end

function read_timeline(file)
    lines = readlines(file)
    names = Tuple(Symbol.(split(lines[1], '\t')))
    return [NamedTuple{names}(Tuple(parse(Float64, x) for x in split(line, '\t'))) for line in lines[2:end] if !isempty(line)]
end

# What happened in a window, from the largest share of its time down. `workers` is the number of
# workers.
function causes(w, workers)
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
    names = keys(ws[1])
    return NamedTuple{names}(Tuple(merged(name) for name in names))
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

"""Print `windows` as a chart of `chart_rows` rows, then each pause and each drop of the reads."""
function print_timeline(windows, chart_rows=40)
    isempty(windows) && (println("The timeline has no second yet."); return)
    workers = max(1, ceil(Int, maximum(w -> w.workers, windows)))
    @printf("%d s: %d reads, %d processes. GC %.1f s in %d collections, bookkeeper %.1f s, %d workers busy at most.\n\n",
        round(Int, windows[end].time), sum(w -> w.reads, windows), sum(w -> w.processes, windows),
        sum(w -> w.gc, windows), sum(w -> w.collections, windows), sum(w -> w.bookkeeper, windows), workers)

    # The chart: each row covers `step` seconds. Rates are per second; queues and the longest times
    # are the maximum of the row. The bar shows the reads per second. A pass of the bookkeeper
    # counts in the second in which it ends, so a long pass can take more than 100% of one second.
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

    println("\nPauses: seconds with work left in which nothing ended, or the items were not published for 0.5 s")
    for (from, w) in spans(filter(paused, windows))
        @printf("  %6.0f–%.0fs  longest gap %.1f s, %d reads: %s\n", from, w.time, w.gap, w.reads, causes(w, workers))
    end

    # A drop: before the last read, reads per second below half the median of the seconds that read.
    reading = sort([w.reads for w in windows if w.reads > 0])
    median = isempty(reading) ? 0.0 : reading[cld(length(reading), 2)]
    last_read = isempty(reading) ? 0.0 : windows[findlast(w -> w.reads > 0, windows)].time
    @printf("\nDrops: seconds before the last read that read fewer than half of the median, %.0f reads/s\n", median)
    for (from, w) in spans(filter(w -> w.time < last_read && working(w) && !paused(w) && w.reads < median / 2, windows))
        @printf("  %6.0f–%.0fs  %.0f reads/s: %s\n", from, w.time, w.reads / max(1, w.time - from), causes(w, workers))
    end
end

if abspath(PROGRAM_FILE) == @__FILE__
    isempty(ARGS) && error("Give the file of a timeline, as `write_timeline` writes it")
    print_timeline(read_timeline(ARGS[1]), length(ARGS) >= 2 ? parse(Int, ARGS[2]) : 40)
end
