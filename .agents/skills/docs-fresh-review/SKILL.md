---
name: docs-fresh-review
description: Write and review DataBrowser's code documentation pages, the pages that docs/make.jl generates with Literate.jl from Julia files, with fresh reviewer agents that see only one page, the docs home page and the vision. Use when writing or editing the prose or docstrings of such a page, when asked for a documentation review or for fresh or adversarial reviewers, and before committing documentation prose. Holds the writing rules that Davide applies sentence by sentence.
---

# Fresh reviews of the code documentation pages

`docs/make.jl` turns each Julia file of the documented folders into a page: lines that start with
`# ` become text, `# ```text` fences become diagrams, and the rest, docstrings included, becomes
`julia` code blocks. An indented comment splits a function in two on the page; write it as `## `,
which Literate shows as `# ` inside the code block.

A page is good when a typical user can read it and explain how that part of DataBrowser works.
That user has used the browser, read the home page (`docs/index.md`) and maybe the vision
(`docs/vision.md`), and nothing else. They skim: headings, diagrams, names, signatures and
docstrings carry the page, and the prose leads from one to the next.

## The loop

1. **Write** every sentence against the writing rules below, before anyone reads it.
2. **Render** the pages, with the options of `docs/make.jl` and without building the site:
   `julia --project=docs .agents/skills/docs-fresh-review/render.jl OUTDIR lib/DataBrowserCore/src/Catalogs.jl ...`
3. **Review**, one fresh reviewer per page, all at once, in the background:
   `zsh .agents/skills/docs-fresh-review/review.sh OUTDIR/Catalogs.md REPORT.md`.
   Each reviewer is a new `claude -p` process with no tools and no saved session, in an empty
   folder outside the repository. It gets `instructions.md`, the home page, the vision and the page,
   in one message. Never message a reviewer, and never give it an earlier version of the page or an
   earlier report: the next round is new processes on the new pages. It still reads the user's
   `~/.claude/CLAUDE.md`, which holds style rules only.
4. **Check** each claim of a report against the code before acting on it. Reviewers misread, and
   a page can be right where a reviewer says it contradicts itself.
5. **Apply** what holds. A finding that shows that the docs and the code disagree on what the
   program should do goes to Davide as a question instead.
6. **Rebuild** the site with `julia --project=docs docs/make.jl`, check that the pages give no
   warnings, and commit. Comments and docstrings only: no test run.

Keep the reports and rendered pages of each round in the scratchpad, one folder per round. Each
round raises new questions, so stop when the findings become small, and report the verdicts.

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
- `AGENTS.md` is the introduction for agents, and repeats the essentials.

Describe the design as it is, and leave its history to git: never write "previously X, now Y". When
two documents, a document and the code, or a document and a decision of the user disagree, fix the
document; the disagreement is a fix to make, never a question to ask. Before committing a change to
the documentation, reread every changed sentence and check that it sits at the level of its file.
`AGENTS.md` holds a copy of this section, so change both together.

## Writing rules

Read every sentence as that user would: once, without the code. `AGENTS.md`, which `CLAUDE.md`
links to, holds a copy of these rules, so change both together.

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
   `tree = visualize!(workspace, TreeView(); id="tree")` followed by `select!(tree, …)`.
   - `select!(orbit, …)`, `select!(value, …)` → `select!(view, …)`
   - the same line, when nothing before it shows where `view` comes from →
     `select!(views(workspace)["<view id>"], …)`
   - a type invented to stand for any view, `visualize!(workspace, StageView())` → the abstract type,
     `visualize!(workspace, view::AbstractView)`
   - `Merged`, `"view/merged/output"`, with nothing before it that says what is merged or why → say it with
     the known concepts: "one view computes a value from the selected items, and another view shows it"
   - `monday.csv`, a file made up for the example → "an item", or `<item id>`
   - "a plot shows the items selected in the tree", for what any two views can do → "a view shows
     what is selected in another view", with `view/<view id>/input/items` for the first view and
     `view/<id of the view to follow>/output/selection` for the second
   - `data(workspace["stars/Star 04.csv"])` → `data(item)`, or `data(workspace["<item id>"])`
   - `save("one-orbit.svg", …)` → `save("<file name>.svg", …)`
   - `"view/data1/input/items/map 3/data"` → `"view/<view id>/input/items/<item id>/data"`
   - `terminal/x`, `view/<id>`, `view/{view}` → `terminal/<terminal id>`, `view/<view id>`
   - "`output` ignores the zoom of plots" → "`output` leaves out the settings that only the client
     applies, for example the zoom of a plot"

When Davide corrects a sentence, find the general mistake and fix it on every page. Then remove the
rule that caused it, if there is one; else sharpen the rule that should have caught it, in its
wording or its example; add a rule only when none covers the mistake. Change `instructions.md` to
match, with an invented example: the reviewer must never see a sentence from an earlier version of
a page.

## Files

- `render.jl`: renders pages as `docs/make.jl` does.
- `review.sh`: runs one fresh reviewer on one page.
- `instructions.md`: what the reviewer is told: who it is, the steps, the sentence patterns, and
  the report.
- `prose_checks.py`: candidate lists of nouns used as verbs and of restarted sentences, in the
  prose of Julia files. Read each hit; many are fine.
- `rewrap.py FILE LINE...`: rewraps the comment or docstring paragraph at each line to 100
  columns, with code spans kept whole.
