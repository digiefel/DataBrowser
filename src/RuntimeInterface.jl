# The *runtime interface* is the protocol between a client, which shows the views of a workspace,
# and the Julia process that holds the workspace. `serve` offers it on a WebSocket of this machine,
# which a web page, such as the one of DataBrowserLive, opens with `new WebSocket(url)`. Each
# message of the client is one MessagePack map with a field `op`, and the client gives each
# subscription, read and request a number `id` of its own:
#
# ```text
#     client                                               host
#     {op: "subscribe", id, address: A}                 ─▶
#                                                       ◀─ {revision: N}
#                                                          now, and again at each new revision
#     {op: "unsubscribe", id}                           ─▶
#     {op: "read", id, address: A,
#      part: {path: [...], rows: [first, last], ...}}   ─▶
#                                                       ◀─ {revision: N, working: B, kind: K, ...}
#     {op: "write", address: A, value: V}               ─▶
#     {op: "request", id, address: A,
#      name: NAME, arguments: {...}}                    ─▶
#                                                       ◀─ {result: ...}
# ```
#
# Each answer is a MessagePack map too, and travels in parts of at most 1 MB, each a WebSocket
# message of its own: the `id` as 4 little-endian bytes, a byte that is 1 in the last part, and
# the bytes of the part. The answers that wait take turns, one part each, so that a small answer
# does not wait for the end of a large one.
#
# The addresses that start with `repl/` name the REPLs of the host, which `REPLs.jl` describes, and
# the requests `repl.start` and `repl.stop` start and stop them. The addresses that start with
# `plot/` name the plot windows of the clients, which the extension of DataBrowserPlots for
# WgpuMakie describes, and the requests `plot.open` and `plot.close` open and close them. Every
# other address names a value of the workspace. The request `view.add` at `views` adds a view of a
# type that `viewtypes` lists, or a view as `databrowser.toml` keeps it, and `view.remove` at
# `view/<id>` removes the view `id`.
#
# An *address* names a value of the workspace, such as `views` or `view/metadata1/content`, and a
# *revision* is a number that increases each time the value changes: see `subscribe`, `read` and
# `write!` of DataBrowserCore, which answer these messages. The address `layout` holds one value
# for the client to keep which windows it shows, and where: a write gives it any value that JSON
# can hold, and a read returns that value as JSON text.
#
# A read gives a part of a value of any type. `part` is an open map: its fields are the keyword
# arguments of `read` of DataBrowserCore, which name the part: `path`, `rows`, `columns`, `sort`,
# `ranges`, `range`, `fields` and `mime`. The answer is an open map too: beside `revision` and
# `working`, it holds `kind`, the kind of the value, and the fields that `read` returns for that
# kind. For the content of a view, at `view/<id>/content`, the other fields of `part` are values
# of its states, such as `first` and `count`, for this read alone. Four things differ from Julia:
#
# - A range is `[first, last]`, where `first` counts from 0 and `last` is left out, or
#   `[first, last, step]`. So `rows: [0, 30]` asks for the first 30 rows.
# - `table` is a MessagePack binary field that holds the rows as an Arrow IPC stream. A column
#   whose cells have several types, such as numbers and strings, holds the JSON text of each cell,
#   and its Arrow field has the metadata `json`.
# - `content`, what `read(workspace, view)` returns, is a map for a named tuple. `tables` names the fields of this
#   map that hold a table, each an Arrow IPC stream as above.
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
import Random

# A cell as an Arrow column can hold it: numbers, strings and lists of them stay, a pair becomes
# the JSON text of the list of its two values, as `databrowser.toml` holds it, and any other value,
# such as a dictionary or a struct, becomes its JSON text.
# TODO: the stores will give each value a type that Arrow holds.
held(cell::Union{Missing,Real,AbstractString}) = cell
held(cell::Symbol) = String(cell)
# An empty list has no entry to take its type from.
held(cell::AbstractVector) = isempty(cell) ? String[] : map(held, cell)
held(cell::Pair) = JSON.json([held(cell.first), held(cell.second)])
held(cell) = JSON.json(cell)
# Whether `held` gives the JSON text of `cell`.
encoded(cell) = !(cell isa Union{Missing,Real,AbstractString,Symbol,AbstractVector})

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
        ## A column of numbers or of strings is written as it is, with no copy.
        column = eltype(given) <: Union{Missing,Real,AbstractString} ? given : map(held, given)
        if !isconcretetype(nonmissingtype(eltype(column))) || column !== given && any(encoded, given)
            ## A cell that `held` gave as JSON text stays as it is.
            column = Union{Missing,String}[cell === missing ? missing : encoded(value) ? cell : JSON.json(cell) for (cell, value) in zip(column, given)]
            marked[name] = ["json" => "true"]
        end
        push!(columns, column)
    end
    ## The messages of the stream, as `Arrow.write` writes them: the schema, the values of each
    ## dictionary-encoded column, the rows, and the end. `Arrow.write` gives each message to a
    ## second task, and waking the thread of that task takes longer than writing a small table.
    ## TODO: these functions are internal to Arrow.jl; ask Arrow.jl for a writer on the calling task.
    ## TODO: Arrow.jl allocates about 8 KB for each stream, and copies of the columns: about 40 KB
    ## for 200 lines of a tree. A writer of our own for columns of strings, numbers and booleans
    ## would write them with no copy.
    encodings, blocks = Dict{Int64,Any}(), (Arrow.Block[], Arrow.Block[])
    truncate(stream, 0)
    rows = Arrow.toarrowtable(TablePart(names, columns), encodings, false, nothing, true, false, false, Arrow.DEFAULT_MAX_DEPTH, nothing,
        Arrow._normalizecolmeta(isempty(marked) ? nothing : marked))
    ## Arrow.jl gives its table a schema with the names in its type, for which Julia compiles the
    ## functions that write the messages again; a stored schema keeps them out of the type.
    schema = Ref(Tables.Schema(names, map(eltype, rows.cols); stored=true))
    rows = Arrow.ToArrowTable(schema[], rows.cols, rows.metadata, rows.dictencodingdeltas)
    write(stream, Arrow.makeschemamsg(schema[], rows), blocks, schema, 8)
    for (id, encoding) in sort!(collect(encodings); by=first, rev=true)
        values = encoding.value.data
        write(stream, Arrow.makedictionarybatchmsg(Tables.Schema((:col,), (eltype(values),)), (col=values,), id, false, 8), blocks, schema, 8)
    end
    write(stream, Arrow.makerecordbatchmsg(schema[], rows, 8), blocks, schema, 8)
    write(stream, Arrow.Message(UInt8[], nothing, 0, true, false, Arrow.Meta.Schema), blocks, schema, 8)
    return Binary(stream)
end

# The range that a read request gives as `[first, last]` or `[first, last, step]`, where `first`
# counts from 0 and `last` is left out; `nothing` asks for everything.
span(x) = x === nothing ? nothing : length(x) == 3 ? (Int(x[1])+1:Int(x[3]):Int(x[2])) : (Int(x[1])+1:Int(x[2]))

# A field of a read reply as MessagePack holds it: a range as a request gives it, a symbol as its
# text, bytes as a binary field, and a number that MessagePack has no type for as its text.
wire(x::Union{Bool,Base.BitInteger64,Base.IEEEFloat}) = x
wire(x::Union{AbstractString,Nothing}) = x
wire(::Missing) = nothing
wire(x::Union{Symbol,AbstractChar}) = string(x)
wire(x::Number) = string(x)
wire(x::AbstractUnitRange) = [first(x) - 1, last(x)]
wire(x::OrdinalRange) = [first(x) - 1, last(x), step(x)]
wire(x::Vector{UInt8}) = Binary(x)
wire(x::Union{Tuple,AbstractVector}) = Any[wire(entry) for entry in x]
wire(x::NamedTuple) = Dict{String,Any}(String(name) => wire(value) for (name, value) in pairs(x))
wire(x::AbstractDict) = Dict{String,Any}(string(key) => wire(value) for (key, value) in x)

# The origins of the pages that may connect: the window of NativeWebViews, a page of a server on
# this machine, such as the development server of DataBrowserLive, and a client that is no page,
# which sends no origin. A page of any other site that the user visits in a browser could
# otherwise drive the workspace and its REPLs.
function trusted(origin::Union{AbstractString,Nothing})::Bool
    origin === nothing && return true
    origin in ("nativewebviews://localhost", "https://nativewebviews.localhost") && return true
    return occursin(r"^https?://(localhost|127\.0\.0\.1|\[::1\])(:\d+)?$", origin)
end

"""
    RuntimeServer

The server that `serve` returns. `address(server)` gives the address of its WebSocket, and `close`
ends it, with its connections, its REPLs and its plot windows.
"""
struct RuntimeServer
    websocket::HTTP.WebSockets.Server
    token::String
    repls::REPLs
    windows::Any
end

"""
    address(server::RuntimeServer) -> String

The address of the WebSocket of `server`, such as `ws://127.0.0.1:40123/<token>`, where the token
is the random text that `serve` made. A client must connect to the whole address.
"""
address(server::RuntimeServer)::String =
    "ws://" * HTTP.WebSockets.server_addr(server.websocket) * "/" * server.token

# Whether the path `given` is `/` and `token`, in a time that does not depend on the first
# character where they differ, so that a program cannot guess the token one character at a time.
function same_token(given::AbstractString, token::String)::Bool
    expected = codeunits("/" * token)
    bytes = codeunits(given)
    length(bytes) == length(expected) || return false
    difference = 0x00
    for i in eachindex(expected)
        difference |= bytes[i] ⊻ expected[i]
    end
    return difference == 0x00
end

Base.isopen(server::RuntimeServer) = !HTTP.WebSockets._server_shutting_down(server.websocket)

# The servers that are open. When Julia ends, `close_all` closes them.
const OPEN_SERVERS = Set{RuntimeServer}()
const OPEN_LOCK = ReentrantLock()

function Base.close(server::RuntimeServer)
    @lock OPEN_LOCK delete!(OPEN_SERVERS, server)
    close(server.websocket)
    close(server.repls)
    close(server.windows)
    return nothing
end

"""
    serve(workspace; port=0) -> RuntimeServer

Offer the runtime interface of `workspace` on a WebSocket at `ws://127.0.0.1:<port>/<token>`, and
return the server at once. With the port 0, the operating system picks a free one. The *token* is a
random text that `serve` makes, and the server refuses a client whose address lacks it: every
program of this computer reaches the port, but only the programs that get the address from
`address(server)` can use the workspace and its REPLs. A client that connects there, such as the page of DataBrowserLive, lists the views of the
workspace, follows their values and writes to them. `close` on the returned server ends every
connection. `serve` opens no window: `open_browser` does.

```julia
using DataBrowser, DataBrowserCore
workspace = open_workspace(project)
tree = visualize!(workspace, TreeView())
visualize!(workspace, MetadataTable(; selection=selection(tree)))
server = DataBrowser.serve(workspace)
DataBrowser.address(server)  # "ws://127.0.0.1:40123/3f9c…"
# ...
close(server)
```

`serve` also calls `plot_windows` of DataBrowserPlots, which gives each plot window of a client a
figure of its own. `close` on the returned server also closes these windows.
"""
function serve(workspace; port::Integer=0)::RuntimeServer
    windows = DataBrowserPlots.plot_windows(workspace)
    repls = REPLs()
    token = bytes2hex(rand(Random.RandomDevice(), UInt8, 16))
    allowed(request, origin) = same_token(request.target, token) && trusted(origin)
    websocket = HTTP.WebSockets.listen!("127.0.0.1", port; check_origin=allowed) do socket
        ## The interactive thread is the one that answers. A task of another thread wakes that
        ## thread for each message, which takes 0.05 to 0.1 ms: ten times the round trip of a
        ## small message.
        ## TODO: a read that takes long, such as a sorted table of a million rows, holds the
        ## interactive thread; give such a read to another thread.
        wait(errormonitor(Threads.@spawn :interactive answer(workspace, repls, windows, socket)))
    end
    server = RuntimeServer(websocket, token, repls, windows)
    @lock OPEN_LOCK push!(OPEN_SERVERS, server)
    return server
end

# The size of the parts in which an answer travels.
const PART = 1 << 20

# Send each answer that `answers` takes to `socket`, in parts that take turns, until `answers` closes.
function send_answers(socket, answers::Channel{Pair{UInt32,Vector{UInt8}}})::Nothing
    ## The answers to send, each with the number of its bytes already sent.
    turns = Tuple{UInt32,Vector{UInt8},Int}[]
    part = IOBuffer()
    while true
        if isempty(turns)
            id, bytes = take!(answers)
            push!(turns, (id, bytes, 0))
        end
        while isready(answers)
            id, bytes = take!(answers)
            push!(turns, (id, bytes, 0))
        end
        id, bytes, sent = popfirst!(turns)
        stop = min(length(bytes), sent + PART)
        truncate(part, 0)
        write(part, htol(id), UInt8(stop == length(bytes)), view(bytes, sent+1:stop))
        HTTP.WebSockets.send(socket, take!(part))
        stop < length(bytes) && push!(turns, (id, bytes, stop))
    end
end

# Answer the messages of one client until it disconnects.
function answer(workspace, repls::REPLs, windows, socket)::Nothing
    ## The subscriptions of the client, by its number.
    subscriptions = Dict{UInt32,Any}()
    answers = Channel{Pair{UInt32,Vector{UInt8}}}(Inf)
    sending = errormonitor(Threads.@spawn :interactive try
        send_answers(socket, answers)
    catch error
        ## The client left, or the connection ended; Reseau reports a closed socket as a
        ## SystemError, such as "write: Broken pipe".
        error isa Union{InvalidStateException,HTTP.WebSockets.WebSocketError,Base.IOError,EOFError,SystemError} || rethrow()
    end)
    ## Each Arrow stream of a read is written into the same buffer as the one before, so that an
    ## answer allocates little beyond its bytes.
    stream = IOBuffer()
    send(id, message) = isopen(answers) && put!(answers, UInt32(id) => MsgPack.pack(message))
    try
        for bytes in socket
            message = MsgPack.unpack(bytes)
            op, id, address = get(message, "op", nothing), get(message, "id", 0), get(message, "address", "")
            ## The REPLs of the host, the plot windows of the clients, or the workspace.
            target = startswith(address, "repl/") ? repls : startswith(address, "plot/") ? windows : workspace
            try
                if op == "subscribe"
                    ## A second subscription with a number replaces the first.
                    haskey(subscriptions, id) && close(pop!(subscriptions, id))
                    subscriptions[id] = subscribe(target, address) do revision
                        send(id, (; revision))
                    end
                elseif op == "unsubscribe"
                    haskey(subscriptions, id) && close(pop!(subscriptions, id))
                elseif op == "read"
                    part = something(get(message, "part", nothing), Dict{String,Any}())
                    ## The fields that name the part are the keyword arguments of `read`.
                    asked = (Symbol(name) => name in ("rows", "range", "fields") ? span(value) : name == "ranges" ? map(span, value) : value
                        for (name, value) in part)
                    found = read(target, address; asked...)
                    reply = wire(Base.structdiff(found, (; table=0, values=0, content=0)))
                    if haskey(found, :content)
                        (; content) = found
                        names = content isa NamedTuple ? [name for name in keys(content) if content[name] isa TablePart] : Symbol[]
                        ## The first table takes the buffer of the connection, which holds one stream at a time.
                        tables = Dict{String,Any}(String(name) => batch(content[name], i == 1 ? stream : IOBuffer()) for (i, name) in enumerate(names))
                        rest = isempty(names) ? wire(content) : wire(NamedTuple(found for found in pairs(content) if !(found.first in names)))
                        merge!(reply, Dict("content" => isempty(names) ? rest : merge!(rest, tables), "tables" => String.(names)))
                    end
                    haskey(found, :table) && (reply["table"] = batch(found.table, stream))
                    haskey(found, :values) && merge!(reply, Dict("values" => batch(TablePart([:values], AbstractVector[vec(found.values)])), "shape" => collect(size(found.values))))
                    send(id, reply)
                elseif op == "write"
                    write!(target, address, message["value"])
                elseif op == "request"
                    result = request(target, address, message["name"], message["arguments"])
                    send(id, (; result))
                else
                    error("The runtime interface has no op '$op'")
                end
            catch error
                send(id, (; op="error", message=sprint(showerror, error)))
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
# or the view `view` as `databrowser.toml` keeps it, under the id `id` when given; it gives the id
# of the view. `view.remove` at `view/<id>` removes the view `id`, and gives it as `databrowser.toml` kept it.
function request(workspace, address::AbstractString, name::AbstractString, arguments)
    if name == "view.add" && address == "views" && haskey(arguments, "view")
        ## The type may come from a script that ran after this task started.
        return (; id=Base.invokelatest(() -> DataBrowserAPI.id(visualize!(workspace, arguments["view"]; id=get(arguments, "id", nothing)))))
    elseif name == "view.add" && address == "views"
        type = arguments["type"]
        type in read(workspace, "viewtypes").table.type || error("The workspace has no view type '$type' to add")
        ## The type may come from a script that ran after this task started.
        view = Base.invokelatest(() -> DataBrowserCore.Workspace.linked(workspace, DataBrowserCore.Workspace.named(type), get(arguments, "selection", nothing)))
        return (; id=DataBrowserAPI.id(visualize!(workspace, view)))
    elseif name == "view.remove" && startswith(address, "view/") && count('/', address) == 1
        return unvisualize!(workspace, chopprefix(address, "view/"))
    end
    error("The host has no request '$name' at '$address'")
end
