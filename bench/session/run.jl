# The session benchmark: what a person waits for while using DataBrowser, from the start of Julia.
#
#     julia --project=bench bench/session/run.jl [items] [threads] [project script]
#
# It starts `host.jl` in a Julia process of its own, and acts as DataBrowserLive: it opens the
# windows of a first session, waits for the scan while it looks at items, closes the project, then
# opens it again in a new process, and scrolls, sorts, filters, opens items and plots, changes the
# source and edits the code. Each time is that of the client, from what the person did until the
# reply that shows it. The results go to `bench/results/session-<items>-<threads>t/`.
#
# Two environment variables tell what causes a result, each with results in a folder of its own:
# `SESSION_TREE_MIB` sets the memory limit of the tables behind the tree, and with
# `SESSION_WATCH_TREE=0` the first opening runs without any read of the tree, and nothing follows it.
# With `SESSION_TRACE=1`, each session also writes what Julia compiles to `<session>.trace`, and each
# result has in `traced` the bytes of that file when it was measured, which tells the compiles of two
# results apart. Printing the trace makes the session slower.
using DataBrowser
include("client.jl")
using Random, Statistics

const ITEMS = parse(Int, get(ARGS, 1, "20000"))
const THREADS = get(ARGS, 2, "4")
const PROJECT = abspath(get(ARGS, 3, joinpath(@__DIR__, "project.jl")))
# The script of a person, in a folder with the environment of their project: the session runs there,
# in place, with the items that the project has.
const REAL = isfile(joinpath(dirname(PROJECT), "Project.toml"))
const TRACE = get(ENV, "SESSION_TRACE", "0") == "1"
const WATCH = get(ENV, "SESSION_WATCH_TREE", "1") == "1"
const OUT = mkpath(joinpath(@__DIR__, "..", "results", "session-$(REAL ? "real" : ITEMS)-$(THREADS)t" *
    (haskey(ENV, "SESSION_TREE_MIB") ? "-tree$(ENV["SESSION_TREE_MIB"])" : "") * (WATCH ? "" : "-unwatched") * (TRACE ? "-trace" : "")))
const FOLDER = REAL ? dirname(PROJECT) : mktempdir()
const TREE, DATA = "views/tree/output", "views/data/output"
# The address of the output of the data view that shows the data of the item `x` in the view `data`:
# the address of the output of the view continues into it, with `/` and `%` of the id written as
# `%2F` and `%25`.
data_of(x) = "$DATA/$(replace(x, "%" => "%25", "/" => "%2F"))"
const PAGE = 99
if !REAL
    cp(joinpath(@__DIR__, "smooth.jl"), joinpath(FOLDER, "smooth.jl"))
    write(joinpath(FOLDER, "Project.toml"), "")
end

results = Dict{String,Any}[]
function record(session, name, value; fields...)
    TRACE && (fields = pairs((; fields..., traced=filesize(joinpath(OUT, "$session.trace")))))
    push!(results, Dict{String,Any}("session" => session, "name" => name, "value" => value, (String(k) => v for (k, v) in fields)...))
    println(rpad("$session $name", 46), value isa AbstractFloat ? round(value; digits=4) : value, "  ",
        join(("$k=$(v isa AbstractFloat ? round(v; digits=4) : v)" for (k, v) in fields), " "))
    flush(stdout)
    write(joinpath(OUT, "results.json"), JSON.json(results))
end

# ## The host process

struct Host
    process::Base.Process
    started::Float64
    events::Dict{String,Tuple{Float64,Any}}
    changed::Threads.Condition
end
function Host(session)
    command = `$(Base.julia_cmd()[1]) --startup-file=no --project=$(REAL ? FOLDER : dirname(@__DIR__)) --threads=$THREADS $(TRACE ? ["--trace-compile=$(joinpath(OUT, "$session.trace"))", "--trace-compile-timing"] : String[]) $(joinpath(@__DIR__, "host.jl")) $PROJECT $FOLDER`
    log = open(joinpath(OUT, "$session.log"), "w")
    started = time()
    process = open(pipeline(setenv(addenv(command, "SESSION_ITEMS" => ITEMS, "SESSION_FOLDER" => FOLDER, "SESSION_OUT" => OUT, (REAL ? ("SESSION_REAL" => 1,) : ())...); dir=FOLDER); stderr=log), "r+")
    host = Host(process, started, Dict(), Threads.Condition())
    errormonitor(@async begin
        for line in eachline(process)
            startswith(line, "@ ") || continue
            _, at, name, value = split(line, ' '; limit=4)
            @lock host.changed (host.events[name] = (parse(Float64, at), JSON.parse(value)); notify(host.changed))
        end
        ## The process can still run when its output ends: `event` then finds that it ended.
        wait(process)
        @lock host.changed notify(host.changed)
    end)
    return host
end
function event(host::Host, name)
    @lock host.changed while !haskey(host.events, name)
        process_exited(host.process) && error("The host ended before '$name': see $OUT")
        wait(host.changed)
    end
    return host.events[name]
end
function tell(host::Host, command, answer=nothing)
    answer === nothing || delete!(host.events, answer)
    println(host.process, command)
    flush(host.process)
    return answer === nothing ? nothing : event(host, answer)
end

# ## What a person does

"""The items of the tree at the positions `[first, last)`, counted from 0."""
page(client, first=0, last=first + PAGE) = Arrow.Table(read(client, TREE; range=[first, last])["output"]["items"])

"""The seconds until a window shows the data of the item `x`, which may have to be read and processed."""
function show_data(client, x)
    started = time()
    while true
        before = revision(client, DATA)
        reply = read(client, data_of(x); rows=[0, 40])
        if !reply["working"]
            haskey(reply, "table") || REAL || error("The data of $x is no table: $reply")
            return time() - started, reply
        end
        newer(client, DATA, before; timeout=60) || error("The data of $x did not come")
    end
end

"""
Write `value` to a state of the tree; the seconds until the first page of the changed tree. The
host answers the messages of a client in their order, so the page is of the new state.
"""
function change_tree(client, state, value)
    started = time()
    write!(client, "views/tree/state/$state", value)
    reply = read(client, TREE; range=[0, PAGE])
    return time() - started, reply
end

"""Run `work`; when the host answers with an error, save the first line of it as the result `name`."""
function attempt(work, session, name)
    try
        return work()
    catch error
        error isa ErrorException && occursin("Out of Memory", error.msg) || rethrow()
        record(session, "$name: FAILED", nothing; error=match(r"Out of Memory[^\n]*", error.msg).match)
        return nothing
    end
end

function spread(session, name, seconds; fields...)
    sorted = sort(seconds)
    record(session, name, median(sorted); n=length(sorted), p95=sorted[ceil(Int, 0.95length(sorted))], max=sorted[end], fields...)
end

select!(client, ids) = write!(client, "views/tree/output/selection", ids)

# The windows that DataBrowserLive opens, and the first reply of each.
function connect(host, session)
    (at, value) = event(host, "served")
    for name in ("started", "loaded", "project", "opened", "views", "served")
        (t, v) = event(host, name)
        record(session, "host $name", t - host.started; (v === nothing ? () : (Symbol(k) => x for (k, x) in v if k == "compile"))...)
    end
    client = Client(value["address"])
    foreach(address -> subscribe(client, address), ("views", "clients/DataBrowserLive/layout", "status", "failed", "inbox", TREE,
        "views/tree/output/selection", "views/tree/state/expanded", "views/metadata/output", DATA))
    foreach(address -> read(client, address), ("clients/DataBrowserLive/layout", "views", "status"))
    record(session, "client connected", time() - host.started)
    return client
end

"""
Follow the tree and the inbox as the windows do, until the workspace is idle. Each 2 s, look at one
item that the tree shows, as a person does while the project loads.
"""
function follow(client, host, session)
    shown, inbox, opened, looked, pages, quiet = nothing, nothing, Float64[], time(), Float64[], 0
    progress, rng, failed = Tuple{Float64,Int,Int}[], Xoshiro(1), 0
    seen = -1
    while true
        if inbox === nothing
            total = read(client, "inbox"; range=[0, 24])["total"]
            total > 0 && (inbox = time() - host.started; record(session, "placeholder items listed", inbox; total))
        end
        if WATCH && revision(client, TREE) > seen
            seen, asked = revision(client, TREE), time()
            lines = try
                page(client)
            catch error
                error isa ErrorException && occursin("Out of Memory", error.msg) || rethrow()
                ## The window keeps the lines that it had, and asks again at the next revision.
                failed += 1
                nothing
            end
            push!(pages, time() - asked)
            if shown === nothing && lines !== nothing && length(lines.id) > 1
                shown = time() - host.started
                record(session, "tree shows items", shown; lines=length(lines.id))
            end
            if shown !== nothing && time() - looked > 2 && !(REAL && isempty(RUNS))
                ## A source item may still wait for its read: `run` ids exist from the start.
                x = REAL ? RUNS[rand(rng, eachindex(RUNS))] : "lab/run$(lpad(rand(rng, 1:ITEMS), 8, '0'))"
                select!(client, [x])
                push!(opened, first(show_data(client, x)))
                looked = time()
            end
        end
        now = status(client)
        push!(progress, (time() - host.started, now["read"], now["sources"]))
        quiet = now["busy"] ? 0 : quiet + 1
        quiet >= 2 && (shown !== nothing || failed > 0 || !WATCH) && break
        sleep(0.05)
    end
    record(session, "idle", time() - host.started)
    isempty(pages) || spread(session, "page of the tree while loading", pages; failed)
    attempt(() -> record(session, "page of the tree when idle", (s = time(); page(client); time() - s)), session, "page of the tree when idle")
    isempty(opened) || spread(session, "open an item while loading", opened)
    write(joinpath(OUT, "$session-progress.json"), JSON.json(progress))
end

function report(host, name)
    tell(host, "report $name", "reported")
end
# With `empty`, the host also empties its cache: `left` is the live memory after that.
function memory(host, session; empty=false)
    (_, value) = tell(host, empty ? "memory empty" : "memory", "memory")
    record(session, "memory RSS MiB", value["rss"]; live=value["live"], held=value["held"], left=value["left"], columns=value["columns"], fields=JSON.json(value["fields"]))
end

"""
Select `ids`; the seconds until the plot window `window` has the messages that draw their figure.
Each figure has a `start` of its own, the number of messages before it.
"""
function plot!(client, ids, window)
    address = "views/plot/output"
    opened = revision(client, address; window) >= 0
    start = opened ? read(client, address; window)["start"] : -1
    started = time()
    select!(client, ids)
    opened || subscribe(client, address; window, width=800, height=600)
    while true
        before = revision(client, address; window)
        reply = read(client, address; window)
        if reply["start"] > start && !isempty(reply["messages"])
            write!(client, address, Dict("confirmed" => reply["range"][2], "opened" => reply["opened"]); window)
            return time() - started
        end
        newer(client, address, before; timeout=1, window)
        time() - started > 120 && error("No plot of $ids: ", reply["state"], " ", reply["message"])
    end
end

function browse(client, host, session, rng)
    tell(host, "profile", "profiling")
    ## A change of the tree that fails leaves its state changed, as in a window.
    change(name, state, value) = attempt(session, name) do
        (seconds, reply) = change_tree(client, state, value)
        record(session, name, seconds; total=reply["output"]["total"])
        reply["output"]["total"]
    end
    scroll(name, starts) = attempt(session, name) do
        spread(session, name, [(s = time(); page(client, r); time() - s) for r in starts])
    end
    ## Every item at the first level, as a person sees a flat list.
    kinds = table(read(client, "grouptypes"))
    ## The metadata to sort by, the words to look for, and a condition.
    (key, two, words, from) = REAL ? ("timestamp", "chip, timestamp DESC", ("a15", "a15 d1"), "2026-09-01") :
        ("temperature", "operator, time DESC", ("c0001", "c0001 s3"), "310")
    total = something(change("show every item in one list", "groupby", Dict(k => false for k in kinds.kind)), ITEMS)
    anywhere() = rand(rng, 0:max(0, total - PAGE), 40)
    scroll("scroll to a random page", anywhere())
    scroll("scroll to the next page", 40 .* (1:40))
    for (name, sort) in ("label" => "label DESC", "metadata, first" => "$key DESC", "metadata, again" => "$key ASC", "two keys" => two)
        change("sort by $name", "sort", sort)
    end
    scroll("scroll a sorted tree", anywhere())
    for word in (words..., "")
        change(isempty(word) ? "clear the filter" : "filter '$word'", "filter", isempty(word) ? "" : "contains(lower(label), '$word')")
    end
    change("condition on metadata", "filter", "\"$key\" >= '$from'")
    change("clear the condition", "filter", "")
    change("group the tree again", "groupby", Dict{String,Bool}())
    change("sort the groups by label", "sort", "label")
    lines = attempt(() -> page(client), session, "page of the grouped tree")
    lines === nothing || change("expand a group", "expanded", [lines.id[findfirst(lines.group)]])
    report(host, "$session-browse")
end

# The items of a real project that a session looks at: 60 of those that draw a plot. The same ones
# in each session.
const RUNS = String[]
function choose!(client, rng)
    kinds = table(read(client, "grouptypes"))
    (_, reply) = change_tree(client, "groupby", Dict(k => false for k in kinds.kind))
    lines = page(client, 0, reply["output"]["total"])
    ## An item whose code throws has no data, and no plot.
    for x in shuffle(rng, [x for (x, group) in zip(lines.id, lines.group) if !group && occursin("#pundfatigue:", x)])
        length(RUNS) == 60 && break
        select!(client, [x])
        (_, reply) = show_data(client, x)
        haskey(reply, "table") && push!(RUNS, x)
    end
    change_tree(client, "groupby", Dict{String,Bool}())
end

function look(client, host, session, rng)
    runs = REAL ? RUNS : ["lab/run$(lpad(n, 8, '0'))" for n in randperm(rng, ITEMS)[1:60]]
    tell(host, "profile", "profiling")
    ## The first item of a session, then others, then the same ones again.
    for (name, ids) in ("open the first item" => runs[1:1], "open an item" => runs[2:25], "open an item again" => runs[2:25])
        spread(session, name, [(select!(client, [x]); first(show_data(client, x))) for x in ids])
    end
    record(session, "first plot", plot!(client, runs[26:26], "a"))
    sleep(1)
    seconds = [(s = plot!(client, [x], "a"); sleep(0.3); s) for x in runs[27:40]]
    spread(session, "plot another item", seconds; each=join(round.(seconds; digits=2), ' '))
    record(session, "plot 20 items", plot!(client, runs[41:60], "a"))
    sleep(1)
    report(host, "$session-look")
end

# The peak of `x` in the metadata, which `analyze` gives: it tells a new result from an old one.
function follow_result(client, x, old; timeout=60)
    started, odd = time(), Ref("")
    while time() - started < timeout
        before = revision(client, DATA)
        reply = read(client, data_of(x); rows=[0, 40])
        ## While the new version is computed, the item can have no data.
        !reply["working"] && haskey(reply, "table") && reply["table"] != old && return time() - started, reply["table"]
        reply["working"] || haskey(reply, "table") || (odd[] = string(reply))
        newer(client, DATA, before; timeout=5)
    end
    error("$x did not change: ", odd[])
end
function idle(client)
    while true
        status(client)["busy"] || (sleep(0.05); status(client)["busy"] || return time())
        sleep(0.02)
    end
end

# An edit at the REPL of a function that computes the shown item.
function redefine(client, host, session, name)
    x = RUNS[1]
    select!(client, [x])
    show_data(client, x)
    before = status(client)["completed"]
    tell(host, "profile", "profiling")
    started = time()
    tell(host, "redefine src/PUND.jl $name", "redefined")
    while !read(client, data_of(x); rows=[0, 40])["working"]
        time() - started > 30 && return record(session, "edit of $name: never recomputed", nothing)
        sleep(0.005)
    end
    record(session, "edit of $name: noticed", time() - started)
    show_data(client, x)
    record(session, "edit of $name: shown item updates", time() - started)
    record(session, "edit of $name: idle", idle(client) - started; completed=status(client)["completed"] - before)
    report(host, "$session-$name")
end

function edit(client, host, session)
    x = "lab/run00000007"
    select!(client, [x])
    (_, reply) = show_data(client, x)
    old = reply["table"]
    tell(host, "profile", "profiling")
    for repeat in 1:5
        tell(host, "change 7 7")
        (seconds, old) = follow_result(client, x, old)
        record(session, "measured again: shown item updates", seconds; repeat)
        idle(client)
    end
    started = time()
    tell(host, "change $(ITEMS + 1) $(ITEMS + 1)")
    while true
        ## A read of an item that the workspace does not have yet gives an error.
        try
            read(client, data_of("lab/run$(lpad(ITEMS + 1, 8, '0'))"); rows=[0, 40])["working"] || break
        catch error
            error isa ErrorException && occursin("no item", error.msg) || rethrow()
        end
        sleep(0.005)
    end
    record(session, "new measurement: can be opened", time() - started)
    many = min(1000, ITEMS ÷ 2)
    started = time()
    tell(host, "change 1001 $(1000 + many)")
    sleep(0.05)
    record(session, "$many measured again: idle", idle(client) - started)
    report(host, "$session-source")
    tell(host, "profile", "profiling")
    (_, reply) = show_data(client, x)
    old = reply["table"]
    started = time()
    path = joinpath(FOLDER, "smooth.jl")
    write(path, replace(read(path, String), "weight(n) = n" => "weight(n) = n + 0.5"))
    (seconds, _) = follow_result(client, x, old; timeout=120)
    record(session, "code edit: shown item updates", seconds)
    record(session, "code edit: idle", idle(client) - started)
    report(host, "$session-code")
end

function finish(client, host, session)
    (_, value) = tell(host, "close", "closed")
    record(session, "close", value["seconds"])
    wait(host.process)
end

rng = Xoshiro(3)
host = Host("first")
client = connect(host, "first")
tell(host, "profile", "profiling")
follow(client, host, "first")
report(host, "first-scan")
WATCH || (memory(host, "first"; empty=true); finish(client, host, "first"); exit())
REAL ? choose!(client, rng) : look(client, host, "first", rng)
memory(host, "first"; empty=true)
finish(client, host, "first")
for file in filter(file -> !REAL || occursin(r"^catalog|\.values\.duckdb$", file), readdir(FOLDER))
    path = joinpath(FOLDER, file)
    size = isdir(path) ? sum(filesize, joinpath.(path, readdir(path)); init=0) : filesize(path)
    size > 2^20 && record("first", "file $file MiB", size / 2^20)
end

for session in ("reopen", "reopen2")
    global host = Host(session)
    global client = connect(host, session)
    tell(host, "profile", "profiling")
    follow(client, host, session)
    report(host, "$session-open")
    if session == "reopen"
        look(client, host, session, rng)
        browse(client, host, session, rng)
        memory(host, session)
        REAL ? foreach(name -> redefine(client, host, session, name), ("pund_remanence", "pund_readouts")) : edit(client, host, session)
    end
    finish(client, host, session)
end
