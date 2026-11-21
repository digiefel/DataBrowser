# Typst HTML export as a host for embedded views

**Recommendation.** Use Typst as planned, with one division of work: DataBrowser prepares files, and
Typst only places them. Before `typst compile`, a DataBrowser export tool writes into the document's
folder a JSON file that lists the figures, one picture per figure, the view script, and the
WebAssembly kernel as base64 text. A small Typst package `db` reads these files. For PDF it places the
picture; for HTML it emits `<db-view address="…">` with the picture inside as a fallback, plus one
`<script type="module">` and the kernel as inline text. I tested every part of this on Typst 0.15.1,
and the output is one HTML file. The reasons: Typst can already emit any element, attribute and
script; Typst cannot start Julia or reach the network, so it cannot make the figure itself; and the
same `db.figure` call serves both outputs. The risks are that HTML export is experimental, that it
needs a feature flag, and that the Typst team plans "safety levels" that may block `<script>` by
default.

Each claim is marked **tested** (run on Typst 0.15.1, macOS), **docs** (read in official pages) or
**inferred**. I opened no output in a web browser, so "the script runs" is inferred from the HTML.

## 1. State of HTML export in Typst 0.15.1
- Turn it on with `--features html` or `TYPST_FEATURES=html`, then `--format html` or an output file
  ending in `.html` (docs, tested). Every compile prints a warning: "html export is under active
  development and incomplete … do not rely on this feature for production use cases" (tested).
- The output is always one complete HTML file. Output of a *fragment*, a piece of HTML to paste into
  another page, is planned and not built (docs: <https://typst.app/docs/reference/html/>).
- Typst writes no CSS, except a style sheet for math. Text, headings, lists, tables, figures,
  footnotes, references and bibliography become semantic HTML; equations become MathML; `image`
  becomes `<img>` with the file inlined as a `data:` address (tested). Page layout elements are
  dropped: `box(width: 2cm, fill: red)` became an empty `<span>` (tested).
- A second experimental format, *bundle* (`--features html,bundle --format bundle`), writes a folder:
  `document("index.html")[…]`, `document("paper.pdf")[…]` and `asset("view.js", bytes)` produced an
  HTML page, a PDF and a script file from one compile (tested).
- Roadmap: the tracking issue <https://github.com/typst/typst/issues/5512> gives no date for removing
  the flag. Done: `target`, `html.elem`, typed `html.*` functions, `html.frame`, single-file and
  folder output, links, watch mode. Open: fragment output, the final shape of `target`, CSS, and
  "Safety: define safety levels; enforce safety depending on level (e.g. no `<script>`)" (docs).

## 2. Arbitrary elements, custom elements, scripts, inline WebAssembly
All tested. `html.elem(tag, attrs: (…), body)` emits any element, including a *custom element*, an
HTML tag with a hyphen whose behaviour a script defines:

```typst
#html.elem("db-view", attrs: (address: "iv-overview"))
#html.elem("script", attrs: (type: "module"), read("view.js"))
```

`typst compile --features html doc.typ doc.html` writes, inside `<body>`:
```html
<db-view address="iv-overview"></db-view><script type="module">if (1 < 2 && "a" != '</b>') { customElements.define("db-view", class extends HTMLElement {}); }
</script>
```

- The script text is written unescaped, as a browser requires. A script that contains the text
  `</script>` is a compile error, so the tool that prepares the script must avoid that text.
- `html.script(type: "module", "…")` and `html.style("…")` are typed forms with a string body.
  `<template>`, `<slot>`, and `data-*`, `style` and `onclick` attributes all pass through.
- A custom element can hold Typst content: `html.elem("db-view")[#html.frame(image("iv.svg"))]`
  puts an inline `<svg>` inside `<db-view>`.
- Inline WebAssembly: `html.elem("script", attrs: (type: "application/wasm", id: "db-kernel"),
  read("kernel.b64"))` wrote 8 MB of base64 text into the HTML in 0.04 s. Typst has no base64
  function; an encoder written in Typst code took 0.5 s for 300 KB, so the export tool should write
  that file. The browser script decodes the text and instantiates it (inferred).

## 3. One source, a picture for PDF and an element for HTML
`target()` returns `"paged"` for PDF, PNG and SVG and `"html"` for HTML; it needs `context`. Tested:

```typst
#let figs = json("figures.json")   // written by DataBrowser before the compile
#let figure(name) = [
  #metadata((kind: "db-figure", address: name)) <db-ref>
  #context if target() == "html" {
    html.elem("db-view", attrs: (address: name))[#html.frame(image(figs.at(name).image))]
  } else {
    image(figs.at(name).image)
  }
]
```

- `typst compile doc.typ doc.pdf` without the flag works, because Typst never evaluates the `html`
  branch. Evaluating `html.elem` without the flag gives the error "unknown variable: html".
- `html.frame(content)` lays out its content as in a page and writes it as inline SVG; a picture
  inside it is inlined as a `data:` address. The picture inside `<db-view>` is a fallback, visible
  before the script runs and when scripts are off (inferred).

## 4. How the package resolves `#db.figure("name")`
- **A file written by an external tool (recommended).** `json("figures.json")`, `image(path)`,
  `read(path)` and `read(path, encoding: none)` for bytes (tested). A missing figure name or file is
  a compile error at the call.
- **`sys.inputs`.** `typst compile --input mode=x` gives the document the string `"x"` under
  `sys.inputs.mode` (tested). Values are strings, which suits a path or a switch.
- **A WebAssembly plugin.** `plugin("file.wasm")` loads a module, and its exported functions take
  and return bytes. A plugin runs isolated: no files, no printing, no network, and functions must be
  pure (docs: <https://typst.app/docs/reference/foundations/plugin/>). The module must follow Typst's
  own protocol: a plain module gave "plugin does not export its memory" (tested; I built no working
  plugin). A plugin can compute, for example base64, but it cannot ask the workspace for anything.
- **What Typst cannot do.** No network: `read("https://…")` is treated as a file path and fails
  (tested). No files outside the project root, which `--root` sets: `read("/etc/hosts")` resolves
  inside the root (tested). No process start (docs). Therefore the export tool must, before the
  compile: find the figures the document uses (section 5), draw each with CairoMakie, write
  `figures.json`, and for HTML write the view script and the kernel as base64.
- **Julia blocks.** Typst cannot run Julia. `typst eval` returns the text of every Julia code block
  (section 5), so the tool can run them and write their values to a file that the package reads.
  The reactive part runs in the browser kernel or the Julia host, outside Typst (inferred).

## 5. Extracting the figures a document uses
Tested. `db.figure` places `metadata((kind: "db-figure", address: name)) <db-ref>`, an invisible
element with a label. One command lists them:

```
$ typst eval 'query(<db-ref>).map(it => it.value)' --in doc.typ
[{"kind":"db-figure","address":"iv-overview"}]
```

- In 0.15.1 `typst query doc.typ "<db-ref>" --field value` still works but prints "the `typst query`
  subcommand is deprecated" and points to `typst eval`.
- The query runs before `figures.json` lists the figure, so use `figs.at(name, default: none)` (inferred).
- Julia blocks: `typst eval 'query(raw.where(lang: "julia")).map(it => it.text)' --in doc.typ`
  returned `["x = 1", "y = 2"]`.
- `typst compile --deps -` prints every file the compile read, as JSON:
  `{"inputs":["view.js","figures.json","doc.typ","iv.svg","db.typ","k.wasm"],"outputs":["doc.html"]}`.

## 6. Tanim, and the project that matches the plan's description
- Tanim (<https://github.com/liquidhelium/tanim>, `cargo install tanim-cli`) does not embed HTML or
  SVG. Its README says it renders "Typst documents into a video file, by varying a numerical
  variable over a range of frames": the document reads `sys.inputs.at("t")`, Tanim compiles one PNG
  for each value of `t` with Typst linked in as a library, and FFmpeg joins the frames into an MP4
  (docs; not run). It shows that `sys.inputs` is the usual way for a tool to drive a document.
- Typstage (<https://typst.app/universe/package/typstage>,
  <https://forum.typst.app/t/typstage-animated-html-presentations-from-a-single-typst-file/9729>) is
  the closer prior art. It needs Typst 0.15. One source gives a self-contained HTML presentation,
  PDF slides and a handout: Typst writes each slide into the HTML as SVG, and a small script in the
  same file animates it. The author reports 1.1 MB for 12 text slides, and a Firefox difference in
  measuring SVG `<use>` elements (docs; I did not read its source).

## 7. Watch mode and incremental compilation
- `typst watch doc.typ doc.html` recompiles when the source or any file it read changes. Tested:
  after I rewrote `figures.json`, and then `iv.svg`, the new `doc.html` was on disk about 120 ms
  later; Typst reported the compile itself as 3.5 ms. Typst reuses results between compiles (docs).
- For HTML, watch mode also serves the page on a local port (`--port`) and adds a script that
  reloads the page after each compile; `--no-serve` and `--no-reload` turn these off (docs).
- A reload replaces the whole page, so each view loses its zoom and selection unless it keeps them
  elsewhere (inferred). A document as a live layout therefore needs two layers: Typst recompiles
  when the text or the list of figures changes, and each `<db-view>` receives data changes directly
  through the runtime interface, with no recompile (inferred).

## Points that differ from the plan
- The plan's prior-art table says "Tanim already embeds prepared HTML and SVG from Typst". Tanim
  makes video; Typstage is the project that embeds SVG and a script in one HTML file.
- "Julia blocks are reactive computations" cannot happen inside Typst. Typst gives the tool the
  text of the blocks and shows values that the tool wrote to a file.
- "Whether a document can embed a script and inline WebAssembly": yes in Typst 0.15.1 (tested as
  emitted HTML). The planned safety levels are the open risk.
