# Tests and performance

Run commands from the repository root. The repository is a Julia *workspace*, a set of projects
that share one environment: the root `Project.toml` lists the packages under `lib/` and `bench`. Pkg gives each
package test process only that package's dependencies and the test dependencies that its
`Project.toml` lists under `[extras]`. Before the first run, set up the checkout as
[the development setup](../docs/development.md) shows.

## Design constraints

- Each package owns its tests and fixtures, using only its dependencies and its test dependencies.
- Tests check public behavior and fundamental invariants. Missing interfaces belong in concise TODOs,
  not test-only workarounds. On the other hand, benchmarks may read internal counters for measurements.
- Exercise user operations and check returned values or saved files. Do not construct scheduler jobs
  or force reloads to make a test pass.
- Measure package overhead with fixed inputs and minimal user callbacks. Include throughput,
  latency and memory. Faster execution must not fail a test.
- Test failures do not prevent Git commits.
- A test that waits for the workspace calls `wait_workspace_idle!` and then checks once. When the
  workspace cannot become idle, because a source has not reported every source item or project code
  is held, the test waits for an event: a new revision of an address it subscribes to, or a
  condition that the test's own project code notifies. A test never checks again and again until a
  time limit passes. A bounded wait is kept only where the test checks that something does not block.
- Engine tests report changes of files with the test source of `lib/DataBrowserCore/test/scanned_folder.jl`,
  which hands them to the workspace when the test asks. Only the tests of `DirectorySource` wait for
  the file watcher of the operating system.
- Tests pass with any number of threads, also Julia's default of one thread for project code.

Callback failures log a concise stacktrace at error level. Set
`ENV["JULIA_DEBUG"] = "DataBrowserAPI"` to also log the full errors, with every frame.

## Which tests to run

A change needs the tests of the package it changes, and of each package that loads that package.
For example, a change in `lib/DataBrowserCache` needs the tests of DataBrowserCache,
DataBrowserCore, DataBrowserPlots, DataBrowserRecipes and DataBrowserWidgets. `scripts/tests_to_run.jl` lists
them, with the other tests whose code has changed since a commit:

```sh
julia scripts/tests_to_run.jl main
```

Each package tests the standard way:

```sh
julia --project=lib/DataBrowserCore --threads=auto -e 'using Pkg; Pkg.test()'
```

The tests are *test items* of [ReTestItems](https://github.com/JuliaTesting/ReTestItems.jl): each
file named `*_tests.jl` holds one `@testsetup` module with the projects and functions that its tests
share, and one `@testitem` for each test, which runs in a module of its own. The tests of
DataBrowserCore take most of the time.

## Running tests again while editing

A Julia session that stays open runs a test file again in seconds, because it compiles the packages
only once, and Revise loads each edit of their code. In the julia-mcp server, start the session in
the test folder of the package, so that it has the packages of the tests, then run the file:

```julia
# julia_eval with env_path = "lib/DataBrowserCore/test"
using ReTestItems, DataBrowserCore
ReTestItems.runtests("lib/DataBrowserCore/test/tree_tests.jl")
```

Run the same line again after each edit. To run one test, give its name:
`ReTestItems.runtests("lib/DataBrowserCore/test/tree_tests.jl"; name="the tree shows the same items after a reopen")`.

| Package | Test files and behavior |
| --- | --- |
| `Annotations` | `annotations_tests.jl`: tag/note files, persistence and inheritance. |
| `Sources` | `directory_tests.jl`: discovery, exclusions, recursion and change fingerprints. |
| `Recipes` | `recipes_tests.jl`: registration as methods of `read` and `process`, CSV loading, and collection callbacks that give the items of a workspace new data and metadata; a registered command, which runs on a view, and its replacement. |
| `Cache` | `native_storage_tests.jl`: the store in memory, which saves an item under its type and key, the order in which it drops values, and the DuckDB store, which keeps tables and other values after closing, and saves later what it could not write. |
| `Core` | `computations_tests.jl`: input traversal, native-value evaluation, per-item storage policy, computation caching, complete native fields, strict store types, a store that refuses a result until the next opening, copied cache results and uncached materialization across reopening, and execution information for successful and failed calls, pipeline calls reused as computation inputs, and a store that saves slowly, which holds back the reads. `workspace_tests.jl`: reconstruction, reopening, code changes, an edited or failing `label` method, metadata of two types under one name, failure recovery, a value whose source item neither its store nor its source can give again, a source replaced, removed or added again between two sessions, tags and status during on-demand processing, and a failed write of `catalog.duckdb`, after which the workspace writes the labels and metadata later, and holds background work back while they fill their memory, or reads the item again in the next session. `groups_tests.jl`: groups read from source items with members, the group of the source, group and member `process` results that follow file changes, a failing member and its repair, a file that gives one id twice, two calls that give versions of one item at one depth, one read that gives the data of all the items of a group, a group process that takes the results of its member processes, reopening without running, and a code change that makes group results stale. `cache_tests.jl`: data without a store, which stays in the cache until the `process` that takes it ran or the view that shows it closed; and the setting `cache_memory_limit` of the project config, which the cache follows at once and `databrowser.toml` keeps. It also checks that a script does not wait for background calls, and that dropped data is made again once for several scripts. `commands_tests.jl`: the commands of a project, listed and run by name, a command that comes while a client listens, and the keys of a client after a reopen. `saving_tests.jl`: a project that saves nothing leaves its folder as it is and starts from what is there, the setting `save` changes while the workspace is open, and a write of the catalog fails, after which the workspace saves the changes later, or closes, and a write of `databrowser.toml` fails, after which the workspace writes it later. `addresses_tests.jl`: `workspace[address]` and the dictionaries such as `workspace.views`, which read, assign and delete the same values, also for an id with a `/`, and unknown addresses, which throw. `selection_tests.jl`: `workspace.items[ids]`, which gives the items with their own types, and `query`, which finds items by metadata and tags and shows the tags written just before. `source_updates_tests.jl`: actual directory-file edits, removal/recreation, recovery from reader/processor failures, two files that give the same id, which both show the conflict, and the reason that a client reads when a source, `tags.txt` or the engine failed. `views_tests.jl`: views that follow a selection, a link or a computation, with their subscriptions, reads and writes; the files of the project and the code view; the labels of views, also a label that reads the workspace; the work by type and the errors; the views and their values, and the settings of each client, after a reopen. `tree_tests.jl`: the lines, counts and selection of the tree, the groups that its state `groupby` chooses, the same items after a reopen, source items that come late, the inbox, the failed reads and the place of an item. `memberships_tests.jl`: groups whose members come from reads on both sides, values with one id that conflict, a mark without members, the process of a group with its members, and a reopen without calls. `values_tests.jl`: scans of a part of a data frame, a 3-D array, a text, a struct with an array field, an image-like matrix, a dictionary and a function, alone and as the data of items; the time of a scan of a part of a huge value. |
| `Plots` | `declaration_tests.jl`, `fitting_tests.jl`, `legend_tests.jl`: ordinary plot declarations, plotted values, grouped fits and legend content. `secondary_axis_tests.jl`: second y axes, each with settings of its own, and several columns on one axis. `registered_plot_tests.jl`: a plot of `register_plot!` drawn with the data and the metadata of its items, and the message of a view that has no figure. `plot_editor_tests.jl`: a new plot in a plot window, built with commands of the plot editor, which lists the paths of the items and writes each edit to the file of the plot; a change of that file draws the plot again, and the view draws it again after the workspace opens again; a closed workspace takes the plots of its files out of memory. |
| `DataBrowser` | `runtime_interface_tests.jl`: the tables that a client reads, written as Arrow streams: their types, the cells written as JSON, the error for text that is not valid UTF-8, and one buffer for several tables; a read that waits, while the client gets the answers to its later messages; a command of the project that waits, in the same way. |
| `Profiling` | `timings_tests.jl`: concurrent instrumentation, snapshots and lifecycle. |

`Core revise_tests.jl` checks a saved process-helper edit through `register_item!`: the processed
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

A pull request merges only when its check `all tests` passes. On every push, the workflow
`.github/workflows/test.yml` runs each test that has not passed yet with the same code, on any branch, and `all tests` fails if one of
them fails. For example:

| You push | What runs |
|:---|:---|
| a change of `test/README.md` | no test |
| a change in `lib/DataBrowserPlots` | the tests of DataBrowserPlots, of the packages that load it, of DBLive in Chromium and of the REPLs, and the benchmark |
| a change of `test/README.md` after a failed test | the failed test |
| a branch on top of another pull request, or a rebased branch | the tests whose code has not passed yet on any branch |
| `main` into a branch, after the pull request below it was merged | no test, if the branch had the same code before |

Each package has a job of its own, and so does the engine benchmark. The run takes as long as its slowest job. The
benchmark saves its results as git notes and publishes the page of every run, as the section
below explains.

The job `DBLive in Chromium` runs the checks of DataBrowserLive's web client,
which `npm --prefix lib/DataBrowserLive/web test` also runs on your computer. They open it in
Chromium and use it with the mouse and the keyboard. GitHub's machines have no GPU, so Chromium draws
the plots on the processor. Drawing speed, and faults of a real GPU or of WebKit, the browser engine
of the window on macOS and Linux, need a check on a computer.

The jobs under `DBLive /`, in `.github/workflows/databrowserlive.yml`, run on macOS, Linux and Windows. They
test the windows, the terminals, and the compiled program with the REPLs. The test of the REPLs, `test/repls/runtests.jl`, starts
Julia in a terminal, shares that REPL with the desktop app, and types into both. The top of the file
says how to run it on your computer.

### Merging

If auto-merge is on for several pull requests, they merge one at a time. GitHub merges a branch only if it has the
newest `main`, so after each merge the workflow `.github/workflows/update_pull_requests.yml` merges `main` into the
branch of the next one. Of its tests, only those run again whose code both the branch and `main` changed.

## Measurements

The engine benchmark runs in a Julia process of its own, which starts the processes that it
measures:

```sh
julia --project=bench --threads=auto bench/run.jl
```

Each run writes two files, also when a check fails. `bench/status.txt` holds the measurements, with
the commit and the date of the run, the limit of each measurement that has one, and the mark
`FAILED` on each measurement above its limit. `bench/timeline.toml` holds the *timeline* of the run:
when each of its workloads started and stopped.

On GitHub, the workflow benchmarks each push that changes code and saves both files as git notes on the commit it
measured: notes that git keeps beside the commit without changing it, under
`refs/notes/benchmarks` and `refs/notes/timelines`. `git fetch origin 'refs/notes/*:refs/notes/*'`
brings them, and `git notes --ref=benchmarks show <commit>` prints the `status.txt` of a commit.
Compare timings of the same machine, Julia version, thread count and workload.

The page of every run is at https://digiefel.github.io/DataBrowser/: the workflow builds it with
`bench/timeline.jl` after each benchmark. Locally, each run of the engine benchmark builds
`bench/results/timeline.html`; `julia bench/timeline.jl` builds it alone, in about 5 s. The page
lists the commits of all branches with their runs. It compares each measurement of one run, the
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

The overhead of the first opening has a budget: a fixed cost per item of about 40 µs and 30,000
bytes, whatever the project's code and the size of its results. The benchmark fails when its bytes
per item exceed 30,000; allocations do not depend on the machine. Time is noisy, so it fails
only above twice the budget, 80 µs per item. `process0_exponent` and `reopen_exponent` are the slopes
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
  selected items, and the metadata of 12 others. It fails above 3 s.
- `reopen_idle_s`: until every computation is confirmed current, without a limit.

TODO: 10 million items, once the scan that builds the workspace is cheap enough.

The budget holds whatever time the project's code takes. In the other two scans, `process` works for
some time on each item, allocating as real code does. Each scan runs once in the workspace and once
in a plain `Threads.@threads` loop of the same calls:

- `process100us`: 20,000 items of 0.1 ms, 2 s of work for one thread. `process100us_us_per_item` is the time per item beyond the
  loop; it fails above 80 µs, as `process0_us_per_item` does. Work that the workspace does on the
  threads of the workers, such as waiting for the disk, shows here and not in the scaling sweep,
  whose calls take no time.
- `process100ms`: 25 items of 100 ms, 2.5 s of work for one thread. `process100ms_ratio` is the time of the scan divided by the
  time of the loop. What a person asks for runs on the interactive thread, so the workspace runs as
  many calls at a time as the loop. The measurement fails above 1.2.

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

### How well agents use DataBrowser

`bench/agents/stories.jl` lets an agent make a tool that a user asks for, such as a drawing of a device with its electric
field. The benchmark then uses that tool with the mouse and from Julia, and compares its results with known answers. A
person judges the 3D sketch tool. Run it after a change of the guide for agents, of the skill or of the answers that
agents get. It uses the account of the agent, so it does not run on GitHub. The folder `bench/agents/gallery` keeps the
tools that agents made, and `bench/agents/open.jl` opens one of them.

## A whole session

The session benchmark measures what a person waits for, from the start of Julia until the reply
that a window shows: opening a project for the first time, opening it again in a new Julia process,
opening items and plots, scrolling, sorting and filtering the tree, a change of the source, and an
edit of the code. Run it to find where the time goes; the workflow on GitHub does not run it.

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

The opening benchmark shows what holds up the interface while a project opens. It reads the status
20 times a second on a connection of its own, follows the views with the status window open, and
clicks an item of the tree each second:

```sh
# A generated project of 20,000 items, 3 threads for the project and 1 for the interface, 60 s at most.
node bench/opening/probe.mjs 20000 3,1 60 bench/results/opening
# How long each window waited, and what the thread of the interface did during the long waits.
julia --project=bench bench/opening/analyze.jl bench/results/opening
```

For a real project, give the path of its script in place of the number of items. The benchmark
writes to the catalog and the stores of that project, as a session does.
