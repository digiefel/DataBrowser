# Tests of the program DataBrowserLive: a host asks it for a window, the page in the window starts a
# terminal through the program's WebSocket, and the program ends once idle. The tests need a display;
# in a headless session, run them under `xvfb-run`.
using Test
import HTTP, MsgPack

# A connection of the test to the program, as a host has one: it numbers its messages and collects
# the answers by number. Each answer arrives in parts: the number as 4 little-endian bytes, a byte
# that is 1 in the last part, then the bytes.
struct Connection
    socket::HTTP.WebSockets.WebSocket
    answers::Channel{Tuple{UInt32,Any}}
end
function Connection(address::String)
    socket = HTTP.WebSockets.open(address)
    answers = Channel{Tuple{UInt32,Any}}(Inf)
    errormonitor(@async try
        parts = Dict{UInt32,Vector{UInt8}}()
        for part in socket
            id = ltoh(reinterpret(UInt32, part[1:4])[1])
            append!(get!(Vector{UInt8}, parts, id), view(part, 6:length(part)))
            part[5] == 1 && put!(answers, (id, MsgPack.unpack(pop!(parts, id))))
        end
    catch
    end)
    return Connection(socket, answers)
end
function ask(connection::Connection, id, message; timeout=30)
    HTTP.WebSockets.send(connection.socket, MsgPack.pack(merge(message, Dict("id" => id))))
    stop = time() + timeout
    while time() < stop
        isready(connection.answers) || (sleep(0.01); continue)
        (number, answer) = take!(connection.answers)
        number == id && return answer
    end
    error("no answer for $id")
end
request(connection, id, address, name, arguments=Dict()) =
    ask(connection, id, Dict("op" => "request", "address" => address, "name" => name, "arguments" => arguments))

const COMMAND = haskey(ENV, "DATABROWSER_LIVE_PROGRAM") ? `$(ENV["DATABROWSER_LIVE_PROGRAM"])` :
                `$(Base.julia_cmd()) --startup-file=no --threads=2 --project=$(dirname(@__DIR__)) -m DataBrowserLive`

@testset "windows and terminals" begin
    mktempdir() do parent
        folder = joinpath(parent, "terminals")
        page = mkpath(joinpath(parent, "page"))
        # The page starts a terminal through the program, as DataBrowserLive's page does.
        write(joinpath(page, "index.html"), """<!DOCTYPE html><script type="module">
            const socket = new WebSocket(window.databrowserTerminals)
            socket.binaryType = 'arraybuffer'
            // A request in MessagePack: a map of 5 entries.
            const text = s => [0xa0 | s.length, ...new TextEncoder().encode(s)]
            const message = [0x85, ...text('op'), ...text('request'), ...text('id'), 1,
                             ...text('address'), ...text('terminal/fromthepage'),
                             ...text('name'), ...text('terminal.start'),
                             ...text('arguments'), 0x81, ...text('command'), ...text('sh')]
            socket.onopen = () => socket.send(new Uint8Array(message))
            </script>""")
        program = `$COMMAND --folder $folder --idle-seconds 15`
        process = open(program)
        address = readline(process)
        @test startswith(address, "ws://127.0.0.1:")
        # A second start finds the program that runs. The idle time is longer than a start of Julia.
        @test readchomp(program) == address

        host = Connection(address)
        window = request(host, 1, "window/", "window.open",
                         Dict("folder" => page, "script" => "window.databrowserTerminals = '$address'", "title" => "Test"))["result"]
        @test window == 1
        @test ask(host, 6, Dict("op" => "read", "address" => "window/"))["values"] == [1]
        listed = []
        for _ in 1:300
            listed = request(host, 2, "terminal/", "terminal.list")["result"]
            isempty(listed) || break
            sleep(0.1)
        end
        @test [terminal["id"] for terminal in listed] == ["fromthepage"]
        @test request(host, 3, "window/", "window.open", Dict())["op"] == "error"

        # Without windows, terminal processes and connections, the program ends after its idle time.
        request(host, 4, "window/", "window.close", Dict("window" => window))
        ## The address window/ lists the window until it has closed.
        closed = false
        for id in 100:400
            closed = isempty(ask(host, id, Dict("op" => "read", "address" => "window/"))["values"])
            closed && break
            sleep(0.05)
        end
        @test closed
        request(host, 5, "terminal/fromthepage", "terminal.stop")
        close(host.socket)
        @test timedwait(() -> process_exited(process), 60) == :ok
        @test success(process)
        @test !isfile(joinpath(folder, "server.port"))
    end
end
