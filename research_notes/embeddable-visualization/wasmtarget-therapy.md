# WasmTarget.jl and Therapy.jl

Studied on 2026-11-22. Each claim says how it was established: *source* (read in a clone of the repository), *docs* (README or manual), *GitHub* (issue or pull request), *thread* (the Discourse announcement), or *inferred*.

**Recommendation: build on WasmTarget for the numeric part of the kernel, behind our own kernel ABI, and learn from Therapy.** WasmTarget already compiles the computations behind view inputs in `lib/Grafico/examples/offline`, and its rule that unsupported code fails at compile time fits an exporter. Three facts limit how far to lean on it. First, it has one author, and its `main` branch has had no commit since 2026-07-22, because the author is rewriting the compiler on another branch. Second, the released version fails on every compile call under Julia 1.13.2 and later. Third, compiled code cannot read or write WebAssembly linear memory, so every buffer handed to a Rust renderer costs a copy. The kernel ABI should therefore name only numbers, byte offsets and lengths, so that another compiler (Whisk.jl, or the rewrite) can replace WasmTarget later. Therapy is a web framework; its signals runtime is a useful design to read, and nothing in it should become a dependency.

## 1. Supported and rejected Julia constructs

WasmTarget takes the typed code that Julia's compiler produces after type inference and writes one WebAssembly function per method. It emits *WasmGC*, the WebAssembly extension in which the browser's garbage collector owns structs and arrays. Code whose types inference can resolve compiles; code whose types stay abstract mostly does not.

| Construct | Status at `a509b5f` | How established |
| --- | --- | --- |
| Dynamic dispatch | A call that inference resolves becomes a direct call. A call with many known targets goes through a table indexed by a class id (`src/codegen/dispatch.jl`). Any other dynamic call stops the build with "unresolved dynamic call … dynamic dispatch / type instability WT cannot lower" (`src/codegen/calls.jl:6336`). | source |
| `Any`-typed fields | A struct can hold one: the field becomes a general reference and numbers are boxed (`src/codegen/structs.jl:507`). Using the value still needs a call that can be resolved, so code built around such fields usually fails at the next call. | source for storage; inferred for use |
| `Dict` | `Dict{K,V}` and `Set` with concrete types compile from Base, with a few replaced methods. A `Dict` literal whose keys have different types is rejected. | docs (README, "Known limitations") |
| Strings | UTF-8 bytes in a WasmGC array of 8-bit integers. About 40 string methods are replaced. Printing imports the browser's `wasm:js-string` functions. | docs, source |
| Closures | Supported, including closures passed to `map` and `filter`. `RootBindings` turns captured values into constants; the offline example uses it. | docs, local `compile-values.jl` |
| Exceptions | `try`/`catch`/`finally` and the common Base errors compile to WebAssembly exceptions. | docs |
| Arrays of structs | `Vector{T}` is a WasmGC struct holding an array reference and a size. 8- and 16-bit integers use packed arrays. An immutable struct element is one reference in one array slot, so `Vector{Point2f}` is an array of references, never a flat buffer of floats. | source (`src/codegen/types.jl:1186`, `:2219`); the last sentence from the comment in our own struct-array patch |
| `BigInt` | No lowering exists in `src`. `BigInt` calls the GMP C library, so it cannot compile. `Int128` is supported. | source search; inferred |
| `ccall` | No general support. About 30 calls into Julia's runtime are recognized by name (`memmove`, `jl_alloc_genericmemory`, `jl_string_ptr`, …) in `src/codegen/statements.jl`. Anything else needs a replacement method. The author says C libraries are out of reach for now (thread, posts 25 and 27). | source, thread |

The standard libraries Statistics, LinearAlgebra, Dates, Random and SparseArrays, and the packages ForwardDiff, StaticArrays and SimpleDiffEq, are supported through package extensions (docs; `ext/`).

## 2. Method overlays

An *overlay* is a method that the compiler uses in place of the original one, only when compiling for WebAssembly. WasmTarget keeps all overlays in one method table, `WasmTarget.WASM_METHOD_TABLE`, declared with `Base.Experimental.@MethodTable` (`src/codegen/interpreter.jl:23`). Type inference consults this table first, so the replaced method never reaches code generation. A caller adds an overlay with Julia's own macro:

```julia
using WasmTarget
using Base.Experimental: @overlay

# Native Julia calls LAPACK here; the kernel gets a plain loop.
@overlay WasmTarget.WASM_METHOD_TABLE function LinearAlgebra.norm(v::Vector{Float64})
    s = 0.0
    for x in v
        s += x * x
    end
    sqrt(s)
end
```

WasmTarget ships 155 overlays in the core and about 90 in its extensions; the extensions use exactly the form above (`ext/WasmTargetStatisticsExt.jl:27`). All claims here are from source.

Two limits follow from the design. The table is one global, so an overlay applies to every later compilation in the Julia session; there is no table per export (source: `interpreter.jl:2508` always passes the global). Also, an overlay replaces a method and leaves types as they are. It cannot change the fields of Makie's `ComputePipeline` structs, so `Dict{Symbol, Computed}` and `value::Any` stay dynamic however many methods are replaced (inferred).

## 3. Arrays and linear memory

JavaScript cannot look inside a WasmGC array. The manual says so and tells callers to compile small accessor functions (`new`, `get`, `set`, `length`) beside their own (docs: manual, "Manual Vector Bridge"). `WasmTarget.Bridge` (`src/bridge.jl`, 515 lines) automates this: for a type it returns a description of the value and the accessor functions to compile, and a JavaScript walker calls them. The walker makes one call per element and passes every number as an integer written as text, which is exact and slow. The offline example uses the Bridge for general values and generates typed accessors for numeric buffers going to the GPU (local README).

*Linear memory* is the flat byte array that a Rust or C program compiled to WebAssembly uses as its heap. Compiled Julia code cannot read or write it:

- The module builder can declare a memory and encode load and store instructions (`add_memory!`, `src/builder/instructions.jl:773`), and the manual calls this an "escape hatch" for modules written by hand. I found no function for importing a memory from another module.
- Code generation never emits a load or a store: a search of `src/codegen` and `src/runtime` finds none. Julia pointer operations are accepted only when the compiler can trace the pointer back to a WasmGC array.
- WebAssembly has no instruction that views a WasmGC array as bytes of linear memory, so sharing without a copy is impossible for any WasmGC compiler (inferred from the WebAssembly design). The author calls this "the memory barrier" (thread, post 27). Simon Danisch gives the missing linear memory as one reason he returned to Whisk.jl (thread, post 28).

Two ways to reach a Rust renderer remain, both with one copy per changed buffer and both untested:

1. `compile_multi(...; existing_module, import_stubs)` turns calls to chosen Julia stub functions into WebAssembly imports (source: docstring at `src/WasmTarget.jl:142`). A stub such as `write_f32(offset, value)`, implemented by the Rust module, lets a compiled loop fill the renderer's buffer one element per call.
2. A copy loop written by hand with the builder (read array element, store to memory), added to the same module. This needs memory import added to the builder.

## 4. Maturity

- **Version:** 0.5.3, released 2026-07-14, Apache-2.0. 42 versions are registered in Julia's General registry (checked in the registry).
- **History:** first commit 2026-01-08; 2211 commits on `main`. Releases came in bursts, up to four in one day in July 2026. There has been no release and no commit on `main` since 2026-07-22. The commit our repository pins, `a509b5f`, is today's `main`.
- **Rewrite:** [pull request 128](https://github.com/GroupTherapyOrg/WasmTarget.jl/pull/128), "WasmTarget rebuilt by construction", opened 2026-10-21 on branch `wt2`, is 1615 commits ahead of `main`, last pushed 2026-11-15. Its text says the compiler is rebuilt from scratch to follow the structure of dart2wasm, Dart's WasmGC compiler, file by file, and that the old compiler stays only as a reference until both agree. It accepts "a strict Julia subset, decided by Julia's own trimming verifier", which may reject code that 0.5.3 compiles. It gives no date.
- **Contributors:** one person wrote every commit on `main`, with coding agents by his own account (thread, posts 8, 10 and 25). Two outside contributors opened pull requests 124, 125 and 126; none was merged.
- **Tests:** about 22,000 lines. A differential fuzzer generates random Julia programs and compares WebAssembly with native Julia; its catalogue has 588 Base signatures, all passing (docs; `test/fuzz/COVERAGE.md`). CI runs Julia 1.12 and a 1.13 prerelease on Linux, macOS and Windows.
- **Julia versions:** `~1.12, ~1.13`. The compiler depends on Julia's internal typed code, so each minor version needs explicit support.
- **Open issues that matter:** [127](https://github.com/GroupTherapyOrg/WasmTarget.jl/issues/127), opened 2026-10-20 with no reply: every `compile` call fails on Julia 1.13.2 with `UndefKeywordError: external_linkage`. Our first patch fixes exactly this. [121](https://github.com/GroupTherapyOrg/WasmTarget.jl/issues/121): a real Pluto notebook with DataFrames and CSV does not compile.
- **Size:** 41 stars, 3 forks (GitHub API).

## 5. Can the three local patches go upstream?

None of the three is in `main`: a search of `src` at `a509b5f` for `external_linkage`, `fpiseq`, `_specialize_bound_method`, `_has_fixed_tuple_egal` and `aligned_sizeof` finds nothing.

| Patch | Upstream state | Outlook |
| --- | --- | --- |
| `wasmtarget-julia-1.13.3.patch` (pass `external_linkage=false` to `CC.compile!`) | Issue 127 reports the same failure. No fix, no reply. | Four changed lines that any user on Julia 1.13.2 or later needs. Post the patch on issue 127. |
| `wasmtarget-values.patch` (method type parameters kept; `===` on tuples; `fpiseq`) | No issue or pull request. The rewrite branch has its own `fpiseq` lowering (`wt2:src/intrinsics.jl:3714`). | The three fixes are separate bugs. Each should be an issue with a small reproducer taken from `check-compiler.jl`. |
| `wasmtarget-struct-array-copy.patch` (copy arrays of immutable structs with `array.copy`) | No issue or pull request. The rewrite has a new array file (`wt2:src/julia/wasm_array.jl`); I did not check whether it covers this case. | Same: an issue with the reproducer from `check-array-copy.jl`. |

Merging into `main` looks unlikely while the rewrite is under way: the last three outside pull requests were closed or left unanswered, and the pull request that 126 targeted was itself replaced by the rewrite (GitHub). The useful contribution is reproducers, which the rewrite can adopt as tests. Until a release contains the fixes, a fork with the three patches applied, referenced by `[sources]` in `Project.toml`, is more reliable than patch files applied to a depot (inferred).

## 6. Therapy.jl

Therapy.jl ([repository](https://github.com/GroupTherapyOrg/Therapy.jl)) is a web framework: version 0.2.6, MIT licence, 558 commits by the same author, last pushed 2026-07-17, 16 stars. The server renders pages to HTML with Julia. A component marked `@island` is compiled by WasmTarget and becomes interactive in the browser. It also has routing, a development server, static site generation and WebSocket routes (docs).

Its *signals* are values that remember who reads them, as in SolidJS and Leptos. `create_signal` makes a value, `create_memo` a derived value, `create_effect` an action that runs again when a value it read changes. In a compiled island (source: `src/Compiler/WasmReactiveRuntime.jl`):

- each signal is a WebAssembly global;
- each signal keeps its readers as a 64-bit set, so an island has at most 64 effects;
- dependencies are found while the code runs: an effect registers itself with each signal it reads, and clears its registrations before each run;
- a batch counter delays effects until the outermost batch ends, so several writes cause one update;
- islands talk to each other through a JavaScript publish-and-subscribe object of about 400 bytes, `window.__therapy` (`src/Compiler/SignalRuntime.jl`).

For the kernel this is close to what `observable-runtime.js` in the offline example already does: batch input changes, then evaluate affected nodes once in dependency order. Therapy's graph is tied to its DOM updates and to the analysis of its own component syntax, and it tracks dependencies at run time, whereas an export knows its graph when it is cut. I did not check whether a signal can hold an array. The parts worth copying are the batch counter and the set of pending work kept inside the kernel, which would move scheduling out of JavaScript. The package itself is not a fit.

## Points that differ from the plan

- The table in "Prior art and packages to study" speaks of two WasmTarget patches. There are three. The local README also says "applying both patches" in one place.
- "The aim is to build on these projects … and to contribute back": for WasmTarget, `main` is frozen and a rewrite with a stricter accepted subset is in progress, so contributions can only be issues for now, and a later upgrade may require changes in our code.
- "Overlays may get around" Makie's dynamic graph (Open questions): overlays replace methods, and the difficulty lies in field types. This favours the Makie-compatible library, or a hybrid.
- A WasmTarget kernel and a Rust renderer in linear memory always pay one copy per changed buffer in an export. The plan promises no copy only for the native client, so this is a cost to plan for, and a reason to watch Whisk.jl.
