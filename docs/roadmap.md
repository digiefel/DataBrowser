# DataBrowser Roadmap

Each release section below lists built work (`[x]`) and open work (`[ ]`). Checked entries use
the terminology of their time, so some names have changed; [Architecture](ARCHITECTURE.md) describes
the codebase today.

Acquisition, live analysis, native visualization, and agent or script access all share the same
package family. Streaming implementations can arrive later, while the requirements for sources that
cannot be read again in [the vision](vision.md#12-caching-and-persistence) already guide engine
storage and recovery work.

The proposed dependency order for open work is to expose shared headless analysis and view
definitions first, then build tabs, local debugging, and responsive views; streaming recovery
and acquisition controls fit behind the same data-access boundary later. Performance measurements
and a first substantial domain package run alongside that work. The version headings below group
goals by release rather than strict dependency order.

## 0.1.0 — Public API foundation

Establish the package and data-engine foundation on which the interactive application can grow. The
focus is a headless workspace engine, clear package boundaries, public project APIs for ordinary
callbacks and concrete item types, and examples that exercise those APIs without reaching into
workspace internals.

- [x] Replace the old measurement model with source-owned items, workspaces, and hierarchy.
  ([#2](https://github.com/digiefel/MeasurementBrowser/pull/2))
- [x] Consolidate parameters and computed statistics into one metadata pipeline.
  ([#3](https://github.com/digiefel/MeasurementBrowser/pull/3))
- [x] Rebuild the workspace around event-driven publication, a live work graph, and buffered cache
  writes. ([#4](https://github.com/digiefel/MeasurementBrowser/pull/4))
- [x] Watch directory sources continuously and expose cheap workspace/cache status to the GUI.
  ([#5](https://github.com/digiefel/MeasurementBrowser/pull/5))
- [x] Split the monolith into the `DataBrowser` package family.
  ([#6](https://github.com/digiefel/MeasurementBrowser/pull/6))
- [x] Move the cache below Core and make tabular cache storage use the Tables.jl interface.
  ([#8](https://github.com/digiefel/MeasurementBrowser/pull/8))
- [x] Add the public documentation book and runnable examples.
  ([`912a3c9`](https://github.com/digiefel/MeasurementBrowser/commit/912a3c90b42f057e7c0096b00d7aa290768d858a))
- [x] Make collections first-class hierarchical values with stable occurrence IDs, compact internal
  keys, cache reopen, collection metadata, and one record/index model shared by the engine and GUI.
- [x] Route registered and typed items through one post-interpretation identity/default
  normalization path. `_registered_item` should adapt callback output into `RegisteredDataItem`, not
  mint final item ids before the common path.
- [x] Remove the unused data-item fingerprint contract and storage. Delete
  `fingerprint(::AbstractDataItem)`, `ItemRecord.item_fingerprint`, and the persisted item-fingerprint
  column; retain source-item fingerprints as the change tokens compared across workspace openings.
- [x] Give source items, data items, and collections the same `id(value)` and `label(value)` public
  interface. Replace `source_item_id`, `source_item_label`, and `item_label` cleanly, without
  compatibility aliases. A data source uses the same `id(source)` and `label(source)`, and lists its
  source items with `items(source)`.
- [x] Add a package-owned `source_item_key::Int64`, persist the source-item id-to-key mapping once,
  and use the integer key for internal and database references just as `item_key` and
  `collection_key` are used. Keep source-item ids as the stable public identity and measure the
  resulting database and loaded-index memory change.
- [x] Resolve `label(value)` once from each live source item, data item, and collection during
  interpretation, persist that display value on the corresponding record, and make
  `label(record)` return it without materializing a payload or running project code in the UI.
- [x] Make typed materialization explicit: reopening restores records, not arbitrary user-defined
  instances; a valid cached processed payload is delivered without rerunning `process`, and an
  `reconstruct(::Type{T}, id, data, metadata)` method rebuilds a concrete item from stored values.
  The default returns data already of type `T`; otherwise it declines reconstruction and the
  engine reruns the required source stages. Collections reconstruct from their stored type, id,
  and metadata. The internal `attach_record` hook remains separate debt tracked below.
- [x] Remove the registration-only `item isa RegisteredDataItem` payload-cache gate, and the
  item-level `cacheable` predicate with it. Persistence becomes the payload's supported shape
  alone; rehydration into a user type becomes `reconstruct` dispatch, keeping cached payload
  delivery distinct from rebuilding a typed item for multiple dispatch. (Moved up from the engine consolidation release: the
  `DataBrowserRecipes` extraction below cannot leave Cache registration-free while this gate
  stands.)
- [x] Replace `HierarchyNode` and the hierarchy-owned object graph with a package-owned
  `CollectionRecord` plus collection-parent, child, and membership indexes owned by
  `WorkspaceIndex`. Collection records expose a durable occurrence ID, compact internal key, and
  resolved label. Treat the browser tree as one projection of that index, not as the data model.
- [x] Replace the monolithic typed `data_items` hook with the staged typed contract of
  [`pipeline_contract.jl`](../lib/DataBrowserAPI/src/pipeline_contract.jl): explicit `read` and `entries` stages, item and collection
  `process`/`analyze`, project-aware stage forms with context-free defaults, and the source as an
  argument to `read` only. Give the stages distinct work/cache boundaries without a compatibility
  shim.
- [x] Extract the registration dialect into `DataBrowserRecipes`, a package built purely on the
  type API and re-exported by the `DataBrowser` umbrella. Move the recipe-holding `Project` there,
  declare `AbstractProject` in `DataBrowserAPI`, make `register_item!` and
  `register_collection!` adapter methods over the shared stage contract, and remove every
  registration reference from Core, Cache, Sources, and the GUI packages. Ship `register_csv!` as
  the first premade recipe.
- [x] Clean-up and rename/file organization pass of DataBrowserAPI. `interface.jl` is gone: its
  declarations were the project contract and now sit in `project_contract.jl` beside
  `AbstractProject`, with `read` and `process` in `pipeline_contract.jl`.
- [x] Remove the custom internal tracing system; keep workspace diagnostics and use Julia's standard tools for scoped profiling. ([#11])

## 0.2.0 — Engine consolidation

Pause feature expansion for a bounded technical-debt pass. The September 2026 audit found the debt
concentrated in three places: Core reading Cache internals, a duplicated memory cache backend, and
GUI state that mirrors workspace state. Phases are ordered by dependency. Each phase ends with a
green test suite; engine phases also end with a benchmark run compared against the committed
baseline.

Decisions taken during the audit of September 2026:

- The memory-only cache backend (`MemoryCacheDB`, `AbstractCacheDB`) is removed. A project whose
  config has `save=false` keeps its catalog and its values in a temporary folder. Granular caching (per computation,
  per kind), non-replayable source retention, and disk-budget control are payload *policies* consulted
  by that one backend. Establish recovery/retention requirements during 0.2.2/0.2.6; complete policy
  controls, production streaming, and pipeline inspection can follow. Do not assume every missing
  payload can be recovered by rerunning its producer.
- Scripts are written by agents, so they read a workspace with SQL and standard Julia types:
  `query(workspace, sql)` gives a `DataFrame` from the tables of the items, and `workspace.items[ids]`
  the items, each as the project made it.
- Files a user may want to inspect with other tools — tags, notes, layout, later the project file —
  live in the project root. Only the cache lives in the depot (and that may change too).
- The public API has two tiers, both public and both documented: **project authors** use
  `define_project`, `register_*!`, and the workspace operations; **extension authors** use the pipeline
  contract, the source/item/collection contracts, `reconstruct`, the view contract, and plot kinds.
  Every exported name belongs to exactly one tier.
- Recipes consumes the same public type API as other extensions. Its convenience must not depend
  on privileged engine access. Keep the type API small and usable on its own; consolidate duplicate
  representations and execution paths rather than adding abstractions to conceal their differences.

### 0.2.1 Repairs

- [x] Run the validated performance benchmark after unit tests and write `bench/status.txt`.
- [x] Remove unused Core cancellation/hierarchy/reset helpers and the no-op source-metadata
  reconciliation call; keep one reconciliation path without unused options.
- [x] Delete unused cache, recipe, and plot helpers: `_flush_operation`, `_flush_rows`,
  `_callback_name`, and `plot_kind_symbol`.
- [x] Remove unused GUI state fields and declared dependencies, and Core's unused annotation import.
- [x] Remove unused scheduler fields and queue timestamp bookkeeping.
- [x] Fix docstrings that describe behavior the code does not have: `cache_stage_summary`,
  `query_items` and `finish_debug_timings!`. Remove the `set_cache_memory_limit!` methods that took
  a workspace or an open cache and did not change it. Remove the references to the missing
  `docs/cache.md` and `docs/profiling.md`.

### 0.2.2 Cache boundary and one backend

- [x] Unify the cache payload and item reconstruction contract. Core extracts item data; Cache
  stores that payload with the same meaning in memory and on disk. Distinguish a cache miss from
  a stored `nothing`, and check payload availability without loading large tables. Disk writes go
  directly to the payload store, without eligibility predicates or a memory fallback. Always call
  the public reconstruction method with current item metadata, including metadata produced by
  item process and analyze. Preserve the explicit source fallback without running process twice.
- [x] Separate `SOURCE_READ` and `SOURCE_INTERPRET` execution and cache results. Retain read
  results in a bounded memory cache, reuse them during interpretation replay, and distinguish source
  failures, invalidation, and progress by stage. Persist source fingerprints for failed and empty
  interpretations as well as successful ones.
- [x] Replace `entries` with an optional `expand`. `read` returns the data item when a source item
  holds exactly one. `read` and `expand` run in one source job that records two results:
  `SOURCE_READ` and `SOURCE_EXPAND`, which replaces `SOURCE_INTERPRET`.
- [x] Compute item labels again after `process` and `analyze`, so a label can show metadata those
  stages add, and persist the latest label. `label(project, item)` replaces the `display_label`
  hook.
- [x] Finish removing Core's reads of Cache fields. Stage, fingerprint, metadata, and payload
  access uses Cache's exported interface. Core owns its workspace idle deadline; Cache keeps its
  flush-deadline helper private. Remove unused imports, including the concrete cache backend.
- [x] Cache owns lifecycle setup: opening initializes or validates identity before starting stores;
  clearing results preserves identity; closing flushes stores and checkpoints the database.
- [x] Use one DuckDB cache backend. Saved projects and projects that save nothing
  share stage results, metadata, queries, payload storage and invalidation.
- [x] Replace one source's output through one Cache operation, `replace_source_output!`. Core
  supplies the earlier item ids and the new items; Cache deletes the earlier items with their
  results, stores the new ones and records the expand stage.
- [x] Keep the selection when the source changes: items that still exist stay selected, with a
  disk cache and with a memory cache. Selected ids without an item are left out when the
  selection is read.

Target interface for the remaining cache work: lifecycle/flush and storage diagnostics; bulk restore;
exact-reference payload reads/checks; source identity, removal and output
replacement; and explicit invalidation supplied by Core. Core normalizes records and extracts
payloads. Cache receives storage data, never a live workspace or user source object. Cache owns
encoding, buffering and persistence, not dependency discovery or recomputation policy. Prepare
expensive encoding outside the workspace lock, then check the existing job revision and accept the
prepared update during publication. Discovery, successful empty interpretation and deletion remain
separate operations. Outcome validity and payload availability remain separate facts.

The order is lifecycle cleanup, one backend, output references, then source replacement. Retain the existing index and scheduler interfaces. Source metadata belongs
to Sources; code fingerprinting belongs to cache identity. Validate storage changes with fixed
workloads, completed disk writes, cache reads and process memory measurements.

- [ ] Check that a computation keeps its result when an input's result leaves its store, and that a
  value read from a store and the same value in memory have the same metadata.
- [ ] Check two guarantees: a computation counts as `COMPUTED` only after its data and metadata are
  stored, and a result left half-stored by a crash is computed again on reopening. Views may show a
  mix of older and newer versions, marked as working; storing all computations in one step is
  unnecessary.
- [ ] Test a source change that moves members, and groups that two source items share.

### 0.2.3 One index, one status

- [x] Evaluate the work graph against cancellation, invalidation, priority, streaming, and
  collection edge cases. The outcome is a redesign: the workspace runs on one catalog of source
  items, items and collections that also holds stage status and the job queue.
- [x] Collections become groups: a group is an item of a subtype of `AbstractGroup`, and
  `members(g)` gives the ids of its members. Each `read` and `process` is a computation with one
  integer key in the catalog of the workspace and in `catalog.lmdb`. Users hold only ids. A later item
  with an id that the workspace has is a new version of that id; when the new version is `isequal`
  to the earlier one, the computations that take it do not run again
  ([Architecture](ARCHITECTURE.md)).
- [x] Keep one live workspace index. Derive source-check status from scan completion and rebuild
  availability from workspace lifecycle. `SourceScan` remains the Cache load result only.
- [x] Name item metadata layers after the pipeline stages, so each item's own, process and analyze
  layers live in one place: the catalog.

- [x] Run the workspace on one bookkeeper task, the only writer of its tables, with workers that
  take jobs through queues without a lock; save the catalog in `catalog.lmdb` while the workspace runs.
  The cache records of each computation (`CacheDB`) are gone.
- [x] Open a workspace with no work per item: the tree, the selection and the values come from the
  catalog and the stores when they are shown. The check for source items and code that changed while the
  workspace was closed runs after the open, in the background, and only the computations that take them
  run again.
- [ ] Reach the opening times that the [catalog plan](plans/catalog.md) sets, and finish its other work.
- [ ] One status model: `scan.state`, `cache_state` and `cache.operation` collapse into one enum and
  one `busy` derivation, and `source_scan_running` and `cache_work_running` become one function.

### 0.2.4 Public API tiers

- [x] Core has no `analyze` stage. An item's metadata is `metadata` of its processed value;
  DataBrowserRecipes keeps its `analyze` callbacks and runs them inside its `process` methods.
- [x] The registration adapter uses the same public contract as any other extension: labels and
  collections come from `label(project, item)` and `collection(project, item)`.
- [x] A collection `process` returns a later version of the collection, and a member
  `process(project, member, collection)` returns a later version of each member, with its metadata
  and label, also when its payload is unchanged. This covers cumulative device history: successive
  measurements need different wakeup/fatigue counts even when their waveform payloads are unchanged.
- [x] Recipes: `register_collection!(project, level; members, process, analyze)` registers the
  callbacks of one collection level, optionally for the items of one registration. The new data of
  each member is the data of the collection, and a member `process` takes its own part.
- [x] Every version of a value gets the calls of `process` that a method takes, in place of fixed
  stages: a chain of calls ends at a value that no method takes, or at a result `isequal` to the
  version that it took, and fails when it never converges. In DataBrowserRecipes, each
  collection runs the callbacks of its level in its own group `process`.
- [x] Items carry all their metadata: they no longer inherit the metadata of their collections. A
  member `process` method copies it when needed; the Recipes one does.
- [x] The workspace hands out each item as its `process` returned it, without rebuilding it.
- [x] The metadata of an item is the metadata of its latest value, not merged over the metadata
  its `process` received, so that `reconstruct` gets the metadata the value had when it was stored.
- [x] Let metadata hold values of any type that `StructUtils.make` can build again, such as a fit
  parameter with its error. Core saves each value with its type and reads it back with
  `make(T, saved)`. Loading the project defines the type again, as it does for `reconstruct`. A type
  whose fields do not describe it defines `StructUtils.lower` and `StructUtils.lift`. For a type of
  another package without these methods, such as a Unitful quantity, we add them upstream or in
  DataBrowserCache. Remove `metadata_value`, `MetadataValue` and `MetadataDict` from DataBrowserAPI,
  and stop catching errors in Core to find values that cannot be metadata. Each value is saved in a
  column of the DuckDB type of its saved form, which queries read.
- [x] Stop exporting names that neither project authors nor extension authors use: the concrete
  `Project` of Recipes, `gui_timings`, `reset_timings!` and `registered_plots`. Export
  `GuiExtension` and `register_gui_extension!` for GUI extension authors. `SourceFile` stays
  exported: a type API project dispatches its `read` on it. `NamedCollection` stays internal to
  Recipes, whose users never name a collection type.
- [x] Read the item tree through workspace accessors instead of `workspace.index`: `items`, `item`,
  `collections`, `collection`, `children`, `ancestors`, `metadata` and `metadata_keys`, with
  `RootCollection()` for the top of the tree.
- [x] Replace the single-reader `status_dirty` flag with `generation(ws)`, a counter every watcher
  can compare, and let `workspace.status` recompute only when it moved.
- [x] Each result of `read` and `process` goes to the store that `storage(project, T, folder)` chooses for
  its type, as other computations do. By default they have no store, and stay in memory only while
  something takes them, and a DBRecipes project keeps
  its results in one `DuckDBStore`. The cache file keeps the records of the calls and the metadata
  of their items in its table `item_metadata`, and no results.
- [x] Read and change what is selected in a view at the address `views/<view id>/output/selection`.

- [ ] StructUtils saves a `Measurement` as its text, such as `"1520.0 ± 83.0"`, so a query cannot
  compare `Rc < 10`. Save the estimate and the error as numbers.
- [x] Move the catalog file from the Julia depot to the workspace folder next to the project.
- [ ] Let a store hand out a kept value without copying it, for callers that do not change it.
- [ ] Generate the umbrella's `using`/`export` lists from one table instead of two hand-kept blocks.
- [ ] Add `errors(workspace)`, the failures of the workspace.
- [ ] DataBrowserRecipes: select the group callback of an item by dispatch instead of a linear scan
  of registrations.
- [ ] Strengthen internal module boundaries and import hygiene across the package family.

### 0.2.6 Cache internals

- [x] Wait for the payload writer tasks with `waitall(tasks; failfast=false)`: every writer
  finishes before payload locations are published.
- [x] Use one `PipelineStage` for scheduling and cache results, ordered from source read through
  collection process. Source read and interpretation have independent outcomes.
- [x] Track code/environment revisions in derived-result validity. Each stage records a code
  revision per type, also in the cache; a changed revision invalidates only that stage's results,
  while the workspace is open and on reopening (`docs/ARCHITECTURE.md`).
- [x] Load saved edits through Revise before checking code revisions, so tracked process and
  analysis edits update affected results while the REPL is idle, also while an open browser is in
  the background.

- [ ] A `with_connection(db) do … end` helper in place of the hand-written connect/try/finally
  blocks.
- [ ] Notice code that code revisions cannot follow: values changed in place, non-constant globals,
  `eval`/`invokelatest`. Show the "not tracked" warning in the client, and check the walk against
  a tracing run (`research_notes/code-change-detection/design.md`, step 7).
- [ ] Define and test persistence at every expensive step: the scan, `read` and each `process` call.
  A current saved result serves later calls without running earlier project code again.
- [ ] Support expensive or non-repeatable sources (simulations, compressed inputs, streams) through
  durable handles or retained upstream output. Specify recovery, recording, and eviction independently
  of source arrival mode; the exact API is open. Prove the contract with a non-repeatable producer
  before production streaming. A process-code edit and a missing result must not consume another
  observation; what is recorded decides whether a `read` edit can be computed again
  ([vision](vision.md#12-caching-and-persistence)).
  Retained data stays readable without any Julia type: plain values that other tools can read. A
  Julia type is stored at most as a name, a hint for rebuilding the value, so a Julia upgrade or a
  renamed type never makes an observation unreadable.
- [ ] Profile the DuckDB flush path at millions of rows and remove the dominant avoidable cost.
- [ ] Document cache contracts in source docstrings and the generated public documentation.

### 0.2.7 Sources, Annotations, Recipes

- [x] Replace `default_collection_path(source, source_item)` with `collection(source_item)`, and
  `annotate_collection_path` with `metadata(source, collections)`, where `collections` are one
  collection's values from the top down. Core owns composition and invalidation. A collection's own
  metadata and the source's are stored separately, and the source's part is replaced on item
  publication, refresh and reopen, so removed keys reveal the collection's own values beneath them.
- [x] The GUI no longer reads `tags.txt` from the cache folder under `DEPOT_PATH`. The file lives
  beside `values.duckdb` (see 0.15.0).
- [x] Profiling: sampling profiler API and `process_rss_bytes` removed; TimerOutputs is the profiler.

- [ ] Audit source fingerprinting and document exactly what each change token invalidates across
  live updates and workspace reopen.
- [x] A project owns its sources: `sources(project)` gives one or more, each source item keeps its
  source, and a source added or removed between two sessions changes only its own items.
- [ ] Specify finite discovery versus ongoing arrival, recoverability, and optional command
  capabilities. Keep ordinary data access
  independent of source type; production transport and instrument implementations follow separately.
- [ ] The `DirectorySource` watcher rescans the whole tree and fingerprints every file on each
  event; `readdir` order is not sorted; two concurrent `watch_source` calls race and a crashed
  watcher task is reported as "already watching".
- [ ] One parse-error type for the files of tags and notes, which have `TagsParseError` and
  `NotesParseError` today.

### 0.2.8 Tests

- [x] Package-owned contract suites using only each package's dependencies; individually selectable
  files, with unchanged successful dependency closures reused.
- [x] Full verification includes all subpackages and the umbrella benchmark as an application smoke
  test. Commands live in `test/README.md`; measurements are defined in the benchmark code.

### 0.2.9 Benchmarks

- [x] Measure clean package precompilation when source dependencies change; reuse its compiled
  output for tests and application workloads.
- [x] Measure process-to-browser startup and saved-cache reopen with a real GUI and default plots.
- [x] Measure engine indexing overhead, cache throughput, materialization latency and process memory
  using prepared type-API inputs.

### 0.2.10 Documentation

- [x] Remove the links in `vision.md` to documents that do not exist, and point its roadmap links
  to `roadmap.md`.

- [ ] Review the remaining public docstrings: explain observable behavior, link shared types,
  retain generic worked examples, and remove implementation details callers do not need.

- [ ] `docs/api.md`: the two tiers from Phase 3, one line per name.

## 0.3.0 — Tags

Make tags a dependable, machine-interpretable way to classify items and groups. Start by
checking the current `tags.txt` loading path and the state of existing files, then complete the API
and the client around arbitrary tags. The existing `bad` behavior becomes one ordinary use of the same tag
system.
Every change keeps `tags.txt` human-readable and recoverable independently of the application.

- [x] Implement plain-text tag definitions, item/collection assignments, inherited lookup, and the
  current `bad` bridge. ([#2](https://github.com/digiefel/MeasurementBrowser/pull/2))
- [x] Provide API operations to create, edit, remove, assign, and unassign tags on items and
  collections: `workspace.tags`, `tags/<tag name>/items` and `items/<item id>/tags`.
- [x] Find the items with a tag, at the address `tags/<tag name>/items`.

- [ ] Assign and unassign tags in the client, including multi-selection, and define a new tag
  there.
- [x] Set the visibility of each tag in a tree view: shown, hidden, or only: the state `tags` of
  `TreeView`, and the filter bar above the tree in DataBrowserLive.
- [ ] A tag can leave its items out of group `process`.
- [ ] Edit the colour and the priority of a tag, and remove a tag, in the client.
- [ ] Open question: what a client may define. It can write only to the files of the workspace,
  such as `tags.txt`, while a project is defined in Julia. Find a rule that feels obvious before
  adding more editing in the client.
- [ ] Save the visibility of each tag with the view. With `only`, hide the groups that hold no
  item with the tag.
- [ ] Apply tags consistently to colours, visibility, and the selected item set.

## 0.4.0 — Notes

Make notes a complete human-facing memory and context feature, separate from tags and plotting.
Notes belong to items and groups, remain readable as plain text, and are edited primarily
through the API and a client.

- [x] Implement the current plain-text note sections and their read/write API.
  ([#2](https://github.com/digiefel/MeasurementBrowser/pull/2))

- [ ] Settle how notes attach to current items and groups.
- [ ] Add API operations for reading, creating, editing, and removing notes.
- [ ] Add views for reading and editing notes in the context of the current item or group.
- [ ] Preserve notes across workspace reopen and source refresh.

## 0.5.0 — Find, filter, and view items

Give the workspace several coordinated views over the same item set, beside the tree view. Julia
code gets concrete database queries; filtering in a client produces live selections without exposing query
language. Clicking, Ctrl-clicking, filtering, grouping, and switching views all operate on the same
selection model.

- [x] Query committed effective metadata through DuckDB.
  ([#4](https://github.com/digiefel/MeasurementBrowser/pull/4))
- [x] Sort the members of each group of a tree view by a list of keys, each ascending or
  descending: the state `sort` of `TreeView`.
- [x] Sort a view by any SQL `ORDER BY` over the table `items` of `catalog.duckdb`. The workspace
  keeps the order of each view in `catalog.lmdb`, so that a page, a change of one item and a reopen do
  not sort the items again ([architecture](ARCHITECTURE.md#saving-and-reopening)).
- [x] Move only the items that changed, in a view with a filter too.
- [x] Show the metadata of every item in one table, `MetadataTable`, with one column for each metadata
  key.
  The user sorts the table, and resizes, moves and hides its columns, and the workspace keeps
  these choices.

- [ ] Define one query model over metadata and tags, with live results for views. Its conditions
  include which groups hold an item and which `process` gave it.
- [ ] Add a visual filter builder to the client.
- [x] Set the order of a tree view in the client, and keep it with the view.
- [x] Filter a tree view by any SQL condition on the items and their tags, with the groups that hold
  what passes opened above it: the state `filter` of `TreeView`.
- [x] Choose the kinds of groups that a tree view groups by, flat by default unless the project
  says otherwise: the state `groupby` of `TreeView`, `DataBrowserAPI.groupby`, and the Group by
  menu of the tree in DataBrowserLive.
- [ ] Support flattening, grouping, sorting, and filtering without copying item state into a client.
- [ ] Group across a level of groups, for example "group across wafer": the groups whose values are
  equal once that level is left out form one group, and the group `process` runs on each. The
  DataBrowserRecipes `collection` callback names the levels, `(wafer = …, device = …)`.
- [ ] Show when computed statistics used by a filter are still being populated.
- [ ] Persist useful item-view and filter state with the project.

## 0.6.0 — Shared application API

Give Julia code and clients the same application capabilities through ordinary public functions.
The API covers operations on projects, workspaces, selections, queries, views, and background work;
a client is one caller of those operations.

The measure of success: a user who cannot read the source of the package or of the project can do
from the REPL everything a client allows. They find out what exists by asking the workspace, and act
on it with a few verbs.

- [x] `query(workspace, sql)` finds items by labels, metadata, states, groups and tags;
  `workspace.items[ids]` gives the items, each as the project made it.
- [x] Read and write everything that a workspace holds in one way: `workspace[<address>]`, where an address is a text such as
  `views/<view id>/output/selection`, or the dictionaries `workspace.views`, `workspace.items` and so on.

- [ ] Define the public operations needed to drive a workspace from Julia without a client.
- [ ] Let the workspace list what it holds: the item types, the metadata fields of an item
  type, the groups, and the plots registered for a set of items. Each prints readably in the
  REPL.
- [ ] Find items with one call that filters by item type, metadata, and tag, and sorts by a metadata
  field.
- [ ] Draw a registered plot with one call that takes its label and the items and returns the
  figure a plot view shows.
- [ ] Let the views of a tab share a selection of their own
  ([plans/tabs.md](plans/tabs.md#Selection)).
- [ ] Move the actions of clients onto those operations and keep the state of a client limited to
  rendering and local interaction.
- [ ] Make repeated project setup, workspace operations, and view changes idempotent where users
  naturally rerun code during development.
- [ ] Store scientific view/transform/figure definitions and results independently of
  windows. Create work headlessly, attach a client, and reopen saved work with
  its code and available results. Restore definitions without repeating acquisitions or exports.
- [ ] Define explicit execution of source commands and project procedures separately from automatic
  refresh of affected processing, analysis, and visualization. Use public Julia functions; no new
  user-facing execution vocabulary is required.
- [ ] Expose progress, failures, cancellation, and results in forms usable by both interactive and
  programmatic callers.
- [ ] Keep the REPL usable while workspaces and clients remain open.
- [ ] Build an info view from sections, each given by a method of one generic function for the
  type of the selected value. A method for `SourceFile` then shows the link that opens the file.

## 0.7.0 — Figure composer

Build the `DataBrowserPlots` figure composer before the interactive plot builder. Its first inputs
are axes and figures created by project code. Users can arrange those existing components into larger
figures and edit the composition through both Julia and a client.

- [ ] Define composable `DataBrowserPlots` objects for axes, panels, and complete figures.
- [ ] Accept project-created Makie axes and figures without taking ownership away from project code.
- [ ] Add client operations for creating layouts, inserting components, moving them, resizing them, and
  removing them.
- [ ] Support linked axes and shared presentation settings across composed panels.
- [ ] Keep composed figures live against their item selections where requested.

## 0.8.0 — Plot builder

Add the fast path from selected data to an individual axis. The plot builder is a
`DataBrowserPlots` view with a focused toolbar: choose data, map columns or dimensions,
select a plot form, and adjust its presentation. Every axis it creates can be inserted into the
figure composer.

- [ ] Build axes from the current item selection and from filtered item views.
- [ ] Provide data mapping controls for common tabular X/Y plots.
- [ ] Provide line and scatter plots with editable series, axes, labels, scales, and styling.
- [ ] Represent builder state through the shared application API rather than private widget state.
- [ ] Insert a built axis into an existing composed figure without recreating it by hand.
- [ ] Implement the linked declaration editor and inspector, with independently hideable panels,
  permanently active value controls, and selection from the plot. See
  [plot-editor.md](plot-editor.md) for the agreed interactions and text editing behavior.

## 0.9.0 — Python API

Make DataBrowser usable as a Python package over JuliaCall. Python is a full application interface:
it manages or attaches to the Julia environment, calls the shared application API, and presents data
through natural Python containers.

- [ ] Add an installable Python package in this repository with Julia and package bootstrapping.
- [ ] Wrap projects, workspaces, items, selections, queries, tags, notes, and background operations
  with Python-facing types and errors.
- [ ] Convert tabular and array data naturally to pandas and NumPy without unnecessary copies where
  the runtimes permit it.
- [ ] Support Python readers and processors through explicit callback bridges.
- [ ] Drive figure composition and the plot builder from Python.
- [ ] Prototype the Python-native visualization path and settle the roles of Matplotlib and
  Julia-owned `DataBrowserPlots` views.

## 0.10.0 — Figure annotations

Add figure annotations as `DataBrowserPlots`-owned, editable objects inside composed figures. They
describe a figure rather than an item: arrows, text, regions, fit labels, and other axis-relative
additions.

- [x] Define figure annotations as marks of Grafico, `annotate(...)`, whose coordinates are values on
  the axes, pixels or fractions of the panel.
- [ ] Add, select, edit, move, style, and remove figure annotations through Julia and a client.
- [ ] Attach annotations to axes, data coordinates, or layout coordinates as appropriate.
- [ ] Integrate fit results and region selections without coupling them to item tags or notes.
- [ ] Preserve figure annotations with composed-figure state.

## 0.11.0 — Views and the desktop client

Views are declared in Julia and drawn by the renderers of each client. [Views](views.md) and
[the runtime interface](runtime-interface.md) describe what is built, and the
[embeddable visualization plan](plans/DataBrowser%20embeddable%20visualization%20plan.md) describes the direction.

- [x] Declare a view as a struct with inputs, outputs and state, and add it to a workspace by
  assigning it to an id, in `workspace.views`. An input takes the address of what the view shows, such as the selection of another view
  (`"views/<view id>/output/selection"`) or an item (`"items/<item id>"`), or a list of such addresses.
- [x] Give each input, output and state an address and revisions, which a script reads and writes with
  `workspace[<address>]`, and a client follows with `subscribe` and `read`. The workspace keeps the views and their values between
  sessions.
- [x] The first kinds of view: the metadata table (`MetadataTable`), the tree (`TreeView`) and the plot
  (`MakieView`, `GraficoView`).
- [x] `serve(workspace)` offers the runtime interface on a WebSocket.
- [x] What a view selects is an item: a `Selection` of the selected items, or of one `SubItem` for
  each item whose part is selected, which other views follow or share
  ([selections](plans/selections.md)). The catalog keeps it.
- [x] Show the data of items with a view type for each way to show it (`TableView`, `ImageView`,
  `TextView`, `PageView` and `StructureView`), which casts other data where it can, and with
  `SmartView`, which chooses among them.
- [x] Select rows in the tables of the client, and highlight in other windows the part that
  another view selected.
- [x] `DataBrowserLive`, the desktop client: a shell with tiling windows, a layout kept in the
  workspace, commands, key bindings and a command palette, and renderers for the table, the tree
  and the plot.
- [x] Move a window by dragging its title bar: beside another window, to a half of the whole
  screen, or in the place of another window, with a preview of where it lands.
- [x] Remove a view from a workspace, and add it back as it was. In the client, a view lives as
  long as a window shows it: a split copies the view, closing its last window removes it, and
  undo brings back the window with its view.

- [x] Draw a plot view from messages that arrive through the runtime interface, with zooming and
  panning.
- [x] Keep the zoom of each axis of a plot view in its state `limits`, through new figures and
  across sessions.
- [x] Open the client as a page in a browser, which reaches the workspace over the same WebSocket
  as the desktop client.
- [x] Serve the web client from the Julia host, so that a browser needs only its address.
- [x] Show the tooltips and the editor panel of a plot in the client.
- [x] Let a phone or another device of the user connect through a private network, once the user pairs it:
  `pair_device`.
- [x] Show terminals and REPLs in windows of the client, and the code of a view or a file in a
  `CodeView`, with the values of the variables in the code of a view.
- [x] Change a value written in the code with a control below its line, such as a slider for a number or a
  color picker for a color.
- [ ] Give each output a type, which the workspace restores when it opens.
- [ ] Give two windows of one view their own scroll position.
- [ ] Detach a window into an OS window, and show a layout inside a window.
- [ ] Export a view, a layout or a workspace: compiled or frozen.
- [ ] Move the tree, the tables, the data views and the code view into a module of their own in
  `DataBrowserCore`, which uses only the public functions of the package
  ([plans/views.md](plans/views.md)).
- [ ] Move the REPLs into a package of their own, `DataBrowserREPL`, and let any client give a REPL its
  terminal ([plans/runtime-and-clients.md](plans/runtime-and-clients.md)).
- [ ] Let every client work without DataBrowserLive, and decide where the server and the code that
  starts DataBrowserLive go ([plans/runtime-and-clients.md](plans/runtime-and-clients.md)).

- [x] `@plot header begin ... end` declares one panel: a header that every layer shares, and one
  layer per line. Named layers, whose results later lines use, remain open.
- [x] `apply(columns => f) * visual(Lines)` calls a Julia function on the header's points, once
  for each group of its categorical roles, and draws its result on the header's axes and roles.
  Each group is a `Computation` of the workspace, which computes it again when one of its items
  or the function's code changes.
- [x] `Scales(color = (; labels = "$(:Chip): Rc = $(contacts.Rc) Ω"))` and `Theme(Legend = ...)` lines in
  `@plot`. The legend has a section per role; roles share a section when one determines the
  others; the legend setting `merge = (:color, :linestyle)` or `merge = true` merges them on request. A text
  reads any value the entry determines, mapped or not; `position = :bottom` and Makie's
  `Legend` settings go in the same line.

- [ ] Decide the open questions of the [group](plans/groupings.md),
  [processing](plans/processing.md) and [storage](plans/storage.md) plans.
- [ ] Tabs: a Julia file together with its windows, which the user, a client and an agent all
  work on ([plans/tabs.md](plans/tabs.md)). The plan is written; nothing of it is built.
- [ ] Resolve tab loading and external editing without rerunning arbitrary top-level effects.
  Processing, analysis, and visualization edits still refresh affected active results automatically.
- [ ] Measure responsiveness on representative scientific projects through the existing benchmarks.
  Separate loading, warm presentation, interaction, copies, and work repeated after display-only
  edits. Choose workloads from actual use; illustrative dataset sizes are not product requirements.
- [ ] Review the standalone graphics grammar, statistical results, shared attribute schemas, and
  the proposal for editing in a client and in code in [Graphics grammar and plot builder](plans/graphics-grammar.md).
- [ ] An inspector of the declaration of a plot, and edits of a plot that keep the formatting and the
  comments of its file ([plot-editor.md](plot-editor.md)).

## 0.12.0 — Array and image views

Add dedicated exploration for multidimensional data. These views use the plot builder and
figure composer where useful while retaining controls for dimensions, slicing, colour, and image
presentation.

- [x] Show an array as a table of its elements and as an image: `TableView` and `ImageView`.
- [ ] Persist supported dense N-dimensional array payloads and verify warm delivery without rereading
  or reading their source items again.
- [ ] Add heatmaps for gridded arrays and suitable tables.
- [ ] Add dimension and slice controls for higher-dimensional arrays.
- [ ] Add editable colour limits, scales, colormaps, and image display settings.
- [ ] Offer every applicable view for a value rather than assigning each value one exclusive
  shape.

## 0.13.0 — Comparison and summary views

Add views for comparing many items and groups. This release builds on filtered item views and
the plot builder so overlays and summaries remain attached to the selections that created them.

- [ ] Add enhanced table plots and multi-trace overlays.
- [ ] Group and style traces by metadata, tags, and group.
- [ ] Add parameter-sweep and pivoted-table views.
- [ ] Add summaries and histograms across selections and groups.
- [ ] Add fit views for common models, beginning with linear fits.

## 0.14.0 — Pipeline inspection

Let users inspect the values produced throughout a project pipeline. The workspace supplies the
chosen value through its normal data-access path; views continue to consume the
payload they are given rather than learning special pipeline logic.

- [x] Share `Computation` definitions between project calls and interactive operations; expose input
  traversal and evaluation of earlier calls through the application API.
- [x] Share native result storage between project and interactive computations, with
  `storage(project, T, folder)` choosing caching by result type. Copy cached native values;
  replay uncached or evicted results. Use the shared evaluator for interactive inputs.
- [x] Apply the type-level storage policy to normal materialization and the stage payload paths.
  Store ordinary Julia results as they are; keep values unsupported by the table cache in native
  stores. Replay uncached values without rescanning the source.
- [x] Record execution duration, completion date and success for each computation revision,
  independently of retained data. Expose these records without evaluating or loading results.
- [x] Return Recipes `read` callback values unchanged; resolve their registration during expansion.
- [x] Expose the results of `read`, `expand`, `process`, `analyze`, collection `process`, and
  collection `analyze` through the shared application API.

- [ ] Move input preparation, scheduling and cache addressing to the computation runtime, and add
  native restoration across workspace openings.

- [ ] Show the computations of an item in a view, with the public API vocabulary, and skip
  operations absent from a project.
- [ ] Coalesce sibling items when moving to a source-level result, and the members of a group when
  moving to a group-level result.
- [ ] Show metadata added by analysis operations beside the corresponding data.
- [ ] Reuse cached results and retain uncached intermediate values within explicit memory bounds.
- [ ] Prototype scientific local-variable capture independently of the inspection of the pipeline. Expose
  capture requests/results through the public API, identify invocation/input/code revisions, and
  never repeat acquisition merely to populate a debug window.
- [ ] Move shared window controls into window menus: input, **Process**, following selection,
  export and arrangement. Keep the settings of a view visible where useful.

## 0.15.0 — Project configuration

Consolidate the existing project-local state into `databrowser.toml`. Entry code remains responsible
for starting the project: Julia or Python code loads or creates the config, defines the project, and
opens the workspace. Reopening means rerunning the same entry code.

- [x] Keep the views, the values of their outputs and states, and the settings of each
  client, such as the layout of its windows, in `databrowser.toml`.
- [x] `tags.txt` and `databrowser.toml` live beside `values.duckdb`, in the folder of the Julia
  environment that is active when the workspace opens. The projects of that environment share one
  file of each kind, with one section per project. The directory scan no longer skips their names.
  The notes file is not connected to items yet; when it is, it goes in the same folder.

- [ ] Define the TOML schema for sources, cache settings, extension state, and reopening analysis
  tabs. Analysis definitions belong in ordinary tab files; the layout of a client is separate
  presentation state. The exact loading/persistence contract is open ([plans/tabs.md](plans/tabs.md)).
- [ ] Only clients and commands write `databrowser.toml`; entry code reads it. A setting is set in
  code or in the file, never in both, so rerunning entry code never undoes changes made in a client.
- [x] Keep the settings of a project in a `ProjectConfig` at `workspace.config`, saved in
  `databrowser.toml` and shown on the settings screen. Its first setting is `cache_memory_limit`.
- [x] Let the project config say whether the project is saved: `save`.
- [x] Let the project config say when a `DuckDBStore` writes: `store_write_interval_s`,
  `store_write_item_limit` and `store_write_memory_limit`.
- [x] Show every setting of the project on a settings screen, from the docstring of its field.
- [ ] Show the settings of a view on the settings screen.
- [ ] Load or create the config from Julia and Python entry code.
- [ ] Edit project settings through the API and a client and write them back predictably.
- [ ] Reopen the saved analysis tabs and layout when the same entry code reopens the project.
- [ ] Keep cache reuse and source changes correct across repeated openings.

## 0.16.0 — Command-line interface

Add a real shell interface over the shared application API. It runs project entry code, obtains the
workspace that code creates, and performs the same data and project operations available from Julia,
Python, and clients. Startup strategy is chosen from measured Julia startup and reuse behavior.

- [ ] Define how a CLI invocation identifies and runs project entry code.
- [ ] Add commands for inspecting projects and workspaces, querying and selecting items, running
  processing, and exporting data or figures.
- [ ] Provide structured output suitable for shell pipelines alongside readable interactive output.
- [ ] Measure startup cost and implement the simplest process-reuse or precompilation strategy that
  makes repeated commands practical.
- [ ] Keep long-running workspace work observable and cancellable from the shell.

## 0.17.0 — Integration and release preparation

Exercise the complete application as one system, keep performance visible, and make installation and
first use straightforward. This version is for repairing the seams found when the Julia API, the client,
Python API, CLI, project configuration, and visual tools are used together on real projects.

- [ ] Install DataBrowser as an ordinary Julia package without hand-assembling its component
  environment.
- [ ] Run the documented examples and at least one substantial real project through the supported
  interfaces.
- [ ] Validate first-party add-on packages can provide types, processing, views, renderers, and
  project scaffolding while project environments pin them normally.
- [ ] Exercise at least one substantial scientific domain package before 1.0 to prove that the public
  extension boundary supports a specialized application. Paid distribution and broad domain coverage
  can follow; agents must be able to reuse the same operations and saved results.
- [ ] Keep browse-while-building, warm reopen, item views, filtering, plotting, and figure editing
  responsive at realistic scales.
- [ ] Complete user documentation for installation, project setup, the client, Julia, Python, and the
  CLI.
- [ ] Resolve the cross-interface inconsistencies and reliability failures found by that use.

## 1.0.0 — Complete DataBrowser application

DataBrowser 1.0 is a cohesive scientific data application built around live Julia projects. A user
can install the package, define a project in ordinary code, browse and organize its items, inspect
the pipeline, query and filter metadata, process data, build and compose figures, and return to the
same project state. The same application capabilities are available through Julia, a client, Python,
and the command line.

- [ ] Tags and notes are dependable project features with complete API and client use.
- [ ] Queries and visual item views support concrete programmatic results and live selections in a client.
- [ ] The workspace engine remains responsive and observable while sources and project code change.
- [ ] The figure composer, plot builder, figure annotations, and generic views cover common
  interactive analysis without project-specific client code.
- [ ] Pipeline results are inspectable through the API and a client using the project's own operation
  vocabulary.
- [ ] Julia, client, Python, and CLI callers share the same application capabilities.
- [ ] Entry code can create or reopen `databrowser.toml`, its project state, tags, notes, cache, and
  saved views.
- [ ] Installation, documentation, examples, diagnostics, and realistic performance checks support
  normal use of the application.

## Longer-term goals

### Packaged application and shareable project bundles

Provide a packaged application that can open a reproducible project bundle containing its Julia
environment, entry code, configuration, data, tags, notes, and optional cache. The bundle becomes the
shareable unit, gives the packaged application one clear entry point, and may instantiate its Julia
environment through Pkg when opened.

### Workflows authored in a client

Extend the basic shared definitions, saved work, and tabs of 0.6/0.11 with richer graphical editing
of analysis workflows. Basic agent/client interplay and reopenable work are earlier requirements.
Full editing of arbitrary Julia programs is not promised; recognized expressions remain editable
through both code and menus. See [plans/tabs.md](plans/tabs.md).

### Production streaming and acquisition

Build on the recovery/retention and source-capability contracts established during engine work.
Implement bounded recording and arrival queues, lag/overflow reporting, the members that a group `process` takes
from a stream, as a snapshot or a window, multiple-source routing, and shared communication infrastructure for source packages.
Separate per-connection ordering, timeout/cancellation, and observable failure handling from
instrument-specific protocols and scientific measurement procedures. Acquisition controls use the
same public operations as scripts and agents; ordinary data views remain source-independent.
The precise release scope is not assigned yet.

### First-party analysis add-ons

Build substantial XPS, ellipsometry, semiconductor, ferroelectric, and other analysis add-ons from
the same extension surfaces. An add-on supplies reusable code and may provide project scaffolding
while each project keeps its own configuration and data.
