using CSV
using DataFrames: DataFrame, nrow
using Grafico: @plot, binned, editor, mapping, visual
using WgpuMakie.Makie: Axis, Figure, Lines, Scatter, lines!

# A project for the precompile workload, on the CSV files of `PRECOMPILE_FIXTURES`. The functions of
# a user's project compile when the project first runs; this project runs the package code around
# them: the source, read, process, analyze, the groups and the cache.
function _precompile_project()
    project = define_project("Precompile"; sources=[PRECOMPILE_FIXTURES])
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
    register_plot!(project, :iv; label="Voltage",
        setup=(data, metadata) -> Figure(),
        draw=function (data, metadata, figure)
            axis = Axis(figure[1, 1]; xlabel="Current (A)")
            foreach(d -> lines!(axis, d.Current_A, d.VoltageHigh_V), data)
        end)
    return project
end

const PRECOMPILE_FIXTURES = joinpath(@__DIR__, "..", "test", "fixtures", "measurements")

# Serve `workspace` with the views of `open_browser`, and send the server one message of each kind
# that DataBrowserLive sends: when it opens, while the workspace works, and as the user selects,
# expands, scrolls and sorts. So the first replies to the application come from compiled code.
# `ids` are the items of the workspace.
function _precompile_browser(workspace, ids)::Nothing
    ## The views of `open_browser`, whose code `precompile` compiles without starting the application.
    ## A workspace that opens again already has them.
    setup_views!(workspace)
    precompile(open_browser, (typeof(workspace),))
    ## The first REPL in a window, and its relay.
    precompile(start!, (REPLs, String, Int, Int))
    precompile(join_relay, (HTTP.WebSockets.WebSocket,))
    first_ids = first(ids, 2)
    messages = Dict{String,Any}[
        (Dict("op" => "subscribe", "address" => address) for address in
            ("views", "clients/DataBrowserLive/layout", "status", "failed", "inbox", "views/tree/output", "views/tree/output/selection",
             "views/tree/state/expanded", "views/metadata/output", "views/data/output"))...,
        (Dict("op" => "read", "address" => address) for address in
            ("clients/DataBrowserLive/layout", "views", "status", "types", "views/tree/state/range", "views/tree/state/expanded",
             "views/tree/state/failed", "views/tree/output/selection", "views/metadata/state/range",
             "views/data/state/views",
             "views/plot/state/choice"))...,
        Dict("op" => "read", "address" => "timeline", "columns" => ["time", "reads"]),
        Dict("op" => "read", "address" => "errors", "range" => [0, 10], "columns" => ["id", "call", "summary"]),
        Dict("op" => "read", "address" => "failed", "range" => [0, 0]),
        Dict("op" => "read", "address" => "inbox", "range" => [0, 24]),
        Dict("op" => "read", "address" => "views/tree/output", "range" => [0, 99]),
        Dict("op" => "write", "address" => "views/tree/state/expanded", "value" => String[]),
        Dict("op" => "write", "address" => "views/tree/state/selection", "value" => first_ids),
        ## A part of the data of an item that the user selects, which the other windows highlight.
        Dict("op" => "write", "address" => "views/data/state/selection", "value" => Dict(first(filter(id -> endswith(id, ".csv"), ids)) => Any[[1, 2], ":"])),
        Dict("op" => "read", "address" => "views/tree/output", "range" => [0, 2], "columns" => ["id"]),
        Dict("op" => "read", "address" => "views/tree/output", "range" => [0, 20], "columns" => ["label"]),
        Dict("op" => "write", "address" => "views/tree/state/range", "value" => [0, 40]),
        Dict("op" => "read", "address" => "views/metadata/output", "range" => [0, 0]),
        Dict("op" => "read", "address" => "views/metadata/output", "range" => [0, 50], "columns" => ["id", "readiness", "label"]),
        Dict("op" => "write", "address" => "views/metadata/state/sort", "value" => "label DESC"),
        Dict("op" => "read", "address" => "views/metadata/state/sort"),
        Dict("op" => "read", "address" => "views/metadata/output", "range" => [0, 50], "columns" => ["id", "readiness", "label"], "sort" => "label DESC"),
        ## The SmartView: its items, then what it shows of each item, whole and as no part.
        Dict("op" => "read", "address" => "views/data/output"),
        (Dict("op" => "read", "address" => "views/data/output/$(DataBrowserCore.escape_word(id))") for id in first_ids)...,
        (Dict("op" => "read", "address" => "views/data/output/$(DataBrowserCore.escape_word(id))", "rows" => [0, 0],
            "ranges" => [[0, 0]], "range" => [0, 0], "fields" => [0, 0]) for id in first_ids)...,
        Dict("op" => "read", "address" => DataBrowserCore.item_address(first(filter(id -> endswith(id, ".csv"), ids))) * "/subitems"),
    ]
    ## A page gives each message a number, and a read the fields that name its part in `part`.
    for (id, message) in enumerate(messages)
        message["id"] = id
        message["op"] == "read" && (message["part"] = Dict{String,Any}(name => pop!(message, name) for name in collect(keys(message)) if !(name in ("op", "id", "address"))))
    end
    asked = count(message -> message["op"] == "read", messages)
    server = serve(workspace)
    HTTP.WebSockets.open(address(server)) do socket
        ## A server that stops answering ends the workload with an error, rather than precompilation
        ## waiting for ever.
        timer = Timer(_ -> close(socket), 60)
        foreach(message -> HTTP.WebSockets.send(socket, MsgPack.pack(message)), messages)
        ## Each read gets one answer: its value or an error. Revisions of the subscriptions come
        ## between. The fifth byte of a part is 1 in the last part of an answer.
        reads = Set(message["id"] for message in messages if message["op"] == "read")
        answered = 0
        while answered < asked
            part = HTTP.WebSockets.receive(socket)
            ltoh(reinterpret(UInt32, part[1:4])[1]) in reads && part[5] == 1 && (answered += 1)
        end
        ## The subitem of the selection is made by a job, which compiles once it ends.
        wait_workspace_idle!(workspace)
        close(timer)
    end
    close(server)
    return nothing
end

# Open a window of a plot with its plot editor, draw plots of the selected items in it as DataBrowserLive does, zoom
# them, and hide and show a layer of each, so that the first plot, zoom and edit of a session come from compiled code.
function _precompile_plot(workspace)::Nothing
    address = "views/plot/messages"
    state, drawn = Ref(""), Dict{Bool,Tuple{Int,Int}}()
    ## What the client gets: the status, and for the figure and the plot editor, its number and the number of its messages.
    given(message::DataBrowserPlots.Status) = state[] = message.state
    given((; editor, figure)::DataBrowserPlots.Draw) = drawn[editor] = (figure, first(get(drawn, editor, (0, 0))) == figure ? last(drawn[editor]) + 1 : 1)
    sends(window, message) = (window[address] =
        Dict("type" => string(nameof(typeof(message))), "fields" => Dict{String,Any}(String(name) => getfield(message, name) for name in fieldnames(typeof(message)))))
    ## Wait for a message of the figure or of the plot editor, and confirm it.
    function receive(window, editor)
        before = get(drawn, editor, (0, 0))
        timedwait(() -> get(drawn, editor, (0, 0)) != before, 60) === :ok || error("The precompile workload got no message for the figure")
        sends(window, DataBrowserPlots.Drawn(drawn[editor]...))
    end
    describe_view!(workspace, :grafico, [:limits => Dict{String,Any}(), :size => Int[], :plot_transition_s => nothing])
    for plot in (
        @plot(mapping(:data.Current_A => "Current (A)", :data.VoltageHigh_V; color = binned(:filename)), begin
            visual(Lines)
            visual(Scatter; markersize = 4)
        end),
        @plot(mapping(:data.Current_A, :data.VoltageHigh_V, :data.engine_warm), begin
            visual(Lines)
            visual(Scatter)
        end),
    )
        workspace.views["plot"] = GraficoView(plot)
        workspace["views/plot/input/items"] = "views/tree/output/selection"
        state[] = "loading"
        empty!(drawn)
        workspace["views/plot/state/size"] = [600, 400]
        window = DataBrowserCore.subscribe(given, workspace, address)
        sends(window, DataBrowserPlots.Open())
        timedwait(() -> state[] != "loading", 120)
        state[] == "drawn" || error("The window of the precompile workload is '$(state[])'")
        sends(window, DataBrowserPlots.Drawn(drawn[false]...))
        sends(window, DataBrowserPlots.ShowEditor(true))
        sends(window, DataBrowserPlots.ResizeEditor(300, 400))
        receive(window, true)
        ## The user moves the pointer over the figure and turns the wheel: see `web/page.js` of WgpuMakie.
        for event in ([2, 0, 300, 200], [9, 0, 0, 1])
            sends(window, DataBrowserPlots.Input(first(drawn[false]), collect(reinterpret(UInt8, Float64.(event)))))
        end
        receive(window, false)
        figure = window.host.plot.figure
        for visible in (false, true)
            @lock WgpuMakie.FIGURE_LOCK editor(figure)(Dict{String,Any}("cmd" => "set_layer_visible", "layer_id" => 1, "visible" => visible))
            receive(window, false)
        end
        ## The user drags a rectangle over the left half of a 2D plot, which selects rows of the items.
        for axis in filter(block -> block isa Axis, figure.content)
            (x, y), (width, height) = axis.finallimits[].origin, axis.finallimits[].widths
            workspace["views/plot/state/selection"] = Dict(DataBrowserPlots.place(axis) => [x, y, x + width / 2, y + height])
            timedwait(() -> !isempty(members(workspace["views/plot/output/selection"])), 60) === :ok || error("The rectangle of the precompile workload selects nothing")
        end
        close(window)
    end
    return nothing
end

# Show the code of the plot of the selected items, and the value of a variable in it, so that the first click on a variable
# of a plot does not wait for the compiler.
function _precompile_code(workspace)::Nothing
    workspace.views["plot"] = MakieView()
    workspace["views/plot/input/items"] = "views/tree/output/selection"
    views = Dict{String,DataBrowserCore.AbstractView}("2/axis" => SmartView())
    workspace.views["code"] = CodeView(; views)
    workspace["views/code/input/code"] = "views/plot/code"
    read(workspace, "views/code/output")
    isempty(read(workspace, "views/code/output/shown/2%2Faxis").shown.type) && error("The precompile workload got no value of a variable")
    return nothing
end

# Open a workspace of the precompile project on the fixtures, read its processed items, select
# every item, serve it as `open_browser` does and draw a plot; then open it again from the cache.
function _precompile_engine()::Nothing
    # A project keeps its saved data beside the active environment, which is the user's: a temporary
    # environment keeps it away from the user's files.
    # The load path is the temporary environment too: the code revision of a workspace reads the
    # Manifests of the load path to tell the user's code from libraries, and precompilation runs with
    # the load path of whichever project loads DataBrowser.
    environment, load_path = Base.active_project(), copy(LOAD_PATH)
    try
        mktempdir() do folder
            Base.set_active_project(joinpath(folder, "Project.toml"))
            append!(empty!(LOAD_PATH), ["@", "@stdlib"])
            project = _precompile_project()
            workspace = open_workspace(project)
            wait_workspace_idle!(workspace)
            workspace.status
            ids = sort!(keys(workspace.items))
            workspace.items[ids]
            _precompile_browser(workspace, ids)
            workspace["views/tree/state/selection"] = filter(endswith(".csv"), ids)[1:2]
            _precompile_plot(workspace)
            _precompile_code(workspace)
            close_workspace!(workspace)
            # Open the folder again: now the items come from the cache.
            workspace = open_workspace(project)
            wait_workspace_idle!(workspace)
            workspace.items[keys(workspace.items)]
            close_workspace!(workspace)
        end
    finally
        Base.set_active_project(environment)
        append!(empty!(LOAD_PATH), load_path)
    end
    return nothing
end

# The workload logs nothing, so that its lines do not show among the output of precompilation.
@compile_workload Base.CoreLogging.with_logger(_precompile_engine, Base.CoreLogging.NullLogger())
