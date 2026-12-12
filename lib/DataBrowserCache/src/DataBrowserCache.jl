"""
The stores that keep the results of computations, `MemoryStore` and `DuckDBStore`, and the query
of the metadata of items, `query_items`.
"""
module DataBrowserCache

import DataBrowserAPI
using DataBrowserAPI: metadata_dict, id, metadata
using DataBrowserAPI: @timed_dbg

using DuckDB
using OrderedCollections: OrderedDict
using DBInterface
import Tables
using Serialization
using Dates
import StructUtils

include("cache_buffer.jl")
include("MemoryStore.jl")
include("DuckDBStore.jl")
include("query.jl")

export MemoryStore,
    DuckDBStore,
    ProjectCacheSchemaError,
    query_items,
    set_cache_memory_limit!

end
