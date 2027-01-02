# Print the tests that a change needs, one list on each line:
#
#     julia scripts/tests_to_run.jl main
#     packages=["DataBrowser","DataBrowserPlots"]                      the packages to test with `Pkg.test`
#     others=["DBLive in Chromium","benchmark"]                        the other jobs of the test workflow
#
# A test runs if the code that it tests has changed since the commit that the command names: a file of its own
# folder, or of a package that it loads, directly or through other packages:
#
#     lib/DataBrowserPlots/src/plot_view.jl changed
#         ──▶ DataBrowserPlots ──▶ DataBrowser, which loads it ──▶ DBLive in Chromium, which loads DataBrowser
#
# Without a commit, every test runs. Documentation, which is each file `.md` and the folder `docs`, needs no test.
#
# On GitHub, the workflow calls `julia scripts/tests_to_run.jl --github`. Then a test runs unless it has already passed
# with the same code, in any of the last 100 runs of the workflow, on any branch. So the pull requests of a stack share
# their results, and so do a branch and its rebased copy:
#
#     pull request 1, changes DataBrowserCore    DataBrowserCore passed
#     └─ pull request 2, on top of 1, changes the plots    DataBrowserCore has the same code: it doesn't run
#     pull request 1 is merged, and 2 takes in `main`      2 has the same code as before: no test runs
#
using TOML

const ROOT = dirname(@__DIR__)
# A change of one of these files needs every test.
const SHARED = ("Project.toml", ".github/workflows/test.yml", ".github/workflows/databrowserlive.yml", "scripts/tests_to_run.jl")
# The tests that have a job of their own in the workflow, each with its name there and its folder.
const OTHERS = ["DBLive in Chromium" => "examples", "benchmark" => "bench", "compile DBLive, test REPLs" => "test/repls",
    "NativeWebViews" => "lib/DataBrowserLive/NativeWebViews", "TerminalServer" => "lib/DataBrowserLive/TerminalServer"]

# The names of the packages that the code or the tests in `folder` load.
function loaded(folder)::Set{String}
    names = Set{String}()
    for file in (joinpath(ROOT, folder, "Project.toml"), joinpath(ROOT, folder, "test", "Project.toml"))
        isfile(file) || continue
        project = TOML.parsefile(file)
        union!(names, keys(get(project, "deps", Dict())), keys(get(project, "extras", Dict())))
    end
    return names
end

# The folder of each package and each other test, and the packages that it loads.
folders = Dict{String,String}(OTHERS)
for folder in [".", "lib/Grafico", "lib/WgpuMakie", "lib/DataBrowserLive", TOML.parsefile(joinpath(ROOT, "Project.toml"))["workspace"]["projects"]...]
    project = TOML.parsefile(joinpath(ROOT, folder, "Project.toml"))
    haskey(project, "name") && (folders[project["name"]] = folder)
end
loads = Dict(name => loaded(folder) for (name, folder) in folders)
# These tests start DataBrowserLive from its source, so no `Project.toml` names it.
for name in ("DBLive in Chromium", "compile DBLive, test REPLs", "TerminalServer")
    push!(loads[name], "DataBrowserLive")
end

others = first.(OTHERS)
# Grafico and WgpuMakie run their tests in their own repositories. Those of DataBrowserLive are among the others.
packages = [name for (name, folder) in folders if !(name in others) && !(name in ("Grafico", "WgpuMakie", "DataBrowserLive")) && isfile(joinpath(ROOT, folder, "test", "runtests.jl"))]

# The output of a git command, one string for each line.
git(arguments...)::Vector{String} = readlines(`git -C $ROOT $arguments`)

# Whether `file` is part of the code in `folder`. The code of DataBrowser itself is in the folders `src` and `test`
# of the repository, and `docs/agents.md` is the guide that it gives to agents.
code(folder, file)::Bool = folder == "." ? file == "docs/agents.md" || file == "Artifacts.toml" || startswith(file, r"(src|test)/") && !endswith(file, ".md") :
    startswith(file, folder * "/") && !endswith(file, ".md")

# The packages and the other tests whose code differs from that of `commit`.
function changed_since(commit)::Set{String}
    files = git("diff", "--name-only", "--no-renames", commit)
    any(in(SHARED), files) && return Set(keys(folders))
    changed = Set(name for (name, folder) in folders if any(file -> code(folder, file), files))
    ## Those that load a changed package have changed too, until none is added.
    while true
        added = setdiff(Set(name for (name, names) in loads if !isdisjoint(names, changed)), changed)
        isempty(added) && return changed
        union!(changed, added)
    end
end

# The answer of GitHub to `gh api` for this repository, one line for each value that `filter` finds in it.
github(path, filter)::Vector{String} = readlines(`gh api repos/$(ENV["GITHUB_REPOSITORY"])/$path --jq $filter`)

# The tests that passed for `commit`. A test of several systems, such as "DBLive / TerminalServer (macos-latest)", has
# passed when it passed on each of them. "all tests" passes when every test that was needed has passed.
function passed(commit)::Set{String}
    systems = Dict{String,Dict{String,Bool}}()
    for line in github("commits/$commit/check-runs?per_page=100", ".check_runs[] | [.conclusion, .name] | @tsv")
        conclusion, check = split(line, '\t')
        found = get!(Dict{String,Bool}, systems, replace(check, r"^DBLive / " => "", r" \(.*\)$" => ""))
        found[check] = get(found, check, false) || conclusion == "success"
    end
    return Set(name for (name, found) in systems if all(values(found)))
end

# The tests that have not passed with the code of this commit. On `main`, only the runs on `main` count, because they
# save the compiled packages that all runs start from, and the benchmark of `main`.
function not_passed()::Set{String}
    branch = ENV["GITHUB_REF"] == "refs/heads/main" ? "&branch=main" : ""
    commits = unique(github("actions/workflows/test.yml/runs?per_page=100$branch", ".workflow_runs[].head_sha"))
    exists(commit) = success(`git -C $ROOT cat-file -e $commit`)
    ## The commits of a branch that was rebased or deleted are still on GitHub.
    missing_here = filter(!exists, commits)
    isempty(missing_here) || run(ignorestatus(`git -C $ROOT fetch --quiet origin $missing_here`))
    missed = Set{String}([packages; others])
    for commit in filter(exists, commits)
        isempty(missed) && break
        same = setdiff(missed, changed_since(commit))
        isempty(same) && continue
        names = passed(commit)
        setdiff!(missed, "all tests" in names ? same : intersect(same, names))
    end
    return missed
end

needed = isempty(ARGS) ? Set(keys(folders)) : ARGS == ["--github"] ? not_passed() :
    changed_since(only(git("merge-base", only(ARGS), "HEAD")))
list(names) = "[" * join(repr.(sort!(names)), ",") * "]"
println("packages=", list(filter(in(needed), packages)))
println("others=", list(filter(in(needed), others)))
