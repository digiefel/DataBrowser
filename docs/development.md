# Development setup

To work on DataBrowser, clone the repository and turn on its git hooks, once for each clone:

```bash
git clone https://github.com/digiefel/DataBrowser
cd DataBrowser
git config core.hooksPath .githooks
sh scripts/build.sh
```

From then on, git runs `scripts/build.sh` after each checkout, commit, pull and rebase, also in new
worktrees. The script installs the packages and builds what changed, so the checkout is ready to run:

```bash
julia --project=examples --threads=auto examples/live.jl
```

## What is in the repository

WgpuMakie, the Makie backend that draws the plots, and Grafico, which provides `@plot`, are packages
with their own repositories. DataBrowser contains a full copy of both, so one branch or pull
request can change all three packages, and a checkout always has versions that work together:

```text
DataBrowser
├── src                    DataBrowser
├── lib
│   ├── WgpuMakie          copy of github.com/digiefel/WgpuMakie
│   ├── Grafico            copy of github.com/digiefel/Grafico
│   ├── DataBrowserLive    the desktop app, and the page that its windows load
│   └── ...                the other packages of DataBrowser
├── examples
└── bench
```

## Try a branch or pull request

Check it out in any worktree:

```bash
gh pr checkout {X}
```

Then either run the examples of that worktree, or use the worktree in a Julia project of your own:

```text
pkg> dev ~/path/to/worktree
```

Your project then loads WgpuMakie and Grafico from the worktree too. If your project also uses one of
them directly, `dev` it as well, for example with `dev ~/path/to/worktree/lib/WgpuMakie`. If you
`add` it from its own repository instead, DataBrowser uses that version too.

When you later check out another branch in the same worktree, its packages can have other dependencies.
If Julia then fails to load DataBrowser, bring your project up to date:

```text
pkg> resolve
```

## Change the code

Revise loads changes of Julia code into a running session. Three parts are written in other languages or
compiled ahead of time, so `scripts/build.sh` builds them:

```text
 you change                           the script builds           to see the change
┌──────────────────────────────┐     ┌──────────────────┐     ┌────────────────────────────┐
│ lib/WgpuMakie/crates         │──┬─▶│ native viewer    │────▶│ restart Julia              │
│                              │  │  └──────────────────┘     └────────────────────────────┘
│                              │  │  ┌──────────────────┐     ┌────────────────────────────┐
│                              │  └─▶│ web viewer, page │──┬─▶│ close and reopen the       │
└──────────────────────────────┘     │                  │  │  │ windows of DataBrowser     │
┌──────────────────────────────┐     │                  │  │  │                            │
│ lib/DataBrowserLive/web      │────▶│                  │  │  │                            │
└──────────────────────────────┘     └──────────────────┘  │  │                            │
┌──────────────────────────────┐     ┌──────────────────┐  │  │                            │
│ the rest of DataBrowserLive  │────▶│ desktop app      │──┘  │                            │
└──────────────────────────────┘     └──────────────────┘     └────────────────────────────┘
```

A commit builds what it changed. Git runs no hook after `git reset`, or after a rebase that drops all
your commits. In these cases, and to try edits before you commit them, run the script yourself:

```bash
sh scripts/build.sh
```

The builds need these tools:

| Tool | Builds |
| --- | --- |
| Rust, from [rustup.rs](https://rustup.rs) | the native viewer |
| `rustup target add wasm32-unknown-unknown`, and `cargo install wasm-bindgen-cli --version <the version of wasm-bindgen in lib/WgpuMakie/crates/Cargo.lock>` | the web viewer |
| Node.js with npm | the page |
| Julia 1.13 | the desktop app |

If a build fails, the script says so. Julia then loads the last build of that part in this checkout, or
the released one if there is none, and either can be older than the code next to it.

## The repositories of WgpuMakie and Grafico

WgpuMakie and Grafico have repositories of their own, and `lib` holds a copy of each. Open the pull
request for a change to one of them only in its own repository. After the merge, a job on GitHub brings
its `main` into DataBrowser:

```text
┌─────────────────────────┐ push the folder ┌───────────────────────────┐
│ your branch: edit lib,  │────────────────▶│ pull request in WgpuMakie │
│ and try it              │                 └─────────────┬─────────────┘
└─────────────────────────┘                               │ merge
┌─────────────────────────┐ git subtree pull┌─────────────▼─────────────┐
│ pull request in         │◀────────────────│ main of WgpuMakie         │
│ DataBrowser             │ (job on GitHub) └───────────────────────────┘
└────────────┬────────────┘
             │ merge
┌────────────▼────────────┐    git pull     ┌───────────────────────────┐
│ main of DataBrowser:    │────────────────▶│ your clone: the git hook  │
│ lib has the change      │                 │ builds the new version    │
└─────────────────────────┘                 └───────────────────────────┘
```

Edit the package in `lib`, on a branch of DataBrowser, so that you can try the change with the code
that uses it. Before you send the folder, bring in what `lib` lacks from the package's `main`. The pull
request contains the whole folder, so it would undo those changes otherwise:

```bash
git subtree pull --squash --prefix=lib/WgpuMakie https://github.com/digiefel/WgpuMakie main
```

Commit your changes, and push the folder to a new branch of the other repository, as one commit on top
of its `main`. `git subtree push` would send the history of DataBrowser too:

```bash
git fetch https://github.com/digiefel/WgpuMakie main
git push https://github.com/digiefel/WgpuMakie \
    $(git commit-tree HEAD:lib/WgpuMakie -p FETCH_HEAD -m "Describe the change"):refs/heads/my-change
```

After the merge in WgpuMakie, the workflow `.github/workflows/update_packages.yml` runs the same
`git subtree pull` within about an hour, on the branch `update-packages`. It then opens a pull request in
DataBrowser and starts the tests. To get the change at once, start the workflow yourself:

```bash
gh workflow run update_packages.yml
```

If the code of DataBrowser has to change too, push those commits to `update-packages`. When you merge the
pull request, choose *Create a merge commit*, because the next pull needs the history that the command
recorded. For the same reason, never rebase the branch. If the pull has conflicts, the workflow opens
an issue that lists the files and the command to run by hand.

The tests of DataBrowser on GitHub see the change only after the pull, so run the tests of the packages
that load WgpuMakie or Grafico before you open the pull request.

Only the repository of WgpuMakie builds its released viewers, which people who install DataBrowser with
`add` get. So after a change to its Rust code, their plots can fail until WgpuMakie has a new release and
`lib/WgpuMakie/Artifacts.toml` names it.

## The websites

DataBrowser, Grafico and WgpuMakie each have a website. Its files are in the folder `website` of the
package's own repository: plain HTML, CSS and JavaScript, so to change the page you edit a file and reload.
To see the page on your computer, start a local web server:

```bash
sh website/viewer.sh   # once, to download the viewer that draws the live figure; Grafico needs none
python3 -m http.server --directory website
```

When a change to this folder reaches `main`, the workflow `website.yml` of the repository publishes the
page with GitHub Pages:

| Repository | Address of the website | Also at this address |
| --- | --- | --- |
| DataBrowser | https://digiefel.github.io/DataBrowser/ | `benchmarks/`, the results of every benchmark run |
| Grafico | https://digiefel.github.io/Grafico/ | `dev/`, the documentation |
| WgpuMakie | https://digiefel.github.io/WgpuMakie/ | |

## Environments

The packages of DataBrowser in `lib` and the benchmark in `bench` share one environment, a Julia
*workspace*: the root `Project.toml` lists them. `examples` is an environment of its own. Git ignores the Manifests, the
files where Pkg saves the version of each installed package. A new worktree copies them from another one, so
your worktrees use the same versions. To get newer versions, run `pkg> up` in the environment. The
workflows on GitHub always install the newest versions that the `[compat]` sections accept.

Each package tests in its own folder, as
[the testing guide](https://github.com/digiefel/DataBrowser/blob/main/test/README.md) shows:

```bash
julia --project=lib/DataBrowserCore --threads=auto -e 'using Pkg; Pkg.test()'
```
