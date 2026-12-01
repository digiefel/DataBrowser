# A workspace holds *views*: declarations of what a client can show, such as a table of the selected
# items. A view is a struct whose fields are its inputs, its outputs and its state (see
# `AbstractView`), and `visualize!` adds it to the workspace under an id. The workspace holds a view
# whether or not a client shows it.
#
# Each input, output and state of a view is a value with an *address*, a string that names it, and a
# *revision*, a number that increases each time the value changes. The list of the views has the
# address `views`, the address `layout` holds one value that a client writes to keep which
# windows it shows, and where, and the address `status` holds the [`workspace_status`](@ref) of
# the workspace. For a `TableView` added under the id `table1`:
#
# ```text
#     address                         value                                   new revision
#     views                           the views                               visualize!
#     layout                          what a client wrote last                write!
#     status                          how far the workspace has got           a read, a process, a batch
#     view/table1/input/rows          the selected items                      select!, tags, new results
#     view/table1/output/selection    what the view wrote last                write!
#     view/table1/state/scrollTop     what the view wrote last                write!
# ```
#
# A value is any Julia value: a list of items, a number, a text, a table, an array or a struct.
# [`Values.jl`](Values.md) describes the kinds of values and the part of each that a client can ask
# for. The data of an item is reached through an input that holds the item: see
# [The data of an item](#The-data-of-an-item).
#
# A client reads and writes these values with three functions. `subscribe` calls a function each
# time the value at an address has a new revision, `read` gives a part of the value, such as the
# items that fit on the screen, and `write!` gives an output or a state a new value. A
# `Link` makes an input of one view take the value of an output of another view, so a `write!` to
# that output also gives the input a new revision.
#
# The workspace keeps the views, the values written to them and their revisions in the file
# `databrowser.toml`, so that a workspace that closes and opens again has the same views with the same
# values; see [Keeping the views in a file](#Keeping-the-views-in-a-file).
#
# An input can also be the result of a function of other values, a `Computed`; see
# [An input that is the result of a computation](#An-input-that-is-the-result-of-a-computation).
#
# One task of the workspace, `tell!`, gives each input its revisions and calls the functions given
# to `subscribe`. An input gets a new revision when it holds other ids, or when one of its items
# gets a new result, label, tags, metadata, readiness or subitems, so a change of an item wakes only the subscribers of
# the inputs that hold it. The task sleeps until a value may have changed: `select!` and `tag!` wake it when they publish the shared state,
# the publishing task `keep!` ([`Items.jl`](Items.md)) wakes it when it publishes a version of the
# table `items`, which also follows a change of the project's code, and `write!` and `visualize!`
# wake it too.
#
# ```text
#     select!, tag! ─────────┐
#     keep! publishes ───────┼─ wake ─▶ tell! ── the revision of each subscribed address ──▶ f(revision)
#       the items that changed
#     write!, visualize! ────┘
# ```

"""
    TableView(; rows=LiveSelection(), selection=ViewOutput(), scrollTop=0.0,
        widths=Dict(), order=[], hidden=["id", "readiness"], sortBy="", descending=false)

A view of kind `:table`. Its rows are the items of its input `rows` with their metadata: one row
for each item, and one column for its id, its label, its groups, its tags, each metadata key of
the workspace and its readiness. A client shows the row of an item that failed as failed. The
table shows no data of an item; a [`ValueView`](@ref) shows that. Its output
`selection` holds the ids of the items that a person selects in the table. With
`selection=ViewOutput(LiveSelection())`, the table also selects these items in the workspace.

When `rows` is a `Computed` whose result is a table, the view shows the rows and the columns of
that table.

The other fields are the state of the table. A client writes them as a person changes the table,
and a script can write them too:

- `scrollTop` is how far the table is scrolled, in pixels.
- `widths` gives the width of a column in pixels, by the name of the column. A column without
  an entry has the width that the client chooses.
- `order` holds the names of the columns in the order in which the table shows them. The columns
  that `order` leaves out follow, in the order of the input.
- `hidden` holds the names of the columns that the table does not show.
- `sortBy` names the column that the table is sorted by, `label`, `id` or a metadata key, and
  `descending` says whether the largest cell comes first. [`read`](@ref read(::Workspace, ::AbstractString)) of `rows` gives the rows in that order, so a client asks
  for the rows on screen alone. The rows sort as the items of a [`TreeView`](@ref) sort by one
  key: numbers come before text, text sorts with the numbers in it by their value, rows with a
  missing cell come last, and rows with equal cells sort by their ids. A row keeps its place
  while the label and the metadata of its item change, until the input or the sort changes. With
  `sortBy=""`, or a column that the table cannot sort by, the rows have the order of the input.

```julia
visualize!(workspace, TableView(; hidden=["id", "groups"]); id="table")
write!(workspace, "view/table/state/order", ["label", "device"])
```
"""
struct TableView <: AbstractView
    rows::ViewInput
    selection::ViewOutput
    scrollTop::Float64
    widths::Dict{String,Float64}
    order::Vector{String}
    hidden::Vector{String}
    sortBy::String
    descending::Bool
end
TableView(; rows::ViewInput=LiveSelection(), selection::ViewOutput=ViewOutput(), scrollTop::Real=0.0,
    widths::AbstractDict=Dict{String,Float64}(), order::Vector{String}=String[], hidden::Vector{String}=["id", "readiness"],
    sortBy::AbstractString="", descending::Bool=false) =
    TableView(rows, selection, scrollTop, widths, order, hidden, sortBy, descending)
DataBrowserAPI.kind(::Type{TableView}) = :table

"""
    ValueView(; items=LiveSelection(), selection=ViewOutput(), image=false, expanded=String[])

A view of kind `:value`: it shows the data of each item of its input `items`, which is what
`data(item)` returns, whatever its type. A client draws the data by its kind (see
[`read`](@ref read(::Workspace, ::AbstractString))): a table as a table, an array as a grid of numbers, a text as
text, a structure as a list of its fields, and any other value through a representation, such as
an image or the text that the REPL shows. The client asks for the part that it shows, with
`read(workspace, "view/<id>/input/items"; path=[id, "data"], asked...)`.

A client writes the rows that a person selects in the data of an item to the output `selection`,
for the id of each item: `{"a.csv": [[3, 4, 5], ":"]}` (see [`write!`](@ref)). The other fields are
the state of the view:

- `image` says whether an array of two or three dimensions shows as an image, in place of a grid
  of numbers.
- `expanded` holds the fields of structures that show their own value under their name. Each
  entry is the id of an item and the names that lead to the field, joined by `/`, such as
  `"map 3/data/points"`.

```julia
visualize!(workspace, ValueView(); id="value")
write!(workspace, "view/value/state/image", true)
```
"""
struct ValueView <: AbstractView
    items::ViewInput
    selection::ViewOutput
    image::Bool
    expanded::Vector{String}
end
ValueView(; items::ViewInput=LiveSelection(), selection::ViewOutput=ViewOutput(), image::Bool=false,
    expanded::Vector{String}=String[]) = ValueView(items, selection, image, expanded)
DataBrowserAPI.kind(::Type{ValueView}) = :value

# The ids `ids` in the order in which the table view that the workspace holds under `id` shows
# them, as its state `sortBy` and `descending` says. The workspace keeps the order with the orders
# of the tree views, and sorts it as a tree view sorts a list (see `ordered!`): a read sorts the
# rows again only after a change of the input or of the sort, and otherwise takes no time.
# TODO(scale): a `Link` gives a new vector at each read, so its rows are sorted at each read.
function sorted(workspace::Workspace, version::Version, ids::Vector{String}, id::AbstractString)::Vector{String}
    views = workspace.views
    by, descending = @lock views.lock (views.values["view/$id/state/sortBy"], views.values["view/$id/state/descending"])
    key = Symbol(by)
    (key in (:label, :id) || haskey(version.metadata, key)) || return ids
    @lock workspace.trees begin
        tree = get!(ViewTree, workspace.trees[].views, String(id))
        sort = [key => descending]
        isequal(tree.sort, sort) || (tree.sort = sort; empty!(tree.orders))
        return ordered!(tree, version, :rows, ids, ids)
    end
end

# The cells of the items `ids` in `version`, in the columns `names` of the input of a view: `id`,
# `label`, `groups`, `tags`, a metadata key or `readiness`, and every column for `nothing`. An id
# that the workspace does not have has empty cells. Each cell is read alone, so the part takes the
# time of its cells, whatever the number of items and of metadata keys.
function TablePart(workspace::Workspace, version::Version, ids::Vector{String}, names)
    own = (:id, :label, :groups, :tags, :readiness)
    ## The metadata keys that the columns of the items take for their own names are left out, as `ItemTable` does.
    names = names === nothing ? [:id, :label, :groups, :tags, sort!([key for key in keys(version.metadata) if !(key in own) && key !== :data])..., :readiness] :
        Symbol.(names)
    numbers = Int32[number(version, x) for x in ids]
    tagged = (@atomic workspace.shared).tags
    function cells(name)
        name === :id && return ids
        name === :label && return String[version.columns.label[n] for n in numbers]
        name === :groups && return Vector{String}[copy(version.columns.groups[n]) for n in numbers]
        name === :tags && return Vector{String}[[tag.name for tag in tags(tagged, x)] for x in ids]
        name === :readiness && return String[READINESS_TEXT[Integer(readiness(version.engine, version.columns.version[n]))+1] for n in numbers]
        haskey(version.metadata, name) || throw(ArgumentError("The items have no column '$name'"))
        ## The metadata of an item sits at the key of its latest value that has a result.
        column = version.metadata[name]
        return eltype(column)[column[version.columns.value[n]] for n in numbers]
    end
    return TablePart(names, AbstractVector[cells(name) for name in names])
end

# The part of a view that a field of the type `T` belongs to, as addresses name it.
role(::Type{<:ViewInput}) = "input"
role(::Type{ViewOutput}) = "output"
role(::Type) = "state"

# The view and the name of the field at `address`, such as "view/table1/input/rows". The caller
# holds the lock of the views.
function located(views::Views, address::AbstractString)
    parts = split(address, '/')
    view = length(parts) == 4 && parts[1] == "view" ? get(views.views, parts[2], nothing) : nothing
    name = view === nothing ? :none : Symbol(parts[4])
    view !== nothing && hasfield(typeof(view), name) && role(fieldtype(typeof(view), name)) == parts[3] ||
        error("The workspace has no value at the address '$address'")
    return view, name
end

# The id of the view at `address`, such as "view/table1", or `nothing`. The caller holds the lock of
# the views.
function viewed(views::Views, address::AbstractString)
    parts = split(address, '/')
    return length(parts) == 2 && parts[1] == "view" && haskey(views.views, parts[2]) ? String(parts[2]) : nothing
end

# The id of the view whose label is at `address`, such as "view/table1/label", or `nothing`. The
# caller holds the lock of the views.
function labeled(views::Views, address::AbstractString)
    parts = split(address, '/')
    return length(parts) == 3 && parts[1] == "view" && parts[3] == "label" && haskey(views.views, parts[2]) ? String(parts[2]) : nothing
end

"""
    visualize!(workspace, view; id, label) -> String

Add `view` to `workspace` under `id`, and return the id. The id names the view in the addresses of
its values, such as `view/<id>/input/rows`, and cannot hold a `/`. Without `id`, the view gets its
kind and a number, such as `table1`, which is an id that no view of the workspace has.

As an item does, a view also has a *label*, the name that a client shows for it, such as in the
title of its window. The label is `label`, or the id without it. A client renames a view by writing
its label to the address `view/<id>/label`, and an empty label gives the view its id again.

The workspace holds the view from then on, whether or not a client shows it, and also after it
closes and opens again. When the workspace already has a view with the id `id`, `view` replaces it,
and each output, state and label of `view` keeps the value that the earlier view had. However, a
state takes the value that `view` gives when the earlier view was declared with another one.
So a script that runs at each start gives each of its views an id, and finds the values of the
last session, and a change of the script shows. Adding a view gives the address `views` a new
revision. [`unvisualize!`](@ref) removes a view.
"""
function visualize!(workspace::Workspace, view::AbstractView; id::Union{Nothing,AbstractString}=nothing,
    label::Union{Nothing,AbstractString}=nothing)::String
    views = workspace.views
    id === nothing || !occursin('/', id) || error("The id of a view cannot hold a '/': '$id'")
    @lock views.lock begin
        taken = union(keys(views.views), first.(views.lost))
        id === nothing && (id = first(x for x in ("$(kind(view))$n" for n in Iterators.countfrom(length(views.order) + 1)) if !(x in taken)))
        haskey(views.views, id) || push!(views.order, id)
        before = get(views.views, id, nothing)
        views.views[id] = view
        filter!(kept -> kept.first != id, views.lost)
        label === nothing || isempty(label) || get!(views.values, "view/$id/label", String(label))
        ## Each state starts with the value of its field. A state that has a value of its type
        ## already keeps it, unless the view before was declared with another value.
        for (name, T) in zip(fieldnames(typeof(view)), fieldtypes(typeof(view)))
            address = "view/$id/$(role(T))/$name"
            ## An input counts as changed, for the subscribers of a view that `view` replaces.
            role(T) == "input" && (views.revisions[address] = get(views.revisions, address, 0) + 1)
            role(T) == "state" || continue
            declared = before !== nothing && hasfield(typeof(before), name) && !isequal(getfield(before, name), getfield(view, name))
            haskey(views.values, address) && views.values[address] isa T && !declared && continue
            views.values[address] = getfield(view, name)
            views.revisions[address] = get(views.revisions, address, 0) + 1
        end
        views.revisions["view/$id"] = get(views.revisions, "view/$id", 0) + 1
        views.revisions["views"] = get(views.revisions, "views", 0) + 1
        views.unsaved = true
    end
    stated!(workspace, id, view)
    notify(views.event)
    notify(views.changed)
    return id
end

"""
    visualize!(workspace, stored::AbstractDict; id) -> String

Add the view that `stored` holds, with its label and the value of each of its outputs and states,
under `id`, and return the id. `stored` is a view as `databrowser.toml` keeps it, which
[`unvisualize!`](@ref) returns and a read of the address `view/<id>` gives. Without `id`, the view
gets its kind and a number, as with a view of a type.

So a view that `unvisualize!` removed comes back as it was, and a view gets a copy:

```julia
removed = unvisualize!(workspace, "table")
visualize!(workspace, removed; id="table")                       # as it was

copy = visualize!(workspace, read(workspace, "view/plot").view)  # a second plot, with the same settings
```

A setting that cannot be read takes its default, with a warning, as when the workspace opens.
"""
function visualize!(workspace::Workspace, stored::AbstractDict; id::Union{Nothing,AbstractString}=nothing)::String
    found = @lock workspace.views.lock restored(workspace.views, stored, id === nothing ? "the new view" : "the view '$id'")
    found === nothing && error("The workspace has no view type $(repr(get(get(stored, "view", Dict()), "type", nothing)))")
    view, values = found
    id = visualize!(workspace, view; id)
    for (name, value) in values
        write!(workspace, "view/$id/$name", value)
    end
    return id
end

"""
    unvisualize!(workspace, id) -> Dict{String,Any}

Remove the view `id` from `workspace`, with the values of its outputs, its states and its label,
also from `databrowser.toml`, and return the view as `databrowser.toml` kept it. The selection
that an output of the view made leaves the workspace, and an input with a `Link` to that output
has no items. Removing a view gives the address `views` a new revision.

```julia
visualize!(workspace, PlotView(); id="second")
removed = unvisualize!(workspace, "second")
visualize!(workspace, removed; id="second")    # back, with its values
```
"""
function unvisualize!(workspace::Workspace, id::AbstractString)::Dict{String,Any}
    views = workspace.views
    removed = @lock views.lock begin
        view = get(views.views, id, nothing)
        view === nothing && error("The workspace has no view with the id '$id'")
        removed = stored(views, id)
        delete!(views.views, id)
        filter!(!=(id), views.order)
        delete!(views.values, "view/$id/label")
        ## The revisions stay, so that a view added later under the same id counts on from them.
        for (name, T) in zip(fieldnames(typeof(view)), fieldtypes(typeof(view)))
            address = "view/$id/$(role(T))/$name"
            T === ViewOutput && haskey(views.values, address) && post!(() -> assign_selection!(workspace, address, nothing), workspace)
            delete!(views.values, address)
        end
        views.revisions["views"] = get(views.revisions, "views", 0) + 1
        views.unsaved = true
        removed
    end
    @lock workspace.trees (delete!(workspace.trees[].views, id); delete!(workspace.trees[].placements, id))
    notify(views.event)
    notify(views.changed)
    return removed
end

"""
    items(workspace, input::ViewInput) -> Vector{String}

The ids of the items that `input` gives: the selection of the workspace, the ids of a `FixedItems`,
the members of the selection that the output named by a `Link` holds, or the ids in the last result
of a `Computed`. An output that holds no selection, and a result that is no list of items, give no
items.
"""
items(workspace::Workspace, ::LiveSelection)::Vector{String} = (@atomic workspace.shared).selection
items(::Workspace, input::FixedItems)::Vector{String} = input.ids
function items(workspace::Workspace, input::Link)::Vector{String}
    views, address = workspace.views, "view/$(input.view)/output/$(input.output)"
    value = @lock views.lock get(views.values, address, nothing)
    return selects(value) ? selected(address, value) : String[]
end
function items(workspace::Workspace, input::Computed)::Vector{String}
    views = workspace.views
    found = @lock views.lock get(views.computed, input, nothing)
    return found === nothing ? String[] : something(found.ids, String[])
end

"""
    revision(workspace, address) -> Int

The revision of the value at `address`: a number that increases each time the value changes.

- `views` counts the views added and removed, and the labels written.
- `viewtypes` counts the methods defined in the Julia process, at the next change of the
  workspace.
- `layout`, an output, a state or a label counts its writes.
- `status`, `types`, `errors`, `inbox`, `failed`, `selection` and `grouptypes` count the changes
  of the workspace: a read, a `process`, a batch of source items or a change of the selection.
- `timeline` counts its windows, one each second.
- An input counts its changes: other ids, as after `select!` for a `LiveSelection` or after a write
  to the output that a `Link` names, and a new result, label, tags, metadata, readiness or
  subitems of one of its items. A `Computed` input also counts each time its computation starts, and each time its
  result is ready. The task [`tell!`](@ref) counts them, shortly after each change.
"""
function revision(workspace::Workspace, address::AbstractString)::Int
    views = workspace.views
    @lock views.lock begin
        ## An address without a value throws here.
        address in ("views", "viewtypes", "layout", "status", "types", "errors", "inbox", "failed", "selection", "tags", "metadata", "grouptypes", "timeline") ||
            labeled(views, address) !== nothing || viewed(views, address) !== nothing || located(views, address)
        return get(views.revisions, address, 0)
    end
end

"""
    subscribe(f, workspace, address) -> Subscription

Call `f(revision)` with the revision of the value at `address`: once at the start, and again each
time the value has a new revision. `close` on the returned subscription ends the calls.

`f` gets the latest revision only. While a call of `f` runs, the workspace calls it no second time:
when the call returns, and the value changed in the meantime, one call follows with the latest
revision, however many times the value changed. `f` reads the value with [`read`](@ref read(::Workspace, ::AbstractString)).

The workspace calls `f` on the interactive thread of Julia, where the clients are answered, so
that the call does not wait for the computations of the workspace. `f` should therefore return
quickly: for work that takes long, such as drawing a figure, start a task with `Threads.@spawn`.

```julia
subscription = subscribe(workspace, "view/table1/input/rows") do revision
    found = read(workspace, "view/table1/input/rows"; rows=1:30)
    # draw found.table
end
close(subscription)
```
"""
function subscribe(f, workspace::Workspace, address::AbstractString)::Subscription
    views = workspace.views
    ## An address without a value throws here.
    revision(workspace, address)
    subscription = Subscription(f, address, -1, false, false)
    @lock views.lock push!(get!(() -> Subscription[], views.subscriptions, address), subscription)
    notify(views.event)
    return subscription
end

Base.close(subscription::Subscription)::Nothing = (@atomic subscription.closed = true; nothing)

"""
    request(target, address, name, arguments)

Ask `target` to do what `name` says with the value at `address`, with the dictionary `arguments`,
and return the result. A package that adds its own addresses to the runtime interface adds a
method for its type, as it does for [`subscribe`](@ref), `read` and [`write!`](@ref).
"""
function request end

"""
    tell!(views, workspace)

Internal. The task that gives the inputs of the views their revisions and calls the functions
given to [`subscribe`](@ref), until the workspace stops. The workspace starts this task when it
opens. The task sleeps until `views.event` wakes it, and then

1. takes the items that changed since it last woke: the items that `keep!` gave it, which were
   added or removed, or got a new result, label, groups, metadata, readiness or subitems (see
   [The subitems of an item](#The-subitems-of-an-item)); and the items whose tags changed;
2. gives a new revision to each input that holds one of these items, and to each input whose ids
   come from another list than before: another selection for a `LiveSelection`, a write to the
   output that a `Link` names, or another result
   for a `Computed`;
3. for each `Computed` input, makes the computations that take a changed input stale, asks the
   workers for the result when a function subscribes to the address of the input, and takes the
   result when it is ready (see
   [An input that is the result of a computation](#An-input-that-is-the-result-of-a-computation));
4. reads the revision of each subscribed address, and calls each function that did not get that
   revision yet, unless a call of the function still runs. Each call runs in its own task, which
   wakes this task when it ends, so that a slow function delays no other and gets the latest
   revision next. The task and the calls run on the interactive thread, so that a subscriber is
   called while the workers run jobs on the default threads.

The task keeps the ids of each input as a set, so one pass takes the time of the number of items
that changed, for each input, and of the number of subscriptions and of `Computed` inputs,
whatever the number of items in the workspace. An input that gets other ids also takes the time of their number, once.

An input type that a project defines gets other ids when its method of `items` returns another
vector than before, so the method returns the same vector while the ids are the same.

TODO(scale): a change of the tags takes the time of the number of items that have a tag.
"""
function tell!(views::Views, workspace::Workspace)::Nothing
    ## Owned by this task: for each input, the value that its ids were read from and the ids as a
    ## set, or `nothing` for every item; and the tags that it last read.
    followed, tagged = Dict{ViewInput,Any}(), nothing
    ## Owned by this task: the inputs that changed while a computation that takes them ran.
    waiting = Set{ViewInput}()
    while true
        wait(views.event)
        (@atomic views.closed) && return nothing
        ## The ids of the items that changed, together with a version of the table that shows the
        ## changes.
        table = workspace.items
        version, numbers = @lock table.lock begin
            numbers, table.untold = table.untold, Set{Int32}()
            (@atomic table.version), numbers
        end
        shared = @atomic workspace.shared
        changed = String[version.columns.id[n] for n in numbers]
        if tagged !== nothing && shared.tags !== tagged
            before, after, defined = tagged.assignments, shared.tags.assignments, isequal(tagged.catalog, shared.tags.catalog)
            append!(changed, x for x in union(keys(before), keys(after))
                if !(defined && isequal(get(before, x, nothing), get(after, x, nothing))))
        end
        tagged = shared.tags
        ## Each input, by its address, with the value that its ids are read from: another value
        ## there means other ids. `taken` holds, in the same way, the inputs among the arguments
        ## of the `Computed` inputs, and `subscribed` the `Computed` inputs that a function
        ## subscribes to.
        origin(input) = input isa Link ? get(views.revisions, "view/$(input.view)/output/$(input.output)", 0) :
            input isa Computed ? get(views.computed, input, nothing) :
            input isa AllItems ? nothing : items(workspace, input)
        declared, taken, subscribed = @lock views.lock begin
            declared = [("view/$x/input/$name", input, origin(input))
                for (x, view) in views.views for name in fieldnames(typeof(view))
                for input in (getfield(view, name),) if input isa ViewInput]
            taken = Dict{ViewInput,Any}(x => origin(x) for (_, input, _) in declared if input isa Computed for x in view_inputs(input))
            subscribed = unique!(Computed[input for (address, input, _) in declared if input isa Computed &&
                any(subscription -> !(@atomic subscription.closed), get(views.subscriptions, address, ()))])
            declared, taken, subscribed
        end
        every = merge(taken, Dict{ViewInput,Any}(input => from for (_, input, from) in declared))
        moved = Set{ViewInput}()
        for (input, from) in every
            before = get(followed, input, nothing)
            if before === nothing || before.from !== from
                followed[input] = (; from, ids=input isa AllItems ? nothing :
                    Set{String}(input isa Union{Link,Computed} ? items(workspace, input) : from))
                before === nothing || push!(moved, input)
            elseif before.ids === nothing ? !isempty(changed) : any(in(before.ids), changed)
                push!(moved, input)
            end
        end
        filter!(found -> haskey(every, found.first), followed)
        ## A computation that takes an input that changed is stale, and so are the computations
        ## that read it. While one of them runs, the input waits, so that the run ends and gives
        ## its result, and the next run takes the latest value. A `Computed` input that a function
        ## subscribes to is asked from the workers when one of its inputs changed, and when its
        ## computation has no result and nothing asks for it, as after a change of its code.
        engine = workspace.engine
        union!(intersect!(waiting, keys(taken)), filter(in(moved), keys(taken)))
        asked = filter(subscribed) do input
            found = key(workspace, input.computation, nothing)
            found == 0 || readiness(engine, found) in (UNPROCESSED, OUTDATED)
        end
        isempty(waiting) && isempty(asked) || onbookkeeper(workspace) do
            workspace.closed && return nothing
            for input in collect(waiting)
                ## The computations that take the input, and the computations that read these.
                reading = Int32[key(workspace, taking.computation, nothing) for taking in subscribed if input in view_inputs(taking)]
                filter!(!=(0), reading)
                for reader in reading
                    append!(reading, (engine.edge_reader[e] for e in reader_edges(engine, reader)))
                end
                any(reader -> engine.running[reader], reading) && continue
                foreach(c -> mark_stale!(workspace, c), reading)
                delete!(waiting, input)
                union!(asked, filter(taking -> input in view_inputs(taking), subscribed))
            end
            for input in asked
                try
                    found = intern_evaluated!(workspace, input.computation)
                    request!(engine, found, VIEWED_ITEM)
                catch error
                    @error "The computation of an input could not be added to the workspace" input exception = (error, catch_backtrace())
                end
            end
        end
        ## The last result of each subscribed `Computed` input follows its computation: `working`
        ## while it has no result, its failure when it failed, and its result when it is current,
        ## which a task reads from its store. A result is kept unless the task of a later result
        ## started in the meantime.
        again = false
        @lock views.lock begin
            filter!(found -> haskey(every, found.first), views.computed)
            for input in subscribed
                found = key(workspace, input.computation, nothing)
                at = revision(engine, found)
                ready = readiness(engine, found)
                had = get(views.computed, input, (; value=nothing, ids=String[], failure="", working=true, asked=UInt(0)))
                next = if !(ready in (CURRENT, FAILED))
                    merge(had, (; working=true))
                elseif had.asked == at
                    had
                elseif ready == FAILED
                    merge(had, (; failure=last(get(engine.errors, found, "" => "")), working=false, asked=at))
                else
                    ## A later result is on its way when an input of the computation changed.
                    later = any(in(waiting), view_inputs(input)) || revision(engine, found) != at
                    Threads.@spawn begin
                        result = try
                            value = fetch_argument(workspace, onbookkeeper(() -> Stored(workspace, found), workspace); copy=true)
                            ids = value isa ItemTable ? collect(String, value.id) :
                                value isa AbstractVector && all(x -> x isa AbstractString, value) ? collect(String, value) : nothing
                            (; value, ids, failure="", working=later, asked=at)
                        catch error
                            merge(had, (; failure=sprint(showerror, error), working=later, asked=at))
                        end
                        @lock views.lock haskey(views.computed, input) && views.computed[input].asked == at &&
                            (views.computed[input] = result)
                        notify(views.event)
                    end
                    merge(had, (; asked=at))
                end
                haskey(views.computed, input) && views.computed[input] === next && continue
                views.computed[input], again = next, true
            end
        end
        ## The next pass gives these inputs their new revisions.
        again && notify(views.event)
        @lock views.lock begin
            for address in ("status", "types", "errors", "inbox", "failed", "selection", "tags", "metadata", "grouptypes")
                views.revisions[address] = generation(workspace)
            end
            ## A view type that a package or a script defines is a new method of `kind`.
            views.revisions["viewtypes"] = Int(Base.get_world_counter())
            for (address, input, _) in declared
                input in moved && (views.revisions[address] = get(views.revisions, address, 0) + 1)
            end
            for (address, subscriptions) in views.subscriptions
                filter!(subscription -> !(@atomic subscription.closed), subscriptions)
                isempty(subscriptions) && continue
                latest = get(views.revisions, address, 0)
                for subscription in subscriptions
                    (subscription.running || subscription.sent >= latest) && continue
                    subscription.sent, subscription.running = latest, true
                    Threads.@spawn :interactive try
                        ## The latest world, so that `f` can be a function defined after the
                        ## workspace opened.
                        (@atomic subscription.closed) || Base.invokelatest(subscription.f, latest)
                    catch error
                        @error "A subscriber of '$address' failed" exception = (error, catch_backtrace())
                    finally
                        @lock views.lock subscription.running = false
                        notify(views.event)
                    end
                end
            end
            filter!(found -> !isempty(found.second), views.subscriptions)
        end
    end
end

# ## An input that is the result of a computation
#
# An input declared with `Computed(f, args...)` holds the result of the computation
# `Computation(f, args...)`, a computation as any other ([`Evaluate.jl`](Evaluate.md)): the workers
# run it, its store keeps its result, and it runs again when the code of `f` changes. An input among
# the arguments, such as a `Link`, is a computation too, `identity(input)`, whose result is the
# value of that input. The computation of `f` reads it as it reads any other computation:
#
# ```text
#     TableView(; rows=Computed(points_in, LiveSelection(), Link("plot", :brush)))
#
#     identity(LiveSelection()) ──────┐
#                                     ├─▶ points_in(...) ──▶ view/table1/input/rows
#     identity(Link("plot", :brush)) ─┘
# ```
#
# When the output `brush` is written, `tell!` makes the computation of `points_in` stale, and the
# computations that read it. While a function subscribes to `view/table1/input/rows`,
# `tell!` asks the workers for the result ahead of background work. The input gets a new revision
# when the computation starts, so that `read` returns the last result with `working=true`, and a
# second one when the result is ready. A job that has not started takes the latest values. A job
# that runs when the output is written again ends and gives its result: `tell!` makes the
# computation stale only afterwards, so the input shows the latest result that is ready, with `working=true`,
# while the output is written more often than `f` takes to run. The results reach the input in
# the order of the writes.
#
# TODO: an input among the arguments is found at the top level of the arguments and in tuples, and
# is left as it is inside a vector.

# The inputs among the arguments of a computation, and of the computations among them.
view_inputs(x::Computed) = view_inputs(x.computation)
view_inputs(x::ViewInput) = ViewInput[x]
view_inputs(x::Computation) = view_inputs(x.args)
view_inputs(x::Tuple) = reduce(vcat, map(view_inputs, x); init=ViewInput[])
view_inputs(_) = ViewInput[]

# Among the arguments of a computation, a `Computed` stands for its computation, and any other
# input for the computation that gives its value.
bound_argument(workspace::Workspace, x::Computed, table, latest) = bound(workspace, x.computation, table, latest)
bound_argument(::Workspace, x::ViewInput, _, _) = Computation(identity, x)

# The value of an input, as `identity(input)` receives it when it runs: the value written to the
# output that a `Link` names, or `missing` before the first write, and the items of any other input
# that the workspace has, as an `ItemTable`.
function fetch_argument(workspace::Workspace, input::Link)
    views = workspace.views
    return @lock views.lock get(views.values, "view/$(input.view)/output/$(input.output)", missing)
end
function fetch_argument(workspace::Workspace, input::ViewInput)
    version = @atomic workspace.items.version
    numbers = filter!(!iszero, Int32[number(version, x) for x in items(workspace, input)])
    return ItemTable(workspace, version, (@atomic workspace.shared), numbers)
end

# The revision of an input among the arguments of `identity(input)`: the number of writes of the
# output that a `Link` names, which `databrowser.toml` keeps, and for any other input, its ids with the
# revision of the latest version of each. The bookkeeper runs it.
function argument_revision(workspace::Workspace, input::Link)::UInt64
    views, address = workspace.views, "view/$(input.view)/output/$(input.output)"
    return hash(address, hash(@lock views.lock get(views.revisions, address, 0)))
end
function argument_revision(workspace::Workspace, input::ViewInput)::UInt64
    seed = hash(:items)
    for x in items(workspace, input)
        n = workspace.engine.ids[x]
        seed = hash(n == 0 ? UInt64(0) : workspace.engine.result[workspace.engine.versions.latest[n]], hash(x, seed))
    end
    return seed
end

# ## The data of an item
#
# An input of items holds the items, and `read` of the input gives them with their metadata. The
# data of each item, which is what `data(item)` returns and can be of any type, is read through
# the same input, with a path that starts with the id of the item:
#
# ```text
#     read(workspace, "view/value1/input/items")                               the items
#     read(workspace, "view/value1/input/items"; path=["map 3"])               the item: data, metadata
#     read(workspace, "view/value1/input/items"; path=["map 3", "data"],       the first 30 rows of
#         ranges=[1:30])                                                         its data, a matrix
# ```
#
# The item is the latest version of the value with that id: the result of the project's `read`, or of the last
# `process` method that gave a value with its id. A read does not wait for it:
#
# ```text
#     read ── the item is not computed ──▶ asks for it ahead of background work ──▶ working=true
#          ── the item is not loaded ────▶ a task reads it from its store ────────▶ working=true
#          ── the item is loaded ────────▶ the part asked for
#
#     a new result, or the end of the task ──▶ a new revision of the input ──▶ the subscriber reads again
# ```

"""
    Failure(message)

What an item that failed has in place of its data: the message of the error of the computation
that gives its latest version, as its `process`. [`read`](@ref read(::Workspace, ::AbstractString)) gives it as a
reply of the kind `:failure`.
"""
struct Failure
    message::String
end
kindof(::Failure) = :failure
part(failure::Failure, ::Val{:failure}; _...) = (; kind=:failure, message=failure.message)
# A path into the data of a failed item leads to its failure.
field(failure::Failure, ::AbstractString) = failure

"""
    loaded(workspace, address, id) -> Union{Nothing,Some}

Internal. The latest version of the item `id` as `Some(item)`, for a read of its data at
`address`, or `nothing` while the item is computed or read from its store. The call never waits:
it asks for the item ahead of background work, as `processed` does, a task then reads it with
`materialize_items`, and `address` gets a new revision when the item is there, so that its
subscribers read again. An item that failed gives its [`Failure`](@ref) in place of the item.

The workspace keeps the 16 items that the reads loaded last, so the reads that follow take the
time of the part that they read.

TODO: bound the kept items by their size in bytes.
"""
function loaded(workspace::Workspace, address::AbstractString, id::AbstractString)
    views = workspace.views
    haskey(workspace, id) || error("The workspace has no item with the id '$id'")
    processed(workspace, [id]) || return nothing
    c = cell(workspace, id, :version, Int32(0))
    readiness(workspace.engine, c) == FAILED && return Some(Failure(last(get(workspace.engine.errors, c, "" => ""))))
    at = revision(workspace, [id])
    @lock views.lock begin
        found = findfirst(kept -> kept.id == id && kept.at == at, views.loaded)
        if found === nothing
            ## An earlier version of the item leaves, and so does the item loaded longest ago.
            filter!(kept -> kept.id != id, views.loaded)
            length(views.loaded) >= 16 && pop!(views.loaded)
            kept = (; id=String(id), at, result=Ref{Any}(nothing), waiting=Set([String(address)]))
            pushfirst!(views.loaded, kept)
            Threads.@spawn begin
                result = try
                    Some(only(materialize_items(workspace, [kept.id])))
                catch error
                    Some(Failure(sprint(showerror, error)))
                end
                @lock views.lock begin
                    kept.result[] = result
                    foreach(x -> views.revisions[x] = get(views.revisions, x, 0) + 1, kept.waiting)
                end
                notify(views.event)
            end
            return nothing
        end
        kept = views.loaded[found]
        kept.result[] === nothing && push!(kept.waiting, address)
        return kept.result[]
    end
end

# ## The subitems of an item
#
# A window that shows the data of an item highlights the parts that its subitems hold: the subitems
# that a view makes of the item when a person selects a part of its data (see
# [Outputs that hold a selection](#Outputs-that-hold-a-selection)), and those that a script
# assigns, as `workspace["peak"] = view(a, 3:5, :)`. A read with the path `[id, "subitems"]` gives,
# for each subitem, its id and where it is in the data of the item, as its value gives it with
# `parentindices`: for each dimension, the positions as sorted ranges.
#
# ```text
#     write!(workspace, "view/value/output/selection", Dict("a.csv" => [[3, 4, 5], ":"]))
#
#     read(workspace, "view/other/input/items"; path=["a.csv", "subitems"]).subitems
#         [(id = "value/selection/a.csv", indices = [[3:1:5], [1:1:2]])]
# ```
#
# A worker finds these positions once, when it describes the value of the subitem, and the engine
# keeps them with the value, and the values of the subitems of each item (see `set_parent!`). A read
# takes them from there, without the data of the item, so it takes the time of the number of
# subitems and of their ranges, whatever the size of the data; an item without subitems costs one
# cell of a column. A change of the subitems of an item is a change of the item, which gives the
# inputs that hold it a new revision (see [`tell!`](@ref)).

"""
    subitems(workspace, id) -> NamedTuple

Internal. The reply to a read of `[id, "subitems"]`: of the kind `:subitems`, with `subitems`, one
entry for each subitem of the item `id`, its `id` and its `indices`, for each dimension of the data
the positions of the subitem as sorted ranges. The read asks for the subitems whose value is stale
ahead of background work, as after a new version of the item; until then, they keep the positions
of their last value.
"""
function subitems(workspace::Workspace, x::AbstractString)
    engine = workspace.engine
    n = engine.ids[x]
    n == 0 && error("The workspace has no item with the id '$x'")
    found = @NamedTuple{id::String, indices::Vector{Vector{StepRange{Int,Int}}}}[]
    stale = Int32[]
    ## The bookkeeper replaces the cell at each change, so the vector stays as it is read; a value
    ## freed in the meantime has no number.
    for v in engine.subitems[n]
        m = engine.number[v]
        m == 0 && continue
        push!(found, (; id=engine.ids[m], indices=engine.value_parentindices[v]))
        engine.state[engine.maker[v]] in (MISSING, STALE) && push!(stale, engine.maker[v])
    end
    isempty(stale) || post!(() -> foreach(c -> request!(engine, c, VIEWED_ITEM), stale), workspace)
    return (; kind=:subitems, subitems=found)
end

"""
    read(workspace, address; path=[], asked...) -> NamedTuple

Read a part of the value at `address`. The value is any Julia value. The reply says what kind of
value it holds in `kind`, and `asked` names the part in the terms of that kind. Every reply also
holds `revision`, the revision that the part shows, or an earlier one, and `working`, which tells
whether a later value is on its way.

| Address | Value | `kind` |
|:---|:---|:---|
| an input of items | the items, each with its metadata | `:items` |
| an input of items, with a `path` that starts with the id of an item | that item, then its `data` or its `metadata` | the kind of that value |
| an input that is a `Computed` whose result is no list of items | the last result that is ready | the kind of the result |
| an output or a state | what was written last, or `missing` for an output that was never written | the kind of that value |
| `views` | the views of the workspace | `:views` |
| `layout` | what was written last, as JSON text, or `missing` before the first write | `:text` |
| `status` | the [`workspace_status`](@ref) of the workspace, with its workers and the bytes of its Julia heap, as JSON text | `:text` |
| `types` | one row for each type of value that a computation of the pipeline takes | `:table` |
| `errors` | one row for each computation that failed | `:table` |
| `timeline` | one row for each second of the last 10 minutes: what the engine did in it (see [`Window`](@ref)) | `:table` |
| `selection` | the ids of the items selected in the workspace, as JSON text | `:text` |
| `tags` | one row for each tag, with its `name`, `color` as `"#rrggbb"` and `priority`, the highest priority first | `:table` |
| `metadata` | one row for each metadata key, with whether its values have a `range`, as numbers and dates do | `:table` |
| `grouptypes` | one row for each kind of the groups of the workspace, sorted by `label`: the `kind` that the state `groupby` of a [`TreeView`](@ref) names, its `label` in the browser, and `groupby`, whether the project groups by it | `:table` |

**The kinds of value.** The kind comes from the type of the value. Every range counts from 1, and
a request without a range asks for the whole value.

| `kind` | The value is | The request names | The reply holds |
|:---|:---|:---|:---|
| `:table` | a Tables.jl table | `rows`, a range, and `columns`, a list of names | `table`, a [`TablePart`](@ref) with one vector for each column asked for; `total`, the number of rows of the table; `columns`, the names of all its columns |
| `:array` | any other `AbstractArray` | `ranges`, a range for each dimension, where `nothing` or a missing entry is the whole dimension | `values`, the array of the elements in the ranges; `ranges`, the ranges read; `size`, the size of the array |
| `:text` | an `AbstractString` | `range`, a range of bytes | `text`, the characters that start in the range; `range`, the bytes that they take; `total`, the number of bytes of the text |
| `:bytes` | an `AbstractVector{UInt8}` | `range` | `bytes`; `range`, the range read; `total`, the number of bytes |
| `:scalar` | a number, a symbol, a character, `nothing` or `missing` | nothing | `value` |
| `:structure` | anything else | `fields`, a range | `fields`, one entry for each field in the range; `total`, the number of fields |

A range with a step reads an array at a reduced resolution: `ranges=[1:10:4000, 1:10:3000]` reads
every tenth row and column, which is what a client asks for when its window has fewer pixels than
the array has elements.

The fields of a structure are the fields of a struct, the entries of a dictionary by the text of
their keys, or the elements of a tuple by their numbers. Each entry of `fields` holds the `name`
of the field, its `kind`, its `summary` and its `value` when the field is a scalar or a text of
at most 200 bytes. The `summary` is the name of the type of the field, after its size for an
array, such as `"201×11 Matrix{Float64}"`.

`path` is a list of names that leads from the value at `address` to the value to read: the name of a field of a
structure, of a column of a table, or the number of an element of an array.

**Representations.** `read(workspace, address; path=[], mime)` gives a reply of the kind
`:representation`, which holds `mime` and `bytes`: the bytes that `show` writes for the value and
the MIME type `mime`. Every reply holds `type`, the name of the type of the value, and `representations`, the MIME types
that the value supports among `text/plain`, `text/html`, `image/svg+xml` and `image/png`. Every
value supports `text/plain`, so a value of a type that has no method of its own, such as a
function, still shows as text and through its fields.

**The items of an input.** A reply of the kind `:items` holds `table`, a [`TablePart`](@ref) with
one row for each item in the range `rows` and one column for each name in `columns`, and `total`,
the number of items of the input. The columns are those of an [`ItemTable`](@ref), `id`, `label`,
`groups`, `tags` and one for each metadata key of the workspace, and the column `readiness`, which
holds `"CURRENT"`, `"WORKING"`, `"UNPROCESSED"`, `"OUTDATED"` or `"FAILED"` (see [`readiness`](@ref)).
A read gives only the cells of the rows and the columns asked for. This table is one way to show the items; the items
themselves are reached by their ids. `read` never waits for an item: an item that is not computed
yet shows the label and metadata of its latest version that has a result, and an id that the
workspace does not have shows empty cells. The input of a [`TreeView`](@ref) gives the lines of
the tree in the same form.

**The data of an item.** With `path=[id, "data"]`, `read` gives the [`data`](@ref) of the latest
version of the item with the id `id`, which is the result of the project's `read` or of the last
`process` method. The data is a value of any type, and the names that follow in `path`, and
`asked`, read a part of it:

```julia
read(workspace, "view/value1/input/items"; path=["map 3", "data"], ranges=[1:30, 1:8])
read(workspace, "view/value1/input/items"; path=["map 3", "metadata"])
```

`read` never waits for the data. While the item is computed, or read from its store, the reply
holds `missing` as a scalar with `working=true`, and the input gets a new revision when the data
is there. The workspace computes the item ahead of background work, and keeps the items that
the reads loaded last; see [`loaded`](@ref).

**The subitems of an item.** With `path=[id, "subitems"]`, `read` gives the subitems of the item,
whose parts of its data a window highlights: a reply of the kind `:subitems`, which holds
`subitems`, one entry for each subitem, with its `id` and its `indices`. `indices` holds, for each
dimension of the data, the positions of the subitem as sorted ranges, from `parentindices` of its
value. A subitem is made by a view when a person selects a part of the data (see [`write!`](@ref)),
or by a script, as `workspace["peak"] = view(item, 3:5, :)`. A subitem whose data has no method
of `parentindices` is left out:

```julia
write!(workspace, "view/value1/output/selection", Dict("map 3" => [[3, 4, 5], ":"]))
read(workspace, "view/value2/input/items"; path=["map 3", "subitems"]).subitems
# [(id = "value1/selection/map 3", indices = [[3:1:5], [1:1:8]])]
```

**An item that failed.** When the computation of the latest version of the item failed, as its
`process`, the reply has the kind `:failure` and holds `message`, the text of the error, whatever
the rest of `path` and `asked`. A client shows the message where it would show the data.

**The result of a computation.** A `Computed` input gives its last result that is ready, at once,
and `working` tells whether a later result is being computed. A result that is an `ItemTable` or a
vector of ids gives these items, as any other input does, and any other result is read as the
value that it is. Before the first result, the input has no items. When the computation failed,
`read` throws its error. The workspace computes the input only while a function subscribes to its
address.

**The work by type.** The table at `types` counts the computations of the pipeline by the type
of the value that each takes: a read takes a source item, and a call of `process` takes an item.
Its columns are `type`, the name of the type: for an item type, its `label`, and types of one name
share a row; `read` and `reads`, the reads that are done, as
current or failed, and all the reads; `processed` and `processes`, the same for the calls of
`process`; `failed`, the computations that failed; and `seconds` and `jobs`, the time that the jobs
of these computations took in this session, and their number. The workspace keeps these counts as
the computations change, so a read takes the time of the number of types.

**The errors.** The table at `errors` has one row for each computation that failed, ordered by
`id`, the id of the item that it gives, or of the source item that it reads. Its other columns
are `call`, `"read"`, `"process"` or `"evaluate"`; `summary`, the error: the second line of the
message, after the line that names the call; and `message`, the whole message, with the stack trace. A read
of a range of rows takes the time of these rows, after a change of the errors orders them again.

**The inbox and the failed reads.** The address `inbox` gives the source items whose read has
given no result yet, and the address `failed` those whose read failed, as lines of the kind
`:items`, with the columns of the lines of a [`TreeView`](@ref), in the order of the source. A
tree shows neither (see [`TreeView`](@ref)). A read takes the time of its rows, and after a change
of the list, of the length of the list.

**The views.** A reply of the kind `:views` holds `table`, with one row for each view in the order
in which they were added: its `id`, its `kind`, and `inputs`, `outputs` and `state`, each a
dictionary from the name of a field to its address; and `total`, the number of views.

**A view.** The address `view/<id>` gives the view `id` as `databrowser.toml` keeps it, with the
kind `:view`: `view` is a dictionary with the view as it was declared under `"view"`, its label,
and the value of each output and state that was written, under `"output"` and `"state"`.
[`visualize!`](@ref) takes this dictionary to add the view again, or a copy of it. The address
gets a new revision when `visualize!` adds the view and when one of its values is written.

**The view types.** The address `viewtypes` gives a table of the view types that a client can add
to the workspace, with one row for each: `type`, its name with the modules that hold it, such as
`"DataBrowserCore.Workspace.TableView"`, and `kind`. These are the concrete subtypes of
`AbstractView`, in the loaded modules, that have a method of `kind` and that their keyword
constructor makes with no arguments, sorted by kind. A read goes through the names of every loaded
module, and the address gets a new revision when a method is defined.

`read` takes the time of the part that it returns, whatever the number of items and the size of
the value, with these exceptions:

- a table whose type keeps its rows one by one, such as a vector of named tuples, is turned into
  columns whole at each read;
- a dictionary is walked from its first entry to the last entry of `fields`;
- `text/plain` shows an array or a dictionary cut to one screen, as the REPL does, and any other
  representation takes the time of the whole value;
- after a change of its input or of its sort, a read of a sorted table view sorts the items that
  joined the input (see [`TableView`](@ref));
- the first read of the data of an item reads the whole item from its store.
"""
function read(workspace::Workspace, address::AbstractString; path=(), rows=nothing, columns=nothing, asked...)
    views = workspace.views
    ## The revision is read before the value: when the value changes in between, its subscribers get
    ## a later revision and read again.
    at, working = revision(workspace, address), false
    listed(values) = values[within(rows, length(values))]
    if address == "views"
        declared = @lock views.lock [x => views.views[x] for x in views.order]
        total, declared = length(declared), listed(declared)
        addresses(x, view, asked) = Dict(String(name) => "view/$x/$asked/$name"
            for (name, T) in zip(fieldnames(typeof(view)), fieldtypes(typeof(view))) if role(T) == asked)
        labels = @lock views.lock String[get(views.values, "view/$x/label", x) for (x, _) in declared]
        table = (id=String[x for (x, _) in declared], label=labels, kind=String[String(kind(view)) for (_, view) in declared],
            inputs=[addresses(x, view, "input") for (x, view) in declared],
            outputs=[addresses(x, view, "output") for (x, view) in declared],
            state=[addresses(x, view, "state") for (x, view) in declared])
        found = (; kind=:views, table, total)
    elseif address == "viewtypes"
        ## The concrete subtypes of `AbstractView`, in every loaded module, that `kind` names and
        ## that their keyword constructor makes with no arguments. A script may have defined the
        ## type and its methods after this task started, so the search runs in the latest world.
        types = Base.invokelatest() do
            types, parents = Pair{String,String}[], Any[AbstractView]
            while !isempty(parents)
                for T in InteractiveUtils.subtypes(pop!(parents))
                    isabstracttype(T) ? push!(parents, T) :
                        isconcretetype(T) && hasmethod(T, Tuple{}) && hasmethod(kind, Tuple{Type{T}}) && push!(types, String(kind(T)) => qualified(T))
                end
            end
            sort!(types)
        end
        found = part((; type=last.(types), kind=first.(types)); rows, columns)
    elseif address == "layout"
        value = @lock views.lock get(views.values, address, missing)
        found = part(value === missing ? missing : JSON.json(value); asked...)
    elseif (x = @lock views.lock labeled(views, address)) !== nothing
        found = part(@lock(views.lock, get(views.values, address, x)); asked...)
    elseif (x = @lock views.lock viewed(views, address)) !== nothing
        found = (; kind=:view, view=@lock(views.lock, stored(views, x)))
    elseif address == "status"
        ## The errors are counted, not listed: the address `errors` lists them.
        version = @atomic workspace.items.version
        _, label, _, busy, _ = activity(workspace, version.counts, !isempty(version.errors))
        completed, total, _ = work_counts(workspace)
        ## The counts of the source items found and read, of the items, and of the calls done and
        ## asked for; the workers, and those with a job now.
        found = part(JSON.json((; label, busy, finding=!sources_listed(workspace),
            version.counts.sources, version.counts.read, version.counts.items, completed, total,
            errors=length(version.errors), workers=length(workspace.workers),
            working=count(worker -> (@atomic worker.started) != 0, workspace.workers), heap=Base.gc_live_bytes())); asked...)
    elseif address == "types"
        ## The types of one name, as the stages of a registration of DataBrowserRecipes, share a row.
        types = Pair{String,TypeCounts}[]
        for (T, x) in (@atomic workspace.items.version).types
            name = type_name(workspace, T)
            at = findfirst(row -> first(row) == name, types)
            at === nothing && (push!(types, name => TypeCounts()); at = length(types))
            row = last(types[at])
            row.reads .+= x.reads
            row.processes .+= x.processes
            row.seconds += x.seconds
            row.jobs += x.jobs
        end
        settled(states) = states[Int(COMPUTED) + 1] + states[Int(ERRORED) + 1]
        found = part((; type=String[name for (name, _) in types],
            read=Int[settled(x.reads) for (_, x) in types], reads=Int[sum(x.reads) for (_, x) in types],
            processed=Int[settled(x.processes) for (_, x) in types], processes=Int[sum(x.processes) for (_, x) in types],
            failed=Int[x.reads[Int(ERRORED) + 1] + x.processes[Int(ERRORED) + 1] for (_, x) in types],
            seconds=Float64[x.seconds for (_, x) in types], jobs=Int[x.jobs for (_, x) in types]); rows, columns)
    elseif address == "errors"
        errors = (@atomic workspace.items.version).errors
        ## The list is ordered again only after the errors changed.
        order = @lock views.lock begin
            views.failures.first === errors ||
                (views.failures = errors => last.(sort!([(first(x), c) for (c, x) in errors])))
            last(views.failures)
        end
        shown = order[within(rows, length(order))]
        kinds = workspace.engine.kind
        cells = (; id=String[first(errors[c]) for c in shown],
            call=String[kinds[c] == READ ? "read" : kinds[c] in (EVALUATE, ASSIGNED) ? "evaluate" : "process" for c in shown],
            summary=String[split(last(errors[c]), '\n'; limit=3)[2] for c in shown], message=String[last(errors[c]) for c in shown])
        table = TablePart(cells, columns === nothing ? collect(Symbol, keys(cells)) : Symbol.(columns))
        found = (; kind=:table, table, total=length(order), columns=String.(collect(keys(cells))))
    elseif address == "timeline"
        ## One row for each second of the last 10 minutes, oldest first; see `Window`.
        recorded = windows(workspace.timeline)
        cells = NamedTuple{fieldnames(Window)}(Tuple([getfield(x, name) for x in recorded] for name in fieldnames(Window)))
        found = part(cells, Val(:table); rows, columns)
    elseif address in ("inbox", "failed")
        total, table = shelf_lines(workspace, Symbol(address), rows)
        found = (; kind=:items, table, total)
    elseif address == "selection"
        found = part(JSON.json((@atomic workspace.shared).selection); asked...)
    elseif address == "tags"
        ## The tags of the workspace, with the highest priority first.
        catalog = sort((@atomic workspace.shared).tags.catalog; by=tag -> -tag.priority)
        found = part((; name=String[tag.name for tag in catalog], color=String["#" * bytes2hex(collect(tag.color)) for tag in catalog],
            priority=Int[tag.priority for tag in catalog]); rows, columns)
    elseif address == "grouptypes"
        ## The kinds of the groups that the tree views met, each with a type of its groups and
        ## whether the project groups by it.
        ## TODO: a kind stays after its last group leaves the workspace, and a kind that the first
        ## tree view meets after the last change of the workspace waits for the next change to show.
        types = Dict{String,Pair{Type,Bool}}()
        @lock workspace.trees for placement in values(workspace.trees[].placements), (T, hooked) in placement.hooked
            types[String(DataBrowserAPI.label(T))] = T => hooked
        end
        named = Dict(kind => DataBrowserAPI.kind_label(workspace.project, Symbol(kind)) for kind in keys(types))
        kinds = sort!(collect(keys(types)); by=kind -> named[kind])
        found = part((; kind=kinds, label=String[named[kind] for kind in kinds], groupby=Bool[last(types[kind]) for kind in kinds]); rows, columns)
    elseif address == "metadata"
        ## The metadata keys in alphabetical order, each with whether its values have a range: whether
        ## Julia reads them from text and compares them, as numbers and dates.
        cells = (@atomic workspace.items.version).metadata
        names = sort!(collect(keys(cells)))
        ranged(T) = T <: Real || !(T <: AbstractString) && isconcretetype(T) && hasmethod(tryparse, Tuple{Type{T},String}) && hasmethod(isless, Tuple{T,T})
        found = part((; key=String.(names), range=Bool[ranged(nonmissingtype(eltype(cells[name]))) for name in names]); rows, columns)
    else
        view, name = @lock views.lock located(views, address)
        input = getfield(view, name)
        computed = input isa Computed ? (@lock views.lock get(views.computed, input, nothing)) : nothing
        working = input isa Computed && (computed === nothing || computed.working)
        computed === nothing || isempty(computed.failure) || error(computed.failure)
        if !(input isa ViewInput)
            value = @lock views.lock get(views.values, address, missing)
            found = part(value; path, rows, columns, asked...)
        elseif computed !== nothing && computed.ids === nothing
            found = part(computed.value; path, rows, columns, asked...)
        elseif length(path) == 2 && path[2] == "subitems"
            found = subitems(workspace, first(path))
        elseif !isempty(path)
            item = loaded(workspace, address, first(path))
            working |= item === nothing
            found = item === nothing ? part(missing) : part(something(item); path=path[2:end], rows, columns, asked...)
        elseif view isa TreeView
            total, table = lines(workspace, view, split(address, '/')[2], rows; group=get(asked, :group, nothing))
            found = (; kind=:items, table, total)
        else
            ids = items(workspace, input)
            version = @atomic workspace.items.version
            view isa TableView && (ids = sorted(workspace, version, ids, split(address, '/')[2]))
            total, ids = length(ids), listed(ids)
            found = (; kind=:items, table=TablePart(workspace, version, ids, columns), total)
        end
    end
    ## The lines of a tree and the views are named tuples of columns, of which the part asked for
    ## goes in a `TablePart`.
    found.kind in (:items, :views) && !(found.table isa TablePart) &&
        (found = merge(found, (; table=TablePart(found.table, columns === nothing ? collect(Symbol, keys(found.table)) : Symbol.(columns)))))
    return merge(found, (; revision=at, working))
end

# The name of the type `T` that a computation of the pipeline takes, as `types` shows it: the
# `label` of an item type, which DataBrowserRecipes makes the name of a registration, such as
# `trace`; any other type as Julia writes it, without the names of modules. The read of the whole
# source takes the ids of its source items, and shows the types of the sources.
type_name(workspace::Workspace, T::Type)::String = T <: AbstractDataItem ? String(label(T)) :
    replace(T === Vector{String} ? join(unique(string(typeof(opened.source)) for opened in workspace.sources), ", ") : string(T), r"\b(?:[A-Za-z_][A-Za-z0-9_!]*\.)+(?=[A-Za-z_])" => "")

# ## Outputs that hold a selection
#
# A client writes what a person selected in a view to an output of the view, in one of two forms:
#
# - the ids of the items, as a tree or a table does: `["a.csv", "b.csv"]`;
# - for the id of each item, the indices of the part of its data, one for each dimension, as a value
#   view does: `{"a.csv": [[3, 4, 5], ":"]}`. Each index is a list of positions, `":"` for all of
#   them, or a value with the name of its type under `type`, such as
#   `{"type": "Grafico.Within", "x": "V", "from": 0.2, "to": 0.5}`, built as `rebuilt` builds it.
#
# The workspace makes the selection an item, a `Selection` with the id `"<view>/<output>"`. Its
# members are the items, or, for indices, one `SubItem` for each item, with the id
# `"<view>/<output>/<item id>"`. A `Link` to the output gives these members. For the output `selection`
# of the value view `value`:
#
# ```text
#     write!(workspace, "view/value/output/selection", Dict("a.csv" => [[3, 4, 5], ":"]))
#
#     item "value/selection"          Selection, members: ["value/selection/a.csv"]
#     item "value/selection/a.csv"    SubItem of a.csv at ([3, 4, 5], :), which follows a.csv
# ```
#
# The output keeps the value that the client wrote, which `read` gives back, and `databrowser.toml`
# keeps only the id of the selection. When the workspace opens, the catalog gives the selection
# back (see `restore_selections!`), and the workspace writes its value to the output again (see
# `reselected!`). A workspace without a catalog, as with `cache=false`, keeps the value itself in
# `databrowser.toml`, and makes the selection from it again when it opens.

# Whether `value`, written to an output, is a selection: a list of ids, or indices for each id.
selects(value) = value isa AbstractVector && all(x -> x isa AbstractString, value) ||
    value isa AbstractDict && !isempty(value) && all(((x, indices),) -> x isa AbstractString && indices isa AbstractVector, value)

# The id of the selection of the output at `address`, `"<view>/<output>"`.
selection_id(address::AbstractString)::String = let parts = split(address, '/')
    "$(parts[2])/$(parts[4])"
end

# The ids of the members of the selection that `value`, written to the output at `address`, makes.
selected(address::AbstractString, value::AbstractVector)::Vector{String} = convert(Vector{String}, value)
selected(address::AbstractString, value::AbstractDict)::Vector{String} = ["$(selection_id(address))/$x" for x in keys(value)]

# An index as Julia takes it, from what a client writes, and back.
index(x::AbstractString) = x == ":" ? Colon() : error("An index is a list of positions, \":\" or a value with a type, not \"$x\"")
index(x::AbstractVector) = Int[i for i in x]
index(x::AbstractDict) = rebuilt(x)
written(::Colon) = ":"
written(x::AbstractVector{<:Integer}) = collect(Int, x)
written(x) = stored(x)

# Make `value`, written to the output at `address`, the selection item of the output, with its
# subitems, on the bookkeeper; a value that is no selection removes them.
function assign_selection!(workspace::Workspace, address::AbstractString, value)::Nothing
    engine, x = workspace.engine, selection_id(address)
    ## The subitems of the selection before.
    n = engine.ids[x]
    c = n == 0 ? Int32(0) : assigned(engine, n)
    before = c != 0 && haskey(engine.computation, c) ? engine.computation[c].args[2]::Vector{String} : String[]
    members = selects(value) ? selected(address, value) : String[]
    ## Each subitem is made ahead of background work, so that the windows that show its parent
    ## highlight it.
    if value isa AbstractDict
        for (parent, indices) in value
            m = "$x/$parent"
            request!(engine, assign!(workspace, m, Computation(SubItem, m, Latest(parent), Tuple(index.(indices)))), VIEWED_ITEM)
        end
    end
    selects(value) ? assign!(workspace, x, Computation(Selection, x, members)) : c == 0 || unassign!(workspace, x)
    for m in before
        startswith(m, "$x/") && !(m in members) && assigned(engine, engine.ids[m]) != 0 && unassign!(workspace, m)
    end
    return nothing
end

"""
    reselected!(workspace)

Write to each output whose selection the catalog gave back, which `databrowser.toml` keeps by its
id, the value that a client wrote to make it, so that `read` gives that value. An output that
`databrowser.toml` keeps with its value, as a workspace without a catalog keeps it, makes its
selection again. The workspace calls `reselected!` once, when it opens.
"""
function reselected!(workspace::Workspace)::Nothing
    engine, views = workspace.engine, workspace.views
    @lock views.lock for (address, value) in views.values
        startswith(address, "view/") && endswith(dirname(address), "/output") || continue
        selects(value) && (assign_selection!(workspace, address, value); continue)
        value isa AbstractString && value == selection_id(address) || continue
        n = engine.ids[value]
        c = n == 0 ? Int32(0) : assigned(engine, n)
        (c != 0 && haskey(engine.computation, c) && engine.computation[c].f === Selection) || continue
        members = engine.computation[c].args[2]::Vector{String}
        parts = map(members) do m
            found = startswith(m, "$value/") ? get(engine.computation, assigned(engine, engine.ids[m]), nothing) : nothing
            found !== nothing && found.f === SubItem ? found.args[2].id => Any[written(i) for i in found.args[3]] : nothing
        end
        views.values[address] = !isempty(parts) && all(!isnothing, parts) ? Dict{String,Any}(parts) : members
    end
    return nothing
end

"""
    write!(workspace, address, value)

Make `value` the value of the output or the state at `address`, with a new revision. `write!`
returns at once: the subscribers of the address, and of each input with a `Link` to it, are called
afterwards, and the value reaches the file `databrowser.toml` within about a second. A state takes
`value` made into the type of its field, as `StructUtils.make` makes it, with a pair as a list of
its two values: `["label", false]` for `:label => false`.

An output takes `value` as it is. When `value` is a selection, the ids of items or, for the id of
each item, a list of indices, the workspace also makes it an item, a [`Selection`](@ref) with the
id `"<view>/<output>"`, whose members a `Link` to the output gives:

```julia
write!(workspace, "view/table/output/selection", ["a.csv", "b.csv"])
write!(workspace, "view/value/output/selection", Dict("a.csv" => [[3, 4, 5], ":"]))
members(workspace["value/selection"])    # ["value/selection/a.csv"], a part of the data of a.csv
```

For indices, each member is a subitem, `view(workspace["a.csv"], [3, 4, 5], :)` here, which
follows the latest version of its item. An index is a list of positions, `":"` for all of them, or
a value with the name of its type under `type`. A write to an output declared with
`ViewOutput(LiveSelection())` also selects in the workspace the members that the workspace has, as
`select!` does.

    write!(workspace, "selection", ids)

Select the items `ids` that the workspace has, as `select!` does.

    write!(workspace, "layout", value)

Make `value` the value at the address `layout`, where a client keeps which windows it shows, and
where. `value` is any value that JSON can hold: dictionaries, vectors, strings and numbers. The
workspace keeps it as it is, gives it revisions and subscribers as it does for an output, and
[`read`](@ref read(::Workspace, ::AbstractString)) returns it as JSON text.

```julia
write!(workspace, "layout", Dict("split" => "row", "windows" => ["table1", "plot1"]))
```
"""
function write!(workspace::Workspace, address::AbstractString, value)::Nothing
    views = workspace.views
    ## The selection gets its revision from the change of the workspace.
    address == "selection" && return select!(workspace, filter(x -> haskey(workspace, x), convert(Vector{String}, value)))
    ## The view whose state `address` is.
    stated = nothing
    @lock views.lock begin
        if address == "layout"
            views.values[address] = value
        elseif labeled(views, address) !== nothing
            ## The label is part of the table `views`, which so has a new revision too.
            isempty(value) ? delete!(views.values, address) : (views.values[address] = String(value))
            views.revisions["views"] = get(views.revisions, "views", 0) + 1
        else
            view, name = located(views, address)
            T = fieldtype(typeof(view), name)
            T <: ViewInput && error("'$address' is an input, which takes its value from $(getfield(view, name))")
            views.values[address] = T === ViewOutput || value isa T ? value : StructUtils.make(T, value, ViewStyle())
            T === ViewOutput || (stated = view)
            if T === ViewOutput
                ## The indices are checked before the bookkeeper makes the items.
                value isa AbstractDict && selects(value) && foreach(indices -> foreach(index, indices), values(value))
                post!(() -> assign_selection!(workspace, address, value), workspace)
                ## An output that is the selection of the workspace selects the members that the
                ## workspace has.
                getfield(view, name).to isa LiveSelection && selects(value) &&
                    select!(workspace, filter(x -> haskey(workspace, x), selected(address, value)))
            end
        end
        views.revisions[address] = get(views.revisions, address, 0) + 1
        ## The view as a whole changes with each of its values.
        address == "layout" || let whole = "view/" * split(address, '/')[2]
            views.revisions[whole] = get(views.revisions, whole, 0) + 1
        end
        views.unsaved = true
    end
    stated === nothing || stated!(workspace, split(address, '/')[2], stated)
    notify(views.event)
    notify(views.changed)
    return nothing
end

"""
    stated!(workspace, id, view)

Internal. Let the view `view`, which `workspace` holds under `id`, follow its states:
[`visualize!`](@ref) calls it when it adds the view, and [`write!`](@ref) after each write to one of
its states. A view type defines a method when its states start work in the workspace, as a
[`TreeView`](@ref) does; the default does nothing.
"""
stated!(::Workspace, ::AbstractString, ::AbstractView)::Nothing = nothing

# ## Keeping the views in a file
#
# The views live in `databrowser.toml`, the file of the settings of the workspace, in the folder of
# the workspace, next to `tags.txt`. The file has one table for each project, by its name. That
# table keeps the ids of the views in their order, the layout as JSON text, and one table for each view: its
# label, when it has one, the view as it was declared, with the name of its type and of the type of each input, then the value
# written last to each output and each state, and the revision of each address. A value that was
# never written has no key. For a project named `wafers`:
#
# ```toml
# [wafers]
# order = ["table1"]
#
# layout = '{"split":"row","windows":["table1"]}'
#
# [wafers.revisions]
# layout = 1
# views = 1
#
# [wafers.views.table1]
# label = "Wafers"
#
# [wafers.views.table1.view]
# type = "DataBrowserCore.Workspace.TableView"
# scrollTop = 0.0
# rows = {type = "DataBrowserAPI.LiveSelection"}
# selection = {type = "DataBrowserAPI.ViewOutput"}
#
# [wafers.views.table1.output]
# selection = ["w1"]
#
# [wafers.views.table1.state]
# scrollTop = 240.0
#
# [wafers.views.table1.revisions]
# label = 1
# view = 5
# output = {selection = 1}
# state = {scrollTop = 2}
# ```
#
# A workspace reads the file when it opens. `visualize!` and `write!` only mark the views as
# changed, and the task `save!` writes the file afterwards, so a value that changes 60 times a
# second, such as a scroll position, costs one write of the file each second. A workspace also
# writes the file when it closes.
#
# TODO: a value comes back from the file as TOML gives it: a state as the type of its field, and an
# output as lists, tables, strings and numbers. Give each output a type.
# TODO: TOML has no null: an output keeps a list without the `nothing` that it held.

const SETTINGS_FILENAME = "databrowser.toml"

# Held for each write of `databrowser.toml`: a write reads the tables of the other projects in the
# file first, and would lose what another workspace of this process writes meanwhile.
const SETTINGS_LOCK = ReentrantLock()

# The style in which a view takes the values that `databrowser.toml` and the clients give, as
# StructUtils makes them, except for a list of pairs, such as the state `sort` of a tree view. JSON
# and TOML hold it as a list of lists of two values, `[["label", false]]`, which StructUtils would
# otherwise read as a dictionary, without its order.
struct ViewStyle <: StructUtils.StructStyle end
StructUtils.dictlike(::ViewStyle, ::Type{<:AbstractVector{<:Pair}}) = false

# The name of a type or a function with the modules that hold it, such as "DataBrowserAPI.Link",
# which `named` finds again.
qualified(x)::String = join((fullname(parentmodule(x))..., nameof(x)), '.')

# A value as `databrowser.toml` keeps it, made from what `StructUtils.lower` gives: numbers and
# strings as they are, a symbol as its text, a function as its name, a list element by element,
# a pair as a list of its two values, and a dictionary as a table. Any other value is a table of its fields with the name of its type
# under `type`, such as "DataBrowserAPI.Link", so that `rebuilt` finds the type of an input. A
# field, a key or an element that holds `nothing` is left out.
function stored(value)
    ## The type of a computation holds the type of its function, which has no fields: the file
    ## keeps the name of the function, so the function of a `Computed` has a name.
    value isa Computed && return stored((; type=qualified(Computed), var"function"=value.computation.f,
        arguments=collect(Any, value.computation.args), settings=value.computation.settings))
    lowered = StructUtils.lower(value)
    lowered isa Symbol && return String(lowered)
    lowered isa Union{Nothing,Missing,Real,AbstractString} && return lowered
    lowered isa Function && return qualified(lowered)
    lowered isa Pair && return Any[stored(lowered.first), stored(lowered.second)]
    lowered isa Union{AbstractVector,Tuple} && return Any[stored(x) for x in lowered if x !== nothing && x !== missing]
    fields = lowered isa Union{AbstractDict,NamedTuple} ? pairs(lowered) :
        merge(StructUtils.make(Dict{String,Any}, lowered), Dict("type" => qualified(typeof(lowered))))
    return Dict{String,Any}(string(key) => stored(field) for (key, field) in fields if field !== nothing && field !== missing)
end

# The type or the function with the name `name`, such as "DataBrowserAPI.Link", searched in the
# loaded modules. A name that they do not define throws.
# TODO: a view type with parameters is not found.
function named(name::AbstractString)
    path, loaded = Symbol.(split(name, '.')), Base.loaded_modules_array()
    return foldl(getglobal, path[2:end]; init=loaded[findfirst(m -> nameof(m) == path[1], loaded)])
end

# The value that `stored` wrote as `kept`: `StructUtils.make` builds each table that has a `type`
# from its fields, which are rebuilt first.
# TODO: an argument of a computation that is a tuple comes back as a vector.
function rebuilt(kept)
    kept isa AbstractVector && return map(rebuilt, kept)
    kept isa AbstractDict || return kept
    fields = Dict{String,Any}(key => rebuilt(field) for (key, field) in kept if key != "type")
    haskey(kept, "type") || return fields
    T = named(kept["type"])
    T === Computed && return Computed(named(fields["function"]), fields["arguments"]...;
        (Symbol(key) => setting for (key, setting) in fields["settings"])...)
    return StructUtils.make(T, fields, ViewStyle())
end

# The view that `entry` keeps, in the form that `stored(views, x)` gives, with the value of each of
# its states and outputs and of its label, by the end of its address, such as "state/scrollTop" or
# "label"; `nothing` when the type of the view is not defined. The code decides which views can exist, and
# `entry` gives their settings. A setting that cannot be read, such as a field that `entry` lacks, a
# value of another type or an input whose type was renamed, takes the value that the keyword
# constructor of the type gives, with a warning that names `whose`, the view and where it comes
# from. After such a repair, the views are marked as changed, so the workspace writes the file again.
function restored(views::Views, entry::AbstractDict, whose::AbstractString)
    declared = get(entry, "view", Dict{String,Any}())
    T = try
        named(declared["type"])
    catch
        nothing
    end
    T isa DataType && T <: AbstractView && isconcretetype(T) && hasmethod(T, Tuple{}) || return nothing
    defaults = T()
    ## The value of the field `name`, of type `F`, from what `entry` keeps, or `default`.
    function setting(name, F, saved, default)
        try
            value = rebuilt(saved)
            return value isa F ? value : StructUtils.make(F, saved, ViewStyle())
        catch error
            @warn "The setting '$name' of $whose takes its default: it cannot be read" exception = error
            views.unsaved = true
            return default
        end
    end
    names = fieldnames(T)
    for name in setdiff(keys(declared), ["type", String.(names)...])
        @warn "The setting '$name' of $whose is left out: the type $T has no such field"
        views.unsaved = true
    end
    for name in setdiff(String.(names), keys(declared))
        @warn "The setting '$name' of $whose takes its default: it is not given"
        views.unsaved = true
    end
    view = T((haskey(declared, String(name)) ? setting(name, F, declared[String(name)], getfield(defaults, name)) : getfield(defaults, name)
        for (name, F) in zip(names, fieldtypes(T)))...)
    ## Each state takes the type of its field again, and the value of its field when it was never
    ## written.
    values, written = Dict{String,Any}(), get(entry, "state", Dict())
    for (name, F) in zip(names, fieldtypes(T))
        role(F) == "state" || continue
        values["state/$name"] = haskey(written, String(name)) ? setting(name, F, written[String(name)], getfield(view, name)) : getfield(view, name)
    end
    for (name, value) in get(entry, "output", Dict())
        Symbol(name) in names && role(fieldtype(T, Symbol(name))) == "output" && (values["output/$name"] = value)
    end
    haskey(entry, "label") && (values["label"] = entry["label"])
    return view, values
end

# The views of `project` in the `databrowser.toml` of `folder`, with their values and revisions.
# A view whose type is not defined, such as one of a package that is not loaded yet, is not shown:
# the file keeps it as it is until a view with its id replaces it.
function Views(project::AbstractProject, folder::String)
    views = Views(ReentrantLock(), Dict{String,AbstractView}(), String[], Dict{String,Any}(), Dict{String,Int}(),
        Dict{String,Vector{Subscription}}(), Dict{Computed,Any}(), Any[], Pair{String,Any}[], false, nothing => Int32[], Base.Event(true), Base.Event(true), false)
    path = joinpath(folder, SETTINGS_FILENAME)
    table = isfile(path) ? get(TOML.parsefile(path), project_name(project), nothing) : nothing
    table === nothing && return views
    haskey(table, "layout") && (views.values["layout"] = JSON.parse(table["layout"]))
    merge!(views.revisions, get(table, "revisions", Dict{String,Int}()))
    for x in get(table, "order", String[])
        entry = get(get(table, "views", Dict()), x, Dict{String,Any}())
        found = restored(views, entry, "the view '$x' of $path")
        if found === nothing
            @warn "The view '$x' of $path is not shown, and the file keeps it: its type $(repr(get(get(entry, "view", Dict()), "type", nothing))) is not a view type of the loaded code"
            push!(views.lost, x => entry)
            continue
        end
        view, values = found
        for (name, value) in values
            views.values["view/$x/$name"] = value
        end
        for (part, revisions) in get(entry, "revisions", Dict())
            ## The view and its label have one revision; an output and a state have one for each field.
            part in ("view", "label") && (views.revisions[part == "view" ? "view/$x" : "view/$x/label"] = revisions; continue)
            for (name, revision) in revisions
                views.revisions["view/$x/$part/$name"] = revision
            end
        end
        views.views[x] = view
        push!(views.order, x)
    end
    ## `save!` writes the repaired file once the workspace runs.
    views.unsaved && notify(views.changed)
    return views
end

# The view `x` as `databrowser.toml` keeps it: a table with the view as it was declared under
# `view`, its label, the value written last to each output and each state under `output` and
# `state`, and the revision of each address under `revisions`. A value that was never written has
# no key. With `ids`, an output that holds a selection keeps only the id of the selection, which
# the catalog keeps. The caller holds the lock of the views.
function stored(views::Views, x::AbstractString; ids::Bool=false)::Dict{String,Any}
    view = views.views[x]
    entry = Dict{String,Any}("view" => stored(view), "revisions" => Dict{String,Any}())
    haskey(views.values, "view/$x/label") && (entry["label"] = views.values["view/$x/label"])
    haskey(views.revisions, "view/$x") && (entry["revisions"]["view"] = views.revisions["view/$x"])
    haskey(views.revisions, "view/$x/label") && (entry["revisions"]["label"] = views.revisions["view/$x/label"])
    for (name, T) in zip(fieldnames(typeof(view)), fieldtypes(typeof(view)))
        part, address = role(T), "view/$x/$(role(T))/$name"
        haskey(views.revisions, address) && (get!(Dict{String,Any}, entry["revisions"], part)[String(name)] = views.revisions[address])
        haskey(views.values, address) || continue
        value = views.values[address]
        saved = ids && part == "output" && selects(value) ? selection_id(address) : stored(value)
        saved === nothing || saved === missing || (get!(Dict{String,Any}, entry, part)[String(name)] = saved)
    end
    return entry
end

# Write the views of `workspace`, their values and their revisions to `databrowser.toml`, when one
# of them changed since the last write. The tables of the other projects in the file stay.
function save(views::Views, workspace::Workspace)::Nothing
    table = @lock views.lock begin
        views.unsaved || return nothing
        views.unsaved = false
        entries = Dict{String,Any}(views.lost)
        ## An output that holds a selection keeps only the id of the selection, which the catalog keeps.
        for x in views.order
            entries[x] = stored(views, x; ids=workspace.catalog !== nothing)
        end
        table = Dict{String,Any}("order" => [views.order; first.(views.lost)], "views" => entries,
            "revisions" => Dict{String,Any}(address => views.revisions[address] for address in ("views", "layout") if haskey(views.revisions, address)))
        haskey(views.values, "layout") && (table["layout"] = JSON.json(views.values["layout"]))
        table
    end
    path = joinpath(workspace.folder, SETTINGS_FILENAME)
    @lock SETTINGS_LOCK try
        projects = isfile(path) ? TOML.parsefile(path) : Dict{String,Any}()
        projects[project_name(workspace.project)] = table
        ## The text goes to a second file first, so that a write that stops halfway leaves the
        ## earlier file whole.
        open(io -> TOML.print(io, projects; sorted=true), path * ".tmp", "w")
        mv(path * ".tmp", path; force=true)
    catch error
        @error "The views could not be written to $path" exception = (error, catch_backtrace())
    end
    return nothing
end

"""
    save!(views, workspace)

Internal. The task that writes the views of `workspace` to `databrowser.toml`, until the workspace
stops. The workspace starts this task when it opens. The task sleeps until `views.changed` wakes
it, waits one second for the changes that follow, and writes the file once for all of them. A
workspace that stops writes the file itself.
"""
function save!(views::Views, workspace::Workspace)::Nothing
    while true
        wait(views.changed)
        timedwait(() -> (@atomic views.closed), 1; pollint=0.05)
        (@atomic views.closed) && return nothing
        save(views, workspace)
    end
end
