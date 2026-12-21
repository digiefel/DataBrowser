using Test
using TerminalServer
using TerminalServer: Output, BLOCK, remove!
import HTTP, MsgPack
using LibGhostty: restore, text

@testset "output on disk" begin
    mktempdir() do folder
        output = Output(joinpath(folder, "a.output"), 0)
        append!(output, Vector{UInt8}("hello"))
        @test read(output, 0, 100) == Vector{UInt8}("hello")
        @test read(output, 1, 3) == Vector{UInt8}("el")
        ## Output that crosses a block goes on in a second file, and opens again as it was.
        append!(output, zeros(UInt8, BLOCK))
        @test length(readdir(output.folder)) == 2
        close(output)
        again = Output(output.folder, 0)
        @test (again.start, again.stop) == (0, BLOCK + 5)
        @test read(again, BLOCK, BLOCK + 10) == zeros(UInt8, 5)
        ## A limit drops the oldest block, and positions keep counting.
        limited = Output(output.folder, 10)
        append!(limited, Vector{UInt8}("!"))
        @test limited.start == BLOCK && limited.stop == BLOCK + 6
        @test read(limited, 0, BLOCK + 1) == [0x00]
        remove!(limited)
        @test !isdir(output.folder)
    end
end

# A page of the test: it numbers its messages and collects the answers by number.
struct Page
    socket::HTTP.WebSockets.WebSocket
    answers::Channel{Tuple{UInt32,Any}}
end
function Page(address::String)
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
    return Page(socket, answers)
end
send(page::Page, message) = HTTP.WebSockets.send(page.socket, MsgPack.pack(message))
# The next answer for `id`, dropping answers for other numbers.
function next(page::Page, id; timeout=10)
    stop = time() + timeout
    while time() < stop
        isready(page.answers) || (sleep(0.01); continue)
        (number, answer) = take!(page.answers)
        number == id && return answer
    end
    error("no answer for $id")
end
ask(page::Page, id, message) = (send(page, merge(message, Dict("id" => id))); next(page, id))

# The text of the output of terminal `id` so far. Each answer holds output of one size of the terminal.
function output_text(page, id, number)
    bytes, position = UInt8[], 0
    while true
        answer = ask(page, number, Dict("op" => "read", "address" => "terminal/$id/output", "part" => Dict("range" => [position, position + 1000000])))
        append!(bytes, answer["bytes"])
        position = answer["range"][2]
        answer["resized"] || return String(bytes)
    end
end

# What the test types into a shell, and what the shell then prints. Windows runs cmd.exe on a pseudo
# console; macOS and Linux run sh on a PTY.
const SHELL = Sys.iswindows() ? "cmd.exe" : "sh"
const ECHO = Sys.iswindows() ? "echo hello & exit 3\r\n" : "echo hel''lo; exit 3\n"
const SIZE = Sys.iswindows() ? "mode con\r\n" : "stty size\n"
# A pseudo console draws runs of spaces as moves of the cursor, `ESC [ n C`.
const GAP = raw"(?:\s|\e\[\d*C)+"
shows_hello(text) = Sys.iswindows() ? occursin(r"(?<!echo )hello\b", text) : occursin("hello\r\n", text)
shows_size(text) = Sys.iswindows() ? occursin(Regex("Lines:" * GAP * "33"), text) && occursin(Regex("Columns:" * GAP * "77"), text) : occursin("33 77", text)

@testset "terminals over a WebSocket" begin
    mktempdir() do folder
        ## A trimmed build of the program is tested when TERMINAL_SERVER_PROGRAM gives its path.
        ## The idle time is longer than a start of Julia, so the server is still there for the second start.
        command = haskey(ENV, "TERMINAL_SERVER_PROGRAM") ? `$(ENV["TERMINAL_SERVER_PROGRAM"])` :
                  `$(Base.julia_cmd()) --startup-file=no --project=$(dirname(@__DIR__)) -m TerminalServer`
        program = `$command --folder $folder --idle-seconds 30`
        server = open(program)
        address = readline(server)
        @test occursin(r"^ws://127\.0\.0\.1:\d+/[0-9a-f]{32}$", address)
        ## A second start finds the server that runs.
        @test readchomp(program) == address
        ## The server refuses an address without its token, or with another one, and only the user
        ## reads the file that holds it.
        port = split(address, '/')[3]
        @test_throws Exception HTTP.WebSockets.open(identity, "ws://" * port)
        @test_throws Exception HTTP.WebSockets.open(identity, "ws://" * port * "/" * "0"^32)
        Sys.iswindows() || @test filemode(joinpath(folder, "server.address")) & 0o077 == 0

        page = Page(address)
        @test ask(page, 1, Dict("op" => "read", "address" => "terminal/a/status"))["fields"][1]["value"] == "absent"
        send(page, Dict("op" => "subscribe", "id" => 2, "address" => "terminal/a/output"))
        @test next(page, 2)["revision"] == 0
        started = ask(page, 3, Dict("op" => "request", "address" => "terminal/a", "name" => "terminal.start",
                                    "arguments" => Dict("command" => SHELL, "rows" => 10, "columns" => 40)))
        @test started["result"]["status"]["state"] == "running"
        send(page, Dict("op" => "write", "address" => "terminal/a/input", "value" => ECHO))
        ## The output grows until the shell has printed the line.
        text = ""
        for _ in 1:200
            text = String(ask(page, 4, Dict("op" => "read", "address" => "terminal/a/output", "part" => Dict("range" => [0, 100000])))["bytes"])
            shows_hello(text) && break
            sleep(0.05)
        end
        @test shows_hello(text)
        status = nothing
        for _ in 1:100
            status = ask(page, 5, Dict("op" => "read", "address" => "terminal/a/status"))
            status["fields"][1]["value"] == "exited" && break
            sleep(0.05)
        end
        @test [field["value"] for field in status["fields"]] == ["exited", 3]

        ## The size of the terminal is what the page writes, and the process sees it.
        ask(page, 6, Dict("op" => "request", "address" => "terminal/b", "name" => "terminal.start",
                          "arguments" => Dict("command" => SHELL, "rows" => 10, "columns" => 40)))
        send(page, Dict("op" => "write", "address" => "terminal/b/size", "value" => Dict("rows" => 33, "columns" => 77)))
        send(page, Dict("op" => "write", "address" => "terminal/b/input", "value" => SIZE))
        found = false
        for _ in 1:200
            found = shows_size(output_text(page, "b", 7))
            found && break
            sleep(0.05)
        end
        @test found
        @test length(ask(page, 8, Dict("op" => "request", "address" => "terminal/", "name" => "terminal.list", "arguments" => Dict()))["result"]) == 2
        @test ask(page, 9, Dict("op" => "request", "address" => "terminal/b", "name" => "terminal.stop", "arguments" => Dict()))["result"] === nothing
        @test !isdir(joinpath(folder, "b.output"))
        @test ask(page, 10, Dict("op" => "read", "address" => "nowhere"))["op"] == "error"

        ## The server ends after `server.stop`, and keeps the output.
        ask(page, 11, Dict("op" => "request", "address" => "terminal/", "name" => "server.stop", "arguments" => Dict()))
        wait(server)
        @test success(server)
        @test isdir(joinpath(folder, "a.output"))
        @test !isfile(joinpath(folder, "server.address"))
    end
end


# The text of the screen of terminal `id`, from the snapshot that the server sends.
screen_text(page, id, number) = text(restore(ask(page, number, Dict("op" => "read", "address" => "terminal/$id/screen"))["bytes"]))

@testset "a terminal starts again in its last folder" begin
    mktempdir() do folder
        outputs = joinpath(folder, "outputs")
        target = mkpath(joinpath(folder, "target"))
        command = haskey(ENV, "TERMINAL_SERVER_PROGRAM") ? `$(ENV["TERMINAL_SERVER_PROGRAM"])` :
                  `$(Base.julia_cmd()) --startup-file=no --project=$(dirname(@__DIR__)) -m TerminalServer`
        program = `$command --folder $(joinpath(folder, "server")) --idle-seconds 30`
        ## On Windows the default shell, PowerShell, reports its folder with OSC 7; on macOS and Linux
        ## the server asks the operating system.
        shell = Sys.iswindows() ? "" : "sh"
        arguments = Dict("command" => shell, "folder" => folder, "outputs" => outputs, "rows" => 10, "columns" => 60)

        server = open(program)
        page = Page(readline(server))
        ask(page, 1, Dict("op" => "request", "address" => "terminal/r", "name" => "terminal.start", "arguments" => arguments))
        send(page, Dict("op" => "write", "address" => "terminal/r/input", "value" => "echo before\r"))
        send(page, Dict("op" => "write", "address" => "terminal/r/input", "value" => "cd \"$target\"\r"))
        saved = joinpath(outputs, "r.output", "folder")
        found = false
        for _ in 1:300
            found = isfile(saved) && samefile(read(saved, String), target)
            found && break
            sleep(0.05)
        end
        @test found
        ask(page, 2, Dict("op" => "request", "address" => "terminal/", "name" => "server.stop", "arguments" => Dict()))
        wait(server)

        @test isfile(joinpath(outputs, "r.output", "snapshot"))

        ## The next session restores the screen of the terminal without a process: it has ended.
        server = open(program)
        page = Page(readline(server))
        opened = ask(page, 3, Dict("op" => "request", "address" => "terminal/r", "name" => "terminal.open", "arguments" => arguments))
        @test opened["result"]["status"]["state"] == "ended"
        @test samefile(opened["result"]["folder"], target)
        @test occursin("before", screen_text(page, "r", 4))
        ## Starting it runs a process in the saved folder, below the old screen.
        started = ask(page, 5, Dict("op" => "request", "address" => "terminal/r", "name" => "terminal.start", "arguments" => arguments))
        @test started["result"]["status"]["state"] == "running"
        @test occursin("before", screen_text(page, "r", 6))
        @test startswith(output_text(page, "r", 7), "\e[?1047l")
        ask(page, 8, Dict("op" => "request", "address" => "terminal/", "name" => "server.stop", "arguments" => Dict()))
        wait(server)
    end
end

if !Sys.iswindows()
    @testset "the server answers a program's question" begin
        mktempdir() do folder
            command = haskey(ENV, "TERMINAL_SERVER_PROGRAM") ? `$(ENV["TERMINAL_SERVER_PROGRAM"])` :
                      `$(Base.julia_cmd()) --startup-file=no --project=$(dirname(@__DIR__)) -m TerminalServer`
            server = open(`$command --folder $folder --idle-seconds 30`)
            page = Page(readline(server))
            ## The program asks for the place of the cursor and prints the answer that it reads.
            script = raw"stty raw -echo; printf '\033[6n'; answer=$(dd bs=1 count=6 2>/dev/null); printf '[%s]' \"${answer#?}\"; sleep 1"
            ask(page, 1, Dict("op" => "request", "address" => "terminal/q", "name" => "terminal.start",
                              "arguments" => Dict("command" => "sh", "args" => ["-c", script], "rows" => 10, "columns" => 40)))
            found = false
            for _ in 1:200
                found = occursin("[[1;1R]", output_text(page, "q", 2))
                found && break
                sleep(0.05)
            end
            @test found
            ask(page, 3, Dict("op" => "request", "address" => "terminal/", "name" => "server.stop", "arguments" => Dict()))
            wait(server)
        end
    end
end

@testset "the folder in an OSC 7 URL" begin
    folder = TerminalServer.url_folder
    if Sys.iswindows()
        @test folder("file:///C:/Users/a%20b") == "C:\\Users\\a b"
    else
        @test folder("file://host/tmp/a%20b") == "/tmp/a b"
        @test folder("file:///home/u") == "/home/u"
    end
    @test folder("") == ""
end
