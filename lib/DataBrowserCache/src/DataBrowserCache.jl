"""
The stores that keep the results of computations, `MemoryStore` and `DuckDBStore`, and the queries
of the metadata of items, `query_items` and `sorted_items`.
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
include("RecentValues.jl")
include("MemoryStore.jl")
include("DuckDBStore.jl")
include("query.jl")

export MemoryStore,
    DuckDBStore,
    ProjectCacheSchemaError,
    query_items,
    sorted_items,
    read_tables,
    checkpoint!,
    set_cache_memory_limit!

end
