# Code editor

The [vision](../vision.md) sets the goals for the web client's structural code editor (modeled on
Hazel) and splits its work between an in-browser parser, the Julia host, which answers questions about the code, and
the client API; [Runtime and clients](runtime-and-clients.md) follows a file save to redrawing, and
[tabs](tabs.md) covers analysis files and debug windows. Nothing here is built yet: the parser,
the answers of the host, legal code drags, and runtime value capture remain open.

## Structure while typing

Hazel's parser produces a complete syntax tree for any text by inserting a *hole* — a placeholder
treated as an expression by the rest of the editor — wherever code is incomplete, so typing never
leaves the editor without syntax structure. Our editor needs a similar parser for Julia that reacts
to every keystroke without a round-trip to another process, while the host still parses
saved files with Julia's own parser.

Four parser candidates have these properties:

- **tylr** is Hazel's parser. The paper "Syntactic Completions with Material Obligations" (OOPSLA
  2025) proves its latest algorithm turns any token sequence into a well-formed term by extending
  operator-precedence parsing over a precedence grammar. Its documented limits are minimal
  optimization (staying responsive below roughly 100 lines), no incremental parsing, and an
  OCaml/Reason implementation compiled to JavaScript for the browser.
- **JuliaSyntax.jl** is Julia's built-in parser. With `ignore_errors=true`, it returns a tree
  containing `error` nodes: a stray `)` becomes one error node leaving later statements intact,
  whereas an unclosed `(` swallows the next line and a missing `end` swallows the rest of the file.
  It lacks incremental parsing, and Julia-to-WebAssembly compilers able to run it in the browser
  remain experimental.
- **tree-sitter-julia** runs in a browser as WebAssembly and parses incrementally, yet lacks an
  active maintainer and misparses some valid Julia syntax.
- **lezer-julia** is the CodeMirror 6 grammar used by Pluto; it always returns a tree and parses
  incrementally, yet also misparses some valid Julia syntax.

How well tylr's approach fits Julia is untested, because Julia relies on newlines ending
statements, significant whitespace inside brackets (`[a -b]`), juxtaposition (`2x`), macros, and
nested string interpolation — none of which reduces cleanly to operator precedence.

## Meaning: answers from the Julia host

The Julia host has the project loaded, so it answers the editor's questions about the code itself: what can follow
here, where a name is defined, and what type an expression has. A separate language server would load the project and
its packages a second time, and would not know which values the functions of the project have received. The
questions and answers go through the [client API](client-api.md), and an adapter can offer the same answers to VS
Code over the Language Server Protocol (LSP).

Julia already has most of what the host needs:

| The editor asks | The host uses |
| --- | --- |
| What can follow here? | `REPLCompletions`, the completion of Julia's REPL, for names, fields and methods |
| What type does this local variable have? | type inference on the text up to the cursor, with the argument types of the calls that ran |
| Where is this defined? | `CodeTracking` and Revise for functions and types, and the scope analysis of the package JuliaLowering for local variables |
| What does this function do? | the docstring that is already loaded |

The argument types matter most. In `process(data, metadata)`, the text says nothing about `data`, while Julia
keeps the types of the calls that it compiled, such as `process(::Trace, ::Dict{Symbol,Any})`. With them, the host can
complete the fields of `data`, and of every variable computed from it. This also works on text that is not saved,
because inference reads the code without defining it.

Two parts remain to be solved. Inference that starts from a list of statements gives no type for a function inside them,
such as `x -> x.gain`. Also, a function that never ran has no argument types, so its author has to select an item first
or write the types.

The editor also needs proofs for drags, that is the scope of every name and the side effects of every expression, and
the call sites of each method, combined from the calls that ran and from inference.

## Dragging code

In [the Hazel clip](https://declarative-dragging.github.io/clips/hazel-refactoring.mp4) from
[Declarative Dragging](https://declarative-dragging.github.io/D2.pdf), a user grabs an expression
without selecting text and drags it across brackets and scopes. During the drag, the editor previews
valid drop targets and restructures surrounding code automatically, unifying five refactorings under
one gesture:

| Operation | Dragged syntax | Editor action |
| --- | --- | --- |
| Extract | an arithmetic expression | binds the expression to a new name |
| Hoist with dependencies | an expression out of its scope | moves the expression together with the local variables it uses |
| Swap params | a function parameter past another | swaps the parameters and updates arguments at every call site |
| Flip branches | one branch of an `if` past the other | swaps the branches and negates the condition |
| Hoist, or Join into tuple | a `let` binding out of its enclosing expression | moves the binding outward or merges it with another binding |

Julia complicates two of those operations. First, unlike Hazel's pure language, Julia allows side
effects, so hoisting an expression out of a loop makes it run once instead of every iteration.
Second, dispatch depends on runtime types, so Swap params must combine observed calls with inference
and ask the user to confirm uncertain call sites. Macros add a third complication by rewriting their
arguments arbitrarily; one proposal leaves macro arguments untouched unless the macro declares how
it uses them, as DataBrowser's own macros (such as `@plot`) can.

For the UI gesture itself, the paper's Dragology library (TypeScript, SVG, React, MIT-licensed,
undocumented) or Hazel's own `refactorings` branch (`RefactorDrag.re`) provides a starting point
since the editor owns its text layout. Mainstream editors like CodeMirror 6 and Monaco lack
structural dragging, whereas structural editors like Droplet, `codemirror-blocks`, Strype, and
MakeCode replace plain text with visual blocks or frames.

## Views in the code

The code view is a place for other views. Beside or below a piece of the code, it shows any view of the workspace: a
table under the line that makes a `DataFrame`, an image under one that makes a matrix, a slider beside a number, or a
view that the project or a mod adds. These are the same views that windows show, with the same inputs, states and outputs:

```text
 tree, selection: Resonator 3 ──────────┐
                                        ▼
 plot, its code ────▶ code view ── runs the code on the selected item
                          │
                          │  function draw_resonance(data, metadata, figure)
                          │      width = 61                     ◀── a slider, which writes the number
                          │      smooth = DataFrame(…)          ──▶ a SmartView shows the table
                          │      strength = spectrum(smooth…)   ──▶ an ImageView shows the matrix
                          ▼
           the value of each variable has an address ──▶ any other window can follow it too
```

A code view therefore has two inputs: the code, and the items that the code runs on, which at first are those of the view
whose code it shows. The value of each variable gets an address below that of the code view. A view follows this
address as it follows a selection or the output of another view, so the user can also open the variable in a window
of its own, or draw it in a plot. A new selection or a saved edit runs the code again.

There are two kinds of view in the code:

- A view that *shows* a value follows the address of a variable. Which view stands where is a state of the code
  view, so the file of the project holds only code.
- A view that *edits* stands for an expression that is written out in the code, such as a number, a color or a list of
  points. It reads its state from that text and writes the text again after each change. This is what Hazel calls
  a *livelit*. A project or a mod adds one for a type of its own.

One run of the function gives the values of all its variables. Three constraints govern that run:

- Only the function itself runs in an interpreter, `JuliaInterpreter`, and everything it calls runs compiled. This takes about as
  long as a normal call, whereas interpreting the functions that it calls is thousands of times slower.
- The run repeats the function, so it is only for functions that can be repeated. A command to an instrument never repeats,
  and its values exist only if the host recorded them the first time.
- A function that changes its arguments gets copies, for example a new figure for a function that draws.

While the user drags a slider, defining the function again for each value would compile it each time. Instead, the host can
compile it once with the number as an argument, and save the file when the user lets go.

## Open questions

- Should the tolerant in-browser parser adapt tylr's method to Julia or wrap an existing Julia
  grammar, staying responsive on files of thousands of lines?
- Which pass of a loop, and which of several calls, do the views in the code show?
- How does a view in the code stay with its line when the user edits the text around it?
- Should the editor evaluate unsaved text before a file is saved, or only on save?
- How should macros declare how they inspect and transform their arguments?
