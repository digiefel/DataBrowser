# The *runtime interface* is the protocol between a client, which shows the views of a workspace,
# and the Julia process that holds the workspace. `serve` offers it on a Unix domain socket.
# Each frame is a 4-byte little-endian length followed by one MessagePack map with a field `op`:
#
# ```text
#     client                                               host
#     {op: "hello"}                                     ─▶
#                                                       ◀─ {op: "hello", capabilities: ["subscribe", "read", "write", "request"]}
#     {op: "subscribe", address: A}                     ─▶
#                                                       ◀─ {op: "revision", address: A, revision: N}
#                                                          now, and again at each new revision
#     {op: "unsubscribe", address: A}                   ─▶
#     {op: "read", request: R, address: A,
#      path: [...], rows: [first, last], ...}           ─▶
#                                                       ◀─ {op: "read", request: R, address: A, revision: N,
#                                                           working: B, kind: K, ...}
#     {op: "write", address: A, value: V}               ─▶
#     {op: "request", request: R, address: A,
#      name: NAME, arguments: {...}}                    ─▶
#                                                       ◀─ {op: "reply", request: R, result: ...}
# ```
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
# A read gives a part of a value of any type. The request is an open map: beside `op`, `request`
# and `address`, its fields are the keyword arguments of `read` of DataBrowserCore, which name the
# part: `path`, `rows`, `columns`, `sort`, `ranges`, `range`, `fields` and `mime`. The reply is an open map
# too: beside `revision` and `working`, it holds `kind`, the kind of the value, and the fields that
# `read` returns for that kind. For the content of a view, at `view/<id>/content`, the other fields of the request
# are values of its states, such as `first` and `count`, for this read alone. Four things differ from Julia:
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
# the data of an item that is computed or loaded. The reply then holds the last value, or `missing`
# as a scalar, and a new revision follows. When the computation failed, the read gets the reply `error`.
# A request that fails gets the reply `{op: "error", request: R, message: "..."}`, where `request`
# is nil for a message other than a read.

import Arrow
using Arrow: Tables
import JSON
import MsgPack
import Sockets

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

# The start of the path of each socket of the project that `workspace` opened, such as
# `/tmp/databrowser-501/0f3a…`, where 501 is the number of the user. A project has the same sockets
# each time it opens. The operating system limits the path of a socket to about 100 bytes, so the
# path holds a hash of the folder and the name of the project, whatever their length.
function sockets(workspace)::String
    project = realpath(workspace.folder) * "\n" * DataBrowserAPI.project_name(workspace.project)
    return "/tmp/databrowser-$(Libc.getuid())/" * bytes2hex(DataBrowserCore.Workspace.sha1(project))[1:16]
end

# Bytes that MessagePack writes as one binary field: a vector, or the bytes of an `IOBuffer` from its
# start, which a frame takes with no copy. A `Vector{UInt8}` alone would become a list of numbers.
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

"""
    serve(workspace) -> Sockets.PipeServer

Offer the runtime interface of `workspace` on a Unix domain socket, and return the server at
once. A client that connects there, such as the DataBrowserLive application, lists the views of
the workspace, follows their values and writes to them. `close` on the returned server ends
every connection. `serve` opens no window.

```julia
using DataBrowser, DataBrowserCore
workspace = open_workspace(project)
tree = visualize!(workspace, TreeView())
visualize!(workspace, MetadataTable(; selection=selection(tree)))
server = DataBrowser.serve(workspace)
# ...
close(server)
```

The socket is the file `/tmp/databrowser-<user number>/<hash>-host.sock`, where the hash stands for
the folder and the name of the project. To start DataBrowserLive by hand, set the environment
variable `DATABROWSER_WORKSPACE` to `workspace.folder`, and `DATABROWSER_SOCKETS` to
`DataBrowser.sockets(workspace)`. `close` on the server removes the socket, and so does the end of
the Julia process. After a crash, the next `serve` of the project replaces the socket. `serve`
throws when the project is already served.

`serve` also calls `plot_windows` of DataBrowserPlots, which gives each plot window of a client a
figure of its own. `close` on the returned server also closes these windows.
"""
function serve(workspace)
    ## TODO: a named pipe on Windows.
    path = sockets(workspace) * "-host.sock"
    served = try
        close(Sockets.connect(path))
        true
    catch
        ## No socket, or the socket of a host that ended without `close`.
        false
    end
    served && error("The project '$(DataBrowserAPI.project_name(workspace.project))' of '$(workspace.folder)' is already served: close its browser or its server first")
    mkpath(dirname(path))
    rm(path; force=true)
    server = Sockets.listen(path)
    ## `close` removes the socket.
    atexit(() -> close(server))
    windows = DataBrowserPlots.plot_windows(workspace)
    repls = REPLs()
    errormonitor(Threads.@spawn begin
        clients = Sockets.PipeEndpoint[]
        try
            while true
                client = Sockets.accept(server)
                ## The operating system gives a socket a buffer of 8 KiB on macOS. With 1 MiB,
                ## the reply to the read of a table of 8 MB is sent in about half the time.
                ccall(:uv_send_buffer_size, Cint, (Ptr{Cvoid}, Ref{Cint}), client.handle, 1 << 20)
                push!(filter!(isopen, clients), client)
                ## The interactive thread is the one that reads and writes the sockets. A task
                ## of another thread wakes that thread for each message, which takes 0.05 to
                ## 0.1 ms: ten times the round trip of a small message.
                ## TODO: a read that takes long, such as a sorted table of a million rows,
                ## holds the interactive thread; give such a read to another thread.
                errormonitor(Threads.@spawn :interactive answer(workspace, repls, windows, client))
            end
        catch error
            ## `close` on the server ends `accept` with an error.
            isopen(server) && rethrow()
        finally
            close(repls)
            close(windows)
            ## The clients disconnect last: precompilation waits for that to know that this task ends.
            foreach(close, clients)
        end
    end)
    return server
end

# Answer the messages of one client until it disconnects.
function answer(workspace, repls::REPLs, windows, socket)::Nothing
    subscriptions = Dict{String,Any}()
    sending = ReentrantLock()
    ## One frame: the length of the map, then the map. A client that left takes no frame. Each frame
    ## and each Arrow stream of a read is written into the same buffer as the one before, so that
    ## a reply allocates little beyond its bytes.
    frame, stream = IOBuffer(), IOBuffer()
    function send(message)
        @lock sending begin
            truncate(frame, 0)
            write(frame, htol(UInt32(0)))
            MsgPack.pack(frame, message)
            mapsize = position(frame) - 4
            write(seekstart(frame), htol(UInt32(mapsize)))
            try
                write(socket, seekstart(frame))
            catch error
                error isa Base.IOError || rethrow()
            end
        end
    end
    try
        while !eof(socket)
            message = MsgPack.unpack(read(socket, ltoh(read(socket, UInt32))))
            op, address = get(message, "op", nothing), get(message, "address", "")
            ## The REPLs of the host, the plot windows of the clients, or the workspace.
            target = startswith(address, "repl/") ? repls : startswith(address, "plot/") ? windows : workspace
            try
                if op == "hello"
                    send((; op="hello", capabilities=["subscribe", "read", "write", "request"]))
                elseif op == "subscribe"
                    ## A second subscription to an address replaces the first, and sends the
                    ## revision again.
                    haskey(subscriptions, address) && close(pop!(subscriptions, address))
                    subscriptions[address] = subscribe(target, address) do revision
                        send((; op="revision", address, revision))
                    end
                elseif op == "unsubscribe"
                    haskey(subscriptions, address) && close(pop!(subscriptions, address))
                elseif op == "read"
                    ## The fields that name the part are the keyword arguments of `read`.
                    asked = (Symbol(name) => name in ("rows", "range", "fields") ? span(value) : name == "ranges" ? map(span, value) : value
                        for (name, value) in message if !(name in ("op", "request", "address")))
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
                    send(merge!(reply, Dict("op" => "read", "request" => message["request"], "address" => address)))
                elseif op == "write"
                    write!(target, address, message["value"])
                elseif op == "request"
                    result = request(target, address, message["name"], message["arguments"])
                    send((; op="reply", request=message["request"], result))
                else
                    error("The runtime interface has no op '$op'")
                end
            catch error
                send((; op="error", request=get(message, "request", nothing), message=sprint(showerror, error)))
            end
        end
    finally
        foreach(close, values(subscriptions))
        close(socket)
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
