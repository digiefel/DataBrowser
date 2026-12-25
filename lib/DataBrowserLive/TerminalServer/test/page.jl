# A client of the terminal server for the tests, over the same WebSocket as the page of a window.
import HTTP, MsgPack
using LibGhostty: restore, text

# The command that starts the desktop app, which runs the terminal server, with its files in
# `folder`. The app runs from its source, or DATABROWSER_LIVE_PROGRAM gives the path of the compiled
# app. It prints its address, and ends when its last page leaves.
function desktop_app(folder)
    command = haskey(ENV, "DATABROWSER_LIVE_PROGRAM") ? `$(ENV["DATABROWSER_LIVE_PROGRAM"])` :
        `$(Base.julia_cmd()) --startup-file=no --threads=2 --project=$(joinpath(@__DIR__, "..", "..")) -m DataBrowserLive`
    return `$command --folder $folder`
end

# A page of the test: it numbers its messages and collects the answers by number.
struct Page
    socket::HTTP.WebSockets.WebSocket
    answers::Channel{Tuple{UInt32,Any}}
end
Base.show(io::IO, ::Page) = print(io, "Page(…)")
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
        position >= answer["total"] && return String(bytes)
    end
end

# The text of the screen of terminal `id`, from the snapshot that the server sends.
screen_text(page, id, number) = text(restore(ask(page, number, Dict("op" => "read", "address" => "terminal/$id/screen"))["bytes"]))
