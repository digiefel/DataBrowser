using Test
import DataBrowserAPI
using DataBrowserAPI: AbstractProject, AbstractDataSource, AbstractDataSourceItem, AbstractDataItem, FixedItems
using DataFrames: DataFrame
import DataBrowserCore.Workspace as W

# A type with no method of its own, and a type that reads as a table.
struct Trace
    name::String
    points::Matrix{Float64}
end
struct Spectrum
    wavelength::Vector{Float64}
    counts::Vector{Float64}
end
W.StructUtils.lower(spectrum::Spectrum) = (; spectrum.wavelength, spectrum.counts)

# The data of the items of the workspace, by the id of each item.
const VALUES = Dict{String,Any}(
    "frame" => DataFrame(; bias=range(-1, 1; length=1000), current=1:1000),
    "cube" => reshape(collect(1.0:24000), 40, 30, 20),
    "note" => "résumé " ^ 100,
    "trace" => Trace("gate sweep", [1.0 2.0; 3.0 4.0; 5.0 6.0]),
    "image" => UInt8[(x + y) % 256 for y in 1:48, x in 1:64],
    "settings" => Dict{String,Any}("gain" => 2.5, "channels" => ["a", "b"], "probe" => Dict("tip" => "W")),
    "model" => sin,
)

struct ValuesProject <: AbstractProject end
DataBrowserAPI.project_name(::ValuesProject) = "values"
struct ValuesSource <: AbstractDataSource end
struct ValueFile <: AbstractDataSourceItem
    name::String
end
DataBrowserAPI.id(::ValuesSource) = "values"
DataBrowserAPI.label(::ValuesSource) = "values"
DataBrowserAPI.items(::ValuesSource; kwargs...) = [ValueFile(name) for name in sort!(collect(keys(VALUES)))]
DataBrowserAPI.id(file::ValueFile) = file.name
DataBrowserAPI.label(file::ValueFile) = file.name
DataBrowserAPI.fingerprint(::ValueFile) = 1

struct Holder <: AbstractDataItem
    name::String
end
DataBrowserAPI.id(sample::Holder) = sample.name
DataBrowserAPI.data(sample::Holder) = VALUES[sample.name]
DataBrowserAPI.metadata(sample::Holder) = Dict(:type => string(typeof(VALUES[sample.name])))
DataBrowserAPI.read(::ValuesProject, ::ValuesSource, file::ValueFile) = Holder(file.name)

# The result of `process` for the cube: its data is twice the data that was read.
struct Doubled <: AbstractDataItem
    name::String
end
DataBrowserAPI.id(doubled::Doubled) = doubled.name
DataBrowserAPI.data(doubled::Doubled) = 2 .* VALUES[doubled.name]
DataBrowserAPI.process(::ValuesProject, sample::Holder) = sample.name == "cube" ? Doubled(sample.name) : sample

@testset "values: a scan reads a part of a value of any type" begin
    frame = W.scan(VALUES["frame"]; rows=11:13, columns=["current"])
    @test (frame.kind, frame.table, frame.total, frame.columns) == (:table, (; current=[11, 12, 13]), 1000, ["bias", "current"])

    cube = W.scan(VALUES["cube"]; ranges=[1:2, 1:10:30, 20:20])
    @test (cube.kind, cube.size, size(cube.values)) == (:array, (40, 30, 20), (2, 3, 1))
    @test cube.values[2, 2, 1] == VALUES["cube"][2, 11, 20]

    # The range of a text is in bytes, and the reply holds whole characters.
    note = W.scan(VALUES["note"]; range=1:3)
    @test (note.kind, note.text, note.range, note.total) == (:text, "ré", 1:3, 900)

    trace = W.scan(VALUES["trace"])
    @test trace.kind == :structure
    @test trace.fields == [(name="name", kind=:text, summary="10-codeunit String", value="gate sweep"),
        (name="points", kind=:array, summary="3×2 Matrix{Float64}", value=nothing)]
    @test W.scan(VALUES["trace"]; path=["points"], ranges=[2:3]).values == [3.0 4.0; 5.0 6.0]

    @test W.scan(VALUES["image"]; ranges=[1:4:48, 1:4:64]).values == VALUES["image"][1:4:48, 1:4:64]
    @test W.scan(Vector{UInt8}("bytes"); range=2:3).bytes == b"yt"

    settings = W.scan(VALUES["settings"])
    @test sort([(field.name, field.kind) for field in settings.fields]) == [("channels", :array), ("gain", :scalar), ("probe", :structure)]
    @test W.scan(VALUES["settings"]; path=["probe", "tip"]).text == "W"

    # A function has no method of its own: it shows through `text/plain`, and has no fields.
    model = W.scan(VALUES["model"])
    @test (model.kind, model.fields, model.representations) == (:structure, [], ["text/plain"])
    @test startswith(String(W.scan(VALUES["model"]; mime="text/plain").bytes), "sin (generic function")
    @test "text/html" in frame.representations

    # A method of `StructUtils.lower` makes a spectrum read as a table.
    @test W.scan(Spectrum([400.0, 500.0], [3.0, 7.0]); rows=2:2).table == (wavelength=[500.0], counts=[7.0])

    # A part takes the time of what it returns: these values do not fit in memory whole.
    huge = reshape(1:10^12, 10^6, 10^6)
    @test W.scan(huge; ranges=[1:3, 1:10^5:10^6]).values == huge[1:3, 1:10^5:10^6]
    @test W.scan((; n=1:10^12, square=(x^2 for x in 1:0)); path=["n"], ranges=[10^11:10^11+1]).values == [10^11, 10^11 + 1]
    @test W.scan((; a=1:10^12, b=1:10^12); rows=5:6).table == (a=5:6, b=5:6)
end

@testset "values: the data of an item is read through an input" begin
    workspace = W.open_workspace(ValuesProject(), ValuesSource(); cache=false)
    try
        W.visualize!(workspace, W.ValueView(; items=FixedItems(collect(keys(VALUES)))); id="value")
        address = "view/value/input/items"
        # A scan never waits: it tells that the data is on its way, and the subscriber scans again.
        function ready(path...; asked...)
            found = Ref{Any}()
            @test timedwait(() -> !(found[] = W.scan(workspace, address; path, asked...)).working, 30) === :ok
            return found[]
        end
        @test W.scan(workspace, address).kind == :items
        @test ready("frame", "data"; rows=1:2, columns=["current"]).table == (; current=[1, 2])
        @test ready("note", "data"; range=1:6).text == "résum"
        @test ready("image", "data"; ranges=[1:2, 1:2]).values == VALUES["image"][1:2, 1:2]
        @test ready("model", "data").kind == :structure
        @test ready("trace", "data", "points"; ranges=[1:1]).values == [1.0 2.0]
        @test ready("settings", "metadata", "type").text == "Dict{String, Any}"
        # The data of the cube is the result of `process`.
        @test ready("cube", "data"; ranges=[1:1, 1:1, 1:2]).values == 2 .* VALUES["cube"][1:1, 1:1, 1:2]

        # A subscriber of the input wakes when the data of an item is there.
        W.visualize!(workspace, W.ValueView(; items=FixedItems(["settings"])); id="late")
        kinds = Channel{Symbol}(Inf)
        W.subscribe(workspace, "view/late/input/items") do _
            found = W.scan(workspace, "view/late/input/items"; path=["settings", "data"])
            found.working || put!(kinds, found.kind)
        end
        @test take!(kinds) == :structure
    finally
        W.close_workspace!(workspace)
        rm(joinpath(dirname(Base.active_project()), "databrowser.toml"); force=true)
    end
end
