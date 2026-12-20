# Set up this checkout for development: build the parts of DataBrowser that are not Julia code, and
# make Julia use those builds instead of the released ones. WgpuMakie finds the viewers built in the
# submodule by itself; DataBrowserLive needs an entry in Overrides.toml. Run it from anywhere, again after each
# change to the Rust or TypeScript code:
#
#     julia scripts/dev_setup.jl
#
# It needs git, sh, cargo with the target wasm32-unknown-unknown, wasm-bindgen-cli and npm. The
# page "Development setup" of the documentation, docs/development.md, explains what it builds and
# writes.
using TOML

const ROOT = dirname(@__DIR__)
const WGPU_MAKIE = joinpath(ROOT, "lib", "WgpuMakie")
const LIVE = joinpath(ROOT, "lib", "DataBrowserLive")
const JULIA = Base.julia_cmd()

in_folder(cmd, folder) = run(Cmd(cmd; dir = folder))

# A checked-out submodule stays at its commit, so that a branch of WgpuMakie can be tried there.
isempty(readdir(WGPU_MAKIE)) && run(`git -C $ROOT submodule update --init lib/WgpuMakie`)

# The environment `bench` takes WgpuMakie from the submodule, so its Manifest.toml has to list the
# dependencies of the commit checked out there.
in_folder(`$JULIA --project=bench -e 'using Pkg; Pkg.resolve()'`, ROOT)

# The viewer of WgpuMakie, which draws the plots in the windows of Julia.
in_folder(`cargo build --release`, joinpath(WGPU_MAKIE, "crates"))
# The web viewer of WgpuMakie, which draws the plots in a browser: viewer.js, pixels.js and module.
run(`sh $(joinpath(WGPU_MAKIE, "web", "build.sh"))`)

# DataBrowserLive, as its release workflow builds it. `npm run build` also compiles the web viewer of
# WgpuMakie from the submodule into the web client.
web = joinpath(LIVE, "web")
in_folder(`npm install`, web)
in_folder(`npm run build`, web)
in_folder(`$JULIA --project=. -e 'using Pkg; Pkg.instantiate()'`, LIVE)
in_folder(`$JULIA --project=juliac -e 'using Pkg; Pkg.add("JuliaC")'`, LIVE)
# JuliaC refuses to bundle into a folder that holds an earlier bundle.
rm(joinpath(LIVE, "build"); recursive = true, force = true)
in_folder(`$JULIA --project=juliac -e 'using JuliaC; JuliaC.main(ARGS)' -- --output-exe databrowser-live
    --trim=safe --experimental --jl-option threads=2 --bundle build .`, LIVE)
cp(joinpath(web, "dist"), joinpath(LIVE, "build", "page"); force = true)

# Point the artifact `databrowser_live` of DataBrowser, found by its UUID, at the build. The entry
# holds for every environment of the depot, so it serves only the checkout that ran this script last.
# TODO: let DataBrowser load the build in lib/DataBrowserLive/build by itself, as WgpuMakie does
# with its viewers, and drop this entry.
file = joinpath(first(DEPOT_PATH), "artifacts", "Overrides.toml")
overrides = isfile(file) ? TOML.parsefile(file) : Dict{String, Any}()
get!(overrides, TOML.parsefile(joinpath(ROOT, "Project.toml"))["uuid"], Dict{String, Any}())["databrowser_live"] = joinpath(LIVE, "build")
mkpath(dirname(file))
open(io -> TOML.print(io, overrides; sorted = true), file, "w")
println("Julia now uses the build of DataBrowserLive of this checkout, through $file")
