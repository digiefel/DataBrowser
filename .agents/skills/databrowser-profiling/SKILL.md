---
name: databrowser-profiling
description: Interactively profile DataBrowser to find where time goes (startup, a scan, read/process/cache work, a GUI action, a plot), and to find what compiles after precompilation. Use whenever investigating DataBrowser performance in this repo — a slow operation, a hotspot, throughput or latency, or the timing impact of a change. Runs a live Revise session against the RuO2 project and reads TimerOutputs timing trees. Instrumentation, not a sampling profiler.
---

# Profiling DataBrowser

`DataBrowserProfiling` is an instrumentation profiler: `@timed_dbg` markers in the
engine are aggregated into native `TimerOutputs.TimerOutput` trees. It is inert
and zero-cost until the package is loaded, task-safe across the async worker pool,
and every result is a plain `TimerOutput` you inspect with TimerOutputs.

You measure by driving a real workload and reading the tree — not by guessing from
the code. This is not a sampling profiler.

## 0. Read the timeline first

Every workspace records its *timeline*: what the engine did in each second, such as the reads and
calls of `process` that ended, the busy workers, the time of the bookkeeper and of the garbage
collector, and the queues. The workspace keeps the last 10 minutes of it in memory, at the address
`timeline`, and saves no file. It is always on: its counters add no time or bytes per item that the
engine benchmark can tell from its noise. `timeline.jl` prints it, with each pause and drop and
what happened in it, in the session of the workspace, while the workspace runs or before it closes:

```julia
include(".agents/skills/databrowser-profiling/timeline.jl")
windows = timeline_windows(workspace)    # the seconds that the workspace keeps now
print_timeline(windows)                  # or print_timeline(windows, 60), in 60 rows
write_timeline("scan.tsv", windows)      # a file, to print later with `julia timeline.jl scan.tsv`
```

For a scan longer than 10 minutes, call `timeline_windows(workspace, windows)` every few minutes:
it adds the seconds that `windows` lacks.

The columns are described on the struct `Window` in `lib/DataBrowserCore/src/Workspace/Timeline.jl`.
The status window of DataBrowserLive draws the last two minutes of it.

To tell the cost of the engine from the cost of the project's own code, run the project's code
without a workspace, in a plain loop over the same files. `plain_loop.jl` does it for a project of
DataBrowserRecipes; it loads the project's script without the workspace and the browser:

```sh
julia --project=<project> --threads=4 --heap-size-hint=4G .agents/skills/databrowser-profiling/plain_loop.jl <project>/browser.jl 4
```

## 1. Start a live session

Profile against the copy of the RuO2 project bundled with this skill, under
`project/` next to this file. It defines the real measurement recipes but is a
self-contained copy, so profiling never touches your actual project or data.

**Use the `bench` environment.** It is the only environment that has
`DataBrowserProfiling` together with every package the bundled project needs
(CSV, DataFrames, GLMakie, SmoothData, Revise), all dev'd against this repo. A
user's own analysis environment will not have `DataBrowserProfiling`, and
`using DataBrowserProfiling` there fails outright — do not paper over that by
running without instrumentation, and do not add the package to their project.

`jmux -p bench '<code>'` keeps one persistent Julia REPL per environment, which
removes the ~40 s startup and package-load cost from every iteration. Prefer it
over launching a fresh `julia` for each measurement.

**Load `Revise` first, before anything pulls in `DataBrowser`.** Revise cannot
track packages that were already loaded when it starts, and it fails silently:
`Revise.revise()` returns cleanly and you measure the *old* code. If a session is
already loaded without it, `using Revise; using DataBrowserCache, DataBrowserCore;
Revise.track(DataBrowserCache); Revise.track(DataBrowserCore)` recovers it —
track the module by its own name, not as `DataBrowser.DataBrowserCache`.

```julia
using Revise                          # FIRST — see above
using DataBrowserProfiling            # loading this enables @timed_dbg
include(".../databrowser-profiling/project/definitions.jl")   # defines PROJECT
push!(PROJECT.sources, DirectorySource(root))         # root: the folder of the RuO2 data
ws = open_workspace(PROJECT)
browser = open_browser(ws)
```

A project opens once at a time: while a workspace stays open in the persistent
session, `open_workspace` of the same project throws an "already open" error in
this and any other process. Call `close_workspace!(ws)` before you open the
project again.

## 2. Isolate one action and measure it

The pattern is **reset -> do one thing -> take**. The returned `TimerOutput` is
exactly that action's accumulated work:

```julia
take_debug_timings!()                 # zero the interval, discard startup noise
# ... perform ONE action: let a scan finish, select items, draw a plot ...
t = take_debug_timings!()             # t = the cost of just that action
show(t)
```

- `snapshot_debug_timings()` — running total so far, **without** resetting (peek).
- `take_debug_timings!()` — snapshot **and** reset, to isolate the next interval.
- `finish_debug_timings!()` — stop recording and return the final tree at the end.

A snapshot contains only work whose outermost `@timed_dbg` section has already
finished; sections still running on a worker show up in a later snapshot.

## 3. Read the tree to find the hotspot

`t` is a `TimerOutput`; use TimerOutputs directly (get its functions with
`using DataBrowserProfiling.TimerOutputs`, or `show(t)` works on its own):

```julia
using DataBrowserProfiling.TimerOutputs
print_timer(t; sortby = :time, maxdepth = 3)   # top of the tree by time
flatten(t)                                       # accumulate same-label sections
t["scan_source"]                                 # drill into a subtree, then further
DataFrame(t)                                      # or CSV.write("t.csv", t) — Tables.jl
```

The TimerOutputs README documents the rest (bars, GC time, allocations, `%par`,
complement rows, flame graphs) — this skill does not restate it.

`show(t)` pads every row to the width of the longest label, so one marker whose
auto-generated label is a multi-line closure makes the whole tree unreadable in a
terminal. Give such markers an explicit short label (section 5) rather than
fighting the output. Reading a tree while the workload is still running also
yields impossible numbers (children exceeding parents) because the timer mutates
under you — stop the work, or accept that only finished sections are meaningful.

## 4. Iterate with Revise

Timing stays live across Revise reloads, so the loop is measure -> edit engine code
-> let Revise reload -> measure again and compare:

```julia
before = take_debug_timings!()        # baseline
# ... edit engine code; Revise reloads the changed methods ...
after  = take_debug_timings!()        # compare against `before`
```

## 5. Add resolution where you're blind

If a hot section has no inner detail, drop a marker into the engine and let Revise
reload — no restart. `@timed_dbg` lives in `DataBrowserAPI`:

```julia
@timed_dbg some_call(...)              # label taken from the callee
@timed_dbg "phase" begin ... end       # explicit label
@timed_dbg level=2 inner_call(...)     # level >= 2: opt-in, for chatty inner loops
```

Sections record when their `level` (default 1) is <= the active level. Markers are
inert in production, so leaving them in the code costs nothing.

## 6. Find the compile pauses

Once precompilation is over, DataBrowser should run compiled code only: every pause to compile after
the `using` lines is a fault, whatever its size. Julia compiles a method for the concrete types of
each call; a call from compiled code into a method not compiled for its types makes Julia infer
that method and all it calls, for those types, then generate their code. One such call can bring
thousands of methods: `open_browser` once brought 2,000.

The bench records two numbers of it, `open_compile_s` and `reopen_compile_s` (see `test/README.md`).
To see what compiles in a real session, trace it from the end of its `using` lines, at one thread:
with several threads, a thread that waits for the compiler counts the wait as its own compile time.

```julia
# in the script, right after its `using` lines; run it with --threads=1,0 2> trace.txt
ccall(:jl_force_trace_compile_timing_enable, Cvoid, ())
```

```sh
julia .agents/skills/databrowser-profiling/compiles.jl trace.txt 30
```

The methods fall in three groups, each with its own fix:

- **Package code for package types**, such as the server's replies: the precompile workload in
  `src/Precompile.jl` does not run that code yet. Extend the workload with the operation.
- **Package code for types that the project shapes**, the share that `compiles.jl` reports, such as
  `prepare!(::DuckDBStore, ::UInt64, ::NamedCollection{:site,:processed,1})`: it compiles again for
  each project and kind, and no workload can cover it.
- **The project's own code** and the packages it calls, which compile once per session.

To tell whether a package invalidates compiled code, run the workload again after the `using`
lines of the project, as `DataBrowser._precompile_engine()`: it should compile almost nothing.
For the calls that bring the most inference, SnoopCompile is in the `bench` environment:

```julia
using SnoopCompileCore
tinf = @snoop_inference begin ... end
using SnoopCompile
sort(tinf.children; by=inclusive, rev=true)   # each call into code that was not compiled
```
