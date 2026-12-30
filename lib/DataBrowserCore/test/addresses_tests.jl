@testsetup module AddressTests

using Test, DataBrowserCore
import DataBrowserAPI as API

# A project with the items "a", "b" and "lab/run 1", each with its id as its data.
struct AddressProject <: API.AbstractProject
    folder::String
end
struct Names <: API.AbstractDataSource end
struct Name <: API.AbstractDataSourceItem
    name::String
end
struct Named <: API.AbstractDataItem
    name::String
end
API.project_folder(project::AddressProject) = project.folder
API.config(::AddressProject) = ProjectConfig(save=false)
API.sources(::AddressProject) = [Names()]
API.id(::Names) = "names"
API.id(x::Union{Name,Named}) = x.name
API.label(x::Union{Names,Name}) = API.id(x)
API.fingerprint(::Name) = 1
API.watch_source(::Names, on_change; cancel_token) = on_change(API.SourceChanges(Name.(["a", "b", "lab/run 1"]); complete=true))
API.read(::AddressProject, ::Names, file::Name) = Named(file.name)
API.data(x::Named) = x.name
API.metadata(x::Named) = Dict(:letters => length(x.name))

# Call `f` with a workspace of these items, whose folder has a module that is on.
function in_workspace(f)
    folder = mktempdir()
    write(joinpath(mkpath(joinpath(folder, "mods")), "quiet.jl"), "\"The quiet module. It does nothing.\"\nmodule Quiet end")
    workspace = wait_workspace_idle!(open_workspace(AddressProject(folder)); timeout=60)
    try
        f(workspace)
    finally
        close_workspace!(workspace)
    end
end

export API, in_workspace

end

@testitem "an address and the dictionaries give the same" setup=[AddressTests] begin
    using DataBrowserCore
    in_workspace() do workspace
        workspace["views/table"] = MetadataTable()
        workspace["files/notes/a.txt"] = "first"
        workspace["tags/good"] = Tag("good")
        @test workspace["views/table"] == workspace.views["table"]
        @test workspace["items/a"] == workspace.items["a"]
        @test workspace["files/notes/a.txt"] == workspace.files["notes/a.txt"] == "first"
        @test workspace["tags/good"] == workspace.tags["good"]
        # The id of an item can hold a `/`.
        @test workspace["items/lab%2Frun 1/data"] == API.data(workspace.items["lab/run 1"]) == "lab/run 1"
        @test workspace[item_address("lab/run 1") * "/metadata/letters"] == 9
    end
end

@testitem "an address gives the value assigned to it" setup=[AddressTests] begin
    using DataBrowserCore
    in_workspace() do workspace
        workspace.views["tree"] = TreeView()
        workspace.views["table"] = MetadataTable()
        workspace.tags["good"] = Tag("good")
        DataBrowserCore.describe_view!(workspace, :metadata, [:widths => Dict{String,Any}()])
        for (address, value) in ("views/table/state/label" => "Samples", "views/table/state/sort" => "label", "views/table/state/widths/label" => 80,
                "tags/good/items" => ["b"], "items/a/tags" => ["good"], "files/a.jl" => "1 + 1", "modules/quiet.jl" => false,
                "clients/<client name>/layout" => Dict("split" => "row"), "config/cache_memory_limit" => "2 GB")
            workspace[address] = value
            @test workspace[address] == value
        end
        workspace["views/table/input/items"] = "views/tree/output/selection"
        workspace["views/tree/state/selection"] = ["a", "lab/run 1"]
        @test API.members(workspace["views/tree/output/selection"]) == ["a", "lab/run 1"]
        @test API.id.(workspace["views/table/input/items"]) == ["a", "lab/run 1"]
        ## The workspace has the item "b", but the input doesn't.
        @test workspace["views/table/input/items/a/label"] == workspace["items/a/label"]
        @test_throws KeyError workspace["views/table/input/items/b/label"]
        # An assigned view replaces what the user changed.
        workspace.views["table"] = MetadataTable()
        workspace["views/table/state/selection"] = ["b"]
        @test workspace["views/table/state/label"] != "Samples" && workspace["views/table/state/sort"] == MetadataTable().sort
        @test API.members(workspace["views/table/output/selection"]) == ["b"]
    end
end

@testitem "haskey and delete! take an address or an id, and an unknown address throws" setup=[AddressTests] begin
    using DataBrowserCore
    in_workspace() do workspace
        workspace.views["table"] = MetadataTable()
        workspace.tags["good"] = Tag("good")
        workspace.items["part"] = view(workspace.items["a"], 1:1)
        for (entries, address, id) in ((workspace.views, "views/table", "table"), (workspace.tags, "tags/good", "good"), (workspace.items, "items/part", "part"))
            @test haskey(workspace, address) && haskey(entries, id) && id in keys(entries)
            delete!(workspace, address)
            @test !haskey(workspace, address) && !haskey(entries, id)
            @test_throws Exception workspace[address]
            @test_throws Exception entries[id]
        end
        @test haskey(workspace, "items/lab%2Frun 1/data") && haskey(workspace.items, "lab/run 1") && !haskey(workspace, "items/lab/run 1")
        for address in ("nothing", "items/z/data", "items/a/nothing", "views/table/state/label", "tags/bad/items")
            @test !haskey(workspace, address)
            @test_throws Exception workspace[address]
        end
        @test_throws Exception workspace["items/a/label"] = "A"
        @test_throws Exception workspace["nothing"] = 1
    end
end

@testitem "a client reads each setting and each module with its explanation" setup=[AddressTests] begin
    using DataBrowserCore
    in_workspace() do workspace
        # The code of this project gives `save=false`, and every other setting its default.
        workspace.config.cache_memory_limit = "2 GB"
        settings = read(workspace, "config").table
        row = only(findall(==("cache_memory_limit"), settings.name))
        @test (settings.value[row], settings.given[row]) == ("\"2 GB\"", "\"1 GB\"")
        row = only(findall(==("save"), settings.name))
        @test (settings.value[row], settings.given[row]) == ("false", "false")
        @test Symbol.(settings.name) == collect(propertynames(workspace.config))
        @test !any(isempty, settings.about)
        workspace.modules["quiet.jl"] = false
        modules = read(workspace, "modules").table
        row = only(findall(==("quiet.jl"), modules.name))
        @test (modules.on[row], modules.about[row]) == (false, "The quiet module. It does nothing.")
    end
end
