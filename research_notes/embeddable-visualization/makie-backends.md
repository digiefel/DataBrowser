# Makie backends: `ComputePipeline`, WGLMakie and Bonito

**Recommendation: interoperate with Makie in the live case, and do not compile Makie for exports.** In the live case, write a new Makie backend in Julia whose only output is a stream of typed messages to the Rust renderer. It attaches where GLMakie and WGLMakie attach: one extra node per primitive plot in the plot's `ComputeGraph`, which lists the computed attributes it reads and is told which of them changed. Makie, FreeType, ticks and layout keep running in the Julia host, so nothing in Makie needs to compile. For exports, the same message format is the contract: a typed library that compiles (or a figure lowered ahead of time, as `examples/offline` does) has to emit the same messages. The open question therefore changes from "compile Makie?" to "what else can emit the primitive stream?". The reasons: the seam already exists and is small (11 plot types), WGLMakie's wire format is tied to JavaScript and Three.js, and `ComputePipeline` chooses its types while it runs, which a static compiler cannot follow.

Versions read (pinned by `lib/Grafico/examples/offline/Project.toml` and `bench/Manifest.toml`): Makie 0.24.16 (`~/.julia/packages/Makie/dVJIx`), ComputePipeline 0.1.8 (`ComputePipeline/E2l50`), WGLMakie 0.13.16 (`WGLMakie/Nho3x`), GLMakie 0.13.16 (`GLMakie/r7t5p`), Bonito 5.3.0 (`Bonito/OScUm`), FreeTypeAbstraction 0.10.8 (`FreeTypeAbstraction/GGCCW`). Paths below are relative to those folders. "Checked" means I read the code; "inferred" means I conclude it from code I read. I ran nothing.

Upstream sources: [Makie.jl](https://github.com/MakieOrg/Makie.jl) holds Makie, GLMakie, WGLMakie and ComputePipeline as subfolders; [Bonito.jl](https://github.com/SimonDanisch/Bonito.jl); [FreeTypeAbstraction.jl](https://github.com/JuliaGraphics/FreeTypeAbstraction.jl).

## 1. What a backend receives

- **Eleven primitive plot types.** `Makie/src/compute-plots.jl:573-576` defines `PrimitivePlotTypes = Union{Scatter, Lines, LineSegments, Text, Mesh, MeshScatter, Image, Heatmap, Surface, Voxels, Volume}`. Every other plot is a recipe that creates child plots until only these remain. (Checked.)
- **A backend walks the plot tree.** `GLMakie/src/plot-primitives.jl:9-31` (`Base.insert!`) calls `draw_atomic` for a plot without children and recurses otherwise. `WGLMakie/src/serialization.jl:232-245` (`serialize_plots`) does the same. (Checked.)
- **Each plot owns a `ComputeGraph`** (`plot.attributes`), a graph of named values. Makie fills it with backend-neutral computed attributes: `calculated_attributes!` per type (`compute-plots.jl:986-1104`), camera matrices copied from the scene's graph (`register_camera!`, `compute-plots.jl:871-873`, `camera/camera.jl:352`), and shared helpers in `Makie/src/backend-functionality.jl` (clip planes `:300`, line patterns `:12`, heatmap and surface transforms `:43`, `:115`). (Checked.)
- **The backend adds its own last node** and names the attributes it reads. Examples (checked):
  - Scatter, WGLMakie (`plot-primitives.jl:278-292`): `positions_transformed_f32c` (positions after the axis transform, as `Float32`), `vertex_color`, `uniform_color`, `uniform_colormap`, `uniform_colorrange`, `nan_color`, `highclip_color`, `lowclip_color`, `converted_rotation`, `quad_scale`, `quad_offset`, `sdf_uv` (where the marker sits in the atlas, a shared texture of marker and glyph shapes), `sdf_marker_shape`, `strokewidth`, `strokecolor`, `glowwidth`, `glowcolor`, `depth_shift`, `markerspace`, `visible`, `transform_marker`, `model_f32c` (the model matrix), `marker_offset`, `uniform_clip_planes`, `uniform_num_clip_planes`.
  - Lines, WGLMakie (`plot-primitives.jl:731-737`): `positions_transformed_f32c`, `line_color`, colormap and range, `linecap`, `joinstyle`, `uniform_linewidth`, `uniform_pattern`, `uniform_pattern_length`, `space`, `scene_origin`, `model_f32c`, `depth_shift`, `transparency`, `visible`, clip planes.
  - GLMakie reads nearly the same names and maps them to shader names with a `Dict` (`GLMakie/src/plot-primitives.jl:320-411` for Scatter, `:683-752` for Lines), and always adds `resolution`, `projection`, `projectionview`, `view`, `eyeposition` (`:219-222`).
- **How a backend learns of a change.** The last node is a `register_computation!` callback with three arguments: the input values, a named tuple `changed` with one `Bool` per input, and the previous output. On the first call it builds the render object; later it updates only the changed inputs. GLMakie: `register_robj!`, `plot-primitives.jl:243-257`, with `update_robjs!` at `:79`. WGLMakie: `create_wgl_renderobject`, `plot-primitives.jl:118-134`, with `plot_updates` at `:93-116`. (Checked.)
- **The graph is lazy, so the backend must ask.** Nothing runs until the node's value is read. GLMakie reads every visible plot's `gl_renderobject` once per frame (`GLMakie/src/screen.jl:1072-1085`, `poll_updates`). WGLMakie runs a loop that reads every plot's `wgl_renderobject` and then sleeps 10 ms (`WGLMakie/src/display.jl:99-140`). (Checked.)
- **Besides plots, a backend handles scenes**: viewport, background color, clear flag, camera, lights, visibility, child scenes (`WGLMakie/src/serialization.jl:184-230`), plus plot insertion and deletion (`display.jl:478-562`), picking and events (section 3). (Checked.)

## 2. `ComputePipeline`

The plan's description is correct. Checked in `ComputePipeline/src/ComputePipeline.jl`:

| Plan says | Source |
| --- | --- |
| `Dict{Symbol, Input}`, `Dict{Symbol, Computed}` | `ComputeGraph`, lines 218-220 |
| node values in untyped `RefValue` | `Computed.value::RefValue`, line 42 |
| `value::Any` for inputs | `Input.value::Any`, line 177; its converter is `f::Function`, line 178 |

More that matters for compilation (checked):

- **Edges are untyped too.** `ComputeEdge` holds `callback::Function`, `inputs::Vector{Computed}` and `outputs::Vector{Computed}` (lines 84-97).
- **Types are chosen at the first run.** The first `resolve!` of an edge builds a `TypedEdge` (lines 70-76) whose type parameters are the concrete types of the input values, and it does so through `Base.invokelatest` (line 120). The types of the outputs are whatever the callback returned that first time (lines 139-168). Later runs call the typed edge (lines 625-645, 663-680). A static compiler has no fixed type to compile against here; it would need the runtime values. (Types: checked. Consequence: inferred.)
- **The graph changes while it runs.** Backends and recipes add nodes after the plot exists (`register_computation!`, `map!`, `alias!`, `add_input!`); nodes can be deleted (`delete!`, line 1234; WGLMakie does it at `display.jl:526-531`). Node names are `Symbol`s looked up in the dictionaries.
- **Attribute types may change.** Makie stores recipe attributes as `Ref{Any}` with the comment "Make sure it can change type" (`Makie/src/compute-plots.jl:614`). A color can be a number array, a color array or one color, and backends branch on that at run time (`WGLMakie/src/plot-primitives.jl:40-58`).
- **Change notice outside the graph**: `ComputeGraph.onchange::Observable{Set{Symbol}}` and a `Dict{Symbol, Observable}` (lines 223-224) turn node changes into Observables. An Observable is Makie's older value-with-listeners type.

What this means: the dynamic parts are the design, so "compiling Makie" means compiling a dictionary-based interpreter of closures whose types appear at run time, plus every recipe. Overlays (replacement methods given to the compiler) would have to replace the graph itself. Tracing one built figure avoids this because all types are known by then, which is what `examples/offline` does; it cannot cover edits that change the figure's structure. (Inferred.)

## 3. WGLMakie: what goes to the browser and what returns

- **Scene format** (`serialization.jl:184-230`): a nested dictionary with `viewport`, `backgroundcolor`, `clearscene`, `camera`, light values, `plots`, `children`, `uuid`. Values that can change are sent as Bonito Observables. The camera is one Observable carrying `[view, projection, resolution, eyeposition]` (`:253-276`). (Checked.)
- **Plot format**: a dictionary with `plot_type` (only three kinds exist in JavaScript: `Mesh`, `Scatter`, `Lines`; `plot-primitives.jl:4-6`), `uuid`, `visible`, `zvalue`, `space`, `uniforms`, vertex and per-instance buffers as flat typed arrays, and for Mesh and Scatter the full GLSL shader source text, `vertex_source` and `fragment_source` (`shader-abstractions.jl:44-97`; shader files in `WGLMakie/assets/`). Lines get no shader text from Julia; `javascript/Lines.js:29` and `:725` generate it in the browser. (Checked.)
- **Updates**: each plot has one Observable, `updater`. The Julia side pushes a list of `[name, value]` pairs for the inputs that changed (`plot-primitives.jl:93-134`); an array of equal elements is sent as one value and a length (`:105-107`). JavaScript applies them in `Plot.update` (`javascript/Plots.js:111`). New and removed plots are sent as JavaScript calls `WGL.insert_plot` and `WGL.delete_plots` (`display.jl:478-562`). (Checked.)
- **Events to Julia**: the canvas listeners in `javascript/WGLMakie.js:368-487` send `mouseposition`, `mousedown`, `mouseup`, `scroll`, `keydown`, `keyup` and `resize` through one Observable, `comm`. `events.jl:55-125` writes them into Makie's `scene.events`. (Checked.)
- **Picking** (which plot and element is under a pixel): Julia asks, the browser renders ids and answers. `picking.jl:2-12` and `:36-50` call `Bonito.evaljs_value`, a blocking round trip; the JavaScript side is `WGLMakie.js:853-1022`. (Checked.)
- **What needs Julia.** 2D pan, zoom and rectangle zoom are Julia methods on `scene.events` (`Makie/src/makielayout/interactions.jl:159-380`); new limits then produce new ticks, new text and new camera matrices in Julia. Hover inspection (`DataInspector`) is Julia code that calls `pick_sorted` (`interaction/inspector.jl:312`), so every hover is a round trip. (Checked.)
- **What runs in JavaScript.** Drawing; a 3D orbit camera, only when no Julia connection exists (`javascript/Camera.js:67-70`); `ToolTip`, a click popup filled by a user-written JavaScript function (`picking.jl:160-187`); and sliders, menus, buttons and text boxes, which WGLMakie replaces with HTML widgets (`html-widgets.jl:71-676`). There is no 2D pan or zoom in JavaScript. (Checked.)

## 4. Bonito's role, and whether another renderer can consume the stream

Bonito is the transport and the page: sessions, a WebSocket, HTML nodes, and Observables mirrored between Julia and JavaScript. Messages are MsgPack, gzip-compressed (`Bonito/src/serialization/protocol.jl:2-19`), with extension types for typed arrays, Observables, DOM nodes and JavaScript code (`serialization/msgpack.jl:7-104`). (Checked.)

The stream is not a usable seam for a Rust renderer as it is, for three reasons (checked facts, inferred conclusion):

1. The protocol includes `EvalJavascript` messages (`protocol.jl:4`). WGLMakie uses them for scene setup, plot insertion and deletion, and picking. A receiver must run JavaScript.
2. The payload carries GLSL ES source and Three.js constant names such as `"LinearFilter"` and `"RGBAFormat"` (`WGLMakie/src/serialization.jl:28-56`). wgpu needs its own shaders.
3. WGLMakie's Julia half needs a Bonito `Session` for the glyph atlas bookkeeping (`plot-primitives.jl:296-311`).

What is reusable is the Julia half as a model, and partly as code: `serialize_three(scene, plot)` returns a plain dictionary without a browser, and `lib/Grafico/examples/offline/lower-scene.jl:91` already calls it that way. A new backend can copy the structure of `WGLMakie/src/plot-primitives.jl` (about 750 lines) and replace shader text and Three.js names with typed messages. I found no existing Makie backend that draws in another process without JavaScript. (Inferred; I did not search beyond the installed packages.)

## 5. Text

- **Layout is in Makie, in Julia.** One computation turns strings into per-glyph arrays: `glyphindices`, `font_per_char`, `glyph_origins`, `glyph_extents`, `text_color`, `text_rotation`, `text_scales` and more (`Makie/src/basic_recipes/text.jl:318-368`). Line breaking and alignment are in `layouting/text_layouting.jl:20-150` and use glyph advances from FreeTypeAbstraction (`:1`; `FreeTypeAbstraction/src/types.jl:219-246`, `FT_Load_Glyph`).
- **Glyph images are made in Julia.** `Makie/src/utilities/texture_atlas.jl:376-404` renders a glyph with FreeType, turns it into a signed distance field (an image that stores the distance to the outline, so one image serves all sizes) and packs it into a 2048 px atlas.
- **What the backend receives for Text**: per-glyph positions, scales, rotations, colors and atlas coordinates, drawn with the same shader as Scatter (`WGLMakie/src/plot-primitives.jl:5`, `:344-371`). WGLMakie sends glyph hashes plus the images of glyphs the browser has not seen yet (`:321-342`; `Makie/src/utilities/texture_atlas.jl:786-804`). (All checked.)

Live, FreeType is therefore no obstacle: it runs in the host and the renderer only gets quads and atlas patches. Without Julia, layout needs glyph advances from another source: metrics exported with the figure, or a Rust font library inside the renderer. (Inferred.)

## 6. Axis, ticks, layout and legends

They reach a backend only as primitives. `Axis` builds its background with `poly!`, grid and ticks with `linesegments!`, labels and titles with `text!` (`Makie/src/makielayout/blocks/axis.jl:196-526`, `makielayout/lineaxis.jl:280-519`). GridLayout only computes rectangles that become scene viewports and positions. GLMakie and WGLMakie contain no axis or legend drawing code; WGLMakie's only block-specific code is the HTML widgets of section 3. (Checked for Axis; inferred for Legend and Colorbar from the same pattern.)

The cost is that tick finding, tick label formatting, layout and limits are Julia code outside the primitive stream. A renderer that zooms without Julia must either re-implement them or show stale ticks. `examples/offline` rejects axis changes for this reason (its README, "Changing axis settings is explicitly rejected").

## 7. Reading of the open question, and the simplest live path

**Live.** Attach a Julia backend at the seam of section 1. Per primitive plot it registers one node, reads the same computed attributes as WGLMakie, and on each change sends `(plot id, attribute name, typed buffer)`. Scenes send viewport, camera matrices and clear color. Events return as plain messages written into `scene.events`; picking returns an id and index. The Rust side needs about six draw paths (sprites for Scatter and Text, lines, mesh, image and heatmap, surface, volume and voxels), written once in WGSL. Large buffers can go through the shared memory-mapped files the plan already describes. (Proposal, built on checked facts.)

Three things to settle for this path:

- **Latency.** Every pan, zoom and hover goes to Julia and back. A local socket makes this cheap, but the renderer should also apply the camera change itself at once and let Julia's ticks arrive a frame later. Makie has no such split today. (Inferred.)
- **Polling.** Both existing backends poll the lazy graph. A push design can listen to `ComputeGraph.onchange` and resolve only then. (Field checked; the design is a proposal.)
- **Internal names.** Attribute names such as `positions_transformed_f32c` are Makie internals and changed in the 0.24 rewrite; the backend must pin Makie versions. (Inferred.)

**Exports.** Compiling Makie is the weakest option: the graph, the recipes, `Ref{Any}` attributes, FreeType and the tick code would all have to compile. A compatible library that emits the same primitive messages keeps the renderer identical in both cases and limits the "two libraries" problem to one testable rule: for the same declaration, both must emit the same messages. Grafico is the natural place for it, since it already holds the declaration. A hybrid also fits the contract: freeze what Makie computed (ticks, layout, glyph positions) and compile only data mappings, which is what `examples/offline` proves for Lines and Scatter.

**Points that differ from the plan.**

- "Frozen ... keeps interactions such as zoom and hover": Makie offers no 2D zoom or hover without Julia. They must be built in the renderer, with tick finding and text layout.
- "WGLMakie's browser renderer" cannot be reached from Rust through Bonito; only its Julia half is reusable.
- The plan's `ComputePipeline` description is right but leaves out `TypedEdge`: after the first run each edge is typed, so the graph is fast in Julia, and still not statically compilable.
