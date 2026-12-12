# Rerun

**Recommendation: learn from it, in all three areas.** For the renderer, `re_renderer` is the closest existing example of what the plan describes: one Rust code base on wgpu that draws points and lines natively and in a browser. It can be used as a library, so a first prototype of the plot renderer can be built on it, but it has no text and no axes, and its API changes with every release, so the plan should copy its techniques before it depends on it. For embedding, the Rerun web viewer is the whole application in one canvas, and a page cannot embed one view of it; its JavaScript API is still a good model for what a host page controls. For the catalog, the segment table (one row per recording, one column per property) confirms the plan's "properties as columns", but layers are files added by hand and Rerun has no recomputation, no derivation graph and no groups.

Studied: commit `52ec6e7` of 2026-11-21 (version `0.44.0-alpha.1+dev`); the latest release is 0.43.2 of 2026-11-13. Each claim is marked **(S)** read in source, **(D)** read in the documentation inside the repository, or **(I)** inferred. Paths are relative to <https://github.com/rerun-io/rerun>.

## 1. The renderer

Layers, from the bottom (S: `ARCHITECTURE.md`, `Cargo.toml`):

```
wgpu 30            graphics API over Vulkan, Metal, D3D12, OpenGL, WebGL and WebGPU
re_renderer        points, lines, rectangles (images), meshes, picking, outlines
egui 0.37 + eframe all panels, text, widgets; egui_plot draws plot axes
re_view_*          one crate per kind of view; each builds draw data for re_renderer
re_viewer          the application
```

- **One code base, two targets.** The viewer is compiled to WebAssembly for the browser. In a browser it uses WebGPU when available and otherwise WebGL 2 (S: `crates/ui_tools/re_renderer/src/device_caps.rs`, `ARCHITECTURE.md`). The renderer has two *capability tiers*, fixed sets of features: `Limited` (WebGL and old OpenGL) and `FullWebGpuSupport`. Code checks the tier, never single features (S). The WebAssembly build uses one thread (D: `ARCHITECTURE.md`).
- **Points and lines.** Each point or line segment is a rectangle made in the vertex shader from the vertex index; no vertex buffer is sent. Positions, colours and sizes are sent as *data textures*, textures used as arrays, because WebGL cannot read plain buffers in a vertex shader. All points of a batch are one draw call (S: `src/renderer/point_cloud.rs`, `src/renderer/lines.rs`). Line joints and arrow caps are cut out in the fragment shader (S).
- **Limits.** One data texture holds at most `min(D, 16384) × D` elements, where `D` is the largest texture side of the device (S: `src/allocator/data_texture_source.rs`); with `D = 8192` that is about 67 million (I). The renderer assumes that data may change every frame and has no level of detail of its own (D: README; I: no such code found).
- **Large time series are reduced before drawing.** The time series view groups samples into buckets of fixed width on the time axis (average, min, max and others) when many samples fall on one pixel, then draws the result with `re_renderer` lines; `egui_plot` draws the axes (S: `crates/views/re_view_time_series/src/aggregation.rs`, `line_visualizer_system.rs`).
- **Picking and highlights** are draw phases: a picking layer writes object ids to a texture that is read back, and outlines are a separate pass (S: `src/draw_phases/`).
- **No text.** `re_renderer` draws no glyphs; all labels and axes come from egui (S: no text code in the crate).
- **Usable as a library: yes, with costs.** The README says "it can be used standalone", the crate is on crates.io, and it depends on neither `re_viewer`, the data store, egui nor a window library (S: `crates/ui_tools/re_renderer/Cargo.toml`; it uses only egui's colour type). `crates/ui_tools/re_renderer_examples` has eight programs (2D, multiview, picking, a point cloud benchmark) that run natively and on the web with winit (S). The costs: it always pulls in `re_video` and about ten small `re_*` crates (S), and every release may break the API (D: `RELEASES.md`).

## 2. Embedding the web viewer

| Way | What the host gets | Checked |
| --- | --- | --- |
| `<iframe>` on `app.rerun.io/version/…/?url=…` | A URL only; the page cannot control the viewer | D: `docs/content/viewer/integrations/embed-web.md` |
| npm `@rerun-io/web-viewer` 0.43.2 | A `WebViewer` class that creates a `<canvas>` in a parent element | S: `rerun_js/web-viewer/index.ts` |
| npm `@rerun-io/web-viewer-react` | A React component; each event is an `on…` prop | S: `rerun_js/web-viewer-react` |
| Notebook widget `rerun-notebook` | Built on anywidget; works in Jupyter, Colab and marimo | S: `rerun_notebook/pyproject.toml`; D |
| Gradio component | The same web viewer | D |

The host page can (S: `index.ts`): start and stop the viewer; open and close recordings by URL; push recording or table bytes from the page with `openChannel().sendRrd()` and `sendTable()`; set the time cursor and play state; read the state (recordings, views, timelines); read the selection; listen to `selection_change`, `time_update`, `timeline_change`, `play`, `pause` and `recording_open`; read and write the blueprint as JSON; show or hide the four panels; take a screenshot; list and run the viewer's commands by id; choose `renderBackend` (`webgpu` or `webgl`), `memoryLimit` and `theme`. The methods that drive the viewer are marked experimental (D: package README).

Limits:

- The unit of embedding is the whole viewer. To show one view, the host hides the panels and sends a blueprint with one view (I). Two figures on a page are two viewers, each with its own WebAssembly memory (I).
- The npm package is 72 MB unpacked (checked on the npm registry for 0.43.2).
- A WebAssembly process can use 4 GiB; the viewer limits itself to 2.5 GB and then drops the oldest data (D).
- The web viewer sends usage data to Rerun unless the host passes `analytics: "off"` (D: package README).

## 3. The data path

- **Arrow everywhere.** A *chunk* is an Arrow table with one row-id column, one column per timeline and one column per component; each cell is a list of values. Chunks are the unit of logging, transport, storage and query (D: `docs/content/logging-and-ingestion/chunks-and-rrd/chunks.md`).
- **Three ways in** (D: `docs/content/reference/grpc.md`, `rrd-format.md`): the SDK streams chunks over gRPC (`MessageProxyService`) to a viewer or a proxy; an `.rrd` file is the same messages appended one after another, with an optional footer that lists every chunk with its byte offset, time range and components, so a reader fetches only the chunks it needs; and the catalog server (`RerunCloudService`) answers `FindChunks` (which chunks can hold this content, these segments, this time range) and then `FetchChunks`. The browser reaches gRPC through gRPC-Web (S: `tonic-web` and a fork of `tonic-web-wasm-client` in `Cargo.toml`).
- **Two queries drive all drawing** (D: `data-model/latest-at.md`). A *latest-at* query returns, for one entity, the newest value of each component at or before a time. A *range* query returns all values in a time range, which is what a plot uses. Both run in the viewer on its in-memory store (`re_chunk_store`, `re_query`).
- **The viewer redraws from queries every frame** and keeps no per-view copy of the data, with caches for query results (D: `ARCHITECTURE.md`, "Immediate mode").
- **Tables for analysis.** `dataset.reader(index="timestamp")` returns a lazy DataFusion dataframe with one row per index value; `fill_latest_at=True` fills gaps with the last value (D: `query-and-transform/dataframes/dataframe-queries.md`).

Compared with the plan:

| Plan | Rerun | Difference |
| --- | --- | --- |
| `scan(input, range)` returns the visible part | `FindChunks` then `FetchChunks`; `ScanTable`; latest-at and range in the client | The server returns whole chunks, "more than needed"; the client extracts the rows (S: comments in `crates/store/re_protos/proto/rerun/v1alpha1/cloud.proto`). Reduction for display also happens in the client |
| `subscribe(input, draw)` | No subscription for views: each frame queries again. In Rust, a `ChunkStoreSubscriber` receives every store change (S: `re_chunk_store/src/subscribers.rs`). `WatchEvents` reports new and deleted catalog entries; Rerun Hub does not implement it (S: proto comment) | Rerun relies on fast queries of local memory; the plan relies on notices from the host |
| `write(output, value)` | Every edit of the layout appends a row to the blueprint store at the next step of a timeline named `blueprint` (S: `re_viewer_context/src/blueprint_helpers.rs`) | Same idea as the plan's revisions, but only for the layout |
| Data stays in the host; the client maps files | The client holds the data in its own memory | In a browser this caps data at 2.5 GB |

## 4. The catalog model

Rerun's terms (D: `docs/content/query-and-transform/catalog/*.md`):

- A *recording* is one stream of logged data, usually one `.rrd` file.
- A *dataset* is a named collection of recordings. A recording registered in a dataset is a *segment*, with a segment id.
- A *layer* is one registered file of a segment, with a name (`"base"` by default). Layers are immutable; registering another file under the same segment id and a new layer name adds data. Reading a segment returns the union of its layers.
- A *property* is metadata of a whole recording, logged with `send_property()` and stored as static data under the reserved path `/__properties`. The *segment table* has one row per segment and one column per property, and is a DataFusion dataframe that code filters and sorts.
- Inside a recording, an *entity path* such as `/car/lidar/points` names a thing, a *component* is one named column of it (`Points3D:positions`), and a *timeline* is one of several time axes on which every row is placed.
- A *table* entry is a plain Arrow table (stored with Lance) with append, overwrite and upsert.
- Every entry has an id that never changes and a name that can change; dots in names show as folders.

| DataBrowser | Rerun | Where they differ |
| --- | --- | --- |
| Item (id, data, metadata) | Segment | A good match. The segment id defaults to the recording id |
| Metadata, as columns | Properties, in the segment table | A match. Each Rerun value is a list, and a property can be any Rerun type, such as a geographic point |
| `data(item)`, any Julia value | Entity paths × components × timelines | Rerun fixes the shape of data: columns indexed by time. DataBrowser leaves it to the project and normalizes it in Stores |
| Group with members; a group is an item | Dataset | A dataset is flat, is not a segment, and cannot be a member of another. Rerun has nothing like a group `process` |
| Later versions of an item from `process` | Layers | Both add to one id. A layer is registered by hand, has a name, and all layers are merged. A version is computed, replaces the earlier one on screen, and is recomputed when data or code change |
| Derived-from edges, recomputation | None | Rerun stores results; it does not know how they were made |
| Stable id, changeable name | Entry id and name | A match |
| View declarations in the project | Blueprints registered on a dataset, one of them the default | See point 5 |

One more idea worth copying: an *asset* is static data registered once on a dataset and loaded with every segment, such as a calibration (D).

## 5. Views, blueprints and selection

- A *view* has a class (2D, 3D, time series, dataframe, map, graph, tensor, text, bar chart and others; 12 crates in `crates/views`), an origin entity path, and an *entity path filter* that selects what it shows (D: `docs/content/viewer/view-concepts/entity-path-filter.md`). A view is therefore a query plus a class, as in the plan.
- A *blueprint* holds the layout (containers: grid, horizontal, vertical, tabs), each view's class and settings, per-entity overrides and the panel states (D: `docs/content/viewer/blueprints.md`). "If you can modify an aspect of how something looks through the Viewer, you are actually modifying the blueprint" (D).
- **A blueprint is data in the same store format as recordings**: entities, components and a timeline named `blueprint` (S). It is saved as an `.rbl` file, which is an `.rrd`. The JSON form is `{entity path: {archetype: {field: value}}}` (S: `BlueprintJson` in `index.ts`).
- **From code:** Python and Rust have a builder API; C++ can only load `.rbl` files; JavaScript has `getBlueprint` and `setBlueprint` (D: `viewer/blueprints/build-a-blueprint-programmatically.md`; S).
- **Binding:** a blueprint belongs to an application id, and every recording with that id uses it (D). The plan's layouts are objects stored in the workspace; Rerun's are bound by a string.
- **Selection** is one list for the whole viewer. An entry is a recording, table, entity or instance, component, view, container or catalog entry (S: `re_viewer_context/src/item.rs`). It is sent to hosts as `selection_change`. The page that lists what a blueprint controls does not include it (D), so it is not saved (I). A selected entity is highlighted in every view that shows the same entity path; linking different entities across views is listed as a missing feature (D: `docs/content/development/roadmap.md`).

Compared with "Views, windows and layouts": layout as versioned data in the same store as everything else matches. Rerun has no outputs of views other than selection and time, no links between views, no brushes, and no view shown in two windows.

## 6. Extension

- **Rust only** (D: `docs/content/viewer/extend/extend-ui.md`). Three levels: wrap the viewer in your own eframe application and add egui panels (`examples/rust/extend_viewer_ui`); add a visualizer, with an optional GPU renderer, to a built-in view (`examples/rust/custom_visualizer`); or add a view class (`examples/rust/custom_view`).
- A view class implements the `ViewClass` trait, whose `ui` method receives an `egui::Ui` (S: `re_viewer_context/src/view/view_class.rs`). An extension is compiled into a custom viewer binary; nothing loads into a running viewer (I).
- "Expect code implementing custom extensions to break with every release" (D).
- Python and JavaScript can log custom data, write importers for file formats, build blueprints and react to events; they cannot draw (D).
- The roadmap lists "a composable Viewer toolkit" for the medium term and says the team is "working on adding web views to the Viewer" (D).

## 7. Licence, releases, limits

- **Licence:** MIT or Apache-2.0 for the whole repository: SDKs, viewer, `re_renderer`, the npm packages and the local catalog server (S: `LICENSE-MIT`, `LICENSE-APACHE`).
- **Commercial:** Rerun Hub, a hosted catalog with several users that reads recordings from object storage. It serves the same catalog API (D: `docs/content/hub.md`).
- **The open-source catalog server** (`rerun server`) keeps the catalog in memory: datasets created from code and their ids are lost on restart, only local files can be registered, and directories are read once at startup (D: `catalog/oss-server.md`).
- **Releases:** `RELEASES.md` says every two weeks; the changelog shows 0.40 to 0.43 one week apart, from 2026-10-21 to 2026-11-11 (S). Every release is a minor version and may break APIs. A viewer reads `.rrd` files from version 0.23 on (D).
- **No Julia SDK.** The SDKs are Python, Rust and C++, with a C API (`crates/top/rerun_c`) under the C++ one (S).

## What this means for the plan

- **Text and controls need a second library.** The plan wants one portable renderer to draw the plot, its panel and its controls. Rerun reaches that with two libraries in one binary: `re_renderer` for data and egui for everything else. A wgpu plot renderer without a GUI library has to solve text itself.
- **The WebGL tier is the reason for data textures.** If exports must run in browsers without WebGPU, the same constraint applies to the plan's renderer from the first day.
- **Reduce in the host.** Rerun reduces time series in the client because the client holds the data. The plan's `scan` can ask the host for the reduced range and avoid the browser's memory limit.
- **Rerun is no precedent for a native wgpu surface beside HTML in one window.** Its native viewer has no HTML, and its web viewer is one canvas.
- **"Close to the item model" holds for segments and properties only.** Layers and datasets differ from versions and groups, as the table in point 4 shows.
