"""
The workspace without its GUI: the catalog, the tables of the items, computations and values;
the engine, which runs the computations; and the lifecycle of the workspace over them and the
`DataBrowserCache` stores.
"""
module DataBrowserCore

using DataBrowserAPI
import DataBrowserAPI: Command, commands, Run, Start, Stop, Computation, computation, inputs, evaluate, last_execution

include("Computation.jl")
include("CodeRevisions.jl")
include("Interrupts.jl")
include("Workspace.jl")

export Command,
    Run,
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
    query,
    selection,
    ProjectConfig,
    TablePart,
    Tag,
    MetadataTable,
    TreeView,
    SmartView,
    OnItems,
    TableView,
    ImageView,
    TextView,
    PageView,
    StructureView,
    CodeView,
    ViewHandle,
    ClientView,
    describe_view!,
    send,
    messages,
    run_command,
    subscribe,
    item_address

# The type of a workspace, which DataBrowser exports to the scripts of a project.
public Workspace
# What a package adds methods to, and calls, to put views into the code.
public CodePart, code_parts, as_code

include("Precompile.jl")

end
