#!/bin/sh
# Get this checkout ready to run: install the packages of its environments, and build the parts of
# DataBrowser and WgpuMakie that are not Julia code. Git runs this script after each checkout, commit,
# merge and rebase, through the links in `.githooks`, once you turn them on in your clone:
#
#     git config core.hooksPath .githooks
#
# Run it by hand to build edits that you have not committed yet:
#
#     sh scripts/build.sh
#
# Each build runs only when the files it is made from changed:
#
#     made from                                           build
#     ─────────────────────────────────────────────────   ─────────────────────────────────────────
#     Project.toml of every package                       Manifest.toml of each environment, which git
#                                                         ignores, and the packages that it lists
#     lib/WgpuMakie/crates                           native viewer, in crates/target/release
#     lib/WgpuMakie/gen/core, src/viewer             native viewer written in Julia, in
#     and src/host                                        lib/WgpuMakie/native
#     lib/WgpuMakie/gen/core and src/viewer          web viewer, in lib/WgpuMakie/web/core.wasm
#     lib/DataBrowserLive, without web                    desktop app, in lib/DataBrowserLive/build
#     lib/DataBrowserLive/web, and the web viewer         its page, in lib/DataBrowserLive/build/page
#
# docs/development.md lists the tools that this needs. If a build fails, the script says so, and
# DataBrowser uses the last build of this checkout, or the released one.
[ "$1" != rebase ] && [ -d "$(git rev-parse --git-path rebase-merge)" ] && exit 0    # a rebase builds once, at its end
unset $(git rev-parse --local-env-vars)    # Pkg and npm run git in other folders
cd "$(git rev-parse --show-toplevel)" || exit    # for a new worktree, git runs the script of the old one, in the new one

# A checksum of the files that git tracks or would add under the given paths.
checksum() { git ls-files -co --exclude-standard -- "$@" | tr '\n' '\0' | xargs -0 cksum 2>/dev/null | cksum; }

# build OUTPUT COMMAND PATH...: run COMMAND, which writes OUTPUT, if the files under the paths changed
# since the last time. If another worktree has the same build, copy it instead. The file OUTPUT.code
# holds the checksum of the files that OUTPUT was made from, and OUTPUT.log what COMMAND printed.
build() {
    output=$1 command=$2; shift 2
    code=$(checksum "$@")
    [ -e "$output" ] && [ "$code" = "$(cat "$output.code" 2>/dev/null)" ] && return
    same=$(git worktree list --porcelain | sed -n 's/^worktree //p' | while read -r worktree; do
        [ -e "$worktree/$output" ] && [ "$code" = "$(cat "$worktree/$output.code" 2>/dev/null)" ] && echo "$worktree/$output" && break
    done)
    rm -f "$output.code"
    mkdir -p "$(dirname "$output")"
    if [ -n "$same" ]; then
        echo "Copying $output from another worktree"
        rm -rf "$output" && cp -R "$same" "$output"
    else
        echo "Building $output"
        (eval "$command") > "$output.log" 2>&1 || { grep -v Compiling "$output.log" | grep -i -A 5 'error[: []' | head -20 >&2; false; }
    fi && echo "$code" > "$output.code" || echo "Failed to build $output: see $output.log. To try again: sh scripts/build.sh" >&2
}

# Pkg keeps the versions of the Manifest, and updates them only if the Project files don't accept them.
install='using Pkg; try Pkg.resolve() catch; Pkg.update() end; Pkg.instantiate()'
# The environment of the root also serves `lib` and `bench`.
for environment in . examples docs; do
    build $environment/Manifest.toml "JULIA_PKG_PRECOMPILE_AUTO=0 julia --startup-file=no --project=$environment \
        -e '$install'" '*Project.toml'
done
wgpu=lib/WgpuMakie live=lib/DataBrowserLive
[ "$(uname)" = Darwin ] && library=libwgpu_makie_viewer.dylib || library=libwgpu_makie_viewer.so
build $wgpu/crates/target/release/$library \
    "cargo build --release --manifest-path $wgpu/crates/Cargo.toml -p wgpu-makie-library" $wgpu/crates
# The viewer written in Julia, with which WgpuMakie draws windows and image files unless a program asks for `viewer = :rust`.
[ "$(uname)" = Darwin ] && library=wgpu_makie_desktop.dylib || library=wgpu_makie_desktop.so
build $wgpu/native/$library "julia --startup-file=no --project=$wgpu/gen/core -e '$install' &&
    julia --startup-file=no --project=$wgpu/gen/core $wgpu/gen/core/build.jl library" \
    $wgpu/gen/core $wgpu/src/viewer $wgpu/src/host
# The same viewer for web pages, which draws the plots of DataBrowserLive.
build $wgpu/web/core.wasm "julia --startup-file=no --project=$wgpu/gen/core -e '$install' &&
    julia --startup-file=no --project=$wgpu/gen/core $wgpu/gen/core/build.jl web" \
    $wgpu/gen/core $wgpu/src/viewer
# The new app replaces the old one only when it is complete, and keeps its page.
# macOS keeps the GPU programs that WebKit compiles, which takes seconds, in a folder named after the
# identifier in the signature of the app. The same identifier for each build keeps them.
build $live/build "cd $live && rm -rf build.new && julia --startup-file=no --project=. -e '$install' &&
    julia --startup-file=no --project=juliac -e 'using Pkg; Pkg.add(\"JuliaC\"); using JuliaC; JuliaC.main(ARGS)' -- \
        --output-exe databrowser-live --trim=safe --experimental --jl-option threads=2 --bundle build.new . &&
    { [ $(uname) != Darwin ] || codesign --force --sign - --identifier databrowser-live build.new/bin/databrowser-live; } &&
    { [ ! -e build/page ] || mv build/page* build.new; } && rm -rf build && mv build.new build" \
    $live ":!$live/web"
build $live/build/page "cd $live/web && npm install && npm run build && rm -rf ../build/page && cp -R dist ../build/page" \
    $live/web $wgpu/web $wgpu/gen/core $wgpu/src/viewer
exit 0    # git takes the exit status of `post-checkout` for its own
