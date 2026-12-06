"""
The workspace without its GUI: the catalog, the tables of the items, computations and values;
the engine, which runs the computations; and the lifecycle of the workspace over them and the
`DataBrowserCache` stores.
"""
module DataBrowserCore

using DataBrowserAPI
using DataBrowserAPI: @timed_dbg
import DataBrowserAPI: Computation, computation, inputs, evaluate, last_execution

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
    selection,
    ItemTable,
    TablePart,
    unnest,
    Tag,
    tags,
    tag!,
    untag!,
    MetadataTable,
    TreeView,
    MetadataCondition,
    SortKeys,
    natural,
    alphabetic,
    magnitude,
    register_ordering,
    orderings,
    SmartView,
    TableView,
    ImageView,
    TextView,
    PageView,
    StructureView,
    AllItems,
    ViewHandle,
    views,
    visualize!,
    unvisualize!,
    subscribe,
    request,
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
    selection,
    ItemTable,
    TablePart,
    unnest,
    Tag,
    tags,
    tag!,
    untag!,
    MetadataTable,
    TreeView,
    MetadataCondition,
    SortKeys,
    natural,
    alphabetic,
    magnitude,
    register_ordering,
    orderings,
    SmartView,
    TableView,
    ImageView,
    TextView,
    PageView,
    StructureView,
    AllItems,
    ViewHandle,
    views,
    visualize!,
    unvisualize!,
    subscribe,
    write!

include("Precompile.jl")

end
