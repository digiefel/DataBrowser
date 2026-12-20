# Development setup

DataBrowser has three parts that are not Julia code. Pkg installs a released build of each one,
as an *artifact*, a folder that Pkg downloads from a release of the package:

| Artifact | Package | What it is | Source in this repository |
| --- | --- | --- | --- |
| `wgpu_makie_viewer` | WgpuMakie | the Rust library that draws plots in their own windows | `lib/WgpuMakie/crates` |
| `wgpu_makie_web` | WgpuMakie | the web viewer: the same drawing code, compiled to WebAssembly for a browser | `lib/WgpuMakie/crates` |
| `databrowser_live` | DataBrowser | the desktop app DataBrowserLive and its web client | `lib/DataBrowserLive` |

When you change one of these parts, or work on a branch that changed one, Julia has to use a build
of this checkout. One script builds them all and points Julia at the builds.

## Steps

You need git, Julia 1.12 or later, Node.js with npm, and Rust ([rustup.rs](https://rustup.rs)) with
two additions for the web viewer:

```bash
rustup target add wasm32-unknown-unknown
cargo install wasm-bindgen-cli --version <the version of wasm-bindgen in lib/WgpuMakie/crates/Cargo.lock>
```

On Windows, run the script from Git Bash, which provides `sh`. Then:

```bash
git clone --recurse-submodules https://github.com/digiefel/DataBrowser
cd DataBrowser
julia scripts/dev_setup.jl
```

The script does four things:

1. It checks out the git submodule `lib/WgpuMakie`, the WgpuMakie repository at the commit that
   this commit of DataBrowser uses, unless the submodule is already checked out.
2. It updates `bench/Manifest.toml` for the dependencies of the WgpuMakie in the submodule. Then
   it builds the viewer library with `cargo build --release` in `lib/WgpuMakie/crates`, and the web
   viewer into `lib/WgpuMakie/web` with `web/build.sh`.
3. It builds DataBrowserLive into `lib/DataBrowserLive/build`, as its release workflow does. The
   web client gets the web viewer compiled from the submodule.
4. It writes one entry for each of the three builds into `Overrides.toml` in the `artifacts`
   folder of the first Julia depot, usually `~/.julia/artifacts/Overrides.toml`, and keeps the
   other entries there.

An entry of `Overrides.toml` names a package by its UUID and points one of its artifacts at a
folder. Pkg then uses that folder in place of the released build, in every environment of that
depot. The file belongs to the depot and holds absolute paths, so a repository cannot carry it.
After the script, the file holds:

```toml
[7c8e2f1a-4b6d-4e9a-8c3f-1d5e7a9b2c4d]          # WgpuMakie
wgpu_makie_viewer = "/path/to/DataBrowser/lib/WgpuMakie/crates/target/release"
wgpu_makie_web = "/path/to/DataBrowser/lib/WgpuMakie/web"

[a11ddd67-7e33-4db9-a4a8-4453f6eb9e68]          # DataBrowser
databrowser_live = "/path/to/DataBrowser/lib/DataBrowserLive/build"
```

Run the script again after you change the Rust code of WgpuMakie or the code of DataBrowserLive,
or after you check out a commit that changed them. To go back to the released builds, delete the
three entries.

## Environments

The environment `bench` uses the packages of this checkout: each package in `lib`, and WgpuMakie
from the release that the root `Project.toml` names. The benchmark and the examples run in it, and
each package tests in its own folder, as
[the testing guide](https://github.com/digiefel/DataBrowser/blob/main/test/README.md) shows:

```bash
julia --project=lib/DataBrowserCore --threads=auto -e 'using Pkg; Pkg.test()'
julia --project=bench --threads=auto examples/live.jl
```

To try a branch of WgpuMakie, check it out in the submodule and run the script again:

```bash
git -C lib/WgpuMakie fetch origin <branch>
git -C lib/WgpuMakie checkout FETCH_HEAD
julia scripts/dev_setup.jl
```
