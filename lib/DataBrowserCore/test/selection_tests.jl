@testsetup module SelectionTests
using Test
import DataBrowserAPI
using DataBrowserAPI: AbstractProject, AbstractDataSource, AbstractDataSourceItem, AbstractDataItem
import DataBrowserCore as DBCore


struct ChipsProject <: AbstractProject
    folder::String
end
ChipsProject() = ChipsProject(mktempdir())
DataBrowserAPI.project_folder(project::ChipsProject) = project.folder
DataBrowserAPI.eager(::ChipsProject, ::DataBrowserAPI.AbstractDataItem) = true
DataBrowserAPI.project_name(::ChipsProject) = "chips"
DataBrowserAPI.sources(::ChipsProject) = [ChipsSource()]
struct ChipsSource <: AbstractDataSource end
struct ChipsFile <: AbstractDataSourceItem end
DataBrowserAPI.id(::ChipsSource) = "chips"
DataBrowserAPI.label(::ChipsSource) = "chips"
DataBrowserAPI.label(::ChipsFile) = "file"
DataBrowserAPI.watch_source(::ChipsSource, on_change; cancel_token) = on_change(DataBrowserAPI.SourceChanges([ChipsFile()]; complete=true))
DataBrowserAPI.id(::ChipsFile) = "file"
DataBrowserAPI.fingerprint(::ChipsFile) = 1

# `S` is `:read` for what `read` gives, and `:processed` for what `process` gives, so that `process`
# takes only what `read` gives.
struct Sweep{S} <: AbstractDataItem
    name::String
    data::Any
    meta::Dict
end
Sweep(name, data, meta) = Sweep{:read}(name, data, meta)
DataBrowserAPI.id(sweep::Sweep) = sweep.name
DataBrowserAPI.label(sweep::Sweep) = sweep.name
DataBrowserAPI.data(sweep::Sweep) = sweep.data
DataBrowserAPI.metadata(sweep::Sweep) = sweep.meta
DataBrowserAPI.reconstruct(::Type{T}, name::AbstractString, data, meta::Dict) where {T<:Sweep} = T(name, data, meta)
DataBrowserAPI.read(::ChipsProject, ::ChipsSource, ::ChipsFile) = Sweep("file", nothing, Dict())
# The file holds two sweeps.
DataBrowserAPI.process(::ChipsProject, ::Sweep{:read}) = [
    Sweep{:processed}("IV_A", (V=[0.0, 1.0],), Dict(:device => "D2", :gap => 5.0)),
    Sweep{:processed}("IV_B", (V=[0.0, 2.0],), Dict(:device => "D3")),
]

export ChipsProject, Sweep, DBCore, DataBrowserAPI
end

@testitem "workspace.items[ids] gives the items as the project made them" setup=[SelectionTests] begin
    workspace = DBCore.open_workspace(ChipsProject())
    try
        DBCore.wait_workspace_idle!(workspace; timeout=20)
        sweeps = workspace.items[["IV_A", "IV_B"]]
        @test sweeps isa Vector{Sweep{:processed}}
        @test DataBrowserAPI.id.(sweeps) == ["IV_A", "IV_B"]
        @test [DataBrowserAPI.data(x).V for x in sweeps] == [[0.0, 1.0], [0.0, 2.0]]
        @test isempty(workspace.items[String[]])
        @test_throws KeyError workspace.items[["IV_A", "IV_C"]]
    finally
        DBCore.close_workspace!(workspace)
    end
end

@testitem "query finds items by metadata and tags" setup=[SelectionTests] begin
    workspace = DBCore.open_workspace(ChipsProject())
    try
        DBCore.wait_workspace_idle!(workspace; timeout=20)
        found(sql) = DBCore.query(workspace, sql)
        @test found("SELECT id FROM items WHERE device = 'D2'").id == ["IV_A"]
        @test isequal(found("SELECT gap FROM items WHERE id LIKE 'IV%' ORDER BY id").gap, [5.0, missing])
        sweeps() = found("SELECT id FROM items WHERE id LIKE 'IV%' AND id NOT IN (SELECT id FROM tags WHERE tag = 'bad') ORDER BY id").id
        @test sweeps() == ["IV_A", "IV_B"]
        # A query shows the tags assigned just before it.
        workspace.tags["bad"] = DBCore.Tag("bad")
        workspace["tags/bad/items"] = ["IV_A"]
        @test sweeps() == ["IV_B"]
    finally
        DBCore.close_workspace!(workspace)
    end
end

@testitem "a computation reads items of the workspace" setup=[SelectionTests] begin
    workspace = DBCore.open_workspace(ChipsProject())
    try
        DBCore.wait_workspace_idle!(workspace; timeout=20)
        sweeps = workspace.items[["IV_A", "IV_B"]]
        top(xs; scale) = (top = scale * maximum(maximum(DataBrowserAPI.data(x).V) for x in xs), count = length(xs))
        @test DBCore.evaluate(workspace, DBCore.Computation(top, sweeps; scale=2)) == (top=4.0, count=2)
    finally
        DBCore.close_workspace!(workspace)
    end
end
