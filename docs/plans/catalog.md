# The catalog

The *catalog* is the record of a workspace's work: each computation with its state and revisions,
the latest value of each item and the members of each group. [Architecture](../ARCHITECTURE.md#saving-and-reopening)
describes how the workspace saves it and reads it again. The work below remains open.

The goal: a workspace of 1 million items reopens in under 1 s (`reopen_open_s` in the results of the
benchmark), and its windows can be used in under 3 s (`reopen_usable_s`). A workspace of up to 10
million items should open in under 1 s too.

## Open work

1. **Keep the windows responsive while the workspace opens.** The bookkeeper shares a thread with the
   tasks that answer windows. No pass of the bookkeeper may hold that thread long enough to delay a
   window.
2. **Let go of pages that nothing needs.** The workspace reads the catalog a page at a time, and a page
   that it read stays in memory until the workspace closes. So the memory of a long session grows with
   the number of items that it looked at.
3. **Note which values a store must forget.** When a result replaces another, the catalog notes in the
   same transaction which value the store must forget, by type and revision, and clears the note when
   the store confirms. On opening, the workspace sends the remaining notes to the stores again. This
   replaces the pass over every value that the first close after a killed session makes today.
4. **Choose the folder of the catalog.** A setting `catalog` in the project's section of
   `databrowser.toml` names another folder than the one of the project.
5. **Move the tags into the catalog.** Today `tags.txt` holds the tags, and the catalog a copy for
   queries, so that a lost catalog never loses what the user wrote. Once the catalog has proven
   sturdy, the tags move into it and `tags.txt` goes away.
