# Tests and performance

Run commands from the repository root. The repository is a Julia *workspace*, a set of projects
that share one `Manifest.toml`: the root `Project.toml` lists the packages under `lib/`, their test
folders and `bench`, and the root `Manifest.toml` pins the dependency versions of all of them. Pkg
gives each package test process only that package's dependencies and `Test`. The workspace takes
WgpuMakie from the release that the root `Project.toml` names. Before the first run, set up the checkout as
[the development setup](../docs/development.md) shows.

## Design constraints

- Each package owns its tests and fixtures, using only its declared dependencies and `Test`.
- Tests check public behavior and fundamental invariants. Missing interfaces belong in concise TODOs,
  not test-only workarounds. On the other hand, benchmarks may read internal counters for measurements.
- Exercise user operations and check returned values or saved files. Do not construct scheduler jobs
  or force reloads to make a test pass.
- Pkg handles dependency resolution and compilation. The runner selects work and records results;
  it must remain simpler than the system being measured.
- Reuse unchanged successful workloads and compiled code during development. Full verification
  measures clean precompilation when package inputs change, then reuses that compilation.
- Measure package overhead with fixed inputs and minimal user callbacks. Include throughput,
  latency and memory. Faster execution must not fail a test.
- Test failures do not prevent Git commits.

Callback failures log a concise stacktrace at error level. Set
`ENV["JULIA_DEBUG"] = "DataBrowserAPI"` to also log the full errors, with every frame.

## Commands

```sh
# Full verification: affected package suites, clean precompilation and the engine benchmark.
julia --project=bench --threads=auto test/runtests.jl

# One package; --force reruns its tests even when the last successful inputs are unchanged.
julia --project=bench --threads=auto test/runtests.jl Core
julia --project=bench --threads=auto test/runtests.jl Core --force

# One test file. Explicit file selections always run and do not certify the entire package.
julia --project=bench --threads=auto test/runtests.jl Core test_workspace.jl

# The engine benchmark using existing compiled caches; --force reruns it with unchanged inputs.
julia --project=bench --threads=auto test/runtests.jl bench
julia --project=bench --threads=auto test/runtests.jl bench --force

# Precompile from a clean cache again, regardless of previous results.
julia --project=bench --threads=auto test/runtests.jl precompile --force
```

| Package selector | Test files and behavior |
| --- | --- |
| `Annotations` | `test_annotations.jl`: tag/note files, persistence and inheritance. |
| `Sources` | `test_directory.jl`: discovery, exclusions, recursion and change fingerprints. |
| `Recipes` | `test_recipes.jl`: registration as methods of `read` and `process`, CSV loading, and collection callbacks that give the items of a workspace new data and metadata. |
| `Cache` | `test_native_storage.jl`: the store in memory, which saves an item under its type and key, the order in which it drops values, and the DuckDB store, which keeps tables and other values after closing. |
| `Core` | `test_computations.jl`: input traversal, native-value evaluation, per-item storage policy, computation caching, complete native fields, strict store types, a store that refuses a result until the next opening, copied cache results and uncached materialization across reopening, and execution information for successful and failed calls, pipeline calls reused as computation inputs, and a store that saves slowly, which holds back the reads. `test_workspace.jl`: reconstruction, reopening, code changes, an edited or failing `label` method, metadata of two types under one name, failure recovery, a value whose source item neither its store nor its source can give again, tags and status during on-demand processing. `test_groups.jl`: groups read from source items with members, the group of the source, group and member `process` results that follow file changes, a failing member and its repair, a file that gives one id twice, two calls that give versions of one item at one depth, one read that gives the data of all the items of a group, a group process that takes the results of its member processes, reopening without running, and a code change that makes group results stale. `test_cache.jl`: data without a store, which stays in the cache until the `process` that takes it ran or the view that shows it closed; and the setting `cache_memory_limit` of the project config, which the cache follows at once and `databrowser.toml` keeps. It also checks that a script does not wait for background calls, and that dropped data is made again once for several scripts. `test_selection.jl`: `workspace[ids]`, which gives the items with their own types, and `query`, which finds items by metadata and tags and shows the tags written just before. `test_source_updates.jl`: actual directory-file edits, removal/recreation, recovery from reader/processor failures, and two files that give the same id, which both show the conflict. `test_views.jl`: views that follow a selection, a link or a computation, with their subscriptions, reads and writes; the files of the project and the code view; the labels of views, also a label that reads the workspace; the work by type and the errors; the views and their values after a reopen. `test_tree.jl`: the lines, counts and selection of the tree, the groups that its state `groupby` chooses, the same items after a reopen, source items that come late, the inbox, the failed reads and the place of an item. `test_memberships.jl`: groups whose members come from reads on both sides, values with one id that conflict, a mark without members, the process of a group with its members, and a reopen without calls. `test_values.jl`: scans of a part of a data frame, a 3-D array, a text, a struct with an array field, an image-like matrix, a dictionary and a function, alone and as the data of items; the time of a scan of a part of a huge value. |
| `Plots` | `test_declaration.jl`, `test_fitting.jl`, `test_legend.jl`: ordinary plot declarations, plotted values, grouped fits and legend content. `test_secondary_axis.jl`: second y axes, their scales and the settings they share with the first. `test_registered_plot.jl`: a plot of `register_plot!` drawn with the data and the metadata of its items. `test_plot_editor.jl`: a new plot in a plot window, built with commands of the plot editor, which lists the paths of the items and writes each edit to the file of the plot; a change of that file draws the plot again, and the view draws it again after the workspace opens again; a closed workspace takes the plots of its files out of memory. |
| `Profiling` | `test_timings.jl`: concurrent instrumentation, snapshots and lifecycle. |

`Core test_revise.jl` checks a saved process-helper edit through `register_item!`: the processed
data and analysis metadata update without a REPL command or an explicit call to Revise.

### Coverage gaps

- TODO: exercise cancellation of requests and changes during processing through supported workspace
  operations. Exact scheduler queues and job counts are not application contracts.
- TODO: test recovery from a missing stored payload when public storage/workspace operations can
  reproduce it. Core tests do not reach into a store to delete one value.
- TODO: cover live recipe registration changes in an application workflow. A different list of
  tracked functions alone does not establish that results update.
- TODO: measure memory-limit spilling with a workload that checks recovered values. The old stress
  case allocated 150 MiB but only established that two payloads were nonempty.

## Tests on GitHub

On every push, the workflow `.github/workflows/test.yml` runs the package tests and the engine
benchmark on GitHub's Linux machines, in parallel jobs. One job precompiles the bench environment,
then each test file of DataBrowserCore, each other package and the benchmark runs in a job of its
own, with the compiled code of that first job. The run takes as long as its slowest job. The
benchmark saves the `status.txt` of each commit on the branch `benchmarks`, in a folder named
after the commit. The workflow file explains how the jobs share compiled code.

## Faster runs with a sysimage

A *sysimage* is a file that Julia loads as it starts, here with the third-party packages of the
bench environment, such as Makie and DuckDB, already loaded. With it, `using DataBrowser` takes
about 1.3 s instead of 10 s, and the packages of this repository precompile in about 65 s instead
of 100 s, because their precompilation no longer loads Makie in each of their processes. Build it
on macOS, which takes about 8 minutes and up to 6 GB of memory:

```sh
julia scripts/sysimage.jl
```

When `bench/depot/sys.dylib` exists, the runner starts every process with it: package tests,
precompilation and the benchmark. Users run Julia without the image.

The image keeps the versions of the packages it was built with. So when `Manifest.toml`
changes, the runner stops and asks to build the image again.

## What runs again

The runner stores successful input fingerprints in ignored `bench/results/checks.toml`. A package
fingerprint includes its source, tests, fixtures, test-target dependencies, resolved dependency
closure, available extension triggers and local dependency source contents and assets. The umbrella's
precompile fixtures also participate. Julia version, CPU, thread count, project preferences and the execution command
also participate. Runner edits that leave the command unchanged do not invalidate package tests.
Changing a dependency's tests alone does not invalidate its consumers. Failed runs are not recorded.
An unchanged suite is reported as a reused result, not as a newly executed test. `--force` reruns
selected tests and benchmarks; it only forces clean compilation with the `precompile` selector.

Clean compilation runs when package code or its resolved dependencies change. The runner removes
the compiled code of the DataBrowser packages from its dedicated depot and precompiles the benchmark
environment, including its available extensions. It then loads DataBrowser with automatic package
precompilation forbidden: a missing cache fails this check. Dependencies such as Makie keep their
compiled code between runs: recompiling them took about 220 s in each full verification. When a
resolved dependency changes, Julia recompiles it during that run. Installed package sources and binary
artifacts are shared, and Julia's bundled resources remain available. Subsequent tests and
benchmarks use the compiled cache. Test-only and documentation edits do not trigger clean
compilation.

All runner workloads use `bench/results/depot`; Julia builds missing compiled caches there normally.
Package/file tests and benchmark-only runs never request clean compilation. Use those while editing. Run full
verification once when the change is ready. The full command reuses successful unaffected workloads.

## Measurements

`bench/status.txt` is the record of the measurements: each run of the engine benchmark writes its
section of the file when it ends, also when a check fails. It shows the limit of each measurement
that has one, and marks the measurements above their limit as `FAILED`. Package test runs record
their results in ignored `bench/results/checks.toml` only. The file identifies measurement dates and
input fingerprints. Each change that affects performance commits the file from a benchmark run on
that change, so `git log -p bench/status.txt` shows the effect of each change. Compare timings on the
same machine, Julia version, thread count and workload. Each run also writes `bench/timeline.toml`,
the *timeline* of the run: when each of its workloads started and stopped. It is committed with
`bench/status.txt`.

To see those runs, open `bench/results/timeline.html`, which each run of the engine benchmark
rebuilds; `julia bench/timeline.jl` rebuilds it alone, in about 5 s. The page
lists the commits of all local branches with their runs. It compares each measurement of one run, the
*head*, with another run, the *base*, next to a chart of its last 20 runs. At first the head is the
newest run and the base the run before it: click a run to make it the base, and click it again to
make it the head. A change is marked as worse or better only when it is larger than three times the
usual spread of those runs. The page also shows the timeline of the head run, if it has one.

The engine workload uses prepared type-API values: 200 items × 10,000 rows × four Float64 columns.
Throughput uses logical uncompressed payload bytes. `reopen_ms` is the time to open the workspace
of these 200 items again from its cache, until it is idle. User callbacks return prepared values; no
numerical analysis or parsing is profiled. Measurements are medians of three runs after one warmup;
`MB_BENCH_REPEATS` controls repetitions.

The name of each measurement starts with its workload. In the three workloads that scan a source,
the name says how long each `process` call takes: `process0`, `process100us` and `process100ms`.
Each scan is timed from the opening of the workspace until it is idle.

A scaling sweep checks that the time to open a workspace grows in proportion to its number of
items. It opens workspaces of 2,500, 10,000 and 40,000 items of one row each, each in a new cache,
with a project whose items are `eager`, so that each item is read and processed; `read` and `process`
only return prepared values, so the sweep measures the overhead of the workspace. The sweep runs
twice: once with the items kept in the default `MemoryCache`, and once in a `DuckDBStore` file,
with the same limits. The name of each measurement of the sweep ends with its store, as in
`process0_us_per_item_memory` and `process0_us_per_item_duckdb`. `process0_us_per_item` is the time
per item of the first opening at 40,000 items. `close_s` is the time in seconds to close that idle
workspace, which saves the index and writes the `DuckDBStore` file; it fails above 5 s, whatever the
number of items. `reopen_us_per_item` is the time per item to open the workspace again from that
index until it is idle. `process0_bytes_per_item` and `reopen_bytes_per_item` are the bytes that all
threads allocate per item in the same two openings. The measurements of the reopen have no limit
here: the large reopen below has its own.

The overhead of the first opening has a budget: a fixed cost per item of about 3 µs and 2,000
bytes, whatever the project's code and the size of its results. The benchmark fails when its bytes
per item exceed 2,000; allocations do not depend on the machine. Time is noisy, so it fails
only above twice the budget, 6 µs per item. `process0_exponent` and `reopen_exponent` are the slopes
of log(time) against log(number of items) over the three sizes: 1 means the time is proportional to
the number of items, 2 means it is proportional to its square. Fixed costs weigh more at small
sizes, so exponents below 1 are common. The workload fails when `process0_exponent` is above 1.3.
This limit leaves room for timing noise and for n log n growth, about 1.1 at these sizes.

A reopen must take the same time whatever the number of items. So the benchmark also opens a large
workspace once: 1 million items of one row in a `DuckDBStore`, with a tree that selects two of them.
`reopen_scan_s` is the time of its first opening, which builds it. Then it opens it again:

- `reopen_open_s`: until `open_workspace` returns and lists every item. It fails above 1 s.
- `reopen_usable_s`: until a simulated client gets what DataBrowserLive asks for when it opens
  `examples/planets.jl`: the layout, the views and the status, a page of the tree with its states,
  the tables of group kinds, tags and metadata, the failed items, the inbox, the data of the two
  selected items, and the metadata of 12 others. It fails above 2 s.
- `reopen_idle_s`: until every computation is confirmed current, without a limit.

TODO: 10 million items, once the scan that builds the workspace is cheap enough.

The budget holds whatever time the project's code takes. In the other two scans, `process` works for
some time on each item, allocating as real code does. Each scan runs once in the workspace and once
in a plain `Threads.@threads` loop of the same calls, and each has 2 s of work for one thread:

- `process100us`: 20,000 items of 0.1 ms. `process100us_us_per_item` is the time per item beyond the
  loop; it fails above 6 µs, as `process0_us_per_item` does. Work that the workspace does on the
  threads of the workers, such as waiting for the disk, shows here and not in the scaling sweep,
  whose calls take no time.
- `process100ms`: 20 items of 100 ms. `process100ms_ratio` is the time of the scan divided by the
  time of the loop: 1 when the workspace keeps every worker thread as busy as the loop does. It
  fails above 1.2.

These two scans run with the threads of the benchmark, and again in a new Julia process with 4
threads, and with 1 thread, where only `process100ms` runs. The name of each measurement ends with
its number of threads, as in `process100ms_ratio_4t`.

Two measurements show memory, and count also what the system compressed or moved to the disk.
`process0_memory_bytes_per_item` is what each item adds to the memory of the process in the first
opening of 200,000 items of one row, in a new Julia process; it includes memory that Julia freed and
the system has not taken back yet. `peak_memory_mib` is the most memory that the process of the
benchmark uses in the whole run, mainly during the first opening of the 1 million items.

Two measurements count compiling. Once precompilation is over, opening a project should run
compiled code only. `bench/startup.jl` opens, in a new Julia process, a project of
`register_item!` with collections, and answers one message of each kind that DataBrowserLive
sends, as the precompile workload of DataBrowser does, with the same callbacks under other names.
`open_compile_s` is the compile time of that process from the end of its `using` lines, and
`reopen_compile_s` the same for a second process that opens the same workspace again: both count
the code that compiles again for each project.

`benchmark_s` is the time of the whole benchmark, from the start of its Julia process until that
process ends, including the processes that it starts for other numbers of threads and for
`bench/startup.jl`.

## A whole session

The session benchmark measures what a person waits for, from the start of Julia until the reply
that a window shows: opening a project for the first time, opening it again in a new Julia process,
opening items and plots, scrolling, sorting and filtering the tree, a change of the source, and an
edit of the code. Run it to find where the time goes; the full verification does not run it.

```sh
# A generated project: 100,000 measurements, 4 worker threads.
julia --project=bench bench/session/run.jl 100000 4

# A real project, in its own folder: the script that opens it.
julia --project=bench bench/session/run.jl 0 auto path/to/browser.jl
```

`run.jl` takes the place of DataBrowserLive: it starts the Julia process of the project
(`bench/session/host.jl`), connects to its socket and sends the messages that the windows send. It
prints each time as it measures it, and writes `results.json` and a profile of each part of the
session to `bench/results/session-<items>-<threads>t/`.

A real project runs in place. The session writes to its catalog, its stores and its
`databrowser.toml`, so keep a copy of that file to put the views back. The steps for a real project
name the items, metadata and functions of one project: change them at the top of `browse`, in
`choose!` and in the last lines of `run.jl` for another one.

Three environment variables help to find the cause of a result, each with results in a folder of its
own: `SESSION_TREE_MIB=4096` gives the tables behind the tree another memory limit,
`SESSION_WATCH_TREE=0` opens the project without reading the tree, and `SESSION_TRACE=1` writes what
Julia compiles to `<session>.trace`.
