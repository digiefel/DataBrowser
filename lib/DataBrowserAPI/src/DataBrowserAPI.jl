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
include("project_config.jl")
include("metadata_types.jl")
include("source_contract.jl")
include("item_contract.jl")
include("computation_contract.jl")
include("storage_contract.jl")
include("pipeline_contract.jl")
include("view_contract.jl")
include("code_contract.jl")
include("command_contract.jl")
include("timing_debug.jl")
include("errors.jl")

# A project adds methods to these functions for its own types, and the engine calls them on abstract
# types. With Julia's default limit, the engine's calls are compiled for the few methods that exist
# when the package precompiles, and each method that a project adds makes that code compile again
# when the project loads: hundreds of functions, seconds at the first opening of a workspace. With a
# limit of one method, Julia compiles these calls once, as calls that find their method when they run.
Base.Experimental.@max_methods 1 function id end
Base.Experimental.@max_methods 1 function label end
Base.Experimental.@max_methods 1 function data end
Base.Experimental.@max_methods 1 function metadata end
Base.Experimental.@max_methods 1 function members end
Base.Experimental.@max_methods 1 function groups end
Base.Experimental.@max_methods 1 function fingerprint end
Base.Experimental.@max_methods 1 function eager end
Base.Experimental.@max_methods 1 function reconstruct end
Base.Experimental.@max_methods 1 function process end
Base.Experimental.@max_methods 1 function sources end
Base.Experimental.@max_methods 1 function storage end
Base.Experimental.@max_methods 1 function watch_source end
Base.Experimental.@max_methods 1 function open_source end

export AbstractProject,
    ProjectConfig,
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
    client_states,
    calls,
    code,
    widget,
    choices,
    output,
    AbstractDataView,
    ViewInput,
    ViewOutput,
    SelectionOutput,
    Command,
    commands

end
