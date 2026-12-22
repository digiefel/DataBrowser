@testsetup module SourceUpdateTests

using Test, DataBrowserCore, DataBrowserSources
import DataBrowserAPI as API
import DataBrowserAPI
include("scanned_folder.jl")

# The ids of the items of `ws`, besides the group of its whole source.
items_of(ws) = setdiff(sort!(DataBrowserCore.Workspace.items(ws)), [API.id(opened.source) for opened in ws.sources])

struct FileProject <: API.AbstractProject
    source::ScannedFolder
end
FileProject(root::AbstractString) = FileProject(ScannedFolder(root; name="files"))
API.sources(project::FileProject) = [project.source]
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

function API.read(::FileProject, ::ScannedFolder, file::SourceFile)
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
    source::ScannedFolder
end
TemperatureProject(root::AbstractString) = TemperatureProject(ScannedFolder(root; name="files"))
API.sources(project::TemperatureProject) = [project.source]
API.eager(::TemperatureProject, ::API.AbstractDataItem) = true
API.project_name(::TemperatureProject) = "temperatures"
function API.read(::TemperatureProject, ::ScannedFolder, file::SourceFile)
    name, number = split(read(file.filepath, String))
    temperature = occursin('.', number) ? parse(Float64, number) : parse(Int, number)
    return FileReading(String(name), (value=[1.0],), Dict(:temperature => temperature))
end

# A source that fails: while it watches for changes, or already in its `label`, which stops the engine.
struct FailingSource <: API.AbstractDataSource
    call::Symbol
end
API.id(::FailingSource) = "device"
API.label(source::FailingSource) = source.call === :label ? error("the device has no name") : "Device"
API.watch_source(::FailingSource, on_change; cancel_token) = error("the device does not answer")

struct FailingProject <: API.AbstractProject
    source::FailingSource
end
API.sources(project::FailingProject) = [project.source]
API.project_name(::FailingProject) = "failures"

# The status that a client reads at the address `status`, once it tells of a failure.
function failed_status(project)
    ws = open_workspace(project; cache=false)
    revisions = Channel{Int}(Inf)
    subscription = subscribe(revision -> put!(revisions, revision), ws, "status")
    try
        while true
            take!(revisions)
            status = DataBrowserCore.Workspace.JSON.parse(read(ws, "status").text)
            status.level == "error" && return status
        end
    finally
        close(subscription)
        close_workspace!(ws)
    end
end

export API, FileProject, TemperatureProject, FailingProject, FailingSource, failed_status, items_of, reading_is, scan!

end

@testitem "file changes update the selected data" setup=[SourceUpdateTests] begin
    mktempdir() do root
        a, b = joinpath(root, "a.dat"), joinpath(root, "b.dat")
        write(a, "a 4")
        write(b, "b 9")
        project = FileProject(root)
        ws = open_workspace(project; cache=false)
        # Report the files as they are now, and wait until the workspace has done the work.
        changed() = (scan!(project.source); wait_workspace_idle!(ws; timeout=20))
        try
            wait_workspace_idle!(ws; timeout=20)
            @test [API.data(item).value for item in ws[["a", "b"]]] == [[2.0], [3.0]]
            tree = visualize!(ws, TreeView(; selection=API.Selection(["a", "b"])); id="tree")
            ## The selection is an item too, which no file gives.
            from_files() = setdiff(items_of(ws), [API.id(selection(tree))])

            write(b, "c 16")
            changed()
            @test from_files() == ["a", "c"]
            @test API.data(ws["c"]).value == [4.0]

            rm(b)
            changed()
            @test from_files() == ["a"]
            write(b, "b 25")
            changed()
            @test from_files() == ["a", "b"]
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
        project = FileProject(root)
        ws = open_workspace(project; cache=false)
        changed() = (scan!(project.source); wait_workspace_idle!(ws; timeout=20))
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
            changed()
            @test reading_is(ws, "sample", 3.0)
            @test isempty(workspace_status(ws).errors)

            write(path, "sample invalid")
            changed()
            @test items_of(ws) == ["files/sample.dat"] && !isempty(workspace_status(ws).errors)
            @test occursin("Failed to read files/sample.dat", last(only(workspace_status(ws).errors)))
            @test_throws ErrorException ws[["sample"]]

            write(path, "sample 16")
            changed()
            @test reading_is(ws, "sample", 4.0)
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
        project = FileProject(root)
        ws = open_workspace(project; cache=false)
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
            scan!(project.source)
            wait_workspace_idle!(ws; timeout=20)
            @test reading_is(ws, "sample", 4.0)
            @test isempty(workspace_status(ws).errors)
        finally
            close_workspace!(ws)
        end
    end
end

@testitem "items that give one metadata name with two types all show the error, until one type is gone" setup=[SourceUpdateTests] begin
    mktempdir() do root
        a, b, c = joinpath(root, "a.dat"), joinpath(root, "b.dat"), joinpath(root, "c.dat")
        write(a, "a 4")
        write(b, "b 5")
        write(c, "c 4.5")
        project = TemperatureProject(root)
        ws = open_workspace(project; cache=false)
        changed() = (scan!(project.source); wait_workspace_idle!(ws; timeout=20))
        try
            wait_workspace_idle!(ws; timeout=20)
            # Every file whose item has the name shows the error, whichever was read first.
            @test Set(first.(workspace_status(ws).errors)) == Set(["files/a.dat", "files/b.dat", "files/c.dat"])
            @test items_of(ws) == ["a", "b", "c"]
            rm(c)
            changed()
            @test items_of(ws) == ["a", "b"]
            @test isempty(workspace_status(ws).errors)
            @test DataBrowserCore.Workspace.metadata(ws, "a")[:temperature] === 4
            @test query(ws, "SELECT id FROM items WHERE temperature = 4").id == ["a"]
            # When the values of the type of the column go, the column takes the other type.
            write(c, "c 4.5")
            changed()
            @test length(workspace_status(ws).errors) == 3
            rm(a)
            rm(b)
            changed()
            @test items_of(ws) == ["c"] && isempty(workspace_status(ws).errors)
            @test query(ws, "SELECT id FROM items WHERE temperature = 4.5").id == ["c"]
        finally
            close_workspace!(ws)
        end
    end
end

@testitem "a client reads why a source, tags.txt or the engine failed" setup=[SourceUpdateTests] begin
    status = failed_status(FailingProject(FailingSource(:watch_source)))
    @test status.label == "Source Error"
    @test status.detail == "Device: the device does not answer"

    # The bookkeeper calls `label` itself, so its error stops the engine.
    status = failed_status(FailingProject(FailingSource(:label)))
    @test status.label == "Engine Error"
    @test startswith(status.detail, "The workspace stopped.")

    mktempdir() do root
        tags = joinpath(dirname(Base.active_project()), "tags.txt")
        write(tags, "not a section\n")
        try
            status = failed_status(FileProject(root))
            @test status.label == "Tags Error"
            @test occursin("tags.txt at line 1", status.detail)
        finally
            rm(tags)
        end
    end
end
