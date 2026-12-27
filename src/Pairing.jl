# How the user pairs a device, such as a phone, with a workspace. Tailscale is a private network between the devices of
# one user, and its command `tailscale serve` passes the connections of these devices on to a port of this computer:
#
#     phone, signed in to Tailscale                       computer of the user
#     ─────────────────────────────                       ──────────────────────────────────────────────
#                      https://desk.tail1234.ts.net:4300
#     web client ───────────────────────────────────────▶ Tailscale ──▶ http://127.0.0.1:4300, a server of
#                                                                       `serve` for paired devices alone
#
# The user clicks "Pair device" in DataBrowserLive, and an agent or a script calls `pair_device(workspace)`. Both start the
# same pairing, and each can stop what the other started. It goes through these steps, and the client shows the present one:
#
#     "install" ──▶ "start" ──▶ "https" ──▶ "ready" ──▶ "paired"
#     get           sign in     turn on     pairing     the client shows the address as a
#     Tailscale                 HTTPS       can start   QR code, which the phone scans
#
# A device that opens the address can run any code on this computer. So the server refuses each request that does not come
# from a device of the user: Tailscale adds the login of the user to each request in the header `Tailscale-User-Login`, and
# removes one that the sender added.

const TAILSCALE_DOWNLOAD = "https://tailscale.com/download"
const TAILSCALE_DNS = "https://login.tailscale.com/admin/dns"

# The first port that a server for paired devices tries. A phone keeps the address on its Home Screen, so the port is the same
# each time, unless another workspace uses it.
const PAIRING_PORT = 4300

# The time that a command of Tailscale can take, in seconds. `tailscale serve` waits without end for a
# user to turn on HTTPS.
const TAILSCALE_WAIT = 20

# The program `tailscale`. The app of macOS holds it, and does not add it to the PATH.
function tailscale_program()::Union{Nothing,String}
    app = "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
    return something(Sys.which("tailscale"), Sys.isapple() && isfile(app) ? app : nothing, Some(nothing))
end

# Run `tailscale` with `arguments`, and give whether it succeeded and what it printed.
function tailscale(arguments::Vector{String})::Tuple{Bool,String}
    program = tailscale_program()
    program === nothing && return false, ""
    printed = Pipe()
    ## The app of macOS acts as its command line only with this variable.
    command = addenv(`$program $arguments`, "TAILSCALE_BE_CLI" => "1")
    process = run(pipeline(ignorestatus(command); stdin=devnull, stdout=printed, stderr=printed); wait=false)
    close(printed.in)
    text = @async read(printed, String)
    timedwait(() -> process_exited(process), TAILSCALE_WAIT) === :ok || kill(process)
    return success(process), fetch(text)
end

# The pairing of an open workspace, which clients follow at the address `pairing`.
mutable struct Pairing
    # Weak, so that a closed workspace can leave the memory.
    const workspace::WeakRef
    # Guards the fields below, and is never held while a command of Tailscale runs.
    const lock::ReentrantLock
    # The subscriptions of the clients.
    const watches::Vector{Any}
    # The present step, and what the client shows for it.
    state::Dict{String,Any}
    revision::Int
    # The server for paired devices alone, while the pairing lasts.
    server::Union{Nothing,RuntimeServer}
    port::Int
    # One start or stop at a time.
    const changing::ReentrantLock
end
# The one of each workspace.
const PAIRINGS = WeakKeyDict{Any,Pairing}()
pairing(workspace)::Pairing = @lock OPEN_LOCK get!(PAIRINGS, workspace) do
    Pairing(WeakRef(workspace), ReentrantLock(), [], Dict{String,Any}("step" => "checking"), 0, nothing, 0, ReentrantLock())
end

# Look at Tailscale, and give the present step. Tailscale has no call that tells of a change, so the client asks again
# while it shows a step before "paired".
function check!(pairing::Pairing)::Dict{String,Any}
    server = pairing.server
    state = server === nothing ? tailscale_state() : merge(pairing.state, Dict{String,Any}("devices" => server.clients[]))
    ## The pairing can have started or stopped meanwhile.
    pairing.server === server || return pairing.state
    return show!(pairing, state)
end

# The first step that is not done yet, up to "ready".
function tailscale_state()::Dict{String,Any}
    tailscale_program() === nothing && return Dict{String,Any}("step" => "install", "link" => TAILSCALE_DOWNLOAD)
    done, text = tailscale(["status", "--json"])
    status = try JSON.parse(text) catch; nothing end
    (done && status !== nothing && get(status, "BackendState", "") == "Running") || return Dict{String,Any}("step" => "start")
    self = status["Self"]
    user = get(get(something(get(status, "User", nothing), Dict()), string(self["UserID"]), Dict()), "LoginName", "")
    found = Dict{String,Any}("computer" => rstrip(self["DNSName"], '.'), "user" => user)
    isempty(something(get(status, "CertDomains", nothing), [])) && return merge(found, Dict("step" => "https", "link" => TAILSCALE_DNS))
    return merge(found, Dict("step" => "ready"))
end

# Give the clients the new `state`, when it differs from the one that they show.
function show!(pairing::Pairing, state::Dict{String,Any})::Dict{String,Any}
    watches, revision = @lock pairing.lock begin
        state == pairing.state && return state
        pairing.state = state
        pairing.revision += 1
        copy(pairing.watches), pairing.revision
    end
    foreach(watch -> watch.tell(revision), watches)
    return state
end

Base.read(pairing::Pairing, ::AbstractString; _...) =
    @lock pairing.lock (; kind="text", text=JSON.json(pairing.state), pairing.revision, working=false)

mutable struct PairingWatch
    const pairing::Pairing
    const tell::Any
end
Base.close(watch::PairingWatch) = (@lock watch.pairing.lock filter!(other -> other !== watch, watch.pairing.watches); nothing)
function DataBrowserCore.subscribe(f, pairing::Pairing, ::AbstractString; _...)::PairingWatch
    watch = PairingWatch(pairing, f)
    revision = @lock pairing.lock (push!(pairing.watches, watch); pairing.revision)
    f(revision)
    return watch
end

# What the client asks at the address `pairing`: `pairing.start` starts the pairing, or shows the step that is missing;
# `pairing.stop` stops it; `pairing.check` looks at Tailscale again; and `pairing.open` opens the link of the present step
# in the browser of the user.
function request(pairing::Pairing, ::AbstractString, name::AbstractString, arguments)
    if name == "pairing.start"
        ## The client shows a step that is missing, so it is no error here.
        check!(pairing)["step"] == "ready" && pair_device(pairing.workspace.value)
    elseif name == "pairing.stop"
        unpair_devices(pairing.workspace.value)
    elseif name == "pairing.check"
        check!(pairing)
    elseif name == "pairing.open"
        open_link(pairing.state["link"])
    else
        error("The host has no request '$name' at 'pairing'")
    end
    return nothing
end

open_link(link::String) = run(Sys.isapple() ? `open $link` : Sys.iswindows() ? `cmd /c start "" $link` : `xdg-open $link`; wait=false)

# A port that no program of this computer listens on, and that Tailscale does not pass on for another program.
function pairing_port()::Int
    done, text = tailscale(["serve", "status", "--json"])
    web = try something(get(JSON.parse(text), "Web", nothing), Dict()) catch; Dict() end
    for port in PAIRING_PORT:PAIRING_PORT+99
        ## Tailscale can still have the port of a Julia process that was killed.
        others = [handler for (place, site) in web if endswith(place, ":$port") for handler in values(site["Handlers"])
                  if get(handler, "Proxy", "") != "http://127.0.0.1:$port"]
        isempty(others) || continue
        try
            close(listen(ip"127.0.0.1", port))
            return port
        catch error
            error isa Base.IOError || rethrow()
        end
    end
    error("Every port from $PAIRING_PORT to $(PAIRING_PORT + 99) is in use")
end

"""
    pair_device(workspace) -> String

Let the other devices of the user, such as a phone, open `workspace` through Tailscale, a private network between the devices of
one user, and give the address to open there. The button "Pair device" of DataBrowserLive does the same, and shows the address
as a QR code, which the camera of the phone reads. If the workspace is paired already, `pair_device` gives the same address.

Only the devices that are signed in to Tailscale as the user can open the address, and each of them can then run code on this
computer, as in any REPL. The pairing lasts until [`unpair_devices`](@ref), or until Julia ends. After Julia starts again, the
next `pair_device` gives the same address, so the icon on the Home Screen of a phone works again. The computer has to stay awake.

```julia
DataBrowser.pair_device(workspace)     # "https://desk.tail1234.ts.net:4300/<token>/web/"
DataBrowser.unpair_devices(workspace)
```

Tailscale must run on the computer and on the phone, signed in as the same user, with HTTPS turned on. If one of these is
missing, the error says what to do. On Linux, only root may open a port of Tailscale until you run
`sudo tailscale set --operator=\$USER` once. For HTTPS, the name of the computer goes into a public list of certificates.
"""
function pair_device(workspace)::String
    pairing = DataBrowser.pairing(workspace)
    @lock pairing.changing begin
        pairing.server === nothing || return pairing.state["address"]
        state = tailscale_state()
        state["step"] == "ready" || (show!(pairing, state); error(MISSING_STEP[state["step"]]))
        port = pairing_port()
        server = serve(workspace; port, user=state["user"])
        done, printed = tailscale(["serve", "--bg", "--yes", "--https=$port", "http://127.0.0.1:$port"])
        if !done
            close(server)
            ## When the network does not allow `serve` yet, Tailscale prints the link that allows it.
            link = match(r"https://login\.tailscale\.com/\S+", printed)
            link === nothing || show!(pairing, merge(state, Dict{String,Any}("step" => "https", "link" => String(link.match))))
            occursin(r"access denied"i, printed) && error("Tailscale lets only root open a port. Run `sudo tailscale set --operator=\$USER` once in a terminal, and pair again.")
            error("Tailscale did not connect the port $port: " * strip(printed))
        end
        pairing.server, pairing.port = server, port
        address = "https://$(state["computer"]):$port/$(server.token)/web/"
        show!(pairing, merge(state, Dict{String,Any}("step" => "paired", "address" => address, "devices" => 0)))
        return address
    end
end

# What the user has to do for a step that is not done yet.
const MISSING_STEP = Dict(
    "install" => "Tailscale is not installed on this computer. Get it from $TAILSCALE_DOWNLOAD, and sign in.",
    "start" => "Tailscale does not run, or nobody is signed in. Open Tailscale on this computer and sign in.",
    "https" => "HTTPS is not turned on in Tailscale. Turn on \"HTTPS Certificates\" at $TAILSCALE_DNS.",
)

"""
    unpair_devices(workspace)

End the pairing that [`pair_device`](@ref) or the button "Pair device" started. Every paired device loses the workspace, and
the address stops working for good: the next `pair_device` gives a new one.
"""
function unpair_devices(workspace)::Nothing
    stop_pairing(workspace)
    forget_token(PAIRING_TOKEN)
    return nothing
end

# Stop the server for paired devices, and keep its token for the next one. `close_all` calls it when Julia ends.
function stop_pairing(workspace)::Nothing
    pairing = DataBrowser.pairing(workspace)
    @lock pairing.changing begin
        pairing.server === nothing && return nothing
        ## The server closes first, so that no device gets through even if Tailscale fails.
        close(pairing.server)
        pairing.server = nothing
        done, printed = tailscale(["serve", "--https=$(pairing.port)", "off"])
        done || @warn "Tailscale still has the port $(pairing.port), which leads nowhere now: $(strip(printed))"
    end
    check!(pairing)
    return nothing
end
