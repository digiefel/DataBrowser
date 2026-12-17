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

**The Tanim prototype's model** is in its runtime, `tanim-claude/src/runtime.js`. It follows the
choices of that prototype, not the intent above. A document is a set of *cels*, named things
with geometry, such as a heading, a term inside an equation or a circle in a drawing. *Named
values*, numbers such as the `playhead` that moves from slide to slide, a slider, or `time`, decide
which cels exist and where. When a value changes, Tanim compares the cels before and after and
animates the difference: a cel with the same name on both sides moves or changes its paint, a new
cel enters, and a missing one exits. Text and drawings are carried from place to place, never
averaged; only the outline of a part of a figure of states bends into its new shape. A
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
- **The runtime is a package of its own**, a JavaScript package with its own tests, which Tanim and
  WgpuMakie both embed. Tanim needs it with no Julia installed, so the runtime cannot live inside
  WgpuMakie. TODO: its repository and name.

### The file, on OpeningManim

The file extends the one that the Tanim prototype's `states` reads today
(`tanim-claude/src/states.typ`): an SVG in which each state is a group with `data-state`, and each
part of the figure is a group inside it with `data-name`. One element is new: the transitions,
which the runtime plays when it moves into a state. Any part they leave out changes in the default
way. These are the first two steps of [OpeningManim](#openingmanim):

```xml
<svg viewBox="0 0 1420 800">
  <g data-state="1">
    <g data-name="title">  … the outlines of "This is some Typst" …        </g>
    <g data-name="basel">  … the outlines of the sum …                     </g>
  </g>
  <g data-state="2">
    <g data-name="title">  … the outlines of "That was a transform", top left … </g>
  </g>
  <metadata data-transitions>
    [{"to": "1", "together": [{"write": "title", "duration": 2},
                              {"fade-in": "basel", "shift": [0, 100]}]},
     {"to": "2", "together": [{"fade-out": "basel", "shift": [0, 100]}]}]
  </metadata>
</svg>
```

In state 2, `title` is on both sides, so it morphs by default; `basel` is gone, and its transition
says how it leaves. A Tanim page holds the same elements inside its HTML, and WgpuMakie writes them
into the SVG files it saves.

WIP: this sketch is to be written out in full by hand for the whole of OpeningManim, and played by a
first runtime, before Tanim or WgpuMakie write it. TODO: how the file holds sliders and `time`,
updaters' saved frames, and a pointer to compiled code.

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

- **Shapes are blended point by point.** `Transform` and `morph` pair the points of two outlines
  and move each point between them, as Manim does, and as OpeningManim's grid needs. This replaces
  the prototype's rule that geometry is never averaged. Its reason still holds for one case: a part
  that turns around a center, such as the Moon on its orbit, moves through the angle, with a
  rotation, and not along the straight line between its two outlines.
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
- **WgpuMakie draws the states.**
- **A slider joins Typst and Julia by its name**: a value `k` in Julia and a slider `k` in Typst
  are the same value, the way two parts with the same name are the same object.
- **The runtime asks an SVG and the WebGPU viewer the same things**: show the figure at given
  values, name its parts, and give the outline of a part as the reader sees it. For an SVG, the
  runtime answers from the figure's data; the viewer answers by drawing the frame and projecting
  the part onto the screen. So Typst text can morph into a part of a figure in the viewer, 3D
  included: it lands on the part as the camera sees it at that moment, and the live view takes
  over. The author chooses between an SVG and the viewer when they save the figure from Julia.

### What documents need from WgpuMakie

The needs of documents decide what WgpuMakie's SVG export writes and which features its WebAssembly
viewer has.

The SVG export writes:

- each part of the figure as a group named after its part of the plot, such as `f` or
  `x axis/ticklabels`, so that a part with the same name in two states is the same object;
- several states of a figure in one file, each a group with `data-state`;
- the transitions between the states, in the format of [The file, on OpeningManim](#the-file-on-openingmanim);
- for code that runs on every frame, the shapes it gave at each saved frame;
- a copy of the runtime, so that the figure plays when opened alone in a browser.

TODO: the SVG export still writes SMIL animation; the runtime replaces it.

The viewer answers the same three questions as an SVG, so that the runtime treats both alike:

1. show the figure at given values: a state, `time`, or a slider;
2. name the parts of the figure;
3. give the outline of a part as the reader sees it, projected onto the screen, so that Typst text
   can morph into a part of a 3D figure.

### What each program adds

Tanim works alone, and each program added to it lets more things move. Each row adds to the one
above:

| Programs | What moves in the browser |
|---|---|
| Tanim | Tanim's own text, equations and drawings, with the transitions of the library |
| Tanim and WgpuMakie | also Makie figures: saved states and frames, as SVG or in the viewer |
| Tanim, WgpuMakie and Grafico | also parts named after the data they show, and Grafico's motion functions as transitions |
| the same, with compiled code | also a figure's own Julia code that runs on every frame |

### Code that runs on every frame

Some animations are code that runs on every frame. In Manim, these are *updaters*, functions
that change a shape from a value, such as `time` or a `ValueTracker`, at each frame. Most of
Manim's gallery uses them. The author writes such a function in Julia, and the browser has no
Julia, so a saved figure carries the function in one of three forms. The author picks one when
saving:

```text
  the figure's function: y = sin.(x .+ t), at each value of t
   │
   ├─ saved      WgpuMakie runs it at each frame        plays in any browser;
   │             while saving, and writes the shapes    only the values it saved
   │
   ├─ compiled   WasmTarget turns it into WebAssembly;  any value of t or of a slider;
   │             the runtime calls it at each frame     only what maps onto drawn shapes
   │
   └─ live       Julia connects to the open page        anything Julia can do;
                 and draws the figure                   needs Julia running
```

**Saved shapes stay small for most animations.** Two scenes of Manim's gallery, recorded by
`tanim-claude/probes/manim-examples/record.py` at 30 frames a second, gzipped:

| Manim scene | What it shows | As states and transitions | Every shape at every frame |
|---|---|---|---|
| `OpeningManim` | text and equations that change, then a grid bent by a function: 10 steps, 15 s | 44 kB | 5,736 kB |
| `SineCurveUnitCircle` | a dot on a circle draws a sine curve: updaters on 255 of 285 frames | 81 kB | 631 kB |

In `OpeningManim`, every animation is a transition of the library, and no shape needs saving frame by
frame. In `SineCurveUnitCircle`, the updaters change shapes on almost every frame, and the saved
shapes of those frames make up nearly all of its 81 kB. A slider, however, can take any value, so a
saved figure can only follow a slider at the values it saved.

**Compiled code reaches only what maps straight onto drawn shapes.** The author's function is
usually simple enough for WasmTarget. Makie's own code, between that function and the shapes it
draws, is not:

```text
 the author's function       Makie's recipe code               what is drawn
 sin.(x .+ t)          ──►   turns data into shapes:     ──►   lines, points, meshes,
 compiles                    bars, contours, histograms,       text, images
                             axis limits, ticks, layout
                             does not compile: untyped
                             dictionaries, FreeType for text
```

So a compiled figure can change the points of a line or a scatter plot, the vertices of a mesh, the
heights of a surface, the values of an image, colors and transforms. A bar plot, a contour or a
histogram cannot follow the value, and the axes keep the limits and ticks they had when saved. For
an SVG, the runtime writes the function's arrays into the shapes of the page; for the viewer, it
hands them to the graphics card. TODO: the compiled function and WgpuMakie's viewer are two
WebAssembly modules in one page; nobody has tried this yet.

**WgpuMakie compiles the figure when it saves it**, because it owns the figure's computation.
DataBrowser's compiled views, in [the embeddable visualization
plan](DataBrowser%20embeddable%20visualization%20plan.md), reuse the same step for whole views of a
workspace.

## Examples to write out

WIP. Each one as the code its author writes, in Typst and in Julia.

- **An article like Ciechanowski's**: the reader scrolls, figures change with the text and with
  sliders, and several figures are in 3D and turn under the mouse.
- **An explanation like a 3Blue1Brown video**: one long sequence over time; equations rearrange,
  terms fly into a plot, the plot grows a new curve, the camera moves.
- **Every example of [Manim's gallery](https://docs.manim.community/en/stable/examples.html)**, 27
  in all, from `ManimCELogo` to `ThreeDSurfacePlot`. `tanim-claude/probes/manim-examples/` renders
  them with Manim 0.22.1 into `gallery.html`, each beside its code, to compare against.
- **Drawings made with [CeTZ](https://typst.app/universe/package/cetz)**, the best-known Typst
  package for illustrations: any CeTZ drawing animates, with CeTZ's own `name:` on its parts.
  Nothing reads a CeTZ drawing today: the Tanim prototype dropped CeTZ for drawing functions of its
  own (`tanim-claude/src/draw.typ`), and `tanim-claude/probes/tracing` shelved a patched CeTZ.
  TODO: how Tanim gets the named parts out of a CeTZ drawing, which `cetz.canvas` returns as one
  picture.

### OpeningManim

The first example of the gallery's last section. In Manim:

```python
class OpeningManim(Scene):
    def construct(self):
        title = Tex(r"This is some \LaTeX")
        basel = MathTex(r"\sum_{n=1}^\infty \frac{1}{n^2} = \frac{\pi^2}{6}")
        VGroup(title, basel).arrange(DOWN)
        self.play(Write(title), FadeIn(basel, shift=DOWN))
        self.wait()

        transform_title = Tex("That was a transform")
        transform_title.to_corner(UP + LEFT)
        self.play(
            Transform(title, transform_title),
            LaggedStart(*[FadeOut(obj, shift=DOWN) for obj in basel]),
        )
        self.wait()

        grid = NumberPlane()
        grid_title = Tex("This is a grid", font_size=72)
        grid_title.move_to(transform_title)
        self.add(grid, grid_title)
        self.play(FadeOut(title), FadeIn(grid_title, shift=UP), Create(grid, run_time=3, lag_ratio=0.1))
        self.wait()

        grid_transform_title = Tex(r"That was a non-linear function \\ applied to the grid")
        grid_transform_title.move_to(grid_title, UL)
        grid.prepare_for_nonlinear_transform()
        self.play(grid.animate.apply_function(lambda p: p + np.array([np.sin(p[1]), np.sin(p[0]), 0])),
                  run_time=3)
        self.wait()
        self.play(Transform(grid_title, grid_transform_title))
        self.wait()
```

In Tanim, each `self.play` is a slide, and the document moves to the next slide by itself, as a
video does. A slide lists the transitions it needs; any part it leaves out changes in the default
way: a part with the same name on both slides morphs, a new part fades in, and a missing part fades
out.

```typst
#import "@preview/tanim:0.1.0": tanim, slide, draw, write, fade-in, fade-out, create, morph, stagger
#import "@preview/cetz:0.5.2"

// Manim's frame is 14.2 by 8 units; here one unit is one centimeter.
#set page(width: 14.2cm, height: 8cm, margin: 0pt, fill: black)
#set text(fill: white, size: 20pt)
// TODO: the syntax for a document that plays by itself. Here: after each slide's transitions end,
// hold 1 s, then go on, as Manim's `self.wait()`.
#show: tanim.with(advance: auto, hold: 1s)

// Manim's NumberPlane, as a CeTZ drawing: a line every unit, each with its own name, bent by `f`.
#let plane(f: p => p) = draw({
  import cetz.draw: *
  group(name: "grid", {
    for x in range(-7, 8) {
      let paint = if x == 0 { white } else { rgb("#29abca") }
      line(..range(-40, 41).map(i => f((x, i / 10))), stroke: paint, name: "x" + str(x))
    }
    for y in range(-4, 5) {
      let paint = if y == 0 { white } else { rgb("#29abca") }
      line(..range(-71, 72).map(i => f((i / 10, y))), stroke: paint, name: "y" + str(y))
    }
  })
})
#let bend((x, y)) = (x + calc.sin(y), y + calc.sin(x))
#let corner(body) = place(top + left, dx: 0.5cm, dy: 0.5cm, body)

// `shift` is the way a part moves while it fades: (0cm, 1cm) is 1 cm down.
#slide(transitions: (write(<title>), fade-in(<basel>, shift: (0cm, 1cm))))[
  #align(center + horizon)[
    #box[This is some Typst] <title>
    $ sum_(n=1)^infinity 1/n^2 = pi^2/6 $ <basel>
  ]
]

// <title> has new words in a new place, so it morphs. <basel> is gone, so it fades out.
#slide(transitions: (fade-out(<basel>, shift: (0cm, 1cm)),))[
  #corner[#box[That was a transform] <title>]
]

// <title> is gone, and the grid draws itself line by line, each line starting 10 % into the one
// before.
#slide(transitions: (
  fade-in(<grid-title>, shift: (0cm, -1cm)),
  stagger(create(<grid>), by: 0.1, duration: 3s),
))[
  #plane()
  #corner[#box(text(size: 30pt)[This is a grid]) <grid-title>]
]

// Every line of the grid has the same name and the same number of points in both slides, so each
// one morphs point by point into its bent shape, as in Manim.
#slide(transitions: (morph(<grid>, duration: 3s),))[
  #plane(f: bend)
  #corner[#box(text(size: 30pt)[This is a grid]) <grid-title>]
]

#slide[
  #plane(f: bend)
  #corner[#box[That was a non-linear function \ applied to the grid] <grid-title>]
]
```

Manim's own record of the scene, from `record.py`, matches this:

| Moment | Manim's animations | In Tanim |
|---|---|---|
| 0–2 s | `Write` the title (2 s, as Manim stretches it for longer text), `FadeIn` the sum, moving down | `write`, `fade-in` with `shift` |
| 3–4 s | `Transform` the title; `LaggedStart` of one `FadeOut`, since the sum is a single part | the default morph; `fade-out` |
| 5–8 s | `FadeOut`, `FadeIn` moving up, `Create` the grid over 3 s, staggered by 0.1 | the default fade; `fade-in`, `stagger(create(…))` |
| 9–12 s | the grid's points move to their bent places over 3 s | `morph` |
| 13–14 s | `Transform` the title | the default morph |

- **The title says "This is some Typst".** Manim's says "This is some LaTeX", with the LaTeX logo.
- TODO: the slide repeats the grid and the title to keep them, as in `figure-states.typ`. A way to
  keep a part from the slide before would make this shorter.
- TODO: `draw` stands for a function that reads the names out of a CeTZ drawing, which does not
  exist yet; see [Examples to write out](#examples-to-write-out).
