@testitem "a client reads each table as an Arrow stream" begin
    using DataBrowser: Arrow, DataBrowserCore, batch

    table(columns...) = DataBrowserCore.Workspace.TablePart(Symbol[first(x) for x in columns], AbstractVector[last(x) for x in columns])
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
    using DataBrowser.DataBrowserCore: visualize!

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
    DataBrowserAPI.output(::DataBrowserCore.Workspace.Workspace, ::Held) = (wait(RELEASED); (; count=[1]))

    workspace = open_workspace(EmptyProject())
    visualize!(workspace, Held(); id="held")
    server = DataBrowser.serve(workspace)
    ## If the read holds back the others, it ends after this time and its answer comes first.
    release = Timer(_ -> notify(RELEASED), 30)
    try
        HTTP.WebSockets.open(DataBrowser.address(server)) do socket
            send(message) = HTTP.WebSockets.send(socket, MsgPack.pack(message))
            ## The number of the next answer, and the answer. Every answer here fits in one part.
            next() = (part = HTTP.WebSockets.receive(socket); (Int(only(reinterpret(UInt32, part[1:4]))), MsgPack.unpack(part[6:end])))
            send(Dict("op" => "read", "id" => 1, "address" => "view/held/output"))
            send(Dict("op" => "write", "id" => 2, "address" => "client/DataBrowserLive/layout", "value" => "left"))
            send(Dict("op" => "read", "id" => 3, "address" => "client/DataBrowserLive/layout"))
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
            send(Dict("op" => "read", "id" => 5, "address" => "client/DataBrowserLive/layout"))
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
    visualize!(workspace, TreeView(); id="tree")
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
        """)
    workspace = open_workspace(NoItems())
    server = DataBrowser.serve(workspace)
    try
        HTTP.WebSockets.open(DataBrowser.address(server)) do socket
            ask(message) = (HTTP.WebSockets.send(socket, MsgPack.pack(message)); MsgPack.unpack(HTTP.WebSockets.receive(socket)[6:end]))
            ask(Dict("op" => "read", "id" => 1, "address" => "viewtypes"))
            ## The client is connected when the user runs the script.
            include(joinpath(folder, "later.jl"))
            @eval visualize!($workspace, Later(); id="later")
            @test ask(Dict("op" => "read", "id" => 2, "address" => "view/later/output", "part" => Dict("count" => 4)))["output"]["twice"] == 8
        end
    finally
        close(server)
        close_workspace!(workspace)
    end
end

@testitem "an agent gets the picture of the client that can take one" begin
    using DataBrowser: Pictures, picture, request, DataBrowserCore

    pictures = Pictures()
    ## A client that gives `answer` for each picture after `delay` seconds.
    function client(delay; answer...)
        given = Dict{String,Any}(String(name) => value for (name, value) in pairs(answer))
        return DataBrowserCore.subscribe(pictures, "pictures") do revision
            revision == 0 || @async (sleep(delay); request(pictures, "pictures", "picture.give", merge(given, Dict("revision" => revision))))
        end
    end
    @test picture(pictures, "wave") === nothing
    other = client(0; shown=false)
    @test picture(pictures, "wave") === nothing

    ## A page in a browser answers first, and the window of the desktop app has the picture.
    browser = client(0; shown=true, problem="in a browser", errors=["view/wave: wrong"])
    window = client(0.3; shown=true, bytes=[0x01], problem="", errors=String[])
    @test picture(pictures, "wave")["bytes"] == [0x01]
    close(window)
    found = picture(pictures, "wave")
    @test !haskey(found, "bytes") && found["problem"] == "in a browser" && found["errors"] == ["view/wave: wrong"]
    close(browser)

    ## A client that does not answer in time may show the view.
    client(5; shown=true)
    @test picture(pictures, "wave"; seconds=0.2) === missing
    @test isempty(read(pictures, "pictures").text)
end
