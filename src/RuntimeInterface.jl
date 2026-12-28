# The *runtime interface* is the protocol between a client, which shows the views of a workspace,
# and the Julia process that holds the workspace. `serve` offers it on a WebSocket of this machine,
# which a web page, such as the one of DataBrowserLive, opens with `new WebSocket(url)`. Each
# message of the client is one MessagePack map with a field `op`, and the client gives each
# subscription, read and request a number `id` of its own:
#
# ```text
#     client                                               host
#     {op: "subscribe", id, address: A, part: {...}}    ─▶
#                                                       ◀─ {revision: N}
#                                                          now, and again at each new revision
#     {op: "unsubscribe", id}                           ─▶
#     {op: "read", id, address: A,
#      part: {range: [first, last], ...}}               ─▶
#                                                       ◀─ {revision: N, working: B, kind: K, ...}
#     {op: "write", id, address: A, value: V}           ─▶
#                                                       ◀─ {} once the workspace has V
#     {op: "request", id, address: A,
#      name: NAME, arguments: {...}}                    ─▶
#                                                       ◀─ {result: ...}
#     {op: "ping", id}                                  ─▶
#                                                       ◀─ {}, which shows that the host answers
# ```
#
# A failed read, write or request gets `{op: "error", message: M}` instead. A write without `id`
# gets no answer. Each answer is a MessagePack map too, and travels in parts of at most 1 MB, each a WebSocket
# message of its own: the `id` as 4 little-endian bytes, a byte that is 1 in the last part, and
# the bytes of the part. The answers that wait take turns, one part each, so that a small answer
# does not wait for the end of a large one.
#
# The host does the messages of a client one after another, except the reads and the commands of the
# project: each runs beside the messages after it, as it can take seconds. So a read sees every write sent
# before it, a click gets its answer while the read of a table still waits, and two reads can
# get their answers in either order.
#
# The requests `repl.start` and `repl.stop` at `repl/<id>` start a REPL of the host and stop it, as
# `REPLs.jl` describes. Every other address names a value
# of the workspace. A message with a field `window`, the id of a window of the client, goes to that
# window: the host keeps a figure for each window that shows a `MakieView` or a `GraficoView`, as
# `client_window` of DataBrowserPlots describes. Its subscription to `view/<id>/output`, whose
# `part` holds the size of the window, opens the window, and the end of the subscription closes it.
# DEPRECATED: plot views are the only views with a protocol of their own; they will get an output
# as every other view has, and the field `window` then goes away. The request `view.add` at `views` adds a view of a
# type that `viewtypes` lists, or a view as saved in `databrowser.toml`, and `view.remove` at
# `view/<id>` removes the view `id`. The request `command.run` at `commands` runs a command of the
# project.
#
# An *address* names a value of the workspace, such as `views`, `view/metadata1/output` or
# `item/a.csv`, and continues into the value, as a path continues into a folder:
# `view/data/output/a.csv` is a piece of the output of the view `data`. A *revision* is a
# number that increases each time the value changes: see `subscribe`, `read` and `write!` of
# DataBrowserCore, which answer these messages. A subscription to a piece hears of a revision only
# when that piece changed. The address `client/<client name>/<setting>` holds a
# setting of a client: a write gives it any value that JSON can hold, and a read returns that value
# as JSON text. For example, DataBrowserLive keeps the layout of its windows at
# `client/DataBrowserLive/layout`.
#
# A read gives a part of a value of any type. `part` is an open map: its fields are the keyword
# arguments of `read` of DataBrowserCore, which name the part: `range`, `rows`, `columns`,
# `sort`, `ranges`, `fields`, `mime` and `as`. A list, such as `errors` or the inbox, takes `range`, and a
# table that is the data of an item takes `rows`. The answer is an open map too: beside `revision`
# and `working`, it holds `kind`, the kind of the value, and the fields that `read` returns for that
# kind. For the whole output of a view, at `view/<id>/output`, the other fields of `part` are values of
# its states, such as `range`, for this read alone. Four things differ from Julia:
#
# - A range is `[first, last]`, where `first` counts from 0 and `last` is left out, or
#   `[first, last, step]`. So `range: [0, 30]` asks for the first 30 entries.
# - `table` is a MessagePack binary field that holds the rows as an Arrow IPC stream. A column
#   whose cells have several types, such as numbers and strings, holds the JSON text of each cell,
#   and its Arrow field has the metadata `json`.
# - `output`, what `output(workspace, view)` returns, is a map for a named tuple. `tables` names the fields of this
#   map that hold a table, each an Arrow IPC stream as above. The output of a data view, which
#   holds the data of an item only when a read reaches it, is a map of `total` and `items`, the `id`
#   and the `label` of each item.
# - `values`, the elements of an array, is an Arrow IPC stream with one column `values`, which
#   holds the elements with the first dimension running fastest, and `shape` gives the size of
#   that part of the array. `bytes` is a binary field.
#
# `working` is `true` when a later value is on its way: the result of a computation that runs, or
# the data of an item that is computed or loaded. The answer then holds the last value, or `missing`
# as a scalar, and a new revision follows. When the computation failed, the read gets an error.
# A subscription, read or request that fails gets the answer `{op: "error", message: "..."}`.

import Arrow
using Arrow: Tables
import HTTP
import JSON
import MsgPack
using RuntimeTransport: new_token, allowed, send_in_parts, Parts, receive!

# A cell as an Arrow column can hold it: numbers, strings and lists of them stay, a pair becomes
# the JSON text of the list of its two values, as `databrowser.toml` holds it, and any other value,
# such as a dictionary or a struct, becomes its JSON text.
# TODO: the stores will give each value a type that Arrow holds.
held(cell::Union{Missing,Real,AbstractString}) = cell
held(cell::Symbol) = String(cell)
# An empty list has no entry to take its type from. A list of numbers of one type goes as it is.
held(cell::AbstractVector) = isempty(cell) ? String[] : map(held, cell)
held(cell::AbstractVector{<:Base.BitInteger}) = cell
held(cell::AbstractVector{<:Base.IEEEFloat}) = cell
held(cell) = JSON.json(stated(cell))
# The value whose JSON text stands for `cell`.
stated(cell::Pair) = [held(cell.first), held(cell.second)]
stated(cell) = encoded(cell) ? cell : held(cell)
# Whether `held` gives the JSON text of `cell`.
encoded(cell) = !(cell isa Union{Missing,Real,AbstractString,Symbol,AbstractVector})

# The JSON text of each cell of `column`, and `missing` for a missing cell. The texts stand one after
# the other in the one string `text`, so a column of a million cells needs no string for each cell.
struct JSONCells <: AbstractVector{Union{Missing,SubString{String}}}
    text::String
    # The text of cell `i` starts at `starts[i]` and ends before `starts[i+1]`. JSON text is never
    # empty, so a cell without text is a missing one.
    starts::Vector{Int}
end
function JSONCells(column::AbstractVector)
    bytes, starts, next = UInt8[], sizehint!([1], length(column) + 1), 1
    for cell in column
        cell === missing || (next = JSON.json_into!(bytes, next, stated(cell)))
        push!(starts, next)
    end
    return JSONCells(String(resize!(bytes, next - 1)), starts)
end
Base.size(cells::JSONCells) = (length(cells.starts) - 1,)
Base.@propagate_inbounds function Base.getindex(cells::JSONCells, i::Int)
    first, next = cells.starts[i], cells.starts[i+1]
    return first == next ? missing : SubString(cells.text, first, next - 1)
end

# Bytes that MessagePack writes as one binary field: a vector, or the bytes of an `IOBuffer` from its
# start, which an answer takes with no copy. A `Vector{UInt8}` alone would become a list of numbers.
struct Binary{T<:Union{Vector{UInt8},IOBuffer}}
    bytes::T
end
MsgPack.msgpack_type(::Type{<:Binary}) = MsgPack.BinaryType()
MsgPack.to_msgpack(::MsgPack.BinaryType, binary::Binary) = binary
Base.length(binary::Binary{Vector{UInt8}}) = length(binary.bytes)
Base.length(binary::Binary{IOBuffer}) = position(seekend(binary.bytes))
Base.write(io::IO, binary::Binary{Vector{UInt8}}) = write(io, binary.bytes)
Base.write(io::IO, binary::Binary{IOBuffer}) = write(io, seekstart(binary.bytes))

# The columns of `table`, a `TablePart`, as the bytes of an Arrow IPC stream, written into `stream`
# in place of its earlier bytes. A column whose cells have several types, such as numbers and
# strings, or that holds values such as dictionaries or pairs, becomes the JSON text of each cell,
# and the stream marks it with the metadata `json` so that a client reads each cell as JSON. The
# code that runs depends on the types of the columns alone, so columns of other names compile
# nothing new.
function batch(table::TablePart, stream::IOBuffer=IOBuffer())::Binary
    names, columns, marked = Tables.columnnames(table), AbstractVector[], Dict{Symbol,Vector{Pair{String,String}}}()
    for name in names
        given = Tables.getcolumn(table, name)
        ## A column of numbers or of strings is written as it is, with no copy. Arrow.jl throws an
        ## error for text that is not valid UTF-8, such as that of a file in Latin-1.
        plain = eltype(given) <: Union{Missing,Real,AbstractString}
        column = plain ? given : any(encoded, given) ? nothing : map(held, given)
        if column === nothing || !isconcretetype(nonmissingtype(eltype(column)))
            column = JSONCells(given)
            marked[name] = ["json" => "true"]
        end
        push!(columns, column)
    end
    truncate(stream, 0)
    ## With `ntasks=1`, Arrow.jl writes on this task. Its other tasks would wait for the threads that
    ## run the code of the project, and a person who scrolls a table must not wait for these.
    Arrow.write(stream, TablePart(names, columns); ntasks=1, colmetadata=marked)
    return Binary(stream)
end

# The range that a read request gives as `[first, last]` or `[first, last, step]`, where `first`
# counts from 0 and `last` is left out; `nothing` asks for everything.
span(x) = x === nothing ? nothing : length(x) == 3 ? (Int(x[1])+1:Int(x[3]):Int(x[2])) : (Int(x[1])+1:Int(x[2]))

# What `wire` writes one reply with: the buffer of the connection, which the first table of the
# reply takes, whether a table took it, the path of each table in the reply, and the path to the
# value that `wire` writes now.
mutable struct Wiring
    const stream::IOBuffer
    taken::Bool
    const tables::Vector{Vector{Any}}
    const path::Vector{Any}
end
Wiring(stream::IOBuffer) = Wiring(stream, false, Vector{Any}[], Any[])

# A field of a read reply as MessagePack holds it: a range as a request gives it, a symbol as its
# text, bytes as a binary field, and a number that MessagePack has no type for as its text. A table
# is an Arrow IPC stream, and `wiring` adds its path, the names and positions that lead to it from
# the top of the reply, to the list `tables` of the reply. A position in a list counts from 0.
wire(x::Union{Bool,Base.BitInteger64,Base.IEEEFloat}, ::Wiring) = x
wire(x::Union{AbstractString,Nothing}, ::Wiring) = x
wire(::Missing, ::Wiring) = nothing
wire(x::Union{Symbol,AbstractChar}, ::Wiring) = string(x)
wire(x::Number, ::Wiring) = string(x)
wire(x::AbstractUnitRange, ::Wiring) = [first(x) - 1, last(x)]
wire(x::OrdinalRange, ::Wiring) = [first(x) - 1, last(x), step(x)]
wire(x::Vector{UInt8}, ::Wiring) = Binary(x)
wire(x::Union{Tuple,AbstractVector}, wiring::Wiring) = Any[wire_at(entry, n - 1, wiring) for (n, entry) in enumerate(x)]
wire(x::NamedTuple, wiring::Wiring) = Dict{String,Any}(String(name) => wire_at(value, String(name), wiring) for (name, value) in pairs(x))
wire(x::AbstractDict, wiring::Wiring) = Dict{String,Any}(string(key) => wire_at(value, string(key), wiring) for (key, value) in x)
wire(x::Union{DataBrowserCore.Workspace.ShownItems,DataBrowserCore.Workspace.CodeOutput}, wiring::Wiring) = wire(DataBrowserCore.Workspace.brief(x), wiring)
function wire(x::TablePart, wiring::Wiring)
    push!(wiring.tables, copy(wiring.path))
    ## The first table takes the buffer of the connection, which holds one stream at a time.
    stream = wiring.taken ? IOBuffer() : wiring.stream
    wiring.taken = true
    return batch(x, stream)
end

# `x`, which is at `step` from the value that `wiring` writes now, as `wire` writes it.
function wire_at(x, step, wiring::Wiring)
    push!(wiring.path, step)
    try
        return wire(x, wiring)
    finally
        pop!(wiring.path)
    end
end

# The reply to a read, as MessagePack holds it, with the list `tables` of the paths of its tables.
# The elements of an array go as a table of one column, `values`, with the size of the part read
# as `shape`.
function wire_reply(found::NamedTuple, stream::IOBuffer)::Dict{String,Any}
    haskey(found, :values) &&
        (found = merge(found, (; values=TablePart([:values], AbstractVector[vec(found.values)]), shape=collect(size(found.values)))))
    wiring = Wiring(stream)
    reply = wire(found, wiring)
    reply["tables"] = wiring.tables
    return reply
end

"""
    RuntimeServer

The server that `serve` returns. `address(server)` gives the address of its WebSocket, and `close`
ends it, with its connections, its plot windows and the hidden window that takes pictures. The last server that closes also stops the REPLs.
"""
struct RuntimeServer
    http::HTTP.Server
    token::String
    windows::Any
    # The number of clients that are connected now.
    clients::Threads.Atomic{Int}
    pictures::Any
end

"""
    address(server::RuntimeServer) -> String

The address of the WebSocket of `server`, such as `ws://127.0.0.1:40123/<token>`, where the token
is the random text that `serve` made. A client must connect to the whole address. An agent uses the same address with `http`
in place of `ws` (`AgentInterface.jl`).
"""
address(server::RuntimeServer)::String =
    "ws://" * HTTP.server_addr(server.http) * "/" * server.token

"""
    web_address(server::RuntimeServer) -> String

The address where `server` gives the web client, such as `http://127.0.0.1:4300/<token>/web/`. A browser that opens it
shows the workspace. On another device, such as a phone, the part `http://127.0.0.1:4300` becomes the address that a
private network gives the server; [`pair_device`](@ref) arranges this with Tailscale.
"""
web_address(server::RuntimeServer)::String = replace(address(server), r"^ws" => "http") * "/web/"

Base.show(io::IO, server::RuntimeServer) = print(io, "RuntimeServer(", repr(address(server)), ")")
Base.show(io::IO, ::MIME"text/plain", server::RuntimeServer) =
    print(io, "RuntimeServer\n  web client: ", web_address(server), "\n  WebSocket: ", address(server))

# The servers that are open. When Julia ends, `close_all` closes them.
const OPEN_SERVERS = Set{RuntimeServer}()
const OPEN_LOCK = ReentrantLock()

# Whether `close_all` runs when Julia ends. The first `serve` adds the hook, so that it runs before
# the hooks of the workspaces opened earlier, which close them.
const CLOSE_AT_EXIT = Threads.Atomic{Bool}(false)

function Base.close(server::RuntimeServer)
    none_open = @lock OPEN_LOCK (delete!(OPEN_SERVERS, server); isempty(OPEN_SERVERS))
    HTTP.forceclose(server.http)
    ## The workspaces of this process share its REPLs, as every REPL evaluates in the same `Main`.
    none_open && stop_repls()
    close(server.windows)
    close(server.pictures)
    return nothing
end

"""
    serve(workspace; port=0, user=nothing) -> RuntimeServer

Offer the runtime interface of `workspace` on a WebSocket at `ws://127.0.0.1:<port>/<token>`, and
return the server at once. With the port 0, the operating system picks a free one, and the address is a new
one each time. With a port of your own, the address stays the same when Julia starts again. The *token* is a
random text that `serve` makes, and the server refuses a client whose address lacks it: every
program of this computer reaches the port, but only the programs that get the address from
`address(server)` can use the workspace and its REPLs. A client that connects there, such as the page of DataBrowserLive, lists the views of the
workspace, follows their values and writes to them. `close` on the returned server ends every
connection. `serve` opens no window: `open_browser` does. The server also gives the web client at
[`web_address`](@ref), for a browser on this computer or on a phone.

```julia
using DataBrowser, DataBrowserCore
workspace = open_workspace(project)
tree = visualize!(workspace, TreeView(); id="tree")
visualize!(workspace, MetadataTable(; selection=selection(tree)); id="table")
server = DataBrowser.serve(workspace)
DataBrowser.address(server)  # "ws://127.0.0.1:40123/3f9c…"
# ...
close(server)
```

The server answers only this computer. [`pair_device`](@ref) starts another server, for the other devices of the user, and Tailscale passes
their connections on to it. That server gets the login of the user in Tailscale as `user`, and refuses each request that does not come
from a device of this user.

`serve` also calls `plot_windows` of DataBrowserPlots, which gives each plot window of a client a
figure of its own. `close` on the returned server also closes these windows.
"""
function serve(workspace; port::Integer=0, user::Union{Nothing,String}=nothing)::RuntimeServer
    windows = DataBrowserPlots.plot_windows(workspace)
    repls = REPLs(terminal_outputs(workspace))
    pictures = Pictures(workspace)
    token = port == 0 ? new_token() : kept_token(user === nothing ? SERVER_TOKEN : PAIRING_TOKEN)
    clients = Threads.Atomic{Int}(0)
    ## A request that did not come through Tailscale has no login, and that of the user is never empty.
    from_user(request) = user === nothing || !isempty(user) && HTTP.header(request, "Tailscale-User-Login", "") == user
    plain = HTTP.streamhandler() do request
        from_user(request) || return HTTP.Response(403, "Sign in to Tailscale on this device as the user of the computer.")
        file = request.method == "GET" ? web_file(workspace, token, request.target) : nothing
        return file === nothing ? serve_agent(workspace, repls, pictures, token, request) : serve_file(workspace, file)
    end
    http = HTTP.listen!("127.0.0.1", port) do stream
        ## A client opens a WebSocket. An agent and a browser send plain HTTP. Any other request gets
        ## the refusal of the agents.
        asked = stream.message
        (HTTP.WebSockets.isupgrade(asked) && from_user(asked) && allowed(asked.target, HTTP.header(asked, "Origin", ""), token, HTTP.header(asked, "Host", ""))) || return plain(stream)
        HTTP.WebSockets.upgrade(stream; check_origin=Returns(true)) do socket
            ## The interactive thread is the one that answers. A task of another thread wakes that
            ## thread for each message, which takes 0.05 to 0.1 ms: ten times the round trip of a
            ## small message.
            ## TODO: a read that takes long, such as a sorted table of a million rows, holds the
            ## interactive thread; give such a read to another thread.
            Threads.atomic_add!(clients, 1)
            try
                wait(errormonitor(Threads.@spawn :interactive Base.disable_sigint(() -> answer(workspace, repls, pictures, windows, socket))))
            finally
                Threads.atomic_sub!(clients, 1)
            end
        end
    end
    server = RuntimeServer(http, token, windows, clients, pictures)
    pictures.address = address(server)
    @lock OPEN_LOCK push!(OPEN_SERVERS, server)
    Threads.atomic_xchg!(CLOSE_AT_EXIT, true) || atexit(close_all)
    return server
end

# Answer the messages of one client until it disconnects.
function answer(workspace, repls::REPLs, pictures, windows, socket)::Nothing
    ## The subscriptions of the client, by its number.
    subscriptions = Dict{UInt32,Any}()
    answers = Channel{Pair{UInt32,Vector{UInt8}}}(Inf)
    sending = errormonitor(Threads.@spawn :interactive Base.disable_sigint(() -> try
        send_in_parts(part -> HTTP.WebSockets.send(socket, part), answers)
    catch error
        ## The client left, or the connection ended; Reseau reports a closed socket as a
        ## SystemError, such as "write: Broken pipe".
        error isa Union{InvalidStateException,HTTP.WebSockets.WebSocketError,Base.IOError,EOFError,SystemError} || rethrow()
    end))
    ## The Arrow streams of a read are written into a buffer that an earlier read left, so that an
    ## answer allocates little beyond its bytes. There is one buffer for each read that runs at once.
    streams, streams_lock = IOBuffer[], ReentrantLock()
    function send(id, message)
        bytes = MsgPack.pack(message)
        try
            put!(answers, UInt32(id) => bytes)
        catch error
            ## The client left before a read ended.
            error isa InvalidStateException || rethrow()
        end
        return nothing
    end
    ## Send what `work()` gives, or its error, as the answer to the message `id`.
    function answered(work, id)
        try
            ## The latest world, so that a message reaches the view types and methods defined after the client
            ## connected, such as those of a package that the user loads while a window is open.
            found = Base.invokelatest(work)
            found === nothing || send(id, found)
        catch error
            send(id, (; op="error", message=sprint(showerror, error)))
        end
        return nothing
    end
    try
        for bytes in socket
            message = MsgPack.unpack(bytes)
            op, id, address = get(message, "op", nothing), get(message, "id", 0), get(message, "address", "")
            ## The REPLs of the host, the pictures that it asks for, a plot window of the client, the setup of phones, or the workspace.
            window = get(message, "window", nothing)
            target = window !== nothing ? DataBrowserPlots.client_window(windows, window) :
                startswith(address, "repl/") ? repls : address == "pictures" ? pictures : address == "pairing" ? pairing(workspace) : workspace
            if op == "read"
                ## A read can wait, for the opening of the workspace, for the writer of `catalog.duckdb` or
                ## for a computation, so it runs in a task of its own: the messages after it, such as a
                ## click or a read of `status`, get their answers meanwhile.
                errormonitor(Threads.@spawn :interactive Base.disable_sigint(() -> begin
                    stream = @lock streams_lock isempty(streams) ? IOBuffer() : pop!(streams)
                    try
                        answered(id) do
                            part = something(get(message, "part", nothing), Dict{String,Any}())
                            ## The fields that name the part are the keyword arguments of `read`.
                            asked = [Symbol(name) => name in ("rows", "range", "fields") ? span(value) : name == "ranges" ? map(span, value) : value
                                for (name, value) in part]
                            wire_reply(read(target, address; asked...), stream)
                        end
                    finally
                        ## `answered` has copied the bytes of the buffer into the answer, so another read
                        ## can take it.
                        @lock streams_lock push!(streams, stream)
                    end
                end))
                continue
            end
            if op == "request" && (address in ("commands", "pairing") || startswith(address, "view/") && message["name"] != "view.remove")
                ## A command and what a view does with a message are code of the project and can compute for long, and Tailscale can take seconds, so
                ## they run on another thread than the answers.
                errormonitor(Threads.@spawn answered(() -> (; result=request(target, address, message["name"], message["arguments"])), id))
                continue
            end
            ## The other messages run one after another, so that a read sees the writes sent before it.
            answered(id) do
                if op == "subscribe"
                    ## A second subscription with a number replaces the first.
                    haskey(subscriptions, id) && close(pop!(subscriptions, id))
                    given = something(get(message, "part", nothing), Dict{String,Any}())
                    subscriptions[id] = subscribe(target, address; (Symbol(name) => value for (name, value) in given)...) do change
                        ## A plot window gives its new messages with the revision.
                        send(id, change isa NamedTuple ? wire_reply(change, IOBuffer()) : (; revision=change))
                    end
                    nothing
                elseif op == "unsubscribe"
                    haskey(subscriptions, id) && close(pop!(subscriptions, id))
                    nothing
                elseif op == "write"
                    write!(target, address, message["value"])
                    id == 0 ? nothing : Dict{String,Any}()
                elseif op == "request"
                    (; result=request(target, address, message["name"], message["arguments"]))
                elseif op == "ping"
                    Dict{String,Any}()
                else
                    error("The runtime interface has no op '$op'")
                end
            end
        end
    catch error
        error isa Union{HTTP.WebSockets.WebSocketError,Base.IOError,EOFError,SystemError} || rethrow()
    finally
        foreach(close, values(subscriptions))
        close(answers)
    end
    return nothing
end

# Add a view, as `visualize!` adds it, or remove one. `view.add` at `views` makes the view type named
# `type`, which `viewtypes` lists, as `linked` makes it with the selection whose id is `selection`,
# or the view `view` as saved in `databrowser.toml`, under the id `id`, which the client chooses;
# with `replace` true, it replaces the view with that id. It gives the id of the view. `view.remove` at `view/<id>` removes the view `id`, and gives it as it was saved in `databrowser.toml`.
# `viewtype.describe` at `viewtypes` adds the view type that a client describes, as `describe_view!`
# adds it, with `type`, its name, `kind`, which is the name when not given, `state`, the starting
# value of each state by its name, and `file`, the path of the file that draws the views.
# `part.change` at `file/<path>` changes the part of a code that a view in the code stands for, as `change_part!` does.
# Any other name at `view/<id>` is a message for the view `id`: `MoveTo` with the arguments `{position: 2.5}` sends it `MoveTo(2.5)`, as `send` does, and gives the answer.
# `command.run` at `commands` runs the command `name` of the project on the view with the id `view`, or
# on no view. It gives nothing back, since a command can return any Julia value.
function request(workspace, address::AbstractString, name::AbstractString, arguments)
    if name == "view.add" && address == "views" && haskey(arguments, "view")
        return (; id=DataBrowserAPI.id(visualize!(workspace, arguments["view"]; id=arguments["id"], replace=get(arguments, "replace", false))))
    elseif name == "view.add" && address == "views"
        type = arguments["type"]
        type in read(workspace, "viewtypes").table.type || error("The workspace has no view type '$type' to add")
        view = DataBrowserCore.Workspace.linked(workspace, DataBrowserCore.Workspace.default_view(workspace, type), get(arguments, "selection", nothing))
        return (; id=DataBrowserAPI.id(visualize!(workspace, view; id=arguments["id"], replace=get(arguments, "replace", false))))
    elseif name == "viewtype.describe" && address == "viewtypes"
        states = get(arguments, "state", Dict{String,Any}())
        describe_view!(workspace, arguments["type"], Symbol(get(arguments, "kind", arguments["type"])),
                       Pair{Symbol,Any}[Symbol(name) => states[name] for name in sort!(collect(keys(states)))]; file=get(arguments, "file", ""))
        return (; type=arguments["type"])
    elseif name == "part.change" && startswith(address, "file/")
        return DataBrowserCore.Workspace.change_part!(workspace, address, arguments)
    elseif name == "command.run" && address == "commands"
        view = get(arguments, "view", nothing)
        try
            run_command(workspace, arguments["name"]; view=view === nothing ? nothing : views(workspace)[view])
        catch error
            ## The client shows the message alone, and the REPL the stack trace too.
            @error "The command '$(arguments["name"])' failed" exception = (error, catch_backtrace())
            rethrow()
        end
        return nothing
    elseif name == "view.remove" && startswith(address, "view/") && count('/', address) == 1
        return unvisualize!(workspace, chopprefix(address, "view/"))
    elseif startswith(address, "view/") && count('/', address) == 1
        view = views(workspace)[chopprefix(address, "view/")]
        return send(view, DataBrowserCore.Workspace.message_of(view, name, arguments))
    end
    error("The host has no request '$name' at '$address'")
end
