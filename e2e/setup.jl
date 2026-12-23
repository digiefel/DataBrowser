using Pkg; r = ENV["TRIAL_ROOT"]
Pkg.develop([PackageSpec(path=joinpath(r, "lib", "RuntimeTransport"))]); Pkg.add([PackageSpec(name="HTTP"), PackageSpec(name="MsgPack"), PackageSpec(url="https://github.com/digiefel/LibGhostty.jl", rev="v0.1.0")])
