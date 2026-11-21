# Whisk.jl

Studied on 2026-11-22 from the repository
[SimonDanisch/Whisk.jl](https://github.com/SimonDanisch/Whisk.jl) (read, not run), two forum
threads and one demo page. Each statement is marked *stated* (by a source) or *inferred*.

## Recommendation

**Learn from it and wait; do not build on it yet.** Whisk compiles Julia to WebAssembly through
LLVM and keeps every Julia object in *linear memory*, the single flat byte array that a
WebAssembly module addresses with plain pointers. A Rust renderer uses the same kind of memory,
so Whisk's design does remove the barrier that WasmGC puts between the kernel and the renderer.
Its author also states that his goal is to compile Makie's scene construction so that WGLMakie
runs without Julia. However, the published code is an unversioned prototype with no licence, no
user documentation, an outdated README, and tests that cover only scalars, vectors,
dictionaries and closures. The tests that drive the Makie work are in a private repository.
Keep the kernel ABI of the plan independent of the compiler, so that Whisk can replace
WasmTarget later, and check the repository again when a licence and a Makie example appear.

## 1. What is publicly stated

**Design** (stated, [README](https://github.com/SimonDanisch/Whisk.jl/blob/main/README.md) and
`docs/ARCHITECTURE.md` on the branch `sd/unified-types-wasm-runtime`, commit of 2026-11-01):

```
Julia source -> Julia's inference and optimizer (through GPUCompiler.jl) -> LLVM IR
  -> LLVM's WebAssembly backend -> wasm object file -> wasm-ld -> .wasm + JavaScript helpers
```

- Whisk starts from LLVM IR. The README gives the reason: LLVM IR is a versioned specification,
  while Julia's typed IR changes between Julia versions. The plan's phrase "from lower-level
  IR" follows an imprecise forum reply by another user
  ([post 30](https://discourse.julialang.org/t/136901/30), 2026-07-03).
- Whisk reuses Julia's compiler and replaces the Julia runtime: allocation, garbage collection,
  type tags, dispatch tables, exceptions and constants.
- Compilation is *closed-world*: Whisk compiles the entry points and all code they can reach.
- The target is `wasm64-unknown-unknown`: 64-bit pointers, which needs the WebAssembly
  *Memory64* feature in the browser. `src/runtime/gc.jl` says "V8 and Firefox both support
  wasm64". The README still says wasm32; the code changed on 2026-04-27.

**Memory and garbage collector** (stated, `src/runtime/gc.jl`, `docs/js-interop-redesign.md`):

- One linear memory, owned by the Whisk module: 16 MB at start, 4 GB at most.
- A mark-and-sweep collector with a free list, which finds pointers exactly from a layout
  descriptor for each type. Objects never move (inferred: I found no compaction code).
- The module exports `whisk_gc_alloc`, `whisk_gc_collect`, `whisk_pin` and `whisk_unpin`.
  JavaScript pins the pointers that it keeps, in a table of 256 slots.
- The elements of a `Vector{Float32}` are one contiguous block of bytes at a known address.

**Supported constructs** (stated, `NEXT_PHASE_PLAN.md` on the branch, text dated 2026-06-11):
scalars, `Vector`, `push!`, `Dict`, `Set`, `BitVector`, `String`, `Symbol`, math functions,
closures, boxed values in `Vector{Any}`, small unions, `isa` and `typeof`. `ccall` is allowed
only for `memset`, `memcpy`, `memmove` and libm functions. The module runs on one thread.
Two parts are unfinished:

- Dynamic dispatch: only calls of closures stored as `Any` were in progress.
- Exceptions: `try`/`catch` compiles, but a `throw` inside `try` stops the module.

**What has been compiled** (stated):

- Tulip.jl, a linear-programming solver in pure Julia. The demo page
  <https://bonito.sh/examples/tulip-hems> says: "a real Tulip.jl LP (2 688 vars) compiled to
  WebAssembly by Whisk and re-solved client-side in ~60 ms on every slider move". The author
  announced it on 2026-07-02 ([post 28](https://discourse.julialang.org/t/136901/28)) with the
  words "Its still a mess".
- Ten "Makie ladder" tests: GeometryBasics vector and matrix math, `Vector{Point2f}`, Colors
  conversion, colormap interpolation, bounding boxes. They are in a private repository. No
  public source says that Makie or WGLMakie has been compiled.
- No source gives the size of a `.wasm` file or a speed other than the 60 ms above.

## 2. Is the code available?

Yes, since 2026-04-29, last push 2026-11-01. The plan's "Not published yet" is out of date.

| | |
|---|---|
| Version | `0.0.1`, not registered, no tags, 11 stars |
| Licence | **none** in the repository, so there is no permission to reuse the code |
| Julia | `julia = "1.12"`; depends on GPUCompiler 1.7 and LLVM.jl 9 or 10 |
| History | 10 commits on `main` (April 2026), 1 large commit on a branch (2026-11-01) |
| Use | `Whisk.compile_to_wasm(f, Tuple{...}; out_path, name)`, then `Whisk.instantiate` in JavaScript |

The published tests are the 12 files from April, while the branch text mentions 153 tests.
Inferred: the published branch may be behind the code that compiled Tulip.jl. The author wrote
on 2026-07-02 "Will publish more once i found time to clean up the implementation"; the commit
of 2026-11-01 is the only publication since.

## 3. Does it remove the memory barrier with Rust?

In design, yes. Three routes exist (all inferred from the code):

```
A. JavaScript view (works with the published code): no copy before the GPU upload
   kernel memory ──Float32Array view at (pointer, length)──> WebGL / WebGPU upload
   The Rust renderer passes the view on as a JavaScript object and never reads the bytes.
B. One module (needs changes in Whisk): Rust reads Julia arrays by pointer
   Whisk object file + Rust object file ──wasm-ld──> one .wasm, one memory
C. Two modules, two memories: Rust reads only its own memory, so each array is copied once
```

- Route A has two rules. Pin the array with `whisk_pin` while JavaScript holds it. Also, build
  the view again after the memory grows, because growing replaces the underlying buffer.
- Route B needs work that Whisk does not do today. `link_wasm` links exactly one object file,
  and Whisk's allocator assumes that it owns all memory above `__heap_base`, so Rust's
  allocator would have to take its memory from `whisk_gc_alloc`. Rust would also have to
  compile for `wasm64-unknown-unknown`, which has Rust's lowest support tier, and common Rust
  browser tooling assumes wasm32 (from my knowledge; verify).
- Whisk's module defines and exports its memory; it cannot import one made by another module.

Route A meets the plan's need, provided that the renderer uploads to the GPU from a JavaScript
typed array. WasmGC arrays cannot be viewed this way; that is the difference from WasmTarget.

## 4. What the author says about Makie in the browser

- Stated, [forum, 2026-06-13](https://discourse.julialang.org/t/137597/2): "I'm also working
  on some WASM compilation for WGLMakie and improving the JS interface, for more standalone
  use cases! So hopefully this will become much easier in the future".
- Stated, `NEXT_PHASE_PLAN.md` on the branch: "Mission context: compile Makie's
  scene-construction pipeline to wasm so WGLMakie becomes a standalone plotly-like JS
  library". The next tests planned there: a small version of Observables, decoding a
  `PlotSpec` dictionary, `convert_arguments(Scatter, …)`, and the whole colormap pipeline.
- Stated, [forum, 2026-07-02](https://discourse.julialang.org/t/136901/28): he "abandoned" his
  fixes to WasmTarget, because it "was going in circles fixing corner cases in the Julia IR,
  and also not having linear memory really annoyed me".

Inferred for the open question "compile Makie, or write a Makie-compatible library that
compiles?": Makie's author is attempting the first option himself, with WGLMakie's JavaScript
renderer drawing the result. If he succeeds, a Makie-compatible library written for
DataBrowser would duplicate that work. He has not succeeded yet: the public tests stop at
geometry and color math, and Makie relies on dynamic dispatch and exceptions, the two
unfinished parts.

## 5. Usability today, and what to watch

Not usable today for a project that must ship: no licence, no release, no user documentation,
one contributor, months between commits, unfinished dynamic dispatch and exceptions. Memory64
also limits the browsers that can run the output; check Safari before relying on it.

What to watch:

1. A licence file, a registered version, and a public WGLMakie example without Julia.
2. Dynamic dispatch tables and exception handling on `main`; an option to import a memory or
   to link extra object files, which route B needs.
3. The [WasmTarget thread](https://discourse.julialang.org/t/136901?page=2): WasmTarget's
   author announced a rewrite on 2026-11-11
   ([pull request 128](https://github.com/GroupTherapyOrg/WasmTarget.jl/pull/128)).

What the plan can use now, without depending on Whisk: define the kernel ABI as "pointer and
length into a memory, plus pin and unpin", and let the renderer accept a typed-array view
(route A). Whisk's exports already have this form, and a WasmGC kernel meets it with one copy.
