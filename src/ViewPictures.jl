# Pictures of the views, so that an agent sees what it made (`AgentInterface.jl`). The host draws no view itself: the
# clients do. So it asks every client that is connected, and takes the first picture that one gives:
#
#     host ── the address `pictures` has a new revision, and holds the id of the view ──▶ each client that subscribed to it
#     host ◀── the request `picture.give`, with the picture and the errors of the renderer ── each client
#
# Any client can answer. `pictures.ts` of DataBrowserLive takes the picture from its window of the desktop app.

"""
    Pictures()

What a server offers at the address `pictures`: a read gives the id of the `view` of which the host wants a picture now,
and the request `picture.give` answers it. The host asks for one picture at a time, while it holds `turn`, and
`revision` counts them. `clients` holds the subscribers, `answers` takes what they give, and `folder` has the files.
"""
mutable struct Pictures
    const clients::Set{Any}
    const folder::String
    const turn::ReentrantLock
    const lock::ReentrantLock
    view::String
    revision::Int
    answers::Channel{Dict{String,Any}}
end
## Julia deletes the folder when it ends.
Pictures() = Pictures(Set{Any}(), mktempdir(), ReentrantLock(), ReentrantLock(), "", 0, Channel{Dict{String,Any}}(Inf))

# The subscription of a client, which `close` ends.
struct PicturesSubscription
    pictures::Pictures
    f::Any
end
Base.close(x::PicturesSubscription) = (@lock x.pictures.lock delete!(x.pictures.clients, x); nothing)

function DataBrowserCore.subscribe(f, pictures::Pictures, address::AbstractString; _...)
    subscription = PicturesSubscription(pictures, f)
    revision = @lock pictures.lock (push!(pictures.clients, subscription); pictures.revision)
    f(revision)
    return subscription
end

Base.read(pictures::Pictures, address::AbstractString; _...) =
    @lock pictures.lock (; kind=:text, text=pictures.view, revision=pictures.revision, working=false)

function request(pictures::Pictures, address::AbstractString, name::AbstractString, arguments)
    name == "picture.give" || error("The host has no request '$name' at 'pictures'")
    @lock pictures.lock begin
        ## A slow client may answer when the host waits no more, or already wants another picture.
        arguments["revision"] == pictures.revision && isopen(pictures.answers) && put!(pictures.answers, Dict{String,Any}(arguments))
    end
    return nothing
end

"""
    picture(pictures::Pictures, view; seconds=15) -> Union{Nothing,Missing,Dict{String,Any}}

The first picture that a client gives of the view with the id `view`: `bytes`, a PNG file, and `errors`, the errors of
the renderers. If every client that shows the view answers without a picture, the result holds their `errors`, and
`problem` says why. The result is `nothing` if no client shows the view, and `missing` if one did not answer in time.
"""
function picture(pictures::Pictures, view::AbstractString; seconds=15)::Union{Nothing,Missing,Dict{String,Any}}
    @lock pictures.turn begin
        answers = Channel{Dict{String,Any}}(Inf)
        revision, clients = @lock pictures.lock begin
            pictures.view, pictures.answers = view, answers
            pictures.revision += 1
            pictures.revision, collect(pictures.clients)
        end
        foreach(client -> client.f(revision), clients)
        timer = Timer(_ -> close(answers), seconds)
        without = Dict{String,Any}[]
        late = false
        try
            for _ in clients
                found = take!(answers)
                found["shown"] === true || continue
                get(found, "bytes", nothing) === nothing || return found
                push!(without, found)
            end
        catch error
            ## A client that left, or that is too slow, gives no answer.
            error isa InvalidStateException || rethrow()
            late = true
        finally
            close(timer)
            @lock pictures.lock (close(answers); pictures.view = "")
        end
        isempty(without) && return late ? missing : nothing
        return Dict{String,Any}("problem" => join(unique(found["problem"] for found in without), "; "),
                                "errors" => unique(reduce(vcat, [found["errors"] for found in without])))
    end
end
