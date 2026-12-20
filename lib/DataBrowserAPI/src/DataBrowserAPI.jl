"""
The types and functions that connect projects, sources and stores to the workspace.

A project defines methods of `read` and `process` for its item types, a source reports its source
items with `watch_source`, and a store saves the results of the workspace. `DataBrowserCore` calls these
functions. `DataBrowserSources`, `DataBrowserCache`, `DataBrowserRecipes` and `DataBrowserPlots`
define methods of them, as a project does.
"""
module DataBrowserAPI

using Dates

# A project reads a source item with a method of `Base.read`, the function that Julia users know
# for reading files. Extending it keeps `using DataBrowser` from hiding `Base.read` behind a
# function of the same name.
import Base: read

include("project_contract.jl")
include("metadata_types.jl")
include("source_contract.jl")
include("item_contract.jl")
include("computation_contract.jl")
include("storage_contract.jl")
include("pipeline_contract.jl")
include("view_contract.jl")
include("timing_debug.jl")
include("errors.jl")

export AbstractProject,
    AbstractDataSource,
    AbstractDataSourceItem,
    AbstractDataItem,
    AbstractGroup,
    SourceGroup,
    SubItem,
    Selection,
    Computation,
    ComputationExecution,
    last_execution,
    computation,
    inputs,
    evaluate,
    AbstractStore,
    storage,
    stored_size,
    cache_info,
    open_source,
    close_source!,
    watch_source,
    items,
    fingerprint,
    process,
    eager,
    reconstruct,
    id,
    label,
    metadata,
    members,
    groups,
    select!,
    selection,
    AbstractView,
    kind,
    output,
    AbstractDataView,
    ViewInput,
    SelectedItems,
    FixedItems,
    Link,
    Computed,
    ViewOutput,
    SelectionOutput

end
