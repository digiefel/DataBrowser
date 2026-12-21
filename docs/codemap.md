# Code map

The code map shows the structs and abstract types of the eight `DataBrowser*` packages under `lib/`,
extracted from the source code at build time. Each outer box holds a package, and each inner box
holds one of its files. A blue arrow with a hollow head points from a type to its supertype, and a
gray arrow points from a type to a type referenced by its fields. A thick border marks an exported
type, and a dashed border marks an abstract type.

Scroll to zoom, drag to pan, and press "Full window" to expand the map across the window. Click a
type to inspect its fields and source links, or double-click a box to collapse or open it.

```@raw html
<div id="codemap-frame">
<div id="codemap-tools">
  <input id="codemap-search" type="search" placeholder="Find a type" />
  <button id="codemap-full">Full window</button>
  <button id="codemap-fit">Fit</button>
  <button id="codemap-collapse">Close the files</button>
  <button id="codemap-expand">Open all</button>
</div>
<div id="codemap-body">
  <div id="codemap"></div>
  <div id="codemap-info">Click a type.</div>
</div>
</div>
<style>
  #codemap-tools { display: flex; gap: 0.5em; margin-bottom: 0.5em; flex-wrap: wrap; }
  #codemap-tools input { flex: 1; min-width: 10em; padding: 0.2em 0.4em; }
  #codemap-body { display: flex; gap: 0.5em; height: 80vh; }
  /* "Full window": the map and its panel cover the page until Esc or the button. */
  #codemap-frame.full { position: fixed; inset: 0; z-index: 1000; padding: 0.5em;
    display: flex; flex-direction: column; }
  #codemap-frame.full #codemap-body { flex: 1; height: auto; }
  #codemap { flex: 1; border: 1px solid #ccc; border-radius: 4px; background: #fafafa; }
  #codemap-info { width: 22em; overflow: auto; font-size: 0.85em; }
  #codemap-info table { font-size: 0.95em; }
</style>
<!-- Documenter loads RequireJS, whose `define` would make these libraries modules of RequireJS
instead of globals: hide it while they load. -->
<script>window.codemapDefine = window.define; window.define = undefined;</script>
<script src="https://cdn.jsdelivr.net/npm/cytoscape@3.30.2/dist/cytoscape.min.js"></script>
<script src="https://cdn.jsdelivr.net/npm/elkjs@0.9.3/lib/elk.bundled.js"></script>
<script src="https://cdn.jsdelivr.net/npm/cytoscape-elk@2.2.0/dist/cytoscape-elk.js"></script>
<script src="https://cdn.jsdelivr.net/npm/cytoscape-expand-collapse@4.1.1/cytoscape-expand-collapse.js"></script>
<script>window.define = window.codemapDefine;</script>
<script src="assets/codemap.js"></script>
<script src="assets/codemap-view.js"></script>
```
