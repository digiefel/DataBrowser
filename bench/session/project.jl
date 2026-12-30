# The generated project of the session benchmark: a lab that measures devices. Its source gives
# one source item for each measurement, as a database of an instrument would, and no file of it is
# on disk. The registrations are the ones of an ordinary project of DataBrowserRecipes: what
# `read` gives goes to the cache of the workspace, and with `store=true`, what `process` gives goes to the
# `DuckDBStore`.
#
# `host.jl` includes this file, and reads from it `project`, `source` and `change!`.
using DataBrowserAPI: DataBrowserAPI, AbstractDataSource, AbstractDataSourceItem, SourceChanges
using DataBrowserCore: is_cancellation_requested
using DataFrames: DataFrame
using Dates, Random
import WgpuMakie.Makie

# The catalog, the values and the views of the workspace go to the folder of the benchmark.
Base.set_active_project(joinpath(ENV["SESSION_FOLDER"], "Project.toml"))

const DEVICES_PER_SITE, SITES_PER_CHIP, RUNS_PER_DEVICE = 10, 10, 20
const ROWS = 200

"""One measurement of a device. `version` grows each time the instrument measures it again."""
struct Measurement <: AbstractDataSourceItem
    number::Int
    version::Int
end
DataBrowserAPI.id(x::Measurement) = "lab/run$(lpad(x.number, 8, '0'))"
DataBrowserAPI.label(x::Measurement) = "run$(lpad(x.number, 8, '0'))"
DataBrowserAPI.fingerprint(x::Measurement) = x.version
DataBrowserAPI.metadata(x::Measurement) = Dict{Symbol,Any}(:run => x.number)

"""A source of `count` measurements, which reports the batches that `changes` holds as they come."""
struct Lab <: AbstractDataSource
    count::Int
    versions::Dict{Int,Int}
    changes::Channel{Vector{Measurement}}
end
Lab(count) = Lab(count, Dict{Int,Int}(), Channel{Vector{Measurement}}(Inf))
DataBrowserAPI.id(::Lab) = "lab"
DataBrowserAPI.label(::Lab) = "lab"
function DataBrowserAPI.watch_source(lab::Lab, on_change; cancel_token)
    on_change(SourceChanges([Measurement(n, get(lab.versions, n, 1)) for n in 1:lab.count]; complete=true))
    ## A change is reported at once; the channel closes soon after the workspace does.
    @async (while !is_cancellation_requested(cancel_token); sleep(0.2); end; close(lab.changes))
    foreach(batch -> on_change(SourceChanges(batch)), lab.changes)
end
Base.read(lab::Lab, ids::Vector{String}) =
    Union{Nothing,Measurement}[(n = parse(Int, x[8:end]); Measurement(n, get(lab.versions, n, 1))) for x in ids if startswith(x, "lab/run")]

# The measurements `numbers` are new, or measured again.
function change!(lab::Lab, numbers)
    batch = map(numbers) do n
        lab.versions[n] = get(lab.versions, n, n <= lab.count ? 1 : 0) + 1
        Measurement(n, lab.versions[n])
    end
    put!(lab.changes, batch)
end

function measure(x::Measurement)
    rng = Xoshiro(x.number + 1_000_000_007 * x.version)
    n = x.number - 1
    device, site = n ÷ RUNS_PER_DEVICE, n ÷ (RUNS_PER_DEVICE * DEVICES_PER_SITE)
    voltage = collect(range(-3, 3; length=ROWS))
    current = @. 1e-6 * tanh(voltage - 0.3) + 1e-8 * randn((rng,))
    metadata = Dict{Symbol,Any}(
        :chip => "C$(lpad(site ÷ SITES_PER_CHIP, 4, '0'))", :site => "S$(site % SITES_PER_CHIP)",
        :device => "D$(device % DEVICES_PER_SITE)", :cycle => 10^(n % 6), :version => x.version,
        :temperature => 300 + 5randn(rng), :frequency => rand(rng, (1e3, 1e4, 1e5)),
        :operator => rand(rng, ("ada", "bo", "cy")), :time => DateTime(2026) + Minute(n))
    return (data=DataFrame(; voltage, current), metadata)
end

source = Lab(parse(Int, ENV["SESSION_ITEMS"]))
project = define_project("Session"; sources=[source])
# `smooth` is in a file of its own, which the benchmark edits while the workspace is open.
includet(joinpath(ENV["SESSION_FOLDER"], "smooth.jl"))
register_item!(project, :iv;
    read=measure,
    process=(data, metadata) -> DataFrame(; data.voltage, data.current, smooth=smooth(data.current)),
    analyze=(data, metadata) -> (; peak=maximum(data.smooth), offset=data.smooth[end÷2]),
    label=(data, metadata) -> "$(metadata[:chip]) $(metadata[:site]) $(metadata[:device]) run $(metadata[:run])",
    collection=(data, metadata) -> (; chip=metadata[:chip], site=metadata[:site], device=metadata[:device]),
    store=true,
)
register_plot!(project, :iv; label="IV",
    setup=(data, metadata) -> Makie.Figure(; size=(600, 400)),
    draw=function (data, metadata, figure)
        axis = Makie.Axis(figure[1, 1]; xlabel="Voltage (V)", ylabel="Current (A)")
        for table in data
            Makie.lines!(axis, table.voltage, table.current)
            Makie.lines!(axis, table.voltage, table.smooth)
        end
    end,
)
