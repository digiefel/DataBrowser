# How the user connects a phone to a workspace. Tailscale is a private network between the devices of one user, and
# its command `tailscale serve` passes the connections of these devices on to a port of this computer:
#
#     phone, signed in to Tailscale                       computer of the user
#     ─────────────────────────────                       ──────────────────────────────────────────────
#                      https://desk.tail1234.ts.net:4300
#     web client ───────────────────────────────────────▶ Tailscale ──▶ http://127.0.0.1:4300, a server of
#                                                                       `serve` for phones alone
#
# The setup goes through these steps, and the client shows the present one:
#
#     "install" ──▶ "start" ──▶ "https" ──▶ "permission" ──▶ "connected"
#     get           sign in     turn on      the user         the client shows the address as a
#     Tailscale                 HTTPS        allows it        QR code, which the phone scans
#
# A phone that opens the address can run any code on this computer. So nothing goes past "permission" without the user:
# an agent that asks for a phone only makes the clients show this step (`ask_for_phone`), and waits. The
# server also refuses each request that does not come from a device of the user: Tailscale adds the login of the user to each request
# in the header `Tailscale-User-Login`, and removes one that the sender added.

const TAILSCALE_DOWNLOAD = "https://tailscale.com/download"
const TAILSCALE_DNS = "https://login.tailscale.com/admin/dns"

# The first port that a server for phones tries. A phone keeps the address on its Home Screen, so the port is the same
# each time, unless another workspace uses it.
const PHONE_PORT = 4300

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

# The setup of phones for an open workspace, which clients follow at the address `phone`.
mutable struct Phones
    # Weak, so that a closed workspace can leave the memory.
    const workspace::WeakRef
    # Guards the fields below, and is never held while a command of Tailscale runs.
    const lock::ReentrantLock
    # The subscriptions of the clients.
    const watches::Vector{Any}
    # The present step, and what the client shows for it.
    state::Dict{String,Any}
    revision::Int
    # Whether an agent waits for the user to allow the connection.
    asked::Bool
    # The server for phones alone, once the user allowed it.
    server::Union{Nothing,RuntimeServer}
    port::Int
    # One connection or disconnection at a time.
    const connecting::ReentrantLock
end
# The one of each workspace.
const PHONES = WeakKeyDict{Any,Phones}()
phones(workspace)::Phones = @lock OPEN_LOCK get!(PHONES, workspace) do
    Phones(WeakRef(workspace), ReentrantLock(), [], Dict{String,Any}("step" => "checking"), 0, false, nothing, 0, ReentrantLock())
end

# Look at Tailscale, and give the present step. Tailscale has no call that tells of a change, so the client asks again
# while it shows the setup.
function check!(phones::Phones)::Dict{String,Any}
    server = phones.server
    state = server === nothing ? tailscale_state() : merge(phones.state, Dict{String,Any}("phones" => server.clients[]))
    ## The connection can have begun or ended meanwhile.
    phones.server === server || return phones.state
    return show!(phones, merge(state, Dict{String,Any}("asked" => phones.asked)))
end

# The first step that is not done yet, up to "permission".
function tailscale_state()::Dict{String,Any}
    tailscale_program() === nothing && return Dict{String,Any}("step" => "install", "link" => TAILSCALE_DOWNLOAD)
    done, text = tailscale(["status", "--json"])
    status = try JSON.parse(text) catch; nothing end
    (done && status !== nothing && get(status, "BackendState", "") == "Running") || return Dict{String,Any}("step" => "start")
    self = status["Self"]
    user = get(get(something(get(status, "User", nothing), Dict()), string(self["UserID"]), Dict()), "LoginName", "")
    found = Dict{String,Any}("computer" => rstrip(self["DNSName"], '.'), "user" => user)
    isempty(something(get(status, "CertDomains", nothing), [])) && return merge(found, Dict("step" => "https", "link" => TAILSCALE_DNS))
    return merge(found, Dict("step" => "permission"))
end

# Give the clients the new `state`, when it differs from the one that they show.
function show!(phones::Phones, state::Dict{String,Any})::Dict{String,Any}
    watches, revision = @lock phones.lock begin
        state == phones.state && return state
        phones.state = state
        phones.revision += 1
        copy(phones.watches), phones.revision
    end
    foreach(watch -> watch.tell(revision), watches)
    return state
end

Base.read(phones::Phones, ::AbstractString; _...) =
    @lock phones.lock (; kind="text", text=JSON.json(phones.state), phones.revision, working=false)

mutable struct PhoneWatch
    const phones::Phones
    const tell::Any
end
Base.close(watch::PhoneWatch) = (@lock watch.phones.lock filter!(other -> other !== watch, watch.phones.watches); nothing)
function DataBrowserCore.subscribe(f, phones::Phones, ::AbstractString; _...)::PhoneWatch
    watch = PhoneWatch(phones, f)
    revision = @lock phones.lock (push!(phones.watches, watch); phones.revision)
    f(revision)
    return watch
end

# What the client asks at the address `phone`: `phone.check` looks at Tailscale again; `phone.connect` says that the user allowed
# the connection, and `phone.refuse` that the user did not; `phone.disconnect` ends it; and `phone.open` opens
# the link of the present step in the browser of the user.
function request(phones::Phones, ::AbstractString, name::AbstractString, arguments)
    if name == "phone.check"
        check!(phones)
    elseif name == "phone.connect"
        connect_phone(phones.workspace.value)
    elseif name == "phone.refuse"
        phones.asked = false
        check!(phones)
    elseif name == "phone.disconnect"
        disconnect_phone(phones.workspace.value)
    elseif name == "phone.open"
        open_link(phones.state["link"])
    else
        error("The host has no request '$name' at 'phone'")
    end
    return nothing
end

open_link(link::String) = run(Sys.isapple() ? `open $link` : Sys.iswindows() ? `cmd /c start "" $link` : `xdg-open $link`; wait=false)

# A port that no program of this computer listens on, and that Tailscale does not pass on for another program.
function phone_port()::Int
    done, text = tailscale(["serve", "status", "--json"])
    web = try something(get(JSON.parse(text), "Web", nothing), Dict()) catch; Dict() end
    for port in PHONE_PORT:PHONE_PORT+99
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
    error("Every port from $PHONE_PORT to $(PHONE_PORT + 99) is in use")
end

"""
    connect_phone(workspace) -> String

Let the phone of the user open `workspace` through Tailscale, a private network between the devices of one user, and
give the address to open there. The command "Connect a phone" of DataBrowserLive does the same, and shows the address as a QR code,
which the camera of the phone reads.

Whoever opens the address can run code on this computer, as in any REPL. So `connect_phone` is for the user to call.
An agent calls it only after the user said yes to exactly this. Only the devices that are signed in to
Tailscale as the user can open the address. It works until [`disconnect_phone`](@ref), or until Julia ends. The computer has to stay awake.

```julia
DataBrowser.connect_phone(workspace)     # "https://desk.tail1234.ts.net:4300/<token>/web/"
DataBrowser.disconnect_phone(workspace)
```

Tailscale must run on the computer and on the phone, signed in as the same user, with HTTPS turned on. If one of these is
missing, the error says what to do. For HTTPS, the name of the computer goes into a public list of certificates.
"""
function connect_phone(workspace)::String
    phones = DataBrowser.phones(workspace)
    @lock phones.connecting begin
        phones.server === nothing || return phones.state["address"]
        state = tailscale_state()
        state["step"] == "permission" || (show!(phones, state); error(MISSING_STEP[state["step"]]))
        port = phone_port()
        server = serve(workspace; port, user=state["user"])
        done, printed = tailscale(["serve", "--bg", "--yes", "--https=$port", "http://127.0.0.1:$port"])
        if !done
            close(server)
            ## When the network does not allow `serve` yet, Tailscale prints the link that allows it.
            link = match(r"https://login\.tailscale\.com/\S+", printed)
            link === nothing || show!(phones, merge(state, Dict{String,Any}("step" => "https", "link" => String(link.match))))
            error("Tailscale did not connect the port $port: " * strip(printed))
        end
        phones.server, phones.port, phones.asked = server, port, false
        address = "https://$(state["computer"]):$port/$(server.token)/web/"
        show!(phones, merge(state, Dict{String,Any}("step" => "connected", "address" => address, "phones" => 0, "asked" => false)))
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
    disconnect_phone(workspace)

End the connection that [`connect_phone`](@ref) made: Tailscale stops passing connections on, and the phones lose the workspace.
The address on the Home Screen of a phone works again after the next `connect_phone`.
"""
function disconnect_phone(workspace)::Nothing
    phones = DataBrowser.phones(workspace)
    @lock phones.connecting begin
        phones.server === nothing && return nothing
        ## The server closes first, so that no phone gets through even if Tailscale fails.
        close(phones.server)
        phones.server = nothing
        done, printed = tailscale(["serve", "--https=$(phones.port)", "off"])
        done || @warn "Tailscale still has the port $(phones.port), which leads nowhere now: $(strip(printed))"
    end
    check!(phones)
    return nothing
end

# Ask the user in the clients to connect a phone, for an agent, and give the status and the text of the answer within `seconds`.
function ask_for_phone(workspace, seconds)::Tuple{Int,String}
    phones = DataBrowser.phones(workspace)
    step = check!(phones)["step"]
    step == "connected" && return 200, "A phone can connect already. To see the QR code, the user runs the command \"Connect a phone\" in the DataBrowser window."
    haskey(MISSING_STEP, step) && return 409, MISSING_STEP[step] * " Tell the user, who has to do this. Then ask again."
    isempty(phones.watches) && return 409, "No DataBrowser window is open, so nobody can allow it there. Section \"Connect a phone\" of the guide says how to ask the user yourself."
    phones.asked = true
    check!(phones)
    timedwait(() -> !phones.asked, seconds; pollint=0.1)
    phones.asked && return 202, "The DataBrowser window asks the user for permission, and has no answer yet. Tell the user to look there. To wait again, send the same request."
    phones.server === nothing && return 403, "The user did not allow it. Don't ask again, and don't connect the phone in another way."
    return 200, "The user allowed it. The DataBrowser window shows a QR code. The user scans it with the camera of the phone, where Tailscale is signed in as the same user."
end
