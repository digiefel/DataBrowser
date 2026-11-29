"""
Draws the pages that Grafico writes, such as a figure that `save` steps through, with WgpuMakie's
WebAssembly viewer. Each frame is the list of viewer messages that draw the figure. The viewer has to
be built with `lib/WgpuMakie/web/build.sh`.
"""
module GraficoWgpuMakieExt

using Grafico, Makie, WgpuMakie, Base64
const W = WgpuMakie

# Every message is stored once, and a frame lists the messages that draw it. Indices count from 0, as
# the page does.
struct Recorder
    screen::W.Screen
    viewer::NamedTuple
    pool::Dict{Vector{UInt8},Int}
    messages::Vector{String}
    keys::Vector{String}
    removals::Dict{String,Int}
    prelude::Vector{Int}
    frames::Vector{Vector{Int}}
end

function Grafico._web_recorder(::Val{:WgpuMakie}, fig; size)
    viewer = W.find_web_viewer()
    recorder = Recorder(W.offline_screen(fig; size), viewer, Dict(), [], [], Dict(), [], [])
    push!(recorder.prelude, store!(recorder, W.hello_message(recorder.screen), "hello"))
    recorder
end

function store!(r::Recorder, msg, key)
    io = IOBuffer()
    W.write_frame(io, msg)
    bytes = take!(io)
    get!(r.pool, bytes) do
        push!(r.messages, base64encode(bytes))
        push!(r.keys, key)
        length(r.messages) - 1
    end
end

function Grafico._web_frame!(r::Recorder)
    order = String[]
    latest = Dict{String,Int}()
    for msg in W.drawn_messages(r.screen)
        op = msg["op"]
        if op == "upload_glyph_atlas"
            # The atlas only grows, so every page loads all of it first.
            push!(r.prelude, store!(r, msg, "atlas"))
            continue
        end
        op in ("remove_plot", "remove_scene") && continue
        key, removal = message_key(msg)
        haskey(latest, key) || push!(order, key)
        # The last message of a key is the one the viewer keeps.
        latest[key] = store!(r, msg, key)
        removal === nothing || haskey(r.removals, key) || (r.removals[key] = store!(r, removal, "removal"))
    end
    push!(r.frames, [latest[key] for key in order])
    nothing
end

function Grafico._web_drawing(r::Recorder)
    data = Dict{String,Any}("prelude" => unique(r.prelude), "messages" => r.messages, "keys" => r.keys,
        "removals" => r.removals, "frames" => r.frames)
    script = replace(read(joinpath(@__DIR__, "wgpumakie", "driver.js"), String),
        "/*GRAFICO-VIEWER*/" => read(r.viewer.script, String),
        "/*GRAFICO-WASM*/" => base64encode(read(r.viewer.wasm)))
    (; data, script)
end

# Which part of the figure a message draws, and the message that removes that part.
function message_key(msg)
    op = msg["op"]
    if op == "upsert_plot"
        id = msg["plot"]["id"]
        return "plot:$id", Dict{String,Any}("op" => "remove_plot", "id" => id)
    elseif op == "upsert_scene"
        id = msg["scene"]["id"]
        return "scene:$id", Dict{String,Any}("op" => "remove_scene", "id" => id)
    elseif op == "upsert_axis_meta"
        # TODO: an axis that disappears keeps its settings in the viewer; the protocol has no message
        # that removes them.
        return "axis:$(msg["axis"]["axis_id"])", nothing
    elseif op == "upsert_layout_meta"
        return "layout", nothing
    end
    error("A recorded figure cannot keep the message `$op`.")
end

end
