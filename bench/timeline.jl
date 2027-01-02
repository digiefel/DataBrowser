# Write `bench/results/timeline.html`: the page `bench/timeline.html` with the runs of the engine
# benchmark of all branches. The workflow on GitHub saves the `status.txt` and `timeline.toml` of
# each run as git notes on the commit it measured, under `refs/notes/benchmarks` and
# `refs/notes/timelines`. Runs on other computers are notes under `refs/notes/submissions`; older runs are versions of `bench/status.txt` and `bench/timeline.toml` in
# the git history. A run in the working tree shows too. Each run of the engine benchmark rebuilds the
# page, and the workflow publishes it at https://digiefel.github.io/DataBrowser/.
#
#     julia bench/timeline.jl
#
# This file collects the data, and the page does the statistics, because they depend on the
# measurement that the reader chooses:
#
#     git log, git notes ──▶ COMMITS, RUNS, TIMELINES ──┐
#     gh api pulls       ──▶ PULLS                    ──┴─▶ timeline.html: speed of each machine,
#                                                           changes, charts
#
# The titles of the pull requests come from GitHub, through its command line tool `gh`. Without `gh`, or
# without a connection, the page shows branches and commits only. The page loads the vis-timeline
# library from unpkg.com, so it needs an internet connection.
using TOML

const BENCH = @__DIR__
const ROOT = dirname(BENCH)

# The lines that a git command prints, or none when it fails.
git(arguments...) = readlines(pipeline(ignorestatus(`git -C $ROOT $(collect(String, arguments))`); stderr=devnull))

# Each line of `git notes list` is the object of a note, then the commit it belongs to. A forced push
# or a deleted branch leaves commits that no branch holds; GitHub still gives them by their hash.
notes(ref) = [split(line) for line in git("notes", "--ref=$ref", "list")]
# The contents of git objects, each a hash or `<commit>:<path>`, read with one git command. The answer to
# each is a line with its type and size, then its bytes and a line break.
function contents(objects)
    output = IOBuffer(read(pipeline(IOBuffer(join(objects, '\n')), `git -C $ROOT cat-file --batch`)))
    return [String(read(output, parse(Int, last(split(readline(output)))) + 1)) for _ in objects]
end
exists(hash) = success(pipeline(`git -C $ROOT cat-file -e $hash`; stderr=devnull))
measured = unique(String(commit) for (_, commit) in [notes("benchmarks"); notes("submissions")])
lost = filter(!exists, measured)
isempty(lost) || git("fetch", "origin", lost...)
filter!(exists, measured)

# The commits of all branches, local and fetched, and those of the notes, oldest first, each after its
# parents.
commits = Dict{String,Any}[]
for line in eachline(`git -C $ROOT log $measured --branches --remotes --topo-order --reverse --date=format:%Y-%m-%d\ %H:%M --format=%H%x09%P%x09%h%x09%ad%x09%D%x09%s`)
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

# The commits that the commit `tip` contains and none of `excluded` does, newest first.
function contained(tip::Int, excluded::Vector{Int})
    ## 1 for a commit of `tip`, 2 for one of `excluded`. A commit comes after its parents, so one pass
    ## from the newest to the oldest reaches every commit from its children.
    marks = zeros(UInt8, length(commits))
    marks[tip + 1] = 1
    marks[excluded .+ 1] .= 2
    for i in length(commits):-1:1, parent in commits[i]["parents"]
        marks[parent + 1] = max(marks[parent + 1], marks[i])
    end
    return [i - 1 for i in length(commits):-1:1 if marks[i] == 1]
end

# The commits that `main` contains. The benchmark's job on GitHub clones only the pushed commit, which then stands in.
main = index[only(git("rev-parse", first(filter(exists, ["origin/main", "main", "HEAD"]))))]
for commit in contained(main, Int[])
    commits[commit + 1]["main"] = true
end

# The pull requests, newest first, and the one that each commit belongs to: the smallest that contains it,
# as a pull request on top of another one contains the commits of both.
pulls = Dict{String,Any}[]
if Sys.which("gh") !== nothing
    fields = ".[] | [.number, .state, (.merged_at != null), .head.sha, .base.sha, .title] | @tsv"
    for page in Iterators.countfrom(1)
        lines = readlines(pipeline(ignorestatus(Cmd(
            `gh api "repos/{owner}/{repo}/pulls?state=all&per_page=100&page=$page" --jq $fields`; dir=ROOT)); stderr=devnull))
        isempty(lines) && break
        for line in lines
            number, state, merged, head, base, title = split(line, '\t'; limit=6)
            push!(pulls, Dict{String,Any}("number" => parse(Int, number), "open" => state == "open",
                "merged" => merged == "true", "head" => head, "base" => base, "title" => title))
        end
    end
end
sizes = Dict{Int,Int}()
for pull in pulls
    haskey(index, pull["head"]) || continue
    excluded = [index[hash] for hash in (pull["base"],) if haskey(index, hash)]
    pull["open"] && push!(excluded, main)
    own = contained(index[pull["head"]], excluded)
    for commit in own
        length(own) < get(sizes, commit, typemax(Int)) || continue
        sizes[commit] = length(own)
        commits[commit + 1]["pull"] = pull["number"]
    end
end
for commit in commits
    merge = match(r"^Merge pull request #(\d+) ", commit["subject"])
    merge === nothing || (commit["pull"] = parse(Int, merge[1]))
end

# The commits that change what the benchmark does, so that its results before and after can differ for
# that reason alone.
for hash in git("log", "--branches", "--remotes", "--no-merges", "--format=%H", "--", "bench/workloads.jl")
    commits[index[hash] + 1]["benchmark"] = true
end

# The processors of the runs whose `status.txt` has no line `# machine:`. All runs on Linux were on
# GitHub's machines, and all others on one MacBook Pro.
function machine(text)
    header = match(r"^# Julia (\S+); (\d+) threads; ([^;]+); (\S+)"m, text)
    threads, cpu, system = parse(Int, header[2]), String(header[3]), String(header[4])
    line = match(r"^# machine: ([^;]+); (\d+) cores; (\d+) GB(?:; (.+))?$"m, text)
    model, cores, memory, place = line !== nothing ? (String(line[1]), parse(Int, line[2]), parse(Int, line[3]), something(line[4], "")) :
        startswith(system, "Linux") ? ("", 4, 16, "GitHub") : ("Apple M1 Pro", 10, 16, "MacBook Pro")
    return Dict{String,Any}("cpu" => cpu, "model" => model, "system" => system, "cores" => cores,
        "memory" => memory, "threads" => threads, "place" => place)
end

# One run for each date of the engine section of status.txt, at the oldest commit that recorded it,
# and the run of the working tree, if it has not been committed. A note under `submissions` holds the
# `status.txt` of every run of its commit, one after the other.
versions(path) = git("log", "--branches", "--remotes", "--topo-order", "--diff-filter=AM", "--format=%H", "--", path)
saved = versions("bench/status.txt")
texts = [(commit=index[hash], text=text) for (hash, text) in zip(saved, contents(saved .* ":bench/status.txt"))]
noted = filter(note -> haskey(index, note[2]), [notes("benchmarks"); notes("submissions")])
for ((_, hash), text) in zip(noted, contents(first.(noted))), run in split(text, r"^(?=# Julia )"m; keepempty=false)
    push!(texts, (commit=index[hash], text=String(run)))
end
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
        runs[found[1]] = Dict("time" => found[1], "commit" => commit, "names" => names, "values" => values, "limits" => limits, "failed" => failed,
            "machine" => machine(text), "packages" => something(match(r"^# packages: (.*)$"m, text), [""])[1])
    end
end
runs = sort(collect(values(runs)); by=run -> run["commit"])
# The working tree follows the current commit, in its lane.
head = index[readchomp(`git -C $ROOT rev-parse HEAD`)]
if any(run -> run["commit"] == length(commits), runs)
    push!(commits, Dict{String,Any}("hash" => "", "parents" => [head], "short" => "",
        "date" => "", "refs" => "", "subject" => "working tree", "lane" => commits[head + 1]["lane"]))
end

# The runs that came before each run: the newest measured commits that its commit contains. The runs
# of GitHub's machines follow one another, whichever processor they got, and so do the runs of each other
# machine. `reached` also gives them for the commits without a run, such as the last one of a pull request.
pool(run) = run["machine"]["place"] == "GitHub" ? "github" : join((run["machine"][part] for part in ("cpu", "model", "cores", "memory", "threads")), " ")
function previous_runs(measured::Set{Int})
    reached = Vector{Int}[]
    ## All measured commits that a measured commit contains, to drop the older ones of a branch.
    contains = Dict{Int,Set{Int}}()
    previous = Dict{Int,Vector{Int}}()
    for (i, commit) in enumerate(commits)
        found = unique(reduce(vcat, (reached[p + 1] for p in commit["parents"]); init=Int[]))
        found = filter(a -> !any(b -> a in contains[b], found), found)
        if i - 1 in measured
            previous[i - 1] = found
            contains[i - 1] = union(Set(found), (contains[p] for p in found)...)
            push!(reached, [i - 1])
        else
            push!(reached, found)
        end
    end
    return previous, reached
end
for name in unique(pool.(runs))
    members = filter(run -> pool(run) == name, runs)
    previous, reached = previous_runs(Set(run["commit"] for run in members))
    for run in members
        run["pool"] = name
        run["previous"] = previous[run["commit"]]
        ## The commits since the runs before, newest first; the first run of a pool has none before it.
        run["changes"] = isempty(run["previous"]) ? Int[] : contained(run["commit"], run["previous"])
    end
    for pull in pulls
        haskey(index, pull["head"]) && (get!(Dict{String,Any}, pull, "runs")[name] = reached[index[pull["head"]] + 1])
    end
end

# The timeline of each run, from each version of timeline.toml and the working tree. The page finds
# the timeline of a run by its time.
files = [contents(versions("bench/timeline.toml") .* ":bench/timeline.toml"); contents(first.(notes("timelines")))]
isfile(joinpath(BENCH, "timeline.toml")) && push!(files, read(joinpath(BENCH, "timeline.toml"), String))
timelines = [TOML.parse(file)["spans"] for file in unique(files)]

# The data as JavaScript literals.
# A `<` in a commit message could end the script of the page, so it is written as its code.
js(x::AbstractString) = "\"" * replace(escape_string(x), "<" => "\\u003c") * "\""
js(x::Real) = isfinite(x) ? string(x isa Integer ? x : Float64(x)) : "null"
js(x::AbstractVector) = "[" * join(map(js, x), ",") * "]"
js(x::AbstractDict) = "{" * join((js(string(k)) * ":" * js(v) for (k, v) in x), ",") * "}"

# The page uses each commit's short hash only.
foreach(commit -> delete!(commit, "hash"), commits)
foreach(pull -> (delete!(pull, "head"); delete!(pull, "base")), pulls)
data = """
const COMMITS = $(js(commits));
const PULLS = $(js(pulls));
const RUNS = $(js(runs));
const TIMELINES = $(js(timelines));
"""
output = joinpath(BENCH, "results", "timeline.html")
mkpath(dirname(output))
write(output, replace(read(joinpath(BENCH, "timeline.html"), String), "/*DATA*/" => data))
println("Wrote $(relpath(output, ROOT)) ($(filesize(output) ÷ 1000) KB): $(length(commits)) commits, $(length(runs)) runs, $(length(timelines)) with a timeline")
