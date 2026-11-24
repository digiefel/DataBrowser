"""
    query_items(ids, labels, metadata, predicate) -> Vector{String}

The ids among `ids` whose item satisfies `predicate`, a SQL condition on the columns `id`, `label`
and one column for each `name => values` pair of `metadata`, such as
`"temperature > 300 AND sample = 'a'"`. Each value is in its column as `StructUtils.lower` gives it
(see [`_saved`](@ref)), and `missing` is SQL `NULL`. A metadata name whose values have several
types, such as an `Int` and a `String`, is a column of text. The query runs on a DuckDB table in
memory, made for it.
"""
function query_items(ids::AbstractVector{String}, labels::AbstractVector{String},
        metadata::AbstractVector{<:Pair{Symbol}}, predicate::AbstractString)::Vector{String}
    saved = [name => Any[_saved(x) for x in values] for (name, values) in metadata]
    ## The column type of each metadata name: the type of all its values, or else text.
    types = map(saved) do (_, values)
        found = unique(_saved_sql(x) for x in values if x !== missing)
        length(found) == 1 ? only(found) : issubset(found, ("BIGINT", "DOUBLE")) ? "DOUBLE" : "VARCHAR"
    end
    database = DuckDB.DB()
    try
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
        return String[String(row.id) for row in DBInterface.execute(database, "SELECT id FROM items WHERE $(predicate)")]
    finally
        DBInterface.close!(database)
    end
end
