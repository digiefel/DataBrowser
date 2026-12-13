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
# An order in `catalog.lmdb` goes with the tables of `catalog.duckdb`: opening keeps both, or, after a
# session that did not close, neither (see `item_table`). One sort then makes the order again.
# TODO(catalog): keep the orders after a killed Julia too, once the two files agree after one.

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
    order.given !== nothing && at[1] === missing ? order.given[abs.(found)] :
    (ids = (@atomic workspace.items.version).columns.id; String[ids[IdKey(abs(n))] for n in found])

# The catalog that holds the saved orders, or `nothing`.
orders_file(workspace::Workspace)::Union{Nothing,CatalogFile} = @lock workspace.trees workspace.trees[].file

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
    return @lock workspace.trees begin
        trees = workspace.trees[]
        get!(() -> ViewOrder(trees.number += Int32(1)), trees.views, String(id))
    end
end

# Find the orders that the last session saved, once: each stays in `catalog.lmdb` until a read of its
# view, but the workspace notes from now on which items change. Without the tables of the last
# session, delete them.
function open_orders!(workspace::Workspace)::Nothing
    table = fetch(workspace.items.table)
    @lock workspace.trees begin
        trees, file = workspace.trees[], workspace.catalog_file
        trees.opened && return nothing
        trees.opened, trees.file = true, file
        file === nothing && return nothing
        if table.kept
            transaction(file.env; flags=LMDB.MDB_RDONLY) do txn
                each_entry(txn, file.orders, String) do id, io
                    order = ViewOrder(read(io, Int32))
                    order.saved, order.total = true, read(io, Int)
                    trees.number = max(trees.number, order.number)
                    trees.views[id] = order
                end
            end
        else
            @lock WRITE_LOCK transaction(txn -> foreach(db -> LMDB.drop(txn, db), (file.orders, file.order_blocks)), file.env)
        end
    end
    return nothing
end

# Note that the items with the id keys `changed` changed, for each view that keeps an order. The task
# `write_items!` calls this before and after it writes their rows: a read takes the items noted after
# its transaction began, so it finds every row that its transaction sees changed. With `all`, or
# when many items changed, the next read of the view sorts every item.
function note_changes!(workspace::Workspace, changed; all::Bool=false)::Nothing
    @lock workspace.trees for order in values(workspace.trees[].views)
        order.stale && continue
        (order.saved || order.key !== nothing) || continue
        all || foreach(n -> push!(order.changed, n.index), changed)
        (all || length(order.changed) > max(order.total ÷ 4, ORDER_BLOCK)) && (order.stale = true; empty!(order.changed))
    end
    return nothing
end

# The text that names what the lists of a view hold, and how it sorts them. The filters also decide
# which groups open, so with filters the lists follow the expanded and the collapsed groups too.
function order_key(workspace::Workspace, states, narrowed::Bool)::String
    (; failed, sort, filter, groupby, expanded, collapsed) = states
    sorted(found) = Base.sort!(collect(found); by=first)
    return JSON.json((; failed, sort, groupby=groupby === nothing ? nothing : sorted(groupby), filters=!narrowed ? nothing :
        (; filter, tags=occursin("tags", lowercase(filter)) ? tags_digest(workspace) : "", expanded, collapsed)))
end

# A digest of the tags of every item, which a view that filters by tag saves with its order.
function tags_digest(workspace::Workspace)::String
    tagged = (@atomic workspace.shared).tags
    return @lock workspace.trees begin
        trees = workspace.trees[]
        trees.digest.first === tagged || (trees.digest = tagged =>
            bytes2hex(sha1(JSON.json(sort!([x => sort!(collect(names)) for (x, names) in tagged.assignments])))))
        trees.digest.second
    end
end

"""
    ordered!(run, stage, workspace, id, order, states, given) -> order

Internal. Bring `order`, the order of the view `id`, up to date with the items of `catalog.duckdb`
and with the `states` of the view, inside a call of [`read_tables`](@ref). It is the one
implementation of sorting, for every view that lists items of the workspace:

- `states` are the states of a [`TreeView`](@ref); a view without groups has `groupby=nothing`;
- `given` holds the ids that the view shows, or is `nothing` for every item of the workspace.

When nothing changed, this takes the time of comparing the states. When items changed, or a person
expands a group, DuckDB sorts only these items, or the members of that group. A change of the sort or of a
filter sorts every item of the view again, and so does a change of the items in a view that has
filters or items of its own.
TODO(scale): move the items that changed in a view with filters.
"""
function ordered!(run, stage, workspace::Workspace, id::String, order::ViewOrder, states, given)::ViewOrder
    file = orders_file(workspace)
    ## The transaction of DuckDB begins with its first query, and the changes are taken after it.
    run("SELECT id FROM states LIMIT 1")
    order.saved && load_order!(file, id, order)
    order.filter == states.filter || ((order.filter, order.filters) = (states.filter, split_filter(run, states.filter)))
    narrowed = narrows(order.filters)
    key = order_key(workspace, states, narrowed)
    changed, stale = @lock workspace.trees begin
        found = (order.changed, order.stale)
        order.changed, order.stale = Set{Int32}(), false
        found
    end
    same = !stale && order.key == key && order.given == given
    same && isempty(changed) && (narrowed || order.expanded == states.expanded) && return order
    try
        same && !narrowed && given === nothing && move!(run, stage, file, id, order, states, changed) ||
            sort_all!(run, stage, workspace, file, id, order, states, given)
    catch error
        ## The next read sorts every item.
        order.key = nothing
        error isa ErrorException || rethrow()
        throw(ArgumentError("The sort \"$(states.sort)\"$(narrowed ? " or the filter \"$(states.filter)\"" : "") failed: $(sprint(showerror, error))"))
    end
    order.key, order.given, order.expanded = key, given, copy(states.expanded)
    order.shape = nothing
    empty!(order.counts)
    @lock workspace.trees order.total = sum(list_length, values(order.lists); init=0)
    ## The bookkeeper saves the order once no work remains.
    if given === nothing && file !== nothing
        order.unsaved = true
        @atomic file.orders_changed = true
        wake_bookkeeper!(workspace)
    end
    return order
end

# The `ORDER BY` of a view: its sort, then the order in which the items came to the workspace. The
# columns of the other tables have names that start with `_`, so that the names in the sort are those
# of `items`.
sort_sql(states)::String = (isempty(strip(states.sort)) ? "" : "$(states.sort), ") * "_position"

# Sort every item of the view `id`.
function sort_all!(run, stage, workspace::Workspace, file, id::String, order::ViewOrder, states, given)::Nothing
    given === nothing || stage("_given", (; _id=given, _position=1:length(given)))
    foreach(blocks -> free!(order, blocks), values(order.lists))
    empty!(order.lists)
    rows = tree_tables!(run, id, states, given, order.filters, workspace.project)
    sort_lists!(run, order, rows, states)
    ## The items that can open, by their keys.
    found = run("SELECT DISTINCT s.position, s.id FROM $rows r JOIN states s ON s.id = r._id WHERE r._candidate")
    find_opening!(file, order, Dict{Int32,String}(zip(found.position, found.id)), given)
    return nothing
end

# Add to `order` the lists of `rows`, a query or a table with the columns `_parent`, `_variant`,
# `_id`, `_position` and `_passes`, each sorted as the view sorts.
function sort_lists!(run, order::ViewOrder, rows::AbstractString, states)::Nothing
    sizes = run("SELECT _parent, _variant, count(*) AS n FROM $rows GROUP BY ALL ORDER BY _parent NULLS FIRST, _variant")
    sorted = run("""
        SELECT CAST(CASE WHEN _passes THEN -_position ELSE _position END AS INTEGER) AS _key
        FROM $rows LEFT JOIN items ON items.id = _id ORDER BY _parent NULLS FIRST, _variant, $(sort_sql(states))
        """)._key
    start = 0
    for (parent, variant, n) in zip(sizes._parent, sizes._variant, sizes.n)
        order.lists[(parent, variant)] = [new_block!(order, Int32[sorted[i] for i in part])
            for part in Iterators.partition(start+1:start+n, ORDER_BLOCK)]
        start += n
    end
    return nothing
end

# Find the positions, in each list, of the items that can open: `openers` gives their ids by their
# keys.
function find_opening!(file, order::ViewOrder, openers::Dict{Int32,String}, given)::Nothing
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
    move!(run, stage, file, id, order, states, changed) -> Bool

Internal. Move the items with the keys `changed` to their places in `order`, the order of the view `id`
that has no filters, and add or remove the lists of the groups that a person expanded or collapsed.
`false` when so many items move that sorting every item is as fast; the order is then incomplete.
"""
function move!(run, stage, file, id::String, order::ViewOrder, states, changed::Set{Int32})::Bool
    ## The expanded groups that the view groups by: each has a list.
    found = run("SELECT s.id, s.position FROM states s WHERE s.id IN $(sql_list(states.expanded)) AND $(grouped_sql(states.groupby)) AND $(states.failed != "only")")
    expanded = Set{String}(found.id)
    ungrouped = ungrouped!(run, id, states)
    for at in collect(keys(order.lists))
        at[1] === missing || at[1] in expanded || free!(order, pop!(order.lists, at))
    end
    added = String[x for x in expanded if !haskey(order.lists, (x, "all"))]
    if !isempty(changed)
        stage("_changed", (; _position=collect(Int, changed)))
        moving = affected!(run, ungrouped, states)
        length(moving) > max(order.total ÷ 4, ORDER_BLOCK) && return false
        ## The lists that hold the items now, which all lose them first.
        rows = tree_lists!(run, id, states, nothing, expanded; among="s.position IN (SELECT _position FROM _changed)")
        placed = run("SELECT _parent, _position FROM $rows")
        for (at, blocks) in order.lists
            order.lists[at] = OrderBlock[kept for block in blocks for kept in (without(file, order, block, moving),) if kept !== nothing]
        end
        items = Tuple{ListKey,Int32}[((parent, "all"), Int32(n)) for (parent, n) in zip(placed._parent, placed._position) if !(parent !== missing && parent in added)]
        isempty(items) || place!(run, stage, file, order, items, states) || return false
    end
    if !isempty(added)
        under!(run, id, states, "_added", "SELECT unnest([$(join(map(sql_text, added), ", "))])")
        sort_lists!(run, order, "(SELECT _parent, 'all' AS _variant, _id, _position, false AS _passes FROM _added)", states)
        ## A group without members has an empty list.
        foreach(x -> get!(Vector{OrderBlock}, order.lists, (x, "all")), added)
    end
    find_opening!(file, order, Dict{Int32,String}(zip(found.position, found.id)), nothing)
    return true
end

# Add to the table `_changed` the items whose place depends on an item in it: the items in a group
# that the view does not group by show where that group shows. Gives the keys of all.
function affected!(run, ungrouped::String, states)::BitSet
    walk!(run, "_through", "SELECT s.id FROM states s WHERE s.position IN (SELECT _position FROM _changed) AND s.id IN (FROM $ungrouped) AND EXISTS (SELECT 1 FROM states s WHERE $(grouped_sql(states.groupby)))",
        level -> "SELECT e.member_id AS id FROM members e WHERE e.nearest AND e.group_id IN (SELECT id FROM $level) AND e.group_id IN (FROM $ungrouped)")
    run("INSERT INTO _changed SELECT s.position FROM states s WHERE s.id IN (SELECT id FROM _through) AND s.position NOT IN (SELECT _position FROM _changed)")
    return BitSet(run("SELECT _position FROM _changed")._position)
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
function place!(run, stage, file, order::ViewOrder, items::Vector{Tuple{ListKey,Int32}}, states)::Bool
    lists = unique(first.(items))
    numbers = Dict(at => l for (l, at) in enumerate(lists))
    blocks = [get!(Vector{OrderBlock}, order.lists, at) for at in lists]
    foreach(found -> isempty(found) && push!(found, new_block!(order, Int32[])), blocks)
    function sorted(rows)
        stage("_placed", (; _list=first.(rows), _position=last.(rows)))
        found = run("""
            SELECT _list, _position FROM _placed JOIN (SELECT id AS _id, position AS _at FROM states) ON _at = _position
            LEFT JOIN items ON items.id = _id ORDER BY _list, $(sort_sql(states))
            """)
        return collect(zip(found._list, found._position))
    end
    ## Each new item among the first items of the blocks: its block is the one that starts before it.
    new = Tuple{Int,Int}[(numbers[at], n) for (at, n) in items]
    starts = Dict{Tuple{Int,Int},Int}((l, Int(abs(first(block_keys(file, order, block))))) => b
        for (l, found) in enumerate(blocks) for (b, block) in enumerate(found) if block.count > 0)
    ranked = sorted([collect(keys(starts)); new])
    length(ranked) == length(starts) + length(new) || return false
    home, list, at = Dict{Tuple{Int,Int},Int}(), 0, 1
    for x in ranked
        x[1] == list || ((list, at) = (x[1], 1))
        haskey(starts, x) ? (at = starts[x]) : (home[x] = at)
    end
    ## The items of these blocks with the new ones, in order.
    touched = Dict{Tuple{Int,Int},Vector{Int32}}((l, b) => Int32[] for ((l, _), b) in home)
    2length(touched) > max(sum(length, blocks), 8) && return false
    for (l, b) in keys(touched), n in block_keys(file, order, blocks[l][b])
        home[(l, Int(n))] = b
    end
    ranked = sorted(collect(keys(home)))
    length(ranked) == length(home) || return false
    foreach(((l, n),) -> push!(touched[(l, home[(l, n)])], Int32(n)), ranked)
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
# The bookkeeper has the orders saved once no work remains: while work runs, each batch of new items
# would write most blocks again, and a session that does not close loses the orders anyway.

# The entry of `order` in the database `orders`: its number and its length, then what `load_order!`
# reads.
function encode_order(file::CatalogFile, order::ViewOrder, changed::Vector{Int32})::Vector{UInt8}
    io = Bytes()
    write(io, order.number, order.total, order.next)
    encode(io, file, String, order.key)
    encode(io, file, Vector{String}, order.expanded)
    encode(io, file, Vector{Int32}, changed)
    name((parent, variant)) = (encode(io, file, Union{Nothing,String}, parent === missing ? nothing : parent); encode(io, file, String, variant))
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
    read(io, Int32), read(io, Int)
    order.next, order.key = read(io, Int32), decode(io, file, String)
    order.expanded = decode(io, file, Vector{String})
    union!(order.changed, decode(io, file, Vector{Int32}))
    name() = (something(decode(io, file, Union{Nothing,String}), missing), decode(io, file, String))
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
    save_orders!(workspace, file; closing=false)

Internal. Write to `catalog.lmdb` the blocks that changed in the order of each view, which then leave
memory, and delete the orders of the views that the workspace no longer has. When the workspace closes, each order also saves the
items that changed since the last read of its view, for the next session to move.
"""
function save_orders!(workspace::Workspace, file::CatalogFile; closing::Bool=false)::Nothing
    @atomic file.orders_changed = false
    present = @lock workspace.views.lock Set(keys(workspace.views.views))
    views = @lock workspace.trees copy(filter!(found -> found.first in present, workspace.trees[].views))
    written, freed, entries = Tuple{ViewOrder,OrderBlock,Vector{Int32}}[], UInt64[], Pair{String,Vector{UInt8}}[]
    for (id, order) in views
        @lock order.lock begin
            changed = @lock workspace.trees order.stale ? nothing : collect(Int32, order.changed)
            (order.unsaved || closing && (changed === nothing || !isempty(changed))) || continue
            order.saved && changed !== nothing && load_order!(file, id, order)
            order.unsaved = false
            ## An order without a key, or that the next read makes again, is not worth keeping.
            (changed === nothing || order.key === nothing || order.given !== nothing) && (delete!(views, id); continue)
            for blocks in values(order.lists), block in blocks
                block.keys === nothing || (block.saved = true; push!(written, (order, block, block.keys)))
            end
            append!(freed, (block_key(order, n) for n in order.freed))
            empty!(order.freed)
            push!(entries, id => encode_order(file, order, changed))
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
    for (order, block, keys) in written
        @lock order.lock block.keys === keys && (block.keys = nothing)
    end
    return nothing
end
