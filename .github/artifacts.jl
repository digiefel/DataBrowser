# Write Artifacts.toml for the files of a release of DataBrowserLive:
#
#     julia .github/artifacts.jl FOLDER URL
#
# FOLDER holds the files `databrowser-live-<platform>.tar.gz`, and URL is the address of the
# release, where Pkg downloads them. Each artifact gets the hash of its files, by which Pkg finds an
# installed copy, and the SHA-256 of its file, which Pkg checks after a download.
using Base.BinaryPlatforms, SHA, TOML, Tar

folder, url = ARGS

# The hash of the files inside a tarball, computed as git computes the hash of a folder.
tree_hash(file) = Tar.tree_hash(IOBuffer(read(`gzip -dc $file`)))

# The platforms that the workflow builds DataBrowserLive for, by the name of its file.
const PLATFORMS = Dict(
    "aarch64-apple-darwin" => Platform("aarch64", "macos"),
    "x86_64-linux-gnu" => Platform("x86_64", "linux"; libc = "glibc"),
    "x86_64-w64-mingw32" => Platform("x86_64", "windows"),
)

function entry(name, platform)
    file = joinpath(folder, "databrowser-live-$name.tar.gz")
    return merge(
        Dict{String,Any}(
            "git-tree-sha1" => tree_hash(file),
            "download" => [Dict("url" => "$url/$(basename(file))", "sha256" => bytes2hex(open(sha256, file)))],
        ),
        Dict(k => v for (k, v) in tags(platform) if k != "julia_version"),
    )
end

artifacts = Dict("databrowser_live" => [entry(name, platform) for (name, platform) in sort!(collect(PLATFORMS); by = first)])
open(io -> TOML.print(io, artifacts; sorted = true), joinpath(dirname(@__DIR__), "Artifacts.toml"), "w")
