# WebAssemblyCompiler.jl

**Recommendation: learn from it.** WebAssemblyCompiler.jl did not compile Makie. Its demo builds the
figure in ordinary Julia on the developer's machine, then compiles only the functions that
recompute line positions and write SVG. No text is drawn. The package has had no commit since
February 2024, its author calls it archived, and it fails to load on Julia 1.11, so it cannot be
built on or interoperated with. Its value is the two techniques in section 2 and a record of what
a compiler without dynamic dispatch cannot take from Makie.

Marks: **[source]** read in the repository at commit [`e2fa9a9`](https://github.com/tshort/WebAssemblyCompiler.jl/commit/e2fa9a9183721703c345d830aea3a7655e4fda52);
**[docs]** read on the documentation site or in GitHub issues; **[inferred]** my conclusion.

## 1. What was compiled

- The demo is ["Sum of Sines"](https://tshort.github.io/WebAssemblyCompiler.jl/stable/examples/makie/):
  six sliders change two sine curves; two axes show the curves and their sum. Its code is
  [`examples/makie/makie.jl`](https://github.com/tshort/WebAssemblyCompiler.jl/blob/e2fa9a9183721703c345d830aea3a7655e4fda52/examples/makie/makie.jl)
  (284 lines), added in commit `fdb7bbc` on 2023-11-01. **[docs + source]**
- `Figure()`, `Axis(...)` and `lines!` run in normal Julia before compilation, so layout, ticks,
  camera matrices and colors are computed there, once. **[source]**
- The script then calls `Makie.collect_atomic_plots(fig.scene)` and keeps only `Lines` and
  `LineSegments`. For each plot it reads the model matrix, the camera's `projectionview` matrix,
  the scene size, the color and the transform function, and pastes them as constants into a
  generated function. **[source]**
- The compiled code is therefore: the three `lift` functions that compute the sine vectors, a
  25-line `project_position` (adapted from CairoMakie, inferred), `Makie.apply_transform`,
  `Makie.to_ndim`, a 4x4 matrix product, and the loop that writes SVG. **[source]**
- Makie's scene, axis, layout, attribute and recipe code are not in the compiled file: the 283 kB
  `makie.wasm` holds no readable name from them. **[source: `strings` on the shipped file]**
- Only data can change. Limits, ticks and the projection matrix are constants, so the axes cannot
  rescale; the demo fixes limits with `ylims!`. **[source + inferred]**
- Makie version: not stated, and no Manifest is committed. The code uses `px_area`, `pixelarea`
  and `Combined`, names that Makie 0.20 and 0.21 replaced, so it was Makie 0.19.x. **[inferred]**
- The docs say the code "does not compile out of the box" and "uses dev'd versions of Observables
  and Makie" that "contain hacks". Those modified copies were never published: the author's GitHub
  account has no Makie, MakieCore or Observables fork. `examples/makie/README.md` reads "Work in
  progress... It's broken currently." **[docs + source]**

## 2. What Makie and Observables needed

Read in the repository **[source]**; the unpublished modified Makie may hold more.

**Observables: replace the listener list with a typed copy.** An `Observable` keeps its listeners
in `Vector{Pair{Int, Any}}`, so calling them is a dynamic dispatch, a function call whose target
is chosen while the program runs. The compiler cannot emit one. The helper `fix!`
(`examples/makie/observable-utils.jl`, 98 lines) walks the finished graph in normal Julia and
builds a parallel one: each `map` becomes a `MapCallbackHolder{O,F,A,L}` and each `onany` an
`OnAnyHolder{F,A}`, with the function, the arguments and the listeners as type parameters and
tuples. It returns one setter function per input, and those setters are compiled. The graph is
frozen at that moment: no listener can be added or removed afterwards.

**Dropped fields.** `W.fieldskept(T)` names the fields kept when the compiler copies a Julia
object into the WebAssembly file. All abstractly typed fields were dropped:

| Type | Fields kept |
| --- | --- |
| `Observable` | `ignore_equal_values`, `val` (drops `listeners`, `inputs`); `MapCallback` keeps none |
| `Lines`, `LineSegments`, `Makie.Text`, `Mesh` | `converted` only (drops `attributes`, `parent`, `plots`, ...) |

**Circular references.** WebAssembly constants cannot refer back to themselves, so
`W.default(o::Observable) = Observable(o[])` puts an unconnected copy where a cycle would close.

**Overlays.** An *overlay* is a replacement method that only the compiler sees
(`Base.Experimental.@overlay`). The final example has one, a `Base.merge` method for an empty
`NamedTuple`. The older `makie` branch (commit `16b9901`, 2023-10-22) also overlaid all of
`Makie.plot!(scene, P, attributes, args...)` to put `convert_arguments` behind a function with
the plot type as a type parameter; it was dropped once `plot!` no longer ran in compiled code.

**Stubbed in the compiler** (`src/quirks.jl`): `error` and similar print to the console; `sin`,
`exp` and similar call JavaScript's `Math`; `string` calls `Array.join`.

The author, in [issue #17](https://github.com/tshort/WebAssemblyCompiler.jl/issues/17): "the idea is to bake the Observables after
they are set up. [...] If you need truly dynamic signalling, I'm not sure how to tackle that."

## 3. Text and fonts

There is none. The filter that keeps `Lines` and `LineSegments` removes every `Text` plot, and the
fallback `primitive_svg_expr(x, i)` is empty. FreeType is never reached, because layout ran on the
host; the compiler rejects `Ptr` and every C library, so it could not have been called. **[source
+ docs]** The demo therefore shows frames, grid lines, tick marks and curves, with no labels.
**[inferred from the code; the page was not rendered here]**

## 4. Drawing in the browser

The compiled function fills a `Vector{Any}` with string pieces and numbers (one `<polyline>` per
`Lines`, one `<path>` per `LineSegments`), joins it with JavaScript's `Array.join`, and assigns
the result to `innerHTML` of a `<div>`, so the whole SVG is rebuilt on every slider event. The
JavaScript side is nine one-line imports. No canvas, WebGL or WebGPU is used. **[source]**

## 5. The compiler and its state

How it works **[source]**: 2,662 lines of Julia take typed IR from `code_typed`, with an overlay
table, and emit WebAssembly through the Binaryen C library. Memory is WasmGC, the browser's own
garbage collector for WebAssembly structs and arrays; there is no linear memory.

Supported **[docs]**: vectors of bits types, `Vector{Any}`, `String`, `Symbol`, structs, tuples,
globals, closures, keyword arguments, and `Dict` without string keys.
Unsupported **[docs, [notes](https://tshort.github.io/WebAssemblyCompiler.jl/stable/notes/)]**:
dynamic dispatch (all code must be type stable); `Union` types; exceptions and errors;
multi-dimensional arrays, `Ptr`, `reinterpret`, `Int16`, `Int128`, SIMD; run-time type checks,
because objects carry no type tag; string operations beyond comparison and joining; BLAS and
every C library. Also, all structs are boxed, so an array of structs is an array of references.

State:

- Last release `v0.1.15`, tagged 2023-11-26. Last commit `e2fa9a9`, 2024-02-01. Never registered
  in the General registry ([issue #10](https://github.com/tshort/WebAssemblyCompiler.jl/issues/10)). **[source + docs]**
- CI ran Julia 1.9 only. It does not load on Julia 1.11: `GPUCompiler` 0.24, pinned in its compat,
  fails in `__init__` ([issue #21](https://github.com/tshort/WebAssemblyCompiler.jl/issues/21), open). **[source + docs]**
- Its array code predates the `Memory` type that Julia 1.11 builds `Array` on, so a compat bump
  alone would not be enough. **[inferred from `src/array.jl` and the notes]**
- The author, 2025-11-28 ([issue #24](https://github.com/tshort/WebAssemblyCompiler.jl/issues/24)): "This repo is mostly in 'archive mode'. I don't know
  whether it works on recent versions of Julia." **[docs]** This study did not run the code.

## 6. Reading of the open question

**The evidence does not show that overlays can compile Makie.** What worked was *tracing*: build
one figure with full Julia, then compile the leaf functions with everything else as constants.
Grafico's `examples/offline` does the same and goes further, with WGLMakie's renderer. As the plan
says, tracing covers changes of data, and the plot view needs changes of structure.

**What carries over to `ComputePipeline` (Makie 0.24.17, ComputePipeline 0.1.9, read locally):**

- The `fix!` technique carries over in principle. `ComputeGraph` keeps
  `inputs::Dict{Symbol, Input}`, `outputs::Dict{Symbol, Computed}`, `Computed.value::RefValue` and
  `ComputeEdge.callback::Function`: the same problem as the untyped listener list. A walk over a
  resolved graph could emit one typed struct per edge, as `MapCallbackHolder` does. Each
  `ComputeEdge` already stores a `TypedEdge{InputTuple, OutputTuple, F}`, which may serve as that
  typed form. **[source for the fields; the rest inferred]**
- That still gives a frozen graph, whereas adding a layer or switching plot type creates nodes
  and edges at run time. **[inferred]**
- The `fieldskept` overrides do not carry over: in 0.19 a plot had a typed `converted` field to
  keep, and in 0.24 its data lives inside its `ComputeGraph`. The `plot!` overlay does not carry
  over either, since that function was rewritten. **[inferred]**

**Whether overlays are realistic today.** An overlay replaces a method. It cannot change the field
types of a struct, and Makie's dynamic parts are fields: the `Dict{Symbol, ...}` of nodes, the
untyped refs, `Attributes`. Every function that touches them would need an overlay, which amounts
to rewriting Makie's core against its internals at each Makie release. This project needed
unpublished edits to Makie's source for two line plots without text. **[inferred]** For a plot
view that changes structure after export, this evidence points to a compatible library with a
typed graph, or to a compiler that brings Julia's runtime and dynamic dispatch along, as the plan
describes for Whisk.jl. Text needs glyph metrics from outside Julia either way.

## Corrections to what is said elsewhere

- The plan says the author "compiled Observables and a modified Makie with overlays". Observables
  were compiled after `fix!` rewrote the graph; Makie was traced, with one `Base` overlay.
- Post 3 of the WasmTarget thread (2026-04-27) says this project "was before WasmGC". The source
  and docs show that it targets WasmGC and has no linear memory.
