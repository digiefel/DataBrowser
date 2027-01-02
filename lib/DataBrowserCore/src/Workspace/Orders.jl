# Each view that lists items of the workspace, such as a `TreeView` or a `MetadataTable`, keeps the
# *order* of its items: one list of keys for its first level, and one for each expanded group of a
# tree. DuckDB sorts them once, by the SQL `ORDER BY` of the view, and each read takes its page from
# the lists. When items change, they alone move to their new places. `catalog.lmdb` keeps the order,
# so that a view shows its first page after a reopen without sorting:
#
# ```text
#     sort = "label"      an item changes its label     the next session
#     ──────────────      ─────────────────────────     ────────────────
#     DuckDB sorts   ──▶  the item leaves its place ──▶ reads the blocks
#     every item          and joins its new block       of its first page
# ```
#
# A list is cut in *blocks* of about `ORDER_BLOCK` keys, each an entry of the database
# `order_blocks`, so that a change writes only the blocks that it touches, and a page reads only
# those that hold it. The database `orders` holds, for each view, the number and the length of each
# block of its lists.
#
# To place an item, DuckDB first sorts it among the first items of the blocks, which tells its block,
# and then among the items of that block. So any `ORDER BY` works, and Julia never compares two items.
#
# An order has the generation of `catalog.duckdb` that it follows, the number of its last transaction
# then. The table `recent` there has the items that each later transaction wrote, so a read, also the first
# one of a session, finds the items to move, whichever way the last session ended (see
# `item_table`).

const ORDER_BLOCK = 1024

# The keys of `block`, each negative when the item passes the filters of the view. `file` is the
# catalog that holds the blocks that left memory, or `nothing` without one, as in the functions below.
block_keys(file, order::ViewOrder, block::OrderBlock)::Vector{Int32} = @something block.keys transaction(
    txn -> LMDB.get(txn, file.order_blocks, block_key(order, block.number), Vector{Int32}), file.env; flags=LMDB.MDB_RDONLY)
block_key(order::ViewOrder, number::Int32)::UInt64 = UInt64(order.number) << 32 | UInt64(number)

list_length(blocks::Vector{OrderBlock})::Int = sum(block -> block.count, blocks; init=0)

# The keys at the positions `span` of the list `at` of `order`.
function list_keys(file, order::ViewOrder, at::ListKey, span::AbstractUnitRange)::Vector{Int32}
    found, start = Int32[], 0
    for block in get(order.lists, at, ())
        start >= last(span) && break
        within = max(first(span) - start, 1):min(last(span) - start, block.count)
        isempty(within) || append!(found, view(block_keys(file, order, block), within))
        start += block.count
    end
    return found
end

# The ids of the items with the keys `found` in the list `at` of `order`. The keys of the first level
# of a view that has other items than those of the workspace are positions in these items.
list_ids(workspace::Workspace, order::ViewOrder, at::ListKey, found::Vector{Int32})::Vector{String} =
    order.request.given !== nothing && at[1] === missing ? order.request.given[abs.(found)] :
    (ids = (@atomic workspace.item_table.version).columns.id; String[ids[IdKey(abs(n))] for n in found])

# The catalog that holds the saved orders, or `nothing`.
orders_file(workspace::Workspace)::Union{Nothing,CatalogFile} = @lock workspace.orders workspace.orders[].file

new_block!(order::ViewOrder, found::Vector{Int32})::OrderBlock = OrderBlock(order.next += Int32(1), found)

# Forget the blocks of `blocks`, which the next save deletes from `catalog.lmdb`.
free!(order::ViewOrder, blocks)::Nothing =
    foreach(block -> block.saved && push!(order.freed, block.number), blocks)

"""
    view_order(workspace, id) -> ViewOrder

Internal. What the workspace keeps of the view `id` from its last read, or from the last session.
"""
function view_order(workspace::Workspace, id::AbstractString)::ViewOrder
    open_orders!(workspace)
    return @lock workspace.orders begin
        orders = workspace.orders[]
        get!(() -> ViewOrder(orders.number += Int32(1)), orders.views, String(id))
    end
end

# Find the orders that the last session saved, once: each stays in `catalog.lmdb` until a read of its
# view. Without the tables of the last session, delete them.
function open_orders!(workspace::Workspace)::Nothing
    table = fetch(workspace.item_table.table)
    @lock workspace.orders begin
        orders, file = workspace.orders[], workspace.catalog_file
        orders.opened && return nothing
        orders.opened, orders.file = true, file
        file === nothing && return nothing
        if table.kept
            transaction(file.env; flags=LMDB.MDB_RDONLY) do txn
                each_entry(txn, file.orders, String) do id, io
                    order = ViewOrder(read(io, Int32))
                    order.saved = true
                    orders.number = max(orders.number, order.number)
                    orders.views[id] = order
                end
            end
        else
            @lock WRITE_LOCK transaction(txn -> foreach(db -> LMDB.drop(txn, db), (file.orders, file.order_blocks)), file.env)
        end
    end
    return nothing
end

# The text that names what the lists of a view hold, other than the groups that are open, and how it
# sorts them.
function order_key(workspace::Workspace, asked::OrderRequest)::String
    (; shelf, sort, filter, groupby) = asked
    return JSON.json((; shelf, sort, groupby=groupby === nothing ? nothing : Base.sort!(collect(groupby); by=first), filter,
        tags=occursin("tags", lowercase(filter)) ? tags_digest(workspace) : ""))
end

# A digest of the tags of every item, which a view that filters by tag saves with its order.
function tags_digest(workspace::Workspace)::String
    tagged = (@atomic workspace.shared).tags
    return @lock workspace.orders begin
        orders = workspace.orders[]
        orders.digest.first === tagged || (orders.digest = tagged =>
            bytes2hex(sha1(JSON.json(sort!([x => sort!(collect(names)) for (x, names) in tagged.assignments])))))
        orders.digest.second
    end
end

# The id of the view whose output is computed, whose order the workspace keeps: `outputs` sets it. It is empty
# for a view that the workspace does not hold, as in `output(workspace, TreeView())`.
const READ_VIEW = ScopedValue("")
# The workspace that runs the code of a view, such as `output`, for code that needs more of it than the items.
const RUN_IN = ScopedValue{Union{Nothing,Workspace}}(nothing)

"""
    page(workspace; range=nothing, sort="", filter="", shelf="tree", groupby=nothing, expanded=String[],
        collapsed=String[], given=nothing, group="", id=READ_VIEW[]) -> (; total, id, depth, expanded, count, passes)

Internal. The items at the positions `range` of the list, counted from 1, or every item for `nothing`, and
the number of all the items. Every view that lists items of the workspace gets them from this call in its `output`:

```julia
page(workspace; range=1:40, sort="pulse DESC", shelf="all")      # a `MetadataTable`
page(workspace; range=1:40, sort="label", groupby=Dict("Run" => true), expanded=["w1"])    # a `TreeView`
page(workspace; range=1:40, shelf="inbox", id="/inbox")          # the address `inbox`
```

- `sort` is a SQL `ORDER BY` and `filter` a SQL condition on the items (see [`TreeView`](@ref)).
- `shelf` says which items: `tree` for those that a tree shows, `failed` for the failed reads, `all`
  for both, and `inbox` for the source items that wait for their read.
- `groupby`, `expanded` and `collapsed` are the states of a [`TreeView`](@ref), and `nothing` for
  `groupby` gives a flat list.
- `given` holds the ids of the input of the view, or is `nothing` for every item of the workspace.
- `group` gives the members of this group instead, whatever the filter, sorted at each call.
- `id` is the id of the view whose order the workspace keeps. The views that the workspace does not hold
  share one order.

The other columns have one value for each item of the page: its `depth` in the tree, whether its members
show under it (`expanded`), the `count` of its members, and whether it passes the filter or is in a group that
does (`passes`). The workspace keeps the order of the items of the view, so a page takes the time of its
own items (see [`ordered!`](@ref)).
"""
function page(workspace::Workspace; range::Union{Nothing,AbstractUnitRange{<:Integer}}=nothing, sort::AbstractString="", filter::AbstractString="", shelf::AbstractString="tree",
    groupby::Union{Nothing,AbstractDict}=nothing, expanded::Vector{String}=String[], collapsed::Vector{String}=String[],
    given::Union{Nothing,Vector{String}}=nothing, group::AbstractString="", id::String=READ_VIEW[])
    asked = OrderRequest(; sort, filter, shelf, groupby=groupby === nothing ? nothing : Dict{String,Bool}(groupby), expanded, collapsed, given)
    order, version = view_order(workspace, id), published(workspace)
    found = (id=String[], depth=Int[], expanded=Bool[], passes=Bool[])
    return read_tables(written_table(workspace)) do run, stage
        @lock order.lock try
            ordered!(run, stage, workspace, id, order, asked)
            order.shape === nothing && (order.shape = shaped(order, asked))
            if isempty(group)
                file, shape = orders_file(workspace), order.shape
                ## The ids at the positions `span` of the list of `shape`, with whether each passes the filter.
                fetch = function (shape, span)
                    at = (shape.group, shape.variant)
                    keys = list_keys(file, order, at, span)
                    return list_ids(workspace, order, at, keys), keys .< 0
                end
            else
                ungrouped!(run, id, asked)
                members = run("SELECT _id FROM $(under!(run, id, asked, "_under", "SELECT $(sql_text(group))")) LEFT JOIN items ON items.id = _id ORDER BY $(sort_sql(asked))")._id
                shape = Shown(String(group), LIST_ALL, 0, length(members), Int[], Shown[], Int[], length(members), true)
                fetch = (_, span) -> (members[span], fill(false, length(span)))
            end
            shown = within(range, shape.height)
            isempty(shown) || add!(found, shape, 1, shown, fetch)
            return (; total=shape.height, found..., count=counted!(run, workspace, id, order, asked, version, found.id))
        catch
            ## The tables that DuckDB made in this call are gone: the next one sorts every item.
            order.key = nothing
            rethrow()
        end
    end
end

# The number of the items that show under each item of `ids`.
function counted!(run, workspace::Workspace, id, order::ViewOrder, asked::OrderRequest, version::Version, ids::Vector{String})::Vector{Int}
    counts = order.counts
    for x in ids
        ## Only an item of a kind that the view groups by has items under it.
        row = idkey(version, x)
        kind = isnone(row) ? nothing : group_kind(workspace, version.columns.type[row])
        (kind === nothing || !groups_kind(asked.groupby, kind)) && (counts[x] = 0)
    end
    uncounted = unique!(String[x for x in ids if !haskey(counts, x)])
    if !isempty(uncounted)
        ungrouped!(run, id, asked)
        under = under!(run, id, asked, "_under", "SELECT id FROM states WHERE id IN $(sql_list(uncounted))")
        found = run("SELECT _parent, count(*) AS n FROM $under GROUP BY _parent")
        foreach(x -> counts[x] = 0, uncounted)
        foreach((x, n) -> counts[x] = n, found._parent, found.n)
    end
    return Int[counts[x] for x in ids]
end

# The shape of a view from the lists of its order, and the ids of each list that can open. A group
# that holds itself, directly or through other groups, shows collapsed inside itself.
function shaped(order::ViewOrder, asked::OrderRequest)::Shown
    narrowed = narrows(order.filters)
    function shape(parent, variant, depth, passed, path)
        size = list_length(get(order.lists, (parent, variant), OrderBlock[]))
        positions, inner, after = Int[], Shown[], Int[]
        height = size
        for (n, x, passes) in get(order.opening, (parent, variant), ())
            x in path && continue
            ## A group opens when it is expanded, and when it holds an item that passes and the
            ## user did not collapse it.
            passes = !narrowed || passed || passes
            (x in asked.expanded || order.filters.seeks && !passes && !(x in asked.collapsed)) || continue
            next = narrowed ? (passes ? LIST_PASSED : LIST_SEEK) : LIST_ALL
            isempty(get(order.lists, (x, next), ())) && continue
            push!(path, x)
            under = shape(x, next, depth + 1, passes, path)
            pop!(path)
            push!(positions, n)
            push!(inner, under)
            push!(after, n + height - size + under.height)
            height += under.height
        end
        return Shown(parent, variant, depth, size, positions, inner, after, height, passed)
    end
    return shape(missing, narrowed ? LIST_SEEK : LIST_ALL, 0, !narrowed, String[])
end

# Add to `found` the items of `shape` that are in `range`, where `at` is the place of its first item
# in the view. `fetch(shape, span)` gives the ids at the positions `span` of the list of `shape`, and
# whether each passes the filter. The first open group that ends in `range` is found by a binary
# search, so the call goes through the items of `range` alone.
function add!(found, shape::Shown, at::Int, range::AbstractRange{Int}, fetch)::Nothing
    (; positions, inner, after) = shape
    k = searchsortedfirst(after, first(range) - at + 1)
    ## `extra` counts the items under the open groups before the `k`-th, and `next` is the
    ## position of the first id after them.
    extra = k == 1 ? 0 : after[k-1] - positions[k-1]
    next = k == 1 ? 1 : positions[k-1] + 1
    while true
        through = k <= length(positions) ? positions[k] : shape.length
        span = max(next, first(range) - at + 1 - extra):min(through, last(range) - at + 1 - extra)
        ids, passing = isempty(span) ? (String[], Bool[]) : fetch(shape, span)
        for (n, x, passes) in zip(span, ids, passing)
            push!(found.id, x)
            push!(found.depth, shape.depth)
            push!(found.expanded, k <= length(positions) && n == through)
            push!(found.passes, shape.passed || passes)
        end
        k > length(positions) && return nothing
        ## The items under the `k`-th open group start after the group.
        start = at + through + extra
        start > last(range) && return nothing
        start + inner[k].height > first(range) && add!(found, inner[k], start, range, fetch)
        extra += inner[k].height
        next = through + 1
        k += 1
    end
end

"""
    ordered!(run, stage, workspace, id, order, asked) -> order

Internal. Bring `order`, the order of the view `id`, up to date with the items of `catalog.duckdb`
and with `asked`, the arguments of [`page`](@ref), inside a call of [`read_tables`](@ref).

When nothing changed, this takes the time of comparing the arguments. When items changed, as the table
`recent` says, or the user
expands a group, DuckDB sorts only these items, or the members of that group. It sorts every item of the view
after a change of the sort or the filter, and after a change of the items when:

- so many items changed that moving them takes longer;
- the view has an input with items of its own;
- the filter compares an item with others, as `pulse > (SELECT avg(pulse) FROM items)` does;
- the view has a filter, and the reader of `catalog.duckdb` does not have its tables yet (see Lists.jl), as
  after a reopen.
"""
function ordered!(run, stage, workspace::Workspace, id::String, order::ViewOrder, asked::OrderRequest)::ViewOrder
    file = orders_file(workspace)
    generation, since = map(only, run("SELECT generation, since FROM written"))
    order.saved && load_order!(file, id, order)
    order.filters.text == asked.filter || (order.filters = split_filter(run, asked.filter))
    narrowed, key = narrows(order.filters), order_key(workspace, asked)
    same = order.key == key && isequal(order.request.given, asked.given) && since <= order.generation <= generation
    ## Items that change all over the view touch most of its blocks, and sorting them all is faster.
    most = 2sum(length, values(order.lists); init=0)
    changed = !same || order.generation == generation ? Int[] :
        run("SELECT DISTINCT position FROM recent WHERE generation > $(order.generation) LIMIT $(most + 1)").position
    same && isempty(changed) && order.request.expanded == asked.expanded && order.request.collapsed == asked.collapsed && return order
    try
        same && asked.given === nothing && (!narrowed || order.filtered && (isempty(changed) || order.filters.alone)) &&
            move!(run, stage, workspace, file, id, order, asked, changed, most) || sort_all!(run, stage, workspace, file, id, order, asked)
    catch error
        error isa ErrorException || rethrow()
        throw(ArgumentError("The sort \"$(asked.sort)\"$(narrowed ? " or the filter \"$(asked.filter)\"" : "") failed: $(sprint(showerror, error))"))
    end
    order.key, order.request, order.filtered = key, asked, narrowed
    order.generation, order.shape = generation, nothing
    empty!(order.counts)
    ## The bookkeeper has the order saved.
    if asked.given === nothing && file !== nothing
        order.unsaved = true
        @atomic file.orders_changed = true
        wake_bookkeeper!(workspace)
    end
    return order
end

# The `ORDER BY` of a view: its sort, then the order in which the items came to the workspace. The
# columns of the other tables have names that start with `_`, so that the names in the sort are those
# of `items`.
sort_sql(asked::OrderRequest)::String = (isempty(strip(asked.sort)) ? "" : "$(asked.sort), ") * "_position"

# Sort every item of the view `id`.
function sort_all!(run, stage, workspace::Workspace, file, id::String, order::ViewOrder, asked::OrderRequest)::Nothing
    asked.given === nothing || stage("_given", (; _id=asked.given, _position=1:length(asked.given)))
    foreach(blocks -> free!(order, blocks), values(order.lists))
    empty!(order.lists)
    asked.groupby === nothing || ungrouped!(run, id, asked)
    narrows(order.filters) && filter_items!(run, id, asked, order.filters, workspace.project)
    groups = open_groups(run, id, asked, order.filters)
    sort_lists!(run, order, list_items!(run, id, asked, order.filters, groups_sql(groups.id)), asked)
    ## A group without members has an empty list.
    foreach(at -> get!(Vector{OrderBlock}, order.lists, at), group_lists(order, groups))
    find_opening!(file, order, groups, asked.given)
    return nothing
end

# The lists of the groups `groups`, as `open_groups` gives them, and a query of the ids `ids`.
group_lists(order::ViewOrder, groups)::Set{ListKey} = narrows(order.filters) ?
    Set{ListKey}([[(x, LIST_SEEK) for x in groups.id]; [(x, LIST_PASSED) for (x, whole) in zip(groups.id, groups.whole) if whole]]) :
    Set{ListKey}((x, LIST_ALL) for x in groups.id)
groups_sql(ids)::String = isempty(ids) ? "SELECT id FROM states WHERE false" : "SELECT unnest([$(join(map(sql_text, collect(ids)), ", "))])"

# Add to `order` the lists of `rows`, a query or a table with the columns `_parent`, `_variant`,
# `_id`, `_position` and `_passes`, each sorted as the view sorts.
function sort_lists!(run, order::ViewOrder, rows::AbstractString, asked::OrderRequest)::Nothing
    sizes = run("SELECT _parent, _variant, count(*) AS n FROM $rows GROUP BY ALL ORDER BY _parent NULLS FIRST, _variant")
    sorted = run("""
        SELECT CAST(CASE WHEN _passes THEN -_position ELSE _position END AS INTEGER) AS _key
        FROM $rows LEFT JOIN items ON items.id = _id ORDER BY _parent NULLS FIRST, _variant, $(sort_sql(asked))
        """)._key
    start = 0
    for (parent, variant, n) in zip(sizes._parent, sizes._variant, sizes.n)
        order.lists[(parent, list_variant(variant))] = [new_block!(order, Int32[sorted[i] for i in part])
            for part in Iterators.partition(start+1:start+n, ORDER_BLOCK)]
        start += n
    end
    return nothing
end

# Find the positions, in each list, of the groups that show their members: those of `groups`, as
# `open_groups` gives them, that open.
function find_opening!(file, order::ViewOrder, groups, given)::Nothing
    openers = Dict{Int32,String}(n => x for (n, x, opens) in zip(groups.position, groups.id, groups.opens) if opens)
    empty!(order.opening)
    isempty(openers) && return nothing
    ids = Set(values(openers))
    own = given === nothing ? openers : Dict{Int32,String}(n => x for (n, x) in enumerate(given) if x in ids)
    for (at, blocks) in order.lists
        named = at[1] === missing ? own : openers
        wanted, start = BitSet(keys(named)), 0
        for block in blocks
            for (i, n) in enumerate(block_keys(file, order, block))
                abs(n) in wanted && push!(get!(Vector{Tuple{Int,String,Bool}}, order.opening, at), (start + i, named[abs(n)], n < 0))
            end
            start += block.count
        end
    end
    return nothing
end

"""
    move!(run, stage, workspace, file, id, order, asked, changed, most) -> Bool

Internal. Move the items with the keys `changed` to their places in `order`, the order of the view `id`,
and add or remove the lists of the groups that opened or closed. `false` when more than `most` items
move, or they go to so many blocks that sorting every item is as fast; the order is then incomplete.
"""
function move!(run, stage, workspace::Workspace, file, id::String, order::ViewOrder, asked::OrderRequest, changed::AbstractVector, most::Int)::Bool
    filters = order.filters
    length(changed) > most && return false
    ungrouped = asked.groupby === nothing ? "" : ungrouped!(run, id, asked)
    if !isempty(changed)
        stage("_changed", (; _position=Int.(changed)))
        asked.groupby === nothing || add_members!(run, ungrouped, asked)
        narrows(filters) && refilter!(run, id, asked, filters, workspace.project)
    end
    groups = open_groups(run, id, asked, filters)
    wanted = group_lists(order, groups)
    ## The groups that get another list: all their lists are sorted.
    added = unique!(String[x for (x, variant) in wanted if !haskey(order.lists, (x, variant))])
    for at in collect(keys(order.lists))
        at[1] === missing || at in wanted && !(at[1] in added) || free!(order, pop!(order.lists, at))
    end
    if !isempty(changed)
        moving = BitSet(run("SELECT _position FROM _changed")._position)
        length(moving) > most && return false
        ## The lists that hold the items now, which all lose them first.
        placed = run("SELECT * FROM $(list_items!(run, id, asked, filters, groups_sql(setdiff(groups.id, added)); changed=true))")
        for (at, blocks) in order.lists
            order.lists[at] = OrderBlock[kept for block in blocks for kept in (without(file, order, block, moving),) if kept !== nothing]
        end
        items = Tuple{ListKey,Int32}[((parent, list_variant(variant)), passes ? -n : n) for (parent, variant, n, passes) in
            zip(placed._parent, placed._variant, placed._position, placed._passes)]
        isempty(items) || place!(run, stage, file, order, items, asked) || return false
    end
    isempty(added) || sort_lists!(run, order, list_items!(run, id, asked, filters, groups_sql(added); first_level=false), asked)
    ## A group without members has an empty list.
    foreach(at -> get!(Vector{OrderBlock}, order.lists, at), wanted)
    find_opening!(file, order, groups, nothing)
    return true
end

# Add to the table `_changed` the items in a group of it that the view does not group by: they show
# where that group shows.
function add_members!(run, ungrouped::String, asked::OrderRequest)::Nothing
    walk!(run, "_through", "SELECT s.id FROM states s WHERE $CHANGED_SQL AND s.id IN (FROM $ungrouped) AND EXISTS (SELECT 1 FROM states s WHERE $(grouped_sql(asked.groupby)))",
        level -> "SELECT e.member_id AS id FROM members e WHERE e.nearest AND e.group_id IN (SELECT id FROM $level) AND e.group_id IN (FROM $ungrouped)")
    run("INSERT INTO _changed SELECT s.position FROM states s WHERE s.id IN (SELECT id FROM _through) AND NOT $CHANGED_SQL")
    return nothing
end

# Bring the tables of the filter of the view `id` up to date with the items of the table `_changed`,
# and add to it the groups that now hold an item that passes, or no longer do.
function refilter!(run, id, asked::OrderRequest, filters::FilterParts, project)::Nothing
    above = view_table(id, "above")
    run("CREATE OR REPLACE TEMP TABLE _before AS SELECT id FROM $above WHERE holding")
    filter_items!(run, id, asked, filters, project; changed=true)
    now = "SELECT id FROM $above WHERE holding"
    run("""
        INSERT INTO _changed SELECT s.position FROM states s WHERE NOT $CHANGED_SQL
            AND s.id IN ((FROM _before EXCEPT $now) UNION ALL ($now EXCEPT FROM _before))
        """)
    return nothing
end

# `block` without the keys in `moving`: the same block when it holds none, and `nothing` when none
# is left.
function without(file, order::ViewOrder, block::OrderBlock, moving::BitSet)::Union{Nothing,OrderBlock}
    found = block_keys(file, order, block)
    any(n -> abs(n) in moving, found) || return block
    kept = filter(n -> !(abs(n) in moving), found)
    isempty(kept) && (free!(order, (block,)); return nothing)
    return OrderBlock(block.number, kept; block.saved)
end

# Put each item of `items`, pairs of a list and a key, at its place in its list. `false` when the rows
# of an item of the lists are gone, which a later change tells, or when the items go to so many blocks
# that sorting every item is as fast.
function place!(run, stage, file, order::ViewOrder, items::Vector{Tuple{ListKey,Int32}}, asked::OrderRequest)::Bool
    lists = unique(first.(items))
    numbers = Dict(at => l for (l, at) in enumerate(lists))
    blocks = [get!(Vector{OrderBlock}, order.lists, at) for at in lists]
    foreach(found -> isempty(found) && push!(found, new_block!(order, Int32[])), blocks)
    function sorted(rows)
        stage("_placed", (; _list=first.(rows), _position=last.(rows)))
        found = run("""
            SELECT _list, _position FROM _placed JOIN (SELECT id AS _id, position AS _at FROM states) ON _at = _position
            LEFT JOIN items_at('_placed') items ON items.id = _id ORDER BY _list, $(sort_sql(asked))
            """)
        return collect(zip(found._list, found._position))
    end
    ## Each new item among the first items of the blocks: its block is the one that starts before it.
    new = Tuple{Int,Int}[(numbers[at], abs(n)) for (at, n) in items]
    starts = Dict{Tuple{Int,Int},Int}((l, Int(abs(first(block_keys(file, order, block))))) => b
        for (l, found) in enumerate(blocks) for (b, block) in enumerate(found) if block.count > 0)
    ranked = sorted([collect(keys(starts)); new])
    length(ranked) == length(starts) + length(new) || return false
    home, list, at = Dict{Tuple{Int,Int},Int}(), 0, 1
    for x in ranked
        x[1] == list || ((list, at) = (x[1], 1))
        haskey(starts, x) ? (at = starts[x]) : (home[x] = at)
    end
    ## The items of these blocks with the new ones, in order, and those that pass the filter.
    passing = BitSet(abs(n) for (_, n) in items if n < 0)
    touched = Dict{Tuple{Int,Int},Vector{Int32}}((l, b) => Int32[] for ((l, _), b) in home)
    2length(touched) > max(sum(length, blocks), 8) && return false
    for (l, b) in keys(touched), n in block_keys(file, order, blocks[l][b])
        home[(l, Int(abs(n)))] = b
        n < 0 && push!(passing, abs(n))
    end
    ranked = sorted(collect(keys(home)))
    length(ranked) == length(home) || return false
    foreach(((l, n),) -> push!(touched[(l, home[(l, n)])], n in passing ? -Int32(n) : Int32(n)), ranked)
    for (l, found) in enumerate(blocks)
        order.lists[lists[l]] = reduce(vcat, (begin
            keys = get(touched, (l, b), nothing)
            if keys === nothing
                [block]
            elseif length(keys) <= 2ORDER_BLOCK
                [OrderBlock(block.number, keys; block.saved)]
            else
                free!(order, (block,))
                [new_block!(order, collect(part)) for part in Iterators.partition(keys, ORDER_BLOCK)]
            end
        end for (b, block) in enumerate(found)); init=OrderBlock[])
    end
    return true
end

# ## Saving
#
# The bookkeeper has the orders that changed saved, at once, or while work runs, every
# `ORDERS_INTERVAL` seconds (see `save_changes!`): each batch of new items changes most blocks.

# The entry of `order` in the database `orders`: its number, then what `load_order!` reads.
function encode_order(file::CatalogFile, order::ViewOrder)::Vector{UInt8}
    io = Bytes()
    write(io, order.number, order.generation, order.next)
    encode(io, file, String, order.key)
    foreach(ids -> encode(io, file, Vector{String}, ids), (order.request.expanded, order.request.collapsed))
    name((parent, variant)) = (encode(io, file, Union{Nothing,String}, parent === missing ? nothing : parent); encode(io, file, String, variant_text(variant)))
    write(io, Int32(length(order.lists)))
    for (at, blocks) in order.lists
        name(at)
        write(io, Int32(length(blocks)))
        foreach(block -> write(io, block.number, Int32(block.count)), blocks)
    end
    write(io, Int32(length(order.opening)))
    for (at, found) in order.opening
        name(at)
        write(io, Int32(length(found)))
        foreach(((n, x, passes),) -> (write(io, n); encode(io, file, String, x); write(io, passes)), found)
    end
    return take!(io)
end

# Read what `catalog.lmdb` keeps of `order`, all but its blocks.
function load_order!(file::CatalogFile, id::String, order::ViewOrder)::Nothing
    io = IOBuffer(transaction(txn -> LMDB.get(txn, file.orders, id, Vector{UInt8}), file.env; flags=LMDB.MDB_RDONLY))
    read(io, Int32)
    order.generation, order.next, order.key = read(io, Int), read(io, Int32), decode(io, file, String)
    ## The key holds the rest of the request, which the next read compares with its own.
    order.request = OrderRequest(; expanded=decode(io, file, Vector{String}), collapsed=decode(io, file, Vector{String}))
    name() = (something(decode(io, file, Union{Nothing,String}), missing), list_variant(decode(io, file, String)))
    for _ in 1:read(io, Int32)
        at = name()
        order.lists[at] = [OrderBlock(read(io, Int32), read(io, Int32), nothing, true) for _ in 1:read(io, Int32)]
    end
    for _ in 1:read(io, Int32)
        at = name()
        order.opening[at] = [(read(io, Int), decode(io, file, String), read(io, Bool)) for _ in 1:read(io, Int32)]
    end
    order.saved = false
    return nothing
end

"""
    save_orders!(workspace, file)

Internal. Write to `catalog.lmdb` the blocks that changed in the order of each view, which then leave
memory, and delete the orders of the views that the workspace no longer has. When the write fails, the
next call writes the same changes.
"""
function save_orders!(workspace::Workspace, file::CatalogFile)::Nothing
    @atomic file.orders_changed = false
    present = @lock workspace.view_table.lock Set(keys(workspace.view_table.views))
    views = @lock workspace.orders copy(filter!(found -> found.first in present, workspace.orders[].views))
    written, freed, entries = Tuple{ViewOrder,OrderBlock,Vector{Int32}}[], UInt64[], Pair{String,Vector{UInt8}}[]
    ## The orders to save, each with the blocks to delete, which the orders get back when the write fails.
    taken = Pair{ViewOrder,Vector{Int32}}[]
    try
        for (id, order) in views
            @lock order.lock begin
                order.unsaved || continue
                order.unsaved = false
                push!(taken, order => copy(order.freed))
                ## The next read makes an order without a key again.
                (order.key === nothing || order.request.given !== nothing) && (delete!(views, id); continue)
                for blocks in values(order.lists), block in blocks
                    block.keys === nothing || (block.saved = true; push!(written, (order, block, block.keys)))
                end
                append!(freed, (block_key(order, n) for n in order.freed))
                empty!(order.freed)
                push!(entries, id => encode_order(file, order))
            end
        end
        @lock WRITE_LOCK transaction(file.env) do txn
            foreach(key -> LMDB.delete!(txn, file.order_blocks, Ref(key)), freed)
            foreach(((order, block, keys),) -> LMDB.put!(txn, file.order_blocks, Ref(block_key(order, block.number)), keys), written)
            foreach(((id, bytes),) -> LMDB.put!(txn, file.orders, id, bytes), entries)
            gone = Pair{String,UInt64}[]
            each_entry((id, io) -> haskey(views, id) || push!(gone, id => UInt64(read(io, Int32))), txn, file.orders, String)
            for (id, number) in gone
                LMDB.delete!(txn, file.orders, id)
                keys = UInt64[]
                each_entry((key, _) -> push!(keys, key), txn, file.order_blocks, UInt64; keys=number<<32:number<<32|0xffffffff)
                foreach(key -> LMDB.delete!(txn, file.order_blocks, Ref(key)), keys)
            end
        end
    catch
        for (order, freed) in taken
            @lock order.lock (order.unsaved = true; union!(order.freed, freed))
        end
        @atomic file.orders_changed = true
        rethrow()
    end
    for (order, block, keys) in written
        @lock order.lock block.keys === keys && (block.keys = nothing)
    end
    return nothing
end
