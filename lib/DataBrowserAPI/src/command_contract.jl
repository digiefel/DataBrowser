"""
    Command(name; title=name, run)

An action of a project that a user or an agent starts, such as a fit of the selected items. `name`
identifies the command, `title` is the text that a client shows for it, and
`run(workspace, view)` does the work: `view` is the view that the command acts on, or `nothing`.
[`commands`](@ref) gives the commands of a project.

In DataBrowserLive, `view` is the view in the focused window, and it is `nothing` when that window
shows a terminal or a REPL. The command palette lists the command, and a key can run it.
"""
struct Command
    name::String
    title::String
    run::Any
end
Command(name::AbstractString; title::AbstractString=name, run)::Command = Command(String(name), String(title), run)
Base.show(io::IO, command::Command) = print(io, "Command(", repr(command.name), "; title=", repr(command.title), ")")

"""
    commands(project) -> Vector{Command}

The commands of `project`. By default there are none. A project type gives its own with a method:

```julia
function tag_good(workspace, view)
    workspace.tags["good"] = Tag("good")
    workspace["tags/good/items"] = union(workspace["tags/good/items"], members(selection(view)))
end
DataBrowserAPI.commands(::MyProject) = [Command("tag-good"; title="Tag as good", run=tag_good)]
```

While the workspace is open, it calls this function each time it needs the list, so a command that
you add or edit is there after Revise loads the file.
"""
commands(::AbstractProject)::Vector{Command} = Command[]
