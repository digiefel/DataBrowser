# The client of the session benchmark: it speaks the runtime interface over the socket, with the
# messages that DataBrowserLive sends for a tree, a data window and a plot window.
using DataBrowser: JSON, MsgPack, Arrow, Sockets

"""
A connection to a host. `revisions` holds the last revision of each address that it subscribed
to, and `replies` the replies not taken yet. `changed` is notified at each message.
"""
struct Client
    socket::Sockets.PipeEndpoint
    revisions::Dict{String,Int}
    replies::Dict{Int,Dict}
    changed::Threads.Condition
    asked::Ref{Int}
end
function Client(path::String)
    client = Client(Sockets.connect(path), Dict{String,Int}(), Dict{Int,Dict}(), Threads.Condition(), Ref(0))
    errormonitor(@async begin
        while !eof(client.socket)
            message = MsgPack.unpack(read(client.socket, ltoh(read(client.socket, UInt32))))
            @lock client.changed begin
                message["op"] == "revision" && (client.revisions[message["address"]] = message["revision"])
                number = get(message, "request", nothing)
                number === nothing || (client.replies[number] = message)
                notify(client.changed)
            end
        end
        ## The host ended: whoever waits for a reply stops.
        close(client.socket)
        @lock client.changed notify(client.changed)
    end)
    return client
end
function send(client::Client, message)
    bytes = MsgPack.pack(message)
    write(client.socket, htol(UInt32(length(bytes))), bytes)
end
function subscribe(client::Client, address)
    send(client, Dict("op" => "subscribe", "address" => address))
    @lock client.changed while !haskey(client.revisions, address)
        wait(client.changed)
    end
end
revision(client::Client, address) = @lock client.changed get(client.revisions, address, -1)
write!(client::Client, address, value) = send(client, Dict("op" => "write", "address" => address, "value" => value))

function ask(client::Client, message)
    number = (client.asked[] += 1)
    send(client, merge(Dict{String,Any}("request" => number), message))
    reply = @lock client.changed begin
        while !haskey(client.replies, number)
            isopen(client.socket) || error("The host ended")
            wait(client.changed)
        end
        pop!(client.replies, number)
    end
    reply["op"] == "error" && error("$(message): $(reply["message"])")
    return reply
end
Base.read(client::Client, address::String; asked...) =
    ask(client, merge(Dict{String,Any}("op" => "read", "address" => address), Dict{String,Any}(String(k) => v for (k, v) in asked)))
request(client::Client, address, name, arguments) =
    ask(client, Dict{String,Any}("op" => "request", "address" => address, "name" => name, "arguments" => arguments))
table(reply) = Arrow.Table(reply["table"])

"""
Wait for a revision of `address` after `before`, as a window does before it reads again; `false`
after `timeout` seconds.
"""
function newer(client::Client, address, before; timeout=600)
    late = Timer(_ -> (@lock client.changed notify(client.changed)), timeout)
    stop = time() + timeout
    @lock client.changed while get(client.revisions, address, -1) <= before
        time() >= stop && return false
        wait(client.changed)
    end
    close(late)
    return true
end
status(client) = JSON.parse(read(client, "status")["text"])
