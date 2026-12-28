@testsetup module WorkspaceTests

using DataBrowserAPI: AbstractProject, AbstractDataSource, AbstractDataSourceItem, AbstractDataItem, id, data, metadata
using Test, DataBrowserAPI, DataBrowserCore
using DataBrowserCache: DuckDBStore, MemoryCache
import DataBrowserCore as DBCore
import Tables

mutable struct EngineProject <: AbstractProject
    name::String
    reads::Int
    # The file that keeps processed items across openings, or `nothing` to keep them in memory.
    values::Union{Nothing,String}
    source::AbstractDataSource
    save::Bool
end
EngineProject(name, reads, values, source; save=true) = EngineProject(name, reads, values, source, save)
EngineProject(name, reads, values=nothing) = EngineProject(name, reads, values, EngineSource("engine", 1, false))
DataBrowserAPI.project_name(p::EngineProject) = p.name
DataBrowserAPI.sources(p::EngineProject) = [p.source]
struct EngineSource <: AbstractDataSource
    name::String
    version::Int
    fail::Bool
end
struct EngineSourceItem <: AbstractDataSourceItem
    version::Int
    fail::Bool
end
# `S` is `:read` for what `read` gives, and `:processed` for what `process` gives, so that `process`
# takes only what `read` gives.
struct EngineItem{S} <: AbstractDataItem
    key::String
    data::Any
    meta::Dict
end
EngineItem(key, data, meta) = EngineItem{:read}(key, data, meta)
DataBrowserAPI.id(s::EngineSource) = s.name
DataBrowserAPI.label(s::EngineSource) = s.name
DataBrowserAPI.watch_source(s::EngineSource, on_change; cancel_token) = on_change(DataBrowserAPI.SourceChanges(s.version == 0 ? EngineSourceItem[] : [EngineSourceItem(s.version, s.fail)]; complete=true))
DataBrowserAPI.id(::EngineSourceItem) = "source"
Base.read(s::EngineSource, ids::Vector{String}) = [x == "source" && s.version != 0 ? EngineSourceItem(s.version, s.fail) : nothing for x in ids]
DataBrowserAPI.label(::EngineSourceItem) = "source"
DataBrowserAPI.fingerprint(s::EngineSourceItem) = (s.version, s.fail)
DataBrowserAPI.id(i::EngineItem) = i.key
DataBrowserAPI.data(i::EngineItem) = i.data
DataBrowserAPI.metadata(i::EngineItem) = i.meta
DataBrowserAPI.reconstruct(::Type{T}, key::AbstractString, data, meta::Dict) where {T<:EngineItem} = T(key, data, meta)
DataBrowserAPI.storage(p::EngineProject, ::Type{<:EngineItem}, _) =
    p.values === nothing ? MemoryCache() : DuckDBStore(p.values)
function DataBrowserAPI.read(p::EngineProject, ::EngineSource, s::EngineSourceItem)
    p.reads += 1
    s.fail && error("fixture read failed")
    return EngineItem("source", (x=[s.version],), Dict(:input => s.version))
end
# The source item holds one item for each number up to its version.
DataBrowserAPI.process(::EngineProject, i::EngineItem{:read}) =
    [EngineItem{:processed}(string(n), (x=i.data.x .* 2,), merge(i.meta, Dict(:total => sum(i.data.x .* 2)))) for n in 1:only(i.data.x)]
DataBrowserAPI.eager(::EngineProject, ::EngineItem) = true

struct TypedProject <: AbstractProject
    version::Int
end
TypedProject() = TypedProject(1)
DataBrowserAPI.sources(p::TypedProject) = [EngineSource("engine", p.version, false)]
DataBrowserAPI.project_name(::TypedProject) = "typed"
DataBrowserAPI.read(::TypedProject, ::EngineSource, s::EngineSourceItem) =
    EngineItem("only", (x=[s.version],), Dict(:input => s.version))
DataBrowserAPI.process(::TypedProject, i::EngineItem{:read}) = EngineItem{:processed}(i.key, i.data, merge(i.meta, Dict(:total => sum(i.data.x))))
DataBrowserAPI.label(::TypedProject, i::EngineItem) =
    "$(id(i)) · total $(get(metadata(i), :total, "?"))"
DataBrowserAPI.eager(::TypedProject, ::EngineItem) = true

struct ObservedProject <: AbstractProject
    on_process::Function
    eager::Bool
end
DataBrowserAPI.project_name(::ObservedProject) = "observed"
DataBrowserAPI.sources(::ObservedProject) = [EngineSource("engine", 1, false)]
DataBrowserAPI.eager(project::ObservedProject, ::EngineItem) = project.eager
DataBrowserAPI.read(::ObservedProject, source::EngineSource, item::EngineSourceItem) =
    DataBrowserAPI.read(TypedProject(), source, item)
function DataBrowserAPI.process(project::ObservedProject, item::EngineItem{:read})
    project.on_process()
    return item
end

# Each project keeps its tags in `tags.txt`, in a new temporary folder of its own.
struct TagProject <: AbstractProject
    folder::String
end
TagProject() = TagProject(mktempdir())
DataBrowserAPI.project_folder(project::TagProject) = project.folder
DataBrowserAPI.project_name(::TagProject) = "tag"
DataBrowserAPI.sources(::TagProject) = [EngineSource("engine", 1, false)]
DataBrowserAPI.process(::TagProject, i::EngineItem{:read}) = [EngineItem{:processed}(key, i.data, Dict()) for key in ("a", "b")]
DataBrowserAPI.eager(::TagProject, ::EngineItem) = true

DataBrowserAPI.read(::TagProject, ::EngineSource, s::EngineSourceItem) = EngineItem("source", (x=[s.version],), Dict())

struct GatedProject <: AbstractProject
    gate::Base.Event
    source::AbstractDataSource
end
DataBrowserAPI.project_name(::GatedProject) = "gated"
DataBrowserAPI.sources(p::GatedProject) = [p.source]
# A source whose `listed` is notified once the workspace has taken its list.
struct GatedSource <: AbstractDataSource
    listed::Base.Event
end
GatedSource() = GatedSource(Base.Event())
struct GatedSourceItem <: AbstractDataSourceItem
    name::String
end
DataBrowserAPI.id(::GatedSource) = "gated"
DataBrowserAPI.label(::GatedSource) = "gated"
DataBrowserAPI.watch_source(source::GatedSource, on_change; cancel_token) =
    (on_change(DataBrowserAPI.SourceChanges(GatedSourceItem.(["folder/a", "folder/b"]); complete=true)); notify(source.listed))
DataBrowserAPI.id(s::GatedSourceItem) = s.name
Base.read(::GatedSource, ids::Vector{String}) = GatedSourceItem.(ids)
DataBrowserAPI.label(s::GatedSourceItem) = s.name
DataBrowserAPI.fingerprint(::GatedSourceItem) = 1
function DataBrowserAPI.read(p::GatedProject, ::GatedSource, s::GatedSourceItem)
    wait(p.gate)
    return EngineItem(s.name * "/1", (x=[1],), Dict())
end

# The ids of the items of `ws`, besides the group of its whole source.
items_of(ws) = setdiff(sort!(DBCore.items(ws)), [id(opened.source) for opened in ws.sources])
# The ids of the items whose metadata satisfies the SQL condition `condition`.
found(ws, condition) = DBCore.query(ws, "SELECT id FROM items WHERE $condition").id

function settled(ws)
    DBCore.wait_workspace_idle!(ws; timeout=20)
    @test !DBCore.workspace_status(ws).busy
end

# After a test defines or deletes a method: check the code at once, as the task that watches the
# code does twice a second, then wait until the work that the change caused is done.
function check_code(ws)
    Base.invokelatest(DBCore.check_code!, ws)
    settled(ws)
end

# Its item has the metadata `:input`, of the type of `input`. Its `process` also gives an item whose
# `:input` is an `Int`.
struct RetypedProject <: AbstractProject
    input::Any
end
DataBrowserAPI.project_name(::RetypedProject) = "retyped"
DataBrowserAPI.sources(::RetypedProject) = [EngineSource("engine", 1, false)]
DataBrowserAPI.read(p::RetypedProject, ::EngineSource, ::EngineSourceItem) =
    EngineItem("source", (x=[1],), Dict(:input => p.input))
DataBrowserAPI.process(::RetypedProject, i::EngineItem{:read}) = [i, EngineItem{:processed}("other", i.data, Dict(:input => 1))]
DataBrowserAPI.eager(::RetypedProject, ::EngineItem) = true

const LOST_COUNT = Ref(1)
lost_count() = LOST_COUNT[]
struct LostProject <: AbstractProject end
DataBrowserAPI.project_name(::LostProject) = "lost"
DataBrowserAPI.sources(::LostProject) = [EngineSource("engine", 1, false)]
DataBrowserAPI.read(::LostProject, ::EngineSource, ::EngineSourceItem) = EngineItem("source", (x=[lost_count()],), Dict())
DataBrowserAPI.storage(::LostProject, ::Type{<:EngineItem}, folder) = DuckDBStore(joinpath(folder, "values.duckdb"))
DataBrowserAPI.process(::LostProject, i::EngineItem{:read}) =
    [EngineItem{:processed}(string(n), (x=[n],), Dict(:n => n)) for n in 1:only(i.data.x)]
DataBrowserAPI.eager(::LostProject, ::EngineItem) = true

struct HeldRowsProject <: AbstractProject end
DataBrowserAPI.project_name(::HeldRowsProject) = "held rows"
DataBrowserAPI.sources(::HeldRowsProject) = [EngineSource("engine", 1, false)]
DataBrowserAPI.read(::HeldRowsProject, ::EngineSource, ::EngineSourceItem) =
    [EngineItem(string(n), (x=[n],), Dict()) for n in 1:300]
## Each `process` takes a few milliseconds, so that the work lasts several publishes.
DataBrowserAPI.process(::HeldRowsProject, i::EngineItem{:read}) =
    (sleep(0.005); EngineItem{:processed}(i.key, i.data, Dict(:n => only(i.data.x))))
DataBrowserAPI.eager(::HeldRowsProject, ::EngineItem) = true

struct FallbackProject <: AbstractProject end
DataBrowserAPI.project_name(::FallbackProject) = "fallback"
DataBrowserAPI.sources(::FallbackProject) = [EngineSource("engine", 1, false)]
DataBrowserAPI.read(::FallbackProject, source::EngineSource, item::EngineSourceItem) =
    DataBrowserAPI.read(TypedProject(), source, item)
DataBrowserAPI.label(::FallbackProject, i::EngineItem) = "$(id(i)) · total $(get(metadata(i), :total, "?"))"
DataBrowserAPI.eager(::FallbackProject, ::EngineItem) = true

struct LateProject <: AbstractProject end
DataBrowserAPI.project_name(::LateProject) = "late"
DataBrowserAPI.sources(::LateProject) = [EngineSource("engine", 1, false)]
DataBrowserAPI.read(::LateProject, source::EngineSource, item::EngineSourceItem) =
    DataBrowserAPI.read(TypedProject(), source, item)

# An item whose `isequal` compares only its data, as a project may define it.
struct DataOnlyItem <: AbstractDataItem
    key::String
    data::Any
    meta::Dict
end
DataBrowserAPI.id(i::DataOnlyItem) = i.key
DataBrowserAPI.data(i::DataOnlyItem) = i.data
DataBrowserAPI.metadata(i::DataOnlyItem) = i.meta
DataBrowserAPI.reconstruct(::Type{DataOnlyItem}, key::AbstractString, data, meta::Dict) = DataOnlyItem(key, data, meta)
Base.isequal(a::DataOnlyItem, b::DataOnlyItem) = a.key == b.key && isequal(a.data, b.data)
Base.hash(i::DataOnlyItem, h::UInt) = hash(i.data, hash(i.key, h))
struct DataOnlyProject <: AbstractProject end
DataBrowserAPI.project_name(::DataOnlyProject) = "data only"
DataBrowserAPI.sources(::DataOnlyProject) = [EngineSource("engine", 1, false)]
DataBrowserAPI.eager(::DataOnlyProject, ::AbstractDataItem) = true
DataBrowserAPI.storage(::DataOnlyProject, ::Type{DataOnlyItem}, _) = MemoryCache()
DataBrowserAPI.read(::DataOnlyProject, source::EngineSource, item::EngineSourceItem) =
    DataBrowserAPI.read(TypedProject(), source, item)

struct HelperProject <: AbstractProject end
DataBrowserAPI.project_name(::HelperProject) = "helper"
DataBrowserAPI.sources(::HelperProject) = [EngineSource("engine", 1, false)]
DataBrowserAPI.read(::HelperProject, source::EngineSource, item::EngineSourceItem) =
    DataBrowserAPI.read(TypedProject(), source, item)
helper_scale() = 2
const HELPER_CALLS = Threads.Atomic{Int}(0)
DataBrowserAPI.process(::HelperProject, i::EngineItem{:read}) = EngineItem{:processed}(id(i),
    (x=i.data.x .* helper_scale(),), metadata(i))

keyword_helper(x; k=1) = x * k
keyword_caller(x) = keyword_helper(x; k=2)

compiled_helper(x) = x + 1

mutable struct PlainSettings
    gain::Float64
    names::Vector{String}
    limits::Tuple{Vararg{Float64}}
end

in_table(x) = x + 1
const FUNCTIONS = Dict{Symbol,Any}(:shift => in_table)
calls_table(x) = FUNCTIONS[:shift](x)
calls_table_twice(x) = FUNCTIONS[:shift](FUNCTIONS[:shift](x))

import DataBrowserCore.CodeRevisions: EXTENSIONS
reads_cache() = EXTENSIONS[]

# Prints the revision of `double`, then after a change of the code that `double` cannot reach, then
# after a change of the code that it can reach.
const VOLT_SESSION = raw"""
using DataBrowserCore
struct Volt; v::Float64; end
struct Amp; a::Float64; end
double(x::Volt) = Volt(2x.v)
Base.show(io::IO, x::Volt) = print(io, x.v, " V")
Base.show(io::IO, x::Amp) = print(io, x.a, " A")
revision() = DataBrowserCore.CodeRevisions.code_revision(collect(methods(double))).hash
before = revision()
Base.show(io::IO, x::Amp) = print(io, x.a, " amperes")
off_path = revision()
Base.show(io::IO, x::Volt) = print(io, x.v, " volts")
print(before, ' ', off_path, ' ', revision())
"""

# Its store keeps the item that it reads when `stored`, else nothing.
mutable struct LabeledProject <: AbstractProject
    stored::Bool
    reads::Int
end
DataBrowserAPI.project_name(::LabeledProject) = "labeled"
DataBrowserAPI.sources(::LabeledProject) = [EngineSource("engine", 1, false)]
DataBrowserAPI.storage(p::LabeledProject, ::Type{<:EngineItem}, _) = p.stored ? MemoryCache() : nothing
function DataBrowserAPI.read(p::LabeledProject, ::EngineSource, ::EngineSourceItem)
    p.reads += 1
    return EngineItem("source", (x=[1],), Dict())
end
DataBrowserAPI.label(::LabeledProject, ::EngineItem) = "first"

module ExportsScale; export shared_scale; shared_scale(x) = x .* 3; end
module ReexportsScale; using ..ExportsScale: ExportsScale; const shared_scale = ExportsScale.shared_scale; export shared_scale; end
using .ExportsScale, .ReexportsScale
struct SharedNameProject <: AbstractProject end
DataBrowserAPI.project_name(::SharedNameProject) = "shared name"
DataBrowserAPI.sources(::SharedNameProject) = [EngineSource("engine", 1, false)]
DataBrowserAPI.read(::SharedNameProject, source::EngineSource, item::EngineSourceItem) =
    DataBrowserAPI.read(TypedProject(), source, item)
DataBrowserAPI.process(::SharedNameProject, i::EngineItem{:read}) = EngineItem{:processed}(id(i), (x=shared_scale(i.data.x),), metadata(i))

const CLOSED_READS = Threads.Atomic{Int}(0)
struct ClosedProject <: AbstractProject end
DataBrowserAPI.project_name(::ClosedProject) = "closed"
DataBrowserAPI.sources(::ClosedProject) = [EngineSource("engine", 1, false)]
closed_count() = 1
closed_scale() = 2
function DataBrowserAPI.read(::ClosedProject, ::EngineSource, ::EngineSourceItem)
    Threads.atomic_add!(CLOSED_READS, 1)
    return EngineItem("source", (x=[closed_count()],), Dict())
end
DataBrowserAPI.storage(::ClosedProject, ::Type{<:EngineItem}, folder) = DuckDBStore(joinpath(folder, "values.duckdb"))
DataBrowserAPI.process(::ClosedProject, i::EngineItem{:read}) =
    [EngineItem{:processed}(string(n), (x=[n * closed_scale()],), Dict()) for n in 1:only(i.data.x)]
DataBrowserAPI.eager(::ClosedProject, ::EngineItem) = true

struct ManyGatedSource <: AbstractDataSource
    listed::Base.Event
end
ManyGatedSource() = ManyGatedSource(Base.Event())
DataBrowserAPI.id(::ManyGatedSource) = "many gated"
DataBrowserAPI.label(::ManyGatedSource) = "many gated"
DataBrowserAPI.watch_source(source::ManyGatedSource, on_change; cancel_token) =
    (on_change(DataBrowserAPI.SourceChanges(GatedSourceItem.(string.("item", 1:40)); complete=true)); notify(source.listed))
Base.read(::ManyGatedSource, ids::Vector{String}) = GatedSourceItem.(ids)
DataBrowserAPI.read(p::GatedProject, ::ManyGatedSource, s::GatedSourceItem) = DataBrowserAPI.read(p, GatedSource(), s)

# A source that cannot give its source items again, as a stream: in a new session, a value whose
# store lost it, and whose read needs its source item again, waits until the source reports it.
struct StreamSource <: AbstractDataSource end
# Whether the source reports its source item when the workspace opens.
const STREAM_REPORTS = Ref(true)
struct StreamProject <: AbstractProject end
DataBrowserAPI.id(::StreamSource) = "stream"
DataBrowserAPI.label(::StreamSource) = "stream"
DataBrowserAPI.sources(::StreamProject) = [StreamSource()]
DataBrowserAPI.watch_source(::StreamSource, on_change; cancel_token) =
    STREAM_REPORTS[] ? on_change(DataBrowserAPI.SourceChanges([EngineSourceItem(1, false)]; complete=true)) : nothing
DataBrowserAPI.read(::StreamProject, ::StreamSource, s::EngineSourceItem) = EngineItem("source", (x=[s.version],), Dict())
DataBrowserAPI.process(::StreamProject, i::EngineItem{:read}) = EngineItem{:processed}("1", (x=i.data.x .* 2,), Dict())
DataBrowserAPI.eager(::StreamProject, ::EngineItem) = true

# A stream whose source items have ids of their own, and which reports them when the test calls
# `STREAM_REPORT[]`, such as a new source item in place of a lost one. A test empties `STREAM_REPORT`
# before it opens a workspace, and `watched_stream` waits until the stream started watching. The
# stream watches until the workspace closes when `watches` is true, as a folder does, or stops
# watching at once.
struct NamedStreamItem <: AbstractDataSourceItem
    name::String
end
struct NamedStream <: AbstractDataSource
    watches::Bool
end
struct NamedStreamProject <: AbstractProject
    watches::Bool
end
NamedStreamProject() = NamedStreamProject(false)
const STREAM_REPORT = Ref{Any}(nothing)
const STREAM_WATCHED = Threads.Condition()
watched_stream() = @lock STREAM_WATCHED (while STREAM_REPORT[] === nothing; wait(STREAM_WATCHED); end)
DataBrowserAPI.id(::NamedStream) = "named stream"
DataBrowserAPI.label(::NamedStream) = "named stream"
DataBrowserAPI.id(s::NamedStreamItem) = s.name
DataBrowserAPI.label(s::NamedStreamItem) = s.name
DataBrowserAPI.fingerprint(s::NamedStreamItem) = s.name
DataBrowserAPI.sources(p::NamedStreamProject) = [NamedStream(p.watches)]
function DataBrowserAPI.watch_source(s::NamedStream, on_change; cancel_token)
    @lock STREAM_WATCHED (STREAM_REPORT[] = on_change; notify(STREAM_WATCHED))
    while s.watches && !DBCore.is_cancellation_requested(cancel_token)
        sleep(0.02)
    end
end
DataBrowserAPI.read(::NamedStreamProject, ::NamedStream, s::NamedStreamItem) = EngineItem("$(s.name)/read", (x=[1],), Dict())
DataBrowserAPI.process(::NamedStreamProject, i::EngineItem{:read}) = EngineItem{:processed}(replace(i.key, "read" => "processed"), (x=i.data.x .* 2,), Dict())
DataBrowserAPI.eager(::NamedStreamProject, ::EngineItem) = true

# A project whose items, one for each source item of the stream, have the name of their source item
# as metadata. Its values stay in memory, so a later session can't describe them again without the
# source item.
struct DescribedStreamProject <: AbstractProject
    watches::Bool
end
DataBrowserAPI.project_name(::DescribedStreamProject) = "described stream"
DataBrowserAPI.sources(p::DescribedStreamProject) = [NamedStream(p.watches)]
DataBrowserAPI.storage(::DescribedStreamProject, ::Type{<:EngineItem}, _) = MemoryCache()
DataBrowserAPI.read(::DescribedStreamProject, ::NamedStream, s::NamedStreamItem) = EngineItem(s.name, (x=[1],), Dict(:name => s.name))

# Two sources that the test makes report source items, each with its function in `PAIR_REPORT`.
# `watched_pair` waits until both started watching.
struct PairSource <: AbstractDataSource
    name::String
end
struct PairProject <: AbstractProject end
const PAIR_REPORT = Dict{String,Any}()
# The sources start watching on several threads at once.
const PAIR_LOCK = Threads.Condition()
watched_pair() = @lock PAIR_LOCK (while length(PAIR_REPORT) < 2; wait(PAIR_LOCK); end)
DataBrowserAPI.id(s::PairSource) = s.name
DataBrowserAPI.label(s::PairSource) = s.name
DataBrowserAPI.sources(::PairProject) = [PairSource("A"), PairSource("B")]
# Each source watches until the workspace closes, as a folder does.
function DataBrowserAPI.watch_source(s::PairSource, on_change; cancel_token)
    @lock PAIR_LOCK (PAIR_REPORT[s.name] = on_change; notify(PAIR_LOCK))
    while !DBCore.is_cancellation_requested(cancel_token)
        sleep(0.02)
    end
end
DataBrowserAPI.read(::PairProject, s::PairSource, x::NamedStreamItem) = EngineItem("$(x.name)/read", (source=s.name,), Dict())

# A project whose sources a test chooses at each opening, each with the names of its source items, as
# when the user edits the folders in `sources` between two sessions.
struct FixedSource <: AbstractDataSource
    name::String
    items::Vector{String}
end
struct ChosenSourcesProject <: AbstractProject
    sources::Vector{FixedSource}
end
DataBrowserAPI.id(s::FixedSource) = s.name
DataBrowserAPI.label(s::FixedSource) = s.name
DataBrowserAPI.watch_source(s::FixedSource, on_change; cancel_token) = on_change(DataBrowserAPI.SourceChanges(NamedStreamItem.(s.items); complete=true))
Base.read(::FixedSource, ids::Vector{String}) = NamedStreamItem.(ids)
DataBrowserAPI.sources(p::ChosenSourcesProject) = p.sources
DataBrowserAPI.read(::ChosenSourcesProject, s::FixedSource, x::NamedStreamItem) = EngineItem("$(x.name)/read", (source=s.name,), Dict())
# The ids of the items of the sources `sources`, and the source that each item with data was read
# from, in one session.
function session(sources...)
    ws = DBCore.open_workspace(ChosenSourcesProject(collect(sources)))
    try
        settled(ws)
        ids = sort(DBCore.items(ws))
        read_items = filter(endswith("/read"), ids)
        return ids, [data(x).source for x in DBCore.materialize_items(ws, read_items)]
    finally
        DBCore.close_workspace!(ws)
    end
end

struct ManyProject <: AbstractProject end
DataBrowserAPI.project_name(::ManyProject) = "many"
DataBrowserAPI.sources(::ManyProject) = [EngineSource("engine", 1, false)]
DataBrowserAPI.read(::ManyProject, ::EngineSource, ::EngineSourceItem) = [EngineItem("item-$n", (x=[n],), Dict()) for n in 1:5000]

# A project whose `process` calls each work for 100 ms, and keep when each call ran. Each thread has ten
# calls, so that a thread that the opening still uses for a moment changes the total little.
struct LongCallsProject <: AbstractProject
    calls::Base.Lockable{Vector{Tuple{UInt64,UInt64}},ReentrantLock}
end
LongCallsProject() = LongCallsProject(Base.Lockable(Tuple{UInt64,UInt64}[]))
DataBrowserAPI.project_name(::LongCallsProject) = "long calls"
DataBrowserAPI.sources(::LongCallsProject) = [EngineSource("engine", 1, false)]
DataBrowserAPI.read(::LongCallsProject, ::EngineSource, ::EngineSourceItem) = [EngineItem("long-$n", (x=[n],), Dict()) for n in 1:10Threads.nthreads(:default)]
DataBrowserAPI.eager(::LongCallsProject, ::EngineItem) = true
function DataBrowserAPI.process(project::LongCallsProject, item::EngineItem{:read})
    started = time_ns()
    while time_ns() - started < 100_000_000 end
    @lock project.calls push!(project.calls[], (started, time_ns()))
    return EngineItem{:processed}(item.key, item.data, item.meta)
end

# A workspace keeps its catalog and its settings in the folder of the active environment. A test
# that needs them of its own makes a temporary folder the active environment, then this one again.
const ENVIRONMENT = Base.active_project()
# The projects of these tests save only in a folder that a test made for them.
DataBrowserAPI.config(::Union{
        TypedProject, ObservedProject, GatedProject, RetypedProject, LostProject,
        HeldRowsProject, FallbackProject, LateProject, DataOnlyProject, HelperProject,
        LabeledProject, SharedNameProject, ClosedProject, StreamProject, NamedStreamProject,
        PairProject, ManyProject, LongCallsProject}) =
    ProjectConfig(save=Base.active_project() != ENVIRONMENT)
DataBrowserAPI.config(project::EngineProject) = ProjectConfig(save=project.save && Base.active_project() != ENVIRONMENT)

export ENVIRONMENT, PlainSettings, calls_table, calls_table_twice, VOLT_SESSION, CLOSED_READS, ClosedProject, DataBrowserAPI, DataOnlyItem, DataOnlyProject, EngineItem, EngineProject, EngineSource, FallbackProject, GatedProject, GatedSource, HELPER_CALLS, HeldRowsProject, HelperProject, LabeledProject, LateProject, LongCallsProject, LostProject, ManyGatedSource, ManyProject, NamedStream, NamedStreamItem, NamedStreamProject, DescribedStreamProject, ObservedProject, PAIR_REPORT, PairProject, RetypedProject, STREAM_REPORT, STREAM_REPORTS, SharedNameProject, StreamProject, TagProject, TypedProject, DBCore, closed_count, closed_scale, compiled_helper, data, found, helper_scale, id, items, items_of, keyword_caller, keyword_helper, label, lost_count, metadata, process, reads_cache, settled, check_code, session, FixedSource, watched_pair, watched_stream

end

@testitem "the workspace is busy while it processes on demand" setup=[WorkspaceTests] begin
    busy = Ref(false)
    # `process` runs only after `ws` below is assigned.
    project = ObservedProject(() -> (busy[] = DBCore.workspace_status(ws).busy), false)
    ws = DBCore.open_workspace(project)
    try
        settled(ws)
        DBCore.materialize_items(ws, ["only"])
        @test busy[]
        settled(ws)
    finally
        DBCore.close_workspace!(ws)
    end
end

@testitem "reading and writing the workspace do not wait for a busy bookkeeper" setup=[WorkspaceTests] begin
    ws = DBCore.open_workspace(EngineProject("held", 0))
    try
        settled(ws)
        held, release = Base.Event(), Base.Event()
        DBCore.post!(ws) do
            notify(held)
            wait(release)
        end
        wait(held)
        # A change since the last status makes the next call compute the status again.
        Threads.atomic_add!(ws.generation, 1)
        reader = Threads.@spawn (DBCore.workspace_status(ws), DBCore.work_counts(ws))
        @test timedwait(() -> istaskdone(reader), 1.0) === :ok
        writer = Threads.@spawn begin
            tag!(ws, Tag("held"))
            tag!(ws, "1", "held")
            # A script reads its own writes at once.
            DBCore.query(ws, "SELECT id FROM tags WHERE tag = 'held'").id
        end
        @test timedwait(() -> istaskdone(writer), 5.0) === :ok
        notify(release)
        @test fetch(writer) == ["1"]
        @test DBCore.query(ws, "SELECT tag FROM tags WHERE id = '1'").tag == ["held"]
    finally
        DBCore.close_workspace!(ws)
    end
end

@testitem "metadata of two types under one name shows the error on both items, also after reopening" setup=[WorkspaceTests] begin
    mktempdir() do depot
        Base.set_active_project(joinpath(depot, "Project.toml"))
        try
            project = RetypedProject("one")
            ws = DBCore.open_workspace(project)
            settled(ws)
            DBCore.close_workspace!(ws)
            ws = DBCore.open_workspace(project)
            try
                settled(ws)
                errors = last.(DBCore.workspace_status(ws).errors)
                @test length(errors) == 2
            finally
                DBCore.close_workspace!(ws)
            end
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

@testitem "a reopened workspace lists its items, labels and metadata as soon as it opens" setup=[WorkspaceTests] begin
    mktempdir() do depot
        Base.set_active_project(joinpath(depot, "Project.toml"))
        try
            project = EngineProject("open at once", 0, joinpath(depot, "values.duckdb"), EngineSource("engine", 3, false))
            ws = DBCore.open_workspace(project)
            settled(ws)
            DBCore.close_workspace!(ws)
            ws = DBCore.open_workspace(project)
            try
                # No wait: a script that starts right after `open_workspace` finds every item.
                @test repr(ws) == "Workspace(open at once, 5 items)"
                @test sort(DBCore.items(ws)) == ["1", "2", "3", "engine", "source"]
                @test DBCore.label(ws, "2") == "2" && DBCore.metadata(ws, "2")[:total] == 6
                @test length(found(ws, "total = 6")) == 3
                settled(ws)
                @test project.reads == 1
            finally
                DBCore.close_workspace!(ws)
            end
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

@testitem "a lost catalog.duckdb gives the labels and metadata again after reopening" setup=[WorkspaceTests] begin
    mktempdir() do depot
        Base.set_active_project(joinpath(depot, "Project.toml"))
        try
            project = EngineProject("lost tables", 0, joinpath(depot, "values.duckdb"), EngineSource("engine", 2, false))
            ws = DBCore.open_workspace(project)
            settled(ws)
            folder = ws.folder
            DBCore.close_workspace!(ws)
            rm(joinpath(folder, DBCore.QUERY_FILENAME))
            ws = DBCore.open_workspace(project)
            try
                settled(ws)
                @test DBCore.label(ws, "2") == "2" && DBCore.metadata(ws, "2")[:total] == 4
                @test sort(found(ws, "total = 4")) == ["1", "2"]
                @test project.reads == 1
            finally
                DBCore.close_workspace!(ws)
            end
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

@testitem "a lost catalog.duckdb and code changed while the workspace was closed run the changed code" setup=[WorkspaceTests] begin
    mktempdir() do depot
        Base.set_active_project(joinpath(depot, "Project.toml"))
        try
            ws = DBCore.open_workspace(LostProject())
            settled(ws)
            folder = ws.folder
            DBCore.close_workspace!(ws)
            rm(joinpath(folder, DBCore.QUERY_FILENAME))
            @eval WorkspaceTests lost_count() = 2
            ws = DBCore.open_workspace(LostProject())
            try
                settled(ws)
                @test items_of(ws) == ["1", "2", "source"]
                @test DBCore.metadata(ws, "2")[:n] == 2
            finally
                DBCore.close_workspace!(ws)
            end
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

@testitem "the labels and metadata that wait for catalog.duckdb are written once they reach the memory limit" setup=[WorkspaceTests] begin
    mktempdir() do depot
        Base.set_active_project(joinpath(depot, "Project.toml"))
        try
            ws = DBCore.open_workspace(HeldRowsProject())
            settled(ws)
            ws.config.store_write_memory_limit = "1 KB"
            DBCore.close_workspace!(ws)
            ws = DBCore.open_workspace(HeldRowsProject(); rebuild=true)
            try
                ## Each write of `catalog.duckdb` gives the generation that it wrote. The watcher
                ## runs on the interactive thread, as the background calls may hold every other.
                written, done = Set{Int}(), Threads.Atomic{Bool}(false)
                watcher = Threads.@spawn :interactive while !done[]
                    push!(written, @atomic ws.items.saved)
                    sleep(0.001)
                end
                settled(ws)
                done[] = true
                wait(watcher)
                ## Without the limit, the writer writes once, after the workspace has opened.
                @test length(written) > 1
                @test DBCore.metadata(ws, "300")[:n] == 300 && length(DBCore.query(ws, "SELECT id FROM items WHERE n > 0").id) == 300
            finally
                DBCore.close_workspace!(ws)
            end
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

@testitem "an item whose process method goes away shows the label and metadata of its read again" setup=[WorkspaceTests] begin
    ws = DBCore.open_workspace(FallbackProject())
    try
        settled(ws)
        @eval DataBrowserAPI.process(::FallbackProject, i::EngineItem{:read}) =
            EngineItem{:processed}(i.key, i.data, merge(i.meta, Dict(:total => 7)))
        check_code(ws)
        @test DBCore.label(ws, "only") == "only · total 7"
        @test DBCore.metadata(ws, "only")[:total] == 7
        ## `items` has a column for `total` once a query has seen the item with it.
        @test found(ws, "total = 7") == ["only"]
        Base.delete_method(which(DataBrowserAPI.process, Tuple{FallbackProject,EngineItem{:read}}))
        check_code(ws)
        @test DBCore.label(ws, "only") == "only · total ?"
        @test DBCore.metadata(ws, "only") == Dict(:input => 1)
        @test isempty(found(ws, "total = 7"))
    finally
        DBCore.close_workspace!(ws)
    end
end

@testitem "processing code defined and changed after the workspace opens updates its results" setup=[WorkspaceTests] begin
    ws = DBCore.open_workspace(LateProject())
    processed() = data(only(DBCore.materialize_items(ws, ["only"]))).x
    try
        settled(ws)
        @eval DataBrowserAPI.process(::LateProject, i::EngineItem{:read}) =
            EngineItem{:processed}(id(i), (x=i.data.x .* 10,), metadata(i))
        @test processed() == [10]
        @eval DataBrowserAPI.process(::LateProject, i::EngineItem{:read}) =
            EngineItem{:processed}(id(i), (x=i.data.x .* 100,), metadata(i))
        check_code(ws)
        @test processed() == [100]
    finally
        DBCore.close_workspace!(ws)
    end
end

@testitem "a looping `process` that never converges fails, but recovers once it is repaired" setup=[WorkspaceTests] begin
    struct EndlessProject <: DataBrowserAPI.AbstractProject end
    DataBrowserAPI.sources(::EndlessProject) = [EngineSource("engine", 1, false)]
    DataBrowserAPI.read(::EndlessProject, source::EngineSource, item::DataBrowserAPI.AbstractDataSourceItem) = DataBrowserAPI.read(TypedProject(), source, item)
    DataBrowserAPI.eager(::EndlessProject, ::EngineItem) = true
    DataBrowserAPI.process(::EndlessProject, i::EngineItem) = EngineItem(id(i), (x=i.data.x .+ 1,), metadata(i))
    ws = DBCore.open_workspace(EndlessProject())
    try
        settled(ws)
        @test first(only(DBCore.workspace_status(ws).errors)) == "only"
        @eval DataBrowserAPI.process(::EndlessProject, i::EngineItem) = EngineItem(id(i), (x=min.(i.data.x .+ 1, 5),), metadata(i))
        check_code(ws)
        @test isempty(DBCore.workspace_status(ws).errors)
        @test data(only(DBCore.materialize_items(ws, ["only"]))).x == [5]
    finally
        DBCore.close_workspace!(ws)
    end
end

@testitem "a result isequal to the last one, with other metadata, replaces the value in its store" setup=[WorkspaceTests] begin
    @eval DataBrowserAPI.process(::DataOnlyProject, i::EngineItem{:read}) = DataOnlyItem("only", i.data, Dict(:phase => 1))
    ws = DBCore.open_workspace(DataOnlyProject())
    try
        settled(ws)
        @test metadata(only(DBCore.materialize_items(ws, ["only"])))[:phase] == 1
        # Changed code gives a result with the same data and other metadata.
        @eval DataBrowserAPI.process(::DataOnlyProject, i::EngineItem{:read}) = DataOnlyItem("only", i.data, Dict(:phase => 2))
        check_code(ws)
        @test DBCore.metadata(ws, "only")[:phase] == 2
        @test metadata(only(DBCore.materialize_items(ws, ["only"])))[:phase] == 2
    finally
        DBCore.close_workspace!(ws)
    end
end

@testitem "a process method changed for another project leaves the results current" setup=[WorkspaceTests] begin
    calls = Threads.Atomic{Int}(0)
    project = ObservedProject(() -> Threads.atomic_add!(calls, 1), true)
    ws = DBCore.open_workspace(project)
    try
        settled(ws)
        @test calls[] == 1
        @eval DataBrowserAPI.process(::LateProject, i::EngineItem{:read}) = i
        check_code(ws)
        @test calls[] == 1
    finally
        DBCore.close_workspace!(ws)
    end
end

@testitem "a function that a `process` calls, changed after the workspace opens, replaces its results" setup=[WorkspaceTests] begin
    ws = DBCore.open_workspace(HelperProject())
    processed() = data(only(DBCore.materialize_items(ws, ["only"]))).x
    try
        settled(ws)
        @test processed() == [2]
        @eval WorkspaceTests helper_scale() = (Threads.atomic_add!(HELPER_CALLS, 1); 3)
        # A value that is not eager is processed again when it is read, not before.
        check_code(ws)
        @test HELPER_CALLS[] == 0
        @test processed() == [3]
    finally
        DBCore.close_workspace!(ws)
    end
end

@testitem "only the keyword functions that a function calls are part of its code" setup=[WorkspaceTests] begin
    revision() = DataBrowserCore.CodeRevisions.code_revision(collect(methods(keyword_caller))).hash
    before = revision()
    @eval WorkspaceTests unrelated_keywords(; a=1) = a
    @test revision() == before
    @eval WorkspaceTests keyword_helper(x; k=1) = x * k + 1
    @test revision() != before
end

@testitem "the code revision changes with a dictionary that holds itself" setup=[WorkspaceTests] begin
    revision(captured) = DataBrowserCore.CodeRevisions.code_revision(Any[() -> captured]).hash
    one = Dict{Symbol,Any}(:value => 1)
    one[:self] = one
    two = Dict{Symbol,Any}(:value => 2)
    two[:self] = two
    @test revision(one) != revision(two)
end

@testitem "two equal sets in different orders give the same code revision" setup=[WorkspaceTests] begin
    revision(captured) = DataBrowserCore.CodeRevisions.code_revision(Any[() -> captured]).hash
    one = Set(1:20)
    # The same elements in another order: the set keeps the larger table it had with 1000 elements.
    two = setdiff!(Set(1:1000), 21:1000)
    @test revision(one) == revision(two)
end

@testitem "a changed value in a captured array changes the code revision" setup=[WorkspaceTests] begin
    revision(captured) = DataBrowserCore.CodeRevisions.code_revision(Any[() -> captured]).hash
    ## The elements of the second array have unused bytes between their fields.
    for (one, two) in ([1.0, 2.0] => [1.0, 3.0], [(1.0, true)] => [(1.0, false)])
        @test revision(one) == revision(copy(one))
        @test revision(one) != revision(two)
    end
end

@testitem "a changed setting in a mutable struct changes the code revision" setup=[WorkspaceTests] begin
    revision(captured) = DataBrowserCore.CodeRevisions.code_revision(Any[() -> captured]).hash
    settings = PlainSettings(1.0, ["a"], (0.0, 1.0))
    @test revision(settings) == revision(deepcopy(settings))
    for changed in (PlainSettings(2.0, ["a"], (0.0, 1.0)), PlainSettings(1.0, ["b"], (0.0, 1.0)), PlainSettings(1.0, ["a"], (0.0, 2.0)))
        @test revision(settings) != revision(changed)
    end
end

@testitem "what a cache behind a lock holds is no part of the code revision" setup=[WorkspaceTests] begin
    revision(captured) = DataBrowserCore.CodeRevisions.code_revision(Any[() -> captured]).hash
    @test revision(Base.Lockable(Dict{Any,Any}())) == revision(Base.Lockable(Dict{Any,Any}(sum => DBCore)))
end

@testitem "a function in a constant that several functions read stays part of the code of each" setup=[WorkspaceTests] begin
    revision(f) = DataBrowserCore.CodeRevisions.code_revision(Any[f]).hash
    before = revision(calls_table), revision(calls_table_twice)
    @eval WorkspaceTests in_table(x) = x + 2
    @test revision(calls_table) != before[1]
    @test revision(calls_table_twice) != before[2]
end

@testitem "a function that captures a workspace has the same code revision for any workspace" setup=[WorkspaceTests] begin
    revision(captured) = DataBrowserCore.CodeRevisions.code_revision(Any[() -> captured]).hash
    one = DBCore.open_workspace(EngineProject("captured one", 1))
    first = try
        settled(one)
        revision(one)
    finally
        DBCore.close_workspace!(one)
    end
    two = DBCore.open_workspace(EngineProject("captured two", 2))
    try
        settled(two)
        @test revision(two) == first
    finally
        DBCore.close_workspace!(two)
    end
end

@testitem "a function that notes something about live objects keeps its code revision" setup=[WorkspaceTests] begin
    using DataBrowserCore.CodeRevisions: code_revision
    ## A new table each time: a table keeps the hash that it had when first seen.
    revision(notes) = code_revision(Any[x -> notes[x]]).hash
    figure = Ref(1)
    @test revision(WeakKeyDict{Any,String}(figure => "on screen")) == revision(WeakKeyDict{Any,String}())
end

@testitem "a list that gets its first live object keeps the code revision of the functions that use it" setup=[WorkspaceTests] begin
    using DataBrowserCore.CodeRevisions: code_revision
    mutable struct OpenWindow
        held::Any
    end
    windows = OpenWindow[]
    uses_them() = length(windows)
    before = code_revision(Any[uses_them])
    push!(windows, OpenWindow(1))
    ## A new method makes DataBrowser follow the code again.
    @eval another_method() = 1
    after = Base.invokelatest(code_revision, Any[uses_them])
    @test (after.hash, after.objects) == (before.hash, before.objects)
end

@testitem "a function that holds a method keeps its code revision while Julia compiles the method" setup=[WorkspaceTests] begin
    held = first(methods(compiled_helper))
    # The revision keeps the hash of a mutable value from the first time it saw it; forgetting it
    # makes each call hash the method again.
    revision() = (empty!(DataBrowserCore.CodeRevisions.FIRST_SEEN); DataBrowserCore.CodeRevisions.code_revision(Any[() -> held]).hash)
    before = revision()
    compiled_helper(1.5f0)
    compiled_helper(2 // 3)
    @test revision() == before
end

@testitem "the code of a package that Pkg installed never changes, even inside another package" setup=[WorkspaceTests] begin
    editable(entry) = DataBrowserCore.CodeRevisions.editable(joinpath(homedir(), "analysis", "Manifest.toml"), entry)
    installed = joinpath(first(DEPOT_PATH), "packages", "DataBrowser", "qavuk", "lib", "DataBrowserCore")
    # A package from `Pkg.develop`, one inside an installed package, and an ordinary installed one.
    @test editable(Dict("path" => "../MyAnalysis"))
    @test !editable(Dict("path" => installed))
    @test !editable(Dict("git-tree-sha1" => "4d51dbbc"))
end

@testitem "the code revision leaves out its own caches" setup=[WorkspaceTests] begin
    # The caches hold methods with their compiled code, which took minutes to hash.
    parts = DataBrowserCore.CodeRevisions.code_revision(collect(methods(reads_cache))).parts
    @test !any(((name, _),) -> occursin("CodeRevisions", name), parts)
end

@testitem "the revision of a function is the same in a new session, and changes only with the code it can reach" setup=[WorkspaceTests] begin
    session() = split(readchomp(`$(Base.julia_cmd()) --startup-file=no --project=$(Base.active_project()) -e $VOLT_SESSION`))
    before, off_path, on_path = session()
    @test first(session()) == before
    @test off_path == before
    @test on_path != before
end

@testitem "a model in a package under development, edited while Julia is closed, changes the code revision" setup=[WorkspaceTests] begin
    mktempdir() do folder
        write(joinpath(folder, "Project.toml"), "name = \"MyLab\"\nuuid = \"0ec0b0a3-5d0b-4f0e-9a51-2f7d3c6f3a11\"\n")
        define(gain) = write(joinpath(mkpath(joinpath(folder, "src")), "MyLab.jl"), """
            module MyLab
            mutable struct Model; gain; end
            const MODEL = Model($gain)
            predict(x) = MODEL.gain * x
            end
            """)
        environments = join((folder, Base.active_project(), "@stdlib"), Sys.iswindows() ? ';' : ':')
        code = "using DataBrowserCore, MyLab; print(DataBrowserCore.CodeRevisions.code_revision(Any[MyLab.predict]).hash)"
        session() = readchomp(addenv(`$(Base.julia_cmd()) --startup-file=no -e $code`, "JULIA_LOAD_PATH" => environments))
        define(2)
        before = session()
        @test session() == before
        define(3)
        @test session() != before
    end
end

@testitem "a model in a script, edited while Julia is closed, changes the code revision" setup=[WorkspaceTests] begin
    mktempdir() do folder
        ## The script includes the file with the model, which defines no function.
        define(gain) = write(joinpath(folder, "models.jl"), "const MODEL = Model($gain)\n")
        write(joinpath(folder, "script.jl"), """
            using DataBrowserCore
            mutable struct Model; gain; end
            include("models.jl")
            predict(x) = MODEL.gain * x
            revision(f) = DataBrowserCore.CodeRevisions.code_revision(Any[f])
            print(revision(predict).hash, ' ', length(revision(predict).untracked))
            """)
        session() = split(readchomp(`$(Base.julia_cmd()) --startup-file=no --project=$(Base.active_project()) $(joinpath(folder, "script.jl"))`))
        define(2)
        before, warnings = session()
        @test warnings == "0"
        @test first(session()) == before
        define(3)
        @test first(session()) != before
        ## Nothing on disk tells a change of a model that the user types, so there is a warning.
        typed = "using DataBrowserCore; mutable struct Model; gain; end; const MODEL = Model(2); predict(x) = MODEL.gain * x; " *
            "print(length(DataBrowserCore.CodeRevisions.code_revision(Any[predict]).untracked))"
        @test readchomp(`$(Base.julia_cmd()) --startup-file=no --project=$(Base.active_project()) -e $typed`) == "1"
    end
end

@testitem "a read may return the item itself" setup=[WorkspaceTests] begin
    ws = DBCore.open_workspace(TypedProject())
    try
        settled(ws)
        @test data(only(DBCore.materialize_items(ws, items_of(ws)))).x == [1]
    finally
        DBCore.close_workspace!(ws)
    end
end

@testitem "labels include metadata from a later `process`, also after reopening" setup=[WorkspaceTests] begin
    mktempdir() do depot
        Base.set_active_project(joinpath(depot, "Project.toml"))
        try
            for _ in 1:2
                ws = DBCore.open_workspace(TypedProject(3))
                try
                    settled(ws)
                    @test DBCore.label(ws, "only") == "only · total 3"
                finally
                    DBCore.close_workspace!(ws)
                end
            end
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

@testitem "an edited label method labels the items again, and reads them only when their store lost them" setup=[WorkspaceTests] begin
    @testset "an edited label method labels the items again, and reads them only when their store lost them (stored=$stored)" for stored in (true, false)
        project = LabeledProject(stored, 0)
        ws = DBCore.open_workspace(project)
        try
            settled(ws)
            @eval DataBrowserAPI.label(::LabeledProject, ::EngineItem) = $("label $stored")
            check_code(ws)
            @test DBCore.label(ws, "source") == "label $stored"
            @test project.reads == (stored ? 1 : 2)
        finally
            DBCore.close_workspace!(ws)
        end
    end
end

@testitem "a label method that throws fails the read, also after reopening, without reading again" setup=[WorkspaceTests] begin
    mktempdir() do depot
        Base.set_active_project(joinpath(depot, "Project.toml"))
        try
            project = LabeledProject(true, 0)
            @eval DataBrowserAPI.label(::LabeledProject, ::EngineItem) = error("no label")
            for _ in 1:2
                ws = DBCore.open_workspace(project)
                try
                    settled(ws)
                    @test !isempty(DBCore.workspace_status(ws).errors)
                finally
                    DBCore.close_workspace!(ws)
                end
            end
            @test project.reads == 1
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

@testitem "a `process` may call a name that two modules export" setup=[WorkspaceTests] begin
    ws = DBCore.open_workspace(SharedNameProject())
    try
        settled(ws)
        @test data(only(DBCore.materialize_items(ws, ["only"]))).x == [3]
    finally
        DBCore.close_workspace!(ws)
    end
end

@testitem "code changed while the workspace is closed replaces the saved results" setup=[WorkspaceTests] begin
    mktempdir() do depot
        Base.set_active_project(joinpath(depot, "Project.toml"))
        function reopened(check)
            ws = DBCore.open_workspace(ClosedProject())
            try
                settled(ws)
                check(ws)
            finally
                DBCore.close_workspace!(ws)
            end
        end
        first_value(ws) = data(first(DBCore.materialize_items(ws, ["1"]))).x
        try
            reopened(ws -> @test first_value(ws) == [2])
            reads = CLOSED_READS[]
            ## Without changes, every result is current from the moment the workspace opens.
            ws = DBCore.open_workspace(ClosedProject())
            try
                @test sum(ws.catalog.counts[:, Int(DBCore.STALE) + 1]) == 0
            finally
                DBCore.close_workspace!(ws)
            end
            reopened(ws -> @test first_value(ws) == [2])
            @test CLOSED_READS[] == reads
            @eval WorkspaceTests closed_scale() = 3
            reopened(ws -> @test first_value(ws) == [3])
            @eval WorkspaceTests closed_count() = 2
            reopened(ws -> @test items_of(ws) == ["1", "2", "source"])
            ## A method of `process` that applies now processes the values again.
            @eval DataBrowserAPI.process(::ClosedProject, i::EngineItem{:processed}) = EngineItem{:twice}(i.key, (x=10 .* i.data.x,), Dict())
            reopened(ws -> @test first_value(ws) == [30])
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

@testitem "reconstruction, reuse and source replacement" setup=[WorkspaceTests] begin
    @testset "reconstruction, reuse and source replacement (save=$save)" for save in (true, false)
        mktempdir() do depot
            Base.set_active_project(joinpath(depot, "Project.toml"))
            try
                project = EngineProject("engine", 0, joinpath(depot, "values.duckdb"), EngineSource("engine", 2, false); save)
                ws = DBCore.open_workspace(project)
                try
                    settled(ws)
                    @test items_of(ws) == ["1", "2", "source"]
                    items = DBCore.materialize_items(ws, ["1", "2"])
                    @test all(i -> data(i).x == [4] && metadata(i)[:total] == 4, items)
                finally
                    DBCore.close_workspace!(ws)
                end
                ws = DBCore.open_workspace(project)
                try
                    settled(ws)
                    @test metadata(only(DBCore.materialize_items(ws, ["1"])))[:total] == 4
                    @test project.reads == (save ? 1 : 2)
                    project.source = EngineSource("engine", 1, false)
                    DBCore.modify_workspace!(ws)
                    settled(ws)
                    @test items_of(ws) == ["1", "source"]
                    @test data(only(DBCore.materialize_items(ws, ["1"]))).x == [2]
                    project.source = EngineSource("engine", 0, false)
                    DBCore.modify_workspace!(ws)
                    settled(ws)
                    @test isempty(items_of(ws))
                    @test isempty(DBCore.workspace_status(ws).errors)
                    DBCore.rebuild_cache!(ws)
                    settled(ws)
                    @test isempty(items_of(ws))
                    @test DBCore.workspace_status(ws).level === :fresh
                finally
                    DBCore.close_workspace!(ws)
                end
            finally
                Base.set_active_project(ENVIRONMENT)
            end
        end
    end
end

@testitem "failure reuse and recovery" setup=[WorkspaceTests] begin
    @testset "failure reuse and recovery (save=$save)" for save in (true, false)
        # The failing read is expected: its error log is hidden.
        Base.CoreLogging.with_logger(Base.CoreLogging.NullLogger()) do; mktempdir() do depot
            Base.set_active_project(joinpath(depot, "Project.toml"))
            try
                project = EngineProject("failure", 0, nothing, EngineSource("engine", 1, true); save)
                for _ in 1:2
                    ws = DBCore.open_workspace(project)
                    try
                        settled(ws)
                        @test !isempty(DBCore.workspace_status(ws).errors)
                        message = last(only(DBCore.workspace_status(ws).errors))
                        @test occursin("Failed to read source", message)
                        @test occursin("workspace_tests.jl", message)
                    finally
                        DBCore.close_workspace!(ws)
                    end
                end
                @test project.reads == (save ? 1 : 2)
                ws = DBCore.open_workspace(project)
                try
                    settled(ws)
                    @test !isempty(DBCore.workspace_status(ws).errors)
                    DBCore.rebuild_cache!(ws)
                    settled(ws)
                    @test !isempty(DBCore.workspace_status(ws).errors)
                finally
                    DBCore.close_workspace!(ws)
                end
                project.source = EngineSource("engine", 1, false)
                ws = DBCore.open_workspace(project)
                try
                    settled(ws)
                    @test isempty(DBCore.workspace_status(ws).errors)
                    @test data(only(DBCore.materialize_items(ws, ["1"]))).x == [2]
                finally
                    DBCore.close_workspace!(ws)
                end
            finally
                Base.set_active_project(ENVIRONMENT)
            end
        end end
    end
end

@testitem "a source item is an item until its read gives items" setup=[WorkspaceTests] begin
    project = GatedProject(Base.Event(), GatedSource())
    ws = DBCore.open_workspace(project)
    try
        wait(project.source.listed)
        @test sort(items_of(ws)) == ["folder/a", "folder/b"]
        notify(project.gate)
        settled(ws)
        @test sort(items_of(ws)) == ["folder/a/1", "folder/b/1"]
    finally
        notify(project.gate)
        DBCore.close_workspace!(ws)
    end
end

@testitem "waiting for an idle workspace throws when its timeout passes while work remains" setup=[WorkspaceTests] begin
    project = GatedProject(Base.Event(), GatedSource())
    ws = DBCore.open_workspace(project)
    try
        @test_throws ErrorException DBCore.wait_workspace_idle!(ws; timeout=0.1)
        notify(project.gate)
        @test DBCore.wait_workspace_idle!(ws) === ws
        @test !DBCore.workspace_status(ws).busy
    finally
        notify(project.gate)
        DBCore.close_workspace!(ws)
    end
end

@testitem "the reads that had not run when the workspace closed run after it opens again" setup=[WorkspaceTests] begin
    mktempdir() do depot
        Base.set_active_project(joinpath(depot, "Project.toml"))
        try
            project = GatedProject(Base.Event(), ManyGatedSource())
            ws = DBCore.open_workspace(project)
            wait(project.source.listed)
            @test length(items_of(ws)) == 40
            # The workers hold the reads that wait at the gate, and close after the one that runs.
            closing = Threads.@spawn DBCore.close_workspace!(ws)
            sleep(0.5)
            notify(project.gate)
            wait(closing)
            ws = DBCore.open_workspace(project)
            try
                settled(ws)
                @test sort(items_of(ws)) == sort(string.("item", 1:40, "/1"))
                @test isempty(DBCore.workspace_status(ws).errors)
            finally
                DBCore.close_workspace!(ws)
            end
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

@testitem "a value whose source item is lost fails its request until the source reports it again" setup=[WorkspaceTests] begin
    mktempdir() do depot
        Base.set_active_project(joinpath(depot, "Project.toml"))
        try
            ws = DBCore.open_workspace(StreamProject())
            try
                settled(ws)
                @test data(only(DBCore.materialize_items(ws, ["1"]))).x == [2]
            finally
                DBCore.close_workspace!(ws)
            end
            # The values were in memory, and the source reports its source item only when it opens.
            STREAM_REPORTS[] = false
            ws = DBCore.open_workspace(StreamProject())
            try
                settled(ws)
                request = Threads.@spawn try DBCore.materialize_items(ws, ["1"]) catch error error end
                @test timedwait(() -> istaskdone(request), 20) === :ok
                @test fetch(request) isa Exception
                @test occursin("source item \"source\"", sprint(showerror, fetch(request)))
            finally
                DBCore.close_workspace!(ws)
            end
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

@testitem "a source item that leaves takes its lost read with it" setup=[WorkspaceTests] begin
    mktempdir() do depot
        Base.set_active_project(joinpath(depot, "Project.toml"))
        try
            report(items...; removed=String[]) = STREAM_REPORT[](DataBrowserAPI.SourceChanges(NamedStreamItem[items...], removed))
            STREAM_REPORT[] = nothing
            ws = DBCore.open_workspace(NamedStreamProject())
            try
                watched_stream()
                report(NamedStreamItem("a"))
                settled(ws)
                @test data(only(DBCore.materialize_items(ws, ["a/processed"]))).x == [2]
            finally
                DBCore.close_workspace!(ws)
            end
            # In a new session the values of "a" are gone with the memory, and the stream does not
            # report "a" again. A change of `read` runs the read of "a" again, which ends with
            # `LostSourceItem`, so its request fails. Then "a" leaves and "b" comes.
            STREAM_REPORT[] = nothing
            @eval DataBrowserAPI.read(::NamedStreamProject, ::NamedStream, s::NamedStreamItem) = EngineItem("$(s.name)/read", (x=[1 + 0],), Dict())
            ws = DBCore.open_workspace(NamedStreamProject())
            try
                watched_stream()
                settled(ws)
                @test_throws Exception DBCore.materialize_items(ws, ["a/processed"])
                # The computations of "a" leave, and the next computation that takes the key of its
                # read, such as the read of a new source item, does not count as lost.
                report(; removed=["a"])
                settled(ws)
                @test isempty(ws.catalog.lost)
                report(NamedStreamItem("b"))
                settled(ws)
                @test data(only(DBCore.materialize_items(ws, ["b/processed"]))).x == [2]
            finally
                DBCore.close_workspace!(ws)
            end
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

@testitem "a process whose input is lost runs again when the source reports the source item again" setup=[WorkspaceTests] begin
    for (watches, factor) in ((false, 3), (true, 4))
        mktempdir() do depot
            Base.set_active_project(joinpath(depot, "Project.toml"))
            try
                report() = STREAM_REPORT[](DataBrowserAPI.SourceChanges([NamedStreamItem("a")]; complete=true))
                STREAM_REPORT[] = nothing
                ws = DBCore.open_workspace(NamedStreamProject(watches))
                try
                    watched_stream()
                    report()
                    settled(ws)
                finally
                    DBCore.close_workspace!(ws)
                end
                # In a new session the values of "a" are gone with the memory. A change of `process`
                # runs it again: it needs the value of the read, whose source item is lost too.
                STREAM_REPORT[] = nothing
                @eval DataBrowserAPI.process(::NamedStreamProject, i::EngineItem{:read}) =
                    EngineItem{:processed}(replace(i.key, "read" => "processed"), (x=i.data.x .* $factor,), Dict())
                ws = DBCore.open_workspace(NamedStreamProject(watches))
                try
                    watched_stream()
                    while isempty(ws.catalog.lost)
                        sleep(0.01)
                    end
                    # The stream reports "a" again, as it was: the process runs again on its own.
                    report()
                    settled(ws)
                    @test isempty(ws.catalog.lost)
                    @test sum(ws.catalog.counts[:, Int(DBCore.STALE) + 1]) == 0
                    @test data(only(DBCore.materialize_items(ws, ["a/processed"]))).x == [factor]
                finally
                    DBCore.close_workspace!(ws)
                end
            finally
                Base.set_active_project(ENVIRONMENT)
            end
        end
    end
end

@testitem "a source item that a second source reports stays with the first, also after its complete batch" setup=[WorkspaceTests] begin
    mktempdir() do depot
        Base.set_active_project(joinpath(depot, "Project.toml"))
        try
            empty!(PAIR_REPORT)
            ws = DBCore.open_workspace(PairProject())
            try
                watched_pair()
                # A sends its whole list, as a folder does, then B reports the same id. Each report
                # returns once the workspace has taken it.
                PAIR_REPORT["A"](DataBrowserAPI.SourceChanges([NamedStreamItem("x")]; complete=true))
                PAIR_REPORT["B"](DataBrowserAPI.SourceChanges([NamedStreamItem("x")]; complete=true))
                settled(ws)
                @test data(only(DBCore.materialize_items(ws, ["x/read"]))).source == "A"
            finally
                DBCore.close_workspace!(ws)
            end
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

@testitem "a reopened source that reports an id another source took in this session shows the conflict" setup=[WorkspaceTests] begin
    mktempdir() do depot
        Base.set_active_project(joinpath(depot, "Project.toml"))
        try
            report(source, items...) = PAIR_REPORT[source](DataBrowserAPI.SourceChanges(NamedStreamItem[items...]; complete=true))
            empty!(PAIR_REPORT)
            ws = DBCore.open_workspace(PairProject())
            try
                watched_pair()
                report("A", NamedStreamItem("x"))
                report("B")
                settled(ws)
            finally
                DBCore.close_workspace!(ws)
            end
            # In the next session, B reports "x" first and takes it. Then A reports "x" as it was
            # when the catalog was saved, before catalog.lmdb has the change.
            empty!(PAIR_REPORT)
            ws = DBCore.open_workspace(PairProject())
            try
                watched_pair()
                report("B", NamedStreamItem("x"))
                report("A", NamedStreamItem("x"))
                settled(ws)
                # The source A shows the conflict, and B keeps the item.
                @test occursin("another source has their ids", only(o.error for o in ws.sources if id(o.source) == "A"))
                @test data(only(DBCore.materialize_items(ws, ["x/read"]))).source == "B"
            finally
                DBCore.close_workspace!(ws)
            end
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

@testitem "tags apply to items and are kept in tags.txt" setup=[WorkspaceTests] begin
    names(found) = [tag.name for tag in found]
    project = TagProject()
    ws = DBCore.open_workspace(project)
    try
        settled(ws)
        a, b = "a", "b"
        # A name that is not defined is refused.
        @test_throws ErrorException tag!(ws, a, "leaky")
        tag!(ws, Tag("leaky"))
        tag!(ws, Tag("bad"; priority=5))
        tag!(ws, a, "leaky")
        tag!(ws, [a, b], Tag("bad"))
        @test names(tags(ws, a)) == ["bad", "leaky"]
        @test names(tags(ws, b)) == ["bad"]
        @test items(ws, Tag("leaky")) == [a]
        @test id.(ws[items(ws, Tag("leaky"))]) == ["a"]
        @test sort(setdiff(items(ws, !Tag("leaky")), ["engine"])) == [b, "source"]
        untag!(ws, [a, b], "leaky")
        @test names(tags(ws, a)) == ["bad"]
    finally
        DBCore.close_workspace!(ws)
    end
    @test isfile(joinpath(project.folder, "tags.txt"))
    ws = DBCore.open_workspace(project)
    try
        settled(ws)
        @test names(tags(ws)) == ["leaky", "bad"]
        @test names(tags(ws, "b")) == ["bad"]
        untag!(ws, "bad")
        @test names(tags(ws)) == ["leaky"]
        @test isempty(tags(ws, "b"))
    finally
        DBCore.close_workspace!(ws)
    end
end

@testitem "a read may give more items than the queue of a worker holds" setup=[WorkspaceTests] begin
    ws = DBCore.open_workspace(ManyProject())
    try
        settled(ws)
        @test issubset(["item-1", "item-5000"], DBCore.items(ws))
    finally
        DBCore.close_workspace!(ws)
    end
end

@testitem "long process calls keep every worker busy" setup=[WorkspaceTests] begin
    # A first opening compiles the code of the workers, so that the second measures only the calls.
    ws = DBCore.open_workspace(LongCallsProject())
    settled(ws)
    DBCore.close_workspace!(ws)
    project = LongCallsProject()
    ws = DBCore.open_workspace(project)
    try
        settled(ws)
        # The calls compute without waiting, so as many run at once as there are threads for them.
        workers = Threads.nthreads(:default)
        calls = @lock project.calls copy(project.calls[])
        # The time of the calls over the time that the workers had for them, from the first call to
        # the last: 1 when no worker waited while a call waited.
        spent = sum(((started, ended),) -> ended - started, calls)
        elapsed = maximum(last, calls) - minimum(first, calls)
        @test spent / (elapsed * min(workers, length(calls))) > 0.8
    finally
        DBCore.close_workspace!(ws)
    end
end

@testitem "a source replaced while the workspace was closed leaves with its items" setup=[WorkspaceTests] begin
    mktempdir() do depot
        Base.set_active_project(joinpath(depot, "Project.toml"))
        try
            @test session(FixedSource("A", ["a", "shared"])) == (["A", "a/read", "shared/read"], ["A", "A"])
            # Both sources have an item "shared": the new source reads its own.
            @test session(FixedSource("B", ["b", "shared"])) == (["B", "b/read", "shared/read"], ["B", "B"])
            @test session(FixedSource("B", ["b", "shared"])) == (["B", "b/read", "shared/read"], ["B", "B"])
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

@testitem "a source removed while the workspace was closed leaves with its items, and can come back" setup=[WorkspaceTests] begin
    mktempdir() do depot
        Base.set_active_project(joinpath(depot, "Project.toml"))
        try
            a, b = FixedSource("A", ["a"]), FixedSource("B", ["b"])
            both = (["A", "B", "a/read", "b/read"], ["A", "B"])
            @test session(a, b) == both
            @test session(a) == (["A", "a/read"], ["A"])
            @test session(a, b) == both
            @test session(b) == (["B", "b/read"], ["B"])
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

@testitem "a workspace writes the metadata that it could not write once it can write again" setup=[WorkspaceTests] begin
    mktempdir() do depot
        Base.set_active_project(joinpath(depot, "Project.toml"))
        try
            report(items...) = STREAM_REPORT[](DataBrowserAPI.SourceChanges(NamedStreamItem[items...]))
            failing(ws) = @lock ws.items.lock ws.items.written == typemax(Int)
            STREAM_REPORT[] = nothing
            ws = DBCore.open_workspace(DescribedStreamProject(false))
            try
                watched_stream()
                settled(ws)
                # Without one of its tables, each write of `catalog.duckdb` fails.
                DBCore.query(ws, "ALTER TABLE recent RENAME TO hidden")
                report(NamedStreamItem("a"))
                while !failing(ws)
                    sleep(0.01)
                end
                # A later write fails with the metadata of "a", in case the first came before its read.
                settled(ws)
                sleep(2DBCore.WRITE_INTERVAL)
                DBCore.query(ws, "ALTER TABLE hidden RENAME TO recent")
                report(NamedStreamItem("b"))
                while failing(ws)
                    sleep(0.01)
                end
                @test sort(found(ws, "name IN ('a', 'b')")) == ["a", "b"]
            finally
                DBCore.close_workspace!(ws)
            end
            # The stream does not report the source items again.
            STREAM_REPORT[] = nothing
            ws = DBCore.open_workspace(DescribedStreamProject(false))
            try
                settled(ws)
                @test [DBCore.metadata(ws, x)[:name] for x in ("a", "b")] == ["a", "b"]
            finally
                DBCore.close_workspace!(ws)
            end
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

@testitem "a workspace stops reading items when it cannot write their metadata, and goes on once it can" setup=[WorkspaceTests] begin
    mktempdir() do depot
        Base.set_active_project(joinpath(depot, "Project.toml"))
        try
            reads = Threads.Atomic{Int}(0)
            @eval DataBrowserAPI.read(::DescribedStreamProject, ::NamedStream, s::NamedStreamItem) =
                (Threads.atomic_add!($reads, 1); EngineItem(s.name, (x=[1],), Dict(:name => s.name)))
            STREAM_REPORT[] = nothing
            ws = DBCore.open_workspace(DescribedStreamProject(false))
            try
                watched_stream()
                settled(ws)
                # The metadata that waits for `catalog.duckdb` may take this much memory.
                ws.config.store_write_memory_limit = "10 KB"
                # Without one of its tables, each write of the file fails.
                DBCore.query(ws, "ALTER TABLE recent RENAME TO hidden")
                STREAM_REPORT[](DataBrowserAPI.SourceChanges([NamedStreamItem("item $n") for n in 1:20_000]))
                # Wait until a second passes without a read.
                before = -1
                while reads[] == 0 || reads[] != before
                    before = reads[]
                    sleep(1)
                end
                @test reads[] < 20_000
                # A script still gets the item that it asks for.
                @test ws["item 20000"].data.x == [1]

                DBCore.query(ws, "ALTER TABLE hidden RENAME TO recent")
                settled(ws)
                @test length(found(ws, "name LIKE 'item %'")) == 20_000
            finally
                DBCore.close_workspace!(ws)
            end
        finally
            Base.set_active_project(ENVIRONMENT)
        end
    end
end

@testitem "an item whose metadata no file has is read again when its source reports it" setup=[WorkspaceTests] begin
    for watches in (true, false)
        mktempdir() do depot
            Base.set_active_project(joinpath(depot, "Project.toml"))
            try
                # Open the project, run `f` once its stream started watching, and close it.
                function opened(f)
                    STREAM_REPORT[] = nothing
                    ws = DBCore.open_workspace(DescribedStreamProject(watches))
                    try
                        watched_stream()
                        f(ws)
                        return ws.folder
                    finally
                        DBCore.close_workspace!(ws)
                    end
                end
                report(items...) = STREAM_REPORT[](DataBrowserAPI.SourceChanges(NamedStreamItem[items...]; complete=true))
                folder = opened() do ws
                    report()
                    settled(ws)
                end
                file = joinpath(folder, "catalog.duckdb")
                cp(file, joinpath(depot, "before"))
                # The catalog saves "a", and no write of `catalog.duckdb` succeeds, as on a full disk.
                opened() do ws
                    DBCore.query(ws, "ALTER TABLE recent RENAME TO hidden")
                    report(NamedStreamItem("a"))
                    settled(ws)
                end
                cp(joinpath(depot, "before"), file; force=true)
                opened() do ws
                    # The workspace looks for the source item of "a" before the stream reports it.
                    while isempty(ws.catalog.lost)
                        sleep(0.01)
                    end
                    report(NamedStreamItem("a"))
                    settled(ws)
                    @test DBCore.metadata(ws, "a")[:name] == "a"
                end
            finally
                Base.set_active_project(ENVIRONMENT)
            end
        end
    end
end
