# Build a Julia system image (*sysimage*): a file that Julia loads as it starts, here with the
# third-party packages of the bench environment already loaded. A process started with it loads
# DataBrowser in about 1.5 s instead of 10 s, and precompiling the packages of this repository no
# longer loads Makie in each of their processes. When the image exists, the test runner,
# `test/runtests.jl`, starts every process with it. Users run Julia without it.
#
#     julia scripts/sysimage.jl
#     julia -J bench/depot/sys.dylib --project=bench
#
# The packages of this repository stay outside the image, so Revise follows their edits, and so does
# Revise itself, whose `__init__` would otherwise run in every process started with the image. The
# image keeps the versions it was built with: after a change of `bench/Manifest.toml`, build it
# again. Building takes about 8 minutes and up to 6 GB of memory.
# TODO: Linux and Windows, whose linker options differ.
using TOML

const ROOT = dirname(@__DIR__)
const BENCH = joinpath(ROOT, "bench")
const OUTPUT = joinpath(BENCH, "depot")
const IMAGE = joinpath(OUTPUT, "sys.dylib")
const DEPOT = joinpath(BENCH, "results", "depot")

Sys.isapple() || error("The sysimage is built only on macOS for now")

# The third-party packages that the bench environment, or a package of this repository, names.
manifest = TOML.parsefile(joinpath(BENCH, "Manifest.toml"))["deps"]
entry(name) = only(manifest[name])
dependencies(name) = (deps = get(entry(name), "deps", String[]); deps isa Dict ? collect(keys(deps)) : deps)
local_packages = [name for name in keys(manifest) if haskey(entry(name), "path")]
named = union(keys(TOML.parsefile(joinpath(BENCH, "Project.toml"))["deps"]), (dependencies(name) for name in local_packages)...)
packages = sort([name for name in named if !(name in local_packages) && name != "Revise"])

mkpath(OUTPUT)
object = joinpath(OUTPUT, "sys.o")
script = joinpath(OUTPUT, "build.jl")
# Julia writes an image of everything loaded when the script ends. While it writes one, Julia does not
# set up its paths: the script does, as PackageCompiler does.
write(script, """
    Base.reinit_stdio()
    @eval Sys BINDIR = ccall(:jl_get_julia_bindir, Any, ())::String
    @eval Sys STDLIB = abspath(Sys.BINDIR, "..", "share", "julia", "stdlib", string("v", VERSION.major, ".", VERSION.minor))
    Base.init_load_path()
    Base.init_depot_path()
    Base.ACTIVE_PROJECT[] = $(repr(joinpath(BENCH, "Project.toml")))
    $(join(("Base.require(Base.PkgId(Base.UUID($(repr(entry(name)["uuid"]))), $(repr(name))))" for name in packages), "\n"))
    empty!(LOAD_PATH)
    empty!(DEPOT_PATH)
    """)
println("Building a sysimage of $(length(packages)) packages and their dependencies")
julia = joinpath(Sys.BINDIR, "julia")
# The compiled packages of the runner's depot load faster than their sources.
withenv("JULIA_DEPOT_PATH" => DEPOT * ":") do
    run(`$julia --startup-file=no --sysimage=$(unsafe_string(Base.JLOptions().image_file)) --output-o=$object $script`)
end
# Julia writes an archive of objects; the image is a library that holds all of them.
library = joinpath(Sys.BINDIR, "..", "lib")
run(`clang -shared -o $IMAGE.new -Wl,-force_load,$object -L$library -L$(joinpath(library, "julia")) -ljulia
    -ljulia-internal -Wl,-install_name,@rpath/sys.dylib -Wl,-rpath,$library -Wl,-rpath,$(joinpath(library, "julia"))`)
mv("$IMAGE.new", IMAGE; force=true)
rm(object)
println("Start Julia with `julia -J $(relpath(IMAGE, ROOT)) --project=bench`")
