"""
Headless workspace engine: the catalog of rows and jobs, and the workspace lifecycle over it and
the `DataBrowserCache` store.
"""
module DataBrowserCore

using DataBrowserAPI
using DataBrowserSources
using DataBrowserAPI: @timed_dbg
import DataBrowserAPI: Computation, computation, inputs, evaluate, last_execution

include("Catalogs.jl")
include("Computation.jl")
include("CodeRevisions.jl")
include("Workspace.jl")

using .Workspace:
    open_workspace,
    close_workspace!,
    wait_workspace_idle!,
    workspace_status,
    query_items,
    select!,
    select,
    selection,
    Selection,
    unnest,
    materialize_items,
    Tag,
    tags,
    tag!,
    untag!,
    TableView,
    TreeView,
    ValueView,
    TerminalView,
    AllItems,
    visualize!,
    subscribe,
    scan,
    write!

export Computation,
    ComputationExecution,
    last_execution,
    cache_info,
    computation,
    inputs,
    evaluate,
    open_workspace,
    close_workspace!,
    wait_workspace_idle!,
    workspace_status,
    query_items,
    select!,
    select,
    selection,
    Selection,
    unnest,
    materialize_items,
    Tag,
    tags,
    tag!,
    untag!,
    TableView,
    TreeView,
    ValueView,
    TerminalView,
    AllItems,
    visualize!,
    subscribe,
    scan,
    write!

end
