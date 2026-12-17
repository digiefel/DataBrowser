# Snapshot.jl and PlutoIslands.jl

**Recommendation: learn from it.** Snapshot.jl exports a Pluto notebook as static HTML in which the
cells that depend on a slider are compiled to WebAssembly. It is the closest existing project to a
compiled export, but DataBrowser cannot build on it: it is tied to Pluto's notebook model, it has no
way to freeze array data into a file, it draws plots only through WasmMakie, and its author calls it
brittle. Four of its ideas are worth copying: it checks each compiled function against the real
Julia result before shipping it, it falls back cell by cell and shows the reason, it writes a
machine-readable report for each export, and it can embed every file as base64 in the HTML so the
page opens from disk. Interoperation is not needed: both projects call the same compiler.

Studied at commit `c9f9994` (2026-07-22, version 0.2.1) of
<https://github.com/GroupTherapyOrg/Snapshot.jl>, cloned and read; no code was run. Every claim
below was checked in the named file unless it is marked as an inference. **PlutoIslands.jl is the
former name of Snapshot.jl**: its GitHub address redirects there and a clone has the same commits.

## 1. How an export is packaged

Sources: `README.md`, `src/exporter.jl`, the committed examples in `docs/notebooks-static/`.
An *island* is one compiled WebAssembly module that redraws some cells of an otherwise static page.
A *bond* is Pluto's word for a variable set by a control, written `@bind x Slider(...)`.

```
notebook.html        every cell output, precomputed as HTML, in <pluto-output id="out-<cell id>">
notebook.islands/
  islands.json       the manifest: bonds, cells, file names, plot glue and fonts
  group_0.wasm ...   one module for each group of bonds; it exports one function for each cell
  shim.js            the JavaScript runtime, 943 lines, the same in every export
  report.json        for each group: compiled or not, reasons, number of checks run
  coverage.json      counts of interactive and fallback cells and groups
```

- **Dependency graph.** The manifest stores only `bond_graph`: for each bond, the bonds that share
  dependent cells with it. Such a set is a *group*, and each group becomes one module. The graph
  between cells is not shipped: each function takes the bond values as arguments and contains the
  code of every upstream cell it needs, inlined in order (`src/extract.jl`, header). The module
  keeps no state between calls.

## 2. Which cells are compiled, which are frozen, and what happens on failure

Sources: `src/extract.jl`, `src/compile.jl`, `src/oracle.jl`.
The notebook fixes the frontier, and the user cannot move it: a cell is compiled when it depends on
a bond, and stays static HTML otherwise. Pluto's dependency analysis finds these cells.

An upstream cell that does not depend on a bond is handled in one of two ways (lines 200-248):

- If every value it defines is a number, a character, a string or a tuple of these, the value is
  written into the function as a literal and the cell's code is dropped.
- Otherwise its code is inlined and compiled, and **it runs again on every call**. This covers
  vectors, matrices, structs and functions.

Snapshot therefore has no data file and no frozen arrays. A notebook that loads a file and filters
it with a slider cannot become an island, because the loading code would have to compile.

Each cell passes four checks before it ships:

1. Extraction: the cell has a supported shape and supported bond types.
2. Compilation: `WasmTarget.compile` succeeds for that cell alone.
3. Initial output: the module runs under Node at export time and must reproduce the notebook's
   output byte for byte.
4. *Differential oracle*: Pluto reruns the notebook natively on 5 random bond values, and each
   result must equal the module's result byte for byte. Plots are compared as lists of drawing
   calls. The check is skipped when a bond has infinitely many values; `report.json` says so.

A cell that fails keeps its original output and gets a warning card with the compiler's reason;
cells that pass still update.

## 3. Compiler, version and workarounds

Sources: `Project.toml`, `src/compile.jl`, `src/imagecells.jl`, `WASM_FINDINGS.md`.

- **Compiler:** WasmTarget.jl, compat `0.5.2`, Julia `~1.12` only. WasmTarget's newest tag is
  `v0.5.3`, last push 2026-11-15 (GitHub API, 2026-11-22).
- **Overlays:** none. Since 2026-07-12 compiler gaps are reported to WasmTarget and no longer
  worked around in Snapshot (`WASM_FINDINGS.md`, header).
- **Host imports:** `Math.pow`, the string builtins `wasm:js-string`, and `canvas2d` for plots. An
  import stub is a `@noinline` Julia function that returns `Base.inferencebarrier(0)::Int64`.
- **Remaining workarounds:** JavaScript reads a string one byte at a time through two exported
  closures; string concatenation is emitted as nested two-argument `*`; vectors are never written
  as literals, because they trigger a type-index collision in `compile_multi`.
- **Recorded compiler faults** (before WasmTarget 0.5; not rechecked by the author): iteration of
  a `StepRangeLen{Float64}` validated and then trapped at run time; `string(typeof(x))` returned
  `""` with no error, which only the differential oracle detected.

## 4. How inputs drive recomputation and how outputs are drawn

Sources: `assets/shim.js`, `src/exporter.jl:1085-1112`.
**Inputs.** A script listens for `input` events on `<bond def="name">` elements, collects the value
of every bond and calls `window.__pi_renderAll(values)`. The shim loads a group's module on first
use, converts each value with `WasmTarget.Bridge` (the part of WasmTarget that moves values between
JavaScript and a module), calls every `cellbody_*` function of the group and writes each result
into its `#out-<cell id>` element. If newer values arrive during a render, the stale result is
dropped and only the newest is shown, once per animation frame.

**Outputs.** A cell has one of three kinds. For `string`, the function returns the HTML or text.
For `tree`, the function returns a value such as `Vector{Int64}`, and JavaScript reads it through
exported accessors to build Pluto's value viewer. The third kind, `canvas`, is a plot or an image.

**Plots.** Only figures made with **WasmMakie.jl** work: `src/compile.jl:352-402` looks for a value
of type `Figure` from a module named `WasmMakie`. The example notebooks were rewritten to use it
(`test/notebooks/featured/fractals.jl:33`). Makie and Plots.jl figures are not compiled. On every
change the compiled function runs `WasmMakie.render!`, which calls imported Canvas 2D functions
such as `move_to` and `fill_text_buf`; their JavaScript travels in the manifest as `canvas_glue`.
The module draws a whole frame into an offscreen canvas, and the shim copies it to the visible
canvas on the next animation frame. The browser measures and draws text: imports such as
`measure_text_buf_width` call `ctx.measureText`, and five fonts (1.9 MB) travel as base64 OpenType
data in `canvas_fonts`. A matrix of colors is drawn with one import call for each pixel.

## 5. Opening from `file://`

Sources: `README.md`, `src/exporter.jl:316-420`, `assets/shim.js:148-220`, the announcement thread.

- The default export does not work from disk: the browser refuses to `fetch` `islands.json` and the
  `.wasm` files. The page shows a banner that names the fix.
- `export_notebook(path; single_file=true)`, added in 0.2.1, writes one HTML file. Every file of the
  islands folder is base64-encoded into one JSON object, which a `<script>` decodes into
  `window.__snapshotEmbeddedAssets`. The shim is inlined as a classic script, with no ES modules,
  and compiles each module with `WebAssembly.compile(bytes, {builtins: ['js-string']})`.
- Over HTTP the shim tries `WebAssembly.compileStreaming` first. It fails when the server omits
  `Content-Type: application/wasm`; the shim then retries with `WebAssembly.compile`.
- The README states the costs: the file is about one third larger, nothing is cached, and some
  hosts remove scripts or block WebAssembly. Themes, KaTeX and syntax highlighting still load
  from CDNs. Inference: offline, the single file stays interactive but loses that styling.
- In the thread, a Windows user reported that plots did not update even with the single-file
  export, in three browsers. The thread ends without a resolution.

## 6. Maturity

- **Version:** 0.2.1 (2026-07-22), in Julia's General registry; 163 commits since 2026-06-10, one
  author. The README says "Pre-1.0 alpha", and the author wrote that it is "still brittle".
- **Activity:** `main` has no commit after 2026-07-22. 12 stars (GitHub API, 2026-11-22).
  WasmMakie.jl was last pushed 2026-07-14, and the notebooks add it by URL.
- **Licence:** Snapshot.jl and WasmMakie.jl MIT, WasmTarget.jl Apache-2.0.
- **Browsers:** Chrome or Edge 130+, Firefox 134+, because the modules need WebAssembly garbage
  collection and the JavaScript string builtins (`assets/shim.js:270-287`). Safari is not named.
- **Coverage:** an early survey compiled 16 of 64 groups over 12 notebooks (`WASM_FINDINGS.md`);
  the fractals notebook, once adapted, compiles 15 of 15 cells.

## What this means for the plan

- **`data.arrow` has no counterpart here.** Snapshot recomputes everything upstream of a control on
  every change, or gives up. Freezing Store values and reading them from the kernel is new work,
  including the way a WasmGC module receives a large array from JavaScript.
- **The plan has no verification step and names no fallback.** WasmTarget has returned a wrong
  value with no error. Compiling an export should check the kernel against the host on sampled
  inputs, keep the frozen value for an output that fails, and write a report.
- **Text layout.** WasmMakie avoids FreeType by asking the browser to measure text. This answers
  the plan's open question only for a renderer that has a Canvas 2D context.
- **One module per group** repeats 3.2 MB of plotting code for each plot (a module without a plot
  is 16 to 168 KB in the fractals example); one `kernel.wasm` avoids the repetition.
