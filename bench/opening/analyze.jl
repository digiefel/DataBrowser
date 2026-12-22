# Print the waits that `probe.mjs` measured, second by second, and what the interactive thread did in them.
using DataBrowser: JSON
using Statistics
# What the interactive thread did at a sample, from its stack.
function group(stack)
    stack == "[asleep]" && return "nothing: it slept"
    names = split(stack, " > ")
    whose = "bookkeep!" in names ? "bookkeeper" : "answer" in names ? "answers to the client" : "tell!" in names ? "tell!" :
        "record!" in names ? "timeline" : "work!" in names ? "interactive worker" : any(startswith("call_subscribers!"), names) ? "subscribers" : "other tasks"
    "[GC]" in names && return "GC"
    "[compile]" in names && return "compile, for: $whose"
    return whose
end
function analyze(out; long=0.05)
    c, h = JSON.parsefile(joinpath(out, "client.json")), JSON.parsefile(joinpath(out, "host.json"))
    t0 = c["start"]
    println("\nJulia started ", round(t0 - c["launched"]; digits=1), " s before the opening; served at ", round(c["events"]["served"][1] - t0; digits=2),
        " s; ", c["events"]["served"][2], "; ended at ", round(c["idle"]; digits=1), " s with ", c["counts"][end])
    ## The clock can count the end of a collection twice: the second entry then has no start.
    gcs = [(a - t0, b - t0) for (a, b) in h["gcs"] if a > 0]
    println("GC: ", length(gcs), " collections, ", round(sum(b - a for (a, b) in gcs; init=0.0); digits=2), " s, longest ", round(maximum(b - a for (a, b) in gcs; init=0.0); digits=3), " s")
    waits = [(w[1] - t0, w[2], w[3]) for w in c["waits"]]
    println("\nwhat waited                         n   median ms     p95     max")
    for name in sort!(unique(last.(waits)))
        startswith(name, "failed ") && !startswith(name, "failed click") && occursin(":", name) && (println(name); continue)
        s = sort([w[2] for w in waits if w[3] == name]) .* 1e3
        println(rpad(name, 32), lpad(length(s), 5), lpad(round(median(s); digits=1), 12), lpad(round(s[ceil(Int, 0.95length(s))]; digits=1), 8), lpad(round(s[end]; digits=1), 8))
    end
    ## The host answers the messages of one connection one after another, so a message waits for those
    ## before it. The windows share a connection: what each message took once its turn came.
    line = sort!([(w[1], w[1] + w[2], w[3]) for w in waits if w[3] != "status" && !startswith(w[3], "data of") && w[3] != "click"]; by=x -> x[2])
    held, turn = Dict{String,Vector{Float64}}(), 0.0
    longest = Tuple{Float64,Float64,String}[]
    for (a, b, name) in line
        own = b - max(a, turn)
        push!(get!(held, name, Float64[]), own)
        push!(longest, (own, b - own, name))
        turn = b
    end
    println("\nthe windows: seconds in all that each message waited for its turn or an answer, and that it held the turn")
    for name in sort!(collect(keys(held)); by=name -> -sum(held[name]))
        println(rpad(name, 32), lpad(round(sum(w[2] for w in waits if w[3] == name); digits=2), 8), lpad(round(sum(held[name]); digits=2), 8))
    end
    println("the longest turns: ", join(("$name $(round(own; digits=2)) s at $(round(a; digits=1)) s" for (own, a, name) in first(sort!(longest; rev=true), 12)), ", "))
    samples = [(s[1] - t0, group(s[3]), s[3]) for s in h["samples"]]
    in_gc(t) = any(((a, b),) -> a <= t <= b, gcs)
    samples = [(t, in_gc(t) ? "GC" : g, s) for (t, g, s) in samples]
    println("\nsecond by second: longest status read, GC, and the share of the samples of the interactive thread, in %")
    kinds = sort!(unique(getindex.(samples, 2)))
    for second in 0:ceil(Int, c["idle"])
        inside(t) = second <= t < second + 1
        own = [w[2] for w in waits if w[3] == "status" && inside(w[1])]
        isempty(own) && !any(s -> inside(s[1]), samples) && continue
        tally = Dict{String,Int}()
        foreach(s -> inside(s[1]) && (tally[s[2]] = get(tally, s[2], 0) + 1), samples)
        all = max(1, sum(values(tally); init=0))
        println(lpad(second, 3), " s  max ", lpad(isempty(own) ? "-" : round(Int, 1e3maximum(own)), 5), "  median ", lpad(isempty(own) ? "-" : round(1e3median(own); digits=1), 6), "  | ",
            join(("$k $(round(Int, 100n/all))" for (k, n) in sort!(collect(tally); by=last, rev=true)), ", "))
    end
    println("\nIn the status reads longer than $(round(Int, 1e3long)) ms, the interactive thread did:")
    slow = [(w[1], w[1] + w[2]) for w in waits if w[3] == "status" && w[2] > long]
    tally, stacks = Dict{String,Int}(), Dict{String,Int}()
    for (t, g, s) in samples
        any(((a, b),) -> a <= t <= b, slow) || continue
        tally[g] = get(tally, g, 0) + 1
        key = g == "GC" ? "GC" : join(first(split(s, " > "), 9), " > ")
        stacks[key] = get(stacks, key, 0) + 1
    end
    total = sum(b - a for (a, b) in slow; init=0.0)
    println(length(slow), " reads, ", round(total; digits=2), " s in all")
    ## The profiler misses some samples, so each share is of the samples it took.
    share(n) = lpad(round(1e2n / max(1, sum(values(tally); init=0)); digits=1), 6) * " %  "
    foreach(((k, n),) -> println("  ", share(n), k), sort!(collect(tally); by=last, rev=true))
    println("by stack:")
    foreach(((k, n),) -> println("  ", share(n), k), first(sort!(collect(stacks); by=last, rev=true), 25))
    println("other threads, samples: ", h["others"])
    t = h["timeline"]
    println("\ntimeline: time reads processes bookkeeper pass gc safepoint compile late queued")
    for i in eachindex(t["time"])
        println(join((lpad(round(t[k][i]; digits=3), 9) for k in ("time", "reads", "processes", "bookkeeper", "pass", "gc", "safepoint", "compile", "late", "queued")), " "))
    end
end
abspath(PROGRAM_FILE) == @__FILE__() && analyze(ARGS[1])
