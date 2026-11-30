using CSV
using DataFrames: DataFrame, nrow
using Grafico: @plot, mapping, visual

# A project for the precompile workload, on the CSV files of `PRECOMPILE_FIXTURES`. The functions of
# a user's project compile when the project first runs; this project runs the package code around
# them: the source, read, process, analyze, the groups and the cache.
function _precompile_project()
    project = define_project("Precompile")
    register_item!(project, :iv;
        detect=file -> endswith(file.filename, ".csv"),
        read=file -> DataFrame(CSV.File(file.filepath; ntasks=1)),
        label=(data, metadata) -> metadata[:filename],
        process=function (input, metadata)
            data = copy(input)
            data.engine_warm = data.Current_A ./ max.(abs.(data.VoltageHigh_V), 1e-12)
            return data
        end,
        analyze=(data, metadata) -> Dict{Symbol,Any}(:rows => nrow(data)),
        ## Two levels of groups, as a lab's chips and devices, so that the groups are kept too.
        collection=(data, metadata) -> (; chip=first(split(metadata[:filename], '_')), device=metadata[:filename]),
    )
    return project
end

const PRECOMPILE_FIXTURES = joinpath(@__DIR__, "..", "test", "fixtures", "TASE")

# Serve `workspace` with the views of `open_browser`, and send the server one message of each kind
# that DataBrowserLive sends: when it opens, while the workspace works, and as a person selects,
# expands, scrolls and sorts. So the first replies to the application come from compiled code.
# `ids` are the items of the workspace.
function _precompile_browser(workspace, ids)::Nothing
    ## The views of `open_browser`, whose code `precompile` compiles without starting the application.
    visualize!(workspace, TreeView(); id="tree")
    visualize!(workspace, TableView(); id="table")
    visualize!(workspace, PlotView(); id="plot")
    visualize!(workspace, ValueView(); id="value")
    precompile(open_browser, (typeof(workspace),))
    first_ids = first(ids, 2)
    messages = Dict{String,Any}[
        Dict("op" => "hello"),
        (Dict("op" => "subscribe", "address" => address) for address in
            ("views", "layout", "status", "failed", "inbox", "view/tree/input/items", "view/tree/output/selection",
             "view/tree/state/expanded", "view/table/input/rows", "view/value/input/items"))...,
        (Dict("op" => "read", "address" => address) for address in
            ("layout", "views", "status", "types", "view/tree/state/scrollTop", "view/tree/state/expanded",
             "view/tree/state/failed", "view/tree/output/selection", "view/table/state/scrollTop",
             "view/value/state/image", "view/value/state/expanded", "view/plot/state/plots",
             "view/plot/state/plot"))...,
        Dict("op" => "read", "address" => "timeline", "columns" => ["time", "reads"]),
        Dict("op" => "read", "address" => "errors", "rows" => [0, 10], "columns" => ["id", "call", "summary"]),
        Dict("op" => "read", "address" => "failed", "rows" => [0, 0]),
        Dict("op" => "read", "address" => "inbox", "rows" => [0, 24]),
        Dict("op" => "read", "address" => "view/tree/input/items", "rows" => [0, 99]),
        Dict("op" => "write", "address" => "view/tree/state/expanded", "value" => String[]),
        Dict("op" => "write", "address" => "view/tree/output/selection", "value" => first_ids),
        Dict("op" => "read", "address" => "view/tree/input/items", "rows" => [0, 2], "columns" => ["id"]),
        Dict("op" => "read", "address" => "view/tree/input/items", "rows" => [0, 20], "columns" => ["label"]),
        Dict("op" => "write", "address" => "view/tree/state/scrollTop", "value" => 0),
        Dict("op" => "read", "address" => "view/table/input/rows", "rows" => [0, 0]),
        Dict("op" => "read", "address" => "view/table/input/rows", "rows" => [0, 50], "columns" => ["id", "readiness", "label"]),
        Dict("op" => "write", "address" => "view/table/state/sortBy", "value" => "label"),
        Dict("op" => "write", "address" => "view/table/state/descending", "value" => true),
        Dict("op" => "read", "address" => "view/value/input/items", "rows" => [0, 20], "columns" => ["id", "label"]),
        (Dict("op" => "read", "address" => "view/value/input/items", "path" => [id], "rows" => [0, 0],
            "ranges" => [[0, 0]], "range" => [0, 0], "fields" => [0, 0]) for id in first_ids)...,
    ]
    server = serve(workspace)
    found = joinpath(workspace.folder, SOCKET_FILENAME)
    socket = Sockets.connect(read(found, String))
    ## A server that stops answering ends the workload with an error, rather than precompilation
    ## waiting for ever.
    timer = Timer(_ -> close(socket), 60)
    asked = 0
    for message in messages
        message["op"] == "read" && (message["request"] = (asked += 1))
        bytes = MsgPack.pack(message)
        write(socket, htol(UInt32(length(bytes))), bytes)
    end
    ## Each read gets one reply: its value or an error. Revisions of the subscriptions come between.
    answered = 0
    while answered < asked
        reply = MsgPack.unpack(read(socket, ltoh(read(socket, UInt32))))
        reply["op"] in ("read", "error") && get(reply, "request", nothing) !== nothing && (answered += 1)
    end
    close(timer)
    close(socket)
    close(server)
    ## The task of `serve` ends once `close` has ended its `accept`, and removes the file last.
    timedwait(() -> !isfile(found), 10)
    return nothing
end

# Open a plot window that draws a plot of the selected items, as DataBrowserLive does, so that the
# first plot of a session comes from compiled code.
function _precompile_plot(workspace)::Nothing
    plot = @plot mapping(:data.Current_A => "Current (A)", :data.VoltageHigh_V; color = :filename) begin
        visual(WgpuMakie.Makie.Scatter; markersize = 4)
    end
    visualize!(workspace, PlotView(plot); id="plot")
    windows = DataBrowserPlots.plot_windows(workspace)
    DataBrowserCore.request(windows, "plot/precompile", "plot.open", Dict("view" => "plot", "width" => 600, "height" => 400))
    state() = first(read(windows, "plot/precompile/status").fields).value
    timedwait(() -> state() != "loading", 120)
    state() == "drawn" || error("The plot window of the precompile workload is '$(state())'")
    read(windows, "plot/precompile/output")
    close(windows)
    return nothing
end

# Open a workspace of the precompile project on the fixtures, read its processed items, select
# every item, serve it as `open_browser` does and draw a plot; then open it again from the cache.
function _precompile_engine()::Nothing
    project = _precompile_project()
    # A workspace keeps its catalog and its settings beside the active environment, which is the
    # user's, and so does the project with its results: a temporary environment keeps them away from
    # the user's files.
    environment = Base.active_project()
    mktempdir() do folder
        Base.set_active_project(joinpath(folder, "Project.toml"))
        project.values = joinpath(folder, "values.duckdb")
        workspace = open_workspace(project, PRECOMPILE_FIXTURES)
        wait_workspace_idle!(workspace)
        workspace_status(workspace)
        ids = query_items(workspace)
        items(select(workspace, ids))
        select!(workspace, ids)
        selection(workspace)
        _precompile_browser(workspace, ids)
        select!(workspace, filter(endswith(".csv"), ids)[1:2])
        _precompile_plot(workspace)
        close_workspace!(workspace)
        # Open the folder again: now the items come from the cache.
        workspace = open_workspace(project, PRECOMPILE_FIXTURES)
        wait_workspace_idle!(workspace)
        items(select(workspace, query_items(workspace)))
        close_workspace!(workspace)
        Base.set_active_project(environment)
    end
    return nothing
end

# The workload logs nothing, so that its lines do not show among the output of precompilation.
@compile_workload Base.CoreLogging.with_logger(_precompile_engine, Base.CoreLogging.NullLogger())
