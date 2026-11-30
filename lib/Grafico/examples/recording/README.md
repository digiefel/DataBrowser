# Native Makie timelines in offline documents

Run `generic.jl` to build an ordinary reactive Grafico plot beside a histogram,
then add a 3D mesh, heatmap, and changing text through Makie. One Grafico motion
changes their existing Observables. Makie's `record` overload writes the HTML page,
with a vector picture of the start and of the end:

```julia
record(fig, "story.html", playback)
```

With WGLMakie, the HTML stores native shader programs, numeric buffers, textures,
camera matrices, layout, and visibility, and replays them in retained WGLMakie
objects. Every sampled state is independently seekable; rendering an earlier state
does not replay callbacks. Identical buffers and glyph bitmaps are stored once.
`framerate = 30` is the default sampling rate. The native recipe creates geometry
and styling; the page uses the backend's update methods.

The figure and source Observables return to their previous values afterwards.
Loading these backends enables optional Grafico extensions; DataBrowser and Tanim
do not acquire runtime dependencies on them.

This exports the authored timeline. Free mathematical controls require their
functions compiled as well; the separate `../offline` experiment demonstrates
that computation path. Timeline sampling does not export arbitrary Julia event
callbacks or infer correspondences between unrelated observations. Complete-chart
morphs match native panels by their contents and layers by order; incompatible states crossfade.

Use the Julia environment in this directory, or another environment containing
Grafico, WGLMakie and CairoMakie. From a persistent Julia session:

```julia
include("/absolute/path/to/Grafico/examples/recording/generic.jl")
```

`check.jl` repeats recording from an intermediate state and verifies source-value
restoration, backend preservation, and cleanup of temporary observers.

After installing the browser test dependencies, `npm test` checks the generated
HTML with networking disabled. Pass another exported HTML path to
`node check-browser.mjs` to apply the same checks. They cover 13 nonblank
positions, repeatable backward seeking, retained canvas identity, the button that
moves to the next state, and the absence of network requests, WebSockets and
JavaScript errors. They do not
establish every Makie recipe or rendering throughput on other browsers.

The scientific RTN authoring example remains `../rtn/rtn.jl`; `../rtn/export.jl`
uses the same recording method.

`composition.jl` uses the same environment for a chart that zooms and becomes an
inset: `placement * plot`, where `placement` is an Observable. Run it in Julia, then run
`npm run test:composition` to check the retained canvas, forward and backward
seeking, and playback without network access.

`derivation.jl` is a 32-line authoring example using a separate synthetic dataset.
`to(histogram_view => distribution; from = signal)` transfers observations and
counts them on arrival. Ordinary array views supply the two readings of a second
plot; `duration = 16` gives that explanation more time. Run the file in Julia,
then `npm run test:derivation` to check the offline output.


`morph.jl` changes an ordinary GoG curve's data, colour, and line width with
`to(fig => next_plot)`, then introduces a second panel with the same call. The
curve stays fully visible while its panel narrows; the new panel grows into the
space being opened. Both keep Makie’s default text sizes and layout.
Run `npm run test:morph` after recording to check offline playback and backward
seeking. Makie's default fonts, palette, grid, and axis styling remain in use.

`steps.jl` saves a figure that steps through three named states, with `save`.
