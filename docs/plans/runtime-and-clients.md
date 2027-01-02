# Runtime and clients

[Architecture](../ARCHITECTURE.md) describes today's workspace, where `DataBrowserCore` runs the
work of both DBCore and the Julia host in one process, and the [vision](../vision.md) (§8 and §14)
defines the target pieces, their roles, and the kinds of clients. The messages between DBCore and a
host, the path from a saved edit to redrawing, and process boundaries remain open.
[Views](../views.md) and [the runtime interface](../runtime-interface.md) describe the views and
the protocol between a client and the host that are built, and the
[embeddable visualization plan](DataBrowser%20embeddable%20visualization%20plan.md) describes
their direction.

## The provider protocol

The *provider protocol* is the set of messages exchanged between DBCore and a host, and it stays the
same regardless of the host's language. Types cross as names: DBCore never interprets a type name,
asking the host whatever it needs to know about a type instead.

Providers come in two kinds. A *function* is repeatable, and a revision identifies its result:
`read`, `process`, and a function passed to `evaluate`.
A *service* has a lifetime and holds state: a source or a store.

The message names and fields below are proposals:

| Message | Direction | What it carries |
| --- | --- | --- |
| `run` | DBCore → host | the function, its inputs by revision, the target revision for the result, and priority |
| `result` | host → DBCore | the revision; the value's id, label, type, metadata, members, and call duration; or an error (the value itself stays in the host) |
| `cancel` | DBCore → host | a call whose result is no longer wanted |
| `code changed` | host → DBCore | each function and its argument types whose code revision changed, the new code revision, updated answers to the code questions below, and warnings about untrackable code |
| `source changed` | host → DBCore | source items that arrived, changed, or disappeared |
| questions about code | DBCore → host | which functions accept a type, a function's code revision for given argument types, inferred return types when available, and subtype checks |
| store requests | DBCore → host | write, read, or remove the result for a revision; DBCore decides when, and the host executes it through `storage(project, T, folder)` |
| `value` | client → DBCore → host, and back | a value, a slice of it, or one of its representations |

DBCore starts each host and can terminate and restart it from outside. Terminating a host is how
the workspace survives a call that never returns, and also stops a call whose result is no longer
wanted when the host cannot interrupt it internally. A host that ignores `cancel` still works with
DBCore, because DBCore drops stale results in any case.

A host reports its startup as a change from nothing: its first `code changed` lists every function,
and its first `source changed` lists every source item. A host restarted by DBCore takes the same
path, so the protocol needs no separate project-loading message.

### What a host does

Any host implements the left column, which suffices for DBCore to run a project; the right column
lists optional capabilities where the language allows them.

| A host must | A host may add |
| --- | --- |
| Load providers, run calls, and report each value's id, label, metadata, members, and type (or error) | Infer return types before running, so an entire call chain is known ahead of time |
| Report which functions accept a given type | Persistent stores across sessions (otherwise results stay in memory) |
| Compute a code revision per function and report code changes | Custom sources beyond the built-in ones |
| Send a value or one of its representations to a client | Figure descriptions, local values inside computations, and answers to a code editor about the code |

## From a save to the redraw

The end-to-end target is measured on one scenario: the user edits a `process` method in any editor
and saves, while a client window displays a view `v` whose input item `a` comes from that
method.

```mermaid
sequenceDiagram
    participant E as your editor
    participant H as the Julia host
    participant D as DBCore
    participant C as a client
    E->>H: saves the file
    Note over H: loads the edit with Revise,<br/>new code revision of process
    H->>D: code changed: process
    Note over D: marks stale: process on a,<br/>the value of v
    D-->>C: changed: a is working
    Note over C: keeps the old picture
    D->>H: run process on a, first
    Note over H: runs process
    H-->>D: result of process on a
    D->>H: compute the value of v
    Note over H: computes the value
    H-->>D: result for v
    D-->>C: changed: a and v
    C->>D: value of v
    D->>H: value of v
    H-->>D: a picture of v
    D-->>C: a picture of v
    Note over C: redraws
```

1. **Save.** The editor writes the file, and the host watches loaded source files, so any editor
   works without DataBrowser messages.
2. **Load in Revise.** The host loads the edit with Revise and recomputes the code revision of each
   function reached by the edit.
3. **`code changed`.** The host sends DBCore the functions whose code revision changed.
4. **Mark stale.** DBCore marks the `process` call on `a` stale along with every downstream call
   reading its result, here the value of `v`, and sends `cancel` for stale calls currently running.
5. **First `changed`.** DBCore notifies each client displaying `a` or `v` that they are working,
   carrying the generation and the changed ids among those the client shows. The client keeps its old
   picture on screen and marks it as updating.
6. **`run`.** DBCore asks the host to run `process` on `a` ahead of calls no client displays.
7. **`result`.** The host runs `process`, retains the value, writes a copy to its store under the
   revision, and reports back to DBCore. If the value is `isequal` to the previous one, the host
   reports that too; the result keeps its earlier revision and downstream calls turn current without
   running.
8. **The view.** DBCore asks the host to compute the value of `v`, whose input now carries a new
   revision.
9. **Second `changed`.** DBCore updates the items and notifies the client that `a` and `v` changed.
10. **`value`.** The client requests `v` in a drawable form, the host returns it, and the client
    redraws.

From saving the file to marking the screen, the target path pays only for detecting the changed file,
loading the edit in Revise, recomputing affected code revisions, and publishing once; the rest is
the project's own execution time. Three steps remain open:

- **Detecting saves.** Today a task polls 50 times a second, consuming CPU while the workspace is
  idle. Waiting on `Revise.revision_event` (signaled when a watched file changes) would cost nothing
  when idle, except that each notification wakes only one waiting task, so a second listener would
  steal every other save.
- **Loading the first edit.** Revise takes several seconds on the first edit to a file. The host
  could pay that cost in the background at project startup, though whether Revise permits this has
  not been checked.
- **Recomputing code revisions.** Today every tracked function is hashed again on every save; in the
  target, the host hashes only functions reachable from the edited method.

### A call that becomes stale while it runs

In the target design, a save never increases concurrency beyond a host's fixed worker limit, and a
stale running call still occupies its worker slot until it ends. A new call with the same function
and inputs starts only after the stale call finishes, preventing two runs from racing on the same
output file. Unstarted calls run once with the latest code, as today, so a save wastes at most the
calls currently executing. DBCore also marks calls stale on every save rather than pausing for a
follow-up edit, because waiting would delay every save.

A stale call stops early in two ways. First, the host interrupts it when it next enters host code,
such as when a group `process` reads a member's value through the host. Second, for a stale call
that never calls back into the host, DBCore lets it run for as long as a fresh host takes to start
and load project code, then terminates and replaces the host. By the classic *ski rental* bound
(renting until total rent equals purchase price), total wasted time is at most twice what an oracle
knowing the call's duration would lose. Host startup latency has not yet been measured.

Both rules stem from Julia's runtime limits. Julia 1.13 offers no safe way to kill an arbitrary
running task (its manual warns against calling `schedule` on a started task). Even the cancellation
feature designed for Julia 1.14 interrupts tasks only at yield points or explicit cancellation
checks, so tight compute loops still run to completion (per [this blog
description](https://viralinstruction.com/posts/cancellation/); Julia's source has not been checked).

### The other cases of a save

- **Syntax errors.** When a file fails to parse, Revise keeps the last valid methods. In the target,
  the host reports the parse error via `code changed`, clients display it, and the workspace keeps
  running with the prior code.
- **Multi-step editor saves.** Because the workspace loads each intermediate write, an editor that
  briefly writes an empty file causes a `process` call to fail before the final write succeeds.
- **Added or removed methods.** When the host reports changed answers about which functions accept a
  type, DBCore adds or removes the affected calls.
- **Non-terminating calls.** Other host threads continue while one call hangs. When the user or a
  timeout stops the host, DBCore starts a fresh one; persistent stores recover their results,
  `MemoryCache` results rerun, and clients keep drawing uninterrupted in separate processes.
- **Undoing an edit.** When a code revision reverts to an earlier value whose result already left its
  store, the call reruns; a store that retained earlier revisions would answer immediately.
- **Code invisible to Revise.** Revise does not track type aliases or `const` bindings used inside
  type definitions, edited macros or generated functions do not update already-expanded callers, and
  already-running tasks keep the old code. The host reports detectable cases as warnings in
  `code changed`.

## REPLs and clients without DataBrowserLive

Every client has to work without DataBrowserLive. A client can already follow and show views through the
server that `serve` starts. However, a REPL that a client opens gets its terminal from DataBrowserLive,
and so does not start without it. The code behind this is in the package `DataBrowser`, in three parts
that call each other:

```mermaid
flowchart LR
    repls["<b>REPLs</b><br/>REPLs.jl, SharedREPL.jl,<br/>Completion.jl"]
    server["<b>server</b><br/>RuntimeInterface.jl,<br/>AgentInterface.jl"]
    app["<b>host side of DataBrowserLive</b><br/>Browser.jl, WebClient.jl,<br/>ViewPictures.jl, Pairing.jl"]
    repls -->|"ask for a terminal"| app
    app -->|"open_browser shares the REPL<br/>where Julia started"| repls
    server -->|"starts and stops REPLs"| repls
    repls -->|"evaluate the code of an agent"| server
    server -->|"asks for pictures of views, the files<br/>of the web client, and pairing"| app
    app -->|"open_browser and pairing<br/>start a server"| server
```

The REPLs move into a package of their own, `DataBrowserREPL`, which uses `DataBrowserCore` and neither of
the other two parts. Two of the arrows above have to go for that:

- **Ask for a terminal.** A client gives the REPL its terminal, whichever client it is. The
  [open questions](#open-questions) say what is undecided.
- **Evaluate the code of an agent.** The functions that run this code at the prompt of a REPL move from
  `AgentInterface.jl` into the new package, and the server calls them.

The tests of the REPLs then load neither the plots nor Makie, except the tests in which an agent runs
code, which also need the server.

## Proposals

- **Client-declared visible ids.** A client reports which ids it currently displays, letting DBCore
  prioritize those calls (form owned by [the client API](client-api.md)).
- **WebAssembly components as plugins** for sources, stores, and transforms: language-neutral,
  sandboxed, and loadable by the runtime or clients; Julia's WebAssembly runtime support has not
  been tested yet.
- **Self-contained runtime app:** bundle DBCore and the Julia host as a compiled Julia application
  with prebuilt packages so it starts fast without a user-installed Julia, downloaded on demand by
  the Python package. It must keep the full Julia compiler to load and compile project code; a
  PackageCompiler prototype compiles new code and installs packages
  ([check](../../work/runtime-app-check/README.md)).

## Open questions

- **Where the server and the host side of DataBrowserLive go.** With a package for each, a user can install
  a workspace with its server without downloading DataBrowserLive, and Julia refuses packages that
  depend on each other in a circle. The cost is two more packages to test and release together. Also, the
  server can then no longer call the host side of DataBrowserLive, which has to add its pictures, its web
  client and the pairing to the server instead. If both stay in `DataBrowser`, there is less to move and
  release, but every installation downloads DataBrowserLive, and only reviews keep the two parts separate.
- **How a client gives a REPL its terminal.** In the terminal of each REPL runs a *relay*, a small process
  that passes keys and text between the terminal and Julia. It is part of the program DataBrowserLive, so
  another client needs it from elsewhere, such as a program that comes with `DataBrowserREPL` for each
  operating system. A client could also pass keys and text to Julia without a terminal. That needs no
  relay, but programs such as `vim`, which a user starts from the shell mode of the REPL, need a terminal.
- **A minimal second client.** A small client that shows a table and a REPL would prove that clients work
  without DataBrowserLive, at the cost of one more program to maintain. It could be a program for the
  terminal, or a library in another language, such as Python, which would also test the runtime interface
  outside Julia and TypeScript. To prove it with DataBrowserLive not installed, the host side of
  DataBrowserLive has to be in a package of its own.
- **Where Julia scripts and the REPL run.** Because scripts and the REPL inspect project-defined
  types directly, they need project code loaded: inside the Julia host they receive values by
  reference, whereas in a separate Julia process each value arrives as a copy.
- **Direct vs. proxied value transfer.** Routing values unopened through DBCore is simplest first; a
  direct path could hand clients a ticket for the host (as Arrow Flight does), or map items and
  large buffers read-only or copy-on-write via shared memory on the same machine so reads avoid
  copying and in-place client writes cannot corrupt shared data.
- **Single vs. multiple Julia hosts.** Multiple hosts keep unrelated work running when one is
  killed, at the cost of loading and compiling project code in each; a single host cancels all
  in-flight calls whenever it is stopped for one stale call.
- **How stale calls fail in project code.** Stopping a call at host boundaries could throw an
  exception when reading a member's value, while a cancellation check inside tight loops (like
  `Base.@cancel_check` proposed for Julia 1.14) could stop compute-bound calls; either mechanism
  affects user-authored project methods.
- **Fallback for unsupported views.** When a client lacks a renderer for a view, should it
  show a host-rendered image, or a generic table or text view? Today DataBrowserLive shows the
  name of the kind.
- **Python providers.** Should Python sources, `process` methods, and views run in a dedicated
  Python host or inside the Julia host via PythonCall? Building a separate language host requires
  implementing the full left column of [what a host does](#what-a-host-does).
- **Notebook client.** Should DataBrowser ship a notebook-like client, building blocks for one, or
  both?
- **Cross-process provider throughput.** Per-item calls crossing a process or language boundary need
  performance budgets and batching measurements.
