module GraficoWgpuMakieExt

using Grafico, Makie, WgpuMakie, CairoMakie, Base64
const W = WgpuMakie

include("steps/json.jl")

"""
    save(path, :name => plot, :other => other_plot, ...; size = (600, 400), duration = 1.0, framerate = 30)

Save a figure that moves between named states, one for each plot, as a self-contained HTML file.
The figure draws the first plot, then morphs into each next one as `to(fig => plot)` does, in
`duration` seconds. Opened in a browser, the file shows the figure with buttons and arrow keys that
step through the states. A page can also hold the figure and drive it, for example from the steps of
a Typst document.

The file has two scripts that a page takes as they are:

- `<script type="application/json" data-grafico-figure>`: the figure. It goes inside a
  `<grafico-figure>` element, which draws it. It also holds a vector picture of each state, in
  `stills`, for printed output.
- `<script data-grafico-runtime>`: the code of `<grafico-figure>`, the same for every figure. A page
  with several figures needs it once.

The element's JavaScript API is at the top of `ext/steps/figure.js`. Loading WgpuMakie and CairoMakie
enables this method; the WebAssembly viewer has to be built with `lib/WgpuMakie/web/build.sh`.

WIP: the states are plots, and the motion between two of them is always a morph. Naming points in
any Grafico motion would let a page step through `sequence`, `stagger` and `along` as well.
"""
function Makie.save(path::AbstractString, first::Pair{Symbol,Grafico.Graphic}, rest::Pair{Symbol,Grafico.Graphic}...;
                    size = (600, 400), duration = 1.0, framerate = 30)
    viewer = W.find_web_viewer()
    states = (first, rest...)
    fig = Grafico.figure(last(first))
    screen = W.offline_screen(fig; size)

    # Every message is stored once, and a frame lists the messages that draw it. Indices count from 0,
    # as the page does.
    pool = Dict{Vector{UInt8},Int}()
    messages, keys = String[], String[]
    removals = Dict{String,Int}()
    function store(msg, key)
        io = IOBuffer()
        W.write_frame(io, msg)
        bytes = take!(io)
        get!(pool, bytes) do
            push!(messages, base64encode(bytes))
            push!(keys, key)
            length(messages) - 1
        end
    end
    prelude = [store(W.hello_message(screen), "hello")]
    frames = Vector{Int}[]
    function capture!()
        order = String[]
        latest = Dict{String,Int}()
        for msg in W.drawn_messages(screen)
            op = msg["op"]
            if op == "upload_glyph_atlas"
                # The atlas only grows, so every page loads all of it first.
                push!(prelude, store(msg, "atlas"))
                continue
            end
            op in ("remove_plot", "remove_scene") && continue
            key, removal = message_key(msg)
            haskey(latest, key) || push!(order, key)
            # The last message of a key is the one the viewer keeps.
            latest[key] = store(msg, key)
            removal === nothing || haskey(removals, key) || (removals[key] = store(removal, "removal"))
        end
        push!(frames, [latest[key] for key in order])
    end

    stills = Dict{String,String}()
    rest_frames = Int[]
    # What each state adds to the one before: the lines and points that the state before did not draw
    # at the same place. `carried` has the keys of the plots that draw them, the ones the morph draws on
    # the way included, so a page can leave them out while it brings them in from elsewhere.
    entering = Dict{String,Any}()
    carried = Dict{String,Any}()
    previous = Dict{String,Any}()
    on_the_way = Dict{String,Any}[]
    function rest!(name)
        capture!()
        push!(rest_frames, length(frames) - 1)
        stills[string(name)] = svg(fig)
        drawn = drawn_parts(fig, size)
        if rest_frames != [0]
            new = [part for part in values(drawn) if !any(old -> same_data(part, old), values(previous))]
            entering[string(name)] = [delete!(copy(part), "data") for part in new]
            carried[string(name)] = unique([key for parts in (on_the_way..., drawn) for (key, part) in parts
                if any(n -> same_data(part, n), new) && !any(old -> same_data(part, old), values(previous))])
        end
        previous = drawn
        empty!(on_the_way)
    end

    rest!(Base.first(first))
    for (name, plot) in rest
        playback = Grafico.plan(Grafico.to(fig => plot; duration, ease = identity))
        for t in range(0, playback.seconds; step = 1 / framerate)[2:end]
            Grafico.seek!(playback, t)
            capture!()
            push!(on_the_way, drawn_parts(fig, size))
        end
        Grafico.seek!(playback, playback.seconds)
        rest!(name)
    end

    figure = Dict{String,Any}("grafico" => 1, "id" => string(hash((messages, frames)); base = 36),
        "size" => collect(size), "duration" => duration,
        "states" => [string(Base.first(s)) for s in states], "rest" => rest_frames, "frames" => frames,
        "prelude" => unique(prelude), "messages" => messages, "keys" => keys, "removals" => removals,
        "stills" => stills, "entering" => entering, "carried" => carried)
    runtime = replace(read(joinpath(@__DIR__, "steps", "figure.js"), String),
        "/*GRAFICO-VIEWER*/" => read(viewer.script, String),
        "/*GRAFICO-WASM*/" => base64encode(read(viewer.wasm)))
    write(path, html(string(Base.first(first)), json(figure), runtime, size))
    return path
end

# The lines and points that the figure draws, by the key of their messages: each with its positions
# in pixels of the figure from the top left corner, flattened, its color and width, and its data.
# TODO: other kinds of plots, such as bars and areas, as their outlines.
function drawn_parts(fig, size)
    parts = Dict{String,Any}()
    for plot in Makie.collect_atomic_plots(fig.scene)
        plot isa Union{Makie.Lines,Makie.Scatter} && plot.visible[] || continue
        color = plot.color[] isa AbstractVector ? Base.first(plot.color[]) : plot.color[]
        color isa Makie.Colors.Colorant || continue
        color = Makie.to_color(color)
        Makie.Colors.alpha(color) > 0 || continue
        scene = Makie.parent_scene(plot)
        origin = scene.viewport[].origin
        points, data = Float64[], Float64[]
        for position in plot[1][]
            append!(data, filter(isfinite, Float64.(position)))
        end
        for position in Makie.apply_transform_and_model(plot, plot[1][])
            x, y = Makie.project(scene, :data, :pixel, position)[Makie.Vec(1, 2)] .+ origin
            isfinite(x) && isfinite(y) && append!(points, (round(x; digits = 1), round(size[2] - y; digits = 1)))
        end
        isempty(points) && continue
        width = plot isa Makie.Lines ? plot.linewidth[] : plot.markersize[]
        parts["plot:$(UInt64(objectid(plot)))"] = Dict{String,Any}(
            "kind" => plot isa Makie.Lines ? "lines" : "points", "points" => points, "data" => data,
            "color" => "#" * Makie.Colors.hex(color, :RRGGBBAA),
            "width" => Float64(width isa AbstractVector ? Base.first(width) : width isa Number ? width : 1))
    end
    parts
end

# Whether two parts draw the same kind of thing with the same data, wherever the axes put it.
same_data(a, b) = a["kind"] == b["kind"] && length(a["data"]) == length(b["data"]) &&
    all(isapprox(x, y; rtol = 1e-6, atol = 1e-9) for (x, y) in zip(a["data"], b["data"]))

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

function svg(fig)
    path = tempname() * ".svg"
    Makie.save(path, fig; backend = CairoMakie)
    text = read(path, String)
    rm(path)
    text
end

# Neither script may hold `</`, or the page would end it there; JSON and JavaScript strings both
# read `<\/` as `</`.
script_text(s) = replace(s, "</" => "<\\/")

html(title, figure, runtime, size) = """
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>$(title)</title>
<style>body{margin:0;min-height:100vh;display:grid;place-content:center;font:14px system-ui}grafico-figure{width:min(100vw,$(size[1])px)}</style>
</head>
<body>
<grafico-figure controls><script type="application/json" data-grafico-figure>$(script_text(figure))</script></grafico-figure>
<script data-grafico-runtime>$(script_text(runtime))</script>
</body>
</html>
"""

end
