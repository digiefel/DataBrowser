# Benchmark how well agents make tools in DataBrowser. In a *story*, a user asks an agent for a tool and then changes
# their mind on the way. Afterwards the benchmark uses the tool itself, and compares its results with known answers. Start
# it by hand, for example before and after a change of the guide for agents: it costs money on the account of the agent.
#
#     julia --project=bench/agents -e 'using Pkg; Pkg.instantiate()'
#     npm --prefix lib/DataBrowserLive/web ci
#     julia --project=bench/agents bench/agents/stories.jl [--attempts 4] [--model sonnet] [--dollars 5] [--results <folder>] [<story>...]
#     julia --project=bench/agents bench/agents/stories.jl test [<story>...]
#     julia --project=bench/agents bench/agents/stories.jl report <folder>...
#     julia --project=bench/agents bench/agents/stories.jl check <folder>...
#     julia --project=bench/agents bench/agents/stories.jl keep <folder>...
#     julia --project=bench/agents bench/agents/stories.jl gallery <page>.html
#
# The first form lets Claude Code try each story. Each attempt gets a new folder, a new Julia process and an agent that
# knows nothing of the others, and `--dollars` limits what one message may cost. For another agent, give `--agent "<command>"`,
# which reads the first message as its standard input, and `--follow-up "<command>"`, which reads each later one.
#
# `test` runs no agent and costs nothing. It checks the checks: the solution of each story has to pass all of them, and each
# wrong solution has to fail those that it breaks.
#
# `report` prints the table of the attempts in one or more folders again:
#
#     story    solved   checks passed   first view   done     cost
#     device   1 of 4   71 %            95 s         410 s    $0.84
#
# `check` runs the checks again on the tools that earlier attempts made, without an agent, after a check or DataBrowser changed.
#
# `keep` copies attempts into the folder `gallery`, which git keeps, and `gallery` writes a page with the pictures of all
# tools in it. `open.jl` opens one of them in DataBrowser, to try it.
#
# An attempt solves the story when every check passes. The times and the cost are medians. The table lists the checks that
# failed, and how often. The folder of an attempt holds its transcript, the code and a picture of the view: read them before
# you trust a number, since a failed check can be a fault of the check. The checks of `sketch` and `sketch-wgpumakie` find
# only a broken tool: a person judges these tools.
#
# An agent does the same story differently each time, so a few attempts show only large changes. With 32 attempts for each of
# two versions, a rise from 60 % to 90 % solved shows; one from 60 % to 70 % does not.
include("story.jl")
include("gallery.jl")
using Dates, Printf, Statistics

const STORIES = readdir(joinpath(@__DIR__, "stories"))

# Run one attempt in a Julia process of its own, and give its report.
function attempt(story, results, agent, followup)
    if agent != "-"
        rm(results; force=true, recursive=true)
        mkpath(results)
    end
    log = joinpath(results, "log.txt")
    run(pipeline(ignorestatus(`$(Base.julia_cmd()) --project=$(@__DIR__) --threads=2,1 --startup-file=no $(joinpath(@__DIR__, "attempt.jl")) $story $results $agent $followup`); stdout=log, stderr=log))
    path = joinpath(results, "report.json")
    isfile(path) || error("The attempt at the story $story ended without a report:\n", last(read(log, String), 3000))
    return JSON.parsefile(path)
end

passed(report) = [check["name"] for check in report["checks"] if check["passed"]]
failed(report) = [check["name"] for check in report["checks"] if !check["passed"]]

# Check the checks of `story`: run its solution, and each wrong one.
function test(story::Story)::Bool
    return all(asyncmap([nothing; story.wrong]; ntasks=3) do wrong
        solution = mktempdir()
        cp(joinpath(story.folder, "solution"), solution; force=true)
        if wrong !== nothing
            path = joinpath(solution, wrong.file)
            text = read(path, String)
            occursin(first(wrong.change), text) || error("The solution that $(wrong.name) changes nothing.")
            write(path, replace(text, wrong.change))
        end
        command = "sh $(joinpath(solution, "solve.sh")) $solution"
        found = sort(failed(attempt(story.name, mktempdir(), command, command)))
        expected = wrong === nothing ? String[] : sort(wrong.fails)
        println(found == expected ? "ok      " : "FAILED  ", story.name, ": ", wrong === nothing ? "the solution" : "a solution that " * wrong.name,
            found == expected ? "" : "\n        failed: $(join(found, "; "))\n        expected: $(join(expected, "; "))")
        return found == expected
    end)
end

# The reports in `folders`, and in the folders in them.
attempts_in(folders) = [root for folder in folders for (root, _, files) in walkdir(abspath(folder)) if "report.json" in files]
read_reports(folders) = [JSON.parsefile(joinpath(root, "report.json")) for root in attempts_in(folders)]

function print_report(reports)
    middle(name, write) = values -> (known = filter(!isnothing, [value[name] for value in values]); isempty(known) ? "-" : write(median(known)))
    seconds(value) = "$(round(Int, value)) s"
    columns = ["story" => 20, "solved" => 10, "checks passed" => 15, "first view" => 12, "done" => 9, "cost" => 9]
    println(join(rpad(name, width) for (name, width) in columns))
    for story in unique(report["story"] for report in reports)
        own = filter(report -> report["story"] == story, reports)
        share = mean(length(passed(report)) / length(report["checks"]) for report in own)
        row = [story, "$(count(report -> report["solved"], own)) of $(length(own))", "$(round(Int, 100share)) %", middle("first_view", seconds)(own),
            middle("done", seconds)(own), middle("dollars", value -> @sprintf("\$%.2f", value))(own)]
        println(join(rpad(value, last(column)) for (value, column) in zip(row, columns)))
        faults = reduce(vcat, failed.(own))
        foreach(name -> println("    failed $(count(==(name), faults)) of $(length(own)): $name"), unique(faults))
    end
end

function main(arguments)
    arguments = copy(arguments)
    option!(name, default) = (k = findfirst(==(name), arguments); k === nothing ? default : splice!(arguments, k:k+1)[2])
    if !isempty(arguments) && arguments[1] == "report"
        return print_report(read_reports(arguments[2:end]))
    end
    if !isempty(arguments) && arguments[1] == "check"
        return print_report([attempt(JSON.parsefile(joinpath(root, "report.json"))["story"], root, "-", "-") for root in attempts_in(arguments[2:end])])
    end
    if !isempty(arguments) && arguments[1] == "keep"
        return foreach(println ∘ keep, attempts_in(arguments[2:end]))
    end
    if !isempty(arguments) && arguments[1] == "gallery"
        return println(write_gallery(abspath(arguments[2])))
    end
    testing = !isempty(arguments) && arguments[1] == "test"
    testing && popfirst!(arguments)
    model, dollars = option!("--model", "sonnet"), option!("--dollars", "5")
    claude = "claude -p --model $model --output-format json --setting-sources project --max-budget-usd $dollars --allowedTools Bash Read Edit Write"
    agent = option!("--agent", claude)
    followup = option!("--follow-up", agent == claude ? "$claude --continue" : agent)
    attempts = parse(Int, option!("--attempts", "1"))
    results = abspath(option!("--results", joinpath(@__DIR__, "results", Dates.format(now(), "yyyy-mm-dd-HHMMSS"))))
    stories = isempty(arguments) ? STORIES : arguments
    testing && exit(all([test(story) for story in read_story.(stories) if isdir(joinpath(story.folder, "solution"))]) ? 0 : 1)

    commit = readchomp(Cmd(`git describe --always --dirty`; dir=@__DIR__))
    for story in stories, k in 1:attempts
        println("$story, attempt $k of $attempts")
        folder = joinpath(results, "$story-$k")
        report = attempt(story, folder, agent, followup)
        ## What the attempt depends on, so that only attempts under the same conditions are compared.
        merge!(report, Dict("date" => string(now()), "commit" => commit, "model" => agent == claude ? model : "other", "agent" => agent))
        write(joinpath(folder, "report.json"), JSON.json(report, 2))
    end
    println("\nDataBrowser $commit, in $results\n")
    print_report(read_reports([results]))
end
main(ARGS)
