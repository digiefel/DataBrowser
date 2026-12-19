using CancellationTokens: CancellationToken

"""
Supertype for sources: the origins of the source items of a project, such as a database, an
instrument or a set of measurement files. A project gives its sources with `sources(project)`. A
source reports its source items, and each change of them, with [`watch_source`](@ref).
"""
abstract type AbstractDataSource end

"""
Supertype for source items: what a source lists, such as one file or one database record. The workspace makes
values from a source item with `read`.
"""
abstract type AbstractDataSourceItem end

"""
    metadata(value) -> Dict

Return metadata supplied directly by `value`. It does not include metadata supplied by the source
item of that value.

A metadata value may have any type that `StructUtils.lower` saves and `StructUtils.make` builds
again: numbers, strings, symbols, dates, vectors of them, and structs of those, field by field. A
type whose fields do not describe it defines `StructUtils.lower` and `StructUtils.lift`. A value
that cannot be saved so, such as an empty vector, fails the call that gives it.

All the values under one name have one type, so that queries and sorts compare them. When items
give values of two types under one name, such as `300` for one and `300.5` for another, every item
that gives the name shows the error, whichever came first, until the values of one type are gone.
"""
function metadata end

"""Return metadata supplied directly by a source item. The default is an empty `Dict`."""
metadata(::AbstractDataSourceItem)::Dict = Dict()

"""
    SourceChanges(upserts, removals=String[]; complete=false)

One batch of changes that a source reports to `on_change` of [`watch_source`](@ref): `upserts`
holds source items that are new or may have changed, and `removals` the ids of source items that
are gone. The workspace reads a source item of `upserts` again only when its
[`fingerprint`](@ref) changed, and removes the values of each source item of `removals`.

With `complete=true`, the source items reported since `watch_source` started, or since the last
batch with `complete=true`, are every source item that the source has. The workspace then removes
each other source item that it has from this source, such as a file deleted while the project was
closed.

The workspace calls `read(project, source, source_items)` again after each batch, with every
source item reported so far. A source that knows all its source items at once, such as a folder
that it has walked, reports them in one batch.
"""
struct SourceChanges{S<:AbstractDataSourceItem}
    upserts::Vector{S}
    removals::Vector{String}
    complete::Bool
end

SourceChanges(upserts::Vector{S}, removals::Vector{String}=String[]; complete::Bool=false) where {S<:AbstractDataSourceItem} =
    SourceChanges(upserts, removals, complete)

"""
    SourceError(message)

A failure that a source reports to `on_change` of [`watch_source`](@ref) when it cannot give a
batch of changes, such as a metadata file that it cannot parse. The source keeps watching and
reports later changes as usual.
"""
struct SourceError
    message::String
end

"""
Prepare a source for use, when the workspace opens. The default returns `source` itself.
"""
open_source(source::AbstractDataSource)::AbstractDataSource = source

"""
Release the resources of a source, such as open files, when the workspace closes. The default does
nothing.
"""
close_source!(::AbstractDataSource)::Nothing = nothing

"""
    items(x)

The items that `x` holds, such as the ids of the items of a workspace, or the items of a selection.
"""
function items end

"""
    members(source, item) -> Vector{<:AbstractDataSourceItem}

The members of the source item `item`: the source items that it holds, such as the tables of a database
file. The `read` of `item` can make a group of them. The default is empty.

When the members of a source item change, its [`fingerprint`](@ref) changes too, so that the
workspace reads it again.
"""
members(::AbstractDataSource, ::AbstractDataSourceItem)::Vector{AbstractDataSourceItem} = AbstractDataSourceItem[]

"""
    watch_source(source, on_change; cancel_token)

Report the source items of `source` to `on_change`, one [`SourceChanges`](@ref) at a time: first
every source item that `source` has, the last batch with `complete=true`, then each change, until
`cancel_token` is cancelled. A source that never changes returns after its first batch:

```julia
watch_source(s::MySource, on_change; cancel_token) = on_change(SourceChanges(s.items; complete=true))
```

The workspace calls `watch_source` once for each source when it opens, in a task of its own, and applies every batch
in the same way, whether it holds the source items found at the start or one that arrives a day
later. `on_change` returns when the workspace has applied the batch, so a source is never more than
one batch ahead of the workspace. A source may report a source item that did not change: the
workspace compares its [`fingerprint`](@ref) with the one it has, and reads it again only when they
differ.

A failure that the source recovers from is a [`SourceError`](@ref), given to `on_change`. An
exception ends the watch, and the workspace shows it as an error of the source.

There is no default.
"""
function watch_source end

"""
    id(value)::String

The id of `value`, used exactly as returned. Sources, source items and data items each define `id`:
there is no default. An id stays the same when the workspace lists the source again or opens again.
The sources of a project have different ids, and so do the source items of all its sources. A source
can make the ids of its source items start with its own id, as `measurements/run1/a.csv`.
"""
function id end

"""
    label(value) -> String

Human-readable label of `value`. Sources and source items define `label`; data items have a
default, their `id`.
"""
function label end

"""
    fingerprint(item)

A value that changes whenever the source item `item` changes, such as the size and the
modification time of a file, or the version number of a database row. A source item with
[`members`](@ref) changes when its members change. The workspace reads a source item again only
when its fingerprint differs from the one of its last read. Each source item type defines it:
there is no default.
"""
function fingerprint end

"""
    read(source, ids::Vector{String}) -> Union{Nothing,Vector}

Return the source items of `source` with the ids `ids`, as [`watch_source`](@ref) would report them
now, in the same order, with `nothing` for an id that the source no longer has. The workspace calls
it when a read has to run again, such as after an edit of `read`, and the store of the source item
type no longer has the source item (see [`storage`](@ref)).

The default returns `nothing`: the source cannot give its source items again, as a stream. The
source items of such a source need a store that keeps them, such as a `DuckDBStore`; else their
reads stay stale until the source reports them again.

Define this method only for a source that can give each of its source items at any time: once a
source item is read, the default store in memory then drops it. A source that can give only some of
them, such as the last ones that an instrument measured, keeps the default.
"""
read(::AbstractDataSource, ::Vector{String}) = nothing
