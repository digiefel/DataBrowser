# Put the web viewer of WgpuMakie, which draws the plots, into the folder `viewer`: `viewer.js`,
# `pixels.js` and, in `module`, the WebAssembly module. `src/plot.ts` and `src/terminal.ts` import it.
#
#     julia --project=../../../bench copy-viewer.jl
#
# The viewer comes from the WgpuMakie of the given Julia environment, so it reads the messages of
# the same version of WgpuMakie as the Julia host:
#
#     WgpuMakie in the environment              viewer
#     ─────────────────────────────────────     ──────────────────────────────────────────────
#     a folder, such as the submodule           compiled from that folder's Rust code
#       lib/WgpuMakie in `bench`                with its `web/build.sh`
#     a version that Pkg downloaded             copied from the artifact `wgpu_makie_web`
#
# The script finds WgpuMakie without loading it, which would take minutes to compile the first time.
ENV["JULIA_PKG_PRECOMPILE_AUTO"] = "0"
using Pkg, Artifacts
Pkg.instantiate(; io = devnull)

wgpu_makie = Base.identify_package("WgpuMakie")
folder = dirname(dirname(Base.locate_package(wgpu_makie)))
viewer = joinpath(@__DIR__, "viewer")
rm(viewer; recursive = true, force = true)
mkpath(viewer)
if Pkg.dependencies()[wgpu_makie.uuid].is_tracking_path
    run(`sh $(joinpath(folder, "web", "build.sh")) $viewer`)
else
    source = artifact_path(artifact_hash("wgpu_makie_web", joinpath(folder, "Artifacts.toml")))
    for name in ("viewer.js", "pixels.js", "module")
        cp(joinpath(source, name), joinpath(viewer, name))
    end
end
