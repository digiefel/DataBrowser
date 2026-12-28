"""
The workspace without its GUI: the catalog, the tables of the items, computations and values;
the engine, which runs the computations; and the lifecycle of the workspace over them and the
`DataBrowserCache` stores.
"""
module DataBrowserCore

using DataBrowserAPI
using DataBrowserAPI: @timed_dbg
using DataBrowserAPI: ProjectConfig
import DataBrowserAPI: Command, commands, Start, Stop, Computation, computation, inputs, evaluate, last_execution

include("Computation.jl")
include("CodeRevisions.jl")
include("Interrupts.jl")
include("Workspace.jl")

using .Workspace:
    open_workspace,
    close_workspace!,
    wait_workspace_idle!,
    workspace_status,
    query,
    select!,
    selection,
    TablePart,
    Tag,
    tags,
    tag!,
    untag!,
    MetadataTable,
    TreeView,
    SmartView,
    TableView,
    ImageView,
    TextView,
    PageView,
    StructureView,
    CodeView,
    CodePart,
    code_parts,
    as_code,
    modules,
    ViewHandle,
    views,
    visualize!,
    unvisualize!,
    ClientView,
    describe_view!,
    send,
    messages,
    run_output!,
    stop_output!,
    run_command,
    subscribe,
    request,
    write!,
    item_address

export Command,
    Start,
    Stop,
    commands,
    Computation,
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
    query,
    select!,
    selection,
    ProjectConfig,
    TablePart,
    Tag,
    tags,
    tag!,
    untag!,
    MetadataTable,
    TreeView,
    SmartView,
    TableView,
    ImageView,
    TextView,
    PageView,
    StructureView,
    CodeView,
    modules,
    ViewHandle,
    views,
    visualize!,
    unvisualize!,
    ClientView,
    describe_view!,
    send,
    messages,
    run_output!,
    stop_output!,
    run_command,
    subscribe,
    write!,
    item_address

# The module of the workspace, whose public names a package of views, such as DataBrowserPlots, calls.
public Workspace
# What a package adds methods to, and calls, to put views into the code.
public CodePart, code_parts, as_code

include("Precompile.jl")

end
