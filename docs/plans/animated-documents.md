# Animated documents

This plan keeps three kinds of statement apart:

- **Intent**: what the author of these programs wants. Only the author changes it.
- **Today**: what the code and the prototypes do now, with the file that shows it.
- **Proposal**: how the pieces could fit, as inferred while writing this plan. Nothing here is
  decided.

## Intent

**What it is for.** Explanations in the browser: articles like Bartosz Ciechanowski's, a fully
animated talk on a scientific paper, and explanations like a full 3Blue1Brown video, without learning
Manim and without recording a video. The browser is the one place that can host an article, a talk
and a web page, and anything between them; whether a document has pages matters least. Typst gives
the typography, layout, and styling. The documents are interactive, but above all they play over time.

**The gap it fills.** JavaScript slide frameworks such as Reveal, static document generators, and
animated data each cover a part; Tanim joins them.

**Figures in a talk.** Once the machinery exists, a talk names figure 1, then figure 2, with a light
description of what changes between them, mostly about styling, and the change animates by itself,
like Morph in PowerPoint.

**No hand-made glue.** Figures are not only made in Tanim: figures of data come from Julia. The author
does not connect Tanim to Grafico or WgpuMakie by hand.

**3D belongs in documents too.** A Tanim document without 3D animation would not be ideal.

**Clean programs.** Each program can be described in one sentence that mentions no other:

- **Tanim**, a Typst package for writing documents that move. Being Typst, it is also a language for
  authoring and drawing figures and content, not only for placing them.
- **Grafico**: turns data into figures.
- **WgpuMakie**: draws Makie figures, on screen or into files.

The setup stays clean as long as:

1. each thing has one owner;
2. no program knows another, and they meet only through a public format that any other program
   could also write or read;
3. each works alone: a saved figure plays in any browser, and Tanim takes figures from any program;
4. the format where they meet holds few ideas, and they rarely change.

**Saved figures** work without Julia, and Grafico and WgpuMakie keep their own tests, apart from
DataBrowser, since they will move to their own repository.

## Today

**The Tanim prototype's model** is in `tanim-claude/docs/model.md`. It records the choices of that
prototype, not the intent above. A document is a set of *cels*, named things
with geometry, such as a heading, a term inside an equation or a circle in a drawing. *Named
values*, numbers such as the `playhead` that moves from slide to slide, a slider, or `time`, decide
which cels exist and where. When a value changes, Tanim compares the cels before and after and
animates the difference: a cel with the same name on both sides moves or changes its paint, a new
cel enters, and a missing one exits. Geometry is carried from place to place, never averaged. A
`canvas`, such as a WebGL scene, is one opaque cel that crossfades.

**A talk with figures that grow from one another already runs** with the prototypes, in
`tanim-claude/examples/figure-states.typ`. The Julia script describes each state as a plot and saves
them together; CairoMakie draws them:

```julia
using Grafico, CairoMakie

rows = [(x = Float64(i), y = 0.8i + 0.6sin(i), parity = isodd(i) ? "odd" : "even") for i in 1:16]
line(x; a = 1.0, b = 0.0) = a .* x .+ b

points = @plot data(rows) * mapping(:x => "Time (s)", :y => "Reading (V)") begin
    visual(Scatter)
end
fitted = @plot data(rows) * mapping(:x => "Time (s)", :y => "Reading (V)") begin
    visual(Scatter)
    f = fit(line, (a = 1.0, b = 0.0))
    f * visual(Lines)
end
colored = @plot data(rows) * mapping(:x => "Time (s)", :y => "Reading (V)") begin
    mapping(color = :parity) * visual(Scatter)
    f = fit(line, (a = 1.0, b = 0.0))
    f * visual(Lines)
end

save("readings.svg", :points => points, :fitted => fitted, :colored => colored)
```

Each part of the figure is a group with a name: a line takes the name of its line in the plot, such
as `f`, and the parts of an axis take Makie's names, such as `x axis/ticklabels`. The talk names a
state on each slide:

```typst
#let readings = states(read("readings.svg"), name: "readings")

#slide[
  = Sixteen readings
  #readings("points")
]
#slide[
  = A straight line through them
  $ F(t) = a t + b $
  #readings("fitted")
]
#slide[
  = Odd and even readings
  #readings("colored")
]
```

From the first slide to the second, the dots stay, the line `f` enters, and the equation enters with
the new heading. From the second to the third, the dots keep their places and change color.

**WgpuMakie** saves a figure as an SVG, still or animated: `save("wave.svg", fig; duration,
framerate)` sets the figure's time, `events(fig).tick`, at each frame, and writes the frames as SMIL
animation that blends from frame to frame. Its WebGPU viewer shows a figure in a web page.

## Proposal

Inferred while writing this plan from the intent; none of it is decided. The prototypes are a
reference, not a constraint.

### One runtime moves everything on the page

The *runtime* is a JavaScript program in the browser that moves every part of a document: Tanim's
own text, equations and drawings, and the figures from Julia, in the same way. A document with no
figures uses it too. Tanim and WgpuMakie write the same kind of data, and the runtime is the one
program that reads it:

```text
 Typst                                    Julia
┌─────────────────────────────┐    ┌─────────────────────────────────┐
│ Tanim                       │    │ Grafico: the plot, part names   │
│ headings, equations,        │    │ WgpuMakie: draws the parts at   │
│ drawings, transitions       │    │ each state, time, slider value  │
└──────────────┬──────────────┘    └────────────────┬────────────────┘
               │ talk.html                          │ readings.svg
               ▼                                    ▼
      ┌──────────────────────────────────────────────────────────┐
      │ parts         h1.0, f, x axis/ticklabels                 │
      │ values        time, slider k, state "fitted"             │
      │ transitions   create f, 1 s; morph h1.0, 0.5 s           │
      │ combinations  sequence, together, stagger                │
      └─────────────────────────────┬────────────────────────────┘
                                    ▼
                    ┌───────────────────────────────┐
                    │ runtime: a library of         │
                    │ transitions, in JavaScript    │
                    └───────────────────────────────┘
```

- **The data holds four ideas.** Parts have names, and a part with the same name in two states is
  the same object. Values are `time`, sliders and states. A transition is a name, its settings and
  its timing. Transitions combine in a `sequence`, `together` or with a `stagger`, as Grafico's
  motion functions do and as Manim's `Succession`, `AnimationGroup` and `LaggedStart` do. The Tanim
  prototype's `states` already moves between the named states of a figure.
- **A saved figure holds a copy of the runtime**, so it plays when opened alone in a browser. A
  Tanim page loads the runtime once, for its own content and for every figure on it.
- **The runtime has its own owner.** Its folder sits next to WgpuMakie for now, with its own tests
  and no Julia, because WgpuMakie is the only program that writes figures today. TODO: where it
  lives once Grafico and WgpuMakie have their own repository.

### Transitions are a library of JavaScript functions

Each kind of transition is one JavaScript function, as each kind of animation is one class in
Manim. A transition takes a part and its progress `t`, from 0 to 1, and gives the attributes of the
part at `t`. When CSS can do the motion, the transition hands keyframes to the browser with
`element.animate()`, the Web Animations API: the browser runs moves, turns and fading on the
graphics card, and a script can pause and seek them. Otherwise the transition computes the part on
each frame. The shape of a path is the main case, because WebKit cannot animate it with CSS
(measured in WebKit 27.2 and Safari 27.0).

Each row is a kind of Manim animation:

| Manim animation | What changes | How the runtime does it |
|---|---|---|
| `FadeIn`, `FadeOut` | opacity | `element.animate()` |
| `Shift`, `Rotate`, `Scale`, `ApplyMatrix` | position, angle, size | `element.animate()`, with a transform |
| `Create`, `Write`, `Uncreate` | how much of the outline is drawn | `element.animate()`, on the dash offset of the stroke |
| `Indicate`, `set_color` | color, size | `element.animate()` |
| `MoveAlongPath` | position along a curve | samples the curve into keyframes for `element.animate()` |
| `Transform`, `TransformMatchingTex` | shape of a path | on each frame: pairs the points of both shapes and blends them |
| `ApplyPointwiseFunction`, `Homotopy` | shape, bent by a function | on each frame |
| updaters, `ValueTracker` | anything that follows a value | on each frame |
| `LaggedStart`, `Succession`, `AnimationGroup` | timing | data: `stagger`, `sequence`, `together` |
| camera moves | the view | 2D: a transform on the whole document; 3D: the WebGPU viewer |

- **Authors add transitions.** A new transition is a JavaScript function, added to the library
  under a name. Typst refers to it by that name and its settings, as it refers to the built-in
  ones, because Typst cannot hand a function to the browser (the Tanim prototype checked this in
  Typst 0.15.1).
- **Tanim writes the light description of a transition**, in Typst next to the slide, by choosing
  transitions from the library. With no description, parts with the same name change into each
  other and new parts fade in, as with Morph in PowerPoint. TODO: the syntax.

### Figures from Julia

- **Only Julia knows which mark shows which data.** Where a transition needs that, such as dots that
  fly from a scatter plot into the bars of a histogram, Grafico writes it into the names, so a
  document matches the marks by name.
- **WgpuMakie draws the states**, instead of CairoMakie, so one renderer draws every figure.
- **A slider joins Typst and Julia by its name**: a value `k` in Julia and a slider `k` in Typst
  are the same value, the way two parts with the same name are the same object.
- **The runtime asks an SVG and the WebGPU viewer the same things**: show the figure at given
  values, name its parts, and give the outline of a part as the reader sees it. For an SVG, the
  runtime answers from the figure's data; the viewer answers by drawing the frame and projecting
  the part onto the screen. So Typst text can morph into a part of a figure in the viewer, 3D
  included: it lands on the part as the camera sees it at that moment, and the live view takes
  over. The author chooses between an SVG and the viewer when they save the figure from Julia.

## Examples to write out

WIP. Each one as the code its author writes, in Typst and in Julia.

- **An article like Ciechanowski's**: the reader scrolls, figures change with the text and with
  sliders, and several figures are in 3D and turn under the mouse.
- **An explanation like a 3Blue1Brown video**: one long sequence over time; equations rearrange,
  terms fly into a plot, the plot grows a new curve, the camera moves.
