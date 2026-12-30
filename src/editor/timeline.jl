# The timeline of the edits of a figure. Each edit is one step of it, as in an animation, and undo is a
# move back along the timeline:
#
#     seconds            0           1           2           3
#                        ├───────────┼───────────┼───────────┤
#     title of the axis  "Wind"      "Rain"      "Rain"      "Rain"
#     color of the plot  :red        :red        :blue       :green
#
#     Ctrl+Z at 3 s moves to 2 s, where the plot is blue. A new edit there replaces what follows.
#
# A timeline sets Observables. The plot of a Grafico figure is in one already. In any other figure, a
# `Setting` holds the Observable of each attribute that the editor has changed.

"""
Something that the editor changes in a figure that `Figure(plot)` did not draw, such as the color of a
plot: `observable` sets it, `present()` reads it from the figure, and `exists()` tells whether the
figure still has it.
"""
struct Setting
    observable::Observable{Any}
    present::Any
    exists::Any
end

function follow_setting(set!, present, exists = () -> true)
    observable = Observable{Any}(present())
    on(set!, observable)
    return Setting(observable, present, exists)
end

const SECONDS_OF_EDIT = 1.0

# The steps that a timeline keeps.
const LONGEST_HISTORY = 256

# The bytes of data that a timeline keeps beyond the data of the present plot. A plot of live data
# would otherwise fill the memory with the tables that it has shown.
const LARGEST_HISTORY = 2^28

# A drag of a number sends many edits. Those of one setting that follow each other within this many
# seconds become one step.
const SAME_EDIT_SECONDS = 1.0

# The channels of the timeline, each with the value that it has at the present time.
_present_values(timeline) = [(channel, Grafico._motion_value(channel, timeline.time[])) for channel in timeline.channels]

# Take over what code has changed in the figure since the last edit. Returns whether it changed something.
function follow_code!(editor::FigureEditor)
    (; timeline, settings) = editor
    ## Between two steps, the figure shows values that belong to no edit.
    Grafico._is_between_steps(timeline) && return false
    for (key, setting) in collect(settings)
        if setting.exists()
            value = setting.present()
            ## Makie has this value already, so nothing needs to hear of it.
            isequal(setting.observable[], value) || (setting.observable.val = value)
        else
            delete!(settings, key)
            filter!(channel -> channel.observable !== setting.observable, timeline.channels)
        end
    end
    source = Grafico.graphic(editor.figure)
    changed = [channel.observable for (channel, value) in _present_values(timeline)
               if !isequal(channel.observable[], value) && !(channel.observable[] isa Grafico._MorphedPlot)]
    ## Undo of the edits before this change must bring back the values from before it.
    others = timeline.time[] == timeline.stop ? filter(o -> o !== source, changed) : []
    isempty(others) || Grafico._append!(timeline, Grafico.to((o => o[] for o in others)...; duration = 0); live = true)
    ## An animation has moved the plot.
    is_played = any(o -> o === source, changed)
    is_played && save_edit!(editor, source, nothing)
    return is_played || !isempty(others)
end

# Move to the closest step before an edit, because the values between two steps can't be edited.
function settle!(timeline)
    Grafico._is_between_steps(timeline) || return
    before, after, now = Grafico.previous_step(timeline), Grafico.next_step(timeline), timeline.time[]
    Grafico.seek!(timeline, now - before < after - now ? before : after)
    return
end

# Save the value that an edit has just given to `observable` as a step at the present time. It replaces
# the steps that follow. `setting` is equal for two edits of the same setting, and `nothing` for an edit
# that is always a step of its own.
function save_edit!(editor::FigureEditor, observable::Observable, setting; joins = true, now = time())
    (; timeline, last_edit) = editor
    Grafico._cut!(timeline, timeline.time[])
    joins &= setting !== nothing && isequal(setting, last_edit.setting)
    if joins && now - last_edit.time < SAME_EDIT_SECONDS && last_edit.stop == timeline.stop
        Grafico._cut!(timeline, Grafico.previous_step(timeline))
    end
    Grafico._append!(timeline, Grafico.to(observable => observable[]; duration = SECONDS_OF_EDIT); live = true)
    editor.last_edit = (; setting, time = now, stop = timeline.stop)
    ends = sort!(unique!([s.stop for channel in timeline.channels for s in channel.segments]))
    length(ends) > LONGEST_HISTORY && Grafico._forget!(timeline, ends[end - LONGEST_HISTORY])
    forget_old_data!(editor)
    ## The figure has these values already, so this moves only the time.
    Grafico.seek!(timeline, timeline.stop)
    return
end

# Remove the oldest steps if the data that only past plots show takes more than `LARGEST_HISTORY` bytes.
function forget_old_data!(editor::FigureEditor)
    (; timeline) = editor
    source = Grafico.graphic(editor.figure)
    source === nothing && return
    present = _data_tables(source[])
    sizes = IdDict{Any, Int}()
    total = 0
    for step in reverse(Grafico._follow!(timeline, source).segments), table in _data_tables(step.initial)
        (haskey(sizes, table) || any(other -> other === table, present)) && continue
        ## Julia looks at each string of a column to compute its size, so this happens once for a table.
        sizes[table] = get(() -> Base.summarysize(table), editor.data_sizes, table)
        total += sizes[table]
        if total > LARGEST_HISTORY
            delete!(sizes, table)
            Grafico._forget!(timeline, step.stop)
            break
        end
    end
    editor.data_sizes = sizes
    return
end

# Save a change of the plot of a Grafico figure from code. An animation changes the plot at each move
# of its time, so it becomes a step only when an edit or an undo follows, in `follow_code!`.
function save_change_from_code!(editor::FigureEditor, source)
    (; timeline) = editor
    plot = source[]
    channel = Grafico._follow!(timeline, source)
    ## The timeline itself has moved to this plot, or an animation is between two plots.
    (isequal(plot, Grafico._motion_value(channel, timeline.time[])) || plot isa Grafico._MorphedPlot) && return
    editor.is_editing = true
    ## The figure has drawn this plot, because this function hears of it last.
    editor.drawn, editor.failure, editor.error = plot, nothing, nothing
    forget_texts!(editor)
    try
        Grafico.PLAYED[] === nothing && save_edit!(editor, source, :code)
    finally
        editor.is_editing = false
    end
    update_state!(editor)
    return
end

# The tables that the layers of a plot take their data from.
_data_tables(plot::Grafico.Graphic) = reduce(vcat, [[_data_tables(plot.header)]; [_data_tables(line.layers) for line in plot.lines];
    [_data_tables(line) for (_, line) in plot.steps]; [_data_tables(cell) for (_, cell) in plot.cells]]; init = Any[])
_data_tables(line::Grafico.InputLine) = _data_tables(line.layer)
_data_tables(layers::Grafico.Layers) = mapreduce(_data_tables, vcat, layers.layers; init = Any[])
_data_tables(layer::Grafico.Layer) = layer.data === nothing ? Any[] : Any[layer.data isa Grafico.Columns ? layer.data.columns : layer.data]
_data_tables(plot::Observable) = _data_tables(plot[])
_data_tables(other) = Any[]

# The value of a setting of a plot as the user wrote it, such as `:red`. Makie keeps the color itself
# in the plot's output.
function written_value(plot::AbstractPlot, key::Symbol)
    input = get(plot.attributes.inputs, key, nothing)
    value = input === nothing ? nothing : Makie.to_value(input.value)
    return value === nothing || value === :cycled || value isa Makie.Automatic ? getproperty(plot, key)[] : value
end
