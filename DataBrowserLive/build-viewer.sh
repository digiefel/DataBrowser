#!/bin/sh
# Build the viewer of WgpuMakie, which draws the plots, into the folder `viewer`: viewer.js,
# pixels.js and the WebAssembly module, which src/plot.ts and src/terminal.ts import.
#
# The viewer comes from the copy of WgpuMakie that the Julia environment of DataBrowser uses, the
# folder above this one, so it reads the messages of the same version of WgpuMakie as the Julia
# host. That copy can also be the clone that `Pkg.develop` gave the environment. WGPU_MAKIE, when
# set, is the folder of another copy. Cargo keeps its build in src-tauri/target/wgpu-makie.
set -eu
LIVE="$(cd "$(dirname "$0")" && pwd)"
if [ -z "${WGPU_MAKIE:-}" ]; then
  WGPU_MAKIE="$(JULIA_PKG_PRECOMPILE_AUTO=0 julia --startup-file=no --project="$LIVE/.." -e '
    using Pkg
    Pkg.instantiate(; io = devnull)
    print(dirname(dirname(Base.locate_package(Base.identify_package("WgpuMakie")))))')"
fi
CARGO_TARGET_DIR="$LIVE/src-tauri/target/wgpu-makie" sh "$WGPU_MAKIE/web/build.sh" "$LIVE/viewer"
