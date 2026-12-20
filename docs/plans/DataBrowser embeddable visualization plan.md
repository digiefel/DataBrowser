# DataBrowser: embeddable visualization plan

Nov 15, 2026 · @Davide

## Direction

DataBrowser is a live environment for scientific work that users and their agents extend in code while it runs: data arrives from sources, computations update when data or code change, and views show the results. Its pieces can leave it and stay as live as their destination allows, in web pages, in documents and inside other people's applications.

It is two products with different weights:

1. **The live environment.** DBCore together with the Julia host. The host runs the project's code with the full Julia compiler, so results update as data or code change. It is as heavy as it needs to be, but no more, and that is accepted. Clients connect to it through the client API and stay thin. The CImGui client will be replaced by the desktop client DataBrowserLive, built as a reactive data-centered IDE, taking inspiration from Hazel and code views as more than text buffers.
2. **Exports.** Pieces of the live environment taken out of it, a view, a layout or the whole workspace, keeping as much of it live as its destination allows: connected to a running host, compiled into a WebAssembly kernel that needs no Julia and no server, or frozen.

Views are written once and serve both products.

Instrument control, documents in Typst or LaTeX, the desktop client and terminals are case studies that test this. They are not its limits: the target is any client.

DataBrowser implements storage, catalogs, streaming and querying where it needs them, building on existing packages where they fit. Rerun's datasets, segments, properties and layers are close to the item model and worth learning from. What sets DataBrowser apart is recomputation keyed by data and code, and figures that run outside Julia.

The project has to stay open, modern, and be work worth showing.

## The live environment

The live environment is a tiling window system for scientific work that users and their agents extend in code while it runs: in some sense, a 21st-century, tiling MATLAB.

### Principles

1. **Everything is code.** Every action and every view can be described in code. A user, or the agent they ask, writes a new component and hot-reloads it into the running workspace, with nothing restarted.
2. **All code is graphically editable.** Julia gets a Hazel-style interactive code editor. Grafico plots have their own editor for declaration and annotation. Queries and filtering should get their own builder UI. This is to say we want to foster as much playfulness and intuitiveness in code as possible. Code is more than text.
3. **Few building blocks, unlimited composition.** DataBrowser ships as few building blocks as it can, because more would be untenable, and makes them composable. Not all data is a tree, and not every workspace is best shown as one: maps, plain lists, graphs, a file manager and a timeline are all views of a collection whose relevance only the user knows. Users and agents build them from the blocks.
4. **Components are as powerful as the platform.** DataBrowser's components can draw arbitrary pixels, run processes and read the whole workspace, because the data and the workflows they serve vary without limit.
5. **Agent output is first-class.** An agent does the first 80% of the work for a fraction of the effort; but the last 20% of polish would take the agent much longer than a human. Whatever an agent produces therefore enters the workspace as visible, editable code and declarations, never as scratch files or opaque images, so the user finishes the work where the agent left it.
6. **Everything persists.** The workspace stops and restarts in exactly the state it was in, terminals included, as fast as physically possible.

### Clients

A client is anything that shows views: the desktop client DataBrowserLive, a web page, a document, a terminal, another application. Each client has a shell, small and fixed: a window manager (windows, layouts, focus, detaching; tiling, driven by the keyboard, fully usable with the mouse), commands and key bindings, and the renderers it has. A command is a named function that runs in the host or in the client; keys, the command palette and agents run commands by name.

Everything else, every view, command, key binding and layout, is declared in the project and reloaded while the client runs. What DataBrowser ships is declared the same way as what users and agents write. This is the one idea taken from Emacs.

### Views, windows and layouts

The workspace can produce *views* of itself: its state, its inputs and outputs, and the code that runs it. These views are objects in the workspace with an address, and they exists whether or not they are on screen.

A window is a view shown on screen. A layout decides where windows go: the tiling layout divides the screen among them, a document puts them between its paragraphs, and a detached OS window holds one layout. A layout is itself a view, so layouts nest. Which windows exist, and where, is stored in the workspace. The arrangement therefore survives a restart. One view can be shown in two windows, and closing a window leaves the view and its state alone. Two windows of one view share its data; each keeps its own camera and scroll, as two Vim windows on one buffer keep their own cursor.

### The view contract

A view is a declaration in Julia: its kind, its inputs, its outputs and its persisted state. How it is drawn is separate. A renderer draws a kind of view, and a client shows the kinds it has a renderer for.

Makie is the main actor. A Grafico figure, or any view drawn with Makie, appears in every client with a Makie backend, from GLMakie in a native application to CairoMakie in a PDF. Makie backends are not the only renderers: in the web client any web component can draw a view, so a view there is limited only by what the web can do. A terminal draws text views itself and shows Makie views as images.

A view reaches the workspace only through the runtime interface: the protocol between a client and what stands behind it, which is the Julia host, a compiled kernel or frozen files. Through it, a view has:

- Its inputs and outputs, typed by the normalization layer: text, tables, arrays, references to workspace objects.
- Queries over workspace values.
- Shared state: selection, brushes, cursors, tags, broadcast to every view.
- Requests, such as evaluating code, running a command or sending a command to an instrument.
- Its own persisted state, so the workspace restarts as it was.

Views never hold references to each other. Their outputs are values in DBCore and their inputs refer to them, so every link between views is an edge in DBCore's graph, as the next subsection shows.

"Data view" and "workspace view" are not two kinds of view. The words say what a view takes as input. A data view, such as the plot view or a table, takes values from a query. A workspace view, such as the tree, a timeline or a file manager, takes a projection of the workspace and outputs the objects selected in it. Every other view follows the same contract:

- A terminal is a view of a process; the desktop client draws it with libghostty-vt, compiled to WebAssembly. Its input is what is typed or piped into it; its output is what the process prints.
- A REPL is a terminal running a RemoteREPL.jl client attached to the Julia host, in one module of the workspace.
- A code view shows code objects, outputs definitions and requests to evaluate them, and draws values and controls over the code, as the Hazel editor does.
- The plot view is a data view drawn with Makie through Grafico; its own section describes it.

Most of what a user adds is a declaration that uses an existing kind of view. A new kind of view needs a renderer: drawn with Makie, it appears in every client; written as a web component, it appears in the web client. The first kinds are the tree, the table, the plot view, the code view, the terminal and the REPL.

### How views communicate

Views communicate only through DBCore. Every view has named outputs, such as a tree's `selection`, a plot's `brush` and `hover`, a slider's `value` or a terminal's `stdout`, and named inputs, such as a plot's `items` or a table's `rows`. An output is a value in DBCore with an address and revisions. A link makes one view's input refer to another view's output, which adds an ordinary edge to DBCore's graph: recomputed, persisted and exported like any other. A selection made yesterday is still there after a restart, and in an export it is an input of the compiled graph.

&#91;embedded content: links between views · computed in the host, plain in the client\]

A link is one line in the target view's declaration that names the source view's output, and declarations are code in the project. Drawing a link in the GUI, typing it, and an agent asking for it all write that line, so a link is read, reviewed and versioned like any other code. The syntax is not designed yet.

&#91;embedded content: revisions over time · latest wins\]

Nothing waits except real data dependencies:

1. Writing an output makes a new revision; the writer never waits.
2. A view draws the last value it has, and redraws when a newer one arrives.
3. Only the latest revision is computed; stale ones are dropped, not queued.
4. A computation waits for its inputs, as in any pipeline; the interface never waits for a computation.
5. Messages carry addresses and revisions. Arrays and tables stay in the store as Arrow data; they move only in replies to scans, as the Architecture section shows.
6. A plain link, with no computation in it, is forwarded inside the client at frame rate and recorded in DBCore. A link with a computation runs in the host. It is the same split as in exports: what does not need Julia runs where the views are.

A terminal's stdout is an output that only grows, and its length is its revision. A table that parses it reads only the new lines, so piping a terminal into a table is a link with a parser on it.

### The API

Users and agents, but agents especially, build on a small, fixed set of verbs: define a source, define a computation, define a view, query, act. The current Type API tries to embody this already. Everything should fit in one instruction file with worked examples. A request such as "make me a tab for instrument control" becomes a source that streams the instrument's readings, a few views of them, and actions that send commands back, all within the same contract. A small API keeps agents out of the open design space of general software, reduces their mistakes, and keeps the human's review small. We should build deep software rather than shallow (simple interface, complex internals), accompanied by a fully comprehensive manual and skills that explain how the software works to agents.

### What DataBrowser provides

1. The runtime and its host, in Julia. DBCore stays in Julia for now: embeddability will not come from rewriting it first.
2. The normalization layer: Stores and DBCache turn values into portable, typed data that any view can query.
3. The runtime interface, the only thing a view talks to.
4. The desktop client DataBrowserLive, the first client: its shell and its renderers.
5. The view contract, with hot reloading, and the API.
6. The first kinds of view: tree, table, plot view, code view, terminal, REPL.
7. Export, described in the next section.

### Technology

The desktop client's shell and its own renderers are web components: the web has the most expressive ecosystem, and hot reloading is ordinary there.

The desktop app DataBrowserLive hosts them: a Julia program compiled with `juliac --trim`, which opens windows with the operating system's web view and runs the processes of the terminals. Each Julia host starts its own. The plot view's renderer is written in Rust with wgpu. The same code runs natively and in WebAssembly, where it draws with WebGPU. Electron is not used.

## Export

An export takes part of the live environment and keeps as much of it live as its destination allows: a PDF can hold only pictures, a web page can run a compiled kernel. Exploring and presenting are two modes of one workspace, and DataBrowser's value is the path between them. How export feels to the user is still to be designed; this section fixes its structure.

### Three implementations of the runtime interface

Views are the same code everywhere. Only what stands behind the runtime interface changes:

1. **Live.** The Julia host, through DBCore. Anything can change, code included.
2. **Compiled.** A WebAssembly kernel and bundled stores. Data, shared state and the plot view's structure can change, within what was compiled.
3. **Frozen.** Values only. A view shows them and keeps interactions such as zoom and hover, if available; computations can't run.

### What an export is

An export is two choices: what to take (one view, a layout of several, or the whole workspace) and which implementation travels with it. Each destination takes one combination of the two:

| Destination | What | Implementation |
| --- | --- | --- |
| Paper figure, talk | One view | Frozen, or stills and video rendered from it |
| Interactive article | One view | Compiled |
| Dashboard for a meeting | A layout | Compiled or live |
| Reproducible bundle | The whole workspace, with sources and code | Live, reopened by a Julia host |

An export is itself an object in the workspace: what it takes, which implementation, which format, which destination. Any object can be exported, not only figures: a table as CSV or Parquet, a document as PDF, a value as JSON; the format follows the destination. Keeping an export up to date is a property turned on for that export, for instance because a LaTeX or Word document includes its file. Nothing is written to disk unless an export asks for it.

### How a compiled export is cut

The workspace is a graph from sources through `read` and `process` to stores and views. A compiled export picks a frontier in it: values above the frontier are frozen, and everything below stays computable in the kernel.

- **Stores decide what data travels.** Where the frontier crosses a Store, the export copies the data it needs into the export file, or into a file beside it.
- **Shared state is an input.** Selection, brushes and cursors drive the exported graph like any control, so linked views and brushing survive into the presentation.

Grafico's examples/offline proves part of the exported path: for Lines and Scatter with fixed axes, WasmTarget compiles the figure's lift and map computations and its motion, and WGLMakie's browser renderer draws them, in one HTML file that needs no Julia. It traces one figure, so only its data can change; the plot view needs more, as its section says. Grafico's own Makie backend may also take the place of WGLMakie, or simply combine with it. Grafico's future is not exactly predetermined yet.

## Composition, references and queries

Pieces of the workspace never call each other. They reference each other through addresses and find each other through queries, and both go through one model of the workspace. Deep link protocols should also be supported for greater extensibility and hackability. TBD whether the app should interally use URIs or not.

### Views contain views

A layout shows other views in windows. The tiling layout is one; a document is another, a flow of text with windows in it. The motivating example is a Typst document in which Julia blocks are reactive computations and figures are embedded views, but not because Typst is a special case: the same code should work for LaTeX once the pieces inside LaTeX exist.

This needs DBCore to run free-standing computations: nodes whose inputs are other computations, single items or whole collections, beside the recipe stages `read`, `process` and `analyze` over items. NOTE: this is important.

### One model of the workspace

The workspace is objects, relations between them, and properties:

- **Objects:** items, groups, computations and their values, code definitions, views, windows, documents, tags and notes, sources, stores.
- **Relations:** member of, derived from, defined by, shows, shown in, used in, tagged with.
- **Properties****:** metadata, as columns.

Every object has a stable address: an id that never changes, and a name a person can change. This language shouldn't to leak to users. Documentation about DataBrowser itself may use the language, of course. But otherwise, user-facing language should be about items, metadata, and perhaps relations. User-facing concepts only, simply put.

### A reference is a query that returns one object

A document embeds a figure by its address, such as `#db.figure("iv-overview")` in Typst or `\dbfigure{iv-overview}` in LaTeX; the figure's declaration lives in its own file. The reference is itself a relation, so the workspace knows the figure is used in the document, and lineage reaches documents: "which papers use data from sample S" is an ordinary query.

### One engine, several ways to write a query

1. **Filters on metadata:** SQL over the catalog. Agents write SQL; people use filters in the interface or a small Julia syntax that compiles to SQL.
2. **Lineage:** traversal of "derived from", by recursive queries. DBCore already keeps these edges in memory for scheduling, so the common case needs no database.
3. **Values inside items:** a value is whatever data(item) returns; where it is a table, including nested and array columns, the same engine queries it.
4. **Browsing and search:** full-text search and facet counts over names, metadata and notes.

### Projections assign roles

A tree, a timeline, a map or a graph is the workspace with roles assigned, not a copy of it. A tree chooses what plays "parent": group membership, the source folder, or a sequence of properties such as sample, device, temperature. A timeline chooses a property for time, a map two for coordinates, a graph a relation for edges. A view never materializes the whole projection: it asks the engine for what is visible and for aggregates such as the count under a collapsed node. One model, one engine, roles and virtualized views make the cases that matter cheap.

### Queries are objects, live or frozen

A stored query is an object with an address.

- **Live:** its result follows the workspace. DBCore knows what each batch changed, so it reruns only the queries a change can affect.
- **Frozen:** its result is snapshotted at a revision. A figure for a paper keeps "these 214 items, as of this revision" instead of changing silently when a new item gets the tag. Refreshing is deliberate, and the difference shows: "12 new items match". A frozen query travels with a frozen export.

## Architecture

&#91;embedded content: the whole system · clients, one runtime interface, three implementations\]

Clients reach the workspace only through the runtime interface. In the live client the Julia host and DBCore stand behind it; in an export, a compiled kernel or frozen values do. The next diagram follows one view, the plot view, through both paths.

&#91;embedded content: architecture · live and exported paths\]

### Pieces and interfaces

This subsection is a proposal, to settle before building starts: these interfaces are what parallel work is split along.

Two interfaces divide the work. The view contract separates what a view is from how each client draws it. The runtime interface separates every client from what stands behind it, live, compiled or frozen; it is one protocol, which each client speaks in its own language.

Embedding is choosing a client and an implementation:

| Where | Renderers | Implementation | What is missing |
| --- | --- | --- | --- |
| Desktop client DataBrowserLive | Web components, Makie | Live | Nothing |
| Web page, connected | Web components, Makie | Live, over a WebSocket | Terminals |
| Web page or HTML document, offline | Web components, Makie | Compiled | Evaluation, code, terminals |
| PDF from Typst or LaTeX | Any Makie backend that writes PDF, such as CairoMakie, at export | Frozen | Everything interactive |
| Another application | Makie, natively | Live or Compiled | Views drawn only as web components |
| Terminal | Text, and Makie as images | Live | Views drawn only as web components |

### What a view does

A view receives handles, not values. An input is an address in DBCore's graph; the view is told when it has a new revision and asks for the part it shows. The table view's web renderer, in full:

```ts
// The declaration is in Julia: kind :table, input rows, output selection, state scrollTop.
// The web client draws every view of kind :table with this renderer.
export default renderer('table', (el, rt, view) => {
  const draw = async () => {
    const first = Math.floor(view.state.scrollTop / ROW_HEIGHT)
    const batch = await rt.scan(view.inputs.rows, { rows: [first, first + visibleRows(el)] })
    render(el, batch)
  }
  rt.subscribe(view.inputs.rows, draw)
  el.onscroll   = () => { view.state.scrollTop = el.scrollTop; draw() }
  el.onrowclick = row => rt.write(view.outputs.selection, [row.ref])
})
```

It never receives the whole table, never waits on another view, and never sees a stale revision: the runtime client calls `draw` with the newest revision only, and not again until the previous call returns.

&#91;embedded content: one interaction · brush in a plot, table updates\]

On one machine the host keeps Store data in memory-mapped files, and the client's Rust process maps the same files, so it reads them without copying.&#32;

### What compiling produces

&#91;embedded content: compiling an export · what becomes which file\]

Compiling an export runs once, in the live environment. The graph is cut at the frontier. The Store values above it are written to data.arrow, as much as the views can ask for at the resolutions the export allows. The Julia functions below it, the computations behind view inputs, are compiled with WasmTarget into kernel.wasm, which implements the kernel ABI. Declarations, windows, layout and shared state go to state.json. The renderers and the Compiled runtime client are the same files in every export.

Nothing in the views changes: they call scan and subscribe as before, and the kernel answers. What an export loses is capabilities. Without evaluation or code, a view that needs them shows those controls disabled. In Grafico's examples/offline, kernels.wasm and its JavaScript runtime are an early version of kernel.wasm and runtime.js for one figure.

## The plot view

The plot view will be the main data view DataBrowser focuses on for now. It is one view among others: the contract stays open, so views that are not built on Makie, such as whole workspace views like the tree, keep working.

It is a single thing: the plot, a property panel that edits it, and a switcher between plot types, all driven by one Grafico declaration.

1. **One portable renderer draws all of it, panel and controls included,** natively and in WebAssembly. It talks to Makie in both directions: panel edits and plot interactions go in, new primitives come out.
2. **The script is the source of truth.** With Julia present, the panel reads the script through the grammar and writes edits back as patches, as `docs/plot-editor.md` describes. Without Julia, the view holds the declaration as data that maps back to the script.
3. **An exported figure carries the view itself,** so a reader keeps exploring: remapping columns, switching plot type, adding a layer. This is how exploration survives into presentation.
4. **Edits change the figure's structure,** so the view needs Grafico and the Makie parts it uses compiled as a library. Tracing one figure, as `examples/offline` does, covers only changes of data.

## Open questions

These are the questions to settle together.

- [ ] **Compile Makie, or write a Makie-compatible library that compiles?** Makie's core graph is dynamic by design: `ComputePipeline` keeps nodes in `Dict{Symbol, Input}` and `Dict{Symbol, Computed}`, node values in untyped `RefValue`s, and input values as `value::Any`. Overlays may get around it. A compatible library in the style of WasmMakie.jl avoids it, at the cost of keeping two libraries consistent. A hybrid is possible. Text layout belongs to this question: Makie takes glyph metrics from FreeType, a C library that compiled Julia cannot call from WebAssembly.

## Prior art and packages to study

The aim is to build on these projects where they fit and to contribute back, so each study ends with a recommendation: build on it, interoperate with it, or learn from it. The report covers the points in the right column, with versions and links.

| Subject | What it is | What to extract |
| --- | --- | --- |
| Grafico examples/offline (this repository) | A reactive Grafico figure exported as one HTML file: computations and motion compiled with WasmTarget, drawn by WGLMakie's renderer | The starting point for compiled exports: what it proves, its stated limits (fixed axes, Lines and Scatter, no picking), its two WasmTarget patches |
| [WasmTarget.jl](https://grouptherapyorg.github.io/WasmTarget.jl/) and Therapy.jl | Julia-to-WebAssembly compiler emitting WasmGC, with method overlays; a signals framework on top | Supported constructs, overlay mechanism, array handling, whether it can write linear memory, maturity, and whether the two patches in examples/offline can go upstream |
| Snapshot.jl and PlutoIslands.jl ([announcement](https://discourse.julialang.org/t/ann-snapshot-jl-interactive-pluto-exports-without-a-julia-server/138358)) | Pluto exports whose interactive cells run as compiled WebAssembly, with no server | The closest prior art to exported figures: how cells, graph and outputs are packaged; file:// limits |
| WasmMakie.jl ([thread](https://discourse.julialang.org/t/ann-experimental-wasmtarget-jl-therapy-jl-julia-to-webassembly-compiler-with-a-full-stack-signals-framework-built-on-it/136901)) | A small Makie-style plotting library that compiles through WasmTarget | Plot types, axes and text it supports; how its graph is typed; how it draws |
| [WebAssemblyCompiler.jl](https://tshort.github.io/WebAssemblyCompiler.jl/stable) | Older Julia-to-WebAssembly compiler; its author compiled Observables and a modified Makie with overlays | Which overlays Makie needed and where the non-concrete types were |
| Whisk.jl ([thread, page 2](https://discourse.julialang.org/t/ann-experimental-wasmtarget-jl-therapy-jl-julia-to-webassembly-compiler-with-a-full-stack-signals-framework-built-on-it/136901?page=2)) | By Simon Danisch, Makie's author: Julia to WebAssembly from lower-level IR, with garbage collection in linear memory. Not published yet; the thread says the code will follow once cleaned up | Whether it removes the memory barrier with Rust; how usable it is |
| [Makie.jl](https://github.com/MakieOrg/Makie.jl): `ComputePipeline`, WGLMakie, Bonito | Makie's reactive graph, and the backend that already sends a scene to a browser | What a backend receives; what WGLMakie serializes and how events return |
| [Rerun](https://github.com/rerun-io/rerun) | Logging SDKs, a wgpu viewer that runs natively and in browsers, a catalog of datasets, segments and layers | Its renderer's structure, how its web viewer embeds, what its catalog model implies for items |
| [Perspective](https://perspective-dev.github.io/) | Streaming table engine and viewer, with plugins and virtual servers | The viewer plugin interface; whether item tables should be exposed to it |
| Typst HTML export | Typst's experimental HTML output; Tanim already embeds prepared HTML and SVG from Typst, and [WgpuMakie's animated documents plan](https://github.com/digiefel/WgpuMakie/blob/main/docs/plans/animated-documents.md) covers how figures move in its documents | Whether a document can embed a script and inline WebAssembly |
| [JuliaC.jl](https://github.com/JuliaLang/Juliac.jl) (`--trim`) | Julia's static compiler for native binaries | Whether the Julia half of the backend also builds as a trimmed native library |
| [Herdr](https://github.com/ogulcancelik/herdr) | Agent-aware terminal multiplexer: a background server holding persistent terminal sessions, with a CLI and a JSON socket API that are the same surface | Whether DataBrowser's terminal views can sit on its sessions instead of a multiplexer of our own; its CLI-equals-socket design as a model for the agent API |
| [RemoteREPL.jl](https://github.com/c42f/RemoteREPL.jl) | Any number of REPL clients attached to one running Julia process, each session with its own evaluation module | Whether REPL views can be terminals running such a client against the Julia host |
