# The *runtime interface* is the protocol between a client, which shows the views of a workspace,
# and the Julia process that holds the workspace. `serve` offers it over a WebSocket, at
# `ws://HOST:PORT/runtime`. Each text frame is a JSON object with a field `op`:
#
# ```text
#     client                                               host
#     {"op":"hello"}                                    ─▶
#                                                       ◀─ {"op":"hello","capabilities":["subscribe","scan","write"]}
#     {"op":"subscribe","address":A}                    ─▶
#                                                       ◀─ {"op":"revision","address":A,"revision":N}
#                                                          now, and again at each new revision
#     {"op":"unsubscribe","address":A}                  ─▶
#     {"op":"scan","request":R,"address":A,
#      "rows":[first,last],"columns":[...]}             ─▶
#                                                       ◀─ {"op":"scan","request":R,"address":A,
#                                                           "revision":N,"totalRows":M,"working":B}
#                                                       ◀─ one binary frame: the rows as an Arrow IPC stream
#     {"op":"write","address":A,"value":V}              ─▶
# ```
#
# An *address* names a value of the workspace, such as `views` or `view/table1/input/rows`, and a
# *revision* is a number that increases each time the value changes: see `subscribe`, `scan` and
# `write!` of DataBrowserCore, which answer these messages. The address `layout` holds one value
# for the client to keep which windows it shows, and where: a write gives it any JSON value, and a
# scan returns one row whose column `value` holds that value as JSON text.
#
# In a scan, `rows` counts from 0 and leaves `last` out, and both `rows` and `columns` are optional.
# `working` is `true` when the address is an input that is the result of a computation, and a
# later result is being computed: the batch then holds the last result, and a new revision follows
# when the later one is ready. When the computation failed, the scan gets the reply `error`.
# In the batch, a column whose cells have several types, such as numbers and strings, holds the
# JSON text of each cell, and its Arrow field has the metadata `json`.
# A request that fails gets the reply `{"op":"error","request":R,"message":"..."}`, where `request`
# is `null` for a message other than a scan.

import Arrow
import HTTP
import JSON

# A cell as an Arrow column can hold it: numbers, strings and lists of them stay, and any other
# value, such as a dictionary, becomes its JSON text.
# TODO: the normalization layer of the stores will give each value a portable type.
portable(cell::Union{Missing,Real,AbstractString}) = cell
portable(cell::Symbol) = String(cell)
# An empty list has no entry to take its type from.
portable(cell::AbstractVector) = isempty(cell) ? String[] : map(portable, cell)
portable(cell) = JSON.json(cell)

# A column as Arrow can write it, and whether its cells are JSON text. A column whose cells have
# several types, such as numbers and strings, becomes the JSON text of each cell, and the batch
# marks it with the metadata `json` so that a client reads each cell as JSON.
function portable_column(column::AbstractVector)
    cells = map(portable, column)
    isconcretetype(nonmissingtype(eltype(cells))) && return cells, false
    return Union{Missing,String}[cell === missing ? missing : JSON.json(cell) for cell in cells], true
end

# A page served from this machine, or the Tauri client.
# TODO: a page of another origin cannot connect, and any local program can; add a token.
local_origin(_, origin)::Bool = origin === nothing ||
    occursin(r"^(https?|tauri)://(localhost|127\.0\.0\.1|tauri\.localhost)(:\d+)?$", origin)

"""
    serve(workspace; host="127.0.0.1", port=8710) -> HTTP.WebSockets.Server

Offer the runtime interface of `workspace` at `ws://HOST:PORT/runtime`, and return the server at
once. A client that connects there, such as the DataBrowserLive application, lists the views of
the workspace, follows their values and writes to them. `close` on the returned server ends every
connection. `serve` opens no window.

```julia
workspace = open_workspace(project, "data")
visualize!(workspace, TableView())
server = serve(workspace)
# ...
close(server)
```

The server accepts pages served from this machine and the Tauri client.

After `using WGLMakie, Bonito`, `serve` also calls `serve_plots` of DataBrowserPlots, which draws
each `PlotView` of the workspace in a web page. `close` on the returned server also ends these pages.
"""
function serve(workspace; host::AbstractString="127.0.0.1", port::Integer=8710)
    plots = applicable(DataBrowserPlots.serve_plots, workspace) ? DataBrowserPlots.serve_plots(workspace; host) : nothing
    server = HTTP.WebSockets.listen!(host, port; check_origin=local_origin) do socket
        socket.handshake_request.target == "/runtime" && answer(workspace, socket)
    end
    ## The server of the plot pages closes with the returned server.
    plots === nothing || errormonitor(Threads.@spawn (wait(server); close(plots)))
    return server
end

# Answer the messages of one client until it disconnects.
function answer(workspace, socket)::Nothing
    subscriptions = Dict{String,Any}()
    ## One frame at a time: the two frames of a scan reply stay together.
    sending = ReentrantLock()
    send(message) = @lock sending HTTP.WebSockets.send(socket, JSON.json(message))
    try
        for frame in socket
            message = JSON.parse(frame)
            op, address = get(message, "op", nothing), get(message, "address", "")
            try
                if op == "hello"
                    send((; op="hello", capabilities=["subscribe", "scan", "write"]))
                elseif op == "subscribe"
                    ## A second subscription to an address replaces the first, and sends the
                    ## revision again.
                    haskey(subscriptions, address) && close(pop!(subscriptions, address))
                    subscriptions[address] = subscribe(workspace, address) do revision
                        try
                            send((; op="revision", address, revision))
                        catch error
                            ## The client left.
                            error isa HTTP.WebSockets.WebSocketError || rethrow()
                        end
                    end
                elseif op == "unsubscribe"
                    haskey(subscriptions, address) && close(pop!(subscriptions, address))
                elseif op == "scan"
                    rows = get(message, "rows", nothing)
                    found = scan(workspace, address; columns=get(message, "columns", nothing),
                        rows=rows === nothing ? nothing : Int(rows[1])+1:Int(rows[2]))
                    batch = IOBuffer()
                    columns = map(portable_column, found.table)
                    ## Arrow takes no empty dictionary of metadata.
                    marked = Dict(name => ["json" => "true"] for (name, (_, json)) in pairs(columns) if json)
                    Arrow.write(batch, map(first, columns); colmetadata=isempty(marked) ? nothing : marked)
                    @lock sending begin
                        send((; op="scan", request=message["request"], address, found.revision, totalRows=found.total, found.working))
                        HTTP.WebSockets.send(socket, take!(batch))
                    end
                elseif op == "write"
                    write!(workspace, address, message["value"])
                else
                    error("The runtime interface has no op '$op'")
                end
            catch error
                send((; op="error", request=get(message, "request", nothing), message=sprint(showerror, error)))
            end
        end
    finally
        foreach(close, values(subscriptions))
    end
    return nothing
end
