# Perspective

Studied: Perspective 5.9.4 (released 20 November 2026), source at commit `95535bc` of <https://github.com/perspective-dev/perspective>, and the documentation in its `docs/md` folder. "Checked" below means read in that source or those docs. "Inferred" means my own conclusion. No code was run.

**Recommendation: learn from it, and keep interoperation possible; do not build the table view on it.** Perspective is a complete product: a query engine, a wire protocol, a viewer with its own settings panel, and a layout of panels. Each of these overlaps a piece that the plan gives to DataBrowser (DBCore and DuckDB, the runtime interface, the view contract, layouts). Three facts weigh against building on it: its protocol may break in any minor release and has no version check; its column types are six scalars, so nested and array columns are flattened or turned into text; and a backend outside its own engine cannot push updates. Its design is still the closest existing match to the plan's table view, so its view configuration, its window request and its features declaration are worth copying. `regular-table`, the grid library under its datagrid, can be used alone and is a candidate for the table renderer.

## 1. Architecture

- **Engine.** The engine is written in C++ (`rust/perspective-server/cpp`) and wrapped in Rust. It is compiled to WebAssembly (2.6 MB, plus a 64-bit build for data above 4 GB) and to native code for Python, Node.js and Rust. Checked: README, published files.
- **`Table` and `View`.** A *`Table`* holds columns of data and accepts updates. A *`View`* is one query over a `Table`: group by, split by, sort, filter, expressions, chosen columns. The engine keeps each `View` under an id, and the client then asks that `View` for windows of rows. Checked: `docs/md/explanation/view.md`, `perspective.proto`.
- **Client and server.** A *`Client`* sends requests and a *`Server`* answers them. Every request and reply is one Protocol Buffers message (`Request`, `Response`) with a `msg_id` and an `entity_id`, the id of the `Table` or `View` addressed. The definition is one file of 724 lines with about 40 kinds of request: [`rust/perspective-client/perspective.proto`](https://github.com/perspective-dev/perspective/blob/master/rust/perspective-client/perspective.proto). Checked.
- **One viewer, three places for the engine.** The viewer, `<perspective-viewer>`, receives a `Table` handle from a `Client` and does not know where the `Server` is. The same bytes travel to a Web Worker through `postMessage`, to a remote server through binary WebSocket frames, or to a virtual server (section 2). Checked: `websocket.ts`, `virtual_server.ts`, `docs/md/explanation/architecture/*.md`.
- **Three documented designs.** Client-only: the whole dataset is in the browser's engine. Client/server replicated: the browser holds a copy and receives deltas. Server-only: the browser holds nothing and every scroll asks the server. The docs say that server-only has "poor" interactive performance because each scroll waits for the network. Checked.

## 2. The virtual server interface

A *virtual server* answers Perspective's protocol with data held elsewhere, for example in DuckDB. Perspective supplies the part that decodes the protocol (`VirtualServer`, in Rust, also compiled to WebAssembly for JavaScript and exposed to Python). The backend supplies a *handler*. Checked: [`handler.rs`](https://github.com/perspective-dev/perspective/blob/master/rust/perspective-client/src/rust/virtual_server/handler.rs), [`docs/md/explanation/virtual_servers.md`](https://github.com/perspective-dev/perspective/blob/master/docs/md/explanation/virtual_servers.md).

Required handler methods (7):

| Method | Returns |
| --- | --- |
| `get_hosted_tables()` | the names of the tables |
| `table_schema(table)` | column name → type |
| `table_size(table)` | number of rows |
| `table_make_view(table, view_id, config)` | nothing; the handler stores the query under `view_id` |
| `table_describe(table, config)` | the schema a view would have, or the error, without making it |
| `view_get_data(view_id, config, schema, viewport)` | the columns of the window `start_row..end_row`, `start_col..end_col` |
| `view_delete(view_id)` | nothing |

Optional methods: `view_size`, `view_schema`, `get_features`, `view_get_min_max`, `view_expand`, `view_collapse`, `view_set_depth`, `make_table`. Checked.

- **Features.** `get_features()` returns what the backend supports: `group_by`, `split_by`, `sort`, `expressions`, the filter operators and the aggregates for each column type, `expand_collapse`, `update`. The viewer hides the controls of what is unsupported. Checked.
- **Bundled handlers.** DuckDB and ClickHouse in JavaScript; DuckDB, ClickHouse, PostgreSQL and Polars in Python. The SQL ones share `GenericSQLVirtualServerModel`, which turns a view configuration into SQL: `CREATE TABLE {view_id} AS (...)` for each view, then `SELECT ... LIMIT n OFFSET start` for each window. Checked: `generic_sql_model.rs`.
- **No pushed updates.** `VirtualServer` answers `ViewOnUpdateReq` with an empty reply and never sends a later one; the source comment says "Stub implementations for callback/update requests that VirtualServer doesn't support". Checked: `server.rs` lines 673-690. The features table lists an `on_update` flag, but I found no path that delivers an update.
- **Could a Julia host implement it?** Yes, in two ways. Inferred from the checked parts.
  1. *A JavaScript handler in the web client* that forwards each of the 7 methods to the runtime interface. `view_get_data` becomes one `scan`. This needs Perspective's client WebAssembly (0.64 MB) in the page. The SQL builder is available to JavaScript (`duckdb.ts` uses it), so the handler could send DuckDB SQL to the host.
  2. *The Julia host speaks the protocol itself* over a WebSocket. It would need a Protocol Buffers library, answers for about 40 kinds of request, and its own translation of view configurations to SQL. The repository has no Julia package. Checked: folder listing.
- **Risk.** `docs/md/versioning.md` states that a minor release may break the protocol and the saved-configuration format, and that "the protocol has no version handshake". Way 2 would have to follow every minor release. Checked.

## 3. The viewer plugin interface and the view configuration

A *plugin* is a custom element that draws inside the viewer; the datagrid and each chart type are plugins. Checked: [`rust/perspective-viewer/src/ts/plugin.ts`](https://github.com/perspective-dev/perspective/blob/master/rust/perspective-viewer/src/ts/plugin.ts).

- **What a plugin receives.** A `View` handle, and nothing else about the data. The plugin calls the `View` for what it draws: `num_rows()`, `to_columns_string(window)`, `with_typed_arrays(window, callback)`, `get_min_max(column)`.
- **What a plugin implements.** `get_static_config()` (its name and its named column slots, such as x and y), `draw(view)`, `update(view)`, `resize(view)`, `restyle()`, `clear()`, `save()`, `restore(config)`, `delete()`.
- **The dispatch contract.** The viewer calls `draw` only for a new `View`, `update` when the same `View` has new data or settings, and `resize` when only the size changed. It never runs two of these at once for one element. `restore` only transfers state and is followed by exactly one `update`. This is the same guarantee as the plan's "not again until the previous call returns".
- **The view configuration as data.** One JSON object (`ViewConfig` in `perspective.proto`):

  ```js
  { group_by: ["sample"], split_by: ["temperature"], columns: ["current"],
    filter: [["voltage", ">", 0.5]], filter_op: "and", sort: [["current", "desc"]],
    expressions: { "ratio": '"a" / "b"' }, aggregates: { current: "avg" },
    group_rollup_mode: "rollup" }
  ```

  Filters are triples of column, operator and value. Sorts are pairs of column and direction. Expressions map a new column name to a formula in text. Checked.
- **Saving and restoring.** `viewer.save()` returns the view configuration plus `plugin`, the plugin's own settings, `settings` (panel open or closed), a theme and a `version`. `viewer.restore(token)` accepts a whole token or any subset of its keys, so a program changes one setting by restoring one key. A separate package, `perspective-migrate`, upgrades tokens from older releases. Checked: `docs/md/how_to/javascript/save_restore.md`.

## 4. Virtual scrolling (`regular-table`)

`regular-table` 0.9.2 (Apache-2.0, <https://github.com/finos/regular-table>) is a custom element that keeps only the visible cells in the page. The application gives it one function, the *data listener*, through `setDataListener()`. Checked in the datagrid's use of it: [`packages/viewer-datagrid/src/ts/data_listener/index.ts`](https://github.com/perspective-dev/perspective/blob/master/packages/viewer-datagrid/src/ts/data_listener/index.ts). I did not read `regular-table`'s own source.

- **The request.** On each scroll or resize, `regular-table` calls `dataListener(x0, y0, x1, y1)`: first and last column, first and last row. The datagrid answers by calling `view.to_columns_string({start_row, end_row, start_col, end_col, id: true})` and `view.num_columns()`, and returns the cells, the row and column headers, and the totals `num_rows` and `num_columns`, which size the scrollbars. Checked.
- **The format.** The datagrid asks for the window as JSON text. Arrow is not used for the visible window. Checked.
- **Updates.** When the `View` has new data, the viewer calls the plugin's `update(view)`, and the datagrid redraws, which requests the visible window again. No delta reaches the grid. Checked: `datagrid.ts` lines 243-265.
- **Trees.** With `group_by`, rows form a tree. The engine keeps which rows are expanded, for each `View`. `expand(row_index)` and `collapse(row_index)` take a position in the rows as currently shown and return how many rows appeared or disappeared. Checked: `virtual_servers.md`.

Compared with the plan:

| Plan | Perspective |
| --- | --- |
| `scan(address, {rows: [first, last]})` | `view.to_columns_string({start_row, end_row, start_col, end_col})`: a window of columns too |
| total row count: not shown in the plan's example | `view.dimensions()` or `num_rows()`, a separate request |
| `subscribe(address, callback)`, newest revision only | `view.on_update(callback)`; the viewer serializes the redraws |
| sort and filter: not placed yet | part of the `View`, made once and then scanned many times |

## 5. Arrow and update streaming

- **Input.** `table.update(data)` accepts Arrow, CSV or JSON. With an *index*, a column that identifies each row, an update replaces the rows with the same index value; without one it appends. Checked: `MakeTableData` in `perspective.proto`, `docs/md/explanation/table`.
- **Output.** `view.to_arrow(window)` returns Arrow IPC bytes, optionally compressed. Charts use `with_typed_arrays`, which lends typed arrays over the engine's Arrow buffer for the length of a callback, with no copy. Checked: `view.rs`, `viewer-charts`.
- **Deltas.** `view.on_update(callback, {mode: "row"})` gives the callback an Arrow table with only the changed rows, and `reset: true` when the table was cleared or replaced. `view.on_remove` reports the keys of the rows that left. A copy of the table in the browser applies each delta with `update()`. Checked: `docs/md/explanation/view/advanced.md`.
- **Types.** A column is one of `string`, `date`, `datetime`, `integer`, `float`, `boolean`. Arrow lists, structs and maps are flattened into rows or columns, or turned into text, when a table is made (`ListFlatten`, `StructFlatten`, `MapFlatten`). Checked: `perspective.proto`.

## 6. What DataBrowser should do

All of this section is inferred.

- **Use the Perspective viewer as the table view's renderer: no.** The viewer brings its own settings panel, its own saved state and its own notion of a view, which would sit beside the view contract. Array columns, which the plan wants queried, would show as text. Live updates would not arrive through a virtual server.
- **Expose item tables to Perspective: later, if someone asks.** Way 1 of section 2 is a small adapter over `scan`, and it would give pivot tables and WebGL charts for flat metadata tables. It can be added without changing the runtime interface, provided `scan` has the options below.
- **Consider `regular-table` alone for the table renderer.** Its data listener has the shape of the plan's `draw`: a window in, cells and totals out. It is 0.5 MB unpacked with no engine.
- **For the runtime interface:**
  1. Give `scan` a column window as well as a row window; metadata tables are wide.
  2. Return the total number of rows and columns with each scan, or as a separate request.
  3. Keep sort, filter and grouping in the query object, as the plan's "Queries are objects" section does, and let `scan` only take a window.
  4. For trees, decide where the expanded state lives. Perspective keeps it with the query on the engine's side, so that row positions stay meaningful.
- **For the query builder:**
  1. One small JSON object describes a query; the interface, a script and an agent all write it.
  2. `restore` with a subset of keys changes one setting; no separate setter for each.
  3. `table_describe` checks a configuration and reports its schema before any query runs, which lets the interface show an error under the field that caused it.
  4. A features declaration lets one interface work over backends with different abilities: the plan's live, compiled and frozen implementations.
  5. Named column slots declared by each plugin (x, y, colour) are the plan's "roles".
  6. A warning: in the SQL virtual servers, an expression is SQL text of the backend's dialect, while in Perspective's engine it is ExprTK text. A saved configuration therefore does not move between backends. A query builder for three implementations needs one expression language. Checked: `expressions_describe` builds `SELECT {expr}` directly.

## 7. Licence, size, maturity, browsers

- **Licence.** Apache-2.0 for Perspective and for `regular-table`. Checked: `LICENSE.md`, npm.
- **Size**, uncompressed, from the files published for 5.9.4 on jsDelivr. Checked.
  - Engine: `perspective-server.wasm` 2.65 MB.
  - Client: `perspective-js.wasm` 0.64 MB, plus about 0.15 MB of JavaScript.
  - Viewer: `perspective-viewer.wasm` 1.74 MB, plus 0.26 MB of JavaScript.
  - Datagrid plugin: 0.13 MB.
  - A page with a virtual server needs client, viewer and datagrid: about 2.9 MB (my sum).
- **Maturity.** The copyright starts in 2017 and the version is 5.9.4. `GOVERNANCE.md` names two maintainers. Three releases appeared between 15 and 20 November 2026, and the docs say that minor releases break APIs without a deprecation period. Checked. The project began at J.P. Morgan and was hosted by FINOS: from memory, not checked.
- **Browsers.** I found no list of supported browsers in the pages I read. The viewer needs WebAssembly, custom elements and Web Workers, and the charts need WebGL. Inferred. The minimum browser version may change in a minor release. Checked: `versioning.md`.
