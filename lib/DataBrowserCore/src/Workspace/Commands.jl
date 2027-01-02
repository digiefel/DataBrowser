# The commands of a project, which `DataBrowserAPI.commands(project)` gives. The workspace keeps no
# copy of them: `workspace.commands` asks the project at each use, so the list and the code are always the latest.
project_commands(workspace::Workspace)::Vector{Command} = Base.invokelatest(commands, workspace.project)
Base.keys(commands_of::Contents{:commands})::Vector{String} = String[command.name for command in project_commands(commands_of.workspace)]
function field(commands_of::Contents{:commands}, x::AbstractString)
    found = project_commands(commands_of.workspace)
    n = findfirst(command -> command.name == x, found)
    n === nothing && error("The project has no command '$x'")
    return found[n]
end

"""
    run_command(workspace, name; view=nothing)

Run the command `name` of the project of `workspace` on `view`, a view of the workspace such as
`workspace.views["<view id>"]`, and return what its function returns. It throws the error of a
command that fails.
"""
run_command(workspace::Workspace, name::AbstractString; view::Union{ViewHandle,Nothing}=nothing) =
    Base.invokelatest(workspace.commands[name].run, workspace, view)

function read_address(workspace::Workspace, ::Val{:commands}; range=nothing, columns=nothing, _...)
    found = project_commands(workspace)
    return part((; name=String[command.name for command in found], title=String[command.title for command in found]); rows=range, columns)
end
