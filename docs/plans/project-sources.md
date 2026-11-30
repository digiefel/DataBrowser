# The sources of a project

A project gives its sources with `sources(project)`, and the workspace opens each of them.
[ARCHITECTURE.md](../ARCHITECTURE.md) describes how this works. This plan holds what is undecided:
source items that no registration reads, a source that joins while the project is open, two sources
that report the same id, and groups with the items of several sources.

## Source items that no registration reads

In a DataBrowserRecipes project, a source item that no `detect` callback accepts gives no item. The
workspace still keeps it in the catalog, and its read runs.

The proposal is that the method of `sources` for a Recipes project wraps each source in a
`DetectedSource`, a source that reports only the source items that a `detect` callback accepts. Core
never sees the other source items.

```julia
struct DetectedSource{P<:Project} <: AbstractDataSource
    project::P
    source::AbstractDataSource
end

# A source item passes when it has members, or when the `detect` of a registration accepts it.
# A `detect` that throws lets the source item pass, so that its `read` shows the error.
function passes(s::DetectedSource, item::AbstractDataSourceItem)::Bool
    isempty(members(s.source, item)) || return true
    return any(r -> try r.detect(item)::Bool catch; true end, s.project.recipes)
end
```

`watch_source` of `DetectedSource` filters each batch of the source that it wraps. A batch with
`complete=true` stays complete: with the batches before it, it holds every source item that passes,
and Core removes the others.

When a registration adds or changes a `detect` callback, different source items pass. So
`register_item!` notifies an event in the project, `registered::Base.Event`. `DetectedSource` then
reports the source items that now pass, and removes those that no longer pass.

A source item with members, such as a folder, passes because its `read` gives the group of its
members. If it left, the source items below it would lose this group.

**Should a source item with members pass when none of its members pass?** It then shows as an empty
group, such as a folder that holds only images. `DetectedSource` can check its members.
Recommendation: drop it, and report it again when one of its members passes.

## A source that joins while the project is open

`modify_workspace!(workspace)` and `rebuild_cache!(workspace)` call `sources(project)` again, so a
source added to the project applies at the next rebuild or opening. Core could instead follow the
sources of a project as it follows its code. Also, the GUI could add a source, which it has to save
in the project file that the vision describes (§5, "Data source").

A call such as `register_source!(project, path)` beside the other registrations makes sense once
sources can join an open project. Until then, the keyword `sources` of `define_project` gives them.

## Two sources that report the same id

The source items of all the sources of a project need different ids. When two sources report one id,
the workspace reads the source item reported first, and the error of the other source says so.
Which one is read can therefore differ between two openings.

**Should the workspace read neither of them?** The result is then the same whichever source reports
first, as for two reads that give one id. Core has to keep both source items of the id to do this,
and read the one that stays when the other leaves. Today it stays unread until its source reports it
again.

## Groups with the items of several sources

**Should the groups that Recipes makes gather the items of every source?** Their ids start with the
id of their source, as `measurements/wafer:W1/device:A`. So a device measured in one source and
simulated in another has two groups. One group for both needs a group above the source groups, such
as a group of the project whose members are the ids of its sources. Recommendation: one set of
groups for each source, and a group of the project when an analysis across sources asks for it.
