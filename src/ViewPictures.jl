# Pictures of the views, so that an agent sees what it made (`AgentInterface.jl`). The host draws no view itself: the
# clients do. So it asks every client that is connected, and takes the first picture:
#
#     host ── the address `pictures` has a row more ──▶ each client that subscribed to it
#     host ◀── the request `picture.give`, with the picture and the errors of the renderer ── each client
#
# Any client can answer. `pictures.ts` of DataBrowserLive takes the picture from its window of the desktop app.

"""
    Pictures()

What a server offers at the address `pictures`: a read gives the pictures that the host waits for, one row for each,
with its `number` and the id of its `view`, and the request `picture.give` answers one. `clients` holds the subscribers,
and `revision` counts the pictures that the host asked for.
"""
mutable struct Pictures
    const asked::Dict{Int,Pair{String,Channel{Dict{String,Any}}}}
    const clients::Set{Any}
    const lock::ReentrantLock
    revision::Int
end
Pictures() = Pictures(Dict{Int,Pair{String,Channel{Dict{String,Any}}}}(), Set{Any}(), ReentrantLock(), 0)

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

function Base.read(pictures::Pictures, address::AbstractString; _...)
    @lock pictures.lock begin
        numbers = sort!(collect(keys(pictures.asked)))
        table = TablePart([:number, :view], AbstractVector[numbers, String[first(pictures.asked[number]) for number in numbers]])
        return (; kind=:table, table, total=length(numbers), columns=["number", "view"], revision=pictures.revision, working=false)
    end
end

function request(pictures::Pictures, address::AbstractString, name::AbstractString, arguments)
    name == "picture.give" || error("The host has no request '$name' at 'pictures'")
    ## The first picture may have ended the wait.
    waiting = @lock pictures.lock get(pictures.asked, Int(arguments["number"]), nothing)
    waiting === nothing || put!(last(waiting), Dict{String,Any}(arguments))
    return nothing
end

"""
    picture(pictures::Pictures, view; seconds=10) -> Union{Nothing,Dict{String,Any}}

What the first client that shows the view with the id `view` gives: `bytes`, a PNG file, or else `problem`, which says why
there is no picture, and `errors`, the errors of the renderers. `nothing` if no client shows the view.
"""
function picture(pictures::Pictures, view::AbstractString; seconds=10)::Union{Nothing,Dict{String,Any}}
    answers = Channel{Dict{String,Any}}(Inf)
    number, clients = @lock pictures.lock begin
        pictures.revision += 1
        pictures.asked[pictures.revision] = String(view) => answers
        pictures.revision, collect(pictures.clients)
    end
    foreach(client -> client.f(number), clients)
    timer = Timer(_ -> close(answers), seconds)
    try
        for _ in clients
            found = take!(answers)
            found["shown"] === true && return found
        end
    catch error
        ## A client that left, or that is too slow, gives no answer.
        error isa InvalidStateException || rethrow()
    finally
        close(timer)
        @lock pictures.lock delete!(pictures.asked, number)
    end
    return nothing
end
