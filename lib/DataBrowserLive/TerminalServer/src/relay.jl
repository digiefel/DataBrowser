# A REPL of the Julia host runs in the Julia process, while its terminal belongs to the desktop app. A
# *relay*, a small process that the app starts in the terminal as it starts a shell, joins the two: it
# sends the keys to Julia and prints the text that Julia sends.
#
# ```text
#     app ══ PTY ══ terminal ── relay ◀── WebSocket ──▶ Julia: the REPL
#                      └─ a program that the REPL runs, such as vim, while it runs
# ```
#
# Julia opens no terminal itself, because a process on Windows can use one console only, and Julia
# runs several REPLs. The relay works the same way on every system; `console_unix.jl` and
# `console_windows.jl` hold what differs.
#
# Each message of the WebSocket is a letter and the bytes that belong to it:
#
# | From Julia | The relay |
# | --- | --- |
# | `o` text | prints the text |
# | `r` | sends each key as it comes, for the prompt, which draws the line itself |
# | `l` | shows the keys as the user types them, and sends each line at Enter, for code such as `readline()` |
# | `p` | leaves the keys to a program that Julia is about to start in the terminal, until the next `r` or `l`, and answers `p` |
# | `x` | ends |
#
# | From the relay | Meaning |
# | --- | --- |
# | `h` number, a line feed, path | the first message: the number of the relay's process, and the path of its terminal on macOS and Linux |
# | `k` keys | the user typed these bytes |
# | `c` | the user pressed Ctrl+C while Julia evaluates |
# | `p` | the program can start |
#
# TODO: Ctrl+D on an empty line does not end the input of code such as `read(stdin, String)`.

# What the relay does with the keys: the messages `r`, `l` and `p`.
@enum KeyMode RAW LINES PROGRAM

"""
    Relay

The state of a relay: its `console`, the connection to Julia, what it does with the keys, and the
line that the user is typing while Julia evaluates. `program` is notified once the keys belong to the
program that Julia starts. `host` is the number of the Julia process that Ctrl+C interrupts as a
whole, for the REPL of the terminal where Julia started, or 0.
"""
mutable struct Relay
    const console::Console
    const socket::TCP.Conn
    const websocket::WS.WSConn
    const lock::ReentrantLock
    const host::Int
    const line::Vector{UInt8}
    const program::Base.Event
    @atomic mode::KeyMode
    @atomic ended::Bool
end

# Send Julia a message: the letter `kind`, then `bytes`.
function tell(relay::Relay, kind::Char, bytes::Vector{UInt8}=UInt8[])
    @lock relay.lock begin
        WS.ws_send_frame!(relay.websocket, 0x02, pushfirst!(copy(bytes), UInt8(kind)))
        write(relay.socket, WS.ws_get_outgoing_data!(relay.websocket))
    end
    return nothing
end

# Connect to the WebSocket at `address`, such as `ws://127.0.0.1:40123/<token>`. Give the socket and the
# bytes that came after the answer of the server.
function connect_websocket(address::String)::Tuple{TCP.Conn,Vector{UInt8}}
    found = match(r"^ws://127\.0\.0\.1:(\d+)(/.*)$", address)
    found === nothing && error("not an address of a REPL")
    port, path = something(found.captures[1]), something(found.captures[2])
    socket = TCP.connect(TCP.loopback_addr(parse(Int, port)))
    write(socket, "GET " * path * " HTTP/1.1\r\nHost: 127.0.0.1:" * port * "\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" *
                  "Sec-WebSocket-Key: " * WS.ws_random_handshake_key() * "\r\nSec-WebSocket-Version: 13\r\n\r\n")
    received = UInt8[]
    while true
        append!(received, readavailable(socket))
        stop = findfirst(codeunits("\r\n\r\n"), received)
        if stop !== nothing
            startswith(String(received[1:last(stop)]), "HTTP/1.1 101") || error("the host refused the connection")
            return socket, received[last(stop)+1:end]
        end
        eof(socket) && error("the host closed the connection")
    end
end

# Do what each message of Julia says, until Julia ends the relay or the connection closes.
function follow_host(relay::Relay, rest::Vector{UInt8})
    message = UInt8[]
    try
        while relay.websocket.is_open && !(@atomic relay.ended)
            bytes = isempty(rest) ? readavailable(relay.socket) : rest
            rest = UInt8[]
            isempty(bytes) && eof(relay.socket) && break
            for frame in WS.ws_on_incoming_data!(relay.websocket, bytes)
                frame.opcode in (0x00, 0x01, 0x02) || continue
                append!(message, frame.payload)
                frame.fin || continue
                isempty(message) || obey(relay, Char(message[1]), message[2:end])
                message = UInt8[]
            end
            ## A pong, or the answer to a close, waits in the WebSocket.
            @lock relay.lock begin
                outgoing = WS.ws_get_outgoing_data!(relay.websocket)
                isempty(outgoing) || write(relay.socket, outgoing)
            end
        end
    catch
        ## Julia ended.
    end
    @atomic relay.ended = true
    wake(relay.console)
    return nothing
end

function obey(relay::Relay, kind::Char, bytes::Vector{UInt8})
    if kind == 'o'
        print_text(relay.console, bytes)
    elseif kind == 'r' || kind == 'l'
        (@atomic relay.mode) == PROGRAM && take_keys(relay.console)
        @atomic relay.mode = kind == 'r' ? RAW : LINES
        wake(relay.console)
    elseif kind == 'p'
        ## The program gets the terminal once the relay no longer waits for keys.
        reset(relay.program)
        @atomic relay.mode = PROGRAM
        wake(relay.console)
        wait(relay.program)
        leave_keys(relay.console)
        tell(relay, 'p')
    elseif kind == 'x'
        @atomic relay.ended = true
    end
    return nothing
end

# Ctrl+C while Julia evaluates. The REPL of the terminal where Julia started stops any code, as a signal
# to the process does; Julia itself stops the evaluation of a further REPL.
trace(text::String) = (path = get(ENV, "TRACE", ""); isempty(path) && return; file = @ccall fopen(path::Cstring, "a"::Cstring)::Ptr{Cvoid}; file == C_NULL && return; line = string(time_ns()) * " " * text * "\n"; @ccall fputs(line::Cstring, file::Ptr{Cvoid})::Cint; @ccall fclose(file::Ptr{Cvoid})::Cint; return)
interrupt(relay::Relay) = (trace("relay " * string(relay.host)); interrupt_now(relay))
interrupt_now(relay::Relay) = relay.host == 0 ? tell(relay, 'c') : interrupt_process(relay.host)

# The columns that `line` takes on the screen, where a control character shows as `^` and a letter.
line_width(line::Vector{UInt8})::Int = sum(c -> iscntrl(c) ? 2 : textwidth(c), String(copy(line)); init=0)
erase(columns::Int)::String = "\b"^columns * " "^columns * "\b"^columns

# Edit the line that the user types while Julia evaluates, as a terminal does: show the keys, and send the line at
# Enter.
function edit_line(relay::Relay, keys::Vector{UInt8})
    line = relay.line
    for key in keys
        if key == 0x03
            print_text(relay.console, "^C")
            empty!(line)
            interrupt(relay)
        elseif key == UInt8('\r') || key == UInt8('\n')
            print_text(relay.console, "\r\n")
            tell(relay, 'k', push!(copy(line), UInt8('\n')))
            empty!(line)
        elseif key == 0x7f || key == 0x08
            isempty(line) && continue
            ## A letter takes several bytes, of which only the first is not of the form 10xxxxxx.
            start = something(findlast(byte -> byte & 0xc0 != 0x80, line), 1)
            print_text(relay.console, erase(line_width(line[start:end])))
            resize!(line, start - 1)
        elseif key == 0x15
            print_text(relay.console, erase(line_width(line)))
            empty!(line)
        else
            push!(line, key)
            print_text(relay.console, key < 0x20 ? UInt8['^', key + 0x40] : UInt8[key])
        end
    end
    return nothing
end

"""
    run_relay(address::String, host::Int)

Join the terminal of this process to the REPL of the Julia host that waits at the WebSocket `address`,
until one of them ends. With `host`, the number of the Julia process, Ctrl+C interrupts that process.
"""
function run_relay(address::String, host::Int)
    socket, rest = connect_websocket(address)
    console = own_console()
    relay = Relay(console, socket, WS.WSConn(; is_client=true), ReentrantLock(), host, UInt8[], Base.Event(), LINES, false)
    take_keys(console)
    tell(relay, 'h', Vector{UInt8}(string(getpid()) * "\n" * console_path(console)))
    run_task(@noinline () -> follow_host(relay, rest))
    bytes = Vector{UInt8}(undef, 4096)
    while !(@atomic relay.ended)
        mode = @atomic relay.mode
        mode == PROGRAM && Base.notify(relay.program)
        if mode == RAW && !isempty(relay.line)
            ## The line typed ahead becomes the start of the line of the prompt.
            tell(relay, 'k', copy(relay.line))
            empty!(relay.line)
        end
        ## Ctrl+C reaches the program, and also interrupts Julia, which waits for it.
        count = wait_for_keys!(console, bytes, mode != PROGRAM)
        count == INTERRUPTED && (interrupt(relay); continue)
        count == CLOSED && break
        count == 0 && continue
        keys = bytes[1:count]
        try
            (@atomic relay.mode) == RAW ? tell(relay, 'k', keys) : edit_line(relay, keys)
        catch
            ## Julia ended.
            break
        end
    end
    leave_keys(console)
    return nothing
end
