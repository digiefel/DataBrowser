@testsetup module PlotWindows

using DataBrowserCore, DataBrowserPlots, Grafico, WgpuMakie

# A window that shows the view `plot`, as the client keeps it: the last status, the numbers that the host gave the plot and the plot editor in its messages, and how many messages
# the plot got. `figure` is the Makie figure that the last of them drew. `each` gets the window and each message. The window gives the view its `size`, unless it is `nothing`.
mutable struct Shown
    window::Any
    status::Any
    figure::Any
    number::Int
    editor::Int
    count::Int
end
# Declare the states that only the renderer of a plot uses, as `plot.ts` does.
function declare_states(workspace)
    DataBrowserCore.describe_view!(workspace, :makie, [:limits => Dict{String,Any}(), :size => Int[], :plots => String[], :plot_transition_s => nothing])
    DataBrowserCore.describe_view!(workspace, :grafico, [:limits => Dict{String,Any}(), :size => Int[], :plot_transition_s => nothing])
end
function open_window(workspace; size=[400, 300], each=(shown, message) -> nothing)
    shown = Shown(nothing, nothing, nothing, 0, 0, 0)
    declare_states(workspace)
    shown.window = DataBrowserCore.subscribe(workspace, "views/plot/messages") do message
        take!(shown, message)
        each(shown, message)
    end
    size === nothing || (workspace["views/plot/state/size"] = size)
    tell(shown, DataBrowserPlots.Open())
    return shown
end
Base.take!(shown::Shown, status::DataBrowserPlots.Status) = shown.status = status
function Base.take!(shown::Shown, (; figure, editor)::DataBrowserPlots.Draw)
    editor && return shown.editor = figure
    shown.count = figure == shown.number ? shown.count + 1 : 1
    shown.number = figure
    shown.figure = shown.window.host.figure.screen.figure
end
Base.close(shown::Shown) = close(shown.window)
# Send the plot a message, as the client writes it.
tell(shown::Shown, message) = (shown.window["views/plot/messages"] =
    Dict("type" => string(nameof(typeof(message))), "fields" => Dict{String,Any}(String(name) => getfield(message, name) for name in fieldnames(typeof(message)))))
state(shown::Shown) = shown.status.state
# The finished figure, or `nothing` while the host draws one.
figure(shown::Shown) = state(shown) == "drawn" ? shown.figure : nothing
blocks(shown::Shown) = shown.window.host.plot.figure.content

# Run `command` on the plot of the window, as a control of the plot editor does.
editor_command(shown::Shown, command) = @lock WgpuMakie.FIGURE_LOCK Grafico.editor(shown.window.host.plot.figure)(command)

export blocks, declare_states, editor_command, figure, open_window, state, tell

end
