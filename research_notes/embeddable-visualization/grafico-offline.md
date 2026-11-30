# Grafico `examples/offline`

**Recommendation: build on its Julia half, and learn from its browser half.** The Julia half
(`lib/Grafico/src/portable/` and the `lower-*.jl` files) follows a figure's dependencies from
the author's Observables through Makie's recipe computations to the values that WGLMakie
draws, and compiles each computation to WebAssembly. It works and has checks against native
Julia, so a compiled export of a figure whose structure is fixed can start from it. The
browser half (five JavaScript files of about 260 lines) is a demonstration page for one
figure: it has no `scan`, no `subscribe`, no addresses and no revisions, and it moves every
number between JavaScript and WebAssembly one at a time. The plan's runtime client has to be
written new. There are two risks: the compiler it depends on is being rewritten upstream,
and the capture produces a program for one figure, which the plot view cannot use when its
structure changes.

"Checked" means I read it in the source at the given line; "inferred" means it follows from
the code but no code states it. I ran nothing, and `output/` does not exist in this checkout,
so file sizes and timings are unverified. Versions (checked, `Project.toml:13-21`): Julia
1.13, WasmTarget 0.5.3 at commit `a509b5f`, Makie 0.24.16, WGLMakie 0.13.16, Bonito 5.3.0.
Paths are relative to `lib/Grafico/examples/offline/`; `src/` means `lib/Grafico/src/`.

## 1. What the example proves, step by step

- **`author.jl`** declares the figure with ordinary Observables: three `lift` calls (18-26),
  a Lines and a Scatter layer over one reactive table with axis limits fixed at ±2 (27-30),
  and a nine-second motion plan (32-37). **`kernels.jl`** holds its four numeric functions.
- **`lower-observables.jl`** turns the Observable graph into a *wire description*, a JSON
  list with one node for each Observable, in dependency order. An input node carries its
  initial value; a computed node carries the name of a compiled function and the indices of
  its arguments (36-87). It rejects any Observable whose value type is not concrete (39).
  The graph comes from `src/portable/observables.jl:57-83`, which reads the function and
  arguments that `lift`/`map` keep on each Observable, and rejects cycles, two writers,
  `on`/`onany` callbacks and Observables captured inside closures. (Checked.)
- **`lower-scene.jl`** builds the real Makie figure, then walks back from each value that
  WGLMakie sends to the GPU to the author's Observables (`prepare_scene`, 55-143). It uses
  `src/portable/compute.jl:118-225`, which wraps each Makie computation between the two in a
  generated Julia function. Every input that cannot change (fonts, camera, attributes) is
  written into that function as a constant (`_stage_compute`, compute.jl:4-23). For each
  changing GPU value it adds a *binding*: plot number, WGLMakie key, output name and typed
  array format (130-138). It also generates two functions for each buffer type, one that
  returns the length and one that returns the component at an index (179-200). (Checked.)
- **`lower-motion.jl`** reads Grafico's motion plan. Segment times and values become data;
  each easing function, trajectory and interpolation becomes a compiled function (8-34).
- **`compile-values.jl`** asks `WasmTarget.Bridge` for a *descriptor*, a JSON tree that says
  how to build or read a value of a Julia type through compiled accessors (25-33). (Checked.)
- **`compile.jl`** compiles all functions in one `WasmTarget.compile_multi` call, stops on
  any compiler diagnostic (40-42), and writes `kernels.wasm`, `bridge-runtime.js` (WasmTarget's
  generic value reader and builder) and `native-reference.json` (wire descriptions, bindings
  and expected values for the checks). (Checked.)
- **`export.jl`** builds the figure again, checks that its bindings equal the saved ones
  (23-24), and calls `Bonito.export_static` (46). The WebAssembly goes in as base64 (25) and
  the whole `native-reference.json`, check data included, goes in as a string (38). (Checked.)
- **`value-runtime.js`** converts between descriptor trees and JavaScript values.
  **`observable-runtime.js`** is the scheduler: `set(changes)` builds the new inputs, runs
  each affected node once in order, and returns the names of the outputs that changed
  (18-38). **`motion-runtime.js`** finds the segment for a time and calls the compiled
  easing and interpolation (8-29). **`render-runtime.js`** reads each changed output and
  calls `plot.update([[key, data]])` on the WGLMakie plot object (3-12). **`offline.js`**
  creates the sliders, the play button and the drag handler by hand (27-93). (Checked.)
- **`print.jl`** seeks to the end of the motion and saves SVG and PDF with CairoMakie.

**Files of an export.** The deliverable is one file, `output/offline.html`; `final.svg` and
`final.pdf` are the stills. That the HTML contains WGLMakie, Three.js and Bonito is the
README's claim. The browser check asserts zero network requests (`check-browser.mjs:123-124`)
and `offline.js:5` asserts that the WebAssembly module imports nothing. (Checked; not run.)

## 2. Limits and their causes

| Limit | Cause in code | Status |
| --- | --- | --- |
| Fixed axes | `lower-scene.jl:57-69` throws on any reactive axis setting (`_AxisBinding`, `src/reactive.jl:173-192`). Only GPU inputs of plots are bound (91-92), so ticks, tick labels, camera and layout are frozen as Bonito serialized them. | Checked |
| Automatic limits do not follow data | The axis updates its limits through Makie `on` callbacks, which the capture does not follow. Only callbacks of plots are inspected (80-86). The example avoids this with explicit limits. | Inferred; no error is raised |
| Lines and Scatter only | No plot kind is named in the exporter. A recipe is accepted when: it has no `on`/`onany` update (82-86); its computation gives the same result when rerun without Makie's cache (compute.jl:200-203); the GPU value is a flat numeric buffer equal to WGLMakie's serialization (112-129); and WasmTarget compiles every function with no diagnostic. Only Lines and Scatter are checked in a browser. | Checked |
| Bars | Histogram numbers are compiled and compared (`check-statistics.jl`), but no bar is drawn. The README says compiler dependency discovery blocks it; no file shows the failure. | README only |
| No picking | No code reads which plot element is under the pointer. Dragging is a hand-written handler on the canvas (`offline.js:79-93`). | Checked (absence) |
| No change of groups | `src/portable/retained.jl:46-48` throws on a categorical column. | Checked |
| No replaced plot | `retained.jl:57-60` throws when a whole plot Observable has no single producer. | Checked |
| Concrete types, pure functions | `lower-observables.jl:39`, `lower-motion.jl:11`, `src/portable/observables.jl:18-55`. | Checked |
| Slow transport for large data | A GPU buffer is read with one WebAssembly call for each number (`observable-runtime.js:51-52`); an input array is built element by element from a JSON tree (`value-runtime.js:49-51`). Values are WasmGC objects, so JavaScript cannot view them as bytes. | Checked; cost inferred |
| Chromium only | README; `check-browser.mjs` starts Chromium. | Checked |

## 3. The three WasmTarget patches

The plan's table says two patches; there are three (the third came with commit `6715185`).
Upstream, cloned from <https://github.com/GroupTherapyOrg/WasmTarget.jl> on 2026-11-22: the
newest commit on `main` is the pinned `a509b5f` (2026-07-22), so `main` has none of the
three, and all three apply cleanly to it (`git apply --check`). (Checked.)

1. **`wasmtarget-julia-1.13.3.patch`** adds `external_linkage=false` to four calls of
   Julia's `Core.Compiler.compile!`. Without it WasmTarget 0.5.3 fails on every compile:
   upstream [issue #127](https://github.com/GroupTherapyOrg/WasmTarget.jl/issues/127)
   (open, 2026-10-20) reports the same `UndefKeywordError` on Julia 1.13.2. It is a general
   fix. Upstream also supports Julia 1.12, so it probably needs a version check (inferred).
2. **`wasmtarget-values.patch`** holds three independent general fixes. (a) A method's type
   parameters now come from dispatch; before, they were left empty, which broke parametric
   functions. (b) `===` on tuples compares field by field, and `===` on floats compares
   bits; before, floats used numeric equality, wrong for NaN and −0.0. (c) It adds Julia
   1.13's `fpiseq` intrinsic, used by `isequal` on floats. All three are correctness fixes
   with regression cases in `check-compiler.jl`. They should go upstream as three changes.
3. **`wasmtarget-struct-array-copy.patch`** lets copies of arrays of immutable structs use
   WasmGC's `array.copy`; before, only elements of 1, 4 or 8 bytes did. It is a general
   fix, checked by `check-array-copy.jl`. Its helper finds element types by scanning the
   function's variable types, a heuristic that maintainers may want done differently.

**The larger fact:** upstream is replacing the compiler. Branch `wt2`, open as
[PR #128](https://github.com/GroupTherapyOrg/WasmTarget.jl/pull/128) "WasmTarget rebuilt by
construction", is 1,615 commits ahead of `main`, last updated 2026-11-15. It has no
`src/codegen/`, so none of the patches applies to it. It already has `fpiseq`
(`src/intrinsics.jl:770`). A search of its `src/` finds no `compile_multi`, `RootBindings`
or `Bridge`, the three interfaces this exporter calls. Whether `wt2` offers equivalents
under other names, I did not check. Patches to `main` may be accepted and then dropped.

## 4. Distance to the plan's `kernel.wasm` + `runtime.js`

| Plan | Example today | Gap |
| --- | --- | --- |
| `kernel.wasm` implements a kernel ABI | `kernels.wasm` exports one function for each node, plus accessors; it has no entry point, no state and no scheduler | The graph runs in JavaScript from a JSON description. That split may be worth keeping: the description is data, so the same JavaScript serves every export |
| `rt.subscribe(address, draw)` | `graph.set(changes)` returns the changed output names; the caller then redraws (`offline.js:17-25`) | No callbacks, no "newest revision only" rule; everything is synchronous on the main thread |
| `rt.scan(address, {rows})` | `graph.read(name)` and `readBuffer` return the whole value | No partial reads, no addresses, no revisions |
| `rt.write(output, value)` | `set` accepts named inputs only | Shared state as an input fits this; view outputs do not exist |
| `data.arrow` from Stores | Data is JSON trees with numbers as strings inside the HTML | No Arrow, no bytes shared with WebAssembly |
| `state.json` | `native-reference.json` holds the wire descriptions and bindings | Close in role; it also holds check data, and has no views, windows or layout |
| Same renderer in every export | Bindings name a plot by its position in WGLMakie's list and a WGLMakie key | The link to the renderer is specific to WGLMakie and to one page built by Bonito |

The plan calls these files "an early version of kernel.wasm and runtime.js for one figure".
That holds for the compiled functions and the wire description, and overstates the runtime:
nothing in it answers `scan` or `subscribe`. (Checked.)

## 5. What is specific to one figure, and what carries over

**Specific to the traced figure**
- The compiled program. Each Makie computation is compiled with this figure's unchanging
  inputs written in as constants (compute.jl:4-23, 204-217). Remapping a column, switching
  plot type or adding a layer creates other Makie plots and other computations, so it needs
  a new capture and a new compile, with Julia present. The plan says the same.
- The scene itself. Bonito serializes the axes, ticks, text and plot objects once.
- The controls: `offline.js` (11, 21, 27-29, 89) and `compile.jl:16-18` name them by hand.

**Carries over**
- The authoring rule and its export-time errors: pure functions, concrete types,
  dependencies as `lift`/`map` arguments (`src/portable/observables.jl`).
- The wire description of a dependency graph, and the batch scheduler that runs affected
  nodes once in order. Both are independent of plotting.
- The motion split: timing as data, curves as compiled functions.
- The checks: the same cases run in native Julia, in WebAssembly and in an offline browser.

**Not answered by the example** (inferred): how a kernel holds Grafico and Makie as a
library, so that structure can change without Julia. The example avoids Makie's untyped
graph by tracing it once, and tracing cannot produce a library. The example does support a
middle path: trace several fixed variants of a figure at export and switch between them in
the browser, with one compiled program for each variant.
