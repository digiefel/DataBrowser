# RemoteREPL.jl as the base of REPL views

**Recommendation: learn from it; do not build on it.** RemoteREPL.jl is about 1000 lines that send Julia expressions to a running process and show the printed result. It proves that a REPL attached to a live process is cheap to build. However, three properties conflict with the plan. First, every client is a second Julia process. Second, the server evaluates every session on one thread, so a long evaluation stops the other sessions and new connections. Third, output printed with `println`, results shown with `display`, `ans`, the Pkg and shell modes and the Revise step before each evaluation are all missing. A REPL view serves the plan better when it speaks to the host through the runtime interface ("requests, such as evaluating code"), or when the host runs the standard library REPL on a pseudo-terminal that the terminal view shows.

Words used below. "Checked" means I read it in the source or docs at commit `b33cffb` (2026-06-22) of <https://github.com/JuliaWeb/RemoteREPL.jl> (the repository moved from `c42f` to `JuliaWeb`). "Inferred" means I conclude it from that reading without running anything. No downloaded code was run.

## 1. How it works

- **Transport: TCP only.** The server calls `listen(address, port)`, default `localhost:27754` (`src/server.jl`, `serve_repl`). The client calls `connect(host, port)` (`src/client.jl`, `setup_connection!`). For a host other than localhost the client starts `ssh -N -L …` from `OpenSSH_jll` and connects through that tunnel; `aws ssm` and `kubectl port-forward` are the other two tunnels (`src/tunnels.jl`). Checked.
- **Unix sockets are not supported.** Issue [#31](https://github.com/JuliaWeb/RemoteREPL.jl/issues/31) (2022, open) asks for them. `serve_repl(server)` accepts any listening server, but it then calls `getpeername(socket)`, which exists only for TCP sockets, and the client can only open TCP. Checked for the client; inferred for the server failure.
- **Protocol.** The server first writes the text `RemoteREPL`, protocol version `2` and the version number of Julia's `Serialization` format; the client refuses to continue unless all three match. The client then sends a session id (a UUID). After that, each message is a Julia tuple `(name::Symbol, body)` written with `Serialization.serialize`. Requests: `:eval`, `:eval_and_get`, `:help`, `:in_module`, `:repl_completion`, `:display_properties`, `:interrupt`, `:exit`. Checked.
- **What travels.** The client parses the typed text and sends the `Expr`. The server replies with a `String`: the result printed by `show(io, MIME"text/plain"(), result)`, using the client's terminal size and colour setting. Only `@remote`, which sends `:eval_and_get`, returns the serialized value itself. Checked.
- **Errors.** The server catches the exception, prints it with `Base.display_error` into a string and replies `(:error, text)`. The client prints that text. Checked.

## 2. Sessions and modules

- A *session* on the server is a struct with three fields: the open sockets, the display properties and `in_module`, the module in which code is evaluated (`ServerSideSession`, `src/server.jl`). Checked.
- **The module is an existing module, `Main` by default.** RemoteREPL creates no module for a session, so the plan's table entry "each session with its own evaluation module" reads as more than it is: each session has its own *choice* of module. Checked.
- The client changes the module by typing `%module SomeMod`, or by calling `remote_module!`. The server evaluates that expression in `Main` and requires a `Module`. The server-side hook `serve_repl(…; on_client_connect = session -> …)` can set `session.in_module` when a client connects. Checked.
- **Several clients can share a module** in two ways: separate sessions that select the same module, or the same `session_id` passed to `connect_repl`, in which case they share one session struct and a `%module` typed in one client changes the other. Checked (`docs/src/howto.md`, "Use common session").
- **The client must be a Julia process.** Messages are `Serialization` data, and the handshake requires the same `Serialization` version, which in practice means the same Julia version on both sides. A client in another language would have to write Julia's serialized `Expr` format. The shipped launcher `bin/julia-r` starts `julia -O0 --compile=min -i` and loads RemoteREPL and ReplMaker. Checked. The cost for the plan: one more Julia process, with its start time and memory, for each REPL view (inferred; not measured).

## 3. What the REPL keeps and loses

| Feature | State | Source |
|---|---|---|
| Line editing, multi-line input | Kept: the client is a mode of the local Julia REPL, made with ReplMaker | checked |
| Tab completion | Kept: the server calls `REPL.completions` in the session module. The completion test is marked broken since the Julia 1.12 update (issue [#80](https://github.com/JuliaWeb/RemoteREPL.jl/issues/80)) | checked |
| Help mode | Kept as input that starts with `?`; the server prints the docstring | checked |
| Shell and Pkg modes | Lost for the host. `;` and `]` act on the client process | inferred |
| History | Kept on the client, through the local REPL's history | inferred |
| `ans` | Lost: the server never assigns it | checked |
| Soft scope (a `for` loop at the prompt may assign a global) | Lost: the server calls `Base.eval` without the REPL's `softscope` transform | checked |
| `display`, rich values, plots | Lost: the result is text only. The documented way to plot is to copy the data to the client with `@remote` and plot there | checked |
| `println` and task output | Lost: "RemoteREPL doesn't interact with the standard streams" (`docs/src/design.md`). Text goes to the host's own stdout. `print(@remote(stdout), x)` works, but the text arrives when the evaluation ends | checked |
| Logging (`@info`) during an evaluation | Kept, but shown when the evaluation ends, never while it runs (issue [#30](https://github.com/JuliaWeb/RemoteREPL.jl/issues/30), open) | checked |
| Interactive tools that read stdin (Cthulhu) | Lost (issue [#15](https://github.com/JuliaWeb/RemoteREPL.jl/issues/15), open) | checked |
| Ctrl-C | Partly kept: the client sends `:interrupt` and the server schedules an `InterruptException` on the evaluating task. It works only when that task yields; a loop that only computes cannot be stopped. After three tries the client closes the connection | checked |
| Revise | Lost: Revise applies edits through a transform that the standard REPL runs before each input (`REPL.repl_ast_transforms`). RemoteREPL never runs it, so the host must call `Revise.revise()` by other means | checked in Revise 3 and RemoteREPL source |

## 4. Where evaluation runs

- For each connection the server starts three tasks with `@async`: one reads requests, one evaluates, one writes replies (`serve_repl_session`). Evaluation is `Base.eval(session.in_module, expr)` in the second task. Checked.
- `@async` tasks stay on the thread of the task that started them. Therefore every session, and the loop that accepts new connections, run on the one thread that called `serve_repl`. Inferred from Julia's task rules; the docs do not state it.
- Consequences (inferred): an evaluation that computes without yielding stops all other sessions, new connections and anything else on that thread. An evaluation that waits (I/O, `sleep`, `fetch`) blocks only its own session. If the host starts `serve_repl` on the thread that also serves the client API, a heavy evaluation makes the host unresponsive, which the plan forbids.
- Requests of one session wait in a channel of size 1 and run one after another. Checked.

## 5. Security

- No authentication and no encryption: any process that can reach the port can run any code as the host's user. The docstring of `serve_repl` says: "unauthenticated, unecrypted protocol … should not be used on open networks or multi-user machines where other users aren't trusted". Checked.
- The default binding is `Sockets.localhost`. For remote use the docs tell the user to keep that binding and reach it through SSH. On a shared machine, every local user can connect. Checked.
- Reading a request means deserializing data from the socket before any check. Checked.
- TLS (issue [#25](https://github.com/JuliaWeb/RemoteREPL.jl/issues/25)) and local sockets (#31) are open since 2021 and 2022.

## 6. Maturity

- Version 0.3.1 in `Project.toml` and in the General registry; the last tagged release on GitHub is v0.3.0 (2024-08-26). MIT licence. 148 stars. Checked.
- Activity: the last code change is "Support for Julia v1.12" (2025-12-01); since then only CI updates. 23 open issues, among them the wire format (#49), streaming output (#30) and nested modules (#59).
- Julia versions: `julia = "1.5"` in compat; CI runs 1.6, the current release and nightly. I did not run it on Julia 1.13. The client uses REPL internals that are not public API (`REPL.complete_line` with the `hint` keyword, `REPL.beforecursor`, `REPL.completions`, `REPL.helpmode`); the 1.12 update already broke one. Inferred risk for each new Julia version.
- Alternatives. The first is checked in the Julia 1.13 source; the others I report from memory, unchecked:
  - **The standard library REPL, run by the host for each connection.** In Julia 1.13 (`stdlib/REPL/src/REPL.jl`) each `LineEditREPL` has its own `active_module`, and each new `REPLBackend` copies `REPL.repl_ast_transforms`, which holds `softscope` and Revise's step. The host can therefore run a real REPL on a pseudo-terminal or socket; the client needs only a terminal.
  - **The Julia VS Code extension**: the REPL runs inside the user's Julia process in a terminal, and the editor sends "run this code" requests over a named pipe as JSON-RPC. Results go to the editor as inline values and to a plot pane.
  - **Malt.jl** (used by Pluto) starts and controls worker processes; it has no REPL. **DaemonMode.jl** runs scripts in a process that stays alive and returns their text output; it has no interactive REPL. Pluto has no REPL: cells are evaluated in a module that is replaced on each run.
  - I found no "REPL server mode" in the Julia 1.13 REPL source beyond the pieces named above.

## 7. Reading for the plan

Three designs, with what each costs.

1. **A terminal running a RemoteREPL client (the plan today).** Cost to build: near zero. Cost to use: a second Julia process for each REPL view; an open TCP port with no authentication; everything in the "Lost" rows of section 3; the single evaluation thread of section 4. It also conflicts with two points of the plan. Evaluations bypass the runtime interface, so DBCore never sees them as requests. And the state of the REPL lives in a separate process, which makes "everything persists … terminals included" harder.
2. **A terminal showing the standard REPL that the host runs on a pseudo-terminal.** The view is still a terminal view, so the sentence in the plan changes little: "a REPL is a terminal attached to a REPL that the Julia host runs in one module of the workspace". It keeps all REPL modes, `ans`, history, soft scope and Revise, and needs no second Julia. Costs: the host must run each REPL's evaluation on a worker thread and redirect that REPL's output to its own terminal (`stdout` is global in Julia, so output of background tasks needs a rule); rich values still appear as text unless the REPL's display is replaced by one that writes an output in DBCore.
3. **A REPL view that sends evaluation requests through the runtime interface**, as the code view does. The client draws the prompt; the host evaluates on a worker thread, in the requested module, after `Revise.revise()`. The result is a value in DBCore with an address, so a plot or table result is shown by the ordinary views and can be linked. A client written in any language can do it. Costs: line editing, completion, help, history, and Pkg and shell modes must be provided again; completion and help are two more requests, as RemoteREPL shows with `:repl_completion` and `:help`.

Proposal: take design 3 as the target, because it is the same request path as the code view, and use design 2 as the first step, because it gives a complete REPL with little code. RemoteREPL's message list (section 1) is a good checklist of the requests a REPL needs: evaluate, complete, help, set module, set display size, interrupt.

One finding applies to every design: an `InterruptException` scheduled on a task cannot stop code that never yields. The host needs another answer for a hanging evaluation, for example running it where the whole thread or process can be given up.
