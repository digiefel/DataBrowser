# The commands of a project, which `DataBrowserAPI.commands(project)` gives. The workspace keeps no
# copy of them: it asks the project at each use, so the list and the code are always the latest.

"""
    commands(workspace) -> Vector{Command}

The commands of the project of `workspace`, which [`run_command`](@ref) runs by name:

```julia-repl
julia> commands(workspace)
1-element Vector{Command}:
 Command("tag-good"; title="Tag as good")
```
"""
DataBrowserAPI.commands(workspace::Workspace)::Vector{Command} = Base.invokelatest(commands, workspace.project)

"""
    run_command(workspace, name; view=nothing)

Run the command `name` of the project of `workspace` on `view`, a view of the workspace such as
`views(workspace)["<view id>"]`, and return what its function returns. It throws the error of a
command that fails.
"""
function run_command(workspace::Workspace, name::AbstractString; view::Union{ViewHandle,Nothing}=nothing)
    found = commands(workspace)
    n = findfirst(command -> command.name == name, found)
    n === nothing && error("The project has no command '$name'")
    return Base.invokelatest(found[n].run, workspace, view)
end

function read_address(workspace::Workspace, ::Val{:commands}; range=nothing, columns=nothing, _...)
    found = commands(workspace)
    return part((; name=String[command.name for command in found], title=String[command.title for command in found]); rows=range, columns)
end
