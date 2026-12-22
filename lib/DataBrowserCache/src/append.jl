# Writing rows to DuckDB
#
# DuckDB takes rows in *chunks*, blocks of up to 2,048 rows that hold the cells of each column in a
# *vector*, one array for each column. `append!` copies Julia columns into the vectors of one chunk,
# hands the chunk to DuckDB when it is full, and fills it again:
#
# ```text
#   columns given to append!               chunk
#
#   ids         ["a", "b", "c"]        ┌ vector 1  "a"  "b"  "c"
#   lengths     [0.5, missing, 2.0]    │ vector 2  0.5   –   2.0    and a bit for each cell: is it NULL?
#   tags        [["x", "y"], [], ["z"]]└ vector 3  2 from 0, 0 from 2, 1 from 2
#                                                  └ vector of the elements  "x"  "y"  "z"
# ```
#
# A column of numbers is copied as a whole, and a list, a struct or a map takes further vectors for its
# parts, so every type that DuckDB nests is written in the same way.
#
# TODO(maintenance): uses the C interface of DuckDB through DuckDB.jl. Its own `append` writes one cell
# at a time, cuts strings in lists that are not ASCII, and has no structs and no maps.

"""
    ChunkAppender(connection, table; schema=nothing)
    ChunkAppender(connection, sql, columns::NamedTuple)

Adds the rows given to `append!` to the table `table`, which is in the schema `schema` unless it is
temporary or in the main schema. With `sql`, it runs that `INSERT`, `DELETE` or `UPDATE` on them
instead: `sql` reads them as the table `given`, whose columns have the names and element types of `columns`.
[`_append`](@ref) makes one and closes it.
"""
mutable struct ChunkAppender
    const handle::DuckDB.duckdb_appender
    const chunk::DuckDB.duckdb_data_chunk
    const kinds::Vector{DuckDB.DUCKDB_TYPE}
    ## The number of rows in `chunk`.
    count::Int
end

function ChunkAppender(connection::DuckDB.Connection, table::AbstractString; schema::Union{Nothing,AbstractString}=nothing)::ChunkAppender
    handle = Ref{DuckDB.duckdb_appender}(C_NULL)
    _appended(DuckDB.duckdb_appender_create(connection.handle, something(schema, C_NULL), table, handle), handle[])
    count = Int(DuckDB.duckdb_appender_column_count(handle[]))
    return ChunkAppender(handle[], [DuckDB.duckdb_appender_column_type(handle[], i) for i in 1:count])
end

function ChunkAppender(connection::DuckDB.Connection, sql::AbstractString, columns::NamedTuple)::ChunkAppender
    types = [DuckDB.duckdb_create_logical_type(_kind(eltype(column))) for column in columns]
    names, handle = String[String(name) for name in keys(columns)], Ref{DuckDB.duckdb_appender}(C_NULL)
    state = GC.@preserve names DuckDB.duckdb_appender_create_query(connection.handle, sql, length(types), types, "given",
        Cstring[Base.unsafe_convert(Cstring, name) for name in names], handle)
    _appended(state, handle[])
    return ChunkAppender(handle[], types)
end

_kind(::Type{T}) where {T} = only(kind for (kind, type) in DuckDB.JULIA_TYPE_MAP if type === T && kind != DuckDB.DUCKDB_TYPE_ENUM)

# An appender whose chunk has columns of the types `types`, which are destroyed.
function ChunkAppender(handle::DuckDB.duckdb_appender, types::Vector{DuckDB.duckdb_logical_type})::ChunkAppender
    chunk, kinds = DuckDB.duckdb_create_data_chunk(types, length(types)), DuckDB.duckdb_get_type_id.(types)
    foreach(type -> DuckDB.duckdb_destroy_logical_type(Ref(type)), types)
    return ChunkAppender(handle, chunk, kinds, 0)
end

# Throw the error of the appender `handle` when one of its calls returned another `state` than success.
function _appended(state::DuckDB.duckdb_state, handle::DuckDB.duckdb_appender)::Nothing
    state == DuckDB.DuckDBSuccess && return nothing
    failure = DuckDB.duckdb_appender_error_data(handle)
    message = unsafe_string(DuckDB.duckdb_error_data_message(failure))
    DuckDB.duckdb_destroy_error_data(Ref(failure))
    error("DuckDB could not append rows: $message")
end

"""
    _append(emit, connection, table; schema=nothing)
    _append(emit, connection, sql, columns::NamedTuple)
    _append(connection, table, columns; schema=nothing)
    _append(connection, sql, columns::NamedTuple)

Write rows to a table, or run `sql` on them, as [`ChunkAppender`](@ref) describes: those that `emit(rows)`
gives to `append!(rows, columns, count)`, or all those of `columns`.
"""
function _append(emit::Function, connection::DuckDB.Connection, target...; schema...)::Nothing
    rows = ChunkAppender(connection, target...; schema...)
    try
        emit(rows)
        _append_chunk!(rows)
        ## As in `_run`: the garbage collector may run while the rows are written.
        _appended((@ccall gc_safe=true DuckDB.libduckdb.duckdb_appender_flush(
            rows.handle::DuckDB.duckdb_appender)::DuckDB.duckdb_state), rows.handle)
    finally
        DuckDB.duckdb_destroy_data_chunk(Ref(rows.chunk))
        DuckDB.duckdb_appender_destroy(Ref(rows.handle))
    end
    return nothing
end
_append(connection::DuckDB.Connection, table::AbstractString, columns::Tuple; schema...)::Nothing =
    _append(rows -> append!(rows, columns, length(first(columns))), connection, table; schema...)
_append(connection::DuckDB.Connection, sql::AbstractString, columns::NamedTuple)::Nothing =
    isempty(first(columns)) ? nothing : _append(rows -> append!(rows, columns, length(first(columns))), connection, sql, columns)

function _append_chunk!(rows::ChunkAppender)::Nothing
    rows.count == 0 && return nothing
    DuckDB.duckdb_data_chunk_set_size(rows.chunk, rows.count)
    _appended((@ccall gc_safe=true DuckDB.libduckdb.duckdb_append_data_chunk(
        rows.handle::DuckDB.duckdb_appender, rows.chunk::DuckDB.duckdb_data_chunk)::DuckDB.duckdb_state), rows.handle)
    DuckDB.duckdb_data_chunk_reset(rows.chunk)
    rows.count = 0
    return nothing
end

"""
    append!(rows::ChunkAppender, columns, count)

Append `count` rows, whose cells are in `columns`, one vector for each column of the table. A cell
that is `missing` or `nothing` becomes `NULL`.
"""
function Base.append!(rows::ChunkAppender, @nospecialize(columns), count::Int)::ChunkAppender
    done = 0
    while done < count
        rows.count == DuckDB.VECTOR_SIZE && _append_chunk!(rows)
        added = min(count - done, Int(DuckDB.VECTOR_SIZE) - rows.count)
        for (i, kind) in enumerate(rows.kinds)
            _fill_part!(DuckDB.duckdb_data_chunk_get_vector(rows.chunk, i), kind, rows.count, columns[i], done, added)
        end
        rows.count += added
        done += added
    end
    return rows
end

# Write the `count` cells of `column` after the first `done` to `vector`, after its first `at` cells. A
# function of its own, compiled for the type of `column`.
function _fill_part!(vector::DuckDB.duckdb_vector, kind::DuckDB.DUCKDB_TYPE, at::Int, column::AbstractVector, done::Int, count::Int)::Nothing
    T = _cell_type(eltype(column))
    _check_kind(kind, T)
    return _fill!(vector, at, view(column, done+1:done+count), T)
end

# DuckDB does not check the size of the numbers that are written to its memory.
_check_kind(_, ::Type)::Nothing = nothing
_check_kind(_, ::Type{Union{}})::Nothing = nothing
_check_kind(kind::DuckDB.DUCKDB_TYPE, ::Type{T}) where {T<:Union{Number,Date,DateTime}} =
    get(DuckDB.JULIA_TYPE_MAP, kind, Nothing) === T || error("a column of $T does not fit a DuckDB column of the type $kind")

# The type of the cells of a column with the element type `T` that are not `NULL`.
_cell_type(::Type{T}) where {T} = Base.typesplit(T, Union{Missing,Nothing})
_null(cell)::Bool = cell === missing || cell === nothing

_fill!(vector::DuckDB.duckdb_vector, at::Int, cells::AbstractVector)::Nothing = _fill!(vector, at, cells, _cell_type(eltype(cells)))

function _fill!(vector::DuckDB.duckdb_vector, at::Int, cells::AbstractVector, ::Type{T})::Nothing where {T<:Union{Number,Date,DateTime}}
    data = Ptr{_stored_type(T)}(DuckDB.duckdb_vector_get_data(vector))
    for (i, cell) in enumerate(cells)
        _null(cell) ? _set_null!(vector, at + i) : unsafe_store!(data, _stored(cell), at + i)
    end
    return nothing
end

# A number as DuckDB keeps it in its vectors: the days of a date and the microseconds of a time since 1970.
_stored(cell::Number) = cell
_stored(cell::Date) = Dates.value(cell - Date(1970))
_stored(cell::DateTime) = Dates.value(cell - DateTime(1970)) * 1000
_stored_type(::Type{T}) where {T} = T
_stored_type(::Type{Date}) = Int32
_stored_type(::Type{DateTime}) = Int64

# A string that is not valid UTF-8 becomes `NULL`, as DuckDB takes no other text.
_fill!(vector::DuckDB.duckdb_vector, at::Int, cells::AbstractVector, ::Type{<:AbstractString})::Nothing = _fill_text!(vector, at, cells)
_fill!(vector::DuckDB.duckdb_vector, at::Int, cells::AbstractVector, ::Type{Vector{UInt8}})::Nothing = _fill_text!(vector, at, cells)
function _fill_text!(vector::DuckDB.duckdb_vector, at::Int, cells::AbstractVector)::Nothing
    for (i, cell) in enumerate(cells)
        _null(cell) ? _set_null!(vector, at + i) : _set_text!(vector, at + i, cell)
    end
    return nothing
end
_set_text!(vector, row::Int, text::AbstractString) = _set_text!(vector, row, String(text))
_set_text!(vector, row::Int, text::Union{String,Vector{UInt8}}) =
    DuckDB.duckdb_vector_assign_string_element_len(vector, row, text, sizeof(text))

# The vector of a list holds where its elements start in the vector of the elements, and their number.
function _fill!(vector::DuckDB.duckdb_vector, at::Int, cells::AbstractVector, ::Type{<:AbstractVector})::Nothing
    first = Int(DuckDB.duckdb_list_vector_get_size(vector))
    last = first + sum(cell -> _null(cell) ? 0 : length(cell), cells; init=0)
    DuckDB.duckdb_list_vector_reserve(vector, last)
    DuckDB.duckdb_list_vector_set_size(vector, last)
    places, elements = Ptr{NTuple{2,UInt64}}(DuckDB.duckdb_vector_get_data(vector)), DuckDB.duckdb_list_vector_get_child(vector)
    for (i, cell) in enumerate(cells)
        if _null(cell)
            _set_null!(vector, at + i)
        else
            unsafe_store!(places, (first, length(cell)), at + i)
            isempty(cell) || _fill!(elements, first, cell)
            first += length(cell)
        end
    end
    return nothing
end

# A map is a list of its entries, and an entry a struct of a key and a value.
_fill!(vector::DuckDB.duckdb_vector, at::Int, cells::AbstractVector, ::Type{<:AbstractDict})::Nothing =
    _fill!(vector, at, [_null(cell) ? missing : collect(cell) for cell in cells])

# A struct has a vector for each of its fields. `NULL` has a `NULL` in each of them.
function _fill!(vector::DuckDB.duckdb_vector, at::Int, cells::AbstractVector, ::Type{<:Union{NamedTuple,Pair}})::Nothing
    known = findfirst(!_null, cells)
    known === nothing && return _fill!(vector, at, cells, Union{})
    for i in 1:nfields(cells[known])
        _fill!(DuckDB.duckdb_struct_vector_get_child(vector, i), at, [_null(cell) ? missing : getfield(cell, i) for cell in cells])
    end
    foreach(i -> _null(cells[i]) && _set_null!(vector, at + i), eachindex(cells))
    return nothing
end

# Cells that are all `NULL`, in a column of any type.
function _fill!(vector::DuckDB.duckdb_vector, at::Int, cells::AbstractVector, ::Type{Union{}})::Nothing
    foreach(i -> _set_null!(vector, at + i), eachindex(cells))
    type = DuckDB.duckdb_vector_get_column_type(vector)
    fields = DuckDB.duckdb_get_type_id(type) == DuckDB.DUCKDB_TYPE_STRUCT ? Int(DuckDB.duckdb_struct_type_child_count(type)) : 0
    DuckDB.duckdb_destroy_logical_type(Ref(type))
    foreach(i -> _fill!(DuckDB.duckdb_struct_vector_get_child(vector, i), at, cells, Union{}), 1:fields)
    return nothing
end

function _set_null!(vector::DuckDB.duckdb_vector, row::Int)::Nothing
    DuckDB.duckdb_vector_ensure_validity_writable(vector)
    @ccall DuckDB.libduckdb.duckdb_validity_set_row_invalid(
        DuckDB.duckdb_vector_get_validity(vector)::Ptr{UInt64}, (row - 1)::UInt64)::Cvoid
    return nothing
end
