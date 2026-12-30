# Build the documentation: the home, views, runtime interface, architecture, API and development
# setup pages, and one
# page per Julia file, made with Literate. Run `julia --project=docs docs/make.jl`; the site appears in `docs/build`.
using Documenter
using DocumenterMermaid
using Literate

const ROOT = dirname(@__DIR__)
# The API page shows the docstrings of the packages, which the bench environment loads, and of
# DataBrowser itself, which the environment of the repository loads.
pushfirst!(LOAD_PATH, joinpath(ROOT, "bench"))
pushfirst!(LOAD_PATH, ROOT)
import DataBrowser
import DataBrowserAPI, DataBrowserSources, DataBrowserRecipes, DataBrowserCore, DataBrowserPlots, DataBrowserWidgets, Grafico,
    DataBrowserCache, DataBrowserAnnotations, DataBrowserProfiling
include("codemap.jl")
const GENERATED = joinpath(@__DIR__, "generated")
# The folders whose Julia files become pages, in the order of the sidebar.
const FOLDERS = ["src", "ext", "lib", "scripts", "test"]
# The folders whose subfolders each get their own section of the sidebar.
const GROUPED_FOLDERS = ["lib"]

rm(GENERATED; recursive=true, force=true)
mkpath(GENERATED)
cp(joinpath(@__DIR__, "ARCHITECTURE.md"), joinpath(GENERATED, "ARCHITECTURE.md"))
cp(joinpath(@__DIR__, "api.md"), joinpath(GENERATED, "api.md"))
cp(joinpath(@__DIR__, "index.md"), joinpath(GENERATED, "index.md"))
cp(joinpath(@__DIR__, "views.md"), joinpath(GENERATED, "views.md"))
cp(joinpath(@__DIR__, "runtime-interface.md"), joinpath(GENERATED, "runtime-interface.md"))
cp(joinpath(@__DIR__, "agents.md"), joinpath(GENERATED, "agents.md"))
cp(joinpath(@__DIR__, "development.md"), joinpath(GENERATED, "development.md"))
# The code map: its page, the script that draws it, and its data, made from the code.
cp(joinpath(@__DIR__, "codemap.md"), joinpath(GENERATED, "codemap.md"))
mkpath(joinpath(GENERATED, "assets"))
cp(joinpath(@__DIR__, "codemap-view.js"), joinpath(GENERATED, "assets", "codemap-view.js"))
write_codemap(joinpath(GENERATED, "assets", "codemap.js"),
    [DataBrowserAPI, DataBrowserSources, DataBrowserRecipes, DataBrowserCore, DataBrowserPlots,
        DataBrowserWidgets, DataBrowserCache, DataBrowserAnnotations, DataBrowserProfiling], ROOT)

# The Julia files that git tracks and that exist, and the new ones that it does not ignore.
files = readlines(Cmd(`git ls-files --cached --others --exclude-standard -- '*.jl'`; dir=ROOT))
# WgpuMakie and Grafico have documentation of their own.
filter!(path -> first(splitpath(path)) in FOLDERS && isfile(joinpath(ROOT, path)) &&
    !startswith(path, r"lib/(WgpuMakie|Grafico)/"), files)
sort!(files; by=path -> (findfirst(==(first(splitpath(path))), FOLDERS), path))

sections = Pair{String,Vector{Pair{String,String}}}[]
for path in files
    page = joinpath("code", splitext(path)[1] * ".md")
    Literate.markdown(joinpath(ROOT, path), dirname(joinpath(GENERATED, page));
        name=splitext(basename(path))[1],
        flavor=Literate.CommonMarkFlavor(),
        execute=false,
        credit=false,
        preprocess=source -> "# # `$path`\n#\n" * source,
    )
    # A section is named after the first folder of the file, or the first two in a grouped folder.
    # The names are code, so that the `_` of a file name does not turn into emphasis.
    parts = splitpath(path)
    depth = first(parts) in GROUPED_FOLDERS ? 2 : 1
    section = "`$(join(parts[1:depth], "/"))`"
    (isempty(sections) || last(sections).first != section) && push!(sections, section => [])
    push!(last(sections).second, "`$(join(parts[depth+1:end], "/"))`" => page)
end

makedocs(
    root=@__DIR__,
    source="generated",
    build="build",
    clean=true,
    sitename="DataBrowser",
    # The API page holds every public docstring, so it is larger than the limit for a page.
    # The page of a long Julia file is also larger than the 200 KiB that Documenter allows.
    format=Documenter.HTML(prettyurls=false, size_threshold=400 * 1024, size_threshold_ignore=["api.md"]),
    doctest=false,
    checkdocs=:none,
    # TODO: an error again once `AbstractDataItem` has a docstring and the public docstrings link
    # only to public names.
    warnonly=[:cross_references, :docs_block],
    pages=["Home" => "index.md", "Views" => "views.md", "Runtime interface" => "runtime-interface.md", "Guide for agents" => "agents.md", "Architecture" => "ARCHITECTURE.md", "Code map" => "codemap.md", "API" => "api.md", "Development setup" => "development.md", sections...],
)
