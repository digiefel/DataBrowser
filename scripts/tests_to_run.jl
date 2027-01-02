# Print the tests that a change needs, one list on each line:
#
#     julia scripts/tests_to_run.jl main
#     packages=["DataBrowser","DataBrowserPlots"]                      the packages to test with `Pkg.test`
#     others=["DataBrowserLive in Chromium","REPLs","benchmark"]       the other jobs of the test workflow
#
# A test runs if the code that it tests has changed since the commit that the command names: a file of its own
# folder, or of a package that it loads, directly or through other packages:
#
#     lib/DataBrowserPlots/src/plot_view.jl changed
#         ──▶ DataBrowserPlots ──▶ DataBrowser, which loads it ──▶ REPLs, which load DataBrowser
#
# With several commits, a test runs only if its code has changed since each of them, and without any, every test
# runs. Documentation, which is each file `.md` and the folder `docs`, needs no test.
using TOML

const ROOT = dirname(@__DIR__)
# A change of one of these files needs every test.
const SHARED = ("Project.toml", ".github/workflows/test.yml", ".github/workflows/databrowserlive.yml", "scripts/tests_to_run.jl")
# The tests that have a job of their own in the workflow, each with its folder.
const OTHERS = ["DataBrowserLive in Chromium" => "examples", "benchmark" => "bench", "REPLs" => "test/repls",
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
for name in ("DataBrowserLive in Chromium", "REPLs", "TerminalServer")
    push!(loads[name], "DataBrowserLive")
end

# Whether `file` is part of the code in `folder`. The code of DataBrowser itself is in the folders `src` and `test`
# of the repository, and `docs/agents.md` is the guide that it gives to agents.
code(folder, file)::Bool = folder == "." ? file == "docs/agents.md" || file == "Artifacts.toml" || startswith(file, r"(src|test)/") && !endswith(file, ".md") :
    startswith(file, folder * "/") && !endswith(file, ".md")

# The packages and the other tests whose code has changed since `commit`.
function changed_since(commit)::Set{String}
    start = readchomp(`git -C $ROOT merge-base $commit HEAD`)
    files = readlines(`git -C $ROOT diff --name-only --no-renames $start`)
    any(in(SHARED), files) && return Set(keys(folders))
    changed = Set(name for (name, folder) in folders if any(file -> code(folder, file), files))
    ## Those that load a changed package have changed too, until none is added.
    while true
        added = setdiff(Set(name for (name, names) in loads if !isdisjoint(names, changed)), changed)
        isempty(added) && return changed
        union!(changed, added)
    end
end

needed = isempty(ARGS) ? Set(keys(folders)) : mapreduce(changed_since, intersect, ARGS)
others = first.(OTHERS)
# The tests of WgpuMakie need a display and its built viewer, so they run in the repository of WgpuMakie. The tests of
# REPLs and those in Chromium use DataBrowserLive.
packages = [name for name in needed if !(name in others) && !(name in ("WgpuMakie", "DataBrowserLive")) && isfile(joinpath(ROOT, folders[name], "test", "runtests.jl"))]
list(names) = "[" * join(repr.(sort!(names)), ",") * "]"
println("packages=", list(packages))
println("others=", list([name for name in needed if name in others]))
