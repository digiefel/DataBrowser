# Collect the licenses of the software that a release of DataBrowserLive contains:
#
#     julia --project=lib/DataBrowserLive lib/DataBrowserLive/licenses.jl BUNDLE
#
# BUNDLE is the folder that JuliaC made with `--bundle`. The script writes to it:
#
#     LICENSE, COPYRIGHT.md           the license of DataBrowser
#     licenses
#     ├── README.md                   where each library comes from, with a link to its source
#     ├── julia                       the license of Julia, and its list of the code from others
#     ├── packages/HTTP, ...          each Julia package compiled into the program
#     ├── libraries/GMP, ...          each library of Julia that JuliaC copied into BUNDLE
#     └── page                        the terminal emulator of Ghostty and Apache Arrow, in the page
#
# The licenses of the npm packages are in the page itself, in `licenses.md`, where Vite writes them.
# The script fails if it finds no license for a package or a library, so a release never lacks one.
using Downloads, Pkg, TOML

const ROOT = dirname(dirname(@__DIR__))
bundle = abspath(only(ARGS))
folder = mkpath(joinpath(bundle, "licenses"))

"""Copy the license files in the folder `from` to `licenses/to`, and return how many there are."""
function copy_licenses(from, to)
    files = filter(name -> occursin(r"^(licen[sc]e|copying|copyright|notice)"i, name) && isfile(joinpath(from, name)), readdir(from))
    isempty(files) || mkpath(joinpath(folder, to))
    foreach(name -> cp(joinpath(from, name), joinpath(folder, to, name); force = true), files)
    return length(files)
end

for name in ("LICENSE", "COPYRIGHT.md")
    cp(joinpath(ROOT, name), joinpath(bundle, name); force = true)
end

# Julia, and the parts of its standard library that have no license file of their own.
copy_licenses(dirname(Sys.BINDIR), "julia") > 0 || error("Julia has no license file in $(dirname(Sys.BINDIR))")
Downloads.download("https://raw.githubusercontent.com/JuliaLang/julia/v$VERSION/THIRDPARTY.md", joinpath(folder, "julia", "THIRDPARTY.md"))

# The Julia packages. Those in this repository have the license of DataBrowser, and LibGhostty is by
# the same author.
for (uuid, package) in Pkg.dependencies()
    (package.is_tracking_path || package.name == "LibGhostty") && continue
    found = copy_licenses(package.source, joinpath("packages", package.name))
    found > 0 || Pkg.Types.is_stdlib(uuid) || error("The package $(package.name) has no license file")
end

# The libraries of Julia, by the package of its standard library that they come from, such as `GMP_jll`.
# On Windows, a library can have a version at the end of its name, as in `libgmp-10.dll`.
const LIBRARIES = [
    "CompilerSupportLibraries" => ["libatomic", "libgcc_s", "libgfortran", "libgomp", "libquadmath", "libssp", "libstdc++", "libwinpthread"],
    "GMP" => ["libgmp", "libgmpxx"],
    (Sys.isapple() ? "LLVMLibUnwind" : "LibUnwind") => ["libunwind"],
    "LibUV" => ["libuv"],
    "MPFR" => ["libmpfr"],
    "OpenBLAS" => ["libopenblas64_"],
    "OpenLibm" => ["libopenlibm"],
    "OpenSSL" => ["libcrypto", "libssl"],
    "PCRE2" => ["libpcre2", "libpcre2-posix"],
    "Zlib" => ["libz"],
    "Zstd" => ["libzstd"],
    "dSFMT" => ["libdSFMT"],
    "libblastrampoline" => ["libblastrampoline"],
]
library_name(file) = replace(first(split(file, '.')), r"(_seh)?(-\d+)*(-x64)?$" => "")
in_bundle = Set(library_name(file) for (_, _, files) in walkdir(bundle) for file in files if occursin(r"\.(so|dylib|dll)\b", file))
# Julia and libghostty-vt have their licenses in the folders `julia` and `page/ghostty`.
unknown = setdiff(in_bundle, ["libjulia", "libjulia-internal", "libghostty-vt", "ghostty-vt"], last.(LIBRARIES)...)
isempty(unknown) || error("Add these libraries of the bundle to LIBRARIES in licenses.jl: $(join(sort!(collect(unknown)), ", "))")

# Julia comes without the licenses of these libraries. The build of the package that Julia uses holds
# them, so download it.
sources = String[]
for (name, libraries) in LIBRARIES
    isdisjoint(libraries, in_bundle) && continue
    version = TOML.parsefile(joinpath(Sys.STDLIB, "$(name)_jll", "Project.toml"))["version"]
    repository = "JuliaBinaryWrappers/$(name)_jll.jl"
    release = replace("$name-v$version", "+" => "%2B")
    toml = Downloads.download("https://raw.githubusercontent.com/$repository/$release/Artifacts.toml", joinpath(mktempdir(), "Artifacts.toml"))
    build = Pkg.Artifacts.ensure_artifact_installed(name, toml)
    cp(joinpath(build, "share", "licenses", name), joinpath(mkpath(joinpath(folder, "libraries")), name); force = true)
    push!(sources, "| $name | $version | https://github.com/$repository/releases/tag/$release |")
end
# The libraries of GCC, such as libstdc++ and libgfortran, come with the GPL alone. These are the
# exception that allows programs under other licenses to use them, the license of libquadmath, and
# that of libwinpthread, which only Windows has.
for (file, url) in (
        "COPYING.RUNTIME" => "gcc-mirror/gcc/releases/gcc-15.1.0/COPYING.RUNTIME",
        "libquadmath-COPYING.LIB" => "gcc-mirror/gcc/releases/gcc-15.1.0/libquadmath/COPYING.LIB",
        "libwinpthread-COPYING" => "mingw-w64/mingw-w64/master/mingw-w64-libraries/winpthreads/COPYING",
    )
    target = joinpath(folder, "libraries", "CompilerSupportLibraries", file)
    Downloads.download("https://raw.githubusercontent.com/$url", target)
end

# The page contains the terminal emulator of Ghostty, whose license comes with LibGhostty, and Apache
# Arrow, whose license requires its notice to go along.
ghostty = only(package.source for package in values(Pkg.dependencies()) if package.name == "LibGhostty")
copy_licenses(Pkg.Artifacts.ensure_artifact_installed("libghostty_vt", joinpath(ghostty, "Artifacts.toml")), joinpath("page", "ghostty")) > 0 ||
    error("libghostty-vt has no license file")
copy_licenses(joinpath(@__DIR__, "web", "node_modules", "apache-arrow"), joinpath("page", "apache-arrow")) >= 2 ||
    error("apache-arrow lacks its license or its notice")

write(joinpath(folder, "README.md"), """
# Software in DataBrowserLive

DataBrowser has the license in the file `LICENSE`, one folder up. This folder holds the licenses of
the software by others in this program. Those of the npm packages are in `page/licenses.md`, one
folder up.

The libraries below are separate files, which you can replace with your own builds. The page of each
one links to the script that builds it, which has the address of its source code.

| Library | Version | Build |
|---|---|---|
$(join(sources, "\n"))

`share/julia/cert.pem` is the list of certificate authorities of Mozilla, under the
[Mozilla Public License 2.0](https://www.mozilla.org/MPL/2.0/).
""")
