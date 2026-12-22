# How long the interface waits while a project opens, and what the interactive thread does meanwhile.
#     julia --project=<DataBrowser>/bench --threads=2 probe.jl <items or script> <threads> <seconds> <out folder> [again]
# It starts `host.jl`, then acts as DataBrowserLive with the status window open. A connection of its
# own reads `status` every 50 ms: the time of that read is what the smallest action of a user waits.
# With `again`, it keeps the catalog of the last run and opens the project a second time.
using DataBrowser, Statistics
const REPO = pkgdir(DataBrowser)
include(joinpath(REPO, "bench", "session", "client.jl"))
const WHAT, THREADS, SECONDS, OUT = ARGS[1], ARGS[2], parse(Float64, ARGS[3]), mkpath(abspath(ARGS[4]))
const AGAIN = "again" in ARGS
const REAL = isfile(WHAT)
const SCRIPT = REAL ? abspath(WHAT) : joinpath(REPO, "bench", "session", "project.jl")
const FOLDER = REAL ? dirname(SCRIPT) : joinpath(OUT, "project")
if !REAL
    AGAIN || rm(FOLDER; recursive=true, force=true)
    mkpath(FOLDER)
    cp(joinpath(REPO, "bench", "session", "smooth.jl"), joinpath(FOLDER, "smooth.jl"); force=true)
    write(joinpath(FOLDER, "Project.toml"), "")
end
const LIBRARY = joinpath(OUT, Sys.isapple() ? "libclock.dylib" : "libclock.so")
run(`cc -O2 -shared -fPIC -o $LIBRARY $(joinpath(@__DIR__, "clock.c"))`)

events = Dict{String,Tuple{Float64,Any}}()
changed = Threads.Condition()
command = `$(Base.julia_cmd()[1]) --startup-file=no --project=$(REAL ? FOLDER : joinpath(REPO, "bench")) --threads=$THREADS $(joinpath(@__DIR__, "host.jl")) $SCRIPT $FOLDER $(joinpath(OUT, "host.json")) $LIBRARY $SECONDS`
extra = Pair{String,String}["SESSION_ITEMS" => (REAL ? "0" : WHAT), "SESSION_FOLDER" => FOLDER]
REAL && push!(extra, "SESSION_REAL" => "1")
launched = time()
host = open(pipeline(setenv(addenv(command, extra...); dir=FOLDER); stderr=joinpath(OUT, "host.log")), "r+")
errormonitor(@async begin
    for line in eachline(host)
        startswith(line, "@ ") || continue
        _, at, name, value = split(line, ' '; limit=4)
        @lock changed (events[name] = (parse(Float64, at), JSON.parse(value)); notify(changed))
    end
    wait(host)
    @lock changed notify(changed)
end)
event(name) = @lock changed begin
    while !haskey(events, name)
        process_exited(host) && error("The host ended before '$name': see $OUT/host.log")
        wait(changed)
    end
    events[name]
end
address = event("served")[2]["address"]
const START = event("project")[1]

# Every wait: the time it started, how long it took, and what it was.
waits = Tuple{Float64,Float64,String}[]
note(f, name) = (s = time(); x = f(); push!(waits, (s, time() - s, name)); x)
const STOP = Ref(false)
# The small action: a read of `status` on a connection of its own.
probe = Client(address)
pinging = errormonitor(@async while !STOP[]
    s = time()
    note(() -> read(probe, "status"), "status")
    sleep(max(0.001, 0.05 - (time() - s)))
end)
# The windows of DataBrowserLive and its status window, each reading its address at each revision.
client = Client(address)
const TREE, DATA = "view/tree/output", "view/data/output"
follow(address, ask) = errormonitor(@async begin
    subscribe(client, address)
    seen = -1
    while !STOP[]
        if revision(client, address) > seen
            seen = revision(client, address)
            try note(ask, "window $address") catch error; push!(waits, (time(), 0.0, "failed $address: $(first(sprint(showerror, error), 200))")) end
        else
            newer(client, address, seen; timeout=1)
        end
    end
end)
shown = String[]
follow("views", () -> read(client, "views"))
follow(TREE, () -> (r = read(client, TREE; range=[0, 60]); append!(empty!(shown), collect(String, Arrow.Table(r["output"]["items"]).id))))
follow("inbox", () -> read(client, "inbox"; range=[0, 24]))
follow("failed", () -> read(client, "failed"; range=[0, 24]))
follow("view/metadata/output", () -> read(client, "view/metadata/output"; range=[0, 40]))
follow("types", () -> read(client, "types"))
follow("timeline", () -> read(client, "timeline"; columns=["reads", "processes", "workers", "bookkeeper", "gc", "queued", "gap", "given"]))
follow("errors", () -> read(client, "errors"; range=[0, 30], columns=["id", "call", "summary"]))
follow("status", () -> read(client, "status"))
# A user who clicks another item of the tree each second: the time until the tree shows the selection,
# which is one write and one read, and until the data of the item is there.
clicking = errormonitor(@async begin
    subscribe(client, DATA)
    n = 0
    while !STOP[]
        sleep(1)
        isempty(shown) && continue
        x = shown[mod1(n += 7, length(shown))]
        try
            note("click") do
                write!(client, "view/tree/selection", [x])
                read(client, "view/tree/selection")
            end
            note("data of the clicked item") do
                while true
                    before = revision(client, DATA)
                    r = read(client, "$DATA/$(replace(x, "%" => "%25", "/" => "%2F"))"; rows=[0, 40])
                    (!r["working"] || STOP[]) && return r
                    newer(client, DATA, before; timeout=5)
                end
            end
        catch error
            push!(waits, (time(), 0.0, "failed click: $(first(sprint(showerror, error), 200))"))
        end
    end
end)
counts = Tuple{Float64,Int,Int,Int,Int}[]
while time() - START < SECONDS
    s = status(client)
    push!(counts, (time() - START, s["sources"], s["read"], s["completed"], s["total"]))
    length(counts) > 20 && all(c -> c[4] == c[5] && c[2] > 0 && c[2] == c[3], counts[end-10:end]) && !s["busy"] && break
    sleep(0.2)
end
idle_at = time() - START
STOP[] = true
sleep(0.3)
println(host, "save"); flush(host)
event("saved")
println(host, "close"); flush(host)
wait(host)
write(joinpath(OUT, "client.json"), JSON.json((; launched, start=START, idle=idle_at, waits=copy(waits), counts, events)))
include(joinpath(@__DIR__, "analyze.jl"))
analyze(OUT)
