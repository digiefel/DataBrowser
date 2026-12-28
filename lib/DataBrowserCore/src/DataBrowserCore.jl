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
    run_command,
    subscribe,
    write!,
    item_address

# The type of a workspace. DataBrowser exports it to the scripts of a project.
public Workspace
# What a package adds methods to, and calls, to put views into the code.
public CodePart, code_parts, as_code

include("Precompile.jl")

end
