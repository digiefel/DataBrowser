@testsetup module MetadataTests

using Test
import DataBrowserAPI
using DataBrowserAPI: AbstractProject, AbstractDataSource, AbstractDataSourceItem, AbstractDataItem
import DataBrowserCore as DBCore

# A project with one source item for each entry of `files`, whose `read` gives one item for each
# metadata dictionary of the entry: the file "a" gives the items "a1", "a2" and so on.
struct Files <: AbstractDataSource
    files::Vector{Pair{String,Vector{Dict{Symbol,Any}}}}
end
struct File <: AbstractDataSourceItem
    name::String
    metadata::Vector{Dict{Symbol,Any}}
end
struct MetadataProject <: AbstractProject
    source::Files
    ## Whether `metadata` fills the dictionary `REFILLED` again for each item and returns it.
    refills::Bool
end
const REFILLED = Dict{Symbol,Any}()
MetadataProject(files...; refills=false) = MetadataProject(Files([name => metadata for (name, metadata) in files]), refills)
struct Sample <: AbstractDataItem
    name::String
    metadata::Dict{Symbol,Any}
    refills::Bool
end
DataBrowserAPI.project_name(::MetadataProject) = "metadata"
DataBrowserAPI.sources(project::MetadataProject) = [project.source]
DataBrowserAPI.id(::Files) = "files"
DataBrowserAPI.label(::Files) = "files"
DataBrowserAPI.watch_source(source::Files, on_change; cancel_token) =
    on_change(DataBrowserAPI.SourceChanges([File(name, metadata) for (name, metadata) in source.files]; complete=true))
DataBrowserAPI.id(file::File) = file.name
DataBrowserAPI.label(file::File) = file.name
DataBrowserAPI.fingerprint(::File) = 1
DataBrowserAPI.read(project::MetadataProject, ::Files, file::File) =
    [Sample("$(file.name)$n", metadata, project.refills) for (n, metadata) in enumerate(file.metadata)]
DataBrowserAPI.id(sample::Sample) = sample.name
DataBrowserAPI.label(sample::Sample) = sample.name
DataBrowserAPI.data(sample::Sample) = sample.name
DataBrowserAPI.metadata(sample::Sample) = sample.refills ? merge!(empty!(REFILLED), sample.metadata) : sample.metadata

# Call `f` with a workspace of `project` that has done its work, then with the same workspace opened
# again, which reads the metadata from catalog.duckdb.
function opened_twice(f, project)
    environment = Base.active_project()
    mktempdir() do folder
        Base.set_active_project(joinpath(folder, "Project.toml"))
        try
            for _ in 1:2
                workspace = DBCore.open_workspace(project)
                try
                    DBCore.wait_workspace_idle!(workspace; timeout=20)
                    f(workspace)
                finally
                    DBCore.close_workspace!(workspace)
                end
            end
        finally
            Base.set_active_project(environment)
        end
    end
end

export MetadataProject, DBCore, opened_twice

end

@testitem "lists, dictionaries and named tuples in the metadata come back as they were, also after reopening" setup=[MetadataTests] begin
    using Dates
    full = Dict{Symbol,Any}(:units => ["µm", "Ω cm"], :levels => [1.5, missing], :days => [Date(2025, 1, 2)],
        :steps => [[1, 2], Int[]], :gains => Dict("µ" => 2.5), :probe => (tip="W", angles=[45.0]))
    empty = Dict{Symbol,Any}(:units => String[], :levels => Union{Missing,Float64}[], :days => Date[],
        :steps => Vector{Int}[], :gains => Dict{String,Float64}(), :probe => (tip="", angles=Float64[]))
    # The first values that the workspace sees are the empty ones.
    opened_twice(MetadataProject("a" => [empty, full])) do workspace
        for (id, metadata) in ("a1" => empty, "a2" => full)
            found = DBCore.metadata(workspace, id)
            @test isequal(found, metadata)
            @test all(name -> typeof(found[name]) == typeof(metadata[name]), keys(metadata))
        end
        @test DBCore.query(workspace, "SELECT id FROM items WHERE list_contains(units, 'µm')").id == ["a2"]
        @test DBCore.query(workspace, "SELECT id FROM items WHERE len(units) = 0").id == ["a1"]
        @test DBCore.query(workspace, "SELECT id FROM items WHERE probe.tip = 'W' AND gains['µ'] = 2.5").id == ["a2"]
    end
end

@testitem "metadata that cannot be saved fails its own item only" setup=[MetadataTests] begin
    refused = Dict("constant" => π, "above" => typemax(UInt64), "big" => big(2)^80)
    files = [name => [Dict{Symbol,Any}(:value => value)] for (name, value) in refused]
    opened_twice(MetadataProject(files..., "good" => [Dict{Symbol,Any}(:n => big(3))])) do workspace
        @test length(DBCore.workspace_status(workspace).errors) == length(refused)
        @test DBCore.metadata(workspace, "good1") == Dict(:n => 3)
        @test DBCore.query(workspace, "SELECT id FROM items WHERE n = 3").id == ["good1"]
    end
end

@testitem "a project may fill one dictionary again for the metadata of each item" setup=[MetadataTests] begin
    metadata = [Dict{Symbol,Any}(:n => n, :values => [n]) for n in 1:4]
    opened_twice(MetadataProject("a" => metadata; refills=true)) do workspace
        @test [DBCore.metadata(workspace, "a$n") for n in 1:4] == metadata
        @test DBCore.query(workspace, "SELECT id FROM items WHERE n = 2").id == ["a2"]
    end
end
