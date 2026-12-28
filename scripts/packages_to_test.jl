# Print the packages of the workspace whose tests a change needs, as a JSON list for the test
# workflow: each package with a changed file, and each package whose code or tests load one of those.
# The changed files come one path per line on standard input, as `git diff --name-only` writes them.
# A change to the root `Project.toml` or the test workflow needs every package. A change elsewhere,
# such as in `docs/` or `bench/`, needs none.
#
#     git diff --name-only HEAD~1 | julia scripts/packages_to_test.jl
#     ["DataBrowserCache","DataBrowserCore","DataBrowserPlots","DataBrowserRecipes","DataBrowserWidgets"]
using TOML

const ROOT = dirname(@__DIR__)
const SHARED = ("Project.toml", ".github/workflows/test.yml")

# The folder of each package: DataBrowser itself, those of the workspace, Grafico and WgpuMakie, and the packages that its code
# and its tests load.
folders = Dict{String,String}()
loads = Dict{String,Set{String}}()
for folder in ["."; TOML.parsefile(joinpath(ROOT, "Project.toml"))["workspace"]["projects"]; "lib/Grafico"; "lib/WgpuMakie"]
    project = TOML.parsefile(joinpath(ROOT, folder, "Project.toml"))
    name = get(project, "name", nothing)
    name === nothing && continue
    folders[name] = folder
    test = joinpath(ROOT, folder, "test", "Project.toml")
    loads[name] = Set(keys(merge(get(project, "deps", Dict()), get(project, "extras", Dict()),
        isfile(test) ? get(TOML.parsefile(test), "deps", Dict()) : Dict())))
end

changed = filter(!isempty, readlines(stdin))
selected = if any(in(SHARED), changed)
    Set(keys(folders))
else
    ## The code of DataBrowser itself is in the folders `src` and `test` of the repository.
    Set(name for (name, folder) in folders if any(startswith(folder == "." ? r"(src|test)/.*\.jl$" : folder * "/"), changed))
end
# The packages that load a selected package, until no package is added.
while true
    added = Set(name for (name, names) in loads if name ∉ selected && !isdisjoint(names, selected))
    isempty(added) && break
    union!(selected, added)
end
# The tests of WgpuMakie need a display and its built viewer, so they run in the repository of WgpuMakie.
tested = sort!([name for name in selected if name != "WgpuMakie" && isfile(joinpath(ROOT, folders[name], "test", "runtests.jl"))])
println("[", join(repr.(tested), ","), "]")
