# The REPL that runs in the terminal where Julia started, shown in the windows too, as the terminal
# `terminal/main` of the desktop app DataBrowserLive. The terminal and every window show the same
# text, the same half-typed line, and take keys. The REPL gets a relay in a terminal of the app, as each
# further REPL does (`REPLs.jl`), and the app also shows that terminal in the one where Julia started:
#
#     the terminal ──keys──▶ ┌─────────────┐            ┌───────┐ ──keys──▶
#     each window  ──keys──▶ │ desktop app │ ══ PTY ══ │ relay │           stdin, stdout and stderr of Julia
#     the terminal ◀──text── │             │            └───────┘ ◀──text──
#     each window  ◀──text── └─────────────┘
#
# The desktop app also gives the PTY the size of the side that a person uses, and the relay interrupts
# the whole Julia process at Ctrl+C while Julia evaluates. After a change of size, Julia draws its prompt
# again for the new width.
#
# TODO: a REPL that starts after the browser opens, as with `julia -i browser.jl`, is not shared.
# TODO: a program that reads the keys from `/dev/tty`, such as `sudo` in the shell mode, gets only
# some of the keys of the terminal, and none of those of a window.

import REPL

# The REPL of the terminal, `repl`, which uses `relay`, whose terminal the desktop app `app` holds.
# `streams` are the streams of Julia before the sharing.
mutable struct SharedTerminal
    const repl::REPL.LineEditREPL
    const streams::NTuple{3,IO}
    const relay::Relay
    const app::DesktopApp
    ended::Bool
end

# The shared REPL, once a browser opened. Julia has one, and each window can show it.
const SHARED = Ref{Union{Nothing,SharedTerminal}}(nothing)
shared_relay() = SHARED[] === nothing ? nothing : SHARED[].relay

# The display of the shared REPL. It stands right above the one of Julia for the same REPL in Julia's list of displays,
# so that a display that a package or the user added later still goes first.
struct SharedDisplay <: AbstractDisplay end
Base.display(d::SharedDisplay, x) = display(d, MIME("text/plain"), x)
Base.display(::SharedDisplay, mime::MIME"text/plain", x) = display_value(shared_relay(), mime, x)
function add_shared_display!(repl::REPL.LineEditREPL)
    displays = Base.Multimedia.displays
    place = findlast(display -> display isa REPL.REPLDisplay && display.repl === repl, displays)
    insert!(displays, something(place, length(displays)) + 1, SharedDisplay())
    return
end

"""
    share_repl!(app::DesktopApp) -> Union{SharedTerminal, Nothing}

Show the REPL of this Julia process as the terminal `terminal/main` of the desktop app `app`, which
the terminal where Julia started keeps showing. Give `nothing` when Julia runs no REPL in a
terminal, as in a script. The REPL stays shared until Julia ends.
"""
function share_repl!(app::DesktopApp)::Union{SharedTerminal,Nothing}
    SHARED[] === nothing || return SHARED[]
    repl = isdefined(Base, :active_repl) ? Base.active_repl : nothing
    (repl isa REPL.LineEditREPL && repl.t isa REPL.Terminals.TTYTerminal) || return nothing
    t = repl.t
    all(stream -> usual(stream) isa Base.TTY, (t.in_stream, t.out_stream, t.err_stream, stdin, stdout, stderr)) || return nothing
    path = ""
    @static if !Sys.iswindows()
        found = ccall(:ttyname, Ptr{UInt8}, (Cint,), Base._fd(t.in_stream))
        found == C_NULL && return nothing
        path = unsafe_string(found)
    end

    ## Julia stops reading the terminal, which the desktop app reads from now on; the keys typed
    ## before go first.
    ccall(:uv_read_stop, Cint, (Ptr{Cvoid},), t.in_stream)
    early = bytesavailable(t.in_stream) > 0 ? readavailable(t.in_stream) : UInt8[]
    relay = Relay("main", displaysize(t.out_stream))
    try
        start_relay!(app, relay, "terminal.attach", Dict{String,Any}("terminal" => path, "pid" => getpid());
            DATABROWSER_REPL_PROCESS=string(getpid()), DATABROWSER_PROGRAM=Base.escape_microsoft_c_args(desktop_command().exec...))
    catch error
        Base.start_reading(t.in_stream)
        @warn "The REPL is not shared with the windows" exception = error
        return nothing
    end
    shared = SHARED[] = SharedTerminal(repl, (t.in_stream, t.out_stream, t.err_stream), relay, app, false)
    relay.evaluating = Base.active_repl_backend.backend_task
    relay.interrupt = () -> interrupt!(relay, Base.active_repl_backend)
    DataBrowserCore.STOP_USER_CODE[] = relay.interrupt
    DataBrowserCore.pass_interrupts()
    use_relay!(repl, relay)
    add_shared_display!(repl)
    print_through!(relay)
    isempty(early) || write(relay.keys.in, early)
    follow_size!(app, relay)
    atexit(unshare_repl!)
    return shared
end

# The body of the thread that sends what C libraries print. It goes on after the relay ended, since Windows closes a
# pipe only once it is empty.
function follow_printed(::Ptr{Cvoid})::Cvoid
    relay = shared_relay()
    while wait_printed(relay.output)
        tell(relay)
    end
    return
end

# `wait_printed` waits until the pipe `output` holds bytes, and gives false once it closed. `take_printed`
# takes the bytes that it holds.
@static if Sys.iswindows()
    # The memory of an OVERLAPPED, with an event that Windows sets once the read is done.
    overlapped(event::Ptr{Cvoid}) = UInt[0, 0, 0, UInt(event)]
    new_event() = @ccall "kernel32".CreateEventW(C_NULL::Ptr{Cvoid}, 1::Cint, 0::Cint, C_NULL::Ptr{Cvoid})::Ptr{Cvoid}
    function read_pipe(output::Base.OS_HANDLE, bytes::Vector{UInt8}, event::Ptr{Cvoid})::Bool
        state, count = overlapped(event), Ref{UInt32}(0)
        GC.@preserve bytes state begin
            ok = @ccall "kernel32".ReadFile(output::Base.OS_HANDLE, pointer(bytes)::Ptr{UInt8}, length(bytes)::UInt32, C_NULL::Ptr{UInt32}, pointer(state)::Ptr{UInt})::Cint
            ok == 0 && Libc.GetLastError() != 997 && return false  # ERROR_IO_PENDING
            return @ccall(gc_safe=true, "kernel32".GetOverlappedResult(output::Base.OS_HANDLE, pointer(state)::Ptr{UInt}, count::Ref{UInt32}, 1::Cint)::Cint) != 0
        end
    end
    # A read of no bytes ends once the pipe holds some, and leaves them there.
    function wait_printed(output::Base.OS_HANDLE)::Bool
        event = new_event()
        try
            return read_pipe(output, UInt8[], event)
        finally
            @ccall "kernel32".CloseHandle(event::Ptr{Cvoid})::Cint
        end
    end
    function take_printed(output::Base.OS_HANDLE)::Vector{UInt8}
        count = Ref{UInt32}(0)
        @ccall "kernel32".PeekNamedPipe(output::Base.OS_HANDLE, C_NULL::Ptr{Cvoid}, 0::UInt32, C_NULL::Ptr{UInt32}, count::Ref{UInt32}, C_NULL::Ptr{UInt32})::Cint
        bytes = zeros(UInt8, count[])
        isempty(bytes) && return bytes
        event = new_event()
        read_pipe(output, bytes, event)
        @ccall "kernel32".CloseHandle(event::Ptr{Cvoid})::Cint
        return bytes
    end
else
    # A `struct pollfd` for the bytes of `output`: its number, then POLLIN.
    poll_input(output::RawFD) = Int32[reinterpret(Int32, output), 1]
    function wait_printed(output::RawFD)::Bool
        poll = poll_input(output)
        GC.@preserve poll while true
            @ccall gc_safe=true poll(pointer(poll)::Ptr{Int32}, 1::Culong, (-1)::Cint)::Cint
            state = poll[2] >> 16
            state & 1 != 0 && return true
            state != 0 && return false
        end
    end
    function take_printed(output::RawFD)::Vector{UInt8}
        ## The pipe gives an error at once if it is empty.
        bytes = Vector{UInt8}(undef, 64 << 10)
        count = GC.@preserve bytes @ccall read(output::RawFD, pointer(bytes)::Ptr{UInt8}, length(bytes)::Csize_t)::Cssize_t
        return resize!(bytes, max(count, 0))
    end
end

# Let the C library print each text at once. To a pipe it would print only once it has several kB.
function print_at_once()
    output, unbuffered = @static if Sys.iswindows()
        ## The three standard streams stand one after another in memory, 48 bytes each.
        ## TODO: a library with a C runtime other than Julia's prints into the terminal where Julia
        ## started, over the text of the REPL.
        @ccall(__iob_func()::Ptr{Cvoid}) + 48, Cint(4)
    else
        unsafe_load(cglobal(Sys.isapple() ? :__stdoutp : :stdout, Ptr{Cvoid})), Cint(2)
    end
    @ccall setvbuf(output::Ptr{Cvoid}, C_NULL::Ptr{UInt8}, unbuffered::Cint, 0::Csize_t)::Cint
    return
end

# The end of the pipe where C libraries print. Julia would close it once nothing refers to it.
const PRINTED = Ref{Base.PipeEndpoint}()

# Let all other code of Julia read and print through `relay`.
function print_through!(relay::Relay)
    ## C libraries, and the programs that other code than the REPL runs, use the standard streams of the
    ## process. They get no keys, which belong to the REPL, and print into a pipe. A thread of the operating system
    ## empties the pipe, so that their text shows while Julia computes.
    relay.output, input = Base.link_pipe(true, false)
    redirect_stdin(devnull)
    printed = PRINTED[] = Base.PipeEndpoint(input)
    redirect_stdout(printed)
    redirect_stderr(printed)
    print_at_once()
    thread = Ref{UInt}(0)
    @ccall uv_thread_create(thread::Ref{UInt}, @cfunction(follow_printed, Cvoid, (Ptr{Cvoid},))::Ptr{Cvoid}, C_NULL::Ptr{Cvoid})::Cint
    ## TODO: `Base._redirect_io_global` is internal to Julia. `redirect_stdout` takes only a stream that the
    ## system knows too.
    foreach(k -> Base._redirect_io_global(REPLsStream(RelayStream(relay)), k), 0:2)
    route_streams!()
    return
end

# Give the REPL its terminal back, as Julia ends, once the terminal shows all that Julia printed.
function unshare_repl!()
    shared = SHARED[]
    (shared === nothing || shared.ended) && return
    shared.ended = true
    Libc.flush_cstdio()
    redirect_stdio(; stdin=shared.streams[1], stdout=shared.streams[2], stderr=shared.streams[3])
    close(PRINTED[])
    filter!(!=(SharedDisplay()), Base.Multimedia.displays)
    tell(shared.relay, 'x')
    try
        request(shared.app, "terminal/main", "terminal.detach", Dict{String,Any}())
    catch
        ## The desktop app ended, and gave the terminal back then.
    end
    shared.repl.t.in_stream, shared.repl.t.out_stream, shared.repl.t.err_stream = shared.streams
    return
end
