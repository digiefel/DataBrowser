# # Messages between the two parts of a view
#
# A view has a host part, the Julia code of its type, and a client part, which draws it in each window that shows it. While a window is open, the two parts
# send each other *messages*, Julia objects that each say one thing that happened. For example, this is a turn of the mouse wheel over a plot:
#
# ```text
#     client part, in one window                          host part, in Julia
#
#     the user turns the wheel
#     Input(figure, bytes)             ─────────────▶     receive(workspace, view, window, ::Input): Makie zooms the figure
#     the viewer draws the new axes    ◀─────────────     send(window, Draw(figure, editor, bytes))
#     Drawn(figure, 5)                 ─────────────▶     receive(workspace, view, window, ::Drawn): 5 messages are on the screen
# ```
#
# Every message arrives, in the order in which it was sent. The states and the output of a view are different: they are values at addresses, and a client that reads one gets only the
# latest. So what every window shows, and what the workspace saves, is a state, and what happens once is a message.
#
# Messages have the address `views/<view id>/messages`. A subscription to it opens a window, and its end closes the window. A script, or a
# button outside the view, sends a message for which no window stays open:
#
# ```julia
# send(workspace.views["<view id>"], Run())
# ```

"""
    ViewWindow

Internal. One window of a client that shows the view with the id `view_id` of `workspace`. `give` gets each message for the client. The host part of the view keeps in `host` what
belongs to this window alone, such as the figure of a plot, and `close` on the window closes that too.
"""
mutable struct ViewWindow
    const give::Any
    const workspace::Workspace
    const view_id::String
    host::Any
    @atomic closed::Bool
end
function Base.close(window::ViewWindow)::Nothing
    (@atomicswap window.closed = true) || window.host === nothing || close(window.host)
    return nothing
end

"""
    send(window, message)

Send `message` to the client part of a view in `window`, the window that a method of [`receive`](@ref DataBrowserAPI.receive) got. The client gets the name of the type of the message and its fields.

    send(view::ViewHandle, message)

Send `message` to the host part of `view`, and give what its method of [`receive`](@ref DataBrowserAPI.receive) gives:

```julia
view = workspace.views["<view id>"]
messages(view)                # what the view takes, such as Run, Start and Stop
wait(send(view, Run()))       # `Run` gives a task, which ends when the items of the view have their data
read(workspace, "views/<view id>/output")
```
"""
send(window::ViewWindow, message)::Nothing = ((@atomic window.closed) || window.give(message); nothing)
send(view::ViewHandle, message) = without_client(window -> deliver(window, message), view.workspace, view.id)
# Call `f` with a window that no client shows, for a message from elsewhere.
function without_client(f, workspace::Workspace, x::AbstractString)
    window = ViewWindow(Returns(nothing), workspace, x, nothing, false)
    try
        return f(window)
    finally
        close(window)
    end
end
function deliver(window::ViewWindow, message)
    (; workspace, view_id) = window
    any(T -> message isa T, message_types(declared(workspace, view_id))) || error("The view '$view_id' takes no message of the type $(typeof(message))")
    return Base.invokelatest() do
        receive(workspace, receiver_of(current_view(workspace, view_id)), window, message)
    end
end
# A message for a data view goes to the data view itself.
receiver_of(view::AbstractView) = view
receiver_of(x::OnItems) = x.view

# A message as a client sends and gets it: the name of its type, and its fields.
message_fields(message) = (; type=string(nameof(typeof(message))), fields=NamedTuple(name => getfield(message, name) for name in fieldnames(typeof(message))))
function taken_message(workspace::Workspace, x::AbstractString, value)
    types = message_types(declared(workspace, x))
    at = findfirst(T -> string(nameof(T)) == value["type"], types)
    at === nothing && error("The view '$x' takes no message '$(value["type"])'")
    T, values = types[at], value["fields"]
    return Base.invokelatest(T, (taken_state(type, values[String(field)]) for (field, type) in zip(fieldnames(T), fieldtypes(T)))...)
end
# A client sends a message through its window, and to a view without one.
Base.setindex!(window::ViewWindow, value, ::AbstractString) = (deliver(window, taken_message(window.workspace, window.view_id, value)); window)

"""
    messages(view::ViewHandle)

The messages that `view` takes: for each, its `type`, the names and types of its `fields`, and its documentation, `help`. For a view with a message `MoveTo` of its own:

```julia
messages(view)   # [(type = MoveTo, fields = (position = Float64,), help = "Move the stage to a position in mm.")]
```
"""
messages(view::ViewHandle) = [(; type=T, fields=NamedTuple{fieldnames(T)}(fieldtypes(T)), help=strip(string(Base.invokelatest(Base.Docs.doc, T))))
                              for T in message_types(declared(view.workspace, view.id))]
# The view as the workspace keeps it, without its present states: its type says what it takes.
declared(workspace::Workspace, x::AbstractString)::AbstractView = @lock workspace.view_table.lock workspace.view_table.views[x]
function message_types(view::AbstractView)::Vector{Type}
    receivers = Base.invokelatest(methods, receive, Tuple{Workspace,typeof(receiver_of(view)),Any,Any})
    types = unique!(Type[T for method in receivers for T in Base.uniontypes(fieldtype(Base.unwrap_unionall(method.sig), 5))])
    return sort!(types; by=nameof)
end
