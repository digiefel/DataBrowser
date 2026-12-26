"""
    RuntimeTransport

How the messages of the runtime interface of DataBrowser travel over a WebSocket, and which clients
may connect. Two servers speak the runtime interface: the Julia host, in `DataBrowser.serve`, and
the desktop app DataBrowserLive, through TerminalServer. Both load this package, so they cut
answers into parts and check clients in the same way.

An answer travels in *parts*, WebSocket messages of at most [`PART`](@ref) bytes of the answer, so
that a large answer, such as a table of a million rows, does not hold back the small answers of
other messages. Each part starts with the id of the message that it answers and a byte that marks
the last part:

```text
┌──────────────────────────┬────────────────────┬──────────────────────────┐
│ id: 4 bytes little-endian│ 1 in the last part │ up to 1 MB of the answer  │
│ 07 00 00 00              │ 01                 │ 93 a8 72 65 …            │
└──────────────────────────┴────────────────────┴──────────────────────────┘
```

A server listens on 127.0.0.1, which every program and every user of the computer reaches. So the
server makes a *token*, a random text, when it starts, and puts it in the path of its address, as in
`ws://127.0.0.1:40123/3f9c…`. It refuses a client whose address lacks the token, and a page whose
origin is another site.

The package is trim-safe: `juliac --trim=safe` compiles the desktop app with it.
"""
module RuntimeTransport

import Random

export PART, send_in_parts, Parts, receive!, new_token, allowed

"""
    PART

The most bytes of an answer that one part holds: 1 MB (2^20 bytes).
"""
const PART = 1 << 20

"""
    send_in_parts(send, answers::Channel{Pair{UInt32,Vector{UInt8}}})

Send each answer that `answers` takes, a message id with the bytes of its answer, in parts that take
turns: after one part of an answer, the next part of every other waiting answer goes first. `send`
takes the bytes of one part and sends them as a binary WebSocket message. Return once `answers`
closes; an error of `send`, such as a closed connection, ends the function too.
"""
function send_in_parts(send::F, answers::Channel{Pair{UInt32,Vector{UInt8}}})::Nothing where {F}
    ## The answers to send, each with the count of its bytes already sent.
    turns = Tuple{UInt32,Vector{UInt8},Int}[]
    try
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
            send(part(id, stop == length(bytes), bytes, sent, stop))
            stop < length(bytes) && push!(turns, (id, bytes, stop))
        end
    catch error
        error isa InvalidStateException || rethrow()
    end
    return nothing
end

# The part of the answer `id` with the bytes after `sent` up to `stop` of `bytes`.
function part(id::UInt32, last::Bool, bytes::Vector{UInt8}, sent::Int, stop::Int)::Vector{UInt8}
    part = Vector{UInt8}(undef, 5 + stop - sent)
    for i in 1:4
        part[i] = UInt8((id >> (8 * (i - 1))) & 0xff)
    end
    part[5] = last ? 0x01 : 0x00
    copyto!(part, 6, bytes, sent + 1, stop - sent)
    return part
end

"""
    Parts()

The parts of answers that a client has received, kept until the last part of each answer arrives.
[`receive!`](@ref) adds a part.
"""
struct Parts
    pending::Dict{UInt32,Vector{UInt8}}
end

Parts() = Parts(Dict{UInt32,Vector{UInt8}}())

"""
    receive!(parts::Parts, part::AbstractVector{UInt8}) -> Union{Nothing,Pair{UInt32,Vector{UInt8}}}

Add `part`, a WebSocket message from a server, to `parts`. When it is the last part of its answer,
give the message id and the bytes of the whole answer, and forget them; otherwise give `nothing`.
"""
function receive!(parts::Parts, part::AbstractVector{UInt8})::Union{Nothing,Pair{UInt32,Vector{UInt8}}}
    id = UInt32(part[1]) | UInt32(part[2]) << 8 | UInt32(part[3]) << 16 | UInt32(part[4]) << 24
    append!(get!(Vector{UInt8}, parts.pending, id), view(part, 6:length(part)))
    part[5] == 0x01 || return nothing
    return id => pop!(parts.pending, id)
end

"""
    new_token() -> String

A new random token of 32 hexadecimal digits, from the random source of the operating system.
"""
new_token()::String = bytes2hex(rand(Random.RandomDevice(), UInt8, 16))

"""
    allowed(path, origin, token, host="") -> Bool

Whether a server whose token is `token` accepts a client that asks to open a WebSocket at `path`,
the path of its HTTP request, and sends the header `Origin` with the value `origin`, or "" without
one. The path must be `/` and the token. Besides, the origin must be one of these:

- none, as from a program that is no page, such as Julia;
- the window of NativeWebViews;
- a webpage from a server on this computer, such as the development server of DataBrowserLive;
- the web client that this server gave, whose origin is `host`, the value of the header `Host` of the request.

A page of any other site that the user visits in a browser is refused.
"""
function allowed(path::AbstractString, origin::AbstractString, token::String, host::AbstractString="")::Bool
    return same_token(path, token) && (trusted(origin) || origin in ("https://" * host, "http://" * host))
end

# Whether the path `given` is `/` and the token, in a time that does not depend on the first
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

function trusted(origin::AbstractString)::Bool
    isempty(origin) && return true
    origin in ("nativewebviews://localhost", "https://nativewebviews.localhost") && return true
    return occursin(r"^https?://(localhost|127\.0\.0\.1|\[::1\])(:\d+)?$", origin)
end

end
