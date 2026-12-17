# WasmMakie.jl

**Recommendation: learn from it.** WasmMakie is a 2D plotting library of about 6,500 lines whose functions carry Makie's names and which WasmTarget compiles to WebAssembly. It answers part of the open question: a Makie-compatible library that compiles is small, and it can be checked against real Makie automatically. It does not answer the hard part, because it has no reactive graph at all: every update rebuilds the whole figure and draws it again. It also draws on the browser's Canvas 2D, while the plan draws with wgpu, and it accepts only a narrow set of argument types. One author wrote it in five weeks and the repository has had no commit since July 2026. Its methods are worth copying: concrete types only, parts of Makie copied with a record of their origin, glyph metrics in generated tables, and a twin Makie backend used as the reference.

Studied: <https://github.com/GroupTherapyOrg/WasmMakie.jl>, version 0.1.3, commit `a29498a` (2026-07-14). "Checked" below means read in the source or in the repository's own documents at that commit. "Inferred" means my conclusion.

## 1. What it supports

The repository holds two packages that share one set of drawing functions (checked, `README.md`):

- **WasmMakie** (`src/`), the library that compiles. The rest of this section describes it.
- **CanvasMakie** (`CanvasMakie/`), a real backend for Makie 0.24.11 that runs only in native Julia. Section 4 describes its role.

Checked in `src/WasmMakie.jl` (exports), `src/core/plots.jl`, `src/core/figure.jl` and `src/core/plot_api.jl`:

| Area | Supported | Missing |
| --- | --- | --- |
| Plot functions | `lines!`, `scatter!`, `scatterlines!`, `linesegments!`, `barplot!` (grouped, stacked), `heatmap!`, `image!`, `hlines!`, `vlines!`, `hspan!`, `vspan!`, `ablines!`, `stairs!`, `stem!`, `hist!`, `density!`, `errorbars!`, `rangebars!`, `band!`, `poly!`, `pie!`, `boxplot!`, `violin!`, `crossbar!`, `waterfall!`, `series!`, `contour!`, `contourf!`, `mesh!`, `surface!`, `meshscatter!` (2D) | `text!`, `arrows!`, any 3D view; the forms without `!`, such as `lines(x, y)` |
| Axis | One linear `Axis` type: title, subtitle, axis labels, ticks, minor ticks, grid, spines, `limits!`, `xlims!`, `ylims!`, `autolimits!`, reversed limits, `hidedecorations!`, `hidespines!` | Logarithmic and other scales, dates, categories, linked axes, zoom and pan (no match for `xscale`, `log10` or `linkaxes` in `src/core`) |
| Ticks | Makie's automatic tick finder and number format, copied from Makie and PlotUtils | Custom tick positions or formats |
| Legend | `axislegend(ax; position, nbanks)` inside the axis | A separate `Legend` in the layout |
| Colorbar | `Colorbar`, free or linked to a heatmap | Any colormap other than viridis |
| Layout | `fig[row, col]` with spans, `colsize!`, `rowsize!`, `Relative`, `Fixed`, `Auto`; the solver is a translated part of GridLayoutBase | Nested layouts, `Label`, gaps per row |
| Style | 13 named colours or an `(r, g, b, a)` tuple; 4 line styles; 3 markers; one colour for each plot | A colour for each point, colormaps on lines and scatter, themes |
| Text | Titles, labels, tick labels and legend entries, in one font family, horizontal or turned by 90 degrees | Annotations in data space, rich text, LaTeX |

## 2. How its graph is typed

WasmMakie has no reactive graph (checked: the README calls the library "static typed Makie API, no reactive spine"; `PARITY_AUDIT.md` says it "intentionally does not embed Makie's Observable or window-event runtime"). This contradicts the plan's table, which asks "how its graph is typed".

An update works like this (checked in `docs/src/components/LiveDashboard.jl`):

```
slider value ──> the host's signal ──> one function runs again:
                                         fig = Figure(...)
                                         ax  = Axis(fig[1, 1])
                                         lines!(ax, xs, ys)
                                         render!(fig, ctx)   ──> canvas
```

The host is the framework around the plot: Therapy.jl or Snapshot.jl. It owns the signals and decides when to run the function again. WasmMakie only builds a figure and draws it. The repository's budget file gives 3.8 ms for one redraw of a figure with four axes (checked, `reftests/budgets.tsv`; the audit document says 1.8 ms, so the two documents disagree).

What makes the library compilable is a rule that the module's docstring states: "concrete typed structs only — no `Dict{Symbol,Any}`, no `Any`/`Function` fields, no abstract-element vectors, no ccall, no IO in compiled paths" (checked). In practice:

| Makie | WasmMakie |
| --- | --- |
| Attributes in a dictionary keyed by `Symbol`, values of any type | One struct for each plot type, every field a `Float64`, `Int64`, `String`, `Bool`, tuple or `Vector{Float64}` |
| One list of plots of mixed types | The `Axis` holds one vector for each of 13 plot structs, plus `plot_order::Vector{Tuple{Int64,Int64}}`, a list of (kind, index) pairs that keeps the drawing order |
| Symbols and types as options at run time | Integer codes: `PLOT_LINES = 1`, `LINESTYLE_DASH = 1`, `MARKER_RECT = 1` |
| Theme in a nested dictionary | Constants such as `THEME_FONTSIZE = 14.0` |
| `nothing` or `automatic` for "not set" | `NaN` in a `Float64` field |
| Matrices | Flat vectors with the dimensions beside them, because WasmTarget rejected `Matrix{Float64}` in a struct |

The compound recipes do not exist as plot types. `boxplot!`, `violin!`, `pie!`, `hist!` and the others compute their geometry at once and append to the 13 basic structs (checked).

The source has 25 lines marked `WTGAP`, each beside a workaround for something WasmTarget failed to compile: matrices, keyword arguments of `round`, ranges of `Float64`, comprehensions returning strings, `resize!` to a shorter length (checked by `grep`). Writing Julia for WasmTarget still means rewriting ordinary code into loops in many places.

## 3. How it draws, and where text metrics come from

**Drawing: Canvas 2D.** `src/ops.jl` holds one table of 65 canvas operations (`move_to`, `stroke`, `fill_text_buf`, ...). The table generates both the WebAssembly imports and the JavaScript that implements them (checked). There is no WebGL, WebGPU or SVG path. Meshes and surfaces are rasterized in Julia by a copy of Makie's software rasterizer and sent to the canvas as images (checked, `src/draw/mesh.jl`, `VENDORED.md`).

The drawing functions take a context argument. `WasmCtx` calls the imports. `RecordingCtx` saves each operation in a vector in native Julia. The tests run the same program both ways and require the two lists of operations to be equal (checked, `src/ctx.jl`).

**Text drawing: the browser.** Strings cross to JavaScript one code point at a time and the browser draws them with `fillText`, using the canvas's own alignment (checked, `_text!` in `src/core/render.jl`). The page loads Makie's default fonts, TeX Gyre Heros and DejaVu Sans, copied from Makie and embedded as base64 (checked, `src/fonts.jl`).

**Glyph metrics: tables generated ahead of time.** Layout needs the width of tick labels before it can place the axis. WasmMakie has two sources behind one function, `glyph_extent!` (checked):

1. `TableExtents`: constants in `src/vendor/font_metrics.jl`, generated in native Julia with FreeTypeAbstraction by `reftests/gen_font_metrics.jl`. They cover 5 font faces and 97 characters (ASCII plus the minus and multiplication signs). Any other character gets the metrics of `?`. The renderer uses this source (`src/core/axis.jl:123`, `src/core/render.jl:588`).
2. `ExtentProvider`: asks the browser through `measureText` and caches the answer. It exists and is tested, and the renderer does not use it.

The tables have no kerning. The source notes that Makie's own layout also adds one advance per glyph, and that Makie's label width equals the sum of advances (checked in comments; the claim about Makie itself is theirs, I did not verify it).

A translation of Makie's `glyph_collection` (line breaks, justification, rotation) is in `src/vendor/text_layouting.jl` and has tests, and no code in `src/core` calls it (checked by `grep`). Text layout in the shipped renderer is therefore: sum the advances for a width, then let the canvas align the string.

CanvasMakie draws text another way: it reads each glyph's outline from FreeType in native Julia and fills it as a path (checked, `CanvasMakie/src/text.jl`). That code calls C and cannot compile to WebAssembly.

## 4. How much of Makie's API it mirrors

It mirrors function names, keyword names and default values. It does not mirror Makie's mechanisms (all checked in `src/core/plot_api.jl`):

- **Arguments.** Every method takes `ax::Axis` first and `AbstractVector{<:Real}` data. There is no `convert_arguments`: no points, no intervals, no tables, no units, no dates.
- **Attributes.** A fixed list of typed keywords for each function. An attribute outside the list is a method error. Attributes cannot change after the call through an observable.
- **Recipes.** No `@recipe`, no `plot!` on a user type, no `Attributes`, no `Observable`, no themes.

The cost of staying consistent with Makie is written down in `VENDORED.md` (checked):

- Each copied file has a header naming the Makie package, version and path. Each change forced by WebAssembly is marked `WASM-DIVERGENCE`.
- The library is pinned to Makie 0.24.11, CairoMakie 0.15.11, PlotUtils 1.4.4 and GridLayoutBase 0.9.2. Moving the pin means comparing the old and new source of each of about 20 copied files and porting the differences by hand.
- The document names `ComputePipeline` as a standing risk for CanvasMakie, because that backend reads computed attributes by name and Makie is still changing them.

The check that makes this affordable is CanvasMakie. It is a real Makie backend that draws through the same drawing functions, so three comparisons are automatic:

```
CairoMakie reference images  <── pixels ──>  CanvasMakie (real Makie, native)   150/166 pass
CanvasMakie                  <── pixels ──>  WasmMakie run in native Julia      32/32 scenes
WasmMakie in native Julia    <── operation lists equal ──>  WasmMakie compiled  14/14
```

(Numbers from `PARITY_AUDIT.md`, dated 2026-07-14; I did not run them.)

## 5. Maturity

| Fact | Value | Source |
| --- | --- | --- |
| Version | 0.1.3, called "pre-alpha" in the README | `Project.toml`, README |
| Registered | The 0.1.0 commit message says it is the first release in Julia's General registry; I did not check the registry | `git log` |
| Licence | MIT; fonts under the GUST and Bitstream Vera licences | `LICENSE.md`, `assets/fonts/LICENSES.md` |
| Size | `src/`: 6,552 lines, of which about 800 are generated tables. `CanvasMakie/src/`: 1,382 lines | `wc -l` |
| Dependencies | None beyond Julia's standard library; Julia 1.12 or 1.13 | `Project.toml` |
| History | 97 commits, 2026-06-10 to 2026-07-14, one author; none in the four months since | `git log` |
| Community | 4 stars, 0 forks, 0 open issues on 2026-11-22 | GitHub API |
| Tests | 456 `@test` lines for the library, 157 for CanvasMakie; continuous integration on Linux and Windows against WasmTarget's main branch | `test/`, `.github/workflows/CI.yml` |
| Compiled size | 195 KB compressed for a figure with four axes and four plot types | `reftests/budgets.tsv` |
| Compile time | 72 s cold, 31 s warm, for that figure | same file |
| Known users | The author's own Therapy.jl, Snapshot.jl and a Pluto host | forum threads 136901, 138358, 138017 |

The forum thread named in the plan mentions WasmMakie in one sentence (post 10, 2026-06-22): "a tiny Makie-style library, WasmMakie.jl, that also compiles through WasmTarget", with a promise of a later write-up. The repository is the only detailed source.

## 6. Reading of the open question

**What WasmMakie shows.** A compatible library that covers ordinary 2D plots is a few thousand lines when it copies Makie's tick, layout and colour code. Glyph metrics from FreeType can be turned into tables in native Julia before compiling, so the compiled code never calls FreeType. A twin backend on real Makie turns "keep two libraries consistent" into automatic comparisons.

**What it leaves open.** WasmMakie avoids `ComputePipeline` by having no graph, so it gives no evidence on how to type a reactive graph. It has no picking, zoom, pan or hover (the audit lists them as outside the library). Its inputs are numeric vectors only.

**Structural edits (inferred).** WasmMakie's own examples fix the figure's structure in the compiled function. Still, its model fits the plot view's needs better than tracing does: plot kinds are integer codes and every figure is rebuilt on each update. A compiled function could therefore read a declaration held as data (which plot kind, which column for each role) and build the figure from it. Remapping a column, switching plot type and adding a layer would then be changes of data, and nothing would be recompiled. All plot types that an export can switch to must be compiled in; the 195 KB figure above already contains four.

**What a compatible library for the plot view would have to contain (inferred from the gaps above):**

1. A typed declaration of a figure, and a function from declaration plus data to drawing primitives.
2. For each supported plot type, a struct of concrete fields and the conversion of data into it, including a colour for each point and colormaps, which WasmMakie lacks.
3. Axis logic: limits, linear and logarithmic scales, tick finder, tick format. WasmMakie's copies of Makie's code cover the linear case.
4. Layout: the GridLayoutBase subset, legends and colorbars.
5. Text: metric tables for the fonts and characters an export uses, generated at export time while FreeType is available, and the line layout. The 97-character table is too small for scientific labels (Greek letters, superscripts, units), so the table must be built from the export's actual text or cover whole fonts. The plan's Rust renderer may be able to supply metrics instead; that belongs to the renderer study.
6. Output as primitives for the plan's wgpu renderer. WasmMakie's Canvas 2D layer does not fit there.
7. Interaction: zoom, pan, picking. WasmMakie has none to copy.
8. A decision on updates: rebuild everything, as WasmMakie does, or update incrementally. Rebuilding costs a few milliseconds for small figures by WasmMakie's own numbers; nothing in the repository measures large data.

**Is the hybrid workable (inferred)?** WasmMakie is itself a hybrid of this shape: real Makie natively (CanvasMakie) and a compatible library in the browser, joined by shared drawing code and by automatic comparisons. That supports the hybrid. Two costs remain visible in the repository. First, every Makie version change is manual porting across about 20 files. Second, the compatible library covers only what was rewritten: a user recipe or a `convert_arguments` method that works in the live environment has no counterpart in the export unless the export first reduces the plot to basic plot types natively. In the plan, Grafico's declaration is the natural place to draw that line: the export supports the plot types and mappings that Grafico can declare, and nothing else.

**Reuse.** The files worth taking or comparing with are the copies in `src/vendor/` (ticks, tick format, linear tick finder, contours, text layout) and `src/core/layout.jl`, because they already carry the rewrites that WasmTarget needs. They are MIT-licensed and each records its origin.
