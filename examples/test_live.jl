# A check of the runtime interface with a Julia WebSocket client:
#
#     julia --project=. --threads=auto examples/test_live.jl
#
# TODO: move this file to `test/` as a workload of the DataBrowser package.
using Test
using DataBrowser
import Arrow, HTTP, JSON
using CSV
using DataFrames: DataFrame

# The function of an input that is the result of a computation.
picked_count(picked) = (; count=[length(picked)])

@testset "the runtime interface over a WebSocket" begin
    # The workspace keeps `databrowser.toml` and `values.duckdb`, in the folder of the active environment: a
    # temporary one for this check.
    environment = Base.active_project()
    Base.set_active_project(joinpath(mktempdir(), "Project.toml"))
    project = define_project("RuntimeInterface")
    register_item!(project, :iv;
        detect=file -> endswith(file.filename, ".csv"),
        read=file -> DataFrame(CSV.File(file.filepath; ntasks=1)),
        label=(data, metadata) -> metadata[:filename],
    )
    workspace = open_workspace(project, joinpath(@__DIR__, "..", "test", "fixtures", "TASE"); cache=false)
    server = serve(workspace; port=0)
    try
        wait_workspace_idle!(workspace)
        ids = query_items(workspace)
        visualize!(workspace, TableView(); id="table")
        visualize!(workspace, TableView(; rows=Link("table", :selection)); id="linked")
        visualize!(workspace, TableView(; rows=Computed(picked_count, Link("table", :selection))); id="counted")
        HTTP.WebSockets.open("ws://" * HTTP.WebSockets.server_addr(server) * "/runtime") do socket
            say(message) = HTTP.WebSockets.send(socket, JSON.json(message))
            hear() = JSON.parse(HTTP.WebSockets.receive(socket))
            function scanned(address; range...)
                say((; op="scan", request=1, address, range...))
                return hear(), Arrow.Table(HTTP.WebSockets.receive(socket))
            end

            say((; op="hello"))
            @test hear()["capabilities"] == ["subscribe", "scan", "write"]
            _, views = scanned("views")
            @test views.kind == ["table", "table", "table"]
            rows = JSON.parse(views.inputs[1])["rows"]

            # A new selection gives the input a new revision, and a scan gives its rows.
            say((; op="subscribe", address=rows))
            first = hear()["revision"]
            select!(workspace, ids[1:2])
            @test hear()["revision"] > first
            header, table = scanned(rows; rows=[1, 2], columns=["id", "label"])
            @test header["totalRows"] == 2
            @test table.id == ids[2:2]
            say((; op="unsubscribe", address=rows))

            # Writing an output wakes the subscriber of the input linked to it.
            say((; op="subscribe", address="view/linked/input/rows"))
            first = hear()["revision"]
            say((; op="write", address="view/table/output/selection", value=ids[1:1]))
            @test hear()["revision"] > first
            @test scanned("view/linked/input/rows")[2].id == ids[1:1]
            @test scanned("view/table/state/scrollTop")[2].value == [0.0]

            # The layout is any JSON value: a write keeps it, and a scan returns its JSON text.
            say((; op="subscribe", address="layout"))
            first = hear()["revision"]
            say((; op="write", address="layout", value=(; split="row", windows=["table", "linked"])))
            @test hear()["revision"] > first
            @test JSON.parse(only(scanned("layout")[2].value)) == Dict("split" => "row", "windows" => ["table", "linked"])

            # An input that is the result of a computation: a scan tells whether a result is
            # being computed, and gives the last result that is ready.
            say((; op="subscribe", address="view/counted/input/rows"))
            @test timedwait(() -> !scan(workspace, "view/counted/input/rows").working, 20) === :ok
            say((; op="scan", request=2, address="view/counted/input/rows"))
            header = hear()
            while header["op"] == "revision"
                header = hear()
            end
            @test !header["working"]
            @test Arrow.Table(HTTP.WebSockets.receive(socket)).count == [1]
        end
    finally
        close(server)
        close_workspace!(workspace)
        Base.set_active_project(environment)
    end
end
