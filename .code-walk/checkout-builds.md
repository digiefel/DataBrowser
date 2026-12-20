---
title: Each checkout uses its own builds
repos:
  databrowser: ..
  wgpumakie: ../lib/WgpuMakie
---

> 📖 **Code Walk** — a guided tour whose code is git references, so this file looks sparse as plain text. To view it, run `npx -y github:jeffbaumes/code-walk serve .code-walk/checkout-builds.md` ([code-walk](https://github.com/jeffbaumes/code-walk)).

DataBrowser has three parts that are not Julia code: WgpuMakie's native viewer, WgpuMakie's web
viewer, and the desktop app DataBrowserLive. Users get a released build of each one as an artifact.
Developers used to point Julia at their own builds with `~/.julia/artifacts/Overrides.toml`, one
file for the whole machine, so every worktree used the builds of whichever checkout ran
`scripts/dev_setup.jl` last.

Now each package loads a build that sits in its own folder, and the artifact otherwise. A copy that
Pkg installs never holds a build, so users always get the released one.

```mermaid
flowchart LR
  subgraph before[Before]
    O["~/.julia/artifacts/Overrides.toml<br/>points at the checkout that ran dev_setup.jl last"] --> A1[bench of DataBrowser]
    O --> A2[bench of DataBrowser-split]
    O --> A3[bench of DataBrowser-dev]
  end
  subgraph after[After: each checkout's bench]
    W["lib/WgpuMakie/crates/target/release<br/>lib/WgpuMakie/web/module"] --> C[WgpuMakie in bench]
    L["lib/DataBrowserLive/build"] --> D[DataBrowser in bench]
    R["released artifacts"] -. when the checkout has no build .-> C
    R -. when the checkout has no build .-> D
  end
```

```diff -C wgpumakie 53e408e...claude/checkout-builds --stat
- group: Lookup of the viewers
  files: [src/viewers.jl]
- group: Docs and CI
  files: [README.md, .github/, docs/]
```

```diff -C databrowser 93fb444...claude/checkout-builds --stat
- group: Lookup of DataBrowserLive
  files: [src/Browser.jl]
- group: Setup script and docs
  files: [scripts/, docs/, AGENTS.md]
- group: Submodule pointer
  files: [lib/WgpuMakie]
```

## WgpuMakie: its own builds first

The comment at the top of `viewers.jl` gives the two places for each viewer. Nothing writes
`Overrides.toml` any more. An entry that is still there, from an earlier `dev_setup.jl`, applies to
the fallback through `artifact"…"`, so delete it by hand.

```diff -C wgpumakie 53e408e...claude/checkout-builds -- src/viewers.jl hunk=1
```

The native viewer checks for the library file in `crates/target/release`. The web viewer checks for
`web/module`, the folder that `web/build.sh` writes; `viewer.js` and `pixels.js` are committed, so
they can't tell a build from a clone.

```diff -C wgpumakie 53e408e...claude/checkout-builds -- src/viewers.jl hunk=2
```

```diff -C wgpumakie 53e408e...claude/checkout-builds -- src/viewers.jl hunk=3
```

The test workflow built the viewer and then wrote `Overrides.toml` by hand. The build now sits in
the checkout that `Pkg.test` runs, so that step goes away.

```diff -C wgpumakie 53e408e...claude/checkout-builds -- .github/workflows/test.yml
```

```diff -C wgpumakie 53e408e...claude/checkout-builds -- README.md
```

The environments `bench` and `examples` take WgpuMakie from the submodule, so both use its builds.

## DataBrowser: the same rule for DataBrowserLive

`live_folder` picks `lib/DataBrowserLive/build` or the artifact, and the web client, the desktop
command and the app's depot all go through it.

```diff -C databrowser 93fb444...claude/checkout-builds -- src/Browser.jl hunk=1
```

```diff -C databrowser 93fb444...claude/checkout-builds -- src/Browser.jl hunk=2
```

## The setup script only builds

`dev_setup.jl` keeps its build steps and drops the block that wrote `Overrides.toml`.

```diff -C databrowser 93fb444...claude/checkout-builds -- scripts/dev_setup.jl
```

```diff -C databrowser 93fb444...claude/checkout-builds -- docs/development.md hunk=3
```

## The cost: builds go stale silently

Neither package checks that a build matches the code next to it. SparseIR.jl and Zarrs.jl, two
packages that also load a library built in their own folder, accept the same risk.
AGENTS.md says so, for agents that open new worktrees.

```diff -C databrowser 93fb444...claude/checkout-builds -- AGENTS.md
```

## Next: JLL packages

The plan moves the released viewers from WgpuMakie's own workflow to Yggdrasil.

```show -C wgpumakie c7b71a5:docs/plans/jll.md
```

Not covered: the submodule pointer commits, and the intro hunks of `docs/development.md`.
