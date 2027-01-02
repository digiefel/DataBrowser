# Guidelines

IMPORTANT ABOVE ALL ELSE: communicate following ISO 24495-1, i.e. plain language practices.
Plain language is communication that puts readers first. It considers:
— what readers want and need to know;
— readers’ level of interest, expertise and literacy skills;
— **the context in which readers will use the document**.
Plain language ensures readers can find what they need, understand it and use it. Thus, plain language focuses on how successfully readers can use the document rather than on mechanical measures such as readability formulas.
Extensive studies have shown that writing in plain language saves time or money (or both) for readers and organizations. Plain language is more effective and produces better outcomes. In addition, readers prefer plain language. For organizations, plain language is an important way to build trust with the readers. Finally, the process of translating is more efficient for plain language documents than for documents that are difficult to understand.
Plain language is not to be confused with easy language. Plain language can be used for a general audience, while easy language is used for people who have difficulties with reading comprehension. 

Do not use meta-language or "punchy" figures of speech. Do not say that you will consider the context in which readers will use the document, or "announce" your intent. Think about the intent, think about your output, but produce actual prose/code without self-commentary or meta-references.

Keep consistent vocabulary. Avoid synonims and colorful prose. Always be specific in your wording.
Avoid overusing internal jargon. Reduce cognitive load by explaining jargon when useful.

IMPORTANT: before planning multi-package changes, and whenever broad context is needed, read the north-star document: [docs/vision.md](docs/vision.md).
For the full architectural model, when needed, see [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).
When making a change or looking to add a feature, read the roadmap: [docs/roadmap.md](docs/roadmap.md).
Testing and benchmark instructions: [test/README.md](test/README.md).

Use docstrings when useful, and ALWAYS have docstrings on public APIs. 

This is a pre-alpha with zero users: no compatibility or migration code is ever needed.
Refactors are encouraged whenever tension arises, as few models are fixed in stone.
When code and docs disagree, fix the doc in the same commit.

## Writing

These rules apply to every text: replies in chat, documentation, docstrings, comments, commit
messages and the text of the GUI. The skill `docs-fresh-review` holds a copy of them, so change
both together.

Write the way a person explains something to a colleague. Say who or what acts, then what it does,
and call things by their everyday names:

- "List the items that the tree shows" → "Build the tree"
- "The lines of the tree could not be made" → "Failed to build the tree"

When you write documentation, reread each sentence once, as its reader would. The rules below describe the
faults most likely to trip a reader, each with sentences that show the fault and its fix. Still, no
rule justifies a sentence that sounds unnatural.

1. **Explain each term where it first appears.** Say what it is at the end of the same
   sentence, in familiar words, and with a comparison when one fits; a concrete noun is always
   clearer than a vague description. When a text needs several new terms, define each one in the example that first
   uses it. Also, mark a term in italics where you define it, and nowhere else.
   - "A place that keeps values" → "A table with one row for each value, as in a spreadsheet"
   - "`Row(3)`" with no explanation → "`Row(3)` is the third row of the table"
   - a list of definitions at the top of the page → "When you save a file, the server adds a
     *job*, a unit of work that waits in its queue."
2. **Stay on the topic: what it is and what it does.** Sentences about the text, its words or its
   readers give the reader nothing. Likewise, denying something the reader had no reason to expect
   makes them wonder whether it is true; the pattern "X, not Y" and claims about what other code
   does not do have the same effect. Finally, a list given to support a claim has to show it.
   - "The terms below mean the following:" → define each term where it first appears instead
   - "There are no special users." → "Every user has the same rights."
   - "The cache keeps results, not inputs." → "The cache keeps the result of each computation."
   - "Users are all the same: an admin, a bot and a guest" → "Every user has the same rights,
     whether an admin, a bot or a guest."
3. **Say who or what acts, then what it does.** Never put a description between a subject and its
   verb. A long opening phrase also keeps the reader waiting for the actor. If the action has a
   condition, start with a short clause that begins with *if* or *when*.
   - "For an order that has shipped and a cancellation from the customer, the store refunds it" →
     "When a customer cancels an order that has already shipped, the store refunds it."
   - "A field that a saved view lacks takes its default value." → "If a saved view has no value for
     a field, use the default."
   - "The files opened by the user are locked." → "When the user opens a file, the server locks
     it."
   - "the file keeps the draft" → "the draft stays in the file", or "the editor saves the draft in
     the file"
4. **Let each word mean one thing at first reading.** Use one term for each thing, the same one the
   code uses. Beyond that, three things make a word ambiguous: a noun used as a verb, above all
   when the text also uses it as a thing; a short word before the context makes it clear; and a
   pronoun that could refer to more than one noun.
   - "the log records each request" → "the log saves each request"; other verbs that read only
     one way are *refers to*, *shows*, *follows* and *calls*
   - "a call", before the text has mentioned a function → "a function call"
   - "When the server sends the client a reply, it closes the connection" → "After sending the
     client a reply, the server closes the connection."
   - "the rows of the tree", then "the lines of the tree" for the same thing → "the items of the
     tree" both times
5. **Connect each sentence to the one before.** Readers expect a sentence to follow from the
   previous one, and several short sentences with nothing to link them leave the reader to guess
   how they relate. When a sentence starts a new point, say so with a word such as *also*,
   *besides* or *however*, or begin a new paragraph.
   - "Use concrete nouns. Italics mark jargon where it is defined." → "Use concrete nouns. Also,
     mark a term in italics where you define it."
   - "Drafts are saved every minute. Attachments have a size limit." → "Drafts are saved every
     minute. There is also a size limit for attachments."
6. **Explain the general case first, and call an example an example.** In code, call each thing by
   its kind, so that the line makes sense to someone who sees nothing else. If the context doesn't
   show where the thing comes from, write the code that gets it, with a placeholder in angle brackets
   that says what to fill in. A specific name is fine once the same example has created it, as in
   `workspace.views["tree"] = TreeView()` followed by `workspace["views/tree/output/selection"]`.
   - `output(orbit)`, `output(value)` → `output(view)`
   - the same line, when nothing before it shows where `view` comes from →
     `output(workspace.views["<view id>"])`
   - a type invented to stand for any view, `workspace.views["<view id>"] = StageView()` → the abstract type,
     `workspace.views["<view id>"] = view::AbstractView`
   - `Merged`, `"views/merged/output"`, with nothing before it that says what is merged or why → say it with
     the known concepts: "one view computes a value from the selected items, and another view shows it"
   - `monday.csv`, a file made up for the example → "an item", or `<item id>`
   - "a plot shows the items selected in the tree", for what any two views can do → "a view shows
     what is selected in another view", with `views/<view id>/input/items` for the first view and
     `views/<id of the view to follow>/output/selection` for the second
   - `data(workspace.items["stars/Star 04.csv"])` → `data(item)`, or `data(workspace.items["<item id>"])`
   - `save("one-orbit.svg", …)` → `save("<file name>.svg", …)`
   - `"views/data1/input/items/map 3/data"` → `"views/<view id>/input/items/<item id>/data"`
   - `terminal/x`, `views/<id>`, `views/{view}` → `terminal/<terminal id>`, `views/<view id>`
   - "`output` ignores the zoom of plots" → "`output` leaves out the settings that only the client
     applies, for example the zoom of a plot"

## Diagrams

Explain with diagrams, and use text only for what they can't show. The drawing itself shows what
each word belongs to and how the parts relate. If a word only sits near the others, the reader has
to guess. Use real values and say what each part is, so that the diagram makes sense to someone who
sees nothing else. In a table, say what one row is and fill in a few rows.

```text
              ┌────────────────────────┐
              │ The user types "Hello" │
              └────────────┬───────────┘
            ┌──────────────┴──────────────┐
            │ save after each edit        │ save on close
            ▼                             ▼
┌───────────────────────┐     ┌───────────────────────┐
│ file on disk: "Hello" │     │ file on disk: empty   │
└───────────┬───────────┘     └───────────┬───────────┘
            │ editor crashes              │ editor crashes
            ▼                             ▼
┌───────────────────────┐     ┌───────────────────────┐
│ reopens with "Hello"  │     │ reopens empty         │
└───────────────────────┘     └───────────────────────┘
```

To guide the user through code or changes, use the `code-walk` skill.

## Documentation

DataBrowser documents its code by literate programming: the explanation of how the code works lives
in the Julia files, as comments, docstrings and diagrams, and `docs/make.jl` turns each file into a
page of the site with Documenter and Literate.jl. Every detail of the code goes there, next to the
code it describes: constants, intervals, field names, databases, the steps of a function.

The markdown files give what a code file can't: context, motivation, and diagrams of how the parts
fit. Each file has its own level of detail, and a sentence below that level moves to the code:

- `docs/vision.md` says what DataBrowser is for and where it goes. It changes rarely.
- `docs/ARCHITECTURE.md` gives a bird's-eye view: the parts, why each exists, how they connect, and
  what each guarantees. It may point to packages, never to a code page, and it holds no constants,
  field names or step-by-step accounts of a function. "The workspace saves the catalog while it
  runs, so a killed Julia loses only its last results" belongs there; "the writer commits at most
  once a second" belongs in the code.
- `docs/plans/` holds only work that is not done yet, and a plan is the only kind of new markdown
  file. When a part of a plan is built, it leaves the plan: its detail goes into the docstrings and
  comments of the code, vision and ARCHITECTURE change their wording toward the new design, and
  when nothing is left, the plan file is deleted. So never write built behaviour into a plan, and
  never mark a step of a plan as done. A topic that already has a plan gets a change to that plan.
- This file is the introduction for agents, and repeats the essentials.

Describe the design as it is, and leave its history to git: never write "previously X, now Y". When
two documents, a document and the code, or a document and a decision of the user disagree, fix the
document; the disagreement is a fix to make, never a question to ask. Before committing a change to
the documentation, reread every changed sentence and check that it sits at the level of its file.
The skill `docs-fresh-review` holds a copy of this section, so change both together.

## Commands

```bash
# Generate public docs
julia --project=docs docs/make.jl
# Install the packages and build the code of WgpuMakie and DataBrowserLive in this checkout
sh scripts/build.sh
```

**Uncommitted edits need a build.** Git runs `scripts/build.sh` after each checkout and commit, if the
clone has `git config core.hooksPath .githooks`. Run it yourself before you try uncommitted changes to
the viewer of WgpuMakie, or to DataBrowserLive, or if the clone lacks that setting. Otherwise
DataBrowser loads the older build without a warning.

**Open a pull request for WgpuMakie or Grafico only in its own repository.** Edit the package in `lib`
to try the change, and don't open a second pull request with it in DataBrowser. After the merge,
a workflow opens the pull request that brings the change into `lib`. [docs/development.md](docs/development.md) has the
commands.

## Architecture
Project scripts describe how to read source items, such as files, into items, how to process them,
and how to draw plots. The package handles scanning the source, background processing, caching,
the item tree, selection, and the browser UI.
Project code should not touch cache files, background jobs, or UI state. It is user code: a black box,
never to be thought about or optimized.

From the REPL alone, a user must be able to discover what exists, for example which plots a project
has, and browse everything that the GUI allows them to do. Functions that act are not enough: the
API also needs discovery calls and readable printed output.

When a workspace opens, the package calls the project's `read` for each source item. It calls `process`
on an item only when a view or a script asks for that item, or in the background if the project makes
the item `eager`. A method of `process` takes an item, a group with the values of its members, or a
member with its group, and the package calls `process` again on each result that a method takes. A
result with the id of the value it took is a later version of that value, and a result `isequal` to
that value ends the chain. What the user looks at runs before all background work.

Three parts work together, and each has one role:

```text
┌───────────────────────────┐      ┌──────────────────────────────┐      ┌─────────────────────────┐
│ project code              │      │ workspace, in a Julia process│      │ clients                 │
│ sources, read, process,   │─────▶│ engine: runs the calls       │◀────▶│ DataBrowserLive, scripts│
│ plots                     │      │ catalog: what ran, what is   │      │ and agents: show and    │
│                           │      │   current                    │      │ change the views        │
│                           │      │ stores: the results          │      │                         │
│                           │      │ views: what clients show     │      │                         │
└───────────────────────────┘      └──────────────────────────────┘      └─────────────────────────┘
```

- An item's data is any Julia value, and a source is anything that gives source items, whether a
  folder, a database or an instrument.
- The *catalog* can be deleted at the cost of running everything again. A *store* keeps the results
  that the project wants to keep. Results without a store stay in memory only while something needs them.
- A *view* computes its output from its input and its state, with a method of `output` as its code. It stays in the workspace, which saves it,
  whether or not a client shows it. All clients share the views, and each client has its own layout.
- The vision splits the workspace further, into DBCore, which holds the data, and a Julia host, which
  runs the project code. Today both run in one process.

Full detail: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Testing

Use [test/README.md](test/README.md) as the authority for package tests and the benchmark. While
editing, run the test file of the code you change in a Julia session that stays open, through the
julia-mcp server: the first run compiles, and each run after an edit takes seconds. Before
committing, run the tests of the package you changed and of each package that loads it;
`scripts/tests_to_run.jl` lists them. The workflow on GitHub runs the same tests on each push.
Skip execution for documentation-only changes.

If any other check or measurement needs a workspace, ask the user where to run it, unless they
already said where for this task. If an agent runs it, tell the agent to use that place. To reproduce
a performance problem, use the smallest amount of data that shows it, for example one subfolder, and
never the user's full data on all threads.

## Performance

**The benchmark on GitHub is how we track optimizations.** The workflow benchmarks each push that changes code and
saves its `status.txt` as a git note on the commit, and https://digiefel.github.io/DataBrowser/
shows every run, so each optimization shows its effect once it is pushed. Run
`bench/run.jl` locally only to check a change before pushing, and use scratch scripts only to break
down where the time goes. If the benchmark takes too long to run for each push, make it smaller.

**Gains must carry over to real projects.** Check them on a real project as well as in the
benchmark. Ask the user which project to use, unless they already said so for this task. Run the
check in that project's own folder, through julia-mcp in the user's Julia session, never on a stand-in.

## Work style

Work in small reviewable items. Always clear up confusion. Do not assume. Ask the user whenever there's decisions,
proposing various options to stimulate ideas. Asking is always better than assuming.
Conversations are always preferred to long outputs. A question mark is worth 1000 words.

Commit verified work without asking, then continue.
