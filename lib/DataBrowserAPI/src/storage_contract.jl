"""
    AbstractStore

Supertype for stores: objects that save items so that the workspace can reuse them instead of
computing them again. A store saves at most one item per item type and key. The key is the
*revision* of the result: a 64-bit hash that identifies the result, not the id of an item. The same
key always means the same result, in any workspace and session, so several workspaces may share a
store, and a store may keep its items from one session to the next.

[`storage`](@ref) chooses the store for an item type, and the workspace calls the methods below.
A method with a default needs no definition.

# Interface

| Method                       | Default                        | Description |
|:-----------------------------|:-------------------------------|:------------|
| `write(store, key, item)`    |                                | Save `item` under its type and `key`, replacing the saved item with the same type and key. |
| `read(store, T, keys)`       |                                | Return a vector with a copy of the saved item of type `T` for each of `keys`, or `nothing` where there is none. |
| `read(store, T, key)`        | calls `read(store, T, [key])`  | Return a copy of the saved item of type `T` and key `key`. Throw a `KeyError` if there is none. |
| `haskey(store, T, key)`      |                                | Return whether an item of type `T` and key `key` is saved. |
| `delete!(store, T, key)`     |                                | Remove the saved item of type `T` and key `key`, if there is one. |
| `stored_size(store, T, key)` |                                | Return the size in bytes of the saved item. |
| `close(store)`               | does nothing                   | Release open files and connections. The workspace calls it when it closes. |

The workspace passes `write` the item that the project's code returned, and a store may keep `item`
itself. `read` returns copies, which the caller may modify without changing the saved item.
"""
abstract type AbstractStore end

function Base.read(store::AbstractStore, ::Type{T}, key::Integer)::T where {T}
    item = only(read(store, T, [key]))
    item === nothing && throw(KeyError(key))
    return item
end

Base.close(::AbstractStore) = nothing

"""
    storage(project, ::Type{T}, folder) -> Union{Nothing,AbstractStore}
    storage(::Type{T}) -> Union{Nothing,AbstractStore}

The store for computation results of type `T`: items, and any other value a computation returns.
`folder` is where the workspace saves its data: the [`project_folder`](@ref), or a temporary folder
that it deletes when it closes, if the project saves nothing (see [`ProjectConfig`](@ref)). A store
that writes files puts them there:

```julia
DataBrowserAPI.storage(::MyProject, ::Type{MyFit}, folder) = DuckDBStore(joinpath(folder, "fits.duckdb"))
```

The project form defaults to `storage(T)`, which gives `nothing`: the results of type `T` have no
store, and the workspace holds them in memory only while something still has to take them, such as
a `process` that waits to run or a view that shows them. It computes them again when something
needs them later. The workspace calls `storage` once for each result type each time it opens; when
it throws, the workspace warns and keeps the results of type `T` in memory until it closes.
"""
function storage end

storage(::AbstractProject, type::Type, _) = storage(type)
storage(::Type) = nothing

"""
    stored_size(store, T, key) -> Int

The size in bytes of the item of type `T` and key `key` that `store` saves. See [`AbstractStore`](@ref).
"""
function stored_size end

"""
    cache_info(workspace, computation) -> NamedTuple

Whether a current result is available from storage, without loading it or running the computation.
`cached` is a Boolean; `bytes` is its recorded stored size, or `nothing` when unavailable.
"""
function cache_info end
