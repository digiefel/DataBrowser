# Write `bench/results/timeline.html`: the page `bench/timeline.html` with the runs of the engine
# benchmark of all branches. The workflow on GitHub saves the `status.txt` and `timeline.toml` of
# each run as git notes on the commit it measured, under `refs/notes/benchmarks` and
# `refs/notes/timelines`; older runs are versions of `bench/status.txt` and `bench/timeline.toml` in
# the git history. A run in the working tree shows too. Each run of the engine benchmark rebuilds the
# page, and the workflow `website` publishes it at https://digiefel.github.io/DataBrowser/benchmarks/.
#
# - On top, the commit log, newest first, with its graph as `git log --graph` draws it. Commits
#   without a run fold into one row.
# - Below, a table that compares each measurement of one run, the head, with another, the base, in
#   groups by workload, with the limit and a chart of the last 20 runs.
# - At the bottom, the timeline of the head run, such as each opening of the scaling sweep, for the
#   runs that saved one.
#
#     julia bench/timeline.jl
#
# The page loads the vis-timeline library from unpkg.com, so it needs an internet connection.
using TOML

const BENCH = @__DIR__
const ROOT = dirname(BENCH)

# The commits of all branches, local and fetched, oldest first, each after its parents.
commits = Dict{String,Any}[]
for line in eachline(`git -C $ROOT log --branches --remotes --topo-order --reverse --date=format:%Y-%m-%d\ %H:%M --format=%H%x09%P%x09%h%x09%ad%x09%D%x09%s`)
    hash, parents, short, date, refs, subject = split(line, '\t'; limit=6)
    push!(commits, Dict{String,Any}("hash" => hash, "parents" => split(parents), "short" => short,
        "date" => date, "refs" => refs, "subject" => subject))
end
index = Dict(commit["hash"] => i - 1 for (i, commit) in enumerate(commits))

# The lane of each commit, as `git log --graph` assigns them from the newest commit: a commit takes the
# lane that waits for it, and its first parent then waits in that lane, its other parents in free
# lanes.
lanes = String[]
for commit in Iterators.reverse(commits)
    lane = something(findfirst(==(commit["hash"]), lanes), findfirst(isempty, lanes), length(lanes) + 1)
    lane > length(lanes) && push!(lanes, "")
    replace!(hash -> hash == commit["hash"] ? "" : hash, lanes)
    commit["lane"] = lane - 1
    parents = commit["parents"]
    lanes[lane] = isempty(parents) ? "" : first(parents)
    for parent in parents[2:end]
        parent in lanes && continue
        free = findfirst(isempty, lanes)
        free === nothing ? push!(lanes, parent) : (lanes[free] = parent)
    end
end
for commit in commits
    commit["parents"] = [index[parent] for parent in commit["parents"] if haskey(index, parent)]
end

# One run for each date of the engine section of status.txt, at the oldest commit that recorded it,
# and the run of the working tree, if it has not been committed.
texts = [(commit=index[hash], text=read(`git -C $ROOT show $hash:bench/status.txt`, String))
    for hash in eachline(`git -C $ROOT log --branches --remotes --topo-order --diff-filter=AM --format=%H -- bench/status.txt`)]
# Each line of `git notes list` is the object of a note, then the commit it belongs to.
notes(ref) = [(commit=split(line)[2], text=read(`git -C $ROOT cat-file -p $(split(line)[1])`, String))
    for line in eachline(ignorestatus(`git -C $ROOT notes --ref=$ref list`))]
append!(texts, [(commit=index[note.commit], text=note.text) for note in notes("benchmarks") if haskey(index, note.commit)])
isfile(joinpath(BENCH, "status.txt")) && pushfirst!(texts, (commit=length(commits), text=read(joinpath(BENCH, "status.txt"), String)))
runs = Dict{String,Dict{String,Any}}()
for (commit, text) in texts
    found = match(r"^# engine: (\S+);"m, text)
    found === nothing && continue
    # The names in the order of the lines, which is the order in which the benchmark took them.
    names, values, limits, failed = String[], Dict{String,Float64}(), Dict{String,Float64}(), String[]
    for line in eachline(IOBuffer(text))
        parsed = match(r"^(\w+)\s+(-?[\d.]+(?:e[-+]?\d+)?)(\s+FAILED:)?(?:\s+limit\s+([\d.]+))?", line)
        parsed === nothing && continue
        push!(names, parsed[1])
        values[parsed[1]] = parse(Float64, parsed[2])
        parsed[3] === nothing || push!(failed, parsed[1])
        parsed[4] === nothing || (limits[parsed[1]] = parse(Float64, parsed[4]))
    end
    # A run that several commits keep stays at the oldest of them.
    kept = get(runs, found[1], nothing)
    if kept === nothing || commit < kept["commit"]
        runs[found[1]] = Dict("time" => found[1], "commit" => commit, "names" => names, "values" => values, "limits" => limits, "failed" => failed)
    end
end
runs = sort(collect(values(runs)); by=run -> run["commit"])
# The working tree follows the current commit, in its lane.
head = index[readchomp(`git -C $ROOT rev-parse HEAD`)]
if any(run -> run["commit"] == length(commits), runs)
    push!(commits, Dict{String,Any}("hash" => "", "parents" => [head], "short" => "",
        "date" => "", "refs" => "", "subject" => "working tree", "lane" => commits[head + 1]["lane"]))
end

# The timeline of each run, from each version of timeline.toml and the working tree. The page finds
# the timeline of a run by its time.
files = [read(`git -C $ROOT show $hash:bench/timeline.toml`, String)
    for hash in eachline(`git -C $ROOT log --branches --remotes --diff-filter=AM --format=%H -- bench/timeline.toml`)]
append!(files, [note.text for note in notes("timelines")])
isfile(joinpath(BENCH, "timeline.toml")) && push!(files, read(joinpath(BENCH, "timeline.toml"), String))
timelines = [TOML.parse(file)["spans"] for file in unique(files)]

# The data as JavaScript literals.
js(x::AbstractString) = "\"" * escape_string(x) * "\""
js(x::Real) = isfinite(x) ? string(x isa Integer ? x : Float64(x)) : "null"
js(x::AbstractVector) = "[" * join(map(js, x), ",") * "]"
js(x::AbstractDict) = "{" * join((js(string(k)) * ":" * js(v) for (k, v) in x), ",") * "}"

# The page uses each commit's short hash only.
foreach(commit -> delete!(commit, "hash"), commits)
data = """
const COMMITS = $(js(commits));
const RUNS = $(js(runs));
const TIMELINES = $(js(timelines));
"""
output = joinpath(BENCH, "results", "timeline.html")
mkpath(dirname(output))
write(output, replace(read(joinpath(BENCH, "timeline.html"), String), "/*DATA*/" => data))
println("Wrote $(relpath(output, ROOT)) ($(filesize(output) ÷ 1000) KB): $(length(commits)) commits, $(length(runs)) runs, $(length(timelines)) with a timeline")
