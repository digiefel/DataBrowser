# The client of the session benchmark: it speaks the runtime interface over the WebSocket of the
# host, with the messages that DataBrowserLive sends for a tree, a data window and a plot window.
using DataBrowser: JSON, MsgPack, Arrow, HTTP

"""
A connection to a host, as a page makes it. `revisions` holds the last revision of each address
that it subscribed to, `replies` the answers not taken yet by the number of their message, and
`parts` the parts of the answers still arriving. `changed` is notified at each answer.
"""
struct Client
    socket::HTTP.WebSockets.WebSocket
    revisions::Dict{String,Int}
    subscribed::Dict{Int,String}
    replies::Dict{Int,Dict}
    parts::Dict{Int,Vector{UInt8}}
    changed::Threads.Condition
    count::Ref{Int}
end
function Client(address::String)
    socket = HTTP.WebSockets.open(address)
    client = Client(socket, Dict{String,Int}(), Dict{Int,String}(), Dict{Int,Dict}(), Dict{Int,Vector{UInt8}}(), Threads.Condition(), Ref(0))
    errormonitor(@async begin
        try
            for part in socket
                ## A part: the number of the message as 4 little-endian bytes, a byte that is 1 in
                ## the last part of an answer, then the bytes.
                id = Int(ltoh(reinterpret(UInt32, part[1:4])[1]))
                append!(get!(Vector{UInt8}, client.parts, id), view(part, 6:length(part)))
                part[5] == 1 || continue
                answer = MsgPack.unpack(pop!(client.parts, id))
                @lock client.changed begin
                    address = get(client.subscribed, id, nothing)
                    if address === nothing
                        client.replies[id] = answer
                    elseif haskey(answer, "revision")
                        client.revisions[address] = answer["revision"]
                    end
                    notify(client.changed)
                end
            end
        catch error
            error isa Union{HTTP.WebSockets.WebSocketError,Base.IOError,EOFError} || rethrow()
        end
        ## The host ended: whoever waits for a reply stops.
        close(client.socket)
        @lock client.changed notify(client.changed)
    end)
    return client
end
send(client::Client, message) = HTTP.WebSockets.send(client.socket, MsgPack.pack(message))
next_id(client::Client) = @lock client.changed (client.count[] += 1)
# A subscription, read or write with `window` reaches that window of the client, such as a plot
# window, which the subscription opens with the values of `part`, such as its size. The revisions of
# a window are kept under the address and the id of the window.
followed(address, window) = window === nothing ? address : "$address $window"
function subscribe(client::Client, address; window=nothing, part...)
    id = next_id(client)
    @lock client.changed client.subscribed[id] = followed(address, window)
    send(client, Dict("op" => "subscribe", "id" => id, "address" => address, "window" => window,
        "part" => Dict{String,Any}(String(k) => v for (k, v) in part)))
    @lock client.changed while !haskey(client.revisions, followed(address, window))
        wait(client.changed)
    end
end
revision(client::Client, address; window=nothing) = @lock client.changed get(client.revisions, followed(address, window), -1)
write!(client::Client, address, value; window=nothing) =
    send(client, Dict("op" => "write", "address" => address, "value" => value, "window" => window))

function ask(client::Client, message)
    id = next_id(client)
    send(client, merge(Dict{String,Any}("id" => id), message))
    reply = @lock client.changed begin
        while !haskey(client.replies, id)
            HTTP.WebSockets.isclosed(client.socket) && error("The host ended")
            wait(client.changed)
        end
        pop!(client.replies, id)
    end
    get(reply, "op", nothing) == "error" && error("$(message): $(reply["message"])")
    return reply
end
Base.read(client::Client, address::String; window=nothing, asked...) =
    ask(client, Dict{String,Any}("op" => "read", "address" => address, "window" => window,
        "part" => Dict{String,Any}(String(k) => v for (k, v) in asked)))
request(client::Client, address, name, arguments) =
    ask(client, Dict{String,Any}("op" => "request", "address" => address, "name" => name, "arguments" => arguments))
table(reply) = Arrow.Table(reply["table"])

"""
Wait for a revision of `address` after `before`, as a window does before it reads again; `false`
after `timeout` seconds.
"""
function newer(client::Client, address, before; timeout=600, window=nothing)
    late = Timer(_ -> (@lock client.changed notify(client.changed)), timeout)
    stop = time() + timeout
    @lock client.changed while get(client.revisions, followed(address, window), -1) <= before
        time() >= stop && return false
        wait(client.changed)
    end
    close(late)
    return true
end
status(client) = JSON.parse(read(client, "status")["text"])
