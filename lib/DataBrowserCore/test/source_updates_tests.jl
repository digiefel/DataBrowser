@testsetup module SourceUpdateTests

using Test, DataBrowserCore, DataBrowserSources
import DataBrowserAPI as API

# The ids of the items of `ws`, besides the group of its whole source.
items_of(ws) = setdiff(sort!(DataBrowserCore.Workspace.items(ws)), [API.id(opened.source) for opened in ws.sources])

struct FileProject <: API.AbstractProject
    root::String
end
API.sources(project::FileProject) = [DirectorySource(project.root; name="files")]
API.eager(::FileProject, ::API.AbstractDataItem) = true
API.project_name(::FileProject) = "file updates"

# `S` is `:read` for what `read` gives, and `:processed` for what `process` gives, so that `process`
# takes only what `read` gives.
struct FileReading{S} <: API.AbstractDataItem
    name::String
    data::NamedTuple{(:value,),Tuple{Vector{Float64}}}
    metadata::Dict
end
FileReading(name, data, metadata) = FileReading{:read}(name, data, metadata)
API.id(item::FileReading) = item.name
API.data(item::FileReading) = item.data
API.metadata(item::FileReading) = item.metadata
API.reconstruct(::Type{T}, name::AbstractString, data, metadata::Dict) where {T<:FileReading} =
    T(String(name), data, metadata)

function API.read(::FileProject, ::DirectorySource, file::SourceFile)
    fields = split(read(file.filepath, String))
    return FileReading(String(first(fields)), (value=parse.(Float64, fields[2:end]),), Dict())
end
API.process(::FileProject, item::FileReading{:read}) = FileReading{:processed}(API.id(item),
    (value=sqrt.(API.data(item).value),), API.metadata(item))

function reading_is(ws, name, value)
    try
        return API.data(ws[name]).value == [value]
    catch
        return false
    end
end

# A project that gives each file's number as the metadata `temperature`: an `Int` for "4", and a
# `Float64` for "4.5".
struct TemperatureProject <: API.AbstractProject
    root::String
    reads::Base.Threads.Atomic{Int}
end
API.sources(project::TemperatureProject) = [DirectorySource(project.root; name="files")]
API.eager(::TemperatureProject, ::API.AbstractDataItem) = true
API.project_name(::TemperatureProject) = "temperatures"
function API.read(project::TemperatureProject, ::DirectorySource, file::SourceFile)
    Base.Threads.atomic_add!(project.reads, 1)
    name, number = split(read(file.filepath, String))
    temperature = occursin('.', number) ? parse(Float64, number) : parse(Int, number)
    return FileReading(String(name), (value=[1.0],), Dict(:temperature => temperature))
end

export API, FileProject, TemperatureProject, items_of, reading_is

end

@testitem "file changes update the selected data" setup=[SourceUpdateTests] begin
    mktempdir() do root
        a, b = joinpath(root, "a.dat"), joinpath(root, "b.dat")
        write(a, "a 4")
        write(b, "b 9")
        ws = open_workspace(FileProject(root); cache=false)
        try
            wait_workspace_idle!(ws; timeout=20)
            @test [API.data(item).value for item in ws[["a", "b"]]] == [[2.0], [3.0]]
            tree = visualize!(ws, TreeView(; selection=API.Selection(["a", "b"])); id="tree")
            ## The selection is an item too, which no file gives.
            from_files() = setdiff(items_of(ws), [API.id(selection(tree))])

            write(b, "c 16")
            @test timedwait(() -> from_files() == ["a", "c"], 20) === :ok
            @test API.data(ws["c"]).value == [4.0]

            rm(b)
            @test timedwait(() -> from_files() == ["a"], 20) === :ok
            write(b, "b 25")
            @test timedwait(() -> from_files() == ["a", "b"], 20) === :ok
            # `b` stays selected while the file gives other items or none, and is shown again when
            # the file gives it again.
            @test API.members(selection(tree)) == ["a", "b"]
            @test [API.data(item).value for item in ws[["a", "b"]]] == [[2.0], [5.0]]
            @test isempty(workspace_status(ws).errors)
        finally
            close_workspace!(ws)
            rm(joinpath(dirname(Base.active_project()), "databrowser.toml"); force=true)
        end
    end
end

@testitem "repairing a file recovers from processing and reading failures" setup=[SourceUpdateTests] begin
    mktempdir() do root
        path = joinpath(root, "sample.dat")
        write(path, "sample -1")
        ws = open_workspace(FileProject(root); cache=false)
        try
            wait_workspace_idle!(ws; timeout=20)
            @test !isempty(workspace_status(ws).errors)
            failure = try
                ws[["sample"]]
            catch error
                error
            end
            @test failure isa ErrorException
            message = sprint(showerror, failure)
            @test occursin("Failed to process sample", message)
            @test occursin("source_updates_tests.jl", message)

            write(path, "sample 9")
            @test timedwait(() -> reading_is(ws, "sample", 3.0), 20) === :ok
            @test isempty(workspace_status(ws).errors)

            write(path, "sample invalid")
            @test timedwait(() -> items_of(ws) == ["files/sample.dat"] && !isempty(workspace_status(ws).errors), 20) === :ok
            @test occursin("Failed to read files/sample.dat", last(only(workspace_status(ws).errors)))
            @test_throws ErrorException ws[["sample"]]

            write(path, "sample 16")
            @test timedwait(() -> reading_is(ws, "sample", 4.0), 20) === :ok
            @test isempty(workspace_status(ws).errors)
        finally
            close_workspace!(ws)
        end
    end
end

@testitem "two files that give the same id both show the conflict, whatever the order of their reads, until one is removed" setup=[SourceUpdateTests] begin
    mktempdir() do root
        a, b = joinpath(root, "a.dat"), joinpath(root, "b.dat")
        write(a, "sample 4")
        write(b, "sample 9")
        ws = open_workspace(FileProject(root); cache=false)
        try
            wait_workspace_idle!(ws; timeout=20)
            # The tree shows each file in place of the item in conflict.
            @test Set(first.(workspace_status(ws).errors)) == Set(["files/a.dat", "files/b.dat"])
            # A client reads the count of the errors in the status.
            status = DataBrowserCore.Workspace.JSON.parse(read(ws, "status").text)
            @test (status["label"], status["errors"]) == ("Errors", 2)
            @test items_of(ws) == ["files/a.dat", "files/b.dat"]
            rm(b)
            write(a, "sample 16")
            @test timedwait(() -> reading_is(ws, "sample", 4.0), 20) === :ok
            @test isempty(workspace_status(ws).errors)
        finally
            close_workspace!(ws)
        end
    end
end

@testitem "items that give one metadata name with two types all show the error, until one type is gone, without reading again" setup=[SourceUpdateTests] begin
    mktempdir() do root
        a, b, c = joinpath(root, "a.dat"), joinpath(root, "b.dat"), joinpath(root, "c.dat")
        write(a, "a 4")
        write(b, "b 5")
        write(c, "c 4.5")
        project = TemperatureProject(root, Base.Threads.Atomic{Int}(0))
        ws = open_workspace(project; cache=false)
        try
            wait_workspace_idle!(ws; timeout=20)
            # Every file whose item has the name shows the error, whichever was read first.
            @test Set(first.(workspace_status(ws).errors)) == Set(["files/a.dat", "files/b.dat", "files/c.dat"])
            @test occursin("the metadata `temperature` of \"c\" is a Float64, and a $(Int) in 2 values",
                last(only(filter(e -> first(e) == "files/c.dat", workspace_status(ws).errors))))
            @test items_of(ws) == ["a", "b", "c"]
            reads = project.reads[]
            rm(c)
            @test timedwait(() -> items_of(ws) == ["a", "b"], 20) === :ok
            wait_workspace_idle!(ws; timeout=20)
            @test isempty(workspace_status(ws).errors)
            @test DataBrowserCore.Workspace.metadata(ws, "a")[:temperature] === 4
            # The errors of the other files go away without reading them again.
            @test project.reads[] == reads
            @test query(ws, "SELECT id FROM items WHERE temperature = 4").id == ["a"]
            # When the values of the type of the column go, the column takes the other type.
            write(c, "c 4.5")
            @test timedwait(() -> length(workspace_status(ws).errors) == 3, 20) === :ok
            rm(a)
            rm(b)
            @test timedwait(() -> items_of(ws) == ["c"] && isempty(workspace_status(ws).errors), 20) === :ok
            @test timedwait(() -> query(ws, "SELECT id FROM items WHERE temperature = 4.5").id == ["c"], 20) === :ok
        finally
            close_workspace!(ws)
        end
    end
end
