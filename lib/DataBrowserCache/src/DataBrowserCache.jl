"""
The stores that keep the results of computations, `MemoryCache` and `DuckDBStore`, and the tables
of the items that `query` reads.
"""
module DataBrowserCache

import DataBrowserAPI
using DataBrowserAPI: metadata_dict, id, metadata
using DataBrowserAPI: @timed_dbg

using DuckDB
using OrderedCollections: OrderedDict
using DBInterface
using DataFrames: DataFrame
import Tables
using Serialization
using Dates
import StructUtils

include("KeyedValues.jl")
include("append.jl")
include("cache_buffer.jl")
include("MemoryCache.jl")
include("DuckDBStore.jl")
include("query.jl")

export MemoryCache,
    DuckDBStore,
    ProjectCacheSchemaError,
    query,
    read_tables,
    checkpoint!,
    set_cache_memory_limit!

end
