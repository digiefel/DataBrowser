@testsetup module ValueTests

using Test
import DataBrowserAPI
using DataBrowserAPI: AbstractProject, AbstractDataSource, AbstractDataSourceItem, AbstractDataItem
using DataFrames: DataFrame
import DataBrowserCore as DBCore

# A type with no method of its own.
struct Trace
    name::String
    points::Matrix{Float64}
end

# The data of the items of the workspace, by the id of each item.
const VALUES = Dict{String,Any}(
    "frame" => DataFrame(; bias=range(-1, 1; length=1000), current=1:1000),
    "cube" => reshape(collect(1.0:24000), 40, 30, 20),
    "note" => "résumé " ^ 100,
    "trace" => Trace("gate sweep", [1.0 2.0; 3.0 4.0; 5.0 6.0]),
    "image" => UInt8[(x + y) % 256 for y in 1:48, x in 1:64],
    "settings" => Dict{String,Any}("gain" => 2.5, "channels" => ["a", "b"], "probe" => Dict("tip" => "W")),
    "model" => sin,
    "bytes" => Vector{UInt8}("bytes"),
    "broken" => nothing,
)
# The data of the item `huge` is an array that does not fit in memory whole. It is made at each
# call: the workspace hashes every element of a constant that the code of a project uses.
value(name) = name == "huge" ? reshape(1:10^12, 10^6, 10^6) : VALUES[name]
const NAMES = sort!([collect(keys(VALUES)); "huge"])

struct ValuesProject <: AbstractProject end
DataBrowserAPI.project_name(::ValuesProject) = "values"
DataBrowserAPI.sources(::ValuesProject) = [ValuesSource()]
struct ValuesSource <: AbstractDataSource end
struct ValueFile <: AbstractDataSourceItem
    name::String
end
DataBrowserAPI.id(::ValuesSource) = "values"
DataBrowserAPI.label(::ValuesSource) = "values"
DataBrowserAPI.watch_source(::ValuesSource, on_change; cancel_token) = on_change(DataBrowserAPI.SourceChanges([ValueFile(name) for name in NAMES]; complete=true))
DataBrowserAPI.id(file::ValueFile) = file.name
DataBrowserAPI.label(file::ValueFile) = file.name
DataBrowserAPI.fingerprint(::ValueFile) = 1

struct Holder <: AbstractDataItem
    name::String
end
DataBrowserAPI.id(sample::Holder) = sample.name
DataBrowserAPI.data(sample::Holder) = value(sample.name)
DataBrowserAPI.metadata(sample::Holder) = Dict(:type => string(typeof(value(sample.name))))
DataBrowserAPI.read(::ValuesProject, ::ValuesSource, file::ValueFile) = Holder(file.name)

# The result of `process` for the cube: its data is twice the data that was read.
struct Doubled <: AbstractDataItem
    name::String
end
DataBrowserAPI.id(doubled::Doubled) = doubled.name
DataBrowserAPI.data(doubled::Doubled) = 2 .* VALUES[doubled.name]
# The `process` of the item `broken` fails.
function DataBrowserAPI.process(::ValuesProject, sample::Holder)
    sample.name == "broken" && error("broken on purpose")
    return sample.name == "cube" ? Doubled(sample.name) : sample
end

DataBrowserAPI.config(::ValuesProject) = DataBrowserAPI.ProjectConfig(save=false)

export DataBrowserAPI, NAMES, VALUES, ValuesProject, DBCore, value

end

@testitem "values: the data of an item, and a SmartView that shows it" setup=[ValueTests] begin
    workspace = DBCore.open_workspace(ValuesProject())
    try
        DBCore.wait_workspace_idle!(workspace; timeout=60)
        # A read never waits: it tells that the data is on its way, and the subscriber reads again.
        function ready(address; asked...)
            found = Ref{Any}()
            @test timedwait(() -> !(found[] = read(workspace, address; asked...)).working, 30) === :ok
            return found[]
        end
        @test DBCore.Tables.columntable(ready("items/frame/data"; rows=1:2, columns=["current"]).table) == (; current=[1, 2])
        @test ready("items/frame/data/current"; ranges=[2:3]).values == [2, 3]
        @test ready("items/note/data"; range=1:6).text == "résum"
        @test ready("items/image/data"; ranges=[1:2, 1:2]).values == VALUES["image"][1:2, 1:2]
        @test ready("items/model/data").kind == :structure
        @test startswith(String(ready("items/model/data"; mime="text/plain").bytes), "sin (generic function")
        @test ready("items/bytes/data"; range=2:3).bytes == b"yt"
        # A read takes the time of the part that it returns.
        @test ready("items/huge/data"; ranges=[1:3, 1:10^5:10^6]).values == value("huge")[1:3, 1:10^5:10^6]
        @test ready("items/trace/data/points"; ranges=[1:1]).values == [1.0 2.0]
        @test ready("items/settings/data/probe/tip").text == "W"
        @test ready("items/settings/metadata/type").text == "Dict{String, Any}"
        # The data of the cube is the result of `process`.
        @test ready("items/cube/data"; ranges=[1:1, 1:1, 1:2]).values == 2 .* VALUES["cube"][1:1, 1:1, 1:2]
        # An item that failed gives its error in place of its data, also in a piece of it.
        @test occursin("broken on purpose", ready("items/broken/data"; ranges=[1:2]).message)
        @test occursin("broken on purpose", ready("items/broken/data/x").message)

        # The SmartView lists its items, and gives the data of each through the data view that fits it.
        workspace.views["data"] = DBCore.SmartView()
        workspace["views/data/input/items"] = DBCore.item_address.(NAMES)
        address = "views/data/input/items"
        @test read(workspace, address).kind == :items
        rows = read(workspace, address; columns=["id", "readiness"]).table
        @test rows.readiness[findfirst(==("broken"), rows.id)] == "FAILED"
        listed = read(workspace, "views/data/output").output
        @test listed.total == length(NAMES) && [entry.id for entry in listed.items] == NAMES
        # A read of no part gives how the value is shown, whatever its size.
        shown(name) = ready("views/data/output/$name"; rows=1:0, ranges=[1:0], range=1:0, fields=1:0).shown
        views = Dict(name => last(split(shown(name).view, '.')) for name in NAMES if name != "broken")
        @test views == Dict("frame" => "TableView", "cube" => "TableView", "huge" => "TableView", "image" => "TableView",
            "note" => "TextView", "bytes" => "TextView", "model" => "TextView", "trace" => "StructureView", "settings" => "StructureView")
        @test shown("note").type == "String"
        @test "DataBrowserCore.ImageView" in shown("image").views
        @test ready("views/data/output/frame"; rows=1:1, columns=["current"]).table.current == [1]
        @test ready("views/data/output/model"; range=1:3).text == "sin"
        @test occursin("broken on purpose", ready("views/data/output/broken").message)
        # A field of a structure shows through the data view that fits its value.
        @test ready("views/data/output/trace/points"; ranges=[1:0]).shown.view == "DataBrowserCore.TableView"
        @test ready("views/data/output/trace/points"; ranges=[1:1]).values == [1.0 2.0]
        # The user chooses another data view for a type.
        workspace["views/data/state/views/Matrix{UInt8}"] = Dict("type" => "DataBrowserCore.ImageView")
        @test shown("image").view == "DataBrowserCore.ImageView"
        @test ready("views/data/state/views/Matrix{UInt8}").kind == :structure
        # A cast of a structure to a table, by the data view.
        workspace["views/data/state/views"] = Dict{String,DataBrowserAPI.AbstractDataView}("Dict{String, Any}" => DBCore.TableView())
        @test sort(ready("views/data/output/settings"; columns=["name"]).table.name) == ["channels", "gain", "probe"]
        @test shown("image").view == "DataBrowserCore.TableView"
        # A write of `nothing` to the entry of a type takes the choice back.
        workspace["views/data/state/views/Dict{String, Any}"] = nothing
        @test shown("settings").view == "DataBrowserCore.StructureView"

        # Every data view follows its items, and shows each through itself.
        workspace.views["table"] = DBCore.TableView()
        workspace["views/table/input/items"] = ["items/frame", "items/settings"]
        @test ready("views/table/output").output.total == 2
        @test ready("views/table/output/settings"; rows=1:0).shown.view == "DataBrowserCore.TableView"
        @test isempty(ready("views/table/output/settings"; rows=1:0).shown.views)

        # A subscriber of the entry of an item wakes when its data is there, and not at a change of another item.
        workspace.views["late"] = DBCore.SmartView()
        workspace["views/late/input/items"] = ["items/settings", "items/note"]
        # The item is loaded already, as in a window that shows it.
        DBCore.subscribe(_ -> nothing, workspace, "items/settings/data")
        ready("items/settings/data")
        kinds = Channel{Symbol}(Inf)
        DBCore.subscribe(workspace, "views/late/output/settings") do _
            found = read(workspace, "views/late/output/settings")
            found.working || put!(kinds, found.kind)
        end
        @test take!(kinds) == :structure
        @test timedwait(() -> !read(workspace, "views/late/output/note").working, 30) === :ok
        sleep(0.5)
        @test !isready(kinds)
    finally
        DBCore.close_workspace!(workspace)
    end
end
