# A workspace holds *views*: declarations of what a client can show, such as a table of the selected
# items. A view is a struct whose fields are its inputs, its outputs and its state (see
# `AbstractView`), and `visualize!` adds it to the workspace under an id. The workspace holds a view
# whether or not a client shows it.
#
# Each input, output and state of a view is a value with an *address*, a string that names it, and a
# *revision*, a number that increases each time the value changes. The list of the views has the
# address `views`. For a `TableView` added under the id `table1`:
#
# ```text
#     address                         value                                   new revision
#     views                           one row for each view                   visualize!
#     view/table1/input/rows          the selected items, one row for each    select!, tags, new results
#     view/table1/output/selection    what the view wrote last                write!
#     view/table1/state/scrollTop     what the view wrote last                write!
# ```
#
# A client reads and writes these values with three functions. `subscribe` calls a function each
# time the value at an address has a new revision, `scan` reads a part of the value, such as the
# rows of a table that fit on the screen, and `write!` gives an output or a state a new value. A
# `Link` makes an input of one view take the value of an output of another view, so a `write!` to
# that output also gives the input a new revision.
#
# One task of the workspace, `tell!`, calls the functions given to `subscribe`. It sleeps until a
# value may have changed: `select!`, `tag!` and `sort!` wake it when they publish the shared state,
# the publishing task `keep!` ([`Items.jl`](Items.md)) wakes it when it publishes a version of the
# table `items`, which also follows a change of the project's code, and `write!` and `visualize!`
# wake it too.
#
# ```text
#     select!, tag!, sort! ──┐
#     keep! publishes ───────┼─ wake ─▶ tell! ── the revision of each subscribed address ──▶ f(revision)
#     write!, visualize! ────┘
# ```

"""
    TableView(; rows=LiveSelection(), scrollTop=0.0)

A view of kind `:table`: a table with one row for each item of its input `rows`. Its output
`selection` holds the ids of the items that a person selects in the table, and its state
`scrollTop` holds how far the table is scrolled, in pixels.
"""
struct TableView <: AbstractView
    rows::ViewInput
    selection::ViewOutput
    scrollTop::Float64
end
TableView(; rows::ViewInput=LiveSelection(), scrollTop::Real=0.0) = TableView(rows, ViewOutput(), scrollTop)
DataBrowserAPI.kind(::Type{TableView}) = :table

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

"""
    visualize!(workspace, view; id) -> String

Add `view` to `workspace` under `id`, and return the id. The id names the view in the addresses of
its values, such as `view/<id>/input/rows`, and cannot hold a `/`. Without `id`, the view gets its
kind and a number, such as `table1`.

The workspace holds the view from then on, whether or not a client shows it. Adding a view gives
the address `views` a new revision.
"""
function visualize!(workspace::Workspace, view::AbstractView;
    id::AbstractString=string(kind(view), length(workspace.views.order) + 1))::String
    views = workspace.views
    occursin('/', id) && error("The id of a view cannot hold a '/': '$id'")
    @lock views.lock begin
        haskey(views.views, id) && error("The workspace already has a view with the id '$id'")
        views.views[id] = view
        push!(views.order, id)
        ## Each state starts with the value of its field.
        for name in fieldnames(typeof(view))
            role(fieldtype(typeof(view), name)) == "state" && (views.values["view/$id/state/$name"] = getfield(view, name))
        end
        views.revisions["views"] = get(views.revisions, "views", 0) + 1
    end
    notify(views.event)
    return id
end

"""
    items(workspace, input::ViewInput) -> Vector{String}

The ids of the items that `input` gives: the selection of the workspace, the ids of a `FixedItems`,
or the ids written to the output that a `Link` names.
"""
items(workspace::Workspace, ::LiveSelection)::Vector{String} = (@atomic workspace.shared).selection
items(::Workspace, input::FixedItems)::Vector{String} = input.ids
function items(workspace::Workspace, input::Link)::Vector{String}
    views = workspace.views
    value = @lock views.lock get(views.values, "view/$(input.view)/output/$(input.output)", nothing)
    return value === nothing ? String[] : convert(Vector{String}, value)
end

"""
    revision(workspace, address) -> Int

The revision of the value at `address`: a number that increases each time the value changes.

- `views` counts the views added.
- An output or a state counts its writes.
- An input follows the generation of the table `items` and of the shared state, and for a `Link`
  also the writes of the output that it names.
"""
function revision(workspace::Workspace, address::AbstractString)::Int
    views = workspace.views
    @lock views.lock begin
        address == "views" && return get(views.revisions, "views", 0)
        view, name = located(views, address)
        input = getfield(view, name)
        input isa ViewInput || return get(views.revisions, address, 0)
        ## TODO(scale): an input gets a new revision at each version of the table `items`, also when
        ## no item of the input changed.
        written = input isa Link ? get(views.revisions, "view/$(input.view)/output/$(input.output)", 0) : 0
        return written + max((@atomic workspace.items.version).generation, (@atomic workspace.shared).generation)
    end
end

"""
    subscribe(f, workspace, address) -> Subscription

Call `f(revision)` with the revision of the value at `address`: once at the start, and again each
time the value has a new revision. `close` on the returned subscription ends the calls.

`f` gets the latest revision only. While a call of `f` runs, the workspace calls it no second time:
when the call returns, and the value changed in the meantime, one call follows with the latest
revision, however many times the value changed. `f` reads the value with [`scan`](@ref).

```julia
subscription = subscribe(workspace, "view/table1/input/rows") do revision
    rows = scan(workspace, "view/table1/input/rows"; rows=1:30)
    # draw rows.table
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
    tell!(views, workspace)

Internal. The task that calls the functions given to [`subscribe`](@ref), until the workspace
stops. The workspace starts this task when it opens. The task sleeps until `views.event` wakes it,
then reads the revision of each subscribed address, and calls each function that did not get that
revision yet, unless a call of the function still runs. Each call runs in its own task, which wakes
this task when it ends, so that a slow function delays no other and gets the latest revision next.

One pass takes the time of the number of subscriptions, whatever the number of items.
"""
function tell!(views::Views, workspace::Workspace)::Nothing
    while true
        wait(views.event)
        (@atomic views.closed) && return nothing
        @lock views.lock begin
            for (address, subscriptions) in views.subscriptions
                filter!(subscription -> !(@atomic subscription.closed), subscriptions)
                isempty(subscriptions) && continue
                latest = revision(workspace, address)
                for subscription in subscriptions
                    (subscription.running || subscription.sent >= latest) && continue
                    subscription.sent, subscription.running = latest, true
                    Threads.@spawn try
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

"""
    scan(workspace, address; rows, columns) -> (; table, total, revision)

Read a part of the value at `address` as a table: `table` holds the rows `rows`, a range such as
`1:30`, and the columns `columns`, a list of names; `total` is the number of rows of the whole
value; and `revision` is the revision that the table shows, or an earlier one. Without `rows` or
`columns`, `table` holds every row or every column. `table` is a named tuple with one vector for
each column, which is a Tables.jl table.

- An input gives one row for each of its items, with the columns of a [`Selection`](@ref): `id`,
  `label`, `groups`, `tags` and one column for each metadata key of the workspace. `scan` never
  waits for an item: an item that is not computed yet shows the label and metadata of its latest
  version that has a result, and an id that the workspace does not have shows empty cells.
- An output or a state gives one row and one column `value`, which holds its value, or `missing`
  for an output that was never written.
- `views` gives one row for each view, in the order in which they were added: its `id`, its `kind`,
  and `inputs`, `outputs` and `state`, each a dictionary from the name of a field to its address.

`scan` takes the time of the rows that it returns, whatever the number of items.
"""
function scan(workspace::Workspace, address::AbstractString; rows=nothing, columns=nothing)
    views = workspace.views
    ## The revision is read before the value: when the value changes in between, its subscribers get
    ## a later revision and scan again.
    at = revision(workspace, address)
    part(values) = rows === nothing ? values : values[intersect(rows, eachindex(values))]
    if address == "views"
        declared = @lock views.lock [x => views.views[x] for x in views.order]
        total, declared = length(declared), part(declared)
        addresses(x, view, asked) = Dict(String(name) => "view/$x/$asked/$name"
            for (name, T) in zip(fieldnames(typeof(view)), fieldtypes(typeof(view))) if role(T) == asked)
        table = (id=String[x for (x, _) in declared], kind=String[String(kind(view)) for (_, view) in declared],
            inputs=[addresses(x, view, "input") for (x, view) in declared],
            outputs=[addresses(x, view, "output") for (x, view) in declared],
            state=[addresses(x, view, "state") for (x, view) in declared])
    else
        view, name = @lock views.lock located(views, address)
        if view isa TreeView && getfield(view, name) isa ViewInput
            total, table = lines(workspace, view, split(address, '/')[2], rows)
        elseif getfield(view, name) isa ViewInput
            ids = items(workspace, getfield(view, name))
            total, ids = length(ids), part(ids)
            version = @atomic workspace.items.version
            found = Selection(workspace, version, (@atomic workspace.shared), Int32[number(version, x) for x in ids]; every=true)
            ## An id that the workspace does not have keeps its row, with the default cells.
            table = merge(Tables.columns(found), (; id=ids))
        else
            value = @lock views.lock get(views.values, address, missing)
            total, table = 1, (; value=part([value]))
        end
    end
    columns === nothing || (table = NamedTuple{Tuple(Symbol.(columns))}(table))
    return (; table, total, revision=at)
end

"""
    write!(workspace, address, value)

Make `value` the value of the output or the state at `address`, with a new revision. `write!`
returns at once: the subscribers of the address, and of each input with a `Link` to it, are called
afterwards. A state takes `value` converted to the type of its field.

TODO: the views and their values live in memory only; keep them in the workspace file, so that a
workspace restarts as it was.
"""
function write!(workspace::Workspace, address::AbstractString, value)::Nothing
    views = workspace.views
    @lock views.lock begin
        view, name = located(views, address)
        T = fieldtype(typeof(view), name)
        T <: ViewInput && error("'$address' is an input, which takes its value from $(getfield(view, name))")
        views.values[address] = T === ViewOutput ? value : convert(T, value)
        views.revisions[address] = get(views.revisions, address, 0) + 1
        written!(workspace, view, name, value)
    end
    notify(views.event)
    return nothing
end
