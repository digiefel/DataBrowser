"""
    FigureEditor

What a plot editor needs to know and to do for one figure. [`editor`](@ref) returns it. Its fields are
Observables that a panel or a window follows:

- `state` holds what the editor shows, such as the layers and the code of the plot
- `selection` holds the plot and the element that the user clicked, as `(plot, index)`
- `brush_selection` holds what the user selected with a rectangle, as `(; axis, rect, plots)`

`timeline` holds the edits, see [`Grafico.timeline`](@ref).

An error is a normal state between two edits, so the editor keeps what the user did and says what is wrong with it.
For example, the data has negative values:

```text
┌───────────────────────────────┐  can't draw   ┌───────────────────────────────────┐
│ the plot, with every edit:    ├──────────────▶│ the figure shows `drawn`, the     │
│ Axes(y = (; scale = log10))   │               │ last plot that it could draw      │
└───────────────────────────────┘               └───────────────────────────────────┘
┌───────────────────────────────┐  no value     ┌───────────────────────────────────┐
│ the user types `3 *` as the   ├──────────────▶│ the plot keeps its markersize, and│
│ markersize                    │               │ `unfinished` has the text `3 *`   │
└───────────────────────────────┘               └───────────────────────────────────┘
```

Each later edit changes that same plot, and the figure follows as soon as it can draw the plot. An edit of a figure that
Makie alone drew has no plot to change, so all that fails there is `unfinished`.
"""
mutable struct FigureEditor
    const figure::Figure
    const timeline::Grafico.Timeline
    # What the editor has changed in a figure of Makie alone, by the plot or the axis and the attribute.
    const settings::Dict{Any, Any}
    # The setting that the last edit changed, when it did, and where its step ends on the timeline.
    last_edit::@NamedTuple{setting::Any, time::Float64, stop::Float64}
    const annotations::Vector{AnnotationLine}
    const state::Observable{Any}
    const selection::Observable{Any}
    const brush_selection::Observable{Any}
    # Whether the code starts with `using` and ends with the drawing of the figure.
    include_imports::Bool
    include_figure::Bool
    # Why the last edit failed, or else why the figure can't draw the plot.
    error::Union{Nothing, String}
    # Why the figure can't draw the plot, and the setting whose edit brought this error, or `nothing`.
    failure::Union{Nothing, @NamedTuple{setting::Any, text::String}}
    # The last plot that the figure could draw.
    drawn::Any
    # For each setting whose text gives no value, that text and its error. The sender of a command chooses what stands for a setting.
    const unfinished::Dict{Any, @NamedTuple{code::String, error::String}}
    # For each layer, the settings that its plot type lacks, such as the `marker` of a scatter plot that the user changed to lines.
    # They return with a plot type that has them.
    const set_aside::Dict{Int, Vector{Any}}
    # The edits that wait until a task runs them.
    const waiting::Vector{Dict{String, Any}}
    # The size of each table that past plots show, in bytes.
    data_sizes::IdDict{Any, Int}
    # The table of the present plot, and what the menus of columns show of it.
    columns::@NamedTuple{table::Any, columns::Vector{Any}}
    # Whether an edit is running, which then saves its own step and updates the state.
    is_editing::Bool
    # Follow the plot and the time, for as long as the editor exists.
    const observers::Vector{Any}
end

function FigureEditor(figure::Figure)
    editor = FigureEditor(figure, Grafico.Timeline(), Dict{Any, Any}(), (; setting = nothing, time = 0.0, stop = 0.0),
        AnnotationLine[], Observable{Any}(nothing), Observable{Any}(nothing), Observable{Any}(nothing),
        false, false, nothing, nothing, nothing, Dict{Any, @NamedTuple{code::String, error::String}}(), Dict{Int, Vector{Any}}(),
        Dict{String, Any}[], IdDict{Any, Int}(), (; table = nothing, columns = Any[]), false, Any[])
    weak = WeakRef(editor)
    function follow(f, observable)
        observer = on(observable; weak = true) do _
            editor = weak.value
            editor === nothing || editor.is_editing || f(editor)
        end
        push!(editor.observers, observer)
    end
    source = Grafico.graphic(figure)
    if source !== nothing
        editor.drawn = source[]
        Grafico._follow!(editor.timeline, source)
        follow(editor -> save_change_from_code!(editor, source), source)
    end
    follow(editor.timeline.time) do editor
        ## A plot between two others has no settings to show.
        Grafico._is_between_steps(editor.timeline) || update_state!(editor)
    end
    return editor
end

Base.show(io::IO, editor::FigureEditor) = print(io, "FigureEditor(", editor.timeline, ")")

"""
    editor(fig::Makie.Figure) -> FigureEditor

The editor of `fig`, a new one the first time. `Figure(plot)` makes one for each figure that it draws.
Call this once for any other Makie figure to edit it in the window of WgpuMakie, which finds the editor
in `fig.attributes[:figure_editor]`.
"""
function editor(figure::Figure)
    haskey(figure.attributes, :figure_editor) || (figure.attributes[:figure_editor] = FigureEditor(figure))
    return figure.attributes[:figure_editor][]::FigureEditor
end
editor(figure::Makie.FigureAxisPlot) = editor(figure.figure)

"""
    timeline(fig::Makie.Figure) -> Timeline

The edits of a figure, each one a step of one second. The edits that a plot editor makes are steps, and
so are the plots that code sets, also those of other data:

```julia
fig = Figure(plot)
source = Grafico.graphic(fig)
source[] = Grafico.set_visual(source[], 1, :markersize, 20)

history = Grafico.timeline(fig)
Grafico.seek!(history, 0)       # before the edit
Grafico.seek!(history, 0.5)     # halfway, as in an animation
Grafico.seek!(history, 1)       # after the edit
```

A new edit replaces the steps after the present time. Those of one setting within a second become one
step. The timeline keeps the last 256 steps, or fewer if the data of past plots takes more than 256 MB.
"""
function timeline(figure::Union{Figure, Makie.FigureAxisPlot})
    editing = editor(figure)
    follow_code!(editing)
    return editing.timeline
end

# The figure as the edits see it: the parts that a command gives by their id, which is their
# `objectid`, and `nothing` for one that the figure no longer has.
function find_block(editor::FigureEditor, id)
    i = findfirst(block -> objectid(block) == id, editor.figure.content)
    return i === nothing ? nothing : editor.figure.content[i]
end
find_axis(editor::FigureEditor, id) = (block = find_block(editor, id); block isa Makie.AbstractAxis ? block : nothing)
find_plot(editor::FigureEditor, id) = find_plot(editor.figure.scene, id)
function find_plot(parent::Union{Makie.Scene, AbstractPlot}, id)
    for plot in parent.plots
        objectid(plot) == id && return plot
        found = find_plot(plot, id)
        found === nothing || return found
    end
    parent isa AbstractPlot && return nothing
    for scene in parent.children
        found = find_plot(scene, id)
        found === nothing || return found
    end
    return nothing
end
