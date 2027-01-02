@testsetup module CommandTests

using Test, DataBrowserCore
using DataBrowserAPI: DataBrowserAPI, AbstractProject, members, selection
import DataBrowserCore as DBCore

struct CommandProject <: AbstractProject
    save::Bool
end
DataBrowserAPI.config(project::CommandProject) = DataBrowserAPI.ProjectConfig(save=project.save)
DataBrowserAPI.sources(::CommandProject) = DataBrowserAPI.AbstractDataSource[]
DataBrowserAPI.commands(::CommandProject) = [
    Command("count"; title="Count the selected items", run=(workspace, view) -> view === nothing ? 0 : length(members(selection(view)))),
    Command("fail"; run=(workspace, view) -> error("no signal")),
]

export CommandProject, DBCore, DataBrowserAPI, AbstractProject

end

@testitem "commands: a project lists its commands, and a script runs them by name" setup=[CommandTests] begin
    using DataBrowserCore
    workspace = open_workspace(CommandProject(false))
    try
        @test collect(keys(workspace.commands)) == ["count", "fail"]
        @test workspace.commands["count"] == workspace["commands/count"]
        table = read(workspace, "commands").table
        @test table.name == ["count", "fail"]
        @test table.title == ["Count the selected items", "fail"]
        workspace.views["tree"] = TreeView()
        tree = workspace.views["tree"]
        @test run_command(workspace, "count") == 0
        @test run_command(workspace, "count"; view=tree) == 0
        @test_throws ErrorException run_command(workspace, "fail")
        @test_throws ErrorException run_command(workspace, "a command that no one defined")
    finally
        close_workspace!(workspace)
    end
end

@testitem "commands: a client hears of a command that the project gets while it is open" setup=[CommandTests] begin
    using DataBrowserCore
    struct GrowingProject <: AbstractProject end
    DataBrowserAPI.sources(::GrowingProject) = DataBrowserAPI.AbstractDataSource[]
    DataBrowserAPI.config(::GrowingProject) = DataBrowserAPI.ProjectConfig(save=false)
    workspace = open_workspace(GrowingProject())
    try
        listed = Channel{Vector{String}}(Inf)
        subscribe(_ -> put!(listed, read(workspace, "commands").table.name), workspace, "commands")
        @test isempty(take!(listed))
        @eval DataBrowserAPI.commands(::GrowingProject) = [Command("new"; run=Returns(nothing))]
        names = String[]
        @test timedwait(10) do
            isready(listed) && (names = take!(listed))
            names == ["new"]
        end === :ok
    finally
        close_workspace!(workspace)
    end
end

@testitem "commands: the keys of a client come back when the workspace opens again" setup=[CommandTests] begin
    import JSON
    using DataBrowserCore
    environment = Base.active_project()
    Base.set_active_project(joinpath(mktempdir(), "Project.toml"))
    ## A chord, a key with a sign, and a key that runs nothing.
    keys = Dict("Ctrl+K G" => "count", "Alt+/" => "window.zoom", "Alt+Z" => "")
    try
        workspace = open_workspace(CommandProject(true))
        workspace["clients/DataBrowserLive/keys"] = keys
        close_workspace!(workspace)
        workspace = open_workspace(CommandProject(true))
        @test JSON.parse(read(workspace, "clients/DataBrowserLive/keys").text) == keys
        close_workspace!(workspace)
    finally
        Base.set_active_project(environment)
    end
end
