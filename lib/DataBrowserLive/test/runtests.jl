# Tests of the desktop app DataBrowserLive: a host asks it for a window, the page in the window
# starts a terminal through the desktop app's WebSocket, and the desktop app ends after its last
# connection and window. The tests need a display;
# in a headless session, run them under `xvfb-run`.
using Test
import HTTP, MsgPack

# A connection of the test to the desktop app, as a host has one: it numbers its messages and collects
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

# A page that starts a terminal through the desktop app, as DataBrowserLive's page does, with its
# output in the folder `outputs`.
function terminal_page(folder, outputs)
    write(joinpath(mkpath(folder), "index.html"), """<!DOCTYPE html><script type="module">
        const socket = new WebSocket(window.databrowserTerminals)
        socket.binaryType = 'arraybuffer'
        // A request in MessagePack: a map of 5 entries.
        const text = s => [0xa0 | s.length, ...new TextEncoder().encode(s)]
        const long = s => [0xd9, s.length, ...new TextEncoder().encode(s)]
        const message = [0x85, ...text('op'), ...text('request'), ...text('id'), 1,
                         ...text('address'), ...text('terminal/fromthepage'),
                         ...text('name'), ...text('terminal.start'),
                         ...text('arguments'), 0x82, ...text('command'), ...text('sh'),
                         ...text('outputs'), ...long(window.outputs)]
        socket.onopen = () => socket.send(new Uint8Array(message))
        </script>""")
    return folder
end

# Wait until the terminal `id` started.
function started(host, id)
    for number in 700:1000
        ask(host, number, Dict("op" => "read", "address" => "terminal/$id/status"))["fields"][1]["value"] == "absent" || return true
        sleep(0.1)
    end
    return false
end

# Wait until the desktop app lists no window.
function no_windows(host, first)
    for id in first:first+300
        isempty(ask(host, id, Dict("op" => "read", "address" => "window/"))["values"]) && return true
        sleep(0.05)
    end
    return false
end

@testset "windows and terminals" begin
    mktempdir() do parent
        folder = joinpath(parent, "terminals")
        outputs = joinpath(parent, "project", "databrowser.terminals")
        page = terminal_page(joinpath(parent, "page"), outputs)
        process = open(`$COMMAND --folder $folder --idle-seconds 15`)
        address = readline(process)
        @test startswith(address, "ws://127.0.0.1:")

        host = Connection(address)
        script = "window.databrowserTerminals = '$address'; window.outputs = '$outputs'"
        window = request(host, 1, "window/", "window.open", Dict("folder" => page, "script" => script, "title" => "Test"))["result"]
        @test window == 1
        @test ask(host, 6, Dict("op" => "read", "address" => "window/"))["values"] == [1]
        @test started(host, "fromthepage")
        ## The terminal keeps its output in the folder that the page named.
        @test isdir(joinpath(outputs, "fromthepage.output"))
        @test request(host, 3, "window/", "window.open", Dict())["op"] == "error"

        ## A picture of a part of the window is a PNG file, and a window that does not exist gives an error.
        part = Dict("window" => window, "x" => 0, "y" => 0, "width" => 40, "height" => 20)
        picture = request(host, 8, "window/", "window.picture", part)["result"]
        @test picture[1:8] == b"\x89PNG\r\n\x1a\n"
        @test request(host, 9, "window/", "window.picture", merge(part, Dict("window" => 99)))["op"] == "error"

        ## A second connection, such as a second host, opens a window of its own.
        other = Connection(address)
        second = request(other, 1, "window/", "window.open", Dict("folder" => page, "script" => script, "title" => "Other"))["result"]
        @test second == 2
        @test sort(ask(host, 7, Dict("op" => "read", "address" => "window/"))["values"]) == [1, 2]

        ## The windows of a connection close with it.
        close(other.socket)
        closed = false
        for id in 100:400
            closed = ask(host, id, Dict("op" => "read", "address" => "window/"))["values"] == [1]
            closed && break
            sleep(0.05)
        end
        @test closed

        ## After the last window and connection, the desktop app ends, and its terminal with it.
        request(host, 4, "window/", "window.close", Dict("window" => window))
        @test no_windows(host, 500)
        @test process_running(process)
        close(host.socket)
        @test timedwait(() -> process_exited(process), 30) == :ok
        @test success(process)
        @test isdir(joinpath(outputs, "fromthepage.output"))
    end
end
