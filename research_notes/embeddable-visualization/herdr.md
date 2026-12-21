# Herdr and libghostty

**Recommendation: learn from Herdr and let it work beside DataBrowser; do not build terminal views on its sessions.** Herdr is a complete terminal application: it owns the workspaces, tabs and split layout, and it sends its clients a screen that the server has already drawn. DataBrowser's plan gives the layout to the workspace and the drawing to the client, so the two would compete for the same job. Herdr also has no output that only grows: an agent reads the last rendered lines of a screen, and the scrollback has a size limit. Three parts of Herdr are worth copying: a small background process that keeps the terminal processes alive while clients come and go, one schema that produces both the command line and the socket protocol, and the wait commands that let an agent block until output or a state appears. For drawing, the plan needs one correction: the stable library is libghostty-vt, which keeps terminal state and gives cells to the host; the full libghostty with its own renderer is internal to the Ghostty macOS app.

Each claim below is marked: **[source]** read in the source code, **[docs]** read in the project's documentation, **[web]** read on a third-party page and not verified, **[inferred]** my conclusion.

Versions studied:

- Herdr 0.9.5, commit `e8d7d97` (2026-11-20), Apache-2.0, now at <https://github.com/herdrdev/herdr> (the old address redirects). First release 0.1.0 on 2026-03-27. [source: `Cargo.toml`, `CHANGELOG.md`]
- Ghostty `main`, commit `6d24420` (2026-11-21), MIT. Tags `vt-1.0.0` and `vt-1.0.1` exist for libghostty-vt. [source: `git ls-remote`]

## 1. Architecture of Herdr

```
 terminal window          background server (one per session)            child processes
+----------------+  local socket   +-------------------------------+    PTY   +---------+
| herdr client   |<--------------->| panes: PTY + libghostty-vt    |<-------->| shell,  |
| (text UI)      |  drawn frames   | state, layout, agent states   |          | agents  |
+----------------+  keys, mouse    | session.json on disk          |          +---------+
 herdr CLI, agents <-- JSON lines ->|                               |
```

- A *session* is one background server with its own socket and saved state. A *workspace* is a project inside a session, a *tab* is one layout inside a workspace, and a *pane* is one real terminal in a tab. [docs: `concepts.mdx`]
- The server owns each pane's PTY (the operating system's channel to a terminal process) and parses its output with a vendored libghostty-vt, version `1.3.2-HEAD+44f2a44df`, with local patches, built with Zig from `crates/ghostty-vt/build.rs`. [source: `vendor/libghostty-vt.vendor.json`, `vendor/libghostty-vt.patches.md`]
- The client is a text program that runs inside the user's own terminal emulator. The server sends it frames it has drawn: either cells (`CellData`, `PaneSurfaceFrame`) or ready escape bytes (`TerminalFrame { seq, width, height, full, bytes }`). The client sends keys and mouse events as structured values. [source: `src/protocol/wire.rs`]
- Scrollback, the lines that have scrolled off the top of the screen, lives in the server's libghostty-vt state, limited to 10 MB for each pane (`advanced.scrollback_limit_bytes`). [source: `src/config.rs:76`]

What survives, from `session-state.mdx` [docs]:

| Case | Processes | Layout | Screen contents |
| --- | --- | --- | --- |
| Client closes and reattaches | keep running | kept | kept, live |
| Server restarts, or the machine reboots | **lost** | restored from `session.json` | only with `experimental.pane_history = true`, which saves the screen as escape text in `session-history.json` |
| Update with `--handoff` (experimental, Unix) | kept: the old server passes the PTY file descriptors to the new one | kept | kept |

After a restart, a pane comes back as a new shell in its saved directory. Herdr restarts a coding agent with the agent's own resume command, for example `claude --resume <id>`, which the agent reported earlier through `pane.report_agent_session`. No general process is restored. [docs] The handoff passes descriptors with `SCM_RIGHTS`. [source: `src/server/handoff.rs`]

## 2. The API

The JSON API is one JSON object per line over a Unix domain socket (a named pipe on Windows), at `~/.config/herdr/herdr.sock`. [docs: `socket-api.mdx`]

```json
{"id":"req_1","method":"ping","params":{}}
{"id":"req_1","result":{"type":"pong"}}
{"id":"req_split","method":"pane.split","params":{"direction":"right","ratio":0.333,"env":{"HERDR_ROLE":"tests"}}}
{"id":"req_1","error":{"code":"not_found","message":"pane not found"}}
{"id":"sub_1","method":"events.subscribe","params":{"subscriptions":[{"type":"pane.agent_status_changed","pane_id":"w1:p1","agent_status":"blocked"}]}}
```

The same actions from the command line: `herdr pane split w1:p1 --direction right`, `herdr pane run w1:p2 "npm test"`, `herdr pane read w1:p2 --source recent --lines 50`, `herdr agent wait w1:p1 --until done`.

- **Commands.** About 90 methods named `area.verb`, in the areas `server`, `session`, `workspace`, `worktree`, `tab`, `pane`, `layout`, `agent`, `events`, `notification`, `plugin`, `integration`. Objects have short public ids such as `w1`, `w1:t1`, `w1:p1`. [docs]
- **How the two are kept identical.** Each method's parameters are one Rust struct declared with the macro `cli_params!`. Every field carries its JSON shape and its command-line flag, for example `pub lines: Option<u32> => Field::new(None).input(binding::lines())`. The struct is the JSON parameter type, the command-line parser is generated from it, and `herdr api schema --json` prints a JSON Schema generated from the same structs with `schemars`. [source: `src/api/schema/panes.rs:386`, `src/cli/projection.rs`]
- **Reading output.** `pane.read` takes `source` (`visible`, `recent`, `recent-unwrapped`, `detection`), `lines`, and `format` (`text` or `ansi`). It returns text of the last rendered lines of the screen. It has no byte offset and no "everything since my last read". [source: `PaneReadParams`]
- **Sending input.** `pane.send_text`, `pane.send_keys` with key names such as `ctrl+c`, and `pane.send_input`; `pane run` types a command and Enter.
- **Waiting.** `pane.wait_for_output` blocks until a text or regular expression appears; `agent.wait` blocks until an agent reaches a state; `agent.prompt` with `wait` sends the prompt and starts the wait in one request, so no state change is missed between two requests. [docs]
- **Live stream for another program.** `herdr terminal session observe <target>` prints `terminal.frame` lines with base64 escape bytes; `terminal session control` also reads `terminal.input`, `terminal.resize`, `terminal.scroll` and `terminal.mouse` lines. Only one controller owns a terminal at a time. [docs: `cli-reference.mdx`]
- **Stability.** JSON clients must ignore unknown fields; the binary client protocol has a frozen "endpoint generation 1" so that client and server versions may differ. Events are kept in a bounded history: a slow subscriber gets `events_lost` and must read `session.snapshot` again. [docs]

## 3. What "agent-aware" means

- **Status.** Every pane with a known agent is `working`, `blocked` (needs an answer), `done` (finished, not yet looked at), `idle` or `unknown`. Herdr finds the agent's process in the pane and matches the bottom of the screen against rules in a TOML file for each agent, for example a regular expression for the Claude Code spinner in the window title. [source: `src/detect/manifests/claude.toml`] An agent can also report its own state with `pane.report_agent`, which then replaces the screen rules. [docs]
- **Notifications.** A state change to `blocked` or `done` shows a toast and plays a sound; any program can call `notification.show`. [docs]
- **Agents as users.** Each pane process gets `HERDR_ENV=1`, `HERDR_SOCKET_PATH` and `HERDR_PANE_ID`. A skill file of 214 lines (`skills/herdr/SKILL.md`) teaches an agent the commands. [source]
- **Layouts.** `layout.export` returns a tab as a tree of `split` and `pane` nodes; `layout.apply` builds a tab from such a tree, with a directory and a command for each pane. [docs]
- **Plugins.** A plugin is a folder with a manifest `herdr-plugin.toml` that declares actions, event hooks, panes and link handlers, each as a command to run. There is no plugin library: "the entire Herdr CLI is the plugin API". A plugin cannot draw anything except inside a terminal pane. [docs: `plugins.mdx`]

## 4. Could DataBrowser's terminal views sit on Herdr's sessions?

The embedding would be: ship the `herdr` binary, start one named session for each workspace, create one pane for each terminal view, and have the Tauri client run `terminal session control` for each visible terminal, feeding the frames into a local libghostty-vt terminal that the client draws.

What works: processes survive a restart of the Tauri client, an agent gets Herdr's commands and status for free, and the licence (Apache-2.0) allows shipping it. It runs on macOS, Linux and Windows (through ConPTY; plugins on Windows are marked preview). [docs: `windows-beta.mdx`]

What is missing or in the way:

- **The frames are a second-hand screen.** The server has already interpreted the process's output and sends escape bytes that redraw its own screen at its own size. The client would interpret them a second time. Scrollback stays on the server and is reached with `terminal.scroll`, so the client cannot scroll or search its own copy. [inferred from the wire types and the `terminal.scroll` command]
- **No output that only grows.** The plan's `stdout` output, with its length as its revision, needs the raw bytes with an offset. Herdr offers the last N rendered lines and a 10 MB scrollback limit. [source]
- **Two owners of the layout.** A Herdr pane always belongs to a tab with a split layout that Herdr saves and restores. DataBrowser stores windows and layouts in the workspace. The two would have to be kept in step. [inferred]
- **Herdr is a program, with no library crate.** `Cargo.toml` declares only the binary. Reusing its server means running it and following its protocol; the documented stable part is the JSON API, while the `terminal session` stream is a command-line feature of the "same-install" binary protocol. [source, docs]
- **Maturity.** Eight months old, version 0.9.5, 27 releases, pull-request numbers above 6000, and several features marked experimental (handoff, screen history). It moves quickly and has not reached 1.0. [source: `CHANGELOG.md`]
- **It does not keep processes across a reboot either.** No multiplexer can. For principle 6, "terminals included" can mean: the process survives a client restart, and after a reboot the screen contents, the directory and the command return.

Interoperating costs nothing: Herdr can run inside a DataBrowser terminal view, and a DataBrowser terminal can run inside a Herdr pane, because Herdr only needs a terminal to draw in.

## 5. libghostty

- **Two libraries with different status.** `include/ghostty.h` (the full embedding API, with a surface and Ghostty's own GPU renderer) starts with this comment: "The only consumer of this API is the macOS app ... not designed for external use ... External embedders should instead use `libghostty-vt`". Its platform enum has only macOS and iOS, and it draws with Metal into an `NSView`. [source]
- **libghostty-vt is the stable part.** It parses escape sequences and keeps the screen, scrollback, modes, selection and search, and encodes keys and mouse events. "The C ABI is stable from 1.0" (`include/ghostty/vt.h`); 1.0 was reportedly released on 2026-11-06 [web]. It has no dependencies and builds for macOS, Linux, Windows and WebAssembly. Ghostty's README still says "the API signatures are still in flux", which the header contradicts. [source]
- **How it draws: it gives cells to the host.** A *render state* is "a copy of everything you need to draw one frame: the rows, the cells, the cursor, and the colors", with flags for what changed (`vt/render.h`). The host draws glyphs itself. Fonts, text shaping and the GPU code are the host's work. [source]
- **Snapshots.** `vt/snapshot.h` encodes the complete state of a terminal, scrollback included, into bytes and restores it, also page by page so that the screen can be drawn before old history arrives. The byte format has its own version and is outside the ABI promise. This is the piece that makes a terminal's contents persist. Herdr's bindings expose it, though Herdr saves its screen history as escape text. [source]
- **From Rust.** The crate `libghostty-vt` 0.2.2 (<https://github.com/uzaaft/libghostty-rs>, MIT or Apache-2.0) has safe bindings with a `render` and a `key` module; its documentation says the API is not yet stable, and its types must stay on one thread. [web: docs.rs] Herdr instead vendors the C source and writes its own bindings; either way the build needs Zig. [source]
- **Inside a Tauri window.** Two ways exist, and I found no project that does either with Tauri. (a) Draw the cells with wgpu on a native surface beside the webview, as the plan says; the cell renderer (glyph atlas, shaping, cursor, selection) must be written or taken from a project such as gpui-ghostty. (b) Run libghostty-vt as WebAssembly inside the webview and draw on a canvas, as Restty (WebGPU) and ghostty-web do, both with an xterm.js-compatible API. Way (b) also works in the plan's connected web page client. [web, inferred]
- **Projects that embed it** [web: <https://github.com/Uzaaft/awesome-libghostty>]: JetBrains IDEs 2026.3+ (libghostty-vt), Ghostling (the official minimal example, drawn with Raylib), gpui-ghostty and moai-studio (Rust with GPUI), Godotty (Rust), Restty, ghostty-web and vscode-bootty (WebAssembly), cmux and many macOS apps (full libghostty through GhosttyKit), and Zmx, vanish and hauntty, which use libghostty-vt only to keep and restore the state of sessions.

## 6. What "CLI equals socket API" teaches for DataBrowser's agent API

1. **Declare each command once, as data.** One declaration holds the name, the typed parameters and the help text. Keys, the command palette, the command line, the socket and the schema are all generated from it. In Julia, a command can be a function with a typed parameter struct, and a schema can be generated from the struct.
2. **Print the schema from the running program** (`herdr api schema --json`). The schema then always matches the version an agent talks to.
3. **Name commands `object.verb` and give objects short public ids.** Herdr's `w1:p1` is typed by an agent without a lookup. DataBrowser's addresses of views play this part.
4. **Tell a process where it is.** A program started in a terminal view can receive the workspace's socket path and the address of its own view in environment variables, as Herdr sets `HERDR_SOCKET_PATH` and `HERDR_PANE_ID`. An agent in a REPL or terminal view then acts on "my view" with no setup.
5. **Give agents waits.** `pane.wait_for_output` and `agent.wait` run in the server and return when the condition holds. An agent with only read commands has to poll. Combining "act" and "wait" in one request removes the gap between them.
6. **Events tell a client that state changed; a read gets the state.** Herdr states that events cannot be replayed onto a snapshot. DataBrowser's revisions already work this way.
7. **Ship one instruction file with the binary** (`herdr --skill` prints the copy that matches the installed version). The plan's "everything fits in one instruction file" has the same aim.
8. **The count grows.** Herdr started small and has about 90 methods after eight months, most of them for layout. The plan's five verbs will need the same discipline for window commands: `pane.split`, `pane.swap`, `pane.move`, `pane.zoom` and `pane.resize` are five methods that a single "set the layout tree" command (`layout.apply`) also covers.

## Points where this study disagrees with the plan

- "The Rust side embeds libghostty through its C interface" and "the Tauri client draws it with libghostty": the library that can be embedded is libghostty-vt, which draws nothing. The client needs its own cell renderer, in wgpu or in the webview.
- "The workspace stops and restarts in exactly the state it was in, terminals included": a terminal's process survives only while some process keeps its PTY open. The Tauri client cannot be that process if the client may restart, so a separate small process is needed, and after a reboot only contents and commands return.
- "A terminal's stdout is an output that only grows": this holds for the raw bytes, which the process holding the PTY must save itself. The screen state in libghostty-vt has a size limit and is rewritten by full-screen programs, so "new lines" has no meaning for a program such as an editor.
