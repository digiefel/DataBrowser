"""
    ItemTable(ids, labels, metadata)

A DuckDB table in memory of the items with the ids `ids`, for [`query_items`](@ref). It has the
columns `id`, `label` and one column for each `name => values` pair of `metadata`. Each value is in
its column as `StructUtils.lower` gives it, and `missing` is SQL `NULL`. A metadata name whose values
have several types, such as an `Int` and a `String`, is a column of text. `close(table)` frees it.
"""
struct ItemTable
    database::DuckDB.DB
end

function ItemTable(ids::AbstractVector{String}, labels::AbstractVector{String}, metadata::AbstractVector{<:Pair{Symbol}})
    saved = [name => Any[_saved(x) for x in values] for (name, values) in metadata]
    ## The column type of each metadata name: the type of all its values, or else text.
    types = map(saved) do (_, values)
        found = unique(_saved_sql(x) for x in values if x !== missing)
        length(found) == 1 && only(found) !== nothing ? only(found) : issubset(found, ("BIGINT", "DOUBLE")) ? "DOUBLE" : "VARCHAR"
    end
    ## TODO(scale): fill the table with a DuckDB appender, without SQL text: making it takes about
    ## 9 µs per item, after each publish that a query follows.
    database = DuckDB.DB()
    DBInterface.execute(database, "CREATE TABLE items (id VARCHAR, label VARCHAR" *
        join(", $(_quote_identifier(String(name))) $type" for ((name, _), type) in zip(saved, types)) * ")")
    ## Each value goes in as the text that a cast to the type of its column reads.
    for part in Iterators.partition(eachindex(ids), 1000)
        DBInterface.execute(database, "INSERT INTO items VALUES " * join(map(part) do i
            cells = [_saved_text(ids[i]), _saved_text(labels[i])]
            for ((_, values), type) in zip(saved, types)
                x = values[i]
                push!(cells, x === missing ? "NULL" : type == "VARCHAR" && !(x isa AbstractString) ?
                    _saved_text(_saved_text(x)) : "CAST($(_saved_text(x)) AS $type)")
            end
            "(" * join(cells, ", ") * ")"
        end, ", "))
    end
    return ItemTable(database)
end

"""
    query_items(table::ItemTable, predicate) -> Vector{String}

The ids of the items of `table` that satisfy `predicate`, a SQL condition on its columns, such as
`"temperature > 300 AND sample = 'a'"`.
"""
query_items(table::ItemTable, predicate::AbstractString)::Vector{String} =
    String[String(x.id) for x in DBInterface.execute(table.database, "SELECT id FROM items WHERE $(predicate)")]

Base.close(table::ItemTable) = DBInterface.close!(table.database)
