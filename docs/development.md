# Development setup

DataBrowser has three parts that are not Julia code. Pkg installs a released build of each one,
as an *artifact*, a folder that Pkg downloads from a release of the package:

| Artifact | Package | What it is | Source in this repository |
| --- | --- | --- | --- |
| `wgpu_makie_viewer` | WgpuMakie | the Rust library that draws plots in their own windows | `lib/WgpuMakie/crates` |
| `wgpu_makie_web` | WgpuMakie | the web viewer: the same drawing code, compiled to WebAssembly for a browser | `lib/WgpuMakie/crates` |
| `databrowser_live` | DataBrowser | the desktop app DataBrowserLive and its web client | `lib/DataBrowserLive` |

When you change one of these parts, or work on a branch that changed one, Julia has to use a build
of this checkout. One script builds them all.

## Steps

You need git, Julia 1.12 or later, Node.js with npm, and Rust ([rustup.rs](https://rustup.rs)) with
two additions for the web viewer:

```bash
rustup target add wasm32-unknown-unknown
cargo install wasm-bindgen-cli --version <the version of wasm-bindgen in lib/WgpuMakie/crates/Cargo.lock>
```

On Windows, run the script from Git Bash, which provides `sh`. Then:

```bash
git clone https://github.com/digiefel/DataBrowser
cd DataBrowser
julia scripts/dev_setup.jl
```

The script does three things:

1. It downloads the WgpuMakie repository into `lib/WgpuMakie`, at the commit that the root
   `Project.toml` names. If the folder is already there, it stays as it is.
2. It updates `bench/Manifest.toml` and `examples/Manifest.toml` for the dependencies of the
   WgpuMakie in `lib/WgpuMakie`. Then it builds the viewer library with `cargo build --release` in `lib/WgpuMakie/crates`, and the web
   viewer into `lib/WgpuMakie/web` with `web/build.sh`.
3. It builds DataBrowserLive into `lib/DataBrowserLive/build`, as its release workflow does. The
   web client gets the web viewer compiled from `lib/WgpuMakie`.

DataBrowser loads the build of DataBrowserLive in its own folder before the released one, and the
WgpuMakie in `lib/WgpuMakie` does the same with its viewers. So each checkout uses its own builds, and a fresh clone
without builds uses the released ones.

Run the script again after you change the Rust code of WgpuMakie or the code of DataBrowserLive,
or after you check out a commit that changed them. If you don't, Julia loads the older builds
without a warning.

## Environments

The packages in `lib` share one environment, a Julia workspace, whose root `Project.toml` names the
versions of WgpuMakie and Grafico that DataBrowser needs. A project that uses DataBrowser gets the same
versions, with `Pkg.add` or with `Pkg.develop`. To work on one of the two packages in that project,
also run `Pkg.develop` on its folder.

The environments `bench` and `examples` use the DataBrowser of this checkout and the WgpuMakie in
`lib/WgpuMakie`. The benchmark runs in `bench`, and each package tests in its own folder, as
[the testing guide](https://github.com/digiefel/DataBrowser/blob/main/test/README.md) shows:

```bash
julia --project=lib/DataBrowserCore --threads=auto -e 'using Pkg; Pkg.test()'
julia --project=bench --threads=auto examples/live.jl
```

To try a branch of WgpuMakie, check it out in `lib/WgpuMakie` and run the script again:

```bash
git -C lib/WgpuMakie fetch origin <branch>
git -C lib/WgpuMakie checkout FETCH_HEAD
julia scripts/dev_setup.jl
```
