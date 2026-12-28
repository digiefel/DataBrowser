# Graphics grammar and plot builder

Target design. Grafico implements the grammar, and its docstrings of `@plot`, `apply`, `Scales` and
`annotate` describe what works today. This plan holds what is still open.

The accepted panel and source-editing interactions live in [plot editor](../plot-editor.md).
[Fitting](fitting.md) owns numerical behavior. [Processing](processing.md) owns shared execution;
plots do not introduce another workspace engine.

## Scope

A graphics grammar composes data, mappings, statistics, geometries, positions, scales,
coordinates, facets, guides and themes. It must cover ordinary scientific work beyond curves:
images, heatmaps, scattered points, interpolation, distributions and multidimensional data.
These examples define breadth; they are not claims of complete implementation.

Grafico must also work with ordinary Julia data without a workspace or GUI. Native
statistical results and coefficients must be usable without rendering. A workspace plot can
publish/reuse a tracked computation through the same model as other analysis; defining it in a
plot must not force the author to write the same calculation again elsewhere.

Common plots must be authorable entirely through the GUI. The GUI and editable source describe
the same plot within a supported declaration grammar. Arbitrary Julia helpers remain ordinary
code referenced by that grammar; lossless graphical editing of arbitrary functions is not the
scope.

## Accepted form of a fit in a plot

A line `name = fit(...)` of `@plot` names its result, as a line `name = apply(...)` does. Other layers,
labels and the Inspector read that result.

```julia
@plot data(table) * mapping(:x, :y; color=:series) begin
    visual(Scatter; markersize=6)
    gain = fit((x; slope, offset) -> slope * x + offset, (slope=1.0, offset=0.0))
    gain * visual(Lines; linewidth=2)
    Scales(color = (; labels = "$(:series): gain = $(gain.slope)"))
end
```

`fit(curve, starts; ...)` fits a curve once for each group of the points; [fitting](fitting.md)
specifies it.

## Shared requirements

Use a useful inferred grouping default with an explicit override: users should not routinely
need to write `group`. It can be overridden with `nothing` or a series value. The exact
inference algorithm is open. Keeping statistical groups distinct from aesthetics does not mean
requiring a separate grouping declaration for every plot. Pooling within facets explicitly uses
`group=nothing` and resolves varying inherited aesthetics; clearing color alone is insufficient.

Initial figures auto-fit. Style, guide and layer changes preserve the user's viewport when axis
semantics stay the same; explicit reset uses current automatic limits. Retain panel/facet identity.
The exact reset policy for changed data or axis mappings remains to be specified. Viewport state
is not a fit domain or implicit input filter.

- Keep population grouping distinct from color and other aesthetics. Continuous color does not
  automatically split observations into separate analyses. Input mappings and mappings of a
  computed result must not be confused with direct Makie attributes.
- Expose attributes supported by the chosen Makie primitive. Discovery, documentation,
  validation, completion and GUI controls should share infrastructure rather than require
  bespoke macro/widget code for each keyword.
- Preserve native models and reusable values. A table of summaries may help inspection; it
  does not replace the native result or prescribe that every result is scalar metadata.
- Labels, legends, bands and curves read the same result. Style, visibility and drawing-order
  changes do not refit or delete that result. Stable references must survive layer reordering.
- Legends need editable content, samples, order, placement and Makie presentation settings.
  Text annotations come early; better avoidance follows evaluation of available facilities.
- Expose data and result provenance to the Inspector and shared data access, including values
  computed from several inputs. A plotting window is not the sole owner of a calculation.

These are design requirements. The public extension/schema and retained-result APIs that fulfill
them still need proposals and verification.

## Open design and implementation work

1. Complete the grammar coverage and extension contract: custom statistics, output schemas,
   cardinality, grouping/facets, coordinates, scales and guides. Do not infer a complete contract
   from the `apply` lines alone.
2. Let the workspace drop the computation of a group of `apply` once no plot has the points of that
   group. Today it stays until the workspace closes.
3. Define result naming and field collisions consistently with fitting. Decide how callers obtain
   native models and a table of grouped summaries.
4. Complete common GUI authoring: data/mappings, layers, statistics, images/heatmaps, labels and
   legends. A read-only generated code preview does not meet the code-panel requirement.
5. Implement source edits that preserve user text, comments and formatting. Specify supported
   syntax, source identity, undo, external-file edits and revision checks before applying a patch.
   Inline controls and explicit insertion actions follow [plot editor](../plot-editor.md#editing).
6. Check public Makie attribute coverage and help against actual supported primitives, including
   custom recipes. Do not present a few built-in controls as complete discovery.
7. Draw a zoomed inset as a placed plot, such as `T(0.6, 0.55) * U(0.35) * plot`, in place of
   `inset(...)`, whose rectangle is four numbers. An inset then combines and animates as any other
   mark.
8. Decide whether the result of `apply` moves from Grafico into Core, as a general record of what a
   function produced from which inputs.
