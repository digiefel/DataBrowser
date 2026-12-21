# Development setup

To work on DataBrowser, clone the repository. Pkg then downloads everything else, including the
versions of WgpuMakie and Grafico that the root `Project.toml` names:

```bash
git clone https://github.com/digiefel/DataBrowser
cd DataBrowser
julia --project=examples -e 'using Pkg; Pkg.instantiate()'
julia --project=examples --threads=auto examples/live.jl
```

Three parts are not Julia code. Pkg installs a released build of each one, as an *artifact*, a folder
that Pkg downloads from a release of the package:

| Artifact | Package | What it is |
| --- | --- | --- |
| `wgpu_makie_viewer` | WgpuMakie | the Rust library that draws plots in their own windows |
| `wgpu_makie_web` | WgpuMakie | the web viewer: the same drawing code, compiled to WebAssembly for a browser |
| `databrowser_live` | DataBrowser | the desktop app DataBrowserLive and its web client |

## Work on DataBrowserLive

To use the DataBrowserLive of this checkout, whose code is in `lib/DataBrowserLive`, build it. You need
Julia 1.12 or later and Node.js with npm:

```bash
julia scripts/dev_setup.jl
```

The script builds DataBrowserLive into `lib/DataBrowserLive/build`, as its release workflow does.
DataBrowser loads that build before the released one, so each checkout uses its own.

Run the script again after you change the code of DataBrowserLive, or check out a commit that changed
it. If you don't, Julia loads the older build without a warning.

## Work on WgpuMakie or Grafico

Clone the package, and run `Pkg.develop` in the environment where you want to use it: your own project,
`examples` or `bench`. For example, with a clone of WgpuMakie next to DataBrowser:

```bash
julia --project=examples -e 'using Pkg; Pkg.develop(path="../WgpuMakie")'
```

In `examples` and `bench`, this changes `Project.toml` and `Manifest.toml`, so leave those changes out of
your commits.

WgpuMakie loads the viewers built in its own folder before the released ones. To build them, you need
Rust ([rustup.rs](https://rustup.rs)) with two additions for the web viewer:

```bash
rustup target add wasm32-unknown-unknown
cargo install wasm-bindgen-cli --version <the version of wasm-bindgen in crates/Cargo.lock of WgpuMakie>
```

Then, in the folder of WgpuMakie, and again after each change to its Rust code:

```bash
cargo build --release --manifest-path crates/Cargo.toml
sh web/build.sh
```

The web client of DataBrowserLive holds a copy of the web viewer of the WgpuMakie in `bench`. To see your
viewer there too, run `Pkg.develop` in `bench`, then `julia scripts/dev_setup.jl`.

## Environments

The packages of this checkout share one environment, a Julia workspace: the root `Project.toml` lists
the packages in `lib` and the benchmark in `bench`. The environment `examples` has its own
`Manifest.toml`. The benchmark runs in `bench`, and each package tests in its own folder, as
[the testing guide](https://github.com/digiefel/DataBrowser/blob/main/test/README.md) shows:

```bash
julia --project=lib/DataBrowserCore --threads=auto -e 'using Pkg; Pkg.test()'
```
