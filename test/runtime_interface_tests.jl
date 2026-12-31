@testitem "a client reads each table as an Arrow stream" begin
    using DataBrowser: Arrow, DataBrowserCore, batch

    table(columns...) = DataBrowserCore.TablePart(Symbol[first(x) for x in columns], AbstractVector[last(x) for x in columns])
    stream = IOBuffer()
    written(columns...) = (batch(table(columns...), stream); Arrow.Table(take!(seekstart(copy(stream)))))
    ## The columns that the stream marks as JSON.
    json(read) = [name for (name, keys) in Arrow.DataAPI.colmetadatakeys(read) if "json" in keys]

    read = written(:n => [1, 2], :v => [1.5, missing], :label => ["a", "b"], :kind => [:x, :y], :list => [[1.0, 2.0], [3.0]])
    @test read.n == [1, 2] && isequal(read.v, [1.5, missing])
    @test isempty(json(read))
    @test read.label == ["a", "b"] && read.kind == ["x", "y"]
    @test collect.(read.list) == [[1.0, 2.0], [3.0]]
    ## Cells of several types, and values that Arrow has no type for, are JSON text, and the client
    ## knows it from the metadata of the column.
    read = written(:mixed => Any[1, "a", missing], :settings => [Dict("gain" => n) for n in 1:3], :plain => [1, 2, 3])
    @test isequal(read.mixed, ["1", "\"a\"", missing]) && read.settings[1] == "{\"gain\":1}"
    @test sort(json(read)) == [:mixed, :settings]
    ## The buffer keeps nothing of the longer table before it.
    @test propertynames(written(:n => [1])) == [:n]
    ## Text that is not valid UTF-8, such as that of a file in Latin-1, is an error, in every kind of column.
    for cells in (["caf\xe9"], [["caf\xe9"]], Any["caf\xe9", 1], [Dict("name" => "caf\xe9")])
        @test_throws ArgumentError written(:text => cells)
    end
    @test isempty(written(:none => String[]).none)
end

@testitem "a read that waits holds back no other message of its client" begin
    using DataBrowser
    using DataBrowser: DataBrowserAPI, DataBrowserCore, HTTP, MsgPack

    struct EmptyProject <: DataBrowserAPI.AbstractProject end
    DataBrowserAPI.project_name(::EmptyProject) = "empty"
    DataBrowserAPI.sources(::EmptyProject) = []
    DataBrowserAPI.config(::EmptyProject) = DataBrowserAPI.ProjectConfig(save=false)

    ## A view whose output waits until the test lets it end.
    Base.@kwdef struct Held <: DataBrowserAPI.AbstractView
        selection::Vector{String} = String[]
    end
    DataBrowserAPI.kind(::Type{Held}) = :held
    const RELEASED = Base.Event()
    DataBrowserAPI.output(::DataBrowserCore.Workspace, ::Held) = (wait(RELEASED); (; count=[1]))

    workspace = open_workspace(EmptyProject())
    workspace.views["held"] = Held()
    server = DataBrowser.serve(workspace)
    ## If the read holds back the others, it ends after this time and its answer comes first.
    release = Timer(_ -> notify(RELEASED), 30)
    try
        HTTP.WebSockets.open(DataBrowser.address(server)) do socket
            send(message) = HTTP.WebSockets.send(socket, MsgPack.pack(message))
            ## The number of the next answer, and the answer. Every answer here fits in one part.
            next() = (part = HTTP.WebSockets.receive(socket); (Int(only(reinterpret(UInt32, part[1:4]))), MsgPack.unpack(part[6:end])))
            send(Dict("op" => "read", "id" => 1, "address" => "views/held/output"))
            send(Dict("op" => "write", "id" => 2, "address" => "clients/DataBrowserLive/layout", "value" => "left"))
            send(Dict("op" => "read", "id" => 3, "address" => "clients/DataBrowserLive/layout"))
            answers = Dict(next() for _ in 1:2)
            @test keys(answers) == Set([2, 3])
            ## The read gives the value written just before it.
            @test occursin("left", string(answers[3]))
            notify(RELEASED)
            @test first(next()) == 1
            ## A read with a range that is no list gets an error, and the connection stays open.
            send(Dict("op" => "read", "id" => 4, "address" => "views", "part" => Dict("range" => 5)))
            id, reply = next()
            @test id == 4 && reply["op"] == "error"
            send(Dict("op" => "read", "id" => 5, "address" => "clients/DataBrowserLive/layout"))
            @test first(next()) == 5
        end
    finally
        close(release)
        notify(RELEASED)
        close(server)
        close_workspace!(workspace)
    end
end

@testitem "a command of the project runs while the client gets other answers" begin
    using DataBrowser, DataBrowserCore, DataBrowserAPI
    import HTTP, MsgPack

    struct CommandedProject <: DataBrowserAPI.AbstractProject end
    DataBrowserAPI.sources(::CommandedProject) = DataBrowserAPI.AbstractDataSource[]
    DataBrowserAPI.config(::CommandedProject) = DataBrowserAPI.ProjectConfig(save=false)
    const FINISH = Base.Event()
    const RAN_ON = Channel{Any}(Inf)
    DataBrowserAPI.commands(::CommandedProject) = [
        Command("wait"; run=(workspace, view) -> (wait(FINISH); put!(RAN_ON, view === nothing ? nothing : DataBrowserAPI.id(view)))),
        Command("fail"; run=(workspace, view) -> error("no signal")),
    ]

    workspace = open_workspace(CommandedProject())
    workspace.views["tree"] = TreeView()
    server = DataBrowser.serve(workspace)
    ## If the command holds back the read, it ends after this time and its answer comes first.
    release = Timer(_ -> notify(FINISH), 30)
    try
        HTTP.WebSockets.open(DataBrowser.address(server)) do socket
            send(message) = HTTP.WebSockets.send(socket, MsgPack.pack(message))
            next() = (part = HTTP.WebSockets.receive(socket); (Int(only(reinterpret(UInt32, part[1:4]))), MsgPack.unpack(part[6:end])))
            run(id, arguments) = send(Dict("op" => "request", "id" => id, "address" => "commands", "name" => "command.run", "arguments" => arguments))
            run(1, Dict("name" => "wait", "view" => "tree"))
            send(Dict("op" => "read", "id" => 2, "address" => "views"))
            @test first(next()) == 2
            notify(FINISH)
            id, reply = next()
            @test id == 1 && !haskey(reply, "op")
            @test take!(RAN_ON) == "tree"
            ## A command that fails answers with its error.
            run(3, Dict("name" => "fail"))
            id, reply = next()
            @test id == 3 && reply["op"] == "error"
        end
    finally
        close(release)
        notify(FINISH)
        close(server)
        close_workspace!(workspace)
    end
end

@testitem "a connected client shows a view type that the user loads later" begin
    using DataBrowser, DataBrowserCore, DataBrowserAPI
    import HTTP, MsgPack

    struct NoItems <: DataBrowserAPI.AbstractProject end
    DataBrowserAPI.sources(::NoItems) = DataBrowserAPI.AbstractDataSource[]
    DataBrowserAPI.config(::NoItems) = DataBrowserAPI.ProjectConfig(save=false)

    folder = mktempdir()
    write(joinpath(folder, "later.jl"), """
        struct Later <: DataBrowserAPI.AbstractView
            count::Int
        end
        Later() = Later(1)
        DataBrowserAPI.kind(::Type{Later}) = :later
        DataBrowserAPI.output(workspace, view::Later) = (; twice=2view.count)
        "Add an amount to the count."
        struct Add
            amount::Int
        end
        DataBrowserAPI.receive(workspace, view::Later, window, message::Add) = send(window, Add(view.count + message.amount))
        """)
    workspace = open_workspace(NoItems())
    server = DataBrowser.serve(workspace)
    try
        HTTP.WebSockets.open(DataBrowser.address(server)) do socket
            ask(message) = (HTTP.WebSockets.send(socket, MsgPack.pack(message)); MsgPack.unpack(HTTP.WebSockets.receive(socket)[6:end]))
            ask(Dict("op" => "read", "id" => 1, "address" => "viewtypes"))
            ## The client is connected when the user runs the script.
            include(joinpath(folder, "later.jl"))
            @eval $workspace.views["later"] = Later()
            @test ask(Dict("op" => "read", "id" => 2, "address" => "views/later/output", "part" => Dict("count" => 4)))["output"]["twice"] == 8
            ## A window sends the view a message with a value, and gets one back.
            found = only(message for message in messages(workspace.views["later"]) if nameof(message.type) == :Add)
            @test found.fields == (; amount=Int) && found.help == "Add an amount to the count."
            HTTP.WebSockets.send(socket, MsgPack.pack(Dict("op" => "subscribe", "id" => 3, "address" => "views/later/messages")))
            add = Dict("type" => "Add", "fields" => Dict("amount" => 2))
            @test ask(Dict("op" => "write", "id" => 4, "address" => "views/later/messages", "window" => 3, "value" => add)) == Dict("type" => "Add", "fields" => Dict("amount" => 3), "tables" => [])
        end
    finally
        close(server)
        close_workspace!(workspace)
    end
end

@testitem "a browser gets the web client from the server" begin
    using DataBrowser
    using DataBrowser: DataBrowserAPI, HTTP, MsgPack

    struct WebProject <: DataBrowserAPI.AbstractProject end
    DataBrowserAPI.project_name(::WebProject) = "web"
    DataBrowserAPI.sources(::WebProject) = []
    DataBrowserAPI.config(::WebProject) = DataBrowserAPI.ProjectConfig(save=false)

    workspace = open_workspace(WebProject())
    server = DataBrowser.serve(workspace)
    try
        client = DataBrowser.web_address(server)
        get(address) = HTTP.get(address; status_exception=false, retry=false)
        document = get(client)
        @test document.status == 200 && startswith(HTTP.header(document, "Content-Type"), "text/html")
        ## The web client asks for the runtime interface from the address where it came from, which a private network gives the server.
        connect(origin) = HTTP.WebSockets.open(socket -> true, DataBrowser.address(server); headers=["Host" => "desk.example.ts.net", "Origin" => origin], suppress_close_error=true)
        @test connect("https://desk.example.ts.net")
        @test_throws Exception connect("https://example.com")
        ## Without the token, or outside of the folder of the web client, there is nothing.
        @test get(replace(client, server.token => "0"^32)).status == 403
        @test get(client * "%2e%2e/%2e%2e/%2e%2e/%2e%2e/%2e%2e/%2e%2e/%2e%2e/%2e%2e/%2e%2e/%2e%2e/etc/hosts").status == 404
    finally
        close(server)
        close_workspace!(workspace)
    end
end

@testitem "a script and a client pair the same devices, and only those of the user get in" begin
    using DataBrowser
    using DataBrowser: DataBrowserAPI, HTTP, JSON

    ## A Tailscale that is ready, and keeps what `serve` was asked.
    const SERVED = Vector{String}[]
    DataBrowser.tailscale_program() = "tailscale"
    function DataBrowser.tailscale(arguments::Vector{String})
        arguments == ["status", "--json"] && return true, """{"BackendState": "Running", "CertDomains": ["desk.example.ts.net"],
            "Self": {"DNSName": "desk.example.ts.net.", "UserID": 1}, "User": {"1": {"LoginName": "ada@example.com"}}}"""
        arguments == ["serve", "status", "--json"] && return true, "{}"
        push!(SERVED, arguments)
        return true, ""
    end

    ## The tokens of the user stay as they are.
    const TOKENS = mktempdir()
    DataBrowser.token_file(name::String) = joinpath(TOKENS, name)

    struct PhoneProject <: DataBrowserAPI.AbstractProject end
    DataBrowserAPI.project_name(::PhoneProject) = "phone"
    DataBrowserAPI.sources(::PhoneProject) = []
    DataBrowserAPI.config(::PhoneProject) = DataBrowserAPI.ProjectConfig(save=false)

    workspace = open_workspace(PhoneProject())
    server = DataBrowser.serve(workspace)
    pairing() = JSON.parse(read(DataBrowser.pairing(workspace), "pairing").text)
    click(name) = DataBrowser.request(DataBrowser.pairing(workspace), "pairing", name, Dict())
    try
        click("pairing.start")
        @test pairing()["step"] == "paired"
        @test DataBrowser.pair_device(workspace) == pairing()["address"]
        @test length(SERVED) == 1

        ## Tailscale passes the connections on to this computer, with the login of whoever sent them.
        paired = pairing()["address"]
        address = replace(paired, "https://desk.example.ts.net" => "http://127.0.0.1")
        get(login...) = HTTP.get(address, ["Tailscale-User-Login" => name for name in login]; status_exception=false, retry=false).status
        @test get("ada@example.com") == 200
        @test get("bob@example.com") == 403
        @test get() == 403
        DataBrowser.unpair_devices(workspace)
        @test pairing()["step"] == "ready"
        @test last(SERVED)[end] == "off"
        @test_throws Exception get("ada@example.com")
        ## The old address stays closed after the next pairing.
        @test DataBrowser.pair_device(workspace) != paired
        @test get("ada@example.com") == 403
        click("pairing.stop")
    finally
        close(server)
        close_workspace!(workspace)
    end
end

@testitem "a workspace without views starts with those of the default config, and keeps its own later" begin
    using DataBrowser
    using DataBrowser: DataBrowserAPI

    struct NewProject <: DataBrowserAPI.AbstractProject end
    DataBrowserAPI.project_name(::NewProject) = "new"
    DataBrowserAPI.sources(::NewProject) = []
    DataBrowserAPI.config(::NewProject) = DataBrowserAPI.ProjectConfig(save=false)

    workspace = open_workspace(NewProject())
    try
        DataBrowser.setup_views!(workspace)
        added = keys(workspace.views)
        @test !isempty(added)
        ## A view that the user removed stays away.
        delete!(workspace.views, "plot")
        DataBrowser.setup_views!(workspace)
        @test keys(workspace.views) == setdiff(added, ["plot"])
    finally
        close_workspace!(workspace)
    end
end

@testitem "Tab at the prompt completes the address of a workspace, one word at a time" begin
    using DataBrowser
    using DataBrowser: REPL
    using DataBrowser.REPL: LineEdit
    project = define_project("addresses"; sources=[mktempdir()], config=ProjectConfig(save=false))
    workspace = open_workspace(project)
    terminal = REPL.Terminals.TTYTerminal("dumb", IOBuffer(), IOBuffer(), IOBuffer())
    repl = REPL.LineEditREPL(terminal, false)
    DataBrowser.complete_addresses!(repl)
    prompt = first(repl.interface.modes)
    here = @__MODULE__
    function completed(typed)
        state = LineEdit.init_state(terminal, prompt)
        write(state.input_buffer, typed)
        found, _, _ = LineEdit.complete_line(prompt.complete, state, here)
        return [x.completion for x in found]
    end
    try
        workspace.views["tree"] = TreeView()
        @test completed("workspace[\"vi") == ["views"]
        @test completed("workspace[\"views") == completed("workspace[\"views/") == ["views/tree"]
        @test "views/tree/output/selection" in completed("workspace[\"views/tree/output/s")
        @test isempty(completed("workspace[\"nothing/"))
        @test "println" in completed("printl")
    finally
        close_workspace!(workspace)
    end
end
