# Set up this checkout for development: build the parts of DataBrowser that are not Julia code. Julia
# then uses those builds instead of the released ones: WgpuMakie loads the viewers built in the
# submodule, and DataBrowser the build of DataBrowserLive in lib/DataBrowserLive/build. Run it from
# anywhere, again after each change to the Rust or TypeScript code:
#
#     julia scripts/dev_setup.jl
#
# It needs git, sh, cargo with the target wasm32-unknown-unknown, wasm-bindgen-cli and npm. The
# page "Development setup" of the documentation, docs/development.md, explains what it builds.

const ROOT = dirname(@__DIR__)
const WGPU_MAKIE = joinpath(ROOT, "lib", "WgpuMakie")
const LIVE = joinpath(ROOT, "lib", "DataBrowserLive")
const JULIA = Base.julia_cmd()

in_folder(cmd, folder) = run(Cmd(cmd; dir = folder))

# A checked-out submodule stays at its commit, so that a branch of WgpuMakie can be tried there.
isempty(readdir(WGPU_MAKIE)) && run(`git -C $ROOT submodule update --init lib/WgpuMakie`)

# The environment `examples` takes WgpuMakie from the submodule, so its Manifest.toml has to list the
# dependencies of the commit checked out there.
# TODO: the packages of the workspace take WgpuMakie from its release, so they don't use the submodule;
# decide how a developer works on WgpuMakie inside the workspace.
in_folder(`$JULIA --project=examples -e 'using Pkg; Pkg.resolve()'`, ROOT)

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
