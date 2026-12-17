# Copy the web viewer of WgpuMakie, which draws the plots, into the folder `viewer`: `viewer.js`,
# `pixels.js` and, in `module`, the WebAssembly module. `src/plot.ts` and `src/terminal.ts` import it.
#
#     julia --project=.. copy-viewer.jl
#
# The viewer comes from the WgpuMakie of the Julia environment of DataBrowser, so it reads the
# messages of the same version of WgpuMakie as the Julia host. Pkg installs it as the artifact
# `wgpu_makie_web` of WgpuMakie, or takes the folder that `Overrides.toml` gives for it. The script
# finds it without loading WgpuMakie, which would take minutes to compile the first time.
ENV["JULIA_PKG_PRECOMPILE_AUTO"] = "0"
using Pkg, Artifacts
Pkg.instantiate(; io = devnull)

wgpu_makie = Base.identify_package("WgpuMakie")
folder = dirname(dirname(Base.locate_package(wgpu_makie)))
source = artifact_path(artifact_hash("wgpu_makie_web", joinpath(folder, "Artifacts.toml")))
viewer = joinpath(@__DIR__, "viewer")
rm(viewer; recursive = true, force = true)
mkpath(viewer)
for name in ("viewer.js", "pixels.js", "module")
    cp(joinpath(source, name), joinpath(viewer, name))
end
