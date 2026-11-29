# A figure that moves between named states, written as one self-contained HTML page. Grafico plays
# the motion and takes its frames; the web backend that the author loaded, WgpuMakie or WGLMakie,
# stores what it needs to draw each frame, and draws it in the page.

"""
    save(path, :name => plot, :other => other_plot, ...; size = (600, 400), duration = 1.0, framerate = 30)

Save a figure that moves between named states, one for each plot, as a self-contained HTML file.
The figure draws the first plot, then morphs into each next one as `to(fig => plot)` does, in
`duration` seconds. Opened in a browser, the file shows the figure with buttons and arrow keys that
step through the states. A page can also hold the figure and drive it, for example from the steps of
a Typst document.

The web backend that is loaded draws the figure: WgpuMakie with WebAssembly, or WGLMakie with
three.js. CairoMakie draws a vector picture of each state, for printed output, so it has to be
loaded too.

The file has two scripts that a page takes as they are:

- `<script type="application/json" data-grafico-figure>`: the figure. It goes inside a
  `<grafico-figure>` element, which draws it. It also holds the picture of each state, in `stills`.
- `<script data-grafico-runtime>`: the code of `<grafico-figure>` and of the backend that draws it.
  A page with several figures of one backend needs it once.

The element's JavaScript API is at the top of `src/motion/figure.js`.

A path that ends in `.svg` gives instead one SVG file that holds each state as a picture, drawn by
CairoMakie, for a document that moves the parts of the figure itself. Each state is a group with
`data-state`, its name, and each part of the figure is a group with `data-name`. A part keeps its
name in every state: a plot takes the name of its line, such as `f` for `f * visual(Lines)`, or its
place, such as `line 1`; the parts of an axis take Makie's names, such as `x axis/ticklabels`. A
browser that opens the file shows the first state.

WIP: the states are plots, and the motion between two of them is always a morph. Naming points in
any Grafico motion would let a page step through `sequence`, `stagger` and `along` as well.
"""
function Makie.save(path::AbstractString, first::Pair{Symbol,<:Graphic}, rest::Pair{Symbol,<:Graphic}...;
                    size = (600, 400), duration = 1.0, framerate = 30)
    if lowercase(splitext(path)[2]) == ".svg"
        Base.get_extension(@__MODULE__, :GraficoCairoMakieExt) === nothing && throw(ArgumentError(
            "Load CairoMakie: it draws the states of a figure saved as SVG."))
        return _write_states(path, [first; rest...]; size)
    end
    fig = figure(last(first))
    steps = [name => () -> plan(to(fig => plot; duration, ease = identity)) for (name, plot) in rest]
    _write_page(path, fig, Base.first(first), steps; size, framerate)
end

# The page of `fig` resting in the state `first`, then moving through `steps`: pairs of a state's name
# and a function that plans the motion into it, called when the figure has reached the state before.
# A state rests on one frame; the motion into it takes evenly spaced frames, so that a page finds a
# point of the motion from its position alone.
function _write_page(path, fig, first, steps; size, framerate)
    rate = _motion_seconds(framerate; positive = true, name = "framerate")
    backend = _web_backend()
    cairo = Base.get_extension(@__MODULE__, :GraficoCairoMakieExt)
    cairo === nothing && throw(ArgumentError(
        "Load CairoMakie: it draws the picture of each state that printed output shows."))
    Makie.resize!(fig.scene, size...)
    Makie.update_state_before_display!(fig)
    recorder = _web_recorder(Val(backend), fig; size)

    count = 0
    # TODO: motions of different lengths, as `record` of a sequence can give, all move at the speed of
    # the first one when the page goes from state to state.
    seconds_per_step = 0.0
    rest = Int[]
    stills = Dict{String,String}()
    function rest!(name)
        _web_frame!(recorder)
        push!(rest, count)
        count += 1
        file = tempname() * ".svg"
        cairo.save_still(file, fig)
        stills[string(name)] = read(file, String)
        rm(file)
    end

    rest!(first)
    for (name, make) in steps
        playback = make()
        seconds = duration(playback)
        seconds_per_step == 0 && (seconds_per_step = seconds)
        n = max(1, round(Int, seconds * rate))
        for i in 1:n-1
            seek!(playback, seconds * i / n)
            _web_frame!(recorder)
            count += 1
        end
        seek!(playback, seconds)
        rest!(name)
    end

    drawing = _web_drawing(recorder)
    states = [string(first); [string(name) for (name, _) in steps]]
    page = Dict{String,Any}("grafico" => 1, "backend" => lowercase(string(backend)),
        "id" => string(hash((states, drawing.data)); base = 36), "size" => collect(size),
        "duration" => seconds_per_step,
        "states" => states, "rest" => rest, "stills" => stills, "drawing" => drawing.data)
    runtime = drawing.script * read(joinpath(@__DIR__, "figure.js"), String)
    write(path, _page_html(states[1], _json(page), runtime, size))
    path
end

# The states of a figure as one SVG file, drawn by CairoMakie: `_write_states(path, states; size)`.
function _write_states end

# A function that gives the name of each Makie plot that `fig` draws, as a file of states names its
# parts. A plot drawn
# by a line of a Grafico plot takes the line's name, such as `f`, or its place, such as `line 1`; the
# parts of an axis take Makie's names, such as `axis/xgridlines` or `x axis/ticklabels`; anything
# else takes the name of its block, such as `legend`.
function _part_names(fig)
    owners = IdDict{Any,String}()
    kinds = Dict{String,Int}()
    for block in fig.content
        kind = lowercase(string(nameof(typeof(block))))
        n = kinds[kind] = get(kinds, kind, 0) + 1
        # TODO: with several blocks of a kind, the second is `axis 2`, by the order the figure keeps.
        name = n == 1 ? kind : "$kind $n"
        hasproperty(block, :blockscene) && (owners[block.blockscene] = name)
        block isa Makie.Axis || continue
        for (key, element) in block.elements
            owners[element] = "$name/$key"
        end
        for (axis, letter) in ((block.xaxis, "x"), (block.yaxis, "y")), (key, element) in axis.elements
            owners[element] = "$letter $name/$key"
        end
        for p in block.scene.plots
            line = get(DRAWN_LINES, p, nothing)
            line === nothing || (owners[p] = string(line))
        end
    end
    # A plot takes the name of the nearest of its parents, or of its scene's parents, that has one.
    return function (p)
        x = p
        while x !== nothing && !haskey(owners, x)
            x = x isa Union{Makie.AbstractPlot,Makie.Scene} ? x.parent : nothing
        end
        x === nothing ? "part" : owners[x]
    end
end

# The web backends, each through its package extension: `_web_recorder(Val(:Backend), fig; size)`
# starts recording `fig`, `_web_frame!(recorder)` stores how the figure looks now as the next frame,
# and `_web_drawing(recorder)` gives `(; data, script)`: what the page needs to draw the frames, as
# JSON values, and the JavaScript that draws them. The script registers a function in
# `globalThis.graficoDrivers`, under the backend's name in lower case, as `figure.js` describes.
function _web_recorder end
function _web_frame! end
function _web_drawing end

# The backend that draws the page: the active one if it can, else the only one loaded that can.
function _web_backend()
    loaded = [name for name in (:WgpuMakie, :WGLMakie) if hasmethod(_web_recorder, Tuple{Val{name},Any})]
    isempty(loaded) && throw(ArgumentError("Load WgpuMakie or WGLMakie: one of them draws the figure in the page."))
    current = Makie.current_backend()
    current !== missing && nameof(current) in loaded && return nameof(current)
    length(loaded) == 1 && return only(loaded)
    throw(ArgumentError("Both WgpuMakie and WGLMakie are loaded. Activate the one that draws the figure, as in `WGLMakie.activate!()`."))
end

# JSON of the values that a page holds: strings, numbers, booleans, vectors and dictionaries.
_json(x) = sprint(_json, x)
function _json(io::IO, s::AbstractString)
    print(io, '"')
    for c in s
        c == '"' ? print(io, "\\\"") : c == '\\' ? print(io, "\\\\") :
        c < ' ' ? print(io, "\\u", string(UInt16(c); base = 16, pad = 4)) : print(io, c)
    end
    print(io, '"')
end
_json(io::IO, b::Bool) = print(io, b)
_json(io::IO, n::Integer) = print(io, n)
_json(io::IO, x::AbstractFloat) = isfinite(x) ? print(io, Float64(x)) : print(io, "null")
_json(io::IO, ::Nothing) = print(io, "null")
function _json(io::IO, v::Union{AbstractVector,Tuple})
    print(io, '[')
    for (i, x) in enumerate(v)
        i > 1 && print(io, ',')
        _json(io, x)
    end
    print(io, ']')
end
function _json(io::IO, d::AbstractDict)
    print(io, '{')
    for (i, (k, v)) in enumerate(d)
        i > 1 && print(io, ',')
        _json(io, string(k))
        print(io, ':')
        _json(io, v)
    end
    print(io, '}')
end

# Neither script may hold `</`, or the page would end it there; JSON and JavaScript strings both
# read `<\/` as `</`.
_script_text(s) = replace(s, "</" => "<\\/")

_page_html(title, figure, runtime, size) = """
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>$(title)</title>
<style>body{margin:0;min-height:100vh;display:grid;place-content:center;font:14px system-ui}grafico-figure{width:min(100vw,$(size[1])px)}</style>
</head>
<body>
<grafico-figure controls><script type="application/json" data-grafico-figure>$(_script_text(figure))</script></grafico-figure>
<script data-grafico-runtime>$(_script_text(runtime))</script>
</body>
</html>
"""
