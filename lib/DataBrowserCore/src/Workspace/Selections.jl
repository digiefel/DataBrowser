# # The selection of a view
#
# Every view has a selection. What the user picks is the state `views/<view id>/state/selection`, and the items or the parts of their data that belong to it are
# `views/<view id>/output/selection`, which other views follow:
#
# ```text
#     the user picks something in the view
#         └─▶ views/<view id>/state/selection
#                 ├── ids of items, or parts of their data ─────────────────────────────┬─▶ views/<view id>/output/selection ──▶ each input that follows it
#                 └── anything else, such as a bar ── selection(<input>…, view, bar) ───┘
# ```
#
# The members of `output/selection` are in an item, a `Selection`, whose id is that address. A view that shares the selection of another view uses the item of that view.
# A client writes ids and parts as JSON holds them:
#
# - the ids of items, `["<item id>", "<item id>"]`;
# - the indices of the part of the data of each item, one for each dimension, by the id of the item: `{"<item id>": [[3, 4, 5], ":"]}`. Each index is
#   a list of positions, `":"` for all of them, or a value with the name of its type under `type`,
#   such as `{"type": "Grafico.Within", "x": "V", "from": 0.2, "to": 0.5}`, built as `rebuilt`
#   builds it. The members of the selection are then one `SubItem` for each item:
#
# ```text
#     workspace["views/<view id>/state/selection"] = Dict("<item id>" => [[3, 4, 5], ":"])
#
#     item "views/<view id>/output/selection"              Selection, members: ["views/<view id>/output/selection/<item id>"]
#     item "views/<view id>/output/selection/<item id>"    SubItem of the item at ([3, 4, 5], :), which follows the item
# ```
#
# The bookkeeper assigns these items, and a read of the state makes the written form from them. `catalog.lmdb` keeps them, as it keeps every item that a script assigns. When
# the workspace has no such file, it saves the written form in `databrowser.toml` instead, and
# makes the items from it when it opens (see `restore_outputs!`). A pick that is something else is always in `databrowser.toml`.

# The id of the selection of the view `x`: that of the selection that the view shares, or else the address of its own.
own_selection(x::AbstractString)::String = "views/$x/output/selection"
selection_id(view::PlacedView, x::AbstractString)::String = isempty(view.selection) ? own_selection(x) : view.selection
# The same for the view whose selection is at `address`, or `nothing` for another address. The caller holds the lock of the views.
function selection_id(views::Views, address::AbstractString)::Union{Nothing,String}
    at = view_address(address)
    view = at === nothing || at.part === :input || at.name !== :selection ? nothing : get(views.views, at.view, nothing)
    return view === nothing ? nothing : selection_id(view, at.view)
end
# The address of the state that holds what the user picked for the selection with the id `x`.
state_address(x::AbstractString)::String = "views/$(view_address(x).view)/state/selection"

# Whether the user picks items of the whole workspace in `x`, as in a tree. A client then links other views to the selection.
lists_items(x::PlacedView)::Bool = all(is_optional ∘ last, view_inputs(typeof(x.view))) && any(T -> T === Workspace, last.(parameters(output, typeof(x.view))))

# The view of the input at `at` with `value` as that input, an address or a list of addresses. The caller holds the lock of the views.
function with_input(views::Views, at::ViewAddress, value)::AbstractView
    view, _ = located(views, string(at))
    ## `nothing` is what the input follows at first.
    given = value === nothing ? unset(Dict(view_inputs(typeof(view.view)))[at.name]) : taken_input(value)
    return with_inputs(view, [name => name === at.name ? given : before for (name, before) in view.inputs])
end
with_inputs(view::PlacedView, inputs) = PlacedView(view; inputs=Pair{Symbol,Union{Nothing,ViewInput}}[inputs...])
# The input that a client or a script gives as `value`.
taken_input(value::ViewInput)::ViewInput = value
taken_input(value::Address)::ViewInput = ViewInput(value)
# Only a code view takes functions, which `check_input` refuses for any other view.
address_of(f::Function)::String = (name = stored_code(f); name === nothing ? throw(ArgumentError("A function without a name cannot be an input")) : name)
address_of(address) = address
taken_input(f::Function)::ViewInput = ViewInput(address_of(f))
function taken_input(value)::ViewInput
    value isa AbstractVector && (value = map(address_of, value))
    value isa AbstractString || value isa AbstractVector && all(x -> x isa AbstractString, value) ||
        throw(ArgumentError("An input takes an address, or a list of addresses"))
    return ViewInput(value)
end

# Refuse an input with an address that no view can follow. The caller holds the lock of the views.
function check_input(views::Views, input::ViewInput; shows_code::Bool=false)::Nothing
    for address in input.addresses
        ## A code view shows several files, functions and codes of views at once.
        shows_code && (is_function_name(address) ? named_functions(address) !== nothing : viewed(views, address, :code) !== nothing || file_address(address) !== nothing) && continue
        followed_item(views, address) === nothing || continue
        length(input.addresses) == 1 || throw(ArgumentError("'$address' is not the address of an item or of a selection, and a list takes only these"))
        base, rest = split_address(address)
        file_address(base) === nothing || isempty(rest) && continue
        ## An input holds addresses, which a view follows itself, so no input follows another one.
        at = view_address(base)
        whole = viewed(views, base, :output) !== nothing || viewed(views, base, :code) !== nothing
        view = at === nothing || at.part !== :state ? nothing : get(views.views, at.view, nothing)
        is_item_address(base) || whole || view !== nothing && any(field -> field_address(at.view, field) == base, view_fields(view)) ||
            throw(ArgumentError("'$address' is not the address of an item, of a value of a view, or of a file"))
    end
    return nothing
end

# Refuse the view `view`, which is to have the id `x`, when it follows the output of a view that
# follows its own, directly or through other views: the output of each would wait for the other. The
# caller holds the lock of the views.
function refuse_cycle(views::Views, x::String, view::PlacedView)::Nothing
    seen, next = Set{String}(), followed_outputs(views, x, view)
    while !isempty(next)
        other = pop!(next)
        other == x && throw(ArgumentError("The view '$x' cannot follow the output of a view that follows its own"))
        other in seen && continue
        push!(seen, other)
        found = get(views.views, other, nothing)
        found === nothing || append!(next, followed_outputs(views, other, found))
    end
    return nothing
end
# The ids of the views whose outputs the inputs and the states of `view`, the view `x`, follow, or whose code, which changes with the output.
followed_outputs(views::Views, x::String, view::PlacedView)::Vector{String} =
    String[found for found in map(output_of, followed_addresses(views, x, view)) if found !== nothing]
# The addresses that the inputs and the states of `view`, the view `x`, follow.
followed_addresses(views::Views, x::String, view::PlacedView)::Vector{String} =
    String[(address for (_, given) in view.inputs if given !== nothing for address in given.addresses)...,
        (views.follows[address] for field in view_fields(view) for address in (field_address(x, field),) if haskey(views.follows, address))...]
function output_of(address::String)::Union{Nothing,String}
    at = view_address(first(split_address(address)))
    return at !== nothing && at.part in (:output, :code) && at.name === Symbol("") ? at.view : nothing
end

# A view of the view type that `viewtypes` lists as `type`, with its defaults: a `ClientView` of a type
# that a client described, or else the view that the keyword constructor of the Julia type makes.
function default_view(workspace::Workspace, type::AbstractString)::PlacedView
    described = julia_type(type) === nothing ? @lock(workspace.view_table.lock, get(workspace.view_table.described, type, nothing)) : nothing
    return PlacedView(described === nothing ? named(type)() : described)
end

# `view`, which has its defaults, for a client that adds it beside views that use the selection with the id `x`. Its inputs follow the
# selection. A view that lists the items of the workspace shares it instead.
linked(::Workspace, view::PlacedView, ::Nothing) = view
function linked(workspace::Workspace, view::PlacedView, x::AbstractString)
    lists_items(view) || return with_inputs(view, [name => ViewInput(x) for (name, _) in view.inputs])
    return holds_parts(selection(workspace, x)) ? view : PlacedView(view; selection=String(x))
end

# The ids of the selections that the views use, as their own or a shared one, or as an input.
function used_selections(views::Views)::Set{String}
    used = Set{String}()
    for (x, view) in views.views
        push!(used, selection_id(view, x))
        for field in view_fields(view)
            field.value isa ViewInput && union!(used, (x for x in (followed_item(views, address) for address in field.value.addresses) if x !== nothing))
        end
    end
    return used
end

# What the user picked in the view `x`, in the form that a client writes: ids, parts by the ids of their items, or anything else that the view has a method of `selection` for.
# TODO: of two parts of one item, which only a script can select, the value holds one.
function picked_value(workspace::Workspace, x::AbstractString)
    found = selection(workspace, own_selection(x))
    found === nothing && return nothing
    @lock workspace.view_table.lock begin
        address = state_address(found.id)
        haskey(workspace.view_table.values, address) && return copy_state(workspace.view_table.values[address])
    end
    return written_selection(workspace, x)
end
# The items or the parts that are selected in the view `x`, in that form.
function written_selection(workspace::Workspace, x::AbstractString)
    found = selection(workspace, own_selection(x))
    holds_parts(found) || return found.members
    assigned, parts = (@atomic workspace.catalog.assigned), Dict{String,Any}()
    for x in found.members
        sub = get(assigned, x, nothing)
        sub !== nothing && sub.f === SubItem && (parts[sub.args[2].id] = Any[written(i) for i in sub.args[3]])
    end
    return parts
end
# Whether the members of `found` are parts of items, which the workspace made for the selection.
holds_parts(found::Selection)::Bool = !isempty(found.members) && startswith(first(found.members), "$(found.id)/")
holds_parts(::Nothing)::Bool = false

# The selection with the id `x`, or that of the view whose selection has the address `x`, with its members; or `nothing` when `x` is
# neither. The members stay the same vector until they change, which `tell!` and the orders of the tables count on,
# so only a copy leaves the workspace.
function selection(workspace::Workspace, x::AbstractString)::Union{Nothing,Selection}
    found = @lock workspace.view_table.lock selection_id(workspace.view_table, x)
    made = get((@atomic workspace.catalog.assigned), something(found, x), nothing)
    members = made !== nothing && made.f === Selection ? made.args[2] : nothing
    return found === nothing && members === nothing ? nothing : Selection(something(found, x), something(members, NO_IDS))
end

# An index as Julia takes it, from what a client writes, and back.
index(x::AbstractString) = x == ":" ? Colon() : error("An index is a list of positions, \":\" or a value with a type, not \"$x\"")
index(x::AbstractVector) = Int[i for i in x]
index(x::AbstractDict) = rebuilt(x)
written(::Colon) = ":"
written(x::AbstractVector{<:Integer}) = collect(Int, x)
written(x) = stored(x)

# The members that `value` gives the selection with the id `x`, each with the computation that makes it, or `nothing` for an item of the workspace: a selection, ids, items,
# parts that `view(item, indices...)` gives, or what a client writes.
picked(::Workspace, ::String, ::Nothing) = Pair{String,Nothing}[]
picked(workspace::Workspace, x::String, value::Selection) = picked(workspace, x, value.members)
picked(::Workspace, ::String, value::AbstractVector) = Pair{String,Nothing}[String(id) => nothing for id in convert(Vector{String}, value)]
picked(::Workspace, x::String, value::AbstractDict) = Pair{String,Computation}[part_of(x, String(parent), Tuple(index.(indices))) for (parent, indices) in value]
function picked(workspace::Workspace, x::String, value::AbstractVector{<:AbstractDataItem})
    found = Pair{String,Union{Nothing,Computation}}[picked_member(workspace, x, item) for item in value]
    return allunique(first.(found)) ? found : error("A view selects one part of each item")
end
picked_member(::Workspace, x::String, part::SubItem) = part_of(x, parent(part), part.indices)
# An item that a view made itself, such as a table of the points in a plot, is copied under the id of the selection.
picked_member(workspace::Workspace, x::String, item::AbstractDataItem) =
    haskey(workspace.items, id(item)) ? id(item) => nothing : "$x/$(id(item))" => Computation(copy_item, "$x/$(id(item))", item)
part_of(x::String, parent::AbstractString, indices::Tuple) = "$x/$parent" => Computation(SubItem, "$x/$parent", Latest(String(parent)), indices)

# Make `members`, as `picked` gives them, the members of the selection with the id `x`. The subitems that an earlier call made for the selection leave with it. The
# bookkeeper runs this function.
function assign_selection!(workspace::Workspace, x::String, members::AbstractVector{<:Pair})::Nothing
    ids = String[first(member) for member in members]
    ## An empty selection becomes an item only once something was selected.
    isempty(ids) && !haskey((@atomic workspace.catalog.assigned), x) && return nothing
    before = filter(startswith("$x/"), item_ids(workspace, x))
    ## Each part is made ahead of background work, so that the windows that show its parent highlight it.
    for (member, value) in members
        value === nothing || request!(workspace.catalog, assign!(workspace, member, value), INTERACTIVE)
    end
    assign!(workspace, x, Computation(Selection, x, ids))
    foreach(sub -> unassign!(workspace, sub), setdiff(before, ids))
    reselected!(workspace, x)
    return nothing
end

# Remove the assigned item `x`, and the subitems that `assign_selection!` made for it. The
# bookkeeper runs it.
function unassign_selection!(workspace::Workspace, x::String)::Nothing
    subs = filter(startswith("$x/"), item_ids(workspace, x))
    unassign!(workspace, x)
    foreach(sub -> unassign!(workspace, sub), subs)
    reselected!(workspace, x)
    return nothing
end

# Give a new revision to the selection of each view whose selection has the id `x`, or holds the subitem `x`, and
# to the view. The bookkeeper runs it after each change of an assigned item.
function reselected!(workspace::Workspace, x::AbstractString)::Nothing
    views = workspace.view_table
    @lock views.lock for (id, view) in views.views
        found = selection_id(view, id)
        found == x || startswith(x, "$found/") && x in selection(workspace, found).members || continue
        for address in (own_selection(id), "views/$id/state/selection", "views/$id")
            raise!(views, address)
        end
        views.unsaved = true
    end
    notify(views.event)
    notify(views.changed)
    return nothing
end

# Remove each selection that a removed view had, with what the user picked, once no view uses it. The bookkeeper runs it. A
# view whose type is not defined keeps its selections, as the view stays in `databrowser.toml`.
function release_selections!(workspace::Workspace)::Nothing
    views = workspace.view_table
    used, lost = @lock views.lock begin
        used = used_selections(views)
        ## TODO: `databrowser.toml` has no place for what the user picked in a removed view, so after the workspace opens again only the items stay.
        filter!(views.values) do (address, _)
            at = view_address(address)
            at === nothing || at.part !== :state || at.name !== :selection || haskey(views.views, at.view) || own_selection(at.view) in used
        end
        used, first.(views.lost)
    end
    for (x, value) in (@atomic workspace.catalog.assigned)
        value.f === Selection && !(x in used) || continue
        at = view_address(x)
        at === nothing || at.view in lost || unassign_selection!(workspace, x)
    end
    return nothing
end

"""
    restore_outputs!(workspace)

Make the selections saved in `databrowser.toml`, as a workspace without `catalog.lmdb` keeps them. The
workspace calls `restore_outputs!` once, when it opens. A selection that cannot be made is dropped
with a warning.
"""
function restore_outputs!(workspace::Workspace)::Nothing
    views = workspace.view_table
    for (x, view) in views.views
        address = "views/$x/state/selection"
        haskey(views.values, address) || continue
        try
            if is_pick(view, views.values[address])
                ## `catalog.lmdb` has the items that belong to it. Without them, the task `tell!` finds them.
                haskey((@atomic workspace.catalog.assigned), own_selection(x)) && (views.picked_at[x] = output_revision(views, x))
            else
                assign_selection!(workspace, own_selection(x), picked(workspace, own_selection(x), pop!(views.values, address)))
            end
        catch error
            @warn "The selection of the view '$x' cannot be made: it is dropped" exception = error
        end
    end
    return nothing
end

"""
    selection(view::ViewHandle) -> Selection

What is selected in `view`, as a [`Selection`](@ref), whose `members` are the ids of the selected
items, or of the selected parts of their data. `workspace.items[members(selection(view))]` gives these
items:

```julia
workspace.items[members(selection(workspace.views["<view id>"]))]
```
"""
function selection(view::ViewHandle)::Selection
    (; workspace, id) = view
    ## The workspace makes the saved selections while it opens.
    published(workspace)
    found = selection(workspace, own_selection(id))
    return found === nothing ? error("The workspace has no view with the id '$id'") : copy(found)
end

# ## What the user picks

# The type of what the user picks in `view`, as the method of `selection` for the view takes it after the view, or `Union{}` if there is none.
function pick_type(view::PlacedView)::Type
    types = Type[Base.rewrap_unionall(last(Base.unwrap_unionall(method.sig).parameters), method.sig) for method in view_methods(selection, typeof(view.view))]
    ## A method that takes the view alone gives the value that a widget in the code holds.
    at = findfirst(T -> !(T <: AbstractView), types)
    return at === nothing ? Union{} : types[at]
end
# Whether `value`, given to the selection of `view`, is something that only the method of `selection` for the view turns into items. Ids of items are none, unless the method takes texts.
is_pick(view::PlacedView, value)::Bool = pick_type(view) !== Union{} && !(value isa Union{Nothing,Selection,AbstractVector{<:AbstractDataItem}}) &&
    !(value isa Union{AbstractVector,AbstractDict} && isempty(value)) &&
    !(value isa AbstractVector && all(x -> x isa AbstractString, value) && !(Vector{String} <: pick_type(view)))

# Give the view `x` the selection `value`: the address of the selection of another view to share, the address of any other value to follow, or what the user picked.
function pick!(workspace::Workspace, x::String, value::Address)::Nothing
    views, own = workspace.view_table, own_selection(x)
    kept = picked_value(workspace, x)
    found = @lock views.lock selection_id(views, one_form(value.text))
    ## An address without a value throws here, before anything changes.
    found === nothing && followed_state(workspace, one_form(value.text))
    shares = @lock views.lock begin
        view = views.views[x]
        delete!(views.follows, "views/$x/state/selection")
        shares = found !== nothing && value.text != "views/$x/state/selection" && found != own
        place_view!(workspace, x, PlacedView(view; selection=shares ? found : ""))
        foreach(address -> raise!(views, address), (own, "views/$x/state/selection"))
        shares
    end
    ## A selection of its own starts with what the view shows.
    shares || pick!(workspace, x, kept)
    found === nothing && follow!(workspace, "views/$x/state/selection", value)
    post!(() -> release_selections!(workspace), workspace)
    notify(views.event)
    notify(views.changed)
    return nothing
end
function pick!(workspace::Workspace, x::String, value)::Nothing
    views = workspace.view_table
    view, revision = @lock views.lock (haskey(views.views, x) || error("The workspace has no view '$x'"); (current_view(views, x), output_revision(views, x)))
    found = selection_id(view, x)
    pick = is_pick(view, value)
    ## A copy of its own, so that a later change of `value` by its script changes nothing here, and a plot can tell a new pick from an equal one before it.
    pick && (value = copy_state(taken_state(pick_type(view), value)))
    ## The windows of a plot find what is in the rectangle themselves, in the figure that they show.
    members = pick && draws_itself(workspace, x) ? nothing : picked(workspace, found, pick ? items_picked(workspace, x, view, value) : value)
    ## A new revision comes once the state reads as the new value: ids and parts are read from the items of the selection.
    announce() = for (other, view) in views.views
        selection_id(view, other) == found && foreach(address -> raise!(views, address), ("views/$other/state/selection", "views/$other"))
    end
    address = state_address(found)
    replaces = @lock views.lock begin
        replaces = !pick && haskey(views.values, address)
        pick ? (views.values[address] = value) : delete!(views.values, address)
        views.picked_at[x] = revision
        pick && announce()
        views.unsaved = true
        replaces
    end
    members === nothing || onbookkeeper(() -> assign_selection!(workspace, found, members), workspace)
    replaces && @lock views.lock announce()
    notify(views.event)
    notify(views.changed)
    return nothing
end
# The items or the parts that belong to `value`, which the user picked in `view`, the view `x`.
function items_picked(workspace::Workspace, x::String, view::PlacedView, value)
    run() = Base.invokelatest(selection, arguments(selection, workspace, view)..., view.view, taken_state(pick_type(view), value))
    return with(run, READ_VIEW => x, RUN_IN => workspace)
end
# Give the selection of the view `x` the items `value`, for what the user picked before, as the windows of a plot find them.
select!(workspace::Workspace, x::String, value)::Nothing = onbookkeeper(workspace) do
    views = workspace.view_table
    found = @lock views.lock (views.picked_at[x] = output_revision(views, x); selection_id(views.views[x], x))
    assign_selection!(workspace, found, picked(workspace, found, value))
end

# Find the items that belong to what the user picked again, for each view whose output has another revision than when they were found. When the view
# that a shared selection belongs to is gone, the first of the views that share it does this. The caller holds the lock of the views.
function pick_again!(views::Views, workspace::Workspace)::Nothing
    done = Set{String}()
    for x in views.order
        view = views.views[x]
        shared = selection_id(view, x)
        shared == own_selection(x) || !haskey(views.views, view_address(shared).view) && !(shared in done) || continue
        push!(done, shared)
        address = state_address(shared)
        value, revision = get(views.values, address, nothing), output_revision(views, x)
        (value === nothing || get(views.picked_at, x, -1) == revision || haskey(views.hosts, x) || !is_pick(view, value)) && continue
        views.picked_at[x] = revision
        @atomic views.tasks += 1
        Threads.@spawn try
            view = current_view(workspace, x)
            found = picked(workspace, shared, items_picked(workspace, x, view, value))
            onbookkeeper(workspace) do
                ## Meanwhile, the user can have picked something else, or a later output can have started a search of its own.
                same = @lock views.lock isequal(get(views.values, address, nothing), value) && get(views.picked_at, x, revision) == revision
                same && assign_selection!(workspace, shared, found)
                nothing
            end
        catch error
            @error "Failed to select in the view '$x' again" exception = (error, catch_backtrace())
        finally
            done_task!(views)
        end
    end
    return nothing
end
