# Set up this checkout for development: build DataBrowserLive, the desktop app and its web client,
# into lib/DataBrowserLive/build. DataBrowser then uses that build instead of the released one. Run the
# script from anywhere, again after each change to DataBrowserLive:
#
#     julia scripts/dev_setup.jl
#
# It needs npm. The page "Development setup" of the documentation, docs/development.md, explains what
# it builds, and how to work on WgpuMakie or Grafico.

const ROOT = dirname(@__DIR__)
const LIVE = joinpath(ROOT, "lib", "DataBrowserLive")
const JULIA = Base.julia_cmd()

in_folder(cmd, folder) = run(Cmd(cmd; dir = folder))

# This follows the release workflow of DataBrowserLive. `npm run build` also puts the web viewer of the
# WgpuMakie in the environment `bench` into the web client.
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
