@testsetup module ValueTests

using Test
import DataBrowserAPI
using DataBrowserAPI: AbstractProject, AbstractDataSource, AbstractDataSourceItem, AbstractDataItem, FixedItems
using DataFrames: DataFrame
import DataBrowserCore.Workspace as W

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

export FixedItems, NAMES, VALUES, ValuesProject, W, value

end

@testitem "values: the data of an item is read through an input" setup=[ValueTests] begin
    workspace = W.open_workspace(ValuesProject(); cache=false)
    try
        W.wait_workspace_idle!(workspace; timeout=60)
        W.visualize!(workspace, W.SmartView(; items=FixedItems(NAMES)); id="data")
        address = "view/data/input/items"
        # A read never waits: it tells that the data is on its way, and the subscriber reads again
        # when the address gets a new revision.
        revisions = Channel{Int}(Inf)
        subscription = W.subscribe(revision -> put!(revisions, revision), workspace, address)
        function ready(path...; asked...)
            while true
                found = read(workspace, address; path, asked...)
                found.working || return found
                take!(revisions)
            end
        end
        @test read(workspace, address).kind == :items
        @test W.Tables.columntable(ready("frame", "data"; rows=1:2, columns=["current"]).table) == (; current=[1, 2])
        @test ready("note", "data"; range=1:6).text == "résum"
        @test ready("image", "data"; ranges=[1:2, 1:2]).values == VALUES["image"][1:2, 1:2]
        @test ready("model", "data").kind == :structure
        @test startswith(String(ready("model", "data"; mime="text/plain").bytes), "sin (generic function")
        @test ready("bytes", "data"; range=2:3).bytes == b"yt"
        # A read takes the time of the part that it returns.
        @test ready("huge", "data"; ranges=[1:3, 1:10^5:10^6]).values == value("huge")[1:3, 1:10^5:10^6]
        @test ready("trace", "data", "points"; ranges=[1:1]).values == [1.0 2.0]
        @test ready("settings", "metadata", "type").text == "Dict{String, Any}"
        # The data of the cube is the result of `process`.
        @test ready("cube", "data"; ranges=[1:1, 1:1, 1:2]).values == 2 .* VALUES["cube"][1:1, 1:1, 1:2]
        # An item that failed gives its error in place of its data, and shows as failed.
        @test occursin("broken on purpose", ready("broken", "data"; ranges=[1:2]).message)
        rows = read(workspace, address; columns=["id", "readiness"]).table
        @test rows.readiness[findfirst(==("broken"), rows.id)] == "FAILED"

        # A subscriber of the input wakes when the data of an item is there.
        W.visualize!(workspace, W.SmartView(; items=FixedItems(["settings"])); id="late")
        kinds = Channel{Symbol}(Inf)
        W.subscribe(workspace, "view/late/input/items") do _
            found = read(workspace, "view/late/input/items"; path=["settings", "data"])
            found.working || put!(kinds, found.kind)
        end
        @test take!(kinds) == :structure
    finally
        W.close_workspace!(workspace)
        rm(joinpath(dirname(Base.active_project()), "databrowser.toml"); force=true)
    end
end
