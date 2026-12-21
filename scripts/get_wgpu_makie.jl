# Download the WgpuMakie repository into lib/WgpuMakie, at the commit that Project.toml names:
#
#     julia scripts/get_wgpu_makie.jl
#
# `bench` and `examples` use the WgpuMakie of this folder. Git ignores the folder. It is no git
# submodule, because `Pkg.add` can't install a repository that has one.
using TOML

let root = dirname(@__DIR__), folder = joinpath(root, "lib", "WgpuMakie")
    (; url, rev) = NamedTuple(Symbol(k) => v for (k, v) in TOML.parsefile(joinpath(root, "Project.toml"))["sources"]["WgpuMakie"])
    if !ispath(joinpath(folder, ".git"))
        run(`git clone --quiet $url $folder`)
        run(`git -C $folder checkout --quiet $rev`)
    elseif !success(`git -C $folder diff --quiet $rev HEAD`)
        ## The folder can hold a branch that someone works on, so it stays as it is.
        @warn "lib/WgpuMakie is not at the commit that Project.toml names. To use that commit, run: git -C lib/WgpuMakie fetch origin && git -C lib/WgpuMakie checkout $rev"
    end
end
